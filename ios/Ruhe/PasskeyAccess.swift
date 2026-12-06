import AuthenticationServices
import SwiftUI

struct PasskeyAccessSection: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var manager = ASAuthorizationWebBrowserPublicKeyCredentialManager()
    @State private var state: ASAuthorizationWebBrowserPublicKeyCredentialManager.AuthorizationState?
    @State private var requesting = false

    var body: some View {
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
