import SwiftUI
import UniformTypeIdentifiers

struct MacTabShares: View {
    let session: Session
    @Environment(\.dismiss) private var dismiss
    @State private var imports = false
    @State private var importFile: URL?
    @State private var exports = false
    @State private var preview: [URL] = []
    @State private var document: TabShareDocument?
    @State private var exportName = ""
    @State private var status = ""

    private var allowedPreview: [URL] { preview.filter(session.allowsRetainingAddress) }

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 16) {
            Text(L("Tab-Freigaben", "Tab Shares")).font(.headline)
            HStack {
                Button(L("Tab-Freigabe öffnen …", "Open Tab Share …")) { imports = true }
                    .disabled(importFile != nil)
                Button(L("Tabs dieses Fensters exportieren …", "Export Tabs in This Window …"), action: exportTabs)
                    .disabled(session.tabsForSharing.isEmpty)
            }
            Text(L("Freigabedateien enthalten Website-Adressen und Pfade. Abfragen und Sprungmarken werden entfernt.",
                   "Tab share files contain website addresses and paths. Query strings and fragments are removed."))
                .foregroundStyle(.secondary)
            if !allowedPreview.isEmpty {
                Text(L("In „\(session.profileName)“ öffnen", "Open in “\(session.profileName)”"))
                    .font(.subheadline.bold())
                List(allowedPreview, id: \.self) { url in
                    Text(url.absoluteString).textSelection(.enabled)
                }
                .frame(minHeight: 140, maxHeight: 280)
            }
            if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button(L("Schließen", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
                if !allowedPreview.isEmpty {
                    Button(L("Tabs öffnen", "Open Tabs")) {
                        session.openSharedTabs(allowedPreview)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(24)
        .frame(width: 530)
        .modifier(TabSharesFileIO(session: session, imports: $imports, importFile: $importFile,
                                  exports: $exports, preview: $preview, document: $document,
                                  exportName: $exportName, status: $status, allowedPreview: allowedPreview))
        #else
        NavigationStack {
            List {
                Section {
                    Button(L("Tab-Freigabe öffnen …", "Open Tab Share …"), systemImage: "square.and.arrow.down") {
                        imports = true
                    }
                    .disabled(importFile != nil)
                    Button(L("Offene Tabs exportieren …", "Export Open Tabs …"), systemImage: "square.and.arrow.up", action: exportTabs)
                        .disabled(session.tabsForSharing.isEmpty)
                } footer: {
                    Text(L("Freigabedateien enthalten Website-Adressen und Pfade. Abfragen und Sprungmarken werden entfernt.",
                           "Tab share files contain website addresses and paths. Query strings and fragments are removed."))
                }
                if !allowedPreview.isEmpty {
                    Section(L("In „\(session.profileName)“ öffnen", "Open in “\(session.profileName)”")) {
                        ForEach(allowedPreview, id: \.self) { url in
                            Text(url.absoluteString).font(.footnote).textSelection(.enabled)
                        }
                        Button {
                            session.openSharedTabs(allowedPreview)
                            dismiss()
                        } label: {
                            Label(L("\(allowedPreview.count) Tabs öffnen", "Open \(allowedPreview.count) Tabs"), systemImage: "plus.square.on.square")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                if !status.isEmpty {
                    Section {
                        Text(status).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(L("Tab-Freigaben", "Tab Shares"))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Fertig", "Done")) { dismiss() }
                }
            }
        }
        .modifier(TabSharesFileIO(session: session, imports: $imports, importFile: $importFile,
                                  exports: $exports, preview: $preview, document: $document,
                                  exportName: $exportName, status: $status, allowedPreview: allowedPreview))
        #endif
    }

    private func exportTabs() {
        guard session.canShareTabs else { return }
        do {
            guard let data = try SharedTabFile.snapshot(session.tabsForSharing) else {
                status = L("Keine exportierbaren Tabs vorhanden.", "No tabs can be exported.")
                return
            }
            document = TabShareDocument(data: data)
            exportName = SharedTabFile.name(for: UUID())
            exports = true
        } catch {
            status = L("Die Tab-Freigabe ließ sich nicht erstellen.", "Could not create the tab share.")
        }
    }
}

private struct TabSharesFileIO: ViewModifier {
    let session: Session
    @Binding var imports: Bool
    @Binding var importFile: URL?
    @Binding var exports: Bool
    @Binding var preview: [URL]
    @Binding var document: TabShareDocument?
    @Binding var exportName: String
    @Binding var status: String
    let allowedPreview: [URL]
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .onChange(of: session.canShareTabs) { if !session.canShareTabs { dismiss() } }
            .fileImporter(isPresented: $imports, allowedContentTypes: [.json]) { result in
                guard session.canShareTabs else { return }
                if case .failure(let error) = result, (error as? CocoaError)?.code == .userCancelled { return }
                preview = []
                if case .success(let file) = result {
                    importFile = file
                    status = L("Tab-Freigabe wird gelesen …", "Reading tab share …")
                } else {
                    status = L("Die Tab-Freigabe ließ sich nicht öffnen.", "Could not open the tab share.")
                }
            }
            .task(id: importFile) { if let importFile { await read(importFile) } }
            .fileExporter(isPresented: $exports, document: document, contentType: .json, defaultFilename: exportName) { result in
                if case .success = result {
                    status = L("Tab-Freigabe gespeichert.", "Tab share saved.")
                } else if case .failure(let error) = result, (error as? CocoaError)?.code != .userCancelled {
                    status = L("Die Tab-Freigabe ließ sich nicht speichern.", "Could not save the tab share.")
                }
                document = nil
            }
    }

    private func read(_ file: URL) async {
        let result = await Task.detached {
            let access = file.startAccessingSecurityScopedResource()
            defer { if access { file.stopAccessingSecurityScopedResource() } }
            return Result { try SharedTabFile.read(file) }
        }.value
        guard !Task.isCancelled, session.canShareTabs else { return }
        if case .success(let urls) = result {
            preview = urls
            status = allowedPreview.isEmpty ? L("Keine verfügbaren Seiten in dieser Freigabe.", "This share has no available pages.") : ""
        } else {
            status = L("Die Tab-Freigabe ließ sich nicht öffnen.", "Could not open the tab share.")
        }
        importFile = nil
    }
}

private struct TabShareDocument: FileDocument {
    static let readableContentTypes = [UTType.json]
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
