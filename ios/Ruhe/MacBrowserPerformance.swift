#if os(macOS)
import AppKit
import os.signpost

/// Opt-in local timings. Reports event names and durations, without URLs or search text.
@MainActor
enum MacBrowserPerformance {
    static let isEnabled = ProcessInfo.processInfo.arguments.contains("--measure-browser")
    private static var reportedLaunch = false
    private static let log = OSLog(subsystem: "PouBrowser", category: .pointsOfInterest)

    static func reportLaunch() {
        guard isEnabled, !reportedLaunch, let launchDate = NSRunningApplication.current.launchDate else { return }
        reportedLaunch = true
        report("cold-start", seconds: Date.now.timeIntervalSince(launchDate))
    }

    static func report(_ event: String, since start: TimeInterval) {
        report(event, seconds: ProcessInfo.processInfo.systemUptime - start)
    }

    private static func report(_ event: String, seconds: TimeInterval) {
        guard isEnabled, seconds.isFinite, seconds >= 0 else { return }
        os_signpost(.event, log: log, name: "BrowserLayout", "%{public}s %.3f ms", event, seconds * 1_000)
        let line = "PouBrowserPerformance \(event) \(String(format: "%.3f", seconds * 1_000)) ms\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
}
#endif
