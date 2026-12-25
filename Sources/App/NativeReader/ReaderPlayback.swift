import AVFoundation
import AVKit
import Combine
import CryptoKit
import SwiftUI

enum ReaderSuperResolutionMode: String, CaseIterable, Equatable, Sendable {
    case off
    case realistic
    case anime

    var label: String {
        switch self {
        case .off: return "关闭超分"
        case .realistic: return "写实超清（FSR + RCAS）"
        case .anime: return "动漫超分（Anime4K）"
        }
    }

    var shortLabel: String {
        switch self {
        case .off: return "SR"
        case .realistic: return "FSR"
        case .anime: return "A4K"
        }
    }
}

@MainActor
protocol ReaderSuperResolutionHost: AnyObject {
    var overlayView: UIView? { get }
    var onStateChanged: ((_ bypassed: Bool, _ resolutionTag: String?) -> Void)? { get set }
    func configure(
        player: AVPlayer,
        mode: ReaderSuperResolutionMode,
        videoGravity: AVLayerVideoGravity,
        suspendedForPiP: Bool,
        splitCompare: Bool
    )
    func notifyScrubbed()
    func tearDown()
}

extension ReaderSuperResolutionHost {
    func configure(
        player: AVPlayer,
        mode: ReaderSuperResolutionMode,
        videoGravity: AVLayerVideoGravity,
        suspendedForPiP: Bool
    ) {
        configure(player: player, mode: mode, videoGravity: videoGravity, suspendedForPiP: suspendedForPiP, splitCompare: false)
    }
}

struct ReaderPlaybackOptions: Equatable, Sendable {
    var resumeVideo: Bool = true
    var seekStep: Int = 10
    var scrub: Bool = true
    var repeatVideo: Bool = false
    var autoPlayInline: Bool = true
    var autoHideControls: Bool = true
    var defaultRate: Float = 1.0
    var superResolutionMode: ReaderSuperResolutionMode = .off
}

struct ReaderPlayerItemHandle {
    let item: AVPlayerItem
    let player: AVPlayer?
    let cancel: @MainActor () -> Void

    init(item: AVPlayerItem, player: AVPlayer? = nil, cancel: @escaping @MainActor () -> Void = {}) {
        self.item = item
        self.player = player
        self.cancel = cancel
    }
}

typealias ReaderPlayerItemFactory = @MainActor (URL) -> ReaderPlayerItemHandle

/// Inline cards and the gallery share one player. A disappearing card can only stop its own session.
@MainActor
final class ReaderPlayback: ObservableObject {
    enum Phase { case loading, ready, waiting, failed }

    static let speeds: [Float] = NXMediaFormatting.standardSpeeds

    @Published private(set) var player: AVPlayer?
    @Published private(set) var phase = Phase.loading
    @Published private(set) var inlineID: UUID?
    @Published private(set) var playing = false
    @Published private(set) var slow = false
    @Published private(set) var muted = false
    @Published private(set) var rate: Float = 1.0
    @Published private(set) var isBoosted = false
    @Published private(set) var liveResolution: String? = nil
    @Published var videoGravity: AVLayerVideoGravity = .resizeAspect
    @Published var isPictureInPictureActive = false
    @Published var superResolutionMode: ReaderSuperResolutionMode = .off
    @Published var superResolutionSplitCompare: Bool = false
    @Published private(set) var srHeatLimited: Bool = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    @Published private(set) var srPowerSaving: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    @Published private(set) var srResolutionTag: String? = nil
    @Published private(set) var srBypassedForHD: Bool = false
    @Published private(set) var scrubRevision: Int = 0
    @Published private(set) var sleepTimerMinutes: Int? = nil
    @Published private(set) var options: ReaderPlaybackOptions = ReaderPlaybackOptions()
    private(set) var qualityPreference: ReaderVideoQuality = .hlsUncapped
    private(set) var url: URL?
    private(set) var media: ReaderPost.Media?
    private let progress: ReaderProgress
    private let slowAfter: Duration
    private let failAfter: Duration
    private let itemFactory: ReaderPlayerItemFactory?
    let superResolutionFactory: (@MainActor () -> any ReaderSuperResolutionHost)?
    private let prewarmHandler: (@MainActor (URL) -> Void)?
    private let externalResumeLookup: (@MainActor (URL, ReaderPost.Media?) -> Double?)?
    private let onProgressSaved: (@MainActor (URL, ReaderPost.Media?, Double, Double, Bool) -> Void)?
    private let onSuperResolutionModeChanged: (@MainActor (ReaderSuperResolutionMode) -> Void)?
    private let onPlaybackRateChanged: (@MainActor (Float) -> Void)?
    private let onRepeatVideoChanged: (@MainActor (Bool) -> Void)?
    private let audioSessionOwner = UUID()
    private var activeItemCancel: (@MainActor () -> Void)?
    private var observations = Set<AnyCancellable>()
    private var sessionObservers = Set<AnyCancellable>()
    private var timeout: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var active = false
    private var resume = false
    private var wasPlayingBeforeInterruption = false
    private var pendingTime: Double?
    private var paused = Set<URL>()
    private var attemptedVariants = Set<URL>()
    weak var inlineSurface: UIView?

