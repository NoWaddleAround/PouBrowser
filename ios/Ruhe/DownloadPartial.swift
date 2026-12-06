import Darwin
import Foundation

struct DownloadPartial: Sendable {
    let file: URL
    let length: Int64
    let representation: DownloadRepresentation

    var progress: Double { progress(with: 0) }

    func progress(with fraction: Double) -> Double {
        let received = Double(length) + min(1, max(0, fraction)) * Double(representation.length - length)
        return received / Double(representation.length)
    }

    static func capture(_ source: URL, into target: URL, received: Int64, representation: DownloadRepresentation) throws -> Self {
        guard (1..<representation.length).contains(received) else { throw CocoaError(.fileReadCorruptFile) }
        guard clonefile(source.path(percentEncoded: false), target.path(percentEncoded: false), UInt32(CLONE_NOFOLLOW)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        do {
            guard let size = size(of: target), size > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let length = min(size, received)
            if size > length {
                let file = try FileHandle(forWritingTo: target)
                defer { try? file.close() }
                try file.truncate(atOffset: UInt64(length))
            }
            return Self(file: target, length: length, representation: representation)
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }

    func assemble(_ suffix: URL, into output: URL) throws {
        try Task.checkCancellation()
        let remaining = representation.length - length
        guard Self.size(of: file) == length, Self.size(of: suffix) == remaining else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try FileManager.default.copyItem(at: file, to: output)
        let source = try FileHandle(forReadingFrom: suffix)
        defer { try? source.close() }
        let target = try FileHandle(forWritingTo: output)
        defer { try? target.close() }
        try target.seek(toOffset: UInt64(length))
        var left = remaining
        while left > 0 {
            try Task.checkCancellation()
            guard let bytes = try source.read(upToCount: Int(min(left, 1_048_576))), !bytes.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try target.write(contentsOf: bytes)
            left -= Int64(bytes.count)
        }
        try target.close()
        guard Self.size(of: output) == representation.length else { throw CocoaError(.fileReadCorruptFile) }
    }

    static func size(of file: URL) -> Int64? {
        var metadata = stat()
        guard lstat(file.path(percentEncoded: false), &metadata) == 0,
              (metadata.st_mode & S_IFMT) == S_IFREG else { return nil }
        return metadata.st_size
    }
}
