import SwiftUI

struct ReaderDetail: View {
    @ObservedObject var store: ReaderStore
    let id: String
    let actions: ReaderActions
    @State private var expanded = false
    @State private var showOthers = false
    @State private var opened = false
    @State private var replyFilter = ReaderThread.ReplyFilter.all
    @State private var dismissedFreshBanner = false
    @State private var collapsedBranches = Set<String>()
    @State private var quickReplyText = ""
    @State private var sendingQuickReply = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var thread: ReaderThread? { store.threads[id] }
    private var imported: Bool { id.hasPrefix("file:") }
    private var live: Bool { store.isLive && !imported }
    private var loading: Bool { store.loadingThreads.contains(id) }
    private var activeReplySort: ReaderReplySort { store.replySort[id] ?? .relevance }

    var body: some View {
        Group {
            if live {
                content.refreshable {
                    dismissedFreshBanner = false
                    // Keep the request alive while SwiftUI replaces the refresh indicator.
                    await Task { await store.loadThread(id) }.value
                }
            } else {
                content
            }
        }
        .navigationTitle("帖子详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            if live {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { reload() } label: {
                        if loading { ProgressView() }
                        else { Image(systemName: "arrow.clockwise") }
                    }
                    .accessibilityLabel("刷新回复")
                    .accessibilityIdentifier("reader.refreshReplies")
                    .disabled(loading)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if live, let post = store.post(id), post.permalink != nil, let interact = actions.interact {
                HStack(spacing: 8) {
                    TextField("回复 @\(post.author.handle)…", text: $quickReplyText, axis: .vertical)
                        .lineLimit(1...4)
                        .font(.body)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(actions.style.surface.elevatedSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .accessibilityIdentifier("reader.quickReplyField")

                    if !quickReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            sendQuickReply(to: post)
                        } label: {
                            Group {
                                if sendingQuickReply {
                                    ProgressView().controlSize(.small).tint(actions.style.onTint)
                                } else {
                                    Image(systemName: "arrow.up")
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(actions.style.onTint)
                                }
                            }
                            .frame(width: 36, height: 36)
                            .background(actions.style.tint, in: Circle())
                        }
                        .disabled(sendingQuickReply)
                        .accessibilityLabel("发送快捷回复")
                        .accessibilityIdentifier("reader.quickReplySend")
                    }

                    Button {
                        let draftText = quickReplyText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !draftText.isEmpty, let writer = store.writer {
                            let key = ReaderMutation.publish(text: "", replyTo: post.id).key
                            writer.draft(draftText, key: key)
                            quickReplyText = ""
                        }
                        interact(post, .reply)
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(actions.style.tint)
                            .frame(width: 38, height: 38)
                            .background(actions.style.surface.elevatedSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(loading || sendingQuickReply)
                    .accessibilityLabel("展开富媒体回复编辑器")
                    .accessibilityIdentifier("reader.quickReply")
                }
                .padding(.horizontal, ReaderStyle.margin).padding(.vertical, 8)
                .frame(maxWidth: 720).frame(maxWidth: .infinity)
                .background(.bar).overlay(alignment: .top) { Divider() }
            }
        }
        .onAppear {
            if let post = store.post(id) { actions.onVisitPost?(post) }
            guard !opened, !imported else { return }
            opened = true
            Task { await store.loadThread(id, sort: activeReplySort, freshWithin: 45) }
        }
        .nxOnChange(of: store.threads[id]?.post.id) { _, _ in
            if let post = store.post(id) { actions.onVisitPost?(post) }
        }
    }

    private func reload() {
        dismissedFreshBanner = false
        Task { await store.loadThread(id, sort: activeReplySort) }
    }

    private func sendQuickReply(to post: ReaderPost) {
        let trimmed = quickReplyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !sendingQuickReply, let writer = store.writer else { return }
        sendingQuickReply = true
        Task { @MainActor in
            defer { sendingQuickReply = false }
            do {
                _ = try await writer.submitDirect(.publish(text: trimmed, replyTo: post.id, quoteID: nil))
                quickReplyText = ""
                store.showFeedback("回复已发送")
                await store.loadThread(id, sort: activeReplySort)
            } catch {
                let msg = (error as? ReaderWriteError)?.message ?? "快捷回复发送失败"
                store.showFeedback(msg, isError: true, fallbackURL: post.permalink)
            }
        }
    }

