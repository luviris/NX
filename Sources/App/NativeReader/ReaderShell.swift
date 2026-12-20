import SwiftUI
import Network
import UniformTypeIdentifiers

private struct ReaderSettingsSheetKey: EnvironmentKey {
    static let defaultValue: (@MainActor (@escaping @MainActor (URL) -> Void, @escaping @MainActor () -> Void) -> AnyView)? = nil
}

private struct ReaderLibrarySheetKey: EnvironmentKey {
    static let defaultValue: (@MainActor (@escaping @MainActor (URL) -> Void) -> AnyView)? = nil
}

private struct ReaderHistorySheetKey: EnvironmentKey {
    static let defaultValue: (@MainActor (@escaping @MainActor (URL) -> Void) -> AnyView)? = nil
}

private struct ReaderSnapshotsSheetKey: EnvironmentKey {
    static let defaultValue: (@MainActor ([ReaderHomeSnapshotEntry], @escaping @MainActor (URL) -> Void) -> AnyView)? = nil
}

private struct ReaderSignInSheetKey: EnvironmentKey {
    static let defaultValue: (@MainActor (@escaping @MainActor () -> Void) -> AnyView)? = nil
}

private struct ReaderTransfersSheetKey: EnvironmentKey {
    static let defaultValue: (@MainActor () -> AnyView)? = nil
}

private struct ReaderCancelActiveTransferKey: EnvironmentKey {
    static let defaultValue: (@MainActor () -> Void)? = nil
}

private struct ReaderClipboardEnabledKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    var readerSettingsSheet: (@MainActor (@escaping @MainActor (URL) -> Void, @escaping @MainActor () -> Void) -> AnyView)? {
        get { self[ReaderSettingsSheetKey.self] }
        set { self[ReaderSettingsSheetKey.self] = newValue }
    }

    var readerLibrarySheet: (@MainActor (@escaping @MainActor (URL) -> Void) -> AnyView)? {
        get { self[ReaderLibrarySheetKey.self] }
        set { self[ReaderLibrarySheetKey.self] = newValue }
    }

    var readerHistorySheet: (@MainActor (@escaping @MainActor (URL) -> Void) -> AnyView)? {
        get { self[ReaderHistorySheetKey.self] }
        set { self[ReaderHistorySheetKey.self] = newValue }
    }

    var readerSnapshotsSheet: (@MainActor ([ReaderHomeSnapshotEntry], @escaping @MainActor (URL) -> Void) -> AnyView)? {
        get { self[ReaderSnapshotsSheetKey.self] }
        set { self[ReaderSnapshotsSheetKey.self] = newValue }
    }

    var readerSignInSheet: (@MainActor (@escaping @MainActor () -> Void) -> AnyView)? {
        get { self[ReaderSignInSheetKey.self] }
        set { self[ReaderSignInSheetKey.self] = newValue }
    }

    var readerTransfersSheet: (@MainActor () -> AnyView)? {
        get { self[ReaderTransfersSheetKey.self] }
        set { self[ReaderTransfersSheetKey.self] = newValue }
    }

    var readerCancelActiveTransfer: (@MainActor () -> Void)? {
        get { self[ReaderCancelActiveTransferKey.self] }
        set { self[ReaderCancelActiveTransferKey.self] = newValue }
    }

    var readerClipboardDetectionEnabled: Bool {
        get { self[ReaderClipboardEnabledKey.self] }
        set { self[ReaderClipboardEnabledKey.self] = newValue }
    }
}

struct GallerySelection: Identifiable {
    let id = UUID()
    let media: [ReaderPost.Media]
    let index: Int
    var sourcePermalink: URL? = nil
}

struct ReaderStyle: Equatable {
    let fontSize: Int
    let lineSpacing: Int
    let avatar: Int
    let accent: AppThemeAccent
    var scheme: ColorScheme = .light
    var contrast: ColorSchemeContrast = .standard
    var typeSize: DynamicTypeSize = .large
    var surface: NXSurfaceTheme = .auto
    var density: NXReadingDensity = .standard
    var fontDesign: NXFontDesign = .sans
    var mediaRadius: CGFloat = 15
    var zenMode: Bool = false
    var leadingSwipe: NXCardSwipeAction = .like
    var trailingSwipe: NXCardSwipeAction = .bookmark

    static let margin: CGFloat = 16
    static let gutter: CGFloat = 11
    static let mediaRadius: CGFloat = 15
    static let border = Color.primary.opacity(0.10)
    static let subdued = Color(uiColor: .secondaryLabel)
    var effectiveAvatar: Int { max(30, avatar + density.avatarAdjustment) }
    var textInset: CGFloat { typeSize.isAccessibilitySize ? Self.margin : Self.margin + Self.gutter + CGFloat(effectiveAvatar) }
    var onTint: Color { scheme == .dark ? .black : .white }

    // Retain the theme swatches for decoration. Text and small controls need more contrast.
    var tint: Color {
        let dark = scheme == .dark
        switch accent {
        case .blue: return dark ? Color(red: 0.30, green: 0.71, blue: 1.00) : Color(red: 0, green: 0.42, blue: 0.74)
        case .emerald: return dark ? Color(red: 0.22, green: 0.85, blue: 0.67) : Color(red: 0.03, green: 0.45, blue: 0.33)
        case .amber: return dark ? Color(red: 1.00, green: 0.74, blue: 0.29) : Color(red: 0.60, green: 0.33, blue: 0)
        case .rose: return dark ? Color(red: 1.00, green: 0.48, blue: 0.58) : Color(red: 0.76, green: 0.11, blue: 0.26)
        case .indigo: return dark ? Color(red: 0.69, green: 0.62, blue: 1.00) : Color(red: 0.39, green: 0.27, blue: 0.82)
        case .monochrome: return dark ? .white : .black
        }
    }
}

struct ReaderActions {
    let style: ReaderStyle
    let open: (String) -> Void
    let profile: (ReaderPost) -> Void
    let media: ([ReaderPost.Media], Int) -> Void
    let save: (String) -> Void
    var openPostMedia: (([ReaderPost.Media], Int, URL?) -> Void)? = nil
    var interact: ((ReaderPost, ReaderInteraction) -> Void)? = nil
    var openAuthor: ((String) -> Void)? = nil
    var openSearch: ((String) -> Void)? = nil
    var openExternalURL: ((URL) -> Void)? = nil
    var onVisitPost: ((ReaderPost) -> Void)? = nil
    var toggleWatchLater: ((ReaderPost) -> Void)? = nil
    var isWatchLater: ((String) -> Bool)? = nil
    var translate: ((ReaderPost) -> Void)? = nil
    var cancelTranslate: ((String) -> Void)? = nil
    var saveImages: (([URL]) -> Void)? = nil
    var openSignIn: (() -> Void)? = nil
    var playback: ReaderPlayback? = nil
    var peekAuthor: ((ReaderPost.Author) -> Void)? = nil
    var votePoll: ((ReaderPost, Int) -> Void)? = nil
    var deletePost: ((ReaderPost) -> Void)? = nil
    var canDeletePost: ((ReaderPost) -> Bool)? = nil
    var shareCard: ((ReaderPost, ReaderPost?) -> Void)? = nil
    var selectText: ((ReaderPost) -> Void)? = nil
    var summarizeText: ((String) -> Void)? = nil
    var shouldOfferTranslation: ((ReaderPost) -> Bool)? = nil
    var autoTranslateOnDwell: ((ReaderPost) -> Void)? = nil
    var openFollowers: ((String, String?) -> Void)? = nil
    var openFollowing: ((String, String?) -> Void)? = nil
    var authorNote: ((String) -> String)? = nil
    var saveAuthorNote: ((String, String) -> Void)? = nil
    var toggleFollow: ((String, String, Bool) -> Void)? = nil
    var openDirectMessages: (() -> Void)? = nil

    func openMedia(_ items: [ReaderPost.Media], at index: Int, sourcePermalink: URL? = nil) {
        if let openPostMedia {
            openPostMedia(items, index, sourcePermalink)
        } else {
            media(items, index)
        }
    }
}

struct ReaderActiveTransferPill: View {
    let banner: ReaderActiveTransferBanner
    let accent: Color
    var onDarkOverlay: Bool = false
    var onTap: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil

    private var isUpload: Bool {
        banner.stageLabel.contains("上传") || banner.stageLabel.contains("云盘")
    }

    private var clampedProgress: Double {
        min(1, max(0, banner.progress))
    }

