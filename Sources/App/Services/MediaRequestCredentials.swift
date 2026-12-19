import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum MediaTransferResponse {
    static func isPlaylist(_ response: URLResponse?) -> Bool {
        let type = response?.mimeType?.lowercased() ?? ""
        return type.contains("mpegurl") || type == "audio/m3u"
    }

    static func validatesFile(_ response: HTTPURLResponse, byteCount: Int64) -> Bool {
        guard byteCount > 0, [200, 206].contains(response.statusCode), !isPlaylist(response) else { return false }
        let type = response.mimeType?.lowercased() ?? ""
        guard !type.hasPrefix("text/"), !type.hasSuffix("/json"), !type.hasSuffix("+json"),
              type != "application/xml", !type.hasSuffix("+xml") else { return false }
        if response.statusCode == 206 {
            let total = response.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last
            return total.flatMap { Int64(String($0).trimmingCharacters(in: .whitespaces)) } == byteCount
        }
        return true
    }
}

/// Cookies from a website data store are never persisted with a transfer.
/// Match the destination, not the page that happened to discover the media.
struct MediaRequestCredentials: Equatable, Sendable {
    private struct Origin: Equatable, Sendable {
        let scheme: String
        let host: String
        let port: Int

        init?(_ url: URL) {
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = url.host?.lowercased(), !host.isEmpty,
                  url.user == nil, url.password == nil else { return nil }
            self.scheme = scheme
            self.host = host
            self.port = url.port ?? (scheme == "https" ? 443 : 80)
        }
    }

    private struct ScopedCookie: Equatable, Sendable {
        let name: String
        let value: String
        let path: String
        let secure: Bool
        let expires: Date?

        init(_ cookie: HTTPCookie) {
            name = cookie.name
            value = cookie.value
            path = cookie.path.hasPrefix("/") ? cookie.path : "/"
            secure = cookie.isSecure
            expires = cookie.expiresDate
        }

        func matches(path requestPath: String, secureTransport: Bool, now: Date) -> Bool {
            guard !secure || secureTransport, expires.map({ $0 > now }) ?? true else { return false }
            return requestPath == path || (requestPath.hasPrefix(path) &&
                (path.hasSuffix("/") || requestPath.dropFirst(path.count).first == "/"))
        }
    }

    private let origin: Origin
    private let cookies: [ScopedCookie]

    init?(cookies: [HTTPCookie], for mediaURL: URL) {
        guard let origin = Origin(mediaURL) else { return nil }
        let scoped = cookies.filter { cookie in
            let domain = cookie.domain.lowercased()
            let matchesDomain: Bool
            if domain.hasPrefix(".") {
                let suffix = String(domain.dropFirst())
                matchesDomain = !suffix.isEmpty && (origin.host == suffix || origin.host.hasSuffix("." + suffix))
            } else {
                matchesDomain = origin.host == domain
            }
            return matchesDomain && (!cookie.isSecure || origin.scheme == "https")
        }.map(ScopedCookie.init)
        guard !scoped.isEmpty else { return nil }
        self.origin = origin
        self.cookies = scoped
    }

    static func acceptsMediaURL(_ url: URL) -> Bool { Origin(url) != nil }

    static func sameOrigin(_ first: URL, _ second: URL) -> Bool {
        guard let a = Origin(first), let b = Origin(second) else { return false }
        return a == b
    }

    /// Media requests carry a bare HTTP(S) origin as Referer, not URLs containing
    /// a password, signed query, fragment, or browsing path.
    static func safeReferer(_ referer: String?, to url: URL) -> String? {
        guard let referer, let source = URL(string: referer),
              let from = Origin(source), let target = Origin(url),
              from.scheme != "https" || target.scheme == "https",
              var components = URLComponents(url: source, resolvingAgainstBaseURL: false) else { return nil }
        components.user = nil
        components.password = nil
        components.percentEncodedPath = "/"
        components.query = nil
        components.fragment = nil
        return components.string
    }

    func cookieHeader(for url: URL, now: Date = Date()) -> String? {
        guard Origin(url) == origin else { return nil }
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? "/"
        let matching = cookies.filter {
            $0.matches(path: path.isEmpty ? "/" : path, secureTransport: origin.scheme == "https", now: now)
        }.sorted { $0.path.count > $1.path.count }
        guard !matching.isEmpty else { return nil }
        return matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    /// Give AVFoundation scoped cookie objects, never a Cookie string shared by all segment requests.
    func nativeCookies(for url: URL, now: Date = Date()) -> [HTTPCookie] {
        guard Origin(url) == origin else { return [] }
        return cookies.compactMap { cookie in
            guard cookie.expires.map({ $0 > now }) ?? true else { return nil }
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: cookie.name, .value: cookie.value, .path: cookie.path,
                .originURL: url, .domain: origin.host
            ]
            if cookie.secure || origin.scheme == "https" { properties[.secure] = "TRUE" }
            if let expires = cookie.expires { properties[.expires] = expires }
            return HTTPCookie(properties: properties)
        }
    }
}
