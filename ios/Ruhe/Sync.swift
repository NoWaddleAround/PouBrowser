import CommonCrypto
import CryptoKit
import Foundation
import Observation
import os
import SwiftUI

/// Sync between iPhone, Mac and Android without an account: every device keeps `PouBrowser-Sync.json` in a
/// folder the user picks once (iCloud Drive, Google Drive, Dropbox …). Each part of the file carries the time it
/// last changed; the newer side wins, part by part. Passwords are in it only encrypted with the sync password
/// (PBKDF2-SHA256, 200,000 rounds, AES-256-GCM; nonce + ciphertext + tag). Android preserves this encrypted part.
@MainActor @Observable
final class Sync {
    static let fileName = "PouBrowser-Sync.json"
    private static let bookmarkJoinKey = "sync.joinBookmarks"
    enum Part: String, CaseIterable {
        case bookmarks, blockedSites, unfilteredSites, scriptlessSites, passwords, originPasswords

        var credentialScope: Credential.Scope? {
            switch self {
            case .passwords: .legacy
            case .originPasswords: .origin
            default: nil
            }
        }

        init(credentialScope: Credential.Scope) {
            self = credentialScope == .legacy ? .passwords : .originPasswords
        }

        var stampKey: String { "sync.stamp." + rawValue }
        var credentialJoinKey: String { "sync.joined." + rawValue }
        var credentialJoinSourceKey: String { "sync.joinSource." + rawValue }
    }

    private(set) var folder: URL?
    private(set) var status = ""
    private(set) var hasPassword: Bool

    @ObservationIgnored weak var session: Session?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private let generation = OSAllocatedUnfairLock(initialState: 0)
    @ObservationIgnored private var joinedBookmarkSource: SHA256.Digest?
    private let passwordKey: String
    private let defaults: UserDefaults
    private(set) var writingSharedTabs = false

