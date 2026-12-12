import Foundation
import WebKit

enum WebExtensionPackage {
    enum ValidationError: LocalizedError {
        case unsupportedFile, unsafeEntry, tooLarge, tooManyEntries, missingManifest, invalidArchive, unsupportedManifest, manifestChanged
        #if os(macOS)
        case invalidCRX, signerChanged, storeIdentityMismatch, storeProofMissing
        #endif

        var errorDescription: String? {
            switch self {
            case .unsupportedFile:
                #if os(macOS)
                L("Wähle einen Erweiterungsordner, eine ZIP- oder eine CRX3-Datei.", "Choose an extension folder, ZIP or CRX3 file.")
                #else
                L("Wähle einen Erweiterungsordner oder eine ZIP-Datei.", "Choose an extension folder or a ZIP file.")
                #endif
            case .unsafeEntry: L("Das Paket enthält einen Dateilink oder einen unzulässigen Dateityp.", "The package contains a file link or an unsupported file type.")
            case .tooLarge: L("Das Paket überschreitet die Grenze von 128 MiB oder das Manifest die Grenze von 2 MiB.", "The package exceeds 128 MiB or its manifest exceeds 2 MiB.")
            case .tooManyEntries: L("Das Paket enthält zu viele Dateien oder Ordnerebenen.", "The package contains too many files or folder levels.")
            case .missingManifest: L("Im Hauptordner fehlt manifest.json.", "manifest.json is missing from the root folder.")
            case .invalidArchive: L("Die ZIP-Datei ist beschädigt oder verwendet ein nicht unterstütztes Format.",
                                    "The ZIP file is damaged or uses an unsupported format.")
            case .unsupportedManifest: L("PouBrowser unterstützt Manifest-Version 2 und 3.", "PouBrowser supports manifest versions 2 and 3.")
            case .manifestChanged: L("Das Manifest hat sich seit der Freigabe geändert.", "The manifest changed after approval.")
            #if os(macOS)
            case .invalidCRX: L("Die CRX3-Datei oder ihre Signatur ist ungültig.", "The CRX3 file or its signature is invalid.")
            case .signerChanged: L("Das Update braucht denselben Signaturschlüssel wie die installierte Erweiterung.",
                                   "The update needs the same signing key as the installed extension.")
            case .storeIdentityMismatch: L("Das Paket gehört zu einem anderen Chrome-Web-Store-Eintrag.",
                                           "The package belongs to a different Chrome Web Store listing.")
            case .storeProofMissing: L("Dem Paket fehlt die Signatur des Chrome Web Store.",
                                       "The package is missing the Chrome Web Store signature.")
            #endif
            }
        }
    }

    static let packageBytes = 128 * 1024 * 1024
    static let manifestBytes = 2 * 1024 * 1024
    static let entryLimit = 10_000
    static let depthLimit = 32

    static func pendingMarker(for package: URL) -> URL {
        package.deletingLastPathComponent().appending(path: ".pending-" + package.lastPathComponent)
    }

    static func isPending(_ package: URL) -> Bool {
        FileManager.default.fileExists(atPath: pendingMarker(for: package).path)
    }

    static func legacyBackup(for archive: URL) -> URL {
        archive.deletingLastPathComponent().appending(path: ".legacy-" + archive.lastPathComponent)
    }

    static func prepareInstalled(_ url: URL) throws -> URL {
        if try preflight(url) { return url }
        let destination = legacyBackup(for: url)
        let files = FileManager.default
        if files.fileExists(atPath: destination.path) { try files.removeItem(at: destination) }
        do {
            try extract(url, to: destination)
            // Exchange the unpacked folder and the original archive without changing the saved extension ID.
            if renameatx_np(AT_FDCWD, url.path, AT_FDCWD, destination.path, UInt32(RENAME_SWAP)) == 0 {
                return url
            }
            return destination
        } catch {
            try? files.removeItem(at: destination)
            throw error
        }
    }

