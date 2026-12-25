import Foundation
import AVFoundation
import CoreVideo
import Metal
import MetalKit
import UIKit

/// Live source -> Metal upscaled render resolution metrics for player HUD display.
struct SRResolutionInfo: Equatable {
    let sourceWidth: Int
    let sourceHeight: Int
    let outputWidth: Int
    let outputHeight: Int

    var sourceShortEdge: Int { min(sourceWidth, sourceHeight) }
    var outputShortEdge: Int { min(outputWidth, outputHeight) }

    var compactTag: String {
        if sourceShortEdge > 0 && outputShortEdge > 0 {
            return "\(sourceShortEdge)→\(outputShortEdge)p"
        }
        return outputShortEdge > 0 ? "\(outputShortEdge)p" : ""
    }

    var detailDescription: String {
        "\(sourceWidth)×\(sourceHeight) → \(outputWidth)×\(outputHeight)"
    }
}

/// Byte-identical uniform buffer shared between Swift and our Metal fragment/vertex shaders (40 bytes).
private struct SRUniforms {
    var texelSize: SIMD2<Float>   // offset 0  (8 bytes)
    var mode: Int32               // offset 8  (4 bytes): 0=passthrough, 1=realistic(Catmull-Rom+RCAS), 2=anime(Anime4K)
    var splitX: Float             // offset 12 (4 bytes): <=0 full SR, 0.5 vertical 50/50 compare
    var rotation: Int32           // offset 16 (4 bytes): 0=0°, 1=90°CW, 2=180°, 3=270°CW
    var strength: Float           // offset 20 (4 bytes): 0.65=soft, 1.0=balanced, 1.38=strong
    var scale: SIMD2<Float>       // offset 24 (8 bytes): NDC quad scale (aspect-fit / aspect-fill / resize)
    var colorSpace: Int32         // offset 32 (4 bytes): 0=BT.709 video, 1=BT.709 full, 2=BT.601 video, 3=BT.601 full, 4=BT.2020 video, 5=BT.2020 full
    var padding: Int32 = 0        // offset 36 (4 bytes): keep 8-byte alignment
}

/// Process-wide Metal device, queue, and asynchronously compiled BGRA + NV12 pipeline cache.
/// Eliminates the 50–300ms main-thread shader compilation stall on first activation.
@MainActor
private final class MetalSRPipelineCache {
    static let shared = MetalSRPipelineCache()

    enum State {
        case idle
        case compiling
        case ready
        case failed
    }

    let device: MTLDevice?
    let commandQueue: MTLCommandQueue?
    private(set) var bgraPipelineState: MTLRenderPipelineState?
    private(set) var nv12PipelineState: MTLRenderPipelineState?
    private(set) var state: State = .idle
    private var waiters: [() -> Void] = []

    private init() {
        let dev = MTLCreateSystemDefaultDevice()
        self.device = dev
        self.commandQueue = dev?.makeCommandQueue()
        if dev == nil {
            self.state = .failed
        }
    }

    var isUsable: Bool {
        device != nil && commandQueue != nil && state != .failed
    }

    func prepareAsync(onReady: @escaping () -> Void) {
        switch state {
        case .ready:
            onReady()
        case .failed:
            break
        case .compiling:
            waiters.append(onReady)
        case .idle:
            guard let dev = device else {
                state = .failed
                return
            }
            state = .compiling
            waiters.append(onReady)
            let source = MetalSuperResolutionOverlay.metalShaderSource
            Task.detached(priority: .userInitiated) {
                let compiled = Self.compilePipelines(device: dev, source: source)
                await MainActor.run {
                    if let bgra = compiled.bgra, let nv12 = compiled.nv12 {
                        self.bgraPipelineState = bgra
                        self.nv12PipelineState = nv12
                        self.state = .ready
                    } else if let bgra = compiled.bgra {
                        self.bgraPipelineState = bgra
                        self.nv12PipelineState = nil
                        self.state = .ready
                    } else {
                        self.state = .failed
                    }
                    let callbacks = self.waiters
                    self.waiters.removeAll()
                    if self.state == .ready {
                        for cb in callbacks { cb() }
                    }
                }
            }
        }
    }

    private nonisolated static func compilePipelines(
        device: MTLDevice,
        source: String
    ) -> (bgra: MTLRenderPipelineState?, nv12: MTLRenderPipelineState?) {
        let library: MTLLibrary?
        if let bundled = device.makeDefaultLibrary(),
           bundled.makeFunction(name: "srVertex") != nil,
           bundled.makeFunction(name: "srFragment") != nil {
            library = bundled
        } else {
            library = try? device.makeLibrary(source: source, options: nil)
        }
        guard let library, let vFunc = library.makeFunction(name: "srVertex") else {
            return (nil, nil)
        }

        func makePipeline(fragmentName: String) -> MTLRenderPipelineState? {
            guard let fFunc = library.makeFunction(name: fragmentName) else { return nil }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vFunc
            desc.fragmentFunction = fFunc
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            return try? device.makeRenderPipelineState(descriptor: desc)
        }

        return (
            bgra: makePipeline(fragmentName: "srFragment"),
            nv12: makePipeline(fragmentName: "srFragmentNV12")
        )
    }
}

/// MTKView subclass that always locks `contentScaleFactor` to the screen's native physical pixel scale (e.g. 3x Retina).
private final class NativeScaleMTKView: MTKView {
    override func didMoveToWindow() {
        super.didMoveToWindow()
        applyNativeScale()
    }

    func applyNativeScale() {
        let nativeScale = window?.windowScene?.screen.nativeScale ?? traitCollection.displayScale
        let resolved = max(1.0, nativeScale)
        if abs(contentScaleFactor - resolved) > 0.01 {
            contentScaleFactor = resolved
        }
    }
}

/// Zero-copy Metal real-time video super-resolution overlay mounted inside `AVPlayerViewController.contentOverlayView`.
/// Works seamlessly on BOTH HLS `.m3u8` streams and progressive `.mp4` streams while preserving all native iOS playback controls.
///
/// Key efficiency & quality features:
/// - Background-compiled shader pipeline cache (0ms main-thread stall on first activation).
/// - NV12 dual-plane (`420v`/`420f`) direct GPU input (~60% lower video texture memory bandwidth vs BGRA, with accurate Rec.709/BT.601/BT.2020 color conversion) plus seamless BGRA fallback.
/// - Single-layer rendering (`suppressesPlayerRendering = true` once first GPU frame is ready; restored automatically when off/PiP/HD-bypassed) with dedicated subtitle caption overlay above `MTKView`.
/// - Zero idle GPU submits and true 0Hz `mtkView.isPaused = true` while paused (on-demand scrub refresh via `AVPlayerItemTimeJumped`).
/// - Periodic `CVMetalTextureCacheFlush` to bound IOSurface residency during long sessions.
/// - Aspect-fit & aspect-fill (`videoGravity`) support + automatic >=1080p HD bypass.
@MainActor
final class MetalSuperResolutionOverlay: NSObject, MTKViewDelegate, AVPlayerItemLegibleOutputPushDelegate {
    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private var bgraPipelineState: MTLRenderPipelineState?
    private var nv12PipelineState: MTLRenderPipelineState?
    private var textureCache: CVMetalTextureCache?
    private var memoryWarningObserver: NSObjectProtocol?
    private var timeJumpedObserver: NSObjectProtocol?
    private var resignActiveObserver: NSObjectProtocol?
    private var enterBackgroundObserver: NSObjectProtocol?
    private var becomeActiveObserver: NSObjectProtocol?
    private var isAppActive: Bool = true
    private var lastCommandBuffer: MTLCommandBuffer?

