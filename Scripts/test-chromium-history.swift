import AppKit
import Foundation
import SQLite3

typealias BrowserImage = NSImage

@main
struct TestChromiumHistory {
    @MainActor static func main() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = folder.appending(path: "History")
        try createDatabase(history, """
            PRAGMA journal_mode=WAL;
            CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER,
                               last_visit_time INTEGER, hidden INTEGER);
            INSERT INTO urls VALUES
              (1, 'https://example.org/article#section', 'A title 👩‍💻', 7, 13348540800000000, 0),
              (2, 'https://example.org/article', 'Duplicate', 33, 13348540799000000, 0),
              (3, 'https://hidden.example/', 'Hidden', 1, 13348540800000000, 1),
              (4, 'file:///local', 'Local', 1, 13348540800000000, 0),
              (5, 'https://name:secret@example.net/', 'Credentials', 1, 13348540800000000, 0),
              (6, 'https://absent.example/', 'No visit', 0, 13348540800000000, 0),
              (7, 'https://future.example/', 'Future', 1, 9223372036854775807, 0);
            """)
        let original = try Data(contentsOf: history)
        let found = try ChromiumHistory.read(history)
        let fromProfile = try ChromiumHistory.read(profileFolder: folder)
        assert(fromProfile == found)
        assert(found.count == 1 && found.first?.visits == 7 && found.first?.title == "A title 👩‍💻")
        assert(found.first?.date.timeIntervalSince1970 == 1704067200)
        let library = Library(folder: folder, defaults: .standard)
        let local = URL(string: "https://local.example/")!
        library.visited(local, title: "Current", countsAsVisit: true)
        let earlier = Library.Entry(url: local, title: "Imported duplicate", date: found[0].date, visits: 50)
        assert(library.importHistory([earlier]) == 0 && library.history.first?.visits == 1)
        assert(library.importHistory(found) == 1)
        assert(library.importHistory(found) == 0)
        assert(library.history.first?.url == local)
        assert(library.history.last?.url.absoluteString == "https://example.org/article")
        assert(library.history.last?.visits == 7)
        assert(Library(folder: folder, defaults: .standard).history == library.history)
        let unchanged = try Data(contentsOf: history)
        assert(unchanged == original)

        let excluded = folder.appending(path: "LargeHistory")
        try createDatabase(excluded, """
            CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER,
                               last_visit_time INTEGER, hidden INTEGER);
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i < 5100)
            INSERT INTO urls SELECT i, 'https://excluded.example/' || i, 'Page', 1, 13348540800000000, 0 FROM n;
            INSERT INTO urls VALUES (5101, 'https://allowed.example/', '\(String(repeating: "A", count: 300))', 1, 13348540799000000, 0);
            """)
        let filtered = try ChromiumHistory.read(excluded) { $0.host == "allowed.example" }
        assert(filtered.map(\.title) == [String(repeating: "A", count: 300)])

        let view = folder.appending(path: "View")
        try createDatabase(view, """
            CREATE VIEW urls AS SELECT 'https://unexpected.example/' AS url, 'View' AS title,
              1 AS visit_count, 13348540800000000 AS last_visit_time, 0 AS hidden;
            """)
        assert((try? ChromiumHistory.read(view)) == nil)
        let unwritable = Library(folder: history, defaults: .standard)
        assert(unwritable.importHistory(found) == nil && unwritable.history.isEmpty)
        let secondProfile = Library(folder: folder.appending(path: "second-profile"), defaults: .standard)
        let many = (0...1000).map { index in
            Library.Entry(url: URL(string: "https://archive.example/\(index)")!, title: "Page \(index)",
                          date: Date(timeIntervalSince1970: Double(index)))
        }
        assert(secondProfile.importHistory(many) == 1000)
        assert(secondProfile.history.first?.title == "Page 1000" && secondProfile.history.last?.title == "Page 1")
        assert(library.history.count == 2)
        let version = library.historyDeletionGeneration
        library.forgetHistory(of: "example.org")
        assert(library.historyDeletionGeneration != version && library.history.count == 1)
        print("Chromium history preserved visit dates and counts, merged once, and left the selected file intact")
    }

    private static func createDatabase(_ url: URL, _ sql: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(url.path, &db) == SQLITE_OK, sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
