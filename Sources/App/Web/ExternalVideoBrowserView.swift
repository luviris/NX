import SwiftUI
import UIKit
import WebKit

/// Shielded in-app browser built specifically for external video links attached to tweets:
/// - Applies iOS-native `WKContentRuleList` network-layer ad blocking.
/// - Rewrites YouTube links to `youtube-nocookie.com/embed/<id>` for clean scrubbing.
/// - Locks navigation to the landing registrable domain (using `PublicSuffixHelper`) to block ad redirects.
/// - Runs `video_shield.js` (capture-phase guard + stream sniffer) and hands off streams to native `AVPlayerViewController`.
struct ExternalVideoBrowserView: View {
    let request: ExternalBrowserRequest
    @ObservedObject var settings: AppSettingsStore

    @Environment(\.dismiss) private var dismiss
    @StateObject private var shieldController: ExternalShieldWebController
    @State private var activeNativeVideo: VideoPlaybackRequest?
    @State private var pendingNativeLaunch: UUID?
    @State private var didAutoLaunchNativePlayer: Bool = false

    init(
        request: ExternalBrowserRequest,
        settings: AppSettingsStore
    ) {
        self.request = request
        self.settings = settings
        _shieldController = StateObject(wrappedValue: ExternalShieldWebController(
            initialURL: request.url,
            initialTitle: request.title,
            settings: settings
        ))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if shieldController.isLoading {
                    ProgressView(value: shieldController.progress)
                        .progressViewStyle(.linear)
                        .tint(.blue)
                }

                if shieldController.interrupted {
                    HStack {
                        Text("网页已中断，未提交的内容可能没有保存。").font(.caption)
                        Button("重新打开") { shieldController.reload() }
                    }.padding(.horizontal)
                }

                if let originalYT = shieldController.originalYouTubeURL {
                    HStack(spacing: 8) {
                        Image(systemName: "play.tv.fill")
                            .foregroundStyle(.red)
                        Text("已切换为 YouTube 极简无跳转播放器")
                            .font(.caption.bold())
                            .lineLimit(1)
                        Spacer()
                        Button("看原网页") {
                            shieldController.openOriginalYouTube(originalYT)
                        }
                        .font(.caption.bold())
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground))
                }

                if let blockedURL = shieldController.lastBlockedRedirectURL {
                    HStack(spacing: 8) {
                        Image(systemName: "shield.lefthalf.filled.badge.checkmark")
                            .foregroundStyle(Color.green)
                        Text("已拦截跳转 (\(shieldController.blockedCount))：\(blockedURL.host ?? blockedURL.scheme ?? "外部应用")")
                            .font(.caption)
                            .lineLimit(1)
                        Spacer()
                        Button("放行一次") {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            shieldController.allowOnce(url: blockedURL)
                        }
                        .font(.caption.bold())
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground))
                }

                ZStack(alignment: .bottom) {
                    ShieldWebViewRepresentable(controller: shieldController)

                    if !shieldController.sniffedStreams.isEmpty {
                        VStack(spacing: 8) {
                            HStack(spacing: 8) {
                                Image(systemName: "sparkles.tv.fill")
                                    .foregroundStyle(settings.enhancements.themeAccent.color)
                                Text("发现 \(shieldController.sniffedStreams.count) 个视频流")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Spacer()
                                if shieldController.sniffedStreams.count > 1 {
                                    Menu("选择视频流") {
                                        ForEach(Array(shieldController.sniffedStreams.enumerated()), id: \.element.url) { index, item in
                                            Button(ExternalVideoStreamPolicy.displayLabel(for: item, index: index)) {
                                                launchNative(item)
                                            }
                                        }
                                    }
                                    .font(.caption.bold())
                                }
                            }

                            Button {
                                if let preferred = shieldController.preferredStream {
                                    launchNative(preferred)
                                }
                            } label: {
                                Label("原生无广告播放（自由拖动进度条）", systemImage: "play.fill")
                                    .font(.subheadline.bold())
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .tint(settings.enhancements.themeAccent.color)
                        }
                        .padding(14)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                        )
                        .shadow(color: .black.opacity(0.22), radius: 16, y: 6)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.spring(response: 0.3, dampingFraction: 0.85), value: shieldController.sniffedStreams.count)
            }
            .navigationTitle(shieldController.lockedHost ?? request.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        shieldController.toggleHostLock()
                    } label: {
                        Image(systemName: shieldController.hostLockEnabled ? "lock.shield.fill" : "lock.open")
                            .foregroundStyle(shieldController.hostLockEnabled ? Color.green : Color.orange)
                    }
                    .accessibilityLabel("防跳转锁")

                    Button {
                        shieldController.reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }

                    ShareLink(item: shieldController.currentURL) {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
            }
            .fullScreenCover(item: $activeNativeVideo) { videoReq in
                NativeVideoPlayerView(request: videoReq, settings: settings)
            }
            .nxOnChange(of: shieldController.navigationRevision) { _, _ in
                didAutoLaunchNativePlayer = false
                pendingNativeLaunch = nil
                tryAutoLaunchPreferredStreamIfNeeded(in: shieldController.sniffedStreams)
            }
            .nxOnChange(of: shieldController.sniffedStreams) { _, newStreams in
                tryAutoLaunchPreferredStreamIfNeeded(in: newStreams)
            }
        }
    }

    private func tryAutoLaunchPreferredStreamIfNeeded(in streams: [SniffedStream]) {
        guard settings.enhancements.autoOpenSniffedExternalVideo,
              !didAutoLaunchNativePlayer,
              activeNativeVideo == nil,
              !streams.isEmpty,
              let preferred = shieldController.preferredStream,
              ExternalVideoStreamPolicy.shouldAutoOpen(preferred) else {
            return
        }
        didAutoLaunchNativePlayer = true
        launchNative(preferred)
    }

    private func launchNative(_ stream: SniffedStream) {
        let launchID = UUID()
        pendingNativeLaunch = launchID
        shieldController.pauseWebVideos()
        shieldController.buildPlaybackRequest(for: stream) { playbackRequest in
            guard pendingNativeLaunch == launchID else { return }
            pendingNativeLaunch = nil
            activeNativeVideo = playbackRequest
        }
    }
}

