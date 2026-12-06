import Foundation

enum PasswordCSV {
    static let maximumBytes = 4 * 1024 * 1024
    static let maximumRows = 3000

    struct Preview {
        var entries: [Credential] = []
        var duplicates = 0
        var skipped = 0
    }

    static func decode(_ data: Data) throws -> Preview {
        guard data.count <= maximumBytes else { throw CocoaError(.fileReadTooLarge) }
        var reader = Reader(data)
        guard let header = try reader.record() else { throw CocoaError(.fileReadCorruptFile) }
        let names = header.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        func column(_ name: String) throws -> Int {
            let positions = names.indices.filter { names[$0] == name }
            guard positions.count == 1, let index = positions.first else { throw CocoaError(.fileReadCorruptFile) }
            return index
        }
        let url = try column("url")
        let user = try column("username")
        let password = try column("password")
        var preview = Preview()
        var known = Set<String>()
        var count = 0
        while let record = try reader.record() {
            if record == [""] { continue }
            count += 1
            guard count <= maximumRows else { throw CocoaError(.fileReadTooLarge) }
            try Task.checkCancellation()
            guard record.count == header.count,
                  let origin = safeOrigin(record[url]),
                  !record[password].isEmpty,
                  Credential.isPortableField(record[user]), Credential.isPortableField(record[password]) else {
                preview.skipped += 1
                continue
            }
            let credential = Credential(site: .origin(origin), user: record[user], password: record[password])
            if known.insert(credential.id).inserted { preview.entries.append(credential) }
            else { preview.duplicates += 1 }
        }
        return preview
    }

    private static func safeOrigin(_ value: String) -> WebsiteOrigin? {
        let address = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.utf8.count <= 8192, !address.contains("\\"),
              address.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else { return nil }
        return Credential.allowedOrigin(URL(string: address))
    }

    private struct Reader {
        private let bytes: [UInt8]
        private var position: Int
        private let quote: UInt8 = 34
        private let comma: UInt8 = 44

        init(_ data: Data) {
            bytes = Array(data)
            position = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        }

        mutating func record() throws -> [String]? {
            guard position < bytes.count else { return nil }
            var fields: [String] = []
            while true {
                guard fields.count < 64 else { throw CocoaError(.fileReadCorruptFile) }
                let field = try readField()
                guard let text = String(bytes: field, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
                fields.append(text)
                guard position < bytes.count else { return fields }
                let separator = bytes[position]
                position += 1
                switch separator {
                case comma: continue
                case 10: return fields
                case 13:
                    if position < bytes.count, bytes[position] == 10 { position += 1 }
                    return fields
                default: throw CocoaError(.fileReadCorruptFile)
                }
            }
        }

        private mutating func readField() throws -> [UInt8] {
            if position < bytes.count, bytes[position] == quote {
                position += 1
                var field: [UInt8] = []
                while position < bytes.count {
                    let byte = bytes[position]
                    position += 1
                    if byte == quote {
                        guard position < bytes.count, bytes[position] == quote else { return field }
                        position += 1
                    }
                    field.append(byte)
                }
                throw CocoaError(.fileReadCorruptFile)
            }
            let start = position
            while position < bytes.count {
                let byte = bytes[position]
                if byte == comma || byte == 13 || byte == 10 { break }
                guard byte != quote else { throw CocoaError(.fileReadCorruptFile) }
                position += 1
            }
            return Array(bytes[start..<position])
        }
    }
}