    init(
        progress: ReaderProgress,
        slowAfter: Duration = .seconds(4),
        failAfter: Duration = .seconds(20),
        qualityPreference: ReaderVideoQuality = .hlsUncapped,
        options: ReaderPlaybackOptions = ReaderPlaybackOptions(),
        itemFactory: ReaderPlayerItemFactory? = nil,
        superResolutionFactory: (@MainActor () -> any ReaderSuperResolutionHost)? = nil,
        prewarmHandler: (@MainActor (URL) -> Void)? = nil,
        externalResumeLookup: (@MainActor (URL, ReaderPost.Media?) -> Double?)? = nil,
        onProgressSaved: (@MainActor (URL, ReaderPost.Media?, Double, Double, Bool) -> Void)? = nil,
        onSuperResolutionModeChanged: (@MainActor (ReaderSuperResolutionMode) -> Void)? = nil,
        onPlaybackRateChanged: (@MainActor (Float) -> Void)? = nil,
        onRepeatVideoChanged: (@MainActor (Bool) -> Void)? = nil
    ) {
        self.progress = progress
        self.slowAfter = slowAfter
        self.failAfter = failAfter
        self.qualityPreference = qualityPreference
        self.options = options
        self.superResolutionMode = options.superResolutionMode
        self.rate = Self.speeds.contains(options.defaultRate) ? options.defaultRate : 1.0
        self.itemFactory = itemFactory
        self.superResolutionFactory = superResolutionFactory
        self.prewarmHandler = prewarmHandler
        self.externalResumeLookup = externalResumeLookup
        self.onProgressSaved = onProgressSaved
        self.onSuperResolutionModeChanged = onSuperResolutionModeChanged
        self.onPlaybackRateChanged = onPlaybackRateChanged
        self.onRepeatVideoChanged = onRepeatVideoChanged
        observeAudioSystemEvents()
    }

    var effectiveSuperResolutionMode: ReaderSuperResolutionMode {
        (srHeatLimited || srPowerSaving) ? .off : superResolutionMode
    }

    func setSuperResolutionMode(_ mode: ReaderSuperResolutionMode) {
        superResolutionMode = mode
        if mode == .off { superResolutionSplitCompare = false }
        onSuperResolutionModeChanged?(mode)
    }

    func setRepeatVideo(_ enabled: Bool) {
        guard options.repeatVideo != enabled else { return }
        options.repeatVideo = enabled
        syncLoopAction()
        onRepeatVideoChanged?(enabled)
    }

    deinit {
        NXSharedAudioSession.shared.release(owner: audioSessionOwner)
    }

    func prewarm(_ item: ReaderPost.Media) {
        guard let url = item.preferredPlaybackURL(preferMP4: qualityPreference.prefersMP4) else { return }
        prewarmHandler?(url)
    }

    func isManuallyPaused(_ item: ReaderPost.Media) -> Bool {
        guard let key = item.movieURL ?? item.preferredPlaybackURL(preferMP4: qualityPreference.prefersMP4) else {
            return false
        }
        return paused.contains(key)
    }

    func updateSuperResolutionState(bypassed: Bool, tag: String?) {
        if srBypassedForHD != bypassed { srBypassedForHD = bypassed }
        if srResolutionTag != tag { srResolutionTag = tag }
    }

