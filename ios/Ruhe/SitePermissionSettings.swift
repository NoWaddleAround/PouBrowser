import SwiftUI

struct SitePermissionSettings: View {
    let session: Session
    @State private var editor: Selection?

    private struct Selection: Identifiable {
        let id = UUID()
        let origin: String?
    }

    var body: some View {
        Section(L("Website-Berechtigungen", "Website Permissions")) {
            ForEach(session.profile.sitePermissions.origins, id: \.self) { origin in
                Button {
                    editor = Selection(origin: origin)
                } label: {
                    LabeledContent {
                        Text(summary(origin)).foregroundStyle(.secondary)
                    } label: {
                        Text(verbatim: origin).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            Button(L("Website hinzufügen …", "Add Website …"), systemImage: "plus") {
                editor = Selection(origin: nil)
            }
            .sheet(item: $editor) { selection in
                SitePermissionEditor(session: session, origin: selection.origin)
            }
        }
    }

    private func summary(_ origin: String) -> String {
        SitePermission.supported.compactMap { permission in
            let choice = session.profile.sitePermissions.choice(permission, on: origin)
            return choice == .ask ? nil : "\(permission.title) · \(choice.title)"
        }.joined(separator: ", ")
    }
}

private struct SitePermissionEditor: View {
    let session: Session
    let existing: String?
    let original: [SitePermission: SitePermissionChoice]
    @State private var address = ""
    @State private var choices: [SitePermission: SitePermissionChoice]
    @Environment(\.dismiss) private var dismiss

    init(session: Session, origin: String?) {
        self.session = session
        existing = origin
        let rules = session.profile.sitePermissions
        original = origin.map { rules.choices(on: $0) } ?? [:]
        _choices = State(initialValue: Dictionary(uniqueKeysWithValues: SitePermission.supported.map { permission in
            (permission, origin.map { rules.choice(permission, on: $0) } ?? .ask)
        }))
    }

    private var origin: String? { existing ?? SitePermission.origin(BrowserLink.address(address)) }

    private var canSave: Bool {
        guard !session.isProfileHidden, let origin else { return false }
        return session.profile.sitePermissions.choices(on: origin) == original
    }

    var body: some View {
        NavigationStack {
            Form {
                if existing == nil {
                    TextField(L("Website-Adresse", "Website Address"), text: $address, prompt: Text("https://example.com"))
                        .browserInputWithoutCapitalization()
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .keyboardType(.URL)
                        #endif
                }
                if let origin {
                    LabeledContent(L("Gilt für", "Applies to")) { Text(verbatim: origin) }
                } else if !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(L("Gib eine gültige HTTPS-Adresse oder eine lokale Loopback-Adresse ein.",
                           "Enter a valid HTTPS address or a local loopback address."))
                        .foregroundStyle(.secondary)
                }
                ForEach(SitePermission.supported) { permission in
                    Picker(permission.title, selection: Binding(
                        get: { choices[permission] ?? .ask }, set: { choices[permission] = $0 }
                    )) {
                        ForEach(SitePermissionChoice.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                }
                if origin != nil, !canSave {
                    Text(L("Für diese Website steht bereits eine andere Einstellung in der Liste.",
                           "A different setting for this website is already in the list."))
                        .foregroundStyle(.secondary)
                }
                Text(L("Die Regeln gelten für Protokoll, Host und Port. Betroffene Seiten laden beim Speichern neu. Ihre Anmeldefenster schließen sich.",
                       "Rules apply to the scheme, host, and port. Affected pages reload when you save, and their sign-in windows close."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            .navigationTitle(L("Website-Berechtigungen", "Website Permissions"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Abbrechen", "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Speichern", "Save")) {
                        guard canSave, let origin else { return }
                        session.setSitePermissions(choices, on: origin)
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 450, minHeight: 320)
        #endif
    }
}
