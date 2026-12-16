import Foundation

@main struct TestTrackingProtection {
    static func main() {
        assert(TrackingProtection(storedValue: nil) == .balanced)
        assert(TrackingProtection(storedValue: "unknown") == .balanced)
        assert(TrackingProtection(storedValue: "strict") == .strict)

        let system = TrackingProtection.system.rules()
        assert(!system.lists && !system.cookies && !system.scripts)
        let basic = TrackingProtection.basic.rules()
        assert(basic.lists && !basic.cookies && !basic.scripts)
        let balanced = TrackingProtection.balanced.rules()
        assert(balanced.lists && balanced.cookies && !balanced.scripts)
        let strict = TrackingProtection.strict.rules()
        assert(strict.lists && strict.cookies && strict.scripts)

        let exception = TrackingProtection.strict.rules(siteUnfiltered: true, permitsThirdPartyCookies: true)
        assert(!exception.lists && !exception.cookies && !exception.scripts)
        let privateBaseline = TrackingProtection.system.rules(isPrivate: true, permitsThirdPartyCookies: true)
        assert(privateBaseline.lists && privateBaseline.cookies && !privateBaseline.scripts)
        let popup = TrackingProtection.strict.rules(isPopup: true)
        assert(popup.lists && popup.cookies && !popup.scripts)
        print("Tracking protection modes, defaults and exceptions passed")
    }
}