    private func observeAudioSystemEvents() {
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, let event = NXAudioSessionEvent.interruption(from: note) else { return }
                switch event {
                case .began:
                    self.wasPlayingBeforeInterruption = self.playing
                    if self.playing {
                        self.player?.pause()
                        self.checkpoint()
                    }
                case .ended(let shouldResume):
                    if shouldResume, self.wasPlayingBeforeInterruption, self.active {
                        self.player?.play()
                    }
                    self.wasPlayingBeforeInterruption = false
                }
            }
            .store(in: &sessionObservers)

        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, NXAudioSessionEvent.isOldDeviceUnavailableRouteChange(note) else { return }
                if self.playing && !self.muted {
                    self.player?.pause()
                    self.checkpoint()
                }
            }
            .store(in: &sessionObservers)

        NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.srHeatLimited = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
            }
            .store(in: &sessionObservers)

        NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.srPowerSaving = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
            .store(in: &sessionObservers)
    }

    private func syncAudioSession() {
        guard player != nil else {
            NXSharedAudioSession.shared.release(owner: audioSessionOwner)
            return
        }
        if muted || media?.isAnimatedGIF == true {
            NXSharedAudioSession.shared.setMode(.mutedMix, owner: audioSessionOwner)
        } else {
            NXSharedAudioSession.shared.setMode(.audiblePlayback, owner: audioSessionOwner)
        }
    }

    static func resolutionLabel(for size: CGSize) -> String? {
        guard size.width.isFinite, size.height.isFinite else { return nil }
        let shortEdge = Int(min(size.width, size.height).rounded())
        let longEdge = Int(max(size.width, size.height).rounded())
        guard (16...16384).contains(shortEdge), (16...16384).contains(longEdge) else { return nil }
        return "\(shortEdge)P"
    }

    func updateQualityPreference(_ next: ReaderVideoQuality) {
        guard qualityPreference != next else { return }
        qualityPreference = next
        if let item = player?.currentItem, isAdaptiveURL(url) {
            item.preferredPeakBitRate = next.hlsPeakBitRate
        }
    }

    var isActivelyPlaying: Bool {
        phase == .ready && playing
    }

    private var shouldLoopCurrentItem: Bool {
        (media?.isAnimatedGIF == true) || (inlineID == nil && options.repeatVideo)
    }

    private func syncLoopAction() {
        player?.actionAtItemEnd = shouldLoopCurrentItem ? .none : .pause
    }

    func updateOptions(_ next: ReaderPlaybackOptions) {
        let srChanged = options.superResolutionMode != next.superResolutionMode
        options = next
        if srChanged {
            superResolutionMode = next.superResolutionMode
        }
        syncLoopAction()
    }

    private func isAdaptiveURL(_ candidate: URL?) -> Bool {
        guard let candidate else { return false }
        if let variant = media?.variants.first(where: { $0.url == candidate }) {
            return variant.adaptive
        }
        return candidate.pathExtension.lowercased() == "m3u8"
    }

    func select(_ next: URL?, active: Bool, media: ReaderPost.Media? = nil, inlineID: UUID? = nil) {
        stop()
        self.active = active
        guard let next else { return }
        self.media = media
        self.inlineID = inlineID
        attemptedVariants.removeAll()
        videoGravity = .resizeAspect
        muted = inlineID != nil || (media?.isAnimatedGIF == true)
        resume = inlineID != nil || (media?.isAnimatedGIF == true) || !paused.contains(next)
        prepare(next)
    }

    func present(_ item: ReaderPost.Media?, active: Bool) {
        if inlineID != nil, media == item {
            // Transfer the existing item before the list disappears, even during a seek or retry.
            inlineID = nil
            inlineSurface = nil
            if item?.isAnimatedGIF != true {
                #if !(targetEnvironment(simulator) && NX_READER_SILENT)
                muted = false
                player?.isMuted = false
                #endif
            }
            syncAudioSession()
            syncLoopAction()
            setActive(active)
        } else {
            select(
                item?.preferredPlaybackURL(preferMP4: qualityPreference.prefersMP4),
                active: active,
                media: item
            )
        }
    }

    func stopInline(_ id: UUID? = nil) {
        guard let inlineID, id == nil || inlineID == id else { return }
        stop()
    }

    func changeQuality(_ variant: ReaderPost.Media.Variant) {
        guard media?.variants.contains(variant) == true, variant.url != url else { return }
        captureState()
        releasePlayer()
        prepare(variant.url)
    }

    func retry() {
        guard let url, phase == .failed else { return }
        attemptedVariants.removeAll()
        prepare(url)
    }

    func toggleMute() {
        #if !(targetEnvironment(simulator) && NX_READER_SILENT)
        muted.toggle()
        player?.isMuted = muted
        syncAudioSession()
        #endif
    }

    func setRate(_ next: Float) {
        let clamped = Self.speeds.contains(next) ? next : 1.0
        rate = clamped
        onPlaybackRateChanged?(clamped)
        guard let player, !isBoosted else { return }
        player.defaultRate = clamped
        if player.timeControlStatus == .playing {
            player.rate = clamped
        }
    }

    func setBoosted(_ active: Bool) {
        guard media?.isAnimatedGIF != true, let player else {
            isBoosted = false
            return
        }
        if active {
            guard player.timeControlStatus == .playing else { return }
            isBoosted = true
            player.rate = 2.0
        } else if isBoosted {
            isBoosted = false
            if player.timeControlStatus == .playing {
                player.rate = rate
            }
        }
    }

    func scheduleSleepTimer(minutes: Int?) {
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimerMinutes = minutes
        guard let minutes, minutes > 0 else { return }
        sleepTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(minutes * 60)) } catch { return }
            guard let self else { return }
            self.sleepTimerMinutes = nil
            self.player?.pause()
            self.checkpoint()
        }
    }

    var currentSeconds: Double {
        let t = player?.currentTime().seconds ?? 0
        return t.isFinite ? max(0, t) : 0
    }

    var totalDuration: Double { duration }

    func seek(by delta: Double) {
        guard player != nil, phase != .loading else { return }
        let target = max(0, min(duration > 0 ? duration : .greatestFiniteMagnitude, currentSeconds + delta))
        seek(to: target)
    }

    func seek(to seconds: Double) {
        guard let player, phase != .loading, seconds.isFinite else { return }
        let clamped = max(0, duration > 0 ? min(duration, seconds) : seconds)
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        let tolerance = CMTime(seconds: 0.25, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance)
        scrubRevision &+= 1
    }

    func togglePlay() {
        guard let player, active, phase == .ready || phase == .waiting else { return }
        if player.timeControlStatus != .paused {
            player.pause()
            checkpoint()
        } else {
            if finished { player.seek(to: .zero) }
            player.play()
        }
    }

    private func prepare(_ address: URL) {
        url = address
        attemptedVariants.insert(address)
        phase = .loading
        liveResolution = nil
        activeItemCancel?()
        activeItemCancel = nil
        let handle = itemFactory?(address) ?? ReaderPlayerItemHandle(item: AVPlayerItem(url: address))
        activeItemCancel = handle.cancel
        let item = handle.item
        if isAdaptiveURL(address) {
            item.preferredPeakBitRate = qualityPreference.hlsPeakBitRate
        }
        let player = handle.player ?? AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        #if targetEnvironment(simulator) && NX_READER_SILENT
        muted = true
        player.volume = 0
        #endif
        player.isMuted = muted
        player.defaultRate = media?.isAnimatedGIF == true ? 1.0 : rate
        self.player = player
        syncLoopAction()
        syncAudioSession()
        scheduleTimeout()
        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] status in
                guard let self, let item, item === self.player?.currentItem else { return }
                switch status {
                case .failed: self.handleVariantFailure()
                case .readyToPlay:
                    self.updateLiveResolution(from: item)
                    self.start(item, address: address)
                default: break
                }
            }.store(in: &observations)
        item.publisher(for: \.presentationSize)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] size in
                guard let self, let item, item === self.player?.currentItem else { return }
                if let label = Self.resolutionLabel(for: size), self.liveResolution != label {
                    self.liveResolution = label
                }
            }.store(in: &observations)
        NotificationCenter.default.publisher(for: .AVPlayerItemNewAccessLogEntry, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                guard let self, let item, item === self.player?.currentItem else { return }
                self.updateLiveResolution(from: item)
            }.store(in: &observations)
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak player] status in
                guard let self, let player, player === self.player, self.phase != .loading,
                      status == player.timeControlStatus else { return }
                self.playing = status != .paused
                if status == .waitingToPlayAtSpecifiedRate {
                    self.phase = .waiting
                    self.scheduleTimeout()
                } else {
                    self.phase = .ready
                    self.cancelTimeout()
                    if status == .paused {
                        if self.isBoosted { self.isBoosted = false }
                        self.checkpoint()
                    }
                }
            }.store(in: &observations)
        NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                guard let self, let item, item === self.player?.currentItem else { return }
                self.handleVariantFailure()
            }.store(in: &observations)
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                guard let self, let item, item === self.player?.currentItem, self.active else { return }
                guard self.shouldLoopCurrentItem else { return }
                self.player?.seek(to: .zero) { [weak self, weak item] done in
                    Task { @MainActor in
                        guard let self, done, let item, item === self.player?.currentItem,
                              self.active, self.playing else { return }
                        self.player?.play()
                    }
                }
            }.store(in: &observations)
        Timer.publish(every: 5, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in
                if self?.player?.timeControlStatus == .playing { self?.checkpoint() }
            }.store(in: &observations)
    }

    private func handleVariantFailure() {
        if let fallback = media?.variants.first(where: { !attemptedVariants.contains($0.url) }) {
            captureState()
            releasePlayer()
            prepare(fallback.url)
            return
        }
        fail()
    }

    private var duration: Double {
        if let value = player?.currentItem?.duration.seconds, value.isFinite, value > 0 { return value }
        return Double(media?.duration ?? 0)
    }

    private var finished: Bool {
        duration > 0 && (player?.currentTime().seconds ?? 0) >= duration - 0.1
    }

    private func start(_ item: AVPlayerItem, address: URL) {
        guard phase == .loading, let player else { return }
        let allowResume = options.resumeVideo && media?.isAnimatedGIF != true
        let localResume = progress.movieTime(address, duration: duration, media: media)
        let sharedResume = localResume > 0 ? localResume : (externalResumeLookup?(address, media) ?? 0)
        let seconds = allowResume ? (pendingTime ?? sharedResume) : (pendingTime ?? 0)
        if seconds == 0 || (duration > 0 && seconds >= duration) {
            ready()
        } else {
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            let tolerance = CMTime(seconds: 0.25, preferredTimescale: 600)
            player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self, weak item] _ in
                Task { @MainActor in
                    guard let self, let item, item === self.player?.currentItem else { return }
                    self.ready()
                }
            }
        }
    }

    private func ready() {
        cancelTimeout()
        pendingTime = nil
        phase = .ready
        if active && resume { player?.play() }
        if let status = player?.timeControlStatus {
            playing = status != .paused
            if status == .waitingToPlayAtSpecifiedRate {
                phase = .waiting
                scheduleTimeout()
            }
        }
    }

    private func cancelTimeout() {
        timeout?.cancel()
        timeout = nil
        if slow { slow = false }
    }

    private func scheduleTimeout() {
        guard active, timeout == nil else { return }
        let slowDelay = slowAfter
        let remaining = failAfter > slowAfter ? failAfter - slowAfter : .zero
        timeout = Task { [weak self] in
            do {
                try await Task.sleep(for: slowDelay)
                self?.slow = true
                if remaining > .zero { try await Task.sleep(for: remaining) }
            } catch { return }
            self?.handleVariantFailure()
        }
    }

    func setActive(_ value: Bool) {
        guard active != value else { return }
        active = value
        guard let player else { return }
        if value {
            if phase == .loading { scheduleTimeout() }
            else if resume { player.play() }
        } else if !isPictureInPictureActive {
            cancelTimeout()
            if phase != .loading { resume = player.timeControlStatus != .paused }
            checkpoint()
            player.pause()
        }
    }

    private func checkpoint() {
        guard options.resumeVideo, phase != .loading, let player, let url, media?.isAnimatedGIF != true else { return }
        let current = player.currentTime().seconds
        progress.rememberMovie(url, seconds: current, duration: duration, media: media)
        onProgressSaved?(url, media, current, duration, finished)
    }

    private func captureState() {
        guard let player else { return }
        muted = player.isMuted
        guard phase != .loading else { return }
        if active { resume = player.timeControlStatus != .paused }
        let time = player.currentTime().seconds
        if time.isFinite, time >= 0 { pendingTime = finished ? 0 : time }
    }

    func stop() {
        guard let url else { return }
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimerMinutes = nil
        isBoosted = false
        captureState()
        let key = media?.movieURL ?? url
        if resume || finished { paused.remove(key) }
        else { paused.insert(key) }
        releasePlayer()
        self.url = nil
        media = nil
        inlineID = nil
        inlineSurface = nil
        pendingTime = nil
        attemptedVariants.removeAll()
        isPictureInPictureActive = false
        NXSharedAudioSession.shared.release(owner: audioSessionOwner)
    }

    private func fail() {
        captureState()
        releasePlayer()
        phase = .failed
        NXSharedAudioSession.shared.release(owner: audioSessionOwner)
    }

    private func updateLiveResolution(from item: AVPlayerItem) {
        if let label = Self.resolutionLabel(for: item.presentationSize), liveResolution != label {
            liveResolution = label
        }
    }

    private func releasePlayer() {
        cancelTimeout()
        observations.removeAll()
        checkpoint()
        player?.cancelPendingPrerolls()
        player?.currentItem?.cancelPendingSeeks()
        player?.pause()
        player?.currentItem?.asset.cancelLoading()
        player?.replaceCurrentItem(with: nil)
        player = nil
        activeItemCancel?()
        activeItemCancel = nil
        playing = false
        liveResolution = nil
    }
}

