import Foundation
import Combine

/// All event fields are closed enums, numbers or timestamps. Never accept free-form
/// text, URL strings, NSError descriptions/userInfo or request/response bodies.
@MainActor
final class NXDiagnostics: ObservableObject {
    static let shared = NXDiagnostics(defaults: .standard, asyncPersistence: true)
    static let limit = 240
    private static let offKey = "nx.diagnostics.disabled"
    private static let persistKey = "nx.diagnostics.persist"
    private let defaults: UserDefaults?
    private let storageURL: URL?
    private let asyncPersistence: Bool
    private let ioQueue = DispatchQueue(label: "org.nx.diagnostics.io", qos: .utility)
    private var pendingWrite: DispatchWorkItem?
    private var generation = 0
    private var counter = 0
    // Supplied by the existing NWPathMonitor. Nil until its first update.
    @Published var network: VideoNetworkPolicy?
    @Published private(set) var events: [Event] = []
    @Published private(set) var discarded = 0
    @Published var enabled: Bool {
        didSet {
            defaults?.set(!enabled, forKey: Self.offKey)
            if !enabled { clear() }
        }
    }
    @Published var persistAcrossLaunches: Bool {
        didSet {
            defaults?.set(persistAcrossLaunches, forKey: Self.persistKey)
            if persistAcrossLaunches {
                savePersistedEvents()
            } else {
                removePersistedEvents()
            }
        }
    }

    init(defaults: UserDefaults? = nil, storageURL: URL? = nil, asyncPersistence: Bool = false) {
        self.defaults = defaults
        self.storageURL = storageURL ?? (defaults != nil ? Self.defaultStorageURL() : nil)
        self.asyncPersistence = asyncPersistence
        let isEnabled = defaults?.bool(forKey: Self.offKey) != true
        let shouldPersist = defaults?.bool(forKey: Self.persistKey) == true
        self.enabled = isEnabled
        self.persistAcrossLaunches = shouldPersist
        if isEnabled && shouldPersist {
            loadPersistedEvents()
        }
    }

    private struct PersistedStore: Codable {
        var version: Int = 1
        var events: [Event]
        var discarded: Int
    }

    private static func defaultStorageURL() -> URL? {
        let fm = FileManager.default
        guard let base = try? fm.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        ) else { return nil }
        let dir = base.appendingPathComponent("NXDiagnostics", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var dirURL = dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dirURL.setResourceValues(values)
        return dir.appendingPathComponent("events-v1.json")
    }

    private func loadPersistedEvents() {
        guard let url = storageURL, let data = try? Data(contentsOf: url) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(PersistedStore.self, from: data),
              decoded.version == 1 else { return }
        let capped = Array(decoded.events.suffix(Self.limit))
        events = capped
        discarded = max(0, decoded.discarded)
        counter = capped.map(\.operation).max() ?? 0
    }

    func flushPersistedEvents() {
        pendingWrite?.cancel()
        pendingWrite = nil
        guard enabled && persistAcrossLaunches, let url = storageURL else { return }
        let snapshot = PersistedStore(version: 1, events: Array(events.suffix(Self.limit)), discarded: discarded)
        ioQueue.sync {
            Self.writePayload(snapshot, to: url)
        }
    }

    fileprivate func savePersistedEvents(immediate: Bool = false) {
        guard enabled && persistAcrossLaunches, let url = storageURL else { return }
        if events.isEmpty {
            removePersistedEvents()
            return
        }
        let payload = PersistedStore(version: 1, events: Array(events.suffix(Self.limit)), discarded: discarded)
        if asyncPersistence && !immediate {
            pendingWrite?.cancel()
            let work = DispatchWorkItem {
                Self.writePayload(payload, to: url)
            }
            pendingWrite = work
            ioQueue.asyncAfter(deadline: .now() + 0.25, execute: work)
        } else if asyncPersistence {
            pendingWrite?.cancel()
            pendingWrite = nil
            ioQueue.async {
                Self.writePayload(payload, to: url)
            }
        } else {
            Self.writePayload(payload, to: url)
        }
    }

