import Foundation

/// A vertical swipe starting at the right edge is intentionally unassigned.
enum PlayerPan {
    case seek, brightness

    static func action(x: CGFloat, velocity: CGPoint) -> Self? {
        guard (0...1).contains(x) else { return nil }
        if abs(velocity.x) > abs(velocity.y) * 1.5 { return .seek }
        if x < 0.26, abs(velocity.y) > abs(velocity.x) { return .brightness }
        return nil
    }

    static func canDismiss(start: CGFloat, width: CGFloat, translation: CGSize) -> Bool {
        width > 0 && (0.26...0.74).contains(start / width)
            && translation.height > abs(translation.width) * 1.6
    }
}

enum VideoWarmSource: String, CaseIterable {
    case viewport, touch, launch

    var priority: Int {
        switch self {
        case .viewport: return 0
        case .touch: return 1
        case .launch: return 2
        }
    }

    // The array is ordered least recently used first within a priority.
    func evictionIndex(in sources: [Self]) -> Int? {
        guard let victim = sources.indices.min(by: { sources[$0].priority < sources[$1].priority }),
              sources[victim].priority <= priority else { return nil }
        return victim
    }
}

struct VideoNetworkPolicy: Equatable, Codable {
    var constrained = false
    var expensive = false
    var offline = false

    func allows(_ source: VideoWarmSource, enabled: Bool, powerLimited: Bool) -> Bool {
        if source == .launch { return true }
        guard enabled, !powerLimited, !offline, !constrained else { return false }
        return !expensive || source == .touch
    }

    // Keep explicit quality choices. In automatic mode start smaller on a
    // constrained link, but leave all HLS variants available for ABR.
    func initialQuality(_ preference: VideoQualityPreference) -> VideoQualityPreference {
        preference == .autoFast && constrained ? .dataSaver : preference
    }
}

struct VideoSaveChoice: Identifiable, Equatable {
    var id: URL { url }
    let url: URL
    let quality: VideoSaveQuality

    // A fixed choice must refer to a real downloadable file for this clip.
    // An adaptive playlist cannot promise the resolution currently on screen.
    static func choices(for request: VideoPlaybackRequest, includeHLS: Bool = false) -> [Self] {
        let playback = PlaybackRecovery.candidates(for: request)
        let identity = NXClip.identity(stream: request.url.absoluteString, hint: "")
        var urls = [URL]()
        if let download = request.downloadURL,
           !identity.hasPrefix("cdn/") || NXClip.identity(stream: download.absoluteString, hint: "") == identity {
            urls.append(download)
        }
        urls.append(contentsOf: playback)
        var fixed: [Int: URL] = [:]
        var original: URL?
        var playlist: URL?
        for url in urls where MediaRequestCredentials.acceptsMediaURL(url) {
            let option = request.qualityOptions.first { $0.url == url }
            if option?.isHLS == true || url.pathExtension.lowercased() == "m3u8" {
                playlist = playlist ?? url
            } else if let edge = shortEdge(url, label: option?.label) {
                if fixed[edge] == nil { fixed[edge] = url }
            } else {
                original = original ?? url
            }
        }
        var results: [Self] = []
        if !fixed.isEmpty {
            results = fixed.sorted { $0.key > $1.key }.map { Self(url: $0.value, quality: .fixed($0.key)) }
        } else if let original {
            results = [Self(url: original, quality: .original)]
        }
        if let playlist {
            if results.isEmpty || (includeHLS && !results.contains(where: { $0.url == playlist })) {
                results.append(Self(url: playlist, quality: .hls))
            }
        }
        return results
    }

    private static func shortEdge(_ url: URL, label: String?) -> Int? {
        for component in url.pathComponents {
            let size = component.split(separator: "x", omittingEmptySubsequences: false)
            if size.count == 2, let width = Int(size[0]), let height = Int(size[1]),
               (16...16384).contains(width), (16...16384).contains(height) {
                return min(width, height)
            }
        }
        if let label, label.hasSuffix("p"), let edge = Int(label.dropLast()), (16...16384).contains(edge) {
            return edge
        }
        return nil
    }

    // Only retain replayable public variants, never signed links or free-form labels.
    static func replayOptions(_ options: [VideoQualityOption], for identity: String) -> [VideoQualityOption]? {
        guard identity.hasPrefix("cdn/") else { return nil }
        let saved = options.prefix(16).compactMap { option -> VideoQualityOption? in
            let raw = option.url.absoluteString
            guard !NXClip.safeURL(raw).isEmpty, NXClip.identity(stream: raw, hint: "") == identity else { return nil }
            let label: String
            if option.isHLS { label = "HLS 自动" }
            else if let edge = shortEdge(option.url, label: option.label) { label = "\(edge)p" }
            else { return nil }
            return VideoQualityOption(label: label, url: option.url, bitrate: option.bitrate, isHLS: option.isHLS)
        }
        return saved.isEmpty ? nil : saved
    }
}

