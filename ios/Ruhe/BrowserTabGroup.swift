import Foundation

struct BrowserTabGroup: Codable, Identifiable {
    let id: UUID
    var name: String
    var collapsed = false

    static func validatedName(_ raw: String) -> String? {
        let name = String(raw.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces).prefix(40))
        return name.isEmpty ? nil : name
    }

    static func restore(_ previous: BrowserTabGroup?, into groups: inout [BrowserTabGroup]) -> UUID? {
        guard let previous else { return nil }
        if !groups.contains(where: { $0.id == previous.id }) { groups.append(previous) }
        return previous.id
    }
}
