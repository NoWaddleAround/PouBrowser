import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers

// What Chrome and Brave have beside the page: a downloads list, tab search, a QR code for the page and
// bookmark import/export.

struct DownloadsView: View {
    let session: Session
    @Environment(\.dismiss) private var dismiss
    @State private var unavailable = false
    @State private var retryUnavailable = false
    @State private var pauseUnavailable = false
    #if os(iOS)
    @State private var share: SharedFile?
    #endif

    var body: some View {
        let downloads = session.downloads
        let shown = downloads.items
        NavigationStack {
            List {
                ForEach(shown) { item in
                    HStack {
                        if item.state == .done {
                            Button { open(item, in: downloads) } label: { row(item) }
                                .tint(.primary)
                        } else {
                            row(item)
                        }
                        if item.canPause {
                            Button { pauseUnavailable = !item.pause() } label: { Image(systemName: "pause.circle") }
                                .buttonStyle(.borderless)
                                .help(L("Pausieren", "Pause"))
                                .accessibilityLabel(L("Download pausieren: ", "Pause download: ") + item.name)
                        }
                        if item.isActive || item.state == .paused {
                            Button { item.cancel() } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(L("Download abbrechen: ", "Cancel download: ") + item.name)
                        }
                        if item.canRetry || item.canResume {
                            let title = item.canResume ? L("Fortsetzen", "Resume") : L("Erneut versuchen", "Retry")
                            Button {
                                guard session.downloads === downloads, !session.isProfileHidden, let store = session.downloadDataStore,
                                      downloads.retry(item, in: store, using: session.current?.webView,
                                                      allows: session.allowsDownload) else {
                                    retryUnavailable = true
                                    return
                                }
                            } label: { Image(systemName: item.canResume ? "play.circle" : "arrow.clockwise.circle") }
                            .buttonStyle(.borderless)
                            .help(title)
                            .accessibilityLabel("\(title): \(item.name)")
                        }
                    }
                    .deleteDisabled(item.isActive)
                    .contextMenu {
                        if !item.isActive {
                            Button(L("Aus Liste entfernen", "Remove from list"), systemImage: "trash") {
                                downloads.remove([item.id])
                            }
                        }
                    }
                }
                .onDelete { offsets in
                    downloads.remove(Set(offsets.compactMap { shown.indices.contains($0) ? shown[$0].id : nil }))
                }
            }
            .overlay {
                if shown.isEmpty { ContentUnavailableView(L("Keine Downloads", "No downloads"), systemImage: "arrow.down.circle") }
            }
            .navigationTitle(L("Downloads", "Downloads"))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L("Fertig", "Done")) { dismiss() } }
                ToolbarItem(placement: .browserLeading) {
                    Button(L("Ordner öffnen", "Open folder"), systemImage: "folder") {
                        #if os(macOS)
                        NSWorkspace.shared.open(downloads.folder)
                        #else
                        // The Files app shows the app's Downloads directory (UIFileSharingEnabled).
                        if let url = URL(string: "shareddocuments://" + downloads.folder.path()) { UIApplication.shared.open(url) }
                        #endif
                    }
                }
            }
        }
        .alert(L("Datei konnte nicht geöffnet werden", "Could not open the file"), isPresented: $unavailable) {
            Button("OK", role: .cancel) {}
        }
        .alert(L("Download kann gerade nicht erneut gestartet werden", "The download could not be restarted"), isPresented: $retryUnavailable) {
            Button("OK", role: .cancel) {}
        }
        .alert(L("Dateiteil zum Pausieren gerade nicht verfügbar", "Partial file unavailable for pausing"), isPresented: $pauseUnavailable) {
            Button("OK", role: .cancel) {}
        }
        #if os(iOS)
        .sheet(item: $share) { ShareSheet(file: $0.url).presentationDetents([.medium, .large]) }
        #endif
    }

    private func row(_ item: DownloadItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.name).lineLimit(1)
            Group {
                switch item.state {
                case .starting: ProgressView().accessibilityLabel(L("Wird gestartet", "Starting"))
                case .running: ProgressView(value: item.progress)
                case .paused: Text(L("Pausiert", "Paused"))
                case .assembling: Text(L("Dateiteile werden zusammengefügt", "Joining file parts"))
                case .processing: Text(L("Ton wird verarbeitet", "Processing audio"))
                case .done: Text(item.date.formatted(date: .abbreviated, time: .shortened))
                case .failed: Text(L("Fehlgeschlagen", "Failed")).foregroundStyle(.red)
                case .unverified: Text(L("Quarantäne konnte nicht bestätigt werden", "Quarantine could not be verified")).foregroundStyle(.orange)
                case .cancelled: Text(L("Abgebrochen", "Cancelled"))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func open(_ item: DownloadItem, in list: DownloadList) {
        guard let file = list.file(for: item) else { unavailable = true; return }
        #if os(macOS)
        if DownloadTransfer.isQuarantined(file) {
            unavailable = !NSWorkspace.shared.open(file)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
        #else
        share = SharedFile(url: file, isPrivate: session.current.isPrivate)
        #endif
    }
}

/// Chrome's "Tabs suchen" (⇧⌘A): every open tab by title and address.
struct TabSearchView: View {
    let session: Session
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var searching: Bool

    private var results: [Browser] { Self.matches(session.tabs, text, groups: session.tabGroups) }

    var body: some View {
        NavigationStack {
            List(results, id: \.self) { tab in
                Button { open(tab) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        TabTitle(title: tab.label)
                        Text(tab.address.map(Library.bare) ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .tint(.primary)
            }
            #if os(macOS)
            .searchable(text: $text, prompt: L("Tabs suchen", "Search tabs"))
            #else
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: L("Tabs suchen", "Search tabs"))
            #endif
            .searchFocused($searching)
            .task { searching = true }
            .onSubmit(of: .search) {
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let first = results.first { open(first) }
            }
            .navigationTitle(L("Tabs suchen", "Search tabs"))
            .inlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Fertig", "Done")) { dismiss() } } }
        }
    }

    private func open(_ tab: Browser) {
        guard session.tabs.contains(where: { $0 === tab }) else { return }
        session.select(tab)
        dismiss()
    }

    static func matches(_ tabs: [Browser], _ text: String, groups: [BrowserTabGroup]) -> [Browser] {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return tabs }
        let matchingGroups = Set(groups.filter { $0.name.localizedStandardContains(needle) }.map(\.id))
        return tabs.filter { tab in
            tab.label.localizedStandardContains(needle) ||
                tab.address.map(Library.bare)?.localizedStandardContains(needle) == true ||
                tab.groupID.map(matchingGroups.contains) == true
        }
    }
}

/// Chrome's "QR-Code erstellen" for the page in front.
struct QRCodeView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let image = Self.image(for: url.absoluteString) {
                    Image(browserImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 280)
                        .accessibilityLabel(L("QR-Code für ", "QR code for ") + url.absoluteString)
                    ShareLink(item: Image(browserImage: image), preview: SharePreview(url.host() ?? "QR", image: Image(browserImage: image))) {
                        Label(L("Bild teilen", "Share image"), systemImage: "square.and.arrow.up")
                    }
                }
                Text(url.absoluteString).font(.caption).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
            }
            .padding()
            .navigationTitle(L("QR-Code", "QR code"))
            .inlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Fertig", "Done")) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private static let context = CIContext()

    static func image(for text: String) -> BrowserImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let code = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = context.createCGImage(code, from: code.extent) else { return nil }
        #if os(macOS)
        return NSImage(cgImage: cg, size: .zero)
        #else
        return UIImage(cgImage: cg)
        #endif
    }
}

/// The export file for `.fileExporter`.
struct BookmarksDocument: FileDocument {
    static let readableContentTypes = [UTType.html]
    let text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws { text = "" }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: Data(text.utf8)) }
}