private struct ReaderMovieSurface: UIViewRepresentable {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }
    @ObservedObject var playback: ReaderPlayback

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.backgroundColor = .black
        if let layer = view.layer as? AVPlayerLayer {
            layer.videoGravity = .resizeAspect
            layer.player = playback.player
        }
        playback.inlineSurface = view
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        guard let layer = view.layer as? AVPlayerLayer else { return }
        layer.videoGravity = .resizeAspect
        layer.player = playback.player
        playback.inlineSurface = view
    }

    static func dismantleUIView(_ view: Surface, coordinator: ()) {
        (view.layer as? AVPlayerLayer)?.player = nil
    }
}

struct ReaderQualityMenu: View {
    @ObservedObject var playback: ReaderPlayback

    var body: some View {
        if let rawOptions = playback.media?.variants, rawOptions.count > 1,
           let selected = rawOptions.first(where: { $0.url == playback.url }) {
            let options = rawOptions.filter(\.adaptive) + rawOptions.filter { !$0.adaptive }
            Menu {
                ForEach(options.indices, id: \.self) { i in
                    let option = options[i]
                    let same = options.filter { $0.label == option.label }.count > 1
                    let base = option.menuLabel(liveResolution: selected == option ? playback.liveResolution : nil)
                    let label = same ? "\(base)（\(i + 1)）" : base
                    Button { playback.changeQuality(option) } label: {
                        if selected == option { Label(label, systemImage: "checkmark") }
                        else { Text(label) }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(selected.pillLabel(liveResolution: playback.liveResolution))
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .font(.caption.bold()).monospacedDigit().lineLimit(1)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(.black.opacity(0.65), in: Capsule()).frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .foregroundStyle(.white)
            .accessibilityLabel("视频画质")
            .accessibilityValue(selected.menuLabel(liveResolution: playback.liveResolution))
            .accessibilityIdentifier("reader.quality")
        }
    }
}

struct ReaderSuperResolutionMenu: View {
    @ObservedObject var playback: ReaderPlayback

    var body: some View {
        if playback.superResolutionFactory != nil,
           let media = playback.media, media.movieURL != nil, !media.isAnimatedGIF {
            Menu {
                Section("Metal GPU 实时超分") {
                    if playback.superResolutionMode != .off {
                        if playback.srHeatLimited {
                            Text("设备温度较高，已自动暂停超分")
                        } else if playback.srPowerSaving {
                            Text("低电量模式下已自动暂停超分")
                        } else if playback.srBypassedForHD {
                            Text("原画 ≥1080p，自动旁路省电")
                        } else if let tag = playback.srResolutionTag, !tag.isEmpty {
                            Text("实时超分：\(tag)")
                        }
                    }
                    ForEach(ReaderSuperResolutionMode.allCases, id: \.self) { mode in
                        Button {
                            playback.setSuperResolutionMode(mode)
                        } label: {
                            if playback.superResolutionMode == mode {
                                Label(mode.label, systemImage: "checkmark")
                            } else {
                                Text(mode.label)
                            }
                        }
                    }
                    if playback.effectiveSuperResolutionMode != .off && !playback.srBypassedForHD {
                        Divider()
                        Button {
                            playback.superResolutionSplitCompare.toggle()
                        } label: {
                            if playback.superResolutionSplitCompare {
                                Label("50/50 分屏对比（已开启）", systemImage: "checkmark")
                            } else {
                                Label("50/50 分屏对比", systemImage: "rectangle.split.2x1")
                            }
                        }
                    }
                }
            } label: {
                let badgeText: String = {
                    if playback.superResolutionMode == .off { return "SR" }
                    if playback.srHeatLimited { return nxL("温控暂停") }
                    if playback.srPowerSaving { return nxL("省电暂停") }
                    return playback.srResolutionTag ?? playback.superResolutionMode.shortLabel
                }()
                HStack(spacing: 4) {
                    Image(systemName: playback.effectiveSuperResolutionMode == .off ? "sparkles" : "wand.and.stars")
                        .font(.caption2.bold())
                    Text(badgeText)
                }
                .font(.caption.bold()).monospacedDigit().lineLimit(1)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(
                    (playback.effectiveSuperResolutionMode == .off ? Color.black.opacity(0.65) : Color.accentColor.opacity(0.85)),
                    in: Capsule()
                )
                .overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 1))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .foregroundStyle(.white)
            .accessibilityLabel("视频 GPU 实时超分")
            .accessibilityValue(playback.superResolutionMode.label)
            .accessibilityIdentifier("reader.superResolution")
        }
    }
}

struct ReaderSpeedMenu: View {
    @ObservedObject var playback: ReaderPlayback

    private func label(for speed: Float) -> String {
        switch speed {
        case 0.75: return "0.75×"
        case 1.0: return "1×"
        case 1.25: return "1.25×"
        case 1.5: return "1.5×"
        case 2.0: return "2×"
        default: return String(format: "%.3g×", speed)
        }
    }

    var body: some View {
        if let media = playback.media, media.movieURL != nil, !media.isAnimatedGIF {
            Menu {
                Section("播放倍速") {
                    ForEach(ReaderPlayback.speeds, id: \.self) { speed in
                        Button { playback.setRate(speed) } label: {
                            if playback.rate == speed {
                                Label(label(for: speed), systemImage: "checkmark")
                            } else {
                                Text(label(for: speed))
                            }
                        }
                    }
                }
                Section("播放选项") {
                    Button {
                        playback.setRepeatVideo(!playback.options.repeatVideo)
                    } label: {
                        if playback.options.repeatVideo {
                            Label("单段循环（已开启）", systemImage: "checkmark")
                        } else {
                            Label("单段循环", systemImage: "repeat")
                        }
                    }
                }
                Section("定时关闭") {
                    ForEach([0, 15, 30, 60], id: \.self) { minutes in
                        Button {
                            playback.scheduleSleepTimer(minutes: minutes == 0 ? nil : minutes)
                        } label: {
                            let active = (minutes == 0 && playback.sleepTimerMinutes == nil) || playback.sleepTimerMinutes == minutes
                            let title = minutes == 0 ? "关闭定时" : "\(minutes) 分钟后暂停"
                            if active { Label(title, systemImage: "checkmark") } else { Text(title) }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(label(for: playback.rate))
                    if let minutes = playback.sleepTimerMinutes {
                        Image(systemName: "moon.zzz.fill").font(.caption2)
                        Text("\(minutes)m").font(.caption2)
                    }
                }
                .font(.caption.bold()).monospacedDigit().lineLimit(1)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(.black.opacity(0.65), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 1))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .foregroundStyle(.white)
            .accessibilityLabel("播放倍速与定时关闭")
            .accessibilityValue(label(for: playback.rate))
            .accessibilityIdentifier("reader.speed")
        }
    }
}

struct ReaderInlineMovie: View {
    let item: ReaderPost.Media
    @ObservedObject var playback: ReaderPlayback
    var onStart: (() -> Void)? = nil
    let expand: () -> Void
    private let id: UUID

    static func stableID(for item: ReaderPost.Media) -> UUID {
        let seed = item.mediaID ?? item.movie ?? item.artwork
        let digest = Array(SHA256.hash(data: Data(seed.utf8)))
        return UUID(uuid: (
            digest[0], digest[1], digest[2], digest[3],
            digest[4], digest[5], (digest[6] & 0x0F) | 0x50, digest[7],
            (digest[8] & 0x3F) | 0x80, digest[9], digest[10], digest[11],
            digest[12], digest[13], digest[14], digest[15]
        ))
    }

    init(item: ReaderPost.Media, playback: ReaderPlayback, id: UUID? = nil,
         onStart: (() -> Void)? = nil, expand: @escaping () -> Void) {
        self.item = item
        self.playback = playback
        self.onStart = onStart
        self.expand = expand
        self.id = id ?? Self.stableID(for: item)
    }

    private func clock(_ seconds: Double) -> String {
        NXMediaFormatting.clock(seconds)
    }

    var body: some View {
        ZStack {
            if playback.inlineID == id {
                Color.black
                ReaderMovieSurface(playback: playback)
                    .id(playback.player.map(ObjectIdentifier.init))
                ReaderMovieStatus(playback: playback, allowsQualitySwitch: false)
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Spacer()
                        control("arrow.up.left.and.arrow.down.right", nxL("全屏播放"), action: expand)
                    }
                    Spacer(minLength: 0)
                    if let player = playback.player, playback.phase != .loading {
                        HStack(spacing: 0) {
                            control(playback.playing ? "pause.fill" : "play.fill",
                                    playback.playing ? nxL("暂停") : nxL("播放"), action: playback.togglePlay)
                            if playback.playing {
                                TimelineView(.periodic(from: .now, by: 1)) { _ in
                                    Text(clock(player.currentTime().seconds))
                                        .font(.caption.bold()).monospacedDigit()
                                        .padding(.horizontal, 7).padding(.vertical, 4)
                                        .background(.black.opacity(0.65), in: Capsule())
                                }
                            } else {
                                Text(clock(player.currentTime().seconds))
                                    .font(.caption.bold()).monospacedDigit()
                                    .padding(.horizontal, 7).padding(.vertical, 4)
                                    .background(.black.opacity(0.65), in: Capsule())
                            }
                            Spacer()
                            #if !(targetEnvironment(simulator) && NX_READER_SILENT)
                            control(playback.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                    playback.muted ? nxL("取消静音") : nxL("静音"), action: playback.toggleMute)
                            #endif
                        }
                    }
                }
                .padding(4).foregroundStyle(.white).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            } else {
                Button {
                    onStart?()
                    playback.select(
                        item.preferredPlaybackURL(preferMP4: playback.qualityPreference.prefersMP4),
                        active: true,
                        media: item,
                        inlineID: id
                    )
                } label: {
                    ReaderThumbnail(item: item, fitVideo: true)
                }
                .accessibilityLabel("在时间线播放视频，" + item.description)
                .accessibilityIdentifier("reader.media.\(item.artwork)")
            }
        }
        .onDisappear {
            guard playback.inlineID == id else { return }
            DispatchQueue.main.async {
                playback.stopInline(id)
            }
        }
    }

    private func control(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .bold))
                .frame(width: 34, height: 34).background(.black.opacity(0.65), in: Circle())
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }
}

