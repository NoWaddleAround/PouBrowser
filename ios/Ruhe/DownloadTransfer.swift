import AVFoundation
import Darwin
import SwiftUI
import WebKit
#if os(macOS)
import CoreServices
#endif

@MainActor @Observable
final class DownloadItem: Identifiable {
    enum State { case starting, running, paused, assembling, processing, done, failed, unverified, cancelled }

    let id: UUID
    let date: Date
    fileprivate(set) var name: String
    fileprivate(set) var progress = 0.0
    fileprivate(set) var state = State.running
    @ObservationIgnored fileprivate var transfer: DownloadTransfer?
    @ObservationIgnored fileprivate var attempt: UUID?
    fileprivate var retryRequest: DownloadRetryRequest?
    @ObservationIgnored fileprivate weak var retryStore: WKWebsiteDataStore?
    @ObservationIgnored fileprivate var retryPageOrigin: WebsiteOrigin?
    @ObservationIgnored fileprivate var retryMIME: String?
    @ObservationIgnored fileprivate var downloadSites = Set<String>()
    fileprivate var representation: DownloadRepresentation?
    fileprivate var partial: DownloadPartial?
    fileprivate var folderBookmark: Data?

    fileprivate init(id: UUID, name: String, date: Date = .now) {
        self.id = id
        self.name = name
        self.date = date
    }

    var isActive: Bool { state == .starting || state == .running || state == .assembling || state == .processing }
    var canRetry: Bool { state == .failed && retryRequest != nil && retryStore != nil }
    var canPause: Bool {
        state == .running && retryRequest != nil && retryStore != nil &&
            (partial != nil || (representation != nil && progress > 0 && progress < 1))
    }
    var canResume: Bool { (state == .paused || state == .failed) && retryRequest != nil && partial != nil && retryStore != nil }
    fileprivate var receipt: DownloadReceipt { DownloadReceipt(id: id, name: name, date: date, folderBookmark: folderBookmark) }
    func pause() -> Bool { canPause && transfer?.pause() == true }

    fileprivate func clearPartial() {
        if let partial { DownloadTransfer.clean(partial.file) }
        partial = nil
    }

    fileprivate func clearRetry() {
        retryRequest = nil
        retryStore = nil
        retryPageOrigin = nil
        retryMIME = nil
        representation = nil
        clearPartial()
        downloadSites.removeAll()
    }

    func cancel() {
        if state == .starting || state == .paused {
            attempt = nil
            clearRetry()
            state = .cancelled
        } else {
            transfer?.cancel()
        }
    }
}

/// Owns transfers independently of their initiating tabs. Private sessions supply no preferences.
@MainActor @Observable
final class DownloadList {
    private static let historyKey = "completedDownloads"
    private let defaults: UserDefaults?
    var isPrivate: Bool { defaults == nil }
    let folder: URL
    private static let folderBookmarkKey = "downloadFolderBookmark"
    private(set) var preferredFolderBookmark: Data?
    private(set) var items: [DownloadItem]

    init(folder: URL, defaults: UserDefaults? = nil) {
        self.folder = folder
        self.defaults = defaults
        preferredFolderBookmark = defaults?.data(forKey: Self.folderBookmarkKey)
        items = DownloadReceipt.read(defaults?.data(forKey: Self.historyKey)).map { receipt in
            let item = DownloadItem(id: receipt.id, name: receipt.name, date: receipt.date)
            item.folderBookmark = receipt.folderBookmark
            item.state = .done
            return item
        }
    }

