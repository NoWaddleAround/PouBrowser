import Darwin
import Foundation

/// A completed download in the profile's download directory. No source URL or credentials are kept.
struct DownloadReceipt: Codable, Identifiable {
    static let historyLimit = 250
    private static let attribute = "com.nowaddlearound.poubrowser.download-id"
    let id: UUID
    let name: String
    let date: Date
    var folderBookmark: Data?

    static func read(_ data: Data?) -> [Self] {
        guard let data, let rows = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        var seen = Set<UUID>()
        var result = [Self]()
        for row in rows where isLeaf(row.name) && seen.insert(row.id).inserted {
            result.append(row)
            if result.count == historyLimit { break }
        }
        return result
    }

    static func fileName(_ suggestion: String) -> String {
        let leaf = suggestion.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }.last ?? ""
        let normalized = String(leaf.unicodeScalars.filter { !hidden($0) }).trimmingCharacters(in: .whitespacesAndNewlines)
        let clean = String(normalized.drop(while: { $0 == "." || $0.isWhitespace })).trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return "Download" }
        if clean.utf8.count <= 220 { return clean }
        let ext = (clean as NSString).pathExtension
        let suffix = !ext.isEmpty && ext.utf8.count <= 20 ? "." + ext : ""
        var count = suffix.utf8.count
        let base = clean.dropLast(suffix.count).prefix { character in
            count += character.utf8.count
            return count <= 220
        }
        return (base.isEmpty ? "Download" : String(base)) + suffix
    }

    func availableFile(in folder: URL) -> URL? {
        guard folder.isFileURL, Self.isLeaf(name) else { return nil }
        let file = folder.appending(path: name, directoryHint: .notDirectory)
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        let expected = Array(id.uuidString.utf8)
        var stored = [UInt8](repeating: 0, count: expected.count)
        let size = stored.withUnsafeMutableBytes {
            getxattr(file.path(percentEncoded: false), Self.attribute, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        return size == expected.count && stored == expected ? file : nil
    }

    static func identify(_ file: URL, as id: UUID) throws {
        let bytes = Array(id.uuidString.utf8)
        let result = bytes.withUnsafeBytes {
            setxattr(file.path(percentEncoded: false), attribute, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    static func publish(_ source: URL, as name: String, in folder: URL, prepare: (URL) throws -> Void = { _ in }) throws -> URL {
        guard source.isFileURL, folder.isFileURL, isLeaf(name) else { throw CocoaError(.fileWriteInvalidFileName) }
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        // A cross-volume copy can expose partial data. Copy under a temporary name on the destination volume first.
        let staging = folder.appending(path: ".poubrowser-\(UUID().uuidString)", directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }
        let ready = staging.appending(path: name, directoryHint: .notDirectory)
        try manager.moveItem(at: source, to: ready)
        try prepare(ready)
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        for number in 1...1000 {
            let leaf = number == 1 ? name : "\(stem) \(number)\(suffix)"
            let target = folder.appending(path: leaf, directoryHint: .notDirectory)
            if renamex_np(ready.path(percentEncoded: false), target.path(percentEncoded: false), UInt32(RENAME_EXCL)) == 0 { return target }
            let code = errno
            if code != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    private static func isLeaf(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 240 && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\\") &&
            !name.unicodeScalars.contains(where: hidden)
    }

    private static func hidden(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.controlCharacters.contains(scalar) || (0x202A...0x202E).contains(scalar.value) ||
            (0x2066...0x2069).contains(scalar.value)
    }
}