    let mtkView: MTKView?
    private var subtitleContainer: UIView?
    private var subtitleLabel: UILabel?
    private weak var player: AVPlayer?
    private weak var attachedItem: AVPlayerItem?
    private var videoOutput: AVPlayerItemVideoOutput?
    private var legibleOutput: AVPlayerItemLegibleOutput?
    private var timeControlObservation: NSKeyValueObservation?
    private var presentationSizeObservation: NSKeyValueObservation?

    private var currentCVTexture0: CVMetalTexture?
    private var currentCVTexture1: CVMetalTexture?
    private var currentTexture0: MTLTexture?
    private var currentTexture1: MTLTexture?
    private var currentFrameIsNV12: Bool = false
    private var currentColorSpaceID: Int32 = 0
    private var currentRotation: Int32 = 0
    private var nominalVideoFPS: Int = 60
    private var needsRedraw: Bool = true
    private var hasDeliveredFirstFrame: Bool = false
    private var framesSinceCacheFlush: Int = 0
    private var pendingPausedScrubFrames: Int = 0
    private static let cacheFlushIntervalFrames = 120

    private(set) var isBypassedForHD: Bool = false {
        didSet {
            if oldValue != isBypassedForHD {
                onBypassStateChanged?(isBypassedForHD)
            }
        }
    }

    private(set) var currentResolutionInfo: SRResolutionInfo? {
        didSet {
            if oldValue != currentResolutionInfo {
                onResolutionInfoChanged?(currentResolutionInfo)
            }
        }
    }

    var onBypassStateChanged: ((Bool) -> Void)?
    var onResolutionInfoChanged: ((SRResolutionInfo?) -> Void)?

    var mode: VideoSuperResolutionMode = .off {
        didSet {
            if oldValue != mode {
                needsRedraw = true
                syncActiveState()
            }
        }
    }

    var strength: VideoSuperResolutionStrength = .balanced {
        didSet {
            if oldValue != strength {
                needsRedraw = true
                requestImmediateRedrawIfActive()
            }
        }
    }

    var autoBypassHD: Bool = true {
        didSet {
            if oldValue != autoBypassHD {
                needsRedraw = true
                evaluateHDBypassAndSync()
            }
        }
    }

    var splitCompare: Bool = false {
        didSet {
            if oldValue != splitCompare {
                needsRedraw = true
                requestImmediateRedrawIfActive()
            }
        }
    }

    /// Controls aspect-fit vs pinch-to-fill cropping to stay aligned with `AVPlayerViewController.videoGravity`.
    var videoGravity: AVLayerVideoGravity = .resizeAspect {
        didSet {
            if oldValue != videoGravity {
                needsRedraw = true
                requestImmediateRedrawIfActive()
            }
        }
    }

    var isSuspendedForPiP: Bool = false {
        didSet {
            if oldValue != isSuspendedForPiP {
                needsRedraw = true
                syncActiveState()
                if isSuspendedForPiP {
                    drainInFlightCommandBuffer()
                }
            }
        }
    }

