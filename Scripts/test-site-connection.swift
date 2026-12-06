import Foundation

@main
struct TestSiteConnection {
    static func main() {
        func origin(_ address: String) -> WebsiteOrigin? { WebsiteOrigin(URL(string: address)) }
        let standard = origin("https://Bücher.example:443/a?secret=hidden#anchor")!
        let differentPort = origin("https://xn--bcher-kva.example:8443/")!
        assert(standard.address == "https://xn--bcher-kva.example")
        assert(origin("https://XN--BCHER-KVA.EXAMPLE/") == standard)
        assert(origin("http://[::1]:8090/a")?.address == "http://[::1]:8090")
        assert(origin("https://user:pass@example.com/") == nil)
        assert(origin("file:///somewhere") == nil)

        assert(standard.isCurrentDocument(committed: standard, visible: standard, loading: false))
        assert(!standard.isCurrentDocument(committed: differentPort, visible: standard, loading: false))
        assert(!standard.isCurrentDocument(committed: standard, visible: differentPort, loading: false))
        assert(!standard.isCurrentDocument(committed: standard, visible: standard, loading: true))
        assert(WebsiteOrigin.certificateLabel("A\u{202e}BC\nDEF") == "ABCDEF")
        let website = "https://example.test"
        let alternate = "https://example.test:8443"
        var rules = SitePermissionRules(saved: nil, legacyBlocks: ["https://example.test:443": ["camera", "invalid"]])
        assert(rules.origins == [website])
        assert(rules.decision(for: [.camera, .microphone], on: website, privateBrowsing: false) == .block)
        assert(rules.decision(for: [.camera], on: alternate, privateBrowsing: false) == .ask)
        assert(rules.set([.camera: .allow], on: website))
        assert(rules.decision(for: [.camera], on: website, privateBrowsing: false) == .allow)
        assert(rules.decision(for: [.camera], on: website, privateBrowsing: true) == .ask)
        assert(rules.decision(for: [.camera, .microphone], on: website, privateBrowsing: false) == .ask)
        assert(!rules.set([.camera: .allow], on: "http://example.test"))
        assert(!rules.set([.camera: .allow], on: "https://example.test/path"))
        assert(SitePermission.origin(scheme: "http", host: "::1", port: 8765) == "http://[::1]:8765")
        let restored = SitePermissionRules(saved: rules.stored, legacyBlocks: [website: ["camera"]])
        assert(restored.choice(.camera, on: website) == .allow)
        assert(rules.set([.camera: .ask], on: website))
        assert(SitePermissionRules(saved: rules.stored, legacyBlocks: [website: ["camera"]]).origins.isEmpty)
        print("Website origin labels and certificate association passed")
    }
}