@MainActor
final class ExternalShieldWebController: NSObject, ObservableObject {
    @Published var currentURL: URL
    @Published var lockedHost: String?
    @Published var hostLockEnabled: Bool = true
    @Published var isLoading: Bool = false
    @Published var progress: Double = 0
    @Published var blockedCount: Int = 0
    @Published var lastBlockedRedirectURL: URL?
    @Published var sniffedStreams: [SniffedStream] = []
    @Published var originalYouTubeURL: URL?
    @Published var navigationRevision: Int = 0

    weak var webView: WKWebView?
    private let settings: AppSettingsStore
    private let initialTitle: String
    private var allowOnceURL: URL?
    private let owner: UUID
    private let generation: UUID
    private var permitDeadline: Date = .distantPast
    private var pendingHost: String?
    private var lastCommittedPageKey: String?
    @Published var interrupted = false
    private var isCurrent: Bool { settings.activeAccountID == owner && settings.accountSessionGeneration == generation }
    private func endPermit() {
        allowOnceURL = nil
        pendingHost = nil
        permitDeadline = .distantPast
    }
    private var bypassYouTubeVideoID: String?
    private var resolvedUserAgent: String?
    private var observations: [NSKeyValueObservation] = []

    private static let allowedNonHTTPSchemes: Set<String> = [
        "about", "blob", "data"
    ]

    init(initialURL: URL, initialTitle: String = "", settings: AppSettingsStore) {
        self.initialTitle = initialTitle
        if settings.enhancements.rewriteYouTubeToNoCookie,
           let embedURL = YouTubeHelper.embedURL(for: initialURL) {
            self.currentURL = embedURL
            self.originalYouTubeURL = initialURL
            self.lockedHost = "www.youtube-nocookie.com"
        } else {
            self.currentURL = initialURL
        }
        self.settings = settings
        owner = settings.activeAccountID
        generation = settings.accountSessionGeneration
        super.init()
    }

    var preferredStream: SniffedStream? {
        ExternalVideoStreamPolicy.preferredStream(in: sniffedStreams)
    }

    func pauseWebVideos() {
        webView?.evaluateJavaScript("window.__nxPauseAllVideos && window.__nxPauseAllVideos();", completionHandler: nil)
    }

