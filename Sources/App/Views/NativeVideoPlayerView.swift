import SwiftUI
import UIKit
import AVKit
import AVFoundation

struct NativeVideoPlayerView: View {
    let request: VideoPlaybackRequest
    @ObservedObject var settings: AppSettingsStore
    var onEnded: (() -> Void)? = nil
    let upcoming: URL?
    @ObservedObject private var transferManager = TransferManager.shared

    @Environment(\.dismiss) private var dismiss
    @State private var sleepTimer: Task<Void, Never>?
    @State private var videoFill = false
    @State private var scrubTime: Double?
    @State private var previewFrame: UIImage?
    @State private var frameTask: Task<Void, Never>?
    @State private var brightnessDim: Double = 0
    @State private var isPiPActive = false
    @State private var wasPlayingBeforeInterruption = false
    @State private var surfaceWidth: CGFloat = 0
    @State private var seekingSince: TimeInterval?
    @State private var gestureValue: String?
    @State private var player: AVPlayer?
    @State private var resourceLoader: ProxiedAssetResourceLoader?
    @State private var hlsRewriteLoader: HLSMasterRewriteLoader?
    @State private var statusObservation: NSKeyValueObservation?
    @State private var timeControlObservation: NSKeyValueObservation?
    @State private var presentationSizeObservation: NSKeyValueObservation?
    @State private var playbackTrace: NXDiagnostics.Trace?
    @State private var readyForDisplay = false
    @State private var playerStarted: TimeInterval = 0
    @State private var waitingStarted: TimeInterval?
    @State private var showSlowHint = false
    @State private var slowTask: Task<Void, Never>?
    @State private var heatLimited = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    @State private var previousQuality: URL?
    @State private var recovery = PlaybackRecovery()
    @State private var wantsPlayback = true
    @State private var resumeTarget: CMTime?
    @State private var measuredFirstFrame = false
    @State private var powerSaving = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var sceneInactive = false
    @State private var bannerTask: Task<Void, Never>?
    @State private var isBuffering: Bool = true
    @State private var liveResolution: VideoResolution?
    @State private var showTopControls: Bool = true
    @State private var autoHideTask: Task<Void, Never>?
    @State private var playbackRate: Float
    @State private var isSpeedBoosting: Bool = false
    @State private var dragOffsetY: CGFloat = 0
    @State private var statusBanner: String?
    @State private var playbackError: String?
    @State private var candidateIndex: Int = 0
    @State private var manualSelectedURL: URL?
    @State private var didApplyInitialSeek: Bool = false
    @State private var superResolutionMode: VideoSuperResolutionMode
    @State private var superResolutionStrength: VideoSuperResolutionStrength
    @State private var autoBypassHD: Bool
    @State private var isSRBypassedForHD: Bool = false
    @State private var srResolutionInfo: SRResolutionInfo?
    @State private var splitCompareSR: Bool = false
    private typealias SavePrompt = NXVideoSavePrompt<(id: UUID, choice: VideoSaveChoice)>
    @State private var savePrompt: SavePrompt?
    @State private var showGoogleDriveSettings: Bool = false
    @State private var showTransferHistory: Bool = false
    @State private var audioSessionOwner = UUID()

    private let rates: [Float] = NXMediaFormatting.standardSpeeds

    private let candidateURLs: [URL]
    private let qualityOptions: [VideoQualityOption]
    private let saveChoices: [VideoSaveChoice]

    private var activeURL: URL {
        if let manualSelectedURL {
            return manualSelectedURL
        }
        let urls = candidateURLs
        guard candidateIndex >= 0 && candidateIndex < urls.count else { return request.url }
        return urls[candidateIndex]
    }

    private var activeQualityLabel: String {
        let isHLS = qualityOptions.contains { $0.url == activeURL && $0.isHLS }
            || activeURL.absoluteString.lowercased().contains(".m3u8")
        let format = isHLS ? "HLS 自动" : (activeURL.pathExtension.lowercased() == "mp4" ? "MP4" : "视频")
        guard settings.enhancements.showLiveVideoResolution else { return format }
        return "\(format) \(liveResolution?.compact ?? "识别中")"
    }

    init(request: VideoPlaybackRequest, settings: AppSettingsStore, onEnded: (() -> Void)? = nil, upcoming: URL? = nil) {
        self.upcoming = upcoming
        self.onEnded = onEnded
        self.request = request
        _playbackTrace = State(initialValue: request.playbackTrace)
        let candidates = PlaybackRecovery.candidates(for: request)
        self.candidateURLs = candidates
        self.qualityOptions = request.qualityOptions.filter { candidates.contains($0.url) }
        self.saveChoices = VideoSaveChoice.choices(for: request, includeHLS: true)
        self.settings = settings
        let saved = settings.enhancements.lastPlaybackRate
        let clamped = (saved >= 0.5 && saved <= 2.5) ? saved : 1.0
        _playbackRate = State(initialValue: clamped)
        _superResolutionMode = State(initialValue: settings.enhancements.videoSuperResolution)
        _superResolutionStrength = State(initialValue: settings.enhancements.videoSuperResolutionStrength)
        _autoBypassHD = State(initialValue: settings.enhancements.videoSuperResolutionAutoBypassHD)
    }

    private var srPillLabel: String {
        if heatLimited && superResolutionMode != .off { return "温控暂停" }
        if powerSaving && superResolutionMode != .off { return "省电暂停" }
        if superResolutionMode == .off {
            return "超分"
        }
        if isSRBypassedForHD {
            return "原画旁路"
        }
        if settings.enhancements.showLiveVideoResolution, let info = srResolutionInfo, !info.compactTag.isEmpty {
            return info.compactTag
        }
        return superResolutionMode.shortLabel
    }

    private var srPillFillColor: Color {
        if superResolutionMode != .off && !isSRBypassedForHD {
            return Color.black.opacity(0.58)
        }
        return Color.black.opacity(0.45)
    }

    private var srPillBorderColor: Color {
        if superResolutionMode != .off && !isSRBypassedForHD {
            return Color.white.opacity(0.42)
        }
        return Color.white.opacity(0.18)
    }

