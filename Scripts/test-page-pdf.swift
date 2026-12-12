import AppKit
import PDFKit
import WebKit

@MainActor
private final class PageLoader: NSObject, WKNavigationDelegate {
    var pending: CheckedContinuation<Void, Error>?

    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        pending?.resume()
        pending = nil
    }

    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        pending?.resume(throwing: error)
        pending = nil
    }
}

@main struct TestPagePDF {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 900, height: 700), configuration: configuration)
        let window = NSWindow(contentRect: webView.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = webView
        let loader = PageLoader()
        webView.navigationDelegate = loader
        let body = (1...240).map { "<p>Export test line \($0)</p>" }.joined()
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            loader.pending = done
            webView.loadHTMLString("<html><body>\(body)</body></html>", baseURL: nil)
        }
        let target = URL(fileURLWithPath: CommandLine.arguments[1])
        try await PagePDF.render(webView, title: "Test page", to: target)
        guard let document = PDFDocument(url: target), document.pageCount > 1,
              document.string?.contains("Export test line 240") == true else {
            throw CocoaError(.fileReadCorruptFile)
        }
        print("PDF includes all \(document.pageCount) pages and the final line")
    }
}
