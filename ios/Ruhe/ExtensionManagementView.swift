import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct ExtensionManagementView: View {
    let session: Session
    @State private var importType: UTType = .folder
    @State private var importsExtension = false
    @State private var removingExtension: String?
    @State private var search = ""
    @State private var editingShortcut: ShortcutSelection?
    @State private var updateTarget: WKWebExtensionContext?
    @State private var importDestination: Extensions?

    var body: some View {
        form
            #if os(macOS)
            .sheet(item: $editingShortcut) { selected in
                ExtensionShortcutEditor(extensions: session.extensions, selection: selected)
            }
            #else
            .navigationDestination(item: $editingShortcut) { selected in
                ExtensionShortcutEditor(extensions: session.extensions, selection: selected)
            }
            #endif
            .fileImporter(isPresented: $importsExtension, allowedContentTypes: [importType]) { result in
                let target = updateTarget
                let destination = importDestination
                updateTarget = nil
                importDestination = nil
                guard case .success(let url) = result, let destination,
                      destination === session.extensions else { return }
                Task {
                    if let target { await destination.update(target, from: url) }
                    else { await destination.install(from: url) }
                }
            }
            .alert(L("Erweiterungen", "Extensions"), isPresented: Binding(
                get: { session.extensions.settingsError != nil },
                set: { if !$0 { session.extensions.settingsError = nil } }
            )) {
                Button(L("OK", "OK")) { session.extensions.settingsError = nil }
            } message: {
                Text(session.extensions.settingsError ?? "")
            }
            .confirmationDialog(L("Erweiterung entfernen?", "Remove extension?"), isPresented: Binding(
                get: { removingExtension != nil },
                set: { if !$0 { removingExtension = nil } }
            ), titleVisibility: .visible, presenting: removingExtension) { identifier in
                Button(L("Entfernen", "Remove"), role: .destructive) {
                    if let context = session.extensions.installed.first(where: { $0.uniqueIdentifier == identifier }) {
                        session.extensions.remove(context)
                    }
                }
            }
    }

    private var form: some View {
        let installed = session.extensions.installed
        let matches = search.isEmpty ? installed : installed.filter { Extensions.name(of: $0).localizedStandardContains(search) }
        return Form {
            Section {
                TextField(L("Erweiterungen suchen", "Search Extensions"), text: $search)
                if installed.isEmpty {
                    Text(L("Keine Erweiterungen installiert", "No extensions installed")).foregroundStyle(.secondary)
                } else if matches.isEmpty {
                    Text(L("Keine Treffer", "No matches")).foregroundStyle(.secondary)
                }
                ForEach(matches, id: \.uniqueIdentifier) { context in
                    let name = Extensions.name(of: context)
                    let updating = session.extensions.updatingExtension == context.uniqueIdentifier
                    LabeledContent {
                        HStack(spacing: 10) {
                            if let url = context.optionsPageURL {
                                Button(L("Optionen", "Options")) { session.openInNewTab(url, isPrivate: false) }
                                    .disabled(!context.isLoaded)
                            }
                            Button(role: .destructive) { removingExtension = context.uniqueIdentifier } label: {
                                Label(L("\(name) entfernen", "Remove \(name)"), systemImage: "trash")
                                    .labelStyle(.iconOnly)
                            }
                            .help(L("Erweiterung entfernen", "Remove extension"))
                            .disabled(updating)
                            Toggle(name, isOn: Binding(
                                get: { session.extensions.active.contains { $0 === context } },
                                set: { session.extensions.setEnabled($0, for: context) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .disabled(updating)
                        }
                    } label: {
                        Label {
                            Text(name)
                        } icon: {
                            if let icon = context.webExtension.icon(for: CGSize(width: 20, height: 20)) {
                                Image(browserImage: icon)
                            } else {
                                Image(systemName: "puzzlepiece.extension")
                            }
                        }
                        if let version = context.webExtension.version { Text(version).foregroundStyle(.secondary) }
                    }
                    DisclosureGroup(L("Details", "Details")) {
                        let _ = session.extensions.runtimeErrorRevision
                        if let description = context.webExtension.displayDescription { Text(description) }
                        if !context.errors.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(context.errors.enumerated()), id: \.offset) { _, error in
                                    Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
                                        .font(.caption)
                                        .foregroundStyle(.red)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        if updating {
                            ProgressView(L("Update wird geprüft …", "Checking update …"))
                        } else {
                            Menu(L("Aktualisieren …", "Update …"), systemImage: "arrow.clockwise") {
                                #if os(macOS)
                                if session.extensions.storeItem(for: context) != nil, session.extensions.canUseStore(in: session) {
                                    Button(L("Im Chrome Web Store nach Update suchen", "Check for Update in Chrome Web Store"),
                                           systemImage: "arrow.clockwise") {
                                        Task { await session.extensions.updateFromStore(context, in: session) }
                                    }
                                    Divider()
                                }
                                #endif
                                Button(L("Ordner auswählen …", "Choose Folder …"), systemImage: "folder") {
                                    choose(.folder, replacing: context)
                                }
                                Button(L("ZIP-Datei auswählen …", "Choose ZIP File …"), systemImage: "doc.zipper") {
                                    choose(.zip, replacing: context)
                                }
                                #if os(macOS)
                                Button(L("CRX3-Datei auswählen …", "Choose CRX3 File …"), systemImage: "doc.badge.plus") {
                                    choose(UTType(filenameExtension: "crx") ?? .data, replacing: context)
                                }
                                #endif
                            }
                            .disabled(session.extensions.installing || session.extensions.updatingExtension != nil)
                        }
                        let requested = context.webExtension.requestedPermissions
                        let requiredPatterns = context.webExtension.allRequestedMatchPatterns
                        let permissions = requested.union(context.webExtension.optionalPermissions).union(context.grantedPermissions.keys)
                        let patterns = requiredPatterns.union(context.webExtension.optionalPermissionMatchPatterns)
                            .union(context.grantedPermissionMatchPatterns.keys).union(context.deniedPermissionMatchPatterns.keys)
                        ForEach(permissions.sorted { $0.rawValue < $1.rawValue }, id: \.rawValue) { permission in
                            Toggle(permission.rawValue, isOn: Binding(
                                get: { context.hasPermission(permission) },
                                set: { session.extensions.setAllowed($0, permission: permission, in: context) }
                            ))
                        }
                        ForEach(patterns.sorted { $0.string < $1.string }, id: \.string) { pattern in
                            Toggle(pattern.string, isOn: Binding(
                                get: { context.grantedPermissionMatchPatterns[pattern] != nil },
                                set: { session.extensions.setAllowed($0, pattern: pattern, in: context) }
                            ))
                        }
                        ForEach(context.commands, id: \.id) { command in
                            LabeledContent(Extensions.title(of: command)) {
                                Button {
                                    editingShortcut = ShortcutSelection(context: context, command: command)
                                } label: {
                                    Text(session.extensions.shortcut(for: command, in: context)?.displayName
                                         ?? L("Tastenkürzel festlegen …", "Set shortcut …"))
                                }
                                .accessibilityLabel(L("Tastenkürzel für \(Extensions.title(of: command))",
                                                      "Shortcut for \(Extensions.title(of: command))"))
                                .accessibilityValue(session.extensions.shortcut(for: command, in: context)?.displayName ?? "")
                            }
                        }
                    }
                    .disabled(updating)
                }
            } header: {
                Text(L("Installiert", "Installed"))
            }
            Section {
                Menu(L("Erweiterung hinzufügen …", "Add Extension …")) {
                    Button(L("Ordner auswählen …", "Choose Folder …"), systemImage: "folder") { choose(.folder) }
                    Button(L("ZIP-Datei auswählen …", "Choose ZIP File …"), systemImage: "doc.zipper") { choose(.zip) }
                    #if os(macOS)
                    Button(L("CRX3-Datei auswählen …", "Choose CRX3 File …"), systemImage: "doc.badge.plus") {
                        choose(UTType(filenameExtension: "crx") ?? .data)
                    }
                    if session.extensions.canUseStore(in: session) {
                        Divider()
                        Button(L("Chrome Web Store öffnen", "Open Chrome Web Store"), systemImage: "arrow.up.right.square") {
                            guard session.extensions.canUseStore(in: session) else { return }
                            session.openInNewTab(URL(string: "https://chromewebstore.google.com/")!, isPrivate: false)
                        }
                    }
                    #endif
                }
                .disabled(session.extensions.installing || session.extensions.updatingExtension != nil)
            } footer: {
                #if os(macOS)
                Text(L("PouBrowser unterstützt kompatible WebExtensions aus Ordnern, ZIP- und lokal ausgewählten CRX3-Dateien.",
                       "PouBrowser supports compatible WebExtensions from folders, ZIP files and locally selected CRX3 files."))
                #else
                Text(L("PouBrowser unterstützt kompatible WebExtensions aus einem Ordner oder einer ZIP-Datei.",
                       "PouBrowser supports compatible WebExtensions from a folder or ZIP file."))
                #endif
            }
        }
        .formStyle(.grouped)
    }

    private func choose(_ type: UTType, replacing context: WKWebExtensionContext? = nil) {
        importDestination = session.extensions
        updateTarget = context
        importType = type
        importsExtension = true
    }
}

private struct ShortcutSelection: Identifiable, Hashable {
    let context: WKWebExtensionContext
    let command: WKWebExtension.Command
    var id: ObjectIdentifier { ObjectIdentifier(command) }
}

private struct ExtensionShortcutEditor: View {
    let extensions: Extensions
    let selection: ShortcutSelection
    @Environment(\.dismiss) private var dismiss
    @State private var key: String
    @State private var modifiers: ExtensionShortcut.Modifiers
    @State private var error: String?

    init(extensions: Extensions, selection: ShortcutSelection) {
        self.extensions = extensions
        self.selection = selection
        let shortcut = extensions.shortcut(for: selection.command, in: selection.context)
            ?? extensions.suggestedShortcut(for: selection.command, in: selection.context)
        _key = State(initialValue: shortcut?.key ?? "y")
        _modifiers = State(initialValue: shortcut?.modifiers ?? [.command, .shift])
    }

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 16) {
            Text(Extensions.title(of: selection.command)).font(.headline)
            Text(Extensions.name(of: selection.context)).foregroundStyle(.secondary)
            Form {
                keyPicker
                HStack { modifierToggles }
            }
            guidance
            HStack {
                removeButton
                Spacer()
                Button(L("Abbrechen", "Cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                saveButton.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 440)
        #else
        Form {
            Section {
                keyPicker
                modifierToggles
            } header: {
                Text(Extensions.name(of: selection.context))
            } footer: {
                guidance
            }
            removeButton
        }
        .navigationTitle(Extensions.title(of: selection.command))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { saveButton } }
        #endif
    }

    private var keyPicker: some View {
        Picker(L("Taste", "Key"), selection: $key) {
            ForEach(ExtensionShortcut.keys, id: \.self) { Text($0.uppercased()).tag($0) }
        }
    }

    @ViewBuilder private var modifierToggles: some View {
        modifier(L("Control", "Control"), .control)
        modifier(L("Option", "Option"), ExtensionShortcut.option)
        modifier(L("Umschalt", "Shift"), .shift)
        modifier(L("Befehl", "Command"), .command)
    }

    private var guidance: some View {
        Text(error ?? L("Wähle Befehl oder Control mit Umschalt. Das Kürzel gilt beim Surfen in diesem Profil.",
                        "Choose Command or Control with Shift. The shortcut works while browsing in this profile."))
            .foregroundStyle(.secondary)
    }

    @ViewBuilder private var removeButton: some View {
        if extensions.shortcut(for: selection.command, in: selection.context) != nil {
            Button(L("Kürzel entfernen", "Remove Shortcut"), role: .destructive) { save(nil) }
        }
    }

    private var saveButton: some View {
        Button(L("Speichern", "Save")) {
            guard let shortcut = ExtensionShortcut(key: key, modifiers: modifiers) else {
                error = L("Diese Tastenkombination ist für die Eingabe oder Bedienung reserviert.",
                          "This combination is reserved for typing or accessibility.")
                return
            }
            save(shortcut)
        }
    }

    private func modifier(_ title: String, _ flag: ExtensionShortcut.Modifiers) -> some View {
        Toggle(title, isOn: Binding(get: { modifiers.contains(flag) }, set: { enabled in
            if enabled { modifiers.insert(flag) } else { modifiers.remove(flag) }
        }))
    }

    private func save(_ shortcut: ExtensionShortcut?) {
        error = extensions.setShortcut(shortcut, for: selection.command, in: selection.context)
        if error == nil { dismiss() }
    }
}