struct ReaderMovie: View {
    @ObservedObject var playback: ReaderPlayback
    var onSingleTap: (() -> Void)? = nil
    var onPullDown: ((CGFloat, Bool) -> Void)? = nil
    var onOpenWebFallback: (() -> Void)? = nil
    @State private var hudText: String? = nil
    @State private var hudTask: Task<Void, Never>? = nil
    @State private var brightnessDim: Double = 0
    @State private var scrubPreviewTime: Double? = nil

    private func showHUD(_ text: String, persistent: Bool = false) {
        hudTask?.cancel()
        hudText = text
        guard !persistent else { return }
        hudTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { hudText = nil }
        }
    }

    private func clock(_ seconds: Double) -> String {
        NXMediaFormatting.clock(seconds)
    }

    var body: some View {
        ZStack {
            if let player = playback.player {
                ReaderAVPlayerRepresentable(
                    player: player,
                    videoGravity: playback.videoGravity,
                    seekStep: playback.options.seekStep,
                    scrubEnabled: playback.options.scrub,
                    isGIF: playback.media?.isAnimatedGIF == true,
                    superResolutionMode: playback.effectiveSuperResolutionMode,
                    superResolutionSplitCompare: playback.superResolutionSplitCompare,
                    superResolutionFactory: playback.superResolutionFactory,
                    scrubRevision: playback.scrubRevision,
                    isPictureInPictureActive: playback.isPictureInPictureActive,
                    onSuperResolutionState: { bypassed, tag in
                        playback.updateSuperResolutionState(bypassed: bypassed, tag: tag)
                    },
                    onSingleTap: { onSingleTap?() },
                    onDoubleTapSeek: { delta in
                        playback.seek(by: delta)
                        let secs = Int(abs(delta))
                        showHUD(delta < 0 ? "« 快退 \(secs) 秒" : "快进 \(secs) 秒 »")
                    },
                    onScrubDelta: { fraction, finished in
                        let base = scrubPreviewTime ?? playback.currentSeconds
                        let span = max(30, min(180, playback.totalDuration > 0 ? playback.totalDuration : 90))
                        let next = max(0, min(playback.totalDuration > 0 ? playback.totalDuration : .greatestFiniteMagnitude,
                                              base + fraction * span))
                        if finished {
                            playback.seek(to: next)
                            scrubPreviewTime = nil
                            hudText = nil
                        } else {
                            scrubPreviewTime = next
                            let total = playback.totalDuration > 0 ? " / \(clock(playback.totalDuration))" : ""
                            showHUD("\(clock(next))\(total)", persistent: true)
                        }
                    },
                    onBrightnessDelta: { delta, finished in
                        let nextDim = min(0.75, max(0.0, brightnessDim - delta))
                        brightnessDim = nextDim
                        let percent = Int(((1.0 - nextDim / 0.75) * 100).rounded())
                        showHUD(nxLF("画面亮度 %lld%%", percent), persistent: !finished)
                    },
                    onPinchFill: { fill in
                        let target: AVLayerVideoGravity = fill ? .resizeAspectFill : .resizeAspect
                        if playback.videoGravity != target {
                            playback.videoGravity = target
                            showHUD(fill ? nxL("铺满画面") : nxL("原始比例"))
                        }
                    },
                    onLongPressBoost: { active in
                        playback.setBoosted(active)
                        if active && playback.isBoosted {
                            showHUD(nxL("2× 倍速播放中"), persistent: true)
                        } else {
                            hudText = nil
                        }
                    },
                    onPullDown: onPullDown,
                    onPiPChanged: { active in
                        playback.isPictureInPictureActive = active
                    }
                )
                .id(ObjectIdentifier(player))
                .accessibilityIdentifier("reader.movie")
            }

            if brightnessDim > 0.01 {
                Color.black.opacity(brightnessDim)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            if let hudText {
                Text(hudText)
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.ultraThinMaterial.opacity(0.9), in: Capsule())
                    .background(.black.opacity(0.45), in: Capsule())
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }

            ReaderMovieStatus(playback: playback, onOpenWebFallback: onOpenWebFallback)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDisappear { hudTask?.cancel() }
    }
}

