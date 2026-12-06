import Foundation

enum HistoryRange: CaseIterable, Identifiable {
    case hour, day, week, all

    var id: Self { self }

    var title: String {
        switch self {
        case .hour: L("Letzte Stunde", "Last hour")
        case .day: L("Letzte 24 Stunden", "Last 24 hours")
        case .week: L("Letzte 7 Tage", "Last 7 days")
        case .all: L("Gesamter Zeitraum", "All time")
        }
    }

    func cutoff(at now: Date) -> Date? {
        switch self {
        case .hour: now.addingTimeInterval(-3600)
        case .day: now.addingTimeInterval(-86_400)
        case .week: now.addingTimeInterval(-604_800)
        case .all: nil
        }
    }
}