    private var hasDeterminateProgress: Bool {
        banner.progress > 0
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: isUpload ? "icloud.and.arrow.up.fill" : "arrow.down.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(onDarkOverlay ? Color.white : accent)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(banner.stageLabel)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(onDarkOverlay ? Color.white : Color.primary)
                            .lineLimit(1)
                        if let itemSummary = banner.itemSummary, !itemSummary.isEmpty {
                            Text(itemSummary)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(onDarkOverlay ? Color.white.opacity(0.78) : Color.secondary)
                                .lineLimit(1)
                        }
                    }
                    if let bytesSummary = banner.bytesSummary, !bytesSummary.isEmpty {
                        Text(bytesSummary)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(onDarkOverlay ? Color.white.opacity(0.75) : Color.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if hasDeterminateProgress {
                    Text("\(Int((clampedProgress * 100).rounded()))%")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(onDarkOverlay ? Color.white : accent)
                }
                if onTap != nil {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(onDarkOverlay ? Color.white.opacity(0.65) : Color.secondary)
                }
                if let onCancel {
                    Button(action: onCancel) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(onDarkOverlay ? Color.white.opacity(0.8) : Color.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("取消当前传输")
                }
            }
            if hasDeterminateProgress {
                ProgressView(value: clampedProgress)
                    .progressViewStyle(.linear)
                    .tint(onDarkOverlay ? Color.white : accent)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(onDarkOverlay ? Color.white : accent)
            }
            if banner.isForegroundFallback {
                Text("前台直传 · 请保留前台")
                    .font(.caption2)
                    .foregroundStyle(onDarkOverlay ? Color.white.opacity(0.75) : Color.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 420)
        .background {
            if onDarkOverlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.black.opacity(0.82))
            } else {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.regularMaterial)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(onDarkOverlay ? Color.white.opacity(0.22) : Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(onDarkOverlay ? 0.28 : 0.14), radius: 8, y: 3)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    var body: some View {
        if let onTap {
            Button(action: onTap) {
                content
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("reader.activeTransferBanner")
            .accessibilityHint("查看下载与传输进度")
        } else {
            content
                .accessibilityIdentifier("reader.activeTransferBanner")
        }
    }
}

struct ReaderPreview: View {
    let exit: () -> Void
    var source: (any ReaderSource)? = nil
    var translator: (any ReaderTranslator)? = nil
    var mediaSaver: (any ReaderMediaSaver)? = nil
    var cachedViewerID: String? = nil
    var onViewerIDResolved: ((String) -> Void)? = nil
    var playerItemFactory: ReaderPlayerItemFactory? = nil
    var superResolutionFactory: (@MainActor () -> any ReaderSuperResolutionHost)? = nil
    var prewarmVideo: (@MainActor (URL) -> Void)? = nil
    var externalResumeLookup: (@MainActor (URL, ReaderPost.Media?) -> Double?)? = nil
    var onProgressSaved: (@MainActor (URL, ReaderPost.Media?, Double, Double, Bool) -> Void)? = nil
    var videoQuality: ReaderVideoQuality = .hlsUncapped
    var playbackOptions: ReaderPlaybackOptions = ReaderPlaybackOptions()
    var contentFilter: ReaderContentFilter = ReaderContentFilter()
    var autoTranslateConfig: ReaderAutoTranslateConfig = ReaderAutoTranslateConfig()
    var activeTransfer: ReaderActiveTransferBanner? = nil
    var accountSwitchToken: UUID = UUID()
    var accounts: [ReaderAccountSummary] = []
    var onSwitchAccount: ((String) -> Void)? = nil
    var onSignOut: (() -> Void)? = nil
    var openExternalURL: ((URL) -> Void)? = nil
    var onVisitPost: ((ReaderPost) -> Void)? = nil
    var onHomeSnapshotCaptured: ((ReaderHomeSnapshotCapture) -> Bool)? = nil
    var toggleWatchLater: ((ReaderPost) -> Bool)? = nil
    var isWatchLater: ((String) -> Bool)? = nil
    var authorNote: ((String) -> String)? = nil
    var saveAuthorNote: ((String, String) -> Void)? = nil
    var settingsSheet: (@MainActor (@escaping @MainActor (URL) -> Void, @escaping @MainActor () -> Void) -> AnyView)? = nil
    var librarySheet: (@MainActor (@escaping @MainActor (URL) -> Void) -> AnyView)? = nil
    var historySheet: (@MainActor (@escaping @MainActor (URL) -> Void) -> AnyView)? = nil
    var snapshotsSheet: (@MainActor ([ReaderHomeSnapshotEntry], @escaping @MainActor (URL) -> Void) -> AnyView)? = nil
    var signInSheet: (@MainActor (@escaping @MainActor () -> Void) -> AnyView)? = nil
    var transfersSheet: (@MainActor () -> AnyView)? = nil
    @State private var session = UUID()
    @AppStorage("reader.scheme") private var appearance = AppColorSchemePreference.system
    @AppStorage("reader.surface") private var surfaceRaw = NXSurfaceTheme.auto.rawValue

    private var resolvedColorScheme: ColorScheme? {
        if let surface = NXSurfaceTheme(rawValue: surfaceRaw), let forced = surface.preferredColorScheme {
            return forced
        }
        return appearance.colorScheme
    }

    var body: some View {
        ReaderShell(exit: exit, reset: { session = UUID() }, source: source, translator: translator,
                    mediaSaver: mediaSaver,
                    cachedViewerID: cachedViewerID, onViewerIDResolved: onViewerIDResolved,
                    playerItemFactory: playerItemFactory,
                    superResolutionFactory: superResolutionFactory,
                    prewarmVideo: prewarmVideo,
                    externalResumeLookup: externalResumeLookup,
                    onProgressSaved: onProgressSaved,
                    videoQuality: videoQuality, playbackOptions: playbackOptions,
                    contentFilter: contentFilter, autoTranslateConfig: autoTranslateConfig,
                    activeTransfer: activeTransfer,
                    accounts: accounts, onSwitchAccount: onSwitchAccount, onSignOut: onSignOut,
                    openExternalURL: openExternalURL,
                    onVisitPost: onVisitPost,
                    onHomeSnapshotCaptured: onHomeSnapshotCaptured,
                    toggleWatchLater: toggleWatchLater,
                    isWatchLater: isWatchLater,
                    authorNote: authorNote, saveAuthorNote: saveAuthorNote).id(session)
            .onChange(of: accountSwitchToken) { _, _ in
                session = UUID()
            }
            .environment(\.readerSettingsSheet, settingsSheet)
            .environment(\.readerLibrarySheet, librarySheet)
            .environment(\.readerHistorySheet, historySheet)
            .environment(\.readerSnapshotsSheet, snapshotsSheet)
            .environment(\.readerSignInSheet, signInSheet)
            .environment(\.readerTransfersSheet, transfersSheet)
            .preferredColorScheme(resolvedColorScheme)
    }
}

extension Notification.Name {
    static let nxRouteURL = Notification.Name("NX.reader.routeURL")
    static let nxNetworkRestored = Notification.Name("NX.reader.networkRestored")
    static let nxTabReselected = Notification.Name("NX.reader.tabReselected")
    static let nxKeyboardCommand = Notification.Name("NX.reader.keyboardCommand")
}

private enum ReaderTab: String, CaseIterable {
    case home = "首页", search = "搜索", notifications = "通知", bookmarks = "书签", profile = "我的"

    var localizedTitle: String { nxL(rawValue) }

    var symbol: String {
        switch self {
        case .home: return "house"
        case .search: return "magnifyingglass"
        case .notifications: return "bell"
        case .bookmarks: return "bookmark"
        case .profile: return "person.crop.circle"
        }
    }
}

private enum NXKeyboardShortcutAction: String {
    case nextPost, prevPost, like, reply, repost, bookmark, compose, refresh, search, togglePlay, dismiss
}

@MainActor
private struct ReaderShell: View {
    let exit: () -> Void
    let reset: () -> Void
    let translator: (any ReaderTranslator)?
    let mediaSaver: (any ReaderMediaSaver)?
    let videoQuality: ReaderVideoQuality
    let playbackOptions: ReaderPlaybackOptions
    let contentFilter: ReaderContentFilter
    let autoTranslateConfig: ReaderAutoTranslateConfig
    let activeTransfer: ReaderActiveTransferBanner?
    let accounts: [ReaderAccountSummary]
    let onSwitchAccount: ((String) -> Void)?
    let onSignOut: (() -> Void)?
    let openExternalURL: ((URL) -> Void)?
    let onVisitPost: ((ReaderPost) -> Void)?
    let onHomeSnapshotCaptured: ((ReaderHomeSnapshotCapture) -> Bool)?
    let toggleWatchLater: ((ReaderPost) -> Bool)?
    let isWatchLater: ((String) -> Bool)?
    let authorNote: ((String) -> String)?
    let saveAuthorNote: ((String, String) -> Void)?
    @StateObject private var store: ReaderStore
    @StateObject private var playback: ReaderPlayback
    @State private var tab = ReaderTab.home
    @State private var padSelectedPostID: String? = nil
    @State private var padSelectedList: ReaderListSummary? = nil
    @State private var showPadListManager = false
    @State private var showPadDM = false
    @State private var showPadCompose = false
    @State private var showPadSettings = false
    @State private var showPadLibrary = false
    @State private var showPadHistory = false
    @State private var showPadSnapshots = false
    @State private var padSnapshotsAfterSettings = false
    @State private var showPadAppearance = false
    @State private var padSidebarNav: ReaderTab? = .home
    @State private var hasClipboardLink = false
    @State private var clipboardTask: Task<Void, Never>?
    @State private var clipboardErrorToast: String?
    @State private var clipboardErrorToken = UUID()
    @AppStorage("reader.surface") private var surfaceRaw = NXSurfaceTheme.auto.rawValue
    @AppStorage("reader.density") private var densityRaw = NXReadingDensity.standard.rawValue
    @AppStorage("reader.fontDesign") private var fontDesignRaw = NXFontDesign.sans.rawValue
    @AppStorage("reader.font") private var font = 17
    @AppStorage("reader.spacing") private var spacing = 2
    @AppStorage("reader.avatar") private var avatar = 42
    @AppStorage("reader.mediaRadius") private var mediaRadius = 15
    @AppStorage("reader.zenMode") private var zenMode = false
    @AppStorage("reader.swipeLeading") private var swipeLeadingRaw = NXCardSwipeAction.like.rawValue
    @AppStorage("reader.swipeTrailing") private var swipeTrailingRaw = NXCardSwipeAction.bookmark.rawValue
    @AppStorage("reader.accent") private var accent = AppThemeAccent.blue
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.readerSettingsSheet) private var settingsSheet
    @Environment(\.readerLibrarySheet) private var librarySheet
    @Environment(\.readerHistorySheet) private var historySheet
    @Environment(\.readerSnapshotsSheet) private var snapshotsSheet
    @Environment(\.readerClipboardDetectionEnabled) private var clipboardDetectionEnabled

    init(exit: @escaping () -> Void, reset: @escaping () -> Void, source: (any ReaderSource)? = nil,
         translator: (any ReaderTranslator)? = nil, mediaSaver: (any ReaderMediaSaver)? = nil,
         cachedViewerID: String? = nil,
         onViewerIDResolved: ((String) -> Void)? = nil,
         playerItemFactory: ReaderPlayerItemFactory? = nil,
         superResolutionFactory: (@MainActor () -> any ReaderSuperResolutionHost)? = nil,
         prewarmVideo: (@MainActor (URL) -> Void)? = nil,
         externalResumeLookup: (@MainActor (URL, ReaderPost.Media?) -> Double?)? = nil,
         onProgressSaved: (@MainActor (URL, ReaderPost.Media?, Double, Double, Bool) -> Void)? = nil,
         videoQuality: ReaderVideoQuality = .hlsUncapped,
         playbackOptions: ReaderPlaybackOptions = ReaderPlaybackOptions(),
         contentFilter: ReaderContentFilter = ReaderContentFilter(),
         autoTranslateConfig: ReaderAutoTranslateConfig = ReaderAutoTranslateConfig(),
         activeTransfer: ReaderActiveTransferBanner? = nil,
         accounts: [ReaderAccountSummary] = [],
         onSwitchAccount: ((String) -> Void)? = nil,
         onSignOut: (() -> Void)? = nil,
         openExternalURL: ((URL) -> Void)? = nil,
         onVisitPost: ((ReaderPost) -> Void)? = nil,
         onHomeSnapshotCaptured: ((ReaderHomeSnapshotCapture) -> Bool)? = nil,
         toggleWatchLater: ((ReaderPost) -> Bool)? = nil,
         isWatchLater: ((String) -> Bool)? = nil,
         authorNote: ((String) -> String)? = nil,
         saveAuthorNote: ((String, String) -> Void)? = nil) {
        self.exit = exit
        self.reset = reset
        self.translator = translator
        self.mediaSaver = mediaSaver
        self.videoQuality = videoQuality
        self.playbackOptions = playbackOptions
        self.contentFilter = contentFilter
        self.autoTranslateConfig = autoTranslateConfig
        self.activeTransfer = activeTransfer
        self.accounts = accounts
        self.onSwitchAccount = onSwitchAccount
        self.onSignOut = onSignOut
        self.openExternalURL = openExternalURL
        self.onVisitPost = onVisitPost
        self.onHomeSnapshotCaptured = onHomeSnapshotCaptured
        self.toggleWatchLater = toggleWatchLater
        self.isWatchLater = isWatchLater
        self.authorNote = authorNote
        self.saveAuthorNote = saveAuthorNote
        if let source {
            let store = ReaderStore(source: source, account: "x-web", translator: translator,
                                    cachedViewerID: cachedViewerID,
                                    onViewerIDResolved: onViewerIDResolved,
                                    refreshPolicy: .liveConservative,
                                    onHomeSnapshotCaptured: onHomeSnapshotCaptured)
            store.updateContentFilter(contentFilter)
            store.autoTranslateConfig = autoTranslateConfig
            _store = StateObject(wrappedValue: store)
            _playback = StateObject(wrappedValue: ReaderPlayback(
                progress: store.progress,
                qualityPreference: videoQuality,
                options: playbackOptions,
                itemFactory: playerItemFactory,
                superResolutionFactory: superResolutionFactory,
                prewarmHandler: prewarmVideo,
                externalResumeLookup: externalResumeLookup,
                onProgressSaved: onProgressSaved
            ))
        } else {
            let store = ReaderStore.offline()
            store.updateContentFilter(contentFilter)
            store.autoTranslateConfig = autoTranslateConfig
            _store = StateObject(wrappedValue: store)
            _playback = StateObject(wrappedValue: ReaderPlayback(
                progress: store.progress,
                qualityPreference: videoQuality,
                options: playbackOptions,
                itemFactory: playerItemFactory,
                superResolutionFactory: superResolutionFactory,
                prewarmHandler: prewarmVideo,
                externalResumeLookup: externalResumeLookup,
                onProgressSaved: onProgressSaved
            ))
        }
    }

    private var activeTabs: [ReaderTab] {
        store.canBrowse ? [.home, .search, .notifications, .bookmarks, .profile] : [.home, .search, .notifications, .profile]
    }

    private var style: ReaderStyle {
        let surface = NXSurfaceTheme(rawValue: surfaceRaw) ?? .auto
        let resolvedScheme = surface.resolvedScheme(system: scheme)
        return ReaderStyle(
            fontSize: font,
            lineSpacing: spacing,
            avatar: avatar,
            accent: accent,
            scheme: resolvedScheme,
            contrast: contrast,
            typeSize: typeSize,
            surface: surface,
            density: NXReadingDensity(rawValue: densityRaw) ?? .standard,
            fontDesign: NXFontDesign(rawValue: fontDesignRaw) ?? .sans,
            mediaRadius: CGFloat(mediaRadius),
            zenMode: zenMode,
            leadingSwipe: NXCardSwipeAction(rawValue: swipeLeadingRaw) ?? .like,
            trailingSwipe: NXCardSwipeAction(rawValue: swipeTrailingRaw) ?? .bookmark
        )
    }

    private var tabSelectionBinding: Binding<ReaderTab> {
        Binding(
            get: { tab },
            set: { next in
                if next == tab {
                    NotificationCenter.default.post(name: .nxTabReselected, object: next.rawValue)
                } else {
                    tab = next
                }
            }
        )
    }

    var body: some View {
        let currentStyle = style
        Group {
            if horizontalSizeClass == .regular {
                iPadSplitShell(style: currentStyle)
            } else {
                TabView(selection: tabSelectionBinding) {
                    ForEach(activeTabs, id: \.self) { item in
                        ReaderStack(tab: item, isSelectedTab: item == tab, store: store, style: currentStyle,
                                    translator: translator, exit: exit, reset: reset,
                                    playback: playback, mediaSaver: mediaSaver,
                                    activeTransfer: activeTransfer,
                                    accounts: accounts, onSwitchAccount: onSwitchAccount, onSignOut: onSignOut,
                                    openExternalURL: openExternalURL, onVisitPost: onVisitPost,
                                    toggleWatchLater: toggleWatchLater, isWatchLater: isWatchLater,
                                    authorNote: authorNote, saveAuthorNote: saveAuthorNote)
                            .id(store.generation)
                            .toolbarBackground(
                                currentStyle.surface == .auto
                                    ? AnyShapeStyle(.bar)
                                    : AnyShapeStyle(currentStyle.surface.canvasBackground),
                                for: .tabBar
                            )
                            .toolbarBackground(currentStyle.surface == .auto ? .automatic : .visible, for: .tabBar)
                            .tabItem {
                                Label(item.localizedTitle, systemImage: item.symbol)
                                    .environment(\.symbolVariants, item == tab ? .fill : .none)
                            }
                            .badge(badgeCount(for: item))
                            .tag(item)
                    }
                }
            }
        }
        .background(keyboardShortcutsLayer)
        .tint(currentStyle.tint)
        .sensoryFeedback(.selection, trigger: tab)
        .sensoryFeedback(.selection, trigger: store.saved)
        .onChange(of: contentFilter) { _, next in store.updateContentFilter(next) }
        .onChange(of: autoTranslateConfig) { _, next in store.autoTranslateConfig = next }
        .onReceive(NotificationCenter.default.publisher(for: .nxNetworkRestored)) { _ in
            Task { await store.handleNetworkRestored() }
        }
        .onChange(of: videoQuality) { _, next in playback.updateQualityPreference(next) }
        .onChange(of: playbackOptions) { _, next in playback.updateOptions(next) }
        .onChange(of: tab) { _, _ in playback.stopInline() }
        .onChange(of: store.generation) { _, _ in
            playback.stop()
            padSelectedPostID = nil
            padSelectedList = nil
        }
        .onChange(of: scenePhase) { _, phase in
            playback.setActive(phase == .active)
            if phase == .active {
                detectClipboardLinkOnLaunchIfNeeded()
            } else {
                clipboardTask?.cancel()
                clipboardTask = nil
                hasClipboardLink = false
                store.writer?.flushDrafts()
                @MainActor final class BackgroundFlushHandle {
                    private var taskID: UIBackgroundTaskIdentifier = .invalid
                    init() {
                        taskID = UIApplication.shared.beginBackgroundTask(withName: "NXReaderFlush") { [weak self] in
                            MainActor.assumeIsolated {
                                self?.end()
                            }
                        }
                    }
                    func end() {
                        guard taskID != .invalid else { return }
                        let current = taskID
                        taskID = .invalid
                        UIApplication.shared.endBackgroundTask(current)
                    }
                }
                let bgHandle = BackgroundFlushHandle()
                Task { @MainActor in
                    defer { bgHandle.end() }
                    await store.flushPersistence()
                }
            }
        }
        .onAppear { detectClipboardLinkOnLaunchIfNeeded() }
        .onDisappear {
            clipboardTask?.cancel()
            clipboardTask = nil
        }
        .onChange(of: clipboardDetectionEnabled) { _, enabled in
            if !enabled {
                clipboardTask?.cancel()
                clipboardTask = nil
                hasClipboardLink = false
            }
        }
        .overlay(alignment: .top) {
            if hasClipboardLink {
                HStack(spacing: 10) {
                    Image(systemName: "link")
                        .font(.caption.bold())
                        .foregroundStyle(currentStyle.tint)
                        .frame(width: 26, height: 26)
                        .background(currentStyle.tint.opacity(0.14), in: Circle())
                        .accessibilityHidden(true)
                    Text("剪贴板有网页链接")
                        .font(.caption.weight(.semibold))
                    Spacer(minLength: 4)
                    PasteButton(payloadType: String.self) { items in
                        clipboardTask?.cancel()
                        clipboardTask = nil
                        hasClipboardLink = false
                        if let url = Self.extractWebURL(from: items) {
                            NotificationCenter.default.post(name: .nxRouteURL, object: url)
                        } else {
                            showClipboardErrorToast("剪贴板中未找到有效网页链接")
                        }
                    }
                    .labelStyle(.titleOnly)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    Button {
                        clipboardTask?.cancel()
                        clipboardTask = nil
                        withAnimation(.easeOut(duration: 0.2)) { hasClipboardLink = false }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.bold())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 36, minHeight: 36)
                    }
                    .accessibilityLabel("关闭剪贴板提示")
                }
                .padding(.leading, 12).padding(.trailing, 4)
                .frame(maxWidth: 460)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
                .padding(.horizontal, 14).padding(.top, 54)
                .task {
                    do { try await Task.sleep(for: .seconds(6)) } catch { return }
                    guard !Task.isCancelled, !UIAccessibility.isVoiceOverRunning,
                          !UIAccessibility.isSwitchControlRunning else { return }
                    withAnimation { hasClipboardLink = false }
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottom) {
            if let clipboardErrorToast {
                Label(clipboardErrorToast, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
                    .padding(.horizontal, 16).padding(.bottom, 70)
                    .transition(.opacity)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            store.handleMemoryWarning()
        }
        .task { await store.start(store.lane) }
        .alert("本地存储", isPresented: Binding(get: { store.storageMessage != nil },
                                            set: { if !$0 { store.storageMessage = nil } })) {
            Button("知道了") { store.storageMessage = nil }
        } message: { Text(store.storageMessage ?? "") }
    }

    private func detectClipboardLinkOnLaunchIfNeeded() {
        guard ClipboardLaunchGate.shared.beginLaunchCheck(
            enabled: clipboardDetectionEnabled,
            isActive: scenePhase == .active
        ) else { return }
        let count = UIPasteboard.general.changeCount
        clipboardTask = Task { @MainActor in
            let patterns = try? await UIPasteboard.general.detectedPatterns(for: [\.probableWebURL])
            guard !Task.isCancelled, clipboardDetectionEnabled, scenePhase == .active,
                  UIPasteboard.general.changeCount == count else { return }
            let detected = patterns?.contains(\.probableWebURL) ?? false
            withAnimation(.easeOut(duration: 0.2)) { hasClipboardLink = detected }
        }
    }

    private func showClipboardErrorToast(_ message: String) {
        let token = UUID()
        clipboardErrorToken = token
        withAnimation(.easeOut(duration: 0.2)) { clipboardErrorToast = message }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if clipboardErrorToken == token {
                withAnimation(.easeOut(duration: 0.2)) { clipboardErrorToast = nil }
            }
        }
    }

    private static func extractWebURL(from items: [String]) -> URL? {
        for raw in items {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let direct = URL(string: trimmed),
               let scheme = direct.scheme?.lowercased(),
               (scheme == "https" || scheme == "http"), direct.host?.isEmpty == false {
                return direct
            }
            if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
                let range = NSRange(raw.startIndex..., in: raw)
                if let match = detector.firstMatch(in: raw, options: [], range: range),
                   let url = match.url,
                   let scheme = url.scheme?.lowercased(),
                   (scheme == "https" || scheme == "http"), url.host?.isEmpty == false {
                    return url
                }
            }
        }
        return nil
    }

    private func badgeCount(for item: ReaderTab) -> Int {
        switch item {
        case .home:
            return tab != .home ? store.timeline.newCount + store.recommendedTimeline.newCount : 0
        case .notifications:
            return tab != .notifications ? store.unreadNoticeCount : 0
        default:
            return 0
        }
    }

    @ViewBuilder
    private func iPadSplitShell(style: ReaderStyle) -> some View {
        NavigationSplitView {
            List {
                Section("导航") {
                    ForEach(activeTabs, id: \.self) { item in
                        Button {
                            padSelectedList = nil
                            padSidebarNav = item
                            tab = item
                        } label: {
                            HStack {
                                Label(item.localizedTitle, systemImage: item.symbol)
                                Spacer()
                                let badge = badgeCount(for: item)
                                if badge > 0 {
                                    Text("\(badge)")
                                        .font(.caption2.bold()).monospacedDigit()
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(style.tint, in: Capsule())
                                }
                            }
                        }
                        .listRowBackground(
                            padSelectedList == nil && padSidebarNav == item
                                ? style.tint.opacity(0.14) : Color.clear
                        )
                    }
                    if librarySheet != nil {
                        Button { showPadLibrary = true } label: {
                            Label("媒体中心与稍后看", systemImage: "square.grid.2x2")
                        }
                    }
                    if historySheet != nil {
                        Button { showPadHistory = true } label: {
                            Label("浏览历史", systemImage: "clock")
                        }
                        .accessibilityIdentifier("reader.padHistory")
                    }
                    if snapshotsSheet != nil {
                        Button { showPadSnapshots = true } label: {
                            Label("首页快照", systemImage: "arrow.uturn.backward.circle")
                        }
                        .accessibilityIdentifier("reader.padSnapshots")
                    }
                    if store.isLive {
                        Button { showPadDM = true } label: {
                            Label("私信 (X 网页)", systemImage: "envelope")
                        }
                    }
                }

                if store.canBrowse {
                    Section {
                        ForEach(store.pinnedLists) { list in
                            Button {
                                padSelectedList = list
                            } label: {
                                Label(list.name, systemImage: "list.bullet.rectangle")
                            }
                            .listRowBackground(padSelectedList?.id == list.id ? style.tint.opacity(0.14) : Color.clear)
                        }
                        Button {
                            showPadListManager = true
                        } label: {
                            Label(store.pinnedLists.isEmpty ? "固定 X 列表" : "管理固定列表", systemImage: "plus.circle")
                                .foregroundStyle(style.tint)
                        }
                    } header: {
                        Text("固定列表")
                    }
                }

                if accounts.count > 1, let onSwitchAccount {
                    Section("账号") {
                        ForEach(accounts) { acc in
                            Button {
                                onSwitchAccount(acc.id)
                            } label: {
                                HStack {
                                    Label(acc.name, systemImage: acc.isActive ? "person.crop.circle.fill" : "person.crop.circle")
                                    Spacer()
                                    if acc.isActive {
                                        Image(systemName: "checkmark").foregroundStyle(style.tint)
                                    }
                                }
                            }
                        }
                    }
                }

                Section("偏好") {
                    Button { showPadAppearance = true } label: {
                        Label("阅读外观与手势", systemImage: "paintbrush")
                    }
                    if settingsSheet != nil {
                        Button { showPadSettings = true } label: {
                            Label("应用设置", systemImage: "gearshape")
                        }
                    }
                    if store.writer != nil {
                        Button { showPadCompose = true } label: {
                            Label("写新帖子 (N)", systemImage: "square.and.pencil")
                                .foregroundStyle(style.tint)
                        }
                    }
                }
            }
            .navigationTitle("NX")
        } content: {
            if let pinnedList = padSelectedList {
                ReaderStack(tab: .home, isSelectedTab: true, store: store, style: style,
                            translator: translator, exit: exit, reset: reset,
                            playback: playback, mediaSaver: mediaSaver,
                            activeTransfer: activeTransfer,
                            accounts: accounts, onSwitchAccount: onSwitchAccount, onSignOut: onSignOut,
                            openExternalURL: openExternalURL, onVisitPost: onVisitPost,
                            toggleWatchLater: toggleWatchLater, isWatchLater: isWatchLater,
                            authorNote: authorNote, saveAuthorNote: saveAuthorNote,
                            overrideList: pinnedList,
                            onSelectDetailPost: { padSelectedPostID = $0 })
                    .id("list-\(pinnedList.id)-\(store.generation)")
            } else {
                ReaderStack(tab: padSidebarNav ?? .home, isSelectedTab: true, store: store, style: style,
                            translator: translator, exit: exit, reset: reset,
                            playback: playback, mediaSaver: mediaSaver,
                            activeTransfer: activeTransfer,
                            accounts: accounts, onSwitchAccount: onSwitchAccount, onSignOut: onSignOut,
                            openExternalURL: openExternalURL, onVisitPost: onVisitPost,
                            toggleWatchLater: toggleWatchLater, isWatchLater: isWatchLater,
                            authorNote: authorNote, saveAuthorNote: saveAuthorNote,
                            onSelectDetailPost: { padSelectedPostID = $0 })
                    .id("tab-\((padSidebarNav ?? .home).rawValue)-\(store.generation)")
            }
        } detail: {
            if let postID = padSelectedPostID {
                NavigationStack {
                    ReaderDetail(
                        store: store,
                        id: postID,
                        actions: ReaderActions(
                            style: style,
                            open: { padSelectedPostID = $0 },
                            profile: { _ in },
                            media: { _, _ in },
                            save: store.toggleSaved,
                            interact: store.writer == nil ? nil : { post, kind in
                                Task {
                                    switch kind {
                                    case .like: _ = await store.toggleLikeOptimistic(post)
                                    case .repost: _ = await store.toggleRepostOptimistic(post)
                                    case .bookmark: _ = await store.toggleBookmarkOptimistic(post)
                                    case .reply, .quote: showPadCompose = true
                                    }
                                }
                            },
                            openExternalURL: openExternalURL,
                            onVisitPost: onVisitPost,
                            translate: store.canTranslate ? { store.toggleTranslation(for: $0) } : nil,
                            cancelTranslate: store.canTranslate ? { store.cancelTranslation($0) } : nil,
                            playback: playback,
                            votePoll: { post, choice in Task { _ = await store.votePollOptimistic(post, choice: choice) } },
                            shouldOfferTranslation: { store.shouldOfferTranslation(for: $0) }
                        )
                    )
                }
                .id(postID)
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "text.book.closed")
                        .font(.system(size: 42, weight: .light))
                        .foregroundStyle(style.tint.opacity(0.65))
                    Text("轻点任意帖子展开阅读与对话树")
                        .font(.headline)
                        .foregroundStyle(style.surface.primaryInk)
                    Text("快捷键：J/K 上下翻阅 · L 点赞 · R 回复 · T 转发 · B 书签 · N 发帖 · ⌘R 刷新 · ⌘F 搜索 · Space 播放")
                        .font(.caption)
                        .foregroundStyle(style.surface.secondaryInk)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(style.surface.canvasBackground)
            }
        }
        .sheet(isPresented: $showPadListManager) {
            NXListManagerSheet(store: store, tint: style.tint)
        }
        .sheet(isPresented: $showPadDM) {
            NXDirectMessagesSheet()
        }
        .sheet(isPresented: $showPadCompose) {
            if let writer = store.writer {
                ReaderComposer(writer: writer, store: store, parent: nil) { id in
                    padSelectedPostID = id
                }
            }
        }
        .onChange(of: showPadAppearance || showPadHistory || showPadSnapshots || showPadLibrary || showPadSettings) { _, showing in
            if showing { playback.stopInline() }
        }
        .sheet(isPresented: $showPadAppearance) {
            NavigationStack {
                ReaderAppearance()
                    .toolbar { Button("完成") { showPadAppearance = false } }
            }
        }
        .sheet(isPresented: $showPadSettings, onDismiss: {
            if padSnapshotsAfterSettings {
                padSnapshotsAfterSettings = false
                showPadSnapshots = true
            }
        }) {
            if let settingsSheet {
                settingsSheet({ url in
                    showPadSettings = false
                    NotificationCenter.default.post(name: .nxRouteURL, object: url)
                }, {
                    padSnapshotsAfterSettings = true
                })
                .presentationCornerRadius(24)
            }
        }
        .sheet(isPresented: $showPadLibrary) {
            if let librarySheet {
                librarySheet { url in
                    showPadLibrary = false
                    NotificationCenter.default.post(name: .nxRouteURL, object: url)
                }
                .presentationCornerRadius(24)
            }
        }
        .sheet(isPresented: $showPadHistory) {
            if let historySheet {
                historySheet { url in
                    showPadHistory = false
                    NotificationCenter.default.post(name: .nxRouteURL, object: url)
                }
                .presentationCornerRadius(24)
            }
        }
        .sheet(isPresented: $showPadSnapshots) {
            if let snapshotsSheet {
                snapshotsSheet(store.currentHomeSnapshotEntries()) { url in
                    showPadSnapshots = false
                    NotificationCenter.default.post(name: .nxRouteURL, object: url)
                }
                .presentationDetents([.large, .medium])
                .presentationCornerRadius(24)
            }
        }
    }

    private var keyboardShortcutsLayer: some View {
        ZStack {
            Button("") { NotificationCenter.default.post(name: .nxKeyboardCommand, object: NXKeyboardShortcutAction.nextPost.rawValue) }
                .keyboardShortcut("j", modifiers: [])
            Button("") { NotificationCenter.default.post(name: .nxKeyboardCommand, object: NXKeyboardShortcutAction.prevPost.rawValue) }
                .keyboardShortcut("k", modifiers: [])
            Button("") { NotificationCenter.default.post(name: .nxKeyboardCommand, object: NXKeyboardShortcutAction.like.rawValue) }
                .keyboardShortcut("l", modifiers: [])
            Button("") { NotificationCenter.default.post(name: .nxKeyboardCommand, object: NXKeyboardShortcutAction.reply.rawValue) }
                .keyboardShortcut("r", modifiers: [])
            Button("") { NotificationCenter.default.post(name: .nxKeyboardCommand, object: NXKeyboardShortcutAction.repost.rawValue) }
                .keyboardShortcut("t", modifiers: [])
            Button("") { NotificationCenter.default.post(name: .nxKeyboardCommand, object: NXKeyboardShortcutAction.bookmark.rawValue) }
                .keyboardShortcut("b", modifiers: [])
            Button("") { NotificationCenter.default.post(name: .nxKeyboardCommand, object: NXKeyboardShortcutAction.compose.rawValue) }
                .keyboardShortcut("n", modifiers: [])
            Button("") { NotificationCenter.default.post(name: .nxKeyboardCommand, object: NXKeyboardShortcutAction.refresh.rawValue) }
                .keyboardShortcut("r", modifiers: .command)
            Button("") {
                tab = .search
                padSidebarNav = .search
                padSelectedList = nil
            }
            .keyboardShortcut("f", modifiers: .command)
            Button("") { playback.togglePlay() }
                .keyboardShortcut(.space, modifiers: [])
            Button("") {
                padSelectedPostID = nil
                NotificationCenter.default.post(name: .nxKeyboardCommand, object: NXKeyboardShortcutAction.dismiss.rawValue)
            }
            .keyboardShortcut(.escape, modifiers: [])
        }
        .frame(width: 0, height: 0)
        .opacity(0.001)
        .accessibilityHidden(true)
    }
}

private enum ReaderRoute: Hashable {
    case post(String)
    case author(String, Bool)
    case search(String)
    case list(id: String, name: String)
    case followers(handle: String, userID: String?)
    case following(handle: String, userID: String?)
    case appearance
}

private struct ReaderStack: View {
    let tab: ReaderTab
    let isSelectedTab: Bool
    @ObservedObject var store: ReaderStore
    let style: ReaderStyle
    let translator: (any ReaderTranslator)?
    let exit: () -> Void
    let reset: () -> Void
    @ObservedObject var playback: ReaderPlayback
    let mediaSaver: (any ReaderMediaSaver)?
    let activeTransfer: ReaderActiveTransferBanner?
    let accounts: [ReaderAccountSummary]
    let onSwitchAccount: ((String) -> Void)?
    let onSignOut: (() -> Void)?
    let openExternalURL: ((URL) -> Void)?
    let onVisitPost: ((ReaderPost) -> Void)?
    let toggleWatchLater: ((ReaderPost) -> Bool)?
    let isWatchLater: ((String) -> Bool)?
    let authorNote: ((String) -> String)?
    let saveAuthorNote: ((String, String) -> Void)?
    var overrideList: ReaderListSummary? = nil
    var onSelectDetailPost: ((String) -> Void)? = nil
    @Environment(\.readerSettingsSheet) private var settingsSheet
    @Environment(\.readerLibrarySheet) private var librarySheet
    @Environment(\.readerHistorySheet) private var historySheet
    @Environment(\.readerSnapshotsSheet) private var snapshotsSheet
    @Environment(\.readerSignInSheet) private var signInSheet
    @Environment(\.readerTransfersSheet) private var transfersSheet
    @Environment(\.readerCancelActiveTransfer) private var cancelActiveTransfer
    @State private var path = [ReaderRoute]()
    @State private var gallery: GallerySelection?
    @State private var request: ReaderInteractionRequest?
    @State private var showAppSettings = false
    @State private var showLibrary = false
    @State private var showHistory = false
    @State private var showSnapshots = false
    @State private var snapshotsAfterSettings = false
    @State private var showSignIn = false
    @State private var recoverAfterSignIn = false
    @State private var showTransfers = false
    @State private var showDM = false
    @State private var peekedAuthor: ReaderPost.Author? = nil
    @State private var selectedTextPost: ReaderPost? = nil
    @State private var shareCardPayload: (post: ReaderPost, quoted: ReaderPost?)? = nil
    @State private var aiTextTask: NXTextAITask? = nil
    @State private var pendingAITextTaskAfterGallery: NXTextAITask? = nil
    @State private var pendingDeletePost: ReaderPost? = nil
    @State private var savingImages = false
    @State private var saveToast: ReaderMediaSaveFeedback?
    @State private var saveToastToken = UUID()