private struct ReaderAVPlayerRepresentable: UIViewControllerRepresentable {
    let player: AVPlayer
    let videoGravity: AVLayerVideoGravity
    let seekStep: Int
    let scrubEnabled: Bool
    let isGIF: Bool
    let superResolutionMode: ReaderSuperResolutionMode
    var superResolutionSplitCompare: Bool = false
    let superResolutionFactory: (@MainActor () -> any ReaderSuperResolutionHost)?
    let scrubRevision: Int
    let isPictureInPictureActive: Bool
    let onSuperResolutionState: (Bool, String?) -> Void
    let onSingleTap: () -> Void
    let onDoubleTapSeek: (Double) -> Void
    let onScrubDelta: (Double, Bool) -> Void
    let onBrightnessDelta: (Double, Bool) -> Void
    let onPinchFill: (Bool) -> Void
    let onLongPressBoost: (Bool) -> Void
    let onPullDown: ((CGFloat, Bool) -> Void)?
    let onPiPChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.videoGravity = videoGravity
        controller.showsPlaybackControls = !isGIF
        controller.allowsPictureInPicturePlayback = !isGIF
        controller.canStartPictureInPictureAutomaticallyFromInline = !isGIF
        controller.entersFullScreenWhenPlaybackBegins = false
        controller.exitsFullScreenWhenPlaybackEnds = false
        controller.updatesNowPlayingInfoCenter = false
        // Keep AVKit's native PiP/Mute overlay cleanly below our floating top bar.
        controller.additionalSafeAreaInsets = UIEdgeInsets(top: 52, left: 0, bottom: 0, right: 0)
        controller.delegate = context.coordinator
        controller.view.backgroundColor = .black
        controller.loadViewIfNeeded()

