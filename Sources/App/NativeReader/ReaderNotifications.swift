import SwiftUI

struct ReaderNotifications: View {
    @ObservedObject var store: ReaderStore
    let actions: ReaderActions
    var active: Bool = true
    @State private var filter = ReaderNotice.Filter.all

    var body: some View {
        Group {
            if store.canBrowse {
                ReaderLivePage(store: store, actions: actions, section: .notifications, active: active)
            } else {
                VStack(spacing: 0) {
                    ReaderNotificationTabs(filter: $filter)
                    ScrollView {
                        Text("离线样本 · @yizhou").font(.footnote).foregroundStyle(.secondary).padding(.top)
                        ReaderNoticeList(items: samples.filter(filter.accepts), actions: actions)
                    }
                    .background(actions.style.surface.canvasBackground)
                }
            }
        }
        .navigationTitle("通知")
        .onAppear {
            store.markNotificationsRead()
        }
    }

    private var samples: [ReaderNotice] {
        store.notifications.map { post in
            ReaderNotice(id: post.id, text: post.text, postID: post.id,
                         kind: post.quotedID == nil ? .reply : .quote, author: post.author, date: post.displayDate)
        }
    }
}

struct ReaderNotificationTabs: View {
    @Binding var filter: ReaderNotice.Filter

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ReaderNotice.Filter.displayCases, id: \.self) { item in
                    let selected = filter == item
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) { filter = item }
                    } label: {
                        Text(nxL(item.rawValue))
                            .font(.subheadline.weight(selected ? .semibold : .medium))
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                selected ? Color.accentColor : Color(uiColor: .secondarySystemBackground),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, ReaderStyle.margin)
            .padding(.vertical, 8)
        }
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct ReaderNoticeList: View {
    let items: [ReaderNotice]
    let actions: ReaderActions
    var showEmpty = true
    var onNearEnd: (() -> Void)? = nil

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if items.isEmpty && showEmpty {
                ContentUnavailableView("暂无此类通知", systemImage: "bell")
                    .padding(.top, 32)
            }
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                Group {
                    if let postID = item.postID {
                        Button { actions.open(postID) } label: {
                            ReaderNoticeRow(item: item, showsChevron: true)
                        }
                        .buttonStyle(.plain).accessibilityHint("查看帖子")
                    } else if let author = item.author, let openAuthor = actions.openAuthor {
                        Button { openAuthor(author.handle) } label: {
                            ReaderNoticeRow(item: item, showsChevron: true)
                        }
                        .buttonStyle(.plain).accessibilityHint("查看 @\(author.handle) 的主页")
                    } else {
                        ReaderNoticeRow(item: item, showsChevron: false)
                    }
                }
                .onAppear {
                    if let onNearEnd, items.count >= 10, index >= items.count - 3 {
                        onNearEnd()
                    }
                }
                Divider().padding(.leading, ReaderStyle.margin + 42 + ReaderStyle.gutter)
            }
        }
        .frame(maxWidth: 720).frame(maxWidth: .infinity)
    }
}

private struct ReaderNoticeRow: View {
    let item: ReaderNotice
    var showsChevron: Bool = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private var category: (name: String, symbol: String, color: Color) {
        switch item.kind {
        case .reply: return ("回复", "bubble.left.fill", .blue)
        case .mention: return ("提及", "at", .indigo)
        case .like: return ("点赞", "heart.fill", .pink)
        case .repost: return ("转发", "arrow.2.squarepath", .green)
        case .follow: return ("关注", "person.badge.plus.fill", .blue)
        case .quote: return ("引用", "quote.bubble.fill", .purple)
        case .post: return ("帖子", "text.bubble.fill", .blue)
        case .update: return ("通知", "bell.fill", .secondary)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: ReaderStyle.gutter) {
            if let author = item.author {
                ReaderAvatar(handle: author.handle, size: 42, url: author.avatarURL)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: category.symbol).font(.caption2.bold()).foregroundStyle(category.color)
                            .dynamicTypeSize(...DynamicTypeSize.xLarge)
                            .frame(width: 20, height: 20).background(Color(uiColor: .systemBackground), in: Circle())
                            .offset(x: 3, y: 3).accessibilityHidden(true)
                    }
            } else {
                Image(systemName: category.symbol).foregroundStyle(category.color)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .frame(width: 42, height: 42).background(category.color.opacity(0.10), in: Circle())
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                        : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
                    layout {
                        if let author = item.author {
                            Text(author.name).font(.body.weight(.semibold)).lineLimit(2)
                        }
                        Text(category.name).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Spacer(minLength: 0)
                    if showsChevron {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    }
                }
                Text(item.text).font(.body).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                if let preview = item.preview, !preview.isEmpty && preview != item.text {
                    Text(preview).lineLimit(3).font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                }
                if let date = item.date {
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, ReaderStyle.margin).padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
