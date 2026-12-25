import SwiftUI
import UIKit

// MARK: - Appearance & Typography

struct AppearanceSettingsView: View {
    @ObservedObject var settings: AppSettingsStore
    var readerMode: Bool = false
    @ScaledMetric(relativeTo: .body) private var previewScale: CGFloat = 1

    var body: some View {
        Group {
            if readerMode {
                ReaderAppearance()
            } else {
                webAppearanceForm
            }
        }
        .navigationTitle(nxL(NXSetting.appearance.rawValue))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var webAppearanceForm: some View {
        Form {
            Section("外观模式 · 所有账号共用") {
                Picker("色彩模式", selection: $settings.enhancements.colorSchemePreference) {
                    ForEach(AppColorSchemePreference.allCases) { mode in
                        Text(nxL(mode.rawValue)).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("主题强调色") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 8) {
                    ForEach(AppThemeAccent.allCases) { accent in
                        Button {
                            settings.enhancements.themeAccent = accent
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(accent == .monochrome ? Color(.label) : accent.color)
                                    .frame(width: 34, height: 34)
                                if settings.enhancements.themeAccent == accent {
                                    Image(systemName: "checkmark")
                                        .font(.caption.bold())
                                        .foregroundStyle(accent == .monochrome ? Color(.systemBackground) : Color.white)
                                }
                            }
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(nxL(accent.rawValue))
                        .accessibilityAddTraits(settings.enhancements.themeAccent == accent ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
            }

            Section("推文排版预览") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(Color(red: 0.06, green: 0.09, blue: 0.16))
                            .frame(width: 34, height: 34)
                            .overlay(
                                Image(systemName: "infinity")
                                    .font(.caption.bold())
                                    .foregroundStyle(
                                        LinearGradient(
                                            colors: [Color.white, settings.enhancements.themeAccent.color],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                            )
                        VStack(alignment: .leading, spacing: 1) {
                            Text("NX")
                                .font(.subheadline.bold())
                            Text("@nx_app · 刚刚")
                                .font(.caption2)
                                .foregroundStyle(Color.secondary)
                        }
                    }

                    Text("精致、纯净、无广告的 X 浏览体验。调节下方字号与行距，可实时查看阅读舒适度。")
                        .font(.system(size: 15.2 * settings.enhancements.fontScale * previewScale))
                        .lineSpacing(max(1, (settings.enhancements.lineSpacing - 1.15) * 8))
                }
                .padding(.vertical, 6)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("推文字号")
                        Spacer()
                        Text("\(Int(settings.enhancements.fontScale * 100))%")
                            .foregroundStyle(Color.secondary)
                    }
                    Slider(value: $settings.enhancements.fontScale, in: 0.85...1.35, step: 0.05)
                        .accessibilityLabel("推文字号")
                }
                .id(NXSetting.typography)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("推文行距")
                        Spacer()
                        Text(String(format: "%.2fx", settings.enhancements.lineSpacing))
                            .foregroundStyle(Color.secondary)
                    }
                    Slider(value: $settings.enhancements.lineSpacing, in: 1.20...1.80, step: 0.05)
                        .accessibilityLabel("推文行距")
                }
            }

            NXReadingAppearanceSection(settings: settings)
            Section {
                NavigationLink(nxL(NXSetting.files.rawValue)) { NXAppearanceTransferView(settings: settings) }
            }
        }
    }
}

// MARK: - Tab Bar & Navigation

struct TabBarCustomizationView: View {
    @ObservedObject var settings: AppSettingsStore
    var readerMode: Bool = false

    private let maxTabCount = 5

    private var activeTabs: [XTabRoute] {
        readerMode
            ? XTabRoute.nativeTabs(from: settings.enhancements.customTabBarItems)
            : settings.enhancements.customTabBarItems
    }

    private var availableTabs: [XTabRoute] {
        let pool = readerMode ? XTabRoute.nativeSupportedRoutes : XTabRoute.allCases
        return pool.filter { !activeTabs.contains($0) }
    }

