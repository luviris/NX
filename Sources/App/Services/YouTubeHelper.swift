import Foundation

/// Detects YouTube video URLs and rewrites them into privacy-enhanced embed URLs
/// (`youtube-nocookie.com/embed/<id>`) which provide clean scrubbing with far fewer redirects.
enum YouTubeHelper {
    private static let youtubeHosts: Set<String> = [
        "youtube.com", "www.youtube.com", "m.youtube.com",
        "youtu.be", "www.youtu.be",
        "youtube-nocookie.com", "www.youtube-nocookie.com"
    ]

    static func extractVideoID(from url: URL) -> String? {
        guard let host = url.host?.lowercased(), youtubeHosts.contains(host) else {
            return nil
        }

        let pathComponents = url.pathComponents.filter { $0 != "/" }

        if host.contains("youtu.be") {
            return sanitizeID(pathComponents.first)
        }

        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let v = comps.queryItems?.first(where: { $0.name == "v" })?.value {
            return sanitizeID(v)
        }

        if pathComponents.count >= 2 {
            let prefix = pathComponents[0].lowercased()
            if prefix == "shorts" || prefix == "embed" || prefix == "live" {
                return sanitizeID(pathComponents[1])
            }
        }

        return nil
    }

    static func embedURL(for url: URL) -> URL? {
        guard let videoID = extractVideoID(from: url) else { return nil }
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "www.youtube-nocookie.com"
        comps.path = "/embed/\(videoID)"
        comps.queryItems = [
            URLQueryItem(name: "playsinline", value: "1"),
            URLQueryItem(name: "rel", value: "0"),
            URLQueryItem(name: "modestbranding", value: "1")
        ]
        return comps.url
    }

    private static func sanitizeID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6, trimmed.count <= 20 else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return trimmed
    }
}
