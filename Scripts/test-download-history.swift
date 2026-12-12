import Foundation

@main
struct TestDownloadHistory {
    static func main() throws {
        let url = URL(string: "https://example.test/download?token=sample")!
        var original = URLRequest(url: url)
        original.setValue("private sample", forHTTPHeaderField: "Cookie")
        original.setValue("https://example.test/other", forHTTPHeaderField: "Referer")
        let retry = DownloadRetryRequest(original)?.request
        assert(retry?.url == url && retry?.httpMethod == "GET")
        assert(retry?.allHTTPHeaderFields?.isEmpty != false)
        assert(DownloadRetryRequest(original)?.includes(URL(string: "https://example.test/next")) == true)
        assert(DownloadRetryRequest(original)?.includes(URL(string: "https://example.test:8443/next")) == false)
        original.httpMethod = "POST"
        assert(DownloadRetryRequest(original) == nil)
        original.httpMethod = "GET"
        original.setValue("bytes=20-", forHTTPHeaderField: "Range")
        assert(DownloadRetryRequest(original) == nil)
        original.setValue(nil, forHTTPHeaderField: "Range")
        original.setValue("Bearer sample", forHTTPHeaderField: "Authorization")
        assert(DownloadRetryRequest(original) == nil)
        assert(DownloadRetryRequest(URLRequest(url: URL(string: "https://user:pass@example.test/")!)) == nil)
        func accepts(_ code: Int) -> Bool {
            DownloadRetryRequest.accepts(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
        assert(accepts(200) && !accepts(204) && !accepts(205) && !accepts(206) && !accepts(403))
        assert(!DownloadRetryRequest.accepts(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                             headerFields: ["Content-Range": "bytes 20-40/41"])!))
        let sized = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Length": "41"])!
        assert(DownloadRetryRequest.expectedFileSize(sized) == 41)
        let compressed = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                         headerFields: ["Content-Length": "41", "Content-Encoding": "gzip"])!
        assert(DownloadRetryRequest.expectedFileSize(compressed) == nil)
        let html = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!
        assert(!DownloadRetryRequest.accepts(html, originalMIME: "application/pdf"))
        assert(DownloadRetryRequest.accepts(html, originalMIME: "text/html"))

        func rangeResponse(_ code: Int, url: URL = url, _ headers: [String: String] = [:]) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers)!
        }
        let representation = DownloadRepresentation(rangeResponse(200, [
            "ETag": "\"revision-1\"", "Content-Length": "41", "Content-Type": "application/pdf",
        ]))!
        let ranged = representation.request(after: 20)!
        assert(ranged.url == url && ranged.httpMethod == "GET")
        assert(ranged.value(forHTTPHeaderField: "Range") == "bytes=20-")
        assert(ranged.value(forHTTPHeaderField: "If-Range") == "\"revision-1\"")
        assert(ranged.value(forHTTPHeaderField: "Cookie") == nil)
        assert(representation.request(after: 0) == nil && representation.request(after: 41) == nil)
        let segment = ["ETag": "\"revision-1\"", "Content-Range": "bytes 20-40/41", "Content-Length": "21",
                       "Content-Type": "application/pdf"]
        assert(representation.suffixLength(rangeResponse(206, segment), after: 20) == 21)
        assert(representation.suffixLength(rangeResponse(206, segment), after: 19) == nil)
        for headers in [
            segment.merging(["ETag": "\"revision-2\""], uniquingKeysWith: { _, new in new }),
            segment.merging(["Content-Range": "bytes 20-40/42"], uniquingKeysWith: { _, new in new }),
            segment.merging(["Content-Range": "bytes 20-41/41"], uniquingKeysWith: { _, new in new }),
            segment.merging(["Content-Length": "20"], uniquingKeysWith: { _, new in new }),
            segment.merging(["Content-Encoding": "gzip"], uniquingKeysWith: { _, new in new }),
            segment.merging(["Content-Type": "text/html"], uniquingKeysWith: { _, new in new }),
        ] {
            assert(representation.suffixLength(rangeResponse(206, headers), after: 20) == nil)
        }
        let redirect = URL(string: "https://example.test/other?token=sample")!
        assert(representation.suffixLength(rangeResponse(206, url: redirect, segment), after: 20) == nil)
        assert(representation.suffixLength(rangeResponse(200, segment), after: 20) == nil)
        assert(DownloadRepresentation(rangeResponse(200, ["Content-Length": "41", "ETag": "W/\"weak\""])) == nil)
        assert(DownloadReceipt.fileName("../folder\\.Bericht.pdf") == "Bericht.pdf")
        assert(DownloadReceipt.fileName(". .Bericht.pdf") == "Bericht.pdf")
        assert(DownloadReceipt.fileName("\u{202e}..\\") == "Download")
        let long = DownloadReceipt.fileName(String(repeating: "文", count: 100) + ".pdf")
        assert(long.utf8.count <= 220 && long.hasSuffix(".pdf"))
        let date = Date(timeIntervalSinceReferenceDate: 25)
        let receipt = DownloadReceipt(id: UUID(), name: "Bericht.pdf", date: date)
        let invalid = DownloadReceipt(id: UUID(), name: "../Bericht.pdf", date: date)
        let duplicate = DownloadReceipt(id: receipt.id, name: "Older.pdf", date: .distantPast)
        let encoded = try JSONEncoder().encode([receipt, invalid, duplicate])
        assert(DownloadReceipt.read(encoded).map(\.name) == ["Bericht.pdf"])
        assert(DownloadReceipt.read(encoded).first?.folderBookmark == nil)
        var customized = receipt
        customized.folderBookmark = Data("test bookmark".utf8)
        let updated = try JSONEncoder().encode([customized])
        assert(DownloadReceipt.read(updated).first?.folderBookmark == customized.folderBookmark)

        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let allBytes = Data(0..<41)
        let incoming = folder.appending(path: "incoming.pdf")
        let snapshot = folder.appending(path: "prefix.pdf")
        let suffix = folder.appending(path: "suffix.pdf")
        let joined = folder.appending(path: "joined.pdf")
        try (Data(allBytes.prefix(20)) + Data(repeating: 0, count: 21)).write(to: incoming)
        let partial = try DownloadPartial.capture(incoming, into: snapshot, received: 20, representation: representation)
        assert(partial.length == 20)
        // WebKit can delete the original path after cancellation.
        try FileManager.default.removeItem(at: incoming)
        try Data(allBytes.suffix(20)).write(to: suffix)
        do {
            try partial.assemble(suffix, into: joined)
            assertionFailure("An incomplete range was assembled")
        } catch {
            assert(!FileManager.default.fileExists(atPath: joined.path()))
        }
        try Data(allBytes.suffix(21)).write(to: suffix)
        try partial.assemble(suffix, into: joined)
        let joinedBytes = try Data(contentsOf: joined)
        let prefixAfterAssembly = try Data(contentsOf: snapshot)
        assert(joinedBytes == allBytes && prefixAfterAssembly == Data(allBytes.prefix(20)))
        let existing = folder.appending(path: "Bericht.pdf")
        let staged = folder.appending(path: "stage.pdf")
        try Data("existing".utf8).write(to: existing)
        try DownloadReceipt.identify(existing, as: receipt.id)
        try Data("new".utf8).write(to: staged)
        let id = UUID()
        let saved = try DownloadReceipt.publish(staged, as: receipt.name, in: folder) { ready in
            assert(ready.deletingLastPathComponent().lastPathComponent.hasPrefix(".poubrowser-"))
            assert(!FileManager.default.fileExists(atPath: folder.appending(path: "Bericht 2.pdf").path()))
            try DownloadReceipt.identify(ready, as: id)
        }
        assert(saved.lastPathComponent == "Bericht 2.pdf")
        let preserved = try Data(contentsOf: existing)
        assert(preserved == Data("existing".utf8))
        assert(receipt.availableFile(in: folder)?.lastPathComponent == "Bericht.pdf")
        let symlink = folder.appending(path: "Link.pdf")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: existing)
        assert(DownloadReceipt(id: receipt.id, name: "Link.pdf", date: date).availableFile(in: folder) == nil)
        try FileManager.default.removeItem(at: existing)
        assert(receipt.availableFile(in: folder) == nil)
        try FileManager.default.moveItem(at: saved, to: existing)
        assert(receipt.availableFile(in: folder) == nil)
        assert(DownloadReceipt(id: id, name: receipt.name, date: date).availableFile(in: folder) == existing)
        let rejected = folder.appending(path: "reject.tmp")
        try Data("reject".utf8).write(to: rejected)
        do {
            _ = try DownloadReceipt.publish(rejected, as: "Rejected.pdf", in: folder) { _ in
                throw CocoaError(.fileWriteNoPermission)
            }
            assertionFailure("A rejected file was published")
        } catch let error as CocoaError {
            assert(error.code == .fileWriteNoPermission)
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path())
        assert(!files.contains("Rejected.pdf") && !files.contains { $0.hasPrefix(".poubrowser-") })
        print("Download ranges, byte assembly, receipts and file publication passed")
    }
}
