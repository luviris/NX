import Foundation
import UIKit
import WebKit
import Combine

@MainActor
final class XWebViewController: NSObject, ObservableObject {
    private static let defaultHomeURL = URL(string: "https://x.com/home") ?? URL(fileURLWithPath: "/")
    @Published var currentURL: URL = XWebViewController.defaultHomeURL
    @Published var pageTitle: String = "NX"
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isToolbarHidden: Bool = false
    @Published var loadErrorMessage: String?
    struct Departure: Identifiable {
        let id = UUID()
        let perform: () -> Void
    }
    @Published var departure: Departure?

    private var currentPage: PageRecoveryPolicy.Page {
        .init(session: settings.accountSessionGeneration, route: routeNumber, document: docID)
    }

    func leavePage(_ action: @escaping () -> Void) {
        guard pageHasDraft else { action(); return }
        let page = currentPage
        departure = Departure { [weak self] in
            guard let self, self.currentPage == page else { return }
            action()
        }
    }

    func requestManualReload() {
        if pageHasDraft { leavePage { [weak self] in self?.confirmManualReload() } }
        else { reload() }
    }

    private func confirmManualReload() {
        guard let view = webView, isCurrentWebView(view), let url = view.url else { return }
        // Request a new document without repeating a form submission.
        view.load(URLRequest(url: url))
    }

    @Published var activeVideoRequest: VideoPlaybackRequest?
    @Published var activeExternalRequest: ExternalBrowserRequest?
    @Published var activeTranslationRequest: TranslationRequest?
    @Published var activeImageRequest: ImageViewerRequest?
    @Published var detailExternalLink: ExternalBrowserRequest?
    @Published var activeTab: XTabRoute = .home
    @Published var toast: ToastMessage?
    @Published var currentHomeTop15: [HistoryItem] = []
    @Published var refreshRecoveryBanner: RefreshRecoveryBanner?

    private var pageTrace: NXDiagnostics.Trace?
    private var recoveryNavigation: WKNavigation?
    private var videoMatchTrace: NXDiagnostics.Trace?

    private func tracePage(_ view: WKWebView) -> NXDiagnostics.Trace {
        if let pageTrace, pageTrace.isCurrent { return pageTrace }
        let trace = NXDiagnostics.shared.start(.web)
        pageTrace = trace
        trace.record(NXDiagnostics.pageStep(view.url))
        return trace
    }

    weak var webView: WKWebView?
    let settings: AppSettingsStore
    private var userAgent = XWebUserAgent(systemVersion: UIDevice.current.systemVersion,
                                          isPad: UIDevice.current.userInterfaceIdiom == .pad)
    private var resolvedUserAgent: String?
    private var lastScrollOffsetY: CGFloat = 0
    private var lastVideoTapAt: Date = .distantPast
    private var loggedInHandle: String?
    private weak var refreshControl: UIRefreshControl?
    private var recoveryBannerTask: Task<Void, Never>?
    private var homeLane = "unknown"
    private var homeByLane: [String: [HistoryItem]] = [:]
    private var pendingRefresh: (lane: String, rows: [HistoryItem])?
    private var refreshInFlight = false
    private var docID: String?
    private var routeNumber = 0
    private var videoIntent: Int?
    private var videoTapUptime: TimeInterval?
    private var pageHasDraft: Bool {
        get { settings.hasWebDraft }
        set { if settings.hasWebDraft != newValue { settings.hasWebDraft = newValue } }
    }
    private var readOnlyNavigation = false
    private var outcomeTask: Task<Void, Never>?
    private var interruptedURL: URL?
    private var currentNavigation: WKNavigation?
    private var mediaGeneration = UUID()
    private var blankTask: Task<Void, Never>?
    private struct ReadingPosition {
        let id: String
        let offset: Int
        let lane: String
        let epoch: Int
    }
    private var lastPosition: ReadingPosition?
    private var restoring: (navigation: WKNavigation, position: ReadingPosition)?
    private var recoveryPolicy = PageRecoveryPolicy()
    private var navigationDeadline: Task<Void, Never>?
    private var refreshWatchdog: Task<Void, Never>?
    @Published var inlinePlaybackOffer: Int?
    @Published var reviewSource: NXReviewSource?
    @Published var detailMedia: DetailMedia?
    struct DetailMedia: Identifiable {
        let id = UUID()
        let source: URL
        let generation: UUID
        struct Row {
            enum Kind: String { case video, gif, photos }
            let kind: Kind
            let token: String
            let seconds: Int
            let count: Int
            let preview: URL?

            init?(_ value: [String: Any]) {
                guard let rawKind = value["kind"] as? String, let kind = Kind(rawValue: rawKind),
                      let token = value["token"] as? String, !token.isEmpty else { return nil }
                self.kind = kind
                self.token = token
                seconds = value["seconds"] as? Int ?? 0
                count = value["count"] as? Int ?? 1
                if let raw = value["preview"] as? String, let url = URL(string: raw),
                   url.scheme == "https", url.host?.hasSuffix(".twimg.com") == true {
                    preview = url
                } else { preview = nil }
            }
        }
        let rows: [Row]
    }
    typealias AlbumPrompt = NXVideoSavePrompt<(request: VideoPlaybackRequest, generation: UUID)>
    @Published var albumPrompt: AlbumPrompt?
    @Published var driveSelection: DriveSelection?
    struct DriveSelection: Identifiable {
        let id = UUID()
        let source: URL?
        let account: UUID
        let generation: UUID
        let target: GoogleDriveDestination
        let videos: [[String: Any]]
    }
    private var observations: [NSKeyValueObservation] = []
    private var settingsCancellables = Set<AnyCancellable>()
    private var webViewAccountID: UUID?
    private var webViewSessionGeneration: UUID?
    private var inlineTranslationTasks: [String: Task<Void, Never>] = [:]
    private var exploreTitleTask: Task<Void, Never>?
    private var exploreTitleCache = XExploreTitle.Cache()
    private var delayedHistorySync: Task<Void, Never>?

    private static let allowedPrimaryHosts = XWebUserAgent.siteHosts.union([
        "accounts.google.com", "appleid.apple.com", "challenges.cloudflare.com"
    ])

    private static let allowedNonHTTPSchemes: Set<String> = [
        "about", "blob", "data"
    ]

    init(settings: AppSettingsStore, initialURL: URL? = nil) {
        self.settings = settings
        super.init()
        if let initialURL, ExternalLinkRouter.isWebURL(initialURL), ExternalLinkRouter.isXHost(initialURL.host) {
            self.currentURL = initialURL
            syncActiveTab(for: initialURL)
        }
        observeSettingsChanges()
    }

