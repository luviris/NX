import Foundation

@MainActor
enum OptimizationRegressionTests {
    static func run() async throws {
        try await folderResolution()
        readingSpots()
        snapshotHistory()
        try await storageAndLibrary()
        try await scheduling()
        transferPolicy()
        try backgroundTransferPolicy()
        pageRecovery()
        webFlowProfiles()
        try await translationAndTitles()
        playbackRecovery()
        try videoSaveChoices()
        prewarmPolicy()
        try clipboardPreferences()
        videoChromeAutoHidePolicy()
        externalVideoStreamPolicyAndRanking()
        sharedMediaCoreAndPlatformCapabilityPolicy()
        try await crashHardeningRegressions()
        settingsIndex()
        playerGestures()
        try diagnosticReports()
        try performanceReports()
        print("NX optimization regressions passed")
    }

    private static func performanceReports() throws {
        var stats = NXPerformance()
        stats.record(.card, [.nan, .infinity, -1, 300001])
        precondition(stats.summary(.card).medianMs == nil)
        stats.fail(.detail)
        precondition(stats.summary(.detail).failures == 1 && stats.summary(.detail).p95Ms == nil)
        stats.record(.detail, Array(1...30).map(Double.init))
        let detail = stats.summary(.detail)
        precondition(detail.medianMs == 15.5 && detail.p95Ms == 29 && detail.successes == 30)
        stats.record(.restore, Array(1...101).map(Double.init))
        stats.fail(.restore)
        precondition(stats.summary(.restore).successes == 99 && stats.summary(.restore).medianMs == 52)
        stats.sampleMemory(10485760)
        stats.sampleMemory(1024)
        stats.sampleMemory(0)
        precondition(stats.peakBytes == 10485760 && stats.memorySamples == 2)
        let report = NXPerformanceReport(version:"1", build:"2", system:"17.0", metrics:stats.summaries,
            appPeakResidentBytes:stats.peakBytes, memorySamples:stats.memorySamples, videoTimeouts:[0,0,1],
            prewarmHits:2, prewarmAttempts:4, unusedPrewarms:1)
        let json = try report.json()
        precondition(json.contains("medianMs") && json.contains("appPeakResidentBytes"))
        precondition(report.text().contains("P95 29.0 ms") && report.text().contains("失败 1 次"))
        precondition(NXSetting.search("P95").contains(.performance))
    }

    private static func settingsIndex() {
        let roots = [.accounts] + NXSetting.groups.flatMap(\.items)
        precondition(Set(roots) == Set(NXSetting.allCases.filter { $0.parent == nil }))
        precondition(roots.count == Set(roots).count)
        for item in NXSetting.allCases {
            precondition(NXSetting.search(item.rawValue).contains(item))
            if let parent = item.parent { precondition(roots.contains(parent)) }
        }
        precondition(NXSetting.search("剪切板").first?.page == .links)
        precondition(NXSetting.search(" ＨＬＳ ").contains(.resolution))
        precondition(NXSetting.search("google drive").first == .drive)
        precondition(NXSetting.search("日志导出").first?.page == .diagnostics)
        precondition(NXSetting.search("清缓存").first?.page == .maintenance)
        precondition(NXSetting.search("前台直传").contains(.transfers) && NXSetting.search("前台直传").contains(.drive))
        precondition(NXSetting.search("侧载").contains(.transfers) && NXSetting.search("侧载").contains(.drive))
        precondition(NXSetting.search("无法创建文件").contains(.transfers) && NXSetting.search("无法创建文件").contains(.drive))
        precondition(NXSetting.search("后台下载").contains(.transfers))
        precondition(NXRecordPolicy.canPersist("https://x.com/alice/status/1234567890"))
        precondition(NXSetting.search("  ").isEmpty)
        precondition(!NXSetting.search("正文快捷键", readerMode: true).contains(.shortcut))
        precondition(!NXSetting.search("发现页中文标题", readerMode: true).contains(.explore))
        precondition(!NXSetting.search("原生视频与图片浏览器", readerMode: true).contains(.viewer))
        precondition(NXSetting.search("画质", readerMode: true).contains(.quality))
    }

    private static func playerGestures() {
        let vertical = CGPoint(x: 2, y: 100)
        precondition(PlayerPan.action(x: 0.9, velocity: vertical) == nil)
        precondition(PlayerPan.action(x: 0.5, velocity: vertical) == nil)
        precondition(PlayerPan.action(x: 0.1, velocity: vertical) == .brightness)
        precondition(PlayerPan.action(x: 0.9, velocity: CGPoint(x: 100, y: 4)) == .seek)
        let down = CGSize(width: 1, height: 100)
        precondition(!PlayerPan.canDismiss(start: 91, width: 100, translation: down))
        precondition(!PlayerPan.canDismiss(start: 12, width: 100, translation: down))
        precondition(PlayerPan.canDismiss(start: 55, width: 100, translation: down))
    }

