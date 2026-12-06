import CryptoKit
import Security
import SwiftUI

struct SiteConnectionDetails: Identifiable {
    enum Status {
        case http, https, mixed, unconfirmed, certificateError

        var title: String {
            switch self {
            case .http: L("Unverschlüsselte Verbindung (HTTP)", "Unencrypted connection (HTTP)")
            case .https: L("Verschlüsselte Verbindung (HTTPS)", "Encrypted connection (HTTPS)")
            case .mixed: L("HTTPS mit möglicherweise unverschlüsselten Inhalten", "HTTPS with potentially unencrypted content")
            case .unconfirmed: L("Verbindung nicht bestätigt", "Connection unconfirmed")
            case .certificateError: L("Sichere Verbindung fehlgeschlagen", "Secure connection failed")
            }
        }

        var symbol: String {
            switch self {
            case .http, .mixed: "lock.slash"
            case .https: "lock"
            case .unconfirmed: "globe"
            case .certificateError: "exclamationmark.lock"
            }
        }
    }

    struct Certificate {
        let subject: String
        let issuer: String
        let validFrom: Date?
        let validUntil: Date?
        let fingerprint: String

        init?(trust: SecTrust?) {
            guard let trust, let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first
            else { return nil }
            subject = WebsiteOrigin.certificateLabel(SecCertificateCopySubjectSummary(leaf) as String?)
            issuer = chain.dropFirst().first.map { WebsiteOrigin.certificateLabel(SecCertificateCopySubjectSummary($0) as String?) } ?? ""
            validFrom = SecCertificateCopyNotValidBeforeDate(leaf) as Date?
            validUntil = SecCertificateCopyNotValidAfterDate(leaf) as Date?
            fingerprint = SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
                .map { String(format: "%02X", $0) }.joined(separator: ":")
        }
    }

    let id = UUID()
    let origin: WebsiteOrigin
    let status: Status
    var certificate: Certificate?
}

struct SiteConnectionView: View {
    let connection: SiteConnectionDetails
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L("Verbindungsdetails", "Connection Details")).font(.headline)
                    Spacer()
                    Button(L("Fertig", "Done")) { dismiss() }
                }
                Text(connection.origin.address).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                Label(connection.status.title, systemImage: connection.status.symbol)
                    .foregroundStyle(connection.status == .https ? Color.primary : Color.secondary)
                if let certificate = connection.certificate {
                    Divider()
                    Text(L("Serverzertifikat", "Server Certificate")).font(.headline)
                    value(L("Ausgestellt für", "Issued to"), certificate.subject)
                    value(L("Ausgestellt von", "Issued by"), certificate.issuer)
                    value(L("Gültig ab", "Valid from"), certificate.validFrom?.formatted(date: .abbreviated, time: .shortened) ?? "")
                    value(L("Gültig bis", "Valid until"), certificate.validUntil?.formatted(date: .abbreviated, time: .shortened) ?? "")
                    value(L("SHA-256-Fingerabdruck", "SHA-256 fingerprint"), certificate.fingerprint)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        #if os(macOS)
        .frame(width: 350, height: connection.certificate == nil ? 150 : 390)
        #endif
    }

    @ViewBuilder private func value(_ label: String, _ text: String) -> some View {
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(text).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
