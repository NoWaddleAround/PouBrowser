import CoreTransferable
import LocalAuthentication
import Observation
import Security
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Chrome-style password manager: sign-ins live in the system keychain, filling and showing them needs
/// Face ID, Touch ID or the device passcode. Typed passwords only ever travel through the app's own script world.
@MainActor @Observable
final class Passwords {
    /// Origins with saved sign-ins (no secrets), for the key button in the address field.
    private var origins: Set<String> = []
    @ObservationIgnored private var unlockedUntil = Date.distantPast
    /// Why the last unlock failed, for the notice.
    @ObservationIgnored private(set) var lastError: String?
    /// Bumped on every change, so the sync can tell (`Sync.swift`).
    @ObservationIgnored var changed: (Credential.Scope) -> Void = { _ in }

    private let profileID: UUID?

    init(profileID: UUID?) {
        self.profileID = profileID
        refreshOrigins()
    }

    func has(_ url: URL?) -> Bool {
        Credential.allowedOrigin(url).map { origins.contains($0.address) } ?? false
    }

    /// Accounts for the exact origin, without passwords.
    func accounts(for url: URL?) -> [Credential] {
        guard let origin = Credential.allowedOrigin(url) else { return [] }
        return (try? readCredentials(scope: .origin, site: .origin(origin), secrets: false)) ?? []
    }