    init(tab: ReaderTab, isSelectedTab: Bool, store: ReaderStore, style: ReaderStyle,
         translator: (any ReaderTranslator)? = nil,
         exit: @escaping () -> Void,
         reset: @escaping () -> Void, playback: ReaderPlayback,
         mediaSaver: (any ReaderMediaSaver)? = nil,
         activeTransfer: ReaderActiveTransferBanner? = nil,
         accounts: [ReaderAccountSummary] = [],
         onSwitchAccount: ((String) -> Void)? = nil,
         onSignOut: (() -> Void)? = nil,
         openExternalURL: ((URL) -> Void)? = nil,
         onVisitPost: ((ReaderPost) -> Void)? = nil,
         toggleWatchLater: ((ReaderPost) -> Bool)? = nil,
         isWatchLater: ((String) -> Bool)? = nil,
         authorNote: ((String) -> String)? = nil,
         saveAuthorNote: ((String, String) -> Void)? = nil,
         overrideList: ReaderListSummary? = nil,
         onSelectDetailPost: ((String) -> Void)? = nil) {
        self.tab = tab
        self.isSelectedTab = isSelectedTab
        self.store = store
        self.style = style
        self.translator = translator
        self.exit = exit
        self.reset = reset
        self.playback = playback
        self.mediaSaver = mediaSaver
        self.activeTransfer = activeTransfer
        self.accounts = accounts
        self.onSwitchAccount = onSwitchAccount
        self.onSignOut = onSignOut
        self.openExternalURL = openExternalURL
        self.onVisitPost = onVisitPost
        self.toggleWatchLater = toggleWatchLater
        self.isWatchLater = isWatchLater
        self.authorNote = authorNote
        self.saveAuthorNote = saveAuthorNote
        self.overrideList = overrideList
        self.onSelectDetailPost = onSelectDetailPost
    }

