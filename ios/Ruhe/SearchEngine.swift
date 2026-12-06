import Foundation

/// A search term can fill a path segment or a query value on a fixed HTTPS origin.
struct SearchEngine: Hashable, Identifiable, Sendable {
    struct Custom: Codable, Hashable, Identifiable, Sendable {
        var id = UUID()
        var name: String
        var keyword: String
        var template: String
    }

    let id: String
    let name: String
    let custom: Custom?
    private let prefix: String
    private let suffix: String
    private let origin: WebsiteOrigin
    private let fillsPath: Bool

    private static let marker = "poubrowser-search-placeholder"
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static let all = [
        builtin("DuckDuckGo", "https://duckduckgo.com/?q=%s"),
        builtin("Google", "https://www.google.com/search?q=%s"),
        builtin("Brave Search", "https://search.brave.com/search?q=%s"),
        builtin("Startpage", "https://www.startpage.com/sp/search?query=%s"),
        builtin("Ecosia", "https://www.ecosia.org/search?q=%s"),
        builtin("Bing", "https://www.bing.com/search?q=%s")
    ]

    static func custom(_ draft: Custom) -> Self? {
        var entry = draft
        entry.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.keyword = draft.keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        entry.template = draft.template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entry.name.isEmpty, entry.name.utf16.count <= 60,
              entry.name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              entry.keyword.utf8.count <= 24, entry.keyword.utf8.allSatisfy({ byte in
                  (97...122).contains(byte) || (48...57).contains(byte) || byte == 45 || byte == 95
              }) else { return nil }
        return Self(id: entry.id.uuidString, name: entry.name, template: entry.template, custom: entry)
    }

    private static func builtin(_ name: String, _ template: String) -> Self {
        Self(id: name, name: name, template: template, custom: nil)!
    }

    private init?(id: String, name: String, template: String, custom: Custom?) {
        let pieces = template.components(separatedBy: "%s")
        guard template.utf8.count <= 2048, pieces.count == 2,
              template.lowercased().hasPrefix("https://"), !template.contains("\\"),
              template.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else { return nil }
        var marker = Self.marker
        while template.contains(marker) { marker.append("-") }
        let source = pieces.joined(separator: marker)
        guard source.range(of: "%(?![0-9a-f]{2})", options: [.regularExpression, .caseInsensitive]) == nil,
              let parts = URLComponents(string: source), let url = parts.url,
              let origin = WebsiteOrigin(url), origin.usesHTTPS else { return nil }
        let canonical = url.absoluteString.components(separatedBy: marker)
        guard canonical.count == 2, !parts.percentEncodedPath.split(separator: "/").contains(where: Self.isDotSegment) else { return nil }
        let path = parts.percentEncodedPath.contains(marker)
        guard path || parts.percentEncodedQueryItems?.contains(where: { $0.value?.contains(marker) == true }) == true else { return nil }
        self.id = id
        self.name = name
        self.custom = custom
        self.prefix = canonical[0]
        self.suffix = canonical[1]
        self.origin = origin
        fillsPath = path
    }

    func url(for query: String) -> URL? {
        guard let value = query.addingPercentEncoding(withAllowedCharacters: Self.unreserved),
              let url = URL(string: prefix + value + suffix), WebsiteOrigin(url) == origin else { return nil }
        if fillsPath, let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
           path.split(separator: "/").contains(where: Self.isDotSegment) { return nil }
        return url
    }

    private static func isDotSegment(_ segment: Substring) -> Bool {
        let value = segment.lowercased().replacingOccurrences(of: "%2e", with: ".")
        return value == "." || value == ".."
    }
}

struct SearchSettings {
    private struct Stored: Codable {
        let selection: String
        let custom: [SearchEngine.Custom]
    }

    private(set) var custom: [SearchEngine] = []
    private(set) var selection = SearchEngine.all[0].id
    var entries: [SearchEngine] { SearchEngine.all + custom }
    var selected: SearchEngine { entries.first { $0.id == selection } ?? SearchEngine.all[0] }

    init(data: Data?, legacySelection: String?) {
        let stored = data.flatMap { $0.count <= 256 * 1024 ? try? JSONDecoder().decode(Stored.self, from: $0) : nil }
        for entry in stored?.custom.prefix(32) ?? [] where !custom.contains(where: { $0.custom?.id == entry.id }) {
            _ = save(entry)
        }
        if let id = stored?.selection ?? legacySelection { select(id) }
    }

    var encoded: Data? {
        try? JSONEncoder().encode(Stored(selection: selection, custom: custom.compactMap(\.custom)))
    }

    mutating func select(_ id: String) {
        if entries.contains(where: { $0.id == id }) { selection = id }
    }

    func candidate(_ draft: SearchEngine.Custom) -> SearchEngine? {
        guard let engine = SearchEngine.custom(draft), let entry = engine.custom,
              custom.count < 32 || custom.contains(where: { $0.id == engine.id }),
              !entries.contains(where: { other in
                  other.id != engine.id && (other.name.caseInsensitiveCompare(engine.name) == .orderedSame ||
                      (!entry.keyword.isEmpty && other.custom?.keyword == entry.keyword))
              }) else { return nil }
        return engine
    }

    @discardableResult
    mutating func save(_ entry: SearchEngine.Custom) -> Bool {
        guard let engine = candidate(entry) else { return false }
        if let index = custom.firstIndex(where: { $0.id == engine.id }) { custom[index] = engine }
        else { custom.append(engine) }
        return true
    }

    @discardableResult
    mutating func remove(_ id: UUID) -> Bool {
        guard let index = custom.firstIndex(where: { $0.id == id.uuidString }) else { return false }
        custom.remove(at: index)
        if selection == id.uuidString { selection = SearchEngine.all[0].id }
        return true
    }

    func shortcut(for input: String) -> (engine: SearchEngine, query: String)? {
        guard input.hasPrefix("@"), let split = input.firstIndex(where: \.isWhitespace) else { return nil }
        let keyword = input[input.index(after: input.startIndex)..<split].lowercased()
        let query = input[split...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty, !query.isEmpty, let engine = custom.first(where: { $0.custom?.keyword == keyword }) else { return nil }
        return (engine, query)
    }
}