    /// Asks for Face ID, Touch ID or the passcode. Browsing saved passwords can reuse a recent unlock.
    func unlock(_ reason: String, allowReuse: Bool = true) async -> Bool {
        guard !Task.isCancelled else { return false }
        lastError = nil
        if allowReuse && unlockedUntil > .now { return true }
        let context = LAContext()
        do {
            let approved = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            } onCancel: {
                Task { @MainActor in context.invalidate() }
            }
            guard approved, !Task.isCancelled else { return false }
        } catch {
            if !Task.isCancelled { lastError = error.localizedDescription }
            return false
        }
        unlockedUntil = .now.addingTimeInterval(120)
        return true
    }

    func all() -> [Credential] {
        let legacy = (try? syncCredentials(for: .legacy)) ?? []
        let scoped = (try? syncCredentials(for: .origin)) ?? []
        return (legacy + scoped).sorted { ($0.site.address, $0.user) < ($1.site.address, $1.user) }
    }

    func password(for account: Credential) -> String? {
        let matches = try? readCredentials(scope: account.site.scope, site: account.site, secrets: true)
        return matches?.first { $0.user == account.user }?.password
    }

    func isSaved(_ credential: Credential) -> Bool {
        password(for: credential) == credential.password
    }

    /// The keychain's status code; errSecSuccess when saved.
    @discardableResult
    func save(_ credential: Credential, notify: Bool = true) -> OSStatus {
        let match = match(credential)
        let secret = [kSecValueData as String: Data(credential.password.utf8)]
        var status = SecItemUpdate(match as CFDictionary, secret as CFDictionary)
        if status == errSecItemNotFound { status = add(credential) }
        guard status == errSecSuccess else { return status }
        if credential.site.scope == .origin { origins.insert(credential.site.address) }
        if notify { changed(credential.site.scope) }
        return status
    }

    enum EditResult {
        case saved, duplicate, stale, failed
    }

    func saveEdit(_ edit: Credential.ManualEdit) -> EditResult {
        let entry = edit.replacement
        if edit.original?.user.utf8.elementsEqual(entry.user.utf8) != true {
            do {
                let peers = try readCredentials(scope: entry.site.scope, site: entry.site, secrets: false)
                if peers.contains(where: edit.conflicts) { return .duplicate }
            } catch {
                return .failed
            }
        }
        let status: OSStatus
        if let original = edit.original {
            let query = match(original)
            let matches: [Credential]
            do {
                matches = try readCredentials(scope: original.site.scope, matching: query, secrets: true)
            } catch {
                return .failed
            }
            guard matches.count == 1, let current = matches.first, edit.matchesOriginal(current) else { return .stale }
            var changes: [String: Any] = [:]
            if !original.user.utf8.elementsEqual(entry.user.utf8) { changes[kSecAttrAccount as String] = entry.user }
            if !original.password.utf8.elementsEqual(entry.password.utf8) { changes[kSecValueData as String] = Data(entry.password.utf8) }
            if changes.isEmpty { return .saved }
            status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        } else {
            status = add(entry)
        }
        switch status {
        case errSecSuccess:
            if entry.site.scope == .origin { origins.insert(entry.site.address) }
            changed(entry.site.scope)
            return .saved
        case errSecDuplicateItem: return .duplicate
        case errSecItemNotFound: return .stale
        default: return .failed
        }
    }

    struct ImportReport {
        var added = 0
        var existing = 0
        var unsaved = 0
    }

    func importNew(_ entries: [Credential], whileCurrent: () -> Bool) async -> ImportReport {
        var report = ImportReport()
        var changedBatch = false
        for (index, credential) in entries.enumerated() {
            if index > 0 && index.isMultiple(of: 16) {
                if changedBatch { changed(.origin); changedBatch = false }
                await Task.yield()
            }
            guard !Task.isCancelled, whileCurrent(), credential.site.scope == .origin else { break }
            let status = add(credential)
            if status == errSecSuccess {
                origins.insert(credential.site.address)
                report.added += 1
                changedBatch = true
            } else if status == errSecDuplicateItem {
                report.existing += 1
            } else {
                break
            }
        }
        if changedBatch { changed(.origin) }
        report.unsaved = entries.count - report.added - report.existing
        return report
    }

    func delete(_ credential: Credential) -> Bool {
        let result = SecItemDelete(match(credential) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { return false }
        if credential.site.scope == .origin { refreshOrigins() }
        changed(credential.site.scope)
        return true
    }

    func syncCredentials(for scope: Credential.Scope) throws -> [Credential] {
        try readCredentials(scope: scope, secrets: true).sorted { ($0.site.address, $0.user) < ($1.site.address, $1.user) }
    }

    /// Saves the incoming items before removing the obsolete ones.
    func replaceAll(with credentials: [Credential], for scope: Credential.Scope) -> Bool {
        guard credentials.allSatisfy({ $0.site.scope == scope }),
              let existing = try? readCredentials(scope: scope, secrets: false) else { return false }
        for credential in credentials {
            guard save(credential, notify: false) == errSecSuccess else { return false }
        }
        let received = Set(credentials.map(\.id))
        var complete = true
        for credential in existing where !received.contains(credential.id) {
            let result = SecItemDelete(match(credential) as CFDictionary)
            if result != errSecSuccess && result != errSecItemNotFound { complete = false }
        }
        if scope == .origin { refreshOrigins() }
        return complete
    }

    private var profileLabel: String { profileID.map { "PouBrowser " + $0.uuidString } ?? "PouBrowser" }
    private var originLabel: String { profileLabel + " Origin Credentials" }
    private var originServicePrefix: String { originLabel + " " }

    private func refreshOrigins() {
        if let current = try? readCredentials(scope: .origin, secrets: false) {
            origins = Set(current.map(\.site.address))
        }
    }

    private func match(_ credential: Credential) -> [String: Any] {
        base(credential.site.scope, site: credential.site).merging([kSecAttrAccount as String: credential.user]) { $1 }
    }

    private func add(_ credential: Credential) -> OSStatus {
        let item = match(credential).merging([
            kSecValueData as String: Data(credential.password.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any
        ]) { $1 }
        return SecItemAdd(item as CFDictionary, nil)
    }

    private func base(_ scope: Credential.Scope, site: Credential.Site?) -> [String: Any] {
        var query: [String: Any]
        switch scope {
        case .legacy:
            query = [kSecClass as String: kSecClassInternetPassword, kSecAttrLabel as String: profileLabel]
            if let profileID { query[kSecAttrSecurityDomain as String] = profileID.uuidString }
            if let site { query[kSecAttrServer as String] = site.address }
        case .origin:
            query = [kSecClass as String: kSecClassGenericPassword, kSecAttrLabel as String: originLabel]
            if let site { query[kSecAttrService as String] = originServicePrefix + site.address }
        }
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        return query
    }

    private func readCredentials(scope: Credential.Scope, site: Credential.Site? = nil, secrets: Bool) throws -> [Credential] {
        try readCredentials(scope: scope, matching: base(scope, site: site), secrets: secrets)
    }

    private func readCredentials(scope: Credential.Scope, matching attributes: [String: Any], secrets: Bool) throws -> [Credential] {
        var query = attributes
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        if secrets { query[kSecReturnData as String] = true }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        guard let items = result as? [[String: Any]] else { throw CocoaError(.fileReadCorruptFile) }
        return try items.map { item in
            let location: String
            switch scope {
            case .legacy:
                guard let host = item[kSecAttrServer as String] as? String else { throw CocoaError(.fileReadCorruptFile) }
                location = host
            case .origin:
                guard let service = item[kSecAttrService as String] as? String, service.hasPrefix(originServicePrefix) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                location = String(service.dropFirst(originServicePrefix.count))
            }
            guard let site = Credential.Site(address: location, scope: scope) else { throw CocoaError(.fileReadCorruptFile) }
            let secret = (item[kSecValueData as String] as? Data).flatMap { String(data: $0, encoding: .utf8) }
            if secrets && secret == nil { throw CocoaError(.fileReadCorruptFile) }
            return Credential(site: site, user: item[kSecAttrAccount as String] as? String ?? "", password: secret ?? "")
        }
    }
}

extension Browser {
    /// Watches sign-in forms: on submit (or the button / Enter that sends them) it reports user name and password
    /// to the app, and `pouFill` fills a saved sign-in. App script world only, so the page sees neither.
    static let passwordScript = WKUserScript(source: """
        (() => {
            if (window.pouFill) return;
            const visible = input => {
                if (input.offsetParent === null && input.getClientRects().length === 0) return false;
                const style = getComputedStyle(input);
                if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') <= 0) return false;
                const rect = input.getBoundingClientRect();
                return rect.width > 0 && rect.height > 0;
            };
            const safeForm = password => {
                const form = password.form;
                if (!form) return true;
                if ((form.getAttribute('method') || '').trim().toUpperCase() === 'GET') return false;
                const action = (form.getAttribute('action') || '').trim();
                if (!action) return true;
                try {
                    const target = new URL(action, document.baseURI);
                    if (location.protocol === 'https:' && target.protocol !== 'https:') return false;
                    return target.origin === location.origin;
                } catch (error) {
                    return false;
                }
            };
            const fields = root => {
                const scope = root && root.querySelectorAll ? root : document;
                const password = [...scope.querySelectorAll('input[type=password]')].find(input => visible(input));
                if (!password) return null;
                const named = [...(password.form || document).querySelectorAll('input')].filter(input =>
                    ['text', 'email', 'tel', ''].includes(input.type) && visible(input)
                    && (input.compareDocumentPosition(password) & Node.DOCUMENT_POSITION_FOLLOWING));
                return { password, user: named.pop() || null };
            };
            let last = '';
            const report = root => {
                const found = fields(root);
                if (!found || !found.password.value || !safeForm(found.password)) return;
                const user = found.user ? found.user.value.trim() : '';
                if (user + '\\n' + found.password.value === last) return;
                last = user + '\\n' + found.password.value;
                try { webkit.messageHandlers.password.postMessage(JSON.stringify({ user, password: found.password.value })); } catch (error) {}
            };
            if (window.webkit?.messageHandlers?.password) {
                addEventListener('submit', event => { if (event.isTrusted) report(event.target); }, true);
                addEventListener('click', event => {
                    if (!event.isTrusted) return;
                    const button = event.target.closest && event.target.closest('button, input[type=submit], [role=button]');
                    if (button) setTimeout(() => report(button.form || document), 0);
                }, true);
                addEventListener('keydown', event => {
                    if (event.isTrusted && event.key === 'Enter' && event.target.type === 'password') report(event.target.form || document);
                }, true);
            }
            const set = (input, value) => {
                Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(input, value);
                input.dispatchEvent(new Event('input', { bubbles: true }));
                input.dispatchEvent(new Event('change', { bubbles: true }));
            };
            window.pouFill = (user, password) => {
                const found = fields(document);
                if (!found || !safeForm(found.password)) return false;
                if (found.user && user) set(found.user, user);
                set(found.password, password);
                return true;
            };
        })();
        """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)

    /// WebKit supplies the main frame's origin and the web view that sent the message.
    func passwordSubmitted(_ body: String, frame: WKFrameInfo) {
        let frameOrigin = frame.securityOrigin
        let protocolName = frameOrigin.protocol.lowercased()
        let framePort = frameOrigin.port == 0 ? (protocolName == "https" ? 443 : 80) : frameOrigin.port
        let brackets = CharacterSet(charactersIn: "[]")
        guard !isPrivate, frame.isMainFrame, let webView, frame.webView === webView,
              let origin = committedPasswordOrigin, origin == Credential.allowedOrigin(frame.request.url),
              protocolName == (origin.usesHTTPS ? "https" : "http"), framePort == origin.port,
              frameOrigin.host.lowercased().trimmingCharacters(in: brackets) == origin.host.trimmingCharacters(in: brackets),
              body.utf8.count <= 16_384,
              let data = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: String],
              let password = data["password"], !password.isEmpty, password.count < 500 else { return }
        guard Keychain.usable else { return }
        let credential = Credential(site: .origin(origin), user: String((data["user"] ?? "").prefix(200)), password: password)
        guard !session.passwords.isSaved(credential) else { return }
        session.passwordOffer = credential
    }

    /// Fills a saved sign-in into the page in front, after Face ID, Touch ID or the passcode.
    func fill(_ account: Credential) async {
        guard let webView, let page = webView.url, let origin = committedPasswordOrigin, account.canFill(page) else { return }
        let revision = navigationRevision
        let interaction = session.passwordInteractionRevision
        let reason = L("Passwort für \(origin.address) einsetzen", "Fill the password for \(origin.address)")
        guard await session.passwords.unlock(reason, allowReuse: false) else {
            log("PASSWORT nicht entsperrt: \(session.passwords.lastError ?? "abgebrochen")")
            show(L("Nicht entsperrt", "Not unlocked") + (session.passwords.lastError.map { ": " + $0 } ?? ""), symbol: "lock")
            return
        }
        guard navigationRevision == revision, self.webView === webView, webView.url == page,
              session.passwordInteractionRevision == interaction,
              committedPasswordOrigin == origin,
              let password = session.passwords.password(for: account) else { return }
        let filled = try? await webView.callAsyncJavaScript(
            "return location.origin === origin && window.pouFill ? pouFill(user, password) : false",
            arguments: ["origin": origin.address, "user": account.user, "password": password], contentWorld: .defaultClient) as? Bool
        log("PASSWORT eingesetzt auf \(origin.address): \(filled == true)")
        if filled != true { show(L("Kein Anmeldefeld auf dieser Seite gefunden", "No sign-in field found on this page"), symbol: "key") }
    }
}

