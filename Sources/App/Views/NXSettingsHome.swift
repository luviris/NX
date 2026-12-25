import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: AppSettingsStore
    let onReloadWebView: () -> Void
    let onClearWebCache: (@escaping (Bool) -> Void) -> Void
    let onSelectHistoryItem: (HistoryItem) -> Void
    let onOpenHomeSnapshots: () -> Void
    var readerMode: Bool = false
    var onEnterWebMode: (() -> Void)? = nil
    var onReturnToNative: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var path = [NXSetting]()
    @State private var query = ""
    @State private var confirmEnterWebMode = false
    @State private var confirmReturnNative = false

    private var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var matchesWebModeSearch: Bool {
        guard readerMode, onEnterWebMode != nil else { return false }
        let normalized = query.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { !$0.isWhitespace }
        guard !normalized.isEmpty else { return false }
        return ["网页模式", "网页版", "网页兜底", "webmode", "webfallback", "safari"].contains {
            $0.contains(normalized) || normalized.contains($0)
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if searching {
                    let results = NXSetting.search(query, readerMode: readerMode)
                    if results.isEmpty && !matchesWebModeSearch {
                        NXUnavailableView("没有找到相关设置", systemImage: "magnifyingglass",
                                          description: Text("试试“画质”“翻译”或“剪贴板”"))
                            .listRowBackground(Color.clear)
                    } else {
                        ForEach(results) { item in
                            link(item, detail: item.parent.map { nxL($0.rawValue) } ?? nxL("设置"))
                        }
                        if matchesWebModeSearch {
                            Button {
                                confirmEnterWebMode = true
                            } label: {
                                Label("切换至网页模式", systemImage: "safari")
                            }
                            .accessibilityIdentifier("settings.enterWebMode.search")
                        }
                    }
                } else {
                    Section { accountRow }
                    if !readerMode, let onReturnToNative {
                        Section {
                            Button {
                                if settings.hasWebDraft {
                                    confirmReturnNative = true
                                } else {
                                    dismiss()
                                    onReturnToNative()
                                }
                            } label: {
                                Label("返回原生模式", systemImage: "rectangle.stack")
                            }
                            .accessibilityIdentifier("webFallback.settingsReturnToNative")
                        } footer: {
                            Text("当前处于临时网页模式，关闭或重启后会自动回到原生模式。")
                        }
                    }
                    ForEach(NXSetting.groups) { group in
                        Section(nxL(group.id)) {
                            ForEach(group.items) { item in
                                link(item, detail: summary(item))
                            }
                        }
                    }
                    if readerMode, onEnterWebMode != nil {
                        Section {
                            Button {
                                confirmEnterWebMode = true
                            } label: {
                                Label("切换至网页模式", systemImage: "safari")
                            }
                            .accessibilityIdentifier("settings.enterWebMode")
                        } header: {
                            Text("网页模式")
                        } footer: {
                            Text("原生模式为默认优先体验。如遇到原生模式报错或未兼容的网页功能，可临时切换至增强网页模式；随时可返回原生，重启后默认回到原生模式。")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("设置")
            .alert("切换至网页模式？", isPresented: $confirmEnterWebMode) {
                Button("切换至网页模式") {
                    dismiss()
                    onEnterWebMode?()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将临时打开增强网页模式，可随时点击顶部「返回原生」或在设置中切回；重启应用后默认回到原生模式。")
            }
            .alert("放弃输入并返回原生？", isPresented: $confirmReturnNative) {
                Button("放弃输入并返回", role: .destructive) {
                    dismiss()
                    onReturnToNative?()
                }
                Button("保留输入", role: .cancel) { dismiss() }
            } message: {
                Text("临时网页中还有未完成的输入。返回原生会关闭当前网页，NX 不会保存草稿。选择「保留输入」可继续编辑。")
            }
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "搜索设置")
            .autocorrectionDisabled()
            .scrollDismissesKeyboard(.immediately)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .nxOnChange(of: settings.activeAccountID) { _, _ in
                confirmEnterWebMode = false
                confirmReturnNative = false
                query = ""
                path.removeAll()
            }
            .nxOnChange(of: settings.hasWebDraft) { _, _ in confirmReturnNative = false }
            .navigationDestination(for: NXSetting.self) { item in
                if item == item.page {
                    destination(item)
                } else {
                    ScrollViewReader { proxy in
                        destination(item.page)
                            .task(id: item) {
                                await Task.yield()
                                proxy.scrollTo(item, anchor: .center)
                            }
                    }
                }
            }
        }
    }

    private var accountRow: some View {
        NavigationLink(value: NXSetting.accounts) {
            HStack(spacing: 14) {
                Image(systemName: "person.fill")
                    .font(.title2.weight(.medium))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(settings.enhancements.themeAccent.color.gradient, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(settings.activeAccount.name)
                        .font(.headline)
                        .lineLimit(2)
                    Group {
                        if !AppSettingsStore.supportsMultiAccountContainers {
                            Text("默认容器 · 多账号需 iOS 17+")
                        } else if settings.accounts.count == 1 {
                            Text("当前账号 · 管理账号")
                        } else {
                            Text("切换与管理账号 · 共 \(settings.accounts.count) 个")
                        }
                    }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 3)
        }
        .accessibilityIdentifier("settings.accounts")
    }

    @ViewBuilder private func link(_ item: NXSetting, detail: String) -> some View {
        if item == .snapshots {
            Button(action: openSnapshots) {
                NXSettingLabel(item: item, detail: detail)
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: item) {
                if item == .transfers && !searching {
                    TransferSettingsLabel(owner: settings.activeAccountID)
                } else {
                    NXSettingLabel(item: item, detail: detail)
                }
            }
        }
    }

    private func openSnapshots() {
        onOpenHomeSnapshots()
        dismiss()
    }

    @ViewBuilder private func destination(_ page: NXSetting) -> some View {
        switch page {
        case .accounts: AccountsSettingsView(settings: settings)
        case .reading: NXReadingSettings(settings: settings, readerMode: readerMode)
        case .playback: MediaPlaybackSettingsView(settings: settings, readerMode: readerMode)
        case .translation: AITranslationSettingsView(settings: settings, readerMode: readerMode)
        case .filters: ContentFilterSettingsView(settings: settings, readerMode: readerMode)
        case .transfers:
            TransferHistoryView(settings: settings, showDismissButton: false) {
                path.append(.drive)
            }
        case .drive: GoogleDriveSettingsView(settings: settings)
        case .records: RecordingSettings(settings: settings, readerMode: readerMode, openSnapshots: openSnapshots)
        case .history:
            HistoryView(settings: settings, showDismissButton: false) { item in
                dismiss()
                onSelectHistoryItem(item)
            }
        case .appearance: AppearanceSettingsView(settings: settings, readerMode: readerMode)
        case .files: NXAppearanceTransferView(settings: settings)
        case .navigation: TabBarCustomizationView(settings: settings, readerMode: readerMode)
        case .links: ExternalShieldSettingsView(settings: settings)
        case .proxy: ProxySettingsView(settings: settings, onApply: onReloadWebView)
        case .maintenance: MaintenanceSettings(settings: settings, readerMode: readerMode, onClearWebCache: onClearWebCache)
        case .diagnostics: NXDiagnosticsView(settings: settings)
        case .performance: NXTimingView()
        default: EmptyView() // Inline settings resolve to their parent form before navigation.
        }
    }

    private func summary(_ item: NXSetting) -> String {
        let options = settings.enhancements
        switch item {
        case .reading: return settings.reader.feed == .all ? nxL("全部推文") : nxL(settings.reader.feed.label)
        case .playback: return options.useNativeVideoPlayer ? options.videoQuality.shortLabel : nxL("网页播放")
        case .translation: return settings.translationReady ? settings.translation.provider.displayName : nxL("待配置")
        case .filters:
            let count = settings.blockRules.filter(\.isEnabled).count
            if count > 0 { return nxLF("%lld 条规则", count) }
            if options.hidePromotedTweets { return nxL("屏蔽推广") }
            return options.hideUpsellBanners || options.hideGrokButtons || options.hideViewCounts ? nxL("已开启") : nxL("关闭")
        case .drive: return settings.isGoogleDriveConnected ? nxL("已绑定") : nxL("未绑定")
        case .records:
            switch (options.recordBrowsingHistory, options.recordHomeSnapshots) {
            case (true, true): return nxL("记录中")
            case (true, false): return nxL("仅历史")
            case (false, true): return nxL("仅快照")
            case (false, false): return nxL("已暂停")
            }
        case .appearance:
            if readerMode {
                let raw = UserDefaults.standard.string(forKey: "reader.surface") ?? NXSurfaceTheme.auto.rawValue
                let surface = NXSurfaceTheme(rawValue: raw) ?? .auto
                return nxL(surface.rawValue)
            }
            return nxL(options.colorSchemePreference.rawValue)
        case .navigation:
            if readerMode {
                return nxLF("%lld 项", XTabRoute.nativeTabs(from: settings.enhancements.customTabBarItems).count)
            }
            switch options.navigationStyle {
            case .nativeTabBar: return nxL("原生底栏")
            case .floatingCapsule: return nxL("悬浮胶囊")
            case .bottomBar: return nxL("精简栏")
            }
        case .links: return options.openExternalLinksInShieldBrowser ? nxL("防跳浏览器") : nxL("系统浏览器")
        case .proxy:
            guard ProxyManager.isSupported else { return nxL("仅 iOS 17+") }
            return settings.proxy.isEnabled ? settings.proxy.type.rawValue : nxL("直连")
        case .maintenance: return "v" + NXBuildInfo.version
        default: return ""
        }
    }
}

// Isolate progress updates from the search field and the rest of the settings list.
private struct TransferSettingsLabel: View {
    let owner: UUID
    @ObservedObject private var manager = TransferManager.shared

    var body: some View {
        let count = manager.activeRecords(for: owner).count
        NXSettingLabel(item: .transfers, detail: count > 0 ? nxLF("%lld 项进行中", count) : nxLF("%lld 条记录", manager.visibleRecords(for: owner).count))
    }
}

private struct NXSettingLabel: View {
    let item: NXSetting
    let detail: String

    private var icon: (name: String, color: Color) {
        switch item.parent ?? item {
        case .accounts: return ("person.fill", .blue)
        case .reading: return ("text.book.closed.fill", .blue)
        case .playback: return ("play.fill", .pink)
        case .translation: return ("character.bubble.fill", .indigo)
        case .filters: return ("line.3.horizontal.decrease", .orange)
        case .transfers: return ("arrow.down.to.line", .green)
        case .drive: return ("icloud.fill", .blue)
        case .records: return ("clock.fill", .teal)
        case .appearance: return ("paintbrush.fill", .purple)
        case .navigation: return ("rectangle.bottomhalf.inset.filled", .indigo)
        case .links: return ("link", .blue)
        case .proxy: return ("network", .teal)
        default: return ("gearshape.fill", .gray)
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon.name)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 29, height: 29)
                .background(icon.color.gradient, in: RoundedRectangle(cornerRadius: 7))
                .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Text(nxL(item.rawValue)).fixedSize()
                    Spacer(minLength: 0)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize()
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(nxL(item.rawValue))
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(nxL(item.rawValue))
        .accessibilityValue(detail)
    }
}

private struct RecordingSettings: View {
    @ObservedObject var settings: AppSettingsStore
    var readerMode: Bool = false
    let openSnapshots: () -> Void
    @State private var deletingLegacy = false

    var body: some View {
        Form {
            Section("当前账号 · \(settings.activeAccount.name)") {
                NavigationLink(value: NXSetting.history) {
                    LabeledContent("浏览历史", value: settings.loadingRecords ? nxL("正在读取") : nxLF("%lld 条", settings.history.count))
                }
                Button(action: openSnapshots) {
                    LabeledContent("首页快照", value: settings.loadingRecords ? nxL("正在读取") : nxLF("%lld 批", settings.homeSnapshots.count))
                }
            }
            Section {
                Toggle("自动记录浏览历史", isOn: $settings.enhancements.recordBrowsingHistory)
                    .id(NXSetting.recording)
                Toggle("自动保存首页快照", isOn: $settings.enhancements.recordHomeSnapshots)
            } header: {
                Text("所有账号共用")
            } footer: {
                Text("历史只记录打开过的内容。每次刷新前最多保存 15 条推文，每个账号保留最近 5 批快照。暂停记录会影响续播或阅读位置，已保存的内容仍可查看。")
            }
            if settings.hasUnassignedBrowsingRecords {
                Section {
                    Button("清除升级前的未归属记录", role: .destructive) { deletingLegacy = true }
                }
            }
        }
        .navigationTitle(nxL(NXSetting.records.rawValue))
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("删除升级前未归属的浏览记录？", isPresented: $deletingLegacy, titleVisibility: .visible) {
            Button("删除旧历史和旧快照", role: .destructive) { settings.clearUnassignedBrowsingRecords() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这不会删除任何当前账号的浏览历史或快照。")
        }
    }
}

enum NXBuildInfo {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "–"
}

private struct MaintenanceSettings: View {
    @ObservedObject var settings: AppSettingsStore
    var readerMode: Bool = false
    let onClearWebCache: (@escaping (Bool) -> Void) -> Void
    @State private var confirmClearAll = false
    @State private var clearing = false
    @State private var succeeded: Bool?
    @State private var imageStats: (files: Int, bytes: Int64) = (0, 0)
    @State private var databaseBytes: Int64 = 0
    @State private var stagedTransferBytes: Int64 = 0
    @State private var statusNote: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("图片与缩略图缓存") {
                    Text("\(imageStats.files) 个文件 · \(ByteCountFormatter.string(fromByteCount: imageStats.bytes, countStyle: .file))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                LabeledContent("离线时间线与阅读库") {
                    Text(ByteCountFormatter.string(fromByteCount: databaseBytes, countStyle: .file))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                LabeledContent("传输暂存文件") {
                    Text(ByteCountFormatter.string(fromByteCount: stagedTransferBytes, countStyle: .file))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Button("清理图片内存与磁盘缓存") {
                    Task {
                        await ImageMemoryCache.shared.clearDiskCacheAsync()
                        await refreshStats()
                        statusNote = nxL("已清理图片与缩略图缓存")
                    }
                }
                .disabled(imageStats.files == 0 && imageStats.bytes == 0)

                Button("清理离线时间线缓存") {
                    Task {
                        await ReaderDatabase.clearAllTimelineCachesAsync()
                        await refreshStats()
                        statusNote = nxL("已清理离线首屏缓存并压缩数据库（阅读位置已保留）")
                    }
                }
                .disabled(databaseBytes == 0)

                Button("清理孤立传输暂存文件") {
                    Task {
                        let removed = BackgroundTransferManager.shared.cleanupOrphanedStagedFiles(includeRecentUnreferenced: true)
                        await refreshStats()
                        statusNote = removed > 0 ? nxLF("已清理 %lld 个未关联传输暂存文件", removed) : nxL("当前没有可清理的孤立暂存文件")
                    }
                }
                .disabled(stagedTransferBytes == 0)

                Button("清理翻译内存缓存") {
                    AITranslationService.clearCachedTranslations()
                    statusNote = nxL("已清理本次翻译缓存")
                }

                Button { confirmClearAll = true } label: {
                    HStack {
                        Text(readerMode ? "一键清理全部缓存" : "清理网页与图片缓存")
                        Spacer()
                        if clearing {
                            ProgressView()
                        } else if let succeeded {
                            Text(succeeded ? "已清理" : "未能确认").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityHint("需确认后清理，保留登录状态、历史与稍后看")
                .id(NXSetting.cache)
                .disabled(clearing)
                .confirmationDialog("清理全部缓存？", isPresented: $confirmClearAll, titleVisibility: .visible) {
                    Button(readerMode ? "立即清理" : "清理并刷新", role: .destructive) {
                        clearing = true
                        succeeded = nil
                        let trace = NXDiagnostics.shared.start(.settings)
                        trace.record(.cache)
                        onClearWebCache { success in
                            Task {
                                if success {
                                    await ImageMemoryCache.shared.clearDiskCacheAsync()
                                    await ReaderDatabase.clearAllTimelineCachesAsync()
                                    _ = BackgroundTransferManager.shared.cleanupOrphanedStagedFiles(includeRecentUnreferenced: true)
                                    AITranslationService.clearCachedTranslations()
                                    await refreshStats()
                                }
                                trace.record(.cache, success ? .success : .failure)
                                clearing = false
                                succeeded = success
                                statusNote = success ? nxL("全部缓存已清理，登录状态与历史已保留") : nil
                            }
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text(readerMode
                         ? nxL("将清理图片磁盘缓存、离线时间线缓存、孤立传输暂存、X 接口注册表缓存、翻译缓存与临时网页缓存。登录状态、历史与稍后看会保留。")
                         : nxL("网页会重新加载，请先保存输入内容。登录状态、历史与快照会保留。"))
                }
                if let statusNote {
                    Text(statusNote).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("存储空间治理")
            } footer: {
                Text(readerMode
                     ? nxL("支持按项独立清理。登录会话、浏览历史、稍后看和已保存文件均不受影响。")
                     : nxL("清理网页缓存、Service Worker 和图片缓存，保留登录状态。"))
            }
            Section("诊断") {
                NavigationLink(nxL(NXSetting.diagnostics.rawValue)) { NXDiagnosticsView(settings: settings) }
                NavigationLink(nxL(NXSetting.performance.rawValue)) { NXTimingView() }
            }
            Section("关于 NX") {
                LabeledContent("版本", value: "v\(NXBuildInfo.version) (\(NXBuildInfo.build))")
                LabeledContent("开源协议", value: "MIT License")
                LabeledContent("第三方追踪 SDK", value: nxL("无"))
                if let repoURL = URL(string: "https://github.com/luviris/NX") {
                    Link(destination: repoURL) {
                        LabeledContent("开源仓库", value: "luviris/NX")
                    }
                }
            }
        }
        .navigationTitle(nxL(NXSetting.maintenance.rawValue))
        .navigationBarTitleDisplayMode(.inline)
        .task { await refreshStats() }
    }

    private func refreshStats() async {
        imageStats = await ImageMemoryCache.shared.diskCacheSummaryAsync()
        databaseBytes = ReaderDatabase.currentDatabaseSizeBytes()
        stagedTransferBytes = await BackgroundTransferManager.shared.stagedDirectoryBytes()
    }
}
