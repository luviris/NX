import SwiftUI

struct ReaderProfileHeader: View {
    let author: ReaderPost.Author
    let details: ReaderProfileDetails?
    let actions: ReaderActions
    var localSource: String? = nil
    var isOwnProfile: Bool = false
    @State private var banner: (URL, UIImage)?
    @State private var editingNote = false
    @State private var draftNote = ""

    private var accent: Color { actions.style.tint }
    private var surface: NXSurfaceTheme { actions.style.surface }
    private var savedNote: String { actions.authorNote?(author.handle) ?? "" }

    private var cover: some View {
        GeometryReader { geo in
            let minY = geo.frame(in: .named("readerProfileScroll")).minY
            let baseHeight: CGFloat = details?.bannerURL == nil ? 112 : 148
            let stretch = max(0, minY)
            LinearGradient(colors: [accent.opacity(0.42), accent.opacity(0.14)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay {
                    if let (key, image) = banner, key == details?.bannerURL {
                        Image(uiImage: image).resizable().scaledToFill()
                    }
                }
                .frame(width: geo.size.width, height: baseHeight + stretch)
                .clipped()
                .offset(y: -stretch)
                .contentShape(Rectangle())
                .onTapGesture {
                    if let url = details?.bannerURL {
                        let media = ReaderPost.Media(artwork: url.absoluteString, description: "\(author.name) 的头图")
                        actions.openMedia([media], at: 0)
                    }
                }
        }
        .frame(height: details?.bannerURL == nil ? 112 : 148)
        .accessibilityLabel(details?.bannerURL == nil ? "" : "查看头图")
        .task(id: details?.bannerURL) {
            guard let url = details?.bannerURL else { banner = nil; return }
            let image = await ImageMemoryCache.shared.loadThumbnail(
                url: url, maxPixelSize: 1440, session: ImageMemoryCache.shared.activeSession
            )
            guard !Task.isCancelled else { return }
            banner = image.map { (url, $0) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cover
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .bottom) {
                    Button {
                        if let avatarURL = author.avatarURL {
                            let full = avatarURL.absoluteString.replacingOccurrences(of: "_normal.", with: "_400x400.")
                            let media = ReaderPost.Media(artwork: full, description: "\(author.name) 的头像")
                            actions.openMedia([media], at: 0)
                        }
                    } label: {
                        ReaderAvatar(handle: author.handle, size: 78, url: author.avatarURL)
                            .overlay(Circle().stroke(surface.canvasBackground, lineWidth: 4))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("查看 \(author.name) 的头像大图")
                    .padding(.top, -36)

                    Spacer(minLength: 8)

                    if !isOwnProfile {
                    HStack(spacing: 8) {
                        if actions.saveAuthorNote != nil {
                            Button {
                                draftNote = savedNote
                                editingNote = true
                            } label: {
                                Label(savedNote.isEmpty ? "备注" : "编辑备注", systemImage: "note.text")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 11).padding(.vertical, 7)
                                    .background(surface.elevatedSurface, in: Capsule())
                                    .foregroundStyle(surface.primaryInk)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("reader.profile.noteButton")
                        }

                        if let uid = author.userID, ReaderMutation.validID(uid),
                           let isFollowing = details?.isFollowing,
                           let toggleFollow = actions.toggleFollow {
                            Button {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                toggleFollow(uid, author.handle, isFollowing)
                            } label: {
                                Text(isFollowing ? "正在关注" : "关注")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 16).padding(.vertical, 7)
                                    .background(
                                        isFollowing ? surface.elevatedSurface : accent,
                                        in: Capsule()
                                    )
                                    .foregroundStyle(isFollowing ? surface.primaryInk : actions.style.onTint)
                                    .overlay(
                                        Capsule().strokeBorder(isFollowing ? surface.hairlineBorder : .clear, lineWidth: 1)
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("reader.profile.followButton")
                        }
                    }
                    .padding(.top, 8)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(author.name)
                            .font(.title2.bold())
                            .foregroundStyle(surface.primaryInk)
                            .accessibilityAddTraits(.isHeader)
                        if let badge = author.verified ?? details?.verified {
                            NXVerifiedBadge(badge: badge, size: 17)
                        }
                        if author.isProtected || details?.isProtected == true {
                            Image(systemName: "lock.fill")
                                .font(.footnote)
                                .foregroundStyle(surface.secondaryInk)
                                .accessibilityLabel("私密账号")
                        }
                    }
                    HStack(spacing: 6) {
                        Text("@" + author.handle)
                            .font(.subheadline)
                            .foregroundStyle(surface.secondaryInk)
                            .textSelection(.enabled)
                        if details?.followedBy == true {
                            Text("关注了你")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(surface.secondaryInk)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(surface.elevatedSurface, in: Capsule())
                        }
                    }
                }

                if !savedNote.isEmpty {
                    Button {
                        draftNote = savedNote
                        editingNote = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "pin.fill")
                                .font(.caption2)
                                .foregroundStyle(accent)
                            Text("本机备注：\(savedNote)")
                                .font(.footnote)
                                .foregroundStyle(surface.primaryInk)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 4)
                            Image(systemName: "pencil")
                                .font(.caption2)
                                .foregroundStyle(surface.secondaryInk)
                        }
                        .padding(.horizontal, 11).padding(.vertical, 8)
                        .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("reader.profile.noteBanner")
                }

                if let localSource {
                    Text(localSource).font(.subheadline).foregroundStyle(surface.secondaryInk)
                }

                if let details {
                    if let biography = details.biography {
                        Text(biography)
                            .font(.body)
                            .foregroundStyle(surface.primaryInk)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if details.location != nil || details.joined != nil {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 16) { locationAndDate(details) }.fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading, spacing: 6) { locationAndDate(details) }
                        }
                        .font(.footnote).foregroundStyle(surface.secondaryInk)
                    }
                    if details.following != nil || details.followers != nil || details.posts != nil {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 18) { stats(details) }.fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading, spacing: 6) { stats(details) }
                        }
                        .font(.subheadline).padding(.top, 2)
                    }
                }
            }
            .padding(.horizontal, ReaderStyle.margin).padding(.bottom, 12)
        }
        .background(surface.canvasBackground)
        .alert("本机作者备注 · @\(author.handle)", isPresented: $editingNote) {
            TextField("仅保存在本机，清空可删除", text: $draftNote)
            Button("保存") {
                actions.saveAuthorNote?(author.handle, draftNote)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("备注仅在本设备可见，不会上传至 X。")
        }
    }

    @ViewBuilder private func locationAndDate(_ details: ReaderProfileDetails) -> some View {
        if let location = details.location { Label(location, systemImage: "mappin") }
        if let joined = details.joined {
            Label(joined.formatted(.dateTime.year().month()) + " 加入", systemImage: "calendar")
        }
    }

    @ViewBuilder private func stats(_ details: ReaderProfileDetails) -> some View {
        if let count = details.following {
            if let openFollowing = actions.openFollowing {
                Button { openFollowing(author.handle, author.userID) } label: {
                    stat(count, "正在关注")
                }.buttonStyle(.plain)
            } else {
                stat(count, "正在关注")
            }
        }
        if let count = details.followers {
            if let openFollowers = actions.openFollowers {
                Button { openFollowers(author.handle, author.userID) } label: {
                    stat(count, "关注者")
                }.buttonStyle(.plain)
            } else {
                stat(count, "关注者")
            }
        }
        if let count = details.posts { stat(count, "帖子") }
    }

    private func stat(_ count: Int, _ title: String) -> some View {
        HStack(spacing: 4) {
            Text(count == 0 ? "0" : ReaderPost.shortCount(count))
                .fontWeight(.semibold).monospacedDigit()
                .foregroundStyle(surface.primaryInk)
            Text(title).foregroundStyle(surface.secondaryInk)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title).accessibilityValue(String(count))
    }
}

