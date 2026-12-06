import CoreFoundation
import Foundation
import zlib

/// Reads single-volume ZIP archives containing stored or Deflate-compressed files.
struct WebExtensionZIP {
    private typealias Failure = WebExtensionPackage.ValidationError
    private static let legacyEncoding = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue))
    )

    private struct Entry {
        let name: Data
        let path: String
        let isDirectory: Bool
        let flags: Int
        let method: Int
        let checksum: Int
        let compressedSize: Int
        let size: Int
        let offset: Int

        var isMetadata: Bool {
            path == ".DS_Store" || path == "__MACOSX" || path.hasPrefix("__MACOSX/")
        }
    }

    private let bytes: Data

    init(_ bytes: Data) { self.bytes = bytes }

    func extract(to destination: URL) throws {
        let (directory, entries) = try readDirectory()
        let prefix = try packagePrefix(in: entries)
        try checkPaths(entries, prefix: prefix)

        let files = FileManager.default
        try files.createDirectory(at: destination, withIntermediateDirectories: false)
        do {
            try extract(entries, before: directory, prefix: prefix, to: destination)
        } catch {
            try? files.removeItem(at: destination)
            throw error
        }
    }

    private func extract(_ entries: [Entry], before directory: Int, prefix: String, to destination: URL) throws {
        let files = FileManager.default
        var cursor = 0
        for (index, entry) in entries.enumerated() {
            let end = index + 1 == entries.count ? directory : entries[index + 1].offset
            guard cursor == entry.offset else { throw Failure.invalidArchive }
            let payload = try localPayload(for: entry, endingAt: end)
            cursor = end
            if entry.isMetadata || (entry.isDirectory && entry.path + "/" == prefix) {
                try write(entry, payload: payload, to: nil)
                continue
            }
            let path = relativePath(entry.path, prefix: prefix)
            let target = destination.appending(path: path)
            if entry.isDirectory {
                try write(entry, payload: payload, to: nil)
                try files.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: target, options: .withoutOverwriting)
                let file = try FileHandle(forWritingTo: target)
                do {
                    try write(entry, payload: payload, to: file)
                    try file.close()
                } catch {
                    try? file.close()
                    throw error
                }
            }
        }
    }

    private func readDirectory() throws -> (offset: Int, entries: [Entry]) {
        let footerSize = 22
        guard bytes.count >= footerSize else { throw Failure.invalidArchive }
        let end = bytes.count - footerSize
        guard let footer = stride(from: end, through: max(0, end - 65_535), by: -1).first(where: {
            number(at: $0, width: 4) == 0x0605_4b50 && $0 + footerSize + number(at: $0 + 20) == bytes.count
        }) else { throw Failure.invalidArchive }
        let count = number(at: footer + 10)
        let directory = number(at: footer + 16, width: 4)
        let directorySize = number(at: footer + 12, width: 4)
        guard number(at: footer + 4, width: 4) == 0, number(at: footer + 8) == count,
              directory + directorySize == footer, count > 0 else { throw Failure.invalidArchive }
        guard count <= WebExtensionPackage.entryLimit else { throw Failure.tooManyEntries }

        var cursor = directory
        var total = 0
        var entries = [Entry]()
        for _ in 0..<count {
            let headerSize = 46
            guard cursor + headerSize <= footer, number(at: cursor, width: 4) == 0x0201_4b50 else {
                throw Failure.invalidArchive
            }
            let flags = number(at: cursor + 8)
            let method = number(at: cursor + 10)
            let compressed = number(at: cursor + 20, width: 4)
            let size = number(at: cursor + 24, width: 4)
            let nameStart = cursor + headerSize
            let nameEnd = nameStart + number(at: cursor + 28)
            let next = nameEnd + number(at: cursor + 30) + number(at: cursor + 32)
            let mode = (number(at: cursor + 38, width: 4) >> 16) & 0xf000
            let offset = number(at: cursor + 42, width: 4)
            guard next <= footer, offset < directory, number(at: cursor + 34) == 0,
                  flags & ~0x080e == 0, method == 0 || method == 8,
                  method != 0 || compressed == size else { throw Failure.invalidArchive }
            guard size <= WebExtensionPackage.packageBytes - total else { throw Failure.tooLarge }
            total += size
            let name = bytes.subdata(in: nameStart..<nameEnd)
            let extraEnd = nameEnd + number(at: cursor + 30)
            let raw = try filename(name, flags: flags, extra: nameEnd..<extraEnd)
            let isDirectory = raw.utf8.last == UInt8(ascii: "/")
            let path = isDirectory ? String(decoding: raw.utf8.dropLast(), as: UTF8.self) : raw
            guard mode == 0 || mode == (isDirectory ? 0x4000 : 0x8000),
                  !isDirectory || size == 0 else { throw Failure.unsafeEntry }
            try checkName(path)
            entries.append(Entry(name: name, path: path, isDirectory: isDirectory, flags: flags, method: method,
                                 checksum: number(at: cursor + 16, width: 4), compressedSize: compressed, size: size, offset: offset))
            cursor = next
        }
        guard cursor == footer else { throw Failure.invalidArchive }
        return (directory, entries.sorted { $0.offset < $1.offset })
    }

    private func filename(_ name: Data, flags: Int, extra: Range<Int>) throws -> String {
        if flags & 0x0800 != 0 {
            guard let utf8 = String(data: name, encoding: .utf8) else { throw Failure.unsafeEntry }
            return utf8
        }
        var index = extra.lowerBound
        while index + 4 <= extra.upperBound {
            let count = number(at: index + 2)
            let start = index + 4
            let end = start + count
            guard end <= extra.upperBound else { break }
            if number(at: index) == 0x7075, count >= 5, bytes[start] == 1 {
                let expected = name.withUnsafeBytes { source in
                    crc32(0, source.bindMemory(to: UInt8.self).baseAddress, UInt32(source.count))
                }
                if number(at: start + 1, width: 4) == expected,
                   let utf8 = String(data: bytes[(start + 5)..<end], encoding: .utf8) { return utf8 }
            }
            index = end
        }
        guard let decoded = String(data: name, encoding: Self.legacyEncoding) else { throw Failure.unsafeEntry }
        return decoded
    }

    private func checkName(_ path: String) throws {
        let components = pathComponents(path)
        guard path.utf8.count <= 1024, !path.utf8.contains(UInt8(ascii: "\\")), !path.utf8.contains(UInt8(ascii: ":")),
              !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !components.isEmpty, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 }) else {
            throw Failure.unsafeEntry
        }
        guard components.count <= WebExtensionPackage.depthLimit + 1 else { throw Failure.tooManyEntries }
    }

    private func packagePrefix(in entries: [Entry]) throws -> String {
        if entries.contains(where: { !$0.isDirectory && $0.path == "manifest.json" }) { return "" }
        let roots = Set(entries.filter { !$0.isMetadata }.compactMap { pathComponents($0.path).first })
        guard roots.count == 1, let root = roots.first else { throw Failure.missingManifest }
        let prefix = root + "/"
        guard entries.contains(where: { !$0.isDirectory && $0.path == prefix + "manifest.json" }) else {
            throw Failure.missingManifest
        }
        return prefix
    }

    private func checkPaths(_ entries: [Entry], prefix: String) throws {
        var seen = Set<String>()
        var paths = [String: (name: String, directory: Bool)]()
        for entry in entries where !entry.isMetadata && !(entry.isDirectory && entry.path + "/" == prefix) {
            guard entry.path.utf8.starts(with: prefix.utf8) else { throw Failure.unsafeEntry }
            let path = relativePath(entry.path, prefix: prefix)
            let parts = pathComponents(path)
            guard parts.count <= WebExtensionPackage.depthLimit else { throw Failure.tooManyEntries }
            if path == "manifest.json", entry.size > WebExtensionPackage.manifestBytes { throw Failure.tooLarge }
            guard seen.insert(path).inserted else { throw Failure.unsafeEntry }
            var name = ""
            for (index, part) in parts.enumerated() {
                name += (name.isEmpty ? "" : "/") + part
                let key = name.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
                let isDirectory = index < parts.count - 1 || entry.isDirectory
                if let previous = paths[key], !previous.name.utf8.elementsEqual(name.utf8) || previous.directory != isDirectory {
                    throw Failure.unsafeEntry
                }
                paths[key] = (name, isDirectory)
                guard paths.count <= WebExtensionPackage.entryLimit else { throw Failure.tooManyEntries }
            }
        }
    }

    private func relativePath(_ path: String, prefix: String) -> String {
        String(decoding: path.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
    }

    private func pathComponents(_ path: String) -> [String] {
        path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }

    private func localPayload(for entry: Entry, endingAt end: Int) throws -> Range<Int> {
        let headerSize = 30
        let offset = entry.offset
        guard offset + headerSize <= end, number(at: offset, width: 4) == 0x0403_4b50,
              number(at: offset + 6) == entry.flags, number(at: offset + 8) == entry.method else {
            throw Failure.invalidArchive
        }
        let nameStart = offset + headerSize
        let nameEnd = nameStart + number(at: offset + 26)
        let start = nameEnd + number(at: offset + 28)
        let finish = start + entry.compressedSize
        guard finish <= end, bytes[nameStart..<nameEnd].elementsEqual(entry.name) else { throw Failure.invalidArchive }
        if entry.flags & 8 == 0 {
            guard finish == end, matchesSizes(for: entry, at: offset + 14) else { throw Failure.invalidArchive }
        } else {
            let descriptor: Int
            switch end - finish {
            case 12: descriptor = finish
            case 16 where number(at: finish, width: 4) == 0x0807_4b50: descriptor = finish + 4
            default: throw Failure.invalidArchive
            }
            guard matchesSizes(for: entry, at: descriptor) else { throw Failure.invalidArchive }
        }
        return start..<finish
    }

    private func matchesSizes(for entry: Entry, at offset: Int) -> Bool {
        number(at: offset, width: 4) == entry.checksum &&
            number(at: offset + 4, width: 4) == entry.compressedSize &&
            number(at: offset + 8, width: 4) == entry.size
    }

    private func number(at offset: Int, width: Int = 2) -> Int {
        bytes.withUnsafeBytes { source in
            if width == 2 { return Int(UInt16(littleEndian: source.loadUnaligned(fromByteOffset: offset, as: UInt16.self))) }
            return Int(UInt32(littleEndian: source.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
        }
    }

    private func write(_ entry: Entry, payload: Range<Int>, to file: FileHandle?) throws {
        var written = 0
        var checksum = crc32(0, nil, 0)
        func consume(_ output: UnsafeBufferPointer<UInt8>) throws {
            guard output.count <= entry.size - written else { throw Failure.invalidArchive }
            guard !output.isEmpty else { return }
            checksum = crc32(checksum, output.baseAddress, UInt32(output.count))
            try file?.write(contentsOf: Data(buffer: output))
            written += output.count
        }

        try bytes.withUnsafeBytes { source in
            let input = source.bindMemory(to: UInt8.self)
            if entry.method == 0 {
                for start in stride(from: payload.lowerBound, to: payload.upperBound, by: 65_536) {
                    try consume(UnsafeBufferPointer(rebasing: input[start..<min(start + 65_536, payload.upperBound)]))
                }
                return
            }
            var stream = z_stream()
            guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                throw Failure.invalidArchive
            }
            defer { inflateEnd(&stream) }
            stream.next_in = UnsafeMutablePointer(mutating: input.baseAddress?.advanced(by: payload.lowerBound))
            stream.avail_in = UInt32(payload.count)
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while true {
                let status = try buffer.withUnsafeMutableBufferPointer { output in
                    stream.next_out = output.baseAddress
                    stream.avail_out = UInt32(output.count)
                    let result = inflate(&stream, Z_NO_FLUSH)
                    guard result == Z_OK || result == Z_STREAM_END else { throw Failure.invalidArchive }
                    try consume(UnsafeBufferPointer(rebasing: output[..<(output.count - Int(stream.avail_out))]))
                    return result
                }
                if status == Z_STREAM_END { break }
            }
            guard stream.avail_in == 0 else { throw Failure.invalidArchive }
        }
        guard written == entry.size, checksum == entry.checksum else { throw Failure.invalidArchive }
    }
}
