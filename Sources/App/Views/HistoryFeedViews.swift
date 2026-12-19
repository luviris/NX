import SwiftUI
import UIKit

/// Proxy-aware remote image view backed by `ImageMemoryCache` so avatars, photo grids,
/// and video thumbnails render smoothly in History and Home Snapshots even behind NX's built-in proxy.
struct CachedRemoteImage: View {
    let url: URL?
    @ObservedObject var settings: AppSettingsStore
    var contentMode: ContentMode = .fill
    var maxPixelSize: Int = 720

    @State private var uiImage: UIImage?
    @State private var failed: Bool = false

    init(url: URL?, settings: AppSettingsStore, contentMode: ContentMode = .fill, maxPixelSize: Int = 720) {
        self.url = url
        self.settings = settings
        self.contentMode = contentMode
        self.maxPixelSize = maxPixelSize
        if let url, let cached = ImageMemoryCache.shared.image(for: url, maxPixelSize: maxPixelSize) {
            _uiImage = State(initialValue: cached)
        }
    }

    var body: some View {
        ZStack {
            if let uiImage {
                Image(uiImage: uiImage)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                Color(.secondarySystemFill)
                if failed {
                    Image(systemName: "photo")
                        .font(.caption)
                        .foregroundStyle(Color.secondary.opacity(0.6))
                }
            }
        }
        .task(id: ImageKey(url: url, pixels: maxPixelSize)) {
            await loadIfNeeded()
        }
    }

    private struct ImageKey: Equatable {
        let url: URL?
        let pixels: Int
    }

    private func loadIfNeeded() async {
        failed = false
        guard let url else { uiImage = nil; return }
        if let cached = ImageMemoryCache.shared.image(for: url, maxPixelSize: maxPixelSize) {
            uiImage = cached
            return
        }
        uiImage = nil
        let session = settings.makeURLSession()
        if let decoded = await ImageMemoryCache.shared.loadThumbnail(
            url: url,
            maxPixelSize: maxPixelSize,
            session: session
        ) {
            if !Task.isCancelled {
                uiImage = decoded
            }
        } else if !Task.isCancelled {
            failed = true
        }
    }
}

/// Native timeline feed card for Browsing History and Pre-Refresh Snapshots.
struct TweetHistoryCardView: View {
    let item: HistoryItem
    @ObservedObject var settings: AppSettingsStore
    var accentColor: Color
    var rankNumber: Int? = nil
    var showKindBadge: Bool = false
    let onOpenTweet: () -> Void
    let onOpenImages: ([URL], Int) -> Void
    let onPlayVideo: () -> Void

    private var badgeTint: Color {
        switch item.kind {
        case .tweet: return accentColor
        case .video: return Color.pink
        case .profile: return Color.indigo
        case .external: return Color.teal
        }
    }

    private var avatarURL: URL? {
        guard !item.authorAvatarURL.isEmpty else { return nil }
        return URL(string: item.authorAvatarURL)
    }

    private var thumbURLs: [URL] {
        item.mediaThumbURLs.compactMap { URL(string: $0) }
    }

    private var originalPhotoURLs: [URL] {
        thumbURLs.map { url in
            guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  url.host?.lowercased() == "pbs.twimg.com",
                  url.path.contains("/media/") else {
                return url
            }
            var q = comps.queryItems ?? []
            q.removeAll { $0.name == "name" }
            q.append(URLQueryItem(name: "name", value: "orig"))
            comps.queryItems = q
            return comps.url ?? url
        }
    }

