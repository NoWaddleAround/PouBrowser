import SwiftUI

#if os(macOS)
struct AdditionalBrowserWindow: View {
    let route: BrowserWindowRoute
    @State private var session: Session?

    var body: some View {
        Group {
            if let session {
                ContentView(session: session)
                    .navigationTitle(session.windowName)
                    .onDisappear {
                        session.save()
                        session.flushLogNow()
                        self.session = nil
                        // SwiftUI can still evaluate the disappearing browser hierarchy in this update.
                        DispatchQueue.main.async {
                            if !BrowserWindowLifecycle.isTerminating { session.closeWindow() }
                        }
                    }
            } else {
                ProgressView()
            }
        }
        .task {
            if session == nil {
                session = Session(profileID: route.profileID, windowID: route.windowID)
            }
        }
    }
}

struct RestoreBrowserWindows: ViewModifier {
    let session: Session
    @Environment(\.openWindow) private var openWindow
    private static var restored = false

    func body(content: Content) -> some View {
        content.task {
            guard !Self.restored else { return }
            Self.restored = true
            guard session.startupMode == .previous else { return }
            let defaults = UserDefaults.standard
            let profiles = NamedBrowserProfile.read(defaults.data(forKey: NamedBrowserProfile.storageKey) ?? Data())
            for route in BrowserWindowRoute.saved(in: defaults, profiles: profiles) {
                let profile = BrowserProfile.profile(route.profileID)
                let tabKey = route.windowID.map { "tabs.window." + $0.uuidString } ?? "tabs"
                guard profile.defaults.array(forKey: tabKey)?.isEmpty == false,
                      !profile.openWindows.contains(where: { $0.windowID == route.windowID }) else { continue }
                openWindow(id: "additional-browser", value: route)
            }
        }
    }
}

final class BrowserWindowLifecycle: NSObject, NSApplicationDelegate {
    static var isTerminating = false
    private var confirmsTermination = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if confirmsTermination { return .terminateCancel }
        guard BrowserProfile.hasActiveDownloads else {
            Self.isTerminating = true
            return .terminateNow
        }
        confirmsTermination = true
        defer { confirmsTermination = false }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("Downloads laufen noch", "Downloads Are Still Running")
        alert.informativeText = L("Beim Beenden werden laufende Downloads abgebrochen.",
                                  "Quitting cancels downloads in progress.")
        alert.addButton(withTitle: L("Weiterladen", "Keep Downloading"))
        let quit = alert.addButton(withTitle: L("PouBrowser beenden", "Quit PouBrowser"))
        quit.keyEquivalent = ""
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        Self.isTerminating = true
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        Self.isTerminating = true
        BrowserProfile.flushPendingSaves()
    }
}

struct BrowserWindowAnchor: NSViewRepresentable {
    let session: Session
    let handleTextKey: (NSEvent) -> Bool

    func makeNSView(context: Context) -> NSView {
        let anchor = Anchor(session: session)
        anchor.handleTextKey = handleTextKey
        return anchor
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? Anchor)?.handleTextKey = handleTextKey
    }

    private final class Anchor: NSView {
        private static weak var keyBrowserSession: Session?
        private weak var session: Session?
        private var focusObserver: NSObjectProtocol?
        private var closeObserver: NSObjectProtocol?
        private var shortcutMonitor: Any?
        var handleTextKey: ((NSEvent) -> Bool)?

        init(session: Session) {
            self.session = session
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
            if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
            if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
            focusObserver = nil
            closeObserver = nil
            shortcutMonitor = nil
            guard let window else { return }
            session?.nativeWindow = window
            if let session, session.profile.id != nil || session.windowID != nil {
                let route = BrowserWindowRoute(profileID: session.profile.id, windowID: session.windowID)
                route.recordOpen(in: .standard)
                closeObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.willCloseNotification, object: window, queue: .main
                ) { _ in
                    MainActor.assumeIsolated {
                        if !BrowserWindowLifecycle.isTerminating { route.recordClose(in: .standard) }
                    }
                }
            }
            if window.isKeyWindow, let session { Self.focus(session) }
            shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak session] event in
                let handled = MainActor.assumeIsolated {
                    guard let session, let window = self?.window, event.window === window else { return false }
                    if self?.handleTextKey?(event) == true { return true }
                    if session.extensions.performShortcut(event, in: session) { return true }
                    // Use the key window’s session. The menu target can still point at a closed window.
                    guard !event.isARepeat, !event.modifierFlags.isDisjoint(with: [.command, .control]),
                          window.isKeyWindow, NSApp.isActive, NSApp.modalWindow == nil, window.attachedSheet == nil,
                          session.profile.focusedWindow === session, !session.isProfileHidden, session.glance == nil,
                          let tab = session.current, !tab.isTemporaryPopup, let view = tab.webView, view.window === window,
                          let responder = window.firstResponder as? NSView, responder === view || responder.isDescendant(of: view),
                          let command = BrowserMenuShortcut.tabCommand(for: event.charactersIgnoringModifiers,
                                                                       modifiers: event.modifierFlags, in: NSApp.mainMenu),
                          UserDefaults.standard.dictionary(forKey: "NSUserKeyEquivalents")?.isEmpty != false
                    else { return false }
                    switch command {
                    case .number(let number):
                        let index = number == 9 ? session.tabs.count - 1 : number - 1
                        guard session.tabs.indices.contains(index) else { return false }
                        session.select(session.tabs[index])
                    case .adjacent(let offset):
                        session.selectAdjacentTab(by: offset)
                    }
                    return true
                }
                return handled ? nil : event
            }
            focusObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
            ) { [weak session] _ in
                MainActor.assumeIsolated {
                    if let session { Self.focus(session) }
                }
            }
        }

        private static func focus(_ session: Session) {
            if let previous = keyBrowserSession, previous !== session { previous.endPasswordInteraction() }
            keyBrowserSession = session
            session.profile.focus(session)
        }

        deinit {
            if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
            if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
            if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
        }
    }
}
#endif

