import Foundation

@main struct SearchEngineTests {
    static func main() {
        var settings = SearchSettings(data: nil, legacySelection: "Brave Search")
        precondition(settings.selected.name == "Brave Search")
        var entry = SearchEngine.Custom(name: "Example", keyword: "Wiki", template: "https://example.test:8443/search?lang=de&q=%s&view=all")
        precondition(settings.save(entry))
        settings.select(entry.id.uuidString)
        let query = "a+b & /?#=% Straße"
        let expected = "https://example.test:8443/search?lang=de&q=a%2Bb%20%26%20%2F%3F%23%3D%25%20Stra%C3%9Fe&view=all"
        precondition(settings.selected.url(for: query)?.absoluteString == expected)
        precondition(settings.shortcut(for: "@WIKI \(query)")?.query == query)
        precondition(settings.shortcut(for: "@WIKI") == nil)
        precondition(settings.shortcut(for: "wiki \(query)") == nil)
        let otherProfile = SearchSettings(data: nil, legacySelection: nil)
        precondition(otherProfile.selected == SearchEngine.all[0])
        precondition(otherProfile.shortcut(for: "@wiki \(query)") == nil)
        var restored = SearchSettings(data: settings.encoded, legacySelection: "Google")
        precondition(restored.selected.id == settings.selected.id)
        entry.name = "Renamed"
        precondition(restored.save(entry))
        precondition(restored.selected.name == "Renamed")
        precondition(!restored.save(SearchEngine.Custom(name: "Second", keyword: "wiki", template: entry.template)))
        precondition(restored.remove(entry.id))
        precondition(restored.selected == SearchEngine.all[0])
        let path = SearchEngine.Custom(name: "Path", keyword: "", template: "https://example.test/search/%s?lang=de")
        precondition(restored.save(path))
        precondition(restored.entries.last?.url(for: "a/b?c")?.absoluteString == "https://example.test/search/a%2Fb%3Fc?lang=de")
        precondition(restored.entries.last?.url(for: "..") == nil)
        let literal = SearchEngine.Custom(name: "Literal", keyword: "", template: "https://example.test/poubrowser-search-placeholder?utm_source=%s#results")
        precondition(restored.save(literal))
        precondition(restored.entries.last?.url(for: "words here")?.absoluteString ==
                     "https://example.test/poubrowser-search-placeholder?utm_source=words%20here#results")
        for invalid in ["http://example.test/?q=%s", "https://%s.example.test/", "https://example.test/?%s=q",
                        "https://example.test#%s", "https://u@example.test/?q=%s", "https://example.test/?q=%s+t%s",
                        "https://example.test/?q=%q%s", "https://example.test:/?q=%s", "https://example.test/p/%s/../"] {
            precondition(!restored.save(SearchEngine.Custom(name: "Invalid", keyword: "", template: invalid)), invalid)
        }
        print("Search engine settings and query encoding passed")
    }
}
