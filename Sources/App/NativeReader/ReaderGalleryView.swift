import SwiftUI
import Vision

@MainActor
struct ReaderGallery: View {
    let selection: GallerySelection
    let mediaSaver: (any ReaderMediaSaver)?
    let activeTransfer: ReaderActiveTransferBanner?
    let transferBanner: ReaderTransferBannerModel?
    let transfersSheet: (@MainActor () -> AnyView)?
    var onTranslateText: ((String) -> Void)? = nil
    var onSummarizeText: ((String) -> Void)? = nil
    var onOpenWebFallback: ((URL, String?) -> Void)? = nil
    var chromeAutoHideDelay: Duration = VideoChromeAutoHidePolicy.defaultDelay
    var onChromeChanged: ((Bool) -> Void)? = nil
    @State private var page: Int
    @State private var chrome = true
    @State private var chromeAutoHideNonce = 0
    @State private var pull: CGFloat = 0
    @State private var showDescription = false
    @State private var showTransfers = false
    @State private var savingImages = false
    @State private var pendingVideoSave: ReaderVideoSaveConfirmation?
    @State private var saveBanner: ReaderMediaSaveFeedback?
    @State private var saveBannerToken = UUID()
    @State private var loadedPhotos = [Int: UIImage]()
    @State private var recognizingOCR = false
    @State private var ocrText: String = ""
    @State private var showOCRSheet = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @StateObject private var playback: ReaderPlayback
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerCancelActiveTransfer) private var cancelActiveTransfer

    init(selection: GallerySelection, playback: ReaderPlayback? = nil,
         mediaSaver: (any ReaderMediaSaver)? = nil,
         activeTransfer: ReaderActiveTransferBanner? = nil,
         transferBanner: ReaderTransferBannerModel? = nil,
         transfersSheet: (@MainActor () -> AnyView)? = nil,
         onTranslateText: ((String) -> Void)? = nil,
         onSummarizeText: ((String) -> Void)? = nil,
         onOpenWebFallback: ((URL, String?) -> Void)? = nil,
         chromeAutoHideDelay: Duration = VideoChromeAutoHidePolicy.defaultDelay,
         onChromeChanged: ((Bool) -> Void)? = nil) {
        self.selection = selection
        self.mediaSaver = mediaSaver
        self.activeTransfer = activeTransfer
        self.transferBanner = transferBanner
        self.transfersSheet = transfersSheet
        self.onTranslateText = onTranslateText
        self.onSummarizeText = onSummarizeText
        self.onOpenWebFallback = onOpenWebFallback
        self.chromeAutoHideDelay = chromeAutoHideDelay
        self.onChromeChanged = onChromeChanged
        _page = State(initialValue: selection.index)
        _playback = StateObject(wrappedValue: playback ?? ReaderPlayback(progress: ReaderProgress()))
    }

    private struct ChromeAutoHideID: Equatable {
        let eligible: Bool
        let page: Int
        let nonce: Int
    }

    private var isCurrentVideoActive: Bool {
        current?.movieURL != nil && playback.media == current
    }

    private var isOverlayPresented: Bool {
        showDescription || showTransfers || showOCRSheet || pendingVideoSave != nil
    }

    private var canAutoHideChrome: Bool {
        VideoChromeAutoHidePolicy.shouldScheduleAutoHide(
            autoHideEnabled: playback.options.autoHideControls,
            isVideoActive: isCurrentVideoActive,
            isChromeVisible: chrome,
            isActivelyPlaying: playback.isActivelyPlaying,
            isVoiceOverRunning: voiceOverEnabled || UIAccessibility.isVoiceOverRunning,
            isOverlayPresented: isOverlayPresented,
            hasError: playback.phase == .failed
        )
    }

    private func resetChromeAutoHideTimer() {
        if chrome {
            chromeAutoHideNonce &+= 1
        }
    }

    private var current: ReaderPost.Media? {
        selection.media.indices.contains(page) ? selection.media[page] : nil
    }

    private var caption: String { current?.description.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }

    private var remotePhotoURLs: [URL] {
        selection.media.compactMap { $0.movie == nil ? $0.remoteArtworkURL : nil }
    }

    private var saveVariants: [ReaderPost.Media.Variant] {
        guard let item = current, item.movieURL != nil else { return [] }
        var result = item.mp4Variants
        if result.isEmpty,
           let url = item.movieURL,
           url.scheme?.lowercased() == "https",
           url.pathExtension.lowercased() != "m3u8" {
            result.append(ReaderPost.Media.Variant(url: url, bitrate: nil, adaptive: false))
        }
        if let hls = item.variants.first(where: { $0.adaptive || $0.url.pathExtension.lowercased() == "m3u8" }),
           !result.contains(where: { $0.url == hls.url }) {
            result.append(hls)
        } else if result.isEmpty,
                  let url = item.movieURL,
                  url.scheme?.lowercased() == "https",
                  url.pathExtension.lowercased() == "m3u8" {
            result.append(ReaderPost.Media.Variant(url: url, bitrate: nil, adaptive: true))
        }
        return result
    }

    private var primarySaveVariant: ReaderPost.Media.Variant? {
        let variants = saveVariants
        guard !variants.isEmpty else { return nil }
        if let url = playback.url, let matched = variants.first(where: { $0.url == url }) {
            return matched
        }
        return variants.first(where: { !$0.adaptive && $0.url.pathExtension.lowercased() != "m3u8" }) ?? variants.first
    }

    private func saveVariantMenuLabel(_ variant: ReaderPost.Media.Variant) -> String {
        if variant.adaptive || variant.url.pathExtension.lowercased() == "m3u8" {
            return nxL("HLS 原画")
        }
        return variant.label
    }

    private func showSaveBanner(_ feedback: ReaderMediaSaveFeedback) {
        let token = UUID()
        saveBannerToken = token
        saveBanner = feedback
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if saveBannerToken == token { saveBanner = nil }
        }
    }

    private func triggerImageSave(_ urls: [URL]) {
        guard let saver = mediaSaver, !savingImages, !urls.isEmpty else { return }
        let accountToken = saver.currentAccountToken()
        savingImages = true
        Task { @MainActor in
            defer { savingImages = false }
            let feedback = await saver.saveImages(urls, accountToken: accountToken)
            guard saver.currentAccountToken() == accountToken else { return }
            showSaveBanner(feedback)
        }
    }

    private func requestVideoSave(
        media: ReaderPost.Media,
        variant: ReaderPost.Media.Variant,
        destination: ReaderMediaSaveDestination
    ) {
        guard let saver = mediaSaver else { return }
        switch saver.prepareVideoSave(media: media, variant: variant, destination: destination,
                                      sourcePermalink: selection.sourcePermalink) {
        case .confirm(let confirmation):
            pendingVideoSave = confirmation
        case .unavailable(let feedback):
            resetChromeAutoHideTimer()
            showSaveBanner(feedback)
        }
    }

    private func confirmVideoSave(_ confirmation: ReaderVideoSaveConfirmation) {
        guard let saver = mediaSaver else { return }
        let feedback = saver.commitVideoSave(confirmation) { result in
            showSaveBanner(result)
        }
        showSaveBanner(feedback)
    }

    private func runOCR() {
        guard !recognizingOCR, let item = current, item.movie == nil else { return }
        let image = loadedPhotos[page] ?? UIImage(named: item.artwork + ".jpg")
        guard let cgImage = image?.cgImage else {
            showSaveBanner(ReaderMediaSaveFeedback(success: false, message: "图片尚未加载完成，请稍后重试。"))
            return
        }
        recognizingOCR = true
        Task.detached(priority: .userInitiated) {
            let text: String = autoreleasepool {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP"]
                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                do {
                    try handler.perform([request])
                    let observations = request.results ?? []
                    let lines = observations.compactMap { $0.topCandidates(1).first?.string }
                    return lines.joined(separator: "\n")
                } catch {
                    return ""
                }
            }
            await MainActor.run {
                recognizingOCR = false
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    showSaveBanner(ReaderMediaSaveFeedback(success: false, message: "未在当前图片中识别到文字。"))
                } else {
                    ocrText = trimmed
                    showOCRSheet = true
                }
            }
        }
    }

    @ViewBuilder private var saveControl: some View {
        if mediaSaver != nil, let item = current {
            if let activeVariant = primarySaveVariant {
                let allVariants = saveVariants
                let activeLabel = saveVariantMenuLabel(activeVariant)
                Menu {
                    Button {
                        requestVideoSave(media: item, variant: activeVariant, destination: .photoLibrary)
                    } label: {
                        Label("下载到相册（\(activeLabel)）", systemImage: "photo.on.rectangle.angled")
                    }
                    Button {
                        requestVideoSave(media: item, variant: activeVariant, destination: .googleDrive)
                    } label: {
                        Label("上传到 Google Drive（\(activeLabel)）", systemImage: "icloud.and.arrow.up")
                    }
                    if allVariants.count > 1 {
                        Divider()
                        Menu("选择画质到相册") {
                            ForEach(allVariants.indices, id: \.self) { index in
                                let option = allVariants[index]
                                Button(saveVariantMenuLabel(option)) {
                                    requestVideoSave(media: item, variant: option, destination: .photoLibrary)
                                }
                            }
                        }
                        Menu("选择画质到云盘") {
                            ForEach(allVariants.indices, id: \.self) { index in
                                let option = allVariants[index]
                                Button(saveVariantMenuLabel(option)) {
                                    requestVideoSave(media: item, variant: option, destination: .googleDrive)
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "arrow.down.to.line").frame(width: 44, height: 44)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .background(.black.opacity(0.58), in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.45), lineWidth: 1))
                }
                .accessibilityLabel("保存视频")
                .accessibilityIdentifier("reader.saveMedia")
            } else if item.movie == nil, let photoURL = item.remoteArtworkURL {
                if remotePhotoURLs.count > 1 {
                    Menu {
                        Button { triggerImageSave([photoURL]) } label: {
                            Label("保存当前原图", systemImage: "photo")
                        }
                        Button { triggerImageSave(remotePhotoURLs) } label: {
                            Label("保存全部 \(remotePhotoURLs.count) 张原图", systemImage: "photo.on.rectangle")
                        }
                    } label: {
                        savePhotoIcon
                    }
                    .disabled(savingImages)
                    .accessibilityLabel("保存原图")
                    .accessibilityIdentifier("reader.saveMedia")
                } else {
                    Button { triggerImageSave([photoURL]) } label: {
                        savePhotoIcon
                    }
                    .disabled(savingImages)
                    .accessibilityLabel("保存原图")
                    .accessibilityIdentifier("reader.saveMedia")
                }
            }
        }
    }

    private var savePhotoIcon: some View {
        Group {
            if savingImages {
                ProgressView().tint(.white)
            } else {
                Image(systemName: "arrow.down.to.line")
            }
        }
        .frame(width: 44, height: 44)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .background(.black.opacity(0.58), in: Circle())
        .overlay(Circle().strokeBorder(.white.opacity(0.45), lineWidth: 1))
    }

    private func pullDown(_ distance: CGFloat, close: Bool) {
        if close { dismiss(); return }
        guard !reduceMotion else { return }
        if distance == 0 { withAnimation(.easeOut(duration: 0.18)) { pull = 0 } }
        else { pull = distance }
    }

    var body: some View {
        let dismissProgress = min(1.0, max(0.0, Double(pull) / 260.0))
        ZStack {
            Color.black.opacity(1.0 - dismissProgress * 0.78).ignoresSafeArea()
            TabView(selection: $page) {
                ForEach(selection.media.indices, id: \.self) { index in
                    let item = selection.media[index]
                    Group {
                        if item.movieURL != nil {
                            if page == index && playback.media == item {
                                ReaderMovie(
                                    playback: playback,
                                    onSingleTap: {
                                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                                            chrome.toggle()
                                        }
                                    },
                                    onPullDown: pullDown,
                                    onOpenWebFallback: (selection.sourcePermalink != nil && onOpenWebFallback != nil) ? {
                                        if let permalink = selection.sourcePermalink {
                                            onOpenWebFallback?(permalink, nxL("视频加载失败"))
                                            dismiss()
                                        }
                                    } : nil
                                )
                            } else {
                                ReaderArtwork(item: item, fitVideo: true)
                            }
                        } else if item.movie != nil {
                            NXUnavailableView("视频不可用", systemImage: "film")
                        } else if let url = item.remoteArtworkURL {
                            ReaderRemoteGalleryImage(
                                url: url, description: item.description,
                                selected: index == page, preload: abs(index - page) <= 1,
                                onSingleTap: { chrome.toggle() },
                                onPullDown: pullDown,
                                onImageLoaded: { loaded in loadedPhotos[index] = loaded },
                                onOpenWebFallback: (selection.sourcePermalink != nil && onOpenWebFallback != nil) ? {
                                    if let permalink = selection.sourcePermalink {
                                        onOpenWebFallback?(permalink, nxL("大图加载失败"))
                                        dismiss()
                                    }
                                } : nil
                            )
                        } else if let image = UIImage(named: item.artwork + ".jpg") {
                            ZoomableImageScrollView(image: image, onZoomChanged: { _ in },
                                                    onSingleTap: { chrome.toggle() }, onPullDown: pullDown)
                                .accessibilityLabel(item.description)
                        } else {
                            NXUnavailableView("媒体不可用", systemImage: "photo")
                        }
                    }.tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .scaleEffect(1.0 - min(0.14, CGFloat(dismissProgress) * 0.14))
            .offset(y: pull)
        }
        .nxPresentationBackgroundClear()
        .overlay(alignment: .top) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .background(.black.opacity(0.58), in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.45), lineWidth: 1))
                }.accessibilityLabel("关闭媒体").accessibilityIdentifier("reader.closeMedia")
                Spacer()
                ReaderSuperResolutionMenu(playback: playback)
                ReaderSpeedMenu(playback: playback)
                ReaderQualityMenu(playback: playback)
                if let item = current, item.movie == nil,
                   loadedPhotos[page] != nil || UIImage(named: item.artwork + ".jpg") != nil {
                    Button { runOCR() } label: {
                        Group {
                            if recognizingOCR { ProgressView().tint(.white) }
                            else { Image(systemName: "text.viewfinder") }
                        }
                        .frame(width: 44, height: 44)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .background(.black.opacity(0.58), in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.45), lineWidth: 1))
                    }
                    .disabled(recognizingOCR)
                    .accessibilityLabel("识别图片文字")
                    .accessibilityIdentifier("reader.ocrMedia")
                }
                saveControl
                if let img = loadedPhotos[page] {
                    ShareLink(item: Image(uiImage: img), preview: SharePreview("NX 图片", image: Image(uiImage: img))) {
                        Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .background(.black.opacity(0.58), in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.45), lineWidth: 1))
                    }
                    .accessibilityLabel("系统分享图片")
                }
                if !caption.isEmpty {
                    Button { showDescription = true } label: {
                        Image(systemName: "text.alignleft").frame(width: 44, height: 44)
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .background(.black.opacity(0.58), in: Circle())
                    }.accessibilityLabel("查看媒体说明").accessibilityIdentifier("reader.caption")
                }
                if selection.media.count > 1 {
                    Text("\(page + 1) / \(selection.media.count)").monospacedDigit()
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .accessibilityLabel("第 \(page + 1) 项，共 \(selection.media.count) 项")
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.black.opacity(0.58), in: Capsule())
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal)
            .padding(.top, 6)
            .opacity(chrome ? 1 : 0)
            .offset(y: chrome || reduceMotion ? 0 : -10)
            .allowsHitTesting(chrome)
            .accessibilityHidden(!chrome)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: chrome)
        }
        .overlay(alignment: .bottom) {
            if let saveBanner {
                Label(saveBanner.message, systemImage: saveBanner.success ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.black.opacity(0.82), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
                    .padding(.horizontal, 16).padding(.bottom, 28)
                    .accessibilityIdentifier("reader.saveBanner")
                    .transition(.opacity)
            } else if let transferBanner {
                ReaderObservedTransferPill(
                    model: transferBanner,
                    fallback: activeTransfer,
                    accent: .white,
                    onDarkOverlay: true,
                    onTap: transfersSheet == nil ? nil : { showTransfers = true },
                    onCancel: cancelActiveTransfer
                )
                .padding(.horizontal, 16).padding(.bottom, 28)
            } else if let activeTransfer {
                ReaderActiveTransferPill(
                    banner: activeTransfer,
                    accent: .white,
                    onDarkOverlay: true,
                    onTap: transfersSheet == nil ? nil : { showTransfers = true },
                    onCancel: cancelActiveTransfer
                )
                .padding(.horizontal, 16).padding(.bottom, 28)
            }
        }
        .sheet(isPresented: $showTransfers) {
            if let transfersSheet {
                transfersSheet()
                    .nxPresentationCornerRadius(24)
            }
        }
        .alert(
            pendingVideoSave?.title ?? "",
            isPresented: Binding(get: { pendingVideoSave != nil }, set: { if !$0 { pendingVideoSave = nil } }),
            presenting: pendingVideoSave
        ) { confirmation in
            Button("取消", role: .cancel) { pendingVideoSave = nil }
            Button(confirmation.actionTitle) {
                pendingVideoSave = nil
                confirmVideoSave(confirmation)
            }
        } message: { confirmation in
            Text(confirmation.message)
        }
        .accessibilityAction(.escape) { dismiss() }
        .sheet(isPresented: $showDescription) {
            NavigationStack {
                ScrollView {
                    Text(caption).textSelection(.enabled).lineSpacing(5)
                        .frame(maxWidth: .infinity, alignment: .leading).padding()
                }
                .navigationTitle("媒体说明").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { showDescription = false } }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showOCRSheet) {
            NavigationStack {
                VStack(spacing: 0) {
                    TextEditor(text: $ocrText)
                        .font(.body)
                        .lineSpacing(5)
                        .padding(14)
                    if onTranslateText != nil || onSummarizeText != nil {
                        Divider()
                        HStack(spacing: 12) {
                            if let onTranslateText {
                                Button {
                                    let text = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard !text.isEmpty else { return }
                                    showOCRSheet = false
                                    dismiss()
                                    onTranslateText(text)
                                } label: {
                                    Label("一键翻译", systemImage: "globe")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity, minHeight: 40)
                                }
                                .buttonStyle(.bordered)
                            }
                            if let onSummarizeText {
                                Button {
                                    let text = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard !text.isEmpty else { return }
                                    showOCRSheet = false
                                    dismiss()
                                    onSummarizeText(text)
                                } label: {
                                    Label("AI 摘要", systemImage: "sparkles")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity, minHeight: 40)
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                        .padding(14)
                    }
                }
                .navigationTitle("识别的文字（可编辑）")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { showOCRSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("复制全部") {
                            UIPasteboard.general.string = ocrText
                            showOCRSheet = false
                            showSaveBanner(ReaderMediaSaveFeedback(success: true, message: "已复制识别的文字。"))
                        }
                        .disabled(ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .nxOnChange(of: page, initial: true) { _, _ in
            chrome = true
            pull = 0
            pendingVideoSave = nil
            loadedPhotos = loadedPhotos.filter { abs($0.key - page) <= 1 }
            if playback.media != current { playback.present(current, active: scenePhase == .active) }
        }
        .nxOnChange(of: chrome, initial: true) { _, visible in
            onChromeChanged?(visible)
        }
        .task(id: ChromeAutoHideID(eligible: canAutoHideChrome, page: page, nonce: chromeAutoHideNonce)) {
            guard canAutoHideChrome else { return }
            do {
                try await Task.sleep(for: chromeAutoHideDelay)
            } catch {
                return
            }
            guard !Task.isCancelled, canAutoHideChrome else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) {
                chrome = false
            }
        }
        .nxOnChange(of: playback.playing) { wasPlaying, isPlaying in
            if VideoChromeAutoHidePolicy.shouldRevealChromeOnPlaybackStop(
                isVideoActive: isCurrentVideoActive,
                isChromeVisible: chrome,
                wasPlaying: wasPlaying,
                isPlaying: isPlaying,
                isFailed: playback.phase == .failed
            ) {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                    chrome = true
                }
            }
        }
        .nxOnChange(of: playback.phase) { _, phase in
            if VideoChromeAutoHidePolicy.shouldRevealChromeOnPlaybackStop(
                isVideoActive: isCurrentVideoActive,
                isChromeVisible: chrome,
                wasPlaying: false,
                isPlaying: playback.playing,
                isFailed: phase == .failed
            ) {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                    chrome = true
                }
            }
        }
        .nxOnChange(of: playback.rate) { _, _ in resetChromeAutoHideTimer() }
        .nxOnChange(of: playback.superResolutionMode) { _, _ in resetChromeAutoHideTimer() }
        .nxOnChange(of: playback.sleepTimerMinutes) { _, _ in resetChromeAutoHideTimer() }
        .nxOnChange(of: scenePhase) { _, phase in
            if phase == .active {
                playback.setActive(true)
            } else if phase == .background {
                playback.setActive(false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            loadedPhotos = loadedPhotos.filter { $0.key == page }
        }
        .onDisappear {
            pendingVideoSave = nil
            if !playback.isPictureInPictureActive {
                playback.stop()
            }
        }
        .preferredColorScheme(.dark)
    }
}

private struct ReaderRemoteGalleryImage: View {
    let url: URL
    let description: String
    let selected: Bool
    var preload: Bool = false
    let onSingleTap: () -> Void
    let onPullDown: (CGFloat, Bool) -> Void
    var onImageLoaded: ((UIImage?) -> Void)? = nil
    var onOpenWebFallback: (() -> Void)? = nil
    @State private var image: UIImage?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        Group {
            if let image {
                ZoomableImageScrollView(
                    image: image, onZoomChanged: { _ in }, onSingleTap: onSingleTap, onPullDown: onPullDown
                )
                .accessibilityLabel(description.isEmpty ? "图片" : description)
                .accessibilityHint("双击缩放，原始大小时下滑关闭")
            } else {
                ZStack {
                    if let preview = ImageMemoryCache.shared.image(for: url, maxPixelSize: 840) {
                        Image(uiImage: preview).resizable().scaledToFit().accessibilityHidden(true)
                    }
                    if failed {
                        VStack(spacing: 12) {
                            Text("大图加载失败").font(.subheadline)
                            Button("重试") { retry += 1 }.buttonStyle(.bordered).tint(.white)
                                .accessibilityIdentifier("reader.retryImage")
                            if let onOpenWebFallback {
                                Button(action: onOpenWebFallback) {
                                    Label("临时在网页版查看", systemImage: "safari")
                                        .font(.footnote.weight(.medium))
                                }
                                .buttonStyle(.bordered).tint(.white)
                                .accessibilityIdentifier("reader.image.webFallback")
                            }
                        }
                        .padding().background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 14))
                    } else if selected {
                        ProgressView().tint(.white).padding().background(.black.opacity(0.6), in: Circle())
                    }
                }
            }
        }
        .task(id: (selected || preload) ? retry : nil) {
            guard selected || preload else {
                failed = false
                image = nil
                if !selected { onImageLoaded?(nil) }
                return
            }
            failed = false
            let fullURL = ReaderPost.Media.originalImageURL(from: url)
            if retry == 0, let cached = ImageMemoryCache.shared.image(for: fullURL, maxPixelSize: 2560) {
                image = cached
                if selected { onImageLoaded?(cached) }
                return
            }
            let loaded = await ImageMemoryCache.shared.loadThumbnail(
                url: fullURL, maxPixelSize: 2560, session: ImageMemoryCache.shared.activeSession, reload: retry > 0
            )
            guard !Task.isCancelled else { return }
            if let loaded {
                image = loaded
                if selected { onImageLoaded?(loaded) }
            } else if selected {
                let fallback = await ImageMemoryCache.shared.loadThumbnail(
                    url: url, maxPixelSize: 1800, session: ImageMemoryCache.shared.activeSession, reload: retry > 0
                )
                guard !Task.isCancelled else { return }
                image = fallback
                onImageLoaded?(fallback)
                failed = fallback == nil
            }
        }
        .nxOnChange(of: selected) { _, isCurrent in
            if isCurrent, let image { onImageLoaded?(image) }
        }
        .id(url)
    }
}
