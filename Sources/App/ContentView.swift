import SwiftUI
import UIKit

struct ContentView: View {
    @ObservedObject var settings: AppSettingsStore
    @StateObject private var webController: XWebViewController
    @ObservedObject private var transferManager = TransferManager.shared
    let fallbackReason: String?
    let onReturnToNative: (() -> Void)?

    @State private var showSettings: Bool = false
    @State private var pendingDetailAction: (XWebViewController.DetailMedia, String)?
    @State private var showLibrary = false
    @State private var showHistory: Bool = false
    @State private var historyInitialFilter: HistoryItemKind? = nil
    @State private var showRefreshSnapshot: Bool = false
    @State private var snapshotsAfterSettings = false
    @State private var showTransferHistory: Bool = false
    @State private var googleDriveAfterTransfers: Bool = false
    @State private var showGoogleDriveSettings: Bool = false
    @State private var showTabBarEditor: Bool = false
    @State private var isDockExpanded: Bool = false
    @State private var hasClipboardWebURL: Bool = false
    @State private var clipboardPasteError = false
    @State private var clipboardDetectionTask: Task<Void, Never>?

    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.scenePhase) private var scenePhase

    init(
        settings: AppSettingsStore,
        initialURL: URL? = nil,
        fallbackReason: String? = nil,
        onReturnToNative: (() -> Void)? = nil
    ) {
        self.settings = settings
        self.fallbackReason = fallbackReason
        self.onReturnToNative = onReturnToNative
        _webController = StateObject(wrappedValue: XWebViewController(settings: settings, initialURL: initialURL))
    }

    private var accentColor: Color {
        settings.enhancements.themeAccent.color
    }

    private var onAccentColor: Color {
        settings.enhancements.themeAccent == .monochrome ? Color(.systemBackground) : .white
    }

    private func requestReturnToNative() {
        guard let onReturnToNative else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        webController.leavePage {
            onReturnToNative()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if onReturnToNative != nil {
                temporaryFallbackHeader
            }
            webEngineBody
        }
        .overlay(alignment: .top) {
            if settings.enhancements.enableClipboardDetection && hasClipboardWebURL &&
                webController.loadErrorMessage == nil &&
                webController.refreshRecoveryBanner == nil && webController.toast == nil {
                clipboardLinkBanner
            }
        }
        .alert("剪贴板内容不是有效网页链接", isPresented: $clipboardPasteError) {
            Button("确定", role: .cancel) {}
        }
        .alert(item: $webController.departure) { pending in
            Alert(title: Text("离开当前页面？"), message: Text("检测到未完成的输入，继续操作可能丢失内容。"),
                  primaryButton: .destructive(Text("继续离开"), action: pending.perform),
                  secondaryButton: .cancel(Text("保留输入")))
        }
        .sheet(item: $webController.reviewSource) { source in
            NXReviewView(source:source,settings:settings)
        }
        .sheet(item: $webController.detailMedia, onDismiss: runPendingDetailAction) { selection in
            NXDetailMediaPicker(selection: selection, settings: settings) { token in
                pendingDetailAction = (selection, token)
                webController.detailMedia = nil
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(item: $webController.driveSelection) { selection in
            NXDrivePicker(selection: selection, settings: settings) { prompt in
                webController.saveSelection(selection, confirmed: prompt)
            }
            .presentationDetents([.medium, .large])
        }
        .videoSaveConfirmation($webController.albumPrompt, confirm: webController.confirmAlbumSave)
        .alert("暂未确认这段视频", isPresented: Binding(
            get: { webController.inlinePlaybackOffer != nil },
            set: { if !$0 { webController.inlinePlaybackOffer = nil } }
        ), presenting: webController.inlinePlaybackOffer) { id in
            Button("在网页内播放") { webController.playInline(id) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("可在当前页面播放，或稍后重新点选这段视频。")
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            if snapshotsAfterSettings {
                snapshotsAfterSettings = false
                showRefreshSnapshot = true
            }
        }) {
            SettingsView(
                settings: settings,
                onReloadWebView: { webController.reload() },
                onClearWebCache: { completion in
                    webController.clearWebCacheAndReload(onComplete: completion)
                },
                onSelectHistoryItem: { item in
                    openHistoryItem(item)
                },
                onOpenHomeSnapshots: {
                    snapshotsAfterSettings = true
                },
                onReturnToNative: onReturnToNative
            )
            .nxPresentationCornerRadius(24)
        }
        .sheet(isPresented: $showLibrary) {
            NXLibraryView(settings: settings, browser: webController)
                .presentationDetents([.large])
        }
        .onReceive(NotificationCenter.default.publisher(for: .nxOpenPost)) { note in
            guard let url = note.object as? URL, ExternalLinkRouter.isXHost(url.host) else { return }
            showLibrary = false
            showHistory = false
            snapshotsAfterSettings = false
            showSettings = false
            showRefreshSnapshot = false
            webController.load(url: url)
        }
        .sheet(isPresented: $showHistory) {
            HistoryView(
                settings: settings,
                showDismissButton: true,
                initialFilter: historyInitialFilter
            ) { item in
                openHistoryItem(item)
            }
            .onAppear {
                webController.syncCurrentPageToHistory()
            }
            .nxPresentationCornerRadius(24)
        }
        .sheet(isPresented: $showRefreshSnapshot) {
            WebRefreshSnapshotSheetView(
                webController: webController,
                settings: settings,
                accentColor: accentColor,
                onSelectItem: { item in
                    if let url = URL(string: item.url), NXSavedLink.clean(item.url, postOnly: true) != nil {
                        settings.recordVisit(url: url, title: "", snapshot: item)
                    }
                    openHistoryItem(item)
                }
            )
            .presentationDetents([.large, .medium])
            .nxPresentationCornerRadius(24)
        }
        .sheet(isPresented: $showGoogleDriveSettings) {
            GoogleDriveSettingsView(settings: settings, showDismissButton: true)
                .nxPresentationCornerRadius(24)
        }
        .sheet(isPresented: $showTransferHistory, onDismiss: {
            if googleDriveAfterTransfers {
                googleDriveAfterTransfers = false
                showGoogleDriveSettings = true
            }
        }) {
            TransferHistoryView(
                settings: settings,
                showDismissButton: true,
                onNeedGoogleDriveBinding: {
                    googleDriveAfterTransfers = true
                    showTransferHistory = false
                }
            )
            .nxPresentationCornerRadius(24)
        }
        .sheet(isPresented: $showTabBarEditor) {
            NavigationStack {
                TabBarCustomizationView(settings: settings)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("完成") { showTabBarEditor = false }
                                .fontWeight(.semibold)
                        }
                    }
            }
            .nxPresentationCornerRadius(24)
        }
        .onOpenURL { url in
            handleIncomingDeepLink(url)
        }
        .nxOnChange(of: settings.activeAccountID) { _, _ in
            pendingDetailAction = nil
            showLibrary = false
            webController.resetForAccountSwitch()
        }
        .onAppear { detectClipboardURLPrivately() }
        .onDisappear {
            clipboardDetectionTask?.cancel()
            clipboardDetectionTask = nil
        }
        .nxOnChange(of: settings.enhancements.enableClipboardDetection) { _, enabled in
            if !enabled {
                clipboardDetectionTask?.cancel()
                clipboardDetectionTask = nil
                hasClipboardWebURL = false
            }
        }
        .nxOnChange(of: scenePhase) { _, phase in
            if phase == .active {
                detectClipboardURLPrivately()
            } else if phase == .background || phase == .inactive {
                clipboardDetectionTask?.cancel()
                clipboardDetectionTask = nil
                hasClipboardWebURL = false
                webController.archiveCurrentHomeFeedIfNeeded()
                settings.flushPendingHistorySave()
                transferManager.persistNow()
            }
        }
    }

    // Present the full-screen player only after the detail sheet has actually closed.
    private func runPendingDetailAction() {
        guard let (selection, token) = pendingDetailAction else { return }
        pendingDetailAction = nil
        webController.performDetailMedia(selection, token: token)
    }

    private func sidebarLink(_ link: NXSavedLink) -> some View {
        Button {
            if let url = URL(string: link.address) { webController.load(url: url) }
        } label: { Label(link.title,systemImage:link.icon).lineLimit(2) }
    }

    private var temporaryFallbackHeader: some View {
        let trimmedReason = fallbackReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return HStack(spacing: 10) {
            Image(systemName: "safari.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(trimmedReason.isEmpty ? accentColor : .orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(trimmedReason.isEmpty ? "网页模式（临时）" : "临时网页兜底")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if !trimmedReason.isEmpty {
                    Text(trimmedReason)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            Button {
                requestReturnToNative()
            } label: {
                Label("返回原生", systemImage: "rectangle.stack")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(accentColor, in: Capsule())
                    .foregroundStyle(onAccentColor)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("webFallback.returnToNative")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var webEngineBody: some View {
        ZStack {
            // Full-bleed edge-to-edge X canvas
            HStack(spacing: 0) {
                if settings.reader.iPadSidebar && widthClass == .regular && UIDevice.current.userInterfaceIdiom == .pad {
                    List {
                        Section("已固定") {
                            ForEach(settings.shelf.pins) { sidebarLink($0) }
                        }
                        Section("稍后看") {
                            ForEach(settings.shelf.later) { sidebarLink($0) }
                        }
                        Button("媒体中心") { showLibrary = true }
                    }.listStyle(.sidebar).frame(width:260).padding(.bottom,60)
                    Divider()
                }
                XWebView(controller: webController)
                    .id(settings.activeAccountID)
                    .ignoresSafeArea(edges: .bottom)
            }

            // Tap-outside scrim when floating dock menu is expanded
            if isDockExpanded {
                Color.black.opacity(0.18)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                            isDockExpanded = false
                        }
                    }
                    .transition(.opacity)
            }

            // Top overlay: non-shifting 2pt hairline progress bar, Dynamic-Island toast, clipboard/recovery cards
            VStack(spacing: 8) {
                if let transfer = transferManager.primaryActiveBanner(for: settings.activeAccountID) {
                    HStack(spacing: 10) {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            showTransferHistory = true
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(accentColor)

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(transfer.itemSummary != nil ? "\(transfer.stageLabel) · \(transfer.itemSummary!)" : transfer.stageLabel)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(Color.primary)
                                            .lineLimit(1)
                                        if let bytes = transfer.bytesSummary {
                                            Text(bytes)
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(Color.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if transfer.progress > 0 {
                                            Text("\(Int(round(transfer.progress * 100)))%")
                                                .font(.caption2.monospacedDigit().weight(.bold))
                                                .foregroundStyle(accentColor)
                                        } else {
                                            Text(transfer.bytesSummary == nil ? "等待中" : "传输中")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(Color.secondary)
                                        }
                                    }
                                    if transfer.progress > 0 {
                                        ProgressView(value: min(1.0, max(0.0, transfer.progress)), total: 1.0)
                                            .tint(accentColor)
                                    } else {
                                        ProgressView()
                                            .progressViewStyle(.linear)
                                            .tint(accentColor)
                                    }
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            if let id = transfer.recordID {
                                if transferManager.activeRecords(for: settings.activeAccountID).contains(where: { $0.id == id }) { transferManager.cancel(recordID: id) }
                            } else {
                                transferManager.cancelAllActive(for: settings.activeAccountID)
                            }
                            webController.showToast("已取消当前传输任务", systemImage: "xmark.circle")
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.body)
                                .foregroundStyle(Color.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                if let toast = webController.toast {
                    HStack(spacing: 8) {
                        Image(systemName: toast.systemImage)
                            .font(.caption.bold())
                            .foregroundStyle(toast.isError ? .red : accentColor)
                        Text(toast.text)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                if let recovery = webController.refreshRecoveryBanner {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        webController.dismissRefreshRecoveryBanner()
                        showRefreshSnapshot = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.uturn.backward.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.orange)
                            Text("已保留刷新前 \(recovery.count) 条内容")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text("找回")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(accentColor, in: Capsule())
                        }
                        .padding(.leading, 12)
                        .padding(.trailing, 8)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                if let errorText = webController.loadErrorMessage {
                    floatingBanner(
                        icon: "wifi.exclamationmark",
                        iconColor: .orange,
                        title: "页面加载异常",
                        subtitle: errorText,
                        actionTitle: "重载"
                    ) {
                        webController.requestManualReload()
                    }
                    if !webController.currentHomeTop15.isEmpty || !settings.homeSnapshots.isEmpty {
                        Button("查看首页快照") { showRefreshSnapshot = true }
                            .buttonStyle(.bordered).background(.regularMaterial, in: Capsule())
                    }
                }

                Spacer()

                // Tweet detail page bottom-right external webpage button (refined iOS frosted capsule)
                if webController.detailExternalLink != nil && !isDockExpanded {
                    HStack {
                        Spacer()
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            webController.openDetailExternalLink()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "safari")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(accentColor)
                                Text("打开网页")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.primary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
                            .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
                        }
                        .padding(.trailing, 14)
                        .padding(.bottom, settings.enhancements.navigationStyle == .floatingCapsule ? 8 : 10)
                    }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }

                // Navigation Chrome: Native Tab Bar (Default) / Floating Glass Capsule / Sleek Bottom Bar
                switch settings.enhancements.navigationStyle {
                case .nativeTabBar:
                    if !webController.isToolbarHidden {
                        nativeTabBarChrome
                    }
                case .floatingCapsule:
                    floatingGlassDock
                case .bottomBar:
                    if !webController.isToolbarHidden {
                        sleekBottomBar
                    }
                }
            }
            .overlay(alignment: .top) {
                if webController.isLoading && webController.estimatedProgress < 1.0 {
                    GeometryReader { geo in
                        Capsule()
                            .fill(accentColor)
                            .frame(width: max(12, geo.size.width * webController.estimatedProgress), height: 2)
                            .animation(.easeOut(duration: 0.18), value: webController.estimatedProgress)
                    }
                    .frame(height: 2)
                    .allowsHitTesting(false)
                }
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: webController.toast)
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: transferManager.primaryActiveBanner(for: settings.activeAccountID))
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: webController.refreshRecoveryBanner)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: webController.isToolbarHidden)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: isDockExpanded)
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: webController.detailExternalLink)
        .fullScreenCover(item: $webController.activeVideoRequest) { req in
            NativeVideoPlayerView(request: req, settings: settings)
        }
        .fullScreenCover(item: $webController.activeImageRequest) { req in
            NativeImageViewerView(request: req, settings: settings)
        }
        .sheet(item: $webController.activeExternalRequest) { req in
            ExternalVideoBrowserView(request: req, settings: settings)
        }
        .sheet(item: $webController.activeTranslationRequest) { req in
            TranslationSheetView(request: req, settings: settings)
                .presentationDetents([.medium, .large])
                .nxPresentationCornerRadius(24)
        }
    }

    private func openHistoryItem(_ item: HistoryItem) {
        guard let url = URL(string: item.url) else { return }
        routeIncomingWebURL(url, title: item.title)
    }

    private var visibleCustomTabs: [XTabRoute] {
        let items = settings.enhancements.customTabBarItems
        return items.isEmpty ? XTabRoute.defaultBarItems : items
    }

    private var quickRecoveryMenuTitle: String {
        if let latest = settings.homeSnapshots.first {
            return "首页快照 · 刷新前 \(latest.items.count) 条"
        }
        if !webController.currentHomeTop15.isEmpty {
            return "首页快照 · 当前前 \(webController.currentHomeTop15.count) 条"
        }
        return "首页快照"
    }

    private func openRefreshRecovery() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        webController.dismissRefreshRecoveryBanner()
        webController.syncCurrentPageToHistory()
        showRefreshSnapshot = true
    }

    private func switchAccount(_ account: AccountProfile) {
        guard account.id != settings.activeAccountID else { return }
        webController.leavePage { [weak controller = webController, settings] in
            guard settings.accounts.contains(where: { $0.id == account.id }) else { return }
            settings.switchAccount(to: account.id)
            controller?.showToast("已切换至「\(account.name)」", systemImage: "person.crop.circle.fill")
        }
    }

    private func handleTabTap(_ tab: XTabRoute) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        switch tab {
        case .library: showLibrary = true
        case .history:
            historyInitialFilter = nil
            showHistory = true
        case .settings:
            showSettings = true
        default:
            webController.navigateTab(tab)
        }
    }

    private var nativeTabBarChrome: some View {
        let showLabels = settings.enhancements.showTabBarLabels
        return VStack(spacing: 0) {
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(height: 0.33)

            HStack(spacing: 0) {
                ForEach(visibleCustomTabs) { tab in
                    let isSelected = !tab.isNativeSheet && webController.activeTab == tab
                    Button {
                        handleTabTap(tab)
                    } label: {
                        VStack(spacing: showLabels ? 2 : 0) {
                            Image(systemName: isSelected ? tab.activeIcon : tab.icon)
                                .font(.system(size: showLabels ? 21 : 22, weight: isSelected ? .medium : .regular))
                                .frame(height: 24)
                            if showLabels {
                                Text(tab.title)
                                    .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                            }
                        }
                        .foregroundStyle(isSelected ? accentColor : Color.secondary.opacity(0.85))
                        .frame(maxWidth: .infinity)
                        .frame(height: 49)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tab.title)
                }

                Menu {
                    if onReturnToNative != nil {
                        Button { requestReturnToNative() } label: {
                            Label("返回原生模式", systemImage: "rectangle.stack")
                        }
                        Divider()
                    }
                    Button { showLibrary = true } label: {
                        Label("媒体中心与稍后看", systemImage: "square.grid.2x2")
                    }
                    if let clean = NXSavedLink.clean(webController.currentURL.absoluteString) {
                        Button {
                            settings.pin(NXSavedLink(title: webController.pageTitle, address: clean, icon: "pin"))
                            webController.showToast("已固定，可在媒体中心编辑")
                        } label: { Label("固定当前页面", systemImage: "pin") }
                    }
                    ForEach(Array(settings.shelf.pins.prefix(5))) { pin in
                        Button {
                            if let url = URL(string: pin.address) { webController.load(url: url) }
                        } label: { Label(pin.title, systemImage: pin.icon) }
                    }
                    if webController.isOnTweetDetailPage { detailActions }
                    Button {
                        showTransferHistory = true
                    } label: {
                        let active = transferManager.activeRecords(for: settings.activeAccountID).count
                        Label(
                            active > 0 ? "下载与传输记录（\(active) 项进行中）" : "下载与传输记录",
                            systemImage: "arrow.down.circle"
                        )
                    }
                    Button {
                        openRefreshRecovery()
                    } label: {
                        Label(quickRecoveryMenuTitle, systemImage: "arrow.uturn.backward.circle")
                    }
                    if webController.canGoBack {
                        Button {
                            webController.goBack()
                        } label: {
                            Label("返回上一页", systemImage: "chevron.backward")
                        }
                    }
                    Button {
                        webController.reload()
                    } label: {
                        Label("刷新页面", systemImage: "arrow.clockwise")
                    }
                    Menu {
                        ForEach(settings.accounts) { account in
                            Button {
                                switchAccount(account)
                            } label: {
                                if account.id == settings.activeAccountID {
                                    Label(account.name, systemImage: "checkmark")
                                } else {
                                    Text(account.name)
                                }
                            }
                        }
                    } label: {
                        Label("切换账号 · \(settings.activeAccount.name)", systemImage: "person.2")
                    }
                    Button {
                        settings.enhancements.useNativeVideoPlayer.toggle()
                        let enabled = settings.enhancements.useNativeVideoPlayer
                        webController.showToast(
                            enabled ? "已开启：点击视频默认原生播放" : "已关闭：点击视频使用网页内联播放",
                            systemImage: enabled ? "play.rectangle.fill" : "play.rectangle"
                        )
                    } label: {
                        Label(
                            settings.enhancements.useNativeVideoPlayer ? "默认原生播放：开" : "默认原生播放：关",
                            systemImage: settings.enhancements.useNativeVideoPlayer ? "checkmark.circle.fill" : "play.rectangle"
                        )
                    }
                    Menu {
                        ForEach(VideoQualityPreference.allCases) { quality in
                            Button {
                                settings.enhancements.videoQuality = quality
                                webController.showToast("已切换画质偏好：\(quality.shortLabel)", systemImage: "sparkles.tv.fill")
                            } label: {
                                if settings.enhancements.videoQuality == quality {
                                    Label(quality.shortLabel, systemImage: "checkmark")
                                } else {
                                    Text(quality.shortLabel)
                                }
                            }
                        }
                    } label: {
                        Label("视频画质 · \(settings.enhancements.videoQuality.shortLabel)", systemImage: "sparkles.tv")
                    }
                    Button {
                        historyInitialFilter = nil
                        showHistory = true
                    } label: {
                        Label("浏览历史", systemImage: "clock")
                    }
                    Button {
                        showTabBarEditor = true
                    } label: {
                        Label("自定义底栏", systemImage: "rectangle.bottomhalf.inset.filled")
                    }
                    Button {
                        showSettings = true
                    } label: {
                        Label("NX 设置", systemImage: "slider.horizontal.3")
                    }
                } label: {
                    VStack(spacing: showLabels ? 2 : 0) {
                        Image(systemName: "ellipsis")
                            .font(.system(size: showLabels ? 20 : 21, weight: .regular))
                            .frame(height: 24)
                        if showLabels {
                            Text("更多")
                                .font(.system(size: 10, weight: .regular))
                        }
                    }
                    .foregroundStyle(Color.secondary.opacity(0.85))
                    .frame(maxWidth: .infinity)
                    .frame(height: 49)
                    .contentShape(Rectangle())
                    .accessibilityLabel("更多")
                }
            }
        }
        .background(.bar, ignoresSafeAreaEdges: .bottom)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    @ViewBuilder private var detailActions: some View {
        Button {
            isDockExpanded = false
            webController.showDetailMedia()
        } label: {
            Label("本帖媒体", systemImage: "photo.on.rectangle")
        }
        Button {
            isDockExpanded = false
            webController.saveDetailPageVideoToGoogleDrive { showGoogleDriveSettings = true }
        } label: {
            Label(settings.isGoogleDriveConnected ? "保存视频到 Google Drive" : "保存视频到 Google Drive（去绑定）",
                  systemImage: "icloud.and.arrow.up")
        }
        Button {
            isDockExpanded = false
            webController.reviewPage()
        } label: {
            Label("摘录翻译与总结", systemImage: "text.quote")
        }
    }

    private var floatingGlassDock: some View {
        HStack {
            Spacer()
            VStack(alignment: .trailing, spacing: 10) {
                if isDockExpanded {
                    VStack(spacing: 4) {
                        if onReturnToNative != nil {
                            dockMenuRow(title: "返回原生模式", icon: "rectangle.stack") {
                                requestReturnToNative()
                            }
                        }
                        Button {
                            isDockExpanded = false
                            openRefreshRecovery()
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "arrow.uturn.backward.circle.fill")
                                    .font(.caption.weight(.bold))
                                Text(quickRecoveryMenuTitle)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.bold))
                                    .opacity(0.85)
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(accentColor, in: Capsule())
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 4)
                        .padding(.bottom, 2)

                        dockMenuRow(title: "媒体中心与稍后看", icon: "square.grid.2x2") { showLibrary = true }
                        if webController.isOnTweetDetailPage {
                            Menu {
                                detailActions
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "ellipsis.circle").foregroundStyle(accentColor).frame(width: 20)
                                    Text("本帖操作").font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 14).padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                        }
                        dockMenuRow(
                            title: transferManager.activeRecords(for: settings.activeAccountID).isEmpty
                                ? "下载与传输记录"
                                : "下载与传输记录（\(transferManager.activeRecords(for: settings.activeAccountID).count)）",
                            icon: "arrow.down.circle"
                        ) {
                            showTransferHistory = true
                        }
                        if webController.canGoBack {
                            dockMenuRow(title: "返回上一页", icon: "chevron.backward") {
                                webController.goBack()
                            }
                        }
                        dockMenuRow(title: "回到首页", icon: "house") {
                            webController.goHome()
                        }
                        dockMenuRow(title: "刷新页面", icon: "arrow.clockwise") {
                            webController.reload()
                        }
                        Menu {
                            ForEach(settings.accounts) { account in
                                Button {
                                    isDockExpanded = false
                                    switchAccount(account)
                                } label: {
                                    if account.id == settings.activeAccountID {
                                        Label(account.name, systemImage: "checkmark")
                                    } else {
                                        Text(account.name)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "person.2")
                                    .font(.subheadline)
                                    .frame(width: 20)
                                Text("切换账号 · \(settings.activeAccount.name)")
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        dockMenuRow(
                            title: settings.enhancements.useNativeVideoPlayer ? "默认原生播放：开" : "默认原生播放：关",
                            icon: settings.enhancements.useNativeVideoPlayer ? "checkmark.circle.fill" : "play.rectangle"
                        ) {
                            settings.enhancements.useNativeVideoPlayer.toggle()
                            let enabled = settings.enhancements.useNativeVideoPlayer
                            webController.showToast(
                                enabled ? "已开启：点击视频默认原生播放" : "已关闭：点击视频使用网页内联播放",
                                systemImage: enabled ? "play.rectangle.fill" : "play.rectangle"
                            )
                        }
                        dockMenuRow(title: "浏览历史", icon: "clock") {
                            historyInitialFilter = nil
                            showHistory = true
                        }
                        dockMenuRow(title: "NX 设置", icon: "slider.horizontal.3") {
                            showSettings = true
                        }
                    }
                    .frame(width: 214)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
                    .transition(.scale(scale: 0.88, anchor: .bottomTrailing).combined(with: .opacity))
                }

                // Compact translucent floating trigger tucked cleanly above X's bottom tab bar
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                        isDockExpanded.toggle()
                    }
                } label: {
                    Image(systemName: isDockExpanded ? "xmark" : "slider.horizontal.3")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isDockExpanded ? .white : accentColor)
                        .frame(width: 44, height: 44)
                        .background {
                            if isDockExpanded {
                                Circle().fill(accentColor)
                            } else {
                                Circle().fill(.ultraThinMaterial)
                            }
                        }
                        .overlay(
                            Circle()
                                .strokeBorder(Color.primary.opacity(isDockExpanded ? 0 : 0.14), lineWidth: 0.5)
                        )
                        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                }
                .opacity(!isDockExpanded && webController.isToolbarHidden ? 0.38 : 1.0)
            }
            .padding(.trailing, 14)
            .padding(.bottom, 64)
        }
    }

    private func dockMenuRow(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            isDockExpanded = false
            action()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.subheadline)
                    .foregroundStyle(accentColor)
                    .frame(width: 20)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
    }

    private var sleekBottomBar: some View {
        HStack(spacing: 0) {
            if onReturnToNative != nil {
                barIconButton("rectangle.stack") {
                    requestReturnToNative()
                }
            }
            barIconButton("chevron.backward", disabled: !webController.canGoBack) {
                webController.goBack()
            }
            barIconButton("house") {
                webController.goHome()
            }
            barIconButton("arrow.clockwise") {
                webController.reload()
            }
            barIconButton("clock") {
                historyInitialFilter = nil
                showHistory = true
            }
            if webController.isOnTweetDetailPage {
                Menu {
                    detailActions
                    Divider()
                    Button { showSettings = true } label: {
                        Label("NX 设置", systemImage: "slider.horizontal.3")
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .foregroundStyle(.primary).contentShape(Rectangle())
                }
                .accessibilityLabel("更多")
            } else {
                barIconButton("slider.horizontal.3") { showSettings = true }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func barIconButton(_ systemName: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        }
        .disabled(disabled)
        .foregroundStyle(disabled ? Color.secondary.opacity(0.4) : Color.primary)
    }

    private func floatingBanner(
        icon: String,
        iconColor: Color,
        title: String,
        subtitle: String,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.subheadline.bold())
                .foregroundStyle(iconColor)
                .frame(width: 28, height: 28)
                .background(iconColor.opacity(0.14), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.bold())
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button(actionTitle, action: action)
                .font(.caption.bold())
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .padding(.horizontal, 14)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private var clipboardLinkBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "link")
                .font(.caption.bold())
                .foregroundStyle(accentColor)
                .frame(width: 26, height: 26)
                .background(accentColor.opacity(0.14), in: Circle())
                .accessibilityHidden(true)

            Text("剪贴板有网页链接")
                .font(.caption.weight(.semibold))

            Spacer()

            PasteButton(payloadType: String.self, onPaste: handlePastedStrings)
                .labelStyle(.titleOnly)
                .buttonBorderShape(.capsule)
                .controlSize(.small)

            Button {
                clipboardDetectionTask?.cancel()
                clipboardDetectionTask = nil
                withAnimation { hasClipboardWebURL = false }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 40, minHeight: 40)
            }
            .accessibilityLabel("关闭剪贴板提示")
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
        .padding(.horizontal, 14)
        // Keep the web header's back and account buttons reachable.
        .padding(.top, 56)
        .task {
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            guard !Task.isCancelled, !UIAccessibility.isVoiceOverRunning,
                  !UIAccessibility.isSwitchControlRunning else { return }
            withAnimation { hasClipboardWebURL = false }
        }
        .transition(.opacity)
    }

    private func handleIncomingDeepLink(_ url: URL) {
        guard let targetURL = NXDeepLink.resolve(url) else { return }
        routeIncomingWebURL(targetURL)
    }

    private func routeIncomingWebURL(_ url: URL, title: String = "") {
        guard ExternalLinkRouter.isWebURL(url) else { return }
        if ExternalLinkRouter.isXHost(url.host) {
            webController.load(url: url)
        } else {
            webController.openExternalLink(url, title: title)
        }
    }

    private func detectClipboardURLPrivately() {
        guard ClipboardLaunchGate.shared.beginLaunchCheck(
            enabled: settings.enhancements.enableClipboardDetection,
            isActive: scenePhase == .active
        ) else { return }
        let changeCount = UIPasteboard.general.changeCount
        clipboardDetectionTask = Task { @MainActor in
            let patterns = try? await UIPasteboard.general.detectedPatterns(for: [\.probableWebURL])
            guard !Task.isCancelled,
                  settings.enhancements.enableClipboardDetection,
                  scenePhase == .active,
                  UIPasteboard.general.changeCount == changeCount else { return }
            hasClipboardWebURL = patterns?.contains(\.probableWebURL) ?? false
        }
    }

    private func handlePastedStrings(_ items: [String]) {
        clipboardDetectionTask?.cancel()
        clipboardDetectionTask = nil
        hasClipboardWebURL = false
        guard let url = items.lazy.compactMap({ ExternalLinkRouter.firstWebURL(in: $0) }).first else {
            clipboardPasteError = true
            return
        }
        routeIncomingWebURL(url)
    }
}

