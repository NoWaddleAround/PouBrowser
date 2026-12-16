#if os(macOS)
import AppKit
import SwiftUI

struct MacBrowserSettings: View {
    enum Pane { case general, privacy, websites, extensions }

    @Bindable var session: Session
    @Environment(\.scenePhase) private var scenePhase
    @State private var search = ""
    @State private var isDefaultBrowser = false
    @State private var changingDefaultBrowser = false
    @State private var defaultBrowserError: String?
    @State private var confirmsWebsiteDataClear = false
    @State private var clearTarget: ObjectIdentifier?
    @State private var clearedProfile: ObjectIdentifier?

    private let webSchemes = ["https", "http"]

    private var destinations: [(String, Pane)] {
        [
            (L("Standardbrowser, Startseite, Startadresse, Suchmaschine, Tabs in der Seitenleiste, Tab-Vorschauen, Symbolleiste automatisch ausblenden, Lesezeichenleiste anzeigen, Schnellzugriffe auf der Startseite anzeigen, Websites abdunkeln, YouTube-Videos automatisch starten, Bild-in-Bild",
               "Default browser, Start page, Startup address, Search engine, Tabs in the sidebar, Tab previews, Automatically hide the toolbar, Show the bookmarks bar, Show shortcuts on the start page, Darken websites, Start YouTube videos automatically, Picture in Picture"), .general),
            (L("Datenschutz, Tracking-Schutz, Nur HTTPS, Cookie-Banner ablehnen, Filterlisten aktualisieren, Passkeys, Website-Daten und Cache löschen",
               "Privacy, Tracking protection, HTTPS only, Reject cookie banners, Update filter lists, Passkeys, Clear website data and cache"), .privacy),
            (L("Websites, Website-Berechtigungen, Popups, JavaScript, Ausnahmen und Sperrliste",
               "Websites, site permissions, popups, JavaScript, exceptions and block list"), .websites),
            (L("Erweiterungen, Import, Berechtigungen", "Extensions, import, permissions"), .extensions),
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField(L("Einstellungen suchen", "Search Settings"), text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(12)
            if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                panes
            } else {
                let results = destinations.filter { $0.0.localizedStandardContains(search.trimmingCharacters(in: .whitespacesAndNewlines)) }
                if results.isEmpty {
                    ContentUnavailableView.search(text: search)
                } else {
                    List(results, id: \.1) { title, pane in
                        Button(title) {
                            session.settingsPane = pane
                            search = ""
                        }
                    }
                }
            }
        }
        .frame(width: 620, height: 515)
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { refreshDefaultBrowser() }
        }
        .alert(L("Website-Daten und Cache löschen?", "Clear Website Data and Cache?"),
               isPresented: $confirmsWebsiteDataClear, presenting: session) { target in
            Button(L("Löschen", "Clear"), role: .destructive) {
                guard clearTarget == ObjectIdentifier(target), target === session, canClearWebsiteData else { return }
                clearedProfile = nil
                Task {
                    guard !target.isProfileHidden, target.current?.isPrivate == false,
                          target.current?.isTemporaryPopup == false else { return }
                    await target.profile.websiteData.clear()
                    clearedProfile = ObjectIdentifier(target.profile)
                }
            }
            Button(L("Abbrechen", "Cancel"), role: .cancel) {}
        } message: { target in
            Text(L("Cookies, Website-Speicher und Cache von „\(target.profileName)“ werden gelöscht. Websites können dich abmelden.",
                   "Cookies, website storage, and cache for “\(target.profileName)” will be cleared. Websites may sign you out."))
        }
    }

    private var panes: some View {
        TabView(selection: $session.settingsPane) {
            Tab(L("Allgemein", "General"), systemImage: "gearshape", value: .general) { general }
            Tab(L("Datenschutz", "Privacy"), systemImage: "hand.raised", value: .privacy) { privacy }
            Tab(L("Websites", "Websites"), systemImage: "globe", value: .websites) {
                SiteListsView(session: session, inSettings: true)
            }
            Tab(L("Erweiterungen", "Extensions"), systemImage: "puzzlepiece.extension", value: .extensions) { ExtensionManagementView(session: session) }
        }
    }

    private var general: some View {
        Form {
            Section(L("Standardbrowser", "Default Browser")) {
                if isDefaultBrowser {
                    Label(L("PouBrowser ist dein Standardbrowser", "PouBrowser is your default browser"), systemImage: "checkmark.circle")
                } else {
                    Button(L("Als Standardbrowser festlegen …", "Set as Default Browser …")) {
                        changingDefaultBrowser = true
                        Task { await makeDefaultBrowser() }
                    }
                    .disabled(changingDefaultBrowser)
                }
                if let defaultBrowserError {
                    Text(defaultBrowserError).foregroundStyle(.secondary)
                }
            }
            Section(L("Beim Start", "On Startup")) {
                Picker(L("PouBrowser öffnen mit", "Open PouBrowser with"), selection: $session.startupMode) {
                    Text(L("Vorherigen Tabs", "Previous tabs")).tag(Session.StartupMode.previous)
                    Text(L("Der Startseite", "The start page")).tag(Session.StartupMode.startPage)
                    Text(L("Einer Website", "A website")).tag(Session.StartupMode.address)
                }
                if session.startupMode == .address {
                    TextField(L("Startadresse", "Startup Address"), text: $session.startupAddress, prompt: Text("https://example.com"))
                    if !session.startupAddress.isEmpty, BrowserLink.address(session.startupAddress) == nil {
                        Text(L("Gib eine gültige Webadresse ein.", "Enter a valid web address.")).foregroundStyle(.secondary)
                    }
                }
            }
            Section(L("Suche", "Search")) {
                SearchEngineSettings(profile: session.profile)
                    .id(ObjectIdentifier(session.profile))
            }
            Section(L("Darstellung", "Appearance")) {
                Toggle(L("Tabs in der Seitenleiste", "Tabs in the sidebar"), isOn: $session.verticalTabs)
                Toggle(L("Tab-Vorschauen beim Überfahren", "Preview tabs on hover"), isOn: Bindable(session.profile).showsTabPreviews)
                Toggle(L("Angepinnte Tabs auf ihre Domain begrenzen", "Keep pinned tabs on their domain"), isOn: $session.pinsStayOnDomain)
                Toggle(L("Symbolleiste automatisch ausblenden", "Automatically hide the toolbar"), isOn: $session.compact)
                Toggle(L("Lesezeichenleiste anzeigen", "Show the bookmarks bar"), isOn: $session.showsBookmarksBar)
                Toggle(L("Schnellzugriffe auf der Startseite anzeigen", "Show shortcuts on the start page"),
                       isOn: Bindable(session.library).showsStartPageShortcuts)
                Toggle(L("Websites abdunkeln", "Darken websites"), isOn: $session.darkPages)
            }
            Section(L("Wiedergabe", "Playback")) {
                Toggle(L("YouTube-Videos automatisch starten", "Start YouTube videos automatically"), isOn: $session.youtubeAutoplay)
                Toggle(L("Bild-in-Bild in PouBrowser anbieten", "Offer Picture in Picture in PouBrowser"), isOn: $session.floatsVideo)
            }
        }
        .formStyle(.grouped)
    }

    private func handles(_ scheme: String) -> Bool {
        guard let link = URL(string: "\(scheme)://example.com"),
              let application = NSWorkspace.shared.urlForApplication(toOpen: link) else { return false }
        return application.resolvingSymlinksInPath() == Bundle.main.bundleURL.resolvingSymlinksInPath()
    }

    private func refreshDefaultBrowser() {
        isDefaultBrowser = webSchemes.allSatisfy(handles)
        if isDefaultBrowser { defaultBrowserError = nil }
    }

    private func makeDefaultBrowser() async {
        defer { changingDefaultBrowser = false; refreshDefaultBrowser() }
        defaultBrowserError = nil
        do {
            for scheme in webSchemes where !handles(scheme) {
                try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme)
            }
        } catch {
            defaultBrowserError = error.localizedDescription
        }
    }

    private var privacy: some View {
        Form {
            Section(L("Website-Schutz", "Website protection")) {
                Toggle(L("Nur HTTPS", "HTTPS only"), isOn: $session.httpsOnly)
                Toggle(L("Cookie-Banner ablehnen", "Reject cookie banners"), isOn: $session.rejectsCookies)
                Button(L("Website-Ausnahmen bearbeiten …", "Manage website exceptions …")) { session.settingsPane = .websites }
            }
            Section(L("Tracking-Schutz für \(session.profileName)", "Tracking Protection for \(session.profileName)")) {
                Picker(L("Schutzstufe", "Protection Level"), selection: Binding(
                    get: { session.profile.trackingProtection },
                    set: { if canChangeProfilePrivacy { session.profile.trackingProtection = $0 } }
                )) {
                    Text(L("Nur WebKit-Schutz", "WebKit Protection Only")).tag(TrackingProtection.system)
                    Text(L("Einfach", "Basic")).tag(TrackingProtection.basic)
                    Text(L("Ausgewogen", "Balanced")).tag(TrackingProtection.balanced)
                    Text(L("Streng", "Strict")).tag(TrackingProtection.strict)
                }
                .disabled(!canChangeProfilePrivacy)
                Text(L("Einfach aktiviert die Filterlisten. Ausgewogen blockiert zusätzlich Drittanbieter-Cookies. Streng blockiert auch Drittanbieter-Skripte und kann Websites beeinträchtigen. Änderungen wirken beim nächsten Laden.",
                       "Basic enables the filter lists. Balanced also blocks third-party cookies. Strict also blocks third-party scripts and can affect websites. Changes apply on the next load."))
                    .foregroundStyle(.secondary)
            }
            Section(L("Website-Daten", "Website Data")) {
                Button(L("Website-Daten und Cache löschen …", "Clear Website Data and Cache …"), role: .destructive) {
                    clearTarget = ObjectIdentifier(session)
                    confirmsWebsiteDataClear = true
                }
                .disabled(!canClearWebsiteData)
                if session.profile.websiteData.isClearing {
                    ProgressView(L("Website-Daten werden gelöscht …", "Clearing website data …"))
                } else if clearedProfile == ObjectIdentifier(session.profile), canClearWebsiteData {
                    Text(L("Website-Daten und Cache gelöscht.", "Website data and cache cleared."))
                        .foregroundStyle(.secondary)
                }
            }
            PasskeyAccessSection()
            Section(L("Filterlisten", "Filter Lists")) {
                Text(session.blocker.status).foregroundStyle(.secondary)
                Button(L("Filterlisten aktualisieren", "Update Filter Lists")) { Task { await session.blocker.update() } }
                    .disabled(session.blocker.isUpdating)
            }
        }
        .formStyle(.grouped)
    }

    private var canChangeProfilePrivacy: Bool {
        !session.isProfileHidden && session.current?.isPrivate == false && session.current?.isTemporaryPopup == false
    }

    private var canClearWebsiteData: Bool { canChangeProfilePrivacy && !session.profile.websiteData.isClearing }
}
#endif
