import Foundation
import Observation

final class BookmarkCollection: Codable {
    let entries: [Library.Entry]
    let folders: [[String]]

    init(entries: [Library.Entry] = [], folders: [[String]] = []) {
        self.entries = entries
        var known = Set<[String]>()
        self.folders = (entries.map(\.folderPath) + folders).flatMap { names in
            let path = Library.Entry.cleanFolder(names)
            return path.indices.compactMap { index in
                let ancestor = Array(path[...index])
                return known.insert(ancestor).inserted ? ancestor : nil
            }
        }
    }
}

/// Bookmarks and history, kept on the device only (typed text never leaves it for suggestions).
/// Stored as JSON in Application Support; the Android app keeps the same lists the same way.
@MainActor @Observable
final class Library {
    struct Entry: Codable, Hashable {
        var url: URL
        var title: String
        var date: Date          // added (bookmark) or last visit (history)
        var visits = 1
        var folder: [String]? = nil

        var folderPath: [String] { Self.cleanFolder(folder ?? []) }

        static func cleanFolder(_ names: [String]) -> [String] {
            names.prefix(32).compactMap { name in
                let text = name.components(separatedBy: .newlines).joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .precomposedStringWithCanonicalMapping
                let shortened = String(String.UnicodeScalarView(text.unicodeScalars.prefix(120)))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return shortened.isEmpty ? nil : shortened
            }
        }

        /// Host without "www.", for rows and tiles.
        var site: String { url.host()?.replacing(/^www\./, with: "") ?? url.absoluteString }
    }

    struct Shortcut: Codable, Hashable {
        let entry: Entry
        let fromHistory: Bool
    }

    private(set) var bookmarkCollection: BookmarkCollection
    var bookmarks: [Entry] { bookmarkCollection.entries }
    private(set) var history: [Entry]
    var showsStartPageShortcuts: Bool {
        didSet { defaults.set(showsStartPageShortcuts, forKey: "showsStartPageShortcuts") }
    }
    var quickLinks: [Shortcut]? {
        didSet { defaults.set(quickLinks.flatMap { try? JSONEncoder().encode($0) }, forKey: "quickLinks") }
    }
    private var siteIcons: [String: BrowserImage] = [:]

    nonisolated static let maxHistory = 1000
    @ObservationIgnored private(set) var historyDeletionGeneration = 0
    private let defaults: UserDefaults
    private let bookmarksFile: URL
    private let historyFile: URL

    init(folder: URL, defaults: UserDefaults) {
        self.defaults = defaults
        bookmarksFile = folder.appending(path: "bookmarks.json")
        historyFile = folder.appending(path: "history.json")
        bookmarkCollection = Self.readBookmarks(bookmarksFile)
        history = Self.read(historyFile)
        showsStartPageShortcuts = defaults.object(forKey: "showsStartPageShortcuts") as? Bool ?? true
        if let data = defaults.data(forKey: "quickLinks") {
            quickLinks = (try? JSONDecoder().decode([Shortcut].self, from: data))?.filter { BrowserLink.webURL($0.entry.url) != nil }
        }
    }

    // MARK: Bookmarks

