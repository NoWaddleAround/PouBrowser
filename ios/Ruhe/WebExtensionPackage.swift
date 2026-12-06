import Foundation
import WebKit

enum WebExtensionPackage {
    enum ValidationError: LocalizedError {
        case unsupportedFile, unsafeEntry, tooLarge, tooManyEntries, missingManifest, invalidArchive, unsupportedManifest, manifestChanged

        var errorDescription: String? {
            switch self {
            case .unsupportedFile: L("Wähle einen Erweiterungsordner oder eine ZIP-Datei.", "Choose an extension folder or a ZIP file.")
            case .unsafeEntry: L("Das Paket enthält einen Dateilink oder einen unzulässigen Dateityp.", "The package contains a file link or an unsupported file type.")
            case .tooLarge: L("Das Paket überschreitet die Grenze von 128 MiB oder das Manifest die Grenze von 2 MiB.", "The package exceeds 128 MiB or its manifest exceeds 2 MiB.")
            case .tooManyEntries: L("Das Paket enthält zu viele Dateien oder Ordnerebenen.", "The package contains too many files or folder levels.")
            case .missingManifest: L("Im Hauptordner fehlt manifest.json.", "manifest.json is missing from the root folder.")
            case .invalidArchive: L("Die ZIP-Datei ist beschädigt oder verwendet ein nicht unterstütztes Format.",
                                    "The ZIP file is damaged or uses an unsupported format.")
            case .unsupportedManifest: L("PouBrowser unterstützt Manifest-Version 2 und 3.", "PouBrowser supports manifest versions 2 and 3.")
            case .manifestChanged: L("Das Manifest hat sich seit der Freigabe geändert.", "The manifest changed after approval.")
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

    static func stage(_ source: URL, at destination: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        func copy(_ input: URL) throws {
            let files = FileManager.default
            if try preflight(input) {
                try files.copyItem(at: input, to: destination)
                try validateFolder(destination)
            } else {
                let snapshot = destination.appendingPathExtension("source.zip")
                defer { try? files.removeItem(at: snapshot) }
                try files.copyItem(at: input, to: snapshot)
                guard try !preflight(snapshot) else { throw ValidationError.invalidArchive }
                try extract(snapshot, to: destination)
            }
        }
        guard scoped else { return try copy(source) }
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        coordinator.coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { coordinated in
            result = Result { try copy(coordinated) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        try result.get()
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
            guard url.pathExtension.lowercased() == "zip" else { throw ValidationError.unsupportedFile }
            guard try regularBytes(root) <= packageBytes else { throw ValidationError.tooLarge }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            guard try file.read(upToCount: 4) == Data([0x50, 0x4B, 0x03, 0x04]) else {
                throw ValidationError.invalidArchive
            }
            return false
        }
    }

    private static func extract(_ url: URL, to destination: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= packageBytes else { throw ValidationError.tooLarge }
        try WebExtensionZIP(data).extract(to: destination)
        try validateFolder(destination)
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
