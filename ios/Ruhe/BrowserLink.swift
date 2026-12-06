import Foundation

enum BrowserLink {
    enum ClickDestination { case current, foregroundTab, backgroundTab, preview }

    static func clickDestination(command: Bool, shift: Bool, middle: Bool, option: Bool) -> ClickDestination {
        if command || middle { return shift ? .foregroundTab : .backgroundTab }
        return option ? .preview : .current
    }

    enum MenuAction: Int, CaseIterable {
        case background, newTab, privateTab, split, download, copyClean

        static func available(isPrivate: Bool, isBlocked: Bool, canSplit: Bool) -> [MenuAction] {
            if isBlocked { return [.copyClean] }
            return allCases.filter { $0 != .privateTab || !isPrivate }.filter { $0 != .split || canSplit }
        }
    }

    static func webURL(_ url: URL?) -> URL? {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        if let port = url.port {
            guard (1...65535).contains(port) else { return nil }
        } else if URLComponents(url: url, resolvingAgainstBaseURL: true)?.rangeOfPort != nil {
            return nil
        }
        return url
    }

    static func address(_ text: String) -> URL? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              !value.contains("\\") else { return nil }
        let lowercased = value.lowercased()
        if lowercased.hasPrefix("https://") || lowercased.hasPrefix("http://") { return webURL(URL(string: value)) }
        let authority = value.prefix { !"/?#".contains($0) }
        if !authority.hasPrefix("["), let colon = authority.firstIndex(of: ":") {
            let port = authority[authority.index(after: colon)...]
            guard !port.isEmpty, port.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        }
        return webURL(URL(string: "https://" + value))
    }

    static func newTabDestination(_ url: URL?, method: String?, isLink: Bool) -> URL? {
        guard isLink, (method ?? "GET").uppercased() == "GET" else { return nil }
        return webURL(url)
    }

    struct PageShare: Identifiable {
        let id = UUID()
        let address: URL
        private let tab: ObjectIdentifier
        private let revision: UUID
        private let documentView: ObjectIdentifier?

        init?(address: URL?, tab: ObjectIdentifier, revision: UUID, documentView: ObjectIdentifier?) {
            guard let address = BrowserLink.webURL(address) else { return nil }
            self.address = address
            self.tab = tab
            self.revision = revision
            self.documentView = documentView
        }

        func matches(tab: ObjectIdentifier, revision: UUID, address: URL?, view: ObjectIdentifier?) -> Bool {
            self.tab == tab && self.revision == revision && self.address == address &&
                (documentView == nil || documentView == view)
        }

        func includesDocument(_ view: ObjectIdentifier) -> Bool { documentView == view }
    }

    struct Activation {
        let source: URL
        let mainFrame: Bool
        let link: URL?
        let revision: UUID
        let capturedAt: TimeInterval

        func matches(source: URL, mainFrame: Bool, target: URL, requireLink: Bool, revision: UUID, now: TimeInterval) -> Bool {
            let age = now - capturedAt
            return age >= 0 && age <= 1 && self.source == source && self.mainFrame == mainFrame &&
                self.revision == revision && (!requireLink || link == target)
        }
    }
}
