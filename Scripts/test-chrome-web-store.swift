import Foundation

@main
struct TestChromeWebStore {
    static func main() throws {
        let id = "abcdefghijklmnopabcdefghijklmnop"
        let item = ChromeWebStore.Item(page: URL(string: "https://chromewebstore.google.com/detail/example/\(id)?hl=de")!)
        precondition(item?.id == id)
        precondition(item?.signedID == Data([0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef,
                                             0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef]))
        for invalid in [
            "http://chromewebstore.google.com/detail/\(id)",
            "https://chromewebstore.google.com.example.test/detail/\(id)",
            "https://chromewebstore.google.com@outside.test/detail/\(id)",
            "https://chromewebstore.google.com:444/detail/\(id)",
            "https://chromewebstore.google.com/search/\(id)",
            "https://chromewebstore.google.com/detail/\(id)/extra/path"
        ] {
            precondition(ChromeWebStore.Item(page: URL(string: invalid)!) == nil)
        }
        let endpoint = URLComponents(url: item!.downloadURL, resolvingAgainstBaseURL: false)!
        precondition(endpoint.host == "clients2.google.com" && endpoint.path == "/service/update2/crx")
        precondition(endpoint.queryItems?.contains(URLQueryItem(name: "acceptformat", value: "crx3")) == true)
        precondition(endpoint.queryItems?.contains(URLQueryItem(name: "x", value: "id=\(id)&installsource=ondemand&uc")) == true)
        for (link, allowed) in [
            ("https://clients2.googleusercontent.com/crx/blobs/example/extension.crx", true),
            ("https://chrome.google.com/webstore/download/example", true),
            ("http://clients2.googleusercontent.com/crx/blobs/example", false),
            ("https://clients2.googleusercontent.com/not-a-package", false),
            ("https://clients2.googleusercontent.com.example.test/crx/blobs/example", false),
            ("https://clients2.googleusercontent.com:444/crx/blobs/example", false),
            ("https://secret@clients2.googleusercontent.com/crx/blobs/example", false)
        ] {
            precondition(ChromeWebStore.allowsDownload(URL(string: link)!) == allowed)
        }
        precondition(ChromeWebStore.isNewer("2", than: "1.99"))
        precondition(ChromeWebStore.isNewer("1.10.0.1", than: "1.9.9.9"))
        precondition(!ChromeWebStore.isNewer("1.5", than: "1.5.0.0"))
        precondition(!ChromeWebStore.isNewer("1.4", than: "1.5"))
        precondition(!ChromeWebStore.isNewer("3..0", than: "1"))
        precondition(!ChromeWebStore.isNewer("65536", than: "1"))
        print("Chrome Web Store item, request and redirect validation passed")
    }
}
