import Foundation

// Compiled with the production sources in CI; no simulator, network, or credentials are needed.
@main
struct CoreRegressionTests {
    private struct Regression: Error, CustomStringConvertible {
        let description: String
    }

    static func main() async throws {
        try sortingUsesPeakBandwidthRegardlessOfAttributeOrder()
        try prioritizingPreservesVariantsWithSharedURI()
        try mediaPlaylistStillRewritesRelativeURIs()
        try translationIdentityUsesTheExactHTTPSEndpoint()
        try bingTranslationRequestAndReply()
        try googleTranslationDefaultsAndLegacySettings()
        try googleTranslationRequestAndReply()
        try googleCloudIsOptIn()
        try googleRateLimits()
        try localizedStoryTitles()
        try mediaCookiesStayWithinOriginPathAndExpiry()
        try legacyEngineSelectionDoesNotResetWebPreferences()
        try stableTweetIdentity()
        try snapshotReplacement()
        try sameNameRequiresEvidence()
        try legacySnapshotsAndTransfers()
        try qualityLabelsKeepStorage()
        try mediaIdentityAndRoundTrip()
        try savedLinksStripUnrelatedParams()
        try progressIsPerClip()
        try appearanceIsPortable()
        try runtimeIdentifiersIsolateDistinctBundleIDs()
        print("22 NX core regression tests passed")
        try await OptimizationRegressionTests.run()
        try await ReaderRegressionTests.run()
    }

    private static func expect<T: Equatable>(_ actual: T, _ expected: T, _ name: String) throws {
        guard actual == expected else {
            throw Regression(description: "\(name): expected \(expected), got \(actual)")
        }
    }

