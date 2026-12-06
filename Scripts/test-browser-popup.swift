// swiftc ios/Ruhe/BrowserPopup.swift Scripts/test-browser-popup.swift -o /tmp/pou-popup-test && /tmp/pou-popup-test
import Foundation

@main
struct TestBrowserPopup {
    static func main() {
        let opener = URL(string: "https://shop.example/login")!
        let paypal = BrowserPopup(opener: opener, provider: .paypal)
        let siteException = BrowserPopup(opener: opener, provider: nil)

        assert(BrowserPopup.provider(for: URL(string: "https://www.paypal.com/checkoutnow")) == .paypal)
        assert(BrowserPopup.provider(for: URL(string: "https://appleid.apple.com/auth/authorize")) == .apple)
        for address in ["http://www.paypal.com", "https://www.paypal.com.other.example",
                        "https://www.paypal.com:7443", "https://user@appleid.apple.com"] {
            assert(BrowserPopup.provider(for: URL(string: address)) == nil)
        }

        assert(paypal.allows(URL(string: "https://www.paypal.com/checkoutnow")!))
        assert(paypal.allows(URL(string: "https://shop.example:443/finished")!))
        assert(!paypal.allows(URL(string: "https://shop.example:7443/finished")!))
        assert(!paypal.allows(URL(string: "https://other.shop.example/finished")!))
        assert(!paypal.allows(URL(string: "https://appleid.apple.com/auth/authorize")!))
        assert(siteException.allows(URL(string: "about:blank")!))
        assert(siteException.allows(URL(string: "https://other.shop.example/finished")!))
        assert(!siteException.allows(URL(string: "http://other.shop.example/finished")!))
        assert(!siteException.allows(URL(string: "file:///Users/example")!))

        assert(BrowserPopup.isGoogleAuthorization(URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!))
        assert(!BrowserPopup.isGoogleAuthorization(URL(string: "https://accounts.google.com.other.example/o/oauth2/v2/auth")!))
        assert(!BrowserPopup.isGoogleAuthorization(URL(string: "https://accounts.google.com/ServiceLogin")!))
        print("Browser popup policy passed")
    }
}