/// The key in the address field: pick a saved account of this site to fill it in.
struct PasswordButton: View {
    let browser: Browser
    let passwords: Passwords

    var body: some View {
        Menu {
            ForEach(passwords.accounts(for: browser.address)) { account in
                Button(account.user.isEmpty ? L("(ohne Namen)", "(no name)") : account.user, systemImage: "person") {
                    Task { await browser.fill(account) }
                }
            }
        } label: {
            Label(L("Gespeichertes Passwort einsetzen", "Fill saved password"), systemImage: "key.fill")
                .labelStyle(.iconOnly)
                .frame(width: 30, height: 34)
                .contentShape(.rect)
        }
        .tint(.secondary)
        .help(L("Gespeichertes Passwort einsetzen", "Fill saved password"))
    }
}

/// All saved sign-ins, opened after Face ID, Touch ID or the passcode. Swipe or right-click deletes.
struct PasswordsView: View {
    let session: Session
    private var passwords: Passwords { session.passwords }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var items = [Credential]()
    @State private var unlocked = false
    @State private var filter = ""
    @State private var shown: Set<String> = []
    @State private var report: String?
    @State private var importSummary: String?
    @State private var isVisible = false
    @State private var pickingFile = false
    @State private var source = ImportSource.csv
    @State private var pickupRevision: UUID?
    @State private var pendingImport: PendingImport?
    @State private var importTask: Task<Void, Never>?
    @State private var lockedTransfer: LockedTransfer?
    @State private var transferUnlock: (request: LockedTransfer, password: String)?
    @State private var exportPrompt: ExportPrompt?
    @State private var pendingExport: (revision: UUID, password: String)?
    @State private var exportTask: Task<Void, Never>?
    @State private var exportDocument: EncryptedPasswordDocument?
    @State private var exportingFile = false
    @State private var editPrompt: EditPrompt?
    @State private var pendingEdit: (revision: UUID, edit: Credential.ManualEdit)?
    @State private var editTask: Task<Void, Never>?