    func bookmarkFolders(in folder: [String]) -> [String] {
        bookmarkCollection.folders.compactMap { path -> String? in
            guard path.count == folder.count + 1, path.starts(with: folder) else { return nil }
            return path.last
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func hasBookmarkFolder(_ path: [String]) -> Bool {
        path.isEmpty || bookmarkCollection.folders.contains(path)
    }

    func createBookmarkFolder(named name: String, in parent: [String]) -> Bool {
        guard let item = Entry.cleanFolder([name]).first, parent.count < 32, hasBookmarkFolder(parent) else { return false }
        let path = parent + [item]
        guard !hasBookmarkFolder(path) else { return false }
        return saveBookmarks(bookmarks, folders: bookmarkCollection.folders + [path])
    }

    func moveBookmarkFolder(_ source: [String], to parent: [String], named name: String) -> Bool {
        guard !source.isEmpty, hasBookmarkFolder(source), hasBookmarkFolder(parent), !parent.starts(with: source),
              let item = Entry.cleanFolder([name]).first else { return false }
        let destination = parent + [item]
        if destination == source { return true }
        guard !hasBookmarkFolder(destination) else { return false }
        func moved(_ path: [String]) -> [String] {
            path.starts(with: source) ? destination + path.dropFirst(source.count) : path
        }
        let folders = bookmarkCollection.folders.map(moved)
        guard folders.allSatisfy({ $0.count <= 32 }) else { return false }
        let entries = bookmarks.map { entry in
            var updated = entry
            if entry.folderPath.starts(with: source) { updated.folder = moved(entry.folderPath) }
            return updated
        }
        return saveBookmarks(entries, folders: folders)
    }

    func removeBookmarkFolder(_ path: [String]) -> Bool {
        guard !path.isEmpty, hasBookmarkFolder(path) else { return false }
        return saveBookmarks(bookmarks.filter { !$0.folderPath.starts(with: path) },
                             folders: bookmarkCollection.folders.filter { !$0.starts(with: path) })
    }

    func isBookmarked(_ url: URL?) -> Bool {
        guard let url else { return false }
        return bookmarks.contains { Self.key($0.url) == Self.key(url) }
    }

    func toggleBookmark(_ url: URL, title: String) {
        var entries = bookmarks
        if isBookmarked(url) {
            entries.removeAll { Self.key($0.url) == Self.key(url) }
        } else {
            entries.insert(Entry(url: url, title: title, date: .now), at: 0)
        }
        saveBookmarks(entries)
    }

    func removeBookmark(_ entry: Entry) {
        saveBookmarks(bookmarks.filter { $0 != entry })
    }

    func editBookmark(_ entry: Entry, address: String, title: String, folder: [String]) -> Bool {
        guard let index = bookmarks.firstIndex(of: entry),
              let url = BrowserLink.address(address),
              !bookmarks.enumerated().contains(where: { $0.offset != index && Self.key($0.element.url) == Self.key(url) })
        else { return false }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = Entry.cleanFolder(folder)
        var updated = entry
        updated.url = url
        updated.title = name.isEmpty ? url.absoluteString : name
        updated.folder = path.isEmpty ? nil : path
        guard entry != updated else { return true }
        var saved = bookmarks
        saved[index] = updated
        return saveBookmarks(saved)
    }

    /// Adds the ones not bookmarked yet, in their order, after the current ones. Returns how many were new.
    @discardableResult
    func importBookmarks(_ found: [Entry], folders: [[String]] = []) -> Int? {
        var known = Set(bookmarks.map { Self.key($0.url) })
        let new = found.filter { BrowserLink.webURL($0.url) != nil && known.insert(Self.key($0.url)).inserted }
        guard !new.isEmpty || !folders.isEmpty else { return 0 }
        return saveBookmarks(bookmarks + new, folders: bookmarkCollection.folders + folders) ? new.count : nil
    }

    /// Called after every bookmark change (the sync listens).
    @ObservationIgnored var changed: () -> Void = {}

    /// The sync's newer copy from another device.
    func replaceBookmarks(_ entries: [Entry], folders: [[String]]? = nil) -> Bool {
        saveBookmarks(entries, folders: folders, notify: false)
    }

    @discardableResult
    private func saveBookmarks(_ entries: [Entry], folders: [[String]]? = nil, notify: Bool = true) -> Bool {
        let snapshot = BookmarkCollection(entries: entries, folders: folders ?? bookmarkCollection.folders)
        guard snapshot.entries != bookmarks || Set(snapshot.folders) != Set(bookmarkCollection.folders) else { return true }
        guard Self.write(snapshot, to: bookmarksFile) else { return false }
        bookmarkCollection = snapshot
        if notify { changed() }
        return true
    }

    // MARK: History

    /// Merges the newest pages within the history limit. Existing addresses keep their own visit data.
    func importHistory(_ entries: [Entry]) -> Int? {
        let existing = Set(history.map { Self.key($0.url) })
        var known = existing
        let additions = entries.sorted { $0.date > $1.date }
            .filter { BrowserLink.webURL($0.url) != nil && known.insert(Self.key($0.url)).inserted }
        guard !additions.isEmpty else { return 0 }
        let merged = Array((history + additions).sorted { $0.date > $1.date }.prefix(Self.maxHistory))
        guard merged != history else { return 0 }
        guard Self.write(merged, to: historyFile) else { return nil }
        history = merged
        return merged.count { !existing.contains(Self.key($0.url)) }
    }

    /// A main-frame web page finished loading, or its title changed afterwards.
    func visited(_ url: URL, title: String?, countsAsVisit: Bool) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        let name = (title?.isEmpty == false ? title : nil) ?? url.host() ?? url.absoluteString
        if let index = history.firstIndex(where: { Self.key($0.url) == Self.key(url) }) {
            var entry = history.remove(at: index)
            entry.title = name
            if countsAsVisit {
                entry.visits += 1
                entry.date = .now
            }
            history.insert(entry, at: 0)
        } else {
            guard countsAsVisit else { return }
            history.insert(Entry(url: url, title: name, date: .now), at: 0)
            if history.count > Self.maxHistory { history.removeLast(history.count - Self.maxHistory) }
        }
        Self.write(history, to: historyFile)
    }

    /// "Forget this site": its pages leave the history (bookmarks stay).
    func forgetHistory(of site: String) {
        historyDeletionGeneration &+= 1
        func matches(_ entry: Entry) -> Bool {
            let host = entry.url.host()?.lowercased() ?? ""
            return host == site || host.hasSuffix("." + site)
        }
        history.removeAll(where: matches)
        quickLinks?.removeAll { $0.fromHistory && matches($0.entry) }
        Self.write(history, to: historyFile)
    }

    func removeHistory(_ entry: Entry) {
        historyDeletionGeneration &+= 1
        history.removeAll { $0 == entry }
        quickLinks?.removeAll { $0.fromHistory && Self.key($0.entry.url) == Self.key(entry.url) }
        Self.write(history, to: historyFile)
    }

    func clearHistory(since cutoff: Date? = nil) -> Bool {
        historyDeletionGeneration &+= 1
        if let cutoff {
            let removed = Set(history.lazy.filter { $0.date >= cutoff }.map { Self.key($0.url) })
            let kept = history.filter { !removed.contains(Self.key($0.url)) }
            guard kept == history || Self.write(kept, to: historyFile) else { return false }
            history = kept
            let retained = Set(kept.map { Self.key($0.url) })
            quickLinks?.removeAll { shortcut in
                guard shortcut.fromHistory else { return false }
                let key = Self.key(shortcut.entry.url)
                return removed.contains(key) || (!retained.contains(key) && shortcut.entry.date >= cutoff)
            }
            return true
        }
        do {
            try FileManager.default.removeItem(at: historyFile)
        } catch let error as NSError {
            guard error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError else { return false }
        }
        history = []
        quickLinks?.removeAll(where: \.fromHistory)
        siteIcons = [:]
        return true
    }

    // MARK: Suggestions and start page

    /// Up to `limit` matches for typed text: bookmarks first, then history by visits, then by recency.
    func suggestions(for text: String, limit: Int = 6) -> [Entry] {
        let needle = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return [] }
        let matches = { (entry: Entry) in
            entry.title.lowercased().contains(needle) || Self.bare(entry.url).contains(needle)
        }
        let marked = bookmarks.filter(matches)
        let seen = Set(marked.map { Self.key($0.url) })
        let visited = history.filter { matches($0) && !seen.contains(Self.key($0.url)) }
            .sorted { ($0.visits, $0.date) > ($1.visits, $1.date) }
        return Array((marked + visited).prefix(limit))
    }

