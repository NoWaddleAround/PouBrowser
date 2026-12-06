import Foundation

struct BrowserPopup {
    enum Provider: CaseIterable {
        case apple, google, paypal

        var hosts: [String] {
            switch self {
            case .apple: ["appleid.apple.com", "account.apple.com"]
            case .google: ["accounts.google.com"]
            case .paypal: ["paypal.com", "www.paypal.com", "sandbox.paypal.com", "www.sandbox.paypal.com"]
            }
        }
    }

    let opener: URL
    // A site exception can open any web destination. A provider exception stays with that provider and the opener.
    let provider: Provider?

    func allows(_ url: URL) -> Bool {
        if url.absoluteString == "about:blank" { return true }
        guard let provider else {
            return Self.secureHost(url) != nil ||
                (url.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(url.host ?? "")
                 && url.user == nil && url.password == nil)
        }
        return Self.provider(for: url) == provider || Self.sameOrigin(url, opener)
    }

    static func provider(for url: URL?) -> Provider? {
        guard let url, let host = secureHost(url), url.port == nil || url.port == 443 else { return nil }
        return Provider.allCases.first { $0.hosts.contains(host) }
    }

    static func isGoogleAuthorization(_ url: URL) -> Bool {
        guard provider(for: url) == .google else { return false }
        let path = url.path.lowercased()
        return path.hasPrefix("/o/oauth2/") || path.hasPrefix("/gsi/") || path.contains("/oauth")
    }

    static func secureHost(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil else { return nil }
        return url.host?.lowercased()
    }

    static func sameOrigin(_ first: URL, _ second: URL) -> Bool {
        guard let host = secureHost(first), host == secureHost(second) else { return false }
        return (first.port ?? 443) == (second.port ?? 443)
    }
}
