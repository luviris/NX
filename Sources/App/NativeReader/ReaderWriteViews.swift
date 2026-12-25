import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import ImageIO
import AVFoundation

private struct ReaderXPageKey: EnvironmentKey {
    static let defaultValue: (@MainActor (URL) -> AnyView)? = nil
}

extension EnvironmentValues {
    var readerXPage: (@MainActor (URL) -> AnyView)? {
        get { self[ReaderXPageKey.self] }
        set { self[ReaderXPageKey.self] = newValue }
    }
}

private struct ReaderHandoff: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerXPage) private var page
    let url: URL
    let title: String

    var body: some View {
        NavigationStack {
            Group {
                if let page { page(url) }
                else { Link("在 X 打开", destination: url) }
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }
}

enum ReaderInteraction {
    case reply, repost, quote, like, bookmark

    var title: String {
        switch self {
        case .reply: return "回复"
        case .repost: return "转发"
        case .quote: return "引用"
        case .like: return "点赞"
        case .bookmark: return "书签"
        }
    }
}

struct ReaderInteractionRequest: Identifiable {
    let id = UUID()
    let post: ReaderPost
    let action: ReaderInteraction
}

/// Executes Like / Bookmark / Repost optimistically & concurrently via the signed-in native session transport,
/// opening the rich composer sheet for Reply & Quote and falling back to X web only if unauthenticated.
struct ReaderInteractionPresenter: ViewModifier {
    @ObservedObject var store: ReaderStore
    @Binding var request: ReaderInteractionRequest?
    let open: (String) -> Void
    @State private var sheet: ReaderInteractionRequest?
    @State private var repostChoice: ReaderInteractionRequest?
    @State private var notice: String?

    func body(content: Content) -> some View {
        content
            .nxOnChange(of: request?.id) { _, _ in
                guard let request else { return }
                if request.action == .repost {
                    repostChoice = request
                } else {
                    Task { await begin(request) }
                }
            }
            .confirmationDialog(
                "转发或引用帖子",
                isPresented: Binding(get: { repostChoice != nil }, set: { if !$0 {
                    if sheet == nil && repostChoice != nil { request = nil }
                    repostChoice = nil
                } }),
                titleVisibility: .visible
            ) {
                if let choice = repostChoice {
                    let alreadyReposted = choice.post.reposted == true
                    Button(alreadyReposted ? "取消转发" : "转发原帖") {
                        repostChoice = nil
                        Task { await begin(choice) }
                    }
                    Button("引用并评论") {
                        let quoteReq = ReaderInteractionRequest(post: choice.post, action: .quote)
                        repostChoice = nil
                        request = nil
                        // Let the confirmation dialog dismiss cleanly before presenting the quote composer sheet.
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(160))
                            if request == nil {
                                request = quoteReq
                            }
                        }
                    }
                    Button("取消", role: .cancel) {
                        repostChoice = nil
                        request = nil
                    }
                }
            }
            .sheet(item: $sheet, onDismiss: { request = nil }) { item in
                if let writer = store.writer, item.action == .reply {
                    ReaderComposer(writer: writer, store: store, parent: item.post, open: open)
                } else if let writer = store.writer, item.action == .quote {
                    ReaderComposer(writer: writer, store: store, parent: nil, quoted: item.post, open: open)
                } else if item.action == .repost, item.post.reposted != true,
                          let intent = ReaderMutation.repostIntentURL(postID: item.post.id) {
                    ReaderHandoff(url: intent, title: "在 X 确认转发")
                } else if let url = item.post.permalink {
                    ReaderHandoff(url: url, title: "在 X 确认" + item.action.title)
                }
            }
            .alert("帖子互动", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(notice ?? "") }
    }

    @MainActor private func begin(_ item: ReaderInteractionRequest) async {
        defer { if sheet == nil { request = nil } }
        guard item.post.permalink != nil, let writer = store.writer else {
            notice = "当前模式暂不支持此互动。"
            return
        }
        if item.action == .reply || item.action == .quote {
            sheet = item
            return
        }
        if writer.transport == nil {
            _ = await writer.prepare()
        }
        guard writer.transport != nil else {
            sheet = item
            return
        }
        let target = store.post(item.post.id) ?? item.post
        request = nil
        switch item.action {
        case .like:
            Task { _ = await store.toggleLikeOptimistic(target) }
        case .repost:
            Task { _ = await store.toggleRepostOptimistic(target) }
        case .bookmark:
            Task { _ = await store.toggleBookmarkOptimistic(target) }
        case .reply, .quote:
            break
        }
    }
}

