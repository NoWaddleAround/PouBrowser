import Foundation

struct WebsiteOrigin: Hashable {
    let address: String
    let usesHTTPS: Bool
    let host: String
    let port: Int

    init?(_ candidate: URL?) {
        guard let url = BrowserLink.webURL(candidate), let scheme = url.scheme?.lowercased() else { return nil }
        let prefix = scheme + "://"
        let serialized = url.absoluteString
        guard serialized.lowercased().hasPrefix(prefix) else { return nil }
        // The serialized URL keeps IDN hosts in ASCII. URL.host can decode them for display.
        let authority = serialized.dropFirst(prefix.count).prefix { !"/?#".contains($0) }
        let hostEnd: String.Index
        if authority.hasPrefix("[") {
            guard let closing = authority.firstIndex(of: "]") else { return nil }
            hostEnd = authority.index(after: closing)
        } else {
            hostEnd = authority.firstIndex(of: ":") ?? authority.endIndex
        }
        let host = authority[..<hostEnd]
        guard !host.isEmpty else { return nil }
        self.host = host.lowercased()
        usesHTTPS = scheme == "https"
        let defaultPort = usesHTTPS ? 443 : 80
        let suffix = authority[hostEnd...]
        if suffix.isEmpty {
            port = defaultPort
        } else {
            let digits = suffix.dropFirst()
            guard suffix.first == ":", digits.utf8.allSatisfy({ (48...57).contains($0) }),
                  let explicitPort = Int(digits), (1...65535).contains(explicitPort) else { return nil }
            port = explicitPort
        }
        address = prefix + self.host + (port == defaultPort ? "" : ":\(port)")
    }

    func isCurrentDocument(committed: Self?, visible: Self?, loading: Bool) -> Bool {
        !loading && committed == self && visible == self
    }

    static func certificateLabel(_ value: String?) -> String {
        guard let value else { return "" }
        let scalars = value.unicodeScalars.lazy.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar) && scalar.value != 0x061C &&
                !(0x200E...0x200F).contains(scalar.value) && !(0x202A...0x202E).contains(scalar.value) &&
                !(0x2066...0x2069).contains(scalar.value)
        }.prefix(512)
        return String(String.UnicodeScalarView(scalars))
    }
}