    private var srIconColor: Color {
        if superResolutionMode == .off {
            return Color.white.opacity(0.72)
        }
        if isSRBypassedForHD {
            return Color.white.opacity(0.68)
        }
        // Subtle warm champagne highlight — refined against dark glass instead of jarring bright blue
        return Color(red: 0.98, green: 0.87, blue: 0.56)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()

            // Full-bleed edge-to-edge video layer
            if let playbackError {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text("视频加载失败")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(playbackError)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    HStack(spacing: 12) {
                        Button("重试") {
                            playbackTrace?.record(.retry)
                            manualSelectedURL = nil
                            candidateIndex = 0
                            recovery = PlaybackRecovery()
                            setupPlayer(seekTo: resumeTarget, playWhenReady: wantsPlayback)
                        }
                        .buttonStyle(.borderedProminent)

                        if let source = request.mark?.source, let url = URL(string: source) {
                            Button("回原帖") {
                                dismiss()
                                NotificationCenter.default.post(name: .nxOpenPost, object: url)
                            }
                            .buttonStyle(.bordered)
                        }
                        Button("复制流地址") {
                            UIPasteboard.general.string = activeURL.absoluteString
                            showBanner("已复制视频流地址")
                        }
                        .buttonStyle(.bordered)
                        .tint(.white)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let player {
                ZStack {
                    AVPlayerContainer(
                        player: player,
                        step: settings.reader.seekStep, gestures: settings.reader.scrub, fill: videoFill,
                        skip: { seconds in
                            guard let av = self.player else { return }
                            seekToSeconds(av.currentTime().seconds + seconds)
                            showBanner(seconds > 0 ? "快进 \(Int(seconds)) 秒" : "后退 \(Int(-seconds)) 秒")
                        },
                        updateGesture: adjustGesture,
                        setFill: { videoFill = $0 },
                        firstFrame: {
                            guard self.player === player, !readyForDisplay else { return }
                            playbackTrace?.record(.firstFrame, .success)
                            readyForDisplay = true
                            if !measuredFirstFrame, let tap = request.tapUptime {
                                measuredFirstFrame = true
                                NXTimings.shared.record(.tapToFirst, (ProcessInfo.processInfo.systemUptime - tap) * 1000)
                            }
                            if !waitingForVideo { slowTask?.cancel(); showSlowHint = false }
                            NXTimings.shared.record(.first, (ProcessInfo.processInfo.systemUptime - playerStarted) * 1000)
                        },
                        superResolutionMode: heatLimited || powerSaving || sceneInactive || !readyForDisplay ? .off : superResolutionMode,
                        superResolutionStrength: superResolutionStrength,
                        autoBypassHD: autoBypassHD,
                        splitCompareSR: splitCompareSR,
                        onBypassStateChanged: { bypassed in
                            isSRBypassedForHD = bypassed
                        },
                        onResolutionInfoChanged: { info in
                            srResolutionInfo = info
                        },
                        onLongPressBoostChanged: { boosting in
                            handleSpeedBoost(boosting)
                        },
                        onSingleTap: {
                            handleVideoSurfaceTap()
                        },
                        onPiPChanged: { active in
                            isPiPActive = active
                        },
                        onPiPStoppedAfterDismiss: {
                            tearDownPlayer()
                        }
                    )
                    .ignoresSafeArea(edges: .bottom)
                    if brightnessDim > 0.01 {
                        Color.black.opacity(brightnessDim)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                    }

                    if waitingForVideo {
                        VStack(spacing: 12) {
                            ProgressView().controlSize(.large).tint(.white)
                            if showSlowHint {
                                Text(readyForDisplay ? "正在缓冲视频" : "正在等待首帧").foregroundStyle(.white)
                                Button("重试当前来源") {
                                    setupPlayer(seekTo: resumePosition(), playWhenReady: wantsPlayback)
                                }.buttonStyle(.bordered)
                                if let next = candidateURLs.firstIndex(where: { $0 != activeURL && !recovery.failed.contains($0) }) {
                                    Button("尝试同一视频的其他画质") {
                                        manualSelectedURL = nil
                                        candidateIndex = next
                                        setupPlayer(seekTo: resumePosition(), playWhenReady: wantsPlayback)
                                    }.buttonStyle(.bordered)
                                }
                            }
                        }
                        .padding(16).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
                        .allowsHitTesting(showSlowHint)
                    }
                }
            } else {
                ProgressView("正在加载原生播放器…")
                    .tint(.white)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // Floating translucent top bar (auto-hides after 3 seconds of playback for clean full-screen viewing)
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                            .padding(8)
                            .background(Color.black.opacity(0.45), in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
                    }

                    Text(request.title)
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .layoutPriority(-1)
                        .shadow(color: .black.opacity(0.6), radius: 2, y: 1)

                    Spacer()

                    if settings.proxy.isEnabled {
                        Text("代理")
                            .font(.caption2.bold())
                            .foregroundStyle(.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.22), in: Capsule())
                    }

                    // Live Metal Real-Time Super-Resolution switcher (unified frosted dark glass + live target resolution)
                    Menu {
                        if superResolutionMode != .off {
                            Section {
                                if isSRBypassedForHD {
                                    Text("原画已达 ≥1080p，自动旁路省电")
                                } else if let info = srResolutionInfo {
                                    Text("实时超分：\(info.detailDescription)（\(superResolutionMode.shortLabel)）")
                                } else {
                                    Text("正在启动 \(superResolutionMode.shortLabel)…")
                                }
                            }
                        }

                        ForEach(VideoSuperResolutionMode.allCases) { srMode in
                            Button {
                                applySuperResolution(srMode)
                            } label: {
                                if srMode == superResolutionMode {
                                    Label(nxL(srMode.rawValue), systemImage: "checkmark")
                                } else {
                                    Text(nxL(srMode.rawValue))
                                }
                            }
                        }
                        if superResolutionMode != .off {
                            Divider()
                            Menu {
                                ForEach(VideoSuperResolutionStrength.allCases) { st in
                                    Button {
                                        applySuperResolutionStrength(st)
                                    } label: {
                                        if st == superResolutionStrength {
                                            Label(nxL(st.rawValue), systemImage: "checkmark")
                                        } else {
                                            Text(nxL(st.rawValue))
                                        }
                                    }
                                }
                            } label: {
                                Label(nxLF("锐化强度：%@", nxL(superResolutionStrength.rawValue)), systemImage: "slider.horizontal.3")
                            }

                            Button {
                                toggleAutoBypassHD()
                            } label: {
                                Label(
                                    autoBypassHD ? nxL("≥1080p 原画自动旁路：开") : nxL("≥1080p 原画自动旁路：关"),
                                    systemImage: autoBypassHD ? "bolt.fill" : "bolt.slash"
                                )
                            }

                            Button {
                                if isSRBypassedForHD {
                                    autoBypassHD = false
                                    settings.enhancements.videoSuperResolutionAutoBypassHD = false
                                }
                                splitCompareSR.toggle()
                                showBanner(splitCompareSR ? "已开启 50/50 分屏对比（左原画 / 右超分）" : "已关闭分屏对比")
                                scheduleAutoHideIfPlaying()
                            } label: {
                                Label(
                                    splitCompareSR ? "分屏对比原画：开" : "分屏对比原画：关",
                                    systemImage: splitCompareSR ? "rectangle.split.2x1.fill" : "rectangle.split.2x1"
                                )
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isSRBypassedForHD && superResolutionMode != .off ? "bolt.fill" : "sparkles")
                                .font(.caption2.bold())
                                .foregroundStyle(srIconColor)
                            Text(srPillLabel)
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(Color.white.opacity(superResolutionMode == .off ? 0.88 : 0.98))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(srPillFillColor, in: Capsule())
                        .overlay(Capsule().strokeBorder(srPillBorderColor, lineWidth: 0.6))
                    }
                    .accessibilityLabel("Metal 实时超分")
                    .accessibilityValue(srPillLabel)

                    // Live mid-video quality switcher menu
                    if qualityOptions.count > 1 {
                        Menu {
                            ForEach(qualityOptions) { option in
                                Button {
                                    switchQuality(to: option)
                                } label: {
                                    if option.url == activeURL {
                                        Label(option.menuLabel(activeURL: activeURL,
                                            resolution: settings.enhancements.showLiveVideoResolution
                                                ? liveResolution?.dimensions ?? "识别中" : nil), systemImage: "checkmark")
                                    } else {
                                        Text(option.label)
                                    }
                                }
                            }
                        } label: {
                            Text(activeQualityLabel)
                                .font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.75)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(Color.black.opacity(0.45), in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
                        }
                        .accessibilityLabel("切换视频清晰度")
                        .accessibilityValue(activeQualityLabel)
                    } else if settings.enhancements.showLiveVideoResolution {
                        Text(activeQualityLabel)
                            .font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.75)
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .foregroundStyle(.white).background(Color.black.opacity(0.45), in: Capsule())
                    }

                    Menu {
                        ForEach(rates, id: \.self) { rate in
                            Button {
                                applyPlaybackRate(rate)
                                scheduleAutoHideIfPlaying()
                            } label: {
                                if rate == playbackRate {
                                    Label(formatRate(rate), systemImage: "checkmark")
                                } else {
                                    Text(formatRate(rate))
                                }
                            }
                        }
                    } label: {
                        Text(formatRate(playbackRate))
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.45), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
                    }
                    .accessibilityLabel("切换播放倍速")
                    .accessibilityValue(formatRate(playbackRate))

                    playerMoreMenu
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 16)
                .background(
                    LinearGradient(
                        colors: [Color.black.opacity(0.68), Color.black.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea(edges: .top)
                )
                .opacity(showTopControls || playbackError != nil ? 1 : 0)
                .offset(y: showTopControls || playbackError != nil ? 0 : -10)
                .allowsHitTesting(showTopControls || playbackError != nil)

                if let transfer = transferManager.primaryActiveBanner(for: settings.activeAccountID) {
                    HStack(spacing: 10) {
                        Button {
                            showTransferHistory = true
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.caption.bold())
                                    .foregroundStyle(Color.white.opacity(0.9))
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(transfer.stageLabel)
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(Color.white)
                                        if let bytes = transfer.bytesSummary {
                                            Text(bytes)
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(Color.white.opacity(0.72))
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if transfer.progress.isFinite && transfer.progress > 0 {
                                            let pct = Int(round(min(1.0, max(0.0, transfer.progress)) * 100))
                                            Text("\(pct)%")
                                                .font(.caption2.monospacedDigit().weight(.bold))
                                                .foregroundStyle(Color.white)
                                        } else {
                                            Text(transfer.bytesSummary == nil ? "等待中" : "传输中")
                                                .font(.caption2)
                                                .foregroundStyle(Color.white.opacity(0.72))
                                        }
                                    }
                                    if transfer.progress > 0 {
                                        ProgressView(value: min(1.0, max(0.0, transfer.progress)), total: 1.0)
                                            .tint(Color.white)
                                    } else {
                                        ProgressView()
                                            .progressViewStyle(.linear)
                                            .tint(Color.white)
                                    }
                                }
                                .frame(maxWidth: 215)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            if let id = transfer.recordID {
                                if transferManager.activeRecords(for: settings.activeAccountID).contains(where: { $0.id == id }) { transferManager.cancel(recordID: id) }
                            } else {
                                transferManager.cancelAllActive(for: settings.activeAccountID)
                            }
                            showBanner("已取消当前传输任务")
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(Color.white.opacity(0.75))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5)
                    )
                } else if isSpeedBoosting {
                    HStack(spacing: 6) {
                        Image(systemName: "forward.fill")
                            .font(.caption2.bold())
                        Text("2.0x 倍速播放中")
                            .font(.caption.bold())
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                } else if let statusBanner {
                    Text(statusBanner)
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.8), in: Capsule())
                } else if superResolutionMode != .off && splitCompareSR && !isSRBypassedForHD {
                    let compareText: String = {
                        if let info = srResolutionInfo, info.sourceShortEdge > 0, info.outputShortEdge > 0 {
                            return "← 原画 \(info.sourceShortEdge)p   |   超分 \(info.outputShortEdge)p →"
                        }
                        return "← 原画   |   \(superResolutionMode.shortLabel) →"
                    }()
                    Text(compareText)
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.62), in: Capsule())
                        .allowsHitTesting(false)
                }
            }
        }
        .overlay {
            if let gestureValue {
                VStack(spacing: 6) {
                    if let previewFrame, scrubTime != nil {
                        Image(uiImage: previewFrame).resizable().scaledToFit().frame(maxWidth: 164, maxHeight: 96)
                    }
                    Text(gestureValue).monospacedDigit().foregroundStyle(.white)
                }.padding(12).background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 14))
                    .allowsHitTesting(false)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { surfaceWidth = $0 }
        .offset(y: dragOffsetY)
        .background(Color.black.opacity(max(0.35, 1.0 - Double(dragOffsetY / 380))).ignoresSafeArea())
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onChanged { value in
                    // Only capture clear downward drags so horizontal scrubbing is never disturbed
                    guard gestureValue == nil,
                          PlayerPan.canDismiss(start: value.startLocation.x, width: surfaceWidth,
                                               translation: value.translation) else {
                        return
                    }
                    dragOffsetY = value.translation.height * 0.85
                }
                .onEnded { value in
                    if gestureValue == nil,
                       PlayerPan.canDismiss(start: value.startLocation.x, width: surfaceWidth, translation: value.translation),
                       dragOffsetY > 110 || (dragOffsetY > 30 && value.predictedEndTranslation.height > 260) {
                        dismiss()
                    } else {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            dragOffsetY = 0
                        }
                    }
                }
        )
        .animation(.easeInOut(duration: 0.24), value: showTopControls)
        .animation(.easeInOut(duration: 0.16), value: isSpeedBoosting)
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            heatLimited = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        }
        .task(id: request.id) {
            guard request.mark != nil else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 8_000_000_000) } catch { return }
                savePosition()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            powerSaving = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            sceneInactive = false
            if player != nil && waitingForVideo { scheduleSlowHint() }
            if showTopControls { scheduleAutoHideIfPlaying() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            sceneInactive = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            sceneInactive = true
            slowTask?.cancel()
            frameTask?.cancel()
            previewFrame = nil
            savePosition()
            settings.flushPendingHistorySave()
        }
        .task(id: shouldPrepareNext) {
            guard shouldPrepareNext, let upcoming else { return }
            // Leave the current clip's first frame and initial buffer uncontested.
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !Task.isCancelled, shouldPrepareNext, player?.timeControlStatus == .playing else { return }
            VideoPrewarmManager.shared.prewarm(url: upcoming, referer: "https://x.com/",
                userAgent: nil, cookieHeader: nil, settings: settings, source: .viewport)
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)) { note in
            guard let item = note.object as? AVPlayerItem, item === player?.currentItem else { return }
            recordPlaybackFailure(item, error: note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)
            recoverPlayback(message: item.error?.localizedDescription ?? "播放中断，请重试", transient: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { note in
            guard let item = note.object as? AVPlayerItem, item === player?.currentItem else { return }
            savePosition(ended: true)
            if settings.reader.repeatVideo { player?.seek(to: .zero); player?.playImmediately(atRate: playbackRate) }
            else { onEnded?() }
        }
        .onAppear {
            let initialSeek: CMTime? = (!didApplyInitialSeek && request.startTime > 1.0)
                ? CMTime(seconds: request.startTime, preferredTimescale: 600)
                : nil
            didApplyInitialSeek = true
            setupPlayer(seekTo: initialSeek)
            if initialSeek != nil { showBanner("从 " + clockText(request.startTime) + " 继续播放") }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            guard let event = NXAudioSessionEvent.interruption(from: note) else { return }
            switch event {
            case .began:
                wasPlayingBeforeInterruption = player?.timeControlStatus == .playing
                if wasPlayingBeforeInterruption {
                    player?.pause()
                    savePosition()
                }
            case .ended(let shouldResume):
                if shouldResume, wasPlayingBeforeInterruption {
                    player?.playImmediately(atRate: playbackRate)
                }
                wasPlayingBeforeInterruption = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
            guard NXAudioSessionEvent.isOldDeviceUnavailableRouteChange(note) else { return }
            if player?.timeControlStatus == .playing {
                player?.pause()
                savePosition()
            }
        }
        .onDisappear {
            savePrompt = nil
            savePosition()
            sleepTimer?.cancel()
            bannerTask?.cancel()
            frameTask?.cancel()
            previewFrame = nil
            // Note: TransferManager.shared continues active downloads/uploads seamlessly in the background after player dismisses!
            if !isPiPActive {
                tearDownPlayer()
            }
        }
        .nxOnChange(of: request.id) { _, _ in savePrompt = nil }
        .nxOnChange(of: settings.activeAccountID) { _, _ in savePrompt = nil }
        .nxOnChange(of: settings.reader.repeatVideo) { _, repeatVideo in
            player?.actionAtItemEnd = repeatVideo ? .none : .pause
            if showTopControls { scheduleAutoHideIfPlaying() }
        }
        .nxOnChange(of: savePrompt != nil) { _, presented in
            if presented { autoHideTask?.cancel() }
            else if showTopControls { scheduleAutoHideIfPlaying() }
        }
        .nxOnChange(of: showGoogleDriveSettings) { _, presented in
            if presented { autoHideTask?.cancel() }
            else if showTopControls { scheduleAutoHideIfPlaying() }
        }
        .nxOnChange(of: showTransferHistory) { _, presented in
            if presented { autoHideTask?.cancel() }
            else if showTopControls { scheduleAutoHideIfPlaying() }
        }
        .videoSaveConfirmation($savePrompt, confirm: confirmVideoSave)
        .sheet(isPresented: $showGoogleDriveSettings) {
            GoogleDriveSettingsView(settings: settings, showDismissButton: true)
                .nxPresentationCornerRadius(24)
        }
        .sheet(isPresented: $showTransferHistory) {
            TransferHistoryView(
                settings: settings,
                showDismissButton: true,
                onNeedGoogleDriveBinding: {
                    showTransferHistory = false
                    showGoogleDriveSettings = true
                }
            )
            .nxPresentationCornerRadius(24)
        }
    }

    @ViewBuilder private func saveMenu(_ destination: TransferDestination, icon: String) -> some View {
        if saveChoices.count > 1 {
            Menu {
                ForEach(saveChoices) { choice in
                    Button(choice.quality.label) { askToSave(destination, choice: choice) }
                }
            } label: {
                Label(destination.actionTitle, systemImage: icon)
            }
        } else {
            Button {
                if let choice = saveChoices.first { askToSave(destination, choice: choice) }
            } label: {
                Label(destination.actionTitle, systemImage: icon)
            }
            .disabled(saveChoices.isEmpty)
        }
    }

    private var playerMoreMenu: some View {
        let activeCount = transferManager.activeRecords(for: settings.activeAccountID).count
        return Menu {
            saveMenu(.photoLibrary, icon: "square.and.arrow.down")
            saveMenu(.googleDrive, icon: "icloud.and.arrow.up")
            Button {
                scheduleAutoHideIfPlaying()
                showTransferHistory = true
            } label: {
                Label(activeCount > 0 ? "下载与传输记录（\(activeCount) 项进行中）" : "下载与传输记录",
                      systemImage: "arrow.down.circle")
            }
            Divider()
            Button(videoFill ? "适应屏幕" : "填满屏幕") {
                videoFill.toggle()
                scheduleAutoHideIfPlaying()
            }
            Toggle("单段循环", isOn: $settings.reader.repeatVideo)
            Menu("睡眠定时") {
                ForEach([10, 20, 30, 60], id: \.self) { minutes in
                    Button("\(minutes) 分钟后暂停") {
                        sleepTimer?.cancel()
                        sleepTimer = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: UInt64(minutes) * 60_000_000_000)
                            guard !Task.isCancelled else { return }
                            player?.pause()
                            sleepTimer = nil
                        }
                        showBanner("将在 \(minutes) 分钟后暂停")
                        scheduleAutoHideIfPlaying()
                    }
                }
                Button("取消定时") {
                    sleepTimer?.cancel()
                    sleepTimer = nil
                    scheduleAutoHideIfPlaying()
                }
                    .disabled(sleepTimer == nil)
            }
            if let mark = request.mark {
                Button(settings.shelf.later.contains(where: { $0.address == NXSavedLink.clean(mark.source) }) ? "移出稍后看" : "加入稍后看") {
                    settings.toggleLater(mark.source, title: request.title)
                    scheduleAutoHideIfPlaying()
                }
            }
            Divider()
            Button {
                UIPasteboard.general.string = activeURL.absoluteString
                showBanner("已复制视频流地址")
                scheduleAutoHideIfPlaying()
            } label: {
                Label("复制视频流地址", systemImage: "link")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(Color.black.opacity(0.5), in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5))
                .overlay(alignment: .topTrailing) {
                    if activeCount > 0 {
                        Circle().fill(.cyan).frame(width: 8, height: 8)
                            .overlay(Circle().stroke(.black.opacity(0.6), lineWidth: 1))
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .fixedSize()
        .accessibilityLabel("更多视频操作")
        .accessibilityHint("下载到系统相册、上传到 Google Drive 或调整播放选项")
        .accessibilityValue(activeCount > 0 ? "\(activeCount) 项传输进行中" : "")
    }

    private func savePosition(ended: Bool = false) {
        guard let mark = request.mark, let player, let item = player.currentItem,
              item.status == .readyToPlay, readyForDisplay else { return }
        settings.storeProgress(mark, seconds: player.currentTime().seconds, length: item.duration.seconds, ended: ended)
    }

    private func clockText(_ value: Double) -> String {
        NXMediaFormatting.clock(value)
    }

    private func seekToSeconds(_ value: Double) {
        guard let player, let duration = player.currentItem?.duration.seconds,
              duration.isFinite, duration > 0, value.isFinite else { return }
        let start = ProcessInfo.processInfo.systemUptime
        seekingSince = start
        player.currentItem?.cancelPendingSeeks()
        let target = CMTime(seconds: min(max(0, value), duration), preferredTimescale: 600)
        let tolerance = CMTime(seconds: 0.25, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance) { done in
            Task { @MainActor in
                guard self.player === player, seekingSince == start else { return }
                seekingSince = nil
                guard done else { return }
                NXTimings.shared.record(.seek, (ProcessInfo.processInfo.systemUptime - start) * 1000)
                savePosition()
            }
        }
    }

    private func adjustGesture(_ kind: PlayerPan?, _ delta: Double, _ end: Bool) {
        guard let player else { return }
        if end {
            if kind == .seek, let time = scrubTime { seekToSeconds(time) }
            frameTask?.cancel()
            scrubTime = nil
            previewFrame = nil
            gestureValue = nil
            dragOffsetY = 0
            return
        }
        if kind == .seek {
            guard let item = player.currentItem, item.duration.seconds.isFinite, item.duration.seconds > 0,
                  player.currentTime().seconds.isFinite else { return }
            let target = max(0, min(item.duration.seconds, (scrubTime ?? player.currentTime().seconds) + delta * 90))
            scrubTime = target
            gestureValue = clockText(target) + " / " + clockText(item.duration.seconds)
            frameTask?.cancel()
            guard activeURL.pathExtension.lowercased() == "mp4", !heatLimited,
                  !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
            frameTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled else { return }
                let generator = AVAssetImageGenerator(asset: item.asset)
                generator.maximumSize = CGSize(width: 328, height: 192)
                generator.appliesPreferredTrackTransform = true
                guard let result = try? await generator.image(at: CMTime(seconds: target, preferredTimescale: 600)),
                      !Task.isCancelled, self.player === player, scrubTime == target else { return }
                previewFrame = UIImage(cgImage: result.image)
            }
        } else if kind == .brightness {
            brightnessDim = min(0.75, max(0.0, brightnessDim - delta))
            let percent = Int(((1.0 - brightnessDim / 0.75) * 100).rounded())
            gestureValue = "画面亮度 \(percent)%"
        }
    }

    private func handleVideoSurfaceTap() {
        withAnimation(.easeInOut(duration: 0.22)) {
            showTopControls.toggle()
        }
        if showTopControls {
            scheduleAutoHideIfPlaying()
        } else {
            autoHideTask?.cancel()
        }
    }

    private var isOverlayPresented: Bool {
        savePrompt != nil || showGoogleDriveSettings || showTransferHistory
    }

    private var canAutoHideTopControls: Bool {
        VideoChromeAutoHidePolicy.shouldScheduleAutoHide(
            autoHideEnabled: settings.enhancements.autoHidePlayerControls,
            isVideoActive: player != nil,
            isChromeVisible: showTopControls,
            isActivelyPlaying: player?.timeControlStatus == .playing,
            isVoiceOverRunning: UIAccessibility.isVoiceOverRunning,
            isOverlayPresented: isOverlayPresented,
            hasError: playbackError != nil
        )
    }

    private func scheduleAutoHideIfPlaying() {
        autoHideTask?.cancel()
        guard canAutoHideTopControls else {
            return
        }
        autoHideTask = Task { @MainActor in
            do {
                try await Task.sleep(for: VideoChromeAutoHidePolicy.defaultDelay)
            } catch {
                return
            }
            guard !Task.isCancelled, canAutoHideTopControls else { return }
            withAnimation(.easeInOut(duration: 0.28)) {
                showTopControls = false
            }
        }
    }

    private func resumePosition() -> CMTime? {
        guard let time = player?.currentTime(), time.seconds.isFinite, time.seconds > 0.5 else {
            return resumeTarget
        }
        return time
    }

    private func switchQuality(to option: VideoQualityOption) {
        guard option.url != activeURL else { return }
        let resumeTime = resumePosition()
        playbackTrace?.record(.quality)
        previousQuality = activeURL
        recovery = PlaybackRecovery()
        manualSelectedURL = option.url
        showBanner("正在切换至\(option.label)")
        setupPlayer(seekTo: resumeTime, playWhenReady: wantsPlayback)
    }

    // A frame can appear before the seek back to the last position completes.
    private var waitingForVideo: Bool {
        !readyForDisplay || isBuffering || resumeTarget != nil
    }

    private func scheduleSlowHint() {
        slowTask?.cancel()
        guard let current = player else { return }
        slowTask = Task { @MainActor [weak current] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard !Task.isCancelled, let current, player === current, waitingForVideo else { return }
            showSlowHint = true
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            guard !Task.isCancelled, player === current, UIApplication.shared.applicationState == .active,
                  !readyForDisplay || resumeTarget != nil ||
                    (isBuffering && wantsPlayback && current.timeControlStatus == .waitingToPlayAtSpecifiedRate)
            else { return }
            if scrubTime != nil || seekingSince.map({ ProcessInfo.processInfo.systemUptime - $0 < 12 }) == true {
                scheduleSlowHint()
                return
            }
            playbackTrace?.record(readyForDisplay ? .stalled : .timeout, .failure)
            NXTimings.shared.recordTimeout(readyForDisplay ? .stall : .startup)
            recoverPlayback(message: "视频加载超时，请检查网络后重试", transient: true)
        }
    }

    private func recordPlaybackFailure(_ item: AVPlayerItem, error: Error? = nil) {
        let status = item.errorLog()?.events.last?.errorStatusCode
        playbackTrace?.record(.player, .failure, http: status.flatMap { (400...599).contains($0) ? $0 : nil },
                              error: error ?? item.error)
    }

    private func recoverPlayback(message: String, transient: Bool) {
        guard player != nil else { return }
        let position = resumePosition()
        let previous = manualSelectedURL == nil ? nil : previousQuality
        let step = recovery.next(after: activeURL, candidates: candidateURLs, previous: previous, transient: transient)
        switch step {
        case .switchTo(let next):
            playbackTrace?.record(.switchSource)
            manualSelectedURL = nil
            previousQuality = nil
            candidateIndex = next
            showBanner(candidateURLs[next] == previous ? "正在恢复原画质" : "正在尝试同一视频的备用来源")
            setupPlayer(seekTo: position, playWhenReady: wantsPlayback)
        case .retry:
            playbackTrace?.record(.retry)
            showBanner("连接中断，正在重试")
            setupPlayer(seekTo: position, playWhenReady: wantsPlayback)
        case .stop:
            playbackTrace?.record(.stop)
            resumeTarget = position
            savePosition()
            tearDownPlayer()
            isBuffering = false
            showTopControls = true
            playbackError = message
        }
    }

    private var shouldPrepareNext: Bool {
        upcoming != nil && upcoming != request.url && readyForDisplay && wantsPlayback &&
            !isBuffering && !settings.reader.repeatVideo && settings.enhancements.enableVideoPrewarm && !sceneInactive
    }

    private func setupPlayer(seekTo resumeTime: CMTime?, playWhenReady: Bool = true) {
        savePosition()
        frameTask?.cancel()
        scrubTime = nil
        gestureValue = nil
        previewFrame = nil
        tearDownPlayer(deactivateAudioSession: false)
        playerStarted = ProcessInfo.processInfo.systemUptime
        readyForDisplay = false
        showSlowHint = false
        waitingStarted = nil
        playbackError = nil
        isBuffering = true
        wantsPlayback = playWhenReady
        let validResume = resumeTime.flatMap { $0.seconds.isFinite && $0.seconds > 0.5 ? $0 : nil }
        resumeTarget = validResume
        liveResolution = nil
        showTopControls = true

        // Claim audible playback on the shared app-wide audio session coordinator.
        NXSharedAudioSession.shared.setMode(.audiblePlayback, owner: audioSessionOwner)

        let targetURL = activeURL
        if playbackTrace?.isCurrent != true { playbackTrace = NXDiagnostics.shared.start(.video) }
        let hls = qualityOptions.contains { $0.url == targetURL && $0.isHLS } || targetURL.pathExtension.lowercased() == "m3u8"
        playbackTrace?.record(hls ? .hls : .direct)
        let prepared: VideoPrewarmManager.PreparedPlayback
        if let prewarmed = VideoPrewarmManager.shared.takePrewarmed(
            for: targetURL, referer: request.referer, userAgent: request.userAgent,
            mediaCredentials: request.mediaCredentials
        ) {
            prepared = prewarmed
        } else {
            prepared = VideoPrewarmManager.shared.buildPlayer(
                url: targetURL,
                referer: request.referer,
                userAgent: request.userAgent,
                cookieHeader: nil,
                mediaCredentials: request.mediaCredentials,
                settings: settings,
                forPrewarm: false
            )
        }

        self.resourceLoader = prepared.resourceLoader
        self.hlsRewriteLoader = prepared.hlsRewriteLoader
        let item = prepared.item
        let avPlayer = prepared.player
        let targetRate = playbackRate

        let startAtReady: @MainActor () -> Void = {
            if let seekTime = validResume {
                // Fast keyframe-snapped seek (avoids multi-second frame-exact black-screen decode stalls!)
                let tol = CMTime(seconds: 0.5, preferredTimescale: 600)
                avPlayer.seek(to: seekTime, toleranceBefore: tol, toleranceAfter: tol) { finished in
                    Task { @MainActor in
                        guard player === avPlayer else { return }
                        resumeTarget = nil
                        if !waitingForVideo { slowTask?.cancel(); showSlowHint = false }
                        if finished && wantsPlayback { avPlayer.playImmediately(atRate: playbackRate) }
                    }
                }
            } else if playWhenReady && wantsPlayback {
                avPlayer.playImmediately(atRate: playbackRate)
            }
        }

        timeControlObservation = avPlayer.observe(\.timeControlStatus, options: [.initial, .new]) { observed, _ in
            let status = observed.timeControlStatus
            Task { @MainActor in
                guard player === avPlayer, status == avPlayer.timeControlStatus else { return }
                isBuffering = (status == .waitingToPlayAtSpecifiedRate)
                if status == .waitingToPlayAtSpecifiedRate {
                    autoHideTask?.cancel()
                    if readyForDisplay && waitingStarted == nil { waitingStarted = ProcessInfo.processInfo.systemUptime }
                    scheduleSlowHint()
                } else {
                    if status == .playing, let start = waitingStarted {
                        NXTimings.shared.record(.stall, (ProcessInfo.processInfo.systemUptime - start) * 1000)
                    }
                    waitingStarted = nil
                    if !waitingForVideo { slowTask?.cancel(); showSlowHint = false }
                }
                if status == .playing {
                    wantsPlayback = true
                    if showTopControls {
                        scheduleAutoHideIfPlaying()
                    }
                } else if status == .paused {
                    if readyForDisplay && item.status == .readyToPlay && resumeTarget == nil {
                        wantsPlayback = false
                    }
                    autoHideTask?.cancel()
                    withAnimation(.easeInOut(duration: 0.22)) {
                        showTopControls = true
                    }
                }
            }
        }

        presentationSizeObservation = item.observe(\.presentationSize, options: [.initial, .new]) { observedItem, _ in
            let resolution = VideoResolution(observedItem.presentationSize)
            Task { @MainActor in
                guard player === avPlayer else { return }
                liveResolution = resolution
            }
        }

        final class OnceGate {
            var fired = false
        }
        let readyGate = OnceGate()
        statusObservation = item.observe(\.status, options: [.initial, .new]) { observedItem, _ in
            let status = observedItem.status
            let errMsg = observedItem.error?.localizedDescription ?? "无法解析或连接该视频流"
            Task { @MainActor in
                guard player === avPlayer else { return }
                switch status {
                case .readyToPlay:
                    if !readyGate.fired {
                        readyGate.fired = true
                        startAtReady()
                    }
                case .failed:
                    recordPlaybackFailure(observedItem)
                    let error = observedItem.error as NSError?
                    let temporary = error?.domain == NSURLErrorDomain &&
                        [NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost].contains(error?.code ?? 0)
                    recoverPlayback(message: errMsg, transient: temporary)
                default:
                    break
                }
            }
        }

        avPlayer.defaultRate = targetRate
        avPlayer.actionAtItemEnd = settings.reader.repeatVideo ? .none : .pause
        self.player = avPlayer
        scheduleSlowHint()
        // A warm item can start synchronously. The initial KVO delivery must not seek or play twice.
        if item.status == .readyToPlay {
            readyGate.fired = true
            startAtReady()
        } else if playWhenReady && validResume == nil && item.status == .unknown {
            avPlayer.play()
        }
    }

    private func tearDownPlayer(deactivateAudioSession: Bool = true) {
        frameTask?.cancel()
        frameTask = nil
        seekingSince = nil
        isSpeedBoosting = false
        slowTask?.cancel()
        slowTask = nil
        autoHideTask?.cancel()
        autoHideTask = nil
        statusObservation?.invalidate()
        statusObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        presentationSizeObservation?.invalidate()
        presentationSizeObservation = nil
        player?.cancelPendingPrerolls()
        player?.currentItem?.cancelPendingSeeks()
        player?.pause()
        player?.currentItem?.asset.cancelLoading()
        player?.replaceCurrentItem(with: nil)
        player = nil
        resourceLoader?.cancelAll()
        resourceLoader = nil
        hlsRewriteLoader?.cancelAll()
        hlsRewriteLoader = nil
        if deactivateAudioSession {
            NXSharedAudioSession.shared.release(owner: audioSessionOwner)
        }
    }

    private func applySuperResolution(_ mode: VideoSuperResolutionMode) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        superResolutionMode = mode
        settings.enhancements.videoSuperResolution = mode
        if mode == .off {
            splitCompareSR = false
            isSRBypassedForHD = false
            srResolutionInfo = nil
            showBanner("已关闭 Metal 实时超分")
        } else {
            showBanner("已开启：\(mode.rawValue)")
        }
        scheduleAutoHideIfPlaying()
    }

    private func applySuperResolutionStrength(_ strength: VideoSuperResolutionStrength) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        superResolutionStrength = strength
        settings.enhancements.videoSuperResolutionStrength = strength
        showBanner("超分锐化强度：\(strength.rawValue)")
        scheduleAutoHideIfPlaying()
    }

    private func toggleAutoBypassHD() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        autoBypassHD.toggle()
        settings.enhancements.videoSuperResolutionAutoBypassHD = autoBypassHD
        showBanner(autoBypassHD ? "已开启 ≥1080p 原画自动旁路省电" : "已关闭高清旁路，1080p+ 也将启用超分")
        scheduleAutoHideIfPlaying()
    }

    private func askToSave(_ destination: TransferDestination, choice: VideoSaveChoice) {
        scheduleAutoHideIfPlaying()
        let target: NXVideoSaveTarget
        switch destination {
        case .photoLibrary: target = .album
        case .googleDrive:
            guard let drive = GoogleDriveService.captureDestination(settings: settings) else {
                showBanner("请先绑定 Google Drive 账号")
                showGoogleDriveSettings = true
                return
            }
            target = .drive(drive)
        }
        savePrompt = SavePrompt((id: request.id, choice: choice), target: target,
                                subject: "当前视频（\(choice.quality.label)）", settings: settings)
    }

    private func confirmVideoSave(_ prompt: SavePrompt) {
        guard prompt.isCurrent(settings), prompt.selection.id == request.id,
              saveChoices.contains(prompt.selection.choice) else {
            showBanner("视频或保存目标已更改，请重新选择")
            return
        }
        switch prompt.target {
        case .album:
            showBanner("已加入相册保存队列，可在传输记录查看进度")
        case .drive:
            showBanner("已加入 Google Drive 传输队列")
        }
        transferManager.enqueueVideo(
            request: request, destination: prompt.target.destination, choice: prompt.selection.choice, settings: settings
        ) { _, message in showBanner(message) }
    }

    private func applyPlaybackRate(_ rate: Float) {
        playbackRate = rate
        settings.enhancements.lastPlaybackRate = rate
        guard let player else { return }
        player.defaultRate = rate
        if player.timeControlStatus == .playing {
            player.rate = rate
        }
    }

    private func handleSpeedBoost(_ boosting: Bool) {
        guard let player else { return }
        if boosting {
            guard !isSpeedBoosting else { return }
            isSpeedBoosting = true
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if player.timeControlStatus == .playing || player.rate > 0 {
                player.rate = 2.0
            }
        } else if isSpeedBoosting {
            isSpeedBoosting = false
            if player.timeControlStatus == .playing || player.rate > 0 {
                player.rate = playbackRate
            }
        }
    }

    private func formatRate(_ rate: Float) -> String {
        let formatter = NumberFormatter()
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        let num = formatter.string(from: NSNumber(value: rate)) ?? "\(rate)"
        return "\(num)x"
    }

    private func showBanner(_ message: String) {
        statusBanner = message
        bannerTask?.cancel()
        bannerTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(2500)) } catch { return }
            if statusBanner == message {
                statusBanner = nil
            }
        }
    }
}