struct PlaybackRecovery {
    private(set) var failed: Set<URL> = []
    private(set) var switches = 0
    private var retried = false

    enum Step: Equatable {
        case switchTo(Int), retry, stop
    }

    static func candidates(for request: VideoPlaybackRequest) -> [URL] {
        let original = request.url
        let identity = NXClip.identity(stream: original.absoluteString, hint: "")
        var result = [original]
        var seen: Set<URL> = [original]
        for url in request.fallbackURLs + request.qualityOptions.map(\.url) where seen.insert(url).inserted {
            // CDN rendition URLs must point at the very same immutable media ID.
            if identity.hasPrefix("cdn/"), NXClip.identity(stream: url.absoluteString, hint: "") != identity { continue }
            result.append(url)
        }
        return result
    }

    mutating func next(after url: URL, candidates: [URL], previous: URL?, transient: Bool) -> Step {
        failed.insert(url)
        guard switches < 2 else { return .stop }
        let restore = previous.flatMap { failed.contains($0) ? nil : candidates.firstIndex(of: $0) }
        if let index = restore ?? candidates.firstIndex(where: { !failed.contains($0) }) {
            switches += 1
            return .switchTo(index)
        }
        if transient && !retried {
            retried = true
            return .retry
        }
        return .stop
    }
}

enum SniffedStreamSource: String, Equatable, Sendable {
    case video
    case network
    case meta
    case script

    var priority: Int {
        switch self {
        case .video: return 4
        case .network: return 3
        case .meta: return 2
        case .script: return 1
        }
    }

    init(rawOrDefault raw: String?) {
        switch raw?.lowercased() {
        case "video": self = .video
        case "network": self = .network
        case "meta": self = .meta
        case "script": self = .script
        default: self = .network
        }
    }
}

struct SniffedStream: Identifiable, Equatable, Sendable {
    var id: String { url.absoluteString }
    let url: URL
    let referer: String
    let title: String
    let source: SniffedStreamSource
    let isHLS: Bool

    init(
        url: URL,
        referer: String,
        title: String,
        source: SniffedStreamSource = .network,
        isHLS: Bool? = nil,
        mimeType: String? = nil
    ) {
        self.url = url
        self.referer = referer
        self.title = title
        self.source = source
        self.isHLS = isHLS ?? ExternalVideoStreamPolicy.inferIsHLS(url: url, mimeType: mimeType)
    }

    var isLowPriority: Bool {
        ExternalVideoStreamPolicy.isLowPriorityAdOrPreview(url)
    }
}

enum ExternalVideoStreamPolicy {
    private static let redirectorHosts: Set<String> = [
        "t.co", "bit.ly", "tinyurl.com", "ow.ly", "buff.ly", "is.gd", "rebrand.ly",
        "youtu.be", "b23.tv", "xhslink.com", "v.douyin.com", "trib.al", "dlvr.it",
        "lnkd.in", "ift.tt", "rb.gy", "shorturl.at", "s.id", "goo.gl", "fb.me",
        "instagr.am", "vt.tiktok.com", "vm.tiktok.com", "amzn.to", "spoti.fi",
        "apple.co", "wp.me", "j.mp", "cutt.ly", "t.ly", "tinyurl.is", "ln.run",
        "u.to", "l.instagram.com", "l.facebook.com", "lm.facebook.com"
    ]

    private static let adHostFragments: [String] = [
        "doubleclick.net", "googlesyndication.com", "imasdk.googleapis.com",
        "exoclick.com", "exosrv.com", "trafficjunky", "juicyads", "propellerads",
        "adsterra", "criteo.", "taboola.", "outbrain.", "popads.", "tsyndicate."
    ]

    private static let lowPriorityPathFragments: [String] = [
        "/preroll", "preroll", "/midroll", "/postroll", "/vast", "/vpaid",
        "/ads/", "/ad_", "/advert", "/preview", "_preview", "-preview",
        "preview.", "/teaser", "teaser.", "/trailer", "/thumb", "_thumb",
        "/hover", "/sprite", "/banner", "/intro", "/bump", "loop_bg", "bg-video", "hero-bg"
    ]

    static func isRedirectorHost(_ host: String) -> Bool {
        let normalized = host.lowercased()
        if redirectorHosts.contains(normalized) { return true }
        if normalized.hasPrefix("www.") {
            return redirectorHosts.contains(String(normalized.dropFirst(4)))
        }
        return false
    }

    static func pageNavigationKey(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        components.scheme = scheme
        components.host = host
        components.fragment = nil
        return components.string
    }

