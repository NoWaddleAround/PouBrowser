import Foundation
import WebKit

@main
struct TestExtensionPackage {
    @MainActor static func main() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let folder = root.appending(path: "Extension")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try rejected(.missingManifest) { try WebExtensionPackage.preflight(folder) }

        let manifest = folder.appending(path: "manifest.json")
        try Data(#"{"manifest_version":3,"name":"Fixture","version":"1.0","description":"An inert test extension."}"#.utf8).write(to: manifest)
        try WebExtensionPackage.preflight(folder)
        let candidate = try await WebExtensionPackage.inspect(folder)
        precondition(candidate.displayName == "Fixture" && candidate.errors.isEmpty,
                     candidate.errors.map(\.localizedDescription).joined(separator: "\n"))
        let alias = folder.appending(path: "alias.js")
        try files.createSymbolicLink(at: alias, withDestinationURL: manifest)
        try rejected(.unsafeEntry) { try WebExtensionPackage.preflight(folder) }
        try files.removeItem(at: alias)
        let hardLink = folder.appending(path: "second.json")
        try files.linkItem(at: manifest, to: hardLink)
        try rejected(.unsafeEntry) { try WebExtensionPackage.preflight(folder) }
        try files.removeItem(at: hardLink)
        try WebExtensionPackage.preflight(folder)

        let staged = root.appending(path: ".staged")
        try WebExtensionPackage.stage(folder, at: staged)
        precondition(files.contentsEqual(atPath: manifest.path, andPath: staged.appending(path: "manifest.json").path))

        let pending = WebExtensionPackage.pendingMarker(for: folder)
        precondition(!WebExtensionPackage.isPending(folder))
        try Data().write(to: pending, options: .withoutOverwriting)
        precondition(WebExtensionPackage.isPending(folder) && !WebExtensionPackage.isPending(staged))
        try files.removeItem(at: pending)
        precondition(!WebExtensionPackage.isPending(folder))

        try Data(#"{"manifest_version":3,"name":"Fixture","version":"1.0"}"#.utf8).write(to: manifest)
        let incomplete = try await WebExtensionPackage.inspect(folder)
        precondition(!incomplete.errors.isEmpty)

        try Data(#"{"manifest_version":4,"name":"Fixture","version":"1.0","description":"An inert test extension."}"#.utf8).write(to: manifest)
        do {
            _ = try await WebExtensionPackage.inspect(folder)
            preconditionFailure("Accepted an unsupported manifest version")
        } catch {
            precondition(error is WebExtensionPackage.ValidationError || (error as NSError).domain == "WKWebExtensionErrorDomain")
        }
        try Data(count: 2 * 1024 * 1024 + 1).write(to: manifest)
        try rejected(.tooLarge) { try WebExtensionPackage.preflight(folder) }

        let unexpected = root.appending(path: "document.txt")
        try Data("dummy".utf8).write(to: unexpected)
        try rejected(.unsupportedFile) { try WebExtensionPackage.preflight(unexpected) }
        let archive = root.appending(path: "Extension.zip")
        try Data("regular file instead of ZIP".utf8).write(to: archive)
        try rejected(.invalidArchive) { try WebExtensionPackage.preflight(archive) }
        try Data([0x50, 0x4B, 0x03, 0x04]).write(to: archive)
        try WebExtensionPackage.preflight(archive)
        let file = try FileHandle(forWritingTo: archive)
        try file.truncate(atOffset: 129 * 1024 * 1024)
        try file.close()
        try rejected(.tooLarge) { try WebExtensionPackage.preflight(archive) }
        let packagePaths = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
        for zip in packagePaths where zip.pathExtension == "zip" {
            let prepared = root.appending(path: UUID().uuidString)
            switch zip.deletingPathExtension().lastPathComponent {
            case "size":
                try rejected(.tooLarge) { try WebExtensionPackage.stage(zip, at: prepared) }
                precondition(!files.fileExists(atPath: prepared.path))
                continue
            case "depth":
                try rejected(.tooManyEntries) { try WebExtensionPackage.stage(zip, at: prepared) }
                precondition(!files.fileExists(atPath: prepared.path))
                continue
            case "links", "ambiguous", "normalized":
                try rejected(.unsafeEntry) { try WebExtensionPackage.stage(zip, at: prepared) }
                precondition(!files.fileExists(atPath: prepared.path))
                continue
            case "corrupt", "corrupt-metadata":
                try rejected(.invalidArchive) { try WebExtensionPackage.stage(zip, at: prepared) }
                precondition(!files.fileExists(atPath: prepared.path))
                continue
            default:
                try WebExtensionPackage.stage(zip, at: prepared)
            }
            let zipped = try await WebExtensionPackage.inspect(prepared)
            precondition(zipped.displayName == "PouBrowser Test")
            precondition(files.fileExists(atPath: prepared.appending(path: "manifest.json").path))
            if ["cp437.zip", "unicode-field.zip"].contains(zip.lastPathComponent) {
                precondition(files.fileExists(atPath: prepared.appending(path: "assets/café.txt").path))
            }
            let originalZIP = try Data(contentsOf: zip)
            let legacy = try WebExtensionPackage.prepareInstalled(zip)
            let originalManifest = try Data(contentsOf: legacy.appending(path: "manifest.json"))
            let preparedManifest = try Data(contentsOf: prepared.appending(path: "manifest.json"))
            precondition(originalManifest == preparedManifest)
            precondition(legacy.path == zip.path)
            let retainedZIP = try Data(contentsOf: WebExtensionPackage.legacyBackup(for: zip))
            let nextStart = try WebExtensionPackage.prepareInstalled(zip)
            precondition(originalZIP == retainedZIP && nextStart.path == zip.path)
            let reopened = try await WebExtensionPackage.inspect(nextStart)
            precondition(reopened.displayName == zipped.displayName)
        }
        func fixture(_ name: String) throws -> URL {
            guard let path = packagePaths.first(where: { $0.lastPathComponent == name + ".crx" }) else {
                throw CocoaError(.fileNoSuchFile)
            }
            return path
        }
        let signed = root.appending(path: "signed")
        let otherSigned = root.appending(path: "other-signer")
        let rsa = try fixture("rsa")
        let p256 = try fixture("p256")
        let signer = try WebExtensionPackage.stage(rsa, at: signed)
        let original = try await WebExtensionPackage.inspect(signed)
        precondition(original.displayName == "PouBrowser Test")
        try WebExtensionPackage.stage(p256, at: otherSigned)
        let other = try await WebExtensionPackage.inspect(otherSigned)
        precondition(other.displayName == "PouBrowser Test")
        let context = WKWebExtensionContext(for: original)
        let controller = WKWebExtensionController(configuration: .nonPersistent())
        try controller.load(context)
        precondition(context.isLoaded)
        try controller.unload(context)

        let updated = root.appending(path: "signed-update")
        let updatedSigner = try WebExtensionPackage.stage(fixture("rsa-update"), at: updated, updating: signed)
        let update = try await WebExtensionPackage.inspect(updated)
        let review = try WebExtensionUpdateReview(original: original, candidate: update, denied: [],
                                                  identityVerified: updatedSigner != nil)
        precondition(signer != nil && signer == updatedSigner && review.newVersion == "2.0")
        precondition(update.displayName == "Renamed signed extension")

        let rejectedUpdate = root.appending(path: "rejected-update")
        for name in ["tampered", "wrong-id", "bad-length"] {
            try rejected(.invalidCRX) { try WebExtensionPackage.stage(fixture(name), at: rejectedUpdate) }
            precondition(!files.fileExists(atPath: rejectedUpdate.path))
        }
        try rejected(.signerChanged) { try WebExtensionPackage.stage(p256, at: rejectedUpdate, updating: signed) }
        try rejected(.signerChanged) { try WebExtensionPackage.stage(staged, at: rejectedUpdate, updating: signed) }
        precondition(!files.fileExists(atPath: rejectedUpdate.path))
        let package = try Data(contentsOf: rsa)
        let matchingItem = ChromeWebStore.Item(signedID: Data(signer!.prefix(16)))!
        let wrongItem = ChromeWebStore.Item(id: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")!
        try rejected(.storeProofMissing) {
            _ = try WebExtensionPackage.stageStore(package, item: matchingItem, at: rejectedUpdate)
        }
        try rejected(.storeIdentityMismatch) {
            _ = try WebExtensionPackage.stageStore(package, item: wrongItem, at: rejectedUpdate)
        }
        precondition(!files.fileExists(atPath: rejectedUpdate.path))
        print("Extension packages, CRX3 signatures and update signer continuity passed")
    }

    private static func rejected(_ expected: WebExtensionPackage.ValidationError, _ operation: () throws -> Void) throws {
        do {
            try operation()
            preconditionFailure("Expected \(expected)")
        } catch let error as WebExtensionPackage.ValidationError {
            precondition(error == expected)
        }
    }
}