private struct NXDetailMediaPicker: View {
    let selection: XWebViewController.DetailMedia
    @ObservedObject var settings: AppSettingsStore
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(selection.rows.indices, id: \.self) { index in
                        let row = selection.rows[index]
                        Button { choose(row.token) } label: {
                            HStack(spacing: 14) {
                                thumbnail(row)
                                Text(actionTitle(row, index: index)).foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: row.kind == .video ? "play.fill" : "square.and.arrow.down")
                                    .accessibilityHidden(true)
                            }.contentShape(Rectangle())
                        }
                    }
                } footer: {
                    if selection.rows.contains(where: { $0.kind == .video }) {
                        Text("点视频开始播放。在播放器右上角点「…」，可下载到相册或上传到 Google Drive。")
                    }
                }
            }
            .navigationTitle("本帖媒体")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
    }

    private func actionTitle(_ row: XWebViewController.DetailMedia.Row, index: Int) -> String {
        if row.kind == .photos {
            return row.count > 1 ? "保存 \(row.count) 张原图" : "保存原图"
        }
        let total = selection.rows.filter { $0.kind != .photos }.count
        let number = total > 1 ? " \(index + 1)/\(total)" : ""
        let time = row.seconds > 0 ? String(format: " · %d:%02d", row.seconds / 60, row.seconds % 60) : ""
        return (row.kind == .gif ? "保存动图" : "播放视频") + number + time
    }

    private func thumbnail(_ row: XWebViewController.DetailMedia.Row) -> some View {
        Color(.secondarySystemFill).frame(width: 72, height: 48)
            .overlay {
                if let url = row.preview {
                    CachedRemoteImage(url: url, settings: settings, maxPixelSize: 216)
                } else {
                    Image(systemName: "photo.on.rectangle").foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .accessibilityHidden(true)
    }
}

private struct NXDrivePicker: View {
    let selection: XWebViewController.DriveSelection
    @ObservedObject var settings: AppSettingsStore
    let save: (NXVideoSavePrompt<Set<Int>>) -> Void
    @State private var uploadPrompt: NXVideoSavePrompt<Set<Int>>?
    @Environment(\.dismiss) private var dismiss
    @State private var checked = Set<Int>()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(selection.videos.indices, id: \.self) { index in
                        let video = selection.videos[index]
                        Button {
                            if checked.contains(index) { checked.remove(index) }
                            else { checked.insert(index) }
                        } label: {
                            HStack {
                                Image(systemName: checked.contains(index) ? "checkmark.circle.fill" : "circle")
                                if let raw = video["preview"] as? String, let url = URL(string: raw),
                                   url.scheme == "https", url.host?.hasSuffix(".twimg.com") == true {
                                    AsyncImage(url: url) { image in
                                        image.resizable().scaledToFill()
                                    } placeholder: { Color.secondary.opacity(0.1) }
                                    .frame(width: 72, height: 46).clipped().cornerRadius(6)
                                }
                                Text("视频 \(index + 1)")
                                if let seconds = video["duration"] as? Int, seconds > 0 {
                                    Text("\(seconds) 秒").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Google Drive · \(selection.target.displayFolder)")
                } footer: {
                    Text("仅保存勾选的原帖视频。优先使用可下载的 MP4，可能与当前播放画质不同。")
                }
                if selection.videos.count > 1 {
                    Button("选择全部 \(selection.videos.count) 段") { checked = Set(selection.videos.indices) }
                }
            }
            .navigationTitle("保存至云盘")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("上传 \(checked.count) 段") {
                        uploadPrompt = NXVideoSavePrompt(checked, target: .drive(selection.target),
                            subject: "已选的 \(checked.count) 段视频", settings: settings)
                    }.disabled(checked.isEmpty)
                }
            }
            .videoSaveConfirmation($uploadPrompt, confirm: save)
            .onAppear { if selection.videos.count == 1 { checked = [0] } }
        }
    }
}
