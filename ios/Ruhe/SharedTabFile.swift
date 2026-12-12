import Foundation

enum SharedTabFile {
    static let maximumBytes = 512 * 1024
    static let maximumDevices = 24
    static let maximumDeviceFiles = 64
    private static let maximumTabs = 100
    private static let prefix = "PouBrowser-Tabs-"
    private static let suffix = ".json"
    private struct Document: Codable {
        var format = 1
        let tabs: [String]
    }

    static func name(for id: UUID) -> String { prefix + id.uuidString.lowercased() + suffix }

    static func deviceID(in name: String) -> UUID? {
        guard name.hasPrefix(prefix), name.hasSuffix(suffix),
              let id = UUID(uuidString: String(name.dropFirst(prefix.count).dropLast(suffix.count))),
              Self.name(for: id) == name else { return nil }
        return id
    }

    static func address(_ raw: String) -> URL? {
        guard raw.utf8.count <= 2048, !raw.contains("\\"),
              raw.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              var parts = URLComponents(string: raw), let scheme = parts.scheme?.lowercased(),
              raw.lowercased().hasPrefix(scheme + "://"), BrowserLink.webURL(parts.url) != nil else { return nil }
        parts.scheme = scheme
        parts.query = nil
        parts.fragment = nil
        if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
        guard let url = parts.url, url.absoluteString.utf8.count <= 2048 else { return nil }
        return url
    }

    static func encode(_ urls: [URL]) throws -> Data {
        try encode(document(for: urls))
    }

    private static func document(for urls: [URL]) -> Document {
        Document(tabs: unique(urls.compactMap { address($0.absoluteString) }).map(\.absoluteString))
    }

    private static func encode(_ document: Document) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(document)
    }

    static func decode(_ data: Data) throws -> [URL] {
        guard data.count <= maximumBytes else { throw CocoaError(.fileReadCorruptFile) }
        let document = try JSONDecoder().decode(Document.self, from: data)
        let urls = document.tabs.compactMap(address)
        guard document.format == 1, document.tabs.count <= maximumTabs, urls.count == document.tabs.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return unique(urls)
    }

    #if os(macOS)
    static func snapshot(_ urls: [URL]) throws -> Data? {
        let document = document(for: urls)
        guard !document.tabs.isEmpty else { return nil }
        return try encode(document)
    }

    static func read(_ file: URL) throws -> [URL] {
        guard file.isFileURL, let data = try SyncFile.coordinatedRead(at: file, maximumBytes: maximumBytes) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return try decode(data)
    }
    #endif

    private static func unique(_ urls: [URL]) -> [URL] {
        var seen = Set<URL>()
        var tabs: [URL] = []
        for url in urls where seen.insert(url).inserted {
            tabs.append(url)
            if tabs.count == maximumTabs { break }
        }
        return tabs
    }
}
