import SwiftUI
import UniformTypeIdentifiers

private struct NXJSON: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(_ value: NXAppearanceFile) throws { data = try JSONEncoder().encode(value) }
    init(configuration: ReadConfiguration) throws {
        guard let raw = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = raw
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct NXReadingSettings: View {
    @ObservedObject var settings: AppSettingsStore
    var readerMode: Bool = false

    var body: some View {
        Form {
            Section {
                Picker("首页默认分栏", selection: $settings.enhancements.preferFollowingTab) {
                    Text("为你推荐").tag(false)
                    Text("正在关注").tag(true)
                }
                .pickerStyle(.segmented)
            } header: {
                Text("所有账号共用")
            } footer: {
                Text("默认打开「为你推荐」，也可切换为启动时默认进入「正在关注」。")
            }

            Section {
                if !readerMode && UIDevice.current.userInterfaceIdiom == .pad {
                    Toggle("宽屏显示稍后看侧栏", isOn: $settings.reader.iPadSidebar)
                }
                Picker("首页筛选", selection: $settings.reader.feed) {
                    ForEach(NXFeed.allCases, id: \.self) { Text(nxL($0.label)).tag($0) }
                }
                .id(NXSetting.feed)
                Picker("正文语言", selection: $settings.reader.language) {
                    Text("不限").tag("")
                    Text("中文").tag("zh")
                    Text("英语").tag("en")
                    Text("日语").tag("ja")
                    Text("韩语").tag("ko")
                }
                TextField("静音作者，多人用逗号分隔", text: $settings.reader.mutedHandles)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if !settings.reader.mutedHandles.isEmpty {
                    Menu("静音期限") {
                        ForEach([1,24,168], id: \.self) { hour in
                            Button("\(hour) 小时") { settings.reader.mutedUntil = Date().addingTimeInterval(Double(hour * 3600)) }
                        }
                        Button("不限期") { settings.reader.mutedUntil = nil }
                    }
                    if let until = settings.reader.mutedUntil {
                        Text(until < Date() ? "本次静音已到期" : "静音至 " + until.formatted()).font(.caption)
                    }
                }
            } header: {
                Text("首页筛选 · 当前账号")
            } footer: {
                Text("只筛选已加载的首页内容，可逐条展开。")
            }

            Section {
                Toggle("保留分栏阅读位置", isOn: $settings.reader.rememberPosition)
                    .disabled(!readerMode && !settings.enhancements.recordHomeSnapshots)
                    .nxOnChange(of: settings.reader.rememberPosition) { _, on in if !on { settings.forgetSpots() } }
                    .id(NXSetting.position)
                if !readerMode {
                    Picker("正文快捷键", selection: $settings.reader.quickAction) {
                        Text("关闭").tag("off")
                        Text("加入或移出稍后看").tag("later")
                        Text("复制链接").tag("copy")
                        Text("翻译").tag("translate")
                    }
                    .id(NXSetting.shortcut)
                }
            } header: {
                Text("阅读习惯 · 当前账号")
            } footer: {
                if readerMode {
                    Text("原生模式下按分栏独立保存阅读位置，重启或返回时自动回到上次阅读处。")
                } else if !settings.enhancements.recordHomeSnapshots {
                    Text("开启“历史与快照”中的首页快照，才能保留阅读位置。")
                }
            }

            Section {
                Button("重置筛选与作者静音") {
                    var r = settings.reader
                    r.feed = .all; r.language = ""; r.mutedHandles = ""; r.mutedUntil = nil
                    settings.reader = r
                }
            }
        }
        .navigationTitle(nxL(NXSetting.reading.rawValue))
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct NXPlaybackSection: View {
    @ObservedObject var settings: AppSettingsStore

    var body: some View {
        Section {
            Toggle("按视频分段记住观看进度", isOn: $settings.reader.resumeVideo)
                .disabled(!settings.enhancements.recordBrowsingHistory)
            Picker("左右双击跳转", selection: $settings.reader.seekStep) {
                ForEach([0,5,10,15], id: \.self) { Text($0 == 0 ? "关闭" : "\($0) 秒").tag($0) }
            }
            .id(NXSetting.gestures)
            Toggle("滑动调节与双指缩放", isOn: $settings.reader.scrub)
            Toggle("单段循环", isOn: $settings.reader.repeatVideo)
        } header: {
            Text("播放进度与手势 · 当前账号")
        } footer: {
            if !settings.enhancements.recordBrowsingHistory {
                Text("在“历史与快照”中开启浏览历史后才能保存观看进度。")
            }
            if settings.reader.scrub {
                Text("横滑定位，左侧竖滑调亮度，双指切换画面大小。右侧竖滑无操作。")
            }
            Text("中间下滑关闭播放器。")
        }
    }
}

struct NXAutoTranslationSection: View {
    @ObservedObject var settings: AppSettingsStore

    var body: some View {
        Section {
            Toggle("首页停留后自动翻译", isOn: $settings.reader.automatic)
                .disabled(!settings.reader.automatic && (!settings.enhancements.inlineTranslation || !settings.translationReady))
                .id(NXSetting.autoTranslation)
            Picker("自动翻译的原文", selection: $settings.reader.autoLanguage) {
                Text("英语").tag("en")
                Text("日语").tag("ja")
                Text("韩语").tag("ko")
                Text("法语").tag("fr")
                Text("西班牙语").tag("es")
            }
            Stepper("每日最多 \(settings.reader.dailyLimit) 次", value: $settings.reader.dailyLimit, in: 1...200)
            Text("本账号今天已发起 \(settings.todayCount) 次").font(.caption)
        } header: {
            Text("首页自动翻译 · 当前账号")
        } footer: {
            if !settings.enhancements.inlineTranslation || !settings.translationReady {
                Text("请先配置翻译服务，并开启上方的“推文内嵌显示翻译”。")
            }
            Text("停留 0.8 秒后，会将符合条件的指定语言公开帖正文发送至当前服务，可能产生费用。每日上限含缓存命中，不含手动翻译。更换服务商或地址后需重新开启。")
        }
    }
}

struct NXReadingAppearanceSection: View {
    @ObservedObject var settings: AppSettingsStore

    var body: some View {
        Section("阅读外观 · 当前账号") {
            Picker("预设", selection: Binding(get: {
                settings.reader.compact ? 0 : (settings.reader.spacing > 14 ? 2 : 1)
            }, set: { value in
                settings.reader.compact = value == 0
                settings.reader.spacing = [4,10,20][value]
            })) {
                Text("紧凑").tag(0)
                Text("标准").tag(1)
                Text("宽松").tag(2)
            }.pickerStyle(.segmented)
            .id(NXSetting.style)
            Toggle("网页纯黑背景", isOn: $settings.reader.black)
            Toggle("正文衬线字体", isOn: $settings.reader.serif)
            Toggle("媒体圆角", isOn: $settings.reader.roundMedia)
            Toggle("隐藏互动数字", isOn: $settings.reader.hideCounts)
        }
    }
}

struct NXAppearanceTransferView: View {
    @ObservedObject var settings: AppSettingsStore
    @State private var importing = false
    @State private var exporting = false
    @State private var document: NXJSON?
    @State private var proposed: NXAppearanceFile?
    @State private var notice = ""
    @State private var restore: NXAppearanceFile?
    @State private var asking = false

    var body: some View {
        Form {
            Section {
                Button("导出外观与底栏") {
                    do {
                        document = try NXJSON(NXAppearanceFile(settings.enhancements, settings.reader))
                        exporting = true
                    } catch {
                        NXDiagnostics.shared.start(.settings).record(.exportStyle, .failure, error: error)
                        notice = "无法生成文件"
                    }
                }
                Button("导入外观与底栏") { importing = true }
                if let old = restore {
                    Button("撤销上次导入") { apply(old); restore = nil }
                }
                if !notice.isEmpty { Text(notice).font(.footnote) }
            } footer: {
                Text("仅包含显示、间距、主题和导航布局。基础外观与底栏由全部账号共用。不会导出登录信息、密钥、历史、备注、代理或自动翻译授权。")
            }
        }
        .navigationTitle(nxL(NXSetting.files.rawValue))
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: "NX-appearance") { result in
            switch result {
            case .success: notice = "外观配置已导出"
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    NXDiagnostics.shared.start(.settings).record(.exportStyle, .failure, error: error)
                }
                notice = "未导出"
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= 32768 else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let candidate = try JSONDecoder().decode(NXAppearanceFile.self, from: Data(contentsOf: url))
                guard candidate.valid else { throw CocoaError(.fileReadCorruptFile) }
                proposed = candidate
                asking = true
            } catch {
                if (error as? CocoaError)?.code != .userCancelled {
                    NXDiagnostics.shared.start(.settings).record(.importStyle, .failure, error: error)
                    notice = "未导入，请选择有效的 NX 外观文件。"
                }
            }
        }
        .confirmationDialog("应用外观并替换所有账号的共用底栏？", isPresented: $asking, titleVisibility: .visible) {
            Button("应用") {
                if let value = proposed {
                    restore = NXAppearanceFile(settings.enhancements, settings.reader)
                    apply(value)
                    notice = "已应用。离开本页前可撤销。"
                }
            }
        }
        .nxOnChange(of: settings.activeAccountID) { _,_ in proposed = nil; restore = nil; asking = false }
    }

    private func apply(_ f: NXAppearanceFile) {
        var e = settings.enhancements
        e.themeAccent = f.accent; e.colorSchemePreference = f.scheme
        e.fontScale = f.size; e.lineSpacing = f.line; e.navigationStyle = f.chrome
        e.customTabBarItems = f.tabs; e.showTabBarLabels = f.labels
        var r = settings.reader
        r.black = f.black; r.serif = f.serif; r.spacing = f.spacing; r.compact = f.compact; r.roundMedia = f.rounded
        settings.enhancements = e
        settings.reader = r
    }
}