    init(defaults: UserDefaults, profileID: UUID?) {
        self.defaults = defaults
        passwordKey = profileID.map { "PouBrowser Sync " + $0.uuidString } ?? "PouBrowser Sync"
        hasPassword = Keychain.read(passwordKey) != nil
        if let data = defaults.data(forKey: "sync.folder") {
            var stale = false
            #if os(macOS)
            folder = (try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], bookmarkDataIsStale: &stale))
                ?? (try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale))
            #else
            folder = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale)
            #endif
        }
        #if DEBUG
        // Tests: `-syncFolder <path> -syncPassword <text>` stand in for the folder picker and the password field.
        if let path = defaults.string(forKey: "syncFolder") { folder = URL(fileURLWithPath: path) }
        if let password = defaults.string(forKey: "syncPassword") { hasPassword = Keychain.save(passwordKey, password) == errSecSuccess }
        #endif
    }

    func choose(_ picked: URL) {
        let access = picked.startAccessingSecurityScopedResource()
        defer { if access { picked.stopAccessingSecurityScopedResource() } }
        #if os(macOS)
        let bookmark = try? picked.bookmarkData(options: [.withSecurityScope])
        #else
        let bookmark = try? picked.bookmarkData()
        #endif
        guard let data = bookmark else { status = L("Ordner ließ sich nicht merken", "Could not keep the folder"); return }
        generation.withLock { $0 += 1 }
        pending?.cancel()
        if folder?.standardizedFileURL != picked.standardizedFileURL {
            joinedBookmarkSource = nil
            defaults.set(true, forKey: Self.bookmarkJoinKey)
            for scope in [Credential.Scope.legacy, .origin] {
                let part = Part(credentialScope: scope)
                defaults.set(false, forKey: part.credentialJoinKey)
                defaults.removeObject(forKey: part.credentialJoinSourceKey)
            }
        }
        defaults.set(data, forKey: "sync.folder")
        folder = picked
        Task { await run() }
    }

    func stop() {
        generation.withLock { $0 += 1 }
        pending?.cancel()
        joinedBookmarkSource = nil
        defaults.removeObject(forKey: "sync.folder")
        folder = nil
        status = ""
    }

    func setPassword(_ password: String) {
        let result = password.isEmpty ? Keychain.delete(passwordKey) : Keychain.save(passwordKey, password)
        guard result == errSecSuccess || (password.isEmpty && result == errSecItemNotFound) else {
            status = L("Sync-Passwort konnte im Schlüsselbund nicht geändert werden.", "Could not change the sync password in Keychain.")
            return
        }
        generation.withLock { $0 += 1 }
        hasPassword = !password.isEmpty
        Task { await run() }
    }

    /// A part changed on this device: stamp it and write soon.
    func changed(_ part: Part) {
        let key = part.stampKey
        defaults.set(max(Date.now.timeIntervalSince1970 * 1000, Self.after(defaults.double(forKey: key))), forKey: key)
        guard folder != nil else { return }
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { await run() }
        }
    }

    /// Reads the file, takes every newer part, writes back what is newer here.
    /// The file is read and written off the main thread, so two runs could overlap: a second one waits its turn.
    @ObservationIgnored private var running = false
    @ObservationIgnored private var runAgain = false

    func run() async {
        guard !running else { runAgain = true; return }
        running = true
        await runOnce()
        running = false
        if runAgain { runAgain = false; await run() }
    }

    struct TabShare: Identifiable {
        let id: UUID
        let urls: [URL]
    }

    private var tabDeviceID: UUID {
        let key = "sync.tabDeviceID"
        if let stored = defaults.string(forKey: key), let id = UUID(uuidString: stored) { return id }
        let id = UUID()
        defaults.set(id.uuidString, forKey: key)
        return id
    }

    func readSharedTabs() async throws -> [TabShare] {
        guard let folder else { throw CancellationError() }
        let revision = generation.withLock { $0 }
        let ownID = tabDeviceID
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        let shares: [TabShare] = try await Task.detached { [generation] in
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            let devices = names.sorted().compactMap { name -> (String, UUID)? in
                guard let id = SharedTabFile.deviceID(in: name), id != ownID else { return nil }
                return (name, id)
            }
            var shares: [TabShare] = []
            for (name, id) in devices.prefix(SharedTabFile.maximumDeviceFiles) {
                guard generation.withLock({ $0 }) == revision else { break }
                let file = folder.appending(path: name)
                guard let bytes = try? SyncFile.coordinatedRead(at: file, maximumBytes: SharedTabFile.maximumBytes),
                      let urls = try? SharedTabFile.decode(bytes), !urls.isEmpty else { continue }
                shares.append(TabShare(id: id, urls: urls))
                if shares.count == SharedTabFile.maximumDevices { break }
            }
            return shares
        }.value
        guard generation.withLock({ $0 }) == revision else { throw CancellationError() }
        return shares
    }

    func writeSharedTabs(from owner: Session, remove: Bool) async throws {
        guard let folder, owner.sync === self, owner.canShareTabs, !writingSharedTabs else {
            throw CancellationError()
        }
        let revision = generation.withLock { $0 }
        let data = try SharedTabFile.encode(remove ? [] : owner.tabsForSharing)
        let file = folder.appending(path: SharedTabFile.name(for: tabDeviceID))
        let access = folder.startAccessingSecurityScopedResource()
        writingSharedTabs = true
        defer {
            writingSharedTabs = false
            if access { folder.stopAccessingSecurityScopedResource() }
        }
        let written = try await Task.detached { [generation] in
            guard generation.withLock({ $0 }) == revision else { return false }
            let original = try SyncFile.coordinatedRead(at: file, maximumBytes: SharedTabFile.maximumBytes)
            if remove, original == nil { return true }
            return try SyncFile.coordinatedReplace(at: file, matching: original, with: data) {
                generation.withLock { $0 == revision }
            }
        }.value
        guard generation.withLock({ $0 }) == revision else { throw CancellationError() }
        guard written else { throw CocoaError(.fileWriteUnknown) }
    }

    private func runOnce() async {
        guard let folder, let session else { return }
        let revision = generation.withLock { $0 }
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        let file = folder.appending(path: Self.fileName)
        do {
            let original = try await Task.detached { try SyncFile.coordinatedRead(at: file) }.value
            guard generation.withLock({ $0 }) == revision else { return }
            try await merge(original, at: file, revision: revision, session: session)
        } catch {
            guard generation.withLock({ $0 }) == revision else { return }
            status = L("Abgleich fehlgeschlagen. Prüfe den Ordner und die Sync-Datei.", "Sync failed. Check the folder and sync file.")
        }
    }

    private struct SyncChange {
        let previous: Double
        let next: Double
        let received: [String: Any]?
        let credentials: [Credential]?
    }

    private func merge(_ original: Data?, at file: URL, revision: Int, session: Session) async throws {
        var remote = try SyncFile(original)
        var changes: [Part: SyncChange] = [:]
        var needsWrite = false
        var passwordWarning = false
        var bookmarkWarning = false
        let joiningBookmarks = defaults.bool(forKey: Self.bookmarkJoinKey)
        var stagedBookmarkSource: SHA256.Digest?
        var joinedCredentials = Set<Part>()
        let now = Date.now.timeIntervalSince1970 * 1000
        for part in Part.allCases {
            let stampKey = part.stampKey
            let local = defaults.double(forKey: stampKey)
            let entry = remote[part.rawValue]
            let theirs = entry?["updated"] as? Double ?? 0
            if part == .bookmarks, joiningBookmarks, let entry {
                let source = SHA256.hash(data: try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]))
                if source != joinedBookmarkSource { stagedBookmarkSource = source }
            }
            let firstBookmarkSync = part == .bookmarks && stagedBookmarkSource != nil
            if let scope = part.credentialScope {
                guard let password = Keychain.read(passwordKey) else { continue }
                let join = (defaults.object(forKey: part.credentialJoinKey) as? Bool)
                    .map { !$0 } ?? (part == .originPasswords || local == 0)
                do {
                    var incoming: [Credential]?
                    var joinSource: Data?
                    if let entry, join || theirs != local {
                        guard let credentials = Self.decrypt(entry, with: password, scope: scope) else {
                            passwordWarning = true
                            continue
                        }
                        incoming = credentials
                        if join {
                            let encoded = try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys])
                            joinSource = Data(SHA256.hash(data: encoded))
                        }
                    }
                    if let joinSource, let incoming, local <= theirs || joinSource != defaults.data(forKey: part.credentialJoinSourceKey) {
                        let existing = try session.passwords.syncCredentials(for: scope)
                        let joined = local > theirs ? Credential.join(existing, incoming) : Credential.join(incoming, existing)
                        let sealed = try Self.encrypted(joined, with: password, scope: scope)
                        guard session.passwords.replaceAll(with: joined, for: scope) else {
                            passwordWarning = true
                            continue
                        }
                        // Apply the union before I/O so a later local edit starts with both sets.
                        let stamp = max(now, Self.after(max(theirs, local)))
                        defaults.set(stamp, forKey: stampKey)
                        defaults.set(joinSource, forKey: part.credentialJoinSourceKey)
                        remote.update(part.rawValue, with: sealed.merging(["updated": stamp]) { $1 })
                        changes[part] = SyncChange(previous: stamp, next: stamp, received: nil, credentials: nil)
                        joinedCredentials.insert(part)
                        needsWrite = true
                    } else if let entry, let incoming, theirs > local {
                        changes[part] = SyncChange(previous: local, next: theirs, received: entry, credentials: incoming)
                    } else if local > theirs || entry == nil {
                        let credentials = try session.passwords.syncCredentials(for: scope)
                        if credentials.isEmpty && local == 0 && part == .originPasswords { continue }
                        let sealed = try Self.encrypted(credentials, with: password, scope: scope)
                        let stamp = local > 0 ? local : now
                        remote.update(part.rawValue, with: sealed.merging(["updated": stamp]) { $1 })
                        changes[part] = SyncChange(previous: local, next: stamp, received: nil, credentials: nil)
                        if join { joinedCredentials.insert(part) }
                        needsWrite = true
                    }
                } catch {
                    passwordWarning = true
                }
                continue
            }
            if let entry, firstBookmarkSync || theirs > local {
                // A device's first sync joins both sides instead of dropping what it had.
                var received = entry
                var stamp = theirs
                if local == 0 || firstBookmarkSync {
                    received["data"] = join(part, entry["data"], with: session)
                    if part == .bookmarks {
                        let paths = (entry["folders"] as? [[String]] ?? []) + session.library.bookmarkCollection.folders
                        received["folders"] = BookmarkCollection(folders: paths).folders
                    }
                    stamp = max(now, Self.after(max(theirs, local)))
                    // Finish the local join before publishing it, so edits made during I/O can retry safely.
                    if !firstBookmarkSync {
                        remote.update(part.rawValue, with: received.merging(["updated": stamp]) { $1 })
                        needsWrite = true
                    }
                }
                changes[part] = SyncChange(previous: local, next: stamp, received: received, credentials: nil)
            } else if local > theirs || theirs == 0,
                      let entry = export(part, from: session),
                      local > 0 || !Self.isEmpty(entry["data"]) || !Self.isEmpty(entry["folders"]) {
                let when = local > 0 ? local : now
                remote.update(part.rawValue, with: entry.merging(["updated": when]) { $1 })
                changes[part] = SyncChange(previous: local, next: when, received: nil, credentials: nil)
                needsWrite = true
            }
        }
        if needsWrite {
            let data = try remote.encoded()
            let generation = self.generation
            let written = try await Task.detached {
                try SyncFile.coordinatedReplace(at: file, matching: original, with: data) {
                    generation.withLock { $0 == revision }
                }
            }.value
            guard generation.withLock({ $0 }) == revision else { return }
            guard written else {
                status = L("Die Sync-Datei wurde gleichzeitig geändert. Gleiche erneut ab.", "The sync file changed during sync. Sync again.")
                return
            }
        }
        for part in joinedCredentials {
            defaults.set(true, forKey: part.credentialJoinKey)
            defaults.removeObject(forKey: part.credentialJoinSourceKey)
        }
        var took: [String] = []
        for part in Part.allCases {
            guard let change = changes[part] else { continue }
            let key = part.stampKey
            let current = defaults.double(forKey: key)
            if current == change.previous {
                if let entry = change.received {
                    if apply(part, entry, credentials: change.credentials, to: session) {
                        took.append(part.rawValue)
                    } else {
                        passwordWarning = passwordWarning || part.credentialScope != nil
                        bookmarkWarning = bookmarkWarning || part == .bookmarks
                        continue
                    }
                }
                defaults.set(change.next, forKey: key)
                if part == .bookmarks && joiningBookmarks {
                    joinedBookmarkSource = stagedBookmarkSource
                    if stagedBookmarkSource != nil { runAgain = true }
                    else { defaults.removeObject(forKey: Self.bookmarkJoinKey) }
                }
            } else {
                if current <= change.next { defaults.set(Self.after(change.next), forKey: key) }
                if part == .bookmarks && joiningBookmarks { runAgain = true }
                if part.credentialScope != nil { runAgain = true }
            }
        }
        status = L("Abgeglichen ", "Synced ") + Date.now.formatted(date: .omitted, time: .shortened)
            + (took.isEmpty ? "" : L(" · übernommen: ", " · taken: ") + took.joined(separator: ", "))
            + (passwordWarning ? L(" · Passwortabgleich fehlgeschlagen. Prüfe Sync-Passwort und Schlüsselbund.",
                                   " · Password sync failed. Check the sync password and Keychain.") : "")
            + (bookmarkWarning ? L(" · Lesezeichen konnten lokal nicht gespeichert werden.",
                                   " · Bookmarks could not be saved locally.") : "")
        session.log("SYNC " + status)
    }

    private static func after(_ stamp: Double) -> Double { stamp.nextUp.isFinite ? stamp.nextUp : stamp }

    private static func decrypt(_ entry: [String: Any], with password: String, scope: Credential.Scope) -> [Credential]? {
        guard let text = entry["data"] as? String, let box = Data(base64Encoded: text),
              let encodedSalt = entry["salt"] as? String, let salt = Data(base64Encoded: encodedSalt), salt.count == 16,
              let sealed = try? AES.GCM.SealedBox(combined: box),
              let plain = try? AES.GCM.open(sealed, using: key(password, salt), authenticating: scope.syncAuthenticationData) else { return nil }
        return try? Credential.decodeSync(plain, for: scope)
    }

    private static func bookmarkRows(_ bookmarks: [Library.Entry]) -> [[String: Any]] {
        bookmarks.map { entry in
            var row: [String: Any] = ["url": entry.url.absoluteString, "title": entry.title,
                                     "date": (entry.date.timeIntervalSince1970 * 1000).rounded()]
            if !entry.folderPath.isEmpty { row["folder"] = entry.folderPath }
            return row
        }
    }

    private func join(_ part: Part, _ data: Any?, with session: Session) -> Any? {
        switch part {
        case .bookmarks:
            guard let rows = data as? [[String: Any]] else { return nil }
            let known = Set(rows.compactMap { ($0["url"] as? String).flatMap { URL(string: $0) }.map(Library.key) })
            return rows + Self.bookmarkRows(session.library.bookmarks.filter { !known.contains(Library.key($0.url)) })
        case .blockedSites: return (Set(data as? [String] ?? []).union(session.blockedSites)).sorted()
        case .unfilteredSites: return (Set(data as? [String] ?? []).union(session.unfilteredSites)).sorted()
        case .scriptlessSites: return (Set(data as? [String] ?? []).union(session.scriptlessSites)).sorted()
        case .passwords, .originPasswords: return data
        }
    }

    private static func encrypted(_ credentials: [Credential], with password: String, scope: Credential.Scope) throws -> [String: Any] {
        let plain = try Credential.encodeSync(credentials, for: scope)
        let salt = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        guard let box = try AES.GCM.seal(plain, using: key(password, salt), authenticating: scope.syncAuthenticationData).combined else {
            throw CocoaError(.fileWriteUnknown)
        }
        return ["data": box.base64EncodedString(), "salt": salt.base64EncodedString()]
    }

    private func export(_ part: Part, from session: Session) -> [String: Any]? {
        switch part {
        case .bookmarks:
            return ["data": Self.bookmarkRows(session.library.bookmarks), "folders": session.library.bookmarkCollection.folders]
        case .blockedSites: return ["data": session.blockedSites.sorted()]
        case .unfilteredSites: return ["data": session.unfilteredSites.sorted()]
        case .scriptlessSites: return ["data": session.scriptlessSites.sorted()]
        case .passwords, .originPasswords: return nil
        }
    }

    private static func isEmpty(_ data: Any?) -> Bool {
        (data as? [Any])?.isEmpty ?? (data == nil)
    }

    private func apply(_ part: Part, _ entry: [String: Any], credentials: [Credential]?, to session: Session) -> Bool {
        let data = entry["data"]
        switch part {
        case .bookmarks:
            guard let rows = data as? [[String: Any]] else { return false }
            let entries = rows.compactMap { row -> Library.Entry? in
                guard let url = BrowserLink.webURL(URL(string: row["url"] as? String ?? "")) else { return nil }
                let folder = Library.Entry.cleanFolder(row["folder"] as? [String] ?? [])
                return Library.Entry(url: url, title: row["title"] as? String ?? url.absoluteString,
                                     date: Date(timeIntervalSince1970: (row["date"] as? Double ?? 0) / 1000),
                                     folder: folder.isEmpty ? nil : folder)
            }
            return session.library.replaceBookmarks(entries, folders: entry["folders"] as? [[String]])
        case .blockedSites, .unfilteredSites, .scriptlessSites:
            guard let sites = data as? [String] else { return false }
            session.replaceSites(part, with: Set(sites))
        case .passwords, .originPasswords:
            guard let credentials, let scope = part.credentialScope else { return false }
            return session.passwords.replaceAll(with: credentials, for: scope)
        }
        return true
    }

    nonisolated static func key(_ password: String, _ salt: Data) -> SymmetricKey {
        var key = [UInt8](repeating: 0, count: 32)
        let passwordBytes = Array(password.utf8).map { Int8(bitPattern: $0) }
        salt.withUnsafeBytes { saltBytes in
            _ = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), passwordBytes, passwordBytes.count,
                                     saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 200_000, &key, key.count)
        }
        return SymmetricKey(data: key)
    }
}

