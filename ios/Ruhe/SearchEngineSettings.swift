import SwiftUI

struct SearchEngineSettings: View {
    private struct EditorRequest: Identifiable {
        let profile: BrowserProfile
        let entry: SearchEngine.Custom
        var id: UUID { entry.id }
    }

    let profile: BrowserProfile
    @State private var draft: EditorRequest?

    var body: some View {
        Picker(L("Standard-Suchmaschine", "Default search engine"), systemImage: "magnifyingglass", selection: Binding(
            get: { profile.searchSettings.selection }, set: { profile.searchSettings.select($0) }
        )) {
            ForEach(profile.searchSettings.entries) { engine in Text(engine.name).tag(engine.id) }
        }
        .pickerStyle(.menu)
        Button(L("Suchmaschine hinzufügen …", "Add Search Engine …"), systemImage: "plus") {
            draft = EditorRequest(profile: profile, entry: SearchEngine.Custom(name: "", keyword: "", template: ""))
        }
        .sheet(item: $draft) { request in
            SearchEngineEditor(profile: request.profile, item: request.entry)
        }
        if !profile.searchSettings.custom.isEmpty {
            Menu(L("Eigene Suchmaschinen bearbeiten", "Edit Custom Search Engines"), systemImage: "pencil") {
                ForEach(profile.searchSettings.custom) { engine in
                    if let entry = engine.custom {
                        Button(engine.name) { draft = EditorRequest(profile: profile, entry: entry) }
                    }
                }
            }
        }
    }
}

private struct SearchEngineEditor: View {
    let profile: BrowserProfile
    let original: SearchEngine.Custom?
    @State private var entry: SearchEngine.Custom
    @Environment(\.dismiss) private var dismiss

    init(profile: BrowserProfile, item: SearchEngine.Custom) {
        self.profile = profile
        original = item.name.isEmpty ? nil : item
        _entry = State(initialValue: item)
    }

    private var isCurrent: Bool {
        profile.searchSettings.custom.first { $0.id == entry.id.uuidString }?.custom == original
    }

    var body: some View {
        let candidate = isCurrent ? profile.searchSettings.candidate(entry) : nil
        NavigationStack {
            Form {
                TextField(L("Name", "Name"), text: $entry.name)
                TextField(L("Kürzel (optional)", "Shortcut (optional)"), text: $entry.keyword, prompt: Text("wiki"))
                    .autocorrectionDisabled()
                    .browserInputWithoutCapitalization()
                TextField(L("Suchadresse", "Search URL"), text: $entry.template, prompt: Text("https://example.com/search?q=%s"))
                    .autocorrectionDisabled()
                    .browserInputWithoutCapitalization()
                    #if os(iOS)
                    .keyboardType(.URL)
                    #endif
                Text(L("Setze %s an die Stelle des Suchbegriffs. Ein Kürzel wie @wiki Suche verwendet diese Suchmaschine einmalig.",
                       "Put %s where the search term goes. A shortcut like @wiki query uses this engine once."))
                    .font(.footnote).foregroundStyle(.secondary)
                if let example = candidate?.url(for: L("Beispiel", "example")) {
                    LabeledContent(L("Zielvorschau", "Destination preview")) {
                        Text(verbatim: example.absoluteString).textSelection(.enabled)
                    }
                } else if !isCurrent {
                    Text(L("Diese Suchmaschine wurde in einem anderen Fenster geändert.", "This search engine changed in another window."))
                        .foregroundStyle(.secondary)
                } else if !entry.name.isEmpty, !entry.template.isEmpty {
                    Text(L("Prüfe die HTTPS-Adresse mit genau einem %s sowie Name und Kürzel. Beide müssen eindeutig sein.",
                           "Check the HTTPS address for exactly one %s and use a unique name and shortcut."))
                        .foregroundStyle(.secondary)
                }
                if let original, isCurrent {
                    Button(L("Suchmaschine entfernen", "Remove Search Engine"), role: .destructive) {
                        if isCurrent, profile.searchSettings.remove(original.id) { dismiss() }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(original == nil ? L("Suchmaschine hinzufügen", "Add Search Engine") : L("Suchmaschine bearbeiten", "Edit Search Engine"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Abbrechen", "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Speichern", "Save")) {
                        if isCurrent, profile.searchSettings.save(entry) { dismiss() }
                    }
                    .disabled(candidate == nil)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 340)
        #endif
    }
}