// MARK: - Rich Native Composer (Weighted Counter, Media + Alt-Text, Thread, Poll, Autocomplete, Draft Inbox)

struct ReaderComposerAttachment: Identifiable {
    let id = UUID()
    let data: Data
    let mimeType: String
    let isVideo: Bool
    let thumbnail: UIImage?
    var altText: String = ""
}

struct ReaderComposerSegment: Identifiable {
    let id = UUID()
    var text: String = ""
    var attachments: [ReaderComposerAttachment] = []
    var pollEnabled: Bool = false
    var pollOptions: [String] = ["", ""]
    var pollDurationMinutes: Int = 1440
}

private struct WeightedCounterRing: View {
    let weightedCount: Int
    let limit: Int = 280

    private var progress: Double {
        min(1.0, Double(weightedCount) / Double(limit))
    }

    private var remaining: Int {
        limit - weightedCount
    }

    private var ringColor: Color {
        if remaining < 0 { return .red }
        if remaining <= 20 { return .orange }
        return .accentColor
    }

    var body: some View {
        HStack(spacing: 6) {
            if remaining <= 20 {
                Text(remaining < 0 ? "\(weightedCount)（长文）" : "\(remaining)")
                    .font(.caption.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(remaining < 0 ? .orange : ringColor)
            }
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.14), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(ringColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.15), value: progress)
            }
            .frame(width: 22, height: 22)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("字数统计")
        .accessibilityValue("\(weightedCount) / \(limit)")
    }
}

struct ReaderComposer: View {
    @ObservedObject var writer: ReaderWriter
    @ObservedObject var store: ReaderStore
    let parent: ReaderPost?
    var quoted: ReaderPost? = nil
    var openPhotosInitially: Bool = false
    var startAsThread: Bool = false
    let open: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var segments: [ReaderComposerSegment] = [ReaderComposerSegment()]
    @State private var activeSegmentIndex: Int = 0
    @State private var replyAudience: ReaderReplyAudience = .everyone
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var editingAltTarget: (segmentIdx: Int, attachmentID: UUID)? = nil
    @State private var altTextDraft: String = ""
    @State private var showDraftInbox = false
    @State private var publishing = false
    @State private var publishStatus: String? = nil
    @State private var errorMessage: String? = nil
    @State private var ready = false
    @State private var confirmDiscard = false
    @State private var handoff = false
    @FocusState private var focusedSegmentID: UUID?

    private var primaryKey: String {
        ReaderMutation.publish(text: "", replyTo: parent?.id, quoteID: quoted?.id).key
    }

    private var navTitle: String {
        if parent != nil { return "写回复" }
        if quoted != nil { return "引用帖子" }
        return segments.count > 1 ? "写串推（\(segments.count) 条）" : "写帖子"
    }

    private var canPublish: Bool {
        !publishing && segments.allSatisfy { seg in
            !seg.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !seg.attachments.isEmpty
        }
    }

    private var activeSegment: ReaderComposerSegment? {
        segments.indices.contains(activeSegmentIndex) ? segments[activeSegmentIndex] : nil
    }

    private var autocompleteSuggestions: [String] {
        guard let text = activeSegment?.text, !text.isEmpty else { return [] }
        guard let lastToken = text.split(whereSeparator: \.isWhitespace).last.map(String.init) else { return [] }
        if lastToken.hasPrefix("@") {
            let prefix = String(lastToken.dropFirst()).lowercased()
            return store.suggestedAuthors
                .map { "@" + $0.handle }
                .filter { prefix.isEmpty || $0.lowercased().contains(prefix) }
                .prefix(6)
                .map { $0 }
        }
        if lastToken.hasPrefix("#") {
            let prefix = String(lastToken.dropFirst()).lowercased()
            let tags = store.recentSearches.filter { $0.hasPrefix("#") }
            return tags.filter { prefix.isEmpty || $0.lowercased().contains(prefix) }.prefix(6).map { $0 }
        }
        return []
    }

