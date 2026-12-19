import Foundation
import SwiftUI

enum AppThemeAccent: String, CaseIterable, Codable, Identifiable {
    case blue = "经典蓝"
    case emerald = "翡翠绿"
    case amber = "琥珀橙"
    case rose = "绯红"
    case indigo = "靛紫"
    case monochrome = "极简黑白"

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .blue: return Color(red: 0.11, green: 0.61, blue: 0.94)
        case .emerald: return Color(red: 0.06, green: 0.72, blue: 0.51)
        case .amber: return Color(red: 0.96, green: 0.62, blue: 0.04)
        case .rose: return Color(red: 0.96, green: 0.25, blue: 0.37)
        case .indigo: return Color(red: 0.49, green: 0.36, blue: 0.96)
        case .monochrome: return Color.primary
        }
    }

    var hexString: String {
        switch self {
        case .blue: return "#1d9bf0"
        case .emerald: return "#10b981"
        case .amber: return "#f59e0b"
        case .rose: return "#f43f5e"
        case .indigo: return "#7c5cf6"
        case .monochrome: return "#71767b"
        }
    }
}

enum AppColorSchemePreference: String, CaseIterable, Codable, Identifiable {
    case system = "跟随系统"
    case light = "浅色"
    case dark = "深色"

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum NavigationChromeStyle: String, CaseIterable, Codable, Identifiable {
    case nativeTabBar = "原生底栏"
    case floatingCapsule = "悬浮胶囊（全屏）"
    case bottomBar = "底部精简栏"

    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        if let exact = Self(rawValue: raw) {
            self = exact
        } else if raw.hasPrefix("原生底栏") {
            self = .nativeTabBar
        } else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Unknown NavigationChromeStyle: \(raw)")
            )
        }
    }
}

enum VideoQualityPreference: String, CaseIterable, Codable, Identifiable {
    case high = "极致原画（HLS 1080p+ 无上限）"
    case autoFast = "极速秒开（HLS 720p+ · 推荐）"
    case dataSaver = "省流模式（HLS 480p / 低码率）"
    case mp4Direct = "固定 MP4 直链（最高画质）"

    var id: String { rawValue }

    var jsValue: String {
        switch self {
        case .high: return "high"
        case .autoFast: return "autoFast"
        case .dataSaver: return "dataSaver"
        case .mp4Direct: return "mp4Direct"
        }
    }

    // Display strings are independent of the persisted enum raw values.
    var shortLabel: String {
        switch self {
        case .high: return "极致原画"
        case .autoFast: return "自动均衡"
        case .dataSaver: return "省流"
        case .mp4Direct: return "MP4 优先"
        }
    }

    /// Peak bitrate ceiling (bps) applied to HLS streams for full-playback quality control (0 = uncapped).
    var hlsPeakBitRate: Double {
        switch self {
        case .autoFast: return 6_000_000
        case .high: return 0
        case .dataSaver: return 1_500_000
        case .mp4Direct: return 0
        }
    }
}

enum VideoSuperResolutionMode: String, CaseIterable, Codable, Identifiable {
    case off = "关闭"
    case realistic = "写实超清（FSR + RCAS）"
    case anime = "动漫超分（Anime4K）"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .off: return "超分"
        case .realistic: return "SR 写实"
        case .anime: return "SR 动漫"
        }
    }

    var shaderModeID: Int32 {
        switch self {
        case .off: return 0
        case .realistic: return 1
        case .anime: return 2
        }
    }
}

enum VideoSuperResolutionStrength: String, CaseIterable, Codable, Identifiable {
    case soft = "柔和"
    case balanced = "标准"
    case strong = "强力"

    var id: String { rawValue }

    var shaderFactor: Float {
        switch self {
        case .soft: return 0.65
        case .balanced: return 1.0
        case .strong: return 1.38
        }
    }
}

struct VideoResolution: Equatable {
    let width: Int
    let height: Int

    init?(_ size: CGSize) {
        guard (1...65535).contains(size.width), (1...65535).contains(size.height) else { return nil }
        width = Int(size.width.rounded())
        height = Int(size.height.rounded())
    }

    var dimensions: String { "\(width)×\(height)" }
    var compact: String { "\(min(width, height))p" }
}

struct VideoQualityOption: Identifiable, Equatable, Codable {
    var id: String { url.absoluteString }
    let label: String
    let url: URL
    let bitrate: Int
    let isHLS: Bool

    func menuLabel(activeURL: URL, resolution: String?) -> String {
        guard isHLS, url == activeURL, let resolution else { return label }
        return "\(label) \(resolution)"
    }
}

enum XTabRoute: String, CaseIterable, Codable, Identifiable {
    case home = "/home"
    case explore = "/explore"
    case notifications = "/notifications"
    case messages = "/messages"
    case bookmarks = "/i/bookmarks"
    case lists = "/i/lists"
    case profile = "/__profile__"
    case compose = "/compose/post"
    case history = "/__history__"
    case library = "/__library__"
    case settings = "/__settings__"

    static let defaultBarItems: [XTabRoute] = [.home, .explore, .notifications, .messages]