    private func routeURL(_ url: URL) {
        if let xRoute = ReaderXRoute.parse(url) {
            switch xRoute {
            case .post(let id): path.append(.post(id))
            case .author(let handle): path.append(.author(handle, false))
            case .search(let query): path.append(.search(query))
            }
            return
        }
        if let openExternalURL {
            openExternalURL(url)
        } else {
            UIApplication.shared.open(url)
        }
    }

    private func saveCardImages(_ urls: [URL]) {
        guard let saver = mediaSaver, !savingImages, !urls.isEmpty else { return }
        let accountToken = saver.currentAccountToken()
        savingImages = true
        showSaveToast(ReaderMediaSaveFeedback(success: true, message: "正在保存原图…"))
        Task { @MainActor in
            defer { savingImages = false }
            let feedback = await saver.saveImages(urls, accountToken: accountToken)
            guard saver.currentAccountToken() == accountToken else { return }
            showSaveToast(feedback)
        }
    }

    private func showSaveToast(_ feedback: ReaderMediaSaveFeedback) {
        let token = UUID()
        saveToastToken = token
        saveToast = feedback
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if saveToastToken == token { saveToast = nil }
        }
    }

    private var actions: ReaderActions {
        ReaderActions(style: style,
                      open: {
                          if let onSelectDetailPost {
                              onSelectDetailPost($0)
                          } else {
                              path.append(.post($0))
                          }
                      },
                      profile: { path.append(.author($0.author.handle, $0.id.hasPrefix("file:"))) },
                      media: { media, index in
                          playback.present(media[index], active: UIApplication.shared.applicationState == .active)
                          gallery = GallerySelection(media: media, index: index)
                      },
                      save: store.toggleSaved,
                      openPostMedia: { media, index, sourcePermalink in
                          playback.present(media[index], active: UIApplication.shared.applicationState == .active)
                          gallery = GallerySelection(media: media, index: index, sourcePermalink: sourcePermalink)
                      },
                      interact: store.writer == nil ? nil : { post, action in
                          if request == nil { request = ReaderInteractionRequest(post: post, action: action) }
                      },
                      openAuthor: { path.append(.author($0, false)) },
                      openSearch: { path.append(.search($0)) },
                      openExternalURL: openExternalURL,
                      onVisitPost: onVisitPost,
                      toggleWatchLater: toggleWatchLater.map { toggle in
                          { post in
                              let added = toggle(post)
                              showSaveToast(ReaderMediaSaveFeedback(
                                  success: true,
                                  message: added ? "已加入稍后看（可在媒体中心查看）" : "已移出稍后看"
                              ))
                          }
                      },
                      isWatchLater: isWatchLater,
                      translate: store.canTranslate ? { store.toggleTranslation(for: $0) } : nil,
                      cancelTranslate: store.canTranslate ? { store.cancelTranslation($0) } : nil,
                      saveImages: mediaSaver == nil ? nil : { saveCardImages($0) },
                      openSignIn: signInSheet == nil ? nil : { showSignIn = true },
                      playback: playback,
                      peekAuthor: { peekedAuthor = $0 },
                      votePoll: { post, choice in
                          Task { _ = await store.votePollOptimistic(post, choice: choice) }
                      },
                      deletePost: { post in pendingDeletePost = post },
                      canDeletePost: { post in
                          if store.isOwnAuthor(post.author) { return true }
                          guard let viewer = store.writer?.viewer,
                                let authorID = post.author.userID else { return false }
                          return viewer == authorID
                      },
                      shareCard: { post, quoted in
                          shareCardPayload = (post, quoted)
                      },
                      selectText: { post in
                          selectedTextPost = post
                      },
                      summarizeText: translator == nil ? nil : { text in
                          aiTextTask = NXTextAITask(text: text, mode: .summarize)
                      },
                      shouldOfferTranslation: { post in
                          store.shouldOfferTranslation(for: post)
                      },
                      autoTranslateOnDwell: { post in
                          store.autoTranslateIfNeeded(for: post)
                      },
                      openFollowers: { handle, uid in
                          path.append(.followers(handle: handle, userID: uid))
                      },
                      openFollowing: { handle, uid in
                          path.append(.following(handle: handle, userID: uid))
                      },
                      authorNote: authorNote,
                      saveAuthorNote: saveAuthorNote,
                      toggleFollow: { uid, handle, currentlyFollowing in
                          Task {
                              _ = await store.toggleFollowOptimistic(
                                  userID: uid,
                                  handle: handle,
                                  currentlyFollowing: currentlyFollowing
                              )
                          }
                      },
                      openDirectMessages: { showDM = true })
    }

