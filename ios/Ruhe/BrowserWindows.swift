import SwiftUI

#if os(macOS)
struct BrowserWindowRoute: Codable, Hashable {
    let profileID: UUID?
    let windowID: UUID?

    static func newWindow(in profileID: UUID?) -> Self {
        Self(profileID: profileID, windowID: UUID())
    }
}

struct AdditionalBrowserWindow: View {
    let route: BrowserWindowRoute
    @State private var session: Session?

    var body: some View {
        Group {
            if let session {
                ContentView(session: session)
                    .navigationTitle(session.windowName)
                    .onDisappear {
                        session.closeWindow()
                        self.session = nil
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

struct BrowserWindowAnchor: NSViewRepresentable {
    let session: Session

    func makeNSView(context: Context) -> NSView { Anchor(session: session) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Anchor: NSView {
        private static weak var keyBrowserSession: Session?
        private weak var session: Session?
        private var focusObserver: NSObjectProtocol?
        private var shortcutMonitor: Any?

        init(session: Session) {
            self.session = session
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
            if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
            focusObserver = nil
            shortcutMonitor = nil
            session?.nativeWindow = window
            guard let window else { return }
            if window.isKeyWindow, let session { Self.focus(session) }
            shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak session] event in
                let handled = MainActor.assumeIsolated {
                    guard let session, event.window === session.nativeWindow else { return false }
                    return session.extensions.performShortcut(event, in: session)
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
        if let windowID, let index = profile.openWindows.firstIndex(where: { $0.windowID == windowID }) {
            return "\(profileName) · \(L("Fenster", "Window")) \(index + 1)"
        }
        return profileName
    }
    #endif
}