/// The sync password lives in the keychain, not in the settings.
enum Keychain {
    private static func base(_ name: String) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: name]
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        return query
    }

    /// False when this build may not use the keychain at all: a Mac build signed without a provisioning profile
    /// (no Apple account in Xcode) gets -34018 errSecMissingEntitlement for every item.
    static let usable: Bool = {
        let probe = base("PouBrowser probe")
        SecItemDelete(probe as CFDictionary)
        let status = SecItemAdd(probe.merging([kSecValueData as String: Data("1".utf8)]) { $1 } as CFDictionary, nil)
        SecItemDelete(probe as CFDictionary)
        return status == errSecSuccess
    }()
    static func read(_ name: String) -> String? {
        var result: CFTypeRef?
        let query = base(name).merging([kSecReturnData as String: true]) { $1 }
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
    static func save(_ name: String, _ value: String) -> OSStatus {
        let query = base(name)
        let secret = [kSecValueData as String: Data(value.utf8)]
        let updated = SecItemUpdate(query as CFDictionary, secret as CFDictionary)
        if updated != errSecItemNotFound { return updated }
        return SecItemAdd(query.merging(secret) { $1 }.merging([
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]) { $1 } as CFDictionary, nil)
    }
    static func delete(_ name: String) -> OSStatus { SecItemDelete(base(name) as CFDictionary) }
}