    private func profileToolbarButton(
        title: String,
        systemImage: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .medium))
                .imageScale(.medium)
                .frame(width: 32, height: 32, alignment: .center)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(nxL(title))
        .accessibilityIdentifier(identifier)
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let list = overrideList {
                    ReaderLivePage(store: store, actions: actions, section: .list(id: list.id, name: list.name))
                        .navigationTitle(list.name)
                } else {
                    switch tab {
                    case .home:
                        let isHomeRootVisible = isSelectedTab && path.isEmpty && gallery == nil
                            && request == nil && !showAppSettings && !showLibrary
                            && !showHistory && !showSnapshots
                            && !showSignIn && !showTransfers && !showDM
                            && peekedAuthor == nil && selectedTextPost == nil
                            && shareCardPayload == nil && aiTextTask == nil
                        ReaderHome(store: store, actions: actions, exit: exit, reset: reset,
                                   appearance: { path.append(.appearance) },
                                   isVisibleRoot: isHomeRootVisible,
                                   accounts: accounts, onSwitchAccount: onSwitchAccount, onSignOut: onSignOut,
                                   openSettings: settingsSheet == nil ? nil : { showAppSettings = true },
                                   openLibrary: librarySheet == nil ? nil : { showLibrary = true },
                                   openHistory: historySheet == nil ? nil : { showHistory = true },
                                   openSnapshots: snapshotsSheet == nil ? nil : { showSnapshots = true },
                                   openTransfers: transfersSheet == nil ? nil : { showTransfers = true },
                                   openList: { list in path.append(.list(id: list.id, name: list.name)) })
                    case .search:
                        ReaderSearch(store: store, actions: actions, active: isSelectedTab)
                    case .notifications:
                        ReaderNotifications(store: store, actions: actions, active: isSelectedTab)
                    case .bookmarks:
                        ReaderLivePage(store: store, actions: actions, section: .bookmarks, active: isSelectedTab)
                            .navigationTitle("书签")
                    case .profile:
                        ReaderProfile(store: store, actions: actions, handle: store.canBrowse ? "" : "yizhou",
                                      imported: false, active: isSelectedTab)
                            .toolbar {
                                ToolbarItem(placement: .topBarTrailing) {
                                    HStack(alignment: .center, spacing: 4) {
                                        if historySheet != nil {
                                            profileToolbarButton(
                                                title: "浏览历史",
                                                systemImage: "clock",
                                                identifier: "reader.profileHistory"
                                            ) { showHistory = true }
                                        }
                                        if librarySheet != nil {
                                            profileToolbarButton(
                                                title: "媒体中心",
                                                systemImage: "square.grid.2x2",
                                                identifier: "reader.profileLibrary"
                                            ) { showLibrary = true }
                                        }
                                        if settingsSheet != nil {
                                            profileToolbarButton(
                                                title: "应用设置",
                                                systemImage: "gearshape",
                                                identifier: "reader.profileSettings"
                                            ) { showAppSettings = true }
                                        }
                                        profileToolbarButton(
                                            title: "阅读外观",
                                            systemImage: "textformat.size",
                                            identifier: "reader.profileAppearance"
                                        ) { path.append(.appearance) }
                                    }
                                    .fixedSize()
                                }
                            }
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: ReaderRoute.self) { route in
                switch route {
                case .post(let id):
                    ReaderDetail(store: store, id: id, actions: actions)
                case .author(let handle, let imported):
                    ReaderProfile(store: store, actions: actions, handle: handle, imported: imported)
                case .search(let query):
                    ReaderSearch(store: store, actions: actions, initialQuery: query)
                case .list(let id, let name):
                    ReaderLivePage(store: store, actions: actions, section: .list(id: id, name: name))
                        .navigationTitle(name)
                case .followers(let handle, let userID):
                    ReaderLivePage(store: store, actions: actions, section: .followers(handle: handle, userID: userID))
                        .navigationTitle("@\(handle) 的关注者")
                case .following(let handle, let userID):
                    ReaderLivePage(store: store, actions: actions, section: .following(handle: handle, userID: userID))
                        .navigationTitle("@\(handle) 正在关注")
                case .appearance:
                    ReaderAppearance()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nxTabReselected)) { note in
            guard isSelectedTab, (note.object as? String) == tab.rawValue else { return }
            if !path.isEmpty {
                path.removeAll()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nxRouteURL)) { note in
            guard isSelectedTab, let url = note.object as? URL else { return }
            showAppSettings = false
            showLibrary = false
            showHistory = false
            showSnapshots = false
            snapshotsAfterSettings = false
            showTransfers = false
            gallery = nil
            routeURL(url)
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("NX.open.history.post"))) { note in
            guard isSelectedTab, let url = note.object as? URL else { return }
            showAppSettings = false
            showLibrary = false
            showHistory = false
            showSnapshots = false
            snapshotsAfterSettings = false
            showTransfers = false
            gallery = nil
            routeURL(url)
        }
        .overlay(alignment: .bottom) {
            let activeFeedback = store.actionFeedback
            if saveToast != nil || activeFeedback != nil || activeTransfer != nil {
                VStack(spacing: 8) {
                    if let saveToast {
                        Label(saveToast.message, systemImage: saveToast.success ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(.regularMaterial, in: Capsule())
                            .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
                            .accessibilityIdentifier("reader.saveToast")
                            .transition(.opacity)
                    } else if let feedback = activeFeedback {
                        Label(feedback.message, systemImage: feedback.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(feedback.isError ? .red : .primary)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(.regularMaterial, in: Capsule())
                            .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
                            .transition(.opacity)
                    }
                    if let activeTransfer {
                        ReaderActiveTransferPill(
                            banner: activeTransfer,
                            accent: style.tint,
                            onDarkOverlay: false,
                            onTap: transfersSheet == nil ? nil : { showTransfers = true },
                            onCancel: cancelActiveTransfer
                        )
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 14)
            }
        }
        .modifier(ReaderInteractionPresenter(store: store, request: $request, open: actions.open))
        .fullScreenCover(item: $gallery, onDismiss: {
            if let pending = pendingAITextTaskAfterGallery {
                pendingAITextTaskAfterGallery = nil
                aiTextTask = pending
            }
        }) {
            ReaderGallery(
                selection: $0,
                playback: playback,
                mediaSaver: mediaSaver,
                activeTransfer: activeTransfer,
                transfersSheet: transfersSheet,
                onTranslateText: translator == nil ? nil : { text in
                    pendingAITextTaskAfterGallery = NXTextAITask(text: text, mode: .translate)
                },
                onSummarizeText: translator == nil ? nil : { text in
                    pendingAITextTaskAfterGallery = NXTextAITask(text: text, mode: .summarize)
                }
            )
        }
        .sheet(isPresented: Binding(get: { peekedAuthor != nil }, set: { if !$0 { peekedAuthor = nil } })) {
            if let author = peekedAuthor {
                NXAuthorQuickPeekSheet(author: author, store: store, actions: actions) {
                    path.append(.author(author.handle, false))
                }
            }
        }
        .sheet(item: $selectedTextPost) { post in
            NXTextSelectionSheet(text: post.readingText.isEmpty ? post.text : post.readingText, authorHandle: post.author.handle)
        }
        .sheet(isPresented: Binding(get: { shareCardPayload != nil }, set: { if !$0 { shareCardPayload = nil } })) {
            if let payload = shareCardPayload {
                NXShareCardSheet(post: payload.post, quoted: payload.quoted, surface: style.surface, tint: style.tint)
            }
        }
        .sheet(item: $aiTextTask) { task in
            if let translator {
                NXTextAISheet(task: task, translator: translator, tint: style.tint)
            }
        }
        .sheet(isPresented: $showDM) {
            NXDirectMessagesSheet()
        }
        .alert("确认删除这条帖子？", isPresented: Binding(get: { pendingDeletePost != nil }, set: { if !$0 { pendingDeletePost = nil } })) {
            Button("删除帖子", role: .destructive) {
                if let target = pendingDeletePost {
                    pendingDeletePost = nil
                    Task { _ = await store.deleteOwnPost(target) }
                }
            }
            Button("取消", role: .cancel) { pendingDeletePost = nil }
        } message: {
            Text("删除后将从你的 X 账号永久移除，无法撤销。")
        }
        .sheet(isPresented: $showAppSettings, onDismiss: {
            if snapshotsAfterSettings {
                snapshotsAfterSettings = false
                showSnapshots = true
            }
        }) {
            if let settingsSheet {
                settingsSheet({ url in
                    showAppSettings = false
                    routeURL(url)
                }, {
                    snapshotsAfterSettings = true
                })
                .presentationCornerRadius(24)
            }
        }
        .sheet(isPresented: $showLibrary) {
            if let librarySheet {
                librarySheet { url in
                    showLibrary = false
                    routeURL(url)
                }
                .presentationCornerRadius(24)
            }
        }
        .sheet(isPresented: $showHistory) {
            if let historySheet {
                historySheet { url in
                    showHistory = false
                    routeURL(url)
                }
                .presentationCornerRadius(24)
            }
        }
        .sheet(isPresented: $showSnapshots) {
            if let snapshotsSheet {
                snapshotsSheet(store.currentHomeSnapshotEntries()) { url in
                    showSnapshots = false
                    routeURL(url)
                }
                .presentationDetents([.large, .medium])
                .presentationCornerRadius(24)
            }
        }
        .sheet(isPresented: $showTransfers) {
            if let transfersSheet {
                transfersSheet()
                    .presentationCornerRadius(24)
            }
        }
        .sheet(isPresented: $showSignIn, onDismiss: {
            if recoverAfterSignIn {
                recoverAfterSignIn = false
                showSaveToast(ReaderMediaSaveFeedback(success: true, message: "X 会话已更新，正在刷新内容…"))
                Task { await store.recoverAfterSignIn() }
            }
        }) {
            if let signInSheet {
                signInSheet {
                    recoverAfterSignIn = true
                }
                .presentationCornerRadius(24)
            }
        }
        .onChange(of: store.lane) { _, _ in playback.stopInline() }
        .onChange(of: path) { _, _ in playback.stopInline() }
        .onChange(of: request != nil || showAppSettings || showLibrary || showHistory || showSnapshots || showSignIn || showTransfers) { _, showing in if showing { playback.stopInline() } }
        .onDisappear { playback.stopInline() }
    }
}

private struct ReaderHome: View {
    @ObservedObject var store: ReaderStore
    let actions: ReaderActions
    let exit: () -> Void
    let reset: () -> Void
    let appearance: () -> Void
    var isVisibleRoot: Bool = true
    var accounts: [ReaderAccountSummary] = []
    var onSwitchAccount: ((String) -> Void)? = nil
    var onSignOut: (() -> Void)? = nil
    var openSettings: (() -> Void)? = nil
    var openLibrary: (() -> Void)? = nil
    var openHistory: (() -> Void)? = nil
    var openSnapshots: (() -> Void)? = nil
    var openTransfers: (() -> Void)? = nil
    var openList: ((ReaderListSummary) -> Void)? = nil
    @State private var scrollRequests = [ReaderLane: Int]()
    @State private var scrollTargetIDs = [ReaderLane: String?]()
    @State private var headerCollapsed = false
    @State private var confirmExit = false
    @State private var confirmSignOut = false
    @State private var composing = false
    @State private var composeOpenPhotos = false
    @State private var composeStartThread = false
    @State private var showListManager = false
    @State private var keyboardCursorIndex: Int = 0
    @State private var confirmReset = false
    @State private var confirmClear = false
    @State private var failureArmed = false
    @State private var showFiles = false
    @State private var importing = false
    @State private var showDiagnostics = false
    @State private var openSettingsAfterDiagnostics = false
    @State private var bootstrapStatus: ReaderBootstrapStatus?
    @State private var imageCacheStats: (files: Int, bytes: Int64) = (0, 0)
    @State private var showingErrorPill = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var online = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var underline

    private var columns: [ReaderLane] {
        ReaderLane.allCases.filter { $0 != .imported || !store.imported.isEmpty }
    }

    private var currentState: ReaderTimeline { store.state(for: store.lane) }
    private struct Update: Equatable {
        let lane: ReaderLane
        let count: Int
        let failure: ReaderFailure?
    }
    private var isNetworkLane: Bool {
        store.lane == .following || store.lane == .recommended
    }

    private var visibleFeed: ReaderLane? {
        guard store.isLive, isVisibleRoot, isNetworkLane, scenePhase == .active,
              !showDiagnostics, !composing, !showListManager else { return nil }
        return store.lane
    }

    private func observeNetwork() async {
        guard store.isLive else { return }
        let monitor = NWPathMonitor()
        let (changes, continuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        monitor.pathUpdateHandler = { continuation.yield($0.status == .satisfied) }
        monitor.start(queue: DispatchQueue(label: "org.nx.reader.network"))
        defer {
            monitor.cancel()
            continuation.finish()
            online = false
        }
        for await available in changes {
            guard !Task.isCancelled else { return }
            online = available
        }
    }

    private func checkWhileReading(_ column: ReaderLane?) async {
        guard let column else { return }
        await store.checkTimeline(column, on: .visible)
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            await store.checkTimeline(column, on: .interval)
        }
    }

    private func scrollToTop(oldestUnread: Bool = false) {
        store.dismissResume(in: store.lane)
        let targetID: String?
        if oldestUnread, isNetworkLane, currentState.newCount > 0, !currentState.entries.isEmpty {
            let idx = min(currentState.entries.count - 1, max(0, currentState.newCount - 1))
            targetID = currentState.entries[idx].id
        } else {
            targetID = nil
        }
        store.clearNewCount(store.lane)
        scrollTargetIDs[store.lane] = targetID
        scrollRequests[store.lane, default: 0] += 1
        withAnimation(.easeOut(duration: 0.18)) { headerCollapsed = false }
    }

    private var unreadAuthors: [ReaderPost.Author] {
        guard currentState.newCount > 0 else { return [] }
        var seen = Set<String>()
        var authors = [ReaderPost.Author]()
        for entry in currentState.entries.prefix(min(currentState.newCount, 12)) {
            guard let post = store.post(entry.postID),
                  seen.insert(post.author.handle.lowercased()).inserted else { continue }
            authors.append(post.author)
            if authors.count == 3 { break }
        }
        return authors
    }

    private func handleKeyboardCommand(_ raw: String) {
        guard let cmd = NXKeyboardShortcutAction(rawValue: raw) else { return }
        let visibleEntries = store.filteredEntries(in: store.lane)
        switch cmd {
        case .nextPost:
            guard !visibleEntries.isEmpty else { return }
            keyboardCursorIndex = min(visibleEntries.count - 1, keyboardCursorIndex + 1)
            let entry = visibleEntries[keyboardCursorIndex].entry
            scrollTargetIDs[store.lane] = entry.id
            scrollRequests[store.lane, default: 0] += 1
        case .prevPost:
            guard !visibleEntries.isEmpty else { return }
            keyboardCursorIndex = min(visibleEntries.count - 1, max(0, keyboardCursorIndex - 1))
            let entry = visibleEntries[keyboardCursorIndex].entry
            scrollTargetIDs[store.lane] = entry.id
            scrollRequests[store.lane, default: 0] += 1
        case .like, .reply, .repost, .bookmark:
            guard visibleEntries.indices.contains(keyboardCursorIndex),
                  let post = store.post(visibleEntries[keyboardCursorIndex].entry.postID) else { return }
            let kind: ReaderInteraction = cmd == .like ? .like : (cmd == .reply ? .reply : (cmd == .repost ? .repost : .bookmark))
            actions.interact?(post, kind)
        case .compose:
            if store.writer != nil {
                composeOpenPhotos = false
                composeStartThread = false
                composing = true
            }
        case .refresh:
            if isNetworkLane {
                Task { await store.refresh(store.lane) }
            }
        case .search, .togglePlay, .dismiss:
            break
        }
    }

    private func choose(_ column: ReaderLane) {
        guard store.lane != column else { return }
        // The page controller can advance twice if its animated transition overlaps
        // the first replacement of a placeholder with the loaded list.
        store.choose(column)
        if column == .following || column == .recommended {
            Task { await store.start(column) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !headerCollapsed {
                header
                if store.canBrowse && !store.pinnedLists.isEmpty {
                    pinnedListsBar
                }
                Divider()
            }
            if isNetworkLane && store.contentFilter.isActive {
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal.decrease.circle.fill")
                        .font(.caption)
                        .foregroundStyle(actions.style.tint)
                    Text("已筛选：\(store.contentFilter.summaryLabel)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let openSettings {
                        Button("调整", action: openSettings)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(actions.style.tint)
                    }
                }
                .padding(.horizontal, ReaderStyle.margin)
                .padding(.vertical, 6)
                .background(actions.style.surface.elevatedSurface.opacity(0.65))
                .accessibilityIdentifier("reader.filterBanner")
                Divider()
            }
            TabView(selection: Binding(get: { store.lane }, set: choose)) {
                ForEach(columns, id: \.self) { column in
                    ZStack { lane(column) }
                        .environment(\.colorScheme, actions.style.scheme)
                        .environment(\.dynamicTypeSize, actions.style.typeSize)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .tag(column)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .sensoryFeedback(.selection, trigger: store.lane)
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    if isNetworkLane && !currentState.entries.isEmpty && currentState.newCount > 0 {
                        // Persistent floating pill with micro-avatars: stays visible until user taps or scrolls to top!
                        NXNewPostsPill(
                            count: currentState.newCount,
                            authors: unreadAuthors,
                            tint: actions.style.tint,
                            onTint: actions.style.onTint
                        ) {
                            scrollToTop(oldestUnread: true)
                        }
                        .transition(.move(edge: .top).combined(with: .opacity))
                    } else if showingErrorPill && currentState.failure != nil && !currentState.entries.isEmpty {
                        updatePill
                    } else if let id = currentState.resumePostID {
                        resumePill(id)
                    }
                    if let recovery = store.refreshRecoveryBanner, recovery.lane == store.lane, let openSnapshots {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            store.dismissRefreshRecoveryBanner()
                            openSnapshots()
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
                                    .foregroundStyle(actions.style.onTint)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(actions.style.tint, in: Capsule())
                            }
                            .padding(.leading, 12)
                            .padding(.trailing, 8)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                            .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("reader.refreshRecoveryBanner")
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .padding(.top, 10)
                .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85), value: store.refreshRecoveryBanner)
            }
            .overlay(alignment: .bottomTrailing) {
                if store.writer != nil {
                    composeFAB
                }
            }
            .task(id: Update(lane: store.lane, count: currentState.newCount, failure: currentState.failure)) {
                showingErrorPill = currentState.failure != nil
                guard showingErrorPill else { return }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { showingErrorPill = false }
            }
        }
        .background(actions.style.surface.canvasBackground)
        .toolbar(.hidden, for: .navigationBar)
        .onReceive(NotificationCenter.default.publisher(for: .nxTabReselected)) { note in
            guard (note.object as? String) == ReaderTab.home.rawValue else { return }
            scrollToTop()
            if isNetworkLane {
                let stale = currentState.checkedAt.map { Date().timeIntervalSince($0) >= 30 } ?? true
                if currentState.failure != nil || stale {
                    let lane = store.lane
                    Task {
                        if await store.shouldDeferBackgroundRequest(for: lane) { return }
                        await store.refresh(lane)
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nxKeyboardCommand)) { note in
            if let raw = note.object as? String { handleKeyboardCommand(raw) }
        }
        .onChange(of: composing || showDiagnostics) { _, showing in
            if showing { actions.playback?.stopInline() }
        }
        .task { await observeNetwork() }
        .task(id: online ? visibleFeed : nil) {
            await checkWhileReading(online ? visibleFeed : nil)
        }
        .onChange(of: store.lane) { _, _ in
            keyboardCursorIndex = 0
        }
        .sheet(isPresented: $showDiagnostics, onDismiss: {
            if openSettingsAfterDiagnostics {
                openSettingsAfterDiagnostics = false
                openSettings?()
            }
        }) { diagnostics }
        .sheet(isPresented: $showListManager) {
            NXListManagerSheet(store: store, tint: actions.style.tint)
        }
        .sheet(isPresented: $composing) {
            if let writer = store.writer {
                ReaderComposer(
                    writer: writer,
                    store: store,
                    parent: nil,
                    openPhotosInitially: composeOpenPhotos,
                    startAsThread: composeStartThread,
                    open: actions.open
                )
            }
        }
        .onChange(of: currentState.failure) { _, failure in
            if failure == .sample { failureArmed = false }
        }
        .alert("切换到网页版（兜底）？", isPresented: $confirmExit) {
            Button("切换到网页版", action: exit)
            Button("取消", role: .cancel) {}
        } message: {
            Text(store.isLive ? "将加载增强网页兜底模式，可随时在「设置 → 返回原生模式」切回。已识别账号的阅读位置和视频进度保留在本机。" :
                "将加载增强网页兜底模式。本地收藏和阅读进度保留在本机。")
        }
        .alert("退出当前 X 登录？", isPresented: $confirmSignOut) {
            Button("退出登录", role: .destructive) { onSignOut?() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清除当前容器的 X 登录 Cookie 并重置本次会话缓存。本机稍后看与历史记录不受影响。")
        }
    }

    @ViewBuilder private func lane(_ column: ReaderLane) -> some View {
        let network = column == .following || column == .recommended
        let state = store.state(for: column)
        if store.canBrowse && (column == .media || column == .saved) {
            ReaderLivePage(store: store, actions: actions, section: column == .media ? .media : .bookmarks,
                           active: store.lane == column, scrollRequest: scrollRequests[column] ?? 0)
        } else if network && state.entries.isEmpty {
            if let failure = state.failure {
                ContentUnavailableView {
                    Label(failure.message, systemImage: failure.needsSignIn ? "person.crop.circle.badge.exclamationmark" : "exclamationmark.circle")
                } actions: {
                    if failure.needsSignIn, let openSignIn = actions.openSignIn {
                        Button("登录 X 账号", action: openSignIn)
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("reader.\(column.rawValue).signIn")
                    }
                    Button("重试") { Task { await store.retry(column) } }
                        .accessibilityIdentifier("reader.\(column.rawValue).retry")
                    if let openSnapshots {
                        Button("查看首页快照", action: openSnapshots)
                            .accessibilityIdentifier("reader.\(column.rawValue).snapshots")
                    }
                }
            } else if state.pending != nil {
                ZStack(alignment: .bottom) {
                    NXSkeletonFeed(surface: actions.style.surface)
                    if store.isLive {
                        Button("取消加载") { store.cancelTimeline(column) }
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(.regularMaterial, in: Capsule())
                            .padding(.bottom, 24)
                            .accessibilityIdentifier("reader.\(column.rawValue).cancel")
                    }
                }
            } else if state.hasLoaded {
                ScrollView {
                    ContentUnavailableView {
                        Label("暂时没有帖子", systemImage: "text.bubble")
                    } actions: { Button("刷新") { Task { await store.refresh(column) } } }
                    .padding(.top, 80)
                }
                .refreshable { await Task { await store.refresh(column) }.value }
            } else {
                Button("加载时间线") { Task { await store.start(column) } }
            }
        } else if network && !state.entries.isEmpty && store.filteredEntries(in: column).isEmpty {
            ContentUnavailableView {
                Label("当前筛选条件下暂无显示帖子", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("已加载 \(state.entries.count) 条动态，均被当前阅读筛选或屏蔽规则隐藏。")
            } actions: {
                if let openSettings {
                    Button("调整筛选与屏蔽规则", action: openSettings)
                        .buttonStyle(.borderedProminent)
                }
                if state.next != nil {
                    Button("继续加载下一页") { Task { await store.more(column) } }
                }
            }
            .accessibilityIdentifier("reader.filteredEmpty")
        } else if column == .saved && store.saved.isEmpty {
            ContentUnavailableView("暂无本地收藏", systemImage: "star",
                                   description: Text("点帖子下方的星标，保存到本机。"))
        } else {
            ReaderList(
                store: store,
                actions: actions,
                column: column,
                scrollRequest: scrollRequests[column] ?? 0,
                scrollTargetID: scrollTargetIDs[column] ?? nil,
                onScrollCollapse: { collapsed in
                    if headerCollapsed != collapsed {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            headerCollapsed = collapsed
                        }
                    }
                }
            )
        }
    }

    private var pinnedListsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.pinnedLists) { list in
                    Button {
                        openList?(list)
                    } label: {
                        Label(list.name, systemImage: "list.bullet.rectangle")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(actions.style.surface.primaryInk)
                            .padding(.horizontal, 11).padding(.vertical, 6)
                            .background(actions.style.surface.elevatedSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    showListManager = true
                } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(actions.style.tint)
                        .frame(width: 26, height: 26)
                        .background(actions.style.tint.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("管理固定列表")
            }
            .padding(.horizontal, ReaderStyle.margin)
            .padding(.bottom, 7)
        }
        .frame(maxWidth: 720)
    }

    private var composeFAB: some View {
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            composeOpenPhotos = false
            composeStartThread = false
            composing = true
        } label: {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(actions.style.onTint)
                .frame(width: 54, height: 54)
                .background(actions.style.tint.gradient, in: Circle())
                .shadow(color: actions.style.tint.opacity(0.35), radius: 10, y: 5)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                composeOpenPhotos = false
                composeStartThread = false
                composing = true
            } label: {
                Label("写新帖子 / 草稿箱", systemImage: "square.and.pencil")
            }
            Button {
                composeOpenPhotos = true
                composeStartThread = false
                composing = true
            } label: {
                Label("快捷发图 / 视频", systemImage: "photo.on.rectangle.angled")
            }
            Button {
                composeOpenPhotos = false
                composeStartThread = true
                composing = true
            } label: {
                Label("写多条串推", systemImage: "text.badge.plus")
            }
        }
        .opacity(headerCollapsed ? 0.82 : 1.0)
        .padding(.trailing, 18)
        .padding(.bottom, 18)
        .accessibilityLabel("写新帖子")
        .accessibilityHint("轻点发帖，长按打开草稿箱、快捷发图或串推")
        .accessibilityIdentifier("reader.fabCompose")
    }

    private var header: some View {
        HStack(spacing: 5) {
            Menu {
                if let openLibrary {
                    Button(action: openLibrary) { Label("媒体中心", systemImage: "square.grid.2x2") }
                        .accessibilityIdentifier("reader.library")
                }
                if let openHistory {
                    Button(action: openHistory) { Label("浏览历史", systemImage: "clock") }
                        .accessibilityIdentifier("reader.history")
                }
                if let openSnapshots {
                    Button(action: openSnapshots) { Label("首页快照", systemImage: "arrow.uturn.backward.circle") }
                        .accessibilityIdentifier("reader.snapshots")
                }
                if let openSettings {
                    Button(action: openSettings) { Label("应用设置", systemImage: "gearshape") }
                        .accessibilityIdentifier("reader.appSettings")
                }
                if let openTransfers {
                    Button(action: openTransfers) { Label("下载与传输", systemImage: "arrow.down.circle") }
                        .accessibilityIdentifier("reader.transfers")
                }
                Button(action: appearance) { Label("阅读外观与手势", systemImage: "textformat.size") }
                if store.canBrowse {
                    Button { showListManager = true } label: { Label("固定 X 列表", systemImage: "list.bullet.rectangle") }
                }
                if store.isLive, let openDM = actions.openDirectMessages {
                    Button(action: openDM) { Label("私信 (X 网页)", systemImage: "envelope") }
                        .accessibilityIdentifier("reader.dmShortcut")
                }
                if isNetworkLane {
                    Button {
                        let lane = store.lane
                        let retry = currentState.failure != nil
                        Task {
                            if retry { await store.retry(lane) }
                            else { await store.refresh(lane) }
                        }
                    } label: {
                        Label(currentState.failure == nil ? "刷新时间线" : "重试加载", systemImage: "arrow.clockwise")
                    }.disabled(currentState.pending != nil)
                }
                if store.isLive, let openSignIn = actions.openSignIn {
                    Button(action: openSignIn) {
                        Label("登录 / 验证 X 账号", systemImage: "person.crop.circle.badge.checkmark")
                    }
                    .accessibilityIdentifier("reader.signIn")
                }
                if accounts.count > 1, let onSwitchAccount {
                    Menu {
                        ForEach(accounts) { account in
                            Button {
                                onSwitchAccount(account.id)
                            } label: {
                                if account.isActive {
                                    Label(account.name, systemImage: "checkmark")
                                } else {
                                    Text(account.name)
                                }
                            }
                        }
                    } label: {
                        Label("切换账号", systemImage: "person.2")
                    }
                }
                if store.isLive, onSignOut != nil {
                    Button(role: .destructive) { confirmSignOut = true } label: {
                        Label("退出当前 X 登录", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                    .accessibilityIdentifier("reader.signOut")
                }
                Divider()
                Button { showDiagnostics = true } label: { Label("阅读诊断", systemImage: "waveform.path.ecg") }
                Button { confirmExit = true } label: { Label("网页版（兜底）", systemImage: "safari") }
            } label: {
                HStack(spacing: 2) {
                    Text("NX").font(.system(size: 21, weight: .black, design: .rounded)).italic()
                        .tracking(-1).foregroundStyle(actions.style.accent.color)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                }.frame(minWidth: 46, minHeight: 46).contentShape(Rectangle())
            }
            .accessibilityLabel("NX 菜单").accessibilityIdentifier("reader.options")
            HStack(spacing: 0) {
                ForEach(columns, id: \.self) { column in
                    let selected = column == store.lane
                    let count = store.state(for: column).newCount
                    Button {
                        if selected { scrollToTop() } else { choose(column) }
                    } label: {
                        Text(column.title)
                            .font(.callout.weight(selected ? .bold : .medium))
                            .lineLimit(1).minimumScaleFactor(0.75)
                            .foregroundStyle(selected ? Color.primary : ReaderStyle.subdued)
                            .overlay(alignment: .topTrailing) {
                                if count > 0 {
                                    Circle().fill(actions.style.accent.color).frame(width: 6, height: 6)
                                        .offset(x: 7, y: -1)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 49)
                            .contentShape(Rectangle())
                            .overlay(alignment: .bottom) {
                                if selected {
                                    Capsule().fill(actions.style.accent.color).frame(width: 26, height: 3)
                                        .matchedGeometryEffect(id: "selection", in: underline)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityValue(count > 0 ? "\(count) 条新动态" : "")
                    .accessibilityHint(selected ? "回到顶部" : "切换分栏")
                    .accessibilityIdentifier("reader.lane." + column.rawValue)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: store.lane)
            Menu {
                Section("信息流筛选") {
                    ForEach(ReaderContentFilter.FeedKind.allCases, id: \.self) { kind in
                        Button {
                            var next = store.contentFilter
                            next.feedKind = kind
                            store.updateContentFilter(next)
                        } label: {
                            if store.contentFilter.feedKind == kind {
                                Label(kind.label, systemImage: "checkmark")
                            } else {
                                Text(kind.label)
                            }
                        }
                    }
                }
                if store.canBrowse {
                    Divider()
                    Button { showListManager = true } label: {
                        Label("固定列表分栏", systemImage: "list.bullet.rectangle.portrait")
                    }
                }
                if let openSettings {
                    Divider()
                    Button(action: openSettings) {
                        Label("屏蔽规则与筛选设置…", systemImage: "slider.horizontal.3")
                    }
                }
            } label: {
                let filtering = store.contentFilter.isActive
                Image(systemName: filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(filtering ? actions.style.accent.color : Color.secondary)
                    .frame(width: 44, height: 46)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("信息流筛选与列表")
            .accessibilityIdentifier("reader.quickFilter")
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, 10).frame(maxWidth: 720)
    }

    private func resumePill(_ id: String) -> some View {
        HStack(spacing: 0) {
            Button {
                guard currentState.resumePostID == id else { return }
                actions.open(id)
            } label: {
                Label("继续读上次的帖子", systemImage: "book")
                    .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    .padding(.leading, 16).padding(.trailing, 8)
            }
            .accessibilityIdentifier("reader.resumePost")
            Button {
                store.dismissResume(in: store.lane)
            } label: {
                Image(systemName: "xmark").font(.footnote.weight(.medium)).frame(width: 44, height: 44)
            }
            .accessibilityLabel("关闭继续阅读提示")
        }
        .buttonStyle(.plain)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
    }

    @ViewBuilder private var updatePill: some View {
        if isNetworkLane && !currentState.entries.isEmpty {
            Group {
                if let error = currentState.failure {
                    if error.needsSignIn, let openSignIn = actions.openSignIn {
                        Button(action: openSignIn) {
                            Label("会话已失效 · 重新登录", systemImage: "person.crop.circle.badge.checkmark")
                                .foregroundStyle(actions.style.onTint)
                                .padding(.horizontal, 14).padding(.vertical, 9)
                                .background(actions.style.tint, in: Capsule())
                        }
                        .accessibilityIdentifier("reader.pillSignIn")
                    } else {
                        Button {
                            let lane = store.lane
                            Task { await store.retry(lane) }
                        } label: {
                            Label(error.message + " · 重试", systemImage: "arrow.clockwise")
                                .padding(.horizontal, 14).padding(.vertical, 9)
                                .background(.regularMaterial, in: Capsule())
                        }
                    }
                } else if currentState.newCount > 0 {
                        Button(action: { scrollToTop(oldestUnread: true) }) {
                            Label("\(currentState.newCount) 条新动态", systemImage: "arrow.up")
                                .foregroundStyle(actions.style.onTint)
                                .padding(.horizontal, 14).padding(.vertical, 9)
                                .background(actions.style.tint, in: Capsule())
                        }
                        .accessibilityIdentifier("reader.new")
                }
            }
            .font(.subheadline.weight(.semibold)).buttonStyle(.plain)
            .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
            .transition(.opacity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: currentState.newCount)
        }
    }

    private var diagnostics: some View {
        NavigationStack {
            Form {
                Section("阅读来源") {
                    LabeledContent("模式", value: store.isLive ? "实时数据" : "离线样本")
                    ForEach([ReaderLane.recommended, .following], id: \.self) { lane in
                        let state = store.state(for: lane)
                        if let date = state.checkedAt {
                            LabeledContent(lane.title) {
                                Text(date, format: .dateTime.hour().minute().second())
                            }
                            let unique = Set(state.entries.map(\.id)).count
                            Text("已加载 \(state.entries.count) 条 · 续页 \(state.olderPageCount) 次 · 重复 \(state.entries.count - unique) 条")
                                .font(.footnote).foregroundStyle(.secondary)
                            if let delta = state.lastRefresh {
                                Text("新增 \(delta.added) 条 · 新发布 \(delta.published) · 转发 \(delta.reposts)")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if let latest = store.threads.values.compactMap({ thread in
                    thread.checkedAt.map { ($0, thread) }
                }).max(by: { $0.0 < $1.0 }) {
                    Section("最近一次回复检查") {
                        Text(latest.0, format: .dateTime.hour().minute().second())
                        Text("新增 \(latest.1.newlyVisibleReplies) · 新发直接回复 \(latest.1.freshReplies)")
                    }
                }
                if store.isLive {
                    Section("接口缓存与统一诊断") {
                        if let status = bootstrapStatus {
                            LabeledContent("接口注册表", value: status.cached ? "已本地缓存" : "未缓存")
                            if let syncedAt = status.syncedAt {
                                LabeledContent("缓存时间") {
                                    Text(syncedAt, format: .dateTime.month().day().hour().minute())
                                }
                            }
                            LabeledContent("已记录接口", value: "\(status.operationCount) 个")
                            if status.extraFeatureCount > 0 {
                                LabeledContent("自愈适配字段", value: "\(status.extraFeatureCount) 项")
                            }
                        }
                        Button("清理接口缓存") {
                            Task {
                                await store.clearBootstrapCache()
                                bootstrapStatus = await store.bootstrapStatus()
                            }
                        }
                        .accessibilityIdentifier("reader.clearBootstrapCache")
                        if openSettings != nil {
                            Button {
                                openSettingsAfterDiagnostics = true
                                showDiagnostics = false
                            } label: {
                                Label("打开应用设置与故障日志", systemImage: "doc.text.magnifyingglass")
                            }
                            .accessibilityIdentifier("reader.openDiagnosticsSettings")
                        }
                    }
                }
                Section("本机图片缓存") {
                    LabeledContent("缩略图缓存", value: "\(imageCacheStats.files) 个文件 · \(ByteCountFormatter.string(fromByteCount: imageCacheStats.bytes, countStyle: .file))")
                    Button("清理图片磁盘缓存") {
                        Task {
                            await ImageMemoryCache.shared.clearDiskCacheAsync()
                            imageCacheStats = await ImageMemoryCache.shared.diskCacheSummaryAsync()
                        }
                    }
                    .disabled(imageCacheStats.files == 0)
                    .accessibilityIdentifier("reader.clearImageCache")
                }
                Section("数据管理") {
                    #if DEBUG
                    if !store.isLive {
                        Button { showFiles = true } label: {
                            Label("导入 JSON 帖子", systemImage: "square.and.arrow.down")
                        }.disabled(importing)
                        if !store.imported.isEmpty {
                            Button("清空导入内容", role: .destructive) { confirmClear = true }
                        }
                        Button(failureArmed ? "已设置下次分页失败" : "模拟下次分页失败") {
                            Task {
                                await store.samples?.simulateNextPageFailure()
                                failureArmed = true
                            }
                        }.disabled(currentState.next == nil || failureArmed)
                    }
                    #endif
                    Button("重置阅读进度", role: .destructive) { confirmReset = true }
                }
            }
            .navigationTitle("阅读诊断").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { showDiagnostics = false } }
            .task {
                imageCacheStats = await ImageMemoryCache.shared.diskCacheSummaryAsync()
                if store.isLive {
                    bootstrapStatus = await store.bootstrapStatus()
                }
            }
        }
        .alert("重置阅读进度？", isPresented: $confirmReset) {
            Button("重置", role: .destructive) {
                do { try store.resetProgress(); reset() }
                catch { store.storageMessage = "重置失败，请稍后重试。" }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(store.isLive ? "将重置当前账号的阅读位置和视频进度，清空本次阅读的星标与搜索历史。X 书签不受影响。" :
                "将重置分页、各栏阅读位置和视频进度。保留收藏、导入的帖子和阅读外观。")
        }
        .alert("清空导入的帖子？", isPresented: $confirmClear) {
            Button("清空", role: .destructive) {
                do { try store.clearImports() }
                catch { store.storageMessage = "清空导入内容失败。" }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("同时移除这些帖子的本地收藏。原始 JSON 文件不受影响。") }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            importing = true
            Task {
                defer { importing = false }
                do {
                    let rows = try await ReaderImport.read(url)
                    try store.addImports(rows)
                    showDiagnostics = false
                    scrollToTop()
                } catch {
                    showDiagnostics = false
                    store.storageMessage = (error as? ReaderImport.Failure)?.errorDescription ?? "无法读取或保存该文件。"
                }
            }
        }
    }
}

// MARK: - Supporting NX 4.0 Sheets (Lists, Share Card, AI Text Summary/Translate, DM Shortcut)

private struct NXTextAITask: Identifiable {
    enum Mode { case translate, summarize }
    let id = UUID()
    let text: String
    let mode: Mode
}

private struct NXTextAISheet: View {
    let task: NXTextAITask
    let translator: any ReaderTranslator
    let tint: Color
    @Environment(\.dismiss) private var dismiss
    @State private var output = ""
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if loading {
                        HStack(spacing: 10) {
                            ProgressView().tint(tint)
                            Text(task.mode == .summarize ? "正在生成 AI 摘要…" : "正在翻译…")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 20)
                    } else if let error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.subheadline).foregroundStyle(.red)
                    } else {
                        Text(output)
                            .font(.body).lineSpacing(5)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("原文").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text(task.text).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(18)
            }
            .navigationTitle(task.mode == .summarize ? "AI 摘要" : "翻译结果")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("复制") {
                        UIPasteboard.general.string = output
                        dismiss()
                    }
                    .disabled(output.isEmpty)
                }
            }
            .task {
                do {
                    if task.mode == .summarize {
                        output = try await translator.summarize(text: task.text)
                    } else {
                        output = try await translator.translate(text: task.text).text
                    }
                } catch {
                    self.error = (error as? LocalizedError)?.errorDescription ?? ReaderFailure(error).message
                }
                loading = false
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct NXShareCardSheet: View {
    let post: ReaderPost
    let quoted: ReaderPost?
    let surface: NXSurfaceTheme
    let tint: Color
    @Environment(\.dismiss) private var dismiss
    @State private var cardImage: UIImage?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let cardImage {
                        Image(uiImage: cardImage)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
                            .padding(.horizontal, 16)
                    } else {
                        ProgressView("正在生成分享卡片…").padding(.vertical, 48)
                    }
                    if let cardImage {
                        ShareLink(
                            item: Image(uiImage: cardImage),
                            preview: SharePreview("\(post.author.name) 的帖子卡片", image: Image(uiImage: cardImage))
                        ) {
                            Label("分享或保存卡片图片", systemImage: "square.and.arrow.up")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 46)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(tint)
                        .padding(.horizontal, 20)
                    }
                }
                .padding(.vertical, 16)
            }
            .navigationTitle("帖子分享卡片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
            }
            .task {
                cardImage = NXShareablePostCardView.renderImage(
                    post: post, quoted: quoted, surface: surface, tint: tint
                )
            }
        }
        .presentationDetents([.large])
    }
}

private struct NXListManagerSheet: View {
    @ObservedObject var store: ReaderStore
    let tint: Color
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if store.loadingLists && store.availableLists.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在读取你的 X 列表…").foregroundStyle(.secondary)
                    }
                } else if store.availableLists.isEmpty {
                    ContentUnavailableView("暂无可固定的 X 列表", systemImage: "list.bullet.rectangle",
                                           description: Text("在 X 创建或关注列表后，可在此将其固定到首页顶部。"))
                } else {
                    Section("固定到首页顶部（最多 8 个）") {
                        ForEach(store.availableLists) { list in
                            let pinned = store.isListPinned(list.id)
                            Button {
                                store.togglePinnedList(list)
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 5) {
                                            Text(list.name).font(.body.weight(.semibold))
                                            if list.isPrivate {
                                                Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary)
                                            }
                                        }
                                        if let desc = list.description, !desc.isEmpty {
                                            Text(desc).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                        }
                                        Text("\(list.memberCount) 位成员").font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: pinned ? "pin.fill" : "pin")
                                        .foregroundStyle(pinned ? tint : .secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("管理固定列表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await store.loadOwnedLists() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .task { await store.loadOwnedLists() }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct NXDirectMessagesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerXPage) private var page

    var body: some View {
        NavigationStack {
            Group {
                if let url = URL(string: "https://x.com/messages"), let page {
                    page(url)
                } else if let url = URL(string: "https://x.com/messages") {
                    Link("在浏览器打开私信", destination: url)
                }
            }
            .navigationTitle("私信 (X)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationCornerRadius(24)
    }
}
