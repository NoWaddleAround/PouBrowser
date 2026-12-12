import Foundation

@main
struct TestSharedTabs {
    static func main() throws {
        let name = "PouBrowser-Tabs-a19c4f23-d128-4c9f-b917-b26e26f191fe.json"
        assert(SharedTabFile.deviceID(in: name)?.uuidString.lowercased() == "a19c4f23-d128-4c9f-b917-b26e26f191fe")
        assert(SharedTabFile.deviceID(in: "../" + name) == nil)
        let wire = Data(#"{"format":1,"tabs":["https://example.com/guide?token=secret#details","https://example.com/guide","http://example.org/"]}"#.utf8)
        let tabs = try SharedTabFile.decode(wire)
        assert(tabs.map(\.absoluteString) == ["https://example.com/guide", "http://example.org/"])
        let saved = try SharedTabFile.encode(tabs)
        let roundTrip = try SharedTabFile.decode(saved)
        assert(roundTrip == tabs)
        for value in ["javascript:alert(1)", "file:///tmp/file", "https://@example.com/", "https://user@example.com/",
                      "https://example.com/\u{202E}abc", "https://example.com/" + String(repeating: "a", count: 2048)] {
            assert(SharedTabFile.address(value) == nil, value)
        }
        for value in [#"{"format":2,"tabs":[]}"#, #"{"format":true,"tabs":[]}"#, #"{"format":1,"tabs":[4]}"#,
                      #"{"format":1,"tabs":["file:///tmp/file"]}"#] {
            assert((try? SharedTabFile.decode(Data(value.utf8))) == nil, value)
        }
        let many = (1...105).map { URL(string: "https://example.org/\($0)")! }
        let bounded = try SharedTabFile.decode(SharedTabFile.encode(many))
        assert(bounded.count == 100)
        #if os(macOS)
        let empty = try SharedTabFile.snapshot([])
        assert(empty == nil)
        let snapshot = try SharedTabFile.snapshot(tabs)!
        assert(snapshot == saved)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: name)
        try wire.write(to: file)
        let fromFile = try SharedTabFile.read(file)
        assert(fromFile == tabs)
        let linked = folder.appending(path: "linked.json")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: file)
        assert((try? SharedTabFile.read(linked)) == nil)
        try Data(count: SharedTabFile.maximumBytes + 1).write(to: file)
        assert((try? SharedTabFile.read(file)) == nil)
        #endif
        print("Shared tab filenames, privacy filters, parser and bounds passed")
    }
}