    func start(_ download: WKDownload, id: UUID, audioOnly: Bool, store: WKWebsiteDataStore?, allows: @escaping (URL?) -> Bool,
               finished: @escaping (URL?, String, String) -> Void) {
        let item = DownloadItem(id: id, name: DownloadReceipt.fileName(download.originalRequest?.url?.lastPathComponent ?? ""))
        item.folderBookmark = preferredFolderBookmark
        if !audioOnly {
            item.retryRequest = DownloadRetryRequest(download.originalRequest)
            item.retryStore = store
            item.retryPageOrigin = WebsiteOrigin(download.webView?.url)
            if let site = Browser.site(item.retryRequest?.url) { item.downloadSites.insert(site) }
            if let site = Browser.site(download.webView?.url) { item.downloadSites.insert(site) }
        }
        items.insert(item, at: 0)
        attach(download, to: item, audioOnly: audioOnly, allows: allows, finished: finished)
    }

    func retry(_ item: DownloadItem, in store: WKWebsiteDataStore, using view: WKWebView?,
               allows: @escaping (URL?) -> Bool) -> Bool {
        guard item.canRetry || item.canResume, let request = item.retryRequest, item.retryStore === store,
              items.contains(where: { $0 === item }) else { return false }
        guard allows(request.url) else {
            item.clearRetry()
            item.state = .failed
            return false
        }
        var partial = item.partial
        if let saved = partial {
            guard allows(saved.representation.url), request.includes(saved.representation.url) else {
                item.clearRetry()
                item.state = .failed
                return false
            }
            if DownloadPartial.size(of: saved.file) != saved.length {
                item.clearPartial()
                partial = nil
            }
        }
        let chunk = partial.flatMap { $0.representation.request(after: $0.length) }
        let requested = chunk ?? request.request
        let token = UUID()
        item.attempt = token
        item.state = .starting
        item.progress = chunk == nil ? 0 : partial?.progress ?? 0
        let context: WKWebView
        if let view, view.configuration.websiteDataStore === store,
           let page = item.retryPageOrigin, page == WebsiteOrigin(view.url) {
            context = view
        } else {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = store
            context = WKWebView(frame: .zero, configuration: config)
        }
        context.startDownload(using: requested) { [weak self, weak item, context] download in
            guard let self, let item, item.attempt == token, item.state == .starting,
                  self.items.contains(where: { $0 === item }), item.retryStore === context.configuration.websiteDataStore,
                  allows(request.url), allows(requested.url) else {
                download.cancel(nil)
                if let item, item.attempt == token {
                    item.attempt = nil
                    item.state = .failed
                }
                return
            }
            item.attempt = nil
            item.state = .running
            self.attach(download, to: item, audioOnly: false, retryContext: context,
                        range: chunk == nil ? nil : partial, allows: allows) { _, _, _ in }
        }
        Task { [weak item] in
            try? await Task.sleep(for: .seconds(15))
            guard let item, item.attempt == token else { return }
            item.attempt = nil
            item.state = .failed
        }
        return true
    }

    func invalidateRetries(for site: String? = nil) {
        // Cancellation can trim the list. Iterate a snapshot while invalidating.
        let affected = items.filter { site.map($0.downloadSites.contains) ?? true }
        for item in affected {
            if item.state == .starting || item.state == .paused || item.transfer?.retrying == true { item.cancel() }
            item.clearRetry()
        }
    }

    private func attach(_ download: WKDownload, to item: DownloadItem, audioOnly: Bool, retryContext: WKWebView? = nil,
                        range: DownloadPartial? = nil,
                        allows: @escaping (URL?) -> Bool, finished: @escaping (URL?, String, String) -> Void) {
        let transfer = DownloadTransfer(download: download, item: item, list: self, audioOnly: audioOnly,
                                        retryContext: retryContext, range: range, allows: allows, finished: finished)
        item.transfer = transfer
        download.delegate = transfer
    }

    func withFile<T>(for item: DownloadItem, _ action: (URL) -> T) -> T? {
        guard item.state == .done, items.contains(where: { $0 === item }) else { return nil }
        return try? withFolder(item.folderBookmark) { folder in
            item.receipt.availableFile(in: folder).map(action)
        }
    }