    private func recordSniffedStream(_ stream: SniffedStream) {
        var updated = sniffedStreams
        if ExternalVideoStreamPolicy.merge(stream, into: &updated) {
            sniffedStreams = updated
        }
    }

    private func resolvedStreamTitle(_ candidate: String?) -> String {
        let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty && trimmed != "外链视频" {
            return trimmed
        }
        let pageTitle = webView?.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !pageTitle.isEmpty {
            return pageTitle
        }
        if !initialTitle.isEmpty {
            return initialTitle
        }
        return currentURL.host ?? "外链视频"
    }

    func makeWebView() -> WKWebView {
        let dataStore = settings.activeWebsiteDataStore()

        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let ucc = WKUserContentController()
        ucc.add(WeakScriptMessageHandler(delegate: self), name: "videoShield")

        if let url = Bundle.main.url(forResource: "video_shield", withExtension: "js"),
           let source = try? String(contentsOf: url, encoding: .utf8) {
            ucc.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        config.userContentController = ucc

        let webView = WKWebView(frame: .zero, configuration: config)
        var uaProfile = XWebUserAgent(
            systemVersion: UIDevice.current.systemVersion,
            isPad: UIDevice.current.userInterfaceIdiom == .pad
        )
        let safariUA = uaProfile.value(for: currentURL)
        webView.customUserAgent = safariUA
        resolvedUserAgent = safariUA
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        self.webView = webView

        observations.append(webView.observe(\.isLoading, options: [.new]) { [weak self] wv, _ in
            Task { @MainActor in self?.isLoading = wv.isLoading }
        })
        observations.append(webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
            Task { @MainActor in self?.progress = wv.estimatedProgress }
        })
        observations.append(webView.observe(\.url, options: [.new]) { [weak self] wv, _ in
            Task { @MainActor in
                if let u = wv.url { self?.currentURL = u }
            }
        })

        // Attach network-layer ad blocker rule list before loading initial URL
        let initialTarget = currentURL
        Task { @MainActor [weak self, weak webView] in
            guard let self, let webView else { return }
            if self.settings.enhancements.enableNetworkAdBlocker,
               let ruleList = await ContentBlockerManager.shared.loadRuleList() {
                webView.configuration.userContentController.add(ruleList)
            }
            webView.load(URLRequest(url: initialTarget))
        }

        return webView
    }

    func reload() {
        endPermit()
        if interrupted, isCurrent, let url = webView?.url, ExternalLinkRouter.isWebURL(url) {
            interrupted = false
            webView?.load(URLRequest(url: url))
        } else {
            webView?.reload()
        }
    }

    func toggleHostLock() {
        endPermit()
        hostLockEnabled.toggle()
        if !hostLockEnabled {
            lastBlockedRedirectURL = nil
        }
        let flag = hostLockEnabled ? "true" : "false"
        webView?.evaluateJavaScript("window.__nxSetShieldEnabled && window.__nxSetShieldEnabled(\(flag));", completionHandler: nil)
    }

    func openOriginalYouTube(_ url: URL) {
        bypassYouTubeVideoID = YouTubeHelper.extractVideoID(from: url)
        originalYouTubeURL = nil
        allowOnce(url: url)
    }

    func allowOnce(url: URL) {
        guard isCurrent else { return }
        endPermit()
        lastBlockedRedirectURL = nil
        if !ExternalLinkRouter.isWebURL(url) {
            guard let scheme = url.scheme?.lowercased(),
                  !["http", "https", "javascript", "data", "file", "blob", "about"].contains(scheme) else { return }
            UIApplication.shared.open(url, options: [:]) { [weak self] success in
                if !success { self?.lastBlockedRedirectURL = url }
            }
            return
        }
        allowOnceURL = url
        permitDeadline = Date().addingTimeInterval(8)
        // The exception is for this explicit main-frame action. Keep content rules installed.
        webView?.load(URLRequest(url: url))
    }

