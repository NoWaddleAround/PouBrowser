#if os(macOS)
import Foundation

struct BrowserWindowRoute: Codable, Hashable {
    let profileID: UUID?
    let windowID: UUID?

    static func newWindow(in profileID: UUID?) -> Self {
        Self(profileID: profileID, windowID: UUID())
    }

    private static let key = "openBrowserWindows"
    private static let limit = 128

    static func saved(in defaults: UserDefaults, profiles: [NamedBrowserProfile]) -> [Self] {
        let validProfiles = Set(profiles.map(\.id))
        return read(defaults).filter { $0.profileID.map(validProfiles.contains) ?? true }
    }

    func recordOpen(in defaults: UserDefaults) {
        guard profileID != nil || windowID != nil else { return }
        let routes = Self.read(defaults)
        guard !routes.contains(self) else { return }
        Self.write(Array((routes + [self]).suffix(Self.limit)), in: defaults)
    }

    func recordClose(in defaults: UserDefaults) {
        let routes = Self.read(defaults)
        guard routes.contains(self) else { return }
        Self.write(routes.filter { $0 != self }, in: defaults)
    }

    private static func read(_ defaults: UserDefaults) -> [Self] {
        guard let data = defaults.data(forKey: key), data.count <= 64 * 1024,
              let routes = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        var seen = Set<Self>()
        return routes.prefix(limit).filter { ($0.profileID != nil || $0.windowID != nil) && seen.insert($0).inserted }
    }

    private static func write(_ routes: [Self], in defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(routes) { defaults.set(data, forKey: key) }
    }
}
#endif
