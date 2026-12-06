import Foundation

@main
struct TestBrowserProfiles {
    static func main() throws {
        let id = UUID(uuidString: "c6f34298-659d-4c85-9721-bf86634222e8")!
        let saved = Data("""
            [{"id":"c6f34298-659d-4c85-9721-bf86634222e8","name":"Arbeit"}]
            """.utf8)
        let profiles = NamedBrowserProfile.read(saved)
        assert(profiles.map(\.name) == ["Arbeit"])
        assert(NamedBrowserProfile.restoredSelection(id.uuidString, in: profiles) == id)
        assert(NamedBrowserProfile.restoredSelection(UUID().uuidString, in: profiles) == nil)
        assert(NamedBrowserProfile.restoredSelection("invalid", in: profiles) == nil)
        assert(NamedBrowserProfile.restoredSelection(nil, in: profiles) == nil)
        assert(NamedBrowserProfile.read(Data("invalid".utf8)).isEmpty)
        assert(NamedBrowserProfile.availableName("  Freizeit  ", in: profiles) == "Freizeit")
        assert(NamedBrowserProfile.availableName(" arbeit ", in: profiles) == nil)
        assert(NamedBrowserProfile.availableName("Standardprofil", in: profiles) == nil)
        assert(NamedBrowserProfile.availableName("Default Profile", in: profiles) == nil)
        assert(NamedBrowserProfile.availableName("   ", in: profiles) == nil)
        let next = NamedBrowserProfile(id: UUID(), name: "Freizeit")
        let encoded = try JSONEncoder().encode(profiles + [next])
        assert(NamedBrowserProfile.read(encoded).map(\.id) == [id, next.id])
        print("Browser profile selection, naming and persistence passed")
    }
}
