import CommonCrypto
import CryptoKit
import Foundation

@main
struct TestPasswordTransfer {
    static func main() throws {
        let salt = Data((0..<16).map(UInt8.init))
        let password = "Datei-Passwort 🔑"
        let origin = WebsiteOrigin(URL(string: "https://example.test:8443"))!
        let saved = Credential(site: .origin(origin), user: "demo", password: "dummy test secret")
        let composed = Credential(site: .origin(origin), user: "café", password: "first dummy")
        let decomposed = Credential(site: .origin(origin), user: "cafe\u{301}", password: "second dummy")
        let payload = try Credential.encodeSync([saved, composed, decomposed], for: .origin)
        var key = [UInt8](repeating: 0, count: 32)
        let utf8 = password.utf8.map { Int8(bitPattern: $0) }
        let result = salt.withUnsafeBytes { bytes in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), utf8, utf8.count, bytes.bindMemory(to: UInt8.self).baseAddress,
                                 salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &key, key.count)
        }
        precondition(result == 0)
        let box = try AES.GCM.seal(payload, using: SymmetricKey(data: key),
                                  authenticating: Data("PouBrowser passwordTransfer v1".utf8)).combined!
        let file = try JSONSerialization.data(withJSONObject: [
            "format": "PouBrowser-PasswordTransfer", "version": 1,
            "passwords": ["salt": salt.base64EncodedString(), "data": box.base64EncodedString()],
        ])
        let transfer = try PasswordTransfer(file)
        let credentials = try transfer.unlock(password)
        assert(credentials.entries == [saved, composed] && credentials.duplicates == 1)
        assert((try? Credential.decodeSync(payload, for: .origin)) == nil)
        assert((try? transfer.unlock("wrong password")) == nil)
        assert((try? PasswordTransfer(Data(#"{"format":1,"parts":{}}"#.utf8))) == nil)
        var damaged = box
        damaged[damaged.startIndex] ^= 1
        let changed = try JSONSerialization.data(withJSONObject: [
            "format": "PouBrowser-PasswordTransfer", "version": 1,
            "passwords": ["salt": salt.base64EncodedString(), "data": damaged.base64EncodedString()],
        ])
        assert((try? PasswordTransfer(changed).unlock(password)) == nil)
        // Produced by the Kotlin exporter using the dummy login and password above.
        let kotlinFile = Data(#"{"passwords":{"salt":"5iH3mze7t59c1zcpVwYOUw==","data":"DNEwKN+ix8xiUfTclKcMrIWTAr/QHzck8USz1OG8IdCiguL2VVC5WOXeaMu8MxTkkimhI1PiWnVXGPbYNWmhD6/Jv67o3S1gcpw1UBxgUfY68Q2ltgqXdGmTlLLTAgtH1J3nQ3Zl5aXcKi/7iszqt0g="},"format":"PouBrowser-PasswordTransfer","version":1}"#.utf8)
        let importedKotlin = try PasswordTransfer(kotlinFile).unlock(password)
        assert(importedKotlin.entries == [saved] && importedKotlin.duplicates == 0)
        let ipv6 = WebsiteOrigin(URL(string: "https://[2001:0db8:0:0:0:0:0:1]:8443"))!
        let ipv6Account = Credential(site: .origin(ipv6), user: "demo-ä", password: "pass-🔑")
        let export = try PasswordTransfer.export([saved, ipv6Account], password: password)
        let repeatExport = try PasswordTransfer.export([saved, ipv6Account], password: password)
        let exported = try PasswordTransfer(export).unlock(password)
        assert(exported.entries == [saved, ipv6Account] && exported.duplicates == 0)
        assert((try? PasswordTransfer(export).unlock("wrong file password")) == nil)
        let json = String(decoding: export, as: UTF8.self)
        assert(!json.contains(saved.site.address) && !json.contains("\"\(saved.user)\"") && !json.contains(saved.password))
        let first = try JSONSerialization.jsonObject(with: export) as! [String: Any]
        let second = try JSONSerialization.jsonObject(with: repeatExport) as! [String: Any]
        let firstBox = first["passwords"] as! [String: String]
        let secondBox = second["passwords"] as! [String: String]
        assert(firstBox["salt"] != secondBox["salt"])
        assert(Data(base64Encoded: firstBox["data"]!)!.prefix(12) != Data(base64Encoded: secondBox["data"]!)!.prefix(12))
        let hostOnly = Credential(site: .legacy("example.test"), user: "legacy", password: "dummy")
        assert((try? PasswordTransfer.export([hostOnly], password: password)) == nil)
        let largeField = Credential(site: saved.site, user: saved.user, password: String(repeating: "ä", count: 2049))
        do {
            _ = try PasswordTransfer.export([saved, largeField], password: password)
            assertionFailure("An unsupported account must stop the export")
        } catch PasswordTransfer.ExportError.unsupportedEntry {}
        assert((try? PasswordTransfer.export([saved], password: "too short")) == nil)
        assert((try? PasswordTransfer.export([], password: password)) == nil)
        if CommandLine.arguments.count == 2 {
            let exported = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
            let roundTrip = try PasswordTransfer(exported).unlock(password)
            assert(roundTrip.entries == [saved] && roundTrip.duplicates == 0)
        } else if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--write-export" {
            try export.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
        }
        print("Password transfer authenticates contents and rejects the sync format")
    }
}
