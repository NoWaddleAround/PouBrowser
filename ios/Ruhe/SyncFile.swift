import CoreFoundation
import Darwin
import Foundation

struct SyncFile {
    private enum FileError: Error { case invalidDocument, notRegularFile, tooLarge }
    private static let maximumBytes = 16 * 1024 * 1024

    private let root: [String: Any]
    private var parts: [String: Any]

    init(_ data: Data?) throws {
        guard let data else {
            root = ["format": 1]
            parts = [:]
            return
        }
        guard data.count <= Self.maximumBytes else { throw FileError.tooLarge }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Self.number(root["format"]) == 1, let parts = root["parts"] as? [String: Any] else {
            throw FileError.invalidDocument
        }
        for part in ["bookmarks", "blockedSites", "unfilteredSites", "scriptlessSites", "passwords", "originPasswords"] {
            guard let value = parts[part] else { continue }
            guard let entry = value as? [String: Any], let stamp = Self.number(entry["updated"]), stamp > 0 else {
                throw FileError.invalidDocument
            }
            let valid: Bool
            switch part {
            case "bookmarks":
                valid = (entry["data"] as? [[String: Any]])?.allSatisfy {
                    guard let text = $0["url"] as? String else { return false }
                    return BrowserLink.webURL(URL(string: text)) != nil &&
                        ($0["folder"] == nil || Self.validFolder($0["folder"], allowRoot: true))
                } == true && (entry["folders"] == nil || (entry["folders"] as? [[String]])?.allSatisfy {
                    Self.validFolder($0, allowRoot: false)
                } == true)
            case "passwords", "originPasswords":
                valid = entry["data"] is String && entry["salt"] is String
            default:
                valid = entry["data"] is [String]
            }
            guard valid else { throw FileError.invalidDocument }
        }
        self.root = root
        self.parts = parts
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    private static func validFolder(_ value: Any?, allowRoot: Bool) -> Bool {
        guard let path = value as? [String] else { return false }
        return path.count <= 32 && (allowRoot || !path.isEmpty)
    }

    subscript(part: String) -> [String: Any]? { parts[part] as? [String: Any] }

    mutating func update(_ part: String, with entry: [String: Any]) {
        parts[part] = (self[part] ?? [:]).merging(entry) { _, value in value }
    }

    func encoded() throws -> Data {
        var document = root
        document["parts"] = parts
        let data = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys])
        guard data.count <= Self.maximumBytes else { throw FileError.tooLarge }
        return data
    }

    /// Cloud folders may hold only a placeholder: the coordinator can request its download before reading.
    static func coordinatedRead(at file: URL, maximumBytes: Int = Self.maximumBytes,
                                coordinator: NSFileCoordinator = NSFileCoordinator()) throws -> Data? {
        var error: NSError?
        var result: Result<Data?, Error>?
        coordinator.coordinate(readingItemAt: file, options: [], error: &error) { url in
            result = Result { try read(at: url, maximumBytes: maximumBytes) }
        }
        if let result { return try result.get() }
        if let error {
            if error.domain == NSCocoaErrorDomain,
               [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) { return nil }
            throw error
        }
        throw CocoaError(.fileReadUnknown)
    }

    static func coordinatedReplace(at file: URL, matching original: Data?, with data: Data, isCurrent: () -> Bool) throws -> Bool {
        var error: NSError?
        var result: Result<Bool, Error>?
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forReplacing, error: &error) { url in
            result = Result {
                try replace(at: url, matching: original, with: data, isCurrent: isCurrent)
            }
        }
        if let result { return try result.get() }
        if let error { throw error }
        throw CocoaError(.fileWriteUnknown)
    }

    static func read(at file: URL, maximumBytes: Int = Self.maximumBytes) throws -> Data? {
        let fd = try file.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw CocoaError(.fileReadInvalidFileName) }
            return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        }
        guard fd >= 0 else {
            let code = errno
            if code == ENOENT { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw FileError.notRegularFile }
        guard info.st_size <= maximumBytes else { throw FileError.tooLarge }

        var data = Data()
        while let chunk = try handle.read(upToCount: 32 * 1024), !chunk.isEmpty {
            guard data.count + chunk.count <= maximumBytes else { throw FileError.tooLarge }
            data.append(chunk)
        }
        return data
    }

    static func replace(at file: URL, matching original: Data?, with data: Data, isCurrent: () -> Bool = { true }) throws -> Bool {
        guard data.count <= maximumBytes else { throw FileError.tooLarge }
        guard try read(at: file) == original, isCurrent() else { return false }
        try data.write(to: file, options: .atomic)
        return true
    }
}
