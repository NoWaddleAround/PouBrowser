import Foundation

@main
struct TestBrowserTabGroups {
    static func main() throws {
        let id = UUID(uuidString: "c6f34298-659d-4c85-9721-bf86634222e8")!
        let oldGroup = BrowserTabGroup(id: id, name: "Arbeit", collapsed: true)
        var groups = [BrowserTabGroup]()
        assert(BrowserTabGroup.restore(oldGroup, into: &groups) == id)
        assert(groups.map(\.name) == ["Arbeit"])
        assert(groups.first?.collapsed == true)

        groups[0].name = "Projekt"
        assert(BrowserTabGroup.restore(oldGroup, into: &groups) == id)
        assert(groups.map(\.name) == ["Projekt"])
        assert(BrowserTabGroup.restore(nil, into: &groups) == nil)
        assert(groups.count == 1)

        let legacy = Data("""
            [{"id":"c6f34298-659d-4c85-9721-bf86634222e8","name":"Arbeit","collapsed":true}]
            """.utf8)
        let restored = try JSONDecoder().decode([BrowserTabGroup].self, from: legacy)
        assert(restored.map(\.id) == [id])
        assert(restored.first?.collapsed == true)
        assert(BrowserTabGroup.validatedName("  Meine\nTabs  ") == "Meine Tabs")
        assert(BrowserTabGroup.validatedName(" \n ") == nil)

        print("Browser tab group naming, persistence and recovery passed")
    }
}
