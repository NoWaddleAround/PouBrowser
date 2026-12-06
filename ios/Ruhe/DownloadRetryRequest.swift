import Foundation

/// A fresh GET can be replayed without the original request's body, credentials or byte range.
struct DownloadRetryRequest {
    let url: URL
    private let origin: WebsiteOrigin

    init?(_ original: URLRequest?) {
        guard let original, original.httpMethod == "GET", original.httpBody == nil, original.httpBodyStream == nil,
              original.value(forHTTPHeaderField: "Range") == nil,
              original.value(forHTTPHeaderField: "Authorization") == nil,
              original.value(forHTTPHeaderField: "Proxy-Authorization") == nil,
              let url = BrowserLink.webURL(original.url), let origin = WebsiteOrigin(url) else { return nil }
        self.url = url
        self.origin = origin
    }

    var request: URLRequest { URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData) }

    func includes(_ candidate: URL?) -> Bool { WebsiteOrigin(candidate) == origin }

    static func accepts(_ response: URLResponse, originalMIME: String? = nil) -> Bool {
        guard let http = response as? HTTPURLResponse else { return false }
        if let mime = http.mimeType?.lowercased(), ["text/html", "application/xhtml+xml"].contains(mime),
           originalMIME?.lowercased() != mime,
           http.value(forHTTPHeaderField: "Content-Disposition")?.split(separator: ";").first?
               .trimmingCharacters(in: .whitespaces).lowercased() != "attachment" { return false }
        return (200..<300).contains(http.statusCode) && ![204, 205, 206].contains(http.statusCode)
            && http.value(forHTTPHeaderField: "Content-Range") == nil
    }

    static func expectedFileSize(_ response: URLResponse) -> Int64? {
        guard let http = response as? HTTPURLResponse, http.expectedContentLength >= 0 else { return nil }
        if let encoding = http.value(forHTTPHeaderField: "Content-Encoding"), encoding.lowercased() != "identity" { return nil }
        return http.expectedContentLength
    }
}

/// A byte range belongs to one URL and one strongly validated representation.
struct DownloadRepresentation {
    let url: URL
    let length: Int64
    private let tag: String
    let mimeType: String?

    init?(_ response: URLResponse) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              DownloadRetryRequest.accepts(http, originalMIME: http.mimeType),
              let url = BrowserLink.webURL(http.url),
              let length = DownloadRetryRequest.expectedFileSize(http), length > 1,
              let tag = http.value(forHTTPHeaderField: "ETag"), Self.isStrong(tag) else { return nil }
        self.url = url
        self.length = length
        self.tag = tag
        mimeType = http.mimeType?.lowercased()
    }

    func request(after offset: Int64) -> URLRequest? {
        guard (1..<length).contains(offset) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        request.setValue(tag, forHTTPHeaderField: "If-Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return request
    }

    func suffixLength(_ response: URLResponse, after offset: Int64) -> Int64? {
        guard (1..<length).contains(offset), let http = response as? HTTPURLResponse, http.statusCode == 206,
              http.url?.absoluteString == url.absoluteString, http.mimeType?.lowercased() == mimeType,
              http.value(forHTTPHeaderField: "Content-Encoding").map({ $0.lowercased() == "identity" }) ?? true,
              http.value(forHTTPHeaderField: "ETag")?.utf8.elementsEqual(tag.utf8) == true,
              let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
              contentRange.lowercased() == "bytes \(offset)-\(length - 1)/\(length)" else { return nil }
        let remaining = length - offset
        guard http.value(forHTTPHeaderField: "Content-Length") == nil || http.expectedContentLength == remaining else { return nil }
        return remaining
    }

    private static func isStrong(_ tag: String) -> Bool {
        let bytes = tag.utf8
        return (2...1024).contains(bytes.count) && bytes.first == 34 && bytes.last == 34 &&
            bytes.dropFirst().dropLast().allSatisfy { $0 == 33 || (35...126).contains($0) }
    }
}
