import SwiftUI
import UIKit

private extension Text {
    @MainActor init(nxPost value: String, style: UIFont.TextStyle) {
        #if targetEnvironment(simulator)
        if let formatted = SimulatorWebFonts.postText(value, style: style) {
            self.init(formatted)
            return
        }
        #endif
        self.init(value)
    }
}

extension Notification.Name {
    static let nxOpenPost = Notification.Name("NX.open.history.post")
}

struct NXLibraryView: View {
    @ObservedObject var settings: AppSettingsStore
    var browser: XWebViewController? = nil
    var onOpenURL: ((URL) -> Void)? = nil
    var readerMode: Bool = false
    private let transfers = TransferManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var tab = "全部"
    @State private var query = ""
    @State private var playing: VideoPlaybackRequest?
    @State private var images: ImageViewerRequest?
    @State private var selection = Set<String>()
    @State private var selecting = false
    @State private var batchPrompt: NXVideoSavePrompt<Set<String>>?
    @State private var message = ""
    @State private var editLink: NXSavedLink?
    @State private var note = ""
    @State private var handle = ""
    @State private var editingNote = false
    @State private var shareItem: HistoryItem?
    @State private var continuous = false
    @State private var queue: [NXTile] = []
    @State private var newest = true
    @State private var minimum = 0
    private let choices = ["全部","未看完","视频","图片","GIF","已保存","已看完","稍后看","固定与备注"]

    @State private var index = NXLibraryIndex()
    @State private var savedRevision: UInt64 = 0

