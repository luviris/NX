import Foundation
import UIKit
import AVFoundation
import Network
import Combine

/// Lightweight pure-Swift video prewarm engine for viewport preloading
/// and instant `AVPlayer` handoff:
/// - Keeps up to 2 pre-loaded `AVPlayerItem` instances in an LRU pool (no wedging `preroll` races).
/// - Uses zero-header pure `AVURLAsset(url:)` on public `video.twimg.com` CDN for full CoreMedia HTTP/2/3 fast path.
/// - Activates `AVAudioSession` off the main thread so video presentation never hitches.
@MainActor
final class VideoPrewarmManager {
    static let shared = VideoPrewarmManager()

    struct PreparedPlayback {
        let player: AVPlayer
        let item: AVPlayerItem
        let resourceLoader: ProxiedAssetResourceLoader?
        let hlsRewriteLoader: HLSMasterRewriteLoader?
    }

    private struct PlaybackKey: Equatable {
        let url: URL
        let referer: String?
        let userAgent: String?
        let mediaCredentials: MediaRequestCredentials?
    }

    @MainActor
    private final class PrewarmedEntry {
        let key: PlaybackKey
        let player: AVPlayer
        let item: AVPlayerItem
        let resourceLoader: ProxiedAssetResourceLoader?
        let hlsRewriteLoader: HLSMasterRewriteLoader?
        let createdAt = ProcessInfo.processInfo.systemUptime
        var statusObservation: NSKeyValueObservation?
        var loadTask: Task<Void, Never>?
        let source: VideoWarmSource
        var intent: VideoWarmSource
        var expiration: Task<Void, Never>?

        init(
            key: PlaybackKey,
            source: VideoWarmSource,
            player: AVPlayer,
            item: AVPlayerItem,
            resourceLoader: ProxiedAssetResourceLoader?,
            hlsRewriteLoader: HLSMasterRewriteLoader?
        ) {
            self.key = key
            self.player = player
            self.item = item
            self.resourceLoader = resourceLoader
            self.hlsRewriteLoader = hlsRewriteLoader
            self.source = source
            self.intent = source
        }

        func stopWatching() {
            expiration?.cancel()
            expiration = nil
            loadTask?.cancel()
            loadTask = nil
            statusObservation?.invalidate()
            statusObservation = nil
        }

        func invalidate() {
            stopWatching()
            item.cancelPendingSeeks()
            player.cancelPendingPrerolls()
            player.pause()
            item.asset.cancelLoading()
            player.replaceCurrentItem(with: nil)
            resourceLoader?.cancelAll()
            hlsRewriteLoader?.cancelAll()
        }
    }

    private final class AudioSessionCoordinator: @unchecked Sendable {
        private let queue = DispatchQueue(label: "org.nx.prewarm.audio", qos: .userInitiated)

        func activateAsync() {
            queue.async {
                do {
                    let session = AVAudioSession.sharedInstance()
                    if session.category != .playback || session.mode != .moviePlayback {
                        try session.setCategory(.playback, mode: .moviePlayback)
                    }
                    try session.setActive(true)
                } catch {}
            }
        }