    func save(_ file: URL, for item: DownloadItem) throws -> URL {
        try withFolder(item.folderBookmark) { folder in
            try DownloadTransfer.save(file, in: folder, id: item.id, isPrivate: isPrivate)
        }
    }

    func withCurrentFolder<T>(_ action: (URL) throws -> T) throws -> T {
        try withFolder(preferredFolderBookmark, action)
    }

    func chooseFolder(_ picked: URL) throws {
        guard let defaults, picked.isFileURL, picked.startAccessingSecurityScopedResource() else {
            throw CocoaError(.fileReadNoPermission)
        }
        defer { picked.stopAccessingSecurityScopedResource() }
        guard try picked.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        #if os(macOS)
        let bookmark = try picked.bookmarkData(options: [.withSecurityScope])
        #else
        let bookmark = try picked.bookmarkData(options: [.minimalBookmark])
        #endif
        defaults.set(bookmark, forKey: Self.folderBookmarkKey)
        preferredFolderBookmark = bookmark
    }

    func resetFolder() {
        defaults?.removeObject(forKey: Self.folderBookmarkKey)
        preferredFolderBookmark = nil
    }

    private func withFolder<T>(_ bookmark: Data?, _ action: (URL) throws -> T) throws -> T {
        if let bookmark {
            var stale = false
            #if os(macOS)
            let picked = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
                                 bookmarkDataIsStale: &stale)
            #else
            let picked = try URL(resolvingBookmarkData: bookmark, options: [], bookmarkDataIsStale: &stale)
            #endif
            guard picked.isFileURL, picked.startAccessingSecurityScopedResource() else {
                throw CocoaError(.fileReadNoPermission)
            }
            defer { picked.stopAccessingSecurityScopedResource() }
            return try action(picked)
        }
        return try action(folder)
    }

    func remove(_ ids: Set<UUID>) {
        items.removeAll {
            guard ids.contains($0.id), !$0.isActive else { return false }
            $0.clearPartial()
            return true
        }
        persist()
    }

    func discardPrivate() {
        guard defaults == nil else { return }
        invalidateRetries()
        for item in items { item.cancel() }
        items.removeAll()
    }

    fileprivate func completed(_ item: DownloadItem) {
        var saved = 0, other = 0
        items.removeAll {
            if $0.isActive { return false }
            if $0.state == .done {
                saved += 1
                return saved > DownloadReceipt.historyLimit
            }
            other += 1
            guard other > 50 else { return false }
            $0.clearPartial()
            return true
        }
        if item.state == .done { persist() }
    }

    private func persist() {
        guard let defaults else { return }
        let receipts = items.filter { $0.state == .done }.map(\.receipt)
        if let data = try? JSONEncoder().encode(receipts) { defaults.set(data, forKey: Self.historyKey) }
    }
}

@MainActor
final class DownloadTransfer: NSObject, WKDownloadDelegate {
    private var download: WKDownload?
    private weak var item: DownloadItem?
    private weak var list: DownloadList?
    private let audioOnly: Bool
    private var retryContext: WKWebView?
    private let range: DownloadPartial?
    fileprivate var retrying: Bool { retryContext != nil }
    private let allows: (URL?) -> Bool
    private let finished: (URL?, String, String) -> Void
    private var staged: URL?
    private var expectedRetrySize: Int64?
    private var retryDestination: URL?
    private var appendRange = false
    private var watch: NSKeyValueObservation?
    private var processing: Task<Void, Never>?