    private enum ImportSource {
        case csv, transfer

        var type: UTType { self == .csv ? .commaSeparatedText : .json }
    }

    private struct LockedTransfer: Identifiable {
        let id = UUID()
        let transfer: PasswordTransfer
        let revision: UUID
    }

    private struct PendingImport {
        let preview: PasswordCSV.Preview
        let revision: UUID
        let source: ImportSource
    }

    private struct ExportPrompt: Identifiable {
        let id = UUID()
        let revision: UUID
    }

    private struct EditPrompt: Identifiable {
        let id = UUID()
        let original: Credential?
        let revision: UUID
    }

    private var canManagePasswords: Bool {
        isVisible && unlocked && !session.isProfileHidden && session.current?.isPrivate == false &&
            session.current?.isTemporaryPopup == false
    }

    private func canManagePasswords(at revision: UUID) -> Bool {
        canManagePasswords && session.passwordInteractionRevision == revision
    }

    private func canManageActivePasswords(at revision: UUID) -> Bool {
        canManagePasswords(at: revision) && session.acceptsPasswordInteraction
    }

    private var isWorking: Bool { importTask != nil || exportTask != nil || editTask != nil }

    private var canStartEdit: Bool { canManagePasswords && !isWorking && scenePhase != .background }

    var body: some View {
        NavigationStack {
            List {
                if let importSummary { Text(importSummary).foregroundStyle(.secondary) }
                ForEach(items.filter { filter.isEmpty || $0.site.address.localizedCaseInsensitiveContains(filter) || $0.user.localizedCaseInsensitiveContains(filter) }) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.site.address).font(.headline)
                        Text(item.user.isEmpty ? L("(ohne Namen)", "(no name)") : item.user).foregroundStyle(.secondary)
                        if item.site.scope == .legacy {
                            Text(L("Älterer Eintrag · manuell verwenden", "Older entry · use manually"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        HStack {
                            Text(shown.contains(item.id) ? item.password : String(repeating: "•", count: 10))
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                            Spacer()
                            Button(shown.contains(item.id) ? L("Verbergen", "Hide") : L("Zeigen", "Show"),
                                   systemImage: shown.contains(item.id) ? "eye.slash" : "eye") {
                                if shown.contains(item.id) { shown.remove(item.id) } else { shown.insert(item.id) }
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            Button(L("Kopieren", "Copy"), systemImage: "doc.on.doc") { copyToClipboard(item.password) }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                            if canStartEdit {
                                Button(L("Bearbeiten", "Edit"), systemImage: "pencil") { startEdit(item) }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                    .swipeActions { Button(L("Löschen", "Delete"), systemImage: "trash", role: .destructive) { delete(item) } }
                    .contextMenu {
                        if canStartEdit { Button(L("Bearbeiten", "Edit"), systemImage: "pencil") { startEdit(item) } }
                        Button(L("Löschen", "Delete"), systemImage: "trash", role: .destructive) { delete(item) }
                    }
                }
            }
            .overlay {
                if !Keychain.usable {
                    ContentUnavailableView(L("Auf diesem Gerät nicht verfügbar", "Not available on this device"), systemImage: "key.slash",
                                           description: Text(L("Diese Mac-Version ist ohne Apple-Konto signiert und darf den Schlüsselbund nicht nutzen. In Xcode unter Einstellungen › Accounts ein Apple-Konto anmelden und neu bauen, dann geht es.",
                                                               "This Mac build is signed without an Apple account and may not use the keychain. Sign in to an Apple account in Xcode › Settings › Accounts and build again.")))
                } else if !unlocked {
                    ContentUnavailableView(L("Gesperrt", "Locked"), systemImage: "lock")
                } else if items.isEmpty && importSummary == nil {
                    ContentUnavailableView(L("Keine Passwörter", "No passwords"), systemImage: "key",
                                           description: Text(L("Beim Anmelden auf einer Seite fragt PouBrowser, ob es das Passwort speichern soll.",
                                                               "When you sign in on a site, PouBrowser offers to save the password.")))
                }
            }
            .searchable(text: $filter, prompt: L("Suchen", "Search"))
            .navigationTitle(L("Passwörter", "Passwords"))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L("Fertig", "Done")) { dismiss() } }
                if canManagePasswords {
                    ToolbarItemGroup(placement: .browserLeading) {
                        if isWorking {
                            ProgressView().accessibilityLabel(L("Passwortverwaltung arbeitet", "Processing passwords"))
                        } else {
                            Button(L("Passwort hinzufügen", "Add password"), systemImage: "plus") { startEdit(nil) }
                            Menu(L("Passwörter importieren", "Import passwords"), systemImage: "square.and.arrow.down") {
                                Button(L("Aus CSV …", "From CSV …")) { pick(.csv) }
                                Button(L("Aus verschlüsselter PouBrowser-Datei …", "From encrypted PouBrowser file …")) { pick(.transfer) }
                            }
                            Button(L("Passwörter verschlüsselt exportieren", "Export encrypted passwords"),
                                   systemImage: "square.and.arrow.up") {
                                exportPrompt = ExportPrompt(revision: session.passwordInteractionRevision)
                            }
                        }
                    }
                }
            }
            .fileImporter(isPresented: $pickingFile, allowedContentTypes: [source.type]) { result in
                guard let revision = pickupRevision, canManagePasswords(at: revision) else { return }
                pickupRevision = nil
                switch result {
                case .success(let file):
                    if source == .csv { readImport(file, revision: revision) }
                    else { readTransfer(file, revision: revision) }
                case .failure:
                    report = L("Die Datei ließ sich nicht öffnen.", "Could not open the file.")
                }
            }
            .sheet(item: $lockedTransfer, onDismiss: finishTransferPrompt) { request in
                PasswordTransferPrompt { password in
                    transferUnlock = (request, password)
                    lockedTransfer = nil
                }
            }
            .sheet(item: $exportPrompt, onDismiss: finishExportPrompt) { request in
                PasswordTransferExportPrompt { password in
                    pendingExport = (request.revision, password)
                    exportPrompt = nil
                }
            }
            .sheet(item: $editPrompt, onDismiss: finishEditPrompt) { request in
                PasswordEditor(original: request.original) { edit in
                    pendingEdit = (request.revision, edit)
                    editPrompt = nil
                }
            }
            .fileExporter(isPresented: $exportingFile, item: exportDocument, contentTypes: [.json],
                          defaultFilename: "PouBrowser-Passworttransfer.json") { result in
                guard exportDocument != nil else { return }
                exportDocument = nil
                guard canManagePasswords else { return }
                switch result {
                case .success:
                    report = L("Verschlüsselte Transferdatei gespeichert.", "Encrypted transfer file saved.")
                case .failure:
                    report = L("Die Transferdatei konnte nicht gespeichert werden.", "Could not save the transfer file.")
                }
            } onCancellation: {
                exportDocument = nil
            }
            .confirmationDialog(L("Passwörter importieren?", "Import passwords?"),
                                isPresented: Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }),
                                titleVisibility: .visible, presenting: pendingImport) { request in
                Button(L("Neue Einträge importieren", "Import New Entries")) { saveImport(request) }
                Button(L("Abbrechen", "Cancel"), role: .cancel) {}
            } message: { request in
                let preview = request.preview
                if request.source == .csv {
                    Text(L("\(preview.entries.count) lesbare Einträge. \(preview.duplicates) Duplikate und \(preview.skipped) ungültige Zeilen werden übersprungen. Der Import legt nur neue Einträge an. Die CSV-Datei enthält Passwörter im Klartext.",
                           "\(preview.entries.count) readable entries. \(preview.duplicates) duplicates and \(preview.skipped) invalid rows will be skipped. The import adds new entries only. The CSV file contains passwords in plain text."))
                } else {
                    Text(L("\(preview.entries.count) lesbare Einträge. \(preview.duplicates) Duplikate werden übersprungen. Der Import fügt nur neue Konten hinzu.",
                           "\(preview.entries.count) readable entries. \(preview.duplicates) duplicates will be skipped. The import adds new accounts only."))
                }
            }
            .alert(report ?? "", isPresented: Binding(get: { report != nil }, set: { if !$0 { report = nil } })) {
                Button("OK") {}
            }
            .onAppear { isVisible = true }
            .onChange(of: session.passwordInteractionRevision) { cancelPasswordOperations() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    cancelEdit()
                    cancelExport()
                }
            }
            .onDisappear { isVisible = false; cancelPasswordOperations() }
            .task {
                guard Keychain.usable else { return }
                let approved = await passwords.unlock(L("Gespeicherte Passwörter anzeigen", "Show saved passwords"))
                guard !Task.isCancelled else { return }
                unlocked = approved
                if unlocked { items = passwords.all() }
            }
        }
    }

    private func pick(_ file: ImportSource) {
        source = file
        pickupRevision = session.passwordInteractionRevision
        pickingFile = true
    }

    private func cancelPasswordOperations() {
        importTask?.cancel()
        importTask = nil
        pendingImport = nil
        pickupRevision = nil
        pickingFile = false
        lockedTransfer = nil
        transferUnlock = nil
        cancelEdit()
        cancelExport()
    }

    private func cancelExport() {
        exportTask?.cancel()
        exportTask = nil
        exportPrompt = nil
        pendingExport = nil
        exportingFile = false
        exportDocument = nil
    }

    private func startEdit(_ original: Credential?) {
        guard canStartEdit else { return }
        editPrompt = EditPrompt(original: original, revision: session.passwordInteractionRevision)
    }

    private func cancelEdit() {
        editTask?.cancel()
        editTask = nil
        pendingEdit = nil
        editPrompt = nil
    }

    private func finishEditPrompt() {
        guard let request = pendingEdit else { return }
        pendingEdit = nil
        guard canStartEdit, canManagePasswords(at: request.revision) else { return }
        editTask = Task {
            defer { if !Task.isCancelled { editTask = nil } }
            let approved = await passwords.unlock(L("Passwort in diesem Browserprofil speichern", "Save a password in this browser profile"),
                                                  allowReuse: false)
            guard !Task.isCancelled, scenePhase != .background, canManagePasswords(at: request.revision) else { return }
            guard approved else {
                report = L("Das Passwort wurde ohne Gerätebestätigung nicht gespeichert.", "The password was not saved without device authentication.")
                return
            }
            guard canManageActivePasswords(at: request.revision) else {
                report = L("Speichern wegen eines Fensterwechsels beendet.", "Saving stopped because the window changed.")
                return
            }
            switch passwords.saveEdit(request.edit) {
            case .saved:
                shown.removeAll()
                items = passwords.all()
            case .duplicate:
                report = L("Dieses Konto existiert bereits für diese Website.", "This account already exists for this website.")
            case .stale:
                shown.removeAll()
                items = passwords.all()
                report = L("Der Eintrag wurde inzwischen geändert. Öffne ihn erneut.", "The entry changed while you were editing. Open it again.")
            case .failed:
                report = L("Das Passwort konnte nicht im Schlüsselbund gespeichert werden.", "Could not save the password to the keychain.")
            }
        }
    }

    private func finishTransferPrompt() {
        guard let unlock = transferUnlock else { return }
        transferUnlock = nil
        unlockTransfer(unlock.request, password: unlock.password)
    }

    private func finishExportPrompt() {
        guard let request = pendingExport else { return }
        pendingExport = nil
        guard importTask == nil, exportTask == nil, scenePhase != .background,
              canManagePasswords(at: request.revision) else { return }
        exportTask = Task {
            defer { if !Task.isCancelled { exportTask = nil } }
            let approved = await passwords.unlock(L("Passwörter aus diesem Browserprofil exportieren",
                                                    "Export passwords from this browser profile"), allowReuse: false)
            guard !Task.isCancelled, canManagePasswords(at: request.revision) else { return }
            guard approved else {
                report = L("Der Passwortexport endete ohne Gerätebestätigung.", "The password export ended without device authentication.")
                return
            }
            guard canManageActivePasswords(at: request.revision) else {
                report = L("Der Passwortexport wurde wegen eines Fensterwechsels beendet.",
                           "The password export stopped because the window changed.")
                return
            }
            do {
                let entries = try passwords.syncCredentials(for: .origin)
                guard !entries.isEmpty else {
                    report = L("Dieses Profil enthält keine Passwörter mit genauer Website-Adresse.",
                               "This profile has no passwords with an exact website address.")
                    return
                }
                let writer = Task.detached {
                    try Task.checkCancellation()
                    return try PasswordTransfer.export(entries, password: request.password)
                }
                let data = try await withTaskCancellationHandler { try await writer.value } onCancel: { writer.cancel() }
                guard !Task.isCancelled, scenePhase != .background, canManageActivePasswords(at: request.revision) else { return }
                exportDocument = EncryptedPasswordDocument(data: data)
                exportingFile = true
            } catch PasswordTransfer.ExportError.unsupportedEntry {
                guard !Task.isCancelled, canManagePasswords(at: request.revision) else { return }
                report = L("Ein gespeichertes Konto enthält ein leeres Passwort, ein Nullzeichen oder ein zu langes Feld. Die Transferdatei erlaubt 4.096 UTF-8-Bytes pro Benutzername oder Passwort und 8.192 pro Website-Adresse.",
                           "A saved account has an empty password, a null character or a field that is too long. Transfer files allow 4,096 UTF-8 bytes per username or password and 8,192 per website address.")
            } catch {
                guard !Task.isCancelled, canManagePasswords(at: request.revision) else { return }
                report = L("Die Transferdatei konnte nicht erstellt werden. Unterstützt sind bis zu 3.000 Einträge und 8 MiB Passwortdaten.",
                           "Could not create the transfer file. It supports up to 3,000 entries and 8 MiB of password data.")
            }
        }
    }

    private func readTransfer(_ file: URL, revision: UUID) {
        guard importTask == nil, canManagePasswords(at: revision) else { return }
        let coordinator = NSFileCoordinator()
        let reader = Task.detached {
            try Task.checkCancellation()
            let access = file.startAccessingSecurityScopedResource()
            defer { if access { file.stopAccessingSecurityScopedResource() } }
            guard let data = try SyncFile.coordinatedRead(at: file, maximumBytes: PasswordTransfer.maximumFileBytes,
                                                         coordinator: coordinator) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            return try PasswordTransfer(data)
        }
        importTask = Task {
            defer { if !Task.isCancelled { importTask = nil } }
            do {
                let transfer = try await withTaskCancellationHandler { try await reader.value } onCancel: {
                    reader.cancel()
                    coordinator.cancel()
                }
                guard !Task.isCancelled, canManagePasswords(at: revision) else { return }
                lockedTransfer = LockedTransfer(transfer: transfer, revision: revision)
            } catch {
                guard !Task.isCancelled, canManagePasswords(at: revision) else { return }
                report = L("Die verschlüsselte PouBrowser-Transferdatei konnte nicht gelesen werden.",
                           "Could not read the encrypted PouBrowser transfer file.")
            }
        }
    }

    private func unlockTransfer(_ request: LockedTransfer, password: String) {
        guard importTask == nil, canManagePasswords(at: request.revision) else { return }
        let reader = Task.detached {
            try Task.checkCancellation()
            return try request.transfer.unlock(password)
        }
        importTask = Task {
            defer { if !Task.isCancelled { importTask = nil } }
            do {
                let result = try await withTaskCancellationHandler { try await reader.value } onCancel: { reader.cancel() }
                guard !Task.isCancelled, canManagePasswords(at: request.revision) else { return }
                pendingImport = PendingImport(preview: PasswordCSV.Preview(entries: result.entries, duplicates: result.duplicates),
                                              revision: request.revision, source: .transfer)
            } catch {
                guard !Task.isCancelled, canManagePasswords(at: request.revision) else { return }
                report = L("Die Entschlüsselung ist fehlgeschlagen. Prüfe Dateipasswort und Datei.",
                           "Could not decrypt the file. Check the file password and the file.")
            }
        }
    }

    private func readImport(_ file: URL, revision: UUID) {
        guard importTask == nil, canManagePasswords(at: revision) else { return }
        let reader = Task.detached {
            let access = file.startAccessingSecurityScopedResource()
            defer { if access { file.stopAccessingSecurityScopedResource() } }
            guard let data = try SyncFile.coordinatedRead(at: file, maximumBytes: PasswordCSV.maximumBytes) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            return try PasswordCSV.decode(data)
        }
        importTask = Task {
            defer { if !Task.isCancelled { importTask = nil } }
            do {
                let preview = try await withTaskCancellationHandler { try await reader.value } onCancel: { reader.cancel() }
                guard !Task.isCancelled, canManagePasswords(at: revision) else { return }
                if preview.entries.isEmpty {
                    report = L("Die CSV-Datei enthält keine unterstützten Passwörter.", "The CSV file contains no supported passwords.")
                } else {
                    pendingImport = PendingImport(preview: preview, revision: revision, source: .csv)
                }
            } catch {
                guard !Task.isCancelled, canManagePasswords(at: revision) else { return }
                report = L("CSV konnte nicht gelesen werden. Wähle eine UTF-8-Datei mit url, username und password, bis 4 MiB und 3.000 Zeilen.",
                           "Could not read the CSV. Choose a UTF-8 file with url, username and password, up to 4 MiB and 3,000 rows.")
            }
        }
    }

    private func saveImport(_ request: PendingImport) {
        guard importTask == nil, canManagePasswords(at: request.revision) else { return }
        pendingImport = nil
        importSummary = nil
        importTask = Task {
            defer { if !Task.isCancelled { importTask = nil } }
            let approved = await passwords.unlock(L("Passwörter in dieses Browserprofil importieren", "Import passwords into this browser profile"),
                                                  allowReuse: false)
            guard !Task.isCancelled, canManagePasswords(at: request.revision) else { return }
            guard approved else {
                importSummary = L("Der Passwortimport endete ohne Gerätebestätigung.", "The password import ended without device authentication.")
                return
            }
            guard canManageActivePasswords(at: request.revision) else {
                importSummary = L("Der Passwortimport wurde wegen eines Fensterwechsels beendet.",
                                  "The password import stopped because the window changed.")
                return
            }
            let result = await passwords.importNew(request.preview.entries) { canManageActivePasswords(at: request.revision) }
            guard !Task.isCancelled, canManagePasswords(at: request.revision) else { return }
            items = passwords.all()
            importSummary = L("\(result.added) importiert · \(result.existing) bereits vorhanden · \(result.unsaved) nicht gespeichert",
                              "\(result.added) imported · \(result.existing) already saved · \(result.unsaved) not saved")
        }
    }

    private func delete(_ item: Credential) {
        guard passwords.delete(item) else { report = L("Passwort konnte nicht gelöscht werden.", "Could not delete the password."); return }
        items.removeAll { $0 == item }
    }
}

