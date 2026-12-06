import Foundation

struct DevEntry: Identifiable {
    let id = UUID()
    let level: String
    let text: String
}

struct DevConsole {
    enum Filter: CaseIterable, Identifiable {
        case all, errors, warnings, information, verbose
        var id: Self { self }

        var title: String {
            switch self {
            case .all: L("Alle Stufen", "All levels")
            case .errors: L("Fehler", "Errors")
            case .warnings: L("Warnungen", "Warnings")
            case .information: "Info"
            case .verbose: "Debug"
            }
        }

        fileprivate func includes(_ level: String) -> Bool {
            switch self {
            case .all: true
            case .errors: level == "error"
            case .warnings: level == "warn"
            case .information: level == "info" || level == "log"
            case .verbose: level == "debug"
            }
        }
    }

    var preservesLog = false
    private(set) var evaluationGeneration = 0
    private var log = [DevEntry]()

    func entries(for filter: Filter) -> [DevEntry] {
        filter == .all ? log : log.filter { filter.includes($0.level) }
    }

    mutating func append(level: String, text: String) {
        log.append(DevEntry(level: level, text: String(decoding: text.utf8.prefix(16_000), as: UTF8.self)))
        if log.count > 1000 { log.removeFirst() }
    }

    mutating func invalidateEvaluation() { evaluationGeneration &+= 1 }

    mutating func navigate() {
        if preservesLog { invalidateEvaluation() }
        else { clear() }
    }

    mutating func clear() {
        invalidateEvaluation()
        log.removeAll()
    }
}
