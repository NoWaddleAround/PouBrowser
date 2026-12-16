import SwiftUI
import UniformTypeIdentifiers
import WebKit
#if os(macOS)
import AppKit
private typealias ExtensionPermissionWindow = NSWindow
#else
import UIKit
private typealias ExtensionPermissionWindow = UIWindow
#endif

/// Web extensions in the WebExtension format (as in Safari, Chrome and Firefox), added by the user from an unpacked
/// folder or a .zip. Each one is copied into the app and loaded at start into one controller that every tab shares.
@MainActor @Observable
final class Extensions: NSObject, WKWebExtensionControllerDelegate {
    /// Persistent storage: an extension keeps its settings between launches (keyed by its folder name).
    let controller: WKWebExtensionController
    private(set) var installed = [WKWebExtensionContext]()
    private var disabled: Set<String>
    private var denied: [String: [String]]
    private var shortcuts: [String: [String: ExtensionShortcut]]
    @ObservationIgnored private var suggestedShortcuts = [String: [String: ExtensionShortcut]]()
    var settingsError: String?
    @ObservationIgnored private var started = false
    private(set) var installing = false
    @ObservationIgnored private var packages = [String: URL]()
    @ObservationIgnored private var accessObservers = [String: WebExtensionAccessObserver]()
    private(set) var updatingExtension: String?
    private(set) var runtimeErrorRevision = 0
    @ObservationIgnored private var errorObserver: NSObjectProtocol?
    @ObservationIgnored private unowned let profile: BrowserProfile
    private var session: Session? { profile.focusedWindow ?? profile.openWindows.first }

    var active: [WKWebExtensionContext] {
        installed.filter { !disabled.contains($0.uniqueIdentifier) && $0.isLoaded }
    }

    private var folder: URL { profile.folder.appending(path: "Extensions") }