    private static func require<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw Regression(description: "\(name): missing value") }
        return value
    }

    private static func legacyEngineSelectionDoesNotResetWebPreferences() throws {
        for archivedEngine in ["纯原生引擎", "增强网页模式"] {
            let archivedSettings: [String: Any] = [
                "clientEngine": archivedEngine,
                "hidePromotedTweets": false,
                "preferFollowingTab": true,
                "useNativeVideoPlayer": false,
                "recordBrowsingHistory": false,
                "recordHomeSnapshots": false,
                "navigationStyle": NavigationChromeStyle.floatingCapsule.rawValue
            ]
            let previous = try JSONSerialization.data(withJSONObject: archivedSettings)
            let settings = try JSONDecoder().decode(BrowsingEnhancements.self, from: previous)
            try expect(settings.hidePromotedTweets, false, "preserves the ad preference")
            try expect(settings.preferFollowingTab, true, "preserves the preferred web timeline")
            try expect(settings.useNativeVideoPlayer, false, "preserves the shared player preference")
            try expect(settings.recordBrowsingHistory, false, "preserves browsing history privacy")
            try expect(settings.recordHomeSnapshots, false, "preserves home snapshot privacy")
            try expect(settings.navigationStyle, .floatingCapsule, "preserves web navigation style")
            let legacyNavData = try JSONSerialization.data(withJSONObject: ["navigationStyle": "原生底栏（旧版）"])
            let legacyNav = try JSONDecoder().decode(BrowsingEnhancements.self, from: legacyNavData)
            try expect(legacyNav.navigationStyle, .nativeTabBar, "decodes legacy native tab bar label")
            try expect(settings.preferForegroundTransfer, false, "defaults foreground transfer off for legacy settings")
            var updated = settings
            updated.preferForegroundTransfer = true
            let updatedData = try JSONEncoder().encode(updated)
            let updatedRestored = try JSONDecoder().decode(BrowsingEnhancements.self, from: updatedData)
            try expect(updatedRestored.preferForegroundTransfer, true, "round-trips foreground transfer setting")
            let saved = try JSONEncoder().encode(settings)
            let object = try require(try JSONSerialization.jsonObject(with: saved) as? [String: Any],
                                     "Web browsing settings object")
            try expect(object["clientEngine"] == nil, true, "obsolete engine choice is not stored again")
            let restored = try JSONDecoder().decode(BrowsingEnhancements.self, from: saved)
            try expect(restored, settings, "remaining preferences round-trip")
        }
    }

    private static let playlistURL = URL(string: "https://media.example.test/streams/master.m3u8")!

    private static func rewriting(_ playlist: String, quality: VideoQualityPreference = .high) -> String {
        HLSPlaylistHelper.rewriteMasterPlaylist(
            playlist, baseURL: playlistURL, quality: quality, urlTransform: { $0 }
        )
    }

    private static func sortingUsesPeakBandwidthRegardlessOfAttributeOrder() throws {
        let playlist = """
        #EXTM3U
        #EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=8000000,RESOLUTION=1280x720,BANDWIDTH=1500000
        low.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=6000000,RESOLUTION=1280x720,CODECS="avc1,mp4a"
        hi.m3u8
        #EXT-X-STREAM-INF:RESOLUTION=1280x720,X-LABEL="sample,BANDWIDTH=99000000,tail",BANDWIDTH=3000000
        middle.m3u8
        """
        let paths = rewriting(playlist).split(separator: "\n")
            .filter { $0.hasPrefix("https://") }.map { URL(string: String($0))!.lastPathComponent }
        try expect(paths, ["hi.m3u8", "middle.m3u8", "low.m3u8"], "equal-resolution bandwidth order")
    }

    private static func prioritizingPreservesVariantsWithSharedURI() throws {
        let playlist = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=9500000,RESOLUTION=1920x1080
        full.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=4500000,RESOLUTION=1280x720
        shared.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=1300000,RESOLUTION=854x480
        shared.m3u8
        """
        for (quality, firstBitrate) in [(VideoQualityPreference.autoFast, 4_500_000), (.dataSaver, 1_300_000)] {
            let rewritten = rewriting(playlist, quality: quality)
            let tags = rewritten.split(separator: "\n").filter { $0.hasPrefix("#EXT-X-STREAM-INF:") }
            try expect(tags.count, 3, "preserve variants that share a playlist URI")
            try expect(tags.first?.contains("BANDWIDTH=\(firstBitrate),"), true, "preferred quality first")
        }
    }

    private static func mediaPlaylistStillRewritesRelativeURIs() throws {
        let playlist = """
        #EXTM3U
        #EXT-X-MAP:URI="init.mp4"
        #EXTINF:6.0,
        clip.ts
        """
        let rewritten = rewriting(playlist)
        try expect(rewritten.contains(#"URI="https://media.example.test/streams/init.mp4""#), true, "map URI")
        try expect(rewritten.split(separator: "\n").last, "https://media.example.test/streams/clip.ts", "segment URI")
    }

    private static func translationIdentityUsesTheExactHTTPSEndpoint() throws {
        func endpoint(_ base: String) -> AITranslationEndpoint? {
            AITranslationEndpoint(config: TranslationConfig(provider: .custom, baseURL: base))
        }

        let standard = try require(endpoint("https://ai.example.test/v1/"), "translation endpoint")
        let explicit443 = try require(endpoint("https://ai.example.test:443/v1/chat/completions"), "default port")
        let differentPort = try require(endpoint("https://ai.example.test:8443/v1"), "custom port")
        let differentPath = try require(endpoint("https://ai.example.test/custom"), "custom path")
        try expect(standard.keychainAccount, explicit443.keychainAccount, "same HTTPS endpoint")
        try expect(standard.keychainAccount != differentPort.keychainAccount, true, "keys separated by port")
        try expect(standard.keychainAccount != differentPath.keychainAccount, true, "keys separated by path")
        try expect(endpoint("http://ai.example.test/v1"), nil, "reject insecure translation endpoints")
    }

    private static func bingTranslationRequestAndReply() throws {
        let message = "A+B & C=?\n你好 🎉"
        let fixedConfig = TranslationConfig(provider: .bingTranslate, baseURL: "https://unrelated.example")
        let endpoint = try require(AITranslationEndpoint(config: fixedConfig), "Bing endpoint")
        try expect(endpoint.url.absoluteString, AIProvider.bingTranslate.defaultBaseURL, "fixed Bing endpoint")
        try expect(AIProvider.bingTranslate.requiresAPIKey, false, "Bing is keyless")
        try expect(AIProvider.bingTranslate.supportsSummary, false, "Bing is translation-only")

        for (target, code) in zip(BingTranslate.languages, ["zh-Hans", "zh-Hant", "en", "ja", "ko"]) {
            let page = try require(BingTranslate.page(text: message, target: target), "user initiated Bing page")
            try expect(page.host, "www.bing.com", "web fallback uses Bing")
            try expect(page.scheme, "https", "Bing web fallback requires HTTPS")
            let query = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems
            try expect(query?.first(where: { $0.name == "text" })?.value, message, "Bing page round trip")
            try expect(query?.first(where: { $0.name == "to" })?.value, code, "Bing page target language")
            try expect(page.query?.contains("+"), false, "encode literal plus in Bing page")

            let request = try require(BingTranslate.request(text: message, target: target), "Bing request")
            try expect(request.httpMethod, "POST", "send Bing text in body")
            try expect(request.url?.host, "edge.microsoft.com", "exact Bing Edge host")
            try expect(request.url?.query?.contains("to=" + code), true, "Bing target language")
            try expect(request.url?.query?.contains("text="), false, "Bing URL has no text")
            try expect(request.httpShouldHandleCookies, false, "Bing cookie free")
            try expect(request.value(forHTTPHeaderField: "Authorization"), nil, "Bing keyless")
            try expect(request.value(forHTTPHeaderField: "User-Agent")?.contains("Safari"), true, "Bing browser UA")
            let payload = try JSONDecoder().decode([String].self, from: request.httpBody ?? Data())
            try expect(payload, [message], "Bing JSON array body round trip")
        }

        let sample = Data(#"[{"detectedLanguage":{"language":"en","score":0.95},"translations":[{"text":"第一行\n第二行","to":"zh-Hans"}]}]"#.utf8)
        try expect(BingTranslate.decode(sample), "第一行\n第二行", "decode Bing translation")
        try expect(BingTranslate.decode(Data(#"[{"translations":[]}]"#.utf8)), nil, "reject empty Bing translations")
        try expect(BingTranslate.decode(Data(#"[{"translations":[{"text":"   "}]}]"#.utf8)), nil, "reject blank Bing translation")
        try expect(BingTranslate.decode(Data("not json".utf8)), nil, "reject malformed Bing reply")

        let long = String(repeating: "这是一个句子。👩🏽‍💻\n", count: 700)
        try expect(BingTranslate.page(text: long, target: "简体中文"), nil, "chunk before opening Bing website")
        let chunks = BingTranslate.chunks(long)
        try expect(chunks.allSatisfy { $0.utf16.count <= 4000 }, true, "bound Bing chunks")
        try expect(chunks.joined(), long, "preserve Bing text across chunks")
    }

    private static func googleTranslationDefaultsAndLegacySettings() throws {
        var config = TranslationConfig()
        try expect(config.provider, .bingTranslate, "new installs use Microsoft Bing Translate")
        try expect(config.exploreTitleLanguage, "zh-cn", "Chinese Explore titles")
        config.targetLanguage = "繁體中文"
        try expect(config.exploreTitleLanguage, "zh-tw", "traditional Chinese titles")
        config.translateExploreTitles = false
        let saved = try JSONDecoder().decode(TranslationConfig.self, from: JSONEncoder().encode(config))
        try expect(saved.exploreTitleLanguage, "", "opt out survives relaunch")
        let legacy = #"{"provider":"openai","baseURL":"https://ai.example.test/v1","model":"custom","targetLanguage":"English","customPrompt":"keep"}"#
        let original = try JSONDecoder().decode(TranslationConfig.self, from: Data(legacy.utf8))
        try expect(original.provider, .openai, "preserve saved provider")
        try expect(original.exploreTitleLanguage, "zh-cn", "X titles independent from AI provider")
        try expect(original.customPrompt, "keep", "preserve user prompt")
        try expect(AITranslationEndpoint(config: original)?.url.absoluteString,
                   "https://ai.example.test/v1/chat/completions", "retain configured URL")
        let savedGoogle = #"{"provider":"googleTranslate","baseURL":"https://translate.googleapis.com/translate_a/single","model":"","targetLanguage":"简体中文","customPrompt":""}"#
        let googleDecoded = try JSONDecoder().decode(TranslationConfig.self, from: Data(savedGoogle.utf8))
        try expect(googleDecoded.provider, .googleTranslate, "preserve saved Google Translate preference")
    }

    private static func googleTranslationRequestAndReply() throws {
        let message = "A+B & C=?\n你好 🎉"
        for (target, code) in zip(GoogleTranslate.languages, ["zh-CN", "zh-TW", "en", "ja", "ko"]) {
            let page = try require(GoogleTranslate.page(text: message, target: target), "user initiated page")
            try expect(page.host, "translate.google.com", "web fallback uses Google")
            try expect(page.scheme, "https", "web fallback requires HTTPS")
            let query = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems
            try expect(query?.first(where: { $0.name == "text" })?.value, message, "page round trip")
            try expect(query?.first(where: { $0.name == "tl" })?.value, code, "page target language")
            try expect(page.query?.contains("+"), false, "encode literal plus in page")
            let request = try require(GoogleTranslate.request(text: message, target: target), "request")
            try expect(request.httpMethod, "POST", "send text in body")
            try expect(request.url?.host, "translate.googleapis.com", "exact translate host")
            try expect(request.url?.query?.contains("tl=" + code), true, "target language")
            try expect(request.url?.query?.contains("q="), false, "URL has no text")
            try expect(request.httpShouldHandleCookies, false, "cookie free")
            try expect(request.value(forHTTPHeaderField: "Authorization"), nil, "keyless")
            try expect(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded; charset=utf-8", "UTF-8 form header")
            try expect(request.value(forHTTPHeaderField: "User-Agent")?.contains("Safari"), true, "browser UA")
            let form = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            try expect(form.contains("%2B"), true, "encode literal plus")
            try expect(form.replacingOccurrences(of: "+", with: " ").removingPercentEncoding,
                       "q=" + message, "form round trip")

            let fallback = try require(GoogleTranslate.fallbackRequest(text: message, target: target), "Google fallback request")
            try expect(fallback.httpMethod, "POST", "fallback sends text in body")
            try expect(fallback.url?.host, "clients5.google.com", "same-vendor Google fallback host")
            try expect(fallback.url?.query?.contains("tl=" + code), true, "fallback target language")
            try expect(fallback.url?.query?.contains("q="), false, "fallback URL has no text")
            try expect(fallback.httpShouldHandleCookies, false, "fallback cookie free")
            try expect(fallback.value(forHTTPHeaderField: "X-Goog-Api-Key"), nil, "fallback keyless")
            let fallbackForm = String(decoding: fallback.httpBody ?? Data(), as: UTF8.self)
            try expect(fallbackForm.replacingOccurrences(of: "+", with: " ").removingPercentEncoding,
                       "q=" + message, "fallback form round trip")
        }
        let data = Data(#"{"sentences":[{"trans":"第一行\n"},{"trans":"第二行"}]}"#.utf8)
        try expect(GoogleTranslate.decode(data), "第一行\n第二行", "preserve all rows")
        let withTranslit = Data(#"{"sentences":[{"trans":"你好"},{"src_translit":"hello"}]}"#.utf8)
        try expect(GoogleTranslate.decode(withTranslit), "你好", "ignore metadata entries without trans")
        try expect(GoogleTranslate.decode(Data(#"{"sentences":[{}]}"#.utf8)), nil, "reject incomplete response")
        try expect(GoogleTranslate.decodeFallback(Data(#"[["你好世界！","en"]]"#.utf8)), "你好世界！", "decode clients5 pair response")
        try expect(GoogleTranslate.decodeFallback(Data(#"["你好世界！"]"#.utf8)), "你好世界！", "decode clients5 string array")
        try expect(GoogleTranslate.decodeFallback(Data(#"[[]]"#.utf8)), nil, "reject empty clients5 response")
        let long = String(repeating: "这是一个句子。👩🏽‍💻\n", count: 700)
        try expect(GoogleTranslate.page(text: long, target: "简体中文"), nil, "chunk before opening website")
        let chunks = GoogleTranslate.chunks(long)
        try expect(chunks.allSatisfy { $0.utf16.count <= 4000 }, true, "bound requests")
        try expect(chunks.joined(), long, "don't split characters")
    }

    private static func googleCloudIsOptIn() throws {
        let config = TranslationConfig(provider: .googleCloudTranslation, baseURL: "https://unrelated.example")
        let endpoint = try require(AITranslationEndpoint(config: config), "Cloud Translation endpoint")
        let request = try require(GoogleTranslate.cloudRequest(text: "A&B", target: "简体中文", key: "fixture"), "Cloud Translation request")
        try expect(endpoint.url, request.url, "use only the configured endpoint identity")
        try expect(request.url?.host, "translation.googleapis.com", "fixed Cloud Translation host")
        try expect(request.url?.query, nil, "no key or text in URL")
        try expect(request.value(forHTTPHeaderField: "X-Goog-Api-Key"), "fixture", "separate Cloud header")
        try expect(GoogleTranslate.request(text: "A", target: "简体中文")?.value(forHTTPHeaderField: "X-Goog-Api-Key"),
                   nil, "never attach a Cloud key to the web service")
        try expect(GoogleTranslate.cloudRequest(text: "A", target: "简体中文", key: ""), nil, "no implicit Cloud usage")
        let body = try JSONDecoder().decode([String:String].self, from: request.httpBody ?? Data())
        try expect(body, ["q":"A&B","target":"zh-CN","format":"text"], "send plain text")
        let sample = Data(#"{"data":{"translations":[{"translatedText":"测试"}]}}"#.utf8)
        try expect(GoogleTranslate.decodeCloud(sample), "测试", "read Cloud translation")
        try expect(GoogleTranslate.decode(sample), nil, "web service is separate")
    }

    private static func googleRateLimits() throws {
        let now = Date(timeIntervalSince1970: 0)
        try expect(GoogleTranslate.retryDate(header: nil, now: now), now.addingTimeInterval(60), "429 cooldown")
        try expect(GoogleTranslate.retryDate(header: "180", now: now), now.addingTimeInterval(180), "429 seconds")
        try expect(GoogleTranslate.retryDate(header: "Thu, 01 Jan 1970 00:05:00 GMT", now: now),
                   now.addingTimeInterval(300), "429 HTTP date")
    }

    private static func localizedStoryTitles() throws {
        let request = try require(XExploreTitle.request(id: "123456789", language: "zh-cn"), "story request")
        try expect(request.url?.absoluteString, "https://x.com/i/trending/123456789?lang=zh-cn", "public story URL")
        try expect(request.httpShouldHandleCookies, false, "no cookies for public titles")
        for id in ["1", "/home", "123456789?tag=test", "１２３４５６７８", String(repeating: "1", count: 25)] {
            try expect(XExploreTitle.request(id: id, language: "zh-cn"), nil, "reject invalid story")
        }
        try expect(XExploreTitle.request(id: "123456789", language: "zh-cn&x=test"), nil, "reject invalid locale")
        try expect(XExploreTitle.parse("<head><title>新片 &amp; &#39;首映&#39; / X</title>"),
                   "新片 & '首映'", "use Chinese title without site suffix")
        try expect(XExploreTitle.parse("<title>&amp;amp;TEAM 新片 / X</title>"), "&TEAM 新片", "nested entity")
        for raw in ["<title>Original / X</title>","<title>未完成","<title>X</title>","<title>文字<script> / X</title>"] {
            try expect(XExploreTitle.parse(raw), nil, "keep original title for unusable HTML")
        }
    }

    private static func mediaCookiesStayWithinOriginPathAndExpiry() throws {
        let now = Date()
        let requestedExpiration = now.addingTimeInterval(24 * 60 * 60)
        let cookie = try require(HTTPCookie(properties: [
            .name: "sample", .value: "fixture", .domain: "media.example.test",
            .path: "/streams", .secure: "TRUE", .version: "0", .expires: requestedExpiration,
        ]), "test cookie")
        // Foundation may normalize the requested date. Test the cookie it actually created.
        let expiration = try require(cookie.expiresDate, "effective cookie expiration")
        try expect(expiration > now, true, "fixture expires in the future")
        try expect(cookie.isSecure, true, "fixture uses a secure cookie")
        let scoped = try require(MediaRequestCredentials(cookies: [cookie], for: playlistURL), "scoped cookie")
        let justBefore = expiration.addingTimeInterval(-1)
        let fixtureScope = "host=\(cookie.domain) path=\(cookie.path) expiry=\(expiration) clock=\(justBefore)"
        try expect(scoped.cookieHeader(for: playlistURL, now: justBefore), "sample=fixture", "matching scope (\(fixtureScope))")
        try expect(scoped.cookieHeader(for: playlistURL, now: expiration), nil, "expiration boundary")
        for url in [
            "https://other.example.test/streams/master.m3u8",
            "https://media.example.test:8443/streams/master.m3u8",
            "https://media.example.test/streams-other/master.m3u8",
            "http://media.example.test/streams/master.m3u8",
        ] {
            try expect(scoped.cookieHeader(for: URL(string: url)!, now: justBefore), nil, "out of scope: \(url)")
        }
    }

    private static func stableTweetIdentity() throws {
        try expect(NXRecordPolicy.key("https://x.com/i/web/status/123"), NXRecordPolicy.key("https://x.com/test/status/123?x=1"), "same post")
        try expect(NXRecordPolicy.key("https://example.test/test/status/123"), "https://example.test/test/status/123", "external page")
    }

    private static func snapshotReplacement() throws {
        let a = HistoryItem(url: "https://x.com/a/status/1", title: "one")
        let b = HistoryItem(url: "https://x.com/a/status/2", title: "two")
        try expect(NXRecordPolicy.shouldArchive([a], []), false, "no failed refresh")
        try expect(NXRecordPolicy.shouldArchive([a], [a,b]), false, "only enriched")
        try expect(NXRecordPolicy.shouldArchive([a,b], [b,a]), true, "new order")
    }

    private static func sameNameRequiresEvidence() throws {
        let hash = String(repeating: "a", count: 64)
        try expect(NXDriveMatch.compare(bytes: 8, hash: hash, remoteBytes: 8, remoteHash: hash), .identical, "identical")
        try expect(NXDriveMatch.compare(bytes: 8, hash: hash, remoteBytes: 9, remoteHash: hash), .different, "size")
        try expect(NXDriveMatch.compare(bytes: 8, hash: hash, remoteBytes: 8, remoteHash: nil), .uncertain, "unknown")
        try expect(NXDriveMatch.compare(bytes: 8, hash: hash, remoteBytes: 8,
                                        remoteHash: String(repeating: "b", count: 64)), .different, "same size")
    }

    private static func legacySnapshotsAndTransfers() throws {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let batch = HomeFeedSnapshot(items: [])
        let old = try decoder.decode(HomeFeedSnapshot.self, from: encoder.encode(batch))
        try expect(old.lane, nil, "unknown lane")
        var task = TransferRecord(destination: .photoLibrary, title: "", fileName: "a.mp4", sourceURL: "")
        let previous = try decoder.decode(TransferRecord.self, from: encoder.encode(task))
        try expect(previous.ownerID, nil, "unknown owner")
        task.bytesTransferred = 1024
        try expect(task.progressLabel, "总量未知", "byte progress")
    }

    private static func qualityLabelsKeepStorage() throws {
        try expect(BrowsingEnhancements().videoQuality, .high, "default video quality is extreme original")
        try expect(VideoQualityPreference.allCases.first, .high, "extreme original listed first")
        try expect(VideoQualityPreference.high.shortLabel, "极致原画", "extreme original label")
        let empty = try JSONDecoder().decode(BrowsingEnhancements.self, from: Data("{}".utf8))
        try expect(empty.videoQuality, .high, "missing key defaults to extreme original")
        for option in VideoQualityPreference.allCases {
            let saved = try JSONEncoder().encode(option.rawValue)
            try expect(try JSONDecoder().decode(VideoQualityPreference.self, from: saved), option, "storage")
        }
    }

    private static func mediaIdentityAndRoundTrip() throws {
        let a = "https://video.twimg.com/ext_tw_video/123456789/player.m3u8?tag=10"
        let b = "https://video.twimg.com/ext_tw_video/123456789/vid/720/test.mp4"
        try expect(NXClip.identity(stream:a,hint:""),NXClip.identity(stream:b,hint:""),"same CDN segment")
        try expect(NXClip.safeURL(b+"?token=private"),"","sensitive link")
        var item = HistoryItem(url:"https://x.com/test/status/5",title:"two clips")
        let clip = NXClip(id:"b",stream:b,download:b,poster:"b.jpg",duration:90)
        let photo = "https://pbs.twimg.com/media/first.jpg?name=small"
        item.mediaThumbURLs = [photo, photo, "https://example.test/media/bad.jpg"]
        item.mergeClips(nil,selection:clip)
        let old = try JSONDecoder().decode(HistoryItem.self,from:JSONEncoder().encode(item))
        try expect(HistoryItem.isPhoto(photo + "&token=bad"),false,"no signed photos")
        try expect(HistoryItem.isPhoto("https://pbs.twimg.com/media/test?format=jpg&name=small"),true,"photo thumbnail")
        try expect(old.attachedPhotos, [photo], "mixed media kept separately")
        try expect(old.mediaThumbURLs, [clip.poster], "photos never replace the selected cover")
        try expect(old.clips?.first?.stream,b,"saved segment")
        try expect(old.mediaThumbURLs,["b.jpg"],"correct cover")
        let legacy = try JSONDecoder().decode(HistoryItem.self,from:Data(#"{"url":"https://x.com/test/status/2"}"#.utf8))
        try expect(legacy.clips,nil,"legacy")
    }

    private static func savedLinksStripUnrelatedParams() throws {
        try expect(NXSavedLink.clean("https://x.com/test/status/14?temp=1"),"https://x.com/i/status/14","clean post")
        try expect(NXSavedLink.clean("https://x.com/search?q=cat&token=abc"),"https://x.com/search?q=cat","query allowlist")
        try expect(NXSavedLink(title:"L",address:"https://x.com/i/lists/123",icon:"pin").listLane,"list/123","pinned list")
        try expect(NXSavedLink.clean("https://x.com/messages/11"),nil,"private page")
        try expect(NXSavedLink.clean("https://example.com/home"),nil,"foreign URL")
    }

    private static func progressIsPerClip() throws {
        var a = NXClip(id:"a",stream:"a",download:"a",poster:"a.jpg",duration:150)
        let b = NXClip(id:"b",stream:"b",download:"b",poster:"b.jpg",duration:80)
        a.update(seconds:83,length:150,ended:false)
        let next = NXClip.selecting(b,in:[a])
        try expect(next.first?.resume,0,"new video")
        try expect(next.last?.resume,83,"other segment retained")
        a.update(seconds:150,length:150,ended:true)
        try expect(a.resume,0,"already watched")
    }

    private static func appearanceIsPortable() throws {
        let file = NXAppearanceFile(BrowsingEnhancements(),NXReader())
        let encoded = try JSONEncoder().encode(file)
        let config = try JSONDecoder().decode(NXAppearanceFile.self,from:encoded)
        try expect(config.valid,true,"style valid")
        let fields = try JSONSerialization.jsonObject(with:encoded) as! [String:Any]
        try expect(Set(fields.keys),Set(["schema","accent","scheme","size","line","chrome","tabs","labels","compact","black","serif","rounded","spacing"]),"only appearance fields")
        let legacyReader = try JSONDecoder().decode(
            NXReader.self,
            from: Data(#"{"resumeVideo":true,"seekStep":15,"scrub":true,"repeatVideo":false,"rememberPosition":false,"iPadSidebar":false,"markRead":true,"hideRead":true,"feed":"media","bodyOnly":false,"language":"zh","mutedHandles":"@a","hideCounts":false,"compact":false,"black":false,"serif":false,"roundMedia":true,"automatic":false,"autoLanguage":"en","dailyLimit":30,"quickAction":"off","spacing":10}"#.utf8)
        )
        try expect(legacyReader.feed, .media, "legacy reader ignores removed read flags")
        try expect(legacyReader.rememberPosition, false, "legacy reader preserves position preference")
        try expect(legacyReader.seekStep, 15, "legacy reader preserves seek step")
    }

    private static func runtimeIdentifiersIsolateDistinctBundleIDs() throws {
        // Default / nil bundle IDs preserve public NX backward compatibility.
        try expect(KeychainStore.serviceIdentifier(bundleID: nil), "org.nx.app.secrets", "nil bundle keychain fallback")
        try expect(KeychainStore.serviceIdentifier(bundleID: "   "), "org.nx.app.secrets", "blank bundle keychain fallback")
        try expect(KeychainStore.serviceIdentifier(bundleID: "org.nx.app"), "org.nx.app.secrets", "main bundle keychain")
        // Distinct bundle IDs never share Keychain service or background session namespaces.
        let altBundle = "org.example.parallel"
        try expect(KeychainStore.serviceIdentifier(bundleID: altBundle), "\(altBundle).secrets", "parallel keychain isolation")
        try expect(
            KeychainStore.serviceIdentifier(bundleID: altBundle) != KeychainStore.serviceIdentifier(bundleID: "org.nx.app"),
            true,
            "keychain services must differ across bundle IDs"
        )
        let mainBg = MediaBackgroundTransferPolicy.backgroundSessionIdentifier(
            bundleID: "org.nx.app", proxyEnabled: false, proxyFingerprint: nil
        )
        let altBg = MediaBackgroundTransferPolicy.backgroundSessionIdentifier(
            bundleID: altBundle, proxyEnabled: false, proxyFingerprint: nil
        )
        try expect(mainBg, "org.nx.app.bgtransfer.direct", "main background session")
        try expect(altBg, "\(altBundle).bgtransfer.direct", "parallel background session")
        try expect(mainBg != altBg, true, "background sessions must differ across bundle IDs")
        let mainProxyBg = MediaBackgroundTransferPolicy.backgroundSessionIdentifier(
            bundleID: "org.nx.app", proxyEnabled: true, proxyFingerprint: "abc123"
        )
        let altProxyBg = MediaBackgroundTransferPolicy.backgroundSessionIdentifier(
            bundleID: altBundle, proxyEnabled: true, proxyFingerprint: "abc123"
        )
        try expect(mainProxyBg != altProxyBg, true, "proxy background sessions must differ across bundle IDs")
    }
}
