import AppKit
import Foundation

typealias BrowserImage = NSImage

@main
struct TestBookmarkFolders {
    @MainActor static func main() throws {
        let fixture = """
            <DL>
              <DT><A HREF="https://root.example/" ADD_DATE="100">Root</A>
              <DT><H3>W&#111;rk &amp; Home</H3><DL>
                <DT><H3>Links</H3><DL>
                  <DT><A HREF="https://example.org/">Our &lt;site&gt;</A>
                  <DT><A HREF="javascript:alert(1)">Unsafe</A>
                </DL>
              </DL>
            </DL>
            """
        let entries = BookmarkFile.parse(html: fixture).entries
        assert(entries.count == 2 && entries[0].folderPath.isEmpty)
        assert(entries[0].date.timeIntervalSince1970 == 100)
        assert(entries[1].folderPath == ["Work & Home", "Links"] && entries[1].title == "Our <site>")
        let roundTrip = BookmarkFile.parse(html: BookmarkFile.html(entries)).entries
        assert(roundTrip.map(\.folderPath) == entries.map(\.folderPath))
        assert(roundTrip.map(\.url) == entries.map(\.url))

        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let historyFolder = folder.appending(path: "dated-history")
        let historySuite = "PouBrowser.HistoryRange.Tests." + UUID().uuidString
        let historyDefaults = UserDefaults(suiteName: historySuite)!
        defer { historyDefaults.removePersistentDomain(forName: historySuite) }
        let datedHistory = Library(folder: historyFolder, defaults: historyDefaults)
        let cutoff = HistoryRange.day.cutoff(at: Date(timeIntervalSince1970: 1_800_000_000))!
        let older = Library.Entry(url: URL(string: "https://example.test/older")!, title: "Older", date: cutoff.addingTimeInterval(-1))
        let boundaryVisit = Library.Entry(url: URL(string: "https://example.test/boundary")!, title: "Boundary", date: cutoff)
        let olderShortcut = Library.Entry(url: boundaryVisit.url, title: "Cached earlier visit", date: older.date)
        assert(datedHistory.importHistory([older, boundaryVisit]) == 2)
        datedHistory.quickLinks = [.init(entry: olderShortcut, fromHistory: true), .init(entry: older, fromHistory: true),
                                   .init(entry: boundaryVisit, fromHistory: false)]
        let generation = datedHistory.historyDeletionGeneration
        assert(datedHistory.clearHistory(since: cutoff))
        assert(datedHistory.historyDeletionGeneration != generation)
        let reopenedHistory = Library(folder: historyFolder, defaults: historyDefaults)
        assert(reopenedHistory.history == [older])
        assert(reopenedHistory.quickLinks == [.init(entry: older, fromHistory: true), .init(entry: boundaryVisit, fromHistory: false)])
        assert(reopenedHistory.showsStartPageShortcuts)
        reopenedHistory.showsStartPageShortcuts = false
        let hiddenShortcuts = Library(folder: historyFolder, defaults: historyDefaults)
        assert(!hiddenShortcuts.showsStartPageShortcuts)
        assert(hiddenShortcuts.startPageShortcuts == reopenedHistory.startPageShortcuts)
        let otherSuite = historySuite + ".OtherProfile"
        let otherDefaults = UserDefaults(suiteName: otherSuite)!
        defer { otherDefaults.removePersistentDomain(forName: otherSuite) }
        assert(Library(folder: folder, defaults: otherDefaults).showsStartPageShortcuts)
        hiddenShortcuts.showsStartPageShortcuts = true
        assert(Library(folder: historyFolder, defaults: historyDefaults).showsStartPageShortcuts)
        let historyFile = historyFolder.appending(path: "history.json")
        try FileManager.default.removeItem(at: historyFile)
        try FileManager.default.createDirectory(at: historyFile, withIntermediateDirectories: false)
        assert(!reopenedHistory.clearHistory(since: older.date))
        assert(reopenedHistory.history == [older])
        let shortcuts = reopenedHistory.quickLinks
        assert(!reopenedHistory.removeHistory(older))
        assert(reopenedHistory.history == [older] && reopenedHistory.quickLinks == shortcuts)
        assert(!reopenedHistory.forgetHistory(of: "example.test"))
        assert(reopenedHistory.history == [older] && reopenedHistory.quickLinks == shortcuts)
        try FileManager.default.removeItem(at: historyFile)
        assert(reopenedHistory.removeHistory(older))
        assert(reopenedHistory.history.isEmpty && reopenedHistory.quickLinks?.count == 1)
        assert(Library(folder: historyFolder, defaults: historyDefaults).history.isEmpty)
        let chromiumFile = folder.appending(path: "Bookmarks")
        let chromiumSource = """
            {"roots":{"bookmark_bar":{"name":"Bookmarks bar","children":[{"name":"Work","children":[
                {"type":"url","name":"Example","url":"https://example.org/","date_added":"11644473605000000"},
                {"type":"folder","name":"Empty","children":[]}
            ]}]}}}
            """
        try Data(chromiumSource.utf8).write(to: chromiumFile)
        let chromium = BookmarkFile.chromiumFile(chromiumFile)!
        let chromiumEntries = chromium.entries
        assert(chromiumEntries.count == 1 && chromiumEntries[0].folderPath == ["Bookmarks bar", "Work"])
        assert(chromiumEntries[0].date.timeIntervalSince1970 == 5)
        assert(chromium.folders.contains(["Bookmarks bar", "Work", "Empty"]))
        let profileBookmarks = BookmarkFile.chromiumProfileFolder(folder)!
        assert(profileBookmarks.entries == chromium.entries && profileBookmarks.folders == chromium.folders)
        assert(BookmarkFile.chromiumProfileFolder(chromiumFile) == nil)
        let linkedProfile = folder.appending(path: "Linked Profile")
        try FileManager.default.createDirectory(at: linkedProfile, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: linkedProfile.appending(path: "Bookmarks"), withDestinationURL: chromiumFile)
        assert(BookmarkFile.chromiumProfileFolder(linkedProfile) == nil)
        let legacy = #"[{"url":"https://legacy.example/","title":"Legacy","date":0,"visits":1}]"#
        try Data(legacy.utf8).write(to: folder.appending(path: "bookmarks.json"))
        let library = Library(folder: folder, defaults: .standard)
        assert(library.bookmarks.count == 1 && library.bookmarks[0].folderPath.isEmpty)
        assert(library.importBookmarks(entries) == 2)
        let original = library.bookmarks[2]
        assert(!library.editBookmark(original, address: "file:///tmp/test", title: "", folder: []))
        assert(!library.editBookmark(original, address: "https://legacy.example/#duplicate", title: "", folder: []))
        assert(library.editBookmark(original, address: "https://edited.example/", title: "Edited", folder: ["Moved", "Subfolder"]))
        let reopened = Library(folder: folder, defaults: .standard)
        assert(reopened.bookmarks[2].folderPath == ["Moved", "Subfolder"])
        assert(reopened.bookmarks[2].url.absoluteString == "https://edited.example/")
        assert(reopened.bookmarks[2].title == "Edited")
        assert(reopened.createBookmarkFolder(named: "Read Later", in: []))
        assert(reopened.createBookmarkFolder(named: "Reading", in: ["Read Later"]))
        assert(!reopened.createBookmarkFolder(named: "Reading", in: ["Read Later"]))
        assert(!reopened.createBookmarkFolder(named: "Orphan", in: ["Missing"]))
        let withEmptyFolder = Library(folder: folder, defaults: .standard)
        assert(withEmptyFolder.bookmarkFolders(in: ["Read Later"]) == ["Reading"])
        assert(!withEmptyFolder.moveBookmarkFolder(["Moved"], to: ["Moved", "Subfolder"], named: "Loop"))
        assert(withEmptyFolder.moveBookmarkFolder(["Moved"], to: ["Read Later"], named: "Projects"))
        assert(withEmptyFolder.bookmarks[2].folderPath == ["Read Later", "Projects", "Subfolder"])
        let exported = BookmarkFile.html(withEmptyFolder.bookmarks, folders: withEmptyFolder.bookmarkCollection.folders)
        assert(BookmarkFile.parse(html: exported).folders.contains(["Read Later", "Reading"]))
        assert(withEmptyFolder.removeBookmarkFolder(["Read Later", "Projects"]))
        assert(withEmptyFolder.bookmarks.count == 2)
        assert(withEmptyFolder.bookmarkFolders(in: ["Read Later"]) == ["Reading"])
        let saved = Library(folder: folder, defaults: .standard)
        let existingBookmarks = saved.bookmarks
        assert(saved.importBookmarks(profileBookmarks.entries, folders: profileBookmarks.folders) == 1)
        assert(saved.importBookmarks(profileBookmarks.entries, folders: profileBookmarks.folders) == 0)
        let reopenedImport = Library(folder: folder, defaults: .standard)
        assert(reopenedImport.bookmarks.count == existingBookmarks.count + 1)
        assert(existingBookmarks.allSatisfy(reopenedImport.bookmarks.contains))
        assert(reopenedImport.bookmarkFolders(in: ["Bookmarks bar", "Work"]) == ["Empty"])
        assert(saved.replaceBookmarks([]))
        assert(saved.bookmarkFolders(in: ["Read Later"]) == ["Reading"])
        assert(saved.replaceBookmarks([], folders: []))
        assert(Library(folder: folder, defaults: .standard).bookmarkFolders(in: []).isEmpty)
        let emoji = String(repeating: "a", count: 119) + "📚"
        assert(Library.Entry.cleanFolder([emoji + "x"]) == [emoji])
        let boundary = String(repeating: "x", count: 119)
        assert(Library.Entry.cleanFolder([boundary + " z"]) == [boundary])
        assert(Library.Entry.cleanFolder(["Cafe\u{301}"]).first?.unicodeScalars.last?.value == 0xE9)
        let unwritable = Library(folder: chromiumFile, defaults: .standard)
        assert(unwritable.importBookmarks(entries) == nil)
        assert(unwritable.bookmarks.isEmpty)
        assert(library.clearHistory())
        library.visited(entries[0].url, title: "Visited", countsAsVisit: true)
        assert(library.clearHistory())
        assert(Library(folder: folder, defaults: .standard).history.isEmpty)
        print("Bookmark folder import, export, editing and legacy persistence passed")
    }
}
