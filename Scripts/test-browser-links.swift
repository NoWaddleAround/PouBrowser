// swiftc ios/Ruhe/BrowserLink.swift Scripts/test-browser-links.swift -o /tmp/pou-link-test && /tmp/pou-link-test
import Foundation

@main
struct TestBrowserLinks {
    static func main() {
        let link = URL(string: "https://example.org/path")!
        assert(BrowserLink.newTabDestination(link, method: "GET", isLink: true) == link)
        assert(BrowserLink.newTabDestination(link, method: "get", isLink: true) == link)
        assert(BrowserLink.newTabDestination(link, method: "POST", isLink: true) == nil)
        assert(BrowserLink.newTabDestination(link, method: "GET", isLink: false) == nil)
        let frame = URL(string: "https://example.org/source")!
        let revision = UUID()
        let activation = BrowserLink.Activation(source: frame, mainFrame: true, link: link, revision: revision, capturedAt: 20)
        assert(activation.matches(source: frame, mainFrame: true, target: link, requireLink: true, revision: revision, now: 20.25))
        assert(!activation.matches(source: frame, mainFrame: true, target: URL(string: "https://example.org/other")!, requireLink: true, revision: revision, now: 20.25))
        assert(!activation.matches(source: frame, mainFrame: false, target: link, requireLink: true, revision: revision, now: 20.25))
        assert(!activation.matches(source: URL(string: "https://example.org/another-frame")!, mainFrame: true, target: link, requireLink: true, revision: revision, now: 20.25))
        assert(!activation.matches(source: frame, mainFrame: true, target: link, requireLink: true, revision: UUID(), now: 20.25))
        assert(!activation.matches(source: frame, mainFrame: true, target: link, requireLink: true, revision: revision, now: 21.01))
        assert(activation.matches(source: frame, mainFrame: true, target: URL(string: "https://example.org/login")!, requireLink: false, revision: revision, now: 20.25))

        let visibleTab = NSObject(), anotherTab = NSObject(), webView = NSObject()
        let tabID = ObjectIdentifier(visibleTab), otherTabID = ObjectIdentifier(anotherTab), viewID = ObjectIdentifier(webView)
        let share = BrowserLink.PageShare(address: link, tab: tabID, revision: revision, documentView: viewID)!
        assert(share.matches(tab: tabID, revision: revision, address: link, view: viewID))
        assert(!share.matches(tab: otherTabID, revision: revision, address: link, view: viewID))
        assert(!share.matches(tab: tabID, revision: UUID(), address: link, view: viewID))
        assert(!share.matches(tab: tabID, revision: revision, address: frame, view: viewID))
        assert(!share.matches(tab: tabID, revision: revision, address: link, view: nil))
        assert(!share.matches(tab: tabID, revision: revision, address: link, view: otherTabID))
        assert(share.includesDocument(viewID))
        assert(!share.includesDocument(otherTabID))
        let linkOnly = BrowserLink.PageShare(address: link, tab: tabID, revision: revision, documentView: nil)!
        assert(linkOnly.matches(tab: tabID, revision: revision, address: link, view: viewID))
        assert(!linkOnly.includesDocument(viewID))
        assert(BrowserLink.PageShare(address: URL(string: "file:///tmp/test"), tab: tabID, revision: revision, documentView: nil) == nil)
        assert(BrowserLink.PageShare(address: URL(string: "https://u:p@example.org/"), tab: tabID, revision: revision, documentView: nil) == nil)

        assert(BrowserLink.clickDestination(command: false, shift: false, middle: false, option: false) == .current)
        assert(BrowserLink.clickDestination(command: true, shift: false, middle: false, option: false) == .backgroundTab)
        assert(BrowserLink.clickDestination(command: false, shift: false, middle: true, option: false) == .backgroundTab)
        assert(BrowserLink.clickDestination(command: true, shift: true, middle: false, option: false) == .foregroundTab)
        assert(BrowserLink.clickDestination(command: false, shift: false, middle: false, option: true) == .preview)
        assert(BrowserLink.MenuAction.available(isPrivate: false, isBlocked: false, canSplit: true).first == .background)
        assert(BrowserLink.MenuAction.available(isPrivate: true, isBlocked: false, canSplit: false) == [.background, .newTab, .download, .copyClean])
        assert(BrowserLink.MenuAction.available(isPrivate: false, isBlocked: true, canSplit: true) == [.copyClean])

        assert(BrowserLink.address(" example.org/path ") == link)
        assert(BrowserLink.address("http://localhost:8765/")?.port == 8765)
        assert(BrowserLink.address("localhost:8765/")?.port == 8765)
        assert(BrowserLink.address("[::1]:8765/")?.port == 8765)
        assert(BrowserLink.address("example.org/help?next=https://example.com")?.host == "example.org")
        let external = URL(string: "http://example.org:8080/callback?token=a%2Bb#resume")!
        assert(BrowserLink.webURL(external) == external)
        let tracked = URL(string: "https://example.org/a?utm_source=fixture&x=a%2Bb&%66bclid=fixture&x=%2f#section")!
        assert(BrowserLink.cleanPageLink(tracked) == "https://example.org/a?x=a%2Bb&x=%2f#section")
        let allTracking = URL(string: "https://example.org/a?gclid=fixture#section")!
        assert(BrowserLink.cleanPageLink(allTracking) == "https://example.org/a#section")
        for protected in ["https://example.org/%6cogin?utm_source=fixture", "https://example.org/a?utm_source=fixture&%73ignature=dummy"] {
            assert(BrowserLink.cleanPageLink(URL(string: protected)) == protected)
        }
        assert(BrowserLink.cleanPageLink(URL(string: "https://user:pass@example.org/")) == nil)
        assert(BrowserLink.cleanPageLink(URL(string: "file:///tmp/test")) == nil)
        assert(BrowserLink.webURL(URL(string: "https://example.org:")) != nil)
        for invalid in ["https://", "https://@example.org", "https://example.org:0", "https://example.org:65536",
                        "https://example.org:922337203685477580812345", "file:///tmp/test", "ftp://example.org"] {
            assert(BrowserLink.webURL(URL(string: invalid)) == nil, invalid)
        }
        for invalid in ["file:///tmp/test", "file:/tmp/test", "javascript:/example", "https://user:pass@example.org",
                        "https://example.org:65536", "some words", "example.org\\other.example"] {
            assert(BrowserLink.address(invalid) == nil, invalid)
        }
        print("Browser link, explicit activation and startup address rules passed")
    }
}
