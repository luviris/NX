import Foundation

/// X starts these flows inside the current document. Select the iPad Safari
/// profile on the menu or first route, before the flow loads its form.
struct XWebUserAgent {
    static let siteHosts: Set<String> = [
        "x.com", "www.x.com", "m.x.com", "mobile.x.com",
        "twitter.com", "www.twitter.com", "m.twitter.com", "mobile.twitter.com"
    ]

    private let standard: String
    private let desktop: String
    private var archiveHost: String?

    init(systemVersion: String, isPad: Bool) {
        let os = systemVersion.replacingOccurrences(of: ".", with: "_")
        let mac = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(systemVersion) Safari/605.1.15"
        desktop = mac
        standard = isPad ? mac : "Mozilla/5.0 (iPhone; CPU iPhone OS \(os) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(systemVersion) Mobile/15E148 Safari/604.1"
    }

    mutating func value(for url: URL) -> String {
        let previousArchiveHost = archiveHost
        archiveHost = nil
        guard url.scheme == "https", (url.port ?? 443) == 443, let host = url.host?.lowercased(),
              Self.siteHosts.contains(host) else { return standard }
        switch url.path {
        case "/settings/languages", "/i/flow/uls_content_and_app_language_selector",
             "/i/flow/setup_profile":
            return desktop
        case "/settings/download_your_data":
            archiveHost = host
            return desktop
        case "/i/flow/verify_account_ownership" where previousArchiveHost == host:
            // Keep repeated URL observations stable without affecting verification
            // reached from login, another account flow, or a different site.
            archiveHost = host
            return desktop
        default:
            return standard
        }
    }
}
