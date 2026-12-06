import Foundation

struct NamedBrowserProfile: Codable, Identifiable {
    static let storageKey = "browserProfiles"

    let id: UUID
    let name: String

    static func read(_ data: Data) -> [Self] {
        (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }

    static func restoredSelection(_ stored: String?, in profiles: [Self]) -> UUID? {
        guard let stored, let id = UUID(uuidString: stored), profiles.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    static func availableName(_ input: String, in profiles: [Self]) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 60, !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }
        let reserved = ["Standardprofil", "Default Profile"] + profiles.map(\.name)
        return reserved.contains { $0.localizedCaseInsensitiveCompare(name) == .orderedSame } ? nil : name
    }
}