    /// Clears stale streams from the previous page on main-frame commit while retaining any
    /// direct media stream already sniffed for `committedURL` during `navigationAction` or
    /// `navigationResponse` (both of which fire before `didCommit`).
    static func streamsRetainedAcrossCommit(
        previous: [SniffedStream],
        committedURL: URL
    ) -> [SniffedStream] {
        guard let committedKey = pageNavigationKey(for: committedURL) else {
            return []
        }
        return previous.filter { pageNavigationKey(for: $0.url) == committedKey }
    }

    static func isPlayableMediaMIME(_ mimeType: String?) -> Bool {
        guard let mime = mimeType?.lowercased().split(separator: ";").first.map({
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }), !mime.isEmpty else { return false }
        return mime.contains("mpegurl")
            || mime == "video/mp4"
            || mime == "video/quicktime"
            || mime == "video/x-m4v"
    }

    static func inferIsHLS(url: URL, mimeType: String? = nil) -> Bool {
        if let mime = mimeType?.lowercased(), mime.contains("mpegurl") {
            return true
        }
        let path = url.path.lowercased()
        if path.hasSuffix(".m3u8") || path.hasSuffix(".m3u") || path.contains(".m3u8/") {
            return true
        }
        if let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems {
            for item in query {
                let name = item.name.lowercased()
                let value = (item.value ?? "").lowercased()
                if ["format", "type", "ext", "mime"].contains(name),
                   value == "m3u8" || value == "hls" || value.contains("mpegurl") {
                    return true
                }
            }
        }
        return false
    }

    static func isLowPriorityAdOrPreview(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        if adHostFragments.contains(where: { host.contains($0) }) {
            return true
        }
        let pathAndQuery = (url.path + "?" + (url.query ?? "")).lowercased()
        return lowPriorityPathFragments.contains(where: { pathAndQuery.contains($0) })
    }

    private static func resolutionScoreHint(for url: URL) -> Int {
        let lower = url.path.lowercased()
        if lower.contains("2160") || lower.contains("4k") || lower.contains("1080") { return 60 }
        if lower.contains("720") { return 40 }
        if lower.contains("480") { return 20 }
        return 0
    }

    static func score(for stream: SniffedStream) -> Int {
        var total = stream.isLowPriority ? 0 : 10_000
        switch stream.source {
        case .video: total += 400
        case .network: total += 300
        case .meta: total += 150
        case .script: total += 50
        }
        if stream.isHLS {
            total += 120
            let path = stream.url.path.lowercased()
            if path.contains("master") || path.contains("playlist") || path.contains("manifest") || path.contains("index") {
                total += 30
            }
        } else {
            total += 80 + resolutionScoreHint(for: stream.url)
        }
        return total
    }

    static func preferredStream(in streams: [SniffedStream]) -> SniffedStream? {
        guard !streams.isEmpty else { return nil }
        var best = streams[0]
        var bestScore = score(for: best)
        for candidate in streams.dropFirst() {
            let candidateScore = score(for: candidate)
            if candidateScore > bestScore {
                best = candidate
                bestScore = candidateScore
            }
        }
        return best
    }

    static func shouldAutoOpen(_ stream: SniffedStream) -> Bool {
        !stream.isLowPriority
    }

    @discardableResult
    static func merge(_ incoming: SniffedStream, into streams: inout [SniffedStream], limit: Int = 40) -> Bool {
        if let idx = streams.firstIndex(where: { $0.url == incoming.url }) {
            let existing = streams[idx]
            let betterSource = incoming.source.priority > existing.source.priority ? incoming.source : existing.source
            let betterHLS = existing.isHLS || incoming.isHLS
            let isGenericExisting = existing.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || existing.title == "外链视频"
            let isGenericIncoming = incoming.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || incoming.title == "外链视频"
            let betterTitle = (isGenericExisting && !isGenericIncoming) ? incoming.title : existing.title
            let betterReferer = existing.referer.isEmpty ? incoming.referer : existing.referer
            let merged = SniffedStream(
                url: existing.url,
                referer: betterReferer,
                title: betterTitle,
                source: betterSource,
                isHLS: betterHLS
            )
            guard merged != existing else { return false }
            streams[idx] = merged
            return true
        }
        if streams.count >= limit {
            return false
        }
        streams.append(incoming)
        return true
    }

    static func displayLabel(for stream: SniffedStream, index: Int) -> String {
        let kind = stream.isHLS ? "HLS" : (stream.url.pathExtension.isEmpty ? "视频" : stream.url.pathExtension.uppercased())
        let rawName = stream.url.lastPathComponent
        let cleanName: String
        if rawName.isEmpty || rawName == "/" {
            cleanName = stream.url.host ?? "stream"
        } else if rawName.count > 28 {
            cleanName = String(rawName.prefix(25)) + "…"
        } else {
            cleanName = rawName
        }
        let host = stream.url.host.map { " (\($0))" } ?? ""
        return "流 #\(index + 1) · \(kind) · \(cleanName)\(host)"
    }
}
