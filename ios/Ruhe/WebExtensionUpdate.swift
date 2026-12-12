import Foundation
import WebKit

struct WebExtensionUpdateSlot {
    let installed: URL
    let revision: UUID

    struct Selection: Codable {
        let revision: UUID
        let baseURL: URL?
        let optionalAccess: WebExtensionOptionalAccess

        func package(in installed: URL) -> URL {
            WebExtensionUpdateSlot(installed: installed, revision: revision).candidate
        }
    }

    init(installed: URL, revision: UUID = UUID()) {
        self.installed = installed
        self.revision = revision
    }

    private static let recordBytes = 2 * 1024 * 1024
    private static func selectionFile(for package: URL) -> URL {
        package.deletingLastPathComponent().appending(path: ".current-" + package.lastPathComponent)
    }

    private static func versionPrefix(for package: URL) -> String { ".version-" + package.lastPathComponent + "-" }

    var candidate: URL {
        installed.deletingLastPathComponent().appending(path: Self.versionPrefix(for: installed) + revision.uuidString)
    }

    static func selection(for package: URL) throws -> Selection? {
        let record = selectionFile(for: package)
        guard FileManager.default.fileExists(atPath: record.path) else { return nil }
        let file = try FileHandle(forReadingFrom: record)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: recordBytes + 1), data.count <= recordBytes else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try PropertyListDecoder().decode(Selection.self, from: data)
    }

    @MainActor func persistAccess(in context: WKWebExtensionContext) throws {
        guard let selected = try Self.selection(for: installed), selected.revision == revision else { return }
        let access = WebExtensionOptionalAccess(copying: context, for: context.webExtension)
        if access != selected.optionalAccess { try commit(baseURL: selected.baseURL, optionalAccess: access) }
    }

    func commit(baseURL: URL? = nil, optionalAccess: WebExtensionOptionalAccess = .init()) throws {
        let data = try PropertyListEncoder().encode(Selection(revision: revision, baseURL: baseURL, optionalAccess: optionalAccess))
        guard data.count <= Self.recordBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        try data.write(to: Self.selectionFile(for: installed), options: .atomic)
    }

    static func removeVersions(of package: URL) throws {
        let files = FileManager.default
        let record = selectionFile(for: package)
        if files.fileExists(atPath: record.path) { try files.removeItem(at: record) }
        try pruneVersions(of: package, keeping: nil)
    }

    static func pruneVersions(of package: URL, keeping active: URL?) throws {
        let prefix = versionPrefix(for: package)
        let files = FileManager.default
        let siblings = try files.contentsOfDirectory(at: package.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        for item in siblings where item.lastPathComponent != active?.lastPathComponent && item.lastPathComponent.hasPrefix(prefix) {
            let suffix = String(item.lastPathComponent.dropFirst(prefix.count))
            let snapshotExtension = [".source.zip", ".source.crx"].first { suffix.hasSuffix($0) }
            let revision = String(suffix.dropLast(snapshotExtension?.count ?? 0))
            guard UUID(uuidString: revision) != nil else { continue }
            try files.removeItem(at: item)
        }
    }
}

@MainActor
struct WebExtensionUpdateReview {
    enum Failure: LocalizedError {
        case identityChanged, missingVersion, unavailable, persistentBackground

        var errorDescription: String? {
            switch self {
            case .identityChanged: L("Das Paket gehört laut Manifest zu einer anderen Erweiterung.",
                                     "The package manifest identifies a different extension.")
            case .missingVersion: L("Im Paket fehlt die Versionsnummer.", "The package is missing its version number.")
            case .unavailable: L("Die gewählte Erweiterung ist nicht mehr verfügbar.", "The selected extension is no longer available.")
            case .persistentBackground: L("Dieses Update benötigt eine dauerhafte Hintergrundseite. iOS unterstützt sie nicht.",
                                          "This update requires a persistent background page, which iOS does not support.")
            }
        }
    }

    let oldVersion: String
    let newVersion: String
    let addedGrants: [String]
    let removedGrants: [String]

    init(original: WKWebExtension, candidate: WKWebExtension, denied: Set<String>, identityVerified: Bool = false) throws {
        if !identityVerified {
            let oldIdentity = Self.manifestIdentity(original)
            let newIdentity = Self.manifestIdentity(candidate)
            if oldIdentity.isEmpty {
                guard let name = original.displayName, !name.isEmpty, name == candidate.displayName else {
                    throw Failure.identityChanged
                }
            } else {
                guard oldIdentity.allSatisfy({ newIdentity[$0.key] == $0.value }) else { throw Failure.identityChanged }
            }
        }
        guard let old = original.version, !old.isEmpty, let new = candidate.version, !new.isEmpty else {
            throw Failure.missingVersion
        }
        oldVersion = old
        newVersion = new
        let oldGrants = Self.requiredGrants(original)
        let newGrants = Self.requiredGrants(candidate)
        addedGrants = newGrants.subtracting(oldGrants).subtracting(denied).sorted()
        removedGrants = oldGrants.subtracting(newGrants).subtracting(denied).sorted()
    }

    private static func requiredGrants(_ extensionPackage: WKWebExtension) -> Set<String> {
        Set(extensionPackage.requestedPermissions.map(\.rawValue) + extensionPackage.allRequestedMatchPatterns.map(\.string))
    }

    private static func manifestIdentity(_ extensionPackage: WKWebExtension) -> [String: String] {
        let manifest = extensionPackage.manifest
        var identifiers = [String: String]()
        if let key = manifest["key"] as? String, !key.isEmpty { identifiers["key"] = key }
        for property in ["browser_specific_settings", "applications"] {
            let settings = manifest[property] as? [String: Any]
            let gecko = settings?["gecko"] as? [String: Any]
            if let id = gecko?["id"] as? String, !id.isEmpty {
                identifiers["gecko"] = id
                break
            }
        }
        return identifiers
    }
}

struct WebExtensionOptionalAccess: Codable, Equatable {
    var permissions = [String: Date]()
    var hosts = [String: Date]()

    init() {}

    @MainActor init(copying context: WKWebExtensionContext, for candidate: WKWebExtension) {
        for (permission, expiry) in context.grantedPermissions where candidate.optionalPermissions.contains(permission) {
            permissions[permission.rawValue] = expiry
        }
        for (pattern, expiry) in context.grantedPermissionMatchPatterns
        where candidate.optionalPermissionMatchPatterns.contains(where: { $0.matches(pattern) }) {
            hosts[pattern.string] = expiry
        }
    }
}

final class WebExtensionAccessObserver {
    private let observers: [any NSObjectProtocol]

    @MainActor init(context: WKWebExtensionContext, slot: WebExtensionUpdateSlot,
                    failed: @escaping @MainActor (Error) -> Void) {
        let names = [
            WKWebExtensionContext.permissionsWereGrantedNotification,
            WKWebExtensionContext.grantedPermissionsWereRemovedNotification,
            WKWebExtensionContext.permissionMatchPatternsWereGrantedNotification,
            WKWebExtensionContext.grantedPermissionMatchPatternsWereRemovedNotification,
        ]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: context, queue: .main) { [weak context] _ in
                MainActor.assumeIsolated {
                    guard let context else { return }
                    do { try slot.persistAccess(in: context) }
                    catch { failed(error) }
                }
            }
        }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }
}
