import Foundation
import Observation
#if os(macOS)
import AppKit
#endif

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

        func matchesLibrarySearch(_ needle: String) -> Bool {
            #if os(macOS)
            if BrowserLink.webURL(url) != nil, url.absoluteString.lowercased().contains(needle) { return true }
            #endif
            return title.lowercased().contains(needle) || Library.bare(url).contains(needle)
                || folderPath.contains { $0.lowercased().contains(needle) }
        }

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
    #if os(macOS)
    private struct StoredIcon: Codable {
        let png: Data
        let date: Date
    }

    private struct InputChoice: Codable {
        var useCount: Double
        var lastDay: Int
    }

    private let iconsFile: URL
    private let inputHistoryFile: URL
    private var storedIcons: [String: StoredIcon] = [:]
    @ObservationIgnored private var decodedIcons: [String: BrowserImage] = [:]
    @ObservationIgnored private var darkIconOrigins = Set<String>()
    @ObservationIgnored private var inputChoices: [String: [String: InputChoice]] = [:]
    #else
    private var siteIcons: [String: BrowserImage] = [:]
    #endif

    nonisolated static let maxHistory = 1000
    @ObservationIgnored private(set) var historyDeletionGeneration = 0
    private let defaults: UserDefaults
    private let bookmarksFile: URL
    private let historyFile: URL

    init(folder: URL, defaults: UserDefaults) {
        self.defaults = defaults
        bookmarksFile = folder.appending(path: "bookmarks.json")
        historyFile = folder.appending(path: "history.json")
        #if os(macOS)
        iconsFile = folder.appending(path: "site-icons.json")
        inputHistoryFile = folder.appending(path: "input-history.json")
        if let data = try? Data(contentsOf: iconsFile), data.count <= 8_000_000 {
            storedIcons = (try? JSONDecoder().decode([String: StoredIcon].self, from: data)) ?? [:]
        }
        if let data = try? Data(contentsOf: inputHistoryFile), data.count <= 1_000_000 {
            inputChoices = (try? JSONDecoder().decode([String: [String: InputChoice]].self, from: data)) ?? [:]
        }
        #endif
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
        let key = Self.key(url)
        if let index = history.firstIndex(where: { Self.key($0.url) == key }) {
            #if os(macOS)
            if !countsAsVisit && history[index].title == name { return }
            #endif
            var entry = history.remove(at: index)
            entry.title = name
            if countsAsVisit {
                #if os(macOS)
                entry.url = url
                #endif
                entry.visits += 1
                entry.date = .now
            }
            #if os(macOS)
            history.insert(entry, at: countsAsVisit ? 0 : index)
            #else
            history.insert(entry, at: 0)
            #endif
        } else {
            guard countsAsVisit else { return }
            history.insert(Entry(url: url, title: name, date: .now), at: 0)
            if history.count > Self.maxHistory { history.removeLast(history.count - Self.maxHistory) }
        }
        Self.write(history, to: historyFile)
    }

    /// "Forget this site": its pages leave the history (bookmarks stay).
    @discardableResult
    func forgetHistory(of site: String) -> Bool {
        historyDeletionGeneration &+= 1
        func matches(_ entry: Entry) -> Bool {
            let host = entry.url.host()?.lowercased() ?? ""
            return host == site || host.hasSuffix("." + site)
        }
        #if os(macOS)
        guard removeIcons(where: { origin, _ in
            guard let host = URL(string: origin)?.host?.lowercased() else { return true }
            return host == site || host.hasSuffix("." + site)
        }) else { return false }
        let saved = saveHistory(history.filter { !matches($0) }, removingShortcuts: matches)
        if saved {
            pruneInputChoices { url in
                let host = url.host()?.lowercased() ?? ""
                return host == site || host.hasSuffix("." + site)
            }
        }
        return saved
        #else
        history.removeAll(where: matches)
        quickLinks?.removeAll { $0.fromHistory && matches($0.entry) }
        return Self.write(history, to: historyFile)
        #endif
    }

    #if os(macOS)
    private func saveHistory(_ kept: [Entry], removingShortcuts matches: (Entry) -> Bool) -> Bool {
        guard Self.write(kept, to: historyFile) else { return false }
        history = kept
        quickLinks?.removeAll { $0.fromHistory && matches($0.entry) }
        return true
    }
    #endif

    @discardableResult
    func removeHistory(_ entry: Entry) -> Bool {
        historyDeletionGeneration &+= 1
        #if os(macOS)
        if let origin = Self.origin(entry.url), !history.contains(where: { $0 != entry && Self.origin($0.url) == origin }) {
            guard removeIcons(where: { key, _ in key == origin }) else { return false }
        }
        let key = Self.key(entry.url)
        let saved = saveHistory(history.filter { $0 != entry }) { Self.key($0.url) == key }
        if saved { pruneInputChoices { Self.key($0) == key } }
        return saved
        #else
        history.removeAll { $0 == entry }
        quickLinks?.removeAll { $0.fromHistory && Self.key($0.entry.url) == Self.key(entry.url) }
        return Self.write(history, to: historyFile)
        #endif
    }

    func clearHistory(since cutoff: Date? = nil) -> Bool {
        historyDeletionGeneration &+= 1
        if let cutoff {
            let removed = Set(history.lazy.filter { $0.date >= cutoff }.map { Self.key($0.url) })
            let kept = history.filter { !removed.contains(Self.key($0.url)) }
            #if os(macOS)
            let removedOrigins = Set(history.lazy.filter { $0.date >= cutoff }.compactMap { Self.origin($0.url) })
            guard removeIcons(where: { origin, icon in icon.date >= cutoff || removedOrigins.contains(origin) }) else { return false }
            #endif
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
        #if os(macOS)
        guard deleteIconFile() else { return false }
        storedIcons = [:]
        decodedIcons = [:]
        darkIconOrigins.removeAll()
        inputChoices = [:]
        try? FileManager.default.removeItem(at: inputHistoryFile)
        #endif
        do {
            try FileManager.default.removeItem(at: historyFile)
        } catch let error as NSError {
            guard error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError else { return false }
        }
        history = []
        quickLinks?.removeAll(where: \.fromHistory)
        #if !os(macOS)
        siteIcons = [:]
        #endif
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

    #if os(macOS)
    private static func currentDay() -> Int {
        Int(Date.now.timeIntervalSince1970 / 86_400)
    }

    func recordInputChoice(prefix raw: String, url: URL) {
        let prefix = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard prefix.count >= 2, BrowserLink.webURL(url) != nil else { return }
        let today = Self.currentDay()
        let key = Self.key(url)
        var bucket = inputChoices[prefix] ?? [:]
        // Decay existing entries for this prefix and prune stale ones (< 0.1).
        for (existingKey, choice) in bucket {
            let elapsed = max(0, today - choice.lastDay)
            let decayed = choice.useCount * pow(0.975, Double(elapsed))
            if decayed < 0.1 {
                bucket.removeValue(forKey: existingKey)
            } else {
                bucket[existingKey] = InputChoice(useCount: decayed, lastDay: today)
            }
        }
        let previous = bucket[key]?.useCount ?? 0
        bucket[key] = InputChoice(useCount: min(10, previous * 0.9 + 1), lastDay: today)
        if bucket.count > 5 {
            let kept = bucket.sorted { $0.value.useCount > $1.value.useCount }.prefix(5)
            bucket = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        inputChoices[prefix] = bucket
        if inputChoices.count > 200,
           let oldest = inputChoices.min(by: {
               ($0.value.values.map(\.lastDay).max() ?? 0) < ($1.value.values.map(\.lastDay).max() ?? 0)
           })?.key {
            inputChoices.removeValue(forKey: oldest)
        }
        _ = Self.write(inputChoices, to: inputHistoryFile)
    }

    private func adaptiveScore(for prefix: String, url: URL, today: Int) -> Double {
        let key = Self.key(url)
        var best = 0.0
        if let exact = inputChoices[prefix]?[key] {
            let decayed = exact.useCount * pow(0.975, Double(max(0, today - exact.lastDay)))
            if decayed >= 0.1 { best = max(best, decayed * 2.0) }
        }
        for (storedPrefix, bucket) in inputChoices where storedPrefix != prefix && storedPrefix.hasPrefix(prefix) {
            if let choice = bucket[key] {
                let decayed = choice.useCount * pow(0.975, Double(max(0, today - choice.lastDay)))
                if decayed >= 0.1 { best = max(best, decayed) }
            }
        }
        return best
    }

    private func pruneInputChoices(where predicate: (URL) -> Bool) {
        var changed = false
        for (prefix, var bucket) in inputChoices {
            for urlKey in Array(bucket.keys) {
                if let url = URL(string: urlKey), predicate(url) {
                    bucket.removeValue(forKey: urlKey)
                    changed = true
                }
            }
            if bucket.isEmpty { inputChoices.removeValue(forKey: prefix) } else { inputChoices[prefix] = bucket }
        }
        if changed { _ = Self.write(inputChoices, to: inputHistoryFile) }
    }

    func macSuggestions(for text: String, tabs: [Entry], limit: Int = 6) -> [Entry] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let pool: [Entry]
        let rawQuery: String
        if trimmed.hasPrefix("% ") {
            pool = tabs
            rawQuery = String(trimmed.dropFirst(2))
        } else if trimmed.hasPrefix("* ") {
            pool = bookmarks
            rawQuery = String(trimmed.dropFirst(2))
        } else if trimmed.hasPrefix("^ ") {
            pool = history
            rawQuery = String(trimmed.dropFirst(2))
        } else {
            pool = history + tabs + bookmarks
            rawQuery = trimmed
        }

        let needle = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else {
            // Bare filter prefix ("% ", "* ", "^ ") shows the top entries from that pool.
            if trimmed.count >= 2 && ["%", "*", "^"].contains(String(trimmed.prefix(1))) {
                var seen = Set<URL>()
                return Array(pool.filter { seen.insert($0.url).inserted }.prefix(limit))
            }
            return []
        }

        let now = Date.now
        let today = Self.currentDay()
        // Mozilla Frecency 30-day half-life: ln(2) / 30.
        let lambda = 0.023104906018664844

        var matches: [(entry: Entry, relevance: Int, adaptive: Double, frecency: Double)] = []
        for entry in pool {
            let raw = entry.url.absoluteString
            let address = Self.macAddressText(raw.lowercased(), matching: needle)
            let title = entry.title.lowercased()
            let relevance: Int
            if address == needle { relevance = 4 }
            else if address.hasPrefix(needle) { relevance = 3 }
            else if title.hasPrefix(needle) { relevance = 2 }
            else if address.contains(needle) || title.contains(needle) { relevance = 1 }
            else { continue }
            let ageDays = max(0.0, now.timeIntervalSince(entry.date) / 86_400)
            let frecency = Double(max(1, entry.visits)) * exp(-lambda * ageDays)
            let adaptive = adaptiveScore(for: needle, url: entry.url, today: today)
            matches.append((entry, relevance, adaptive, frecency))
        }
        let ranked = matches.sorted {
            if $0.relevance != $1.relevance { return $0.relevance > $1.relevance }
            if $0.adaptive != $1.adaptive { return $0.adaptive > $1.adaptive }
            if $0.frecency != $1.frecency { return $0.frecency > $1.frecency }
            return $0.entry.date > $1.entry.date
        }
        var seen = Set<URL>()
        return Array(ranked.map(\.entry).filter { seen.insert($0.url).inserted }.prefix(limit))
    }

    static func macAddressCompletion(for text: String, entries: [Entry]) -> (display: String, url: URL)? {
        for entry in entries {
            if let display = macAddressCompletion(for: text, url: entry.url) { return (display, entry.url) }
        }
        return nil
    }

    static func macAddressCompletion(for text: String, url: URL) -> String? {
        guard !text.isEmpty, url.query == nil, url.fragment == nil, !BrowserLink.isSignInPath(url.path),
              BrowserLink.webURL(url) != nil else { return nil }
        let display = macAddressText(url.absoluteString, matching: text.lowercased())
        let prefix = display.prefix(text.count)
        guard display.count > text.count else { return nil }
        if text.replacing(/^[^:]+:\/\//, with: "").contains("/") {
            guard prefix == text else { return nil }
        } else {
            guard prefix.lowercased() == text.lowercased() else { return nil }
        }
        return text + display.dropFirst(text.count)
    }

    private static func macAddressText(_ raw: String, matching text: String) -> String {
        if text.hasPrefix("http:") || text.hasPrefix("https:") { return raw }
        let address = raw.dropFirst(raw.hasPrefix("https://") ? 8 : raw.hasPrefix("http://") ? 7 : 0)
        return String(!text.hasPrefix("www.") && address.hasPrefix("www.") ? address.dropFirst(4) : address)
    }
    #endif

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
        #if os(macOS)
        guard let origin = url.flatMap(Self.origin) else { return nil }
        if let cached = decodedIcons[origin] { return cached }
        guard let stored = storedIcons[origin], let image = NSImage(data: stored.png) else { return nil }
        decodedIcons[origin] = image
        if Self.isDarkImage(image) { darkIconOrigins.insert(origin) } else { darkIconOrigins.remove(origin) }
        return image
        #else
        url.flatMap(Self.origin).flatMap { siteIcons[$0] }
        #endif
    }

    #if os(macOS)
    func isDarkIcon(for url: URL?) -> Bool {
        guard let origin = url.flatMap(Self.origin) else { return false }
        if decodedIcons[origin] == nil { _ = icon(for: url) }
        return darkIconOrigins.contains(origin)
    }

    private static func isDarkImage(_ image: NSImage) -> Bool {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              cg.width > 0, cg.height > 0 else { return false }
        let size = 16
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        guard let ctx = CGContext(
            data: &pixels, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: size, height: size))
        var totalLum = 0.0
        var count = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Double(pixels[i + 3]) / 255.0
            guard a > 0.5 else { continue }
            let r = min(1.0, Double(pixels[i]) / 255.0 / a)
            let g = min(1.0, Double(pixels[i + 1]) / 255.0 / a)
            let b = min(1.0, Double(pixels[i + 2]) / 255.0 / a)
            totalLum += 0.2126 * r + 0.7152 * g + 0.0722 * b
            count += 1
        }
        return count > 0 && (totalLum / Double(count)) < 0.22
    }
    #endif

    func setIcon(_ icon: BrowserImage, for url: URL) {
        guard let origin = Self.origin(url) else { return }
        #if os(macOS)
        guard let image = icon.cgImage(forProposedRect: nil, context: nil, hints: nil),
              (1...64).contains(image.width), (1...64).contains(image.height),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
              png.count <= 20_000 else { return }
        if storedIcons[origin] == nil, storedIcons.count >= 256,
           let oldest = storedIcons.min(by: { $0.value.date < $1.value.date })?.key {
            storedIcons.removeValue(forKey: oldest)
            decodedIcons.removeValue(forKey: oldest)
            darkIconOrigins.remove(oldest)
        }
        storedIcons[origin] = StoredIcon(png: png, date: .now)
        let decoded = NSImage(data: png) ?? icon
        decodedIcons[origin] = decoded
        if Self.isDarkImage(decoded) { darkIconOrigins.insert(origin) } else { darkIconOrigins.remove(origin) }
        Self.write(storedIcons, to: iconsFile)
        #else
        if siteIcons.count >= 128 { siteIcons.removeAll(keepingCapacity: true) }
        siteIcons[origin] = icon
        #endif
    }

    private static func origin(_ url: URL) -> String? {
        #if os(macOS)
        guard BrowserLink.webURL(url) != nil,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased() else { return nil }
        parts.scheme = scheme
        parts.host = host
        parts.port = parts.port ?? (scheme == "https" ? 443 : 80)
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        return parts.string
        #else
        guard let scheme = url.scheme, let host = url.host else { return nil }
        return "\(scheme)://\(host):\(url.port ?? (scheme == "https" ? 443 : 80))"
        #endif
    }

    #if os(macOS)
    private func removeIcons(where matches: (String, StoredIcon) -> Bool) -> Bool {
        let kept = storedIcons.filter { !matches($0.key, $0.value) }
        if kept.count == storedIcons.count { return true }
        if Self.write(kept, to: iconsFile) {
            storedIcons = kept
            decodedIcons = decodedIcons.filter { kept[$0.key] != nil }
            return true
        }
        guard deleteIconFile() else { return false }
        storedIcons = [:]
        decodedIcons = [:]
        return true
    }

    private func deleteIconFile() -> Bool {
        do {
            try FileManager.default.removeItem(at: iconsFile)
            return true
        } catch let error as NSError {
            return error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError
        }
    }
    #endif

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

