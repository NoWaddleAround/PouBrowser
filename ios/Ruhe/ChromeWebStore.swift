#if os(macOS)
import Foundation

enum ChromeWebStore {
    struct Item: Equatable, Sendable {
        let id: String

        init?(page: URL) {
            guard ChromeWebStore.secureHost(page, "chromewebstore.google.com") else { return nil }
            let parts = page.path(percentEncoded: true).split(separator: "/")
            guard (2...3).contains(parts.count), parts.first == "detail", let id = parts.last else { return nil }
            self.init(id: String(id))
        }

        init?(id: String) {
            guard id.utf8.count == 32, id.utf8.allSatisfy({ (97...112).contains($0) }) else { return nil }
            self.id = id
        }

        init?(signedID: Data) {
            guard signedID.count == 16 else { return nil }
            id = String(decoding: signedID.flatMap { [97 + ($0 >> 4), 97 + ($0 & 15)] }, as: UTF8.self)
        }

        var signedID: Data {
            let digits = Array(id.utf8.map { $0 - 97 })
            return Data(stride(from: 0, to: digits.count, by: 2).map { digits[$0] << 4 | digits[$0 + 1] })
        }

        var downloadURL: URL {
            var url = URLComponents()
            url.scheme = "https"
            url.host = "clients2.google.com"
            url.path = "/service/update2/crx"
            url.queryItems = [
                URLQueryItem(name: "response", value: "redirect"),
                URLQueryItem(name: "acceptformat", value: "crx3"),
                URLQueryItem(name: "prodversion", value: "158.0.0.0"),
                URLQueryItem(name: "x", value: "id=\(id)&installsource=ondemand&uc")
            ]
            return url.url!
        }
    }

    static func allowsDownload(_ url: URL) -> Bool {
        let path = url.path(percentEncoded: true)
        if secureHost(url, "clients2.google.com") { return path == "/service/update2/crx" }
        if secureHost(url, "clients2.googleusercontent.com") {
            return path.hasPrefix("/crx/blobs/") || path.hasPrefix("/crx/download/")
        }
        return secureHost(url, "chrome.google.com") && path.hasPrefix("/webstore/download/")
    }

    static func isNewer(_ candidate: String, than installed: String) -> Bool {
        func version(_ text: String) -> [UInt16]? {
            let parts = text.split(separator: ".", omittingEmptySubsequences: false)
            guard (1...4).contains(parts.count) else { return nil }
            let numbers = parts.compactMap { part -> UInt16? in
                guard !part.isEmpty, part.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
                return UInt16(part)
            }
            guard numbers.count == parts.count else { return nil }
            return numbers + Array(repeating: 0, count: 4 - numbers.count)
        }
        guard let candidate = version(candidate), let installed = version(installed) else { return false }
        return installed.lexicographicallyPrecedes(candidate)
    }

    private static func secureHost(_ url: URL, _ host: String) -> Bool {
        url.scheme?.lowercased() == "https" && url.host()?.lowercased() == host
            && (url.port == nil || url.port == 443) && url.user() == nil && url.password() == nil
    }

    static func fetch(_ item: Item) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: item.downloadURL, delegate: Redirects())
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let url = http.url, allowsDownload(url) else {
            throw URLError(.badServerResponse)
        }
        let limit = WebExtensionPackage.packageBytes
        guard http.expectedContentLength <= limit else { throw WebExtensionPackage.ValidationError.tooLarge }
        var package = Data()
        for try await byte in bytes {
            guard package.count < limit else { throw WebExtensionPackage.ValidationError.tooLarge }
            package.append(byte)
            if package.count == WebExtensionCRX.magic.count, package != WebExtensionCRX.magic {
                throw WebExtensionPackage.ValidationError.invalidCRX
            }
        }
        return package
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard let url = request.url, ChromeWebStore.allowsDownload(url) else { return nil }
            return URLRequest(url: url)
        }
    }
}
#endif
