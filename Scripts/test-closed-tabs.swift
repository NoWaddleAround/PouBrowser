import Foundation

@main
struct TestClosedTabs {
    @MainActor static func main() throws {
        let suite = "PouBrowser.ClosedTabs.Tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let closed = ClosedTabs(defaults: defaults)
        let group = BrowserTabGroup(id: UUID(), name: "Work", collapsed: true)
        let window = UUID()
        var work = ClosedTab(url: URL(string: "https://example.test/work?utm_source=search"), title: "Work", scroll: 42,
                             group: group, pinnedIndex: nil, windowID: window, cleansAddress: false)
        #if os(macOS)
        work.navigation = ("synthetic WebKit state", 3)
        #endif
        let pinned = ClosedTab(url: URL(string: "https://example.test/pinned"), title: "Pinned", scroll: 0, group: nil, pinnedIndex: 0, windowID: nil)
        closed.record(work, isPrivate: false, isPopup: false)
        closed.record(pinned, isPrivate: true, isPopup: false)
        closed.record(pinned, isPrivate: false, isPopup: true)
        closed.record(pinned, isPrivate: false, isPopup: false)
        let restored = ClosedTabs(defaults: defaults)
        assert(restored.entries.map(\.label) == ["Work", "Pinned"])
        #if os(macOS)
        assert(closed.entries.first?.navigation?.historyGeneration == 3)
        assert(restored.entries.allSatisfy { $0.navigation == nil })
        closed.remove { _ in false }
        assert(closed.entries.allSatisfy { $0.navigation == nil })
        #endif
        let otherSuite = suite + ".OtherProfile"
        let otherProfile = UserDefaults(suiteName: otherSuite)!
        defer { otherProfile.removePersistentDomain(forName: otherSuite) }
        assert(ClosedTabs(defaults: otherProfile).entries.isEmpty)
        let entry = restored.take(id: work.id)
        assert(entry?.windowID == window && entry?.group?.name == "Work" && entry?.scroll == 42)
        assert(entry?.cleansAddress == false && entry?.url == work.url)
        assert(restored.take(id: work.id) == nil)
        assert(restored.take()?.pinnedIndex == 0)
        assert(ClosedTabs(defaults: defaults).entries.isEmpty)
        for index in 0..<12 {
            let entry = ClosedTab(url: URL(string: "https://example.test/\(index)"), title: "Page \(index)",
                                 scroll: 0, group: nil, pinnedIndex: nil, windowID: nil)
            restored.record(entry, isPrivate: false, isPopup: false)
        }
        let unsafe = ClosedTab(url: URL(string: "file:///outside-profile"), title: "File", scroll: 0,
                               group: nil, pinnedIndex: nil, windowID: nil)
        restored.record(unsafe, isPrivate: false, isPopup: false)
        let capped = ClosedTabs(defaults: defaults)
        assert(capped.entries.count == 10 && capped.entries.first?.label == "Page 2" && capped.entries.last?.label == "Page 11")
        capped.remove { $0.url?.host() == "example.test" }
        assert(ClosedTabs(defaults: defaults).entries.isEmpty)
        capped.record(work, isPrivate: false, isPopup: false)
        let transferred = BrowserTabGroup(id: UUID(), name: "Work")
        capped.transferGroup(group.id, from: window, to: nil, as: transferred)
        let moved = ClosedTabs(defaults: defaults).entries.first
        assert(moved?.group?.id == transferred.id && moved?.windowID == nil)
        capped.clear()
        assert(ClosedTabs(defaults: defaults).entries.isEmpty)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cutoff = HistoryRange.hour.cutoff(at: now)!
        let old = ClosedTab(url: URL(string: "https://example.test/older"), title: "Older", scroll: 0,
                            group: nil, pinnedIndex: nil, windowID: nil, closedAt: cutoff.addingTimeInterval(-1))
        let boundary = ClosedTab(url: URL(string: "https://example.test/boundary"), title: "Boundary", scroll: 0,
                                 group: nil, pinnedIndex: nil, windowID: nil, closedAt: cutoff)
        capped.record(old, isPrivate: false, isPopup: false)
        capped.record(boundary, isPrivate: false, isPopup: false)
        capped.record(work, isPrivate: false, isPopup: false)
        let dated = ClosedTabs(defaults: defaults)
        dated.clear(since: cutoff)
        assert(ClosedTabs(defaults: defaults).entries.map(\.label) == ["Older", "Work"])
        print("Closed tabs persistence, restoration, and exclusions passed")
    }
}