    private func observeSettingsChanges() {
        // WebKit's interactive history gestures bypass the native confirmation.
        settings.$hasWebDraft.removeDuplicates().sink { [weak self] active in
            self?.webView?.allowsBackForwardNavigationGestures = !active
            if active { self?.isToolbarHidden = false }
        }.store(in: &settingsCancellables)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self, let view = self.webView, self.isCurrentWebView(view) else { return }
                self.scheduleBlankScreenCheck(for: view)
            }.store(in: &settingsCancellables)
        NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.exploreTitleCache = .init()
                if let view = self.webView, self.isCurrentWebView(view) {
                    view.evaluateJavaScript("window.__nxTrimReadingCache?.()", completionHandler: nil)
                }
                AITranslationService.clearCachedTranslations()
            }
            .store(in: &settingsCancellables)
        NXDiagnostics.shared.$network.map { $0?.offline }.removeDuplicates()
            .receive(on: RunLoop.main).sink { [weak self] offline in
                guard offline == false, let self, let url = self.interruptedURL,
                      let view = self.webView, self.isCurrentWebView(view), view.url == url else { return }
                self.interruptedURL = nil
                self.pageTrace?.record(.online)
                self.loadErrorMessage = self.pageHasDraft
                    ? "网络已恢复，请先保留输入内容，再手动重载。"
                    : "网络已恢复，可手动重载。"
            }.store(in: &settingsCancellables)
        NXDiagnostics.shared.$enabled.dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.pushConfigToWebView() }
            .store(in: &settingsCancellables)
        NotificationCenter.default.publisher(for: NXTimings.changed)
            .sink { [weak self] _ in self?.pushConfigToWebView() }
            .store(in: &settingsCancellables)
        settings.$hasAIKey.dropFirst().removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.pushConfigToWebView() }.store(in: &settingsCancellables)
        settings.$reader.dropFirst().removeDuplicates().debounce(for: .milliseconds(160), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.pushConfigToWebView() }.store(in: &settingsCancellables)
        settings.$homeEpoch.dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.resetHomeState()
                self?.pushConfigToWebView()
            }.store(in: &settingsCancellables)
        Publishers.CombineLatest3(
            settings.$enhancements,
            settings.$blockRules,
            settings.$translation.removeDuplicates()
        )
        .dropFirst()
        .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
        .sink { [weak self] _, _, _ in
            guard let self else { return }
            self.pushConfigToWebView()
            if !self.settings.enhancements.autoHideBottomBar {
                self.isToolbarHidden = false
            }
            if !self.settings.enhancements.recordHomeSnapshots {
                self.currentHomeTop15 = []
                self.dismissRefreshRecoveryBanner()
            }
        }
            .store(in: &settingsCancellables)
    }

    private func isCurrentWebView(_ candidate: WKWebView) -> Bool {
        webView === candidate &&
            webViewAccountID == settings.activeAccountID &&
            webViewSessionGeneration == settings.accountSessionGeneration
    }

    private static let pageSource: String? = {
        guard let url = Bundle.main.url(forResource: "nx_inject", withExtension: "js") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }()
    private var installedConfig: String?

    private func installPageScript(_ ucc: WKUserContentController, json: String) {
        guard let source = Self.pageSource else { return }
        let setup = """
        if (/(^|\\.)(x|twitter)\\.com$/i.test(location.hostname)) window.__nxInitialConfig = \(json);
        """
        ucc.removeAllUserScripts()
        ucc.addUserScript(WKUserScript(source: setup + "\n" + source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        #if targetEnvironment(simulator)
        if SimulatorWebFonts.isAffected {
            ucc.addUserScript(SimulatorWebFonts.script)
        }
        #endif
        installedConfig = json
    }

    func makeWebView() -> WKWebView {
        resetForAccountSwitch()
        cancelPendingPageWork()
        let dataStore = settings.activeWebsiteDataStore()

        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true

        let ucc = WKUserContentController()
        ucc.add(WeakScriptMessageHandler(delegate: self), name: "nx")
        #if targetEnvironment(simulator)
        if SimulatorWebFonts.isAffected {
            ucc.addScriptMessageHandler(SimulatorWebFonts(), contentWorld: .defaultClient, name: "nxGlyph")
        }
        #endif

        installPageScript(ucc, json: settings.buildInjectionConfigJSON())

        config.userContentController = ucc

        let webView = WKWebView(frame: .zero, configuration: config)
        syncUserAgent(on: webView, for: currentURL)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.contentInsetAdjustmentBehavior = .automatic
        let adaptiveCanvasColor = UIColor { trait in
            trait.userInterfaceStyle == .dark ? .black : .white
        }
        webView.isOpaque = false
        webView.backgroundColor = adaptiveCanvasColor
        webView.scrollView.backgroundColor = adaptiveCanvasColor

        let refresher = UIRefreshControl()
        refresher.addTarget(self, action: #selector(handlePullToRefresh(_:)), for: .valueChanged)
        webView.scrollView.refreshControl = refresher
        self.refreshControl = refresher

        self.webView = webView
        self.webViewAccountID = settings.activeAccountID
        self.webViewSessionGeneration = settings.accountSessionGeneration
        self.isToolbarHidden = false
        self.loadErrorMessage = nil
        self.pageTrace = nil
        self.interruptedURL = nil
        self.currentNavigation = nil
        self.readOnlyNavigation = false
        self.pageHasDraft = false
        self.departure = nil
        self.docID = nil
        self.routeNumber = 0
        self.lastScrollOffsetY = 0
        attachObservers(to: webView)
        if isCurrentWebView(webView) {
            webView.load(URLRequest(url: currentURL))
        }
        return webView
    }

    private func syncUserAgent(on webView: WKWebView, for url: URL) {
        let value = userAgent.value(for: url)
        if webView.customUserAgent != value { webView.customUserAgent = value }
        resolvedUserAgent = value
    }

    /// Clears stale ServiceWorker & disk/memory caches while preserving login cookies, then reloads.
    func clearWebCacheAndReload(silent: Bool = false, onComplete: ((Bool) -> Void)? = nil) {
        guard !pageHasDraft else {
            showToast("请先保存或放弃当前输入，再清理缓存", systemImage: "pencil")
            onComplete?(false)
            return
        }
        loadErrorMessage = nil
        let accountGeneration = settings.accountSessionGeneration
        let dataStore = settings.activeWebsiteDataStore()
        let cacheTypes: Set<String> = [
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeFetchCache,
            WKWebsiteDataTypeOfflineWebApplicationCache,
            WKWebsiteDataTypeServiceWorkerRegistrations
        ]
        dataStore.removeData(ofTypes: cacheTypes, modifiedSince: .distantPast) { [weak self] in
            Task { @MainActor in
                guard let self, self.settings.accountSessionGeneration == accountGeneration else {
                    onComplete?(false)
                    return
                }
                if let source = self.webView, self.isCurrentWebView(source), !self.pageHasDraft {
                    let target = source.url ?? Self.defaultHomeURL
                    self.currentURL = target
                    source.load(URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData))
                }
                if !silent && onComplete == nil {
                    self.showToast("已清理网页缓存（已保留登录状态）", systemImage: "sparkles")
                }
                onComplete?(true)
            }
        }
    }

    private func invalidateMedia() {
        mediaGeneration = UUID()
        videoIntent = nil
        videoMatchTrace = nil
        videoTapUptime = nil
        inlinePlaybackOffer = nil
        albumPrompt = nil
        detailMedia = nil
        driveSelection = nil
        reviewSource = nil
        detailExternalLink = nil
    }

    func cancelPendingPageWork() {
        invalidateMedia()
        exploreTitleTask?.cancel()
        exploreTitleTask = nil
        blankTask?.cancel()
        blankTask = nil
        outcomeTask?.cancel()
        outcomeTask = nil
        for task in inlineTranslationTasks.values { task.cancel() }
        inlineTranslationTasks.removeAll()
        delayedHistorySync?.cancel()
        delayedHistorySync = nil
    }

    func resetForAccountSwitch() {
        guard webViewAccountID != nil,
              webViewAccountID != settings.activeAccountID ||
                  webViewSessionGeneration != settings.accountSessionGeneration else { return }
        cancelPendingPageWork()
        observations.removeAll()
        webView = nil
        exploreTitleCache = .init()
        AITranslationService.clearCachedTranslations()
        webViewAccountID = nil
        webViewSessionGeneration = nil
        activeVideoRequest = nil
        activeExternalRequest = nil
        activeTranslationRequest = nil
        activeImageRequest = nil
        currentURL = Self.defaultHomeURL
        pageTitle = "NX"
        resolvedUserAgent = nil
        loggedInHandle = nil
        detailExternalLink = nil
        currentHomeTop15 = []
        refreshRecoveryBanner = nil
        recoveryBannerTask?.cancel()
        recoveryBannerTask = nil
        resetHomeState()
        docID = nil
        pageHasDraft = false
        routeNumber = 0
        navigationDeadline?.cancel()
        recoveryPolicy = PageRecoveryPolicy()
        interruptedURL = nil
        pageTrace = nil
        currentNavigation = nil
        departure = nil
        recoveryNavigation = nil
        readOnlyNavigation = false
        toast = nil
        isToolbarHidden = false
        canGoBack = false
        canGoForward = false
        lastScrollOffsetY = 0
        VideoPrewarmManager.shared.clearAll()
    }

    func openDetailExternalLink() {
        guard let link = detailExternalLink else { return }
        openExternalLink(link.url, title: link.title)
    }

    func openExternalLink(_ url: URL, title: String = "") {
        ExternalLinkRouter.open(
            url, title: title, useShieldBrowser: settings.enhancements.openExternalLinksInShieldBrowser
        ) { request in
            activeExternalRequest = request
        }
    }

    @objc private func handlePullToRefresh(_ sender: UIRefreshControl) {
        guard !pageHasDraft else {
            sender.endRefreshing()
            showToast("有未完成的输入，已取消下拉刷新", systemImage: "pencil")
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        reload()
    }

    nonisolated private func runOnMain(_ block: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(block)
        } else {
            Task { @MainActor in
                block()
            }
        }
    }

    private func attachObservers(to webView: WKWebView) {
        observations.removeAll()
        observations.append(webView.observe(\.url, options: [.new]) { [weak self] wv, _ in
            self?.runOnMain {
                guard let self, self.isCurrentWebView(wv), let url = wv.url else { return }
                self.syncUserAgent(on: wv, for: url)
                let changed = self.currentURL != url
                if changed { self.currentURL = url }
                self.syncActiveTab(for: url)
                guard changed else { return }
                // Capture server and SPA navigation immediately; the script enriches the existing row.
                self.settings.recordVisit(url: url, title: wv.title ?? "", accountID: self.webViewAccountID)
                self.scheduleHistorySync(for: wv, at: url)
            }
        })
        observations.append(webView.observe(\.title, options: [.new]) { [weak self] wv, _ in
            self?.runOnMain {
                guard let self, self.isCurrentWebView(wv), let title = wv.title,
                      !title.isEmpty, self.pageTitle != title else { return }
                self.pageTitle = title
            }
        })
        observations.append(webView.observe(\.isLoading, options: [.new]) { [weak self] wv, _ in
            self?.runOnMain {
                guard let self, self.isCurrentWebView(wv) else { return }
                if self.isLoading != wv.isLoading { self.isLoading = wv.isLoading }
                if !wv.isLoading { self.refreshControl?.endRefreshing() }
            }
        })
        observations.append(webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
            self?.runOnMain {
                guard let self, self.isCurrentWebView(wv), self.estimatedProgress != wv.estimatedProgress else { return }
                self.estimatedProgress = wv.estimatedProgress
            }
        })
        observations.append(webView.observe(\.canGoBack, options: [.new]) { [weak self] wv, _ in
            self?.runOnMain {
                guard let self, self.isCurrentWebView(wv), self.canGoBack != wv.canGoBack else { return }
                self.canGoBack = wv.canGoBack
            }
        })
        observations.append(webView.observe(\.canGoForward, options: [.new]) { [weak self] wv, _ in
            self?.runOnMain {
                guard let self, self.isCurrentWebView(wv), self.canGoForward != wv.canGoForward else { return }
                self.canGoForward = wv.canGoForward
            }
        })
        // Observe scroll offset synchronously on main thread (avoids 120Hz Task allocations on ProMotion)
        observations.append(webView.scrollView.observe(\.contentOffset, options: [.new]) { [weak self, weak webView] scrollView, _ in
            self?.runOnMain {
                guard let self, let webView, self.isCurrentWebView(webView) else { return }
                self.handleScrollOffsetChange(scrollView)
            }
        })
    }

    private func scheduleHistorySync(for source: WKWebView, at url: URL) {
        delayedHistorySync?.cancel()
        delayedHistorySync = Task { @MainActor [weak self, weak source] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled, let self, let source, self.isCurrentWebView(source), source.url == url else { return }
            self.syncCurrentPageToHistory()
        }
    }

    func tearDownWebView(_ target: WKWebView) {
        if webView === target {
            observations.forEach { $0.invalidate() }
            observations.removeAll()
            cancelPendingPageWork()
            webView = nil
        }
        target.stopLoading()
        target.navigationDelegate = nil
        target.uiDelegate = nil
        target.configuration.userContentController.removeScriptMessageHandler(forName: "nx")
        target.configuration.userContentController.removeAllUserScripts()
    }

    private func handleScrollOffsetChange(_ scrollView: UIScrollView) {
        guard settings.enhancements.autoHideBottomBar, !pageHasDraft else { return }
        let currentY = scrollView.contentOffset.y
        let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)

        if currentY <= 20 {
            if isToolbarHidden {
                if scrollView.isDragging || scrollView.isDecelerating {
                    isToolbarHidden = false
                } else {
                    DispatchQueue.main.async { [weak self] in
                        self?.isToolbarHidden = false
                    }
                }
            }
            lastScrollOffsetY = max(0, currentY)
            return
        }

        // WebKit also moves the view when it restores history or lays out media.
        // Don't treat those offsets as a gesture or carry them into the next swipe.
        guard scrollView.isDragging || scrollView.isDecelerating else {
            lastScrollOffsetY = currentY
            return
        }
        // Ignore bottom rubber-band bounce jitter
        if maxY > 0 && currentY >= maxY - 12 {
            return
        }

        let delta = currentY - lastScrollOffsetY
        if delta > 28 && !isToolbarHidden {
            isToolbarHidden = true
            lastScrollOffsetY = currentY
        } else if delta < -16 && isToolbarHidden {
            isToolbarHidden = false
            lastScrollOffsetY = currentY
        } else if abs(delta) > 40 {
            lastScrollOffsetY = currentY
        }
    }

    func load(url: URL) {
        leavePage { [weak self] in self?.openPage(url) }
    }

    private func openPage(_ url: URL) {
        currentURL = url
        isToolbarHidden = false
        guard let webView, isCurrentWebView(webView) else { return }
        syncUserAgent(on: webView, for: url)
        // Reuse the loaded timeline for a post. Starting a new document for
        // these requests can leave WebKit on X's splash even after didFinish.
        guard let origin = webView.url, !pageHasDraft, !webView.isLoading,
              ["/", "/home", "/explore", "/notifications", "/i/bookmarks"].contains(origin.path),
              url.host == origin.host, safeToRecover(url), url.path.contains("/status/"),
              NXSavedLink.clean(url.absoluteString, postOnly: true) != nil else {
            webView.load(URLRequest(url: url))
            return
        }
        webView.callAsyncJavaScript("return window.__nxOpenPost?.(target, originURL)",
            arguments: ["target": url.absoluteString, "originURL": origin.absoluteString],
            in: nil, in: .page) { [weak self, weak webView] result in
            if case .success(let value) = result, value as? Bool == true { return }
            guard let self, let webView, self.isCurrentWebView(webView),
                  self.currentURL == url, webView.url == origin, !self.pageHasDraft else { return }
            webView.load(URLRequest(url: url))
        }
    }

    func goHome() {
        navigateTab(.home)
    }

    func navigateTab(_ tab: XTabRoute) {
        guard !tab.isNativeSheet else { return }
        isToolbarHidden = false
        let currentPath = currentURL.path.lowercased()
        if activeTab == tab && !tab.rawValue.hasPrefix("/__") && currentPath.hasPrefix(tab.rawValue.lowercased()) {
            webView?.evaluateJavaScript("window.__nxScrollToTop && window.__nxScrollToTop();", completionHandler: nil)
            return
        }
        leavePage { [weak self] in self?.openTab(tab) }
    }

    private func openTab(_ tab: XTabRoute) {
        activeTab = tab
        let js = "window.__nxNavigateTab && window.__nxNavigateTab(\(jsonString(tab.rawValue)));"
        guard let source = webView, isCurrentWebView(source) else { return }
        source.evaluateJavaScript(js) { [weak self, weak source] result, error in
            if error != nil || (result as? Bool) == nil {
                guard !tab.rawValue.hasPrefix("/__") else { return }
                Task { @MainActor in
                    if let self, let source, self.isCurrentWebView(source),
                       self.activeTab == tab, let fallbackURL = URL(string: "https://x.com\(tab.rawValue)") {
                        self.load(url: fallbackURL)
                    }
                }
            }
        }
    }

    private func syncActiveTab(for url: URL) {
        let path = url.path.lowercased()
        if !path.contains("/status/"), detailExternalLink != nil {
            detailExternalLink = nil
        }
        let nextTab: XTabRoute?
        if path.hasPrefix("/explore") || path.hasPrefix("/search") {
            nextTab = .explore
        } else if path.hasPrefix("/notifications") {
            nextTab = .notifications
        } else if path.hasPrefix("/messages") {
            nextTab = .messages
        } else if path.hasPrefix("/i/bookmarks") {
            nextTab = .bookmarks
        } else if path.hasPrefix("/i/lists") || path.hasSuffix("/lists") {
            nextTab = .lists
        } else if path.hasPrefix("/compose/") {
            nextTab = .compose
        } else if let handle = loggedInHandle?.lowercased(), !handle.isEmpty,
                  (path == "/\(handle)" || path.hasPrefix("/\(handle)/")) && !path.contains("/status/") {
            nextTab = .profile
        } else if path == "/" || path.hasPrefix("/home") {
            nextTab = .home
        } else {
            nextTab = nil
        }
        if let nextTab, nextTab != activeTab { activeTab = nextTab }
    }

    private var isOnHomeTimeline: Bool {
        let path = (webView?.url ?? currentURL).path.lowercased()
        return path == "/" || path == "/home" || path.hasPrefix("/home/")
    }

    var isOnTweetDetailPage: Bool {
        (webView?.url ?? currentURL).path.lowercased().contains("/status/")
    }

    var latestPreRefreshCount: Int {
        settings.homeSnapshots.first?.items.count ?? 0
    }

    func showDetailMedia() {
        guard isOnTweetDetailPage, let view = webView, isCurrentWebView(view), let source = view.url else { return }
        let generation = mediaGeneration
        view.evaluateJavaScript("window.__nxDetailMedia?.() ?? []") { [weak self, weak view] result, _ in
            guard let self, let view, self.isCurrentWebView(view), view.url == source,
                  self.mediaGeneration == generation else { return }
            let rows = (result as? [[String: Any]] ?? []).compactMap(DetailMedia.Row.init)
            guard !rows.isEmpty else {
                self.showToast("原帖没有可操作的媒体，或内容尚未加载", systemImage: "photo")
                return
            }
            self.detailMedia = DetailMedia(source: source, generation: generation, rows: rows)
        }
    }

    func performDetailMedia(_ selection: DetailMedia, token: String) {
        guard let view = webView, isCurrentWebView(view), view.url == selection.source,
              mediaGeneration == selection.generation, isOnTweetDetailPage else { return }
        view.callAsyncJavaScript("return window.__nxChooseDetailMedia?.(token) === true",
            arguments: ["token": token], in: nil, in: .page) { [weak self, weak view] result in
            guard let self, let view, self.isCurrentWebView(view), view.url == selection.source,
                  self.mediaGeneration == selection.generation else { return }
            if case .success(let value) = result, value as? Bool == true { return }
            self.showToast("原帖媒体已变化，请重新选择", isError: true)
        }
    }

    func confirmAlbumSave(_ prompt: AlbumPrompt) {
        guard case .album = prompt.target, prompt.isCurrent(settings),
              prompt.selection.generation == mediaGeneration,
              let view = webView, isCurrentWebView(view), isOnTweetDetailPage else {
            showToast("页面或账号已更改，请重新选择", isError: true)
            return
        }
        showToast("已加入相册保存队列", systemImage: "arrow.down.circle.fill")
        TransferManager.shared.enqueueVideo(
            request: prompt.selection.request, destination: .photoLibrary, settings: settings
        ) { [weak self] success, message in
            self?.showToast(
                message,
                systemImage: success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                isError: !success
            )
        }
    }

    func saveDetailPageVideoToGoogleDrive(onNeedBinding: @escaping () -> Void) {
        guard settings.isGoogleDriveConnected else {
            showToast("请先绑定 Google Drive 账号", systemImage: "icloud.slash")
            onNeedBinding()
            return
        }
        guard isOnTweetDetailPage, let wv = webView, isCurrentWebView(wv) else {
            showToast("请先进入包含视频的推文详情页", systemImage: "exclamationmark.circle", isError: true)
            return
        }

        let js = "window.__nxExtractDetailPageVideos ? window.__nxExtractDetailPageVideos() : [];"
        let originURL = wv.url
        let originGeneration = mediaGeneration
        wv.evaluateJavaScript(js) { [weak self, weak wv] result, _ in
            Task { @MainActor in
                guard let self, let wv, self.isCurrentWebView(wv), wv.url == originURL, self.mediaGeneration == originGeneration else { return }
                let rawList = (result as? [[String: Any]]) ?? []
                guard !rawList.isEmpty else {
                    self.showToast("当前详情页未检测到可下载的视频", systemImage: "video.slash", isError: true)
                    return
                }

                guard let target = GoogleDriveService.captureDestination(settings: self.settings) else { return }
                self.driveSelection = DriveSelection(source: originURL, account: self.settings.activeAccountID,
                    generation: self.mediaGeneration, target: target, videos: rawList)
            }
        }
    }

    func saveSelection(_ selection: DriveSelection, confirmed prompt: NXVideoSavePrompt<Set<Int>>) {
        guard driveSelection?.id == selection.id else { return }
        driveSelection = nil
        let indices = prompt.selection
        guard prompt.isCurrent(settings), case .drive(let destination) = prompt.target,
              destination == selection.target, !indices.isEmpty, indices.isSubset(of: selection.videos.indices),
              let wv = webView, isCurrentWebView(wv), wv.url == selection.source,
              settings.activeAccountID == selection.account, selection.generation == mediaGeneration else {
            showToast("页面或云盘目标已改变，请重新选择", isError: true)
            return
        }
        let rawList = selection.videos
        let total = rawList.count
        var queued = 0
        var existing = 0

        for (idx, item) in rawList.enumerated() where indices.contains(idx) {
            guard let urlStr = item["url"] as? String,
                  let videoURL = self.isValidHTTPURL(urlStr) else { continue }
            let fallbacks = ((item["fallbackUrls"] as? [String]) ?? [])
                .compactMap { self.isValidHTTPURL($0) }
                .filter { $0 != videoURL }
            let host = videoURL.host?.lowercased() ?? ""
            let isTwimg = host == "video.twimg.com" || host.hasSuffix(".twimg.com")
            let tweetID = (item["tweetId"] as? String) ?? UUID().uuidString.prefix(8).lowercased()
            let rawHandle = ((item["authorHandle"] as? String) ?? "")
                .replacingOccurrences(of: "@", with: "")
                .filter { $0.isLetter || $0.isNumber || $0 == "_" }
            let suffix = total > 1 ? "_\(idx + 1)" : ""
            let fileName = rawHandle.isEmpty
                ? "NX_\(tweetID)\(suffix).mp4"
                : "NX_\(rawHandle)_\(tweetID)\(suffix).mp4"

            let req = VideoPlaybackRequest(
                url: videoURL,
                fallbackURLs: fallbacks,
                referer: isTwimg ? "https://x.com/" : (item["referer"] as? String),
                title: (item["title"] as? String) ?? "视频",
                userAgent: self.resolvedUserAgent ?? self.webView?.customUserAgent,
                cookieHeader: nil
            )

            let manager = TransferManager.shared
            let active = manager.activeRecords(for: selection.account)
            let recordID = manager.enqueueVideo(
                request: req, destination: .googleDrive,
                overrideURL: videoURL,
                fileName: fileName,
                settings: self.settings
            ) { [weak self] success, message in
                self?.showToast(
                    message,
                    systemImage: success ? "checkmark.icloud.fill" : "exclamationmark.icloud.fill",
                    isError: !success
                )
            }
            if active.contains(where: { $0.id == recordID }) { existing += 1 }
            else { queued += 1 }
        }

        if existing > 0 {
            showToast("新增 \(queued) 项，已有 \(existing) 项正在传输", systemImage: "icloud")
        } else if queued > 0 {
            let msg = queued > 1
                ? "已加入 \(queued) 个视频到后台云盘上传队列"
                : "已加入 Google Drive 传输队列"
            self.showToast(msg, systemImage: "icloud.and.arrow.up.fill")
        } else {
            showToast("没有有效的视频地址，请重新选择", isError: true)
        }
    }

    func reviewPage() {
        guard let view = webView, isCurrentWebView(view), isOnTweetDetailPage else { return }
        let origin = view.url
        let generation = mediaGeneration
        view.evaluateJavaScript("window.__nxReadingExcerpt?.()") { [weak self, weak view] value, _ in
            guard let self, let view, self.isCurrentWebView(view), self.mediaGeneration == generation, view.url == origin else { return }
            guard let text = value as? String, !text.isEmpty else {
                self.showToast("请等待原帖加载，或先关闭弹层", isError: true)
                return
            }
            self.reviewSource = NXReviewSource(text:text)
        }
    }

    private func isReadingLane(_ lane: String) -> Bool {
        if lane.hasPrefix("list/") {
            return settings.shelf.pins.contains { $0.listLane == lane && URL(string: $0.address)?.path == currentURL.path }
        }
        return isOnHomeTimeline && homeLane == lane
    }

    func returnToReading(_ spot: NXReadingSpot, lane: String) {
        guard settings.enhancements.recordHomeSnapshots, settings.reader.rememberPosition,
              let view = webView, isCurrentWebView(view), let address = URL(string: spot.address) else { return }
        guard isReadingLane(lane) else { load(url: address); return }
        view.callAsyncJavaScript("return window.__nxJumpBack?.(post, offset, lane)",
            arguments: ["post":spot.post, "offset":spot.offset, "lane":lane], in: nil, in: .page) {
            [weak self, weak view] result in
            guard let self, let view, self.isCurrentWebView(view), self.isReadingLane(lane) else { return }
            if case .success(let value) = result, value as? Bool == true { return }
            self.load(url: address)
        }
    }

    func syncCurrentPageToHistory() {
        guard let webView, isCurrentWebView(webView) else { return }
        webView.evaluateJavaScript("window.__nxSyncHomeNow && window.__nxSyncHomeNow();", completionHandler: nil)
    }

    func reload(captureHomeSnapshot: Bool = true) {
        settings.applyProxy()
        guard let wv = webView, isCurrentWebView(wv) else { return }
        guard !refreshInFlight else { return }
        guard !pageHasDraft else {
            endRefresh()
            showToast("请先保存或放弃当前输入，再刷新", systemImage: "pencil")
            return
        }
        // A pull to refresh must not replay a form submission.
        guard readOnlyNavigation else {
            endRefresh()
            confirmManualReload()
            return
        }
        refreshInFlight = true
        refreshWatchdog?.cancel()
        refreshWatchdog = Task { @MainActor [weak self, weak wv] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard !Task.isCancelled, let self, let wv, self.isCurrentWebView(wv), self.refreshInFlight else { return }
            self.endRefresh()
            self.showToast("页面仍在加载，可从更多查看快照", systemImage: "clock")
        }
        if captureHomeSnapshot && settings.enhancements.recordHomeSnapshots && isOnHomeTimeline {
            if !currentHomeTop15.isEmpty {
                pendingRefresh = (homeLane, currentHomeTop15)
            } else {
                let origin = wv.url
                let epoch = settings.homeEpoch
                let lane = homeLane
                wv.evaluateJavaScript("window.__nxCaptureHomeTopTweets?.() || []") { [weak self, weak wv] result, _ in
                    guard let self, let wv, self.isCurrentWebView(wv), self.refreshInFlight else { return }
                    guard wv.url == origin, self.homeLane == lane, !self.pageHasDraft else { self.endRefresh(); return }
                    if self.settings.homeEpoch == epoch, let rows = result as? [[String: Any]] {
                        let items = self.buildHomeHistoryItems(from: rows)
                        if !items.isEmpty {
                            self.currentHomeTop15 = items
                            self.pendingRefresh = (lane, items)
                        }
                    }
                    if self.readOnlyNavigation { wv.reload() }
                    else { self.endRefresh() }
                }
                return
            }
        }
        wv.reload()
    }

    private func endRefresh() {
        refreshInFlight = false
        refreshWatchdog?.cancel()
        refreshControl?.endRefreshing()
    }

    private func resetHomeState() {
        endRefresh()
        homeLane = "unknown"
        homeByLane.removeAll()
        lastPosition = nil
        restoring = nil
        pendingRefresh = nil
        currentHomeTop15 = []
        dismissRefreshRecoveryBanner()
    }

    func archiveCurrentHomeFeedIfNeeded() {
        // Home Snapshots are strictly independent from Browsing History; nothing to push into history.
    }

    func dismissRefreshRecoveryBanner() {
        recoveryBannerTask?.cancel()
        recoveryBannerTask = nil
        refreshRecoveryBanner = nil
    }

    private func showRefreshRecoveryBanner(count: Int) {
        guard count > 0 else { return }
        recoveryBannerTask?.cancel()
        let banner = RefreshRecoveryBanner(count: count)
        refreshRecoveryBanner = banner
        recoveryBannerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.refreshRecoveryBanner?.id == banner.id {
                self.refreshRecoveryBanner = nil
            }
        }
    }

    private func parseHistoryCardMeta(from raw: [String: Any], fallbackVideoURL: String = "") -> HistoryCardMeta {
        let authorName = ((raw["authorName"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let authorHandle = ((raw["authorHandle"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "@", with: "")
        let avatarStr = ((raw["authorAvatarUrl"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let validAvatar = isValidHTTPURL(avatarStr)?.absoluteString ?? ""
        let rawThumbs = (raw["mediaThumbUrls"] as? [String]) ?? []
        let validThumbs = Array(rawThumbs.compactMap { isValidHTTPURL($0)?.absoluteString }.prefix(20))
        let isVideo = (raw["isVideo"] as? Bool) ?? !fallbackVideoURL.isEmpty
        let isGif = (raw["isGif"] as? Bool) ?? false
        let durationSec = (raw["videoDurationSec"] as? Int) ?? ((raw["videoDurationSec"] as? NSNumber)?.intValue ?? 0)
        let streamRaw = ((raw["videoStreamUrl"] as? String) ?? fallbackVideoURL).trimmingCharacters(in: .whitespacesAndNewlines)
        let validStream = NXClip.safeURL(streamRaw)
        let retweetBy = ((raw["retweetBy"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        return HistoryCardMeta(
            authorName: authorName,
            authorHandle: authorHandle,
            authorAvatarURL: validAvatar,
            mediaThumbURLs: validThumbs,
            isVideo: isVideo,
            isGif: isGif,
            videoDurationSeconds: max(0, durationSec),
            videoStreamURL: validStream,
            retweetBy: retweetBy
        )
    }

    private func buildHomeHistoryItems(from rawItems: [[String: Any]]) -> [HistoryItem] {
        let now = Date()
        var items: [HistoryItem] = []
        var seen = Set<String>()
        for raw in rawItems {
            guard let urlStr = raw["url"] as? String,
                  let url = isValidHTTPURL(urlStr) else { continue }
            let key = url.absoluteString
            guard ExternalLinkRouter.isXHost(url.host), seen.insert(NXRecordPolicy.key(key)).inserted else { continue }
            let title = ((raw["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let subtitle = ((raw["subtitle"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let meta = parseHistoryCardMeta(from: raw)
            items.append(
                HistoryItem(
                    url: key,
                    title: title.isEmpty ? key : title,
                    subtitle: subtitle,
                    kind: meta.isVideo ? .video : .tweet,
                    visitedAt: now,
                    authorName: meta.authorName,
                    authorHandle: meta.authorHandle,
                    authorAvatarURL: meta.authorAvatarURL,
                    mediaThumbURLs: meta.mediaThumbURLs,
                    isVideo: meta.isVideo,
                    isGif: meta.isGif,
                    videoDurationSeconds: meta.videoDurationSeconds,
                    videoStreamURL: meta.videoStreamURL,
                    retweetBy: meta.retweetBy
                )
            )
            if items.count >= 15 { break }
        }
        return items
    }

    private func receiveHome(_ body: [String: Any]) {
        guard settings.enhancements.recordHomeSnapshots,
              body["epoch"] as? Int == settings.homeEpoch,
              let lane = body["lane"] as? String, ["unknown", "following", "forYou"].contains(lane) else { return }
        if homeLane != lane {
            lastPosition = nil
            if homeLane != "unknown" { homeByLane[homeLane] = currentHomeTop15 }
            homeLane = lane
            currentHomeTop15 = homeByLane[lane] ?? []
        }
        guard let rows = body["items"] as? [[String: Any]] else { return }
        var incoming = buildHomeHistoryItems(from: rows)
        guard !incoming.isEmpty else { return }
        let previous = pendingRefresh?.lane == lane ? (pendingRefresh?.rows ?? []) : currentHomeTop15
        let source = body["source"] as? String
        if source == "replace" {
            endRefresh()
            if NXRecordPolicy.shouldArchive(previous, incoming) {
                guard settings.saveHomeSnapshot(previous, accountID: webViewAccountID, lane: lane) else {
                    showToast("未能保存快照，已保留上一批", isError: true)
                    return
                }
                showRefreshRecoveryBanner(count: previous.count)
            } else if previous.count > incoming.count {
                incoming = Array((incoming + Array(previous.dropFirst(incoming.count))).prefix(15))
            }
            if pendingRefresh?.lane == lane { pendingRefresh = nil }
        } else if !previous.isEmpty {
            let old = Set(previous.map { NXRecordPolicy.key($0.url) })
            guard incoming.contains(where: { old.contains(NXRecordPolicy.key($0.url)) }) else { return }
            if previous.count > incoming.count {
                let ids = Set(incoming.map { NXRecordPolicy.key($0.url) })
                incoming += previous.filter { !ids.contains(NXRecordPolicy.key($0.url)) }
            }
        }
        let stable = previous.reduce(into: [String: HistoryItem]()) { $0[NXRecordPolicy.key($1.url)] = $1 }
        for index in incoming.indices {
            if let item = stable[NXRecordPolicy.key(incoming[index].url)] {
                incoming[index].id = item.id
                incoming[index].visitedAt = item.visitedAt
            }
        }
        let updated = Array(incoming.prefix(15))
        if currentHomeTop15 != updated { currentHomeTop15 = updated }
        homeByLane[lane] = updated
    }

    func playInline(_ id: Int) {
        guard let view = webView, isCurrentWebView(view) else { return }
        view.evaluateJavaScript("window.__nxPlayInlineOnce?.(\(id))") { [weak self, weak view] result, _ in
            guard let self, let view, self.isCurrentWebView(view), result as? Bool != true else { return }
            self.showToast("原视频已变化，请重新选择", isError: true)
        }
    }

    func goBack() {
        leavePage { [weak self] in self?.webView?.goBack() }
    }

    func goForward() {
        leavePage { [weak self] in self?.webView?.goForward() }
    }

    func pushConfigToWebView(verifyFor trace: NXDiagnostics.Trace? = nil) {
        guard let webView, isCurrentWebView(webView) else { return }
        let json = settings.buildInjectionConfigJSON()
        if installedConfig != json { installPageScript(webView.configuration.userContentController, json: json) }
        guard ExternalLinkRouter.isXHost(webView.url?.host) else { return }
        let js = "window.__nxUpdateConfig && window.__nxUpdateConfig(\(jsonLiteral(json)));"
        guard let trace, trace.isCurrent else {
            webView.evaluateJavaScript(js, completionHandler: nil)
            return
        }
        webView.evaluateJavaScript(js + "typeof window.__nxUpdateConfig === 'function'") { [weak self, weak webView] result, error in
            guard let self, let webView, self.isCurrentWebView(webView), self.pageTrace == trace else { return }
            if result as? Bool != true { trace.record(.script, .warning, error: error) }
        }
    }

    func showToast(_ text: String, systemImage: String = "checkmark.circle.fill", isError: Bool = false) {
        let msg = ToastMessage(text: text, systemImage: systemImage, isError: isError)
        toast = msg
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if self?.toast?.id == msg.id {
                self?.toast = nil
            }
        }
    }

    private func isPrimaryHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        if Self.allowedPrimaryHosts.contains(host) { return true }
        return host.hasSuffix(".x.com") || host.hasSuffix(".twitter.com")
    }

    private func isValidHTTPURL(_ urlString: String) -> URL? {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https") else {
            return nil
        }
        return url
    }

    private func parseQualityOptions(from raw: Any?) -> [VideoQualityOption] {
        guard let list = raw as? [[String: Any]] else { return [] }
        var seen = Set<URL>()
        var result: [VideoQualityOption] = []
        for item in list {
            guard let urlStr = item["url"] as? String,
                  let url = isValidHTTPURL(urlStr),
                  !seen.contains(url) else { continue }
            seen.insert(url)
            let label = (item["label"] as? String) ?? (url.pathExtension.lowercased() == "m3u8" ? "HLS 自适应" : "标清")
            let bitrate = (item["bitrate"] as? Int) ?? 0
            let isHLS = (item["isHLS"] as? Bool) ?? (url.pathExtension.lowercased() == "m3u8")
            result.append(VideoQualityOption(label: label, url: url, bitrate: bitrate, isHLS: isHLS))
        }
        return result
    }

    private func prewarmVideo(urlString: String, referer: String?, source: VideoWarmSource) {
        guard activeVideoRequest == nil, let videoURL = isValidHTTPURL(urlString) else { return }
        let userAgent = resolvedUserAgent ?? webView?.customUserAgent
        let host = videoURL.host?.lowercased() ?? ""
        let isPublicTwimgCDN = host == "video.twimg.com" || host.hasSuffix(".twimg.com")
        VideoPrewarmManager.shared.prewarm(
            url: videoURL,
            referer: isPublicTwimgCDN ? "https://x.com/" : referer,
            userAgent: userAgent,
            cookieHeader: nil,
            settings: settings,
            source: source
        )
    }

    private func launchNativeVideo(
        urlString: String,
        tapUptime: TimeInterval?,
        trace: NXDiagnostics.Trace?,
        fallbackURLStrings: [String] = [],
        qualityOptions: [VideoQualityOption] = [],
        downloadURLString: String? = nil,
        startTime: Double = 0,
        mark: NXPlaybackMark? = nil,
        referer: String?,
        title: String
    ) {
        guard let videoURL = isValidHTTPURL(urlString) else { return }
        let fallbacks = fallbackURLStrings
            .compactMap { isValidHTTPURL($0) }
            .filter { $0 != videoURL }
        let downloadURL = downloadURLString.flatMap { isValidHTTPURL($0) }
        let userAgent = resolvedUserAgent ?? webView?.customUserAgent
        let host = videoURL.host?.lowercased() ?? ""
        let isPublicTwimgCDN = host == "video.twimg.com" || host.hasSuffix(".twimg.com")

        // Activate audio session & kick off buffering immediately BEFORE fullScreenCover's 300ms animation starts
        VideoPrewarmManager.shared.activateAudioSessionAsync()

        if isPublicTwimgCDN {
            VideoPrewarmManager.shared.prewarm(
                url: videoURL,
                referer: "https://x.com/",
                userAgent: userAgent,
                cookieHeader: nil,
                settings: settings,
                source: .launch
            )
            activeVideoRequest = VideoPlaybackRequest(
                url: videoURL,
                tapUptime: tapUptime,
                playbackTrace: trace,
                fallbackURLs: fallbacks,
                qualityOptions: qualityOptions,
                downloadURL: downloadURL,
                startTime: startTime, mark: mark,
                referer: "https://x.com/",
                title: title,
                userAgent: userAgent,
                cookieHeader: nil
            )
            return
        }

        guard let source = webView, isCurrentWebView(source) else { return }
        let originURL = source.url
        let generation = mediaGeneration
        let cookieStore = source.configuration.websiteDataStore.httpCookieStore
        cookieStore.getAllCookies { [weak self, weak source] cookies in
            let credentials = MediaRequestCredentials(cookies: cookies, for: videoURL)
            Task { @MainActor in
                guard let self, let source, self.isCurrentWebView(source), source.url == originURL, self.mediaGeneration == generation else { return }
                VideoPrewarmManager.shared.prewarm(
                    url: videoURL,
                    referer: referer,
                    userAgent: userAgent,
                    cookieHeader: nil,
                    mediaCredentials: credentials,
                    settings: self.settings,
                    source: .launch
                )
                self.activeVideoRequest = VideoPlaybackRequest(
                    url: videoURL,
                    tapUptime: tapUptime,
                    playbackTrace: trace,
                    fallbackURLs: fallbacks,
                    qualityOptions: qualityOptions,
                    downloadURL: downloadURL,
                    startTime: startTime, mark: mark,
                    referer: referer,
                    title: title,
                    userAgent: userAgent,
                    cookieHeader: nil,
                    mediaCredentials: credentials
                )
            }
        }
    }

    private func loadExploreTitles(_ body: [String: Any], source: WKWebView) {
        let language = settings.translation.exploreTitleLanguage
        guard !language.isEmpty, let url = source.url, url.scheme == "https",
              let host = url.host, XWebUserAgent.siteHosts.contains(host), (url.port ?? 443) == 443,
              let path = body["path"] as? String, url.path == path,
              ["/explore/tabs/news", "/explore/tabs/sports", "/explore/tabs/entertainment"].contains(path),
              let id = body["requestId"] as? String, id.hasPrefix("titles_"), id.utf8.count <= 128,
              let stories = body["stories"] as? [String], (1...8).contains(stories.count),
              Set(stories).count == stories.count,
              stories.allSatisfy({ XExploreTitle.request(id: $0, language: language) != nil }) else { return }
        let document = docID, route = routeNumber
        var missing = [String]()
        for story in stories {
            if let cached = exploreTitleCache.title(for: story, language: language) {
                source.callAsyncJavaScript("window.__nxExploreTitle?.(id, story, title)",
                    arguments: ["id": id, "story": story, "title": cached],
                    in: nil, in: .page, completionHandler: nil)
            } else {
                missing.append(story)
            }
        }
        exploreTitleTask?.cancel()
        guard !missing.isEmpty else { exploreTitleTask = nil; return }
        let session = settings.makeURLSession()
        exploreTitleTask = Task { @MainActor [weak self, weak source] in
            await withTaskGroup(of: (String, String?).self) { group in
                for (index, story) in missing.enumerated() {
                    if index >= 2, let result = await group.next() {
                        guard send(result) else { group.cancelAll(); return }
                    }
                    guard !Task.isCancelled else { return }
                    group.addTask {
                        let title = try? await XExploreTitle.load(id: story, language: language, session: session)
                        return (story, title)
                    }
                }
                for await result in group {
                    guard send(result) else { group.cancelAll(); return }
                }
            }
            @MainActor func send(_ result: (String, String?)) -> Bool {
                guard !Task.isCancelled, let self, let source, self.isCurrentWebView(source),
                      source.url?.path == path, document == self.docID, route == self.routeNumber,
                      self.settings.translation.exploreTitleLanguage == language else { return false }
                if let title = result.1 { self.exploreTitleCache.insert(title, for: result.0, language: language) }
                source.callAsyncJavaScript("window.__nxExploreTitle?.(id, story, title)",
                    arguments: ["id": id, "story": result.0, "title": result.1 ?? ""],
                    in: nil, in: .page, completionHandler: nil)
                return true
            }
            if !Task.isCancelled { self?.exploreTitleTask = nil }
        }
    }

    private func handleInlineTranslation(requestId: String, text: String, source: WKWebView) {
        guard inlineTranslationTasks[requestId] == nil, requestId.hasPrefix("tr_"),
              requestId.utf8.count <= 128, isCurrentWebView(source) else { return }
        // JS binds this ID to its document and route. WKWebView.url can lag a SPA change.
        inlineTranslationTasks[requestId] = Task { @MainActor [weak self, weak source] in
            guard let self else { return }
            defer { self.inlineTranslationTasks.removeValue(forKey: requestId) }
            guard !Task.isCancelled, let source, self.isCurrentWebView(source) else { return }
            let providerLabel = self.settings.translation.displayName
            var lastPush = Date.distantPast
            do {
                let translated = try await AITranslationService.translateStream(
                    text: text,
                    settings: self.settings
                ) { [weak self, weak source] partial in
                    guard let self, let source, self.inlineTranslationTasks[requestId] != nil,
                          self.isCurrentWebView(source) else { return }
                    let now = Date()
                    guard now.timeIntervalSince(lastPush) >= 0.08 else { return }
                    lastPush = now
                    let streamJS = "window.__nxStreamTranslation && window.__nxStreamTranslation(\(self.jsonString(requestId)), \(self.jsonString(partial)), \(self.jsonString(providerLabel)));"
                    source.evaluateJavaScript(streamJS, completionHandler: nil)
                }
                guard !Task.isCancelled, self.isCurrentWebView(source) else { return }
                source.callAsyncJavaScript("window.__nxReceiveTranslation?.(id, text, null, provider)",
                    arguments: ["id": requestId, "text": translated, "provider": providerLabel],
                    in: nil, in: .page, completionHandler: nil)
            } catch {
                guard !Task.isCancelled, self.isCurrentWebView(source) else { return }
                source.callAsyncJavaScript("window.__nxReceiveTranslation?.(id, '', message, provider)",
                    arguments: ["id": requestId, "message": error.localizedDescription, "provider": providerLabel],
                    in: nil, in: .page, completionHandler: nil)
            }
        }
    }

    private func jsonLiteral(_ rawJSON: String) -> String {
        let escaped = rawJSON
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "'\(escaped)'"
    }

    private func jsonString(_ value: String) -> String {
        if let data = try? JSONEncoder().encode(value),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "\"\""
    }
}

extension XWebViewController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard isCurrentWebView(webView) else { return }
        outcomeTask?.cancel()
        interruptedURL = nil
        currentNavigation = navigation
        if recoveryNavigation == nil || navigation !== recoveryNavigation { pageTrace = nil }
        recoveryNavigation = nil
        tracePage(webView).record(.navigation)
        loadErrorMessage = nil
        blankTask?.cancel()
        navigationDeadline?.cancel()
        // A navigation can stall even before WebKit commits a new document.
        // Offer a manual retry only; the old document may still have user input.
        navigationDeadline = Task { @MainActor [weak self, weak webView] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            guard !Task.isCancelled, let self, let webView, self.isCurrentWebView(webView),
                  webView.isLoading, !self.pageHasDraft, UIApplication.shared.applicationState == .active,
                  let url = webView.url, self.safeToRecover(url) else { return }
            self.endRefresh()
            self.tracePage(webView).record(.timeout, .failure)
            self.loadErrorMessage = "加载时间较长，可重载或返回上一页。"
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard isCurrentWebView(webView) else { return }
        guard navigation === currentNavigation else { return }
        tracePage(webView).record(.commit)
        cancelPendingPageWork()
        lastPosition = nil
        if restoring?.navigation !== navigation { restoring = nil }
        docID = nil
        pageHasDraft = false
        departure = nil
        routeNumber = 0
        scheduleBlankScreenCheck(for: webView)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard isCurrentWebView(webView), navigation === currentNavigation else { return }
        navigationDeadline?.cancel()
        tracePage(webView).record(.documentLoaded)
        checkPageOutcome(in: webView)
        loadErrorMessage = nil
        pushConfigToWebView(verifyFor: pageTrace)
        if settings.enhancements.enableVideoPrewarm && !ProcessInfo.processInfo.isLowPowerModeEnabled {
            VideoPrewarmManager.shared.warmCDNConnectionIfNeeded(settings: settings)
        }
        if let url = webView.url {
            settings.recordVisit(url: url, title: webView.title ?? url.absoluteString, accountID: webViewAccountID)
            scheduleHistorySync(for: webView, at: url)
        }
        endRefresh()
        if let target = restoring, target.navigation === navigation, settings.reader.rememberPosition,
           settings.enhancements.recordHomeSnapshots, settings.homeEpoch == target.position.epoch,
           let url = webView.url, ExternalLinkRouter.isXHost(url.host), ["/", "/home"].contains(url.path) {
            let position = target.position
            webView.callAsyncJavaScript("window.__nxRestoreHome?.(id, offset, lane, epoch)",
                arguments: ["id": position.id, "offset": position.offset, "lane": position.lane, "epoch": position.epoch],
                in: nil, in: .page, completionHandler: nil)
        }
        restoring = nil
        scheduleBlankScreenCheck(for: webView)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if isCurrentWebView(webView), navigation === currentNavigation { handleNavigationError(error) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if isCurrentWebView(webView), navigation === currentNavigation { handleNavigationError(error) }
    }

    private func handleNavigationError(_ error: Error) {
        let nsError = error as NSError
        // Ignore harmless navigation cancellations (e.g. SPA redirects or intercepted external links)
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
        if nsError.domain == "WebKitErrorDomain" && (nsError.code == 102 || nsError.code == 204) { return }
        navigationDeadline?.cancel()
        blankTask?.cancel()
        endRefresh()
        outcomeTask?.cancel()
        if nsError.domain == NSURLErrorDomain &&
            (nsError.code == NSURLErrorNotConnectedToInternet || nsError.code == NSURLErrorNetworkConnectionLost) {
            interruptedURL = webView?.url
            pageTrace?.record(.offline, .failure, error: error)
            loadErrorMessage = "网络连接中断，恢复后请手动重载。"
        } else {
            pageTrace?.record(.navigation, .failure, error: error)
            loadErrorMessage = nsError.localizedDescription
        }
    }

    private func checkPageOutcome(in view: WKWebView) {
        outcomeTask?.cancel()
        guard let url = view.url, let trace = pageTrace, trace.isCurrent else { return }
        switch NXDiagnostics.pageStep(url) {
        case .home, .post, .explore, .languages, .profile, .archive: break
        default: return
        }
        let route = routeNumber
        outcomeTask = Task { @MainActor [weak self, weak view] in
            var observation = PageRecoveryPolicy.Observation()
            // Read only a fixed state name. Do not inspect form values or re-submit
            // anything, even if the document requires identity verification.
            let delays = [450, 850, 1800, 3500, 4000, 4500]
            for (index, delay) in delays.enumerated() {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, let view, self.isCurrentWebView(view), view.url == url,
                      self.pageTrace == trace, trace.isCurrent, self.routeNumber == route,
                      UIApplication.shared.applicationState == .active,
                      let value = try? await view.evaluateJavaScript("window.__nxPageOutcome?.()") as? String,
                      !Task.isCancelled, self.isCurrentWebView(view), view.url == url,
                      trace.isCurrent, self.pageTrace == trace, self.routeNumber == route,
                      UIApplication.shared.applicationState == .active else { return }
                guard let result = observation.observe(value, final: index == delays.count - 1) else { continue }
                switch result {
                case .error: trace.record(.pageError, .failure)
                case .timedOut: trace.record(.timeout, .warning)
                case .verification: trace.record(.verification); return
                case .emptyList: trace.record(.emptyList, .success); return
                case .content: trace.record(.content, .success); return
                }
            }
        }
    }

    private func scheduleBlankScreenCheck(for webView: WKWebView) {
        blankTask?.cancel()
        guard let checkURL = webView.url, safeToRecover(checkURL) else { return }
        let route = routeNumber
        blankTask = Task { @MainActor [weak self, weak webView] in
            // The X splash can remain after didFinish, or while a subresource is pending.
            // Require two unchanged samples and recheck navigation after each JS callback.
            var previous: String?
            // A blank document can change to a splash between the first two samples.
            for delay in [8, 3, 3] {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard !Task.isCancelled, let self, let webView, self.isCurrentWebView(webView),
                      webView.url == checkURL, self.routeNumber == route, !self.pageHasDraft,
                      self.activeVideoRequest == nil, self.activeImageRequest == nil,
                      UIApplication.shared.applicationState == .active,
                      let health = try? await webView.evaluateJavaScript("window.__nxPageHealth?.()") as? String,
                      !Task.isCancelled, self.isCurrentWebView(webView), webView.url == checkURL,
                      self.routeNumber == route, !self.pageHasDraft,
                      self.activeVideoRequest == nil, self.activeImageRequest == nil,
                      UIApplication.shared.applicationState == .active,
                      health == "empty" || health == "splash" || health == "stale" else { return }
                if previous == health {
                    let step: NXDiagnostics.Step = health == "empty" ? .empty : (health == "splash" ? .splash : .stale)
                    self.tracePage(webView).record(step, .warning)
                    self.recoverReadOnlyPage(webView)
                    return
                }
                previous = health
            }
        }
    }

    private func safeToRecover(_ url: URL) -> Bool {
        ExternalLinkRouter.isXHost(url.host) && PageRecoveryPolicy.allows(path: url.path)
    }

    private func recoverReadOnlyPage(_ view: WKWebView) {
        let offline = NXDiagnostics.shared.network?.offline == true
        guard let url = view.url, safeToRecover(url), UIApplication.shared.applicationState == .active,
              PageRecoveryPolicy.allowsAutomaticRecovery(path: url.path, readOnly: readOnlyNavigation,
                                                          hasDraft: pageHasDraft, offline: offline) else {
            endRefresh()
            if offline { interruptedURL = view.url }
            tracePage(view).record(pageHasDraft ? .draft : (offline ? .offline : .blocked), .warning)
            loadErrorMessage = offline ? "网络连接中断，恢复后请手动重载。" : "页面已中断，请检查输入内容后手动重载。"
            return
        }
        guard recoveryPolicy.reserve(path: url.path, now: ProcessInfo.processInfo.systemUptime) else {
            endRefresh()
            tracePage(view).record(.blocked, .failure)
            loadErrorMessage = view.canGoBack ? "重试后仍未加载，可重载或从更多返回上一页。" : "重试后仍未加载，请检查网络后重载。"
            return
        }
        endRefresh()
        showToast("正在恢复页面…", systemImage: "arrow.clockwise.circle.fill")
        tracePage(view).record(.reload)
        let next = view.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        recoveryNavigation = next
        restoring = nil
        if let next, let position = lastPosition, position.lane == homeLane,
           position.epoch == settings.homeEpoch, settings.enhancements.recordHomeSnapshots,
           ["/", "/home"].contains(url.path) {
            restoring = (next, position)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard isCurrentWebView(webView) else { return }
        navigationDeadline?.cancel()
        cancelPendingPageWork()
        endRefresh()
        tracePage(webView).record(.processExit, .failure)
        recoverReadOnlyPage(webView)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard isCurrentWebView(webView) else {
            decisionHandler(.cancel)
            return
        }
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
            // Block unsolicited x:// / twitter:// / app-store upsell jumps
            decisionHandler(.cancel)
            return
        }

        // New-window actions are handled by WKUIDelegate, not opened twice here.
        let isMainFrame = navigationAction.targetFrame?.isMainFrame == true
        if !isPrimaryHost(url.host) && Date().timeIntervalSince(lastVideoTapAt) < 0.45 {
            // Hard block accidental external webpage jumps triggered right after tapping a video
            decisionHandler(.cancel)
            return
        }

        // Route user-tapped external links consistently; leave programmatic login redirects alone.
        if isMainFrame && navigationAction.navigationType == .linkActivated && !isPrimaryHost(url.host) {
            openExternalLink(url)
            decisionHandler(.cancel)
            return
        }

        if isMainFrame {
            readOnlyNavigation = navigationAction.request.httpMethod == "GET" &&
                navigationAction.navigationType != .formSubmitted && navigationAction.navigationType != .formResubmitted
        }
        decisionHandler(.allow)
    }
}

extension XWebViewController: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard isCurrentWebView(webView), let url = navigationAction.request.url,
              ExternalLinkRouter.isWebURL(url) else { return nil }
        if isPrimaryHost(url.host) {
            webView.load(URLRequest(url: url))
        } else if navigationAction.navigationType == .linkActivated,
                  Date().timeIntervalSince(lastVideoTapAt) >= 2.0 {
            // Let explicit target=_blank links follow the user's routing choice. Block scripted popups.
            openExternalLink(url)
        }
        return nil
    }
}

extension XWebViewController: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // Reject messages from other pages, frames, engines, and now-inactive accounts.
        guard message.name == "nx", let source = message.webView, isCurrentWebView(source),
              message.frameInfo.isMainFrame,
              ExternalLinkRouter.isXHost(message.frameInfo.request.url?.host),
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else {
            return
        }

        guard let document = body["documentID"] as? String, let route = body["routeSeq"] as? Int else { return }
        if type == "documentStarted" {
            exploreTitleTask?.cancel()
            docID = document
            routeNumber = route
            isToolbarHidden = false
            invalidateMedia()
            return
        }
        guard docID == nil || docID == document, route >= routeNumber else { return }
        docID = document
        if route != routeNumber {
            exploreTitleTask?.cancel()
            routeNumber = route
            isToolbarHidden = false
            departure = nil
            pageTrace = nil
            tracePage(source).record(.navigation)
            interruptedURL = nil
            loadErrorMessage = nil
            checkPageOutcome(in: source)
            lastPosition = nil
            invalidateMedia()
            scheduleBlankScreenCheck(for: source)
        }
        switch type {
        case "webFailure":
            guard NXDiagnostics.shared.enabled, let status = body["status"] as? Int,
                  status == 0 || (400...599).contains(status) else { return }
            let stage: NXDiagnostics.Step = body["document"] as? Bool == true ? .webRequest : .webAPI
            tracePage(source).record(stage, .failure, http: status)
        case "webServiceError":
            guard NXDiagnostics.shared.enabled else { return }
            tracePage(source).record(.service, .failure, serviceCode: body["code"] as? Int)
        case "webDecode":
            guard NXDiagnostics.shared.enabled else { return }
            tracePage(source).record(.webDecode, .warning)
        case "readingTiming":
            guard body["generation"] as? Int == NXTimings.shared.generation,
                  let name = body["metric"] as? String, ["card", "detail"].contains(name),
                  let failed = body["failed"] as? Bool else { return }
            NXTimings.shared.recordReading(name == "card" ? .card : .detail, body["elapsed"] as? Double, failed: failed)
        case "readingRestore":
            guard let matched = body["matched"] as? Bool else { return }
            if body["generation"] as? Int == NXTimings.shared.generation, let ms = body["elapsed"] as? Double {
                NXTimings.shared.recordReading(.restore, ms, failed: !matched)
            }
            guard NXDiagnostics.shared.enabled else { return }
            tracePage(source).record(matched ? .positionRestored : .positionLost, matched ? .success : .warning)
        case "textIssue":
            guard NXDiagnostics.shared.enabled, let invalid = body["invalid"] as? Bool else { return }
            tracePage(source).record(invalid ? .invalidText : .replacement, .warning)
        case "draftState":
            pageHasDraft = body["active"] as? Bool ?? true
        case "scanSamples":
            if body["generation"] as? Int == NXTimings.shared.generation, let values = body["values"] as? [Double] {
                NXTimings.shared.recordScans(values)
            }
        case "videoIntent":
            videoMatchTrace = NXDiagnostics.shared.start(.video)
            videoMatchTrace?.record(.lookup)
            mediaGeneration = UUID()
            inlinePlaybackOffer = nil
            videoTapUptime = NXTimings.shared.enabled ? ProcessInfo.processInfo.systemUptime : nil
            videoIntent = body["id"] as? Int
        case "videoTimeout":
            guard let id = body["id"] as? Int, videoIntent == id else { return }
            videoIntent = nil
            videoTapUptime = nil
            let reason: NXDiagnostics.Step
            switch body["reason"] as? String {
            case "missing": reason = .missingMetadata
            case "conflict": reason = .mediaConflict
            case "multiple": reason = .multipleClips
            case "stream": reason = .noStream
            default: reason = .noMedia
            }
            videoMatchTrace?.record(reason, .failure)
            if body["inline"] as? Bool == true { videoMatchTrace?.record(.inline) }
            videoMatchTrace = nil
            NXTimings.shared.recordTimeout(.lookup)
            if body["inline"] as? Bool == true { inlinePlaybackOffer = id }
            else { showToast("这段视频还未就绪，请稍后再点", systemImage: "clock") }
        case "spaNavigation":
            if let urlStr = body["url"] as? String, let url = isValidHTTPURL(urlStr) {
                let title = (body["title"] as? String) ?? urlStr
                let subtitle = (body["subtitle"] as? String) ?? ""
                let meta = parseHistoryCardMeta(from: body)
                syncActiveTab(for: url)
                settings.recordVisit(url: url, title: title, subtitle: subtitle, meta: meta, accountID: webViewAccountID, enrichmentOnly: body["enrichmentOnly"] as? Bool == true)
            }

        case "copyPost":
            guard let url = body["url"] as? String, let clean = NXSavedLink.clean(url, postOnly: true) else { return }
            UIPasteboard.general.string = clean
            showToast("已复制帖子链接")
        case "later":
            guard let url = body["url"] as? String, let clean = NXSavedLink.clean(url, postOnly: true) else { return }
            settings.toggleLater(clean, title: body["title"] as? String ?? "帖子")
            showToast(settings.shelf.later.contains(where: { $0.address == clean }) ? "已加入稍后看" : "已从稍后看移除")
        case "listAnchor":
            guard settings.enhancements.recordHomeSnapshots, settings.reader.rememberPosition,
                  let epoch = body["epoch"] as? Int, epoch == settings.homeEpoch,
                  let lane = body["lane"] as? String, lane.hasPrefix("list/"), isReadingLane(lane),
                  let id = body["id"] as? String, !id.isEmpty, id.utf8.count <= 24, id.allSatisfy({ $0.isNumber }),
                  let offset = body["offset"] as? Int, (-4000...4000).contains(offset) else { return }
            settings.rememberSpot(NXReadingSpot(post: id, offset: offset), lane: lane)
        case "homeAnchor":
            guard settings.enhancements.recordHomeSnapshots,
                  let epoch = body["epoch"] as? Int, epoch == settings.homeEpoch,
                  let lane = body["lane"] as? String, lane == homeLane, lane != "unknown",
                  let id = body["id"] as? String, !id.isEmpty, id.utf8.count <= 24, id.allSatisfy({ $0.isNumber }),
                  let offset = body["offset"] as? Int, (-4000...4000).contains(offset) else { return }
            guard settings.reader.rememberPosition else { return }
            lastPosition = ReadingPosition(id: id, offset: offset, lane: lane, epoch: epoch)
            settings.rememberSpot(NXReadingSpot(post: id, offset: offset), lane: lane)

        case "homeLane", "homeFeedLoaded":
            receiveHome(body)

        case "loggedInHandle":
            if let handle = body["handle"] as? String, !handle.isEmpty {
                loggedInHandle = handle
                syncActiveTab(for: currentURL)
            }

        case "openImages":
            if let urls = body["urls"] as? [String] {
                let validURLs = urls.compactMap { isValidHTTPURL($0) }
                guard !validURLs.isEmpty else { return }
                let idx = (body["index"] as? Int) ?? 0
                activeImageRequest = ImageViewerRequest(urls: validURLs, initialIndex: idx)
            }

        case "videoTapGuard":
            lastVideoTapAt = Date()

        case "detailExternalLink":
            if let urlStr = body["url"] as? String, let url = isValidHTTPURL(urlStr) {
                let title = (body["title"] as? String) ?? "跳转网页"
                if detailExternalLink?.url != url {
                    detailExternalLink = ExternalBrowserRequest(url: url, title: title)
                }
            } else {
                detailExternalLink = nil
            }

        case "prewarmVideo":
            if let urlStr = body["url"] as? String {
                prewarmVideo(urlString: urlStr, referer: body["referer"] as? String,
                             source: body["source"] as? String == "touch" ? .touch : .viewport)
            }

        case "playVideo":
            guard let intent = body["intentID"] as? Int, videoIntent == intent else { return }
            videoIntent = nil
            if let url = body["url"] as? String, isValidHTTPURL(url) != nil {
                videoMatchTrace?.record(.lookup, .success)
            } else {
                videoMatchTrace?.record(.noMedia, .failure)
            }
            let trace = videoMatchTrace
            videoMatchTrace = nil
            let tapUptime = videoTapUptime
            videoTapUptime = nil
            if let ms = body["lookupMS"] as? Double { NXTimings.shared.record(.lookup, ms) }
            toast = nil
            lastVideoTapAt = Date()
            if let urlStr = body["url"] as? String {
                let fallbacks = (body["fallbackUrls"] as? [String]) ?? []
                let qualityOpts = parseQualityOptions(from: body["qualityOptions"])
                let downloadURL = body["downloadUrl"] as? String
                let startTime = (body["startTime"] as? Double) ?? ((body["startTime"] as? NSNumber)?.doubleValue ?? 0)
                let referer = body["referer"] as? String
                let title = (body["title"] as? String) ?? "视频播放"
                let author = (body["author"] as? String) ?? ""
                var playback: (NXPlaybackMark, Double)?
                if let tweetURLStr = body["tweetUrl"] as? String, let tweetURL = isValidHTTPURL(tweetURLStr) {
                    let historyTitle = author.isEmpty ? title : author
                    let historySub = author.isEmpty ? "" : title
                    var meta = parseHistoryCardMeta(from: body, fallbackVideoURL: urlStr)
                    let identity = NXClip.identity(stream: urlStr, hint: body["mediaID"] as? String ?? "")
                    let poster = meta.mediaThumbURLs.first ?? ""
                    let cover = URL(string: poster)?.host?.hasSuffix(".twimg.com") == true ? poster : NXClip.safeURL(poster)
                    if let photos = body["attachedPhotos"] as? [String] {
                        meta.mediaThumbURLs += photos.prefix(20).filter { HistoryItem.isPhoto($0) }
                    }
                    meta.selection = NXClip(id: identity, stream: NXClip.safeURL(urlStr),
                        download: NXClip.safeURL(downloadURL ?? urlStr), poster: cover,
                        duration: Double(meta.videoDurationSeconds),
                        qualityOptions: VideoSaveChoice.replayOptions(qualityOpts, for: identity))
                    settings.recordVisit(url: tweetURL, title: historyTitle, subtitle: historySub, kind: .video, meta: meta, accountID: webViewAccountID)
                    playback = settings.playbackMark(post: tweetURLStr, clipID: identity)
                }
                launchNativeVideo(
                    urlString: urlStr,
                    tapUptime: tapUptime,
                    trace: trace,
                    fallbackURLStrings: fallbacks,
                    qualityOptions: qualityOpts,
                    downloadURLString: downloadURL,
                    startTime: (playback?.1 ?? 0) > 0 ? (playback?.1 ?? 0) : startTime,
                    mark: playback?.0,
                    referer: referer,
                    title: title
                )
            }

        case "saveVideo":
            guard isOnTweetDetailPage, albumPrompt == nil else { return }
            if let urlStr = body["url"] as? String, let videoURL = isValidHTTPURL(urlStr) {
                let fallbacks = ((body["fallbackUrls"] as? [String]) ?? [])
                    .compactMap { isValidHTTPURL($0) }
                    .filter { $0 != videoURL }
                let host = videoURL.host?.lowercased() ?? ""
                let isTwimg = host == "video.twimg.com" || host.hasSuffix(".twimg.com")
                let req = VideoPlaybackRequest(
                    url: videoURL,
                    fallbackURLs: fallbacks,
                    referer: isTwimg ? "https://x.com/" : (body["referer"] as? String),
                    title: (body["title"] as? String) ?? "视频",
                    userAgent: resolvedUserAgent ?? webView?.customUserAgent,
                    cookieHeader: nil
                )
                albumPrompt = AlbumPrompt((request: req, generation: mediaGeneration),
                    target: .album, subject: "所选动图", settings: settings)
            }

        case "openExternalVideo":
            if let urlStr = body["url"] as? String, let url = isValidHTTPURL(urlStr) {
                let title = (body["title"] as? String) ?? "外链视频"
                openExternalLink(url, title: title)
            }

        case "videoRedirectBlocked":
            showToast("已拦截视频跳转网页", systemImage: "shield.checkmark.fill")

        case "translate":
            if let text = body["text"] as? String, !text.isEmpty {
                activeTranslationRequest = TranslationRequest(originalText: text)
            }

        case "loadExploreTitles":
            loadExploreTitles(body, source: source)

        case "translateInline":
            if let reqId = body["requestId"] as? String,
               let text = body["text"] as? String,
               !text.isEmpty {
                if body["automatic"] as? Bool == true {
                    guard !AITranslationService.isCoolingDown(settings.translation.provider),
                          isOnHomeTimeline, text.count <= 4000, body["language"] as? String == settings.reader.autoLanguage,
                          inlineTranslationTasks.count < 2, settings.allowAutomaticTranslation() else {
                        source.callAsyncJavaScript("window.__nxSkipAutomatic?.(id)", arguments: ["id":reqId],
                                                   in: nil, in: .page, completionHandler: nil)
                        return
                    }
                }
                handleInlineTranslation(requestId: reqId, text: text, source: source)
            }

        case "cancelInlineTranslation":
            if let reqId = body["requestId"] as? String {
                inlineTranslationTasks.removeValue(forKey: reqId)?.cancel()
            }

        case "copyText":
            if let text = body["text"] as? String, !text.isEmpty {
                UIPasteboard.general.string = text
                showToast("已复制译文", systemImage: "doc.on.doc.fill")
            }

        case "saveImages":
            if let urls = body["urls"] as? [String] {
                let validURLs = urls.filter { isValidHTTPURL($0) != nil }
                guard !validURLs.isEmpty else { return }
                let generation = settings.accountSessionGeneration
                let settings = self.settings
                Task { @MainActor [weak self] in
                    guard generation == settings.accountSessionGeneration else { return }
                    let result = await MediaSaver.saveImages(urlStrings: validURLs, settings: settings)
                    guard generation == settings.accountSessionGeneration else { return }
                    self?.showToast(result.message, systemImage: result.success ? "photo.badge.checkmark" : "exclamationmark.triangle.fill", isError: !result.success)
                }
            }

        case "toast":
            if let text = body["text"] as? String {
                let isError = (body["isError"] as? Bool) ?? false
                showToast(text, systemImage: isError ? "exclamationmark.circle.fill" : "info.circle.fill", isError: isError)
            }

        default:
            break
        }
    }
}

/// Prevents retain cycle between WKUserContentController and message handler delegate.
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}
