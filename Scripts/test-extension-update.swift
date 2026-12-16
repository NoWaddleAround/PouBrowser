import Foundation
import WebKit

@main
struct TestExtensionUpdate {
    @MainActor static func main() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let installed = root.appending(path: UUID().uuidString)
        let slot = WebExtensionUpdateSlot(installed: installed)
        let original = try await extensionAt(installed, name: "Reader", version: "1.0", permissions: ["storage", "webNavigation"])
        let candidate = try await extensionAt(slot.candidate, name: "Reader", version: "2.0", permissions: ["storage", "tabs"])
        let review = try WebExtensionUpdateReview(original: original, candidate: candidate, denied: [])
        precondition(review.oldVersion == "1.0" && review.newVersion == "2.0")
        precondition(review.addedGrants == ["tabs"])
        precondition(review.removedGrants == ["webNavigation"])
        let withDenial = try WebExtensionUpdateReview(original: original, candidate: candidate, denied: ["tabs"])
        precondition(withDenial.addedGrants.isEmpty)

        let unrelated = try await extensionAt(root.appending(path: "different"), name: "Unrelated", version: "9", permissions: [])
        do {
            _ = try WebExtensionUpdateReview(original: original, candidate: unrelated, denied: [])
            preconditionFailure("Accepted an unrelated extension")
        } catch WebExtensionUpdateReview.Failure.identityChanged {}

        let initiallyActive = try WebExtensionUpdateSlot.selection(for: installed)
        precondition(initiallyActive == nil)
        let previous = WKWebExtensionContext(for: original)
        previous.uniqueIdentifier = installed.lastPathComponent
        let expiry = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) + 3600)
        let cookies = WKWebExtension.Permission(rawValue: "cookies")
        previous.setPermissionStatus(.grantedExplicitly, for: cookies, expirationDate: expiry)
        let host = try WKWebExtension.MatchPattern(string: "https://docs.example.test/*")
        previous.setPermissionStatus(.grantedExplicitly, for: host, expirationDate: expiry)
        let optionalAccess = WebExtensionOptionalAccess(copying: previous, for: candidate)
        precondition(optionalAccess.permissions["cookies"] == expiry && optionalAccess.hosts[host.string] == expiry)
        let controller = WKWebExtensionController(configuration: .nonPersistent())
        try controller.load(previous)
        let replacement = WKWebExtensionContext(for: candidate)
        replacement.uniqueIdentifier = previous.uniqueIdentifier
        replacement.baseURL = previous.baseURL
        replacement.setPermissionStatus(.grantedExplicitly, for: cookies, expirationDate: expiry)
        replacement.setPermissionStatus(.grantedExplicitly, for: host, expirationDate: expiry)
        try controller.unload(previous)
        try controller.load(replacement)
        precondition(replacement.isLoaded && !previous.isLoaded)
        try slot.commit(baseURL: previous.baseURL, optionalAccess: optionalAccess)
        let saved = try WebExtensionUpdateSlot.selection(for: installed)
        guard let committed = saved?.package(in: installed) else { preconditionFailure("Missing update selection") }
        precondition(committed == slot.candidate && saved?.baseURL == previous.baseURL)
        precondition(saved?.optionalAccess.permissions["cookies"] == expiry)
        let observer = WebExtensionAccessObserver(context: replacement, slot: slot) { error in
            preconditionFailure(error.localizedDescription)
        }
        withExtendedLifetime(observer) {
            replacement.setPermissionStatus(.unknown, for: cookies)
            NotificationCenter.default.post(name: WKWebExtensionContext.grantedPermissionsWereRemovedNotification,
                                            object: replacement)
        }
        let afterRevocation = try WebExtensionUpdateSlot.selection(for: installed)
        precondition(afterRevocation?.optionalAccess.permissions["cookies"] == nil)
        let reopened = try await WebExtensionPackage.inspect(committed)
        precondition(reopened.version == "2.0")
        let unfinished = WebExtensionUpdateSlot(installed: installed)
        try files.createDirectory(at: unfinished.candidate, withIntermediateDirectories: false)
        var oversizedRecord = WebExtensionOptionalAccess()
        oversizedRecord.permissions[String(repeating: "a", count: 2 * 1024 * 1024)] = expiry
        do {
            try unfinished.commit(optionalAccess: oversizedRecord)
            preconditionFailure("Accepted an oversized update record")
        } catch CocoaError.fileWriteOutOfSpace {}
        let afterFailedCommit = try WebExtensionUpdateSlot.selection(for: installed)
        precondition(afterFailedCommit?.revision == slot.revision)
        let interruptedZIP = unfinished.candidate.appendingPathExtension("source.zip")
        let interruptedCRX = unfinished.candidate.appendingPathExtension("source.crx")
        try Data().write(to: interruptedZIP)
        try Data().write(to: interruptedCRX)
        try WebExtensionUpdateSlot.pruneVersions(of: installed, keeping: committed)
        precondition(!files.fileExists(atPath: unfinished.candidate.path) && files.fileExists(atPath: committed.path))
        precondition(!files.fileExists(atPath: interruptedZIP.path))
        precondition(!files.fileExists(atPath: interruptedCRX.path))
        precondition(files.fileExists(atPath: installed.appending(path: "manifest.json").path))
        try controller.unload(replacement)
        print("Extension update identity, permission review and atomic selection passed")
    }

    @MainActor private static func extensionAt(_ url: URL, name: String, version: String,
                                               permissions: [String]) async throws -> WKWebExtension {
        let manifest: [String: Any] = [
            "manifest_version": 3, "name": name, "version": version,
            "description": "Inert fixture", "permissions": permissions, "optional_permissions": ["cookies"],
            "optional_host_permissions": ["https://*.example.test/*"],
        ]
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        try JSONSerialization.data(withJSONObject: manifest).write(to: url.appending(path: "manifest.json"))
        return try await WebExtensionPackage.inspect(url)
    }
}
