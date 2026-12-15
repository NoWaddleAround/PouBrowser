import AppKit
import Foundation

typealias BrowserImage = NSImage

@main struct TestMacAddressSuggestions {
    @MainActor static func main() throws {
        let id = UUID().uuidString
        let defaults = UserDefaults(suiteName: id)!
        let folder = FileManager.default.temporaryDirectory.appending(path: id)
        let library = Library(folder: folder, defaults: defaults)
        defer { try? FileManager.default.removeItem(at: folder) }
        let profileBookmark = URL(string: "https://example.test/guide")!
        let mostVisited = URL(string: "https://garden.test/CaseSensitive")!
        let open = URL(string: "https://gallery.test/")!
        library.toggleBookmark(profileBookmark, title: "Garden guide")
        for _ in 0..<4 { library.visited(mostVisited, title: "Garden", countsAsVisit: true) }
        let tab = Library.Entry(url: open, title: "Gallery", date: .now)
        let link = Library.Entry(url: URL(string: "https://www.example.test/Art?day=1#top")!, title: "Guide", date: .now)
        assert(link.matchesLibrarySearch("https://www.example.test/art?day=1#top"))
        assert(link.matchesLibrarySearch("www.example.test/art"))
        assert(link.matchesLibrarySearch("example.test/art"))
        assert(!link.matchesLibrarySearch("http://www.example.test"))
        let userInfo = Library.Entry(url: URL(string: "https://alias@example.test/")!, title: "Test", date: .now)
        assert(!userInfo.matchesLibrarySearch("alias"))
        let suggestions = library.macSuggestions(for: "ga", tabs: [tab])
        assert(suggestions.map(\.url) == [mostVisited, open, profileBookmark])
        assert(Library.macAddressCompletion(for: "gar", url: mostVisited) == "garden.test/CaseSensitive")
        assert(Library.macAddressCompletion(for: "gar", url: profileBookmark) == nil)
        assert(Library.macAddressCompletion(for: "garden.test/ca", url: mostVisited) == nil)
        assert(Library.macAddressCompletion(for: "gar", url: URL(string: "https://garden.test/?token=sample")!) == nil)
        let withQuery = Library.Entry(url: URL(string: "https://garden.test/?token=sample")!, title: "Garden", date: .now)
        assert(Library.macAddressCompletion(for: "gar", entries: [withQuery] + suggestions)?.url == mostVisited)
        let firstRoute = Library.Entry(url: URL(string: "https://garden.test/#/inbox")!, title: "Inbox", date: .now)
        let secondRoute = Library.Entry(url: URL(string: "https://garden.test/#/settings")!, title: "Settings", date: .now)
        assert(library.macSuggestions(for: "garden", tabs: [firstRoute, secondRoute]).contains(secondRoute))
        assert(library.macSuggestions(for: " ", tabs: [tab]).isEmpty)
        assert(library.macSuggestions(for: "ga", tabs: [tab, tab]).count == 3)

        let first = URL(string: "https://example.test/guide#first")!
        let last = URL(string: "https://example.test/guide#last")!
        library.visited(first, title: "Guide", countsAsVisit: true)
        let firstVisit = library.history[0].date
        library.visited(open, title: "Gallery", countsAsVisit: true)
        library.visited(first, title: "Updated guide", countsAsVisit: false)
        assert(library.history[0].url == open)
        assert(library.history[1].title == "Updated guide" && library.history[1].date == firstVisit)
        library.visited(last, title: "Guide", countsAsVisit: true)
        let reopened = Library(folder: folder, defaults: defaults)
        assert(reopened.history.map(\.url) == [last, open, mostVisited])
        assert(reopened.history[0].visits == 2)

        let history = (0..<1_000).map { index in
            Library.Entry(url: URL(string: "https://garden\(index).test/article")!,
                          title: "Garden \(index)", date: .now, visits: index + 1)
        }
        try JSONEncoder().encode(history).write(to: folder.appending(path: "history.json"))
        let largeLibrary = Library(folder: folder, defaults: defaults)
        assert(largeLibrary.history.count == 1_000)
        let start = ContinuousClock.now
        let ranked = largeLibrary.macSuggestions(for: "gar", tabs: [])
        let duration = start.duration(to: .now)
        assert(ranked.first?.url == history.last?.url && ranked.count == 6)

        // Filter prefixes (% tabs, * bookmarks, ^ history)
        assert(library.macSuggestions(for: "% ga", tabs: [tab]).map(\.url) == [open])
        assert(library.macSuggestions(for: "* ga", tabs: [tab]).map(\.url) == [profileBookmark])
        assert(library.macSuggestions(for: "^ ga", tabs: [tab]).map(\.url) == [mostVisited, open])

        // Adaptive Input History boosts chosen URL for that prefix and clears with history
        let chosen = URL(string: "https://garden0.test/article")!
        largeLibrary.recordInputChoice(prefix: "gar", url: chosen)
        assert(largeLibrary.macSuggestions(for: "gar", tabs: []).first?.url == chosen)
        assert(largeLibrary.clearHistory())
        assert(largeLibrary.macSuggestions(for: "^ gar", tabs: []).isEmpty)

        // Pure-Swift local calculator
        assert(MacAddressCalculator.evaluate("2 + 3 * 4") == "14")
        assert(MacAddressCalculator.evaluate("(2 + 3) * 4") == "20")
        assert(MacAddressCalculator.evaluate("200 * 15%") == "30")
        assert(MacAddressCalculator.evaluate("1,5 + 2,25") == "3,75")
        assert(MacAddressCalculator.evaluate("2 ^ 8") == "256")
        assert(MacAddressCalculator.evaluate("10 / 0") == nil)
        assert(MacAddressCalculator.evaluate("12345") == nil)
        assert(MacAddressCalculator.evaluate("127.0.0.1") == nil)

        print("Mac address ranking, tab deduplication and completion passed")
        print("Ranking 1,000 history entries took \(duration)")
    }
}
