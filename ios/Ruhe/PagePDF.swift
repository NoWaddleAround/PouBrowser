#if os(macOS)
import AppKit
#endif
import WebKit

enum PagePDF {
    @MainActor static func render(_ view: WKWebView, title: String, to destination: URL) async throws {
        #if os(macOS)
        guard let window = view.window, let info = NSPrintInfo.shared.copy() as? NSPrintInfo else {
            throw CocoaError(.fileWriteUnknown)
        }
        info.paperSize = NSSize(width: 595, height: 842)
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = destination
        let operation = view.printOperation(with: info)
        operation.jobTitle = title
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        let success = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            let completion = PrintCompletion(done)
            operation.runModal(for: window, delegate: completion, didRun: #selector(PrintCompletion.finished),
                               contextInfo: Unmanaged.passRetained(completion).toOpaque())
        }
        guard success, FileManager.default.fileExists(atPath: destination.path) else {
            throw CocoaError(.fileWriteUnknown)
        }
        #else
        let data = try await view.pdf(configuration: WKPDFConfiguration())
        try data.write(to: destination, options: .atomic)
        #endif
    }

    #if os(macOS)
    private final class PrintCompletion: NSObject {
        let continuation: CheckedContinuation<Bool, Never>

        init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }

        @objc func finished(_ operation: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer) {
            Unmanaged<PrintCompletion>.fromOpaque(context).takeRetainedValue().continuation.resume(returning: success)
        }
    }
    #endif
}
