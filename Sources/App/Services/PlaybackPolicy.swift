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
    static func choices(for request: VideoPlaybackRequest) -> [Self] {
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
        if !fixed.isEmpty {
            return fixed.sorted { $0.key > $1.key }.map { Self(url: $0.value, quality: .fixed($0.key)) }
        }
        if let original { return [Self(url: original, quality: .original)] }
        if let playlist { return [Self(url: playlist, quality: .hls)] }
        return []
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
