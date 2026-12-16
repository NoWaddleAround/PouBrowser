import AppKit
import WebKit

@MainActor private final class MarkerPage: NSObject, WKNavigationDelegate {
    let view: WKWebView
    private var loading: CheckedContinuation<Void, Error>?

    init(store: WKWebsiteDataStore) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        view = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        view.navigationDelegate = self
    }

    func load(_ url: URL? = nil) async throws {
        try await withCheckedThrowingContinuation { loading in
            self.loading = loading
            if let url { view.load(URLRequest(url: url)) }
            else { view.loadHTMLString("<title>Website data test</title>", baseURL: URL(string: "https://example.test/")) }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading?.resume()
        loading = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        loading?.resume(throwing: error)
        loading = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }
}

@main struct TestProfileWebsiteData {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        if CommandLine.arguments.dropFirst().first == "--loopback" {
            // WebKit creates the two named stores in the isolated test home.
            guard ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]?.isEmpty == false else {
                throw CocoaError(.validationMissingMandatoryProperty)
            }
            try await checkPersistentStores()
            return
        }
        await checkIsolation()
        try await checkLocalStorage()
        print("Website data removal cleared cookies, Local Storage and Cache Storage only in the chosen store")
    }

    @MainActor private static func checkPersistentStores() async throws {
        let target = ProfileWebsiteData(store: WKWebsiteDataStore(forIdentifier: UUID()))
        let otherStore = WKWebsiteDataStore(forIdentifier: UUID())
        let targetPage = MarkerPage(store: target.store)
        let otherPage = MarkerPage(store: otherStore)
        let fixture = URL(string: "http://127.0.0.1:8765/storage.html")!
        let marker = "/profile-cache-marker.txt?\(UUID().uuidString)"

        for page in [targetPage, otherPage] {
            try await page.load(fixture)
            _ = try await page.view.callAsyncJavaScript(
                "return (await navigator.serviceWorker.register('/storage-worker.js', { scope: '/storage-test/a/' })).scope;",
                contentWorld: .page)
            let count = try await workerCount(page)
            precondition(count == 1, "Expected one service worker in each store")
        }
        let first = try await cacheMarker(targetPage, marker)
        let second = try await cacheMarker(otherPage, marker)
        let firstCached = try await cacheMarker(targetPage, marker)
        let secondCached = try await cacheMarker(otherPage, marker)
        precondition(first != second && first == firstCached && second == secondCached, "Expected isolated HTTP cache hits")

        await target.clear()
        let clearedPage = MarkerPage(store: target.store)
        let untouchedPage = MarkerPage(store: otherStore)
        try await clearedPage.load(fixture)
        try await untouchedPage.load(fixture)
        let targetWorkers = try await workerCount(clearedPage)
        let otherWorkers = try await workerCount(untouchedPage)
        precondition(targetWorkers == 0 && otherWorkers == 1, "Service worker removal crossed profile boundary or did not complete")
        let targetCache = try await cacheMarker(clearedPage, marker)
        let otherCache = try await cacheMarker(untouchedPage, marker)
        precondition(targetCache != first && otherCache == second, "HTTP cache removal crossed profile boundary or did not complete")
        print("Persistent profiles: Service Workers and HTTP cache cleared only in the chosen store")
    }

    @MainActor private static func workerCount(_ page: MarkerPage) async throws -> Int? {
        try await page.view.callAsyncJavaScript("return (await navigator.serviceWorker.getRegistrations()).length;", contentWorld: .page) as? Int
    }

    @MainActor private static func cacheMarker(_ page: MarkerPage, _ path: String) async throws -> String {
        let value = try await page.view.callAsyncJavaScript(
            "const response = await fetch(path); if (!response.ok) throw Error(response.status); return await response.text();",
            arguments: ["path": path], contentWorld: .page)
        guard let marker = value as? String else { throw CocoaError(.fileReadCorruptFile) }
        return marker
    }

    @MainActor private static func checkIsolation() async {
        let target = ProfileWebsiteData(store: .nonPersistent())
        let otherStore = WKWebsiteDataStore.nonPersistent()
        let privateStore = WKWebsiteDataStore.nonPersistent()

        await setMarker("first", in: target.store)
        await setMarker("second", in: otherStore)
        await setMarker("private", in: privateStore)
        let before = await marker(in: target.store)
        precondition(before == "first")

        async let first: Void = target.clear()
        async let second: Void = target.clear()
        _ = await (first, second)

        let removed = await marker(in: target.store)
        let retainedProfile = await marker(in: otherStore)
        let retainedPrivate = await marker(in: privateStore)
        precondition(removed == nil && retainedProfile == "second" && retainedPrivate == "private")
        precondition(!target.isClearing)
    }

    @MainActor private static func checkLocalStorage() async throws {
        let target = ProfileWebsiteData(store: .nonPersistent())
        let targetPage = MarkerPage(store: target.store)
        let otherPage = MarkerPage(store: .nonPersistent())
        try await targetPage.load()
        try await otherPage.load()
        _ = try await targetPage.view.evaluateJavaScript("localStorage.setItem('pou_fixture', 'first')")
        _ = try await otherPage.view.evaluateJavaScript("localStorage.setItem('pou_fixture', 'second')")
        for page in [targetPage, otherPage] {
            let cached = try await page.view.callAsyncJavaScript(
                "const cache = await caches.open('pou_fixture'); await cache.put('/marker', new Response('fixture')); return await caches.has('pou_fixture');",
                contentWorld: .page)
            precondition(cached as? Bool == true)
        }
        let before = try await targetPage.view.evaluateJavaScript("localStorage.getItem('pou_fixture')")
        precondition(before as? String == "first")
        await target.clear()
        let targetStorage = try await targetPage.view.evaluateJavaScript("localStorage.getItem('pou_fixture')")
        let otherStorage = try await otherPage.view.evaluateJavaScript("localStorage.getItem('pou_fixture')")
        precondition(targetStorage as? String == nil && otherStorage as? String == "second")
        let targetCache = try await targetPage.view.callAsyncJavaScript("return await caches.has('pou_fixture');", contentWorld: .page)
        let otherCache = try await otherPage.view.callAsyncJavaScript("return await caches.has('pou_fixture');", contentWorld: .page)
        precondition(targetCache as? Bool == false && otherCache as? Bool == true)
    }

    @MainActor private static func setMarker(_ value: String, in store: WKWebsiteDataStore) async {
        let cookie = HTTPCookie(properties: [.name: "pou_fixture", .value: value, .domain: "example.test",
                                             .path: "/", .expires: Date.now.addingTimeInterval(600)])!
        await store.httpCookieStore.setCookie(cookie)
    }

    @MainActor private static func marker(in store: WKWebsiteDataStore) async -> String? {
        await store.httpCookieStore.allCookies().first { $0.name == "pou_fixture" }?.value
    }
}