    var id: String { rawValue }

    var isNativeSheet: Bool {
        self == .history || self == .settings || self == .library
    }

    var title: String {
        switch self {
        case .home: return "首页"
        case .explore: return "发现"
        case .notifications: return "通知"
        case .messages: return "私信"
        case .bookmarks: return "书签"
        case .lists: return "列表"
        case .profile: return "我的"
        case .compose: return "发帖"
        case .history: return "历史"
        case .library: return "媒体中心"
        case .settings: return "设置"
        }
    }

    var icon: String {
        switch self {
        case .home: return "house"
        case .explore: return "magnifyingglass"
        case .notifications: return "bell"
        case .messages: return "envelope"
        case .bookmarks: return "bookmark"
        case .lists: return "list.bullet.rectangle"
        case .profile: return "person"
        case .compose: return "square.and.pencil"
        case .history: return "clock"
        case .library: return "square.grid.2x2"
        case .settings: return "gearshape"
        }
    }

    var activeIcon: String {
        switch self {
        case .home: return "house.fill"
        case .explore: return "magnifyingglass"
        case .notifications: return "bell.fill"
        case .messages: return "envelope.fill"
        case .bookmarks: return "bookmark.fill"
        case .lists: return "list.bullet.rectangle.fill"
        case .profile: return "person.fill"
        case .compose: return "square.and.pencil"
        case .history: return "clock.fill"
        case .library: return "square.grid.2x2.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

struct ImageViewerRequest: Identifiable, Equatable {
    let id = UUID()
    let urls: [URL]
    let initialIndex: Int
}

enum ProxyType: String, CaseIterable, Codable, Identifiable {
    case http = "HTTP"
    case socks5 = "SOCKS5"

    var id: String { rawValue }
}

struct ProxySettings: Codable, Equatable {
    var isEnabled: Bool = false
    var type: ProxyType = .http
    var host: String = "127.0.0.1"
    var port: Int = 7890
    var username: String = ""
}

struct GoogleDriveConfig: Codable, Equatable {
    var clientID: String = ""
    var folderName: String = "NX Videos"
    var cachedFolderID: String = ""
    var connectedEmail: String = ""
    var connectedDisplayName: String = ""
    var tokenExpiresAt: Date = .distantPast
}

enum AIAPIStyle: String, Codable {
    case bingTranslate
    case googleTranslate
    case openAICompatible
    case anthropic
}

enum AIProvider: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case bingTranslate
    case googleTranslate
    case googleCloudTranslation
    case openai
    case claude
    case gemini
    case deepseek
    case qwen
    case siliconflow
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .bingTranslate: return "微软必应翻译"
        case .googleTranslate: return "谷歌翻译"
        case .googleCloudTranslation: return "Google Cloud Translation"
        case .openai: return "OpenAI"
        case .claude: return "Claude (Anthropic)"
        case .gemini: return "Gemini"
        case .deepseek: return "DeepSeek"
        case .qwen: return "通义千问 (Qwen)"
        case .siliconflow: return "硅基流动 (SiliconFlow)"
        case .custom: return "自定义 OpenAI 兼容接口"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .bingTranslate: return "https://edge.microsoft.com/translate/translatetext"
        case .googleTranslate: return "https://translate.googleapis.com/translate_a/single"
        case .googleCloudTranslation: return "https://translation.googleapis.com/language/translate/v2"
        case .openai: return "https://api.openai.com/v1"
        case .claude: return "https://api.anthropic.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .deepseek: return "https://api.deepseek.com"
        case .qwen: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .siliconflow: return "https://api.siliconflow.cn/v1"
        case .custom: return "https://api.openai.com/v1"
        }
    }

    var defaultModel: String {
        switch self {
        case .bingTranslate, .googleTranslate, .googleCloudTranslation: return ""
        case .openai: return "gpt-4o-mini"
        case .claude: return "claude-3-5-haiku-latest"
        case .gemini: return "gemini-2.5-flash"
        case .deepseek: return "deepseek-chat"
        case .qwen: return "qwen-plus"
        case .siliconflow: return "Qwen/Qwen2.5-7B-Instruct"
        case .custom: return "gpt-4o-mini"
        }
    }

    var apiStyle: AIAPIStyle {
        switch self {
        case .bingTranslate: return .bingTranslate
        case .googleTranslate, .googleCloudTranslation: return .googleTranslate
        case .claude: return .anthropic
        default: return .openAICompatible
        }
    }

    var isBuiltInTranslator: Bool {
        apiStyle == .bingTranslate || apiStyle == .googleTranslate
    }

    var requiresAPIKey: Bool {
        self != .bingTranslate && self != .googleTranslate
    }

    var supportsSummary: Bool {
        !isBuiltInTranslator
    }

    var hasWebFallbackPage: Bool {
        self == .bingTranslate || self == .googleTranslate
    }
}

