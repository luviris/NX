import Foundation

/// Index only static labels and synonyms. No account or browsing data enters search.
enum NXSetting: String, CaseIterable, Identifiable {
    case accounts = "账号管理"
    case reading = "首页与阅读"
    case playback = "播放与手势"
    case translation = "翻译服务"
    case filters = "内容过滤"
    case transfers = "下载与传输"
    case drive = "Google Drive"
    case records = "历史与快照"
    case appearance = "外观与排版"
    case navigation = "底栏与导航"
    case links = "外链与剪贴板"
    case proxy = "网络代理"
    case maintenance = "维护与关于"

    case feed = "首页筛选与作者静音"
    case position = "阅读位置"
    case shortcut = "正文快捷键"
    case quality = "画质与视频预热"
    case gestures = "播放进度与手势"
    case resolution = "实时分辨率与顶部栏"
    case superResolution = "超分与锐化"
    case viewer = "原生视频与图片浏览器"
    case translateTo = "目标语言与内嵌翻译"
    case autoTranslation = "首页自动翻译"
    case explore = "发现页中文标题"
    case test = "翻译连接测试"
    case rules = "关键词与正则屏蔽"
    case history = "浏览历史"
    case snapshots = "首页快照"
    case recording = "自动记录历史与快照"
    case typography = "推文字号与行距"
    case style = "阅读外观"
    case files = "导入与导出外观"
    case clipboard = "剪贴板链接提示"
    case cache = "清理网页与图片缓存"
    case diagnostics = "诊断日志"
    case performance = "本机性能测量"

    var id: Self { self }

    struct Group: Identifiable {
        let id: String
        let items: [NXSetting]
    }

    static let groups = [
        Group(id: "常用", items: [.reading, .playback, .translation, .filters]),
        Group(id: "记录与下载", items: [.transfers, .drive, .records]),
        Group(id: "个性化", items: [.appearance, .navigation]),
        Group(id: "更多", items: [.links, .proxy, .maintenance])
    ]

    var parent: Self? {
        switch self {
        case .feed, .position, .shortcut: return .reading
        case .quality, .gestures, .resolution, .superResolution, .viewer: return .playback
        case .translateTo, .autoTranslation, .explore, .test: return .translation
        case .rules: return .filters
        case .history, .snapshots, .recording: return .records
        case .typography, .style, .files: return .appearance
        case .clipboard: return .links
        case .cache, .diagnostics, .performance: return .maintenance
        default: return nil
        }
    }

    /// Subpages open directly. Inline matches scroll within their owning form.
    var page: Self {
        switch self {
        case .history, .snapshots, .files, .diagnostics, .performance: return self
        default: return parent ?? self
        }
    }