    private var tiles: [NXTile] {
        let key = NXLibraryIndex.Key(owner: settings.activeAccountID, revision: settings.historyRevision,
                                    tab: tab, query: query, minimum: minimum, newest: newest,
                                    savedRevision: tab == "已保存" ? savedRevision : 0)
        return index.tiles(for: key, history: settings.history, playing: playing != nil) {
            Set(transfers.visibleRecords(for: key.owner).compactMap { record in
                guard record.status == .completed || record.status == .skippedDuplicate,
                      !record.sourceURL.isEmpty else { return nil }
                return record.sourceURL
            })
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(choices, id:\.self) { label in
                            Button(label) { tab = label; resetSelection() }
                                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                                .tint(tab == label ? settings.enhancements.themeAccent.color : Color.secondary)
                                .accessibilityAddTraits(tab == label ? .isSelected : [])
                        }
                    }.padding(.horizontal)
                }
                if tab == "稍后看" { later }
                else if tab == "固定与备注" { shortcuts }
                else if settings.loadingRecords {
                    Spacer()
                    ProgressView("正在读取媒体")
                    Spacer()
                } else { grid }
                if !message.isEmpty {
                    Button(message + "  ×") { message = "" }.font(.footnote).padding(.horizontal)
                }
            }
            .navigationTitle("媒体中心")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button(selecting ? "结束多选" : "多选视频") {
                            if selecting { resetSelection() } else { tab = "视频"; selecting = true }
                        }
                        Toggle("按最新观看排序", isOn: $newest)
                        Toggle("连续播放", isOn: $continuous)
                        Picker("最短时长", selection: $minimum) {
                            Text("不限").tag(0)
                            Text("1 分钟").tag(60)
                            Text("5 分钟").tag(300)
                            Text("15 分钟").tag(900)
                        }
                        if browser != nil {
                            Button("固定当前页面") { pinCurrent() }
                        }
                        Menu("偏好设置") { preferences }
                    } label: { Image(systemName:"ellipsis.circle") }
                    .accessibilityLabel("排序、筛选与多选")
                }
            }
            .searchable(text: $query, prompt:"搜索作者、正文或收藏")
            .onReceive(transfers.$savedRevision) { savedRevision = $0 }
            .nxOnChange(of: settings.activeAccountID) { _,_ in resetSelection(); queue = []; dismiss() }
            .nxOnChange(of: query) { _,_ in selection.removeAll() }
            .nxOnChange(of: minimum) { _,_ in selection.removeAll() }
            .videoSaveConfirmation($batchPrompt, confirm: submit)
            .alert("本地备注 · @" + handle, isPresented: $editingNote) {
                TextField("仅本账号可见，清空可删除", text:$note)
                Button("保存") { settings.setNote(handle, text: note) }
                Button("取消", role:.cancel) {}
            }
            .sheet(item: $editLink) { link in
                NXPinEditor(link: link) { settings.pin($0) }
            }
            .sheet(item: $shareItem) { item in NXPostShare(item: item) }
            .fullScreenCover(item:$images) { req in NativeImageViewerView(request:req,settings:settings) }
            // Keep a single presentation across the queue. Only the player changes identity.
            .fullScreenCover(isPresented: playerPresented) { videoPlayer }
        }
    }

    private var playerPresented: Binding<Bool> {
        Binding(get: { playing != nil }, set: { visible in
            if !visible {
                if let nextStream { VideoPrewarmManager.shared.cancelPrediction(for: nextStream) }
                playing = nil
                queue = []
            }
        })
    }

    @ViewBuilder private var videoPlayer: some View {
        if let req = playing {
            NativeVideoPlayerView(request: req, settings: settings,
                onEnded: { playNext(after: req.id) }, upcoming: nextStream).id(req.id)
        }
    }

    private var grid: some View {
        let data = tiles
        return ScrollView {
            if !selecting && query.isEmpty && tab == "全部" { positions }
            if data.isEmpty {
                NXUnavailableView("没有匹配的媒体",systemImage:"photo.on.rectangle",
                    description:Text("媒体来自本账号的浏览历史。点开视频后可分段续播。已保存只统计可与已完成传输匹配的视频。"))
            }
            LazyVGrid(columns:[GridItem(.adaptive(minimum:143),spacing:12)],alignment:.leading,spacing:16) {
                ForEach(data) { tile in
                    tileView(tile).onTapGesture { select(tile, rows:data) }
                        .accessibilityElement(children:.combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { select(tile,rows:data) }
                        .contextMenu { actions(tile.post) }
                }
            }.padding(.horizontal)
        }.safeAreaInset(edge:.bottom) {
            if selecting {
                HStack {
                    Button("取消") { resetSelection() }
                    Spacer()
                    Menu {
                        Button("下载到系统相册") { askToSave(.album) }
                        if settings.isGoogleDriveConnected {
                            Button("上传到 Google Drive") {
                                guard let target = GoogleDriveService.captureDestination(settings: settings) else {
                                    message = "请先绑定 Google Drive 账号"
                                    return
                                }
                                askToSave(.drive(target))
                            }
                        } else {
                            Button("Google Drive 未绑定") {}.disabled(true)
                        }
                    } label: {
                        Label("保存 \(selection.count) 段", systemImage: "square.and.arrow.down")
                    }.buttonStyle(.borderedProminent).disabled(selection.isEmpty)
                }.padding().background(.bar)
            }
        }
    }

    private func tileView(_ tile: NXTile) -> some View {
        VStack(alignment:.leading,spacing:6) {
            ZStack(alignment:.bottomLeading) {
                Color(.secondarySystemFill)
                    .overlay {
                        if let url = tile.cover {
                            CachedRemoteImage(url:url,settings:settings,maxPixelSize:580)
                        } else { Image(systemName:"film").font(.largeTitle).foregroundStyle(.secondary) }
                    }.clipped()
                Text(tile.caption).font(.caption.bold().monospacedDigit()).foregroundStyle(.white)
                    .padding(5).background(.black.opacity(0.68),in:Capsule()).padding(7)
                if let clip = tile.clip, clip.duration > 0 && clip.position > 0 {
                    ProgressView(value:min(1,clip.position/clip.duration)).tint(settings.enhancements.themeAccent.color)
                }
            }.frame(height:128).clipShape(RoundedRectangle(cornerRadius:14))
             .overlay(alignment:.topTrailing) {
                if selecting {
                    Image(systemName: selection.contains(tile.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(.white).padding(6).background(.black.opacity(0.45),in:Circle()).padding(6)
                }
             }
            Text(nxPost: tile.post.displayAuthorName, style: .subheadline).font(.subheadline.bold()).lineLimit(1)
            Text(nxPost: settings.shelf.notes[tile.post.authorHandle.lowercased()] ?? tile.post.subtitle, style: .caption1)
                .font(.caption).foregroundStyle(.secondary).lineLimit(2,reservesSpace:true)
            Text((tile.clip?.playedAt ?? tile.post.visitedAt).formatted(date:.abbreviated,time:.shortened))
                .font(.caption2).foregroundStyle(.secondary)
        }.contentShape(Rectangle())
    }

    @ViewBuilder private func actions(_ post: HistoryItem) -> some View {
        Button("打开原帖") { open(post.url) }
        if let clean = NXSavedLink.clean(post.url,postOnly:true) {
            Button(settings.shelf.later.contains(where: { $0.address == clean }) ? "移出稍后看" : "加入稍后看") {
                settings.toggleLater(clean,title:post.subtitle.isEmpty ? post.title : post.subtitle)
            }
        }
        if !post.authorHandle.isEmpty {
            Button("作者备注") { editNote(post.authorHandle) }
        }
        Button("生成分享卡片") { shareItem = post }
        Button("复制链接") { UIPasteboard.general.string = post.url }
    }

    @ViewBuilder private var positions: some View {
        if let browser, settings.reader.rememberPosition && settings.enhancements.recordHomeSnapshots {
            ForEach(["following","forYou"],id:\.self) { lane in
                if let spot = settings.shelf.spots[lane] {
                    Button {
                        dismiss()
                        browser.returnToReading(spot,lane:lane)
                    } label: {
                        HStack {
                            Image(systemName:"bookmark.circle")
                            Text(lane == "following" ? "继续阅读 · 正在关注" : "继续阅读 · 为你推荐")
                            Spacer()
                            Text(spot.captured,style:.relative).font(.caption)
                        }.padding(12).background(Color(.secondarySystemBackground),in:RoundedRectangle(cornerRadius:14))
                    }.padding(.horizontal).padding(.bottom,4)
                }
            }
        }
    }

    private var later: some View {
        List {
            ForEach(settings.shelf.later.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }) { link in
                Button { open(link.address) } label: { Label(link.title,systemImage:"bookmark") }
                    .swipeActions { Button("移除",role:.destructive) { settings.toggleLater(link.address,title:link.title) } }
            }
        }.overlay {
            if settings.shelf.later.isEmpty {
                NXUnavailableView("稍后看",systemImage:"bookmark",
                    description:Text("长按历史或媒体卡片即可加入。普通历史清理不会删除这里的链接。"))
            }
        }
    }

    private var shortcuts: some View {
        List {
            if browser != nil || !settings.shelf.pins.isEmpty {
                Section("固定页面") {
                    if browser != nil {
                        Button("固定当前页面") { pinCurrent() }
                    }
                    ForEach(settings.shelf.pins.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }) { pin in
                        if let browser, let lane = pin.listLane, settings.reader.rememberPosition,
                           settings.enhancements.recordHomeSnapshots, let spot = settings.shelf.spots[lane] {
                            Button {
                                dismiss()
                                browser.returnToReading(spot, lane:lane)
                            } label: { Label("继续阅读 · " + pin.title,systemImage:"bookmark.circle") }
                        }
                        Button { open(pin.address) } label: { Label(pin.title,systemImage:pin.icon) }
                            .swipeActions {
                                Button("移除",role:.destructive) { settings.unpin(pin.id) }
                                Button("编辑") { editLink = pin }.tint(.blue)
                            }
                    }
                }
            }
            Section("作者备注") {
                ForEach(settings.shelf.notes.keys.sorted(),id:\.self) { key in
                    Button { editNote(key) } label: {
                        VStack(alignment:.leading) {
                            Text("@"+key).bold()
                            Text(settings.shelf.notes[key] ?? "").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("偏好设置") { preferences }
        }
    }

    @ViewBuilder private var preferences: some View {
        NavigationLink(nxL(NXSetting.reading.rawValue)) { NXReadingSettings(settings: settings) }
        NavigationLink(nxL(NXSetting.playback.rawValue)) { MediaPlaybackSettingsView(settings: settings, readerMode: readerMode) }
        NavigationLink(nxL(NXSetting.translation.rawValue)) { AITranslationSettingsView(settings: settings, readerMode: readerMode) }
        NavigationLink(nxL(NXSetting.appearance.rawValue)) { AppearanceSettingsView(settings: settings) }
    }

    private func open(_ address:String) {
        guard let url = URL(string:address), ExternalLinkRouter.isXHost(url.host) else { return }
        dismiss()
        if let onOpenURL {
            onOpenURL(url)
        } else {
            browser?.load(url:url)
        }
    }
    private func editNote(_ name:String) {
        handle = name.lowercased()
        note = settings.shelf.notes[handle] ?? ""
        editingNote = true
    }
    private func pinCurrent() {
        guard let browser, let address = NXSavedLink.clean(browser.currentURL.absoluteString) else {
            message = "请先打开用户主页、列表、搜索或帖子"
            return
        }
        editLink = NXSavedLink(title:browser.pageTitle,address:address,icon:"pin")
    }
    private func resetSelection() { batchPrompt = nil; selecting = false; selection.removeAll() }
    private func select(_ tile:NXTile, rows:[NXTile]) {
        if selecting {
            guard tile.clip?.stream.isEmpty == false else { message = "请打开原帖重新选择该视频"; return }
            if selection.contains(tile.id) { selection.remove(tile.id) }
            else if selection.count < 10 { selection.insert(tile.id) }
            else { message = "一次最多选择 10 段" }
            return
        }
        if let clip = tile.clip, let request = settings.replay(tile.post,clip:clip) {
            queue = continuous ? Array(rows.lazy.drop(while: { $0.id != tile.id }).dropFirst().filter {
                guard let stream = $0.clip?.stream else { return false }
                return !NXClip.safeURL(stream).isEmpty
            }.prefix(49)) : []
            playing = request
        } else if !tile.originals.isEmpty {
            images = ImageViewerRequest(urls:tile.originals, initialIndex:0)
        } else { open(tile.post.url) }
    }
    private var nextStream: URL? {
        guard continuous, let stream = queue.first?.clip?.stream, !NXClip.safeURL(stream).isEmpty else { return nil }
        return URL(string: stream)
    }

    private func playNext(after id: UUID) {
        guard continuous, playing?.id == id, !queue.isEmpty else { return }
        let tile = queue.removeFirst()
        guard let clip = tile.clip, let next = settings.replay(tile.post,clip:clip) else {
            message = "下一段需回原帖播放"; return
        }
        playing = next
    }
    private func askToSave(_ target: NXVideoSaveTarget) {
        guard !selection.isEmpty else { return }
        batchPrompt = NXVideoSavePrompt(selection, target: target,
            subject: "已选的 \(selection.count) 段视频", settings: settings)
    }

    private func submit(_ prompt: NXVideoSavePrompt<Set<String>>) {
        let chosen = tiles.filter { prompt.selection.contains($0.id) }
        guard prompt.isCurrent(settings), prompt.selection == selection,
              !selection.isEmpty, chosen.count == selection.count else {
            message = "所选视频或保存目标已更改，请重新确认"
            return
        }
        var count = 0
        for row in chosen {
            guard let clip = row.clip, let request = settings.replay(row.post,clip:clip),
                  let url = URL(string:clip.download.isEmpty ? clip.stream : clip.download),
                  url.scheme == "https", url.host == "video.twimg.com" else { continue }
            let owner = row.post.authorHandle.filter { $0.isLetter || $0.isNumber || $0 == "_" }
            let code = NXRecordPolicy.key(row.post.url).split(separator:":").last.map(String.init) ?? ""
            let segment = String(clip.id.filter { $0.isLetter || $0.isNumber }.suffix(18))
            let filename = "NX_\(owner)_\(code.filter(\.isNumber))_\(segment).mp4"
            transfers.enqueueVideo(request: request, destination: prompt.target.destination,
                                   overrideURL: url, fileName: filename, settings: settings)
            count += 1
        }
        message = "已处理 \(count)/\(selection.count) 项，未入队的视频请回原帖查看"
        resetSelection()
    }
}

private struct NXPinEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var link: NXSavedLink
    let save: (NXSavedLink) -> Void
    var body: some View {
        NavigationStack {
            Form {
                TextField("名称",text:$link.title)
                Picker("图标",selection:$link.icon) {
                    ForEach(["pin","list.bullet","magnifyingglass","person","star","bookmark"],id:\.self) { name in
                        Image(systemName:name).tag(name)
                    }
                }.pickerStyle(.segmented)
                Text(link.address).font(.caption).foregroundStyle(.secondary)
            }.navigationTitle("固定页面").toolbar {
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存") { save(link); dismiss() }.disabled(link.title.trimmingCharacters(in:.whitespaces).isEmpty)
                }
            }
        }.presentationDetents([.medium])
    }
}

struct NXPostShare: View {
    let item: HistoryItem
    @State private var author = true
    @State private var link = true
    @State private var date = false
    @State private var rendered: UIImage?
    @State private var showing = false
    var body: some View {
        NavigationStack {
            ScrollView {
                card
                VStack {
                    Toggle("显示作者",isOn:$author)
                    Toggle("显示原帖链接",isOn:$link)
                    Toggle("显示访问日期",isOn:$date)
                    Text("卡片使用本机历史中的文字摘要，可能不包含完整正文。分享前请检查内容。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("分享图片") {
                        let renderer = ImageRenderer(content:card)
                        renderer.scale = 2
                        rendered = renderer.uiImage
                        showing = rendered != nil
                    }.buttonStyle(.borderedProminent)
                }.padding()
            }.navigationTitle("分享摘要")
             .sheet(isPresented:$showing) { if let rendered { NXSystemShare(image:rendered) } }
        }
    }
    private var card: some View {
        VStack(alignment:.leading,spacing:16) {
            if author { Text(nxPost: item.displayAuthorName, style: .headline).font(.headline) }
            Text(nxPost: item.subtitle.isEmpty ? item.title : item.subtitle, style: .title3).font(.title3).lineSpacing(6)
            Divider()
            if date { Text(item.visitedAt.formatted(date:.long,time:.omitted)).font(.caption) }
            if link { Text(item.url).font(.caption).foregroundStyle(.secondary) }
        }.frame(width:274,alignment:.leading).padding(21)
            .background(Color.white,in:RoundedRectangle(cornerRadius:20)).padding(14)
            .background(Color(red:0.86,green:0.91,blue:0.97)).environment(\.colorScheme,.light)
    }
}

private struct NXSystemShare: UIViewControllerRepresentable {
    let image: UIImage
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems:[image],applicationActivities:nil)
    }
    func updateUIViewController(_ controller:UIActivityViewController,context:Context) {}
}