    nonisolated private static func writePayload(_ payload: PersistedStore, to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(payload) else { return }
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var fileURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? fileURL.setResourceValues(values)
    }

    private func removePersistedEvents() {
        pendingWrite?.cancel()
        pendingWrite = nil
        guard let url = storageURL else { return }
        if asyncPersistence {
            ioQueue.async { try? FileManager.default.removeItem(at: url) }
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    enum Area: String, Codable {
        case web = "网页", video = "播放", translation = "翻译", photos = "相册", drive = "云盘"
        case settings = "设置", reader = "原生阅读"
    }

    enum Step: String, Codable {
        case home = "首页", post = "帖子", explore = "发现", languages = "语言设置"
        case profile = "个人资料设置", archive = "数据存档", verification = "待身份验证"
        case documentLoaded = "文档加载结束", content = "目标内容可用", emptyList = "正常空列表"
        case pageError = "页面显示错误", offline = "网络离线", online = "网络恢复", draft = "保护未完成输入"
        case positionLost = "未找到原阅读位置", positionRestored = "已恢复阅读位置"
        case replacement = "原文含替换字符", invalidText = "文本编码异常"
        case preferences = "X 设置", page = "其他页面", navigation = "导航", commit = "收到页面"
        case script = "页面增强脚本未就绪", service = "网页接口返回错误"
        case webAPI = "网页数据请求", webDecode = "页面数据解析", webRequest = "主文档请求"
        case timeout = "等待超时", empty = "空白页面", splash = "启动页滞留", stale = "页面未切换"
        case processExit = "网页进程终止", reload = "重新载入", blocked = "自动恢复受限"
        case missingMetadata = "尚未收到视频信息", multipleClips = "多个片段未能定位"
        case mediaConflict = "封面与视频源不一致", noStream = "未找到可播放的完整视频流"
        case lookup = "匹配视频", noMedia = "未找到匹配视频", inline = "可切回网页播放"
        case hls = "HLS", direct = "直链", firstFrame = "首帧就绪", stalled = "播放卡顿"
        case switchSource = "切换播放源", quality = "手动画质切换", player = "播放器加载"
        case bing = "微软必应翻译", google = "谷歌翻译", cloud = "谷歌云翻译", model = "模型翻译", summary = "摘要"
        case missingKey = "缺少服务密钥", invalidEndpoint = "服务地址无效", translationOnly = "当前服务不支持摘要"
        case incomplete = "响应中途结束", invalidPort = "代理端口无效"
        case test = "连接测试", config = "服务配置", translate = "翻译请求", rateLimit = "请求限流"
        case cooldown = "等待限流解除", response = "响应格式异常", redirect = "服务重定向"
        case images = "保存原图", missingFile = "暂存文件不可用", staging = "准备本地文件"
        case queue = "排队", download = "下载", playlist = "收到播放列表", invalidMedia = "无效媒体"
        case export = "HLS 导出", authorization = "授权", folder = "核对云盘目标"
        case save = "写入相册", upload = "上传", duplicate = "核对同名文件", unknown = "结果未确认"
        case recovery = "恢复任务", retry = "重试", cancel = "取消", stop = "停止重试", complete = "完成"
        case proxy = "应用代理", cache = "清理缓存", importStyle = "导入外观", exportStyle = "导出外观"
        case readerFeed = "原生时间线", readerDetail = "原生帖子详情", readerSearch = "原生搜索"
        case readerBrowse = "原生栏目", readerBootstrap = "接口注册表", readerTransaction = "请求签名"
        case readerAuth = "登录会话", cacheHit = "命中本地缓存", schemaRetry = "参数自愈重试"
    }

    enum Level: String, Codable {
        case info = "信息", warning = "警告", failure = "错误", success = "成功"
    }

    struct ErrorCode: Codable, Equatable {
        let domain: String
        let code: Int

        init(_ error: NSError) {
            switch error.domain {
            case NSURLErrorDomain, NSCocoaErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain,
                 "AVFoundationErrorDomain", "CoreMediaErrorDomain", "WebKitErrorDomain", "WKErrorDomain",
                 "PHPhotosErrorDomain", "NSPhotoLibraryErrorDomain", "kCFErrorDomainCFNetwork":
                domain = error.domain
            default: domain = "Other"
            }
            code = error.code
        }

        static func chain(_ error: Error?) -> [Self] {
            var result = [Self]()
            var current = error as NSError?
            while let next = current, result.count < 4 {
                result.append(Self(next))
                current = next.userInfo[NSUnderlyingErrorKey] as? NSError
            }
            return result
        }
    }

    struct Event: Codable {
        let time: Date
        let operation: Int
        let elapsedMs: Int
        let beginsOperation: Bool
        let area: Area
        let step: Step
        let level: Level
        let http: Int?
        let serviceCode: Int?
        let retryAfterSeconds: Int?
        let errors: [ErrorCode]
        let quality: VideoSaveQuality?
        let networkAtIssue: VideoNetworkPolicy?
        fileprivate(set) var hint: String?
        var isIssue: Bool { level == .warning || level == .failure }

        fileprivate func diagnosticHint() -> String? {
            guard isIssue else { return nil }
            switch http {
            case 401: return "服务未接受当前登录或授权。"
            case 403: return "服务拒绝访问。请核对权限和访问条件。"
            case 404: return "服务未找到请求的资源。"
            case 422: return "接口参数与上游要求不一致，已尝试自动适配。"
            case 429: return "服务限制了请求频率，请稍后重试。"
            case let status? where status >= 500: return "服务端返回异常。"
            default: break
            }
            for error in errors where error.domain == NSURLErrorDomain {
                switch error.code {
                case NSURLErrorTimedOut: return "等待网络响应超时。"
                case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return "无法解析服务器地址。"
                case NSURLErrorNotConnectedToInternet: return "设备当前无法联网。"
                case NSURLErrorNetworkConnectionLost: return "网络连接中途断开。"
                case NSURLErrorCannotConnectToHost: return "无法连接到服务器。"
                case NSURLErrorSecureConnectionFailed: return "安全连接建立失败。"
                case NSURLErrorCannotCreateFile: return "系统后台下载无法创建临时文件。"
                default: break
                }
            }
            switch step {
            case .pageError: return "网页返回了错误界面，未检测到目标内容。"
            case .draft: return "检测到未完成的输入，已暂停自动重载。"
            case .offline: return "网络中断，恢复后请检查页面再重试。"
            case .positionLost: return "原卡片未在等待时间内出现，已保留当前位置。"
            case .replacement: return "读取的原文已包含替换字符，未改写内容。"
            case .invalidText: return "文本包含不完整的 UTF-16 字符，需核对来源。"
            case .unknown: return "请先核对保存目标，再决定是否重试。"
            case .script: return "网页已载入，但 NX 的页面增强脚本没有完成初始化。"
            case .service: return "服务返回错误且没有有效数据，请结合网页提示核对。"
            case .webDecode: return "网页数据不是预期的 JSON 格式。"
            case .webAPI where http == nil: return "网页未获得可用的 HTTP 响应，具体原因待核实。"
            case .multipleClips, .mediaConflict: return "无法确认所选片段，已停止自动匹配。可在原帖选择对应片段。"
            case .missingMetadata: return "等待期间没有拿到可匹配的视频信息，可在原帖重新点播。"
            case .authorization where area == .photos: return "请检查系统设置中的照片添加权限。"
            case .cooldown: return "仍在等待限流解除，本次未再发送请求。"
            case .missingKey: return "请在翻译服务中核对当前服务商和地址的密钥。"
            case .invalidMedia: return "下载响应无法通过视频文件完整性检查。"
            case .readerAuth: return "需要登录 X 账号或完成安全验证后继续读取。"
            case .readerBootstrap: return "接口注册表刷新失败，请检查网络连接后重试。"
            case .schemaRetry: return "检测到上游接口字段变更，已自动补齐参数并重试。"
            default: return nil
            }
        }
    }

    struct Trace: Equatable {
        fileprivate let log: NXDiagnostics
        fileprivate let generation: Int
        let operation: Int
        let area: Area
        private final class State { var started = false }
        private let state = State()
        private let start = ProcessInfo.processInfo.systemUptime

        static func == (lhs: Trace, rhs: Trace) -> Bool {
            lhs.log === rhs.log && lhs.generation == rhs.generation && lhs.operation == rhs.operation
        }

        @MainActor var isCurrent: Bool { log.enabled && generation == log.generation }

        @MainActor func record(_ step: Step, _ level: Level = .info, http: Int? = nil, error: Error? = nil,
                    retryAfter: TimeInterval? = nil, quality: VideoSaveQuality? = nil, serviceCode: Int? = nil) {
            guard isCurrent else { return }
            let elapsed = max(0, ProcessInfo.processInfo.systemUptime - start)
            let delay = retryAfter.flatMap { $0.isFinite ? Int(ceil(min(86400, max(0, $0)))) : nil }
            var event = Event(time: Date(), operation: operation, elapsedMs: Int(elapsed * 1000),
                              beginsOperation: !state.started, area: area, step: step, level: level,
                              http: http.flatMap { (100...599).contains($0) ? $0 : nil },
                              serviceCode: serviceCode.flatMap { (1...9999).contains($0) ? $0 : nil },
                              retryAfterSeconds: delay, errors: ErrorCode.chain(error), quality: quality,
                              networkAtIssue: level == .failure || level == .warning ? log.network : nil)
            state.started = true
            event.hint = event.diagnosticHint()
            if log.events.count >= NXDiagnostics.limit {
                log.events.removeFirst()
                log.discarded += 1
            }
            log.events.append(event)
            log.savePersistedEvents(immediate: level == .failure)
        }
    }

    func start(_ area: Area) -> Trace {
        counter += 1
        return Trace(log: self, generation: enabled ? generation : -1, operation: counter, area: area)
    }

    func recordCompletedOperation(
        area: Area,
        entry: Step,
        terminal: Step,
        level: Level,
        elapsedMs: Int,
        http: Int? = nil,
        error: Error? = nil
    ) {
        guard enabled else { return }
        counter += 1
        let op = counter
        let now = Date()
        let clampedMs = max(0, min(600_000, elapsedMs))
        let startTime = now.addingTimeInterval(-Double(clampedMs) / 1000)

        func append(_ event: Event) {
            var copy = event
            copy.hint = copy.diagnosticHint()
            if events.count >= NXDiagnostics.limit {
                events.removeFirst()
                discarded += 1
            }
            events.append(copy)
        }

        if entry != terminal {
            append(Event(
                time: startTime, operation: op, elapsedMs: 0, beginsOperation: true,
                area: area, step: entry, level: .info, http: nil, serviceCode: nil,
                retryAfterSeconds: nil, errors: [], quality: nil, networkAtIssue: nil
            ))
            append(Event(
                time: now, operation: op, elapsedMs: clampedMs, beginsOperation: false,
                area: area, step: terminal, level: level,
                http: http.flatMap { (100...599).contains($0) ? $0 : nil },
                serviceCode: nil, retryAfterSeconds: nil, errors: ErrorCode.chain(error),
                quality: nil, networkAtIssue: level == .failure || level == .warning ? network : nil
            ))
        } else {
            append(Event(
                time: now, operation: op, elapsedMs: clampedMs, beginsOperation: true,
                area: area, step: entry, level: level,
                http: http.flatMap { (100...599).contains($0) ? $0 : nil },
                serviceCode: nil, retryAfterSeconds: nil, errors: ErrorCode.chain(error),
                quality: nil, networkAtIssue: level == .failure || level == .warning ? network : nil
            ))
        }
        savePersistedEvents()
    }

    func clear() {
        generation += 1
        events.removeAll()
        counter = 0
        discarded = 0
        removePersistedEvents()
    }

    static func pageStep(_ url: URL?) -> Step {
        guard let url, let host = url.host?.lowercased(), XWebUserAgent.siteHosts.contains(host) else { return .page }
        let path = url.path
        if path == "/" || path == "/home" { return .home }
        if path.contains("/status/") { return .post }
        if path.hasPrefix("/explore") { return .explore }
        if path == "/i/flow/setup_profile" { return .profile }
        if path == "/settings/download_your_data" || path == "/i/flow/verify_account_ownership" { return .archive }
        if path.hasPrefix("/i/flow/uls_") { return .languages }
        if path == "/settings" || path.hasPrefix("/settings/") { return path.contains("language") ? .languages : .preferences }
        return .page
    }

    var recentIssues: [Event] {
        var seen = Set<Int>()
        var recent = [Event]()
        for event in events.reversed() where event.isIssue && seen.insert(event.operation).inserted {
            recent.append(event)
            if recent.count == 5 { break }
        }
        return recent
    }

    func report(onlyIssues: Bool, operation: Int? = nil, context: NXDiagnosticReport.Context) -> NXDiagnosticReport {
        let selected: [Event]
        if let operation {
            selected = events.filter { $0.operation == operation }
        } else if onlyIssues {
            let ids = Set(events.filter(\.isIssue).map(\.operation))
            selected = events.filter { ids.contains($0.operation) }
        } else {
            selected = events
        }
        return NXDiagnosticReport(context: context, onlyIssues: onlyIssues, operation: operation,
                                  discarded: discarded, events: selected)
    }
}

private extension VideoNetworkPolicy {
    var networkSummary: String {
        if offline { return "离线" }
        let cost = expensive ? "按流量计费" : "未标记为按流量计费"
        return constrained ? cost + " · 低数据模式" : cost
    }
}

struct NXDiagnosticReport: Encodable {
    struct Context: Encodable {
        let version: String
        let build: String
        let systemVersion: String
        let proxyEnabled: Bool
        let lowPower: Bool
        let nativePlayback: Bool
        let network: VideoNetworkPolicy?
    }

    struct Summary: Encodable {
        enum Outcome: String, Encodable {
            case succeeded = "成功", failed = "失败", recovered = "已恢复", unconfirmed = "未确认"
            case cancelled = "已取消", verification = "待验证", empty = "列表为空"
        }
        let operation: Int
        let area: NXDiagnostics.Area
        let entry: NXDiagnostics.Step
        let failedStep: NXDiagnostics.Step?
        let elapsedMs: Int
        let http: Int?
        let serviceCode: Int?
        let errors: [NXDiagnostics.ErrorCode]
        let retries: Int
        let outcome: Outcome
        let incomplete: Bool

        init(_ group: [NXDiagnostics.Event]) {
            let first = group[0], last = group[group.count - 1]
            operation = first.operation
            area = first.area
            entry = first.step
            elapsedMs = last.elapsedMs
            incomplete = !first.beginsOperation
            let issue = group.last(where: { $0.isIssue && ($0.http != nil || $0.serviceCode != nil || !$0.errors.isEmpty) })
                ?? group.last(where: \.isIssue)
            failedStep = issue?.step
            http = issue?.http
            serviceCode = issue?.serviceCode
            errors = issue?.errors ?? []
            retries = group.filter { $0.step == .retry || $0.step == .reload }.count
            // A media lookup, a completed HTTP document or a finished download
            // can still be followed by a failed player, page or upload.
            // A replacement character is a property of the source. Loading the
            // page neither fixes the character nor invalidates the page result.
            let terminal = group.last { event in
                if event.step == .replacement || event.step == .invalidText { return false }
                if event.isIssue { return true }
                switch event.step {
                case .cancel, .verification, .retry, .reload, .switchSource, .stop, .schemaRetry: return true
                case .complete, .firstFrame, .duplicate, .content, .emptyList, .cache,
                     .importStyle, .exportStyle, .cacheHit: return event.level == .success
                default: return false
                }
            }
            if let terminal {
                switch terminal.step {
                case .cancel: outcome = .cancelled
                case .verification: outcome = .verification
                case .emptyList: outcome = .empty
                case .unknown, .retry, .reload, .switchSource: outcome = .unconfirmed
                default:
                    if terminal.level == .success {
                        let recovered = group.contains { event in
                            event.isIssue && event.step != .replacement && event.step != .invalidText &&
                                event.step != .positionLost
                        }
                        outcome = incomplete ? .unconfirmed : (recovered ? .recovered : .succeeded)
                    } else if terminal.level == .failure || terminal.step == .stop {
                        outcome = .failed
                    } else {
                        outcome = .unconfirmed
                    }
                }
            } else {
                outcome = .unconfirmed
            }
        }

        var line: String {
            var parts = ["#\(operation) \(area.rawValue) · \(incomplete ? "前序已淘汰" : entry.rawValue)", outcome.rawValue]
            if let failedStep { parts.append("异常步骤 \(failedStep.rawValue)") }
            if let http { parts.append("HTTP \(http)") }
            if let serviceCode { parts.append("服务错误码 \(serviceCode)") }
            if !errors.isEmpty { parts.append(errors.map { "\($0.domain)(\($0.code))" }.joined(separator: " ← ")) }
            parts.append("\(elapsedMs) ms")
            parts.append("重试 \(incomplete ? "至少 " : "")\(retries) 次")
            return parts.joined(separator: " · ")
        }
    }

    let schemaVersion = 2
    let exportedAt = Date()
    let context: Context
    let onlyIssues: Bool
    let operation: Int?
    let discarded: Int
    let events: [NXDiagnostics.Event]
    let summaries: [Summary]

    init(context: Context, onlyIssues: Bool, operation: Int?, discarded: Int, events: [NXDiagnostics.Event]) {
        self.context = context
        self.onlyIssues = onlyIssues
        self.operation = operation
        self.discarded = discarded
        self.events = events
        let groups = Dictionary(grouping: events, by: \.operation)
        var seen = Set<Int>()
        summaries = events.reversed().compactMap { event in
            guard seen.insert(event.operation).inserted, let group = groups[event.operation] else { return nil }
            return Summary(group)
        }
    }

    func json() throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.ISO8601Format(.init(includingFractionalSeconds: true)))
        }
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    func text() -> String {
        let c = context
        func flag(_ value: Bool) -> String { value ? "开" : "关" }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let scope = operation.map { "操作 #\($0)" } ?? (onlyIssues ? "异常相关操作" : "全部操作")
        var lines = [
            "NX \(c.version) (\(c.build)) · iOS \(c.systemVersion) · \(formatter.string(from: exportedAt))",
            "导出时状态  代理 \(flag(c.proxyEnabled))  低电量 \(flag(c.lowPower))  原生播放 \(flag(c.nativePlayback))",
            "导出时网络  \(c.network?.networkSummary ?? "未知")",
            "\(scope) · \(events.count) 条 · 较早记录已淘汰 \(discarded) 条",
            "同一 #编号 属于一次操作，+ms 表示从该操作开始的耗时。时间为 UTC。", ""
        ]
        lines.append("操作摘要")
        lines.append(contentsOf: summaries.map(\.line))
        lines += ["", "事件明细"]
        for event in events {
            var line = "\(formatter.string(from: event.time)) #\(event.operation) +\(event.elapsedMs)ms [\(event.level.rawValue)] \(event.area.rawValue) / \(event.step.rawValue)"
            if let quality = event.quality { line += " · 所选画质 \(quality.label)" }
            if let status = event.http { line += " HTTP \(status)" }
            if let code = event.serviceCode { line += " 服务错误码 \(code)" }
            if let seconds = event.retryAfterSeconds { line += " 等待 \(seconds)s" }
            if !event.errors.isEmpty {
                line += " " + event.errors.map { "\($0.domain)(\($0.code))" }.joined(separator: " ← ")
            }
            if let network = event.networkAtIssue { line += " · 当时网络 \(network.networkSummary)" }
            if let hint = event.hint { line += "  \(hint)" }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}