    init(download: WKDownload, item: DownloadItem, list: DownloadList, audioOnly: Bool, retryContext: WKWebView?,
         range: DownloadPartial?,
         allows: @escaping (URL?) -> Bool, finished: @escaping (URL?, String, String) -> Void) {
        self.download = download
        self.item = item
        self.list = list
        self.audioOnly = audioOnly
        self.retryContext = retryContext
        self.range = range
        self.allows = allows
        self.finished = finished
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        guard download === self.download, let item, item.isActive else { return nil }
        guard allows(response.url), !retrying || item.retryRequest?.includes(response.url) == true else {
            item.retryRequest = nil
            finish(.failed, message: L("Unsicherer Download blockiert", "Unsafe download blocked"), symbol: "exclamationmark.shield")
            return nil
        }
        if item.retryRequest != nil, let site = Browser.site(response.url) { item.downloadSites.insert(site) }
        if retrying {
            if let range, let count = range.representation.suffixLength(response, after: range.length) {
                appendRange = true
                expectedRetrySize = count
            } else if DownloadRetryRequest.accepts(response, originalMIME: range?.representation.mimeType ?? item.retryMIME),
                      range == nil || response.url?.absoluteString == range?.representation.url.absoluteString {
                item.clearPartial()
                item.progress = 0
                expectedRetrySize = DownloadRetryRequest.expectedFileSize(response)
            } else {
                item.clearPartial()
                finish(.failed, message: L("Die Antwort enthält keine gültige Datei.", "The response does not contain a valid file."))
                return nil
            }
            retryDestination = response.url
        } else if item.retryRequest != nil {
            item.retryMIME = response.mimeType
        }
        if !appendRange, item.retryRequest?.includes(response.url) == true {
            item.representation = DownloadRepresentation(response)
        }
        do {
            let name = appendRange ? item.name : DownloadReceipt.fileName(suggestedFilename)
            let file = try Self.stagingFolder().appending(path: name, directoryHint: .notDirectory)
            staged = file
            item.name = name
            watch = download.progress.observe(\.fractionCompleted) { [weak self, weak item] progress, _ in
                let fraction = progress.fractionCompleted
                Task { @MainActor in
                    guard let self, let item, item.transfer === self, item.state == .running else { return }
                    item.progress = self.appendRange ? self.range?.progress(with: fraction) ?? fraction : fraction
                }
            }
            return file
        } catch {
            finish(.failed, message: L("Download-Ordner konnte nicht geöffnet werden", "Could not open the download folder"))
            return nil
        }
    }