    private var avatarInitial: String {
        let trimmed = item.displayAuthorName
            .replacingOccurrences(of: "@", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.first.map { String($0).uppercased() } ?? "X"
    }

    private let avatarSize: CGFloat = 40
    private let columnSpacing: CGFloat = 11

    var body: some View {
        // Keep the post and media as sibling controls so a thumbnail never handles a text tap.
        VStack(alignment: .leading, spacing: 6) {
            Button(action: onOpenTweet) {
                postSummary.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(item.kind == .tweet || item.kind == .video ? "打开原帖" : "打开页面")

            if item.isVideo {
                videoThumbnailCard.padding(.leading, avatarSize + columnSpacing)
            } else if !thumbURLs.isEmpty {
                photoGrid(urls: thumbURLs).padding(.leading, avatarSize + columnSpacing)
            }
        }
    }

    private var postSummary: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !item.retweetBy.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.2.squarepath")
                        .font(.caption2.weight(.semibold))
                    Text("\(item.retweetBy) 转推了")
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(Color.secondary)
                .padding(.leading, 34)
            }

            HStack(alignment: .top, spacing: columnSpacing) {
                avatarView

                VStack(alignment: .leading, spacing: 6) {
                    // Header row: Author name, @handle, time, optional rank/kind badge
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(item.displayAuthorName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)

                        if !item.authorHandle.isEmpty {
                            Text("@\(item.authorHandle)")
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                                .lineLimit(1)
                        }

                        Text("·")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)

                        Text(item.visitedAt, style: .relative)
                            .font(.caption2)
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        if let rankNumber {
                            Text("#\(rankNumber)")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(rankNumber <= 3 ? Color.orange : Color.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    (rankNumber <= 3 ? Color.orange.opacity(0.14) : Color(.tertiarySystemFill)),
                                    in: Capsule()
                                )
                        } else if showKindBadge {
                            Text(item.kind.rawValue)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(badgeTint)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(badgeTint.opacity(0.12), in: Capsule())
                        }
                    }

                    // Tweet body prose (or bio / domain subtitle)
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle)
                            .font(.system(size: 15))
                            .foregroundStyle(Color.primary)
                            .lineSpacing(2.5)
                            .lineLimit(6)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if item.kind == .external {
                        Text(item.url)
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private var avatarView: some View {
        if item.kind == .external {
            Image(systemName: "safari.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.teal)
                .frame(width: avatarSize, height: avatarSize)
                .background(Color.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        } else if let avatarURL {
            CachedRemoteImage(url: avatarURL, settings: settings, contentMode: .fill, maxPixelSize: 140)
                .frame(width: avatarSize, height: avatarSize)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        } else {
            ZStack {
                Circle()
                    .fill(badgeTint.opacity(0.16))
                if item.kind == .tweet || item.kind == .video || item.kind == .profile {
                    Text(avatarInitial)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(badgeTint)
                } else {
                    Image(systemName: item.kind.systemImage)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(badgeTint)
                }
            }
            .frame(width: avatarSize, height: avatarSize)
        }
    }

    private var videoThumbnailCard: some View {
        Button {
            onPlayVideo()
        } label: {
            ZStack {
                if let poster = thumbURLs.first {
                    CachedRemoteImage(url: poster, settings: settings, contentMode: .fill, maxPixelSize: 840)
                        .frame(maxWidth: .infinity)
                        .frame(height: 194)
                        .clipped()
                } else {
                    LinearGradient(
                        colors: [Color(.systemGray5), Color(.systemGray4)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: 172)
                }

                // Subtle center play button overlay
                Circle()
                    .fill(Color.black.opacity(0.55))
                    .frame(width: 48, height: 48)
                    .overlay(
                        Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5)
                    )
                    .overlay(
                        Image(systemName: "play.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(Color.white)
                            .offset(x: 1.5)
                    )
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 2)

                // Bottom-left duration or GIF pill
                VStack {
                    Spacer()
                    HStack {
                        let badgeText = item.isGif ? "GIF" : (item.formattedVideoDuration ?? "视频")
                        HStack(spacing: 4) {
                            if !item.isGif {
                                Image(systemName: "play.tv.fill")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            Text(badgeText)
                                .font(.system(size: 11, weight: .bold).monospacedDigit())
                        }
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Spacer()
                    }
                    .padding(8)
                }
            }
            .frame(maxWidth: .infinity)
            .overlay(alignment: .bottom) {
                if let clip = item.clips?.first, clip.duration > 0, clip.position > 0 {
                    ProgressView(value: min(1, clip.position / clip.duration)).tint(accentColor)
                        .accessibilityLabel(clip.completed ? "已看完" : "观看进度")
                }
            }
            .frame(height: thumbURLs.isEmpty ? 172 : 194)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityHint("播放视频")
        .padding(.top, 2)
    }

    @ViewBuilder
    private func photoGrid(urls: [URL]) -> some View {
        Group {
            switch urls.count {
            case 1:
                photoTile(url: urls[0], index: 0)
                    .frame(maxWidth: .infinity)
                    .frame(height: 210)
            case 2:
                HStack(spacing: 2) {
                    photoTile(url: urls[0], index: 0)
                    photoTile(url: urls[1], index: 1)
                }
                .frame(height: 168)
            case 3:
                HStack(spacing: 2) {
                    photoTile(url: urls[0], index: 0)
                    VStack(spacing: 2) {
                        photoTile(url: urls[1], index: 1)
                        photoTile(url: urls[2], index: 2)
                    }
                }
                .frame(height: 186)
            default:
                VStack(spacing: 2) {
                    HStack(spacing: 2) {
                        photoTile(url: urls[0], index: 0)
                        photoTile(url: urls[1], index: 1)
                    }
                    HStack(spacing: 2) {
                        photoTile(url: urls[2], index: 2)
                        photoTile(url: urls[3], index: 3)
                            .overlay {
                                if urls.count > 4 {
                                    Text("+\(urls.count - 4)").foregroundStyle(.white).font(.headline)
                                        .padding(7).background(.black.opacity(0.65), in: Capsule())
                                        .allowsHitTesting(false)
                                }
                            }
                    }
                }
                .frame(height: 204)
            }
        }
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
        )
        .padding(.top, 2)
    }

    private func photoTile(url: URL, index: Int) -> some View {
        Button {
            onOpenImages(originalPhotoURLs, index)
        } label: {
            Color.clear
                .overlay(
                    CachedRemoteImage(url: url, settings: settings, contentMode: .fill, maxPixelSize: 640)
                )
                .clipped()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("预览图片，第 \(index + 1) 张，共 \(thumbURLs.count) 张")
    }
}

private struct HistorySection: Identifiable {
    let title: String
    let items: [HistoryItem]
    var id: String { title }
}

struct HistoryView: View {
    @ObservedObject var settings: AppSettingsStore
    var showDismissButton: Bool = true
    var initialFilter: HistoryItemKind? = nil
    let onSelectItem: (HistoryItem) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var searchText: String = ""
    @State private var selectedKind: HistoryItemKind?
    @State private var showClearConfirm: Bool = false
    @State private var accountPendingHistoryClear: UUID?
    @State private var previewImageRequest: ImageViewerRequest?
    @State private var previewVideoRequest: VideoPlaybackRequest?
    @State private var shareItem: HistoryItem?

    init(
        settings: AppSettingsStore,
        showDismissButton: Bool = true,
        initialFilter: HistoryItemKind? = nil,
        onSelectItem: @escaping (HistoryItem) -> Void
    ) {
        self.settings = settings
        self.showDismissButton = showDismissButton
        self.initialFilter = initialFilter
        self.onSelectItem = onSelectItem
        _selectedKind = State(initialValue: initialFilter)
    }

    private var accentColor: Color {
        settings.enhancements.themeAccent.color
    }

    private var filteredItems: [HistoryItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return settings.history.filter { item in
            if let selectedKind, item.kind != selectedKind {
                return false
            }
            if q.isEmpty { return true }
            return item.title.lowercased().contains(q)
                || item.authorName.lowercased().contains(q)
                || item.authorHandle.lowercased().contains(q)
                || item.subtitle.lowercased().contains(q)
                || item.url.lowercased().contains(q)
        }
    }

    private var groupedSections: [HistorySection] {
        let cal = Calendar.current
        var today: [HistoryItem] = []
        var yesterday: [HistoryItem] = []
        var earlier: [HistoryItem] = []

        for item in filteredItems {
            if cal.isDateInToday(item.visitedAt) {
                today.append(item)
            } else if cal.isDateInYesterday(item.visitedAt) {
                yesterday.append(item)
            } else {
                earlier.append(item)
            }
        }

        var result: [HistorySection] = []
        if !today.isEmpty { result.append(HistorySection(title: "今天", items: today)) }
        if !yesterday.isEmpty { result.append(HistorySection(title: "昨天", items: yesterday)) }
        if !earlier.isEmpty { result.append(HistorySection(title: "更早", items: earlier)) }
        return result
    }

    private func handlePlayVideo(for item: HistoryItem) {
        if let clip = item.clips?.first, let request = settings.replay(item, clip: clip) {
            previewVideoRequest = request
        } else if item.clips == nil, let streamURL = URL(string: item.videoStreamURL), !item.videoStreamURL.isEmpty {
            previewVideoRequest = VideoPlaybackRequest(
                url: streamURL,
                referer: "https://x.com/",
                title: item.subtitle.isEmpty ? item.displayAuthorName : item.subtitle,
                userAgent: nil,
                cookieHeader: nil
            )
        } else {
            onSelectItem(item)
            if showDismissButton { dismiss() }
        }
    }

    @ViewBuilder
    private var historyListContent: some View {
        VStack(spacing: 0) {
            // Sticky horizontal category tabs
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    filterChip(title: "全部 \(settings.history.count)", isSelected: selectedKind == nil) {
                        selectedKind = nil
                    }
                    let kindCounts = Dictionary(grouping: settings.history, by: \.kind).mapValues(\.count)
                    ForEach(HistoryItemKind.allCases) { kind in
                        let count = kindCounts[kind, default: 0]
                        filterChip(title: "\(kind.rawValue) \(count)", isSelected: selectedKind == kind) {
                            selectedKind = kind
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
            }

            Divider()

            if settings.loadingRecords {
                Spacer()
                ProgressView("正在读取历史记录")
                Spacer()
            } else if groupedSections.isEmpty {
                Spacer()
                ContentUnavailableView(
                    searchText.isEmpty && selectedKind == nil ? "暂无浏览历史" : "未找到匹配记录",
                    systemImage: searchText.isEmpty ? "clock.arrow.circlepath" : "magnifyingglass",
                    description: Text(settings.enhancements.recordBrowsingHistory
                        ? "这里显示当前账号已记录的推文、视频、主页与外链。"
                        : "已暂停记录，可在右上角菜单开启。这里仍会显示此账号已有的历史。")
                )
                Spacer()
            } else {
                List {
                    ForEach(groupedSections) { section in
                        Section {
                            ForEach(section.items) { item in
                                TweetHistoryCardView(
                                    item: item,
                                    settings: settings,
                                    accentColor: accentColor,
                                    showKindBadge: selectedKind == nil,
                                    onOpenTweet: {
                                        onSelectItem(item)
                                        if showDismissButton { dismiss() }
                                    },
                                    onOpenImages: { urls, index in
                                        previewImageRequest = ImageViewerRequest(urls: urls, initialIndex: index)
                                    },
                                    onPlayVideo: {
                                        handlePlayVideo(for: item)
                                    }
                                )
                                .contextMenu {
                                    if let address = NXSavedLink.clean(item.url, postOnly:true) {
                                        Button(settings.shelf.later.contains(where: { $0.address == address }) ? "移出稍后看" : "加入稍后看") {
                                            settings.toggleLater(address,title:item.subtitle.isEmpty ? item.title : item.subtitle)
                                        }
                                        Button("生成分享卡片") { shareItem = item }
                                    }
                                }
                                .listRowInsets(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
                                .listRowSeparator(.visible)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        withAnimation { settings.removeHistoryItem(item) }
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                    Button {
                                        UIPasteboard.general.string = item.url
                                    } label: {
                                        Label("复制链接", systemImage: "doc.on.doc")
                                    }
                                    .tint(.blue)
                                }
                            }
                        } header: {
                            Text(section.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.secondary)
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .searchable(text: $searchText, prompt: "搜索作者、正文、视频或链接")
        .navigationTitle("浏览历史")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showDismissButton {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        settings.enhancements.recordBrowsingHistory.toggle()
                    } label: {
                        Label(
                            settings.enhancements.recordBrowsingHistory ? "自动记录历史：开" : "自动记录历史：关",
                            systemImage: settings.enhancements.recordBrowsingHistory ? "checkmark.circle.fill" : "pause.circle"
                        )
                    }
                    Divider()
                    Button(role: .destructive) {
                        accountPendingHistoryClear = settings.activeAccountID
                        showClearConfirm = true
                    } label: {
                        Label("清空当前账号的历史", systemImage: "trash")
                    }
                    .disabled(settings.history.isEmpty)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .confirmationDialog("清空当前账号的浏览历史？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清空 \(settings.history.count) 条记录", role: .destructive) {
                guard accountPendingHistoryClear == settings.activeAccountID else { return }
                settings.clearHistory()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本账号的观看进度和历史媒体也将移除。稍后看、固定页面、作者备注和传输记录会保留。")
        }
        .onChange(of: settings.activeAccountID) { _, _ in
            showClearConfirm = false
            shareItem = nil
            previewImageRequest = nil
            previewVideoRequest = nil
        }
        .sheet(item: $shareItem) { item in NXPostShare(item:item) }
        .fullScreenCover(item: $previewImageRequest) { req in
            NativeImageViewerView(request: req, settings: settings)
        }
        .fullScreenCover(item: $previewVideoRequest) { req in
            NativeVideoPlayerView(request: req, settings: settings)
        }
    }

    private func filterChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.easeInOut(duration: 0.16)) { action() }
        } label: {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    isSelected ? AnyShapeStyle(accentColor) : AnyShapeStyle(Color(.secondarySystemFill)),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        if showDismissButton {
            NavigationStack {
                historyListContent
            }
        } else {
            historyListContent
        }
    }
}

private enum SnapshotTabSelection: Hashable {
    case batch(UUID?)
    case currentFeed
}

struct RefreshSnapshotSheetView: View {
    @ObservedObject var settings: AppSettingsStore
    let accentColor: Color
    let currentFeedItems: [HistoryItem]
    var onAppearSync: (() -> Void)? = nil
    let onSelectItem: (HistoryItem) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var selection: SnapshotTabSelection = .batch(nil)
    @State private var showClearConfirm: Bool = false
    @State private var accountPendingSnapshotClear: UUID?
    @State private var previewImageRequest: ImageViewerRequest?
    @State private var previewVideoRequest: VideoPlaybackRequest?
    @State private var shareItem: HistoryItem?

    private var snapshots: [HomeFeedSnapshot] {
        settings.homeSnapshots
    }

    private var currentFeed: [HistoryItem] {
        guard settings.enhancements.recordHomeSnapshots else { return [] }
        return currentFeedItems
    }

    private var resolvedSelection: SnapshotTabSelection {
        switch selection {
        case .batch(let id):
            guard let first = snapshots.first else { return .currentFeed }
            return .batch(snapshots.first(where: { $0.id == id })?.id ?? first.id)
        case .currentFeed:
            if currentFeed.isEmpty, let first = snapshots.first { return .batch(first.id) }
            return .currentFeed
        }
    }

    private var activeSnapshot: HomeFeedSnapshot? {
        guard case .batch(let id) = resolvedSelection else { return nil }
        return snapshots.first(where: { $0.id == id })
    }

    private var displayedItems: [HistoryItem] {
        if let active = activeSnapshot {
            return active.items
        }
        return currentFeed
    }

    private var isShowingCurrentFeed: Bool {
        activeSnapshot == nil && !currentFeed.isEmpty
    }

    private func batchLabel(at index: Int, snapshot: HomeFeedSnapshot) -> String {
        let timeStr = snapshot.capturedAt.formatted(date: .omitted, time: .shortened)
        let when = index == 0 ? "刷新前" : "第 \(index + 1) 批"
        return "\(snapshot.laneTitle) · \(when) · \(timeStr) · \(snapshot.items.count) 条"
    }

    private func handlePlayVideo(for item: HistoryItem) {
        if let clip = item.clips?.first, let request = settings.replay(item, clip: clip) {
            previewVideoRequest = request
        } else if item.clips == nil, let streamURL = URL(string: item.videoStreamURL), !item.videoStreamURL.isEmpty {
            previewVideoRequest = VideoPlaybackRequest(
                url: streamURL,
                referer: "https://x.com/",
                title: item.subtitle.isEmpty ? item.displayAuthorName : item.subtitle,
                userAgent: nil,
                cookieHeader: nil
            )
        } else {
            onSelectItem(item)
            dismiss()
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !snapshots.isEmpty || !currentFeed.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(snapshots.enumerated()), id: \.element.id) { idx, snap in
                                let isSelected = resolvedSelection == .batch(snap.id)
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        selection = .batch(snap.id)
                                    }
                                } label: {
                                    Text(batchLabel(at: idx, snapshot: snap))
                                        .font(.caption.weight(isSelected ? .semibold : .medium))
                                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 6)
                                        .background(
                                            isSelected ? AnyShapeStyle(accentColor) : AnyShapeStyle(Color(.secondarySystemFill)),
                                            in: Capsule()
                                        )
                                }
                                .buttonStyle(.plain)
                            }

                            if !currentFeed.isEmpty {
                                let isSelected = resolvedSelection == .currentFeed
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        selection = .currentFeed
                                    }
                                } label: {
                                    Text("当前首页 (\(currentFeed.count))")
                                        .font(.caption.weight(isSelected ? .semibold : .medium))
                                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 6)
                                        .background(
                                            isSelected ? AnyShapeStyle(accentColor) : AnyShapeStyle(Color(.secondarySystemFill)),
                                            in: Capsule()
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                    }
                    Divider()
                }

                if settings.loadingRecords && currentFeed.isEmpty {
                    Spacer()
                    ProgressView("正在读取首页快照")
                    Spacer()
                } else if displayedItems.isEmpty {
                    Spacer()
                    ContentUnavailableView(
                        "暂无首页快照",
                        systemImage: "sparkles.rectangle.stack",
                        description: Text(settings.enhancements.recordHomeSnapshots
                            ? "刷新前会保存当前账号首页的前 15 条推文，可在这里找回。"
                            : "已暂停自动保存首页快照，可在「设置 → 历史与快照」重新开启。")
                    )
                    Spacer()
                } else {
                    List {
                        Section {
                            ForEach(Array(displayedItems.enumerated()), id: \.element.id) { index, item in
                                TweetHistoryCardView(
                                    item: item,
                                    settings: settings,
                                    accentColor: accentColor,
                                    rankNumber: index + 1,
                                    onOpenTweet: {
                                        onSelectItem(item)
                                        dismiss()
                                    },
                                    onOpenImages: { urls, imgIdx in
                                        previewImageRequest = ImageViewerRequest(urls: urls, initialIndex: imgIdx)
                                    },
                                    onPlayVideo: {
                                        handlePlayVideo(for: item)
                                    }
                                )
                                .contextMenu {
                                    if let address = NXSavedLink.clean(item.url, postOnly:true) {
                                        Button(settings.shelf.later.contains(where: { $0.address == address }) ? "移出稍后看" : "加入稍后看") {
                                            settings.toggleLater(address,title:item.subtitle.isEmpty ? item.title : item.subtitle)
                                        }
                                        Button("生成分享卡片") { shareItem = item }
                                    }
                                }
                                .listRowInsets(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
                                .listRowSeparator(.visible)
                                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                    Button {
                                        UIPasteboard.general.string = item.url
                                    } label: {
                                        Label("复制链接", systemImage: "doc.on.doc")
                                    }
                                    .tint(.blue)
                                }
                            }
                        } header: {
                            if isShowingCurrentFeed {
                                Text("当前首页已加载前 \(displayedItems.count) 条（刷新后将自动归档为快照）")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Color.secondary)
                            } else if let active = activeSnapshot {
                                Text("保存于 \(active.capturedAt.formatted(date: .omitted, time: .shortened)) · 刷新前首页前 \(displayedItems.count) 条")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Color.secondary)
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("首页快照")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空", role: .destructive) {
                        accountPendingSnapshotClear = settings.activeAccountID
                        showClearConfirm = true
                    }
                    .disabled(snapshots.isEmpty)
                }
            }
            .confirmationDialog("清空当前账号的首页快照？", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("清空快照（不影响浏览历史）", role: .destructive) {
                    guard accountPendingSnapshotClear == settings.activeAccountID else { return }
                    settings.clearHomeSnapshots()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("同时清除本账号的首页和固定列表阅读位置。")
            }
            .onChange(of: settings.activeAccountID) { _, _ in
                selection = .batch(nil)
                showClearConfirm = false
                shareItem = nil
                previewImageRequest = nil
                previewVideoRequest = nil
            }
            .sheet(item: $shareItem) { item in NXPostShare(item:item) }
            .fullScreenCover(item: $previewImageRequest) { req in
                NativeImageViewerView(request: req, settings: settings)
            }
            .fullScreenCover(item: $previewVideoRequest) { req in
                NativeVideoPlayerView(request: req, settings: settings)
            }
            .onAppear {
                if case .batch(nil) = selection { selection = .batch(snapshots.first?.id) }
                if settings.enhancements.recordHomeSnapshots {
                    onAppearSync?()
                }
            }
        }
    }
}

struct WebRefreshSnapshotSheetView: View {
    @ObservedObject var webController: XWebViewController
    @ObservedObject var settings: AppSettingsStore
    let accentColor: Color
    let onSelectItem: (HistoryItem) -> Void

    var body: some View {
        RefreshSnapshotSheetView(
            settings: settings,
            accentColor: accentColor,
            currentFeedItems: webController.currentHomeTop15,
            onAppearSync: { webController.syncCurrentPageToHistory() },
            onSelectItem: onSelectItem
        )
    }
}