private struct AVPlayerContainer: UIViewControllerRepresentable {
    let player: AVPlayer
    let step: Int
    let gestures: Bool
    let fill: Bool
    let skip: (Double) -> Void
    let updateGesture: (PlayerPan?, Double, Bool) -> Void
    let setFill: (Bool) -> Void
    let firstFrame: () -> Void
    let superResolutionMode: VideoSuperResolutionMode
    let superResolutionStrength: VideoSuperResolutionStrength
    let autoBypassHD: Bool
    let splitCompareSR: Bool
    let onBypassStateChanged: (Bool) -> Void
    let onResolutionInfoChanged: (SRResolutionInfo?) -> Void
    let onLongPressBoostChanged: (Bool) -> Void
    let onSingleTap: () -> Void
    var onPiPChanged: ((Bool) -> Void)? = nil
    var onPiPStoppedAfterDismiss: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onBypassStateChanged: onBypassStateChanged,
            onResolutionInfoChanged: onResolutionInfoChanged,
            onLongPressBoostChanged: onLongPressBoostChanged,
            onSingleTap: onSingleTap,
            onPiPChanged: onPiPChanged,
            onPiPStoppedAfterDismiss: onPiPStoppedAfterDismiss
        )
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.delegate = context.coordinator
        controller.player = player
        controller.showsPlaybackControls = true
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.entersFullScreenWhenPlaybackBegins = false
        controller.exitsFullScreenWhenPlaybackEnds = false
        controller.updatesNowPlayingInfoCenter = false
        // Keep AVPlayerViewController's native PiP/Mute overlay cleanly below our floating top bar
        controller.additionalSafeAreaInsets = UIEdgeInsets(top: 52, left: 0, bottom: 0, right: 0)

        controller.loadViewIfNeeded()
        context.coordinator.watchDisplay(controller, player: player, ready: firstFrame)

        context.coordinator.configureSuperResolution(
            in: controller, player: player, mode: superResolutionMode,
            strength: superResolutionStrength, autoBypassHD: autoBypassHD, splitCompare: splitCompareSR
        )

        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPress.minimumPressDuration = 0.38
        longPress.cancelsTouchesInView = false
        longPress.delegate = context.coordinator
        controller.view.addGestureRecognizer(longPress)

        let tap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTap(_:))
        )
        tap.cancelsTouchesInView = false
        tap.delaysTouchesEnded = false
        tap.delegate = context.coordinator
        controller.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        let coordinator = context.coordinator
        coordinator.actions = self
        let doubleTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.jump(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = coordinator
        tap.require(toFail: doubleTap)
        controller.view.addGestureRecognizer(doubleTap)
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.zoom(_:)))
        pinch.delegate = coordinator
        controller.view.addGestureRecognizer(pinch)
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.move(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = coordinator
        coordinator.pan = pan
        coordinator.doubleTap = doubleTap
        controller.view.addGestureRecognizer(pan)
        controller.view.addGestureRecognizer(tap)

        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        context.coordinator.actions = self
        uiViewController.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        context.coordinator.onBypassStateChanged = onBypassStateChanged
        context.coordinator.onResolutionInfoChanged = onResolutionInfoChanged
        context.coordinator.onLongPressBoostChanged = onLongPressBoostChanged
        context.coordinator.onSingleTap = onSingleTap
        if uiViewController.player !== player {
            uiViewController.player = player
            context.coordinator.watchDisplay(uiViewController, player: player, ready: firstFrame)
        }
        context.coordinator.configureSuperResolution(
            in: uiViewController, player: player, mode: superResolutionMode,
            strength: superResolutionStrength, autoBypassHD: autoBypassHD, splitCompare: splitCompareSR
        )
    }

    static func dismantleUIViewController(_ uiViewController: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.actions = nil
        coordinator.displayObservation?.invalidate()
        coordinator.releaseSuperResolution()
        coordinator.isDismissed = true
        if !coordinator.isUsingPictureInPicture {
            uiViewController.delegate = nil
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate, AVPlayerViewControllerDelegate {
        var onBypassStateChanged: (Bool) -> Void
        var onResolutionInfoChanged: (SRResolutionInfo?) -> Void
        var onLongPressBoostChanged: (Bool) -> Void
        var onSingleTap: () -> Void
        var onPiPChanged: ((Bool) -> Void)?
        var onPiPStoppedAfterDismiss: (() -> Void)?
        var displayObservation: NSKeyValueObservation?
        var isDismissed = false

        func watchDisplay(_ controller: AVPlayerViewController, player: AVPlayer, ready: @escaping () -> Void) {
            displayObservation?.invalidate()
            displayObservation = controller.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak player] view, _ in
                Task { @MainActor [weak view] in
                    guard let view, let player, view.player === player, view.isReadyForDisplay else { return }
                    ready()
                }
            }
        }

        private var srOverlay: MetalSuperResolutionOverlay?
        fileprivate var isUsingPictureInPicture = false

        init(
            onBypassStateChanged: @escaping (Bool) -> Void,
            onResolutionInfoChanged: @escaping (SRResolutionInfo?) -> Void,
            onLongPressBoostChanged: @escaping (Bool) -> Void,
            onSingleTap: @escaping () -> Void,
            onPiPChanged: ((Bool) -> Void)? = nil,
            onPiPStoppedAfterDismiss: (() -> Void)? = nil
        ) {
            self.onBypassStateChanged = onBypassStateChanged
            self.onResolutionInfoChanged = onResolutionInfoChanged
            self.onLongPressBoostChanged = onLongPressBoostChanged
            self.onSingleTap = onSingleTap
            self.onPiPChanged = onPiPChanged
            self.onPiPStoppedAfterDismiss = onPiPStoppedAfterDismiss
        }

        func configureSuperResolution(
            in controller: AVPlayerViewController, player: AVPlayer,
            mode: VideoSuperResolutionMode, strength: VideoSuperResolutionStrength,
            autoBypassHD: Bool, splitCompare: Bool
        ) {
            guard mode != .off else {
                releaseSuperResolution()
                return
            }
            let overlay: MetalSuperResolutionOverlay
            if let srOverlay {
                overlay = srOverlay
            } else {
                overlay = MetalSuperResolutionOverlay()
                overlay.onBypassStateChanged = { [weak self] bypassed in
                    Task { @MainActor [weak self] in
                        guard let self, self.srOverlay?.isBypassedForHD == bypassed else { return }
                        self.onBypassStateChanged(bypassed)
                    }
                }
                overlay.onResolutionInfoChanged = { [weak self] info in
                    Task { @MainActor [weak self] in
                        guard let self, let overlay = self.srOverlay, overlay.currentResolutionInfo == info else { return }
                        self.onResolutionInfoChanged(info)
                    }
                }
                srOverlay = overlay
            }
            if let view = overlay.mtkView, view.superview == nil, let host = controller.contentOverlayView {
                view.frame = host.bounds
                view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                host.addSubview(view)
            }
            overlay.mode = mode
            overlay.strength = strength
            overlay.autoBypassHD = autoBypassHD
            overlay.splitCompare = splitCompare
            overlay.videoGravity = controller.videoGravity
            overlay.isSuspendedForPiP = isUsingPictureInPicture
            overlay.attach(to: player)
        }

        func releaseSuperResolution() {
            guard let overlay = srOverlay else { return }
            srOverlay = nil
            overlay.onBypassStateChanged = nil
            overlay.onResolutionInfoChanged = nil
            overlay.tearDown()
            overlay.mtkView?.removeFromSuperview()
        }

        var actions: AVPlayerContainer?
        weak var pan: UIPanGestureRecognizer?
        weak var doubleTap: UITapGestureRecognizer?
        var direction: PlayerPan?
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let view = gestureRecognizer.view, let actions else { return true }
            if gestureRecognizer !== pan && gestureRecognizer !== doubleTap && !(gestureRecognizer is UIPinchGestureRecognizer) { return true }
            let point = gestureRecognizer.location(in: view)
            let x = point.x / max(1, view.bounds.width)
            guard !UIAccessibility.isVoiceOverRunning, point.y > 54, point.y < view.bounds.height - 104,
                  !(view.hitTest(point, with: nil) is UIControl) else { return false }
            if gestureRecognizer === doubleTap { return actions.step > 0 && (x < 0.38 || x > 0.62) }
            guard actions.gestures else { return false }
            if let pan = gestureRecognizer as? UIPanGestureRecognizer {
                let start = point.x - pan.translation(in: view).x
                direction = PlayerPan.action(x: start / max(1, view.bounds.width), velocity: pan.velocity(in: view))
                return direction != nil
            }
            return true
        }
        @objc func jump(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let view = gesture.view, let actions else { return }
            actions.skip(Double(actions.step) * (gesture.location(in: view).x < view.bounds.midX ? -1 : 1))
        }
        @objc func zoom(_ gesture: UIPinchGestureRecognizer) {
            guard gesture.state == .ended else { return }
            if gesture.scale > 1.1 || gesture.scale < 0.9 { actions?.setFill(gesture.scale > 1) }
        }
        @objc func move(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view, let direction else { return }
            let movement = gesture.translation(in: view)
            gesture.setTranslation(.zero, in: view)
            let delta = direction == .seek ? movement.x / max(1, view.bounds.width) : -movement.y / max(1, view.bounds.height)
            if gesture.state == .changed || gesture.state == .began {
                actions?.updateGesture(direction, Double(delta), false)
            } else {
                actions?.updateGesture(gesture.state == .ended ? direction : nil, 0, true)
                self.direction = nil
            }
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            switch gesture.state {
            case .began:
                onLongPressBoostChanged(true)
            case .ended, .cancelled, .failed:
                onLongPressBoostChanged(false)
            default:
                break
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let tap = gestureRecognizer as? UITapGestureRecognizer, tap.numberOfTapsRequired == 1,
                  let surface = tap.view else { return true }
            // AVKit can reveal controls before our single tap finishes waiting for a double tap.
            // Use the original touch target so a newly visible button cannot swallow the tap.
            guard touch.location(in: surface).y < surface.bounds.maxY - 120 else { return false }
            var target = touch.view
            while let view = target, view !== surface {
                if view is UIControl { return false }
                target = view.superview
            }
            return true
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended else { return }
            onSingleTap()
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // Share single taps with AVKit, keeping double-tap seeking exclusive.
            if let tap = gestureRecognizer as? UITapGestureRecognizer,
               let other = otherGestureRecognizer as? UITapGestureRecognizer {
                return tap.numberOfTapsRequired == 1 && other.numberOfTapsRequired == 1
            }
            return !(gestureRecognizer is UIPanGestureRecognizer || gestureRecognizer is UIPinchGestureRecognizer)
        }

        nonisolated func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self.isUsingPictureInPicture = true
                    self.srOverlay?.isSuspendedForPiP = true
                    self.onPiPChanged?(true)
                }
            } else {
                Task { @MainActor in
                    self.isUsingPictureInPicture = true
                    self.srOverlay?.isSuspendedForPiP = true
                    self.onPiPChanged?(true)
                }
            }
        }

        nonisolated func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
            Task { @MainActor in
                self.isUsingPictureInPicture = false
                self.srOverlay?.isSuspendedForPiP = false
                self.onPiPChanged?(false)
                if self.isDismissed {
                    playerViewController.delegate = nil
                    self.onPiPStoppedAfterDismiss?()
                }
            }
        }

        nonisolated func playerViewController(
            _ playerViewController: AVPlayerViewController,
            restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
        ) {
            Task { @MainActor in
                self.isUsingPictureInPicture = false
                self.srOverlay?.isSuspendedForPiP = false
                self.onPiPChanged?(false)
                completionHandler(true)
            }
        }
    }
}
