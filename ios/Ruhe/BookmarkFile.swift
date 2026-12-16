import Foundation

/// Netscape HTML exchange, plus the Chromium profile file Brave and Chrome use for bookmarks.
enum BookmarkFile {
    private static let maximumBytes = 16 * 1024 * 1024

    static func parse(html: String) -> BookmarkCollection {
        let token = /(?is)<!--.*?(?:-->|$)|<h3\b[^>]*>(.*?)<\/h3\s*>|<a\s([^>]*)>(.*?)<\/a\s*>|<dl\b[^>]*>|<\/dl\s*>/
        var levels: [Bool] = []
        var path: [String] = []
        var heading: String?
        var entries: [Library.Entry] = []
        var folders: [[String]] = []
        for match in html.matches(of: token) {
            if entries.count + folders.count >= 50_000 { break }
            if let name = match.1 {
                heading = text(name)
            } else if let attributes = match.2, let label = match.3 {
                guard let href = attributes.firstMatch(of: /(?i)(?:^|\s)href\s*=\s*"([^"]*)"/)?.1,
                      let url = BrowserLink.webURL(URL(string: unescape(String(href)).trimmingCharacters(in: .whitespacesAndNewlines)))
                else { continue }
                let seconds = attributes.firstMatch(of: /(?i)(?:^|\s)add_date\s*=\s*"(\d+)"/)
                    .flatMap { Int64($0.1) }
                let date = seconds.map { Date(timeIntervalSince1970: Double($0)) } ?? .now
                let title = text(label)
                entries.append(.init(url: url, title: title.isEmpty ? url.absoluteString : title,
                                     date: date, folder: path.isEmpty ? nil : path))
            } else if match.0.lowercased().hasPrefix("<dl") {
                let name = heading.flatMap { Library.Entry.cleanFolder([$0]).first }
                if let name, path.count < 32 {
                    path.append(name)
                    folders.append(path)
                    levels.append(true)
                } else {
                    levels.append(false)
                }
                heading = nil
            } else if match.0.lowercased().hasPrefix("</dl") {
                if levels.popLast() == true { path.removeLast() }
                heading = nil
            }
        }
        return BookmarkCollection(entries: entries, folders: folders)
    }

    static func html(_ entries: [Library.Entry], folders: [[String]] = []) -> String {
        let groups = Dictionary(grouping: entries, by: \.folderPath)
        var children: [[String]: [String]] = [:]
        for path in BookmarkCollection(entries: entries, folders: folders).folders {
            if let name = path.last { children[Array(path.dropLast()), default: []].append(name) }
        }
        var rows: [String] = []
        func writeFolder(_ path: [String]) {
            let indent = String(repeating: "    ", count: path.count + 1)
            for entry in groups[path, default: []] {
                let date = Int64(exactly: entry.date.timeIntervalSince1970.rounded(.towardZero)) ?? 0
                rows.append("\(indent)<DT><A HREF=\"\(escape(entry.url.absoluteString))\" ADD_DATE=\"\(date)\">\(escape(entry.title))</A>")
            }
            for name in children[path, default: []] {
                rows.append("\(indent)<DT><H3>\(escape(name))</H3>")
                rows.append("\(indent)<DL><p>")
                writeFolder(path + [name])
                rows.append("\(indent)</DL><p>")
            }
        }
        writeFolder([])
        return """
            <!DOCTYPE NETSCAPE-Bookmark-file-1>
            <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
            <TITLE>Bookmarks</TITLE>
            <H1>Bookmarks</H1>
            <DL><p>
            \(rows.joined(separator: "\n"))
            </DL><p>

            """
    }

    /// Chrome and Brave store a single profile's bookmarks in an extensionless JSON file.
    static func chromiumFile(_ file: URL) -> BookmarkCollection? {
        read(file).flatMap(parseChromium)
    }

    static func chromiumProfileFolder(_ folder: URL) -> BookmarkCollection? {
        guard folder.isFileURL, (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              let data = try? SyncFile.read(at: folder.appending(path: "Bookmarks"), maximumBytes: maximumBytes)
        else { return nil }
        return parseChromium(data)
    }

    private static func parseChromium(_ data: Data) -> BookmarkCollection? {
        guard let root = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["roots"] as? [String: Any]
        else { return nil }
        var found: [Library.Entry] = []
        var folders: [[String]] = []
        func walk(_ value: Any?, path: [String], depth: Int) {
            guard depth < 64, found.count + folders.count < 50_000, let node = value as? [String: Any] else { return }
            let name = node["name"] as? String ?? ""
            if node["type"] as? String == "url", let url = BrowserLink.webURL(URL(string: node["url"] as? String ?? "")) {
                let raw = (node["date_added"] as? String).flatMap(Double.init)
                let date = raw.flatMap { value in
                    value.isFinite && value >= 11_644_473_600_000_000
                        ? Date(timeIntervalSince1970: value / 1_000_000 - 11_644_473_600) : nil
                } ?? .now
                found.append(.init(url: url, title: name.isEmpty ? url.absoluteString : name, date: date,
                                   folder: path.isEmpty ? nil : path))
            } else if let children = node["children"] as? [Any] {
                let folder = Library.Entry.cleanFolder(path + [name])
                if folder != path { folders.append(folder) }
                for child in children { walk(child, path: folder, depth: depth + 1) }
            }
        }
        for key in root.keys.sorted() { walk(root[key], path: [], depth: 0) }
        return BookmarkCollection(entries: found, folders: folders)
    }

    static func read(_ file: URL) -> Data? {
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maximumBytes + 1), data.count <= maximumBytes else { return nil }
        return data
    }

    private static func text(_ html: Substring) -> String {
        unescape(String(html.replacing(/<[^>]+>/, with: ""))).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func unescape(_ text: String) -> String {
        text.replacing(/&(amp|lt|gt|quot|apos|nbsp|#[0-9]{1,8}|#[xX][0-9a-fA-F]{1,8});/) { match in
            switch match.1 {
            case "amp": return "&"
            case "lt": return "<"
            case "gt": return ">"
            case "quot": return "\""
            case "apos": return "'"
            case "nbsp": return "\u{00a0}"
            default:
                let hex = match.1.dropFirst().first?.lowercased() == "x"
                let number = UInt32(match.1.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10)
                return number.flatMap(Unicode.Scalar.init).map(String.init) ?? String(match.0)
            }
        }
    }
}
