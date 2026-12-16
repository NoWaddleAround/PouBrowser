import Foundation

@main struct TestMacPageFailure {
    static func main() {
        func reason(_ code: Int, domain: String = NSURLErrorDomain) -> MacPageFailure.Reason? {
            MacPageFailure.Reason(NSError(domain: domain, code: code))
        }

        assert(reason(NSURLErrorNotConnectedToInternet) == .offline)
        assert(reason(NSURLErrorNetworkConnectionLost) == .offline)
        assert(reason(NSURLErrorCannotFindHost) == .hostNotFound)
        assert(reason(NSURLErrorDNSLookupFailed) == .hostNotFound)
        assert(reason(NSURLErrorTimedOut) == .timeout)
        assert(reason(NSURLErrorServerCertificateUntrusted) == .certificate)
        assert(reason(NSURLErrorSecureConnectionFailed) == .certificate)
        assert(reason(NSURLErrorCancelled) == nil)
        assert(reason(NSURLErrorTimedOut, domain: "WebKitErrorDomain") == nil)

        let url = URL(string: "https://example.test/")!
        assert(MacPageFailure(reason: .offline, url: url, userMethod: "GET").retryOnReconnect)
        assert(!MacPageFailure(reason: .offline, url: url, userMethod: "POST").retryOnReconnect)
        assert(!MacPageFailure(reason: .offline, url: url, userMethod: nil).retryOnReconnect)
        assert(!MacPageFailure(reason: .certificate, url: url, userMethod: "GET").retryOnReconnect)
        print("Mac page failure classification and retry policy passed")
    }
}