    /// Start page tiles: bookmarks, or the most visited pages when there are none.
    var favourites: (entries: [Entry], areBookmarks: Bool) {
        if !bookmarks.isEmpty { return (Array(bookmarks.prefix(8)), true) }
        return (Array(history.sorted { ($0.visits, $0.date) > ($1.visits, $1.date) }.prefix(8)), false)
    }

    var startPageShortcuts: [Shortcut] {
        if let quickLinks { return quickLinks }
        let favourites = favourites
        return favourites.entries.map { Shortcut(entry: $0, fromHistory: !favourites.areBookmarks) }
    }

    func icon(for url: URL?) -> BrowserImage? {
        url.flatMap(Self.origin).flatMap { siteIcons[$0] }
    }

    func setIcon(_ icon: BrowserImage, for url: URL) {
        guard let origin = Self.origin(url) else { return }
        if siteIcons.count >= 128 { siteIcons.removeAll(keepingCapacity: true) }
        siteIcons[origin] = icon
    }

    private static func origin(_ url: URL) -> String? {
        guard let scheme = url.scheme, let host = url.host else { return nil }
        return "\(scheme)://\(host):\(url.port ?? (scheme == "https" ? 443 : 80))"
    }

    // MARK: Files

    /// The same page with or without its #fragment counts once.
    nonisolated static func key(_ url: URL) -> String {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.fragment = nil
        return parts?.string ?? url.absoluteString
    }

    /// "example.com/path" from "https://www.example.com/path", for matching what people type.
    nonisolated static func bare(_ url: URL) -> String {
        url.absoluteString.lowercased()
            .replacing(/^https?:\/\//, with: "")
            .replacing(/^[^\/@]*@/, with: "")   // https://google.com@evil.com is evil.com
            .replacing(/^www\./, with: "")
    }

    private static func read(_ file: URL) -> [Entry] {
        (try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: file))) ?? []
    }

    private static func readBookmarks(_ file: URL) -> BookmarkCollection {
        guard let data = try? Data(contentsOf: file) else { return BookmarkCollection() }
        let decoder = JSONDecoder()
        if let snapshot = try? decoder.decode(BookmarkCollection.self, from: data) {
            return BookmarkCollection(entries: snapshot.entries, folders: snapshot.folders)
        }
        return BookmarkCollection(entries: (try? decoder.decode([Entry].self, from: data)) ?? [])
    }

    @discardableResult
    private static func write(_ entries: some Encodable, to file: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: file, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