struct TranslationConfig: Codable, Hashable, Sendable {
    var provider: AIProvider = .bingTranslate
    var baseURL: String = AIProvider.bingTranslate.defaultBaseURL
    var model: String = AIProvider.bingTranslate.defaultModel
    var targetLanguage: String = "简体中文"
    // Older configurations omit this preference. Story titles come from X.
    var translateExploreTitles: Bool?
    var exploreTitleLanguage: String {
        guard translateExploreTitles != false else { return "" }
        return targetLanguage == "繁體中文" ? "zh-tw" : "zh-cn"
    }
    var displayName: String {
        provider.isBuiltInTranslator ? provider.displayName : "\(provider.displayName) · \(model)"
    }
    var customPrompt: String = "你是一个专业的社交媒体推文翻译助手。请将用户提供的推文准确、自然地翻译为目标语言，保留原有的语气、网络梗、@用户名、#标签和换行格式，不要添加多余解释。"
}

enum BlockMode: String, CaseIterable, Codable, Identifiable {
    case collapse = "折叠"
    case hide = "彻底隐藏"

    var id: String { rawValue }
}

struct BlockRule: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var pattern: String
    var isRegex: Bool = false
    var mode: BlockMode = .collapse
    var isEnabled: Bool = true
}

enum HistoryItemKind: String, CaseIterable, Codable, Identifiable {
    case tweet = "推文"
    case video = "视频"
    case profile = "用户"
    case external = "外链"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .tweet: return "text.bubble.fill"
        case .video: return "play.rectangle.fill"
        case .profile: return "person.crop.circle.fill"
        case .external: return "safari.fill"
        }
    }
}

struct HomeFeedSnapshot: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var capturedAt: Date = Date()
    var items: [HistoryItem]
    var lane: String? = nil

    var laneTitle: String {
        switch lane {
        case "following": return "正在关注"
        case "forYou": return "为你推荐"
        default: return "分栏未知"
        }
    }
}

enum NXDriveMatch: Equatable {
    case identical, different, uncertain
    static func compare(bytes: Int64, hash: String?, remoteBytes: Int64?, remoteHash: String?) -> Self {
        guard let remoteBytes else { return .uncertain }
        guard bytes == remoteBytes else { return .different }
        guard let hash, let remoteHash, hash.count == 64, remoteHash.count == 64,
              hash.allSatisfy(\.isHexDigit), remoteHash.allSatisfy(\.isHexDigit) else { return .uncertain }
        return hash.lowercased() == remoteHash.lowercased() ? .identical : .different
    }
}

enum NXRecordPolicy {
    static func canPersist(_ raw: String) -> Bool {
        guard let parts = URLComponents(string: raw), parts.user == nil, parts.password == nil,
              parts.fragment == nil else { return false }
        guard parts.query != nil else { return true }
        guard parts.host?.lowercased() == "video.twimg.com", let items = parts.queryItems else { return false }
        return items.allSatisfy { $0.name == "tag" && ($0.value ?? "").allSatisfy(\.isNumber) }
    }

    static func key(_ address: String) -> String {
        guard let url = URL(string: address), let host = url.host?.lowercased(),
              ["x.com", "twitter.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return address }
        let parts = url.pathComponents
        guard let i = parts.firstIndex(of: "status"), i + 1 < parts.count,
              !parts[i + 1].isEmpty, parts[i + 1].allSatisfy(\.isNumber) else { return address }
        return "status:" + parts[i + 1]
    }

    static func shouldArchive(_ prior: [HistoryItem], _ next: [HistoryItem]) -> Bool {
        guard !prior.isEmpty, !next.isEmpty else { return false }
        let old = prior.map { key($0.url) }
        let new = next.map { key($0.url) }
        return !old.starts(with: new) && !new.starts(with: old)
    }
}

struct RefreshRecoveryBanner: Identifiable, Equatable {
    let id = UUID()
    let count: Int
}

enum NXFeed: String, Codable, CaseIterable {
    case all, original, media, video, text
    var label: String {
        switch self {
        case .all: return "全部"
        case .original: return "原创优先"
        case .media: return "仅媒体"
        case .video: return "仅视频"
        case .text: return "仅文字"
        }
    }
}

struct NXAppearanceFile: Codable {
    var schema = 1
    var accent: AppThemeAccent
    var scheme: AppColorSchemePreference
    var size: Double
    var line: Double
    var chrome: NavigationChromeStyle
    var tabs: [XTabRoute]
    var labels: Bool
    var compact: Bool
    var black: Bool
    var serif: Bool
    var rounded: Bool
    var spacing: Int

    init(_ e: BrowsingEnhancements, _ reader: NXReader) {
        accent = e.themeAccent; scheme = e.colorSchemePreference
        size = e.fontScale; line = e.lineSpacing; chrome = e.navigationStyle
        tabs = e.customTabBarItems; labels = e.showTabBarLabels
        compact = reader.compact; black = reader.black; serif = reader.serif
        rounded = reader.roundMedia; spacing = reader.spacing
    }
    var valid: Bool {
        schema == 1 && (0.6...2.5).contains(size) && (1...2.5).contains(line) &&
        (0...28).contains(spacing) && (1...5).contains(tabs.count) && Set(tabs).count == tabs.count
    }
}

struct NXReader: Codable, Equatable {
    var resumeVideo = true
    var seekStep = 10
    var scrub = true
    var repeatVideo = false
    var rememberPosition = true
    var iPadSidebar = false
    var feed: NXFeed = .all
    var bodyOnly = false
    var language = ""
    var mutedHandles = ""
    var mutedUntil: Date? = nil
    var hideCounts = false
    var compact = false
    var black = false
    var serif = false
    var roundMedia = true
    var automatic = false
    var autoLanguage = "en"
    var dailyLimit = 30
    var quickAction = "off"
    var spacing = 10