/// Settings › Synchronisierung: the folder, the sync password, "Jetzt abgleichen".
struct SyncView: View {
    let session: Session
    private var sync: Sync { session.sync }
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let folder = sync.folder {
                        LabeledContent(L("Ordner", "Folder"), value: folder.lastPathComponent)
                        Button(L("Jetzt abgleichen", "Sync now"), systemImage: "arrow.triangle.2.circlepath") { Task { await sync.run() } }
                        if session.canShareTabs {
                            NavigationLink {
                                SharedTabsView(session: session) { url in
                                    session.openSharedTab(url)
                                    dismiss()
                                }
                            } label: {
                                Label(L("Tabs von anderen Geräten", "Tabs from other devices"), systemImage: "rectangle.on.rectangle")
                            }
                        }
                        Button(L("Anderen Ordner wählen", "Choose another folder"), systemImage: "folder") { picking = true }
                        Button(L("Synchronisierung beenden", "Stop syncing"), systemImage: "xmark.circle", role: .destructive) { sync.stop() }
                    } else {
                        Button(L("Sync-Ordner wählen …", "Choose sync folder …"), systemImage: "folder.badge.plus") { picking = true }
                    }
                    if !sync.status.isEmpty { Text(sync.status).foregroundStyle(.secondary) }
                } footer: {
                    Text(L("Wähle auf jedem Gerät denselben Cloud-Ordner, z. B. in iCloud Drive, Google Drive oder Dropbox. Abgeglichen werden Lesezeichen, gesperrte Seiten, Ausnahmen und – mit Sync-Passwort – Passwörter.",
                           "Pick the same cloud folder on every device, e.g. in iCloud Drive, Google Drive or Dropbox. Bookmarks, blocked sites, exceptions and – with a sync password – passwords are synced."))
                }
                if Keychain.usable { Section {
                    SecureField(sync.hasPassword ? L("Sync-Passwort ändern", "Change sync password") : L("Sync-Passwort festlegen", "Set sync password"), text: $password)
                        .browserInputWithoutCapitalization()
                        .onSubmit { save() }
                    Button(L("Sichern", "Save"), action: save).disabled(password.count < 8)
                    if sync.hasPassword {
                        Button(L("Passwörter nicht mehr abgleichen", "Stop syncing passwords"), role: .destructive) { sync.setPassword("") }
                    }
                } header: {
                    Text(L("Passwörter", "Passwords"))
                } footer: {
                    Text(L("Mindestens 8 Zeichen, auf allen Geräten gleich. Die Passwörter liegen nur damit verschlüsselt im Ordner; ohne Sync-Passwort bleiben sie auf dem Gerät.",
                           "At least 8 characters, the same on all devices. Passwords are in the folder only encrypted with it; without a sync password they stay on the device."))
                } }
            }
            .navigationTitle(L("Synchronisierung", "Sync"))
            .inlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Fertig", "Done")) { dismiss() } } }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { sync.choose(url) }
            }
        }
    }

    private func save() {
        guard password.count >= 8 else { return }
        sync.setPassword(password)
        password = ""
    }
}

