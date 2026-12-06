import Foundation

struct Credential: Identifiable, Hashable {
    enum Scope: String {
        case legacy = "host"
        case origin

        var syncAuthenticationData: Data {
            self == .origin ? Data("PouBrowser originPasswords v1".utf8) : Data()
        }
    }

    enum Site: Hashable {
        case legacy(String)
        case origin(WebsiteOrigin)

        var scope: Scope {
            switch self {
            case .legacy: .legacy
            case .origin: .origin
            }
        }

        var address: String {
            switch self {
            case .legacy(let host): host
            case .origin(let origin): origin.address
            }
        }

        init?(address: String, scope: Scope) {
            switch scope {
            case .legacy:
                guard !address.isEmpty, address.utf8.count <= 1024,
                      address.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)) == nil,
                      !address.contains("/"), !address.contains("@"), !address.contains("\\") else { return nil }
                self = .legacy(address)
            case .origin:
                guard let origin = Credential.allowedOrigin(URL(string: address)), origin.address == address else { return nil }
                self = .origin(origin)
            }
        }
    }

    let site: Site
    let user: String
    let password: String
    var id: String { site.scope.rawValue + "\n" + site.address + "\n" + user }

    struct ManualEdit {
        enum ValidationError: Error {
            case address, user, password
        }

        let original: Credential?
        let replacement: Credential

        init(address: String, user: String, password: String, original: Credential? = nil) throws {
            let site: Site
            if let original {
                site = original.site
            } else {
                guard address.utf8.count <= 8192,
                      let origin = Credential.allowedOrigin(BrowserLink.address(address)), origin.address.utf8.count <= 8192 else {
                    throw ValidationError.address
                }
                site = .origin(origin)
            }
            guard original?.user.utf8.elementsEqual(user.utf8) == true || Credential.isPortableField(user) else {
                throw ValidationError.user
            }
            let secret: String
            if password.isEmpty, let original {
                secret = original.password
            } else {
                guard !password.isEmpty, Credential.isPortableField(password) else { throw ValidationError.password }
                secret = password
            }
            self.original = original
            replacement = Credential(site: site, user: user, password: secret)
        }

        func matchesOriginal(_ current: Credential) -> Bool {
            guard let original else { return false }
            return original.site == current.site && original.user.utf8.elementsEqual(current.user.utf8) &&
                original.password.utf8.elementsEqual(current.password.utf8)
        }

        func conflicts(with existing: Credential) -> Bool {
            guard existing.site == replacement.site, existing.user == replacement.user else { return false }
            return original?.user.utf8.elementsEqual(existing.user.utf8) != true
        }
    }

    static func isPortableField(_ value: String) -> Bool {
        value.utf8.count <= 4096 && !value.utf8.contains(0)
    }

    static func allowedOrigin(_ url: URL?) -> WebsiteOrigin? {
        guard let origin = WebsiteOrigin(url), origin.usesHTTPS || ["localhost", "127.0.0.1"].contains(origin.host) else {
            return nil
        }
        return origin
    }

    func canFill(_ url: URL?) -> Bool {
        guard case .origin(let origin) = site else { return false }
        return origin == Self.allowedOrigin(url)
    }

    static func join(_ preferred: [Self], _ other: [Self]) -> [Self] {
        var known = Set<String>()
        return (preferred + other).filter { known.insert($0.id).inserted }
    }

    static func encodeSync(_ credentials: [Self], for scope: Scope) throws -> Data {
        guard credentials.allSatisfy({ $0.site.scope == scope }) else { throw CocoaError(.fileWriteUnknown) }
        return try JSONSerialization.data(withJSONObject: credentials.map {
            [scope.rawValue: $0.site.address, "user": $0.user, "password": $0.password]
        })
    }

    static func decodeSync(_ data: Data, for scope: Scope, requireUniqueAccounts: Bool = true) throws -> [Self] {
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: String]] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var ids = Set<String>()
        return try rows.map { row in
            guard row[scope == .legacy ? Scope.origin.rawValue : Scope.legacy.rawValue] == nil,
                  let address = row[scope.rawValue], let site = Site(address: address, scope: scope),
                  let user = row["user"], let password = row["password"] else { throw CocoaError(.fileReadCorruptFile) }
            let credential = Self(site: site, user: user, password: password)
            guard !requireUniqueAccounts || ids.insert(credential.id).inserted else { throw CocoaError(.fileReadCorruptFile) }
            return credential
        }
    }
}