    var valid: Bool {
        [0,5,10,15].contains(seekStep) && (1...200).contains(dailyLimit)
            && ["","zh","en","ja","ko"].contains(language)
            && ["en","ja","ko","fr","es"].contains(autoLanguage)
            && ["off","later","copy","translate"].contains(quickAction)
            && (0...28).contains(spacing) && mutedHandles.utf8.count < 3000
    }
}

struct NXSavedLink: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var address: String
    var icon: String
    var saved = Date()

    var listLane: String? {
        guard let path = URL(string: address)?.path, path.hasPrefix("/i/lists/") else { return nil }
        let ident = path.dropFirst("/i/lists/".count)
        guard !ident.isEmpty, ident.count <= 24, ident.allSatisfy({ $0.isNumber }) else { return nil }
        return "list/" + String(ident)
    }

    static func clean(_ value: String, postOnly: Bool = false) -> String? {
        guard var c = URLComponents(string: value), c.scheme == "https", let host = c.host,
              ["x.com","twitter.com","www.x.com","mobile.twitter.com"].contains(host.lowercased()),
              c.user == nil, c.password == nil, c.port == nil, c.path.utf8.count <= 300 else { return nil }
        let parts = c.path.split(separator: "/")
        if let k = parts.firstIndex(of:"status"), k + 1 < parts.count,
           parts[k+1].allSatisfy(\.isNumber) { return "https://x.com/i/status/" + parts[k+1] }
        guard !postOnly else { return nil }
        if c.path == "/search" {
            let kept = (c.queryItems ?? []).filter { ["q","f"].contains($0.name) && ($0.value?.count ?? 0) <= 300 }
            guard kept.contains(where: { $0.name == "q" }) else { return nil }
            c.queryItems = kept
        } else {
            guard (parts.count == 1 && !["messages","settings","compose","login","logout","i"].contains(String(parts[0]))) ||
                  c.path.hasPrefix("/i/lists/") || c.path == "/i/bookmarks" ||
                  (parts.count == 2 && ["media","with_replies","likes"].contains(String(parts[1]))) else { return nil }
            c.query = nil
        }
        c.fragment = nil
        return c.url?.absoluteString
    }
}

struct NXReadingSpot: Codable, Equatable {
    let post: String
    let offset: Int
    var captured = Date()
    var address: String { "https://x.com/i/status/" + post }
}

struct NXLocalShelf: Codable {
    var pins: [NXSavedLink] = []
    var later: [NXSavedLink] = []
    var notes: [String:String] = [:]
    var spots: [String:NXReadingSpot] = [:]
    var quotaDay = Date.distantPast
    var used = 0
}

struct NXClip: Codable, Equatable, Identifiable {
    var id: String
    var stream: String
    var download: String
    var poster: String
    var duration: Double
    var position = 0.0
    var completed = false
    var playedAt = Date()
    var qualityOptions: [VideoQualityOption]? = nil
    var isGif: Bool? = nil

    var isAnimatedGif: Bool {
        if let isGif { return isGif }
        return Self.isGifStreamURL(stream) || Self.isGifStreamURL(download)
    }

    static func isGifStreamURL(_ raw: String) -> Bool {
        guard let url = URL(string: raw) else { return false }
        let host = url.host?.lowercased() ?? ""
        let path = url.path.lowercased()
        if host == "video.twimg.com" && path.contains("/tweet_video/") { return true }
        return url.pathExtension.lowercased() == "gif"
    }

    static func safeURL(_ raw: String) -> String {
        guard raw.utf8.count <= 2048, let url = URL(string: raw), url.scheme == "https",
              url.host != nil, NXRecordPolicy.canPersist(raw) else { return "" }
        return raw
    }

    static func identity(stream: String, hint: String) -> String {
        // Variants of the same CDN object share the same immutable ID.
        if let url = URL(string: stream), url.host?.lowercased() == "video.twimg.com" {
            let path = url.pathComponents
            if path.count >= 3, ["ext_tw_video", "amplify_video", "tweet_video"].contains(path[1]) {
                return "cdn/" + path[1] + "/" + path[2]
            }
            if !hint.isEmpty, hint.utf8.count <= 128, hint.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) {
                return "media/" + hint
            }
        }
        let safe = safeURL(stream)
        return safe.isEmpty ? UUID().uuidString : safe
    }

    var resume: Double {
        guard !completed, position.isFinite, position >= 2, duration <= 0 || position < duration - 2 else { return 0 }
        return position
    }

    mutating func update(seconds: Double, length: Double, ended: Bool) {
        guard seconds.isFinite, seconds >= 0 else { return }
        if length.isFinite && length > 0 { duration = length }
        if seconds < 1 && !ended { return }
        position = duration > 0 ? min(duration, seconds) : seconds
        completed = ended || (duration > 0 && position >= duration - min(3, duration * 0.05))
        playedAt = Date()
    }

    static func selecting(_ selected: NXClip, in clips: [NXClip]) -> [NXClip] {
        var next = selected
        if let old = clips.first(where: { $0.id == selected.id }) {
            next.position = old.position
            next.completed = old.completed
            if next.duration <= 0 { next.duration = old.duration }
            if next.poster.isEmpty { next.poster = old.poster }
            if next.qualityOptions == nil && next.stream == old.stream { next.qualityOptions = old.qualityOptions }
            if next.isGif == nil { next.isGif = old.isGif }
        }
        return [next] + Array(clips.filter { $0.id != next.id }.prefix(19))
    }
}

