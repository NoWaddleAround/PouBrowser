import Foundation

@main
struct TestSyncFile {
    static func main() throws {
        let invalid = [
            "",
            #"{"format":2,"parts":{"unknown":{"data":[1]}}}"#,
            #"{"format":"1","parts":{}}"#,
            #"{"format":true,"parts":{}}"#,
            #"{"format":1,"parts":[]}"#,
            #"{"format":1,"parts":{"blockedSites":{"updated":1,"data":null}}}"#,
            #"{"format":1,"parts":{"originPasswords":{"updated":1,"data":[],"salt":"fixture"}}}"#,
            #"{"format":1,"parts":{"bookmarks":{"updated":1,"data":[{"url":"file:///tmp/local"}]}}}"#,
            #"{"format":1,"parts":{"bookmarks":{"updated":1,"data":[],"folders":[[true]]}}}"#,
            #"{"format":1,"parts":{"bookmarks":{"updated":1,"data":[{"url":"https://example.com/","folder":["Work",true]}]}}}"#,
        ]
        for value in invalid {
            assert((try? SyncFile(Data(value.utf8))) == nil, value)
        }

        var file = try SyncFile(Data(#"{"format":1,"source":"older device","parts":{"future":[3],"blockedSites":{"updated":1,"data":["old.example"],"note":"keep"}}}"#.utf8))
        file.update("blockedSites", with: ["updated": 2, "data": ["new.example"]])
        let bytes = try file.encoded()
        let root = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
        assert(root["source"] as? String == "older device")
        let parts = root["parts"] as! [String: Any]
        assert(parts["future"] as? [Int] == [3])
        assert((parts["blockedSites"] as? [String: Any])?["note"] as? String == "keep")
        var passwords = try SyncFile(Data(#"{"format":1,"parts":{"passwords":{"updated":1,"data":"legacy","salt":"fixture"},"originPasswords":{"updated":2,"data":"origin","salt":"fixture"}}}"#.utf8))
        passwords.update("passwords", with: ["updated": 3, "data": "updated-legacy"])
        let preserved = try SyncFile(passwords.encoded())
        assert(preserved["originPasswords"]?["data"] as? String == "origin")

        let paths = [["Reading"], ["Reading", "Queue"]]
        var bookmarks = try SyncFile(Data(#"{"format":1,"parts":{"bookmarks":{"updated":1,"data":[],"folders":[["Reading"],["Reading","Queue"]]}}}"#.utf8))
        assert(bookmarks["bookmarks"]?["folders"] as? [[String]] == paths)
        bookmarks.update("bookmarks", with: ["updated": 2, "data": []])
        let oldClientWrite = try SyncFile(bookmarks.encoded())
        assert(oldClientWrite["bookmarks"]?["folders"] as? [[String]] == paths)
        bookmarks.update("bookmarks", with: ["updated": 3, "data": [], "folders": []])
        let deletion = try SyncFile(bookmarks.encoded())
        assert(deletion["bookmarks"]?["folders"] as? [[String]] == [])

        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let document = folder.appending(path: "PouBrowser-Sync.json")
        let coordinated = CommandLine.arguments.contains("--coordinated")
        func read(_ url: URL) throws -> Data? {
            try coordinated ? SyncFile.coordinatedRead(at: url) : SyncFile.read(at: url)
        }
        func replace(_ original: Data?, _ replacement: Data) throws -> Bool {
            if coordinated {
                return try SyncFile.coordinatedReplace(at: document, matching: original, with: replacement) { true }
            }
            return try SyncFile.replace(at: document, matching: original, with: replacement)
        }
        let absent = try read(document)
        assert(absent == nil)
        let created = try replace(nil, bytes)
        assert(created)
        let concurrent = Data(#"{"format":1,"parts":{}}"#.utf8)
        try concurrent.write(to: document)
        let staleWrite = try replace(bytes, bytes)
        let cancelled = try coordinated
            ? SyncFile.coordinatedReplace(at: document, matching: concurrent, with: bytes) { false }
            : SyncFile.replace(at: document, matching: concurrent, with: bytes) { false }
        assert(!cancelled)
        var staleReachedCommit = false
        let missed = try SyncFile.replace(at: document, matching: bytes, with: bytes) {
            staleReachedCommit = true
            return true
        }
        assert(!missed && !staleReachedCommit)
        let unchanged = try read(document)
        assert(!staleWrite && unchanged == concurrent)
        let link = folder.appending(path: "link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: document)
        var rejected = false
        do { _ = try read(link) } catch { rejected = true }
        assert(rejected)
        print("Sync format, unknown fields, missing file and concurrent replacement passed")
    }
}