private struct SharedTabsView: View {
    let session: Session
    let open: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var shares: [Sync.TabShare] = []
    @State private var status = ""
    @State private var reading = false
    private var sync: Sync { session.sync }
    private var visibleShares: [Sync.TabShare] {
        shares.compactMap { share in
            let urls = share.urls.filter(session.allowsRetainingAddress)
            return urls.isEmpty ? nil : Sync.TabShare(id: share.id, urls: urls)
        }
    }

    var body: some View {
        List {
            Section {
                Button(L("Aktualisieren", "Refresh")) { Task { await refresh() } }
                Button(L("Tabs dieses Fensters teilen", "Share tabs in this window")) { Task { await write(remove: false) } }
                Button(L("Eigene Freigabe entfernen", "Remove my shared tabs"), role: .destructive) {
                    Task { await write(remove: true) }
                }
                if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
            } footer: {
                Text(L("Geteilte Adressen und Pfade sind für alle mit Zugriff auf den Sync-Ordner lesbar. Abfragen und Sprungmarken werden entfernt. Entferne deine Freigabe vor einem Ordnerwechsel, wenn sie dort nicht mehr sichtbar sein soll.",
                       "Shared addresses and paths are readable by anyone with access to the sync folder. Query strings and fragments are removed. Remove your shared tabs before changing folders if they should disappear from the old folder."))
            }
            .disabled(reading || sync.writingSharedTabs)
            ForEach(visibleShares) { share in
                Section(L("Gerät", "Device") + " " + share.id.uuidString.lowercased().prefix(8)) {
                    ForEach(share.urls, id: \.self) { url in
                        Button {
                            if session.canShareTabs && session.allowsRetainingAddress(url) { open(url) }
                        } label: {
                            Text(url.absoluteString).lineLimit(2)
                        }
                    }
                }
            }
        }
        .navigationTitle(L("Tabs von anderen Geräten", "Tabs from other devices"))
        .inlineNavigationTitle()
        .task { await refresh() }
        .onChange(of: session.canShareTabs) { if !session.canShareTabs { dismiss() } }
        .onChange(of: sync.folder) { dismiss() }
    }

    private func refresh() async {
        guard !reading, session.canShareTabs else { return }
        shares = []
        status = ""
        reading = true
        defer { reading = false }
        do {
            let loaded = try await sync.readSharedTabs()
            guard !Task.isCancelled, session.canShareTabs else { return }
            shares = loaded
            if visibleShares.isEmpty { status = L("Keine geteilten Tabs gefunden", "No shared tabs found") }
        } catch is CancellationError {
        } catch {
            status = L("Geteilte Tabs konnten nicht gelesen werden", "Could not read shared tabs")
        }
    }

    private func write(remove: Bool) async {
        do {
            try await sync.writeSharedTabs(from: session, remove: remove)
            status = remove ? L("Eigene Freigabe entfernt", "Your shared tabs were removed")
                            : L("Tabs geteilt", "Tabs shared")
        } catch is CancellationError {
        } catch {
            status = L("Freigabe konnte nicht geändert werden", "Could not change your shared tabs")
        }
    }
}
