import Foundation

enum SitePermission: String, CaseIterable, Identifiable {
    case camera, microphone, location

    var id: Self { self }

    static var supported: [Self] {
        if #available(macOS 27.0, iOS 27.0, *) { return allCases }
        return [.camera, .microphone]
    }

    var title: String {
        switch self {
        case .camera: L("Kamera", "Camera")
        case .microphone: L("Mikrofon", "Microphone")
        case .location: L("Standort", "Location")
        }
    }

    static func origin(scheme: String, host: String, port: Int?) -> String? {
        guard !host.isEmpty, port.map({ (0...65535).contains($0) }) != false else { return nil }
        var address = URLComponents()
        address.scheme = scheme.lowercased()
        address.host = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        if let port, port > 0 { address.port = port }
        return origin(address.url)
    }

    static func origin(_ url: URL?) -> String? {
        guard let value = WebsiteOrigin(url), value.usesHTTPS || ["localhost", "127.0.0.1", "[::1]"].contains(value.host) else { return nil }
        return value.address
    }
}

enum SitePermissionChoice: String, CaseIterable, Identifiable {
    case ask, allow, block

    var id: Self { self }
    var title: String {
        switch self {
        case .ask: L("Nachfragen", "Ask")
        case .allow: L("Zulassen", "Allow")
        case .block: L("Blockieren", "Block")
        }
    }
}

struct SitePermissionRules: Equatable {
    private var rules: [String: [SitePermission: SitePermissionChoice]] = [:]
    var origins: [String] { rules.keys.sorted() }
    var stored: [String: [String: String]] {
        rules.mapValues { choices in
            Dictionary(uniqueKeysWithValues: choices.map { ($0.key.rawValue, $0.value.rawValue) })
        }
    }

    init(saved: [String: [String: String]]?, legacyBlocks: [String: [String]]) {
        if let saved {
            for (origin, values) in saved {
                var choices: [SitePermission: SitePermissionChoice] = [:]
                for (key, value) in values {
                    if let permission = SitePermission(rawValue: key), let choice = SitePermissionChoice(rawValue: value) {
                        choices[permission] = choice
                    }
                }
                _ = set(choices, on: origin)
            }
        } else {
            for (oldOrigin, blocked) in legacyBlocks {
                guard let origin = SitePermission.origin(URL(string: oldOrigin)) else { continue }
                for permission in blocked.compactMap(SitePermission.init(rawValue:)) {
                    _ = set([permission: .block], on: origin)
                }
            }
        }
    }

    func choices(on origin: String) -> [SitePermission: SitePermissionChoice] {
        rules[origin] ?? [:]
    }

    func choice(_ permission: SitePermission, on origin: String) -> SitePermissionChoice {
        choices(on: origin)[permission] ?? .ask
    }

    func decision(for permissions: [SitePermission], on origin: String, privateBrowsing: Bool) -> SitePermissionChoice {
        let choices = permissions.map { choice($0, on: origin) }
        if choices.contains(.block) { return .block }
        if !privateBrowsing, !choices.isEmpty, choices.allSatisfy({ $0 == .allow }) { return .allow }
        return .ask
    }

    func changes(_ previous: Self, for origin: String, privateBrowsing: Bool) -> Bool {
        SitePermission.supported.contains { permission in
            decision(for: [permission], on: origin, privateBrowsing: privateBrowsing) !=
                previous.decision(for: [permission], on: origin, privateBrowsing: privateBrowsing)
        }
    }

    @discardableResult
    mutating func set(_ choices: [SitePermission: SitePermissionChoice], on origin: String) -> Bool {
        guard SitePermission.origin(URL(string: origin)) == origin else { return false }
        var saved = self.choices(on: origin)
        for (permission, choice) in choices {
            saved[permission] = choice == .ask ? nil : choice
        }
        rules[origin] = saved.isEmpty ? nil : saved
        return true
    }
}
