import Foundation

@main struct TestBrowserWindowRestoration {
    static func main() throws {
        let suite = "PouBrowser.WindowRestoration.Test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = NamedBrowserProfile(id: UUID(), name: "Test")
        let main = BrowserWindowRoute.newWindow(in: nil)
        let named = BrowserWindowRoute.newWindow(in: profile.id)
        let profileHome = BrowserWindowRoute(profileID: profile.id, windowID: nil)
        let removed = BrowserWindowRoute.newWindow(in: UUID())
        let primary = BrowserWindowRoute(profileID: nil, windowID: nil)

        assert(BrowserWindowRoute.saved(in: defaults, profiles: [profile]).isEmpty)
        for route in [main, profileHome, named, named, removed, primary] { route.recordOpen(in: defaults) }
        let afterRestart = UserDefaults(suiteName: suite)!
        assert(BrowserWindowRoute.saved(in: afterRestart, profiles: [profile]) == [main, profileHome, named])
        named.recordClose(in: afterRestart)
        assert(BrowserWindowRoute.saved(in: defaults, profiles: [profile]) == [main, profileHome])
        print("Additional windows persist, close individually and respect profile boundaries")
    }
}