    private var synonyms: String {
        switch self {
        case .accounts: return "账号容器 帐号 账户 添加 切换 登录 多账号 accounts multi account switch sign in"
        case .reading: return "正在关注 默认首页 iPad 侧栏 稍后看 home reading following timeline watch later"
        case .feed: return "语言 正文 视频 仅媒体 屏蔽作者 过滤 原创 feed filter mute language media video"
        case .position: return "分栏 记住位置 reading position restore"
        case .shortcut: return "复制链接 快捷操作 稍后看 shortcuts keyboard"
        case .playback: return "播放器 视频 媒体播放 看图 playback video player media"
        case .quality: return "分辨率 清晰度 省流 高清 HLS MP4 预加载 预缓冲 quality resolution bitrate prewarm"
        case .resolution: return "工具栏 隐藏 顶栏 显示分辨率 HLS toolbar auto hide resolution"
        case .gestures: return "双击 快进 后退 横滑 缩放 亮度 单段循环 续播 跳转 gestures seek brightness loop resume"
        case .viewer: return "视频播放器 大图 网页媒体接管 时间轴进度 native player image viewer"
        case .superResolution: return "Metal SR FSR Anime4K 省电 高清增强 super resolution sharpen bypass"
        case .translation: return "微软必应翻译 必应 Bing Edge Microsoft 谷歌翻译 GoogleTranslate 翻译服务商 模型 APIKey 密钥 AI 提示词 translation translate provider prompt"
        case .test: return "测试连接 test connection"
        case .autoTranslation: return "自动翻译 每日上限 次数 额度 原文语言 auto translate daily quota"
        case .translateTo: return "翻译语言 弹窗翻译 target language inline translation"
        case .explore: return "中文分类 标题翻译 趋势 新闻 体育 娱乐 explore titles trends"
        case .filters: return "内容净化 屏蔽 去广告 推广 隐藏 Grok 弹窗 阅读量 content filter ad block promoted views"
        case .rules: return "屏蔽规则 正文匹配 黑名单 正则表达式 mute rules keywords regex"
        case .transfers: return "下载与传输记录 保存 相册 上传 进度 重试 队列 前台直传 侧载 无法创建文件 后台下载 downloads transfers photos upload queue sideload"
        case .drive: return "GoogleDrive 谷歌云盘 网盘 绑定 文件夹 云端 ClientID 前台直传 侧载 无法创建文件 google drive oauth folder"
        case .records: return "历史与隐私 管理记录 旧记录 未归属 history snapshots privacy records"
        case .history: return "浏览记录 足迹 browsing history"
        case .snapshots: return "首页存档 刷新前 home snapshots"
        case .recording: return "自动保存首页快照 自动记录浏览历史 暂停 隐私 auto record history snapshots"
        case .appearance: return "主题 颜色 强调色 深色 浅色 暗黑 夜间 外观模式 appearance theme dark light accent"
        case .typography: return "字体 大小 字体大小 缩放 font size line spacing typography"
        case .style: return "间距 纯黑 衬线 媒体圆角 紧凑 隐藏互动数字 surface oled serif density zen"
        case .files: return "外观导入导出 底栏备份 恢复 JSON import export theme backup"
        case .navigation: return "底部 标签 TabBar 悬浮胶囊 精简栏 排序 自动收起 navigation tab bar dock"
        case .links: return "外链防跳 防跳转 浏览器 YouTube 视频卡片 external links shield browser"
        case .clipboard: return "剪切板 剪贴板有网页链接 粘贴 复制网址 clipboard paste link"
        case .proxy: return "内置网络代理 直连 HTTP HTTPS SOCKS5 服务器 端口 proxy network"
        case .cache: return "清缓存 清除缓存 清理缓存 存储 空间 数据管理 cache storage clear"
        case .diagnostics: return "导出日志 日志导出 错误 报错 反馈 排查 log JSON diagnostics logs export"
        case .performance: return "耗时 首帧 卡顿 性能测量 性能报告 导出性能 内存峰值 回位 P50 P95 performance timing metrics"
        case .maintenance: return "版本 构建号 NX 开源协议 MIT GitHub 仓库 maintenance about version license"
        }
    }

    var isWebOnly: Bool {
        self == .shortcut || self == .viewer || self == .explore
    }

    static func search(_ query: String, readerMode: Bool = false) -> [Self] {
        func normalized(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .filter { !$0.isWhitespace }
        }
        let term = normalized(query)
        guard !term.isEmpty else { return [] }
        let queryWords = query.split(whereSeparator: \.isWhitespace).map { normalized(String($0)) }.filter { !$0.isEmpty }
        var titles = [Self](), aliases = [Self]()
        for item in allCases where !readerMode || !item.isWebOnly {
            let rawTitle = normalized(item.rawValue)
            let locTitle = normalized(nxL(item.rawValue))
            let synTokens = item.synonyms.split(separator: " ").map { normalized(String($0)) }
            if rawTitle.contains(term) || locTitle.contains(term) {
                titles.append(item)
            } else if synTokens.contains(where: { $0.contains(term) }) {
                aliases.append(item)
            } else if queryWords.count > 1,
                      queryWords.allSatisfy({ word in
                          rawTitle.contains(word) || locTitle.contains(word) || synTokens.contains(where: { $0.contains(word) })
                      }) {
                aliases.append(item)
            }
        }
        return titles + aliases
    }
}