#if os(macOS)
/// Pure-Swift local arithmetic evaluator for the macOS address bar (no NSExpression, no network).
enum MacAddressCalculator {
    static func evaluate(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 120 else { return nil }
        let usesComma = trimmed.contains(",")
        let normalized = trimmed
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: ",", with: ".")
        var parser = Parser(Array(normalized))
        guard let (value, hasOperator) = parser.parseExpression(), hasOperator, parser.isAtEnd,
              value.isFinite, abs(value) < 1e15 else { return nil }
        return format(value, usesComma: usesComma)
    }

    private static func format(_ value: Double, usesComma: Bool) -> String {
        let rounded = (value * 1_000_000).rounded() / 1_000_000
        if rounded == rounded.rounded(.towardZero) && abs(rounded) < 1e12 {
            return String(Int64(rounded))
        }
        var text = String(format: "%.6f", rounded)
        while text.last == "0" { text.removeLast() }
        if text.last == "." { text.removeLast() }
        if usesComma || Locale.current.decimalSeparator == "," {
            text = text.replacingOccurrences(of: ".", with: ",")
        }
        return text
    }

    private struct Parser {
        let chars: [Character]
        var index = 0
        var hasOperator = false

        init(_ chars: [Character]) { self.chars = chars }
        var isAtEnd: Bool {
            var i = index
            while i < chars.count && chars[i].isWhitespace { i += 1 }
            return i == chars.count
        }

        private mutating func skipSpaces() {
            while index < chars.count && chars[index].isWhitespace { index += 1 }
        }

        private mutating func peek() -> Character? {
            skipSpaces()
            return index < chars.count ? chars[index] : nil
        }

        mutating func parseExpression() -> (Double, Bool)? {
            guard let value = parseAdditive() else { return nil }
            return (value, hasOperator)
        }

        private mutating func parseAdditive() -> Double? {
            guard var left = parseMultiplicative() else { return nil }
            while let ch = peek(), ch == "+" || ch == "-" {
                index += 1
                hasOperator = true
                guard let right = parseMultiplicative() else { return nil }
                left = ch == "+" ? left + right : left - right
            }
            return left
        }

        private mutating func parseMultiplicative() -> Double? {
            guard var left = parsePower() else { return nil }
            while let ch = peek(), ch == "*" || ch == "/" {
                index += 1
                hasOperator = true
                guard let right = parsePower() else { return nil }
                if ch == "/" {
                    guard right != 0 else { return nil }
                    left /= right
                } else {
                    left *= right
                }
            }
            return left
        }

        private mutating func parsePower() -> Double? {
            guard var base = parseUnary() else { return nil }
            if peek() == "^" {
                index += 1
                hasOperator = true
                guard let exponent = parsePower() else { return nil }
                base = pow(base, exponent)
            }
            return base
        }

        private mutating func parseUnary() -> Double? {
            if peek() == "-" {
                index += 1
                guard let value = parseUnary() else { return nil }
                return -value
            }
            if peek() == "+" {
                index += 1
                return parseUnary()
            }
            return parsePostfix()
        }

        private mutating func parsePostfix() -> Double? {
            guard var value = parsePrimary() else { return nil }
            while peek() == "%" {
                index += 1
                hasOperator = true
                value /= 100.0
            }
            return value
        }

        private mutating func parsePrimary() -> Double? {
            if peek() == "(" {
                index += 1
                guard let inner = parseAdditive(), peek() == ")" else { return nil }
                index += 1
                return inner
            }
            skipSpaces()
            let start = index
            var sawDot = false
            var sawDigit = false
            while index < chars.count {
                let c = chars[index]
                if c.isNumber {
                    sawDigit = true
                    index += 1
                } else if c == "." && !sawDot {
                    sawDot = true
                    index += 1
                } else {
                    break
                }
            }
            guard sawDigit else { return nil }
            return Double(String(chars[start..<index]))
        }
    }
}
#endif