        func deactivateAsync() {
            queue.async {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    private var entries: [PrewarmedEntry] = []
    private let maxEntries = 2
    private let maxEntryAge: TimeInterval = 90
    private let loaderQueue = DispatchQueue(label: "org.nx.prewarm.loader")
    private let audioCoordinator = AudioSessionCoordinator()
    private var didWarmCDNConnection: Bool = false
    private let monitor = NWPathMonitor()
    private var network = VideoNetworkPolicy()
    private var observers = Set<AnyCancellable>()

    static var powerLimited: Bool {
        let info = ProcessInfo.processInfo
        return info.isLowPowerModeEnabled || info.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    }

    private init() {
        let center = NotificationCenter.default
        for name in [UIApplication.didReceiveMemoryWarningNotification, UIApplication.didEnterBackgroundNotification,
                     ProcessInfo.thermalStateDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange] {
            center.publisher(for: name).receive(on: DispatchQueue.main).sink { [weak self] _ in
                if name == UIApplication.didReceiveMemoryWarningNotification ||
                    name == UIApplication.didEnterBackgroundNotification || Self.powerLimited {
                    self?.clearAll()
                }
            }.store(in: &observers)
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let policy = VideoNetworkPolicy(constrained: path.isConstrained, expensive: path.isExpensive,
                                            offline: path.status == .unsatisfied)
            Task { @MainActor in
                NXDiagnostics.shared.network = policy
                guard let self, self.network != policy else { return }
                self.network = policy
                self.discard { $0.intent != .launch }
            }
        }
        monitor.start(queue: loaderQueue)
    }

    /// Configures `.playback` audio session asynchronously off the main thread with thread-safe state.
    func activateAudioSessionAsync() {
        audioCoordinator.activateAsync()
    }

    /// Deactivates audio session on the same serial queue as activation to avoid teardown/startup races.
    func deactivateAudioSessionAsync() {
        audioCoordinator.deactivateAsync()
    }

    /// Performs a one-time lightweight connection warm-up to `video.twimg.com` to warm DNS + TLS session cache.
    func warmCDNConnectionIfNeeded(settings: AppSettingsStore) {
        guard !didWarmCDNConnection, settings.enhancements.enableVideoPrewarm,
              settings.enhancements.useNativeVideoPlayer, !Self.powerLimited else { return }
        didWarmCDNConnection = true
        guard let url = URL(string: "https://video.twimg.com/") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.allowsConstrainedNetworkAccess = false
        req.allowsExpensiveNetworkAccess = false
        req.timeoutInterval = 8
        let session = settings.makeURLSession(timeout: 8)
        let task = session.dataTask(with: req) { _, _, _ in }
        task.resume()
    }

    /// Pre-loads a visible or about-to-be-tapped video URL in the background without triggering `preroll` races.
    func prewarm(
        url: URL,
        referer: String?,
        userAgent: String?,
        cookieHeader _: String?,
        mediaCredentials: MediaRequestCredentials? = nil,
        settings: AppSettingsStore,
        source: VideoWarmSource
    ) {
        guard UIApplication.shared.applicationState == .active,
              network.allows(source, enabled: settings.enhancements.enableVideoPrewarm &&
                settings.enhancements.useNativeVideoPlayer, powerLimited: Self.powerLimited) else { return }
        pruneExpired()
        let key = PlaybackKey(url: url, referer: referer, userAgent: userAgent, mediaCredentials: mediaCredentials)
        if let idx = entries.firstIndex(where: { $0.key == key }) {
            let existing = entries.remove(at: idx)
            // Preserve the original prediction for metrics while protecting a tap from eviction.
            if source.priority > existing.intent.priority { existing.intent = source }
            entries.append(existing)
            return
        }
        if entries.count >= maxEntries {
            // A low-priority viewport event must not displace a tapped video during presentation.
            guard let idx = source.evictionIndex(in: entries.map(\.intent)) else { return }
            let victim = entries[idx]
            discard { $0 === victim }
        }

        let built = buildPlayer(
            url: url,
            referer: referer,
            userAgent: userAgent,
            cookieHeader: nil,
            mediaCredentials: mediaCredentials,
            settings: settings,
            forPrewarm: true
        )

        let entry = PrewarmedEntry(
            key: key,
            source: source,
            player: built.player,
            item: built.item,
            resourceLoader: built.resourceLoader,
            hlsRewriteLoader: built.hlsRewriteLoader
        )

        entry.expiration = Task { @MainActor [weak self, weak entry] in
            guard let age = self?.maxEntryAge else { return }
            do { try await Task.sleep(for: .seconds(age)) } catch { return }
            guard !Task.isCancelled, let entry else { return }
            self?.discard { $0 === entry }
        }
        // Trigger modern async metadata & initial HLS/MP4 header load safely without calling preroll(atRate:)
        let assetToPreload = built.item.asset
        entry.loadTask = Task.detached(priority: .utility) {
            _ = try? await assetToPreload.load(.isPlayable, .duration)
        }

        entry.statusObservation = built.item.observe(\.status, options: [.initial, .new]) { [weak self, weak entry] observed, _ in
            guard observed.status == .failed else { return }
            Task { @MainActor in
                guard let entry else { return }
                self?.discard { $0 === entry }
            }
        }

        entries.append(entry)
    }

    /// Claims a prewarmed `AVPlayer` for immediate zero-latency handoff.
    func takePrewarmed(
        for url: URL, referer: String?, userAgent: String?, mediaCredentials: MediaRequestCredentials?
    ) -> PreparedPlayback? {
        pruneExpired()
        let key = PlaybackKey(url: url, referer: referer, userAgent: userAgent, mediaCredentials: mediaCredentials)
        guard let idx = entries.firstIndex(where: { $0.key == key }) else {
            NXTimings.shared.recordPrediction(nil)
            return nil
        }
        let entry = entries.remove(at: idx)
        NXTimings.shared.recordPrediction(entry.source)
        if entry.source != .launch {
            NXTimings.shared.record(.reuse, (ProcessInfo.processInfo.systemUptime - entry.createdAt) * 1000)
        }
        entry.stopWatching()
        entry.item.canUseNetworkResourcesForLiveStreamingWhilePaused = true
        entry.item.preferredForwardBufferDuration = Self.isHLS(url) ? 0 : 1.5
        entry.player.cancelPendingPrerolls()
        entry.player.isMuted = false
        return PreparedPlayback(
            player: entry.player,
            item: entry.item,
            resourceLoader: entry.resourceLoader,
            hlsRewriteLoader: entry.hlsRewriteLoader
        )
    }

    private static func isHLS(_ url: URL) -> Bool {
        url.absoluteString.lowercased().contains(".m3u8")
    }

    struct PreparedPlayerItem {
        let item: AVPlayerItem
        let resourceLoader: ProxiedAssetResourceLoader?
        let hlsRewriteLoader: HLSMasterRewriteLoader?
    }

    /// Builds an unattached `AVPlayerItem` tuned for instant sharp HLS and responsive scrubbing.
    /// Callers creating their own `AVPlayer` MUST use this instead of `buildPlayer` so an `AVPlayerItem`
    /// is never attached to two `AVPlayer` instances.
    func buildPlayerItem(
        url: URL,
        referer: String?,
        userAgent: String?,
        cookieHeader _: String?,
        mediaCredentials: MediaRequestCredentials? = nil,
        settings: AppSettingsStore,
        forPrewarm: Bool = false
    ) -> PreparedPlayerItem {
        let host = url.host?.lowercased() ?? ""
        let isPublicTwimgCDN = host == "video.twimg.com" || host.hasSuffix(".twimg.com")
        let isHLS = Self.isHLS(url)

        var headers: [String: String] = [:]
        if !isPublicTwimgCDN {
            if let referer = MediaRequestCredentials.safeReferer(referer, to: url) { headers["Referer"] = referer }
            if let userAgent, !userAgent.isEmpty { headers["User-Agent"] = userAgent }
        }

        let initialQuality = network.initialQuality(settings.enhancements.videoQuality)
        let asset: AVURLAsset
        var loader: ProxiedAssetResourceLoader?
        var hlsLoader: HLSMasterRewriteLoader?

        if settings.proxy.isEnabled,
           let proxiedURL = ProxiedAssetResourceLoader.proxiedURL(for: url) {
            var proxyHeaders = headers
            if isPublicTwimgCDN {
                proxyHeaders["Referer"] = "https://x.com/"
                if let userAgent, !userAgent.isEmpty { proxyHeaders["User-Agent"] = userAgent }
            }
            let proxyLoader = ProxiedAssetResourceLoader(
                proxySettings: settings.proxy,
                proxyPassword: settings.proxyPassword,
                headers: proxyHeaders,
                entryURL: url,
                mediaCredentials: isPublicTwimgCDN ? nil : mediaCredentials,
                preferredQuality: initialQuality,
                callbackQueue: loaderQueue
            )
            let proxiedAsset = AVURLAsset(url: proxiedURL)
            proxiedAsset.resourceLoader.setDelegate(proxyLoader, queue: loaderQueue)
            loader = proxyLoader
            asset = proxiedAsset
        } else if isPublicTwimgCDN && isHLS,
                  let rewrittenURL = HLSMasterRewriteLoader.rewriteURL(for: url) {
            // Reorder ONLY the 1KB master .m3u8 so AVPlayer starts directly on 1080p/720p from frame 1,
            // while all media segments still stream natively via CoreMedia https:// HTTP/2 & HTTP/3!
            let masterLoader = HLSMasterRewriteLoader(quality: initialQuality, callbackQueue: loaderQueue)
            let rewrittenAsset = AVURLAsset(url: rewrittenURL)
            rewrittenAsset.resourceLoader.setDelegate(masterLoader, queue: loaderQueue)
            hlsLoader = masterLoader
            asset = rewrittenAsset
        } else if isPublicTwimgCDN {
            // Pure options-free AVURLAsset enables Apple CoreMedia's native HTTP/2 & HTTP/3 fast path on video.twimg.com
            asset = AVURLAsset(url: url)
        } else {
            var options: [String: Any] = [:]
            if !headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = headers }
            if let cookies = mediaCredentials?.nativeCookies(for: url), !cookies.isEmpty {
                options[AVURLAssetHTTPCookiesKey] = cookies
            }
            asset = AVURLAsset(url: url, options: options.isEmpty ? nil : options)
        }

        let item = AVPlayerItem(asset: asset)
        // Crucial: leave preferredForwardBufferDuration = 0 (automatic) for HLS so Apple's ABR has enough
        // buffer headroom to ramp up and sustain 1080p instead of getting starved at 360p/480p!
        item.preferredForwardBufferDuration = forPrewarm ? 1 : (isHLS ? 0 : 1.5)
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = !forPrewarm
        if isHLS {
            item.preferredPeakBitRate = settings.enhancements.videoQuality.hlsPeakBitRate
        }
        return PreparedPlayerItem(item: item, resourceLoader: loader, hlsRewriteLoader: hlsLoader)
    }

    /// Builds a fast-start `AVPlayer` tuned for instant sharp HLS and responsive scrubbing.
    func buildPlayer(
        url: URL,
        referer: String?,
        userAgent: String?,
        cookieHeader: String?,
        mediaCredentials: MediaRequestCredentials? = nil,
        settings: AppSettingsStore,
        forPrewarm: Bool = false
    ) -> PreparedPlayback {
        let built = buildPlayerItem(
            url: url,
            referer: referer,
            userAgent: userAgent,
            cookieHeader: cookieHeader,
            mediaCredentials: mediaCredentials,
            settings: settings,
            forPrewarm: forPrewarm
        )
        let player = AVPlayer(playerItem: built.item)
        player.automaticallyWaitsToMinimizeStalling = true
        player.isMuted = forPrewarm
        return PreparedPlayback(
            player: player,
            item: built.item,
            resourceLoader: built.resourceLoader,
            hlsRewriteLoader: built.hlsRewriteLoader
        )
    }

    func cancelPrediction(for url: URL) {
        discard { $0.key.url == url && $0.intent == .viewport }
    }

    func clearAll() {
        discard { _ in true }
    }

    private func discard(where shouldDiscard: (PrewarmedEntry) -> Bool) {
        entries.removeAll { entry in
            guard shouldDiscard(entry) else { return false }
            NXTimings.shared.recordUnused(entry.source)
            entry.invalidate()
            return true
        }
    }

    private func pruneExpired() {
        let now = ProcessInfo.processInfo.systemUptime
        let maxAge = maxEntryAge
        discard { $0.item.status == .failed || now - $0.createdAt >= maxAge }
    }
}