struct ReaderProfileMedia: View {
    let posts: [ReaderPost]
    let actions: ReaderActions
    var onNearEnd: (() -> Void)? = nil

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
            ForEach(Array(posts.enumerated()), id: \.element.id) { index, post in
                if let first = post.media.first {
                    Button { actions.openMedia(post.media, at: 0, sourcePermalink: post.statusPermalink) } label: {
                        ReaderThumbnail(item: first)
                            .aspectRatio(1, contentMode: .fit)
                            .overlay(alignment: .topTrailing) {
                                if post.media.count > 1 {
                                    Image(systemName: "square.on.square.fill").font(.caption.bold())
                                        .foregroundStyle(.white).shadow(radius: 2).padding(8)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(first.movie == nil ? "查看图片，共 \(post.media.count) 张" : "播放视频")
                    .accessibilityHint("长按可查看帖子")
                    .accessibilityIdentifier("reader.profile.media.\(post.id)")
                    .accessibilityAction(named: "查看帖子") { actions.open(post.id) }
                    .contextMenu {
                        Button { actions.open(post.id) } label: { Label("查看帖子", systemImage: "text.bubble") }
                    }
                    .onAppear {
                        if let onNearEnd, posts.count >= 18, index >= posts.count - 3 {
                            onNearEnd()
                        }
                    }
                }
            }
        }
        .padding(.top, 2)
    }
}