    private func applyAutocomplete(_ completion: String) {
        guard segments.indices.contains(activeSegmentIndex) else { return }
        var text = segments[activeSegmentIndex].text
        if let lastSpace = text.lastIndex(where: \.isWhitespace) {
            text = String(text[...lastSpace]) + completion + " "
        } else {
            text = completion + " "
        }
        segments[activeSegmentIndex].text = text
        syncPrimaryDraft()
    }

    private func syncPrimaryDraft() {
        guard let first = segments.first else { return }
        writer.draftDebounced(first.text, key: primaryKey)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let parent {
                            HStack(alignment: .top, spacing: 10) {
                                ReaderAvatar(handle: parent.author.handle, size: 32, url: parent.author.avatarURL)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("回复 @\(parent.author.handle)").font(.subheadline.weight(.semibold))
                                    Text(parent.readingText.isEmpty ? parent.text : parent.readingText)
                                        .font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                                }
                            }
                            .padding(.horizontal, 16).padding(.top, 10)
                            Divider().padding(.horizontal, 16)
                        }

                        ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                            segmentCard(index: index, segment: segment)
                        }

                        if let quoted {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 5) {
                                    Text(quoted.author.name).font(.subheadline.weight(.semibold))
                                    Text("@" + quoted.author.handle).font(.caption).foregroundStyle(.secondary)
                                }.lineLimit(1)
                                Text(quoted.readingText.isEmpty ? quoted.text : quoted.readingText)
                                    .font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                            .padding(.horizontal, 16)
                        }

                        if let publishStatus {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(publishStatus).font(.footnote).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 16)
                        }
                        if let errorMessage {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(errorMessage)
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                                if segments.first.map({ ReaderMutation.publish(text: $0.text, replyTo: parent?.id, quoteID: quoted?.id).composeURL }) != nil {
                                    Button {
                                        handoff = true
                                    } label: {
                                        Label("临时在网页版继续发布", systemImage: "safari")
                                            .font(.footnote.weight(.medium))
                                    }
                                    .buttonStyle(.bordered)
                                    .accessibilityIdentifier("reader.composer.webFallback")
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                    .padding(.bottom, 16)
                }

                if !autocompleteSuggestions.isEmpty {
                    Divider()
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(autocompleteSuggestions, id: \.self) { chip in
                                Button {
                                    applyAutocomplete(chip)
                                } label: {
                                    Text(chip)
                                        .font(.footnote.weight(.medium))
                                        .padding(.horizontal, 11).padding(.vertical, 6)
                                        .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                    }
                }

                Divider()
                composerToolbar
                    .nxMediaPicker(
                        isPresented: $showPhotoPicker,
                        selection: $selectedPhotoItems,
                        onLegacyPick: { providers in
                            Task { await loadLegacyPickedMedia(providers) }
                        }
                    )
            }
            .navigationTitle(navTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        let hasContent = segments.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !$0.attachments.isEmpty }
                        if hasContent && !publishing {
                            writer.flushDrafts()
                            dismiss()
                        } else {
                            dismiss()
                        }
                    }
                    .disabled(publishing)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !writer.state.drafts.isEmpty {
                        Button("草稿(\(writer.state.drafts.count))") { showDraftInbox = true }
                            .font(.subheadline)
                            .disabled(publishing)
                    }
                    Button(writer.transport == nil ? "去 X 确认" : "发布") {
                        Task { await publishAll() }
                    }
                    .font(.subheadline.weight(.bold))
                    .disabled(!canPublish)
                    .accessibilityIdentifier("reader.composer.publish")
                }
            }
            .interactiveDismissDisabled(publishing)
            .nxOnChange(of: selectedPhotoItems) { _, items in
                guard !items.isEmpty else { return }
                Task { await loadPickedMedia(items) }
            }
            .sheet(isPresented: Binding(
                get: { editingAltTarget != nil },
                set: { if !$0 { editingAltTarget = nil } }
            )) {
                NavigationStack {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("为图片添加替代文本（ALT），帮助视障读者与搜索理解图片内容。")
                            .font(.footnote).foregroundStyle(.secondary)
                        TextEditor(text: $altTextDraft)
                            .padding(8)
                            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                        Text("\(altTextDraft.count) / 1000").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding()
                    .navigationTitle("编辑图片描述 (ALT)")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { editingAltTarget = nil }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("保存") {
                                if let target = editingAltTarget,
                                   segments.indices.contains(target.segmentIdx),
                                   let idx = segments[target.segmentIdx].attachments.firstIndex(where: { $0.id == target.attachmentID }) {
                                    segments[target.segmentIdx].attachments[idx].altText = String(altTextDraft.prefix(1000))
                                }
                                editingAltTarget = nil
                            }
                        }
                    }
                }
                .presentationDetents([.medium])
            }
            .sheet(isPresented: $showDraftInbox) {
                NavigationStack {
                    List {
                        let entries = writer.state.drafts.sorted { $0.key < $1.key }
                        if entries.isEmpty {
                            Text("暂无保存的草稿").foregroundStyle(.secondary)
                        } else {
                            ForEach(entries, id: \.key) { draftKey, draftText in
                                Button {
                                    if segments.indices.contains(0) {
                                        segments[0].text = draftText
                                    }
                                    showDraftInbox = false
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(draftKey == "post" ? "新帖子草稿" : draftKey)
                                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                        Text(draftText).font(.body).lineLimit(3)
                                    }
                                }
                                .swipeActions(edge: .trailing) {
                                    Button("删除", role: .destructive) {
                                        writer.draft("", key: draftKey)
                                    }
                                }
                            }
                        }
                    }
                    .navigationTitle("本地草稿箱")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showDraftInbox = false }
                        }
                    }
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $handoff) {
                if let firstText = segments.first?.text,
                   let url = ReaderMutation.publish(text: firstText, replyTo: parent?.id, quoteID: quoted?.id).composeURL {
                    ReaderHandoff(url: url, title: "在 X 确认发布")
                }
            }
            .confirmationDialog("清除当前草稿？", isPresented: $confirmDiscard) {
                Button("清除草稿", role: .destructive) {
                    segments = [ReaderComposerSegment()]
                    activeSegmentIndex = 0
                    writer.draft("", key: primaryKey)
                }
            }
            .task {
                ready = await writer.prepare()
                if let saved = writer.state.drafts[primaryKey], !saved.isEmpty {
                    segments[0].text = saved
                }
                if startAsThread && segments.count == 1 {
                    segments.append(ReaderComposerSegment())
                }
                focusedSegmentID = segments.first?.id
                if openPhotosInitially {
                    showPhotoPicker = true
                }
            }
            .onDisappear {
                writer.flushDrafts()
            }
        }
    }

    @ViewBuilder
    private func segmentCard(index: Int, segment: ReaderComposerSegment) -> some View {
        let weighted = ReaderMutation.weightedLength(of: segment.text)
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 4) {
                Circle()
                    .fill(index == activeSegmentIndex ? Color.accentColor : Color.secondary.opacity(0.35))
                    .frame(width: 24, height: 24)
                    .overlay {
                        Text("\(index + 1)")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                    }
                if index < segments.count - 1 {
                    Capsule()
                        .fill(Color.secondary.opacity(0.28))
                        .frame(width: 2)
                        .frame(minHeight: 70)
                }
            }
            .padding(.top, 8)

            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .topLeading) {
                    if segment.text.isEmpty {
                        Text(index == 0 ? (parent != nil ? "写下你的回复…" : "有什么新鲜事？") : "继续串推第 \(index + 1) 条…")
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8).padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: Binding(
                        get: { segments.indices.contains(index) ? segments[index].text : "" },
                        set: { next in
                            guard segments.indices.contains(index) else { return }
                            segments[index].text = next
                            activeSegmentIndex = index
                            if index == 0 { syncPrimaryDraft() }
                        }
                    ))
                    .focused($focusedSegmentID, equals: segment.id)
                    .frame(minHeight: index == 0 ? 110 : 80)
                    .scrollContentBackground(.hidden)
                    .onTapGesture { activeSegmentIndex = index }
                    .accessibilityLabel("帖子正文 \(index + 1)")
                }

                // Attachments strip with per-image ALT text editor
                if !segment.attachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(segment.attachments) { item in
                                ZStack(alignment: .topTrailing) {
                                    Group {
                                        if let img = item.thumbnail {
                                            Image(uiImage: img).resizable().scaledToFill()
                                        } else {
                                            Color(uiColor: .secondarySystemBackground)
                                                .overlay { Image(systemName: item.isVideo ? "video.fill" : "photo") }
                                        }
                                    }
                                    .frame(width: 110, height: 110)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(alignment: .bottomLeading) {
                                        if !item.isVideo {
                                            Button {
                                                altTextDraft = item.altText
                                                editingAltTarget = (index, item.id)
                                            } label: {
                                                Text(item.altText.isEmpty ? "+ ALT" : "ALT ✓")
                                                    .font(.caption2.bold())
                                                    .foregroundStyle(.white)
                                                    .padding(.horizontal, 7).padding(.vertical, 3)
                                                    .background(.black.opacity(0.72), in: Capsule())
                                                    .padding(6)
                                            }
                                            .buttonStyle(.plain)
                                        } else {
                                            Text("视频")
                                                .font(.caption2.bold()).foregroundStyle(.white)
                                                .padding(.horizontal, 7).padding(.vertical, 3)
                                                .background(.black.opacity(0.72), in: Capsule())
                                                .padding(6)
                                        }
                                    }

                                    Button {
                                        guard segments.indices.contains(index) else { return }
                                        segments[index].attachments.removeAll { $0.id == item.id }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.title3)
                                            .foregroundStyle(.white, .black.opacity(0.75))
                                            .padding(4)
                                    }
                                    .accessibilityLabel("移除附件")
                                }
                            }
                        }
                    }
                }

                // Inline Poll Creator
                if segment.pollEnabled {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("投票选项", systemImage: "chart.bar.xaxis")
                                .font(.caption.weight(.semibold))
                            Spacer()
                            Picker("时长", selection: Binding(
                                get: { segments.indices.contains(index) ? segments[index].pollDurationMinutes : 1440 },
                                set: { if segments.indices.contains(index) { segments[index].pollDurationMinutes = $0 } }
                            )) {
                                Text("1 小时").tag(60)
                                Text("1 天").tag(1440)
                                Text("3 天").tag(4320)
                                Text("7 天").tag(10080)
                            }
                            .pickerStyle(.menu)
                            .font(.caption)
                            Button {
                                if segments.indices.contains(index) { segments[index].pollEnabled = false }
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                        }
                        ForEach(segment.pollOptions.indices, id: \.self) { optIdx in
                            TextField("选项 \(optIdx + 1)（最多 25 字）", text: Binding(
                                get: {
                                    guard segments.indices.contains(index),
                                          segments[index].pollOptions.indices.contains(optIdx) else { return "" }
                                    return segments[index].pollOptions[optIdx]
                                },
                                set: { val in
                                    guard segments.indices.contains(index),
                                          segments[index].pollOptions.indices.contains(optIdx) else { return }
                                    segments[index].pollOptions[optIdx] = String(val.prefix(25))
                                }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(.subheadline)
                        }
                        if segment.pollOptions.count < 4 {
                            Button {
                                if segments.indices.contains(index) { segments[index].pollOptions.append("") }
                            } label: {
                                Label("添加选项", systemImage: "plus.circle")
                                    .font(.caption.weight(.medium))
                            }
                        }
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                }

                HStack {
                    if segments.count > 1 && index > 0 {
                        Button(role: .destructive) {
                            guard segments.indices.contains(index), segments.count > 1 else { return }
                            segments.remove(at: index)
                            activeSegmentIndex = max(0, min(activeSegmentIndex, segments.count - 1))
                        } label: {
                            Label("删除本条", systemImage: "trash").font(.caption)
                        }
                    }
                    Spacer()
                    WeightedCounterRing(weightedCount: weighted)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    private var composerToolbar: some View {
        HStack(spacing: 14) {
            if writer.canUploadMedia {
                Button {
                    showPhotoPicker = true
                } label: {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.title3)
                }
                .disabled(publishing || (activeSegment?.pollEnabled == true))
                .accessibilityLabel("添加图片或视频")
            }

            if parent == nil {
                Button {
                    guard segments.indices.contains(activeSegmentIndex) else { return }
                    segments[activeSegmentIndex].pollEnabled.toggle()
                    if segments[activeSegmentIndex].pollEnabled {
                        segments[activeSegmentIndex].attachments.removeAll()
                    }
                } label: {
                    Image(systemName: "chart.bar.xaxis")
                        .font(.title3)
                        .foregroundStyle(activeSegment?.pollEnabled == true ? Color.accentColor : Color.primary)
                }
                .disabled(publishing)
                .accessibilityLabel("添加投票")

                Button {
                    let next = ReaderComposerSegment()
                    segments.append(next)
                    activeSegmentIndex = segments.count - 1
                    focusedSegmentID = next.id
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.title3)
                }
                .disabled(publishing || segments.count >= 12)
                .accessibilityLabel("添加串推")
            }

            Menu {
                ForEach(ReaderReplyAudience.allCases, id: \.self) { audience in
                    Button {
                        replyAudience = audience
                    } label: {
                        if replyAudience == audience {
                            Label(nxL(audience.rawValue), systemImage: "checkmark")
                        } else {
                            Text(nxL(audience.rawValue))
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "globe.asia.australia.fill").font(.caption)
                    Text(nxL(replyAudience.rawValue)).font(.caption.weight(.medium))
                }
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
            }
            .disabled(publishing)

            Spacer()

            if !(segments.first?.text.isEmpty ?? true) {
                Button(role: .destructive) { confirmDiscard = true } label: {
                    Image(systemName: "trash").font(.callout)
                }
                .disabled(publishing)
                .accessibilityLabel("清除草稿")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private struct PickedMovieFile: Transferable {
        let url: URL
        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(contentType: .movie) { movie in
                SentTransferredFile(movie.url)
            } importing: { received in
                let dest = FileManager.default.temporaryDirectory
                    .appendingPathComponent("nx_pick_\(UUID().uuidString)")
                    .appendingPathExtension(received.file.pathExtension.isEmpty ? "mp4" : received.file.pathExtension)
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.copyItem(at: received.file, to: dest)
                return Self(url: dest)
            }
        }
    }

    private nonisolated static func downsamplePickedImage(data: Data) -> (uploadData: Data, thumbnail: UIImage?) {
        autoreleasepool {
            let srcOpts = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, srcOpts) else {
                return (data, nil)
            }
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 330
            ]
            let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary)
                .map { UIImage(cgImage: $0) }

            let uploadOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: false,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048
            ]
            if let cgUpload = CGImageSourceCreateThumbnailAtIndex(source, 0, uploadOpts as CFDictionary) {
                let mutable = NSMutableData()
                if let dest = CGImageDestinationCreateWithData(mutable, UTType.jpeg.identifier as CFString, 1, nil) {
                    CGImageDestinationAddImage(
                        dest,
                        cgUpload,
                        [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary
                    )
                    if CGImageDestinationFinalize(dest), mutable.length > 0 {
                        return (mutable as Data, thumb)
                    }
                }
            }
            return (data, thumb)
        }
    }

    private func loadPickedMedia(_ items: [PhotosPickerItem]) async {
        defer { selectedPhotoItems = [] }
        guard segments.indices.contains(activeSegmentIndex) else { return }
        var loaded = [ReaderComposerAttachment]()
        let maxVideoBytes: Int64 = 64 * 1024 * 1024
        for item in items {
            let isVideo = item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) || $0.conforms(to: .video) })
            if isVideo {
                if let picked = try? await item.loadTransferable(type: PickedMovieFile.self) {
                    let fileURL = picked.url
                    let size = ((try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
                    if size <= 0 || size > maxVideoBytes {
                        try? FileManager.default.removeItem(at: fileURL)
                        if size > maxVideoBytes {
                            errorMessage = "所选视频超过 64 MB，请裁剪后再上传。"
                        }
                        break
                    }
                    let result: (Data?, UIImage?) = await Task.detached(priority: .userInitiated) {
                        defer { try? FileManager.default.removeItem(at: fileURL) }
                        let data = try? Data(contentsOf: fileURL)
                        let asset = AVURLAsset(url: fileURL)
                        let gen = AVAssetImageGenerator(asset: asset)
                        gen.appliesPreferredTrackTransform = true
                        gen.maximumSize = CGSize(width: 330, height: 330)
                        let cg = try? gen.copyCGImage(at: .zero, actualTime: nil)
                        let thumb = cg.map { UIImage(cgImage: $0) }
                        return (data, thumb)
                    }.value
                    if let videoData = result.0, !videoData.isEmpty {
                        loaded = [ReaderComposerAttachment(data: videoData, mimeType: "video/mp4", isVideo: true, thumbnail: result.1)]
                    }
                }
                break
            } else if let rawData = try? await item.loadTransferable(type: Data.self), !rawData.isEmpty {
                let processed = await Task.detached(priority: .userInitiated) {
                    Self.downsamplePickedImage(data: rawData)
                }.value
                loaded.append(ReaderComposerAttachment(
                    data: processed.uploadData,
                    mimeType: "image/jpeg",
                    isVideo: false,
                    thumbnail: processed.thumbnail
                ))
                if loaded.count >= 4 { break }
            }
        }
        applyLoadedAttachments(loaded)
    }

    private func applyLoadedAttachments(_ loaded: [ReaderComposerAttachment]) {
        guard !loaded.isEmpty, segments.indices.contains(activeSegmentIndex) else { return }
        segments[activeSegmentIndex].pollEnabled = false
        if loaded.first?.isVideo == true {
            segments[activeSegmentIndex].attachments = loaded
        } else {
            let existing = segments[activeSegmentIndex].attachments.filter { !$0.isVideo }
            segments[activeSegmentIndex].attachments = Array((existing + loaded).prefix(4))
        }
    }

    private func loadLegacyPickedMedia(_ providers: [NSItemProvider]) async {
        guard !providers.isEmpty, segments.indices.contains(activeSegmentIndex) else { return }
        var loaded = [ReaderComposerAttachment]()
        let maxVideoBytes: Int64 = 64 * 1024 * 1024
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
                || provider.hasItemConformingToTypeIdentifier(UTType.video.identifier) {
                let typeID = provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
                    ? UTType.movie.identifier
                    : UTType.video.identifier
                if let fileURL = await Self.copyLegacyFileRepresentation(from: provider, typeIdentifier: typeID) {
                    let size = ((try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
                    if size <= 0 || size > maxVideoBytes {
                        try? FileManager.default.removeItem(at: fileURL)
                        if size > maxVideoBytes {
                            errorMessage = "所选视频超过 64 MB，请裁剪后再上传。"
                        }
                        break
                    }
                    let result: (Data?, UIImage?) = await Task.detached(priority: .userInitiated) {
                        defer { try? FileManager.default.removeItem(at: fileURL) }
                        let data = try? Data(contentsOf: fileURL)
                        let asset = AVURLAsset(url: fileURL)
                        let gen = AVAssetImageGenerator(asset: asset)
                        gen.appliesPreferredTrackTransform = true
                        gen.maximumSize = CGSize(width: 330, height: 330)
                        let cg = try? gen.copyCGImage(at: .zero, actualTime: nil)
                        let thumb = cg.map { UIImage(cgImage: $0) }
                        return (data, thumb)
                    }.value
                    if let videoData = result.0, !videoData.isEmpty {
                        loaded = [ReaderComposerAttachment(data: videoData, mimeType: "video/mp4", isVideo: true, thumbnail: result.1)]
                    }
                }
                break
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
                      let rawData = await Self.loadLegacyDataRepresentation(from: provider, typeIdentifier: UTType.image.identifier),
                      !rawData.isEmpty {
                let processed = await Task.detached(priority: .userInitiated) {
                    Self.downsamplePickedImage(data: rawData)
                }.value
                loaded.append(ReaderComposerAttachment(
                    data: processed.uploadData,
                    mimeType: "image/jpeg",
                    isVideo: false,
                    thumbnail: processed.thumbnail
                ))
                if loaded.count >= 4 { break }
            }
        }
        applyLoadedAttachments(loaded)
    }

    private static func copyLegacyFileRepresentation(from provider: NSItemProvider, typeIdentifier: String) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                let ext = url.pathExtension.isEmpty ? "mp4" : url.pathExtension
                let dest = FileManager.default.temporaryDirectory
                    .appendingPathComponent("nx-picked-\(UUID().uuidString).\(ext)")
                do {
                    try? FileManager.default.removeItem(at: dest)
                    try FileManager.default.copyItem(at: url, to: dest)
                    continuation.resume(returning: dest)
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func loadLegacyDataRepresentation(from provider: NSItemProvider, typeIdentifier: String) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    private func publishAll() async {
        guard canPublish else { return }
        writer.flushDrafts()
        errorMessage = nil
        if writer.transport == nil {
            _ = await writer.prepare()
        }
        guard writer.transport != nil else {
            handoff = true
            return
        }
        publishing = true
        defer {
            publishing = false
            publishStatus = nil
        }
        do {
            var payloads = [ReaderComposePayload]()
            for (idx, seg) in segments.enumerated() {
                var uploadedIDs = [String]()
                for (attIdx, attachment) in seg.attachments.enumerated() {
                    publishStatus = "正在上传第 \(attIdx + 1) 个媒体…"
                    let mediaID = try await writer.uploadMedia(
                        data: attachment.data,
                        mimeType: attachment.mimeType,
                        isVideo: attachment.isVideo,
                        altText: attachment.altText.isEmpty ? nil : attachment.altText
                    )
                    uploadedIDs.append(mediaID)
                }
                let validPoll = seg.pollEnabled
                    ? seg.pollOptions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    : []
                payloads.append(ReaderComposePayload(
                    text: seg.text,
                    replyTo: idx == 0 ? parent?.id : nil,
                    quoteID: idx == 0 ? quoted?.id : nil,
                    mediaIDs: uploadedIDs,
                    replyAudience: replyAudience,
                    pollOptions: validPoll.count >= 2 ? validPoll : [],
                    pollDurationMinutes: seg.pollDurationMinutes
                ))
            }
            publishStatus = payloads.count > 1 ? "正在依次发布 \(payloads.count) 条串推…" : "正在发布…"
            let createdIDs = try await store.publishThread(payloads)
            writer.draft("", key: primaryKey)
            dismiss()
            if let firstID = createdIDs.first {
                open(firstID)
            }
        } catch {
            errorMessage = (error as? ReaderWriteError)?.message ?? "发布失败，草稿已保留。"
        }
    }
}

private extension View {
    @ViewBuilder
    func nxMediaPicker(
        isPresented: Binding<Bool>,
        selection: Binding<[PhotosPickerItem]>,
        onLegacyPick: @escaping ([NSItemProvider]) -> Void
    ) -> some View {
        if #available(iOS 17.0, *) {
            self.photosPicker(
                isPresented: isPresented,
                selection: selection,
                maxSelectionCount: 4,
                matching: .any(of: [.images, .videos])
            )
        } else {
            self.sheet(isPresented: isPresented) {
                LegacyMediaPickerSheet(isPresented: isPresented, onPick: onLegacyPick)
                    .ignoresSafeArea()
            }
        }
    }
}

private struct LegacyMediaPickerSheet: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let onPick: ([NSItemProvider]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isPresented: $isPresented, onPick: onPick)
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.selectionLimit = 4
        config.filter = .any(of: [.images, .videos])
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let isPresented: Binding<Bool>
        private let onPick: ([NSItemProvider]) -> Void
        private var finished = false

        init(isPresented: Binding<Bool>, onPick: @escaping ([NSItemProvider]) -> Void) {
            self.isPresented = isPresented
            self.onPick = onPick
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard !finished else { return }
            finished = true
            isPresented.wrappedValue = false
            let providers = results.map(\.itemProvider)
            if !providers.isEmpty {
                onPick(providers)
            }
        }
    }
}