    override init() {
        let shared = MetalSRPipelineCache.shared
        self.device = shared.device
        self.commandQueue = shared.commandQueue
        self.bgraPipelineState = shared.bgraPipelineState
        self.nv12PipelineState = shared.nv12PipelineState

        if let dev = shared.device, shared.isUsable {
            var cache: CVMetalTextureCache?
            CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &cache)
            self.textureCache = cache

            let view = NativeScaleMTKView(frame: .zero, device: dev)
            view.colorPixelFormat = .bgra8Unorm
            view.framebufferOnly = true
            view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            view.preferredFramesPerSecond = 60
            view.isUserInteractionEnabled = false
            view.isOpaque = true
            view.backgroundColor = .black
            view.isHidden = true
            view.isPaused = true
            view.enableSetNeedsDisplay = false

            let subContainer = UIView()
            subContainer.translatesAutoresizingMaskIntoConstraints = false
            subContainer.backgroundColor = UIColor.black.withAlphaComponent(0.68)
            subContainer.layer.cornerRadius = 8
            subContainer.layer.cornerCurve = .continuous
            subContainer.clipsToBounds = true
            subContainer.isUserInteractionEnabled = false
            subContainer.isHidden = true

            let label = UILabel()
            label.translatesAutoresizingMaskIntoConstraints = false
            label.numberOfLines = 0
            label.textAlignment = .center
            label.textColor = .white
            label.font = UIFont.preferredFont(forTextStyle: .callout)
            label.adjustsFontForContentSizeCategory = true
            label.isUserInteractionEnabled = false

            subContainer.addSubview(label)
            view.addSubview(subContainer)
            NSLayoutConstraint.activate([
                label.topAnchor.constraint(equalTo: subContainer.topAnchor, constant: 6),
                label.bottomAnchor.constraint(equalTo: subContainer.bottomAnchor, constant: -6),
                label.leadingAnchor.constraint(equalTo: subContainer.leadingAnchor, constant: 10),
                label.trailingAnchor.constraint(equalTo: subContainer.trailingAnchor, constant: -10),
                subContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                subContainer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -56),
                subContainer.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
                subContainer.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20)
            ])

            self.subtitleContainer = subContainer
            self.subtitleLabel = label
            self.mtkView = view
        } else {
            self.mtkView = nil
        }

        super.init()
        self.isAppActive = (UIApplication.shared.applicationState == .active)
        self.mtkView?.delegate = self

        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleMemoryWarning()
            }
        }

        // iOS immediately kills processes that submit Metal GPU work after resigning active / entering background.
        // Observe synchronously on .main (no async Task hop) and drain any in-flight command buffer before returning.
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.suspendForBackgroundTransition()
            }
        }

        enterBackgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.suspendForBackgroundTransition()
            }
        }

        becomeActiveObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.resumeFromBackgroundTransition()
            }
        }

        if shared.isUsable && shared.state != .ready {
            shared.prepareAsync { [weak self] in
                guard let self else { return }
                self.bgraPipelineState = MetalSRPipelineCache.shared.bgraPipelineState
                self.nv12PipelineState = MetalSRPipelineCache.shared.nv12PipelineState
                self.needsRedraw = true
                self.syncActiveState()
            }
        }
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
        if let timeJumpedObserver {
            NotificationCenter.default.removeObserver(timeJumpedObserver)
        }
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
        }
        if let enterBackgroundObserver {
            NotificationCenter.default.removeObserver(enterBackgroundObserver)
        }
        if let becomeActiveObserver {
            NotificationCenter.default.removeObserver(becomeActiveObserver)
        }
    }

    var isSupported: Bool {
        mtkView != nil && textureCache != nil && MetalSRPipelineCache.shared.isUsable
    }

    private var hasCompiledPipeline: Bool {
        bgraPipelineState != nil || nv12PipelineState != nil
    }

    private var canSubmitGPUWork: Bool {
        isAppActive && UIApplication.shared.applicationState == .active
    }

    private var isEffectivelyActive: Bool {
        canSubmitGPUWork && (mode != .off) && !isSuspendedForPiP && !isBypassedForHD && (player != nil) && hasCompiledPipeline
    }

    private func drainInFlightCommandBuffer() {
        if let buffer = lastCommandBuffer {
            lastCommandBuffer = nil
            if buffer.status == .committed || buffer.status == .scheduled {
                buffer.waitUntilCompleted()
            }
        }
    }

    private func suspendForBackgroundTransition() {
        isAppActive = false
        pendingPausedScrubFrames = 0
        videoOutput?.suppressesPlayerRendering = false
        mtkView?.isPaused = true
        mtkView?.isHidden = true
        drainInFlightCommandBuffer()
    }

    private func resumeFromBackgroundTransition() {
        isAppActive = (UIApplication.shared.applicationState == .active)
        needsRedraw = true
        syncActiveState()
    }

    func attach(to player: AVPlayer?) {
        if self.player !== player {
            timeControlObservation?.invalidate()
            timeControlObservation = nil
            detachOutput()
            self.player = player
            if let player {
                timeControlObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] _, _ in
                    Task { @MainActor in
                        self?.updatePreferredFrameRate()
                    }
                }
            }
        }
        attachOutputIfNeeded()
        evaluateHDBypassAndSync()
    }

    /// Call after programmatic seek/scrub while paused to refresh the paused Metal frame immediately
    /// without running a continuous background display-link timer.
    func notifyScrubbed() {
        guard isEffectivelyActive, let mtkView else { return }
        needsRedraw = true
        if player?.timeControlStatus == .paused {
            pendingPausedScrubFrames = 24
            mtkView.preferredFramesPerSecond = 30
            mtkView.isPaused = false
        } else {
            mtkView.draw()
        }
    }

    func tearDown() {
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        pendingPausedScrubFrames = 0
        mtkView?.isPaused = true
        mtkView?.isHidden = true
        clearSubtitles()
        drainInFlightCommandBuffer()
        detachOutput()
        if let cache = textureCache {
            CVMetalTextureCacheFlush(cache, 0)
        }
        player = nil
        isBypassedForHD = false
        currentResolutionInfo = nil
    }

    private func handleMemoryWarning() {
        if !isEffectivelyActive {
            drainInFlightCommandBuffer()
            currentTexture0 = nil
            currentTexture1 = nil
            currentCVTexture0 = nil
            currentCVTexture1 = nil
            hasDeliveredFirstFrame = false
        }
        if let cache = textureCache {
            CVMetalTextureCacheFlush(cache, 0)
        }
        framesSinceCacheFlush = 0
    }

    private func requestImmediateRedrawIfActive() {
        guard isEffectivelyActive, let mtkView, mtkView.window != nil, currentTexture0 != nil else { return }
        mtkView.draw()
    }

    private func updatePreferredFrameRate() {
        guard let mtkView else { return }
        guard isEffectivelyActive else {
            pendingPausedScrubFrames = 0
            mtkView.isPaused = true
            return
        }
        let isPausedPlayback = (player?.timeControlStatus == .paused)
        if isPausedPlayback {
            // Stop display-link polling completely when paused (0Hz) unless draining an active scrub jump.
            if pendingPausedScrubFrames > 0 {
                mtkView.preferredFramesPerSecond = 30
                mtkView.isPaused = false
            } else {
                if currentTexture0 != nil && needsRedraw && mtkView.window != nil && canSubmitGPUWork {
                    mtkView.draw()
                }
                mtkView.isPaused = true
            }
        } else {
            pendingPausedScrubFrames = 0
            if mtkView.preferredFramesPerSecond != nominalVideoFPS {
                mtkView.preferredFramesPerSecond = nominalVideoFPS
            }
            if mtkView.isPaused {
                mtkView.isPaused = false
            }
        }
    }

    private func evaluateHDBypassAndSync() {
        let shouldBypass: Bool
        if mode != .off && autoBypassHD {
            let shortEdge = currentVideoShortEdge()
            shouldBypass = (shortEdge >= 1080)
        } else {
            shouldBypass = false
        }
        if isBypassedForHD != shouldBypass {
            isBypassedForHD = shouldBypass
        }
        syncActiveState()
    }

    private func currentVideoShortEdge() -> Int {
        if let size = attachedItem?.presentationSize,
           size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 {
            let shortEdge = min(size.width, size.height)
            if shortEdge < 65_536 {
                return Int(round(shortEdge))
            }
        }
        if let tex = currentTexture0 {
            return min(tex.width, tex.height)
        }
        return 0
    }

    private func syncActiveState() {
        guard let mtkView, isSupported else { return }
        if mode != .off && !hasCompiledPipeline {
            MetalSRPipelineCache.shared.prepareAsync { [weak self] in
                guard let self else { return }
                self.bgraPipelineState = MetalSRPipelineCache.shared.bgraPipelineState
                self.nv12PipelineState = MetalSRPipelineCache.shared.nv12PipelineState
                self.needsRedraw = true
                self.syncActiveState()
            }
        }
        let active = isEffectivelyActive
        if active {
            attachOutputIfNeeded()
            if let nativeView = mtkView as? NativeScaleMTKView {
                nativeView.applyNativeScale()
            }
            mtkView.isHidden = false
            updatePreferredFrameRate()
            // Suppress underlying AVPlayerLayer double-compositing once we have a valid GPU frame
            videoOutput?.suppressesPlayerRendering = hasDeliveredFirstFrame
            if currentTexture0 != nil && needsRedraw && mtkView.window != nil && canSubmitGPUWork {
                mtkView.draw()
            }
        } else {
            // Immediately restore native AVPlayerLayer rendering when SR is off, bypassed for HD, or in PiP
            videoOutput?.suppressesPlayerRendering = false
            pendingPausedScrubFrames = 0
            mtkView.isPaused = true
            mtkView.isHidden = true
            clearSubtitles()
            currentResolutionInfo = nil
        }
    }

    private func clearSubtitles() {
        subtitleLabel?.attributedText = nil
        subtitleLabel?.text = nil
        subtitleContainer?.isHidden = true
    }

    private func detachOutput() {
        presentationSizeObservation?.invalidate()
        presentationSizeObservation = nil
        if let timeJumpedObserver {
            NotificationCenter.default.removeObserver(timeJumpedObserver)
            self.timeJumpedObserver = nil
        }
        if let item = attachedItem {
            if let output = videoOutput {
                output.suppressesPlayerRendering = false
                item.remove(output)
            }
            if let legibleOutput {
                legibleOutput.setDelegate(nil, queue: nil)
                item.remove(legibleOutput)
            }
        }
        attachedItem = nil
        videoOutput = nil
        legibleOutput = nil
        currentTexture0 = nil
        currentTexture1 = nil
        drainInFlightCommandBuffer()
        currentCVTexture0 = nil
        currentCVTexture1 = nil
        currentFrameIsNV12 = false
        currentRotation = 0
        nominalVideoFPS = 60
        hasDeliveredFirstFrame = false
        framesSinceCacheFlush = 0
        needsRedraw = true
        clearSubtitles()
        if let cache = textureCache {
            CVMetalTextureCacheFlush(cache, 0)
        }
    }

    private func attachOutputIfNeeded() {
        guard let item = player?.currentItem else {
            detachOutput()
            return
        }
        if attachedItem === item && videoOutput != nil {
            return
        }
        detachOutput()

        let preferNV12 = (nv12PipelineState != nil || MetalSRPipelineCache.shared.state != .ready)
        let pixelFormat = preferNV12
            ? Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            : Int(kCVPixelFormatType_32BGRA)
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: attrs)
        // Start with false so the first frame never flashes black on unusual streams;
        // flipped to true as soon as Metal renders its first zero-copy texture.
        output.suppressesPlayerRendering = false
        item.add(output)

        // Mirror closed captions / WebVTT subtitles above MTKView so suppressing AVPlayerLayer never hides captions.
        let captions = AVPlayerItemLegibleOutput()
        captions.suppressesPlayerRendering = false
        captions.setDelegate(self, queue: .main)
        item.add(captions)

        attachedItem = item
        videoOutput = output
        legibleOutput = captions
        currentRotation = 0
        nominalVideoFPS = 60
        hasDeliveredFirstFrame = false
        needsRedraw = true

        timeJumpedObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemTimeJumped,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.notifyScrubbed()
            }
        }

        // Watch dynamic HLS ABR resolution changes (e.g. 720p -> 1080p) so HD auto-bypass reacts live
        presentationSizeObservation = item.observe(\.presentationSize, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in
                self?.needsRedraw = true
                self?.evaluateHDBypassAndSync()
            }
        }

        // Resolve video track preferredTransform & nominalFrameRate asynchronously (iOS 16+ safe)
        Task { @MainActor [weak self, weak item] in
            guard let self, let item else { return }
            if let tracks = try? await item.asset.loadTracks(withMediaType: .video),
               let track = tracks.first {
                async let transformVal = try? track.load(.preferredTransform)
                async let fpsVal = try? track.load(.nominalFrameRate)
                let (transform, fps) = await (transformVal, fpsVal)
                guard self.attachedItem === item else { return }
                if let transform {
                    let steps = Self.rotationSteps(from: transform)
                    if self.currentRotation != steps {
                        self.currentRotation = steps
                        self.needsRedraw = true
                    }
                }
                if let fps, fps > 1 {
                    self.nominalVideoFPS = (fps <= 31.5) ? 30 : 60
                    self.updatePreferredFrameRate()
                }
            }
        }
    }

    // MARK: - AVPlayerItemLegibleOutputPushDelegate

    nonisolated func legibleOutput(
        _ output: AVPlayerItemLegibleOutput,
        didOutputAttributedStrings strings: [NSAttributedString],
        nativeSampleBuffers nativeSamples: [Any],
        forItemTime itemTime: CMTime
    ) {
        let joinedText = strings
            .map(\.string)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        Task { @MainActor [weak self] in
            guard let self, self.isEffectivelyActive else { return }
            if joinedText.isEmpty {
                self.clearSubtitles()
            } else {
                self.subtitleLabel?.text = joinedText
                self.subtitleContainer?.isHidden = false
            }
        }
    }

    nonisolated func outputSequenceWasFlushed(_ output: AVPlayerItemOutput) {
        Task { @MainActor [weak self] in
            self?.clearSubtitles()
        }
    }

    private static func rotationSteps(from t: CGAffineTransform) -> Int32 {
        let angle = atan2(t.b, t.a)
        guard angle.isFinite else { return 0 }
        let degrees = angle * 180.0 / .pi
        guard degrees.isFinite else { return 0 }
        let deg = Int(round(degrees))
        let norm = ((deg % 360) + 360) % 360
        switch norm {
        case 45..<135: return 1   // 90° CW
        case 135..<225: return 2  // 180°
        case 225..<315: return 3  // 270° CW
        default: return 0
        }
    }

    static func aspectScale(
        videoAspect: Float,
        viewAspect: Float,
        gravity: AVLayerVideoGravity
    ) -> SIMD2<Float> {
        let safeVideo = max(0.01, videoAspect)
        let safeView = max(0.01, viewAspect)
        switch gravity {
        case .resize:
            return SIMD2<Float>(1.0, 1.0)
        case .resizeAspectFill:
            if safeVideo > safeView {
                return SIMD2<Float>(safeVideo / safeView, 1.0)
            } else {
                return SIMD2<Float>(1.0, safeView / safeVideo)
            }
        default: // .resizeAspect
            if safeVideo > safeView {
                return SIMD2<Float>(1.0, safeView / safeVideo)
            } else {
                return SIMD2<Float>(safeVideo / safeView, 1.0)
            }
        }
    }

    private static func isHDRTransferFunction(_ pixelBuffer: CVPixelBuffer) -> Bool {
        guard let tf = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, nil) as? String else {
            return false
        }
        return tf == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
            || tf == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
    }

    private static func colorSpaceID(for pixelBuffer: CVPixelBuffer, isFullRange: Bool) -> Int32 {
        let matrix = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, nil) as? String
        let base: Int32
        if matrix == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String) {
            base = 4
        } else if matrix == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) {
            base = 2
        } else {
            base = 0 // Default BT.709 (standard HD / P3 video)
        }
        return base + (isFullRange ? 1 : 0)
    }

    // MARK: - MTKViewDelegate

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        Task { @MainActor in
            self.needsRedraw = true
            self.requestImmediateRedrawIfActive()
        }
    }

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated {
            self.renderFrame(in: view)
        }
    }

    private func renderFrame(in view: MTKView) {
        guard isEffectivelyActive,
              view.window != nil,
              view.drawableSize.width.isFinite, view.drawableSize.height.isFinite,
              view.drawableSize.width >= 1, view.drawableSize.height >= 1,
              let commandQueue,
              let cache = textureCache else {
            return
        }

        // Re-attach transparently if player replaced its currentItem
        if player?.currentItem !== attachedItem {
            attachOutputIfNeeded()
        }

        var gotNewFrame = false
        if let output = videoOutput {
            let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
            if output.hasNewPixelBuffer(forItemTime: itemTime),
               let pixelBuffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) {
                if Self.isHDRTransferFunction(pixelBuffer) {
                    // Bypass 8-bit SDR shader on HDR/HLG/Dolby Vision content so native AVPlayerLayer
                    // preserves accurate EDR tone-mapping without washing out highlights.
                    if !isBypassedForHD {
                        isBypassedForHD = true
                        syncActiveState()
                    }
                    return
                }
                let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
                let isBiPlanarNV12 = (format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                    || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)

                if isBiPlanarNV12, nv12PipelineState != nil {
                    let yWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
                    let yHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
                    let uvWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
                    let uvHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
                    var cvY: CVMetalTexture?
                    var cvUV: CVMetalTexture?
                    let stY = CVMetalTextureCacheCreateTextureFromImage(
                        kCFAllocatorDefault, cache, pixelBuffer, nil, .r8Unorm, yWidth, yHeight, 0, &cvY
                    )
                    let stUV = CVMetalTextureCacheCreateTextureFromImage(
                        kCFAllocatorDefault, cache, pixelBuffer, nil, .rg8Unorm, uvWidth, uvHeight, 1, &cvUV
                    )
                    if stY == kCVReturnSuccess, stUV == kCVReturnSuccess,
                       let cvY, let cvUV,
                       let texY = CVMetalTextureGetTexture(cvY),
                       let texUV = CVMetalTextureGetTexture(cvUV) {
                        currentCVTexture0 = cvY
                        currentCVTexture1 = cvUV
                        currentTexture0 = texY
                        currentTexture1 = texUV
                        currentFrameIsNV12 = true
                        currentColorSpaceID = Self.colorSpaceID(
                            for: pixelBuffer,
                            isFullRange: format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                        )
                        gotNewFrame = true
                        if autoBypassHD && min(yWidth, yHeight) >= 1080 {
                            evaluateHDBypassAndSync()
                            if isBypassedForHD { return }
                        }
                    }
                } else {
                    let width = CVPixelBufferGetWidth(pixelBuffer)
                    let height = CVPixelBufferGetHeight(pixelBuffer)
                    var cvTex: CVMetalTexture?
                    let status = CVMetalTextureCacheCreateTextureFromImage(
                        kCFAllocatorDefault, cache, pixelBuffer, nil, .bgra8Unorm, width, height, 0, &cvTex
                    )
                    if status == kCVReturnSuccess,
                       let cvTex,
                       let mtlTex = CVMetalTextureGetTexture(cvTex) {
                        currentCVTexture0 = cvTex
                        currentCVTexture1 = nil
                        currentTexture0 = mtlTex
                        currentTexture1 = nil
                        currentFrameIsNV12 = false
                        gotNewFrame = true
                        if autoBypassHD && min(width, height) >= 1080 {
                            evaluateHDBypassAndSync()
                            if isBypassedForHD { return }
                        }
                    }
                }
            }
        }

        // Periodic texture cache flush keeps IOSurface working set bounded during long playback.
        if gotNewFrame {
            framesSinceCacheFlush += 1
            if framesSinceCacheFlush >= Self.cacheFlushIntervalFrames {
                framesSinceCacheFlush = 0
                CVMetalTextureCacheFlush(cache, 0)
            }
        }

        // Drain bounded scrub window while paused, then go completely silent (0Hz).
        if player?.timeControlStatus == .paused && pendingPausedScrubFrames > 0 {
            if gotNewFrame {
                pendingPausedScrubFrames = 0
            } else {
                pendingPausedScrubFrames -= 1
            }
            if pendingPausedScrubFrames == 0 {
                view.isPaused = true
            }
        }

        // Zero-idle GPU optimization: if no new frame arrived and uniforms/layout haven't changed, skip GPU work completely!
        guard gotNewFrame || needsRedraw else {
            return
        }

        let activePipeline: MTLRenderPipelineState? = currentFrameIsNV12 ? nv12PipelineState : bgraPipelineState
        guard let pipelineState = activePipeline,
              let texture0 = currentTexture0,
              (!currentFrameIsNV12 || currentTexture1 != nil),
              let drawable = view.currentDrawable,
              let renderPassDesc = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDesc) else {
            return
        }

        let drawableW = max(1.0, min(16_384.0, Float(view.drawableSize.width)))
        let drawableH = max(1.0, min(16_384.0, Float(view.drawableSize.height)))
        let texW = Float(texture0.width)
        let texH = Float(texture0.height)

        // Prefer AVPlayerItem.presentationSize (accounts for non-square pixel SAR & rotation); fall back to rotated tex dims
        let srcW: Int
        let srcH: Int
        let videoAspect: Float
        if let pres = attachedItem?.presentationSize,
           pres.width.isFinite, pres.height.isFinite,
           pres.width > 1, pres.height > 1,
           pres.width < 65_536, pres.height < 65_536 {
            srcW = Int(round(pres.width))
            srcH = Int(round(pres.height))
            videoAspect = Float(pres.width / pres.height)
        } else {
            let rotated = (currentRotation == 1 || currentRotation == 3)
            let videoW = rotated ? texH : texW
            let videoH = rotated ? texW : texH
            srcW = Int(round(videoW))
            srcH = Int(round(videoH))
            videoAspect = videoW / max(1.0, videoH)
        }

        let viewAspect = drawableW / drawableH
        let scale = Self.aspectScale(videoAspect: videoAspect, viewAspect: viewAspect, gravity: videoGravity)

        let rawOutW = drawableW * min(1.0, max(0.0, scale.x))
        let rawOutH = drawableH * min(1.0, max(0.0, scale.y))
        let outW = max(1, rawOutW.isFinite ? Int(round(min(16_384.0, rawOutW))) : Int(drawableW))
        let outH = max(1, rawOutH.isFinite ? Int(round(min(16_384.0, rawOutH))) : Int(drawableH))
        let resInfo = SRResolutionInfo(sourceWidth: srcW, sourceHeight: srcH, outputWidth: outW, outputHeight: outH)
        if currentResolutionInfo != resInfo {
            currentResolutionInfo = resInfo
        }

        var uniforms = SRUniforms(
            texelSize: SIMD2<Float>(1.0 / max(1.0, texW), 1.0 / max(1.0, texH)),
            mode: mode.shaderModeID,
            splitX: splitCompare ? 0.5 : -1.0,
            rotation: currentRotation,
            strength: strength.shaderFactor,
            scale: scale,
            colorSpace: currentColorSpaceID
        )

        encoder.setRenderPipelineState(pipelineState)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<SRUniforms>.stride, index: 0)
        encoder.setFragmentTexture(texture0, index: 0)
        if currentFrameIsNV12, let texture1 = currentTexture1 {
            encoder.setFragmentTexture(texture1, index: 1)
        }
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SRUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()

        // Keep backing CVMetalTexture IOSurfaces alive until the GPU finishes sampling this command buffer.
        final class RetainedCVTextures: @unchecked Sendable {
            let a: CVMetalTexture?
            let b: CVMetalTexture?
            init(_ a: CVMetalTexture?, _ b: CVMetalTexture?) {
                self.a = a
                self.b = b
            }
        }
        let retainedCV = RetainedCVTextures(currentCVTexture0, currentCVTexture1)
        lastCommandBuffer = commandBuffer
        commandBuffer.addCompletedHandler { [weak self] completed in
            _ = retainedCV
            Task { @MainActor [weak self] in
                if self?.lastCommandBuffer === completed {
                    self?.lastCommandBuffer = nil
                }
            }
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()

        needsRedraw = false
        if !hasDeliveredFirstFrame {
            hasDeliveredFirstFrame = true
            // Now that Metal has presented a valid frame, disable redundant AVPlayerLayer compositing
            videoOutput?.suppressesPlayerRendering = true
        }
    }

    // MARK: - Embedded Metal Shaders (5-Tap Catmull-Rom Bicubic + FSR RCAS & Anime4K Line Restoration)

    static let metalShaderSource: String = """
    #include <metal_stdlib>
    using namespace metal;

    struct SRUniforms {
        float2 texelSize;
        int mode;
        float splitX;
        int rotation;
        float strength;
        float2 scale;
        int colorSpace;
        int _pad0;
    };

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
        float screenX;
    };

    vertex VertexOut srVertex(uint vid [[vertex_id]], constant SRUniforms &u [[buffer(0)]]) {
        const float2 positions[4] = {
            float2(-1.0, -1.0),
            float2( 1.0, -1.0),
            float2(-1.0,  1.0),
            float2( 1.0,  1.0)
        };
        const float2 baseUVs[4] = {
            float2(0.0, 1.0),
            float2(1.0, 1.0),
            float2(0.0, 0.0),
            float2(1.0, 0.0)
        };

        float2 pos = positions[vid] * u.scale;
        float2 uv = baseUVs[vid];
        if (u.rotation == 1) {
            uv = float2(uv.y, 1.0 - uv.x);
        } else if (u.rotation == 2) {
            uv = float2(1.0 - uv.x, 1.0 - uv.y);
        } else if (u.rotation == 3) {
            uv = float2(1.0 - uv.y, uv.x);
        }

        VertexOut out;
        out.position = float4(pos, 0.0, 1.0);
        out.uv = uv;
        out.screenX = pos.x * 0.5 + 0.5;
        return out;
    }

    inline float srLuma(float3 c) {
        return dot(c, float3(0.299, 0.587, 0.114));
    }

    // Fast 5-tap bilinear-accelerated Catmull-Rom bicubic subpixel reconstruction
    inline float3 sampleCatmullRom5(texture2d<float> tex, sampler s, float2 uv, float2 t) {
        float2 texSize = 1.0 / t;
        float2 samplePos = uv * texSize;
        float2 texPos1 = floor(samplePos - 0.5) + 0.5;
        float2 f = samplePos - texPos1;

        float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
        float2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
        float2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
        float2 w3 = f * f * (-0.5 + 0.5 * f);

        float2 w12 = w1 + w2;
        float2 offset12 = w2 / max(w12, float2(0.0001));

        float2 texPos0  = (texPos1 - 1.0) * t;
        float2 texPos3  = (texPos1 + 2.0) * t;
        float2 texPos12 = (texPos1 + offset12) * t;

        float3 result = float3(0.0);
        result += tex.sample(s, float2(texPos12.x, texPos0.y)).rgb  * (w12.x * w0.y);
        result += tex.sample(s, float2(texPos0.x,  texPos12.y)).rgb * (w0.x  * w12.y);
        result += tex.sample(s, float2(texPos12.x, texPos12.y)).rgb * (w12.x * w12.y);
        result += tex.sample(s, float2(texPos3.x,  texPos12.y)).rgb * (w3.x  * w12.y);
        result += tex.sample(s, float2(texPos12.x, texPos3.y)).rgb  * (w12.x * w3.y);

        float weightSum = (w12.x * w0.y) + (w0.x * w12.y) + (w12.x * w12.y) + (w3.x * w12.y) + (w12.x * w3.y);
        return clamp(result / max(weightSum, 0.0001), 0.0, 1.0);
    }

    // Mode 1: Realistic Super-Resolution (Catmull-Rom Subpixel Upsampling + Directional Edge Alignment + AMD RCAS)
    inline float3 realisticSR(texture2d<float> tex, sampler s, float2 uv, float2 t, float strength) {
        float3 bicubic = sampleCatmullRom5(tex, s, uv, t);
        float3 n  = tex.sample(s, uv + float2( 0.0, -t.y)).rgb;
        float3 so = tex.sample(s, uv + float2( 0.0,  t.y)).rgb;
        float3 w  = tex.sample(s, uv + float2(-t.x,  0.0)).rgb;
        float3 e  = tex.sample(s, uv + float2( t.x,  0.0)).rgb;

        float3 nw = tex.sample(s, uv + float2(-t.x, -t.y)).rgb;
        float3 ne = tex.sample(s, uv + float2( t.x, -t.y)).rgb;
        float3 sw = tex.sample(s, uv + float2(-t.x,  t.y)).rgb;
        float3 se = tex.sample(s, uv + float2( t.x,  t.y)).rgb;

        // Anti-ringing bounds from 3x3 neighborhood
        float3 min3 = min(min(min(n, so), min(w, e)), bicubic);
        float3 max3 = max(max(max(n, so), max(w, e)), bicubic);
        float3 min9 = min(min3, min(min(nw, ne), min(sw, se)));
        float3 max9 = max(max3, max(max(nw, ne), max(sw, se)));

        float3 c = clamp(bicubic, min9, max9);

        float lC  = srLuma(c);
        float lN  = srLuma(n);
        float lS  = srLuma(so);
        float lW  = srLuma(w);
        float lE  = srLuma(e);

        // Directional edge alignment (EASU-inspired)
        float gx = abs(lE - lW);
        float gy = abs(lS - lN);
        float3 edgeBlur = (gx > gy) ? (n + so) * 0.5 : (w + e) * 0.5;
        float edgeAniso = clamp(abs(gx - gy) * 2.4, 0.0, 0.36);
        float3 recon = mix(c, c + (c - edgeBlur) * (0.42 * strength), edgeAniso);

        // AMD FidelityFX RCAS (Robust Contrast-Adaptive Sharpening)
        float mnL = min(min(min(lN, lS), min(lW, lE)), lC);
        float mxL = max(max(max(lN, lS), max(lW, lE)), lC);
        float hitMin = min(mnL, 1.0 - mxL);
        float amp = clamp(sqrt(max(0.0, hitMin) / max(mxL, 0.0001)), 0.0, 1.0);

        // Noise gate avoids magnifying flat H.264 macroblocks
        float localContrast = mxL - mnL;
        float noiseGate = smoothstep(0.015, 0.072, localContrast);
        float peak = clamp(0.24 * strength, 0.12, 0.34);
        float rcasWeight = -peak * amp * noiseGate;
        float3 rcas = (recon + (n + so + w + e) * rcasWeight) / (1.0 + 4.0 * rcasWeight);

        return clamp(rcas, min9, max9);
    }

    // Mode 2: Anime / Illustration Super-Resolution (Catmull-Rom + Edge-Preserving Deblock + Anime4K Line Thinning)
    inline float3 animeSR(texture2d<float> tex, sampler s, float2 uv, float2 t, float strength) {
        float3 c  = sampleCatmullRom5(tex, s, uv, t);
        float3 n  = tex.sample(s, uv + float2( 0.0, -t.y)).rgb;
        float3 so = tex.sample(s, uv + float2( 0.0,  t.y)).rgb;
        float3 w  = tex.sample(s, uv + float2(-t.x,  0.0)).rgb;
        float3 e  = tex.sample(s, uv + float2( t.x,  0.0)).rgb;

        float3 nw = tex.sample(s, uv + float2(-t.x, -t.y)).rgb;
        float3 ne = tex.sample(s, uv + float2( t.x, -t.y)).rgb;
        float3 sw = tex.sample(s, uv + float2(-t.x,  t.y)).rgb;
        float3 se = tex.sample(s, uv + float2( t.x,  t.y)).rgb;

        float lC  = srLuma(c);
        float lN  = srLuma(n);
        float lS  = srLuma(so);
        float lW  = srLuma(w);
        float lE  = srLuma(e);
        float lNW = srLuma(nw);
        float lNE = srLuma(ne);
        float lSW = srLuma(sw);
        float lSE = srLuma(se);

        // 1. Edge-preserving bilateral pre-smooth on flat anime cel fills (removes compression banding)
        float wN = exp(-abs(lN - lC) * 28.0);
        float wS = exp(-abs(lS - lC) * 28.0);
        float wW = exp(-abs(lW - lC) * 28.0);
        float wE = exp(-abs(lE - lC) * 28.0);
        float3 denoised = (c * 2.0 + n * wN + so * wS + w * wW + e * wE) / (2.0 + wN + wS + wW + wE);

        // 2. Sobel gradient & Anime4K-style dark-line thinning / push-pull deblur
        float gx = (lNE + 2.0 * lE + lSE) - (lNW + 2.0 * lW + lSW);
        float gy = (lSW + 2.0 * lS + lSE) - (lNW + 2.0 * lN + lNE);
        float grad = length(float2(gx, gy));
        float lineMask = smoothstep(0.08, 0.34, grad);

        float3 darkest = c;
        float minL = lC;
        if (lN < minL) { minL = lN; darkest = n; }
        if (lS < minL) { minL = lS; darkest = so; }
        if (lW < minL) { minL = lW; darkest = w; }
        if (lE < minL) { minL = lE; darkest = e; }

        float3 brightest = c;
        float maxL = lC;
        if (lN > maxL) { maxL = lN; brightest = n; }
        if (lS > maxL) { maxL = lS; brightest = so; }
        if (lW > maxL) { maxL = lW; brightest = w; }
        if (lE > maxL) { maxL = lE; brightest = e; }

        float midL = (minL + maxL) * 0.5;
        float3 pushed = (lC < midL)
            ? mix(denoised, darkest,   clamp(0.40 * strength, 0.18, 0.58) * lineMask)
            : mix(denoised, brightest, clamp(0.18 * strength, 0.08, 0.28) * lineMask);

        // 3. Final bounded crispness pass
        float3 avg4 = (n + so + w + e) * 0.25;
        float3 sharpened = pushed + (pushed - avg4) * (0.48 * strength * lineMask);
        float3 min5 = min(min(min(n, so), min(w, e)), c);
        float3 max5 = max(max(max(n, so), max(w, e)), c);
        return clamp(sharpened, min5, max5);
    }

    fragment float4 srFragment(
        VertexOut in [[stage_in]],
        texture2d<float> videoTex [[texture(0)]],
        constant SRUniforms &u [[buffer(0)]]
    ) {
        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);

        // 50/50 vertical split-screen comparison: left = original, right = super-resolved
        if (u.splitX > 0.0) {
            if (abs(in.screenX - u.splitX) < 0.0022) {
                return float4(1.0, 1.0, 1.0, 1.0);
            }
            if (in.screenX < u.splitX) {
                return float4(videoTex.sample(linearSampler, in.uv).rgb, 1.0);
            }
        }

        float3 color;
        if (u.mode == 1) {
            color = realisticSR(videoTex, linearSampler, in.uv, u.texelSize, u.strength);
        } else if (u.mode == 2) {
            color = animeSR(videoTex, linearSampler, in.uv, u.texelSize, u.strength);
        } else {
            color = videoTex.sample(linearSampler, in.uv).rgb;
        }
        return float4(color, 1.0);
    }

    // NV12 (420v / 420f) Y+CbCr -> linear RGB conversion preserving Rec.709 / BT.601 / BT.2020 color accuracy
    inline float3 sampleNV12RGB(texture2d<float> yTex, texture2d<float> uvTex, sampler s, float2 uv, int colorSpace) {
        float y = yTex.sample(s, uv).r;
        float2 cbcr = uvTex.sample(s, uv).rg - float2(0.5, 0.5);
        bool fullRange = (colorSpace & 1) == 1;
        if (!fullRange) {
            y = (y - (16.0 / 255.0)) * (255.0 / 219.0);
            cbcr *= (255.0 / 224.0);
        }
        int matrix = colorSpace >> 1;
        float3 rgb;
        if (matrix == 1) {
            // BT.601
            rgb.r = y + 1.4020 * cbcr.y;
            rgb.g = y - 0.344136 * cbcr.x - 0.714136 * cbcr.y;
            rgb.b = y + 1.7720 * cbcr.x;
        } else if (matrix == 2) {
            // BT.2020
            rgb.r = y + 1.4746 * cbcr.y;
            rgb.g = y - 0.164553 * cbcr.x - 0.571353 * cbcr.y;
            rgb.b = y + 1.8814 * cbcr.x;
        } else {
            // BT.709 (default HD / P3)
            rgb.r = y + 1.5748 * cbcr.y;
            rgb.g = y - 0.187324 * cbcr.x - 0.468124 * cbcr.y;
            rgb.b = y + 1.8556 * cbcr.x;
        }
        return clamp(rgb, 0.0, 1.0);
    }

    inline float3 sampleCatmullRom5NV12(texture2d<float> yTex, texture2d<float> uvTex, sampler s, float2 uv, float2 t, int cs) {
        float2 texSize = 1.0 / t;
        float2 samplePos = uv * texSize;
        float2 texPos1 = floor(samplePos - 0.5) + 0.5;
        float2 f = samplePos - texPos1;

        float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
        float2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
        float2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
        float2 w3 = f * f * (-0.5 + 0.5 * f);

        float2 w12 = w1 + w2;
        float2 offset12 = w2 / max(w12, float2(0.0001));

        float2 texPos0  = (texPos1 - 1.0) * t;
        float2 texPos3  = (texPos1 + 2.0) * t;
        float2 texPos12 = (texPos1 + offset12) * t;

        float3 result = float3(0.0);
        result += sampleNV12RGB(yTex, uvTex, s, float2(texPos12.x, texPos0.y), cs)  * (w12.x * w0.y);
        result += sampleNV12RGB(yTex, uvTex, s, float2(texPos0.x,  texPos12.y), cs) * (w0.x  * w12.y);
        result += sampleNV12RGB(yTex, uvTex, s, float2(texPos12.x, texPos12.y), cs) * (w12.x * w12.y);
        result += sampleNV12RGB(yTex, uvTex, s, float2(texPos3.x,  texPos12.y), cs) * (w3.x  * w12.y);
        result += sampleNV12RGB(yTex, uvTex, s, float2(texPos12.x, texPos3.y), cs)  * (w12.x * w3.y);

        float weightSum = (w12.x * w0.y) + (w0.x * w12.y) + (w12.x * w12.y) + (w3.x * w12.y) + (w12.x * w3.y);
        return clamp(result / max(weightSum, 0.0001), 0.0, 1.0);
    }

    inline float3 realisticSRNV12(texture2d<float> yTex, texture2d<float> uvTex, sampler s, float2 uv, float2 t, float strength, int cs) {
        float3 bicubic = sampleCatmullRom5NV12(yTex, uvTex, s, uv, t, cs);
        float3 n  = sampleNV12RGB(yTex, uvTex, s, uv + float2( 0.0, -t.y), cs);
        float3 so = sampleNV12RGB(yTex, uvTex, s, uv + float2( 0.0,  t.y), cs);
        float3 w  = sampleNV12RGB(yTex, uvTex, s, uv + float2(-t.x,  0.0), cs);
        float3 e  = sampleNV12RGB(yTex, uvTex, s, uv + float2( t.x,  0.0), cs);
        float3 nw = sampleNV12RGB(yTex, uvTex, s, uv + float2(-t.x, -t.y), cs);
        float3 ne = sampleNV12RGB(yTex, uvTex, s, uv + float2( t.x, -t.y), cs);
        float3 sw = sampleNV12RGB(yTex, uvTex, s, uv + float2(-t.x,  t.y), cs);
        float3 se = sampleNV12RGB(yTex, uvTex, s, uv + float2( t.x,  t.y), cs);

        float3 min3 = min(min(min(n, so), min(w, e)), bicubic);
        float3 max3 = max(max(max(n, so), max(w, e)), bicubic);
        float3 min9 = min(min3, min(min(nw, ne), min(sw, se)));
        float3 max9 = max(max3, max(max(nw, ne), max(sw, se)));
        float3 c = clamp(bicubic, min9, max9);

        float lC = srLuma(c);
        float lN = srLuma(n);
        float lS = srLuma(so);
        float lW = srLuma(w);
        float lE = srLuma(e);

        float gx = abs(lE - lW);
        float gy = abs(lS - lN);
        float3 edgeBlur = (gx > gy) ? (n + so) * 0.5 : (w + e) * 0.5;
        float edgeAniso = clamp(abs(gx - gy) * 2.4, 0.0, 0.36);
        float3 recon = mix(c, c + (c - edgeBlur) * (0.42 * strength), edgeAniso);

        float mnL = min(min(min(lN, lS), min(lW, lE)), lC);
        float mxL = max(max(max(lN, lS), max(lW, lE)), lC);
        float hitMin = min(mnL, 1.0 - mxL);
        float amp = clamp(sqrt(max(0.0, hitMin) / max(mxL, 0.0001)), 0.0, 1.0);
        float noiseGate = smoothstep(0.015, 0.072, mxL - mnL);
        float peak = clamp(0.24 * strength, 0.12, 0.34);
        float rcasWeight = -peak * amp * noiseGate;
        float3 rcas = (recon + (n + so + w + e) * rcasWeight) / (1.0 + 4.0 * rcasWeight);
        return clamp(rcas, min9, max9);
    }

    inline float3 animeSRNV12(texture2d<float> yTex, texture2d<float> uvTex, sampler s, float2 uv, float2 t, float strength, int cs) {
        float3 c  = sampleCatmullRom5NV12(yTex, uvTex, s, uv, t, cs);
        float3 n  = sampleNV12RGB(yTex, uvTex, s, uv + float2( 0.0, -t.y), cs);
        float3 so = sampleNV12RGB(yTex, uvTex, s, uv + float2( 0.0,  t.y), cs);
        float3 w  = sampleNV12RGB(yTex, uvTex, s, uv + float2(-t.x,  0.0), cs);
        float3 e  = sampleNV12RGB(yTex, uvTex, s, uv + float2( t.x,  0.0), cs);
        float3 nw = sampleNV12RGB(yTex, uvTex, s, uv + float2(-t.x, -t.y), cs);
        float3 ne = sampleNV12RGB(yTex, uvTex, s, uv + float2( t.x, -t.y), cs);
        float3 sw = sampleNV12RGB(yTex, uvTex, s, uv + float2(-t.x,  t.y), cs);
        float3 se = sampleNV12RGB(yTex, uvTex, s, uv + float2( t.x,  t.y), cs);

        float lC = srLuma(c), lN = srLuma(n), lS = srLuma(so), lW = srLuma(w), lE = srLuma(e);
        float lNW = srLuma(nw), lNE = srLuma(ne), lSW = srLuma(sw), lSE = srLuma(se);

        float wN = exp(-abs(lN - lC) * 28.0);
        float wS = exp(-abs(lS - lC) * 28.0);
        float wW = exp(-abs(lW - lC) * 28.0);
        float wE = exp(-abs(lE - lC) * 28.0);
        float3 denoised = (c * 2.0 + n * wN + so * wS + w * wW + e * wE) / (2.0 + wN + wS + wW + wE);

        float gx = (lNE + 2.0 * lE + lSE) - (lNW + 2.0 * lW + lSW);
        float gy = (lSW + 2.0 * lS + lSE) - (lNW + 2.0 * lN + lNE);
        float lineMask = smoothstep(0.08, 0.34, length(float2(gx, gy)));

        float3 darkest = c; float minL = lC;
        if (lN < minL) { minL = lN; darkest = n; }
        if (lS < minL) { minL = lS; darkest = so; }
        if (lW < minL) { minL = lW; darkest = w; }
        if (lE < minL) { minL = lE; darkest = e; }

        float3 brightest = c; float maxL = lC;
        if (lN > maxL) { maxL = lN; brightest = n; }
        if (lS > maxL) { maxL = lS; brightest = so; }
        if (lW > maxL) { maxL = lW; brightest = w; }
        if (lE > maxL) { maxL = lE; brightest = e; }

        float midL = (minL + maxL) * 0.5;
        float3 pushed = (lC < midL)
            ? mix(denoised, darkest,   clamp(0.40 * strength, 0.18, 0.58) * lineMask)
            : mix(denoised, brightest, clamp(0.18 * strength, 0.08, 0.28) * lineMask);

        float3 avg4 = (n + so + w + e) * 0.25;
        float3 sharpened = pushed + (pushed - avg4) * (0.48 * strength * lineMask);
        float3 min5 = min(min(min(n, so), min(w, e)), c);
        float3 max5 = max(max(max(n, so), max(w, e)), c);
        return clamp(sharpened, min5, max5);
    }

    fragment float4 srFragmentNV12(
        VertexOut in [[stage_in]],
        texture2d<float> yTex [[texture(0)]],
        texture2d<float> uvTex [[texture(1)]],
        constant SRUniforms &u [[buffer(0)]]
    ) {
        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);

        if (u.splitX > 0.0) {
            if (abs(in.screenX - u.splitX) < 0.0022) {
                return float4(1.0, 1.0, 1.0, 1.0);
            }
            if (in.screenX < u.splitX) {
                return float4(sampleNV12RGB(yTex, uvTex, linearSampler, in.uv, u.colorSpace), 1.0);
            }
        }

        float3 color;
        if (u.mode == 1) {
            color = realisticSRNV12(yTex, uvTex, linearSampler, in.uv, u.texelSize, u.strength, u.colorSpace);
        } else if (u.mode == 2) {
            color = animeSRNV12(yTex, uvTex, linearSampler, in.uv, u.texelSize, u.strength, u.colorSpace);
        } else {
            color = sampleNV12RGB(yTex, uvTex, linearSampler, in.uv, u.colorSpace);
        }
        return float4(color, 1.0);
    }
    """
}