        let coordinator = context.coordinator
        coordinator.configureSuperResolution(in: controller)
        let singleTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.cancelsTouchesInView = false
        singleTap.delaysTouchesEnded = false
        singleTap.delegate = coordinator

        let doubleTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = coordinator
        singleTap.require(toFail: doubleTap)

        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = coordinator

        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.handlePinch(_:)))
        pinch.delegate = coordinator

        let longPress = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.45
        longPress.delegate = coordinator

        coordinator.doubleTapGesture = doubleTap
        controller.view.addGestureRecognizer(singleTap)
        controller.view.addGestureRecognizer(doubleTap)
        controller.view.addGestureRecognizer(pan)
        controller.view.addGestureRecognizer(pinch)
        controller.view.addGestureRecognizer(longPress)
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        context.coordinator.parent = self
        if uiViewController.player !== player {
            uiViewController.player = player
        }
        if uiViewController.videoGravity != videoGravity {
            uiViewController.videoGravity = videoGravity
        }
        uiViewController.showsPlaybackControls = !isGIF
        uiViewController.allowsPictureInPicturePlayback = !isGIF
        context.coordinator.doubleTapGesture?.isEnabled = !isGIF && seekStep > 0
        context.coordinator.configureSuperResolution(in: uiViewController)
        if context.coordinator.lastScrubRevision != scrubRevision {
            context.coordinator.lastScrubRevision = scrubRevision
            context.coordinator.srHost?.notifyScrubbed()
        }
    }

    static func dismantleUIViewController(_ uiViewController: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.releaseSuperResolution()
        if !coordinator.parent.isPictureInPictureActive {
            uiViewController.delegate = nil
        }
    }

    final class Coordinator: NSObject, AVPlayerViewControllerDelegate, UIGestureRecognizerDelegate {
        enum PanMode { case seek, brightness, dismiss }

        var parent: ReaderAVPlayerRepresentable
        weak var doubleTapGesture: UITapGestureRecognizer?
        var srHost: (any ReaderSuperResolutionHost)?
        var lastScrubRevision: Int = 0
        private var panMode: PanMode?
        private var pullDistance: CGFloat = 0

        init(parent: ReaderAVPlayerRepresentable) {
            self.parent = parent
            self.lastScrubRevision = parent.scrubRevision
        }

        @MainActor
        func configureSuperResolution(in controller: AVPlayerViewController) {
            guard !parent.isGIF, parent.superResolutionMode != .off,
                  let factory = parent.superResolutionFactory else {
                releaseSuperResolution()
                return
            }
            let host: any ReaderSuperResolutionHost
            if let existing = srHost {
                host = existing
            } else {
                host = factory()
                host.onStateChanged = { [weak self] bypassed, tag in
                    self?.parent.onSuperResolutionState(bypassed, tag)
                }
                srHost = host
            }
            if let overlayView = host.overlayView, overlayView.superview == nil,
               let container = controller.contentOverlayView {
                overlayView.frame = container.bounds
                overlayView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                container.addSubview(overlayView)
            }
            host.configure(
                player: parent.player,
                mode: parent.superResolutionMode,
                videoGravity: parent.videoGravity,
                suspendedForPiP: parent.isPictureInPictureActive,
                splitCompare: parent.superResolutionSplitCompare
            )
        }

        @MainActor
        func releaseSuperResolution() {
            guard let host = srHost else { return }
            srHost = nil
            host.onStateChanged = nil
            host.tearDown()
            host.overlayView?.removeFromSuperview()
            let onState = parent.onSuperResolutionState
            DispatchQueue.main.async {
                onState(false, nil)
            }
        }

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended else { return }
            parent.onSingleTap()
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, !parent.isGIF, parent.seekStep > 0,
                  let view = gesture.view else { return }
            let x = gesture.location(in: view).x
            let width = max(1, view.bounds.width)
            if x < width * 0.4 {
                parent.onDoubleTapSeek(-Double(parent.seekStep))
            } else if x > width * 0.6 {
                parent.onDoubleTapSeek(Double(parent.seekStep))
            } else {
                parent.onSingleTap()
            }
        }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            switch gesture.state {
            case .began:
                pullDistance = 0
                let loc = gesture.location(in: view)
                let vel = gesture.velocity(in: view)
                let width = max(1, view.bounds.width)
                if abs(vel.x) > abs(vel.y) * 1.25 {
                    panMode = (!parent.isGIF && parent.scrubEnabled) ? .seek : nil
                } else if loc.x < width * 0.25 {
                    panMode = parent.scrubEnabled ? .brightness : nil
                } else if vel.y > 0 && loc.x >= width * 0.25 && loc.x <= width * 0.75 {
                    panMode = parent.onPullDown != nil ? .dismiss : nil
                } else {
                    panMode = nil
                }
            case .changed:
                guard let mode = panMode else { return }
                let delta = gesture.translation(in: view)
                gesture.setTranslation(.zero, in: view)
                switch mode {
                case .seek:
                    parent.onScrubDelta(Double(delta.x / max(1, view.bounds.width)), false)
                case .brightness:
                    parent.onBrightnessDelta(Double(-delta.y / max(1, view.bounds.height)), false)
                case .dismiss:
                    pullDistance = max(0, pullDistance + delta.y)
                    parent.onPullDown?(pullDistance, false)
                }
            case .ended, .cancelled, .failed:
                guard let mode = panMode else { return }
                let finished = gesture.state == .ended
                switch mode {
                case .seek:
                    parent.onScrubDelta(0, finished)
                case .brightness:
                    parent.onBrightnessDelta(0, true)
                case .dismiss:
                    parent.onPullDown?(finished ? pullDistance : 0, true)
                }
                panMode = nil
                pullDistance = 0
            default:
                break
            }
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            guard gesture.state == .ended, parent.scrubEnabled else { return }
            if gesture.scale > 1.12 { parent.onPinchFill(true) }
            else if gesture.scale < 0.88 { parent.onPinchFill(false) }
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard !parent.isGIF else { return }
            switch gesture.state {
            case .began: parent.onLongPressBoost(true)
            case .ended, .cancelled, .failed: parent.onLongPressBoost(false)
            default: break
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if UIAccessibility.isVoiceOverRunning { return false }
            guard let view = gestureRecognizer.view else { return true }
            let loc = touch.location(in: view)
            // Keep bottom AVKit transport scrubber & top chrome buttons untouched.
            if loc.y > view.bounds.maxY - 108 || loc.y < 76 { return false }
            var current = touch.view
            while let candidate = current, candidate !== view {
                if candidate is UIControl { return false }
                current = candidate.superview
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if let tap = gestureRecognizer as? UITapGestureRecognizer,
               let other = otherGestureRecognizer as? UITapGestureRecognizer {
                return tap.numberOfTapsRequired == 1 && other.numberOfTapsRequired == 1
            }
            return false
        }

        nonisolated func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self.srHost?.configure(
                        player: self.parent.player,
                        mode: self.parent.superResolutionMode,
                        videoGravity: self.parent.videoGravity,
                        suspendedForPiP: true
                    )
                    self.parent.onPiPChanged(true)
                }
            } else {
                Task { @MainActor in
                    self.srHost?.configure(
                        player: self.parent.player,
                        mode: self.parent.superResolutionMode,
                        videoGravity: self.parent.videoGravity,
                        suspendedForPiP: true
                    )
                    self.parent.onPiPChanged(true)
                }
            }
        }

        nonisolated func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
            Task { @MainActor in self.parent.onPiPChanged(false) }
        }

        nonisolated func playerViewController(
            _ playerViewController: AVPlayerViewController,
            restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
        ) {
            Task { @MainActor in
                self.parent.onPiPChanged(false)
                completionHandler(true)
            }
        }
    }
}

