import Foundation

@main
struct TestPasswordCSV {
    static func main() throws {
        let csv = "\u{FEFF}name,url,username,password,note\r\n" +
            "Example,https://www.example.org:8443/login,\"demo,user\",\"  quote \"\" and\r\nnewline  \",ignored\r\n" +
            "Repeated,https://www.example.org:8443/other,\"demo,user\",other,\r\n" +
            "Other,https://www.example.org/account,,dummy,\r\n" +
            "Unsafe,http://example.org/,demo,dummy,\r\n" +
            "App,android://demo@example.org,demo,dummy,\r\n" +
            "Empty,https://example.net/,demo,,\n"
        let preview = try PasswordCSV.decode(Data(csv.utf8))
        assert(preview.entries.count == 2 && preview.duplicates == 1 && preview.skipped == 3)
        assert(preview.entries[0].site.address == "https://www.example.org:8443")
        assert(preview.entries[0].user == "demo,user")
        assert(preview.entries[0].password == "  quote \" and\r\nnewline  ")
        assert(preview.entries[1].user.isEmpty)
        let reordered = try PasswordCSV.decode(Data("Password,Username,URL\na,b,https://example.net/".utf8))
        assert(reordered.entries.count == 1)
        let invalidPort = try PasswordCSV.decode(Data("url,username,password\nhttps://example.net:99999999999999999999/,demo,dummy".utf8))
        assert(invalidPort.entries.isEmpty && invalidPort.skipped == 1)
        for malformed in ["username,password\ndemo,example", "url,url,username,password",
                          "url,username,password\nhttps://example.net/,demo,\"open",
                          "url,username,password\nhttps://example.net/,demo,\"closed\"garbage"] {
            assert((try? PasswordCSV.decode(Data(malformed.utf8))) == nil)
        }
        let tooMany = "url,username,password\n" + String(repeating: "https://example.net/,demo,dummy\n", count: 3001)
        assert((try? PasswordCSV.decode(Data(tooMany.utf8))) == nil)
        print("Password CSV quoting, exact origins, duplicates and input limits passed")
    }
}