private struct PasswordEditor: View {
    let original: Credential?
    let confirm: (Credential.ManualEdit) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var user: String
    @State private var password = ""
    @State private var validationMessage: String?

    init(original: Credential?, confirm: @escaping (Credential.ManualEdit) -> Void) {
        self.original = original
        self.confirm = confirm
        _user = State(initialValue: original?.user ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                if let original {
                    LabeledContent(L("Website", "Website"), value: original.site.address)
                } else {
                    TextField(L("Website", "Website"), text: $address)
                        .autocorrectionDisabled()
                        .browserInputWithoutCapitalization()
                        #if os(iOS)
                        .keyboardType(.URL)
                        #endif
                }
                TextField(L("Benutzername (optional)", "Username (optional)"), text: $user)
                    .autocorrectionDisabled()
                    .browserInputWithoutCapitalization()
                if original == nil {
                    SecureField(L("Passwort", "Password"), text: $password).autocorrectionDisabled()
                } else {
                    SecureField(L("Neues Passwort", "New password"), text: $password).autocorrectionDisabled()
                    Text(L("Leer lassen, um das gespeicherte Passwort zu behalten.", "Leave blank to keep the saved password."))
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(original == nil ? L("Passwort hinzufügen", "Add password") : L("Passwort bearbeiten", "Edit password"))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Abbrechen", "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Speichern", "Save"), action: submit)
                }
            }
            .alert(validationMessage ?? "", isPresented: Binding(get: { validationMessage != nil },
                                                                   set: { if !$0 { validationMessage = nil } })) {
                Button("OK") {}
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 200)
        #endif
        .onDisappear { password = "" }
    }