struct NXPlaybackMark: Equatable {
    let owner: UUID
    let session: UUID
    let itemID: UUID
    let clipID: String
    let source: String
}

struct HistoryCardMeta: Equatable {
    var authorName: String = ""
    var authorHandle: String = ""
    var authorAvatarURL: String = ""
    var mediaThumbURLs: [String] = []
    var isVideo: Bool = false
    var isGif: Bool = false
    var videoDurationSeconds: Int = 0
    var videoStreamURL: String = ""
    var retweetBy: String = ""
    var selection: NXClip? = nil
}

struct HistoryItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var url: String
    var title: String
    var subtitle: String = ""
    var kind: HistoryItemKind = .tweet
    var visitedAt: Date = Date()
    var authorName: String = ""
    var authorHandle: String = ""
    var authorAvatarURL: String = ""
    var mediaThumbURLs: [String] = []
    var isVideo: Bool = false
    var isGif: Bool = false
    var videoDurationSeconds: Int = 0
    var videoStreamURL: String = ""
    var retweetBy: String = ""

    var clips: [NXClip]? = nil

    var attachedPhotos: [String]? = nil

    // The caller matches by post ID. Retain the live row's identity, timestamps and playback marks.
    mutating func fillMissingDetails(from prior: HistoryItem) {
        if (title.isEmpty || title == url) && !prior.title.isEmpty { title = prior.title }
        if authorName.isEmpty { authorName = prior.authorName }
        if authorHandle.isEmpty { authorHandle = prior.authorHandle }
        if authorAvatarURL.isEmpty { authorAvatarURL = prior.authorAvatarURL }
        if subtitle.isEmpty { subtitle = prior.subtitle }
        if retweetBy.isEmpty { retweetBy = prior.retweetBy }
        if mediaThumbURLs.isEmpty { mediaThumbURLs = prior.mediaThumbURLs }
        if attachedPhotos == nil { attachedPhotos = prior.attachedPhotos }
        if videoStreamURL.isEmpty { videoStreamURL = prior.videoStreamURL }
        if videoDurationSeconds == 0 { videoDurationSeconds = prior.videoDurationSeconds }
        isVideo = isVideo || prior.isVideo
        isGif = isGif || prior.isGif
    }

    static func isPhoto(_ raw: String) -> Bool {
        guard raw.utf8.count <= 2048, let url = URL(string: raw), url.scheme == "https",
              url.host == "pbs.twimg.com", url.path.hasPrefix("/media/"),
              url.user == nil, url.password == nil, url.fragment == nil, url.port == nil,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return (parts.queryItems ?? []).allSatisfy { item in
            guard ["name", "format"].contains(item.name), let value = item.value, value.utf8.count <= 24 else { return false }
            return value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "x" }
        }
    }

    func photosForLibrary() -> [String] {
        var result = [String]()
        for raw in (attachedPhotos ?? []) + mediaThumbURLs where Self.isPhoto(raw) && !result.contains(raw) {
            result.append(raw)
            if result.count == 20 { break }
        }
        return result
    }

    mutating func mergeClips(_ old: [NXClip]?, selection: NXClip?) {
        clips = selection.map { NXClip.selecting($0, in: old ?? []) } ?? old
        guard let clip = clips?.first else { return }
        let photos = photosForLibrary().filter { $0 != clip.poster }
        attachedPhotos = photos.isEmpty ? nil : photos
        videoStreamURL = clip.stream
        mediaThumbURLs = clip.poster.isEmpty ? [] : [clip.poster]
        videoDurationSeconds = Int(min(604800, max(0, clip.duration)))
        let lowerStream = clip.stream.lowercased()
        let explicitNonGifVideo = clip.isGif == false
            || lowerStream.contains("/ext_tw_video/")
            || lowerStream.contains("/amplify_video/")
        let preservedGif = clip.isAnimatedGif || (isGif && !explicitNonGifVideo)
        isGif = preservedGif
        isVideo = !preservedGif
        kind = preservedGif ? (kind == .video ? .tweet : kind) : .video
    }

    var displayAuthorName: String {
        if !authorName.isEmpty { return authorName }
        if !authorHandle.isEmpty { return "@\(authorHandle)" }
        return title
    }

    var formattedVideoDuration: String? {
        guard videoDurationSeconds > 0 else { return nil }
        let m = videoDurationSeconds / 60
        let s = videoDurationSeconds % 60
        return String(format: "%d:%02d", m, s)
    }

    init(
        id: UUID = UUID(),
        url: String,
        title: String,
        subtitle: String = "",
        kind: HistoryItemKind = .tweet,
        visitedAt: Date = Date(),
        authorName: String = "",
        authorHandle: String = "",
        authorAvatarURL: String = "",
        mediaThumbURLs: [String] = [],
        isVideo: Bool = false,
        isGif: Bool = false,
        videoDurationSeconds: Int = 0,
        videoStreamURL: String = "",
        retweetBy: String = ""
    ) {
        self.id = id
        self.url = url
        self.title = title
        self.subtitle = subtitle
        self.kind = kind
        self.visitedAt = visitedAt
        self.authorName = authorName
        self.authorHandle = authorHandle
        self.authorAvatarURL = authorAvatarURL
        self.mediaThumbURLs = mediaThumbURLs
        self.isVideo = isVideo
        self.isGif = isGif
        self.videoDurationSeconds = videoDurationSeconds
        self.videoStreamURL = videoStreamURL
        self.retweetBy = retweetBy
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        url = try c.decode(String.self, forKey: .url)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? url
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        if let decodedKind = try? c.decodeIfPresent(HistoryItemKind.self, forKey: .kind) {
            kind = decodedKind
        } else if url.contains("/status/") {
            kind = .tweet
        } else if url.contains("x.com/") || url.contains("twitter.com/") {
            kind = .profile
        } else {
            kind = .external
        }
        visitedAt = try c.decodeIfPresent(Date.self, forKey: .visitedAt) ?? Date()
        authorName = try c.decodeIfPresent(String.self, forKey: .authorName) ?? ""
        authorHandle = try c.decodeIfPresent(String.self, forKey: .authorHandle) ?? ""
        authorAvatarURL = try c.decodeIfPresent(String.self, forKey: .authorAvatarURL) ?? ""
        mediaThumbURLs = try c.decodeIfPresent([String].self, forKey: .mediaThumbURLs) ?? []
        isVideo = try c.decodeIfPresent(Bool.self, forKey: .isVideo) ?? false
        isGif = try c.decodeIfPresent(Bool.self, forKey: .isGif) ?? false
        videoDurationSeconds = try c.decodeIfPresent(Int.self, forKey: .videoDurationSeconds) ?? 0
        videoStreamURL = try c.decodeIfPresent(String.self, forKey: .videoStreamURL) ?? ""
        attachedPhotos = try? c.decode([String].self, forKey: .attachedPhotos)
        clips = try? c.decode([NXClip].self, forKey: .clips)
        retweetBy = try c.decodeIfPresent(String.self, forKey: .retweetBy) ?? ""
    }
}