    init(profile: BrowserProfile) {
        self.profile = profile
        let configuration = profile.id.map { WKWebExtensionController.Configuration(identifier: $0) } ?? .default()
        configuration.defaultWebsiteDataStore = profile.websiteDataStore
        controller = WKWebExtensionController(configuration: configuration)
        disabled = Set(profile.defaults.stringArray(forKey: "disabledExtensions") ?? [])
        denied = profile.defaults.dictionary(forKey: "deniedExtensionPermissions") as? [String: [String]] ?? [:]
        let saved = profile.defaults.data(forKey: "extensionShortcuts") ?? Data()
        shortcuts = (try? PropertyListDecoder().decode([String: [String: ExtensionShortcut]].self, from: saved)) ?? [:]
        super.init()
        controller.delegate = self
        errorObserver = NotificationCenter.default.addObserver(
            forName: WKWebExtensionContext.errorsDidUpdateNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let context = note.object as? WKWebExtensionContext,
                      self.installed.contains(where: { $0 === context }) else { return }
                self.runtimeErrorRevision &+= 1
            }
        }
    }

    deinit {
        if let errorObserver { NotificationCenter.default.removeObserver(errorObserver) }
    }

    /// Loads what was installed before. Tabs made earlier get the extensions too: they share the controller.
    func start() async {
        guard !started else { return }
        started = true
        let saved = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        for url in saved.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard !WebExtensionPackage.isPending(url) else { continue }
            var extractedFallback: URL?
            do {
                let selection = try WebExtensionUpdateSlot.selection(for: url)
                let selected = selection?.package(in: url) ?? url
                let prepared = try await Task.detached(priority: .utility) { try WebExtensionPackage.prepareInstalled(selected) }.value
                if prepared != selected { extractedFallback = prepared }
                let webExtension = try await WebExtensionPackage.inspect(prepared)
                let context = try load(webExtension, from: url, selection: selection)
                if let selection { observeAccess(in: context, slot: WebExtensionUpdateSlot(installed: url, revision: selection.revision)) }
                try? WebExtensionUpdateSlot.pruneVersions(of: url, keeping: selected)
            } catch {
                if let extractedFallback { try? FileManager.default.removeItem(at: extractedFallback) }
                session?.log("ERWEITERUNG nicht geladen \(url.lastPathComponent): \(error)")
            }
        }
    }

    /// Copies the selected package into the app and loads it; nothing stays behind when it fails.
    func install(from picked: URL) async {
        await install(packageName: picked.lastPathComponent) { staging in
            _ = try await Task.detached(priority: .userInitiated) { try WebExtensionPackage.stage(picked, at: staging) }.value
        }
    }

    func storeItem(for context: WKWebExtensionContext) -> ChromeWebStore.Item? {
        guard let package = packages[context.uniqueIdentifier] else { return nil }
        return try? WebExtensionPackage.storeItem(at: package)
    }

    func install(_ item: ChromeWebStore.Item, from browser: Browser) async {
        guard browser.session.profile === profile, browser.chromeWebStoreItem == item,
              let window = browser.webView?.window, window.isKeyWindow else { return }
        guard !installed.contains(where: { storeItem(for: $0) == item }) else {
            browser.show(L("Diese Erweiterung ist bereits installiert.", "This extension is already installed."), symbol: "checkmark.circle")
            return
        }
        let revision = browser.navigationRevision
        await install(packageName: item.id, source: "Chrome Web Store", window: window, stillAllowed: {
            browser.chromeWebStoreItem == item && browser.navigationRevision == revision
                && browser.webView?.window === window && window.isKeyWindow
        }) { staging in
            let data = try await ChromeWebStore.fetch(item)
            _ = try await Task.detached(priority: .userInitiated) {
                try WebExtensionPackage.stageStore(data, item: item, at: staging)
            }.value
        }
    }

    func canUseStore(in session: Session) -> Bool {
        session.profile === profile && !session.isProfileHidden && !session.current.isPrivate && !session.current.isTemporaryPopup
    }

    func updateFromStore(_ previous: WKWebExtensionContext, in session: Session) async {
        #if os(macOS)
        let window = NSApp.keyWindow
        #else
        let window = session.current?.webView?.window
        #endif
        guard let item = storeItem(for: previous), canUseStore(in: session), let window else { return }
        await update(previous, sourceName: "Chrome Web Store", window: window, stillAllowed: {
            canUseStore(in: session) && window.isKeyWindow
        }) { stage, package in
            let data = try await ChromeWebStore.fetch(item)
            return try await Task.detached(priority: .userInitiated) {
                try WebExtensionPackage.stageStore(data, item: item, at: stage, updating: package)
            }.value
        }
    }

    private func install(packageName: String, source: String? = nil, window: ExtensionPermissionWindow? = nil,
                         stillAllowed: () -> Bool = { true }, stage: (URL) async throws -> Void) async {
        guard !installing, updatingExtension == nil else { return }
        installing = true
        defer { installing = false }
        let target = folder.appending(path: UUID().uuidString)
        let pending = WebExtensionPackage.pendingMarker(for: target)
        var moved = false
        var marked = false
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let staging = folder.appending(path: "." + target.lastPathComponent)
            defer { try? FileManager.default.removeItem(at: staging) }
            try await stage(staging)
            try Task.checkCancellation()
            let extensionToInstall = try await WebExtensionPackage.inspect(staging)
            try Task.checkCancellation()
            guard stillAllowed() else { return }
            let grants = extensionToInstall.requestedPermissions.map(\.rawValue) + extensionToInstall.allRequestedMatchPatterns.map(\.string)
            let name = extensionToInstall.displayName ?? packageName
            guard await confirmPermission(
                title: L("\(name) installieren?", "Install \(name)?"),
                grants: grants,
                destinationProfile: profile.displayName,
                summary: source,
                diagnostics: extensionToInstall.errors,
                action: L("Installieren", "Install"),
                window: window
            ) else { return }
            try Task.checkCancellation()
            guard stillAllowed() else { return }
            // A restart must skip the final path until activation and confirmation both succeed.
            try Data().write(to: pending, options: .withoutOverwriting)
            marked = true
            try FileManager.default.moveItem(at: staging, to: target)
            moved = true
            let webExtension = try await WebExtensionPackage.inspect(target)
            try Task.checkCancellation()
            guard stillAllowed() else { throw CancellationError() }
            guard NSDictionary(dictionary: extensionToInstall.manifest).isEqual(to: webExtension.manifest),
                  extensionToInstall.requestedPermissions == webExtension.requestedPermissions,
                  extensionToInstall.allRequestedMatchPatterns == webExtension.allRequestedMatchPatterns else {
                throw WebExtensionPackage.ValidationError.manifestChanged
            }
            let context = try load(webExtension, from: target) { try FileManager.default.removeItem(at: pending) }
            session?.current.show(L("Erweiterung hinzugefügt: ", "Extension added: ") + Self.name(of: context),
                                 symbol: "puzzlepiece.extension.fill")
        } catch {
            do {
                if moved { try FileManager.default.removeItem(at: target) }
                if marked { try FileManager.default.removeItem(at: pending) }
            } catch {
                session?.log("ERWEITERUNG Installationsreste konnten nicht gelöscht werden: \(error)")
            }
            if error is CancellationError { return }
            session?.log("ERWEITERUNG Installation gescheitert \(packageName): \(error)")
            session?.current.show(L("Keine gültige Erweiterung: ", "Not a valid extension: ") + error.localizedDescription,
                                 symbol: "exclamationmark.triangle.fill", lasting: true)
            settingsError = error.localizedDescription
        }
    }

    func update(_ previous: WKWebExtensionContext, from picked: URL) async {
        await update(previous, sourceName: picked.lastPathComponent) { stage, package in
            try await Task.detached(priority: .userInitiated) {
                try WebExtensionPackage.stage(picked, at: stage, updating: package)
            }.value
        }
    }

    private func update(_ previous: WKWebExtensionContext, sourceName: String, window: ExtensionPermissionWindow? = nil,
                        stillAllowed: () -> Bool = { true },
                        stage: (URL, URL) async throws -> Data?) async {
        let identifier = previous.uniqueIdentifier
        guard !installing, updatingExtension == nil,
              installed.contains(where: { $0 === previous }), let package = packages[identifier] else { return }
        updatingExtension = identifier
        defer { updatingExtension = nil }
        let slot = WebExtensionUpdateSlot(installed: package)
        var retainCandidate = false
        defer { if !retainCandidate { try? FileManager.default.removeItem(at: slot.candidate) } }
        do {
            let signer = try await stage(slot.candidate, package)
            try Task.checkCancellation()
            let candidate = try await WebExtensionPackage.inspect(slot.candidate)
            try Task.checkCancellation()
            guard stillAllowed() else { return }
            #if os(iOS)
            guard !candidate.hasPersistentBackgroundContent else { throw WebExtensionUpdateReview.Failure.persistentBackground }
            #endif
            let review = try WebExtensionUpdateReview(original: previous.webExtension, candidate: candidate,
                                                      denied: Set(denied[identifier] ?? []), identityVerified: signer != nil)
            if try WebExtensionPackage.storeItem(at: package) != nil,
               !ChromeWebStore.isNewer(review.newVersion, than: review.oldVersion) {
                settingsError = L("Der Chrome Web Store bietet keine neuere Version an.",
                                  "The Chrome Web Store offers no newer version.")
                return
            }
            let name = Self.name(of: previous)
            var summary = "Version \(review.oldVersion) → \(review.newVersion)\n\(sourceName)"
            if !review.removedGrants.isEmpty {
                summary += "\n\n" + L("Entfallende Berechtigungen", "Removed permissions") + "\n" + review.removedGrants.joined(separator: "\n")
            }
            guard await confirmPermission(title: L("\(name) aktualisieren?", "Update \(name)?"),
                                          grants: review.addedGrants, destinationProfile: profile.displayName,
                                          summary: summary, diagnostics: candidate.errors,
                                          action: L("Aktualisieren", "Update"), window: window) else { return }
            try Task.checkCancellation()
            guard stillAllowed() else { return }
            guard let index = installed.firstIndex(where: { $0 === previous }) else {
                throw WebExtensionUpdateReview.Failure.unavailable
            }
            let optionalAccess = WebExtensionOptionalAccess(copying: previous, for: candidate)
            let (replacement, suggestions) = makeContext(candidate, identifier: identifier, optionalAccess: optionalAccess)
            replacement.baseURL = previous.baseURL
            let wasLoaded = previous.isLoaded
            if wasLoaded { try controller.unload(previous) }
            do {
                if wasLoaded { try controller.load(replacement) }
                try slot.commit(baseURL: replacement.baseURL, optionalAccess: optionalAccess)
            } catch {
                do {
                    if replacement.isLoaded { try controller.unload(replacement) }
                    if wasLoaded, !previous.isLoaded { try controller.load(previous) }
                } catch {
                    retainCandidate = replacement.isLoaded
                    if replacement.isLoaded {
                        installed[index] = replacement
                        suggestedShortcuts[identifier] = suggestions
                        accessObservers[identifier] = nil
                    } else {
                        installed[index] = previous
                    }
                    session?.log("ERWEITERUNG konnte nach fehlgeschlagenem Update nicht wiederhergestellt werden: \(error)")
                    settingsError = L("Das Update konnte nicht abgeschlossen werden. Nach einem Neustart lädt PouBrowser die bisherige Version.",
                                      "The update could not be completed. PouBrowser will load the previous version after restarting.")
                    return
                }
                throw error
            }
            retainCandidate = true
            suggestedShortcuts[identifier] = suggestions
            installed[index] = replacement
            pruneShortcuts(for: replacement)
            observeAccess(in: replacement, slot: slot)
            try? WebExtensionUpdateSlot.pruneVersions(of: package, keeping: slot.candidate)
            session?.current.show(L("\(name) aktualisiert", "\(name) updated"), symbol: "checkmark.circle")
        } catch {
            if error is CancellationError { return }
            settingsError = error.localizedDescription
            session?.log("ERWEITERUNG Update gescheitert: \(error)")
        }
    }

    func remove(_ context: WKWebExtensionContext) {
        guard updatingExtension != context.uniqueIdentifier, installed.contains(where: { $0 === context }) else { return }
        do {
            if context.isLoaded { try controller.unload(context) }
        } catch {
            settingsError = error.localizedDescription
            return
        }
        let saved = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for url in saved where url.deletingPathExtension().lastPathComponent == context.uniqueIdentifier {
            do {
                let legacy = WebExtensionPackage.legacyBackup(for: url)
                if FileManager.default.fileExists(atPath: legacy.path) { try FileManager.default.removeItem(at: legacy) }
                try FileManager.default.removeItem(at: url)
                do { try WebExtensionUpdateSlot.removeVersions(of: url) }
                catch { session?.log("ERWEITERUNG alte Versionen konnten nicht entfernt werden: \(error)") }
            }
            catch {
                disabled.insert(context.uniqueIdentifier)
                saveDisabled()
                settingsError = error.localizedDescription
                return
            }
        }
        installed.removeAll { $0 === context }
        packages[context.uniqueIdentifier] = nil
        accessObservers[context.uniqueIdentifier] = nil
        disabled.remove(context.uniqueIdentifier)
        saveDisabled()
        denied[context.uniqueIdentifier] = nil
        profile.defaults.set(denied, forKey: "deniedExtensionPermissions")
        shortcuts[context.uniqueIdentifier] = nil
        suggestedShortcuts[context.uniqueIdentifier] = nil
        saveShortcuts()
        session?.log("ERWEITERUNG entfernt: \(Self.name(of: context))")
    }

    func setEnabled(_ enabled: Bool, for context: WKWebExtensionContext) {
        guard updatingExtension != context.uniqueIdentifier, installed.contains(where: { $0 === context }),
              enabled != context.isLoaded else { return }
        do {
            if enabled {
                try controller.load(context)
                disabled.remove(context.uniqueIdentifier)
            } else {
                try controller.unload(context)
                disabled.insert(context.uniqueIdentifier)
            }
            saveDisabled()
        } catch {
            settingsError = error.localizedDescription
        }
    }

    private func saveDisabled() {
        profile.defaults.set(disabled.sorted(), forKey: "disabledExtensions")
    }

    func shortcut(for command: WKWebExtension.Command, in context: WKWebExtensionContext) -> ExtensionShortcut? {
        guard let saved = shortcuts[context.uniqueIdentifier]?[command.id] else { return nil }
        return ExtensionShortcut(key: saved.key, modifiers: saved.modifiers)
    }

    func suggestedShortcut(for command: WKWebExtension.Command, in context: WKWebExtensionContext) -> ExtensionShortcut? {
        suggestedShortcuts[context.uniqueIdentifier]?[command.id]
    }

    func setShortcut(_ shortcut: ExtensionShortcut?, for command: WKWebExtension.Command,
                     in context: WKWebExtensionContext) -> String? {
        guard installed.contains(where: { $0 === context }), command.webExtensionContext === context else {
            return L("Die Erweiterung ist nicht mehr verfügbar.", "The extension is no longer available.")
        }
        if let shortcut {
            #if os(macOS)
            let reserved = shortcut.isReserved(in: NSApp.mainMenu)
            #else
            let reserved = shortcut.isReservedForMobile
            #endif
            if reserved {
                return L("Dieses Tastenkürzel ist für PouBrowser oder das System reserviert.",
                         "This shortcut is reserved for PouBrowser or the system.")
            }
            if hasShortcutConflict(shortcut, for: command, in: context) {
                return L("Dieses Tastenkürzel ist bereits einer Erweiterung zugewiesen.",
                         "This shortcut is already assigned to an extension.")
            }
        }
        shortcuts[context.uniqueIdentifier, default: [:]][command.id] = shortcut
        if shortcuts[context.uniqueIdentifier]?.isEmpty == true { shortcuts[context.uniqueIdentifier] = nil }
        saveShortcuts()
        applyShortcut(shortcut, to: command)
        return nil
    }

    private func hasShortcutConflict(_ shortcut: ExtensionShortcut, for command: WKWebExtension.Command,
                                     in context: WKWebExtensionContext) -> Bool {
        shortcuts.contains { extensionID, commands in
            commands.contains { commandID, existing in
                existing == shortcut && (extensionID != context.uniqueIdentifier || commandID != command.id)
            }
        }
    }

    private func saveShortcuts() {
        profile.defaults.set(try? PropertyListEncoder().encode(shortcuts), forKey: "extensionShortcuts")
    }

    private func pruneShortcuts(for context: WKWebExtensionContext) {
        let identifier = context.uniqueIdentifier
        guard let saved = shortcuts[identifier] else { return }
        let activeCommands = Set(context.commands.map(\.id))
        let remaining = saved.filter { activeCommands.contains($0.key) }
        guard remaining.count != saved.count else { return }
        shortcuts[identifier] = remaining.isEmpty ? nil : remaining
        saveShortcuts()
    }

    private func observeAccess(in context: WKWebExtensionContext, slot: WebExtensionUpdateSlot) {
        accessObservers[context.uniqueIdentifier] = WebExtensionAccessObserver(context: context, slot: slot) { [weak self] error in
            self?.session?.log("ERWEITERUNG optionale Berechtigungen konnten nicht gespeichert werden: \(error)")
        }
    }

    private func applyShortcut(_ shortcut: ExtensionShortcut?, to command: WKWebExtension.Command) {
        command.modifierFlags = shortcut?.modifiers ?? []
        command.activationKey = shortcut?.key
    }

    #if os(macOS)
    func performShortcut(_ event: NSEvent, in session: Session) -> Bool {
        guard !shortcuts.isEmpty, event.type == .keyDown, !event.isARepeat, NSApp.isActive, NSApp.modalWindow == nil,
              let window = session.nativeWindow, event.window === window, window.isKeyWindow, window.attachedSheet == nil,
              profile.focusedWindow === session, !session.isProfileHidden, session.glance == nil, let tab = session.current,
              !tab.isPrivate, !tab.isTemporaryPopup, let view = tab.webView, view.window === window,
              let responder = window.firstResponder as? NSView, responder === view || responder.isDescendant(of: view) else { return false }
        // Keep layout switches caused by Command and layouts that produce digits with Shift.
        // WebKit's event matching also accepts extra modifiers, so compare the saved chord ourselves.
        let menu = NSApp.mainMenu
        let translated = event.characters(byApplyingModifiers: event.modifierFlags.intersection([.command, .shift]))
        let keys = [translated, event.characters(byApplyingModifiers: []), event.charactersIgnoringModifiers]
            .compactMap { ExtensionShortcut(key: $0, modifiers: event.modifierFlags) }
        guard !keys.isEmpty else { return false }
        let matches = active.filter(\.isLoaded).flatMap { context in
            context.commands.filter { command in
                shortcut(for: command, in: context).map(keys.contains) == true
            }
        }
        guard matches.count == 1, let command = matches.first, let context = command.webExtensionContext,
              !keys.contains(where: {
                  $0.isReserved(in: menu, shiftedCharacter: translated ?? event.charactersIgnoringModifiers)
              }) else { return false }
        context.performCommand(command)
        return true
    }
    #else
    func mobileShortcut(for command: WKWebExtension.Command, in context: WKWebExtensionContext) -> ExtensionShortcut? {
        guard context.isLoaded, let shortcut = shortcut(for: command, in: context),
              !shortcut.isReservedForMobile, !hasShortcutConflict(shortcut, for: command, in: context) else { return nil }
        return shortcut
    }

    func runMobileShortcut(_ assigned: ExtensionShortcut, command: WKWebExtension.Command,
                           in context: WKWebExtensionContext, for tab: Browser) {
        guard let session = profile.focusedWindow, session.current === tab, tab.hasCommittedPage,
              let view = tab.webView, let window = view.window, window.isKeyWindow,
              window.windowScene?.activationState == .foregroundActive,
              let root = window.rootViewController, root.presentedViewController == nil,
              view.findInteraction?.isFindNavigatorVisible != true,
              Self.pageAcceptsShortcut(view, in: window),
              mobileShortcut(for: command, in: context) == assigned else { return }
        run(command, in: context, for: tab)
    }

    private static func pageAcceptsShortcut(_ view: WKWebView, in window: UIWindow) -> Bool {
        guard let focused = UIFocusSystem.focusSystem(for: window)?.focusedItem else { return true }
        var item: (any UIFocusEnvironment)? = focused
        while let current = item {
            if let focusedView = current as? UIView, focusedView === view || focusedView.isDescendant(of: view) {
                return true
            }
            item = current.parentFocusEnvironment
        }
        return false
    }
    #endif

    func isAllowed(_ name: String, in context: WKWebExtensionContext) -> Bool {
        denied[context.uniqueIdentifier]?.contains(name) != true
    }

    func setAllowed(_ allowed: Bool, permission: WKWebExtension.Permission, in context: WKWebExtensionContext) {
        guard updatingExtension != context.uniqueIdentifier, installed.contains(where: { $0 === context }) else { return }
        savePermission(allowed, name: permission.rawValue, in: context)
        context.setPermissionStatus(allowed ? .grantedExplicitly : .deniedExplicitly, for: permission)
    }

    func setAllowed(_ allowed: Bool, pattern: WKWebExtension.MatchPattern, in context: WKWebExtensionContext) {
        guard updatingExtension != context.uniqueIdentifier, installed.contains(where: { $0 === context }) else { return }
        savePermission(allowed, name: pattern.string, in: context)
        context.setPermissionStatus(allowed ? .grantedExplicitly : .deniedExplicitly, for: pattern)
    }

    private func savePermission(_ allowed: Bool, name: String, in context: WKWebExtensionContext) {
        var names = Set(denied[context.uniqueIdentifier] ?? [])
        if allowed { names.remove(name) } else { names.insert(name) }
        denied[context.uniqueIdentifier] = names.sorted()
        profile.defaults.set(denied, forKey: "deniedExtensionPermissions")
    }

    private func confirmPermission(title: String, grants: [String], destinationProfile: String? = nil,
                                   summary: String? = nil, diagnostics: [Error] = [], action: String,
                                   window permissionWindow: ExtensionPermissionWindow? = nil) async -> Bool {
        var message = grants.isEmpty
            ? L("Die Erweiterung fordert keine zusätzlichen Berechtigungen an.", "The extension requests no additional permissions.")
            : grants.sorted().joined(separator: "\n")
        if let destinationProfile {
            message = L("Profil „\(destinationProfile)“", "Profile “\(destinationProfile)”") + "\n\n" + message
        }
        if let summary { message = summary + "\n\n" + message }
        if !diagnostics.isEmpty {
            let details = diagnostics.prefix(5).map { error in
                String(error.localizedDescription.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200))
            }
            message += "\n\n" + L("WebKit meldet \(diagnostics.count) Kompatibilitätsprobleme.",
                                     "WebKit reports \(diagnostics.count) compatibility issues.") + "\n" + details.joined(separator: "\n")
        }
        #if os(macOS)
        guard let window = permissionWindow ?? NSApp.keyWindow, window.attachedSheet == nil else { return false }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: L("Abbrechen", "Cancel"))
        alert.addButton(withTitle: action)
        return await alert.beginSheetModal(for: window) == .alertSecondButtonReturn
        #else
        guard let session, !session.isProfileHidden, let window = session.current?.webView?.window,
              window.windowScene?.activationState == .foregroundActive,
              var presenter = window.rootViewController else { return false }
        while let shown = presenter.presentedViewController { presenter = shown }
        guard presenter.viewIfLoaded?.window === window, !presenter.isBeingPresented,
              !presenter.isBeingDismissed, !(presenter is UIAlertController) else { return false }
        return await withCheckedContinuation { continuation in
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: L("Abbrechen", "Cancel"), style: .cancel) { _ in
                continuation.resume(returning: false)
            })
            alert.addAction(UIAlertAction(title: action, style: .default) { _ in
                continuation.resume(returning: !session.isProfileHidden)
            })
            presenter.present(alert, animated: true)
        }
        #endif
    }

    private func makeContext(_ webExtension: WKWebExtension, identifier: String,
                             optionalAccess: WebExtensionOptionalAccess) -> (WKWebExtensionContext, [String: ExtensionShortcut]) {
        let context = WKWebExtensionContext(for: webExtension)
        context.uniqueIdentifier = identifier
        context.hasAccessToPrivateData = false
        var suggestions = [String: ExtensionShortcut]()
        for command in context.commands {
            if let suggestion = ExtensionShortcut(key: command.activationKey, modifiers: command.modifierFlags) {
                suggestions[command.id] = suggestion
            }
            applyShortcut(shortcut(for: command, in: context), to: command)
        }
        // The user picked this extension, so it gets what its manifest asks for, as when installing in a browser.
        for permission in webExtension.requestedPermissions.union(webExtension.optionalPermissions) {
            if !webExtension.requestedPermissions.contains(permission), isAllowed(permission.rawValue, in: context) { continue }
            context.setPermissionStatus(isAllowed(permission.rawValue, in: context) ? .grantedExplicitly : .deniedExplicitly, for: permission)
        }
        for pattern in webExtension.allRequestedMatchPatterns {
            context.setPermissionStatus(isAllowed(pattern.string, in: context) ? .grantedExplicitly : .deniedExplicitly, for: pattern)
        }
        for (name, expiry) in optionalAccess.permissions where expiry > .now && isAllowed(name, in: context) {
            let permission = WKWebExtension.Permission(rawValue: name)
            if webExtension.optionalPermissions.contains(permission), !webExtension.requestedPermissions.contains(permission) {
                context.setPermissionStatus(.grantedExplicitly, for: permission, expirationDate: expiry)
            }
        }
        for (name, expiry) in optionalAccess.hosts where expiry > .now && isAllowed(name, in: context) {
            if let pattern = try? WKWebExtension.MatchPattern(string: name),
               webExtension.optionalPermissionMatchPatterns.contains(where: { $0.matches(pattern) }),
               !webExtension.allRequestedMatchPatterns.contains(pattern) {
                context.setPermissionStatus(.grantedExplicitly, for: pattern, expirationDate: expiry)
            }
        }
        for name in denied[context.uniqueIdentifier] ?? [] {
            if let pattern = try? WKWebExtension.MatchPattern(string: name) {
                context.setPermissionStatus(.deniedExplicitly, for: pattern)
            }
        }
        return (context, suggestions)
    }

    @discardableResult
    private func load(_ webExtension: WKWebExtension, from url: URL, selection: WebExtensionUpdateSlot.Selection? = nil,
                      commit: () throws -> Void = {}) throws -> WKWebExtensionContext {
        let identifier = url.deletingPathExtension().lastPathComponent
        let (context, suggestions) = makeContext(webExtension, identifier: identifier, optionalAccess: selection?.optionalAccess ?? .init())
        if let baseURL = selection?.baseURL, baseURL.scheme == "webkit-extension",
           UUID(uuidString: baseURL.host ?? "") != nil {
            context.baseURL = baseURL
        }
        if !disabled.contains(context.uniqueIdentifier) { try controller.load(context) }
        do {
            try commit()
        } catch {
            if context.isLoaded {
                do { try controller.unload(context) }
                catch { session?.log("ERWEITERUNG konnte nach Installationsfehler nicht entladen werden: \(error)") }
            }
            throw error
        }
        packages[identifier] = url
        suggestedShortcuts[identifier] = suggestions
        installed.append(context)
        pruneShortcuts(for: context)
        session?.log("ERWEITERUNG geladen: \(Self.name(of: context)) \(webExtension.version ?? "")")
        return context
    }

    static func name(of context: WKWebExtensionContext) -> String {
        context.webExtension.displayName ?? context.uniqueIdentifier
    }

    static func title(of command: WKWebExtension.Command) -> String {
        command.title.isEmpty ? L("Erweiterung öffnen", "Open extension") : command.title
    }

    func run(_ command: WKWebExtension.Command, in context: WKWebExtensionContext, for tab: Browser) {
        guard let session, session.current === tab, !session.isProfileHidden, !tab.isPrivate, !tab.isTemporaryPopup,
              context.isLoaded, active.contains(where: { $0 === context }), command.webExtensionContext === context else { return }
        context.performCommand(command)
    }

    // MARK: WKWebExtensionControllerDelegate

    func webExtensionController(_ controller: WKWebExtensionController, openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        profile.openWindows
    }

    func webExtensionController(_ controller: WKWebExtensionController, focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        session
    }

    func webExtensionController(_ controller: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for extensionContext: WKWebExtensionContext) async throws -> (any WKWebExtensionTab)? {
        guard let session else { return nil }
        guard let url = configuration.url else {
            session.newTab()
            return session.current
        }
        return session.openInNewTab(url, inBackground: !configuration.shouldBeActive, isPrivate: false)
    }

    func webExtensionController(_ controller: WKWebExtensionController, openOptionsPageFor extensionContext: WKWebExtensionContext) async throws {
        guard let url = extensionContext.optionsPageURL else { return }
        session?.openInNewTab(url, isPrivate: false)
    }

    // Optional permissions are requested when an extension needs them.
    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissions permissions: Set<WKWebExtension.Permission>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext) async -> (Set<WKWebExtension.Permission>, Date?) {
        return (await approve(permissions.map(\.rawValue), in: tab, for: extensionContext) ? permissions : [], nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext) async -> (Set<URL>, Date?) {
        let eligible = urls.filter { url in
            !extensionContext.deniedPermissionMatchPatterns.keys.contains { $0.matches(url) }
        }
        let locations = eligible.map { url in
            var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
            parts?.user = nil
            parts?.password = nil
            parts?.query = nil
            parts?.fragment = nil
            return parts?.string ?? url.scheme ?? ""
        }
        return (await approve(locations, in: tab, for: extensionContext) ? eligible : [], nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext) async -> (Set<WKWebExtension.MatchPattern>, Date?) {
        return (await approve(matchPatterns.map(\.string), in: tab, for: extensionContext) ? matchPatterns : [], nil)
    }

    private func approve(_ grants: [String], in requestedTab: (any WKWebExtensionTab)?,
                         for context: WKWebExtensionContext) async -> Bool {
        guard updatingExtension != context.uniqueIdentifier, !grants.isEmpty, context.isLoaded,
              grants.allSatisfy({ isAllowed($0, in: context) }) else { return false }
        let name = Self.name(of: context)
        let candidate = requestedTab != nil ? requestedTab as? Browser : session?.current
        #if os(macOS)
        guard let tab = candidate, let window = tab.session.nativeWindow else { return false }
        #else
        guard let tab = candidate, let window = tab.webView?.window else { return false }
        #endif
        let revision = tab.navigationRevision
        func isCurrent() -> Bool {
            #if os(macOS)
            let activeWindow = tab.session.nativeWindow === window && window.isKeyWindow
            #else
            let activeWindow = tab.webView?.window === window && window.windowScene?.activationState == .foregroundActive
            #endif
            return tab.session.profile === profile && activeWindow
                && tab.session.current === tab && !tab.isPrivate && !tab.isTemporaryPopup
                && !tab.session.isProfileHidden && tab.navigationRevision == revision
        }
        guard isCurrent() else { return false }
        let approved = await confirmPermission(title: L("\(name) fragt Zugriff an", "\(name) requests access"),
                                               grants: grants, destinationProfile: profile.displayName,
                                               action: L("Erlauben", "Allow"), window: window)
        guard isCurrent() else { return false }
        return approved && context.isLoaded && updatingExtension != context.uniqueIdentifier &&
            grants.allSatisfy { isAllowed($0, in: context) }
    }

    /// The extension's popup (its toolbar page), as a popover on the Mac and iPad and a sheet on the iPhone.
    func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext) async throws {
        guard let session, !session.isProfileHidden, let tab = session.current, !tab.isPrivate, !tab.isTemporaryPopup,
              action.associatedTab == nil || action.associatedTab === tab else { return }
        #if os(macOS)
        guard let popup = action.popupPopover, let window = tab.webView?.window,
              window.isKeyWindow, let view = window.contentView else { return }
        let anchor = CGRect(x: view.bounds.maxX - 60, y: view.isFlipped ? 0 : view.bounds.maxY, width: 1, height: 1)
        popup.show(relativeTo: anchor, of: view, preferredEdge: .maxY)
        #else
        guard let window = tab.webView?.window,
              window.windowScene?.activationState == .foregroundActive,
              let popup = action.popupViewController, var top = window.rootViewController else { return }
        while let shown = top.presentedViewController { top = shown }
        guard top.viewIfLoaded?.window === window, !top.isBeingPresented, !top.isBeingDismissed,
              !(top is UIAlertController) else { return }
        popup.modalPresentationStyle = .popover
        if let anchor = popup.popoverPresentationController {
            anchor.sourceView = top.view
            anchor.sourceRect = CGRect(x: top.view.bounds.maxX - 60, y: top.view.safeAreaInsets.top, width: 1, height: 1)
            anchor.permittedArrowDirections = .up
        }
        top.present(popup, animated: true)
        #endif
    }
}