    var body: some View {
        List {
            if !readerMode {
                Section {
                    Picker("导航控制风格", selection: $settings.enhancements.navigationStyle) {
                        ForEach(NavigationChromeStyle.allCases) { style in
                            Text(nxL(style.rawValue)).tag(style)
                        }
                    }
                    Toggle("滚动时自动收起底栏 / 淡隐按钮", isOn: $settings.enhancements.autoHideBottomBar)
                } header: {
                    Text("网页导航风格")
                } footer: {
                    Text("下方的自定义项目在选用「原生底栏」时生效。")
                }
            } else {
                Section {
                    Toggle("下滑时自动收窄顶部栏与写帖按钮", isOn: $settings.enhancements.autoHideBottomBar)
                } header: {
                    Text("沉浸式原生导航")
                } footer: {
                    Text("复点当前底栏标签可返回根页、滚回顶部或刷新；下方可自定义原生底栏的标签与顺序。")
                }
            }

            // Live frosted-glass preview of the customized bottom bar
            Section("底栏实时预览") {
                VStack(spacing: 0) {
                    Divider().opacity(0.6)
                    HStack(spacing: 0) {
                        ForEach(Array(activeTabs.enumerated()), id: \.element.id) { idx, tab in
                            let isFirst = idx == 0
                            VStack(spacing: settings.enhancements.showTabBarLabels ? 3 : 0) {
                                Image(systemName: isFirst ? tab.activeIcon : tab.icon)
                                    .font(.system(size: settings.enhancements.showTabBarLabels ? 19 : 21, weight: isFirst ? .semibold : .regular))
                                if settings.enhancements.showTabBarLabels {
                                    Text(tab.title)
                                        .font(.system(size: 10, weight: isFirst ? .semibold : .medium))
                                }
                            }
                            .foregroundStyle(isFirst ? settings.enhancements.themeAccent.color : Color.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, settings.enhancements.showTabBarLabels ? 8 : 11)
                        }

                        if !readerMode {
                            VStack(spacing: settings.enhancements.showTabBarLabels ? 3 : 0) {
                                Image(systemName: "ellipsis.circle")
                                    .font(.system(size: settings.enhancements.showTabBarLabels ? 19 : 21))
                                if settings.enhancements.showTabBarLabels {
                                    Text("更多")
                                        .font(.system(size: 10, weight: .medium))
                                }
                            }
                            .foregroundStyle(Color.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, settings.enhancements.showTabBarLabels ? 8 : 11)
                        }
                    }
                    .background(.ultraThinMaterial)
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
                )
                .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
            }

            Section {
                ForEach(activeTabs) { tab in
                    let removable = readerMode ? (tab != .home && activeTabs.count > 1) : (activeTabs.count > 1)
                    HStack(spacing: 12) {
                        Button {
                            removeTab(tab)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(removable ? Color.red : Color.secondary.opacity(0.35))
                                .font(.title3)
                        }
                        .buttonStyle(.plain)
                        .disabled(!removable)
                        .accessibilityLabel("从底栏移除\(tab.title)")

                        Image(systemName: tab.activeIcon)
                            .foregroundStyle(settings.enhancements.themeAccent.color)
                            .frame(width: 22)

                        Text(tab.title)
                            .font(.body)

                        Spacer()
                    }
                }
                .onMove(perform: moveTabs)
            } header: {
                Text("已显示项（\(activeTabs.count)/\(maxTabCount)）")
            } footer: {
                Text(readerMode
                     ? "点击右上角「编辑」或直接长按条目可上下拖拽调整顺序；「首页」固定保留。"
                     : "点击右上角「编辑」或直接长按条目可上下拖拽调整顺序；右侧「更多」菜单始终保留以防误隐藏设置入口。")
            }

            if !availableTabs.isEmpty {
                Section {
                    ForEach(availableTabs) { tab in
                        Button {
                            addTab(tab)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(activeTabs.count < maxTabCount ? Color.green : Color.secondary.opacity(0.35))
                                    .font(.title3)

                                Image(systemName: tab.icon)
                                    .foregroundStyle(Color.secondary)
                                    .frame(width: 22)

                                Text(tab.title)
                                    .foregroundStyle(activeTabs.count < maxTabCount ? Color.primary : Color.secondary)

                                Spacer()
                            }
                        }
                        .disabled(activeTabs.count >= maxTabCount)
                    }
                } header: {
                    Text("可添加项")
                } footer: {
                    if activeTabs.count >= maxTabCount {
                        Text("底栏最多显示 \(maxTabCount) 个自定义项，请先移除一项再添加。")
                    }
                }
            }

            Section("显示样式") {
                Toggle("显示底栏文字标签", isOn: $settings.enhancements.showTabBarLabels)
                if !readerMode && settings.enhancements.navigationStyle != .nativeTabBar {
                    Button("切换为「原生底栏」以应用设置") {
                        settings.enhancements.navigationStyle = .nativeTabBar
                    }
                }
                Button("恢复默认底栏", role: .destructive) {
                    withAnimation {
                        settings.enhancements.customTabBarItems = readerMode
                            ? XTabRoute.nativeSupportedRoutes
                            : XTabRoute.defaultBarItems
                        settings.enhancements.showTabBarLabels = true
                    }
                }
            }
        }
        .navigationTitle("底栏与导航")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                EditButton()
            }
        }
    }

    private func updateTabs(_ transform: (inout [XTabRoute]) -> Void) {
        var next = activeTabs
        transform(&next)
        if readerMode {
            next = XTabRoute.nativeTabs(from: next)
        }
        settings.enhancements.customTabBarItems = next
    }

    private func addTab(_ tab: XTabRoute) {
        guard activeTabs.count < maxTabCount, !activeTabs.contains(tab) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation {
            updateTabs { $0.append(tab) }
        }
    }

    private func removeTab(_ tab: XTabRoute) {
        guard activeTabs.count > 1, !(readerMode && tab == .home) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation {
            updateTabs { $0.removeAll { $0 == tab } }
        }
    }

    private func moveTabs(from source: IndexSet, to destination: Int) {
        updateTabs { $0.move(fromOffsets: source, toOffset: destination) }
    }
}

// MARK: - Media Playback & Metal Super Resolution

struct MediaPlaybackSettingsView: View {
    @ObservedObject var settings: AppSettingsStore
    var readerMode: Bool = false