struct AccountProfile: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var isDefault: Bool = false
}

struct BrowsingEnhancements: Codable, Equatable {
    var hidePromotedTweets: Bool = true
    var hideUpsellBanners: Bool = true
    var useNativeVideoPlayer: Bool = true
    var videoQuality: VideoQualityPreference = .high
    var videoSuperResolution: VideoSuperResolutionMode = .off
    var videoSuperResolutionStrength: VideoSuperResolutionStrength = .balanced
    var videoSuperResolutionAutoBypassHD: Bool = true
    var enableVideoPrewarm: Bool = true
    var resumeTimelineVideoProgress: Bool = true
    var autoHidePlayerControls: Bool = true
    var showLiveVideoResolution: Bool = true
    var blockVideoCardRedirects: Bool = true
    var openExternalLinksInShieldBrowser: Bool = true
    var autoOpenSniffedExternalVideo: Bool = false
    var enableNetworkAdBlocker: Bool = true
    var rewriteYouTubeToNoCookie: Bool = true
    var inlineTranslation: Bool = true
    var useNativeImageViewer: Bool = true
    var preferFollowingTab: Bool = false
    var hideGrokButtons: Bool = false
    var hideViewCounts: Bool = false
    var autoHideBottomBar: Bool = true
    var fontScale: Double = 1.0
    var lineSpacing: Double = 1.45
    var lastPlaybackRate: Float = 1.0
    var themeAccent: AppThemeAccent = .blue
    var colorSchemePreference: AppColorSchemePreference = .system
    var navigationStyle: NavigationChromeStyle = .nativeTabBar
    var customTabBarItems: [XTabRoute] = XTabRoute.defaultBarItems
    var showTabBarLabels: Bool = true
    var enableClipboardDetection: Bool = true
    var recordBrowsingHistory: Bool = true
    var recordHomeSnapshots: Bool = true
    var preferForegroundTransfer: Bool = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hidePromotedTweets = try c.decodeIfPresent(Bool.self, forKey: .hidePromotedTweets) ?? true
        hideUpsellBanners = try c.decodeIfPresent(Bool.self, forKey: .hideUpsellBanners) ?? true
        useNativeVideoPlayer = try c.decodeIfPresent(Bool.self, forKey: .useNativeVideoPlayer) ?? true
        videoQuality = (try? c.decodeIfPresent(VideoQualityPreference.self, forKey: .videoQuality)) ?? .high
        videoSuperResolution = (try? c.decodeIfPresent(VideoSuperResolutionMode.self, forKey: .videoSuperResolution)) ?? .off
        videoSuperResolutionStrength = (try? c.decodeIfPresent(VideoSuperResolutionStrength.self, forKey: .videoSuperResolutionStrength)) ?? .balanced
        videoSuperResolutionAutoBypassHD = try c.decodeIfPresent(Bool.self, forKey: .videoSuperResolutionAutoBypassHD) ?? true
        enableVideoPrewarm = try c.decodeIfPresent(Bool.self, forKey: .enableVideoPrewarm) ?? true
        resumeTimelineVideoProgress = try c.decodeIfPresent(Bool.self, forKey: .resumeTimelineVideoProgress) ?? true
        autoHidePlayerControls = try c.decodeIfPresent(Bool.self, forKey: .autoHidePlayerControls) ?? true
        showLiveVideoResolution = try c.decodeIfPresent(Bool.self, forKey: .showLiveVideoResolution) ?? true
        blockVideoCardRedirects = try c.decodeIfPresent(Bool.self, forKey: .blockVideoCardRedirects) ?? true
        openExternalLinksInShieldBrowser = try c.decodeIfPresent(Bool.self, forKey: .openExternalLinksInShieldBrowser) ?? true
        autoOpenSniffedExternalVideo = try c.decodeIfPresent(Bool.self, forKey: .autoOpenSniffedExternalVideo) ?? false
        enableNetworkAdBlocker = try c.decodeIfPresent(Bool.self, forKey: .enableNetworkAdBlocker) ?? true
        rewriteYouTubeToNoCookie = try c.decodeIfPresent(Bool.self, forKey: .rewriteYouTubeToNoCookie) ?? true
        inlineTranslation = try c.decodeIfPresent(Bool.self, forKey: .inlineTranslation) ?? true
        useNativeImageViewer = try c.decodeIfPresent(Bool.self, forKey: .useNativeImageViewer) ?? true
        preferFollowingTab = try c.decodeIfPresent(Bool.self, forKey: .preferFollowingTab) ?? false
        hideGrokButtons = try c.decodeIfPresent(Bool.self, forKey: .hideGrokButtons) ?? false
        hideViewCounts = try c.decodeIfPresent(Bool.self, forKey: .hideViewCounts) ?? false
        autoHideBottomBar = try c.decodeIfPresent(Bool.self, forKey: .autoHideBottomBar) ?? true
        fontScale = try c.decodeIfPresent(Double.self, forKey: .fontScale) ?? 1.0
        lineSpacing = try c.decodeIfPresent(Double.self, forKey: .lineSpacing) ?? 1.45
        lastPlaybackRate = try c.decodeIfPresent(Float.self, forKey: .lastPlaybackRate) ?? 1.0
        themeAccent = try c.decodeIfPresent(AppThemeAccent.self, forKey: .themeAccent) ?? .blue
        colorSchemePreference = try c.decodeIfPresent(AppColorSchemePreference.self, forKey: .colorSchemePreference) ?? .system
        navigationStyle = try c.decodeIfPresent(NavigationChromeStyle.self, forKey: .navigationStyle) ?? .nativeTabBar
        if let decodedTabs = try? c.decodeIfPresent([XTabRoute].self, forKey: .customTabBarItems),
           !decodedTabs.isEmpty {
            var unique: [XTabRoute] = []
            for tab in decodedTabs where !unique.contains(tab) {
                unique.append(tab)
            }
            customTabBarItems = Array(unique.prefix(5))
        } else {
            customTabBarItems = XTabRoute.defaultBarItems
        }
        showTabBarLabels = try c.decodeIfPresent(Bool.self, forKey: .showTabBarLabels) ?? true
        enableClipboardDetection = try c.decodeIfPresent(Bool.self, forKey: .enableClipboardDetection) ?? true
        recordBrowsingHistory = try c.decodeIfPresent(Bool.self, forKey: .recordBrowsingHistory) ?? true
        recordHomeSnapshots = try c.decodeIfPresent(Bool.self, forKey: .recordHomeSnapshots) ?? true
        preferForegroundTransfer = try c.decodeIfPresent(Bool.self, forKey: .preferForegroundTransfer) ?? false
    }
}

