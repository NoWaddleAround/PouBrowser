#if os(macOS)
import Foundation

struct MacPageFailure: Equatable {
    enum Reason: Equatable {
        case offline, hostNotFound, timeout, certificate, crashed

        init?(_ error: NSError) {
            guard error.domain == NSURLErrorDomain else { return nil }
            switch error.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
                self = .offline
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
                self = .hostNotFound
            case NSURLErrorTimedOut:
                self = .timeout
            case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate,
                 NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid,
                 NSURLErrorSecureConnectionFailed:
                self = .certificate
            default:
                return nil
            }
        }
    }

    let id = UUID()
    let reason: Reason
    let url: URL
    let userMethod: String?
    var replacesCommittedPage = false

    var retryOnReconnect: Bool { reason == .offline && userMethod?.uppercased() == "GET" }
}
#endif
