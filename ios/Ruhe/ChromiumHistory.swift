import Foundation
import SQLite3

enum ChromiumHistory {
    private static let maximumFileBytes = 64 * 1024 * 1024
    private static let windowsEpoch: Int64 = 11_644_473_600_000_000
    private static let signature = Data("SQLite format 3\0".utf8)

    #if os(macOS)
    static func read(profileFolder: URL, including: (URL) -> Bool = { _ in true }) throws -> [Library.Entry] {
        guard profileFolder.isFileURL,
              try profileFolder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        return try read(profileFolder.appending(path: "History", directoryHint: .notDirectory), including: including)
    }
    #endif

    static func read(_ file: URL, including: (URL) -> Bool = { _ in true }) throws -> [Library.Entry] {
        try Task.checkCancellation()
        guard var bytes = try SyncFile.read(at: file, maximumBytes: maximumFileBytes),
              bytes.count >= 100, bytes.starts(with: signature),
              (1...2).contains(bytes[18]), (1...2).contains(bytes[19]) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        // A checkpointed WAL-mode file can still advertise WAL. Decode only the selected snapshot.
        bytes[18] = 1
        bytes[19] = 1
        return try bytes.withUnsafeMutableBytes { region in
            var handle: OpaquePointer?
            defer { sqlite3_close(handle) }
            guard sqlite3_open_v2(":memory:", &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
                  let handle,
                  sqlite3_exec(handle, "PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY", nil, nil, nil) == SQLITE_OK,
                  sqlite3_deserialize(handle, "main", region.bindMemory(to: UInt8.self).baseAddress,
                                      Int64(region.count), Int64(region.count), UInt32(SQLITE_DESERIALIZE_READONLY)) == SQLITE_OK else {
                throw CocoaError(.fileReadCorruptFile)
            }
            sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, 2 * 1024 * 1024)
            sqlite3_limit(handle, SQLITE_LIMIT_COLUMN, 64)
            sqlite3_limit(handle, SQLITE_LIMIT_VDBE_OP, 100_000)
            var remaining = 2000
            return try withUnsafeMutablePointer(to: &remaining) { budget in
                sqlite3_progress_handler(handle, 10_000, { context in
                    guard let left = context?.assumingMemoryBound(to: Int.self) else { return 1 }
                    left.pointee -= 1
                    return left.pointee <= 0 || Task.isCancelled ? 1 : 0
                }, budget)
                defer { sqlite3_progress_handler(handle, 0, nil, nil) }
                return try visits(in: handle, including: including)
            }
        }
    }

    private static func prepare(_ sql: String, in handle: OpaquePointer) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_NO_VTAB), &statement, nil) == SQLITE_OK,
              let statement else {
            sqlite3_finalize(statement)
            throw CocoaError(.fileReadCorruptFile)
        }
        return statement
    }

    private static func visits(in handle: OpaquePointer, including: (URL) -> Bool) throws -> [Library.Entry] {
        let schema = try prepare("SELECT 1 FROM main.sqlite_schema WHERE name = 'urls' AND type = 'table'", in: handle)
        defer { sqlite3_finalize(schema) }
        guard sqlite3_step(schema) == SQLITE_ROW else { throw CocoaError(.fileReadCorruptFile) }
        let statement = try prepare("""
            SELECT url, substr(title, 1, 4096), visit_count, last_visit_time
              FROM main.urls NOT INDEXED
             WHERE hidden = 0 AND visit_count > 0 AND last_visit_time BETWEEN ?1 AND ?2 AND length(url) <= 8192
             ORDER BY last_visit_time DESC, id DESC
            """, in: handle)
        defer { sqlite3_finalize(statement) }
        let latest = windowsEpoch + Int64(Date.now.timeIntervalSince1970 * 1_000_000)
        guard sqlite3_bind_int64(statement, 1, windowsEpoch) == SQLITE_OK,
              sqlite3_bind_int64(statement, 2, latest) == SQLITE_OK else { throw CocoaError(.fileReadCorruptFile) }
        var entries: [Library.Entry] = []
        var known = Set<String>()
        while entries.count < Library.maxHistory {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return entries }
            guard step == SQLITE_ROW else { throw CocoaError(.fileReadCorruptFile) }
            guard let raw = text(statement, 0, maximumBytes: 8192),
                  raw.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
                  !raw.contains("\\"), var parts = URLComponents(string: raw),
                  let url = BrowserLink.webURL(parts.url),
                  sqlite3_column_type(statement, 2) == SQLITE_INTEGER,
                  sqlite3_column_type(statement, 3) == SQLITE_INTEGER else { continue }
            let time = sqlite3_column_int64(statement, 3)
            guard (windowsEpoch...latest).contains(time) else { continue }
            parts.fragment = nil
            guard let address = parts.url, including(address), known.insert(Library.key(address)).inserted else { continue }
            let title = text(statement, 1, maximumBytes: 16_384).map { raw in
                let scalars = raw.unicodeScalars.map { scalar in
                    let code = scalar.value
                    let directional = code == 0x061C || (0x200E...0x200F).contains(code) ||
                        (0x202A...0x202E).contains(code) || (0x2066...0x2069).contains(code)
                    return scalar.properties.generalCategory == .control || directional ? " " : scalar
                }
                return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let count = min(sqlite3_column_int64(statement, 2), Int64(Int32.max))
            entries.append(.init(url: address, title: title.flatMap { $0.isEmpty ? nil : $0 } ?? url.host ?? "",
                                 date: Date(timeIntervalSince1970: Double(time - windowsEpoch) / 1_000_000), visits: Int(count)))
        }
        return entries
    }

    private static func text(_ statement: OpaquePointer, _ column: Int32, maximumBytes: Int) -> String? {
        guard sqlite3_column_type(statement, column) == SQLITE_TEXT,
              let start = sqlite3_column_text(statement, column) else { return nil }
        let count = Int(sqlite3_column_bytes(statement, column))
        guard count <= maximumBytes else { return nil }
        return String(bytes: UnsafeBufferPointer(start: start, count: count), encoding: .utf8)
    }
}
