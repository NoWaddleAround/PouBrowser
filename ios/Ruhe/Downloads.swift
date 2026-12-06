import SwiftUI
import WebKit

/// A video or audio file the user long-pressed (or right-clicked), waiting for "Video laden" / "Nur Ton".
struct MediaOffer: Identifiable {
    let id = UUID()
    let url: URL
    let isVideo: Bool
    weak var tab: Browser?
}

/// A finished download on the iPhone, handed to the share sheet ("Bild sichern", "In Dateien sichern").
struct SharedFile: Identifiable {
    let id = UUID()
    let url: URL
    let isPrivate: Bool
}

/// Downloads the user started from a long press. Pages cannot start one (see `decide`).
extension Browser {
    /// Finds `pouImageAtPress` from `Resources/media.js`, which runs in every frame of the app's script world.
    static let downloadScript = WKUserScript(
        source: Bundle.main.url(forResource: "media", withExtension: "js")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "",
        injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)

    /// The image under the last press in the page's main frame, if any.
    func pressedImage() async -> URL? {
        guard let webView,
              let found = try? await webView.callAsyncJavaScript(
                "return window.pouImageAtPress ? pouImageAtPress() : null", contentWorld: .defaultClient) as? String
        else { return nil }
        return URL(string: found)
    }

    /// media.js reports a long-pressed player as JSON: `{kind, url, stream}`.
    func mediaPressed(_ body: String) {
        guard let data = body.data(using: .utf8),
              let found = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let isVideo = found["kind"] as? String == "video"
        guard found["stream"] as? Bool != true, let url = URL(string: found["url"] as? String ?? ""),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            log("DOWNLOAD nicht möglich, Stream")
            show(L("Dieses Video ist ein Stream und lässt sich nicht als Datei laden.",
                   "This video is a stream and cannot be saved as a file."), symbol: "exclamationmark.triangle.fill")
            return
        }
        guard session.current === self else { return }
        session.mediaOffer = MediaOffer(url: url, isVideo: isVideo, tab: self)
    }

    func download(_ url: URL, audioOnly: Bool = false, includesReferrer: Bool = true) {
        guard let webView else { return }
        guard session.allowsDownload(url) else {
            show(L("Unsicherer Download blockiert", "Unsafe download blocked"), symbol: "exclamationmark.shield")
            return
        }
        log("DOWNLOAD \(audioOnly ? "nur Ton " : "")\(url.host() ?? "")")
        var request = URLRequest(url: url)
        if includesReferrer, let page = webView.url,
           page.scheme == url.scheme, page.host() == url.host(), page.port == url.port {
            var referrer = URLComponents(url: page, resolvingAgainstBaseURL: false)
            referrer?.fragment = nil
            referrer?.query = nil
            referrer?.user = nil
            referrer?.password = nil
            request.setValue(referrer?.url?.absoluteString, forHTTPHeaderField: "Referer")
        }
        show(L("Lädt …", "Downloading …"), symbol: "arrow.down.circle")
        webView.startDownload(using: request) { download in
            self.trackDownload(download, audioOnly: audioOnly)
        }
    }

    func trackDownload(_ download: WKDownload, audioOnly: Bool = false) {
        if isPrivate, !session.tabs.contains(where: { $0 === self }), session.glance !== self {
            download.cancel(nil)
            return
        }
        guard !(download.delegate is DownloadTransfer) else { return }
        let id = UUID()
        activeDownloads.insert(id)
        let list = isPrivate ? session.privateDownloads : session.profile.downloads
        let store = download.webView?.configuration.websiteDataStore ?? webView?.configuration.websiteDataStore
        list.start(download, id: id, audioOnly: audioOnly, store: store, allows: session.allowsDownload) { [weak self] file, message, symbol in
            guard let self else { return }
            activeDownloads.remove(id)
            log("DOWNLOAD \(message)")
            guard session.current === self, !session.isProfileHidden else { return }
            show(message, symbol: symbol)
            #if os(iOS)
            if let file, !session.showsDownloads { session.sharedFile = SharedFile(url: file, isPrivate: isPrivate) }
            #endif
        }
    }

    func savePageArchive(_ data: Data, title: String) throws {
        let staging = try DownloadTransfer.stagingFolder()
        let name = DownloadReceipt.fileName(title.isEmpty ? "Page.webarchive" : title + ".webarchive")
        let file = staging.appending(path: name, directoryHint: .notDirectory)
        defer { DownloadTransfer.clean(file) }
        try data.write(to: file, options: .atomic)
        let saved = try DownloadTransfer.save(file, in: Self.downloadFolder(profileID: session.profile.id))
        show(L("Seite gespeichert", "Page saved"), symbol: "checkmark.circle.fill")
        #if os(iOS)
        session.sharedFile = SharedFile(url: saved, isPrivate: isPrivate)
        #endif
    }

    /// The Mac's Downloads folder or the profile's directory in the iPhone app's Files location.
    static func downloadFolder(profileID: UUID? = nil) -> URL {
        #if os(macOS)
        .downloadsDirectory
        #else
        if let profileID {
            return URL.documentsDirectory.appending(path: "Profiles").appending(path: profileID.uuidString).appending(path: "Downloads")
        }
        return URL.documentsDirectory.appending(path: "Downloads")
        #endif
    }
}

extension Session {
    func allowsDownload(_ candidate: URL?) -> Bool {
        guard let url = BrowserLink.webURL(candidate), Browser.site(url).map(blockedSites.contains) != true else { return false }
        return !httpsOnly || url.scheme?.lowercased() == "https" || Browser.isLocal(url)
            || Browser.site(url).map(httpHosts.contains) == true
    }
}

/// UIKit sharing for downloaded files and browser pages.
#if os(iOS)
struct ShareSheet: UIViewControllerRepresentable {
    private let activityItems: @MainActor () -> [Any]

    init(file: URL) { activityItems = { [file] } }

    init(page: URL, webView: @escaping @MainActor () -> WKWebView?) {
        activityItems = {
            var items: [Any] = [page]
            if let document = webView() { items.append(document) }
            return items
        }
    }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems(), applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
