import CommonCrypto
import CryptoKit
import Foundation

struct PasswordTransfer: Sendable {
    static let maximumFileBytes = 16 * 1024 * 1024
    static let minimumPasswordLength = 12
    private static let format = "PouBrowser-PasswordTransfer"
    private static let version = 1
    private static let authenticationData = Data("PouBrowser passwordTransfer v1".utf8)
    private static let maximumPayload = 8 * 1024 * 1024
    private static let maximumEntries = 3000
    private let salt: Data
    private let combined: Data

    enum ExportError: Error {
        case unsupportedEntry
    }

    private struct Container: Codable {
        struct Passwords: Codable {
            let salt: Data
            let data: Data
        }
        let format: String
        let version: Int
        let passwords: Passwords
    }

    init(_ data: Data) throws {
        guard data.count <= Self.maximumFileBytes else { throw CocoaError(.fileReadTooLarge) }
        let file = try JSONDecoder().decode(Container.self, from: data)
        guard file.format == Self.format, file.version == Self.version, file.passwords.salt.count == 16,
              (28...(Self.maximumPayload + 28)).contains(file.passwords.data.count)
        else { throw CocoaError(.fileReadCorruptFile) }
        salt = file.passwords.salt
        combined = file.passwords.data
    }

    static func export(_ entries: [Credential], password: String) throws -> Data {
        guard password.unicodeScalars.count >= minimumPasswordLength, (1...maximumEntries).contains(entries.count) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard entries.allSatisfy({ $0.site.scope == .origin && $0.site.address.utf8.count <= 8192 && validFields($0) }) else {
            throw ExportError.unsupportedEntry
        }
        var plain = try Credential.encodeSync(entries, for: .origin)
        defer { plain.resetBytes(in: 0..<plain.count) }
        guard plain.count <= maximumPayload else { throw CocoaError(.fileWriteUnknown) }
        var random = SystemRandomNumberGenerator()
        let salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &random) })
        let box = try AES.GCM.seal(plain, using: key(password, salt: salt), authenticating: authenticationData)
        guard let combined = box.combined else { throw CocoaError(.fileWriteUnknown) }
        return try JSONEncoder().encode(Container(format: format, version: version,
                                                  passwords: .init(salt: salt, data: combined)))
    }

    func unlock(_ password: String) throws -> (entries: [Credential], duplicates: Int) {
        guard !password.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let box = try AES.GCM.SealedBox(combined: combined)
        var plain = try AES.GCM.open(box, using: Self.key(password, salt: salt), authenticating: Self.authenticationData)
        defer { plain.resetBytes(in: 0..<plain.count) }
        let credentials = try Credential.decodeSync(plain, for: .origin, requireUniqueAccounts: false)
        guard (1...Self.maximumEntries).contains(credentials.count), credentials.allSatisfy(Self.validFields) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let entries = Credential.join(credentials, [])
        return (entries, credentials.count - entries.count)
    }

    private static func validFields(_ entry: Credential) -> Bool {
        !entry.password.isEmpty && Credential.isPortableField(entry.user) && Credential.isPortableField(entry.password)
    }

    private static func key(_ password: String, salt: Data) throws -> SymmetricKey {
        var bytes = [UInt8](repeating: 0, count: 32)
        defer { _ = bytes.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        var passwordBytes = password.utf8.map { Int8(bitPattern: $0) }
        defer { _ = passwordBytes.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        let result = salt.withUnsafeBytes { saltBytes in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), passwordBytes, passwordBytes.count,
                                 saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &bytes, bytes.count)
        }
        guard result == kCCSuccess else { throw CocoaError(.fileReadUnknown) }
        return SymmetricKey(data: bytes)
    }
}