    @discardableResult
    static func stage(_ source: URL, at destination: URL, updating installed: URL? = nil) throws -> Data? {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        #if os(macOS)
        let expectedSigner = try installed.flatMap { try signingIdentity(at: $0) }
        #endif
        func copy(_ input: URL) throws -> Data? {
            let files = FileManager.default
            if try preflight(input) {
                #if os(macOS)
                guard expectedSigner == nil else { throw ValidationError.signerChanged }
                #endif
                try files.copyItem(at: input, to: destination)
                do {
                    #if os(macOS)
                    // Copying a folder can carry its source attributes. Only a verified CRX supplies a signer.
                    if removexattr(destination.path, signerAttribute, XATTR_NOFOLLOW) != 0, errno != ENOATTR {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    #endif
                    try validateFolder(destination)
                } catch {
                    try? files.removeItem(at: destination)
                    throw error
                }
            } else {
                let snapshot = destination.appendingPathExtension("source." + input.pathExtension.lowercased())
                defer { try? files.removeItem(at: snapshot) }
                try files.copyItem(at: input, to: snapshot)
                guard try !preflight(snapshot) else { throw ValidationError.invalidArchive }
                #if os(macOS)
                if snapshot.pathExtension == "crx" {
                    let data = try Data(contentsOf: snapshot, options: .mappedIfSafe)
                    return try stageSigned(data, at: destination, storeItem: expectedSigner?.storeItem,
                                           expected: expectedSigner, updating: installed != nil)
                }
                guard expectedSigner == nil else { throw ValidationError.signerChanged }
                #endif
                try extract(snapshot, to: destination)
            }
            return nil
        }
        guard scoped else { return try copy(source) }
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var result: Result<Data?, Error>?
        coordinator.coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { coordinated in
            result = Result { try copy(coordinated) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    /// Validates the input shape and returns true for unpacked packages.
    @discardableResult
    static func preflight(_ url: URL) throws -> Bool {
        guard url.isFileURL else { throw ValidationError.unsupportedFile }
        let root = try FileManager.default.attributesOfItem(atPath: url.path)
        let kind = root[.type] as? FileAttributeType
        guard kind != .typeSymbolicLink else { throw ValidationError.unsafeEntry }
        if kind == .typeDirectory {
            try validateFolder(url)
            return true
        } else {
            let ext = url.pathExtension.lowercased()
            #if os(macOS)
            guard ext == "zip" || ext == "crx" else { throw ValidationError.unsupportedFile }
            #else
            guard ext == "zip" else { throw ValidationError.unsupportedFile }
            #endif
            guard try regularBytes(root) <= packageBytes else { throw ValidationError.tooLarge }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            #if os(macOS)
            if ext == "crx" {
                guard try file.read(upToCount: 8) == WebExtensionCRX.magic else { throw ValidationError.invalidCRX }
                return false
            }
            #endif
            guard try file.read(upToCount: 4) == Data([0x50, 0x4B, 0x03, 0x04]) else {
                throw ValidationError.invalidArchive
            }
            return false
        }
    }

    #if os(macOS)
    private static let signerAttribute = "com.nowaddlearound.poubrowser.crx-signer"
    private struct SigningIdentity {
        let digest: Data
        let storeItem: ChromeWebStore.Item?
    }

    static func storeItem(at package: URL) throws -> ChromeWebStore.Item? {
        try signingIdentity(at: package)?.storeItem
    }

    static func stageStore(_ data: Data, item: ChromeWebStore.Item, at destination: URL,
                           updating installed: URL? = nil) throws -> Data {
        let expected = try installed.flatMap { try signingIdentity(at: $0) }
        return try stageSigned(data, at: destination, storeItem: item, expected: expected, updating: installed != nil)
    }

    private static func stageSigned(_ data: Data, at destination: URL, storeItem: ChromeWebStore.Item?,
                                    expected: SigningIdentity?, updating: Bool) throws -> Data {
        guard data.count <= packageBytes else { throw ValidationError.tooLarge }
        let verified = try WebExtensionCRX.verify(data, storeItem: storeItem)
        guard !updating || (expected?.digest == verified.signer && expected?.storeItem == storeItem) else {
            throw ValidationError.signerChanged
        }
        try extract(verified.archive, to: destination)
        do {
            var identity = verified.signer
            // Legacy CRX installs store the digest alone. Store packages add a provenance byte.
            if storeItem != nil { identity.append(1) }
            let result = identity.withUnsafeBytes {
                setxattr(destination.path, signerAttribute, $0.baseAddress, $0.count, 0, XATTR_CREATE | XATTR_NOFOLLOW)
            }
            guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return verified.signer
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private static func signingIdentity(at package: URL) throws -> SigningIdentity? {
        var stored = Data(count: 33)
        let size = stored.withUnsafeMutableBytes {
            getxattr(package.path, signerAttribute, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        if size == -1, errno == ENOATTR { return nil }
        let digest = Data(stored.prefix(32))
        if size == 32 { return SigningIdentity(digest: digest, storeItem: nil) }
        guard size == 33, stored.last == 1, let item = ChromeWebStore.Item(signedID: Data(digest.prefix(16))) else {
            throw ValidationError.signerChanged
        }
        return SigningIdentity(digest: digest, storeItem: item)
    }
    #endif

    private static func extract(_ url: URL, to destination: URL) throws {
        try extract(Data(contentsOf: url, options: .mappedIfSafe), to: destination)
    }

    private static func extract(_ data: Data, to destination: URL) throws {
        guard data.count <= packageBytes else { throw ValidationError.tooLarge }
        try WebExtensionZIP(data).extract(to: destination)
        do {
            try validateFolder(destination)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private static func validateFolder(_ url: URL) throws {
        var enumerationError: Error?
        guard let entries = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
                                                            errorHandler: { _, error in enumerationError = error; return false }) else {
            throw CocoaError(.fileReadUnknown)
        }
        var hasManifest = false
        var size = 0
        for (index, entry) in entries.enumerated() {
            guard index < entryLimit, entries.level <= depthLimit else { throw ValidationError.tooManyEntries }
            guard let file = entry as? URL else { throw ValidationError.unsafeEntry }
            let values = try FileManager.default.attributesOfItem(atPath: file.path)
            if values[.type] as? FileAttributeType == .typeDirectory { continue }
            let length = try regularBytes(values)
            guard length <= packageBytes - size else { throw ValidationError.tooLarge }
            size += length
            if entries.level == 1, file.lastPathComponent == "manifest.json" {
                guard length <= manifestBytes else { throw ValidationError.tooLarge }
                hasManifest = true
            }
        }
        if let enumerationError { throw enumerationError }
        guard hasManifest else { throw ValidationError.missingManifest }
    }

    private static func regularBytes(_ attributes: [FileAttributeKey: Any]) throws -> Int {
        guard attributes[.type] as? FileAttributeType == .typeRegular, let size = attributes[.size] as? Int, size >= 0,
              attributes[.referenceCount] as? Int == 1 else {
            throw ValidationError.unsafeEntry
        }
        return size
    }

    @MainActor static func inspect(_ url: URL) async throws -> WKWebExtension {
        guard try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw ValidationError.unsupportedFile
        }
        let candidate = try await WKWebExtension(resourceBaseURL: url)
        guard [2, 3].contains(candidate.manifestVersion) else { throw ValidationError.unsupportedManifest }
        return candidate
    }
}
