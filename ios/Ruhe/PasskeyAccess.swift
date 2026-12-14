import AuthenticationServices
#if os(macOS)
import Security
#endif
import SwiftUI

struct PasskeyAccessSection: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var manager = ASAuthorizationWebBrowserPublicKeyCredentialManager()
    @State private var state: ASAuthorizationWebBrowserPublicKeyCredentialManager.AuthorizationState?
    @State private var requesting = false

    #if os(macOS)
    private static let hasBrowserEntitlement: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let entitlement = "com.apple.developer.web-browser.public-key-credential" as CFString
        return SecTaskCopyValueForEntitlement(task, entitlement, nil) as? Bool == true
    }()
    #endif

    var body: some View {
        #if os(macOS)
        if !Self.hasBrowserEntitlement {
            Section(L("Passkeys", "Passkeys")) {
                LabeledContent(L("Zugriff auf Passkeys", "Passkey access"), value: L("Nicht verfügbar", "Unavailable"))
                Text(L("Für Passkeys auf Websites fehlt PouBrowser die Freigabe von Apple.",
                       "PouBrowser needs approval from Apple to use passkeys on websites."))
                    .foregroundStyle(.secondary)
            }
        } else {
            accessSection
        }
        #else
        accessSection
        #endif
    }

    private var accessSection: some View {
        Section(L("Passkeys", "Passkeys")) {
            if let state {
                LabeledContent(L("Zugriff auf Passkeys", "Passkey access"), value: status(state))
                if state == .notDetermined {
                    Button(L("Zugriff anfragen …", "Request access …"), action: requestAccess)
                        .disabled(requesting)
                }
            }
            Text(L("Das System und dein gewählter Anbieter verwalten Passkeys für Websites.",
                   "The system and your selected provider manage passkeys for websites."))
                .foregroundStyle(.secondary)
        }
        .onAppear(perform: refresh)
        .onChange(of: scenePhase) { _, phase in if phase == .active { refresh() } }
    }

    private func status(_ authorization: ASAuthorizationWebBrowserPublicKeyCredentialManager.AuthorizationState) -> String {
        switch authorization {
        case .authorized: L("Erlaubt", "Allowed")
        case .denied: L("Kein Zugriff", "No access")
        case .notDetermined: L("Offen", "Undecided")
        @unknown default: L("Unbekannt", "Unknown")
        }
    }

    private func refresh() {
        state = manager.authorizationStateForPlatformCredentials
    }

    private func requestAccess() {
        refresh()
        guard state == .notDetermined, !requesting else { return }
        requesting = true
        manager.requestAuthorizationForPublicKeyCredentials { authorization in
            Task { @MainActor in
                state = authorization
                requesting = false
            }
        }
    }
}
