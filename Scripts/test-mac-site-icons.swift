import AppKit

typealias BrowserImage = NSImage

@main struct TestMacSiteIcons {
    @MainActor static func main() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defer { try? FileManager.default.removeItem(at: root) }
        let url = URL(string: "https://example.test/first")!
        let sameSite = URL(string: "https://example.test/second")!
        let otherPort = URL(string: "https://example.test:444/")!
        let icon = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        let library = Library(folder: root, defaults: defaults)
        library.setIcon(icon, for: url)
        assert(library.icon(for: sameSite) != nil)
        let restarted = Library(folder: root, defaults: defaults)
        let firstDecoded = restarted.icon(for: url)
        assert(firstDecoded != nil, "Site icon did not survive browser restart")
        assert(restarted.icon(for: sameSite) === firstDecoded, "Decoded site icon should be reused from memory")
        assert(restarted.icon(for: otherPort) == nil)
        assert(Library(folder: root.appending(path: "other-profile"), defaults: defaults).icon(for: url) == nil)
        restarted.forgetHistory(of: "ample.test")
        assert(restarted.icon(for: url) != nil)
        restarted.forgetHistory(of: "example.test")
        assert(Library(folder: root, defaults: defaults).icon(for: url) == nil)
        restarted.setIcon(icon, for: url)
        assert(restarted.clearHistory(since: Date.now.addingTimeInterval(-3600)))
        assert(Library(folder: root, defaults: defaults).icon(for: url) == nil)
        restarted.setIcon(icon, for: url)
        assert(restarted.clearHistory())
        assert(Library(folder: root, defaults: defaults).icon(for: url) == nil)
        let icons = root.appending(path: "site-icons.json")
        try Data("invalid cache".utf8).write(to: icons)
        assert(Library(folder: root, defaults: defaults).clearHistory())
        assert(!FileManager.default.fileExists(atPath: icons.path))

        restarted.setIcon(icon, for: url)
        let backup = root.appendingPathExtension("backup")
        try FileManager.default.moveItem(at: root, to: backup)
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: root)
        assert(!restarted.forgetHistory(of: "example.test"))
        try FileManager.default.removeItem(at: root)
        try FileManager.default.moveItem(at: backup, to: root)
        assert(restarted.forgetHistory(of: "example.test"))
        assert(Library(folder: root, defaults: defaults).icon(for: url) == nil)
        print("Mac site icons survive restart, stay in profile and clear with history")
    }
}