    private func submit() {
        do {
            let edit = try Credential.ManualEdit(address: address, user: user, password: password, original: original)
            password = ""
            confirm(edit)
        } catch Credential.ManualEdit.ValidationError.address {
            validationMessage = L("Gib eine gültige HTTPS-Adresse ein. Lokale Adressen wie http://localhost sind ebenfalls möglich.",
                                  "Enter a valid HTTPS address. Local addresses such as http://localhost are also allowed.")
        } catch Credential.ManualEdit.ValidationError.user {
            validationMessage = L("Der Benutzername darf höchstens 4.096 UTF-8-Bytes und keine Nullzeichen enthalten.",
                                  "The username must fit in 4,096 UTF-8 bytes and contain no null characters.")
        } catch {
            validationMessage = L("Gib ein Passwort mit höchstens 4.096 UTF-8-Bytes und ohne Nullzeichen ein.",
                                  "Enter a password that fits in 4,096 UTF-8 bytes and contains no null characters.")
        }
    }
}

private struct EncryptedPasswordDocument: Transferable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { $0.data }
    }
}

private struct PasswordTransferExportPrompt: View {
    let confirm: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var repeated = ""

    private var canContinue: Bool {
        password.unicodeScalars.count >= PasswordTransfer.minimumPasswordLength && password.utf8.elementsEqual(repeated.utf8)
    }