    private static func diagnosticReports() throws {
        let log = NXDiagnostics()
        let context = NXDiagnosticReport.Context(version: "test", build: "1", systemVersion: "17",
            proxyEnabled: false, lowPower: true, nativePlayback: true, network: .init())
        let secret = "sensitive-test-marker"
        let url = URL(string: "https://x.com/\(secret)/status/123?token=\(secret)")!
        let outer = NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [
            NSLocalizedDescriptionKey: secret, NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain,
                code: NSURLErrorTimedOut, userInfo: [NSURLErrorFailingURLErrorKey: url])
        ])
        precondition(NXDiagnostics.pageStep(url) == .post)
        precondition(NXDiagnostics.pageStep(URL(string: "https://x.com/settings/languages")) == .languages)
        precondition(NXDiagnostics.pageStep(URL(string: "https://example.org/home")) == .page)
        let operation = log.start(.video)
        operation.record(.hls)
        log.start(.settings).record(.complete, .success)
        log.network = .init(constrained: true, expensive: true, offline: false)
        operation.record(.player, .failure, error: outer)
        log.network = .init()
        operation.record(.switchSource)
        operation.record(.firstFrame, .success)
        let limited = log.start(.translation)
        limited.record(.rateLimit, .failure, http: 429, error: NSError(domain: secret, code: 1), retryAfter: 2.2)
        let report = log.report(onlyIssues: true, context: context)
        precondition(report.events.map(\.step) == [.hls, .player, .switchSource, .firstFrame, .rateLimit])
        precondition(report.events[1].errors.map(\.code) == [-11800, NSURLErrorTimedOut])
        precondition(report.events[1].hint?.contains("超时") == true)
        precondition(report.events[1].networkAtIssue?.constrained == true)
        precondition(report.events[0].networkAtIssue == nil && report.events.last?.networkAtIssue?.constrained == false)
        precondition(report.events.last?.retryAfterSeconds == 3 && report.events.last?.errors.first?.domain == "Other")
        let json = try report.json()
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        precondition((object?["events"] as? [[String: Any]])?.count == 5)
        let summaries = object?["summaries"] as? [[String: Any]]
        precondition(summaries?.count == 2 && summaries?.first?["http"] as? Int == 429)
        precondition(report.summaries.map(\.outcome) == [.failed, .recovered])
        precondition(report.summaries.last?.errors.map(\.code) == [-11800, NSURLErrorTimedOut])
        precondition(report.summaries.last?.failedStep == .player)
        precondition(report.text().components(separatedBy: "事件明细").first?.contains("已恢复") == true)
        for text in [json, report.text()] {
            precondition(text.contains("429") && text.contains(NSURLErrorDomain) && text.contains("超时"))
            precondition(!text.contains(secret) && !text.contains("x.com"))
        }
        precondition(log.report(onlyIssues: false, context: context).events.count == 6)
        log.clear()
        operation.record(.player, .failure)
        precondition(log.events.isEmpty && !operation.isCurrent)
        let active = log.start(.web)
        for _ in 0...NXDiagnostics.limit { active.record(.navigation) }
        precondition(log.events.count == NXDiagnostics.limit && log.discarded == 1)
        precondition(log.report(onlyIssues: true, context: context).events.isEmpty)
        log.enabled = false
        let disabled = log.start(.web)
        disabled.record(.webAPI, .failure, http: 403)
        log.enabled = true
        active.record(.complete)
        disabled.record(.complete)
        precondition(log.events.isEmpty && log.discarded == 0)
        log.start(.web).record(.webAPI, .failure, http: 0, retryAfter: .infinity)
        precondition(log.events.count == 1 && log.events[0].http == nil && log.events[0].retryAfterSeconds == nil)
        precondition(report.events.count == 5) // immutable preview
        let videoOnly = report.events.filter { $0.operation == operation.operation }
        precondition(videoOnly.count == 4 && videoOnly.last?.step == .firstFrame)
        let transfer = log.start(.drive)
        transfer.record(.queue, quality: .fixed(1080))
        transfer.record(.upload, .failure, http: 503)
        let transferReport = log.report(onlyIssues: true, context: context)
        precondition(transferReport.text().contains("1080p"))
        let transferJSON = try transferReport.json()
        precondition(transferJSON.contains("1080") && transferJSON.contains("503"))
        transfer.record(.unknown, .warning)
        precondition(log.recentIssues.filter { $0.operation == transfer.operation }.count == 1)
        let scoped = log.report(onlyIssues: true, operation: transfer.operation, context: context)
        precondition(scoped.events.map(\.step) == [.queue, .upload, .unknown])
        precondition(scoped.text().contains("操作 #") && !scoped.text().contains("网页"))
        let api = log.start(.web)
        api.record(.service, .failure, serviceCode: 88)
        api.record(.service, .failure, serviceCode: 987654321)
        precondition(log.events.suffix(2).compactMap(\.serviceCode) == [88])
        precondition(scoped.summaries.count == 1 && scoped.summaries[0].outcome == .unconfirmed)
        let flow = log.start(.web)
        func webReport() -> NXDiagnosticReport {
            log.report(onlyIssues: false, operation: flow.operation, context: context)
        }
        flow.record(.languages)
        flow.record(.documentLoaded)
        precondition(webReport().summaries.first?.outcome == .unconfirmed)
        flow.record(.webAPI, .failure, http: 403)
        flow.record(.pageError, .failure)
        let failed = webReport()
        flow.record(.reload)
        flow.record(.documentLoaded)
        precondition(webReport().summaries.first?.outcome == .unconfirmed)
        flow.record(.content, .success)
        precondition(webReport().summaries.first?.outcome == .recovered)
        precondition(webReport().summaries.first?.retries == 1)
        precondition(failed.summaries.first?.outcome == .failed && failed.summaries.first?.http == 403)
        flow.record(.verification)
        precondition(webReport().summaries.first?.outcome == .verification)
        for _ in 0..<NXDiagnostics.limit { flow.record(.navigation) }
        precondition(webReport().summaries.first?.incomplete == true)
        precondition(webReport().summaries.first?.outcome == .unconfirmed)
        let textPage = log.start(.web)
        textPage.record(.post)
        textPage.record(.replacement, .warning)
        textPage.record(.content, .success)
        textPage.record(.invalidText, .warning)
        let textSummary = log.report(onlyIssues: true, operation: textPage.operation, context: context)
        precondition(textSummary.summaries.first?.outcome == .succeeded)
        precondition(textSummary.summaries.first?.failedStep == .invalidText)
        let settingsID = "nx-tests-" + UUID().uuidString
        let preferences = UserDefaults(suiteName: settingsID)!
        defer { preferences.removePersistentDomain(forName: settingsID) }
        let original = NXDiagnostics(defaults: preferences)
        original.start(.settings).record(.cache, .failure)
        precondition(NXDiagnostics(defaults: preferences).events.isEmpty)
        original.enabled = false
        precondition(!NXDiagnostics(defaults: preferences).enabled)
    }

    private static func translationAndTitles() async throws {
        let queue = GoogleWebQueue(spacing: .zero)
        try await queue.acquire()
        let cancelled = Task { @MainActor in try await queue.acquire() }
        await Task.yield()
        let next = Task { @MainActor in try await queue.acquire(); queue.release() }
        cancelled.cancel()
        do { try await cancelled.value; preconditionFailure("cancelled request acquired the slot") }
        catch is CancellationError {}
        queue.release()
        try await next.value

        var cache = XExploreTitle.Cache()
        let date = Date(timeIntervalSince1970: 42)
        cache.insert("新闻", for: "12345678", language: "zh-cn", now: date)
        precondition(cache.title(for: "12345678", language: "zh-tw", now: date) == nil)
        precondition(cache.title(for: "12345678", language: "zh-cn", now: date) == "新闻")
        precondition(cache.title(for: "12345678", language: "zh-cn", now: date.addingTimeInterval(600)) == nil)
        for i in 0...120 {
            cache.insert("体育", for: String(i), language: "zh-cn", now: date.addingTimeInterval(Double(i)))
        }
        precondition(cache.count == 120 && cache.title(for: "0", language: "zh-cn", now: date) == nil)
        precondition(XExploreTitle.parse("<title>新闻� / X</title>") == nil)
    }

    private static func webFlowProfiles() {
        let flow = "/i/flow/uls_content_and_app_language_selector"
        let home = URL(string: "https://x.com/home")!
        for version in ["16.0", "17.0", "26.3.1"] {
            var phone = XWebUserAgent(systemVersion: version, isPad: false)
            var pad = XWebUserAgent(systemVersion: version, isPad: true)
            let mobile = phone.value(for: home)
            let desktop = pad.value(for: home)
            precondition(mobile.contains("iPhone") && desktop.contains("Macintosh"))
            for address in ["https://x.com/settings/languages", "https://x.com\(flow)?lang=zh",
                            "https://mobile.twitter.com\(flow)", "https://www.x.com/settings/languages/",
                            "https://x.com/i/flow/setup_profile?source=profile"] {
                let url = URL(string: address)!
                precondition(phone.value(for: url) == desktop && pad.value(for: url) == desktop)
            }
            let archive = URL(string: "https://x.com/settings/download_your_data")!
            let ownership = URL(string: "https://x.com/i/flow/verify_account_ownership")!
            precondition(phone.value(for: ownership) == mobile)
            precondition(phone.value(for: archive) == desktop)
            precondition(phone.value(for: ownership) == desktop)
            precondition(phone.value(for: ownership) == desktop)
            for address in ["https://x.com/home", "https://x.com/settings/language", "https://x.com/i/flow/login",
                            "https://x.com/i/flow/setup_profile_extra", "https://x.com/i/follow_people",
                            "https://x.com/explore/tabs/news", "https://x.com/settings/download_your_data/extra",
                            "https://www.x.com/i/flow/verify_account_ownership", "https://x.com:9443/i/flow/setup_profile",
                            "https://x.com\(flow)_other", "http://x.com\(flow)", "https://x.com.example\(flow)",
                            "https://accounts.google.com/settings/languages", "https://x.com/author/status/45"] {
                precondition(phone.value(for: archive) == desktop)
                precondition(phone.value(for: URL(string: address)!) == mobile)
                precondition(phone.value(for: ownership) == mobile)
            }
        }
    }

    private static func pageRecovery() {
        let session = UUID()
        let page = PageRecoveryPolicy.Page(session: session, route: 1, document: "page")
        precondition(page != .init(session: UUID(), route: 1, document: "page"))
        precondition(page != .init(session: session, route: 2, document: "page"))
        precondition(page != .init(session: session, route: 1, document: "new"))
        var observation = PageRecoveryPolicy.Observation()
        precondition(observation.observe("error", final: false) == nil)
        precondition(observation.observe("pending", final: false) == nil)
        precondition(observation.observe("error", final: false) == nil)
        precondition(observation.observe("error", final: false) == .error)
        precondition(observation.observe("error", final: false) == nil)
        precondition(observation.observe("content", final: false) == .content)
        precondition(observation.observe("unknown", final: true) == nil)
        precondition(observation.observe("pending", final: true) == .timedOut)
        precondition(observation.observe("emptyList", final: false) == .emptyList)
        precondition(observation.observe("verification", final: false) == .verification)
        let recoverable = ["/home", "/fixture/status/123", "/explore"]
        let manual = ["/settings/languages", "/i/flow/uls_content_and_app_language_selector",
                      "/i/flow/setup_profile", "/settings/download_your_data", "/i/flow/verify_account_ownership"]
        for path in recoverable + manual {
            for draft in [false,true] {
                for offline in [false,true] {
                    for readOnly in [true,false] {
                        let allowed = PageRecoveryPolicy.allowsAutomaticRecovery(path: path, readOnly: readOnly,
                                                                                 hasDraft: draft, offline: offline)
                        precondition(allowed == (recoverable.contains(path) && !draft && !offline && readOnly))
                    }
                }
            }
        }
        var policy = PageRecoveryPolicy()
        for path in ["/login", "/i/flow/login", "/compose/post", "/messages", "/a/status/42/photo/1", "/foo/status/no"] {
            precondition(!policy.reserve(path: path, now: 30))
        }
        precondition(policy.reserve(path: "/home", now: 30))
        precondition(policy.reserve(path: "/user/status/42", now: 31))
        precondition(!policy.reserve(path: "/", now: 32))
        precondition(!policy.reserve(path: "/i/status/42/", now: 33))
        precondition(!policy.reserve(path: "/home", now: 89.9))
        precondition(policy.reserve(path: "/home", now: 90))
        precondition(!policy.reserve(path: "/user/status/42", now: 90))
    }

    private static func playbackRecovery() {
        let root = "https://video.twimg.com/ext_tw_video/"
        let main = URL(string: root + "111/pl/master.m3u8")!
        let mp4 = URL(string: root + "111/vid/720/video.mp4")!
        let small = URL(string: root + "111/vid/480/video.mp4")!
        let wrong = URL(string: root + "222/vid/480/video.mp4")!
        let request = VideoPlaybackRequest(url: main, fallbackURLs: [wrong, mp4, mp4, main, small],
            referer: nil, title: "", userAgent: nil, cookieHeader: nil)
        let urls = PlaybackRecovery.candidates(for: request)
        precondition(urls == [main, mp4, small])
        var state = PlaybackRecovery()
        precondition(state.next(after: mp4, candidates: urls, previous: small, transient: false) == .switchTo(2))
        precondition(state.next(after: small, candidates: urls, previous: mp4, transient: true) == .switchTo(0))
        precondition(state.next(after: main, candidates: urls, previous: nil, transient: true) == .stop)
        state = PlaybackRecovery()
        precondition(state.next(after: main, candidates: [main], previous: nil, transient: true) == .retry)
        precondition(state.next(after: main, candidates: [main], previous: nil, transient: true) == .stop)
        state = PlaybackRecovery()
        precondition(state.next(after: main, candidates: [main], previous: nil, transient: false) == .stop)
    }

    private static func videoSaveChoices() throws {
        let base = "https://video.twimg.com/ext_tw_video/123/"
        let hls = URL(string: base + "pl/index.m3u8")!
        let hd = URL(string: base + "vid/720x1280/portrait.mp4?tag=9")!
        let full = URL(string: base + "vid/1920x1080/full.mp4")!
        let other = URL(string: "https://video.twimg.com/ext_tw_video/456/vid/640x360/other.mp4")!
        let signed = URL(string: base + "vid/1280x720/duplicate.mp4?expires=123")!
        let auto = VideoQualityOption(label: "HLS 自动", url: hls, bitrate: 0, isHLS: true)
        let fixed = VideoQualityOption(label: "720p", url: hd, bitrate: 100, isHLS: false)
        let options = [auto, fixed, VideoQualityOption(label: "1080p", url: full, bitrate: 200, isHLS: false),
                       VideoQualityOption(label: "720p", url: signed, bitrate: 100, isHLS: false),
                       VideoQualityOption(label: "360p", url: other, bitrate: 10, isHLS: false)]
        let landscape = VideoResolution(CGSize(width: 1280, height: 720))
        let portrait = VideoResolution(CGSize(width: 720, height: 1280))
        precondition(landscape?.compact == "720p" && portrait?.compact == "720p")
        precondition(portrait?.dimensions == "720×1280" && VideoResolution(.zero) == nil)
        precondition(auto.menuLabel(activeURL: hls, resolution: landscape?.dimensions) == "HLS 自动 1280×720")
        precondition(auto.menuLabel(activeURL: hls, resolution: "640×360") == "HLS 自动 640×360")
        precondition(auto.menuLabel(activeURL: hls, resolution: nil) == "HLS 自动")
        precondition(auto.menuLabel(activeURL: hd, resolution: "720×1280") == "HLS 自动")
        precondition(fixed.menuLabel(activeURL: hd, resolution: "720×1280") == "720p")
        let request = VideoPlaybackRequest(url: hls, fallbackURLs: [full, hd], qualityOptions: options,
            downloadURL: full, referer: nil, title: "", userAgent: nil, cookieHeader: nil)
        let choices = VideoSaveChoice.choices(for: request)
        precondition(choices.map(\.url) == [full, hd])
        precondition(choices.map(\.quality) == [.fixed(1080), .fixed(720)])
        let choicesWithHLS = VideoSaveChoice.choices(for: request, includeHLS: true)
        precondition(choicesWithHLS.map(\.url) == [full, hd, hls])
        precondition(choicesWithHLS.map(\.quality) == [.fixed(1080), .fixed(720), .hls])
        let explicitHLS = TransferPolicy.downloadCandidates(for: request, overrideURL: hls, quality: .hls)
        precondition(explicitHLS.map(\.url) == [hls] && explicitHLS[0].isHLS)
        let identity = NXClip.identity(stream: hls.absoluteString, hint: "")
        let saved = VideoSaveChoice.replayOptions(options, for: identity)
        precondition(saved?.map(\.url) == [hls, hd, full])
        let clip = NXClip(id: identity, stream: hls.absoluteString, download: full.absoluteString, poster: "",
                          duration: 10, qualityOptions: saved)
        let reloaded = try JSONDecoder().decode(NXClip.self, from: JSONEncoder().encode(clip))
        precondition(reloaded.qualityOptions == saved)
        var older = clip
        older.qualityOptions = nil
        let decoded = try JSONDecoder().decode(NXClip.self, from: JSONEncoder().encode(older))
        precondition(decoded.qualityOptions == nil)
        precondition(NXClip.selecting(decoded, in: [clip]).first?.qualityOptions == saved)
        let replay = VideoPlaybackRequest(url: hls, qualityOptions: reloaded.qualityOptions ?? [],
                                          referer: nil, title: "", userAgent: nil, cookieHeader: nil)
        precondition(VideoSaveChoice.choices(for: replay) == choices)
        let onlyHLS = VideoPlaybackRequest(url: hls, downloadURL: other, referer: nil,
                                           title: "", userAgent: nil, cookieHeader: nil)
        precondition(VideoSaveChoice.choices(for: onlyHLS) == [VideoSaveChoice(url: hls, quality: .hls)])
        let onlyFile = VideoPlaybackRequest(url: hd, referer: nil, title: "", userAgent: nil, cookieHeader: nil)
        precondition(VideoSaveChoice.choices(for: onlyFile) == [VideoSaveChoice(url: hd, quality: .fixed(720))])
        let unknown = URL(string: base + "vid/movie.mp4")!
        let original = VideoPlaybackRequest(url: unknown, referer: nil, title: "", userAgent: nil, cookieHeader: nil)
        precondition(VideoSaveChoice.choices(for: original) == [VideoSaveChoice(url: unknown, quality: .original)])
        let playlist = TransferPolicy.downloadCandidates(for: onlyHLS, overrideURL: nil, quality: .hls)
        precondition(playlist.map(\.url) == [hls] && playlist[0].isHLS)
        let strict = TransferPolicy.downloadCandidates(for: request, overrideURL: hd, quality: .fixed(720))
        precondition(strict.map(\.url) == [hd] && !strict[0].isHLS)
        precondition(TransferPolicy.downloadCandidates(for: request, overrideURL: hls, quality: .fixed(720)).isEmpty)
        let legacy = TransferPolicy.downloadCandidates(for: request, overrideURL: full, quality: .automatic)
        precondition(legacy.map(\.url) == [full, hd, hls] && legacy.last?.isHLS == true)

        let owner = UUID()
        var record = TransferRecord(ownerID: owner, destination: .photoLibrary, title: "", fileName: "sample.mp4",
                                    sourceURL: hd.absoluteString, selectedQuality: .fixed(720),
                                    fallbackURLs: [full.absoluteString], waiting: .download)
        let attempt = MediaPersistentAttempt(id: UUID(), requiresFreshCookies: false)
        let restored = try JSONDecoder().decode(TransferRecord.self, from: JSONEncoder().encode(record))
        precondition(restored.transferSummary == "下载到系统相册 · 720p")
        let queued = TransferPolicy.queuedRequest(restored, attempt: attempt)
        precondition(queued?.url == hd && queued?.fallbackURLs.isEmpty == true)
        precondition(TransferPolicy.matches(record, owner: owner, destination: .photoLibrary, source: hd.absoluteString,
                                            pinned: nil, target: nil, quality: .fixed(720)))
        precondition(!TransferPolicy.matches(record, owner: owner, destination: .photoLibrary, source: full.absoluteString,
                                             pinned: nil, target: nil, quality: .fixed(1080)))
        record.destination = .googleDrive
        precondition(record.transferSummary == "上传到 Google Drive · 720p")
        record.selectedQuality = nil
        let old = try JSONDecoder().decode(TransferRecord.self, from: JSONEncoder().encode(record))
        precondition(old.transferSummary == "上传到 Google Drive · 画质未记录")
    }

    private static func prewarmPolicy() {
        precondition(VideoWarmSource.viewport.evictionIndex(in: [.touch, .launch]) == nil)
        precondition(VideoWarmSource.touch.evictionIndex(in: [.launch, .viewport]) == 1)
        precondition(VideoWarmSource.launch.evictionIndex(in: [.touch, .viewport]) == 1)
        precondition(VideoWarmSource.viewport.evictionIndex(in: [.viewport, .viewport]) == 0)
        let normal = VideoNetworkPolicy()
        let metered = VideoNetworkPolicy(expensive: true)
        let limited = VideoNetworkPolicy(constrained: true)
        precondition(normal.allows(.viewport, enabled: true, powerLimited: false))
        precondition(!metered.allows(.viewport, enabled: true, powerLimited: false))
        precondition(metered.allows(.touch, enabled: true, powerLimited: false))
        for source in [VideoWarmSource.touch, .viewport] {
            precondition(!normal.allows(source, enabled: true, powerLimited: true))
            precondition(!normal.allows(source, enabled: false, powerLimited: false))
            precondition(!limited.allows(source, enabled: true, powerLimited: false))
            precondition(!VideoNetworkPolicy(offline: true).allows(source, enabled: true, powerLimited: false))
        }
        precondition(limited.allows(.launch, enabled: false, powerLimited: true))
        precondition(limited.initialQuality(.autoFast) == .dataSaver)
        for pref in [VideoQualityPreference.high, .mp4Direct, .dataSaver] {
            precondition(limited.initialQuality(pref) == pref)
        }
    }

    private static func clipboardPreferences() throws {
        var settings = try JSONDecoder().decode(BrowsingEnhancements.self, from: Data("{}".utf8))
        precondition(settings.enableClipboardDetection)
        for enabled in [false, true] {
            settings.enableClipboardDetection = enabled
            let stored = try JSONEncoder().encode(settings)
            let restored = try JSONDecoder().decode(BrowsingEnhancements.self, from: stored)
            precondition(restored.enableClipboardDetection == enabled)
        }

        var enabledLaunch = ClipboardLaunchPolicy()
        precondition(!enabledLaunch.hasEvaluatedLaunch)
        // Background/inactive startup phases must not consume the launch prompt.
        precondition(!enabledLaunch.beginLaunchCheck(enabled: true, isActive: false))
        precondition(!enabledLaunch.hasEvaluatedLaunch)
        // First active appearance on launch prompts exactly once.
        precondition(enabledLaunch.beginLaunchCheck(enabled: true, isActive: true))
        precondition(enabledLaunch.hasEvaluatedLaunch)
        // Subsequent screen switches, tab changes, or warm resumes never prompt again.
        precondition(!enabledLaunch.beginLaunchCheck(enabled: true, isActive: true))
        precondition(!enabledLaunch.beginLaunchCheck(enabled: true, isActive: false))
        precondition(!enabledLaunch.beginLaunchCheck(enabled: true, isActive: true))

        var disabledLaunch = ClipboardLaunchPolicy()
        precondition(!disabledLaunch.beginLaunchCheck(enabled: false, isActive: true))
        precondition(disabledLaunch.hasEvaluatedLaunch)
        // Enabling the setting mid-session does not trigger a prompt until the next launch.
        precondition(!disabledLaunch.beginLaunchCheck(enabled: true, isActive: true))
    }

    private static func videoChromeAutoHidePolicy() {
        precondition(VideoChromeAutoHidePolicy.defaultDelay == .seconds(3))
        precondition(VideoChromeAutoHidePolicy.shouldScheduleAutoHide(
            autoHideEnabled: true, isVideoActive: true, isChromeVisible: true,
            isActivelyPlaying: true, isVoiceOverRunning: false, isOverlayPresented: false
        ))
        // Disabled setting, photo page, hidden chrome, loading/paused, VoiceOver, overlay, or error must block auto-hide.
        precondition(!VideoChromeAutoHidePolicy.shouldScheduleAutoHide(
            autoHideEnabled: false, isVideoActive: true, isChromeVisible: true,
            isActivelyPlaying: true, isVoiceOverRunning: false, isOverlayPresented: false
        ))
        precondition(!VideoChromeAutoHidePolicy.shouldScheduleAutoHide(
            autoHideEnabled: true, isVideoActive: false, isChromeVisible: true,
            isActivelyPlaying: true, isVoiceOverRunning: false, isOverlayPresented: false
        ))
        precondition(!VideoChromeAutoHidePolicy.shouldScheduleAutoHide(
            autoHideEnabled: true, isVideoActive: true, isChromeVisible: false,
            isActivelyPlaying: true, isVoiceOverRunning: false, isOverlayPresented: false
        ))
        precondition(!VideoChromeAutoHidePolicy.shouldScheduleAutoHide(
            autoHideEnabled: true, isVideoActive: true, isChromeVisible: true,
            isActivelyPlaying: false, isVoiceOverRunning: false, isOverlayPresented: false
        ))
        precondition(!VideoChromeAutoHidePolicy.shouldScheduleAutoHide(
            autoHideEnabled: true, isVideoActive: true, isChromeVisible: true,
            isActivelyPlaying: true, isVoiceOverRunning: true, isOverlayPresented: false
        ))
        precondition(!VideoChromeAutoHidePolicy.shouldScheduleAutoHide(
            autoHideEnabled: true, isVideoActive: true, isChromeVisible: true,
            isActivelyPlaying: true, isVoiceOverRunning: false, isOverlayPresented: true
        ))
        precondition(!VideoChromeAutoHidePolicy.shouldScheduleAutoHide(
            autoHideEnabled: true, isVideoActive: true, isChromeVisible: true,
            isActivelyPlaying: true, isVoiceOverRunning: false, isOverlayPresented: false,
            hasError: true
        ))

        // Stopping playback or failing should reveal a hidden toolbar on video pages.
        precondition(VideoChromeAutoHidePolicy.shouldRevealChromeOnPlaybackStop(
            isVideoActive: true, isChromeVisible: false, wasPlaying: true, isPlaying: false, isFailed: false
        ))
        precondition(VideoChromeAutoHidePolicy.shouldRevealChromeOnPlaybackStop(
            isVideoActive: true, isChromeVisible: false, wasPlaying: false, isPlaying: false, isFailed: true
        ))
        // Do not falsely pop chrome back up when already visible, on a photo, still playing, or never started playing.
        precondition(!VideoChromeAutoHidePolicy.shouldRevealChromeOnPlaybackStop(
            isVideoActive: true, isChromeVisible: true, wasPlaying: true, isPlaying: false, isFailed: false
        ))
        precondition(!VideoChromeAutoHidePolicy.shouldRevealChromeOnPlaybackStop(
            isVideoActive: false, isChromeVisible: false, wasPlaying: true, isPlaying: false, isFailed: true
        ))
        precondition(!VideoChromeAutoHidePolicy.shouldRevealChromeOnPlaybackStop(
            isVideoActive: true, isChromeVisible: false, wasPlaying: true, isPlaying: true, isFailed: false
        ))
        precondition(!VideoChromeAutoHidePolicy.shouldRevealChromeOnPlaybackStop(
            isVideoActive: true, isChromeVisible: false, wasPlaying: false, isPlaying: false, isFailed: false
        ))
    }

    private static func folderResolution() async throws {
        let target = GoogleDriveDestination(bindingID: UUID(), clientID: "local", folderName: "Test")
        let resolver = DriveFolderResolver()
        var creates = 0
        var searches = 0
        let resolve = {
            try await resolver.resolve(target, cachedID: "") { request in
                if request.httpMethod == "POST" {
                    creates += 1
                    return (201, Data(#"{"id":"shared"}"#.utf8))
                }
                searches += 1
                try await Task.sleep(nanoseconds: 20_000_000)
                return (200, Data(#"{"files":[]}"#.utf8))
            }
        }
        let jobs = (0..<10).map { _ in Task { @MainActor in try await resolve() } }
        for job in jobs {
            let result = try await job.value
            precondition(result == "shared")
        }
        precondition(creates == 1 && searches == 1)
        for (code, body) in [(503, "{}"), (200, "broken"), (200, "{}"),
                             (200, #"{"files":[],"incompleteSearch":true}"#),
                             (200, #"{"files":[{}]}"#), (200, #"{"files":[],"nextPageToken":"loop"}"#)] {
            do {
                _ = try await resolver.resolve(target, cachedID: "") { request in
                    precondition(request.httpMethod != "POST")
                    return (code, Data(body.utf8))
                }
                preconditionFailure("Uncertain lookup must stop")
            } catch {}
        }
        var pages = 0
        let existing = try await resolver.resolve(target, cachedID: "") { request in
            precondition(request.httpMethod != "POST")
            pages += 1
            let body = pages == 1 ? #"{"files":[],"nextPageToken":"more"}"# : #"{"files":[{"id":"old"}]}"#
            return (200, Data(body.utf8))
        }
        precondition(existing == "old" && pages == 2)
        var pinned = target
        pinned.folderID = "fixed"
        let fixed = try await resolver.resolve(pinned, cachedID: "") { _ in
            preconditionFailure("A pinned folder should not be looked up again")
        }
        precondition(fixed == "fixed")
        do {
            _ = try await resolver.resolve(target, cachedID: "prior") { request in
                precondition(request.httpMethod == "GET" && request.url?.lastPathComponent == "prior")
                return (503, Data())
            }
            preconditionFailure("An uncertain cache check did not stop")
        } catch let error as DriveFolderResolver.Failure {
            precondition(error.httpStatus == 503)
        }
        let first = Task { @MainActor in try await resolve() }
        let second = Task { @MainActor in try await resolve() }
        while searches < 2 { await Task.yield() }
        first.cancel()
        do { _ = try await first.value; preconditionFailure("Cancelled waiter resumed") }
        catch is CancellationError {}
        let shared = try await second.value
        precondition(shared == "shared" && creates == 2)
    }

    private static func readingSpots() {
        let a = UUID(), b = UUID()
        var saved = [a: ["following": NXReadingSpot(post: "111", offset: 0)]]
        var buffer = ReadingPositionBuffer()
        for elapsed in [0, 100, 899, 901] {
            let position = NXReadingSpot(post: "222", offset: elapsed)
            buffer.put(position, lane: "following", owner: a)
            if elapsed >= 900 { saved[a]?.merge(buffer.take(for: a)) { _, new in new } }
            saved[a]?.merge(buffer.take(for: a)) { _, new in new }
            precondition(buffer.take(for: b).isEmpty && saved[a]?["following"] == position)
        }
        buffer.put(NXReadingSpot(post: "333", offset: 0), lane: "following", owner: a)
        buffer.clear()
        precondition(buffer.take(for: a).isEmpty)
    }

    private static func snapshotHistory() {
        let url = "https://x.com/author/status/42"
        let photo = "https://pbs.twimg.com/media/fixture?name=small"
        let snapshot = HistoryItem(url: url, title: "Archived", subtitle: "Caption",
                                   authorName: "Author", authorHandle: "author", mediaThumbURLs: [photo])
        var visit = HistoryItem(url: url, title: url)
        let id = visit.id
        visit.fillMissingDetails(from: snapshot)
        precondition(visit.id == id && visit.title == "Archived" && visit.authorName == "Author")
        let key = NXLibraryIndex.Key(owner: UUID(), revision: 1, tab: "图片", query: "caption",
                                     minimum: 0, newest: true, savedRevision: 0)
        let tiles = NXLibraryIndex().tiles(for: key, history: [visit], savedURLs: { [] })
        precondition(tiles.count == 1 && tiles.first?.originals.first?.query == "name=orig")
        visit.subtitle = "Updated"
        let clip = NXClip(id: "c", stream: "https://video.twimg.com/video.mp4", download: "",
                          poster: "https://pbs.twimg.com/ext_tw_video_thumb/poster", duration: 60, position: 23)
        visit.mergeClips(nil, selection: clip)
        visit.fillMissingDetails(from: snapshot)
        precondition(visit.subtitle == "Updated" && visit.mediaThumbURLs == [clip.poster])
        precondition(visit.clips == [clip] && visit.attachedPhotos == [photo])
    }

    private static func storageAndLibrary() async throws {
        let suite = "org.nx.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = BrowsingStorage(defaults: defaults)
        let a = UUID(), b = UUID()
        func read(_ owner: UUID) async -> ([HistoryItem], [HomeFeedSnapshot]) {
            await withCheckedContinuation { continuation in
                store.load(owner) { history, batches in continuation.resume(returning: (history, batches)) }
            }
        }
        var row = HistoryItem(url: "https://x.com/u/status/1", title: "sample", authorName: "A")
        let first = NXClip(id: "a", stream: "https://example.test/a", download: "", poster: "", duration: 100)
        var second = NXClip(id: "b", stream: "https://example.test/b", download: "", poster: "", duration: 130)
        row.mergeClips([first, second], selection: nil)
        let mark = NXPlaybackMark(owner: a, session: UUID(), itemID: row.id, clipID: second.id, source: row.url)
        let oldKey = "nx.history.account.v1." + a.uuidString
        let original = try JSONEncoder().encode([row])
        defaults.set(original, forKey: oldKey)
        second.update(seconds: 83, length: 130, ended: false)
        store.saveProgress(second, mark: mark)
        let (loaded, _) = await read(a)
        precondition(loaded.first?.clips?.map(\.position) == [83, 0])
        precondition(defaults.data(forKey: oldKey) == original, "Progress rewrote full history")
        let (other, _) = await read(b)
        precondition(other.isEmpty)
        let new = HistoryItem(url: "https://x.com/i/status/1", title: "visible during load")
        let merged = BrowsingStorage.merge([new], over: loaded, limit: 400)
        precondition(merged.count == 1 && merged.first?.id == new.id && merged.first?.clips?.first?.resume == 83)
        store.saveHistory(merged, for: a)
        store.saveSnapshots([HomeFeedSnapshot(items: merged)], for: a)
        let (again, saved) = await read(a)
        precondition(again == merged && saved.first?.items == merged)
        precondition(defaults.data(forKey: "nx.history.progress.v1." + a.uuidString) == nil)
        for _ in 0..<20 { store.saveHistory(loaded, for: a); store.saveProgress(second, mark: mark) }
        store.clearHistory(a)
        store.clearSnapshots(a)
        let (cleared, snapshots) = await read(a)
        precondition(cleared.isEmpty && snapshots.isEmpty)
        let index = NXLibraryIndex()
        var calls = 0
        func tiles(_ owner: UUID, _ tab: String, _ version: UInt64) -> [NXTile] {
            let key = NXLibraryIndex.Key(owner: owner, revision: 1, tab: tab, query: "",
                                         minimum: 0, newest: true, savedRevision: version)
            return index.tiles(for: key, history: owner == a ? merged : []) {
                calls += 1
                return [second.stream]
            }
        }
        precondition(tiles(a, "全部", 0).count == 2 && calls == 0)
        for _ in 0..<100 { precondition(tiles(a, "已保存", 1).first?.clip?.id == second.id) }
        precondition(calls == 1)
        precondition(tiles(a, "已保存", 2).count == 1 && calls == 2)
        let changed = NXLibraryIndex.Key(owner: a, revision: 2, tab: "已保存", query: "",
                                         minimum: 0, newest: true, savedRevision: 2)
        let duringPlayback = index.tiles(for: changed, history: merged, playing: true) {
            preconditionFailure("Grid resorted while covered by the player")
        }
        precondition(duringPlayback.count == 1)
        precondition(index.tiles(for: changed, history: merged, savedURLs: { [] }).isEmpty)
        precondition(tiles(b, "已保存", 2).isEmpty)
    }

    private static func scheduling() async throws {
        for capacity in [1, 2] {
            let slots = TransferSlots(capacity)
            var running = 0, peak = 0, completed = 0
            let jobs = (0..<10).map { _ in
                Task { @MainActor in
                    let id = UUID()
                    try await slots.acquire(id)
                    defer { slots.release(id) }
                    running += 1
                    peak = max(running, peak)
                    try await Task.sleep(nanoseconds: 2_000_000)
                    running -= 1
                    completed += 1
                }
            }
            for job in jobs { try await job.value }
            precondition(peak == capacity && completed == 10 && running == 0)
        }
        let slots = TransferSlots(1)
        let background = UUID()
        slots.restore([background])
        let cancelled = Task { @MainActor in
            try await slots.acquire(UUID())
            preconditionFailure("A cancelled waiter started")
        }
        try await Task.sleep(nanoseconds: 2_000_000)
        cancelled.cancel()
        do { try await cancelled.value; preconditionFailure("Did not cancel") }
        catch is CancellationError {}
        slots.forgetRestored(background)
        let id = UUID()
        try await slots.acquire(id)
        slots.release(id)
    }

    private static func transferPolicy() {
        let a = UUID()
        let url = "https://video.twimg.com/ext_tw_video/123/vid/a.mp4"
        let target = GoogleDriveDestination(bindingID: UUID(), clientID: "c", folderName: "demo")
        let other = GoogleDriveDestination(bindingID: target.bindingID, clientID: "c", folderName: "other")
        var record = TransferRecord(ownerID: a, destination: .googleDrive, title: "", fileName: "a.mp4",
                                    sourceURL: url, waiting: .download)
        var attempt = MediaPersistentAttempt(id: UUID(), requiresFreshCookies: false, destination: target)
        func matches(_ owner: UUID, _ source: String, _ folder: GoogleDriveDestination) -> Bool {
            TransferPolicy.matches(record, owner: owner, destination: .googleDrive,
                                   source: source, pinned: target, target: folder)
        }
        precondition(matches(a, "https://video.twimg.com/ext_tw_video/123/pl/v.m3u8", target))
        precondition(!matches(UUID(), url, target) && !matches(a, url, other))
        precondition(!matches(a, "https://video.twimg.com/ext_tw_video/234/vid/a.mp4", target))
        precondition(!TransferPolicy.matches(record, owner: a, destination: .photoLibrary,
                                              source: url, pinned: nil, target: nil))
        precondition(TransferPolicy.queuedRequest(record, attempt: attempt)?.url.absoluteString == url)
        record.sourceURL = url + "?temp=1"
        precondition(TransferPolicy.queuedRequest(record, attempt: attempt) == nil)
        record.sourceURL = url
        for phase in [MediaPersistentAttempt.Phase.sendingDrive, .writingPhotos, .preparingDrive] {
            attempt.phase = phase
            precondition(TransferPolicy.queuedRequest(record, attempt: attempt) == nil)
        }
        attempt = MediaPersistentAttempt(id: UUID(), requiresFreshCookies: true, destination: target)
        precondition(TransferPolicy.queuedRequest(record, attempt: attempt) == nil)
        record.status = .cancelled
        precondition(!matches(a, url, target))
        precondition(TransferIssue.legacy("云盘结果未确认") == .driveUnknown)
        precondition(TransferIssue.legacy("相册结果未确认") == .photosUnknown)
    }

    private static func backgroundTransferPolicy() throws {
        // 1. Daemon / file-staging errors must trigger foreground ephemeral fallback.
        let fallbackErrors: [Error] = [
            URLError(.cannotCreateFile),
            URLError(.cannotOpenFile),
            URLError(.cannotWriteToFile),
            URLError(.cannotMoveFile),
            URLError(.unknown),
            URLError(.backgroundSessionWasDisconnected),
            URLError(.backgroundSessionInUseByAnotherProcess),
            URLError(.backgroundSessionRequiresSharedContainer),
            NSError(domain: NSCocoaErrorDomain, code: CocoaError.Code.xpcConnectionInterrupted.rawValue),
            NSError(domain: NSCocoaErrorDomain, code: CocoaError.Code.xpcConnectionInvalid.rawValue),
            NSError(domain: NSCocoaErrorDomain, code: CocoaError.Code.fileWriteNoPermission.rawValue),
            NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXError.Code.EACCES.rawValue)),
            NSError(
                domain: "CustomDomain",
                code: 99,
                userInfo: [NSUnderlyingErrorKey: URLError(.cannotCreateFile) as NSError]
            )
        ]
        for err in fallbackErrors {
            precondition(MediaBackgroundTransferPolicy.shouldFallbackToForeground(err), "Expected fallback for \(err)")
        }

        // 2. Network, cancellation, and genuine out-of-space errors must NOT trigger daemon fallback.
        let nonFallbackErrors: [Error] = [
            URLError(.cancelled),
            URLError(.timedOut),
            URLError(.notConnectedToInternet),
            URLError(.networkConnectionLost),
            NSError(domain: NSCocoaErrorDomain, code: CocoaError.Code.fileWriteOutOfSpace.rawValue),
            NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXError.Code.ENOSPC.rawValue)),
            NSError(
                domain: NSURLErrorDomain,
                code: URLError.Code.cannotCreateFile.rawValue,
                userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXError.Code.ENOSPC.rawValue))]
            )
        ]
        for err in nonFallbackErrors {
            precondition(!MediaBackgroundTransferPolicy.shouldFallbackToForeground(err), "Unexpected fallback for \(err)")
        }

        // 3. Upload fallback is strictly gated on 0 bytes sent and no response to prevent duplicate Drive files.
        precondition(MediaBackgroundTransferPolicy.canSafelyFallbackUpload(URLError(.cannotCreateFile), bytesSent: 0, hasResponse: false))
        precondition(!MediaBackgroundTransferPolicy.canSafelyFallbackUpload(URLError(.cannotCreateFile), bytesSent: 1, hasResponse: false))
        precondition(!MediaBackgroundTransferPolicy.canSafelyFallbackUpload(URLError(.cannotCreateFile), bytesSent: 0, hasResponse: true))
        precondition(!MediaBackgroundTransferPolicy.canSafelyFallbackUpload(URLError(.timedOut), bytesSent: 0, hasResponse: false))

        // 4. MediaSystemTransfer backward compatibility & recovery decisions.
        let legacyJSON = """
        {"id":"11111111-1111-1111-1111-111111111111","recordID":"22222222-2222-2222-2222-222222222222","attemptID":"33333333-3333-3333-3333-333333333333","stage":"download","sessionID":"org.nx.app.bgtransfer.direct","taskID":7,"startedAt":0,"outcome":"failed"}
        """
        let decodedLegacy = try JSONDecoder().decode(MediaSystemTransfer.self, from: Data(legacyJSON.utf8))
        precondition(decodedLegacy.errorDomain == nil && decodedLegacy.errorCode == nil)
        precondition(!MediaBackgroundTransferPolicy.shouldAutoRecoverDownload(decodedLegacy))
        precondition(MediaBackgroundTransferPolicy.failedRecoveryMessage(for: decodedLegacy) == "系统已报告下载失败，可手动重试。")

        var daemonFailed = decodedLegacy
        let wrappedCannotCreate = NSError(
            domain: "CustomDomain",
            code: 99,
            userInfo: [NSUnderlyingErrorKey: URLError(.cannotCreateFile) as NSError]
        )
        let wrappedIdentity = MediaBackgroundTransferPolicy.recoverableErrorIdentity(for: wrappedCannotCreate)
        precondition(wrappedIdentity.domain == NSURLErrorDomain && wrappedIdentity.code == URLError.Code.cannotCreateFile.rawValue)
        let wrappedNoSpace = NSError(
            domain: NSURLErrorDomain,
            code: URLError.Code.cannotCreateFile.rawValue,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXError.Code.ENOSPC.rawValue))]
        )
        let noSpaceIdentity = MediaBackgroundTransferPolicy.recoverableErrorIdentity(for: wrappedNoSpace)
        precondition(noSpaceIdentity.domain == NSPOSIXErrorDomain && noSpaceIdentity.code == Int(POSIXError.Code.ENOSPC.rawValue))
        daemonFailed.errorDomain = wrappedIdentity.domain
        daemonFailed.errorCode = wrappedIdentity.code
        let roundTripped = try JSONDecoder().decode(MediaSystemTransfer.self, from: JSONEncoder().encode(daemonFailed))
        precondition(MediaBackgroundTransferPolicy.shouldAutoRecoverDownload(roundTripped))
        precondition(MediaBackgroundTransferPolicy.failedRecoveryMessage(for: roundTripped).contains("无法创建临时文件"))

        var httpFailed = decodedLegacy
        httpFailed.statusCode = 403
        precondition(!MediaBackgroundTransferPolicy.shouldAutoRecoverDownload(httpFailed))
        precondition(MediaBackgroundTransferPolicy.failedRecoveryMessage(for: httpFailed).contains("HTTP 403"))

        var uploadFailed = MediaSystemTransfer(
            id: UUID(), recordID: UUID(), attemptID: UUID(), stage: .upload,
            sessionID: "org.nx.app.bgtransfer.direct", taskID: 9, startedAt: Date(),
            outcome: .failed, statusCode: nil, stagedExtension: "mp4",
            errorDomain: NSURLErrorDomain, errorCode: URLError.Code.cannotCreateFile.rawValue
        )
        precondition(!MediaBackgroundTransferPolicy.shouldAutoRecoverDownload(uploadFailed))
        uploadFailed.statusCode = 401
        precondition(MediaBackgroundTransferPolicy.failedRecoveryMessage(for: uploadFailed).contains("HTTP 401"))

        // 5. Session identifiers respect custom sideload bundle IDs while keeping org.nx.app compatible.
        precondition(
            MediaBackgroundTransferPolicy.backgroundSessionIdentifier(bundleID: "org.nx.app", proxyEnabled: false, proxyFingerprint: nil)
                == "org.nx.app.bgtransfer.direct"
        )
        let customProxyID = MediaBackgroundTransferPolicy.backgroundSessionIdentifier(
            bundleID: "org.nx.app.sideload123", proxyEnabled: true, proxyFingerprint: "abcdef123456"
        )
        precondition(customProxyID == "org.nx.app.sideload123.bgtransfer.proxy.abcdef123456")
        precondition(MediaBackgroundTransferPolicy.isProxySessionIdentifier(customProxyID))
        precondition(MediaBackgroundTransferPolicy.isProxySessionIdentifier("org.nx.app.bgtransfer.proxy.112233"))
        precondition(!MediaBackgroundTransferPolicy.isProxySessionIdentifier("org.nx.app.bgtransfer.direct"))

        // 6. Recoverable failed download request allows active non-waiting public video.twimg.com downloads only.
        let owner = UUID()
        let mp4 = "https://video.twimg.com/ext_tw_video/456/pu/vid/avc1/720x1280/clip.mp4?tag=12"
        var activeRec = TransferRecord(
            ownerID: owner, destination: .googleDrive, title: "clip", fileName: "NX_clip.mp4",
            sourceURL: mp4, selectedQuality: .fixed(720), status: .downloading, waiting: nil
        )
        var activeAttempt = MediaPersistentAttempt(id: UUID(), requiresFreshCookies: false)
        precondition(TransferPolicy.queuedRequest(activeRec, attempt: activeAttempt) == nil)
        precondition(TransferPolicy.recoverableFailedDownloadRequest(activeRec, attempt: activeAttempt)?.url.absoluteString == mp4)

        activeAttempt.phase = .sendingDrive
        precondition(TransferPolicy.recoverableFailedDownloadRequest(activeRec, attempt: activeAttempt) == nil)
        activeAttempt = MediaPersistentAttempt(id: UUID(), requiresFreshCookies: true)
        precondition(TransferPolicy.recoverableFailedDownloadRequest(activeRec, attempt: activeAttempt) == nil)
        activeAttempt = MediaPersistentAttempt(id: UUID(), requiresFreshCookies: false)
        activeRec.status = .failed
        precondition(TransferPolicy.recoverableFailedDownloadRequest(activeRec, attempt: activeAttempt) == nil)
    }

    private static func externalVideoStreamPolicyAndRanking() {
        let previewMP4 = SniffedStream(
            url: URL(string: "https://cdn.example.org/assets/preview_thumb.mp4")!,
            referer: "https://example.org/watch/1",
            title: "外链视频",
            source: .video
        )
        let mainHLS = SniffedStream(
            url: URL(string: "https://cdn.example.org/hls/master.m3u8")!,
            referer: "https://example.org/watch/1",
            title: "Main Video",
            source: .network
        )
        let scriptMP4 = SniffedStream(
            url: URL(string: "https://cdn.example.org/v/720p.mp4")!,
            referer: "https://example.org/watch/1",
            title: "外链视频",
            source: .script
        )
        let adPreroll = SniffedStream(
            url: URL(string: "https://ads.doubleclick.net/preroll.mp4")!,
            referer: "https://example.org/watch/1",
            title: "Ad",
            source: .video
        )

        precondition(previewMP4.isLowPriority && !ExternalVideoStreamPolicy.shouldAutoOpen(previewMP4))
        precondition(adPreroll.isLowPriority && !ExternalVideoStreamPolicy.shouldAutoOpen(adPreroll))
        precondition(!mainHLS.isLowPriority && ExternalVideoStreamPolicy.shouldAutoOpen(mainHLS))

        // Main HLS must beat earlier preview MP4 and script hints
        let preferred = ExternalVideoStreamPolicy.preferredStream(in: [adPreroll, previewMP4, scriptMP4, mainHLS])
        precondition(preferred?.url == mainHLS.url)

        // Live video/network source upgrades passive script hint in place without duplication
        var list = [SniffedStream]()
        precondition(ExternalVideoStreamPolicy.merge(scriptMP4, into: &list))
        let upgraded = SniffedStream(
            url: scriptMP4.url,
            referer: scriptMP4.referer,
            title: "Resolved Title",
            source: .video
        )
        precondition(ExternalVideoStreamPolicy.merge(upgraded, into: &list))
        precondition(list.count == 1 && list[0].source == .video && list[0].title == "Resolved Title")

        // Extensionless MIME-based HLS detection
        let mimeHLS = SniffedStream(
            url: URL(string: "https://cdn.example.org/stream/abc123?token=1")!,
            referer: "https://example.org/",
            title: "Stream",
            source: .network,
            mimeType: "application/vnd.apple.mpegurl"
        )
        precondition(mimeHLS.isHLS)
        precondition(ExternalVideoStreamPolicy.isPlayableMediaMIME("application/vnd.apple.mpegurl; charset=utf-8"))
        precondition(ExternalVideoStreamPolicy.isPlayableMediaMIME("video/mp4"))
        precondition(!ExternalVideoStreamPolicy.isPlayableMediaMIME("text/html"))

        // Redirector shorteners & navigation keys
        for shortener in ["t.co", "b23.tv", "youtu.be", "xhslink.com", "dlvr.it", "www.bit.ly"] {
            precondition(ExternalVideoStreamPolicy.isRedirectorHost(shortener))
        }
        precondition(!ExternalVideoStreamPolicy.isRedirectorHost("example.org"))
        precondition(
            ExternalVideoStreamPolicy.pageNavigationKey(for: URL(string: "https://example.org/v/1?a=2#top")!)
                == ExternalVideoStreamPolicy.pageNavigationKey(for: URL(string: "https://example.org/v/1?a=2#sec")!)
        )
        precondition(
            ExternalVideoStreamPolicy.displayLabel(for: mainHLS, index: 0).contains("HLS")
                && ExternalVideoStreamPolicy.displayLabel(for: mainHLS, index: 0).contains("master.m3u8")
        )

        // Commit retention keeps direct navigationAction/navigationResponse media streams for the
        // newly committed URL while clearing stale streams from the previous page.
        let directMimeStream = SniffedStream(
            url: URL(string: "https://cdn.example.org/watch/direct_mime")!,
            referer: "https://cdn.example.org/page1",
            title: "Direct MIME",
            source: .network,
            mimeType: "video/mp4"
        )
        let retainedOnDirectMedia = ExternalVideoStreamPolicy.streamsRetainedAcrossCommit(
            previous: [mainHLS, directMimeStream],
            committedURL: URL(string: "https://CDN.example.org/watch/direct_mime#play")!
        )
        precondition(retainedOnDirectMedia == [directMimeStream])

        let retainedOnNewHTMLPage = ExternalVideoStreamPolicy.streamsRetainedAcrossCommit(
            previous: [mainHLS, directMimeStream],
            committedURL: URL(string: "https://cdn.example.org/page2")!
        )
        precondition(retainedOnNewHTMLPage.isEmpty)
    }

    private static func crashHardeningRegressions() async throws {
        // 1. HLSMasterRewriteLoader repeated/concurrent cancelAll never invalidates a shared URLSession.
        let callbackQueue = DispatchQueue(label: "test.hls.callback")
        for _ in 0..<8 {
            let loader = HLSMasterRewriteLoader(quality: .high, callbackQueue: callbackQueue)
            loader.cancelAll()
            loader.cancelAll()
        }

        // 2. TransferSlots.acquire with an already-cancelled Task immediately throws without leaking a waiter.
        let slots = TransferSlots(1)
        let blocker = UUID()
        try await slots.acquire(blocker)
        let preCancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            try await slots.acquire(UUID())
            preconditionFailure("Pre-cancelled acquire must throw")
        }
        do {
            try await preCancelled.value
            preconditionFailure("Expected CancellationError")
        } catch is CancellationError {}
        slots.release(blocker)
        let after = UUID()
        try await slots.acquire(after)
        slots.release(after)

        // 3. BrowsingStorage interleaved saveHistory + clearHistory stays serialized without resurrecting files.
        let suiteName = "nx.test.browsing.crash.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dir)
        }
        let storage = BrowsingStorage(defaults: defaults, storageDirectory: dir)
        let owner = UUID()
        for i in 0..<12 {
            let item = HistoryItem(
                url: "https://x.com/alice/status/\(1000 + i)",
                title: "Post \(i)",
                subtitle: "Body \(i)",
                kind: .tweet
            )
            storage.saveHistory([item], for: owner)
            storage.clearHistory(owner)
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            storage.afterWrites { continuation.resume() }
        }
        let reloaded = await withCheckedContinuation { (continuation: CheckedContinuation<[HistoryItem], Never>) in
            storage.load(owner) { items, _ in continuation.resume(returning: items) }
        }
        precondition(reloaded.isEmpty, "Cleared browsing history must not be resurrected by queued saves")
    }

    private static func sharedMediaCoreAndPlatformCapabilityPolicy() {
        // 1. Shared owner-keyed AVAudioSession arbiter eliminates teardown/startup races between players.
        var arbiter = NXAudioSessionArbiter()
        let readerOwner = UUID()
        let externalOwner = UUID()
        precondition(arbiter.effectiveMode == .inactive)
        precondition(arbiter.setMode(.mutedMix, owner: readerOwner) == .mutedMix)
        precondition(arbiter.setMode(.mutedMix, owner: readerOwner) == nil, "Idempotent mode must be a no-op")
        // External fullscreen player starts audible playback while timeline inline player is muted.
        precondition(arbiter.setMode(.audiblePlayback, owner: externalOwner) == .audiblePlayback)
        // Reader upgrades to audible before external player finishes tearing down.
        precondition(arbiter.setMode(.audiblePlayback, owner: readerOwner) == nil)
        precondition(arbiter.release(owner: externalOwner) == nil, "Releasing outgoing player must not deactivate audio while reader is active")
        // Reader drops back to muted mix, then releases completely.
        precondition(arbiter.setMode(.mutedMix, owner: readerOwner) == .mutedMix)
        precondition(arbiter.release(owner: readerOwner) == .inactive)
        precondition(arbiter.release(owner: readerOwner) == nil)

        // 2. Shared media clock formatting and speed presets.
        precondition(NXMediaFormatting.standardSpeeds == [0.75, 1.0, 1.25, 1.5, 2.0])
        precondition(NXMediaFormatting.clock(.nan) == "0:00")
        precondition(NXMediaFormatting.clock(-5) == "0:00")
        precondition(NXMediaFormatting.clock(65.9) == "1:05")
        precondition(NXMediaFormatting.clock(3661) == "61:01")

        // 3. iOS 16.0+ capability fallbacks vs iOS 17+ features.
        let a = UUID()
        let b = UUID()
        precondition(!NXPlatformCapabilityPolicy.supportsMultiAccountContainers(majorOSVersion: 16))
        precondition(!NXPlatformCapabilityPolicy.supportsBuiltInProxy(majorOSVersion: 16))
        precondition(!NXPlatformCapabilityPolicy.effectiveProxyEnabled(requested: true, majorOSVersion: 16))
        precondition(!NXPlatformCapabilityPolicy.canSwitchAccount(from: a, to: b, availableIDs: [a, b], majorOSVersion: 16))
        precondition(NXPlatformCapabilityPolicy.visibleAccountIDs(all: [a, b], active: a, majorOSVersion: 16) == [a])

        precondition(NXPlatformCapabilityPolicy.supportsMultiAccountContainers(majorOSVersion: 17))
        precondition(NXPlatformCapabilityPolicy.supportsBuiltInProxy(majorOSVersion: 17))
        precondition(NXPlatformCapabilityPolicy.effectiveProxyEnabled(requested: true, majorOSVersion: 17))
        precondition(!NXPlatformCapabilityPolicy.effectiveProxyEnabled(requested: false, majorOSVersion: 17))
        precondition(NXPlatformCapabilityPolicy.canSwitchAccount(from: a, to: b, availableIDs: [a, b], majorOSVersion: 17))
        precondition(!NXPlatformCapabilityPolicy.canSwitchAccount(from: a, to: a, availableIDs: [a, b], majorOSVersion: 17))
        precondition(NXPlatformCapabilityPolicy.visibleAccountIDs(all: [a, b], active: a, majorOSVersion: 17) == [a, b])

        // 4. Settings search supports both Chinese and English queries.
        precondition(NXSetting.search("proxy").contains(.proxy))
        precondition(NXSetting.search("cache").contains(.cache))
        precondition(NXSetting.search("super resolution").contains(.superResolution))
        precondition(NXSetting.search("translation").contains(.translation))
        precondition(NXSetting.search("theme").contains(.appearance))

        // 5. Native tab customization filters out web-only routes and guarantees .home retention.
        let filteredTabs = XTabRoute.nativeTabs(from: [.messages, .bookmarks, .lists, .profile, .settings])
        precondition(filteredTabs == [.home, .bookmarks, .profile], "Native tabs must retain .home and drop web-only routes")
        let orderedTabs = XTabRoute.nativeTabs(from: [.profile, .home, .notifications, .explore, .bookmarks])
        precondition(orderedTabs == [.profile, .home, .notifications, .explore, .bookmarks])
        precondition(BrowsingEnhancements().preferFollowingTab == false, "Default home lane should be For You (recommended)")
    }
}
