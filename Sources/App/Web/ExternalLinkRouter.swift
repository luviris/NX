import UIKit

/// Shared handling for user-opened HTTP(S) links in both timeline engines.
enum ExternalLinkRouter {
    static func isWebURL(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        return (scheme == "https" || scheme == "http") &&
            url.host?.isEmpty == false && url.user == nil && url.password == nil
    }

    static func isXHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "x.com" || host == "twitter.com" ||
            host.hasSuffix(".x.com") || host.hasSuffix(".twitter.com")
    }

    static func firstWebURL(in text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
           let url = URL(string: trimmed), isWebURL(url) {
            return url
        }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        return detector.matches(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed))
            .lazy.compactMap(\.url).first(where: isWebURL)
    }

    @MainActor
    static func open(
        _ url: URL,
        title: String = "",
        useShieldBrowser: Bool,
        presentShield: (ExternalBrowserRequest) -> Void
    ) {
        guard isWebURL(url) else { return }
        if useShieldBrowser {
            presentShield(ExternalBrowserRequest(url: url, title: title.isEmpty ? (url.host ?? "网页") : title))
        } else {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
    }
}
