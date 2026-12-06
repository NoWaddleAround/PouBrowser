import Foundation

@main struct TestDevConsole {
    static func main() {
        var console = DevConsole()
        console.append(level: "warn", text: "Warning")
        console.append(level: "debug", text: "Verbose")
        console.append(level: "input", text: "console.info('Info')")
        assert(console.entries(for: .warnings).map(\.text) == ["Warning"])
        assert(console.entries(for: .verbose).map(\.text) == ["Verbose"])
        assert(console.entries(for: .information).isEmpty)
        let previous = console.evaluationGeneration
        console.navigate()
        assert(console.entries(for: .all).isEmpty)
        assert(console.evaluationGeneration != previous)
        console.preservesLog = true
        console.append(level: "error", text: "First page")
        console.navigate()
        console.append(level: "error", text: "Second page")
        assert(console.entries(for: .errors).map(\.text) == ["First page", "Second page"])
        assert(DevConsole().entries(for: .all).isEmpty)
        let beforeClear = console.evaluationGeneration
        console.clear()
        assert(console.evaluationGeneration != beforeClear && console.entries(for: .all).isEmpty)
        for index in 0...1000 { console.append(level: "info", text: "\(index)") }
        assert(console.entries(for: .all).count == 1000 && console.entries(for: .all).first?.text == "1")
        print("Console filters, navigation retention, limits, and clear passed")
    }
}