private struct ReaderMovieStatus: View {
    @ObservedObject var playback: ReaderPlayback
    var allowsQualitySwitch = true
    var onOpenWebFallback: (() -> Void)? = nil

    var body: some View {
        switch playback.phase {
        case .loading, .waiting:
            VStack(spacing: 5) {
                ProgressView(playback.phase == .loading ? nxL("正在加载视频") : nxL("正在缓冲")).tint(.white)
                if allowsQualitySwitch && playback.slow && (playback.media?.variants.count ?? 0) > 1 {
                    Text("加载较慢，可切换画质").font(.caption)
                }
            }
            .font(.subheadline).foregroundStyle(.white)
            .padding(10).background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 14))
            .allowsHitTesting(false)
        case .failed:
            VStack(spacing: 8) {
                Text("视频加载失败").font(.subheadline)
                Button("重试", action: playback.retry)
                    .buttonStyle(.bordered).tint(.white)
                    .accessibilityIdentifier("reader.retryMovie")
                if let onOpenWebFallback {
                    Button(action: onOpenWebFallback) {
                        Label("临时在网页版播放", systemImage: "safari")
                            .font(.footnote.weight(.medium))
                    }
                    .buttonStyle(.bordered).tint(.white)
                    .accessibilityIdentifier("reader.movie.webFallback")
                }
            }
            .foregroundStyle(.white)
            .padding(14)
            .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 16))
        case .ready: EmptyView()
        }
    }
}
