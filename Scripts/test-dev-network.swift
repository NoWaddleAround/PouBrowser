import Foundation

@main
struct TestDevNetwork {
    static func main() throws {
        let origin = WebsiteOrigin(URL(string: "https://example.test:8443"))!
        let json = """
            {"origin":"https://example.test:8443","navigation":{"firstByte":41,"load":173},
             "document":{"url":"https://example.test:8443/index?secret=hidden","start":0,"duration":173,
                         "initiator":"document","bytes":1234,"status":200,"protocol":"h2","receive":12},
             "resources":[{"url":"https://user:password@other.test/image?token=hidden#f","start":6,"duration":18,
                         "initiator":"img","bytes":0,"status":0,"protocol":"h3"}],"limited":false}
            """
        let snapshot = DevNetworkSnapshot.read(json, origin: origin)!
        assert(snapshot.navigation.firstByte == 41 && snapshot.navigation.firstContentfulPaint == nil)
        assert(snapshot.document?.url == "https://example.test:8443/index" && snapshot.document?.status == 200)
        assert(snapshot.document?.receive == 12 && snapshot.document?.protocolName == "h2")
        let resource = snapshot.resources[0]
        assert(resource.url == "https://other.test/image" && resource.start == 6 && resource.duration == 18)
        assert(resource.bytes == 0 && resource.status == nil)
        assert(DevNetworkSnapshot.read(json, origin: WebsiteOrigin(URL(string: "https://example.test"))!) == nil)
        assert(DevNetworkSnapshot.read(json.replacingOccurrences(of: "duration\":18", with: "duration\":-1"), origin: origin) == nil)
        assert(DevNetworkSnapshot.read(json.replacingOccurrences(of: ":8443/index", with: ":8444/index"), origin: origin) == nil)
        assert(DevResource.address(URL(string: "javascript:alert(1)")!) == nil)
        assert(DevResource.address(URL(string: "https://example.test:65536/path")!) == nil)
        var protection = BrowserProtectionLog()
        protection.record(.blockedSite, URL(string: "https://user:password@other.test:8443/private/file?token=hidden#f"))
        protection.record(.externalApp, URL(string: "example-app:secret"))
        assert(protection.count == 2)
        assert(protection.events[0].reason == .blockedSite)
        assert(protection.events[0].origin == "https://other.test:8443")
        assert(protection.events[1].reason == .externalApp && protection.events[1].origin == nil)
        for _ in 0..<150 { protection.record(.popup, nil) }
        assert(protection.count == 152 && protection.events.count == 100)
        print("Network snapshot and protection log validate origins, bounds and address redaction")
    }
}