    var body: some View {
        Form {
            Section {
                Picker("视频画质偏好", selection: $settings.enhancements.videoQuality) {
                    ForEach(VideoQualityPreference.allCases) { quality in
                        Text(quality.shortLabel).tag(quality)
                    }
                }
                .id(NXSetting.quality)
                Toggle("预热屏幕内的视频", isOn: $settings.enhancements.enableVideoPrewarm)
            } header: {
                Text("画质与起播 · 所有账号共用")
            } footer: {
                Text("默认以极致原画 HLS 自适应流起播，播放时可实时查看清晰度或切换 MP4 档位。保存到相册与上传 Google Drive 同时支持 MP4 固定画质与 HLS 原画导出。")
            }

            NXPlaybackSection(settings: settings)

            Section("播放器界面") {
                Toggle("播放 3 秒后自动隐藏顶部栏", isOn: $settings.enhancements.autoHidePlayerControls)
                Toggle("显示实时分辨率与超分信息", isOn: $settings.enhancements.showLiveVideoResolution)
                    .id(NXSetting.resolution)
            }

            if !readerMode {
                Section {
                    Toggle("默认使用原生视频播放器", isOn: $settings.enhancements.useNativeVideoPlayer)
                        .id(NXSetting.viewer)
                    if settings.enhancements.useNativeVideoPlayer {
                        Toggle("无缝续接时间轴播放进度", isOn: $settings.enhancements.resumeTimelineVideoProgress)
                    }
                    Toggle("使用原生手势大图浏览器", isOn: $settings.enhancements.useNativeImageViewer)
                } header: {
                    Text("网页媒体接管")
                } footer: {
                    Text("两个开关可独立设置。关闭相应开关后，视频或图片由网页直接显示。")
                }
            }

            Section {
                Picker("默认超分模式", selection: $settings.enhancements.videoSuperResolution) {
                    ForEach(VideoSuperResolutionMode.allCases) { sr in
                        Text(nxL(sr.rawValue)).tag(sr)
                    }
                }
                .id(NXSetting.superResolution)
                if settings.enhancements.videoSuperResolution != .off {
                    Picker("超分锐化强度", selection: $settings.enhancements.videoSuperResolutionStrength) {
                        ForEach(VideoSuperResolutionStrength.allCases) { strength in
                            Text(nxL(strength.rawValue)).tag(strength)
                        }
                    }
                    Toggle("≥1080p 原画自动旁路省电", isOn: $settings.enhancements.videoSuperResolutionAutoBypassHD)
                }
            } header: {
                Text("Metal 实时超分")
            } footer: {
                Text("仅增强本机显示，保存文件不受影响。设备过热时会暂时停用，冷却后恢复。")
            }
        }
        .navigationTitle(nxL(NXSetting.playback.rawValue))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - External Link Shield & Clipboard

struct ExternalShieldSettingsView: View {
    @ObservedObject var settings: AppSettingsStore

    var body: some View {
        Form {
            Section {
                Toggle("拦截推文视频卡片跳转广告", isOn: $settings.enhancements.blockVideoCardRedirects)
            } header: {
                Text("推文视频防跳")
            } footer: {
                Text("点击带外链的视频卡片时直接原生播放视频，阻止误触跳转到广告落地页；如需访问原链接可在推文详情页点击「原链接」。")
            }

            Section {
                Toggle("外链用防跳转视频浏览器打开", isOn: $settings.enhancements.openExternalLinksInShieldBrowser)
                if settings.enhancements.openExternalLinksInShieldBrowser {
                    Toggle("外链网络层广告拦截", isOn: $settings.enhancements.enableNetworkAdBlocker)
                    Toggle("YouTube 自动切极简无跳转播放器", isOn: $settings.enhancements.rewriteYouTubeToNoCookie)
                    Toggle("捕获到外链视频流自动拉起原生播放器", isOn: $settings.enhancements.autoOpenSniffedExternalVideo)
                }
            } header: {
                Text("防跳视频浏览器")
            } footer: {
                Text("关闭主开关后，外链将直接交由系统浏览器打开；开启后可按需启用网络层广告屏蔽、YouTube 无跳转播放与视频流嗅探。")
            }

            Section {
                Toggle("显示剪贴板网页链接提示", isOn: $settings.enhancements.enableClipboardDetection)
                    .id(NXSetting.clipboard)
                    .accessibilityIdentifier("settings.clipboardLinkBanner")
            } header: {
                Text("剪贴板链接")
            } footer: {
                Text("开启后，仅在启动 NX 时提示一次“剪贴板有网页链接”。点“粘贴”才会读取链接。关闭后不再检测。")
            }
        }
        .navigationTitle(nxL(NXSetting.links.rawValue))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Content Purification & Keyword/Regex Blocklist

struct ContentFilterSettingsView: View {
    @ObservedObject var settings: AppSettingsStore
    var readerMode: Bool = false
    @State private var newPattern: String = ""
    @State private var isRegex: Bool = false
    @State private var mode: BlockMode = .collapse
    @State private var errorMessage: String?

    var body: some View {
        Form {
            if !readerMode {
                Section {
                    Toggle("屏蔽推广与广告推文", isOn: $settings.enhancements.hidePromotedTweets)
                } header: {
                    Text("信息流去广告")
                } footer: {
                    Text("自动隐藏网页中标记为推广或广告的推文，同时保留正常视频推文。")
                }

                Section {
                    Toggle("自动关闭 X 广告、会员与官方 App 弹窗", isOn: $settings.enhancements.hideUpsellBanners)
                    Toggle("隐藏 Grok 入口与按钮", isOn: $settings.enhancements.hideGrokButtons)
                    Toggle("隐藏推文阅读量（Views）", isOn: $settings.enhancements.hideViewCounts)
                } header: {
                    Text("网页版界面净化")
                } footer: {
                    Text("这些选项只改变 NX 内的网页显示。")
                }
            }

            Section {
                Toggle("关键词仅匹配正文", isOn: $settings.reader.bodyOnly)
                    .id(NXSetting.rules)
            } footer: {
                Text("匹配范围只对当前账号生效。屏蔽规则由所有账号共用。")
            }

            Section("添加关键词或正则规则") {
                TextField(isRegex ? "输入正则表达式，如 (广告|抽奖)" : "输入屏蔽关键词", text: $newPattern)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Toggle("使用正则表达式", isOn: $isRegex)

                Picker("命中动作", selection: $mode) {
                    ForEach(BlockMode.allCases) { m in
                        Text(nxL(m.rawValue)).tag(m)
                    }
                }
                .pickerStyle(.segmented)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(Color.red)
                }

                Button("添加规则") {
                    errorMessage = settings.addBlockRule(pattern: newPattern, isRegex: isRegex, mode: mode)
                    if errorMessage == nil {
                        newPattern = ""
                    }
                }
                .disabled(newPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Section("已配置规则（\(settings.blockRules.count)）") {
                if settings.blockRules.isEmpty {
                    Text("暂无屏蔽规则。添加后将实时作用于时间轴。")
                        .foregroundStyle(Color.secondary)
                } else {
                    ForEach($settings.blockRules) { $rule in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(rule.pattern)
                                    .font(.body)
                                HStack(spacing: 6) {
                                    Text(rule.isRegex ? "正则" : "关键词")
                                    Text("·")
                                    Text(nxL(rule.mode.rawValue))
                                }
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                            }
                            Spacer()
                            Toggle("启用 \(rule.pattern)", isOn: $rule.isEnabled)
                                .labelsHidden()
                        }
                    }
                    .onDelete { offsets in
                        settings.deleteBlockRules(at: offsets)
                    }
                }
            }
        }
        .navigationTitle(nxL(NXSetting.filters.rawValue))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - AI Translation

struct AITranslationSettingsView: View {
    @ObservedObject var settings: AppSettingsStore
    var readerMode: Bool = false

    private var isBuiltInTranslator: Bool { settings.translation.provider.isBuiltInTranslator }
    @State private var isTesting = false
    @State private var testStatusMessage: String?
    @State private var testSucceeded = false
    @State private var testTask: Task<Void, Never>?
    @State private var testRequestID = UUID()
    @State private var keyDraft = ""
    @State private var keyDraftEndpoint: AITranslationEndpoint?
    @State private var keyStatusMessage: String?
    @State private var showRemoveKeyConfirmation = false
    @State private var endpointPendingRemoval: AITranslationEndpoint?

    private var endpoint: AITranslationEndpoint? {
        AITranslationEndpoint(config: settings.translation)
    }

    var body: some View {
        Form {
            Section("翻译服务 · 所有账号共用") {
                Picker("服务商", selection: Binding(
                    get: { settings.translation.provider },
                    set: { settings.selectProvider($0) }
                )) {
                    ForEach(AIProvider.allCases) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }

                if !isBuiltInTranslator {
                    TextField("Base URL", text: $settings.translation.baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    TextField("模型名称", text: $settings.translation.model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } else if settings.translation.provider == .bingTranslate {
                    Text("无需 API Key，默认推荐。翻译时文字将发送给微软必应翻译服务，免配置且更少触发共享网络限流。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if settings.translation.provider == .googleTranslate {
                    Text("无需 API Key。翻译时文字将发送给谷歌翻译网页服务；若共享出口触发限流，建议改用微软必应翻译或配置 AI 模型。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("使用 Google Cloud Translation Basic。需单独配置 API Key，翻译请求可能产生费用。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if settings.translation.provider.requiresAPIKey { keySection }

            Section("连接测试") {
                Button {
                    runConnectionTest()
                } label: {
                    HStack {
                        Label(isTesting ? "正在测试连接…" : "测试连接", systemImage: "bolt.horizontal.circle")
                        Spacer()
                        if isTesting {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(isTesting || endpoint == nil || !settings.translationReady)
                .id(NXSetting.test)

                if let testStatusMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: testSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(testSucceeded ? Color.green : Color.red)
                        Text(testStatusMessage)
                            .font(.caption)
                            .foregroundStyle(testSucceeded ? Color.secondary : Color.red)
                    }
                    if !testSucceeded {
                        FreeTranslationPageButton(text: "Hello, world!", settings: settings)
                        if settings.translation.provider == .googleTranslate {
                            Button("改用微软必应翻译（推荐）") {
                                settings.selectProvider(.bingTranslate)
                            }
                        }
                    }
                }
            }

            Section("翻译偏好") {
                Picker("目标语言", selection: $settings.translation.targetLanguage) {
                    ForEach(BingTranslate.languages, id: \.self) { lang in
                        Text(lang).tag(lang)
                    }
                }

                .id(NXSetting.translateTo)
                Toggle("推文内嵌显示翻译（关闭则弹窗）", isOn: $settings.enhancements.inlineTranslation)

                if !isBuiltInTranslator {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("系统提示词 (System Prompt)")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                        TextEditor(text: $settings.translation.customPrompt)
                            .frame(minHeight: 96)
                    }
                }
            }

            NXAutoTranslationSection(settings: settings)

            if !readerMode {
                Section {
                    Toggle("发现页分类标题显示中文", isOn: Binding(
                        get: { settings.translation.translateExploreTitles != false },
                        set: { settings.translation.translateExploreTitles = $0 }
                    ))
                    .id(NXSetting.explore)
                } footer: {
                    Text("新闻、体育和娱乐的标题来自 X 公开详情页，时间、分类和帖子数由 NX 本地显示为中文。没有中文标题时保留原文。")
                }
            }
        }
        .navigationTitle(nxL(NXSetting.translation.rawValue))
        .navigationBarTitleDisplayMode(.inline)
        .nxOnChange(of: endpoint) { _, _ in
            keyDraft = ""
            keyDraftEndpoint = nil
            keyStatusMessage = nil
        }
        .nxOnChange(of: settings.translation) { _, _ in resetConnectionTest() }
        .nxOnChange(of: settings.aiCredentialRevision) { _, _ in resetConnectionTest() }
        .onDisappear { resetConnectionTest() }
        .confirmationDialog("删除此地址的 API Key？", isPresented: $showRemoveKeyConfirmation,
                            titleVisibility: .visible, presenting: endpointPendingRemoval) { target in
            Button("删除密钥", role: .destructive) {
                keyStatusMessage = settings.saveAIKey("", for: target) ? "已删除此地址的密钥。" : "未能删除密钥。"
            }
            Button("取消", role: .cancel) {}
        }
    }

    private var keySection: some View {
        Section {
            if let endpoint {
                Text(endpoint.url.absoluteString)
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
                    .textSelection(.enabled)
            } else {
                Text("请输入有效的 HTTPS Base URL。")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }

            SecureField(settings.hasAIKey ? "已保存 · 输入新 Key 以替换" : "输入 API Key", text: Binding(
                get: { keyDraft },
                set: { keyDraft = $0; keyDraftEndpoint = endpoint; keyStatusMessage = nil }
            ))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            Button("保存此地址的 API Key") {
                guard let endpoint, keyDraftEndpoint == endpoint else { return }
                if settings.saveAIKey(keyDraft, for: endpoint) {
                    keyDraft = ""
                    keyDraftEndpoint = nil
                    keyStatusMessage = "已保存到 iOS Keychain。"
                } else {
                    keyStatusMessage = "保存失败，原密钥未更改。"
                }
            }
            .disabled(endpoint == nil || keyDraftEndpoint != endpoint ||
                      keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if settings.hasAIKey {
                Button("删除此地址的 API Key", role: .destructive) {
                    endpointPendingRemoval = endpoint
                    showRemoveKeyConfirmation = true
                }
            }

            if let keyStatusMessage {
                Text(keyStatusMessage).font(.caption).foregroundStyle(Color.secondary)
            }
        } header: {
            Text("此服务商和地址的密钥")
        } footer: {
            Text("密钥不会用于其他服务商或地址。升级前未绑定地址的旧密钥不会自动使用，需要在此重新保存。")
        }
    }

    private func resetConnectionTest() {
        testTask?.cancel()
        testTask = nil
        isTesting = false
        testStatusMessage = nil
        testRequestID = UUID()
    }

    private func runConnectionTest() {
        resetConnectionTest()
        isTesting = true
        let requestID = testRequestID
        let expectedConfig = settings.translation
        let expectedCredential = settings.aiCredentialRevision
        let start = Date()
        testTask = Task { @MainActor in
            defer {
                if testRequestID == requestID {
                    isTesting = false
                    testTask = nil
                }
            }
            guard !Task.isCancelled, testRequestID == requestID,
                  settings.translation == expectedConfig,
                  settings.aiCredentialRevision == expectedCredential else { return }
            do {
                let sample = try await AITranslationService.translate(
                    text: "Hello, world!",
                    settings: settings,
                    bypassCache: true
                )
                guard !Task.isCancelled, testRequestID == requestID else { return }
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                testSucceeded = true
                testStatusMessage = "连接成功（\(ms)ms）：\(sample.prefix(60))"
            } catch {
                guard !Task.isCancelled, testRequestID == requestID else { return }
                testSucceeded = false
                testStatusMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Network Proxy

struct ProxySettingsView: View {
    @ObservedObject var settings: AppSettingsStore
    let onApply: () -> Void

    @State private var draft: ProxySettings
    @State private var portText: String
    @State private var passwordDraft = ""
    @State private var removeSavedPassword = false
    @State private var statusMessage: String?
    @State private var hasError = false

    init(settings: AppSettingsStore, onApply: @escaping () -> Void) {
        self.settings = settings
        self.onApply = onApply
        _draft = State(initialValue: settings.proxy)
        _portText = State(initialValue: String(settings.proxy.port))
    }

    private var savedPasswordMatchesDraft: Bool {
        !settings.proxyPassword.isEmpty &&
        draft.type == settings.proxy.type &&
        draft.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == settings.proxy.host &&
        Int(portText) == settings.proxy.port &&
        draft.username.trimmingCharacters(in: .whitespacesAndNewlines) == settings.proxy.username
    }

    var body: some View {
        Form {
            if !ProxyManager.isSupported {
                Section {
                    Label("应用内内置代理仅支持 iOS 17 及以上系统", systemImage: "info.circle")
                        .font(.subheadline.weight(.medium))
                    LabeledContent("当前网络模式") {
                        Text("跟随系统")
                    }
                } footer: {
                    Text("iOS 16 系统未提供应用内代理接口，请直接在系统设置中配置代理或使用 VPN。")
                }
            } else {
                Section {
                    Toggle("启用内置代理", isOn: $draft.isEnabled)
                    LabeledContent("当前应用的配置", value: settings.proxy.isEnabled ? settings.proxy.type.rawValue : "直连")
                } footer: {
                    Text("填写并应用后，新的网络请求使用已应用的设置。编辑过程中不会修改当前连接。")
                }

                if draft.isEnabled {
                    Section("代理服务器") {
                        Picker("协议类型", selection: $draft.type) {
                            ForEach(ProxyType.allCases) { type in
                                Text(type.rawValue).tag(type)
                            }
                        }
                        .pickerStyle(.segmented)

                        TextField("主机地址（如 127.0.0.1）", text: $draft.host)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        TextField("端口（如 7890）", text: $portText)
                            .keyboardType(.numberPad)
                            .toolbar {
                                ToolbarItemGroup(placement: .keyboard) {
                                    Spacer()
                                    Button("完成") {
                                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                                    }
                                }
                            }
                    }

                    Section("认证（可选）") {
                        TextField("用户名", text: $draft.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        SecureField(savedPasswordMatchesDraft && !removeSavedPassword
                                    ? "已保存 · 输入以替换" : "密码（存储于 Keychain）", text: $passwordDraft)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        if savedPasswordMatchesDraft && !removeSavedPassword {
                            Button("清除已保存密码", role: .destructive) {
                                passwordDraft = ""
                                removeSavedPassword = true
                            }
                        }
                    }
                }

                Section {
                    Button("应用代理设置", action: applyDraft)
                    if let statusMessage {
                        Text(statusMessage).font(.caption).foregroundStyle(hasError ? Color.red : Color.secondary)
                    }
                }
            }
        }
        .navigationTitle(nxL(NXSetting.proxy.rawValue))
        .navigationBarTitleDisplayMode(.inline)
        .nxOnChange(of: draft.type) { _, _ in resetPasswordDraft() }
        .nxOnChange(of: draft.host) { _, _ in resetPasswordDraft() }
        .nxOnChange(of: draft.username) { _, _ in resetPasswordDraft() }
        .nxOnChange(of: portText) { _, _ in resetPasswordDraft() }
        .nxOnChange(of: draft.isEnabled) { _, _ in statusMessage = nil }
    }

    private func resetPasswordDraft() {
        passwordDraft = ""
        removeSavedPassword = false
        if draft != settings.proxy || portText != String(settings.proxy.port) {
            statusMessage = nil
        }
    }

    private func applyDraft() {
        let trace = NXDiagnostics.shared.start(.settings)
        trace.record(.proxy)
        var next = draft
        if next.isEnabled {
            guard let port = Int(portText), (1...65_535).contains(port) else {
                hasError = true
                trace.record(.invalidPort, .failure)
                statusMessage = "端口必须为 1–65535 的整数；原设置未更改。"
                return
            }
            next.port = port
        }
        let typedPassword = passwordDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = typedPassword.isEmpty && savedPasswordMatchesDraft && !removeSavedPassword
            ? settings.proxyPassword
            : typedPassword
        if let error = settings.commitProxy(next, password: password) {
            trace.record(.config, .failure)
            hasError = true
            statusMessage = error
            return
        }
        draft = settings.proxy
        portText = String(settings.proxy.port)
        passwordDraft = ""
        removeSavedPassword = false
        hasError = false
        trace.record(.complete, .success)
        statusMessage = settings.proxy.isEnabled ? "已应用代理配置，尚未验证连通性。" : "已关闭代理，使用直连。"
        onApply()
    }
}

// MARK: - Accounts

struct AccountsSettingsView: View {
    @ObservedObject var settings: AppSettingsStore
    @State private var newAccountName: String = ""
    @ObservedObject private var transfers = TransferManager.shared
    @State private var accountPendingRemoval: AccountProfile?
    @State private var showRemoveAccountConfirmation = false
    @State private var pendingSwitch: XWebViewController.Departure?

    private func replaceAccount(_ action: @escaping () -> Void) {
        if settings.hasWebDraft { pendingSwitch = .init(perform: action) }
        else { action() }
    }

    var body: some View {
        Form {
            if !AppSettingsStore.supportsMultiAccountContainers {
                Section {
                    Label("多账号独立容器仅支持 iOS 17 及以上系统", systemImage: "info.circle")
                        .font(.subheadline.weight(.medium))
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(settings.activeAccount.name)
                                .foregroundStyle(Color.primary)
                            Text("默认容器")
                                .font(.caption2)
                                .foregroundStyle(Color.secondary)
                        }
                        Spacer()
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(settings.enhancements.themeAccent.color)
                    }
                } footer: {
                    Text("iOS 16 系统不支持按账号隔离 WebKit 数据容器，当前将使用默认容器，登录与阅读功能不受影响。")
                }
            } else {
                Section {
                    TextField("新账号名称（如：小号 / 工作）", text: $newAccountName)
                    Button("添加独立账号容器") {
                        replaceAccount {
                            settings.addAccount(name: newAccountName)
                            newAccountName = ""
                        }
                    }
                } footer: {
                    Text("登录状态、浏览记录、阅读偏好和下载记录按账号分开。翻译服务、云盘绑定、基础外观与底栏由所有账号共用。")
                }

                Section("已有账号（点击切换）") {
                    ForEach(settings.accounts) { account in
                        Button {
                            guard account.id != settings.activeAccountID else { return }
                            replaceAccount { settings.switchAccount(to: account.id) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(account.name)
                                        .foregroundStyle(Color.primary)
                                    if account.isDefault {
                                        Text("默认容器")
                                            .font(.caption2)
                                            .foregroundStyle(Color.secondary)
                                    }
                                }
                                Spacer()
                                if account.id == settings.activeAccountID {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(settings.enhancements.themeAccent.color)
                                }
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if !account.isDefault {
                                Button("删除", role: .destructive) {
                                    accountPendingRemoval = account
                                    showRemoveAccountConfirmation = true
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(nxL(NXSetting.accounts.rawValue))
        .nxOnChange(of: settings.activeAccountID) { _, _ in pendingSwitch = nil }
        .alert(item: $pendingSwitch) { pending in
            Alert(title: Text("切换账号？"), message: Text("当前网页有未完成的输入，切换账号后可能丢失。"),
                  primaryButton: .destructive(Text("继续切换"), action: pending.perform),
                  secondaryButton: .cancel(Text("保留输入")))
        }
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("删除此账号容器？", isPresented: $showRemoveAccountConfirmation,
                            titleVisibility: .visible, presenting: accountPendingRemoval) { account in
            Button("删除容器及其本地记录", role: .destructive) {
                guard transfers.activeRecords(for: account.id).isEmpty else { return }
                settings.removeAccount(account)
                accountPendingRemoval = nil
            }
            .disabled(!transfers.activeRecords(for: account.id).isEmpty)
            Button("取消", role: .cancel) { accountPendingRemoval = nil }
        } message: { account in
            if !transfers.activeRecords(for: account.id).isEmpty {
                Text("此容器仍有进行中的任务，请切回该账号完成或取消传输。")
            } else if account.id == settings.activeAccountID && settings.hasWebDraft {
                Text("此账号有未完成的输入。删除会放弃输入，并移除本机登录容器、历史、快照、媒体收藏、备注、固定入口、阅读偏好及已结束的传输记录。保留 X 账号和其他容器的记录。")
            } else { Text("将移除「\(account.name)」的本机登录容器、历史、快照、媒体收藏、备注、固定入口、阅读偏好及已结束的传输记录。保留 X 账号、相册、云端文件及其他容器的记录。") }
        }
    }
}

// MARK: - Google Drive

struct GoogleDriveSettingsView: View {
    @ObservedObject var settings: AppSettingsStore
    var showDismissButton: Bool = false
    @Environment(\.dismiss) private var dismiss

    @State private var isAuthorizing: Bool = false
    @State private var isTesting: Bool = false
    @State private var statusMessage: String?
    @State private var statusSucceeded: Bool = false
    @State private var showDisconnectConfirm: Bool = false
    @State private var clientSecretDraft: String = ""
    @FocusState private var secretFocused: Bool

    private var trimmedClientID: String {
        settings.googleDrive.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var formContent: some View {
        Form {
            Section("绑定状态") {
                if settings.isGoogleDriveConnected {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.icloud.fill")
                            .font(.title2)
                            .foregroundStyle(Color.green)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(settings.googleDrive.connectedDisplayName.isEmpty ? "已绑定 Google Drive" : settings.googleDrive.connectedDisplayName)
                                .font(.subheadline.weight(.semibold))
                            if !settings.googleDrive.connectedEmail.isEmpty {
                                Text(settings.googleDrive.connectedEmail)
                                    .font(.caption)
                                    .foregroundStyle(Color.secondary)
                            }
                        }
                    }
                    .padding(.vertical, 2)

                    Button {
                        runConnectionTest()
                    } label: {
                        HStack {
                            Label(isTesting ? "正在测试云盘连接…" : "测试云盘连接", systemImage: "bolt.horizontal.circle")
                            Spacer()
                            if isTesting {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(isTesting || isAuthorizing)

                    Button(role: .destructive) {
                        showDisconnectConfirm = true
                    } label: {
                        Label("解除绑定", systemImage: "icloud.slash")
                    }
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: "icloud.slash")
                            .foregroundStyle(Color.secondary)
                        Text("尚未绑定 Google Drive 账号")
                            .font(.subheadline)
                            .foregroundStyle(Color.secondary)
                    }
                }
            }

            Section {
                TextField("Google iOS OAuth Client ID", text: $settings.googleDrive.clientID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                SecureField("Client Secret（iOS 类型留空，桌面端可选）", text: $clientSecretDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($secretFocused)
                    .onSubmit { commitClientSecret() }
                    .nxOnChange(of: secretFocused) { _, focused in
                        if !focused { commitClientSecret() }
                    }

                TextField("保存文件夹名称（默认 NX Videos）", text: $settings.googleDrive.folderName)
                    .autocorrectionDisabled()

                Button {
                    runAuthorization()
                } label: {
                    HStack {
                        Label(
                            isAuthorizing ? "正在打开 Google 授权…" : (settings.isGoogleDriveConnected ? "重新授权 Google Drive" : "绑定 Google Drive 账号"),
                            systemImage: "person.badge.key.fill"
                        )
                        Spacer()
                        if isAuthorizing {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(isAuthorizing || trimmedClientID.isEmpty)

                if let statusMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: statusSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(statusSucceeded ? Color.green : Color.red)
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(statusSucceeded ? Color.secondary : Color.red)
                    }
                }
            } header: {
                Text("OAuth 2.0 授权与上传目录")
            } footer: {
                Text("仅申请 drive.file 最小权限（只访问 NX 自己上传的文件），授权令牌与刷新凭证加密保存在本机 iOS Keychain；同时完整支持 NX 内置代理。")
            }

            Section {
                Toggle("优先前台直传（侧载兼容）", isOn: $settings.enhancements.preferForegroundTransfer)
            } header: {
                Text("传输方式")
            } footer: {
                Text("开启后视频下载与 Google Drive 上传会直接跳过系统后台传输守护进程（nsurlsessiond），适合侧载安装遇到「无法创建文件」提示时使用；传输期间请保持 NX 在前台。关闭时优先使用后台传输并在失败后自动回退。")
            }

            Section("如何获取个人免费 Client ID（约 1 分钟）") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. 打开 Google Cloud Console，新建项目并启用「Google Drive API」。")
                    Text("2. 在「OAuth 同意屏幕」选择「外部」并将自己的 Gmail 添加为测试用户。")
                    Text("3. 在「凭据 → 创建凭据 → OAuth 客户端 ID」中选择「iOS」，软件包 ID 填 \(Bundle.main.bundleIdentifier ?? "当前应用的 Bundle ID")。")
                    Text("4. 复制生成的 Client ID（以 .apps.googleusercontent.com 结尾）粘贴到上方，点击「绑定 Google Drive 账号」即可。")
                }
                .font(.caption)
                .foregroundStyle(Color.secondary)
                .padding(.vertical, 2)
            }
        }
        .navigationTitle("Google Drive 云盘")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showDismissButton {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .confirmationDialog("确定解除 Google Drive 绑定？", isPresented: $showDisconnectConfirm, titleVisibility: .visible) {
            Button("解除绑定并清除本机令牌", role: .destructive) {
                statusMessage = nil
                Task {
                    await GoogleDriveService.revokeAndDisconnect(settings: settings)
                }
            }
            Button("取消", role: .cancel) {}
        }
        .onAppear {
            clientSecretDraft = settings.googleDriveClientSecret
        }
        .onDisappear {
            commitClientSecret()
        }
    }

    private func commitClientSecret() {
        let trimmed = clientSecretDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if settings.googleDriveClientSecret != trimmed {
            settings.googleDriveClientSecret = trimmed
        }
    }

    var body: some View {
        if showDismissButton {
            NavigationStack {
                formContent
            }
        } else {
            formContent
        }
    }

    private func runAuthorization() {
        commitClientSecret()
        isAuthorizing = true
        statusMessage = nil
        let trace = NXDiagnostics.shared.start(.drive)
        trace.record(.authorization)
        Task {
            do {
                let account = try await GoogleDriveService.authorize(settings: settings)
                trace.record(.complete, .success)
                statusSucceeded = true
                statusMessage = "已成功绑定：\(account)。现在可以在推文详情页点击右下角「更多 → 保存视频到 Google Drive」。"
            } catch {
                trace.recordDriveError(error, at: .authorization)
                statusSucceeded = false
                statusMessage = error.localizedDescription
            }
            isAuthorizing = false
        }
    }

    private func runConnectionTest() {
        isTesting = true
        statusMessage = nil
        let start = Date()
        let trace = NXDiagnostics.shared.start(.drive)
        trace.record(.test)
        Task {
            do {
                let account = try await GoogleDriveService.testConnection(settings: settings)
                trace.record(.complete, .success)
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                statusSucceeded = true
                statusMessage = "云盘连接正常（\(ms)ms）：\(account)"
            } catch {
                trace.recordDriveError(error, at: .test)
                statusSucceeded = false
                statusMessage = error.localizedDescription
            }
            isTesting = false
        }
    }
}