    func download(_ download: WKDownload, decidedPolicyForHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest) async -> WKDownload.RedirectPolicy {
        guard download === self.download else { return .cancel }
        if range != nil {
            item?.clearPartial()
            finish(.failed, message: L("Die Dateiadresse hat sich geändert. Starte den Download erneut.",
                                       "The file address changed. Restart the download."))
            return .cancel
        }
        guard allows(request.url), response.url?.scheme?.lowercased() != "https" || request.url?.scheme?.lowercased() == "https",
              !retrying || item?.retryRequest?.includes(request.url) == true else {
            item?.retryRequest = nil
            if staged == nil {
                finish(.failed, message: L("Unsicherer Download blockiert", "Unsafe download blocked"), symbol: "exclamationmark.shield")
            }
            return .cancel
        }
        if let item, item.retryRequest != nil, let site = Browser.site(request.url) { item.downloadSites.insert(site) }
        return .allow
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard download === self.download, let item, item.isActive else { return }
        guard let file = staged else {
            finish(.failed, message: L("Download konnte nicht gesichert werden", "Could not save download"))
            return
        }
        if retrying && !allows(retryDestination) {
            Self.clean(file)
            item.retryRequest = nil
            finish(.failed, message: L("Unsicherer Download blockiert", "Unsafe download blocked"), symbol: "exclamationmark.shield")
            return
        }
        if let expectedRetrySize {
            let size = DownloadPartial.size(of: file)
            guard size == expectedRetrySize else {
                Self.clean(file)
                finish(.failed, message: L("Die heruntergeladene Datei ist unvollständig.", "The downloaded file is incomplete."))
                return
            }
        }
        download.delegate = nil
        self.download = nil
        watch = nil
        if appendRange, let range {
            assemble(range, suffix: file)
        } else if audioOnly {
            item.state = .processing
            processing = Task {
                defer { Self.clean(file) }
                do {
                    let audio = try await Self.audio(of: file)
                    try Task.checkCancellation()
                    publish(audio)
                } catch {
                    finish(.failed, message: L("Der Ton dieses Videos lässt sich nicht als m4a speichern.",
                                               "This video's sound cannot be saved as m4a."))
                }
            }
        } else {
            defer { Self.clean(file) }
            publish(file)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        guard download === self.download else { return }
        retainPartial(bytesReceived: download.progress.completedUnitCount)
        if let staged { Self.clean(staged) }
        finish(.failed, message: L("Download fehlgeschlagen: ", "Download failed: ") + error.localizedDescription)
    }

    func pause() -> Bool {
        guard let item, item.canPause, let download else { return false }
        retainPartial(bytesReceived: download.progress.completedUnitCount)
        guard item.partial != nil else { return false }
        download.delegate = nil
        let file = staged
        download.cancel { _ in if let file { Self.clean(file) } }
        item.progress = item.partial?.progress ?? 0
        finish(.paused, message: L("Download pausiert", "Download paused"), symbol: "pause.circle")
        return true
    }

    private func retainPartial(bytesReceived: Int64) {
        guard let item, item.partial == nil, item.retryRequest != nil,
              let staged, let representation = item.representation, allows(representation.url) else { return }
        guard let folder = try? Self.stagingFolder() else { return }
        let target = folder.appending(path: staged.lastPathComponent, directoryHint: .notDirectory)
        item.partial = try? DownloadPartial.capture(staged, into: target, received: bytesReceived, representation: representation)
        if item.partial == nil { Self.clean(target) }
    }

    private func assemble(_ prefix: DownloadPartial, suffix: URL) {
        guard let item else { return }
        item.state = .assembling
        processing = Task {
            defer { Self.clean(suffix) }
            do {
                let folder = try Self.stagingFolder()
                let output = folder.appending(path: item.name, directoryHint: .notDirectory)
                defer { Self.clean(output) }
                let worker = Task.detached(priority: .utility) { try prefix.assemble(suffix, into: output) }
                try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard allows(prefix.representation.url) else {
                    item.clearPartial()
                    finish(.failed, message: L("Unsicherer Download blockiert", "Unsafe download blocked"),
                           symbol: "exclamationmark.shield")
                    return
                }
                publish(output)
            } catch {
                finish(.failed, message: L("Download konnte nicht gesichert werden", "Could not save download"))
            }
        }
    }

    func cancel() {
        guard item?.isActive == true else { return }
        processing?.cancel()
        if let download {
            download.delegate = nil
            let file = staged
            download.cancel { _ in if let file { Self.clean(file) } }
        }
        finish(.cancelled, message: L("Download abgebrochen", "Download cancelled"), symbol: "xmark.circle")
    }

    private func publish(_ file: URL) {
        guard let item, item.isActive, let list else { return }
        do {
            let saved = try list.save(file, for: item)
            finish(.done, file: saved, message: L("Download gespeichert", "Download saved"), symbol: "checkmark.circle.fill")
        } catch SaveError.quarantine {
            finish(.unverified, message: L("Quarantäne konnte nicht bestätigt werden", "Quarantine could not be verified"),
                   symbol: "exclamationmark.shield")
        } catch {
            finish(.failed, message: L("Download konnte nicht gesichert werden", "Could not save download"))
        }
    }

    private func finish(_ state: DownloadItem.State, file: URL? = nil, message: String,
                        symbol: String = "exclamationmark.triangle.fill") {
        guard let item, item.isActive else { return }
        if let file { item.name = file.lastPathComponent }
        item.representation = nil
        if item.retryRequest == nil || (state != .failed && state != .paused) {
            item.clearRetry()
        }
        item.state = state
        download?.delegate = nil
        download = nil
        watch = nil
        processing = nil
        staged = nil
        retryContext = nil
        item.transfer = nil
        list?.completed(item)
        finished(file, message, symbol)
    }

    static func stagingFolder() throws -> URL {
        let root = URL.cachesDirectory.appending(path: Bundle.main.bundleIdentifier ?? "PouBrowser", directoryHint: .isDirectory)
        let folder = root.appending(path: "DownloadStaging", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    static func clean(_ file: URL) { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

    enum SaveError: Error { case quarantine }

    static func save(_ file: URL, in folder: URL, id: UUID? = nil, isPrivate: Bool = false) throws -> URL {
        try DownloadReceipt.publish(file, as: file.lastPathComponent, in: folder) { ready in
            if let id { try DownloadReceipt.identify(ready, as: id) }
            #if os(macOS)
            try quarantine(ready, isPrivate: isPrivate)
            #endif
        }
    }

    #if os(macOS)
    static func savePageExport(_ data: Data, to target: URL, isPrivate: Bool = false) throws {
        let path = target.path(percentEncoded: false)
        var metadata = stat()
        let replacesFile = lstat(path, &metadata) == 0
        guard replacesFile ? metadata.st_mode & S_IFMT == S_IFREG : errno == ENOENT else {
            throw CocoaError(.fileWriteNoPermission)
        }

        let manager = FileManager.default
        let staging = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                      appropriateFor: target.deletingLastPathComponent(), create: true)
        defer { try? manager.removeItem(at: staging) }
        let ready = staging.appending(path: target.lastPathComponent, directoryHint: .notDirectory)
        try data.write(to: ready)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: ready.path(percentEncoded: false))
        try quarantine(ready, isPrivate: isPrivate)

        let source = ready.path(percentEncoded: false)
        let result: Int32
        if replacesFile {
            var current = stat()
            guard lstat(path, &current) == 0, current.st_dev == metadata.st_dev,
                  current.st_ino == metadata.st_ino, current.st_mode == metadata.st_mode else {
                throw CocoaError(.fileWriteFileExists)
            }
            result = rename(source, path)
        } else {
            result = renamex_np(source, path, UInt32(RENAME_EXCL))
        }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private static func quarantine(_ file: URL, isPrivate: Bool = false) throws {
        let mark = "0081;\(String(Int(Date.now.timeIntervalSince1970), radix: 16));PouBrowser;"
        let path = file.path(percentEncoded: false)
        if isPrivate {
            // Overwrite with a UUID-less marker so Gatekeeper stays active without a QuarantineEventsV2 URL entry.
            let result = setxattr(path, "com.apple.quarantine", mark, mark.utf8.count, 0, XATTR_NOFOLLOW)
            guard result == 0 else { throw SaveError.quarantine }
            return
        }
        // Keep the system's marker, including its sandbox flags.
        if isQuarantined(file) { return }
        var target = file
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload,
            kLSQuarantineAgentNameKey as String: "PouBrowser",
            kLSQuarantineTimeStampKey as String: Date.now
        ]
        if (try? target.setResourceValues(values)) != nil, isQuarantined(file) { return }

        let result = setxattr(path, "com.apple.quarantine", mark, mark.utf8.count, 0, XATTR_CREATE | XATTR_NOFOLLOW)
        guard result == 0 || (errno == EEXIST && isQuarantined(file)) else { throw SaveError.quarantine }
    }

    static func isQuarantined(_ file: URL) -> Bool {
        getxattr(file.path(percentEncoded: false), "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) > 0
    }
    #endif

    /// The sound track as .m4a. Passthrough keeps AAC as it is; other codecs are re-encoded.
    private static func audio(of video: URL) async throws -> URL {
        let name = DownloadReceipt.fileName(video.deletingPathExtension().lastPathComponent + ".m4a")
        let folder = video.deletingLastPathComponent().appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let target = folder.appending(path: name, directoryHint: .notDirectory)
        guard let export = AVAssetExportSession(asset: AVURLAsset(url: video), presetName: AVAssetExportPresetAppleM4A) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try await export.export(to: target, as: .m4a)
        return target
    }
}