struct VideoPlaybackRequest: Identifiable, Equatable {
    let id = UUID()
    let tapUptime: TimeInterval?
    let playbackTrace: NXDiagnostics.Trace?
    let url: URL
    let fallbackURLs: [URL]
    let qualityOptions: [VideoQualityOption]
    let downloadURL: URL?
    let startTime: Double
    let mark: NXPlaybackMark?
    let referer: String?
    let title: String
    let userAgent: String?
    let cookieHeader: String?
    let mediaCredentials: MediaRequestCredentials?

    init(
        url: URL,
        tapUptime: TimeInterval? = nil,
        playbackTrace: NXDiagnostics.Trace? = nil,
        fallbackURLs: [URL] = [],
        qualityOptions: [VideoQualityOption] = [],
        downloadURL: URL? = nil,
        startTime: Double = 0,
        mark: NXPlaybackMark? = nil,
        referer: String?,
        title: String,
        userAgent: String?,
        cookieHeader: String?,
        mediaCredentials: MediaRequestCredentials? = nil
    ) {
        self.url = url
        self.tapUptime = tapUptime
        self.playbackTrace = playbackTrace
        self.fallbackURLs = fallbackURLs
        self.qualityOptions = qualityOptions
        self.downloadURL = downloadURL
        self.startTime = startTime
        self.mark = mark
        self.referer = referer
        self.title = title
        self.userAgent = userAgent
        self.cookieHeader = cookieHeader
        self.mediaCredentials = mediaCredentials
    }
}

