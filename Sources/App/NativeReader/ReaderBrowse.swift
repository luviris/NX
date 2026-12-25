import SwiftUI

struct ReaderAvatar: View {
    let handle: String
    let size: CGFloat
    var url: URL?
    @State private var loaded: (URL, UIImage)?

    private var targetPixels: Int { max(144, Int(ceil(size * 3))) }

    init(handle: String, size: CGFloat, url: URL? = nil) {
        self.handle = handle
        self.size = size
        self.url = url
        let px = max(144, Int(ceil(size * 3)))
        if let url, let hit = ImageMemoryCache.shared.image(for: url, maxPixelSize: px) {
            _loaded = State(initialValue: (url, hit))
        } else {
            _loaded = State(initialValue: nil)
        }
    }

    private var tint: Color {
        let colors: [Color] = [.indigo, .teal, .blue, .purple, .orange, .pink, .green]
        let seed = handle.lowercased().utf8.reduce(0) { ($0 * 31 + Int($1)) % colors.count }
        return colors[seed]
    }

    var body: some View {
        Circle().fill(tint.gradient)
            .frame(width: size, height: size)
            .overlay {
                if let (key, image) = loaded, key == url {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Text(handle.isEmpty ? "?" : String(handle.prefix(1)).uppercased())
                        .font(.system(size: size * 0.43, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                }
            }
            .clipShape(Circle())
            .overlay(Circle().stroke(.primary.opacity(0.07), lineWidth: 0.5))
            .accessibilityHidden(true)
            .task(id: url) {
                guard let url else { loaded = nil; return }
                let px = targetPixels
                if let hit = ImageMemoryCache.shared.image(for: url, maxPixelSize: px) {
                    loaded = (url, hit)
                    return
                }
                let image = await ImageMemoryCache.shared.readerThumbnail(url: url, pixels: px)
                guard !Task.isCancelled else { return }
                loaded = image.map { (url, $0) }
            }
    }
}

struct ReaderFilterBar<Value: Hashable>: View {
    let items: [(Value, String)]
    @Binding var selection: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var underline

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.0) { value, title in
                let selected = selection == value
                Button { selection = value } label: {
                    Text(title).font(.callout.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.primary : ReaderStyle.subdued)
                        .lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal, 8).padding(.vertical, 12)
                        .frame(maxWidth: .infinity, minHeight: 46).contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            if selected {
                                Capsule().fill(.tint).frame(width: 32, height: 3)
                                    .matchedGeometryEffect(id: "selected", in: underline)
                            }
                        }
                }
                .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background(alignment: .bottom) { Divider() }
        .nxSelectionFeedback(trigger: selection)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: selection)
    }
}

struct ReaderResults: View {
    @ObservedObject var store: ReaderStore
    let actions: ReaderActions
    let posts: [ReaderPost]
    var onNearEnd: (() -> Void)? = nil

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(posts.enumerated()), id: \.element.id) { index, post in
                ReaderCard(post: post, quoted: post.quotedID.flatMap(store.post),
                           saved: store.isSaved(post.id), actions: actions,
                           translation: store.translations[post.id],
                           translationHidden: store.hiddenTranslations.contains(post.id))
                    .onAppear {
                        if let onNearEnd, posts.count >= 8, index >= posts.count - 2 {
                            onNearEnd()
                        }
                    }
                Divider().padding(.leading, actions.style.textInset)
            }
        }
    }
}

/// A live page owns its result order and cursor. The store shares post updates with details.
struct ReaderLivePage: View {
    @ObservedObject var store: ReaderStore
    let actions: ReaderActions
    let section: ReaderSection
    var active = true
    var scrollRequest = 0
    @State private var profileTab = ReaderProfileTab.posts
    @State private var local = false
    @State private var bookmarkQuery = ""
    @State private var submittedBookmarkQuery = ""
    @State private var notificationFilter = ReaderNotice.Filter.all
    @State private var autoLoadedCursors = [ReaderSection: String]()
    @State private var lastAutoLoadMoreAt = [ReaderSection: Date]()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private var activeSection: ReaderSection {
        if case .profile(let handle, _) = section {
            return .profile(handle, tab: profileTab)
        }
        if section == .bookmarks, !submittedBookmarkQuery.isEmpty {
            return .bookmarkSearch(submittedBookmarkQuery)
        }
        return section
    }