    func buildPlaybackRequest(for stream: SniffedStream, completion: @escaping (VideoPlaybackRequest) -> Void) {
        let userAgent = resolvedUserAgent ?? webView?.customUserAgent
        let qualityOptions: [VideoQualityOption] = stream.isHLS
            ? [VideoQualityOption(label: "HLS 自动", url: stream.url, bitrate: 0, isHLS: true)]
            : []
        // Sniffed URLs on one page can belong to completely different media.
        // Let the selected HLS playlist manage its own variants.
        let cookieStore = (webView?.configuration.websiteDataStore ?? settings.activeWebsiteDataStore()).httpCookieStore
        cookieStore.getAllCookies { [weak self] cookies in
            let credentials = MediaRequestCredentials(cookies: cookies, for: stream.url)
            Task { @MainActor in
                guard let self, self.isCurrent else { return }
                completion(VideoPlaybackRequest(
                    url: stream.url,
                    qualityOptions: qualityOptions,
                    downloadURL: stream.url,
                    referer: stream.referer,
                    title: self.resolvedStreamTitle(stream.title),
                    userAgent: userAgent,
                    cookieHeader: nil,
                    mediaCredentials: credentials
                ))
            }
        }
    }
}

extension ExternalShieldWebController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard isCurrent, webView === self.webView, let committedURL = webView.url else { return }
        guard let host = committedURL.host?.lowercased(), !ExternalVideoStreamPolicy.isRedirectorHost(host) else {
            return
        }
        if let newKey = ExternalVideoStreamPolicy.pageNavigationKey(for: committedURL) {
            if let previousKey = lastCommittedPageKey, previousKey != newKey {
                sniffedStreams = ExternalVideoStreamPolicy.streamsRetainedAcrossCommit(
                    previous: sniffedStreams,
                    committedURL: committedURL
                )
                navigationRevision += 1
            }
            lastCommittedPageKey = newKey
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard isCurrent, webView === self.webView else { return }
        endPermit()
        interrupted = false
        if resolvedUserAgent == nil {
            webView.evaluateJavaScript("navigator.userAgent") { [weak self] value, _ in
                if let ua = value as? String, !ua.isEmpty {
                    Task { @MainActor in self?.resolvedUserAgent = ua }
                }
            }
        }
        guard let finalURL = webView.url, let host = finalURL.host?.lowercased() else { return }
        if !ExternalVideoStreamPolicy.isRedirectorHost(host) { lockedHost = host }
        let flag = hostLockEnabled ? "true" : "false"
        webView.evaluateJavaScript("window.__nxSetShieldEnabled && window.__nxSetShieldEnabled(\(flag));", completionHandler: nil)
        if !ExternalVideoStreamPolicy.isRedirectorHost(host) {
            let pageTitle = (webView.title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? host
            settings.recordVisit(url: finalURL, title: pageTitle, subtitle: host, kind: .external, accountID: owner)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        endPermit()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        endPermit()
        if (error as NSError).code != NSURLErrorCancelled, let url = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL {
            lastBlockedRedirectURL = url
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        endPermit()
        guard isCurrent, let url = webView.url, ExternalLinkRouter.isWebURL(url) else { return }
        // Arbitrary external pages may contain unsent forms or authorization flows.
        interrupted = true
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard isCurrent, webView === self.webView else { decisionHandler(.cancel); return }
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        let scheme = url.scheme?.lowercased() ?? ""
        if Self.allowedNonHTTPSchemes.contains(scheme) {
            decisionHandler(.allow)
            return
        }
        if scheme != "http" && scheme != "https" {
            blockedCount += 1
            lastBlockedRedirectURL = url
            decisionHandler(.cancel)
            return
        }

        let isMainFrame = navigationAction.targetFrame?.isMainFrame == true
        if isMainFrame && hostLockEnabled, let targetHost = url.host?.lowercased() {
            if Date() > permitDeadline { endPermit() }
            if navigationAction.navigationType == .backForward {
                endPermit()
                lockedHost = targetHost
            } else if allowOnceURL == url && navigationAction.navigationType == .other {
                allowOnceURL = nil
                pendingHost = targetHost
            } else if let locked = pendingHost ?? lockedHost,
                      PublicSuffixHelper.registrableDomain(of: locked) != PublicSuffixHelper.registrableDomain(of: targetHost) {
                endPermit()
                blockedCount += 1
                lastBlockedRedirectURL = url
                decisionHandler(.cancel)
                return
            }
        }

        // Rewrite YouTube links discovered after t.co redirect into privacy-enhanced embed player
        let incomingYTVideoID = YouTubeHelper.extractVideoID(from: url)
        let isBypassedYT = (incomingYTVideoID != nil && incomingYTVideoID == bypassYouTubeVideoID)
        if isMainFrame && settings.enhancements.rewriteYouTubeToNoCookie && !isBypassedYT,
           url.host?.lowercased().contains("youtube-nocookie.com") != true,
           let embedURL = YouTubeHelper.embedURL(for: url) {
            originalYouTubeURL = url
            endPermit()
            lockedHost = "www.youtube-nocookie.com"
            currentURL = embedURL
            webView.load(URLRequest(url: embedURL))
            decisionHandler(.cancel)
            return
        }

        let ext = url.pathExtension.lowercased()
        if MediaRequestCredentials.acceptsMediaURL(url), ["mp4", "m3u8", "m3u", "mov", "m4v"].contains(ext) {
            let stream = SniffedStream(
                url: url,
                referer: currentURL.absoluteString,
                title: resolvedStreamTitle(url.lastPathComponent),
                source: .network
            )
            recordSniffedStream(stream)
        }

        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        guard isCurrent, webView === self.webView else {
            decisionHandler(.cancel)
            return
        }
        if let responseURL = navigationResponse.response.url,
           MediaRequestCredentials.acceptsMediaURL(responseURL),
           ExternalVideoStreamPolicy.isPlayableMediaMIME(navigationResponse.response.mimeType) {
            let stream = SniffedStream(
                url: responseURL,
                referer: currentURL.absoluteString,
                title: resolvedStreamTitle(nil),
                source: .network,
                mimeType: navigationResponse.response.mimeType
            )
            recordSniffedStream(stream)
        }
        decisionHandler(.allow)
    }
}

extension ExternalShieldWebController: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            guard isCurrent else { return nil }
            if !hostLockEnabled {
                webView.load(URLRequest(url: url))
                return nil
            }
            blockedCount += 1
            lastBlockedRedirectURL = url
        } else {
            blockedCount += 1
        }
        return nil
    }
}

