import Foundation
import Observation

struct ClosedTab: Codable, Identifiable {
    var id = UUID()
    var url: URL?
    var title: String?
    var scroll: Double
    var group: BrowserTabGroup?
    var pinnedIndex: Int?
    var windowID: UUID?
    var cleansAddress: Bool? = nil
    var closedAt: Date? = nil
    #if os(macOS)
    var navigation: (state: Any, historyGeneration: Int)? = nil

    // WebKit's interaction state can include form data and stays in memory.
    private enum CodingKeys: String, CodingKey {
        case id, url, title, scroll, group, pinnedIndex, windowID, cleansAddress, closedAt
    }
    #endif

    var label: String {
        title.flatMap { $0.isEmpty ? nil : $0 } ?? url?.host() ?? L("Neuer Tab", "New Tab")
    }

    fileprivate func validated() -> Self? {
        guard url == nil || BrowserLink.webURL(url) != nil else { return nil }
        var tab = self
        tab.title = tab.title.map { String($0.prefix(250)) }
        tab.scroll = scroll.isFinite ? max(0, scroll) : 0
        tab.pinnedIndex = pinnedIndex.map { max(0, $0) }
        if tab.pinnedIndex != nil { tab.group = nil }
        if let group, tab.pinnedIndex == nil {
            tab.group = BrowserTabGroup.validatedName(group.name).map {
                BrowserTabGroup(id: group.id, name: $0, collapsed: group.collapsed)
            }
        }
        return tab.url != nil || tab.group != nil || tab.pinnedIndex != nil ? tab : nil
    }
}

@MainActor @Observable
final class ClosedTabs {
    private static let key = "closedTabs"
    private static let limit = 10
    private let defaults: UserDefaults
    private(set) var entries: [ClosedTab]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([ClosedTab].self, from: $0) } ?? []
        var seen = Set<UUID>()
        entries = Array(saved.suffix(Self.limit).reversed().compactMap { $0.validated() }.filter { seen.insert($0.id).inserted }.reversed())
    }

    func record(_ tab: ClosedTab, isPrivate: Bool, isPopup: Bool) {
        guard !isPrivate, !isPopup, let entry = tab.validated() else { return }
        entries.append(entry)
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        save()
    }

    func take(id: UUID? = nil) -> ClosedTab? {
        let index: Int?
        if let id { index = entries.firstIndex { $0.id == id } }
        else { index = entries.indices.last }
        guard let index else { return nil }
        let entry = entries.remove(at: index)
        save()
        return entry
    }

    func updateGroup(_ id: UUID, in window: UUID?, with replacement: BrowserTabGroup?) {
        let matches = entries.indices.filter { entries[$0].windowID == window && entries[$0].group?.id == id }
        guard !matches.isEmpty else { return }
        for index in matches { entries[index].group = replacement }
        entries = entries.compactMap { $0.validated() }
        save()
    }

    func transferGroup(_ id: UUID, from source: UUID?, to destination: UUID?, as group: BrowserTabGroup) {
        let matches = entries.indices.filter { entries[$0].windowID == source && entries[$0].group?.id == id }
        guard !matches.isEmpty else { return }
        for index in matches {
            entries[index].group = group
            entries[index].windowID = destination
        }
        save()
    }

    func remove(where excludes: (ClosedTab) -> Bool) {
        #if os(macOS)
        // A removed site could also be in another closed tab's back/forward list.
        for index in entries.indices where entries[index].navigation != nil { entries[index].navigation = nil }
        #endif
        let kept = entries.filter { !excludes($0) }
        guard kept.count != entries.count else { return }
        entries = kept
        save()
    }

    func clear(since cutoff: Date? = nil) {
        if let cutoff {
            remove { $0.closedAt.map { $0 >= cutoff } == true }
            return
        }
        entries = []
        defaults.removeObject(forKey: Self.key)
    }

    private func save() {
        if entries.isEmpty { clear() }
        else if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: Self.key) }
    }
}