    private var profileHeaderState: ReaderSectionState {
        if case .profile(let handle, _) = section {
            if let current = store.sections[activeSection], current.profile != nil { return current }
            if let base = store.sections[.profile(handle, tab: .posts)], base.profile != nil { return base }
            for tab in ReaderProfileTab.allCases {
                if let candidate = store.sections[.profile(handle, tab: tab)], candidate.profile != nil {
                    return candidate
                }
            }
        }
        return state
    }

    private func autoLoadMoreIfNeeded() {
        let targetSection = activeSection
        guard let cursor = state.next, !state.loading, state.failure == nil else { return }
        guard autoLoadedCursors[targetSection] != cursor else { return }
        let now = Date()
        if let last = lastAutoLoadMoreAt[targetSection], now.timeIntervalSince(last) < 1.5 {
            return
        }
        autoLoadedCursors[targetSection] = cursor
        lastAutoLoadMoreAt[targetSection] = now
        Task {
            if await store.isCoolingDown(for: targetSection) {
                autoLoadedCursors.removeValue(forKey: targetSection)
                return
            }
            await store.browse(targetSection, more: true)
        }
    }

    private var isMediaGrid: Bool {
        if case .profile(_, tab: .media) = activeSection { return true }
        return false
    }

    private var profileTabs: [(ReaderProfileTab, String)] {
        if case .profile(let handle, _) = section, handle == nil {
            return ReaderProfileTab.allCases.map { ($0, $0.title) }
        }
        return [ReaderProfileTab.posts, .replies, .media].map { ($0, $0.title) }
    }

    private var state: ReaderSectionState { store.sections[activeSection] ?? ReaderSectionState() }
    private var localBookmarks: Bool { section == .bookmarks && local }

    private var emptyTitle: String {
        switch activeSection {
        case .media: return nxL("这页关注动态暂无媒体")
        case .bookmarks: return local ? nxL("暂无本地稍后看") : nxL("暂无 X 书签")
        case .bookmarkSearch: return nxL("书签中没有匹配的内容")
        case .search: return nxL("没有找到相关帖子")
        case .accounts: return nxL("没有找到相关账号")
        case .followers: return nxL("暂无粉丝列表")
        case .following: return nxL("暂无关注列表")
        case .notifications: return nxL("暂无此类通知")
        case .list(_, let name): return nxLF("列表「%@」暂无新帖", name)
        case .explore: return nxL("暂无热门趋势")
        case .profile(_, tab: .media): return nxL("暂无媒体帖子")
        case .profile(_, tab: .replies): return nxL("暂无回复帖子")
        case .profile(_, tab: .likes): return nxL("暂无喜欢的帖子")
        case .profile: return nxL("暂无帖子")
        }
    }