struct ExternalBrowserRequest: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let title: String
}

struct TranslationRequest: Identifiable, Equatable {
    let id = UUID()
    let originalText: String
}

struct ToastMessage: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let systemImage: String
    let isError: Bool
}

struct DriveTransferState: Equatable {
    let recordID: UUID?
    let stageLabel: String
    let progress: Double
    let bytesSummary: String?
    let itemSummary: String?

    init(
        recordID: UUID? = nil,
        stageLabel: String,
        progress: Double,
        bytesSummary: String? = nil,
        itemSummary: String? = nil
    ) {
        self.recordID = recordID
        self.stageLabel = stageLabel
        self.progress = progress
        self.bytesSummary = bytesSummary
        self.itemSummary = itemSummary
    }
}

enum TransferDestination: String, CaseIterable, Codable, Identifiable {
    case googleDrive = "Google Drive"
    case photoLibrary = "系统相册"

    var id: String { rawValue }

    var actionTitle: String {
        switch self {
        case .photoLibrary: return "下载到系统相册"
        case .googleDrive: return "上传到 Google Drive"
        }
    }

    var systemImage: String {
        switch self {
        case .googleDrive: return "icloud.and.arrow.up.fill"
        case .photoLibrary: return "photo.on.rectangle.angled"
        }
    }
}

/// The requested transfer quality is independent of the player's adaptive stream.
enum VideoSaveQuality: Codable, Hashable {
    case fixed(Int)
    case hls
    case original
    case automatic

    var label: String {
        switch self {
        case .fixed(let edge): return "\(edge)p"
        case .hls: return "HLS 自动"
        case .original: return "原始文件"
        case .automatic: return "自动选择"
        }
    }
}

enum TransferStatus: String, CaseIterable, Codable, Identifiable {
    case downloading = "下载中"
    case uploading = "上传中"
    case saving = "写入中"
    case completed = "已完成"
    case skippedDuplicate = "已存在"
    case cancelled = "已取消"
    case failed = "失败"

    var id: String { rawValue }

    var isActive: Bool {
        self == .downloading || self == .uploading || self == .saving
    }
}

enum TransferWait: String, Codable { case download, upload }

enum TransferIssue: String, Codable {
    case photosUnknown, driveUnknown, downloadUnknown, duplicateUnknown

    static func legacy(_ label: String) -> Self? {
        switch label {
        case "相册结果未确认": return .photosUnknown
        case "云盘结果未确认": return .driveUnknown
        case "下载结果未确认": return .downloadUnknown
        case "同名待核对": return .duplicateUnknown
        default: return nil
        }
    }
}

struct TransferRecord: Identifiable, Codable, Equatable {
    var ownerID: UUID? = nil
    var remoteFileID: String? = nil
    var id: UUID = UUID()
    var destination: TransferDestination
    var title: String
    var fileName: String
    var sourceURL: String
    var selectedQuality: VideoSaveQuality? = nil
    var fallbackURLs: [String] = []
    var referer: String?
    var targetFolder: String = ""
    var status: TransferStatus = .downloading
    var stageLabel: String = "准备下载"
    var waiting: TransferWait? = nil
    var issue: TransferIssue? = nil
    var progress: Double = 0
    var bytesTransferred: Int64 = 0
    var totalBytes: Int64 = 0
    var errorMessage: String?
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    var transferSummary: String {
        "\(destination.actionTitle) · \(selectedQuality?.label ?? "画质未记录")"
    }

    var progressLabel: String {
        if waiting != nil { return "排队中" }
        if status == .saving { return "写入中" }
        if stageLabel == "核对云盘文件" { return "核对中" }
        if bytesTransferred > 0 && totalBytes <= 0 { return "总量未知" }
        if progress > 0 && progress < 0.995 { return "\(Int(progress * 100))%" }
        if progress >= 0.995 { return "确认中" }
        return "等待数据"
    }

    var formattedBytesProgress: String? {
        if totalBytes > 0 {
            let done = ByteCountFormatter.string(fromByteCount: max(0, bytesTransferred), countStyle: .file)
            let total = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
            return "\(done) / \(total)"
        }
        if bytesTransferred > 0 {
            return ByteCountFormatter.string(fromByteCount: bytesTransferred, countStyle: .file)
        }
        return nil
    }
}
