#if os(macOS)
enum TrackingProtection: String {
    case system, basic, balanced, strict

    init(storedValue: String?) { self = storedValue.flatMap(Self.init(rawValue:)) ?? .balanced }

    static let thirdPartyScriptRule = """
        [{"trigger":{"url-filter":"^https?://","load-type":["third-party"],"resource-type":["script"]},"action":{"type":"block"}}]
        """

    func rules(isPrivate: Bool = false, isPopup: Bool = false, siteUnfiltered: Bool = false,
               permitsThirdPartyCookies: Bool = false) -> (lists: Bool, cookies: Bool, scripts: Bool) {
        let lists = (isPrivate || self != .system) && !siteUnfiltered
        let cookies = isPrivate || ((self == .balanced || self == .strict) && !permitsThirdPartyCookies)
        return (lists, cookies, self == .strict && lists && !isPopup)
    }
}
#endif