    var body: some View {
        NavigationStack {
            Form {
                SecureField(L("Dateipasswort", "File password"), text: $password).autocorrectionDisabled()
                SecureField(L("Dateipasswort wiederholen", "Confirm file password"), text: $repeated).autocorrectionDisabled()
                Text(L("Wähle ein separates Dateipasswort mit mindestens \(PasswordTransfer.minimumPasswordLength) Zeichen. Die Datei enthält Konten mit genauer Website-Adresse aus diesem Profil.",
                       "Choose a separate file password with at least \(PasswordTransfer.minimumPasswordLength) characters. The file includes accounts with an exact website address from this profile."))
                    .foregroundStyle(.secondary)
            }
            .navigationTitle(L("Verschlüsselter Passwortexport", "Encrypted password export"))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Abbrechen", "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Weiter", "Continue")) {
                        guard canContinue else { return }
                        let entered = password
                        password = ""
                        repeated = ""
                        confirm(entered)
                    }.disabled(!canContinue)
                }
            }
        }
        .onDisappear { password = ""; repeated = "" }
    }
}

private struct PasswordTransferPrompt: View {
    let unlock: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                SecureField(L("Dateipasswort", "File password"), text: $password)
                    .autocorrectionDisabled()
            }
            .navigationTitle(L("Transferdatei entsperren", "Unlock transfer file"))
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Abbrechen", "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Entsperren", "Unlock")) {
                        let entered = password
                        password = ""
                        unlock(entered)
                    }.disabled(password.isEmpty)
                }
            }
        }
        .onDisappear { password = "" }
    }
}