    private var isAccountListSection: Bool {
        switch activeSection {
        case .accounts, .followers, .following: return true
        default: return false
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 1).id("begin")
                    heading
                    if localBookmarks {
                        if store.saved.isEmpty { empty }
                        ReaderResults(store: store, actions: actions, posts: store.saved.compactMap(store.post))
                    } else {
                        results
                    }
                }.frame(maxWidth: 720).frame(maxWidth: .infinity)
            }
            .coordinateSpace(name: "readerProfileScroll")
            .background(actions.style.surface.canvasBackground)
            .nxScrollBounceBehaviorAlways()
            .safeAreaInset(edge: .top, spacing: 0) {
                if section == .notifications {
                    ReaderNotificationTabs(filter: $notificationFilter)
                        .frame(maxWidth: 720).background(.bar)
                } else if section == .bookmarks {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("搜索 X 书签（支持按关键词过滤）", text: $bookmarkQuery)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .submitLabel(.search)
                            .onSubmit {
                                let trimmed = bookmarkQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                                submittedBookmarkQuery = trimmed
                                if !trimmed.isEmpty {
                                    autoLoadedCursors.removeValue(forKey: .bookmarkSearch(trimmed))
                                    Task { await store.browse(.bookmarkSearch(trimmed)) }
                                }
                            }
                            .nxOnChange(of: bookmarkQuery) { _, next in
                                if next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    submittedBookmarkQuery = ""
                                }
                            }
                        if !bookmarkQuery.isEmpty {
                            Button {
                                bookmarkQuery = ""
                                submittedBookmarkQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .accessibilityLabel("清空书签搜索")
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(actions.style.surface.elevatedSurface, in: Capsule())
                    .padding(.horizontal, ReaderStyle.margin).padding(.vertical, 8)
                    .frame(maxWidth: 720).frame(maxWidth: .infinity)
                    .background(.bar)
                    .overlay(alignment: .bottom) { Divider() }
                }
            }
            .nxOnChange(of: scrollRequest) { _,_ in
                withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo("begin", anchor: .top) }
            }
            .nxOnChange(of: notificationFilter) { _, _ in proxy.scrollTo("begin", anchor: .top) }
            .nxOnChange(of: local) { _, _ in proxy.scrollTo("begin", anchor: .top) }
            .refreshable {
                if localBookmarks {
                    await Task { await store.refreshSaved() }.value
                } else {
                    autoLoadedCursors.removeValue(forKey: activeSection)
                    await Task { await store.browse(activeSection) }.value
                }
            }
        }
        .task(id: active ? activeSection : nil) {
            guard active else { return }
            await Task { await store.browse(activeSection, initial: true) }.value
        }
    }

    @ViewBuilder private var empty: some View {
        switch activeSection {
        case .bookmarks:
            NXUnavailableView(emptyTitle, systemImage: local ? "star" : "bookmark",
                                   description: Text(local ? "在帖子菜单中选择「添加到本地收藏」。" :
                                                        "用帖子下方的书签按钮保存到 X 账号。"))
                .padding(.top, 22)
        case .profile(_, let tab):
            let icon = tab == .media ? "photo.on.rectangle" : (tab == .likes ? "heart" : "text.bubble")
            NXUnavailableView(emptyTitle, systemImage: icon)
                .padding(.top, 22)
        case .accounts, .search:
            NXUnavailableView(emptyTitle, systemImage: "magnifyingglass",
                                   description: Text("试试其他关键词，或切换搜索范围。"))
                .padding(.top, 22)
        default:
            NXUnavailableView(emptyTitle, systemImage: "tray").padding(.top, 22)
        }
    }

    @ViewBuilder private var heading: some View {
        switch section {
        case .bookmarks:
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Label {
                    Text(local ? "本地星标仅在本次阅读期间保留" : "来自当前 X 账号的书签")
                } icon: {
                    Image(systemName: local ? "star.fill" : "bookmark.fill")
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .foregroundStyle(local ? Color.orange : actions.style.accent.color)
                }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 2) }
                if local || state.loaded { Text("已显示 \(local ? store.saved.count : state.ids.count) 条") }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, ReaderStyle.margin).padding(.vertical, 12)
        case .profile(let handle, _):
            if let author = profileHeaderState.profile {
                let isSelf = (handle == nil) || store.isOwnAuthor(author)
                ReaderProfileHeader(
                    author: author,
                    details: profileHeaderState.profileDetails,
                    actions: actions,
                    isOwnProfile: isSelf
                )
                ReaderFilterBar(items: profileTabs, selection: $profileTab)
                    .accessibilityIdentifier("reader.profileTabs")
            }
        default: EmptyView()
        }
    }

    @ViewBuilder private var results: some View {
        if case .search = activeSection, state.loaded, !state.ids.isEmpty {
            resultCount("已显示 \(state.ids.count) 条帖子")
        }
        if state.loading && !state.loaded {
            VStack(spacing: 0) {
                NXSkeletonCard(showMedia: false, surface: actions.style.surface)
                Divider().padding(.leading, ReaderStyle.margin + 53)
                NXSkeletonCard(showMedia: true, surface: actions.style.surface)
                Divider().padding(.leading, ReaderStyle.margin + 53)
                NXSkeletonCard(showMedia: false, surface: actions.style.surface)
            }
        }
        if let failure = state.failure, !state.failedMore {
            retry(failure)
        }
        if isAccountListSection {
            if !state.accounts.isEmpty { resultCount("已显示 \(state.accounts.count) 个账号") }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(state.accounts.enumerated()), id: \.element.handle) { index, author in
                    ReaderAccountRow(author: author, open: { actions.openAuthor?(author.handle) })
                        .onAppear {
                            if state.accounts.count >= 15, index >= state.accounts.count - 3 {
                                autoLoadMoreIfNeeded()
                            }
                        }
                    Divider().padding(.leading, ReaderStyle.margin + 44 + ReaderStyle.gutter)
                }
            }
            if state.loaded && state.accounts.isEmpty && state.failure == nil { empty }
        } else if activeSection == .explore {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(state.trends.enumerated()), id: \.element.id) { index, trend in
                    Button {
                        actions.openSearch?(trend.query)
                    } label: {
                        HStack(spacing: 12) {
                            Text("\(index + 1)")
                                .font(.footnote.weight(.bold)).monospacedDigit()
                                .foregroundStyle(index < 3 ? actions.style.tint : .secondary)
                                .frame(width: 24, alignment: .center)
                            VStack(alignment: .leading, spacing: 3) {
                                if let category = trend.category, !category.isEmpty {
                                    Text(category).font(.caption).foregroundStyle(.secondary)
                                }
                                Text(trend.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                if let count = trend.tweetCountText, !count.isEmpty {
                                    Text(count).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, ReaderStyle.margin)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, ReaderStyle.margin + 36)
                }
            }
            if state.loaded && state.trends.isEmpty && state.failure == nil { empty }
        } else if activeSection == .notifications {
            let filtered = state.notices.filter(notificationFilter.accepts)
            ReaderNoticeList(items: filtered, actions: actions,
                             showEmpty: state.loaded && state.failure == nil && !state.loading && state.next == nil,
                             onNearEnd: { autoLoadMoreIfNeeded() })
            if notificationFilter != .all, filtered.isEmpty, state.loaded, !state.loading, state.failure == nil, state.next != nil {
                VStack(spacing: 10) {
                    Text("已加载的通知中暂无此类内容")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("加载更多历史通知") {
                        autoLoadMoreIfNeeded()
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 28)
            }
        } else {
            let trimmedBookmarkFilter = section == .bookmarks ? bookmarkQuery.trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let basePosts = state.ids.compactMap(store.post).filter { !isMediaGrid || !$0.media.isEmpty }
            let posts: [ReaderPost] = {
                guard section == .bookmarks, !trimmedBookmarkFilter.isEmpty, submittedBookmarkQuery.isEmpty else {
                    return basePosts
                }
                return basePosts.filter {
                    $0.readingText.localizedStandardContains(trimmedBookmarkFilter)
                        || $0.author.name.localizedStandardContains(trimmedBookmarkFilter)
                        || $0.author.handle.localizedStandardContains(trimmedBookmarkFilter)
                }
            }()
            if let scope = state.searchScope {
                Label("全站搜索暂不可用，以下结果来自\(scope)，按正文或作者匹配。", systemImage: "info.circle")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal).padding(.vertical, 6)
            }
            if case .search(let query, _) = activeSection, state.failure != nil, posts.isEmpty {
                let matches = store.search(query)
                Text("已载入的时间线中匹配 \(matches.count) 条。")
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                ReaderResults(store: store, actions: actions, posts: matches)
            }
            if state.loaded && posts.isEmpty && state.failure == nil { empty }
            let localBookmarkFiltering = section == .bookmarks && !trimmedBookmarkFilter.isEmpty && submittedBookmarkQuery.isEmpty
            if isMediaGrid {
                ReaderProfileMedia(posts: posts, actions: actions, onNearEnd: { autoLoadMoreIfNeeded() })
            } else {
                ReaderResults(store: store, actions: actions, posts: posts,
                              onNearEnd: localBookmarkFiltering ? nil : { autoLoadMoreIfNeeded() })
            }
        }
        if let failure = state.failure, state.failedMore {
            retry(failure)
        } else if state.next != nil && !state.loading && state.failure == nil {
            Button("加载更多") { Task { await store.browse(activeSection, more: true) } }
                .padding()
        } else if state.loadingMore {
            ProgressView().padding()
        }
    }

    private func resultCount(_ title: String) -> some View {
        Text(title).font(.footnote).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal).padding(.top, 12)
    }

    @ViewBuilder private func retry(_ failure: ReaderFailure) -> some View {
        VStack(spacing: 8) {
            if failure.needsSignIn, let openSignIn = actions.openSignIn {
                Button(action: openSignIn) {
                    Label("登录 / 验证 X 账号", systemImage: "person.crop.circle.badge.checkmark")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("reader.section.signIn")
            }
            Button {
                let more = state.failedMore && failure != .invalidCursor
                if !more { autoLoadedCursors.removeValue(forKey: activeSection) }
                Task { await store.browse(activeSection, more: more) }
            } label: {
                Label(failure.message + " · 重试", systemImage: "arrow.clockwise")
                    .font(.subheadline).frame(maxWidth: .infinity, minHeight: 50)
            }
            if store.isLive, failure.supportsWebFallback, let openWebFallback = actions.openWebFallback {
                Button {
                    openWebFallback(ReaderWebFallback.url(for: activeSection), failure.message)
                } label: {
                    Label("临时用网页版打开", systemImage: "safari")
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("reader.section.webFallback")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
    }
}

struct ReaderProfile: View {
    @ObservedObject var store: ReaderStore
    let actions: ReaderActions
    let handle: String
    let imported: Bool
    var active: Bool = true
    @State private var mediaOnly = false

    var body: some View {
        if store.canBrowse && !imported {
            ReaderLivePage(store: store, actions: actions, section: .profile(handle.isEmpty ? nil : handle), active: active).navigationTitle(handle.isEmpty ? "我的" : "个人主页")
        } else {
            localContent
        }
    }

    @ViewBuilder private var localContent: some View {
        let all = (imported ? store.imported.map(\.post) : store.localPosts).filter { $0.author.handle == handle }
        let posts = mediaOnly ? all.filter { !$0.media.isEmpty } : all
        ScrollView {
            VStack(spacing: 0) {
                ReaderProfileHeader(author: all.first?.author ?? .init(name: handle, handle: handle),
                                    details: nil, actions: actions,
                                    localSource: "\(imported ? "本地导入" : "离线样本") · \(all.count) 条帖子")
                ReaderFilterBar(items: [(false, "帖子"), (true, "媒体")], selection: $mediaOnly)
                if posts.isEmpty {
                    NXUnavailableView("暂无内容", systemImage: "photo.on.rectangle")
                } else if mediaOnly {
                    ReaderProfileMedia(posts: posts, actions: actions)
                } else {
                    ReaderResults(store: store, actions: actions, posts: posts)
                }
            }.frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .navigationTitle("个人主页")
    }
}

struct ReaderAppearance: View {
    @AppStorage("reader.scheme") private var appearance = AppColorSchemePreference.system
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

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var importUndoSnapshot: NXAppearanceExport?
    @State private var statusBanner: String?

    private var surface: NXSurfaceTheme { NXSurfaceTheme(rawValue: surfaceRaw) ?? .auto }
    private var density: NXReadingDensity { NXReadingDensity(rawValue: densityRaw) ?? .standard }
    private var fontDesign: NXFontDesign { NXFontDesign(rawValue: fontDesignRaw) ?? .sans }
    private var leadingSwipe: NXCardSwipeAction { NXCardSwipeAction(rawValue: swipeLeadingRaw) ?? .like }
    private var trailingSwipe: NXCardSwipeAction { NXCardSwipeAction(rawValue: swipeTrailingRaw) ?? .bookmark }

    private var currentSnapshot: NXAppearanceExport {
        NXAppearanceExport(
            surface: surface,
            density: density,
            fontDesign: fontDesign,
            fontSize: font,
            lineSpacing: spacing,
            avatarSize: avatar,
            mediaRadius: mediaRadius,
            accent: accent.rawValue,
            zenMode: zenMode,
            leadingSwipe: leadingSwipe,
            trailingSwipe: trailingSwipe
        )
    }

    private func selectSurface(_ theme: NXSurfaceTheme) {
        let nextAppearance: AppColorSchemePreference
        switch theme {
        case .auto: nextAppearance = .system
        case .light, .paper: nextAppearance = .light
        case .dim, .oled: nextAppearance = .dark
        }
        if surfaceRaw != theme.rawValue { surfaceRaw = theme.rawValue }
        if appearance != nextAppearance { appearance = nextAppearance }
    }

    private func apply(_ snapshot: NXAppearanceExport) {
        let clampedFont = min(23, max(14, snapshot.fontSize))
        let clampedSpacing = min(10, max(0, snapshot.lineSpacing))
        let clampedAvatar = min(54, max(32, snapshot.avatarSize))
        let clampedRadius = min(22, max(0, snapshot.mediaRadius))
        if densityRaw != snapshot.density.rawValue { densityRaw = snapshot.density.rawValue }
        if fontDesignRaw != snapshot.fontDesign.rawValue { fontDesignRaw = snapshot.fontDesign.rawValue }
        if font != clampedFont { font = clampedFont }
        if spacing != clampedSpacing { spacing = clampedSpacing }
        if avatar != clampedAvatar { avatar = clampedAvatar }
        if mediaRadius != clampedRadius { mediaRadius = clampedRadius }
        if zenMode != snapshot.zenMode { zenMode = snapshot.zenMode }
        if swipeLeadingRaw != snapshot.leadingSwipe.rawValue { swipeLeadingRaw = snapshot.leadingSwipe.rawValue }
        if swipeTrailingRaw != snapshot.trailingSwipe.rawValue { swipeTrailingRaw = snapshot.trailingSwipe.rawValue }
        if let parsedAccent = AppThemeAccent(rawValue: snapshot.accent), accent != parsedAccent {
            accent = parsedAccent
        }
        selectSurface(snapshot.surface)
    }

    private var previewText: some View {
        Text("清晨六点的湖。画到最后，还是给那艘小船添了一面橘色的帆。")
            .font(.system(size: CGFloat(font) * scale, design: fontDesign.swiftUIDesign))
            .foregroundStyle(surface.primaryInk)
            .lineSpacing(CGFloat(spacing))
    }

    var body: some View {
        Form {
            Section("实时效果预览") {
                VStack(alignment: .leading, spacing: density.itemSpacing) {
                    HStack(alignment: .top, spacing: ReaderStyle.gutter) {
                        ReaderAvatar(handle: "yizhou", size: CGFloat(max(30, avatar + density.avatarAdjustment)))
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Text("陆一舟").bold().foregroundStyle(surface.primaryInk)
                                NXVerifiedBadge(badge: .blue, size: 13)
                                Text("@yizhou").font(.subheadline).foregroundStyle(surface.secondaryInk)
                                Spacer()
                                Text("刚刚").font(.caption).foregroundStyle(surface.secondaryInk)
                            }
                            if !typeSize.isAccessibilitySize { previewText }
                            HStack(spacing: 16) {
                                HStack(spacing: 4) {
                                    Image(systemName: "bubble.left")
                                    if !zenMode { Text("18").monospacedDigit() }
                                }
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.2.squarepath")
                                    if !zenMode { Text("64").monospacedDigit() }
                                }
                                HStack(spacing: 4) {
                                    Image(systemName: "heart.fill")
                                    if !zenMode { Text("248").monospacedDigit() }
                                }
                                .foregroundStyle(.pink)
                                Spacer(minLength: 4)
                                Image(systemName: "bookmark.fill").foregroundStyle(accent.color)
                            }
                            .lineLimit(1)
                            .fixedSize(horizontal: false, vertical: true)
                            .font(.caption)
                            .foregroundStyle(surface.secondaryInk)
                            .padding(.top, 2)
                        }
                    }
                    if typeSize.isAccessibilitySize { previewText }
                }
                .padding(.vertical, density.verticalPadding)
                .padding(.horizontal, 12)
                .background(surface.canvasBackground, in: RoundedRectangle(cornerRadius: CGFloat(mediaRadius), style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: CGFloat(mediaRadius), style: .continuous)
                        .strokeBorder(surface.hairlineBorder, lineWidth: 1)
                )
                .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
            }

            Section("阅读表面主题（4 档校准表面）") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(NXSurfaceTheme.allCases, id: \.self) { theme in
                            let selected = theme == surface
                            Button {
                                selectSurface(theme)
                            } label: {
                                VStack(spacing: 6) {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(theme.canvasBackground)
                                        .frame(width: 68, height: 48)
                                        .overlay {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Capsule().fill(theme.primaryInk.opacity(0.75)).frame(width: 34, height: 4)
                                                Capsule().fill(theme.secondaryInk.opacity(0.55)).frame(width: 44, height: 3)
                                            }
                                        }
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .strokeBorder(selected ? accent.color : theme.hairlineBorder, lineWidth: selected ? 2.5 : 1)
                                        )
                                    Text(nxL(theme.rawValue))
                                        .font(.caption.weight(selected ? .semibold : .regular))
                                        .foregroundStyle(selected ? accent.color : .primary)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section("主题强调色") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 6), spacing: 4) {
                    ForEach(AppThemeAccent.allCases) { color in
                        Button { if accent != color { accent = color } } label: {
                            ZStack {
                                Circle().fill(color.color).frame(width: 30, height: 30)
                                if color == accent {
                                    Image(systemName: "checkmark").font(.system(size: 15, weight: .bold))
                                        .foregroundStyle(color == .monochrome ? Color(uiColor: .systemBackground) : Color.black)
                                }
                            }.frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.plain).accessibilityLabel(nxL(color.rawValue))
                        .accessibilityAddTraits(color == accent ? .isSelected : [])
                    }
                }
            }

            Section("排版与阅读密度") {
                Picker("阅读密度", selection: $densityRaw) {
                    ForEach(NXReadingDensity.allCases, id: \.self) { item in
                        Text(nxL(item.rawValue)).tag(item.rawValue)
                    }
                }
                .pickerStyle(.segmented)

                Picker("字体风格", selection: $fontDesignRaw) {
                    ForEach(NXFontDesign.allCases, id: \.self) { item in
                        Text(nxL(item.rawValue)).tag(item.rawValue)
                    }
                }
                .pickerStyle(.segmented)

                Stepper("正文字号  \(font)", value: $font, in: 14...23)
                Stepper("行间距  \(spacing)", value: $spacing, in: 0...10)
                Stepper("头像大小  \(avatar)", value: $avatar, in: 32...54, step: 2)
                Stepper("媒体圆角  \(mediaRadius) pt", value: $mediaRadius, in: 0...22, step: 2)
                Toggle("Zen 模式（隐藏互动数字）", isOn: $zenMode)
            }

            Section {
                Picker("向右滑动帖子", selection: $swipeLeadingRaw) {
                    ForEach(NXCardSwipeAction.allCases, id: \.self) { item in
                        Label(nxL(item.rawValue), systemImage: item.symbol).tag(item.rawValue)
                    }
                }
                Picker("向左滑动帖子", selection: $swipeTrailingRaw) {
                    ForEach(NXCardSwipeAction.allCases, id: \.self) { item in
                        Label(nxL(item.rawValue), systemImage: item.symbol).tag(item.rawValue)
                    }
                }
            } header: {
                Text("单手卡片滑动手势")
            } footer: {
                Text("在时间线卡片上左右轻扫即可快速执行对应操作，并附带触觉反馈。")
            }

            Section("外观配置导入 / 导出") {
                Button {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    if let data = try? encoder.encode(currentSnapshot),
                       let json = String(data: data, encoding: .utf8) {
                        UIPasteboard.general.string = json
                        statusBanner = "已复制外观配置 JSON 到剪贴板"
                    }
                } label: {
                    Label("导出外观配置 JSON", systemImage: "square.and.arrow.up")
                }

                Button {
                    guard let raw = UIPasteboard.general.string,
                          let data = raw.data(using: .utf8),
                          let decoded = try? JSONDecoder().decode(NXAppearanceExport.self, from: data) else {
                        statusBanner = "剪贴板中未检测到有效的 NX 外观配置 JSON"
                        return
                    }
                    importUndoSnapshot = currentSnapshot
                    apply(decoded)
                    statusBanner = "已导入外观配置（支持一键撤销）"
                } label: {
                    Label("从剪贴板导入外观配置", systemImage: "square.and.arrow.down")
                }

                if let undo = importUndoSnapshot {
                    Button {
                        apply(undo)
                        importUndoSnapshot = nil
                        statusBanner = "已撤销导入，恢复此前外观"
                    } label: {
                        Label("撤销上次导入", systemImage: "arrow.uturn.backward")
                    }
                }

                if let statusBanner {
                    Text(statusBanner)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Button("恢复默认外观", role: .destructive) {
                importUndoSnapshot = currentSnapshot
                apply(NXAppearanceExport(
                    surface: .auto,
                    density: .standard,
                    fontDesign: .sans,
                    fontSize: 17,
                    lineSpacing: 2,
                    avatarSize: 42,
                    mediaRadius: 15,
                    accent: AppThemeAccent.blue.rawValue,
                    zenMode: false,
                    leadingSwipe: .like,
                    trailingSwipe: .bookmark
                ))
                statusBanner = "已恢复默认外观（可点击上方撤销）"
            }
        }
        .nxSelectionFeedback(trigger: accent)
        .navigationTitle("阅读外观")
    }
}