    /// Computes visible reply rows honoring collapsed sub-branches, and counts hidden descendants for collapsed roots.
    private func visibleReplyEntries(from rows: [ReaderThread.ReplyRow]) -> [(row: ReaderThread.ReplyRow, hasChildren: Bool, hiddenCount: Int)] {
        var result = [(row: ReaderThread.ReplyRow, hasChildren: Bool, hiddenCount: Int)]()
        var i = 0
        while i < rows.count {
            let current = rows[i]
            var nextIndex = i + 1
            while nextIndex < rows.count && rows[nextIndex].depth > current.depth {
                nextIndex += 1
            }
            let descendantCount = nextIndex - (i + 1)
            if descendantCount > 0 && collapsedBranches.contains(current.id) {
                result.append((current, true, descendantCount))
                i = nextIndex
            } else {
                result.append((current, descendantCount > 0, 0))
                i += 1
            }
        }
        return result
    }

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let thread, let parent = thread.ancestors.last {
                    context(thread.ancestors, parent: parent)
                }
                if let post = store.post(id) {
                    card(post, focus: true)
                } else if imported {
                    NXUnavailableView("本地帖子已移除", systemImage: "doc")
                }
                if !imported { discussion }
            }
            .frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .background(actions.style.surface.canvasBackground)
        .nxScrollBounceBehaviorAlways()
    }

    @ViewBuilder private func context(_ posts: [ReaderPost], parent: ReaderPost) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { expanded.toggle() }
        } label: {
            HStack(spacing: ReaderStyle.gutter) {
                Image(systemName: expanded ? "chevron.up" : "text.bubble")
                    .font(.subheadline.weight(.semibold)).frame(width: CGFloat(actions.style.avatar))
                Text(expanded ? "收起上文" : "查看上文（\(posts.count)）").font(.subheadline.weight(.medium))
                if !expanded {
                    Text("@" + parent.author.handle).font(.footnote).foregroundStyle(.secondary)
                        .lineLimit(1).layoutPriority(-1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, ReaderStyle.margin).frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityIdentifier("reader.context")
        if expanded {
            ForEach(posts) { post in
                card(store.post(post.id) ?? post)
                    .background(alignment: .leading) {
                        Capsule().fill(Color(uiColor: .separator)).frame(width: 2)
                            .padding(.top, CGFloat(actions.style.avatar) + 18)
                            .padding(.bottom, -10)
                            .padding(.leading, ReaderStyle.margin + CGFloat(actions.style.avatar) / 2 - 1)
                    }
            }
        } else {
            Divider().padding(.leading, ReaderStyle.margin)
        }
    }

    @ViewBuilder private var discussion: some View {
        if store.post(id) != nil {
            Divider()
            HStack(spacing: 8) {
                Text("回复").font(.headline).accessibilityAddTraits(.isHeader)
                if let thread, !thread.replies.isEmpty {
                    let countText = replyFilter == .author
                        ? "楼主 \(thread.authorReplyCount) / 共 \(thread.replies.count) 条"
                        : "已显示 \(thread.replies.count) 条"
                    Text(countText).font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("reader.replyCount")
                }
                Spacer(minLength: 4)
                if live {
                    Menu {
                        ForEach(ReaderReplySort.allCases, id: \.self) { sortMode in
                            Button {
                                guard activeReplySort != sortMode else { return }
                                collapsedBranches.removeAll()
                                Task { await store.loadThread(id, sort: sortMode) }
                            } label: {
                                if activeReplySort == sortMode {
                                    Label(sortMode.label, systemImage: "checkmark")
                                } else {
                                    Text(sortMode.label)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.arrow.down")
                            Text(activeReplySort.label)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(actions.style.tint)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(actions.style.tint.opacity(0.12), in: Capsule())
                    }
                    .accessibilityLabel("回复排序方式：\(activeReplySort.label)")
                    .accessibilityIdentifier("reader.replySort")
                }
            }
            .padding(.horizontal, ReaderStyle.margin).padding(.top, 16).padding(.bottom, 4)
            if let thread, !thread.replies.isEmpty {
                let authorLabel = thread.authorReplyCount > 0
                    ? "只看楼主（\(thread.authorReplyCount)）" : "只看楼主"
                ReaderFilterBar(items: [(.all, "全部"), (.author, authorLabel)], selection: $replyFilter)
                    .accessibilityIdentifier("reader.replyFilter")
            }
        }
        if let thread, thread.newlyVisibleReplies > 0, !dismissedFreshBanner {
            HStack(spacing: 10) {
                Image(systemName: "sparkles").foregroundStyle(actions.style.tint)
                let fresh = thread.freshReplies > 0 ? "（含 \(thread.freshReplies) 条新发布）" : ""
                Text("新增 \(thread.newlyVisibleReplies) 条回复\(fresh)")
                    .font(.footnote.weight(.medium))
                Spacer(minLength: 4)
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { dismissedFreshBanner = true }
                } label: {
                    Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .accessibilityLabel("关闭新回复提示")
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(actions.style.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, ReaderStyle.margin).padding(.top, 10)
            .accessibilityIdentifier("reader.newRepliesBanner")
        }
        if let error = store.threadErrors[id] {
            VStack(spacing: 8) {
                if error.needsSignIn, let openSignIn = actions.openSignIn {
                    Button(action: openSignIn) {
                        Label("登录 / 验证 X 账号", systemImage: "person.crop.circle.badge.checkmark")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("reader.thread.signIn")
                }
                Button(action: reload) {
                    Label(error.message + " · 重试", systemImage: "arrow.clockwise")
                        .font(.subheadline).frame(maxWidth: .infinity, minHeight: 50)
                }
                .accessibilityIdentifier("reader.retryThread")
                if live, error.supportsWebFallback, let openWebFallback = actions.openWebFallback {
                    Button {
                        openWebFallback(
                            ReaderWebFallback.url(forPostID: id, permalink: store.post(id)?.permalink),
                            error.message
                        )
                    } label: {
                        Label("临时在网页版查看此帖", systemImage: "safari")
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("reader.thread.webFallback")
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
        } else if thread == nil {
            VStack(spacing: 0) {
                NXSkeletonCard(showMedia: false, surface: actions.style.surface)
                Divider().padding(.leading, ReaderStyle.margin + 53)
                NXSkeletonCard(showMedia: false, surface: actions.style.surface)
            }
        } else if thread?.replies.isEmpty == true {
            Label("暂无可显示的回复", systemImage: "bubble.left")
                .font(.subheadline).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).padding(.vertical, 32)
        }
        if let thread {
            let rows = thread.filteredReplyRows(replyFilter)
            let visible = visibleReplyEntries(from: rows)
            if replyFilter == .author && rows.isEmpty && !thread.replies.isEmpty {
                Text(thread.next != nil ? "已加载的回复中暂无楼主发言，可继续加载更多回复" : "已加载的回复中暂无楼主发言")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity).padding(.horizontal, ReaderStyle.margin).padding(.vertical, 28)
                    .accessibilityIdentifier("reader.emptyAuthorReplies")
            }
            ForEach(visible, id: \.row.id) { item in
                let row = item.row
                if let reply = store.post(row.id) {
                    let inset = CGFloat(min(row.depth, 2)) * 18
                    let isOPSelfChain = thread.isAuthor(reply)
                    VStack(alignment: .leading, spacing: 0) {
                        card(reply, replyingTo: row.parentHandle, isOriginalAuthor: isOPSelfChain)
                        if item.hiddenCount > 0 {
                            Button {
                                withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.85)) {
                                    _ = collapsedBranches.remove(row.id)
                                }
                            } label: {
                                Label("展开已折叠的 \(item.hiddenCount) 条子回复", systemImage: "chevron.down.circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(actions.style.tint)
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(actions.style.tint.opacity(0.10), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .padding(.leading, actions.style.textInset)
                            .padding(.bottom, 10)
                            .accessibilityIdentifier("reader.expandBranch.\(row.id)")
                        } else if item.hasChildren {
                            Button {
                                withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.85)) {
                                    _ = collapsedBranches.insert(row.id)
                                }
                            } label: {
                                Label("折叠子讨论", systemImage: "chevron.up")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.leading, actions.style.textInset)
                                    .padding(.bottom, 6)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("reader.collapseBranch.\(row.id)")
                        }
                        Divider().padding(.leading, actions.style.textInset)
                    }
                    .padding(.leading, inset)
                    .background(alignment: .leading) {
                        if row.depth > 0 || (item.hasChildren && item.hiddenCount == 0) {
                            let spineX = row.depth > 0
                                ? inset + 5
                                : ReaderStyle.margin + CGFloat(actions.style.effectiveAvatar) / 2 - 1
                            Capsule()
                                .fill(isOPSelfChain ? actions.style.tint.opacity(0.55) : actions.style.accent.color.opacity(0.24))
                                .frame(width: 2)
                                .padding(.leading, spineX)
                                .padding(.top, row.depth > 0 ? 0 : CGFloat(actions.style.effectiveAvatar) + 18)
                                .contentShape(Rectangle().inset(by: -12))
                                .onTapGesture {
                                    if item.hasChildren {
                                        withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.85)) {
                                            if collapsedBranches.contains(row.id) {
                                                _ = collapsedBranches.remove(row.id)
                                            } else {
                                                _ = collapsedBranches.insert(row.id)
                                            }
                                        }
                                    }
                                }
                        }
                    }
                }
            }
            if let moreError = store.threadMoreErrors[id] {
                VStack(spacing: 8) {
                    Button { Task { await store.loadMoreReplies(id) } } label: {
                        Label(moreError.message + " · 重试加载更多", systemImage: "arrow.clockwise")
                            .font(.subheadline).frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .accessibilityIdentifier("reader.retryMoreReplies")
                    if live, moreError.supportsWebFallback, let openWebFallback = actions.openWebFallback {
                        Button {
                            openWebFallback(
                                ReaderWebFallback.url(forPostID: id, permalink: store.post(id)?.permalink),
                                moreError.message
                            )
                        } label: {
                            Label("临时在网页版查看全部回复", systemImage: "safari")
                                .font(.subheadline)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("reader.threadMore.webFallback")
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
            } else if store.loadingMoreThreads.contains(id) {
                ProgressView("正在加载更多回复")
                    .font(.subheadline).frame(maxWidth: .infinity).padding(.vertical, 18)
                    .accessibilityIdentifier("reader.loadingMoreReplies")
            } else if thread.next != nil {
                Button { Task { await store.loadMoreReplies(id) } } label: {
                    Label("加载更多回复", systemImage: "ellipsis.bubble")
                        .font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 50)
                }
                .accessibilityIdentifier("reader.moreReplies")
            }
            if !thread.otherPosts.isEmpty {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { showOthers.toggle() }
                } label: {
                    Label(showOthers ? "收起其他帖子" : "查看其他帖子（\(thread.otherPosts.count)）",
                          systemImage: showOthers ? "chevron.up" : "chevron.down")
                        .font(.subheadline).frame(maxWidth: .infinity, minHeight: 48)
                }
                .accessibilityIdentifier("reader.otherPosts")
                if showOthers {
                    ForEach(thread.otherPosts) { post in
                        card(store.post(post.id) ?? post)
                        Divider().padding(.leading, actions.style.textInset)
                    }
                }
            }
        }
    }

    private func card(_ post: ReaderPost, focus: Bool = false, replyingTo: String? = nil,
                      isOriginalAuthor: Bool = false) -> some View {
        ReaderCard(post: post, quoted: post.quotedID.flatMap { store.post($0) },
                   saved: store.saved.contains(post.id), actions: actions, focus: focus,
                   replyingTo: replyingTo, isOriginalAuthor: isOriginalAuthor,
                   translation: store.translations[post.id],
                   translationHidden: store.hiddenTranslations.contains(post.id))
    }
}

struct ReaderCard: View {
    let post: ReaderPost
    let quoted: ReaderPost?
    let saved: Bool
    let actions: ReaderActions
    var focus = false
    var sharedBy: String? = nil
    var replyingTo: String? = nil
    var inlinePlayback: ReaderPlayback? = nil
    var isOriginalAuthor = false
    var translation: ReaderTranslationState? = nil
    var translationHidden = false

    @State private var expandedBody = false
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @Environment(\.dynamicTypeSize) private var typeSize
    private var spacious: Bool { typeSize.isAccessibilitySize }
    private var indent: CGFloat { focus || spacious ? 0 : CGFloat(actions.style.effectiveAvatar) + ReaderStyle.gutter }
    private var interactive: Bool { actions.interact != nil && post.permalink != nil }
    private var translatable: Bool {
        actions.translate != nil && !post.readingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var offersInlineTranslateCue: Bool {
        guard !focus, translatable, translation == nil else { return false }
        return actions.shouldOfferTranslation?(post) ?? false
    }
    private var isLongTruncatable: Bool {
        guard !focus else { return false }
        let body = post.readingText
        let lineBreaks = body.filter { $0 == "\n" }.count
        return body.count > 240 || lineBreaks >= 7
    }

    private var avatar: some View {
        ReaderAvatar(handle: post.author.handle, size: CGFloat(actions.style.effectiveAvatar), url: post.author.avatarURL)
            .contentShape(Circle())
            .onTapGesture { actions.profile(post) }
            .onLongPressGesture(minimumDuration: 0.38) {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                if let peek = actions.peekAuthor {
                    peek(post.author)
                } else {
                    actions.profile(post)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("查看\(post.author.name)的主页")
            .accessibilityHint("轻点打开主页，长按快速预览作者信息")
            .accessibilityIdentifier("reader.author.\(post.id)")
    }

    private var authorBadge: some View {
        Text("楼主")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(actions.style.tint)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(actions.style.tint.opacity(0.14), in: Capsule())
            .accessibilityIdentifier("reader.authorBadge.\(post.id)")
    }

    @ViewBuilder private var author: some View {
        if spacious {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(post.author.name).font(.callout.weight(.semibold)).foregroundStyle(actions.style.surface.primaryInk).lineLimit(2)
                    if let badge = post.author.verified { NXVerifiedBadge(badge: badge, size: 13) }
                    if post.author.isProtected { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(actions.style.surface.secondaryInk) }
                    if isOriginalAuthor { authorBadge }
                }
                Text("@" + post.author.handle).font(.subheadline).foregroundStyle(actions.style.surface.secondaryInk).lineLimit(2)
                age
            }
            .multilineTextAlignment(.leading)
        } else {
            HStack(spacing: 4) {
                Text(post.author.name).font(.callout.weight(.semibold)).foregroundStyle(actions.style.surface.primaryInk).layoutPriority(1)
                if let badge = post.author.verified { NXVerifiedBadge(badge: badge, size: 13).layoutPriority(2) }
                if post.author.isProtected { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(actions.style.surface.secondaryInk).layoutPriority(2) }
                if isOriginalAuthor { authorBadge.layoutPriority(2) }
                Text("@\(post.author.handle)").font(.subheadline).foregroundStyle(actions.style.surface.secondaryInk)
                Spacer(minLength: 0)
                age.layoutPriority(2)
            }.lineLimit(1)
        }
    }

    @ViewBuilder private var age: some View {
        if let date = post.displayDate {
            Text(date, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                .font(.caption).foregroundStyle(actions.style.surface.secondaryInk)
        }
    }

    private var localStar: some View {
        Button { actions.save(post.id) } label: {
            Label(saved ? "取消本地收藏" : "添加到本地收藏", systemImage: saved ? "star.fill" : "star")
        }
        .accessibilityIdentifier("reader.save.\(post.id)")
    }

    private var menu: some View {
        Menu {
            if interactive { localStar }
            if translatable {
                switch translation {
                case .loading:
                    Button { actions.cancelTranslate?(post.id) } label: {
                        Label("取消翻译", systemImage: "xmark.circle")
                    }
                case .translated:
                    Button { actions.translate?(post) } label: {
                        Label(translationHidden ? "显示译文" : "隐藏译文", systemImage: "globe")
                    }
                case .failed, nil:
                    Button { actions.translate?(post) } label: {
                        Label("翻译正文", systemImage: "globe")
                    }
                }
            }
            if let toggleWatchLater = actions.toggleWatchLater, post.permalink != nil {
                let inLater = actions.isWatchLater?(post.id) == true
                Button { toggleWatchLater(post) } label: {
                    Label(inLater ? "移出稍后看" : "加入稍后看",
                          systemImage: inLater ? "clock.badge.checkmark" : "clock")
                }
                .accessibilityIdentifier("reader.watchLater.\(post.id)")
            }
            if let saveImages = actions.saveImages {
                let photoURLs = post.media.compactMap { $0.movie == nil ? $0.remoteArtworkURL : nil }
                if !photoURLs.isEmpty {
                    Button { saveImages(photoURLs) } label: {
                        Label(photoURLs.count > 1 ? "保存全部 \(photoURLs.count) 张原图" : "保存原图",
                              systemImage: "square.and.arrow.down")
                    }
                    .accessibilityIdentifier("reader.savePhotos.\(post.id)")
                }
            }
            Button { UIPasteboard.general.string = post.text } label: {
                Label("复制原文", systemImage: "doc.on.doc")
            }
            if !post.readingText.isEmpty, let selectText = actions.selectText {
                Button { selectText(post) } label: {
                    Label("自由划选文字", systemImage: "selection.pin.in.out")
                }
            }
            if let shareCard = actions.shareCard {
                Button { shareCard(post, quoted) } label: {
                    Label("生成分享卡片", systemImage: "photo.artframe")
                }
            }
            if !post.readingText.isEmpty, let summarize = actions.summarizeText {
                Button { summarize(post.readingText) } label: {
                    Label("AI 摘要", systemImage: "sparkles")
                }
            }
            if interactive, let url = post.permalink {
                Button { UIPasteboard.general.url = url } label: {
                    Label("复制帖子链接", systemImage: "link")
                }
            }
            if let deletePost = actions.deletePost, actions.canDeletePost?(post) == true {
                Divider()
                Button(role: .destructive) { deletePost(post) } label: {
                    Label("删除帖子", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: saved && interactive ? "star.fill" : "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(saved && interactive ? Color.orange : ReaderStyle.subdued)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(saved ? "帖子选项，已在本地收藏" : "帖子选项")
        .accessibilityIdentifier("reader.postMenu.\(post.id)")
    }

    private var attributedReadingText: AttributedString {
        var result = AttributedString()
        for token in ReaderRichText.tokenize(post.readingText) {
            switch token {
            case .text(let plain):
                result += AttributedString(plain)
            case .mention(let handle):
                var part = AttributedString("@" + handle)
                part.foregroundColor = actions.style.tint
                part.link = ReaderRichText.internalURL(mention: handle)
                result += part
            case .hashtag(let tag):
                var part = AttributedString("#" + tag)
                part.foregroundColor = actions.style.tint
                part.link = ReaderRichText.internalURL(hashtag: tag)
                result += part
            case .cashtag(let tag):
                var part = AttributedString("$" + tag)
                part.foregroundColor = actions.style.tint
                part.link = ReaderRichText.internalURL(cashtag: tag)
                result += part
            case .link(let url, let label):
                var part = AttributedString(label)
                part.foregroundColor = actions.style.tint
                part.link = url
                result += part
            }
        }
        return result
    }

    private func handleRichLink(_ url: URL) -> OpenURLAction.Result {
        guard let destination = ReaderRichText.destination(for: url) else { return .discarded }
        switch destination {
        case .author(let handle):
            actions.openAuthor?(handle)
            return .handled
        case .search(let query):
            actions.openSearch?(query)
            return .handled
        case .external(let target):
            return openWebURL(target) ? .handled : .systemAction
        }
    }

    @discardableResult
    private func openWebURL(_ url: URL) -> Bool {
        if let route = ReaderXRoute.parse(url) {
            switch route {
            case .post(let postID):
                actions.open(postID)
                return true
            case .author(let handle):
                actions.openAuthor?(handle)
                return true
            case .search(let query):
                actions.openSearch?(query)
                return true
            }
        }
        if let openExternal = actions.openExternalURL {
            openExternal(url)
            return true
        }
        return false
    }

    private var text: some View {
        let shouldClamp = !focus && !expandedBody && isLongTruncatable
        return VStack(alignment: .leading, spacing: 4) {
            Text(attributedReadingText)
                .font(.system(size: CGFloat(actions.style.fontSize + (focus ? 2 : 0)) * scale,
                              design: actions.style.fontDesign.swiftUIDesign))
                .foregroundStyle(actions.style.surface.primaryInk)
                .lineSpacing(CGFloat(actions.style.lineSpacing + (focus ? 1 : 0)))
                .lineLimit(shouldClamp ? 8 : nil)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .environment(\.openURL, OpenURLAction(handler: handleRichLink))
                .overlay(alignment: .bottom) {
                    if shouldClamp {
                        LinearGradient(
                            colors: [.clear, actions.style.surface.canvasBackground.opacity(0.88)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 24)
                        .allowsHitTesting(false)
                    }
                }
            if isLongTruncatable {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { expandedBody.toggle() }
                } label: {
                    Text(expandedBody ? "收起全文" : "展开全文")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(actions.style.tint)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var translationToggleLabel: String {
        switch translation {
        case .loading: return "取消翻译"
        case .translated: return translationHidden ? "显示译文" : "隐藏译文"
        case .failed: return "重新翻译"
        case nil: return "翻译正文"
        }
    }

    @ViewBuilder private var formHint: some View {
        if post.isLongForm {
            Label("长文", systemImage: "doc.text")
                .font(.caption.weight(.medium)).foregroundStyle(actions.style.tint)
                .padding(.bottom, 2)
        }
    }

    private var missingContent: Bool {
        post.readingText.isEmpty && post.media.isEmpty && !post.hasUnloadedMedia &&
            post.links.isEmpty && post.linkCard == nil && post.poll == nil &&
            post.article == nil && quoted == nil
    }

    @ViewBuilder private var heading: some View {
        if focus {
            HStack(spacing: ReaderStyle.gutter) {
                avatar
                Button { actions.profile(post) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(post.author.name).font(.headline).foregroundStyle(actions.style.surface.primaryInk).lineLimit(2)
                            if let badge = post.author.verified { NXVerifiedBadge(badge: badge, size: 15) }
                            if post.author.isProtected { Image(systemName: "lock.fill").font(.caption).foregroundStyle(actions.style.surface.secondaryInk) }
                        }
                        Text("@" + post.author.handle).font(.subheadline)
                            .foregroundStyle(actions.style.surface.secondaryInk).lineLimit(spacious ? 2 : 1)
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                menu.padding(.trailing, -9)
            }
            .padding(.bottom, 4)
            if !post.readingText.isEmpty {
                text.textSelection(.enabled)
                    .environment(\.openURL, OpenURLAction(handler: handleRichLink))
                    .accessibilityIdentifier("reader.detail.\(post.id)")
                if translatable {
                    Button {
                        if case .loading = translation { actions.cancelTranslate?(post.id) }
                        else { actions.translate?(post) }
                    } label: {
                        Label(translationToggleLabel, systemImage: "globe")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(actions.style.tint)
                            .frame(minHeight: 36)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("reader.translate.\(post.id)")
                }
            } else if missingContent {
                VStack(alignment: .leading, spacing: 8) {
                    Text("正文暂不可用").font(.subheadline).foregroundStyle(.secondary)
                    if let url = post.permalink, let openWebFallback = actions.openWebFallback {
                        Button {
                            openWebFallback(url, nxL("正文暂不可用"))
                        } label: {
                            Label("临时在网页版查看原帖", systemImage: "safari")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(actions.style.tint)
                        }
                        .accessibilityIdentifier("reader.missingContent.webFallback")
                    }
                }
            }
        } else if spacious {
            HStack(alignment: .top, spacing: ReaderStyle.gutter) {
                avatar
                Button { actions.open(post.id) } label: {
                    author.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .accessibilityIdentifier("reader.post.\(post.id)")
                menu.padding(.trailing, -8)
            }
            Button { actions.open(post.id) } label: {
                summary.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
        } else {
            HStack(alignment: .top, spacing: ReaderStyle.gutter) {
                avatar
                Button { actions.open(post.id) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        author.padding(.trailing, 33)
                        summary
                    }
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("reader.post.\(post.id)")
                .overlay(alignment: .topTrailing) {
                    menu.padding(.top, -12).padding(.trailing, -9)
                }
            }
        }
    }

    @ViewBuilder private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let replyingTo {
                Text("回复 @\(replyingTo)").font(.footnote).lineLimit(1)
                    .foregroundStyle(actions.style.tint)
            }
            if !post.readingText.isEmpty { text }
            else if missingContent {
                Text("打开帖子查看内容").font(.subheadline).foregroundStyle(.secondary)
            }
            formHint
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: actions.style.density.itemSpacing) {
            if post.isPinned {
                Label("置顶帖子", systemImage: "pin.fill")
                    .font(.caption.weight(.medium)).foregroundStyle(actions.style.surface.secondaryInk)
                    .padding(.leading, indent)
            }
            if let sharedBy {
                Label("\(sharedBy) \(nxL("转发了"))", systemImage: "arrow.2.squarepath")
                    .font(.caption.weight(.medium)).foregroundStyle(actions.style.surface.secondaryInk)
                    .padding(.leading, indent)
            }
            if post.id.hasPrefix("file:") {
                Label("本地导入", systemImage: "doc.text").font(.caption).foregroundStyle(.secondary)
                    .padding(.leading, indent)
            }
            heading
            if offersInlineTranslateCue {
                Button { actions.translate?(post) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "globe").font(.caption2)
                        Text("翻译").font(.caption.weight(.medium))
                    }
                    .foregroundStyle(actions.style.tint)
                    .padding(.vertical, 2)
                }
                .buttonStyle(.plain)
                .padding(.leading, indent)
                .accessibilityIdentifier("reader.inlineTranslate.\(post.id)")
            }
            if let translation, !translationHidden {
                ReaderTranslationBox(
                    state: translation,
                    focus: focus,
                    tint: actions.style.tint,
                    surface: actions.style.surface,
                    fontSize: CGFloat(actions.style.fontSize + (focus ? 1 : 0)) * scale,
                    fontDesign: actions.style.fontDesign.swiftUIDesign,
                    lineSpacing: CGFloat(actions.style.lineSpacing),
                    retry: { actions.translate?(post) },
                    cancel: { actions.cancelTranslate?(post.id) },
                    hide: { actions.translate?(post) }
                )
                .padding(.leading, indent)
                .accessibilityIdentifier("reader.translationBox.\(post.id)")
            }
            if !post.media.isEmpty {
                ReaderMediaGrid(items: post.media,
                                cornerRadius: actions.style.mediaRadius,
                                open: { media, index in actions.openMedia(media, at: index, sourcePermalink: post.statusPermalink) },
                                playback: inlinePlayback,
                                onStartVideo: { actions.onVisitPost?(post) })
                    .padding(.leading, indent)
            } else if post.hasUnloadedMedia {
                if focus {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("媒体暂不可用", systemImage: "photo").font(.subheadline).foregroundStyle(.secondary)
                        if let url = post.permalink, let openWebFallback = actions.openWebFallback {
                            Button {
                                openWebFallback(url, nxL("媒体暂不可用"))
                            } label: {
                                Label("临时在网页版查看原帖", systemImage: "safari")
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(actions.style.tint)
                            }
                            .accessibilityIdentifier("reader.unloadedMedia.webFallback")
                        }
                    }
                } else {
                    Button { actions.open(post.id) } label: {
                        Label("打开详情查看媒体", systemImage: "photo.on.rectangle")
                            .font(.subheadline).foregroundStyle(.tint).frame(minHeight: 44)
                    }.padding(.leading, indent)
                }
            }
            if let poll = post.poll {
                ReaderPollView(
                    poll: poll,
                    accent: actions.style.tint,
                    surface: actions.style.surface,
                    onVote: actions.votePoll.map { handler in { choiceID in handler(post, choiceID) } }
                )
                    .padding(.leading, indent)
                    .accessibilityIdentifier("reader.poll.\(post.id)")
            }
            if let article = post.article {
                ReaderArticleCardView(article: article, accent: actions.style.tint) { url in
                    if !openWebURL(url) {
                        UIApplication.shared.open(url)
                    }
                }
                .padding(.leading, indent)
                .accessibilityIdentifier("reader.article.\(post.id)")
            }
            if let linkCard = post.linkCard {
                ReaderLinkCardView(card: linkCard, accent: actions.style.tint) { url in
                    if !openWebURL(url) {
                        UIApplication.shared.open(url)
                    }
                }
                .padding(.leading, indent)
                .accessibilityIdentifier("reader.linkCard.\(post.id)")
            }
            ForEach(post.links, id: \.self) { url in
                ReaderLinkPreview(url: url, accent: actions.style.tint) { target in
                    if !openWebURL(target) {
                        UIApplication.shared.open(target)
                    }
                }
                .padding(.leading, indent)
            }
            if let note = post.communityNote {
                ReaderCommunityNoteView(note: note, accent: actions.style.tint)
                    .padding(.leading, indent)
                    .accessibilityIdentifier("reader.communityNote.\(post.id)")
            }
            if let quoted {
                Button { actions.open(quoted.id) } label: {
                    ReaderQuote(post: quoted, style: actions.style)
                }
                    .accessibilityIdentifier("reader.quote.\(post.id)").padding(.leading, indent)
            }
            if focus {
                if let date = post.displayDate {
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                        .font(.footnote).foregroundStyle(actions.style.surface.secondaryInk).padding(.vertical, 5)
                }
                Divider()
            }
            actionBar.padding(.leading, indent).padding(.top, focus ? -3 : -5)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, ReaderStyle.margin)
        .padding(.top, actions.style.density.verticalPadding)
        .padding(.bottom, focus ? 6 : max(2, actions.style.density.verticalPadding - 10))
        .frame(maxWidth: 720, alignment: .leading).frame(maxWidth: .infinity)
        .background(actions.style.surface.canvasBackground)
        .contextMenu {
            if interactive {
                Button { actions.interact?(post, .like) } label: {
                    Label(post.liked == true ? "取消点赞" : "点赞", systemImage: post.liked == true ? "heart.slash" : "heart")
                }
                Button { actions.interact?(post, .bookmark) } label: {
                    Label(post.bookmarked == true ? "移出 X 书签" : "加入 X 书签", systemImage: "bookmark")
                }
                Button { actions.interact?(post, .reply) } label: {
                    Label("回复帖子", systemImage: "arrowshape.turn.up.left")
                }
            }
            if let toggleWatchLater = actions.toggleWatchLater, post.permalink != nil {
                let inLater = actions.isWatchLater?(post.id) == true
                Button { toggleWatchLater(post) } label: {
                    Label(inLater ? "移出稍后看" : "加入稍后看", systemImage: "clock")
                }
            }
            if translatable {
                Button { actions.translate?(post) } label: {
                    Label(translationToggleLabel, systemImage: "globe")
                }
            }
            Divider()
            Button { UIPasteboard.general.string = post.text } label: {
                Label("复制原文", systemImage: "doc.on.doc")
            }
            if !post.readingText.isEmpty, let selectText = actions.selectText {
                Button { selectText(post) } label: {
                    Label("自由划选文字", systemImage: "selection.pin.in.out")
                }
            }
            if let shareCard = actions.shareCard {
                Button { shareCard(post, quoted) } label: {
                    Label("生成分享卡片", systemImage: "photo.artframe")
                }
            }
            if !post.readingText.isEmpty, let summarize = actions.summarizeText {
                Button { summarize(post.readingText) } label: {
                    Label("AI 摘要", systemImage: "sparkles")
                }
            }
            if let deletePost = actions.deletePost, actions.canDeletePost?(post) == true {
                Divider()
                Button(role: .destructive) { deletePost(post) } label: {
                    Label("删除帖子", systemImage: "trash")
                }
            }
        }
    }

    private var actionBar: some View {
        HStack(spacing: 0) {
            if interactive, let url = post.permalink {
                action(.reply, "bubble.left", count: post.replyCount, id: "reply")
                action(.repost, "arrow.2.squarepath", count: post.repostCount, id: "repost",
                       active: post.reposted == true, highlight: .green)
                action(.like, post.liked == true ? "heart.fill" : "heart", count: post.likeCount, id: "like",
                       active: post.liked == true, highlight: .pink)
                action(.bookmark, post.bookmarked == true ? "bookmark.fill" : "bookmark", count: nil,
                       id: "xBookmark", active: post.bookmarked == true, highlight: actions.style.tint)
                ShareLink(item: url) {
                    Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }.accessibilityLabel("分享帖子").accessibilityIdentifier("reader.share.\(post.id)")
                    .padding(.trailing, -10)
            } else {
                if !focus {
                    Button { actions.open(post.id) } label: {
                        let count = post.replyCount ?? 0
                        Label(count > 0 ? "\(count) 条回复" : "查看详情", systemImage: "bubble.left")
                            .font(.footnote).frame(minHeight: 44)
                    }
                }
                Spacer()
                localStar.labelStyle(.iconOnly).foregroundStyle(saved ? Color.orange : ReaderStyle.subdued)
                    .frame(width: 44, height: 44)
            }
        }
        .font(.system(size: spacious ? 21 : 16, weight: .regular))
        .foregroundStyle(ReaderStyle.subdued)
    }

    private func action(_ kind: ReaderInteraction, _ symbol: String, count: Int?, id: String,
                        active: Bool = false, highlight: Color = .primary) -> some View {
        let label = kind == .bookmark ? "X 书签" : kind.title
        let showCount = !actions.style.zenMode
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            actions.interact?(post, kind)
        } label: {
            let layout = spacious ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
            layout {
                Image(systemName: symbol)
                    .nxSymbolBounce(value: active)
                if showCount, let count, count > 0 {
                    Text(ReaderPost.shortCount(count)).font(.caption).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.7).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .contentTransition(.numericText())
                }
            }
            .padding(.leading, kind == .bookmark ? 8 : 0)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: spacious ? .center : .leading)
            .contentShape(Rectangle())
        }
        .foregroundStyle(active ? highlight : actions.style.surface.secondaryInk)
        .accessibilityLabel(label)
        .accessibilityValue(count.map { String($0) } ?? "")
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("reader." + id + (focus ? "" : "." + post.id))
    }
}

private struct ReaderTranslationBox: View {
    let state: ReaderTranslationState
    let focus: Bool
    let tint: Color
    var surface: NXSurfaceTheme = .auto
    let fontSize: CGFloat
    var fontDesign: Font.Design = .default
    let lineSpacing: CGFloat
    let retry: () -> Void
    let cancel: () -> Void
    let hide: () -> Void
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Capsule()
                .fill(tint)
                .frame(width: 3)
                .padding(.vertical, 4)
            VStack(alignment: .leading, spacing: 6) {
                switch state {
                case .loading:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).tint(tint)
                        Text("正在翻译…").font(.footnote).foregroundStyle(surface.secondaryInk)
                        Spacer(minLength: 4)
                        Button("取消", action: cancel)
                            .font(.footnote.weight(.medium)).foregroundStyle(tint)
                    }
                case .translated(let text, let provider):
                    HStack(spacing: 8) {
                        Label("译文 · \(provider)", systemImage: "globe")
                            .font(.caption.weight(.medium)).foregroundStyle(surface.secondaryInk)
                        Spacer(minLength: 4)
                        Button {
                            UIPasteboard.general.string = text
                            copied = true
                            Task { @MainActor in
                                try? await Task.sleep(for: .seconds(1.5))
                                copied = false
                            }
                        } label: {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .font(.caption)
                                .foregroundStyle(copied ? .green : surface.secondaryInk)
                        }
                        .accessibilityLabel("复制译文")
                        Button("收起", action: hide)
                            .font(.caption.weight(.medium)).foregroundStyle(tint)
                    }
                    if focus {
                        Text(text)
                            .font(.system(size: fontSize, design: fontDesign))
                            .foregroundStyle(surface.primaryInk)
                            .lineSpacing(lineSpacing)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    } else {
                        Text(text)
                            .font(.system(size: fontSize, design: fontDesign))
                            .foregroundStyle(surface.primaryInk)
                            .lineSpacing(lineSpacing)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                case .failed(let message):
                    HStack(alignment: .top, spacing: 8) {
                        Text(message).font(.footnote).foregroundStyle(surface.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("重试", action: retry)
                            .font(.footnote.weight(.medium)).foregroundStyle(tint)
                    }
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 12)
            .padding(.vertical, 10)
        }
        .padding(.leading, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(surface.elevatedSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct ReaderLinkPreview: View {
    let url: URL
    let accent: Color
    let onOpen: (URL) -> Void

    var body: some View {
        Button { onOpen(url) } label: {
            HStack(spacing: 10) {
                Image(systemName: "link").font(.body.weight(.medium))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(accent).frame(width: 34, height: 34)
                    .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text(url.host ?? url.absoluteString).font(.subheadline.weight(.semibold))
                    if url.path.count > 1 {
                        Text(url.path).font(.caption).foregroundStyle(.secondary).truncationMode(.middle)
                    }
                }.lineLimit(1)
                Spacer(minLength: 2)
                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
            }
            .padding(10).contentShape(Rectangle())
            .background(Color(uiColor: .secondarySystemBackground).opacity(0.55),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开链接 " + url.absoluteString)
    }
}

private struct ReaderCardRemoteImage: View {
    let url: URL
    var pixels: Int = 840
    @State private var image: UIImage?

    init(url: URL, pixels: Int = 840) {
        self.url = url
        self.pixels = pixels
        _image = State(initialValue: ImageMemoryCache.shared.image(for: url, maxPixelSize: pixels))
    }

    var body: some View {
        Rectangle()
            .fill(Color(uiColor: .secondarySystemBackground))
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "link").foregroundStyle(.secondary)
                }
            }
            .clipped()
            .task(id: url) {
                if let hit = ImageMemoryCache.shared.image(for: url, maxPixelSize: pixels) {
                    image = hit
                    return
                }
                let loaded = await ImageMemoryCache.shared.readerThumbnail(url: url, pixels: pixels)
                if !Task.isCancelled { image = loaded }
            }
    }
}

private struct ReaderLinkCardView: View {
    let card: ReaderPost.LinkCard
    let accent: Color
    let onOpen: (URL) -> Void

    var body: some View {
        Button { onOpen(card.url) } label: {
            Group {
                if let imageURL = card.imageURL, card.largeImage {
                    VStack(alignment: .leading, spacing: 0) {
                        ReaderCardRemoteImage(url: imageURL)
                            .aspectRatio(1.91, contentMode: .fit)
                            .overlay(alignment: .bottomLeading) {
                                if card.isVideoCard {
                                    externalVideoBadge
                                }
                            }
                        metadata.padding(11)
                    }
                } else if let imageURL = card.imageURL {
                    HStack(spacing: 0) {
                        ReaderCardRemoteImage(url: imageURL, pixels: 288)
                            .frame(width: 96, height: 96)
                            .overlay {
                                if card.isVideoCard {
                                    Image(systemName: "play.fill")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 30, height: 30)
                                        .background(.black.opacity(0.62), in: Circle())
                                }
                            }
                        metadata.padding(10)
                    }
                } else {
                    metadata.padding(11)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemBackground).opacity(0.45))
            .clipShape(RoundedRectangle(cornerRadius: ReaderStyle.mediaRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: ReaderStyle.mediaRadius, style: .continuous)
                .strokeBorder(ReaderStyle.border, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(card.isVideoCard ? "外链视频卡片：\(card.title)，来源 \(card.domain)" : "链接卡片：\(card.title)，来源 \(card.domain)")
    }

    private var externalVideoBadge: some View {
        Label("外链视频", systemImage: "play.tv.fill")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.black.opacity(0.68), in: Capsule())
            .padding(8)
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: card.isVideoCard && card.imageURL == nil ? "link" : "globe").font(.caption2)
                Text(card.domain).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.right").font(.caption2)
            }
            .font(.caption).foregroundStyle(ReaderStyle.subdued)
            Text(card.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if let description = card.description, !description.isEmpty {
                Text(description)
                    .font(.caption)
                    .foregroundStyle(ReaderStyle.subdued)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
        }
    }
}

private struct ReaderArticleCardView: View {
    let article: ReaderPost.Article
    let accent: Color
    let onOpen: (URL) -> Void

    var body: some View {
        let cardContent = VStack(alignment: .leading, spacing: 0) {
            if let cover = article.coverURL {
                ReaderCardRemoteImage(url: cover)
                    .aspectRatio(1.91, contentMode: .fit)
            }
            VStack(alignment: .leading, spacing: 5) {
                Label("X 长文章", systemImage: "doc.richtext")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
                Text(article.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                if let preview = article.preview, !preview.isEmpty {
                    Text(preview)
                        .font(.subheadline)
                        .foregroundStyle(ReaderStyle.subdued)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(uiColor: .secondarySystemBackground).opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: ReaderStyle.mediaRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: ReaderStyle.mediaRadius, style: .continuous)
            .strokeBorder(ReaderStyle.border, lineWidth: 1))

        if let url = article.url {
            Button { onOpen(url) } label: { cardContent.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityLabel("打开长文章：\(article.title)")
        } else {
            cardContent
        }
    }
}

private struct ReaderPollView: View {
    let poll: ReaderPost.Poll
    let accent: Color
    var surface: NXSurfaceTheme = .auto
    var onVote: ((Int) -> Void)? = nil

    private var canVote: Bool {
        guard !poll.isFinal, poll.selectedChoice == nil, poll.cardURI != nil, onVote != nil else { return false }
        if let endsAt = poll.endsAt, endsAt <= Date() { return false }
        return true
    }

    var body: some View {
        let total = max(1, poll.totalVotes)
        let winner = poll.winningChoiceID
        let showResults = !canVote || poll.selectedChoice != nil || poll.isFinal
        VStack(alignment: .leading, spacing: 8) {
            ForEach(poll.choices) { choice in
                let fraction = poll.totalVotes > 0 ? Double(choice.count) / Double(total) : 0
                let percent = Int((fraction * 100).rounded())
                let highlight = (poll.isFinal && winner == choice.id) || poll.selectedChoice == choice.id
                let rowContent = ZStack(alignment: .leading) {
                    if showResults {
                        GeometryReader { proxy in
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(highlight ? accent.opacity(0.24) : Color(uiColor: .tertiarySystemFill))
                                .frame(width: max(4, proxy.size.width * CGFloat(fraction)))
                                .animation(.spring(response: 0.45, dampingFraction: 0.85), value: fraction)
                        }
                    }
                    HStack(spacing: 8) {
                        Text(choice.label)
                            .font(.subheadline.weight(highlight || canVote ? .semibold : .regular))
                            .foregroundStyle(canVote ? accent : surface.primaryInk)
                            .lineLimit(2)
                        if poll.selectedChoice == choice.id {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption).foregroundStyle(accent)
                        }
                        Spacer(minLength: 6)
                        if showResults {
                            Text("\(percent)%")
                                .font(.caption.weight(.semibold)).monospacedDigit()
                                .foregroundStyle(highlight ? accent : surface.secondaryInk)
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                }
                .frame(minHeight: 40)
                .background(
                    canVote ? accent.opacity(0.08) : surface.elevatedSurface.opacity(0.7),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(canVote ? accent.opacity(0.38) : .clear, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                if canVote, let onVote {
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        onVote(choice.id)
                    } label: {
                        rowContent
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("投票给：\(choice.label)")
                } else {
                    rowContent
                }
            }
            HStack(spacing: 6) {
                Text("\(ReaderPost.shortCount(poll.totalVotes).isEmpty ? "0" : ReaderPost.shortCount(poll.totalVotes)) 票")
                Text("·")
                if poll.isFinal {
                    Text("已结束")
                } else if let endsAt = poll.endsAt {
                    if endsAt <= Date() {
                        Text("已结束")
                    } else {
                        Text("截止 \(endsAt, format: .relative(presentation: .named, unitsStyle: .abbreviated))")
                    }
                } else {
                    Text(canVote ? "轻点选项即可投票" : "投票进行中")
                }
            }
            .font(.caption).foregroundStyle(surface.secondaryInk)
        }
        .padding(12)
        .background(surface.elevatedSurface.opacity(0.45),
                    in: RoundedRectangle(cornerRadius: ReaderStyle.mediaRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: ReaderStyle.mediaRadius, style: .continuous)
            .strokeBorder(surface.hairlineBorder, lineWidth: 1))
    }
}

private struct ReaderCommunityNoteView: View {
    let note: ReaderPost.CommunityNote
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "person.2.badge.key.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
                Text(note.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            Text(note.body)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(accent.opacity(0.22), lineWidth: 1))
    }
}

struct ReaderCollapsedCard: View {
    let author: ReaderPost.Author
    let reason: String
    let accent: Color
    let onExpand: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "eye.slash")
                .font(.subheadline)
                .foregroundStyle(ReaderStyle.subdued)
            VStack(alignment: .leading, spacing: 2) {
                Text("已折叠 @\(author.handle) 的帖子")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text("匹配规则：\(reason)")
                    .font(.caption)
                    .foregroundStyle(ReaderStyle.subdued)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Button("查看", action: onExpand)
                .font(.footnote.weight(.medium))
                .foregroundStyle(accent)
                .frame(minHeight: 36)
        }
        .padding(.horizontal, ReaderStyle.margin)
        .padding(.vertical, 10)
        .frame(maxWidth: 720, alignment: .leading)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("reader.collapsedCard")
    }
}

private struct ReaderQuote: View {
    let post: ReaderPost
    var style: ReaderStyle? = nil

    private var surface: NXSurfaceTheme { style?.surface ?? .auto }
    private var tint: Color { style?.tint ?? .accentColor }
    private var radius: CGFloat { style?.mediaRadius ?? ReaderStyle.mediaRadius }

    private var highlightedText: AttributedString {
        var result = AttributedString()
        for token in ReaderRichText.tokenize(post.readingText) {
            switch token {
            case .text(let plain):
                result += AttributedString(plain)
            case .mention(let h):
                var p = AttributedString("@" + h); p.foregroundColor = tint; result += p
            case .hashtag(let t):
                var p = AttributedString("#" + t); p.foregroundColor = tint; result += p
            case .cashtag(let t):
                var p = AttributedString("$" + t); p.foregroundColor = tint; result += p
            case .link(_, let label):
                var p = AttributedString(label); p.foregroundColor = tint; result += p
            }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    ReaderAvatar(handle: post.author.handle, size: 20, url: post.author.avatarURL)
                    Text(post.author.name).font(.subheadline.weight(.semibold)).foregroundStyle(surface.primaryInk).layoutPriority(1)
                    if let badge = post.author.verified { NXVerifiedBadge(badge: badge, size: 12).layoutPriority(2) }
                    Text("@" + post.author.handle).font(.caption).foregroundStyle(surface.secondaryInk)
                    Spacer(minLength: 4)
                    if let date = post.displayDate {
                        Text(date, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                            .font(.caption2).foregroundStyle(surface.secondaryInk).layoutPriority(2)
                    }
                }.lineLimit(1)
                if !post.readingText.isEmpty {
                    Text(highlightedText)
                        .font(.subheadline)
                        .foregroundStyle(surface.primaryInk)
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let host = post.links.first?.host {
                    Label(host, systemImage: "link").font(.footnote).foregroundStyle(surface.secondaryInk).lineLimit(1)
                }
            }.padding(11).frame(maxWidth: .infinity, alignment: .leading)
            if let picture = post.media.first {
                ReaderThumbnail(item: picture, fitVideo: picture.movie != nil)
                    .aspectRatio(2.05, contentMode: .fit)
                    .overlay(alignment: .topTrailing) {
                        if post.media.count > 1 {
                            Text("+\(post.media.count - 1)")
                                .font(.caption2.weight(.bold)).monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(.black.opacity(0.68), in: Capsule())
                                .padding(8)
                        }
                    }
            }
        }
        .background(surface.elevatedSurface.opacity(0.42))
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
            .strokeBorder(surface.hairlineBorder, lineWidth: 1))
        .contentShape(Rectangle())
    }
}

extension ImageMemoryCache {
    // Serve L1/L2 hits immediately with zero artificial delay; avoid blocking the main thread.
    func readerThumbnail(url: URL, pixels: Int) async -> UIImage? {
        if let hit = image(for: url, maxPixelSize: pixels) { return hit }
        return await loadThumbnail(url: url, maxPixelSize: pixels, session: activeSession)
    }
}

struct ReaderArtwork: View {
    let item: ReaderPost.Media
    let fitVideo: Bool
    @State private var thumbnail: UIImage?

    init(item: ReaderPost.Media, fitVideo: Bool) {
        self.item = item
        self.fitVideo = fitVideo
        if let url = item.remoteArtworkURL {
            _thumbnail = State(initialValue: ImageMemoryCache.shared.image(for: url, maxPixelSize: 840))
        } else {
            _thumbnail = State(initialValue: UIImage(named: item.artwork + ".jpg"))
        }
    }

    var body: some View {
        Group {
            if let thumbnail {
                let picture = Image(uiImage: thumbnail).resizable()
                if fitVideo {
                    // Keep subtitles and edges in frame without a second image request.
                    GeometryReader { proxy in
                        let size = proxy.size
                        let imageRatio = thumbnail.size.width / max(1, thumbnail.size.height)
                        if abs(imageRatio - size.width / max(1, size.height)) > 0.03 {
                            picture.scaledToFill().frame(width: size.width, height: size.height)
                                .clipped().blur(radius: 16, opaque: true).overlay(.black.opacity(0.24))
                        }
                        picture.scaledToFit().frame(width: size.width, height: size.height)
                    }
                } else { picture.scaledToFill() }
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .task(id: item.artwork) {
            guard let url = item.remoteArtworkURL else {
                thumbnail = UIImage(named: item.artwork + ".jpg")
                return
            }
            if let hit = ImageMemoryCache.shared.image(for: url, maxPixelSize: 840) {
                thumbnail = hit
                return
            }
            let loaded = await ImageMemoryCache.shared.readerThumbnail(url: url, pixels: 840)
            if !Task.isCancelled { thumbnail = loaded }
        }
    }
}

extension ReaderPost.Media {
    var remoteArtworkURL: URL? { Self.secureURL(artwork) }
}

struct ReaderThumbnail: View {
    let item: ReaderPost.Media
    var fitVideo = false

    var body: some View {
        Rectangle().fill(Color(uiColor: .secondarySystemBackground))
            .overlay { ReaderArtwork(item: item, fitVideo: fitVideo) }
            .clipped()
            .overlay {
                if item.movie != nil {
                    Image(systemName: "play.fill").font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white).frame(width: 44, height: 44)
                        .background(.black.opacity(0.52), in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.65), lineWidth: 1))
                }
            }
            .overlay(alignment: .bottomLeading) {
                if item.isAnimatedGIF {
                    Text("GIF")
                        .font(.caption2.bold()).foregroundStyle(.white)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.black.opacity(0.66), in: RoundedRectangle(cornerRadius: 5))
                        .padding(8)
                } else if item.movie != nil, let seconds = item.duration {
                    Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                        .monospacedDigit().font(.caption2.bold()).foregroundStyle(.white)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 5))
                        .padding(8)
                } else if item.movie == nil, let ratio = item.aspectRatio, ratio < 0.48 {
                    Text("长图")
                        .font(.caption2.bold()).foregroundStyle(.white)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.black.opacity(0.66), in: RoundedRectangle(cornerRadius: 5))
                        .padding(8)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !item.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("ALT")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.black.opacity(0.66), in: RoundedRectangle(cornerRadius: 4))
                        .padding(8)
                }
            }
            .contentShape(Rectangle())
    }
}

private struct ReaderMediaGrid: View {
    let items: [ReaderPost.Media]
    var cornerRadius: CGFloat = ReaderStyle.mediaRadius
    let open: ([ReaderPost.Media], Int) -> Void
    let playback: ReaderPlayback?
    var onStartVideo: (() -> Void)? = nil
    @State private var revealedSensitive = false

    private var sensitiveLabel: String? {
        items.compactMap(\.sensitiveWarning).first
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let ratio = items.count == 1 ? items[0].previewRatio : 1.52
        Color.clear.aspectRatio(CGFloat(ratio), contentMode: .fit)
            .overlay {
                if items.count == 1, let playback, let item = items.first, item.movieURL != nil {
                    ReaderInlineMovie(item: item, playback: playback, onStart: onStartVideo) { open(items, 0) }
                        .id(item.movieURL)
                        .accessibilityHidden(sensitiveLabel != nil && !revealedSensitive)
                } else {
                    grid
                        .accessibilityHidden(sensitiveLabel != nil && !revealedSensitive)
                }
            }
            .nxOnChange(of: items.first?.artwork) { _, _ in
                revealedSensitive = false
            }
            .overlay {
                if let warning = sensitiveLabel, !revealedSensitive {
                    ZStack {
                        Rectangle().fill(.ultraThinMaterial)
                        VStack(spacing: 8) {
                            Image(systemName: "eye.slash.fill").font(.title3)
                            Text(warning).font(.footnote.weight(.medium))
                            Button("显示媒体") { revealedSensitive = true }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                        }
                        .foregroundStyle(.primary)
                        .padding(14)
                    }
                    .accessibilityIdentifier("reader.sensitiveVeil")
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(ReaderStyle.border, lineWidth: 0.5).allowsHitTesting(false))
    }

    private var grid: some View {
        HStack(spacing: 2) {
            if items.count >= 4 {
                VStack(spacing: 2) { thumbnail(0); thumbnail(2) }
                VStack(spacing: 2) { thumbnail(1); thumbnail(3) }
            } else {
                thumbnail(0)
                if items.count == 2 { thumbnail(1) }
                if items.count >= 3 {
                    VStack(spacing: 2) { thumbnail(1); thumbnail(2) }
                }
            }
        }
    }

    private func thumbnail(_ i: Int) -> some View {
        let item = items[i]
        return Button { open(items, i) } label: {
            ReaderThumbnail(item: item, fitVideo: items.count == 1 && item.movie != nil)
        }
        .accessibilityLabel((item.movie == nil ? "查看图片，" : "播放视频，") + item.description)
        .accessibilityIdentifier("reader.media.\(item.artwork)")
    }
}
