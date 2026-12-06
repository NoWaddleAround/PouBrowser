import CryptoKit
import Foundation

@main
struct TestPasswordOrigin {
    static func main() throws {
        let url = URL(string: "https://www.example.org/login")!
        let origin = Credential.allowedOrigin(url)!
        let password = Credential(site: .origin(origin), user: "test", password: "example-secret")
        for value in ["https://www.example.org/", "https://WWW.example.org:443/account"] {
            assert(password.canFill(URL(string: value)))
        }
        for value in ["https://example.org/", "https://www.example.org:8443/", "https://login.example.org/",
                      "http://www.example.org/", "https://user@www.example.org/", "file:///test"] {
            assert(!password.canFill(URL(string: value)))
        }
        assert(Credential.allowedOrigin(URL(string: "http://localhost:3000/"))?.address == "http://localhost:3000")
        let manual = try Credential.ManualEdit(address: "example.org:8443/login", user: "", password: " exact ")
        assert(manual.replacement.site.address == "https://example.org:8443")
        assert(manual.replacement.user.isEmpty && manual.replacement.password == " exact ")
        assert(!manual.replacement.canFill(URL(string: "https://example.org/login")))
        for invalidAddress in ["http://example.org", "https://user@example.org", "https://@example.org", "https://example.org:65536"] {
            assert((try? Credential.ManualEdit(address: invalidAddress, user: "demo", password: "secret")) == nil)
        }
        assert((try? Credential.ManualEdit(address: "example.org", user: "demo", password: "")) == nil)
        assert((try? Credential.ManualEdit(address: "example.org", user: "demo\0", password: "secret")) == nil)
        assert((try? Credential.ManualEdit(address: "example.org", user: "demo", password: String(repeating: "ä", count: 2049))) == nil)
        let rename = try Credential.ManualEdit(address: "https://example.net", user: "new user", password: "", original: password)
        assert(rename.replacement.site == password.site && rename.replacement.user == "new user")
        assert(rename.replacement.password == password.password && rename.matchesOriginal(password))
        assert(!rename.matchesOriginal(Credential(site: password.site, user: password.user, password: "changed remotely")))
        let composed = Credential(site: password.site, user: "café", password: "café")
        let decomposed = Credential(site: password.site, user: "café", password: "cafe\u{301}")
        let changeNormalization = try Credential.ManualEdit(address: "", user: composed.user, password: decomposed.password, original: composed)
        assert(!changeNormalization.matchesOriginal(decomposed))
        assert(changeNormalization.replacement.password.utf8.elementsEqual(decomposed.password.utf8))
        let composedName = Credential(site: password.site, user: "café", password: "saved secret")
        let equivalentName = try Credential.ManualEdit(address: url.absoluteString, user: "cafe\u{301}", password: "another secret")
        assert(equivalentName.conflicts(with: composedName))
        assert(!equivalentName.conflicts(with: manual.replacement))
        let normalizeName = try Credential.ManualEdit(address: "", user: "cafe\u{301}", password: "", original: composedName)
        assert(!normalizeName.conflicts(with: composedName))
        let oldData = Data(#"[{"host":"example.org","user":"test","password":"old-example-secret"}]"#.utf8)
        let legacy = try Credential.decodeSync(oldData, for: .legacy)
        assert(legacy.first?.site == .legacy("example.org"))
        assert(legacy.first?.canFill(url) == false)
        let legacyEdit = try Credential.ManualEdit(address: url.absoluteString, user: "updated", password: "", original: legacy[0])
        assert(legacyEdit.replacement.site == .legacy("example.org") && !legacyEdit.replacement.canFill(url))
        assert((try? Credential.decodeSync(oldData, for: .origin)) == nil)
        let originData = try Credential.encodeSync([password], for: .origin)
        let credentials = try Credential.decodeSync(originData, for: .origin)
        assert(credentials == [password])
        assert((try? Credential.decodeSync(originData, for: .legacy)) == nil)
        let invalid = Data(#"[{"origin":"https://www.example.org/a","user":"test","password":"example-secret"}]"#.utf8)
        assert((try? Credential.decodeSync(invalid, for: .origin)) == nil)
        let duplicate = try JSONSerialization.data(withJSONObject: [
            ["origin": origin.address, "user": "test", "password": "one"],
            ["origin": origin.address, "user": "test", "password": "two"],
        ])
        assert((try? Credential.decodeSync(duplicate, for: .origin)) == nil)
        assert((try? Credential.encodeSync([password] + legacy, for: .origin)) == nil)
        let edited = Credential(site: password.site, user: password.user, password: "local-edit")
        let remoteOnly = Credential(site: .origin(origin), user: "second", password: "remote-value")
        assert(Credential.join([edited], [password, remoteOnly]) == [edited, remoteOnly])
        let key = SymmetricKey(size: .bits256)
        let empty = Data("[]".utf8)
        let oldBox = try AES.GCM.seal(empty, using: key)
        let oldOpened = try AES.GCM.open(oldBox, using: key, authenticating: Credential.Scope.legacy.syncAuthenticationData)
        assert(oldOpened == empty)
        assert((try? AES.GCM.open(oldBox, using: key, authenticating: Credential.Scope.origin.syncAuthenticationData)) == nil)
        let newBox = try AES.GCM.seal(empty, using: key, authenticating: Credential.Scope.origin.syncAuthenticationData)
        assert((try? AES.GCM.open(newBox, using: key, authenticating: Credential.Scope.legacy.syncAuthenticationData)) == nil)
        print("Password origins, default ports, legacy records and encrypted payload boundaries passed")
    }
}