#if os(iOS)
/// iOS uses one scene. Each profile keeps its own session when another profile is shown in that scene.
struct MobileBrowserWindow: View {
    private static let selectionKey = "activeBrowserProfile"
    @State private var session: Session?
    @State private var sessions = [UUID?: Session]()

    var body: some View {
        Group {
            if let session {
                ContentView(session: session, selectProfile: switchProfile)
                    .id(ObjectIdentifier(session))
            } else {
                ProgressView()
            }
        }
        .task { _ = activeSession() }
        .onOpenURL { activeSession().openExternal($0) }
    }

    private func activeSession() -> Session {
        if let session { return session }
        let defaults = UserDefaults.standard
        let profiles = NamedBrowserProfile.read(defaults.data(forKey: NamedBrowserProfile.storageKey) ?? Data())
        let id = NamedBrowserProfile.restoredSelection(defaults.string(forKey: Self.selectionKey), in: profiles)
        let first = Session(profileID: id)
        sessions[id] = first
        session = first
        return first
    }

    private func switchProfile(_ id: UUID?) {
        guard let session, session.profile.id != id else { return }
        session.setProfileHidden(true)
        let next = sessions[id] ?? Session(profileID: id)
        sessions[id] = next
        next.setProfileHidden(false)
        next.current.activate()
        UserDefaults.standard.set(id?.uuidString, forKey: Self.selectionKey)
        self.session = next
    }
}
#endif

struct BrowserProfilesView: View {
    let selectedID: UUID?
    let choose: (UUID?) -> Void

    #if os(macOS)
    @Environment(\.dismiss) private var dismiss
    #endif
    @AppStorage(NamedBrowserProfile.storageKey) private var data = Data()
    @State private var name = ""

    private var profiles: [NamedBrowserProfile] { NamedBrowserProfile.read(data) }
    private var availableName: String? { NamedBrowserProfile.availableName(name, in: profiles) }

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Browserprofile", "Browser Profiles")).font(.headline)
            List { profileRows }.frame(minHeight: 140)
            HStack { creationFields }
            Button(L("Fertig", "Done")) { dismiss() }
        }
        .padding()
        .frame(width: 440)
        #else
        Form {
            Section { profileRows }
            Section(L("Neues Profil", "New Profile")) { creationFields }
        }
        .navigationTitle(L("Browserprofile", "Browser Profiles"))
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    @ViewBuilder private var profileRows: some View {
        profileButton(L("Standardprofil", "Default Profile"), id: nil)
        ForEach(profiles) { profile in profileButton(profile.name, id: profile.id) }
    }

    @ViewBuilder private var creationFields: some View {
        TextField(L("Name für neues Profil", "Name for a new profile"), text: $name).onSubmit(create)
        Button(L("Erstellen", "Create"), action: create).disabled(availableName == nil)
    }

    private func profileButton(_ title: String, id: UUID?) -> some View {
        Button { open(id) } label: {
            HStack {
                Text(title)
                Spacer()
                if id == selectedID { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(id == selectedID ? .isSelected : [])
    }

    private func create() {
        guard let availableName else { return }
        let profile = NamedBrowserProfile(id: UUID(), name: availableName)
        guard let encoded = try? JSONEncoder().encode(profiles + [profile]) else { return }
        data = encoded
        open(profile.id)
    }

    private func open(_ id: UUID?) {
        choose(id)
        #if os(macOS)
        dismiss()
        #endif
    }
}

extension BrowserProfile {
    var displayName: String {
        let profiles = NamedBrowserProfile.read(UserDefaults.standard.data(forKey: NamedBrowserProfile.storageKey) ?? Data())
        return profiles.first { $0.id == id }?.name ?? L("Standardprofil", "Default Profile")
    }
}

extension Session {
    var profileName: String { profile.displayName }

    #if os(macOS)
    var windowName: String {
        if let windowID, let index = windowNumber ?? profile.windowIndex(for: windowID) {
            return "\(profileName) · \(L("Fenster", "Window")) \(index + 1)"
        }
        return profileName
    }
    #endif
}