extension ExternalShieldWebController: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard isCurrent, message.webView === webView, message.name == "videoShield",
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else {
            return
        }

        switch type {
        case "sniffedVideo":
            if let urlStr = body["url"] as? String,
               let url = URL(string: urlStr),
               MediaRequestCredentials.acceptsMediaURL(url) {
                let referer = (body["referer"] as? String) ?? currentURL.absoluteString
                let title = resolvedStreamTitle(body["title"] as? String)
                let source = SniffedStreamSource(rawOrDefault: body["source"] as? String)
                let isHLS = body["isHLS"] as? Bool
                let mimeType = body["mimeType"] as? String
                let stream = SniffedStream(
                    url: url,
                    referer: referer,
                    title: title,
                    source: source,
                    isHLS: isHLS,
                    mimeType: mimeType
                )
                recordSniffedStream(stream)
            }

        case "blockedPopup":
            guard hostLockEnabled else { return }
            blockedCount += 1
            if let urlStr = body["url"] as? String {
                let trimmed = urlStr.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty && trimmed.lowercased() != "about:blank",
                   let resolved = URL(string: trimmed, relativeTo: currentURL)?.absoluteURL {
                    lastBlockedRedirectURL = resolved
                }
            }

        default:
            break
        }
    }
    func tearDownWebView(_ target: WKWebView) {
        if webView === target {
            observations.forEach { $0.invalidate() }
            observations.removeAll()
            webView = nil
        }
        target.stopLoading()
        target.navigationDelegate = nil
        target.uiDelegate = nil
        target.configuration.userContentController.removeScriptMessageHandler(forName: "videoShield")
    }
}

private struct ShieldWebViewRepresentable: UIViewRepresentable {
    @ObservedObject var controller: ExternalShieldWebController

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeUIView(context: Context) -> WKWebView {
        context.coordinator.controller = controller
        return controller.makeWebView()
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.controller = controller
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        if let controller = coordinator.controller {
            controller.tearDownWebView(uiView)
        } else {
            uiView.stopLoading()
            uiView.navigationDelegate = nil
            uiView.uiDelegate = nil
            uiView.configuration.userContentController.removeScriptMessageHandler(forName: "videoShield")
        }
    }

    final class Coordinator {
        weak var controller: ExternalShieldWebController?
        init(controller: ExternalShieldWebController) { self.controller = controller }
    }
}
