import Foundation

private struct ReaderXWebFixtureSession: ReaderXWebSessionProviding {
    func session() async -> ReaderXWebSession? {
        ReaderXWebSession(cookieHeader: "auth_token=fixture-auth; ct0=fixture-csrf",
                          csrfToken: "fixture-csrf", userID: "1")
    }
}

private struct ReaderXWebMissingSession: ReaderXWebSessionProviding {
    func session() async -> ReaderXWebSession? { nil }
}

private actor ReaderXWebFixtureTransport: ReaderXWebTransport {
    private var responses: [String: (Int, String)]
    private var recorded = [URLRequest]()

    init(_ responses: [String: (Int, String)]) {
        self.responses = responses
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        recorded.append(request)
        let key = request.url?.lastPathComponent ?? ""
        let (status, body) = responses[key] ?? (500, "")
        let response = HTTPURLResponse(url: request.url!, statusCode: status,
                                       httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), response)
    }

    func requests() -> [URLRequest] { recorded }
}

private actor ReaderXWebSequenceTransport: ReaderXWebTransport {
    private var homeResponses: [String]
    private var recorded = [URLRequest]()

    init(homeResponses: [String]) {
        self.homeResponses = homeResponses
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        recorded.append(request)
        let body = request.url?.lastPathComponent == "HomeLatestTimeline"
            ? homeResponses.removeFirst() : "{}"
        let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                                       httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), response)
    }

    func requests() -> [URLRequest] { recorded }
}

private actor ReaderXWebFeedTransport: ReaderXWebTransport {
    private var responses: [String: [String]]
    private var recorded = [URLRequest]()

    init(_ responses: [String: [String]]) {
        self.responses = responses
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        recorded.append(request)
        let key = request.url?.lastPathComponent ?? ""
        var queue = responses[key] ?? []
        let body = queue.isEmpty ? "{}" : queue.removeFirst()
        responses[key] = queue
        let status = queue.isEmpty && body == "{}" ? 500 : 200
        let response = HTTPURLResponse(url: request.url!, statusCode: status,
                                       httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), response)
    }

    func requests() -> [URLRequest] { recorded }
}

@MainActor
enum ReaderXWebTests {
    static func run() async throws {
        try timelinePresentation()
        try profilePresentation()
        try notifications()
        try distinguishReposts()
        try cookiesStayWithinOneOrigin()
        try registryParserFindsCurrentAssets()
        try transactionIDsMatchCurrentWebAlgorithm()
        try await homeTimelineAndDetailUseReadOnlyGraphQL()
        try await refreshSendsSeenTweetsAndPrependsNewEntries()
        try await recommendedFeedRefreshesIndependently()
        try await liveSections()
        try await compactSearchResults()
        try await searchReadsSnakeCaseCursors()
        try await searchPagingAndOrdering()
        await bookmarkEndOfList()
        try await threadPaginationAndShowMoreCursor()
        try await missingSessionDoesNotFallBack()
        try await failuresAreMapped()
        try await bootstrapCachePersistsAndSkipsHomeFetch()
        try await selfHealsMissingFeaturesAndVariablesOn422()
        try await diagnosticsReportsSuccessFailureAndSchemaRetry()
        try await resetSessionAndRecoverAfterSignIn()
        nxDiagnosticsRecordsNativeReaderOperations()
        try parsesRichContentCardsPollsNotesArticlesGIFAndDropsPromoted()
        try await independentProfileTabsUseDedicatedEndpoints()
        try await emptyProfileTabsClearCursorsAndAvoidPaginationLoops()
        nxDiagnosticsPersistsAcrossLaunchesWhenEnabled()
        try await requestPolicyPacingAndConcurrencyCap()
        try await rateLimitHeadersDistinguishBurst429FromWindowExhaustion()
        try await restEndpointsAndGuideHonorRateLimitsWithoutCascading()
        try await bootstrapAndTransactionBackoffPreventsHomeStorms()
        try await concurrentProfileLookupsCoalesceIntoSingleRequest()
        try await xWebTransactionDiscoveryAndHostScoping()
        try await mutationErrorsAndIdempotentResponsesMapCleanly()
        try await csrfRotationOn403Code353RetriesAndPersists()
        try await pollCardPrefersCardURIAndOmitsTransactionHeaderOnCaps()
        try await xWebRelayIsolationAndDualProtocolMutationFallback()
        try await mutationNullDataExtensionsCodesAndEmpty403Recovery()
        try await searchRelayMediaEntities2AndRouteDiscovery()
        try await externalLinkVideoCardsExtractPlayableNativeMediaAndVMAP()
        try await coldBootstrapConcurrentWavesBudgetAndTransientHomeRetry()
        try await longTweetRoutesToNoteTweetAndLoginRedirectAndLiveVerify()
        try cookieVaultThreeWayReconcileAndPersistence()
        try await silentSessionRecoveryConcurrentCSRFAndSameOriginFallback()
    }

    private static func notifications() throws {
        let json = #"""
        {"globalObjects":{
          "users":{"3":{"name":"小山","screen_name":"shan","profile_image_url_https":"https://pbs.twimg.com/a.jpg"}},
          "tweets":{"7":{"full_text":"山 &amp; 海","user_id_str":"3","in_reply_to_status_id_str":"8",
            "created_at":"Wed Oct 10 20:19:24 +0000 2018"},
            "8":{"full_text":"推荐的帖子 @别人","user_id_str":"3"}},
          "notifications":{
            "n":{"message":{"text":"赞了帖子"},"icon":{"id":"heart"},"timestampMs":"1735689600123",
              "template":{"aggregateUserActionsV1":{"targetObjects":[{"tweet":{"id":"7"}}],"fromUsers":[{"user":{"id":"3"}}]}}},
            "other":{"message":{"text":"服务提醒"},"timestampMs":1735689600000},
            "at":{"message":{"text":"提及了你"},"icon":{"id":"mention"}},
            "bad":{"message":{"text":"无目标"},"timestampMs":"bad","template":{"aggregateUserActionsV1":{"targetObjects":[{"tweet":{"id":"bad"}}]}}}
          }},
          "timeline":{"instructions":[{"addEntries":{"entries":[
            {"content":{"item":{"content":{"notification":{"id":"n"}}}}},
            {"content":{"item":{"content":{"tweet":{"id":"7"}}}}},
            {"content":{"item":{"content":{"tweet":{"id":"7"}}}}},
            {"content":{"item":{"content":{"tweet":{"id":"8"}}}}},
            {"content":{"item":{"content":{"notification":{"id":"at"}}}}}
          ]}}]}}
        """#
        let items = try ReaderXWebParsing.notifications(from: Data(json.utf8)).notices
        precondition(items.map(\.id) == ["n", "tweet-7", "tweet-8", "at", "other", "bad"])
        precondition(items[0].kind == .like && items[0].preview == "山 & 海" && items[0].author?.handle == "shan")
        precondition(items[1].kind == .reply && items[1].text == "山 & 海" && items[1].author?.avatarURL != nil)
        precondition(items[2].kind == .post && items[2].postID == "8")
        precondition(items[3].kind == .mention && items[3].postID == nil)
        precondition(items[4].date == Date(timeIntervalSince1970: 1735689600))
        precondition(items[5].date == nil && items[5].postID == nil)
        precondition(items.filter(ReaderNotice.Filter.interactions.accepts).map(\.id) == ["n", "tweet-7", "at"])
        precondition(items.filter(ReaderNotice.Filter.updates.accepts).map(\.id) == ["tweet-8", "other", "bad"])
    }

    private static func profilePresentation() throws {
        let banner = "https://pbs.twimg.com/profile_banners/1/2"
        let legacy: [String: Any] = ["screen_name": "test", "profile_banner_url": banner,
            "description": "  山 &amp; 海\n", "friends_count": 0, "followers_count": 14600,
            "statuses_count": 231, "location": "上海"]
        let user: [String: Any] = ["rest_id": "1", "legacy": legacy,
            "core": ["name": "小山", "created_at": "Wed Oct 10 20:19:24 +0000 2018"]]
        let (_, author, details) = try ReaderXWebParsing.user(from: ["data": ["user": ["result": user]]])
        precondition(author.handle == "test" && author.name == "小山")
        precondition(details.bannerURL?.absoluteString == banner && details.bio == "山 & 海")
        precondition(details.joined != nil && details.location == "上海" && details.following == 0)
        precondition(details.followers == 14600 && details.posts == 231)
        let current: [String: Any] = ["rest_id": "3", "core": ["screen_name": "new", "name": "林间"],
            "banner": ["image_url": banner], "profile_bio": ["description": " 在路上 ",
                "entities": ["urls": [["url": "https://t.co/x", "expanded_url": "https://example.org/a"],
                                      ["url": "https://t.co/y", "expanded_url": "javascript:bad()"]]]] as [String: Any],
            "location": ["location": "杭州"], "tweet_counts": ["tweets": 8],
            "relationship_counts": ["followers": "26000", "following": 0] as [String: Any],
            "legacy": ["followers_count": 1, "description": "旧简介"] as [String: Any]]
        let (_, _, modern) = try ReaderXWebParsing.user(from: ["data": ["user": ["result": current]]])
        precondition(modern.bannerURL?.absoluteString == banner && modern.bio == "在路上" && modern.location == "杭州")
        precondition(modern.following == 0 && modern.followers == 26000 && modern.posts == 8 && modern.joined == nil)
        precondition(modern.bioLinks.count == 1 && modern.bioLinks["https://t.co/x"]?.host == "example.org")
        var repeated = modern
        repeated.bio = "🌿 https://t.co/xy 和 https://t.co/x，https://t.co/x https://t.co/x?abc"
        let rendered = try require(repeated.biography, "profile links")
        precondition(String(rendered.characters) == "🌿 https://t.co/xy 和 example.org/a，example.org/a https://t.co/x?abc")
        precondition(rendered.runs.compactMap(\.link).map(\.host) == ["example.org", "example.org"])
        precondition(ReaderProfileDetails().biography == nil)
        for url in ["https://pbs.twimg.com.evil.test/x", "http://pbs.twimg.com/x", "https://test@pbs.twimg.com/x"] {
            let record: [String: Any] = ["rest_id": "2", "legacy": ["screen_name": "b",
                "profile_banner_url": url, "description": "  ", "followers_count": -1,
                "friends_count": true] as [String: Any]]
            let (_, _, missing) = try ReaderXWebParsing.user(from: ["data": ["user": ["result": record]]])
            precondition(missing == ReaderProfileDetails())
        }
    }

    private static func timelinePresentation() throws {
        let photo = "https://pbs.twimg.com/profile_images/42/test_normal.jpg"
        let author: [String: Any] = ["core": ["name": "甲", "screen_name": "alpha"],
                                     "avatar": ["image_url": photo]]
        let core = ["user_results": ["result": author]]
        let image: [String: Any] = ["media_url_https": "https://pbs.twimg.com/media/a.jpg",
            "type": "video", "url": "https://t.co/m", "original_info": ["width": 1080, "height": 1920],
            "video_info": ["duration_millis": 12400, "variants": [
                ["url": "https://video.twimg.com/a.mp4", "content_type": "video/mp4"]]] as [String: Any]]
        let raw = "🌙 &amp; 晚安 https://t.co/more https://t.co/m"
        let links = [["url": "https://t.co/more", "expanded_url": "https://example.org/news"],
                     ["url": "https://t.co/unsafe", "expanded_url": "javascript:alert(1)"]]
        let legacy: [String: Any] = ["full_text": raw, "extended_entities": ["media": [image]],
            "entities": ["urls": links], "favorite_count": 42, "retweet_count": 3, "retweeted": true]
        func parse(_ legacy: [String: Any], extra: [String: Any] = [:]) throws -> ReaderPost {
            var record: [String: Any] = ["rest_id": "42", "core": core, "legacy": legacy]
            record.merge(extra) { _, value in value }
            let entry = ["content": ["itemContent": ["tweet_results": ["result": record]]]]
            let instruction: [String: Any] = ["type": "TimelineAddEntries", "entries": [entry]]
            let payload = ["data": ["home_latest_timeline": ["instructions": [instruction]]]]
            let page = try ReaderXWebParsing.homePage(from: payload)
            return try require(page.posts.first { $0.id == "42" }, "timeline display")
        }
        let post = try parse(legacy)
        precondition(post.author.avatarURL?.absoluteString == photo)
        precondition(ReaderXWebParsing.avatarURL(["legacy": ["profile_image_url_https": photo]]) != nil)
        precondition(ReaderXWebParsing.avatarURL(["profile_image_url_https": "https://pbs.twimg.com.other.test/a"]) == nil)
        precondition(post.text == "🌙 & 晚安 https://t.co/more https://t.co/m")
        precondition(post.readingText == "🌙 & 晚安" && post.links.map(\.host) == ["example.org"])
        precondition(post.media.first?.aspectRatio == 0.5625 && post.media.first?.duration == 12)
        precondition(post.media.first?.previewRatio == 1.12)
        precondition(post.media.first?.variants.first?.label == "MP4")
        let high = "https://video.twimg.com/vid/1080x1920/high.mp4?tag=1"
        let low = "https://video.twimg.com/vid/320x568/low.mp4"
        let hls = "https://video.twimg.com/vid/stream.m3u8"
        func video(_ variants: [[String: Any]]) throws -> ReaderPost.Media {
            var item = image
            item["id_str"] = "12345"
            item["video_info"] = ["variants": variants]
            return try require(parse(["extended_entities": ["media": [item]], "full_text": "视频"]).media.first, "variants")
        }
        let stream = ["url": hls, "content_type": "application/x-mpegURL"]
        let movie = try video([
            stream,
            ["url": low, "bit_rate": 240000, "content_type": "video/mp4"],
            ["url": high, "content_type": "video/mp4"],
            ["url": high, "bitrate": 2176000, "content_type": "video/mp4"],
            ["url": "http://example.org/unsafe.mp4", "bitrate": 9000000, "content_type": "video/mp4"],
            ["url": "https://example.org/audio.mp4", "content_type": "audio/mp4"],
            ["url": "https:///missing.mp4", "content_type": "video/mp4"]
        ])
        precondition(movie.mediaID == "12345" && movie.movie == hls)
        precondition(movie.variants.map(\.url.absoluteString) == [hls, high, low])
        precondition(movie.variants.map(\.label) == ["自适应", "1080×1920 · 2176 kbps", "320×568 · 240 kbps"])
        precondition(movie.mp4Variants.map(\.url.absoluteString) == [high, low])
        precondition(movie.preferredPlaybackURL(preferMP4: false)?.absoluteString == hls)
        precondition(movie.preferredPlaybackURL(preferMP4: true)?.absoluteString == high)
        precondition(movie.variants[0].menuLabel(liveResolution: "1080P") == "自适应（1080P）")
        precondition(movie.variants[0].menuLabel(liveResolution: nil) == "自适应")
        precondition(movie.variants[0].pillLabel(liveResolution: "1080P") == "自适应（1080P）")
        precondition(movie.variants[1].menuLabel(liveResolution: "1080P") == "1080×1920 · 2176 kbps")
        let streamOnly = try video([stream])
        precondition(streamOnly.movieURL?.absoluteString == hls && streamOnly.variants[0].adaptive)
        precondition(streamOnly.mp4Variants.isEmpty)
        precondition(ReaderPost.Media(artwork: "still", description: "", aspectRatio: 0.5).previewRatio == 0.85)
        let inline = try parse(["full_text": "见 https://t.co/more 获取详情", "entities": ["urls": links]])
        precondition(inline.readingText == "见 example.org 获取详情" && inline.links.count == 1)
        let duplicate = try parse(["full_text": "资料 https://t.co/more https://t.co/more", "entities": ["urls": links]])
        precondition(duplicate.readingText == "资料" && duplicate.links.count == 1)
        let missing = try parse(["full_text": "引用 https://t.co/q",
                                 "quoted_status_permalink": ["url": "https://t.co/q"]])
        precondition(missing.readingText == missing.text)
        precondition(post.likeCount == 42 && post.repostCount == 3 && post.reposted == true)
        precondition(post.permalink?.absoluteString == "https://x.com/i/status/42")
        let unknown = try parse(["full_text": "https://t.co/m https://t.co/unsafe", "entities": ["urls": links]])
        precondition(unknown.readingText == unknown.text && unknown.links.isEmpty)
        func compact(_ text: String, _ bounds: [Int], id: String = "42") throws -> ReaderPost {
            let media = [["expanded_url": "https://x.com/alpha/status/\(id)/video/1"]]
            let details: [String: Any] = ["full_text": text, "display_text_range": bounds]
            return try parse(["entities": ["media": media]], extra: ["details": details, "url_entities": links])
        }
        let body = "🌅 &amp; 早晨"
        let original = body + " https://t.co/movie"
        for end in [body.unicodeScalars.count, body.utf16.count] {
            let preview = try compact(original, [0, end])
            precondition(preview.readingText == "🌅 & 早晨" && preview.hasUnloadedMedia)
            precondition(preview.text == "🌅 & 早晨 https://t.co/movie")
        }
        let onlyMedia = try compact("https://t.co/movie", [0, 0])
        precondition(onlyMedia.readingText.isEmpty && onlyMedia.hasUnloadedMedia)
        for result in try [compact(original, []), compact(original, [0, 1]), compact(original, [-1, 2]),
                           compact(original, [0, body.utf16.count], id: "99"),
                           compact(original + " 保留", [0, body.utf16.count]),
                           compact(original + " https://t.co/unknown", [0, body.utf16.count]),
                           compact("正文 https://t.co/unsafe", [0, 2])] {
            precondition(result.readingText == result.text && result.links.isEmpty)
        }
        let external = try compact("正文 https://t.co/more", [0, 2])
        precondition(external.links.first?.host == "example.org")
        let quote: [String: Any] = ["rest_id": "43", "core": core, "legacy": ["full_text": "原文"]]
        let note: [String: Any] = ["text": "长文 https://t.co/q",
            "entity_set": ["urls": [["url": "https://t.co/q", "expanded_url": "https://x.com/name/status/43"]]]]
        let quoted = try parse(legacy, extra: ["quoted_status_result": ["result": quote],
                                                "note_tweet": ["note_tweet_results": ["result": note]]])
        precondition(quoted.readingText == "长文" && quoted.quotedID == "43" && quoted.links.isEmpty)
        precondition([0, 9999, 10000, 12345, 100000000].map(ReaderPost.shortCount) == ["", "9999", "1万", "1.2万", "1亿"])
    }

    private static func distinguishReposts() throws {
        let author = ["user_results": ["result": ["legacy": ["name": "Test", "screen_name": "tester"]]]]
        let original: [String: Any] = ["rest_id": "1", "core": author,
            "legacy": ["full_text": "sample", "favorited": true, "bookmarked": false,
                       "in_reply_to_status_id_str": "5"] as [String: Any]]
        let repost: [String: Any] = ["rest_id": "2", "core": author,
            "legacy": ["retweeted_status_result": ["result": original]]]
        let entries = [repost, original, repost].map {
            ["content": ["itemContent": ["tweet_results": ["result": $0]]]]
        }
        let payload: [String: Any] = ["data": ["home_latest_timeline": [
            "instructions": [["type": "TimelineAddEntries", "entries": entries] as [String: Any]]]]]
        let page = try ReaderXWebParsing.homePage(from: payload)
        precondition(page.entries.map(\.id) == ["2", "1"] && page.entries.map(\.postID) == ["1", "1"])
        precondition(page.entries.first?.sharedBy == "Test" && page.posts.count == 1)
        precondition(page.posts[0].replyToID == "5" && page.posts[0].liked == true && page.posts[0].bookmarked == false)
    }

    private static func cookiesStayWithinOneOrigin() throws {
        func cookie(_ name: String, _ value: String, _ domain: String) throws -> HTTPCookie {
            try require(HTTPCookie(properties: [.name: name, .value: value, .domain: domain,
                                                .path: "/", .secure: "TRUE"]), "fixture cookie")
        }
        let auth = try cookie("auth_token", "a", "x.com")
        let ct0 = try cookie("ct0", "b", "x.com")
        let legacyAuth = try cookie("auth_token", "old", "twitter.com")
        let legacyCt0 = try cookie("ct0", "old-csrf", "twitter.com")
        let selected = try require(ReaderXWebCookieSelection.sessionCookies(from: [legacyAuth, auth, legacyCt0, ct0]),
                                   "complete current session")
        precondition(selected["auth_token"]?.value == "a" && selected["ct0"]?.value == "b")
        precondition(ReaderXWebCookieSelection.sessionCookies(from: [auth, legacyCt0]) == nil)
    }

    private static func registryParserFindsCurrentAssets() throws {
        let script = #"{"queryId":"1234567890123456","operationName":"HomeLatestTimeline"}"#
        let ids = ReaderXWebRegistryParser.queryIDs(in: script)
        precondition(ids["HomeLatestTimeline"] == "1234567890123456")
        let relay = #"params:{id:`abcdefghijklmnop`,metadata:{},name:`TweetDetail`,operationKind:`query`}"#
        let relayIDs = ReaderXWebRegistryParser.queryIDs(in: relay)
        precondition(relayIDs["TweetDetail"] == "abcdefghijklmnop")
        let token = "AAAAAAAAAAAAAAAAAAAA" + String(repeating: "A", count: 40)
        precondition(ReaderXWebRegistryParser.bearer(in: "Bearer \(token)") == token)
        let html = #"<script src="https://abs.twimg.com/x-web/x-web/assets/abc.js"></script>"#
        let urls = ReaderXWebRegistryParser.scriptURLs(in: html)
        precondition(urls.contains { $0.lastPathComponent == "abc.js" })
    }

    private static func transactionIDsMatchCurrentWebAlgorithm() throws {
        let keyBytes = Array(UInt8(0)..<UInt8(48))
        let rows = (0..<16).map { row in
            (0..<11).map { column in
                String(10 + row + column * 10)
            }.joined(separator: " ")
        }
        let path = "M 10,30 C " + rows.joined(separator: " C ")
        let encodedKey = Data(keyBytes).base64EncodedString()
        let frames = (0..<4).map { index in
            #"<svg id="loading-x-anim-\#(index)"><g><path d="M 0 0"/><path d="\#(path)"/></g></svg>"#
        }.joined()
        let html = """
        <meta name="twitter-site-verification" content="\(encodedKey)">
        \(frames)
        """
        let snapshot = try require(
            ReaderXWebTransactionParser.snapshot(from: html, keyByteIndices: [34, 7, 30, 23]),
            "transaction snapshot"
        )
        precondition(snapshot.keyBytes == keyBytes)
        precondition(snapshot.animationKey ==
            "9131d0f5c28f5c28f5c0451eb851eb8520451eb851eb8520f5c28f5c28f5c00")
        let id = try require(ReaderXWebTransactionGenerator.transactionID(
            method: "GET",
            path: "/home",
            keyBytes: snapshot.keyBytes,
            animationKey: snapshot.animationKey,
            now: Date(timeIntervalSince1970: 1_700_000_000),
            randomByte: 128
        ), "transaction id")
        precondition(id ==
            "gICBgoOEhYaHiImKi4yNjo+QkZKTlJWWl5iZmpucnZ6foKGio6SlpqeoqaqrrK2urxANhIGU5mdtcv7UqXFgKgPAoDJGgw")
        let currentSnapshot = try require(ReaderXWebTransactionParser.snapshot(from: html), "default x-web snapshot")
        precondition(currentSnapshot.keyByteIndices == [13, 12, 14, 30])
        precondition(!currentSnapshot.animationKey.isEmpty && currentSnapshot.animationKey != snapshot.animationKey)
    }

    private static func homeTimelineAndDetailUseReadOnlyGraphQL() async throws {
        let home = #"""
        {"data":{"home":{"home_timeline_urt":{"instructions":[
          {"type":"TimelineAddEntries","entries":[
            {"entryId":"tweet-1","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"1",
              "core":{"user_results":{"result":{"legacy":{"name":"Alice","screen_name":"alice"}}}},
              "legacy":{"full_text":"hello &amp; world","created_at":"Wed Oct 10 20:19:24 +0000 2018","reply_count":2,
                "extended_entities":{"media":[{
                  "media_url_https":"https://pbs.twimg.com/media/test.jpg",
                  "ext_alt_text":"chart","type":"photo"
                }]}},
              "quoted_status_result":{"result":{
                "rest_id":"9",
                "core":{"user_results":{"result":{"legacy":{"name":"Bob","screen_name":"bob"}}}},
                "legacy":{"full_text":"quoted","created_at":"Wed Oct 10 20:19:24 +0000 2018"}
              }}
            }}}}},
            {"entryId":"cursor-top-1","content":{"entryType":"TimelineTimelineCursor","cursorType":"Top","value":"TOP"}},
            {"entryId":"cursor-bottom-1","content":{"entryType":"TimelineTimelineCursor","cursorType":"Bottom","value":"CURSOR"}}
          ]}
        ]}}}}
        """#
        let detail = #"""
        {"data":{"threaded_conversation_with_injections_v2":{"instructions":[
          {"type":"TimelineAddEntries","entries":[
            {"entryId":"tweet-0","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"0","core":{"user_results":{"result":{"legacy":{"name":"Root","screen_name":"root"}}}},
              "legacy":{"full_text":"root","created_at":"Wed Oct 10 20:19:24 +0000 2018"}
            }}}}},
            {"entryId":"tweet-1","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"1","core":{"user_results":{"result":{"legacy":{"name":"Alice","screen_name":"alice"}}}},
              "legacy":{"full_text":"focal","created_at":"Wed Oct 10 20:19:24 +0000 2018","in_reply_to_status_id_str":"0"}
            }}}}},
            {"entryId":"tweet-3","content":{"itemContent":{"tweet_results":{"result":{
              "rest_id":"3","core":{"user_results":{"result":{"core":{"name":"Other","screen_name":"other"}}}},
              "legacy":{"full_text":"unrelated","created_at":"Tue Oct 09 20:19:24 +0000 2018"}
            }}}}},
            {"entryId":"tweet-4","content":{"itemContent":{"tweet_results":{"result":{
              "rest_id":"4","core":{"user_results":{"result":{"core":{"name":"Later","screen_name":"later"}}}},
              "legacy":{"full_text":"nested","in_reply_to_status_id_str":"2"}
            }}}}},
            {"entryId":"tweet-2","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"2","core":{"user_results":{"result":{"legacy":{"name":"Reply","screen_name":"reply"}}}},
              "legacy":{"full_text":"reply","created_at":"Wed Oct 10 20:19:24 +0000 2018","in_reply_to_status_id_str":"1"}
            }}}}}
          ]}
        ]}}}
        """#
        let transport = ReaderXWebFixtureTransport([
            "HomeLatestTimeline": (200, home),
            "TweetDetail": (200, detail)
        ])
        let source = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: transport,
            queryIDs: ["HomeLatestTimeline": "1234567890123456",
                       "TweetDetail": "abcdefghijklmnop"],
            bearer: "fixture-bearer",
            transactionID: { _, _ in "fixture-transaction" }
        )

        let page = try await source.following(account: "A", request: .initial)
        precondition(page.entries.count == 1 && page.entries.first?.postID == "1")
        precondition(page.posts.first { $0.id == "1" }?.text == "hello & world")
        precondition(page.posts.first { $0.id == "1" }?.quotedID == "9")
        precondition(page.posts.first { $0.id == "1" }?.media.first?.artwork ==
                     "https://pbs.twimg.com/media/test.jpg")
        precondition(page.posts.contains { $0.id == "9" && $0.text == "quoted" })
        precondition(page.next == "CURSOR")
        precondition(page.top == "TOP")

        _ = try await source.following(account: "A", request: .older(cursor: "CURSOR"))
        let requests = await transport.requests()
        let homeRequest = try require(requests.first, "home request")
        precondition(homeRequest.cachePolicy == .reloadIgnoringLocalCacheData)
        precondition(homeRequest.value(forHTTPHeaderField: "Cache-Control") == "no-cache")
        precondition(homeRequest.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-bearer")
        precondition(homeRequest.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
        precondition(homeRequest.value(forHTTPHeaderField: "Cookie")?.contains("auth_token=fixture-auth") == true)
        precondition(homeRequest.value(forHTTPHeaderField: "x-client-transaction-id") == "fixture-transaction")
        precondition(homeRequest.url?.host == "api.x.com")
        precondition(homeRequest.url?.path.contains("/graphql/1234567890123456/HomeLatestTimeline") == true)
        precondition(requests.contains { $0.url?.query?.contains("CURSOR") == true })

        _ = try await source.following(account: "A", request: .newer(than: "1", cursor: "TOP"))
        let refreshRequests = await transport.requests()
        let refresh = try require(refreshRequests.last, "refresh request")
        let refreshQuery = refresh.url?.query?.removingPercentEncoding ?? ""
        precondition(refreshQuery.contains("\"requestContext\":\"ptr\""))
        precondition(refreshQuery.contains("\"cursor\":\"TOP\""))
        precondition(refreshQuery.contains("\"seenTweetIds\":[\"1\"]"))

        let thread = try await source.thread(account: "A", postID: "1")
        precondition(thread.post.id == "1" && thread.post.text == "focal")
        precondition(thread.ancestors.map(\.id) == ["0"])
        precondition(thread.replyRows.map(\.id) == ["2", "4"])
        precondition(thread.otherPosts.map(\.id) == ["3"])

        let store = ReaderStore(source: source, account: "A")
        await store.start()
        precondition(store.isLive && store.timeline.entries.first?.postID == "1")
        await store.loadThread("1")
        precondition(store.threads["1"]?.replyRows.first?.id == "2" && store.post("3") != nil)
    }

    private static func refreshSendsSeenTweetsAndPrependsNewEntries() async throws {
        func page(_ ids: [String], top: String) -> String {
            let entries = ids.map { id in
                #"{"entryId":"tweet-\#(id)","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{"rest_id":"\#(id)","core":{"user_results":{"result":{"legacy":{"name":"Alice","screen_name":"alice"}}}},"legacy":{"full_text":"post","created_at":"Wed Oct 10 20:19:24 +0000 2018"}}}}}}"#
            }.joined(separator: ",")
            return #"{"data":{"home":{"home_timeline_urt":{"instructions":[{"type":"TimelineAddEntries","entries":[\#(entries),{"entryId":"cursor-top-1","content":{"entryType":"TimelineTimelineCursor","cursorType":"Top","value":"\#(top)"}},{"entryId":"cursor-bottom-1","content":{"entryType":"TimelineTimelineCursor","cursorType":"Bottom","value":"CURSOR"}}]}]}}}}"#
        }
        let transport = ReaderXWebSequenceTransport(homeResponses: [
            page(["1"], top: "TOP1"),
            page(["2", "1"], top: "TOP2")
        ])
        let source = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(), transport: transport,
            queryIDs: ["HomeLatestTimeline": "1234567890123456"], bearer: "fixture-bearer",
            transactionID: { _, _ in "fixture-transaction" }
        )
        let store = ReaderStore(source: source, account: "A")
        await store.start()
        precondition(store.timeline.entries.map(\.postID) == ["1"])
        await store.refresh()
        precondition(store.timeline.entries.map(\.postID) == ["2", "1"])
        precondition(store.timeline.newCount == 1)
        let refresh = try require(await transport.requests().last, "refresh request")
        let query = refresh.url?.query?.removingPercentEncoding ?? ""
        precondition(query.contains("\"requestContext\":\"ptr\""))
        precondition(query.contains("\"cursor\":\"TOP1\""))
        precondition(query.contains("\"seenTweetIds\":[\"1\"]"))
        precondition(refresh.cachePolicy == .reloadIgnoringLocalCacheData)
        precondition(refresh.value(forHTTPHeaderField: "Cache-Control") == "no-cache")
    }

    private static func recommendedFeedRefreshesIndependently() async throws {
        func page(_ ids: [String], top: String, latest: Bool) -> String {
            let entries = ids.map { id in
                #"{"entryId":"tweet-\#(id)","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{"rest_id":"\#(id)","core":{"user_results":{"result":{"legacy":{"name":"Alice","screen_name":"alice"}}}},"legacy":{"full_text":"post","created_at":"Wed Oct 10 20:19:24 +0000 2018"}}}}}}"#
            }.joined(separator: ",")
            let instructions = #"[{"type":"TimelineAddEntries","entries":[\#(entries),{"entryId":"cursor-top-1","content":{"entryType":"TimelineTimelineCursor","cursorType":"Top","value":"\#(top)"}},{"entryId":"cursor-bottom-1","content":{"entryType":"TimelineTimelineCursor","cursorType":"Bottom","value":"CURSOR"}}]}]"#
            if latest {
                return #"{"data":{"home_latest_timeline":{"instructions":\#(instructions)}}}"#
            }
            return #"{"data":{"home":{"home_timeline_urt":{"instructions":\#(instructions)}}}}"#
        }
        let transport = ReaderXWebFeedTransport([
            "HomeLatestTimeline": [
                page(["1"], top: "F1", latest: true),
                page(["2", "1"], top: "F2", latest: true)
            ],
            "HomeTimeline": [
                page(["10"], top: "R1", latest: false),
                page(["11", "10"], top: "R2", latest: false)
            ]
        ])
        let source = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(), transport: transport,
            queryIDs: ["HomeLatestTimeline": "1234567890123456",
                       "HomeTimeline": "abcdefghijklmnop",
                       "TweetDetail": "1234567890123456"],
            bearer: "fixture-bearer",
            transactionID: { _, _ in "fixture-transaction" }
        )
        let store = ReaderStore(source: source, account: "A")
        await store.start()
        await store.start(.recommended)
        precondition(store.timeline.entries.map(\.postID) == ["1"])
        precondition(store.recommendedTimeline.entries.map(\.postID) == ["10"])

        await store.refresh(.recommended)
        precondition(store.recommendedTimeline.entries.map(\.postID) == ["11", "10"])
        precondition(store.recommendedTimeline.newCount == 1)
        precondition(store.timeline.entries.map(\.postID) == ["1"])
        precondition(store.timeline.newCount == 0)

        await store.refresh()
        precondition(store.timeline.entries.map(\.postID) == ["2", "1"])
        precondition(store.recommendedTimeline.entries.map(\.postID) == ["11", "10"])
        precondition(store.recommendedTimeline.newCount == 1)

        let requests = await transport.requests()
        let followingRefresh = try require(
            requests.last { $0.url?.lastPathComponent == "HomeLatestTimeline" &&
                variables(in: $0)["requestContext"] as? String == "ptr" },
            "following refresh"
        )
        let followingVars = variables(in: followingRefresh)
        precondition(followingVars["cursor"] as? String == "F1")
        precondition(followingVars["seenTweetIds"] as? [String] == ["1"])

        let recommendedRefresh = try require(
            requests.last { $0.url?.lastPathComponent == "HomeTimeline" &&
                variables(in: $0)["requestContext"] as? String == "ptr" },
            "recommended refresh"
        )
        let recommendedVars = variables(in: recommendedRefresh)
        precondition(recommendedVars["cursor"] as? String == "R1")
        precondition(recommendedVars["seenTweetIds"] as? [String] == ["10"])
    }

    private static func liveSections() async throws {
        let item = #"{"entryId":"tweet-7","content":{"itemContent":{"tweet_results":{"result":{"rest_id":"7","core":{"user_results":{"result":{"core":{"name":"Author","screen_name":"author"}}}},"legacy":{"full_text":"test","entities":{"media":[{"type":"photo","media_url_https":"https://pbs.twimg.com/photo.jpg"}]}}}}}}}"#
        let timeline = #"{"instructions":[{"entries":[\#(item),\#(item)]},{"entry":{"entryId":"cursor-bottom","content":{"value":"NEXT","cursorType":"Bottom"}}}]}"#
        let user = #"{"data":{"user":{"result":{"rest_id":"1","core":{"name":"Author","screen_name":"author"}}}}}"#
        let notices = #"{"globalObjects":{"notifications":{"n":{"message":{"text":"Notice"},"template":{"aggregateUserActionsV1":{"targetObjects":[{"tweet":{"id":"7"}}]}}}}},"timeline":{"instructions":[{"addEntries":{"entries":[{"content":{"item":{"content":{"notification":{"id":"n"}}}}},{"content":{"operation":{"cursor":{"cursorType":"Bottom","value":"END"}}}}]}}]}}"#
        let fixture = ReaderXWebFixtureTransport([
            "HomeLatestTimeline": (200, #"{"data":{"home":{"home_timeline_urt":\#(timeline)}}}"#),
            "Bookmarks": (200, #"{"data":{"bookmark_timeline_v2":{"timeline":{"instructions":[]}}}}"#),
            "UserByRestId": (200, user), "UserByScreenName": (200, user),
            "UserTweets": (200, #"{"data":{"user":{"result":{"timeline":{"timeline":\#(timeline)}}}}}"#),
            "SearchByRawQuery": (200, #"{"data":{"search_by_raw_query":{"search_timeline":{"timeline":\#(timeline)}}}}"#),
            "all.json": (200, notices),
            "typeahead.json": (200, #"{"users":[{"screen_name":"Author","name":"Test"},{"screen_name":"author"}]}"#)
        ])
        let source = ReaderXWebSource(sessions: ReaderXWebFixtureSession(), transport: fixture, bearer: "fixture")
        let store = ReaderStore(source: source, account: "A")
        for section in [ReaderSection.profile(nil), .profile("author"), .search("C++"), .media] {
            await store.browse(section)
            precondition(store.sections[section]?.ids == ["7"] && store.sections[section]?.next == "NEXT")
        }
        precondition(store.sections[.profile(nil)]?.profile?.handle == "author")
        await store.browse(.accounts("Swift"))
        precondition(store.sections[.accounts("Swift")]?.accounts.count == 1)
        await store.browse(.notifications)
        precondition(store.sections[.notifications]?.notices.first?.postID == "7")
        precondition(store.sections[.notifications]?.notices.count == 1 && store.sections[.notifications]?.next == "END")
        await store.browse(.bookmarks)
        precondition(store.sections[.bookmarks]?.loaded == true && store.sections[.bookmarks]?.ids.isEmpty == true)
        precondition(store.timeline.entries.isEmpty && store.recommendedTimeline.entries.isEmpty)
        let requests = await fixture.requests()
        precondition(requests.allSatisfy { $0.httpMethod == "GET" && $0.cachePolicy == .reloadIgnoringLocalCacheData })
        let search = try require(requests.first { $0.url?.lastPathComponent == "SearchByRawQuery" }, "search")
        let searchVariables = variables(in: search)
        precondition(searchVariables["rawQuery"] as? String == "C++")
        precondition(searchVariables["product"] as? String == "Latest")
        precondition(searchVariables["querySource"] as? String == "typed_query")
        precondition(searchVariables["count"] as? Int == 20)
        precondition(searchVariables["withMediaGridTweet"] as? Bool == false)
        precondition(searchVariables["cursor"] is NSNull)
        precondition(searchVariables["includePromotedContent"] == nil)
        // The persisted operation rejects the request unless every Relay switch variable is defined.
        let required: [String: Bool] = [
            "__relay_internal__pv__xclientsfeaturesappviewerisloggedinrelayprovider": true,
            "__relay_internal__pv__xclientsfeaturestweetcomponentssupplementaryframeenabledrelayprovider": false,
            "__relay_internal__pv__replydownvoteenabledrelayprovider": false,
            "__relay_internal__pv__xclientsfeaturestweetcomponentspostctapostctafetchenabledrelayprovider": false,
            "__relay_internal__pv__xclientsfeaturestweetcomponentsgrokanalyzepostrelayprovider": false,
            "__relay_internal__pv__xclientsfeaturestranslationgroktranslatedpostenabledrelayprovider": true,
            "__relay_internal__pv__xclientsfeaturestranslationnoteautotranslationenabledrelayprovider": false,
            "__relay_internal__pv__brandpartnerlabelenabledrelayprovider": false,
            "__relay_internal__pv__brandpartnerreviewenabledrelayprovider": false,
            "__relay_internal__pv__xclientsfeaturestweetcomponentsmediavideochaptersfetchenabledrelayprovider": false,
            "__relay_internal__pv__composerv2enabledrelayprovider": false,
            "__relay_internal__pv__xclientsfeaturestweetliveeventpostcontextliveeventpostcontextenabledrelayprovider": false,
            "__relay_internal__pv__xclientsfeaturestweetsportspostcontextenabledrelayprovider": false,
            "__relay_internal__pv__timelineuserbioautotranslationrelayprovider": false
        ]
        for (key, value) in required {
            precondition(searchVariables[key] as? Bool == value, key)
        }
        let searchItems = URLComponents(url: try require(search.url, "search url"),
                                        resolvingAgainstBaseURL: false)?.queryItems ?? []
        precondition(!searchItems.contains { $0.name == "features" })
        precondition(!searchItems.contains { $0.name == "fieldToggles" })
        precondition(search.url?.absoluteString.contains("%2B%2B") == true)
        let limitedSearch = ReaderXWebFixtureTransport([
            "SearchByRawQuery": (404, ""),
            "typeahead.json": (200, #"{"users":[{"screen_name":"author","name":"Author"}]}"#),
            "UserByScreenName": (200, user),
            "UserTweets": (200, #"{"data":{"user":{"result":{"timeline":{"timeline":\#(timeline)}}}}}"#),
            "HomeLatestTimeline": (200, #"{"data":{"home":{"home_timeline_urt":\#(timeline)}}}"#)
        ])
        let secondary = ReaderXWebSource(sessions: ReaderXWebFixtureSession(), transport: limitedSearch,
                                         bearer: "fixture")
        let matches = try await secondary.browse(.search("Author"), cursor: nil)
        precondition(matches.searchScope?.contains("@author") == true && matches.posts.map(\.id) == ["7"])
        let none = try await secondary.browse(.search("xyz"), cursor: nil)
        precondition(none.searchScope != nil && none.posts.isEmpty)
        do {
            _ = try await secondary.browse(.search("Author"), cursor: "N")
            preconditionFailure("never append scoped results to a global page")
        } catch ReaderFailure.unavailable {}
        for status in [401, 403, 429] {
            let blocked = ReaderXWebFixtureTransport(["SearchByRawQuery": (status, "")])
            let blockedSource = ReaderXWebSource(sessions: ReaderXWebFixtureSession(), transport: blocked,
                                                 bearer: "fixture")
            do {
                _ = try await blockedSource.browse(.search("a"), cursor: nil)
                preconditionFailure("expected permission or rate limit error")
            } catch {
                precondition(ReaderFailure(error) == (status == 429 ? .limited : .forbidden))
            }
            let blockedRequests = await blocked.requests()
            let blockedPaths = blockedRequests.map { $0.url?.lastPathComponent ?? "" }
            if status == 429 {
                precondition(blockedPaths == ["SearchByRawQuery"])
            } else {
                // 401/403 attempts a single silent /home session recovery probe, never scopedSearch fallback.
                precondition(blockedPaths == ["SearchByRawQuery", "home"])
            }
        }
        let forbidden = ReaderStore(source: ReaderXWebSource(sessions: ReaderXWebMissingSession(),
                                    transport: fixture, bearer: "fixture"), account: "B")
        for section in [ReaderSection.media, .notifications, .bookmarks, .profile(nil), .accounts("a"), .search("a")] {
            await forbidden.browse(section)
            precondition(forbidden.sections[section]?.failure == .forbidden)
        }
    }

    private static func compactSearchResults() async throws {
        let user = #"{"user_results":{"result":{"core":{"screen_name":"test","name":"测试"}}}}"#
        let compact = #"""
        {"rest_id":"7","core":\#(user),"legacy":{"lang":"zh","entities":{"media":[{"expanded_url":"https://x.com/test/status/7/photo/1"}]}},
         "details":{"full_text":"图文 &amp; 测试 https://t.co/a","created_at_ms":"1735689600123"},
         "counts":{"reply_count":2,"favorite_count":51,"retweet_count":3},"perspective":{"favorited":false,"retweeted":true},
         "reply_to_results":{"rest_id":"6"},"url_entities":[{"url":"https://t.co/a","expanded_url":"https://example.org/story"}]}
        """#
        let full = #"{"rest_id":"7","core":\#(user),"legacy":{"full_text":"内容","bookmarked":true,"extended_entities":{"media":[{"type":"photo","media_url_https":"https://pbs.twimg.com/media/7.jpg"}]}}}"#
        func timeline(_ body: String) -> String {
            #"{"instructions":[{"entries":[{"content":{"itemContent":{"tweet_results":{"result":\#(body)}}}}]}]}"#
        }
        let fixture = ReaderXWebFixtureTransport([
            "SearchByRawQuery": (200, #"{"data":{"search_by_raw_query":{"search_timeline":{"timeline":\#(timeline(compact))}}}}"#),
            "HomeLatestTimeline": (200, #"{"data":{"home":{"home_timeline_urt":\#(timeline(full))}}}"#)
        ])
        let source = ReaderXWebSource(sessions: ReaderXWebFixtureSession(), transport: fixture, bearer: "fixture")
        let store = ReaderStore(source: source, account: "A")
        await store.browse(.search("图文"))
        let post = try require(store.post("7"), "modern search result")
        precondition(post.readingText == "图文 & 测试" && post.links.first?.host == "example.org")
        precondition(post.displayDate == Date(timeIntervalSince1970: 1735689600.123) && post.hasUnloadedMedia)
        precondition(post.replyToID == "6" && post.replyCount == 2 && post.likeCount == 51 && post.repostCount == 3)
        precondition(post.liked == false && post.reposted == true && post.bookmarked == nil)
        await store.start()
        await store.browse(.search("图文", order: .top))
        let combined = try require(store.post("7"), "merged search result")
        precondition(combined.media.count == 1 && !combined.hasUnloadedMedia && combined.bookmarked == true)

        let long = #"""
        {"rest_id":"7","core":\#(user),
         "legacy":{"full_text":"精简","bookmarked":true,"favorited":true,"favorite_count":11,"reply_count":9,
            "created_at":"Wed Oct 10 20:19:24 +0000 2018","in_reply_to_status_id_str":"6",
            "extended_entities":{"media":[{"type":"photo","media_url_https":"https://pbs.twimg.com/media/7.jpg"}]}},
         "note_tweet":{"note_tweet_results":{"result":{"text":"完整正文 https://t.co/a",
            "entity_set":{"urls":[{"url":"https://t.co/a","expanded_url":"https://example.org/story"}]}}}}}
        """#
        let brief = #"{"rest_id":"7","core":\#(user),"details":{"full_text":"精简"},"counts":{"favorite_count":0},"perspective":{"favorited":false}}"#
        let sparse = ReaderXWebFixtureTransport([
            "HomeLatestTimeline": (200, #"{"data":{"home":{"home_timeline_urt":\#(timeline(long))}}}"#),
            "SearchByRawQuery": (200, #"{"data":{"search_by_raw_query":{"search_timeline":{"timeline":\#(timeline(brief))}}}}"#)
        ])
        let fullStore = ReaderStore(source: ReaderXWebSource(sessions: ReaderXWebFixtureSession(),
                                    transport: sparse, bearer: "fixture"), account: "A")
        await fullStore.start()
        await fullStore.browse(.search("精简"))
        precondition(fullStore.sections[.search("精简")]?.ids == ["7"])
        let enriched = try require(fullStore.post("7"), "long text retained after search")
        precondition(enriched.readingText == "完整正文" && enriched.links.first?.host == "example.org")
        precondition(enriched.media.count == 1 && enriched.bookmarked == true && enriched.displayDate != nil)
        precondition(enriched.replyCount == 9 && enriched.replyToID == "6")
        precondition(enriched.likeCount == 0 && enriched.liked == false)
    }

    /// Current search timelines send `cursor_type` on entries without an entryId.
    private static func searchReadsSnakeCaseCursors() async throws {
        let item = #"{"content":{"itemContent":{"tweet_results":{"result":{"rest_id":"7","core":{"user_results":{"result":{"core":{"name":"Author","screen_name":"author"}}}},"legacy":{"full_text":"test"}}}}}}"#
        let timeline = #"{"instructions":[{"entries":[\#(item),{"content":{"__typename":"TimelineTimelineCursor","cursor_type":"Top","value":"TOP"}},{"content":{"__typename":"TimelineTimelineCursor","cursor_type":"Bottom","value":"BOTTOM"}}]}]}"#
        let transport = ReaderXWebFixtureTransport([
            "SearchByRawQuery": (200, #"{"data":{"search_by_raw_query":{"search_timeline":{"timeline":\#(timeline)}}}}"#)
        ])
        let source = ReaderXWebSource(sessions: ReaderXWebFixtureSession(), transport: transport,
                                      bearer: "fixture")
        let page = try await source.browse(.search("swift"), cursor: nil)
        precondition(page.posts.map(\.id) == ["7"])
        precondition(page.posts.first?.displayDate == nil)
        precondition(page.next == "BOTTOM")
        precondition(page.searchScope == nil)
        let requests = await transport.requests()
        let first = try require(requests.first, "search request")
        precondition(variables(in: first)["cursor"] is NSNull)
    }

    private static func searchPagingAndOrdering() async throws {
        func response(_ ids: [String], _ next: String) -> String {
            var entries = ids.map { id in
                #"{"content":{"itemContent":{"tweet_results":{"result":{"rest_id":"\#(id)","core":{"user_results":{"result":{"core":{"name":"Test","screen_name":"test"}}}},"legacy":{"full_text":"test"}}}}}}"#
            }
            entries.append(#"{"content":{"__typename":"TimelineTimelineCursor","cursor_type":"Bottom","value":"\#(next)"}}"#)
            let items = entries.joined(separator: ",")
            return #"{"data":{"search_by_raw_query":{"search_timeline":{"timeline":{"instructions":[{"entries":[\#(items)]}]}}}}}"#
        }
        let transport = ReaderXWebFeedTransport(["SearchByRawQuery": [
            response(["1"], "A"), response(["9"], "T"), response([], "E"),
            "{}", response(["1", "2"], "B"), response(["3"], "A"),
            response(["4"], "A"), response(["5"], "A"), response([], "A"),
            response(["8"], "U")
        ]])
        let source = ReaderXWebSource(sessions: ReaderXWebFixtureSession(), transport: transport, bearer: "fixture")
        let store = ReaderStore(source: source, account: "sample")
        let latest = ReaderSection.search("one")
        let top = ReaderSection.search("one", order: .top)
        let empty = ReaderSection.search("two")
        await store.browse(latest)
        await store.browse(top)
        await store.browse(empty)
        precondition(store.sections[empty]?.loaded == true && store.sections[empty]?.next == nil)
        await store.browse(empty, more: true)
        await store.browse(latest, more: true)
        precondition(store.sections[latest]?.failure == .malformed && store.sections[latest]?.failedMore == true)
        precondition(store.sections[latest]?.ids == ["1"] && store.sections[latest]?.next == "A")
        await store.browse(latest, more: true)
        precondition(store.sections[latest]?.ids == ["1", "2"] && store.sections[latest]?.failedMore == false)
        await store.browse(latest, more: true)
        precondition(store.sections[latest]?.failure == .invalidCursor && store.sections[latest]?.next == "B")
        precondition(store.sections[latest]?.ids == ["1", "2"])
        await store.browse(latest)
        precondition(store.sections[latest]?.ids == ["4"] && store.sections[latest]?.failure == nil)
        await store.browse(latest, more: true)
        precondition(store.sections[latest]?.failure == .invalidCursor)
        await store.browse(latest, more: true)
        precondition(store.sections[latest]?.ids == ["4"] && store.sections[latest]?.next == nil)
        precondition(store.sections[latest]?.failure == nil)
        await store.browse(top, more: true)
        precondition(store.sections[top]?.ids == ["9", "8"])
        let requests = await transport.requests()
        let sent = requests.map { variables(in: $0) }
        precondition(sent.count == 10 && sent[1]["product"] as? String == "Top")
        precondition(sent[3]["cursor"] as? String == "A" && sent[4]["cursor"] as? String == "A")
        precondition(sent[6]["cursor"] is NSNull)
        precondition(sent[9]["product"] as? String == "Top" && sent[9]["cursor"] as? String == "T")
    }

    private static func bookmarkEndOfList() async {
        let item = #"{"content":{"itemContent":{"tweet_results":{"result":{"rest_id":"7","core":{"user_results":{"result":{"core":{"name":"Author","screen_name":"author"}}}},"legacy":{"full_text":"test"}}}}}}"#
        func page(_ entries: [String], next: String) -> String {
            let cursor = #"{"content":{"__typename":"TimelineTimelineCursor","cursor_type":"Bottom","value":"\#(next)"}}"#
            let data = (entries + [cursor]).joined(separator: ",")
            return #"{"data":{"bookmark_timeline_v2":{"timeline":{"instructions":[{"entries":[\#(data)]}]}}}}"#
        }
        let transport = ReaderXWebFeedTransport(["Bookmarks": [
            page([], next: "A"), page([item], next: "A"), page([], next: "A"),
            page([item], next: "A"), page([item], next: "B"), page([item], next: "B")
        ]])
        let source = ReaderXWebSource(sessions: ReaderXWebFixtureSession(), transport: transport, bearer: "fixture")
        let store = ReaderStore(source: source, account: "sample")
        await store.browse(.bookmarks)
        precondition(store.sections[.bookmarks]?.loaded == true && store.sections[.bookmarks]?.next == nil)
        await store.browse(.bookmarks)
        precondition(store.sections[.bookmarks]?.ids == ["7"] && store.saved.isEmpty)
        await store.browse(.bookmarks, more: true)
        precondition(store.sections[.bookmarks]?.failure == nil && store.sections[.bookmarks]?.next == nil)
        precondition(store.sections[.bookmarks]?.ids == ["7"])
        await store.browse(.bookmarks, more: true)
        await store.browse(.bookmarks)
        await store.browse(.bookmarks, more: true)
        precondition(store.sections[.bookmarks]?.next == "B")
        await store.browse(.bookmarks, more: true)
        precondition(store.sections[.bookmarks]?.failure == nil && store.sections[.bookmarks]?.next == nil)
        precondition(store.sections[.bookmarks]?.ids == ["7"])
        let requests = await transport.requests()
        precondition(requests.count == 6)
    }

    private static func variables(in request: URLRequest) -> [String: Any] {
        guard let url = request.url,
              let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "variables" })?.value,
              let data = value.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return object
    }

    private static func failuresAreMapped() async throws {
        let cases: [(Int, String, ReaderFailure)] = [
            (403, "", .forbidden),
            (429, "", .limited),
            (200, #"{"errors":[{"message":"failed"}]}"#, .malformed)
        ]
        for (status, body, expected) in cases {
            let transport = ReaderXWebFixtureTransport(["HomeLatestTimeline": (status, body)])
            let source = ReaderXWebSource(
                sessions: ReaderXWebFixtureSession(),
                transport: transport,
                queryIDs: ["HomeLatestTimeline": "1234567890123456"],
                bearer: "fixture-bearer"
            )
            do {
                _ = try await source.following(account: "A", request: .initial)
                preconditionFailure("expected failure")
            } catch {
                precondition(ReaderFailure(error) == expected)
            }
        }
    }

    private static func threadPaginationAndShowMoreCursor() async throws {
        let first = #"""
        {"data":{"threaded_conversation_with_injections_v2":{"instructions":[
          {"type":"TimelineAddEntries","entries":[
            {"entryId":"tweet-1","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"1","core":{"user_results":{"result":{"legacy":{"name":"Alice","screen_name":"Alice"}}}},
              "legacy":{"full_text":"focal post","created_at":"Wed Oct 10 20:19:24 +0000 2018","reply_count":3}
            }}}}},
            {"entryId":"tweet-2","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"2","core":{"user_results":{"result":{"legacy":{"name":"Reply","screen_name":"reply"}}}},
              "legacy":{"full_text":"first reply","created_at":"Wed Oct 10 20:20:00 +0000 2018","in_reply_to_status_id_str":"1"}
            }}}}},
            {"entryId":"cursor-showmore-1","content":{"entryType":"TimelineTimelineCursor","cursorType":"ShowMoreThreads","value":"REPLY_C1"}}
          ]}
        ]}}}
        """#
        let second = #"""
        {"data":{"threaded_conversation_with_injections_v2":{"instructions":[
          {"type":"TimelineAddEntries","entries":[
            {"entryId":"tweet-5","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"5","core":{"user_results":{"result":{"legacy":{"name":"Alice","screen_name":"alice"}}}},
              "legacy":{"full_text":"author follow-up","created_at":"Wed Oct 10 20:21:00 +0000 2018","in_reply_to_status_id_str":"2"}
            }}}}},
            {"entryId":"tweet-6","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"6","core":{"user_results":{"result":{"legacy":{"name":"Bob","screen_name":"bob"}}}},
              "legacy":{"full_text":"second root reply","created_at":"Wed Oct 10 20:22:00 +0000 2018","in_reply_to_status_id_str":"1"}
            }}}}},
            {"entryId":"tweet-9","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"9","core":{"user_results":{"result":{"legacy":{"name":"Other","screen_name":"other"}}}},
              "legacy":{"full_text":"unrelated","created_at":"Wed Oct 10 20:23:00 +0000 2018"}
            }}}}},
            {"entryId":"cursor-bottom-2","content":{"entryType":"TimelineTimelineCursor","cursor_type":"Bottom","value":"REPLY_C2"}}
          ]}
        ]}}}
        """#
        let terminal = #"""
        {"data":{"threaded_conversation_with_injections_v2":{"instructions":[
          {"type":"TimelineAddEntries","entries":[
            {"entryId":"cursor-bottom-2","content":{"entryType":"TimelineTimelineCursor","cursorType":"Bottom","value":"REPLY_C2"}}
          ]}
        ]}}}
        """#
        let transport = ReaderXWebFeedTransport([
            "TweetDetail": [first, second, terminal]
        ])
        let source = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: transport,
            queryIDs: ["TweetDetail": "abcdefghijklmnop"],
            bearer: "fixture-bearer"
        )
        let store = ReaderStore(source: source, account: "A")
        await store.loadThread("1")
        let initial = try require(store.threads["1"], "initial thread")
        precondition(initial.replies.map(\.id) == ["2"])
        precondition(initial.next == "REPLY_C1")
        precondition(initial.authorReplyCount == 0)

        await store.loadMoreReplies("1")
        let expanded = try require(store.threads["1"], "expanded thread")
        precondition(expanded.replyRows.map(\.id) == ["2", "5", "6"])
        precondition(expanded.otherPosts.map(\.id) == ["9"])
        precondition(expanded.next == "REPLY_C2")
        precondition(expanded.authorReplyCount == 1)
        let authorRows = expanded.filteredReplyRows(.author)
        precondition(authorRows.count == 1 && authorRows[0].id == "5" &&
                     authorRows[0].parentHandle == "reply" && authorRows[0].depth == 0)

        await store.loadMoreReplies("1")
        let ended = try require(store.threads["1"], "ended thread")
        precondition(ended.next == nil && store.threadMoreErrors["1"] == nil)
        precondition(ended.replies.map(\.id) == ["2", "5", "6"])

        let requests = await transport.requests()
        precondition(requests.count == 3)
        let page2Vars = variables(in: requests[1])
        precondition(page2Vars["cursor"] as? String == "REPLY_C1")
        precondition(page2Vars["referrer"] as? String == "tweet")
        precondition(page2Vars["focalTweetId"] as? String == "1")
    }

    private static func missingSessionDoesNotFallBack() async throws {
        let source = ReaderXWebSource(
            sessions: ReaderXWebMissingSession(),
            transport: ReaderXWebFixtureTransport([:]),
            queryIDs: ["HomeLatestTimeline": "1234567890123456"],
            bearer: "fixture-bearer"
        )
        let store = ReaderStore(source: source, account: "A")
        await store.start()
        await store.start(.recommended)
        precondition(store.isLive)
        precondition(store.timeline.entries.isEmpty)
        precondition(store.timeline.failure == .forbidden)
        precondition(store.timeline.failure?.needsSignIn == true)
        precondition(store.recommendedTimeline.entries.isEmpty)
        precondition(store.recommendedTimeline.failure == .forbidden)
    }

    private static func bootstrapCachePersistsAndSkipsHomeFetch() async throws {
        let keyBytes = Array(UInt8(0)..<UInt8(48))
        let rows = (0..<16).map { row in
            (0..<11).map { column in String(10 + row + column * 10) }.joined(separator: " ")
        }
        let path = "M 10,30 C " + rows.joined(separator: " C ")
        let encodedKey = Data(keyBytes).base64EncodedString()
        let frames = (0..<4).map { index in
            #"<svg id="loading-x-anim-\#(index)"><g><path d="M 0 0"/><path d="\#(path)"/></g></svg>"#
        }.joined()
        let token = "AAAAAAAAAAAAAAAAAAAA" + String(repeating: "B", count: 44)
        let homeHTML = """
        <meta name="twitter-site-verification" content="\(encodedKey)">
        \(frames)
        <script src="https://abs.twimg.com/x-web/x-web/assets/entry-client.js"></script>
        """
        let scriptBody = """
        const b = "Bearer \(token)";
        const q1 = {queryId:"QID_HOME_LATEST_12345",operationName:"HomeLatestTimeline"};
        const q2 = {queryId:"QID_HOME_TIMELINE_123",operationName:"HomeTimeline"};
        const q3 = {queryId:"QID_TWEET_DETAIL_1234",operationName:"TweetDetail"};
        """
        let timelineJSON = #"""
        {"data":{"home":{"home_timeline_urt":{"instructions":[
          {"type":"TimelineAddEntries","entries":[
            {"entryId":"tweet-42","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"42","core":{"user_results":{"result":{"legacy":{"name":"Cache","screen_name":"cache"}}}},
              "legacy":{"full_text":"cached startup","created_at":"Wed Oct 10 20:19:24 +0000 2018"}
            }}}}}
          ]}
        ]}}}}
        """#

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nx-bootstrap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cacheURL = dir.appendingPathComponent("bootstrap.json")

        let cache1 = ReaderXWebBootstrapCache(url: cacheURL)
        let transport1 = ReaderXWebFixtureTransport([
            "home": (200, homeHTML),
            "entry-client.js": (200, scriptBody),
            "HomeLatestTimeline": (200, timelineJSON)
        ])
        let tx1 = ReaderXWebTransactionIDProvider(
            sessions: ReaderXWebFixtureSession(),
            transport: transport1,
            storage: cache1
        )
        let source1 = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: transport1,
            transactionID: { method, path in await tx1.transactionID(method: method, path: path) },
            storage: cache1,
            onTransactionSnapshot: { snapshot in await tx1.seed(snapshot) },
            onInvalidateTransaction: { await tx1.invalidate() }
        )
        let page1 = try await source1.following(account: "A", request: .initial)
        precondition(page1.entries.map(\.postID) == ["42"])
        let reqs1 = await transport1.requests()
        precondition(reqs1.filter { $0.url?.lastPathComponent == "home" }.count == 1)
        precondition(reqs1.filter { $0.url?.lastPathComponent == "entry-client.js" }.count == 1)
        precondition(reqs1.last?.value(forHTTPHeaderField: "x-client-transaction-id")?.isEmpty == false)
        let warm1 = await tx1.hasWarmSnapshot()
        precondition(warm1)

        // Verify disk cache contains zero cookies or user secrets.
        let diskText = try String(contentsOf: cacheURL, encoding: .utf8)
        precondition(!diskText.contains("auth_token") && !diskText.contains("fixture-csrf") && !diskText.contains("ct0"))
        precondition(diskText.contains("QID_HOME_LATEST_12345"))

        // Cold restart using only the disk cache: zero /home or .js requests!
        let cache2 = ReaderXWebBootstrapCache(url: cacheURL)
        let transport2 = ReaderXWebFixtureTransport([
            "HomeLatestTimeline": (200, timelineJSON)
        ])
        let tx2 = ReaderXWebTransactionIDProvider(
            sessions: ReaderXWebFixtureSession(),
            transport: transport2,
            storage: cache2
        )
        let source2 = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: transport2,
            transactionID: { method, path in await tx2.transactionID(method: method, path: path) },
            storage: cache2,
            onTransactionSnapshot: { snapshot in await tx2.seed(snapshot) },
            onInvalidateTransaction: { await tx2.invalidate() }
        )
        let status = await source2.bootstrapStatus()
        precondition(status.cached && status.operationCount >= 8)
        let page2 = try await source2.following(account: "A", request: .initial)
        precondition(page2.entries.map(\.postID) == ["42"])
        let reqs2 = await transport2.requests()
        precondition(reqs2.count == 1)
        precondition(reqs2[0].url?.lastPathComponent == "HomeLatestTimeline")
        precondition(reqs2[0].url?.path.contains("QID_HOME_LATEST_12345") == true)
        precondition(reqs2[0].value(forHTTPHeaderField: "x-client-transaction-id")?.isEmpty == false)

        await source2.clearBootstrapCache()
        let clearedStatus = await source2.bootstrapStatus()
        let warm2 = await tx2.hasWarmSnapshot()
        precondition(!clearedStatus.cached)
        precondition(!warm2)
        precondition(!FileManager.default.fileExists(atPath: cacheURL.path))
    }

    private static func selfHealsMissingFeaturesAndVariablesOn422() async throws {
        // Parser safety checks
        let badObject: [String: Any] = ["errors": [[
            "message": "The following features cannot be null: valid_flag_one, bad flag!, https://evil.com, second_flag_2"
        ]]]
        precondition(ReaderXWebRegistryParser.missingFeatures(in: badObject) == ["valid_flag_one", "second_flag_2"])
        let varObject: [String: Any] = ["errors": [[
            "message": #"Variable "$__relay_internal__pv__future_flag_provider" of required type "Boolean!" was not provided."#
        ]]]
        precondition(ReaderXWebRegistryParser.missingBooleanVariables(in: varObject) == ["__relay_internal__pv__future_flag_provider"])

        actor HealTransport: ReaderXWebTransport {
            var responses: [(Int, String)]
            var recorded = [URLRequest]()
            init(_ responses: [(Int, String)]) { self.responses = responses }
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                recorded.append(request)
                let (status, body) = responses.isEmpty ? (500, "") : responses.removeFirst()
                let http = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
                return (Data(body.utf8), http)
            }
            func requests() -> [URLRequest] { recorded }
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nx-heal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = ReaderXWebBootstrapCache(url: dir.appendingPathComponent("heal.json"))

        let okTimeline = #"""
        {"data":{"home":{"home_timeline_urt":{"instructions":[
          {"type":"TimelineAddEntries","entries":[
            {"entryId":"tweet-77","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"77","core":{"user_results":{"result":{"legacy":{"name":"Heal","screen_name":"heal"}}}},
              "legacy":{"full_text":"healed","created_at":"Wed Oct 10 20:19:24 +0000 2018"}
            }}}}}
          ]}
        ]}}}}
        """#
        let err422Feature = #"{"errors":[{"message":"The following features cannot be null: future_feature_a, future_feature_b"}]}"#
        let transport = HealTransport([(422, err422Feature), (200, okTimeline)])
        let source = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: transport,
            queryIDs: ["HomeLatestTimeline": "1234567890123456"],
            bearer: "fixture-bearer",
            storage: cache
        )
        let page = try await source.following(account: "A", request: .initial)
        precondition(page.entries.map(\.postID) == ["77"])
        let reqs = await transport.requests()
        precondition(reqs.count == 2)
        let secondQuery = URLComponents(url: reqs[1].url!, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "features" })?.value ?? ""
        precondition(secondQuery.contains(#""future_feature_a":false"#))
        precondition(secondQuery.contains(#""future_feature_b":false"#))
        precondition(cache.loadRegistry()?.extraFeatures["future_feature_a"] == false)

        // Search missing required Boolean! variable self-healing
        let okSearch = #"""
        {"data":{"search_by_raw_query":{"search_timeline":{"timeline":{"instructions":[
          {"type":"TimelineAddEntries","entries":[
            {"entryId":"tweet-88","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"88","core":{"user_results":{"result":{"legacy":{"name":"Search","screen_name":"search"}}}},
              "legacy":{"full_text":"found","created_at":"Wed Oct 10 20:19:24 +0000 2018"}
            }}}}}
          ]}
        ]}}}}}
        """#
        let err422Var = #"{"errors":[{"message":"Variable \"$__relay_internal__pv__new_search_flag\" of required type \"Boolean!\" was not provided."}]}"#
        let searchTransport = HealTransport([(422, err422Var), (200, okSearch)])
        let searchSource = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: searchTransport,
            queryIDs: ["SearchByRawQuery": "1234567890123456"],
            bearer: "fixture-bearer",
            storage: cache
        )
        let searchPage = try await searchSource.browse(.search("swift", order: .latest), cursor: nil)
        precondition(searchPage.posts.map(\.id) == ["88"])
        let searchReqs = await searchTransport.requests()
        precondition(searchReqs.count == 2)
        let searchVars = variables(in: searchReqs[1])
        precondition(searchVars["__relay_internal__pv__new_search_flag"] as? Bool == false)

        // Bounded retry: repeated 422 never loops forever
        let loopTransport = HealTransport([
            (422, #"{"errors":[{"message":"The following features cannot be null: endless_flag_1"}]}"#),
            (422, #"{"errors":[{"message":"The following features cannot be null: endless_flag_2"}]}"#),
            (500, ""), // refresh /home fails
            (422, #"{"errors":[{"message":"The following features cannot be null: endless_flag_3"}]}"#)
        ])
        let loopSource = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: loopTransport,
            queryIDs: ["HomeLatestTimeline": "1234567890123456"],
            bearer: "fixture-bearer"
        )
        do {
            _ = try await loopSource.following(account: "A", request: .initial)
            preconditionFailure("expected bounded 422 failure")
        } catch let failure as ReaderFailure {
            precondition(failure == .unavailable)
        }
        let loopRequests = await loopTransport.requests()
        precondition(loopRequests.count <= 4)
    }

    private static func diagnosticsReportsSuccessFailureAndSchemaRetry() async throws {
        final class DiagnosticsSpy: ReaderDiagnosticsReporting, @unchecked Sendable {
            private let lock = NSLock()
            private var items = [(ReaderDiagnosticOperation, ReaderDiagnosticOutcome)]()
            func record(operation: ReaderDiagnosticOperation, elapsedMs: Int, outcome: ReaderDiagnosticOutcome) {
                lock.lock()
                items.append((operation, outcome))
                lock.unlock()
            }
            func snapshot() -> [(ReaderDiagnosticOperation, ReaderDiagnosticOutcome)] {
                lock.lock()
                defer { lock.unlock() }
                return items
            }
        }

        let spy = DiagnosticsSpy()
        let transport = ReaderXWebFixtureTransport([
            "HomeLatestTimeline": (403, "")
        ])
        let source = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: transport,
            queryIDs: ["HomeLatestTimeline": "1234567890123456"],
            bearer: "fixture-bearer",
            diagnostics: spy
        )
        do {
            _ = try await source.following(account: "A", request: .initial)
            preconditionFailure("expected 403 forbidden")
        } catch let failure as ReaderFailure {
            precondition(failure == .forbidden)
        }
        let events = spy.snapshot()
        precondition(events.count == 1 && events[0].0 == .following)
        if case .failed(let failure, let http, _) = events[0].1 {
            precondition(failure == .forbidden && http == 403)
        } else {
            preconditionFailure("expected failed(403) diagnostic")
        }
    }

    private static func resetSessionAndRecoverAfterSignIn() async throws {
        actor MutableSession: ReaderXWebSessionProviding {
            var current: ReaderXWebSession?
            func set(_ next: ReaderXWebSession?) { current = next }
            func session() async -> ReaderXWebSession? { current }
        }

        let sessionBox = MutableSession()
        let okTimeline = #"""
        {"data":{"home":{"home_timeline_urt":{"instructions":[
          {"type":"TimelineAddEntries","entries":[
            {"entryId":"tweet-99","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"99","core":{"user_results":{"result":{"legacy":{"name":"SignedIn","screen_name":"signedin"}}}},
              "legacy":{"full_text":"after login","created_at":"Wed Oct 10 20:19:24 +0000 2018"}
            }}}}}
          ]}
        ]}}}}
        """#
        let transport = ReaderXWebFixtureTransport(["HomeLatestTimeline": (200, okTimeline)])
        let source = ReaderXWebSource(
            sessions: sessionBox,
            transport: transport,
            queryIDs: ["HomeLatestTimeline": "1234567890123456"],
            bearer: "fixture-bearer"
        )
        let store = ReaderStore(source: source, account: "x-web")
        store.choose(.following)
        await store.start(.following)
        precondition(store.timeline.failure == .forbidden)
        precondition(store.timeline.entries.isEmpty)

        await sessionBox.set(ReaderXWebSession(cookieHeader: "auth_token=new; ct0=csrf", csrfToken: "csrf", userID: "555"))
        await source.resetSession()
        await store.recoverAfterSignIn()
        precondition(store.timeline.failure == nil)
        precondition(store.timeline.entries.map(\.postID) == ["99"])
    }

    private static func nxDiagnosticsRecordsNativeReaderOperations() {
        let log = NXDiagnostics()
        log.recordCompletedOperation(area: .reader, entry: .readerFeed, terminal: .complete, level: .success, elapsedMs: 145)
        log.recordCompletedOperation(area: .reader, entry: .readerBootstrap, terminal: .schemaRetry, level: .warning, elapsedMs: 30, http: 422)
        log.recordCompletedOperation(area: .reader, entry: .readerFeed, terminal: .readerAuth, level: .failure, elapsedMs: 88, http: 401)
        precondition(log.events.count == 6)
        precondition(log.recentIssues.count == 2)
        let report = log.report(onlyIssues: false, context: .init(
            version: "2.6.0", build: "39", systemVersion: "18.5",
            proxyEnabled: false, lowPower: false, nativePlayback: true, network: nil
        ))
        precondition(report.summaries.count == 3)
        precondition(report.summaries[0].outcome == .failed && report.summaries[0].http == 401)
        precondition(report.summaries[2].outcome == .succeeded && report.summaries[2].area == .reader)
        let text = report.text()
        precondition(text.contains("原生阅读") && text.contains("HTTP 401") && text.contains("HTTP 422"))
    }

    private static func parsesRichContentCardsPollsNotesArticlesGIFAndDropsPromoted() throws {
        let json = #"""
        {"data":{"home":{"home_timeline_urt":{"instructions":[
          {"type":"TimelineAddEntries","entries":[
            {"entryId":"promoted-tweet-1","content":{"entryType":"TimelineTimelineItem","itemContent":{
              "promotedMetadata":{"impressionId":"ad-1"},
              "tweet_results":{"result":{
                "rest_id":"100","core":{"user_results":{"result":{"legacy":{"name":"Ad","screen_name":"ad"}}}},
                "legacy":{"full_text":"Buy now","created_at":"Wed Oct 10 20:19:24 +0000 2018"}
              }}
            }}},
            {"entryId":"tweet-201","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"201","core":{"user_results":{"result":{"legacy":{"name":"Writer","screen_name":"writer"}}}},
              "legacy":{
                "full_text":"Check this link https://t.co/abc123",
                "created_at":"Wed Oct 10 20:19:24 +0000 2018",
                "entities":{"urls":[{"url":"https://t.co/abc123","expanded_url":"https://example.org/post/1"}]}
              },
              "card":{"legacy":{
                "name":"summary_large_image",
                "binding_values":[
                  {"key":"title","value":{"string_value":"Deep Dive &amp; Guide"}},
                  {"key":"description","value":{"string_value":"A clean summary."}},
                  {"key":"vanity_url","value":{"string_value":"example.org"}},
                  {"key":"card_url","value":{"string_value":"https://t.co/abc123"}},
                  {"key":"summary_photo_image_large","value":{"image_value":{"url":"https://pbs.twimg.com/card_img/1/cover.jpg"}}}
                ]
              }},
              "birdwatch_pivot":{
                "title":"读者添加了背景信息",
                "subtitle":{"text":"补充来源 &amp; 核查说明。"}
              }
            }}}}},
            {"entryId":"tweet-202","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"202","core":{"user_results":{"result":{"legacy":{"name":"Voter","screen_name":"voter"}}}},
              "legacy":{"full_text":"Which one?","created_at":"Wed Oct 10 20:19:24 +0000 2018"},
              "card":{"legacy":{
                "name":"poll3choice_text_only",
                "binding_values":[
                  {"key":"choice1_label","value":{"string_value":"SwiftUI"}},
                  {"key":"choice1_count","value":{"string_value":"120"}},
                  {"key":"choice2_label","value":{"string_value":"UIKit"}},
                  {"key":"choice2_count","value":{"string_value":"80"}},
                  {"key":"choice3_label","value":{"string_value":"Both"}},
                  {"key":"choice3_count","value":{"string_value":"50"}},
                  {"key":"counts_are_final","value":{"boolean_value":true}},
                  {"key":"end_datetime_utc","value":{"string_value":"2026-12-01T00:00:00Z"}}
                ]
              }}
            }}}}},
            {"entryId":"tweet-203","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"203","core":{"user_results":{"result":{"legacy":{"name":"Author","screen_name":"author"}}}},
              "legacy":{
                "full_text":"Read article https://t.co/art1",
                "created_at":"Wed Oct 10 20:19:24 +0000 2018",
                "entities":{"urls":[{"url":"https://t.co/art1","expanded_url":"https://x.com/i/article/9988"}]}
              },
              "article":{"article_results":{"result":{
                "rest_id":"9988",
                "title":"Native iOS Reading Architecture",
                "preview_text":"How zero-WebKit feeds stay smooth.",
                "cover_media":{"media_info":{"original_img_url":"https://pbs.twimg.com/media/article_cover.jpg"}}
              }}}
            }}}}},
            {"entryId":"tweet-204","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"204","core":{"user_results":{"result":{"legacy":{"name":"Gif","screen_name":"gif"}}}},
              "legacy":{
                "full_text":"Looping gif",
                "created_at":"Wed Oct 10 20:19:24 +0000 2018",
                "extended_entities":{"media":[{
                  "id_str":"m900",
                  "type":"animated_gif",
                  "media_url_https":"https://pbs.twimg.com/tweet_video_thumb/gif.jpg",
                  "sensitive_media_warning":{"adult_content":false,"graphic_violence":true,"other":false},
                  "video_info":{"aspect_ratio":[16,9],"variants":[
                    {"content_type":"video/mp4","bit_rate":0,"url":"https://video.twimg.com/tweet_video/gif.mp4"}
                  ]}
                }]}
              }
            }}}}}
          ]}
        ]}}}}
        """#
        let obj = try require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], "root")
        let page = try ReaderXWebParsing.homePage(from: obj)
        // Promoted tweet must be excluded
        precondition(page.entries.map(\.postID) == ["201", "202", "203", "204"])
        let byID = Dictionary(uniqueKeysWithValues: page.posts.map { ($0.id, $0) })

        // LinkCard + CommunityNote + duplicate plain link suppressed
        let p201 = try require(byID["201"], "201")
        let card = try require(p201.linkCard, "linkCard")
        precondition(card.title == "Deep Dive & Guide")
        precondition(card.description == "A clean summary.")
        precondition(card.domain == "example.org")
        precondition(card.url.absoluteString == "https://example.org/post/1")
        precondition(card.imageURL?.absoluteString == "https://pbs.twimg.com/card_img/1/cover.jpg")
        precondition(card.largeImage)
        precondition(p201.links.isEmpty)
        let note = try require(p201.communityNote, "communityNote")
        precondition(note.title == "读者添加了背景信息" && note.body == "补充来源 & 核查说明。")

        // Poll
        let p202 = try require(byID["202"], "202")
        let poll = try require(p202.poll, "poll")
        precondition(poll.choices.count == 3 && poll.totalVotes == 250 && poll.isFinal)
        precondition(poll.winningChoiceID == 1 && poll.endsAt != nil)

        // Article
        let p203 = try require(byID["203"], "203")
        let article = try require(p203.article, "article")
        precondition(article.title == "Native iOS Reading Architecture")
        precondition(article.preview == "How zero-WebKit feeds stay smooth.")
        precondition(article.coverURL?.absoluteString == "https://pbs.twimg.com/media/article_cover.jpg")
        precondition(article.url?.absoluteString == "https://x.com/i/article/9988")
        precondition(p203.links.isEmpty)

        // GIF + Sensitive Media Warning
        let p204 = try require(byID["204"], "204")
        let gif = try require(p204.media.first, "gif")
        precondition(gif.isAnimatedGIF && gif.duration == nil)
        precondition(gif.sensitiveWarning == "可能包含敏感画面")
    }

    private static func independentProfileTabsUseDedicatedEndpoints() async throws {
        let userResp = #"""
        {"data":{"user":{"result":{"rest_id":"1","legacy":{"name":"Author","screen_name":"author"}}}}}
        """#
        func timelineJSON(id: String, text: String, withPhoto: Bool) -> String {
            let mediaPart = withPhoto
                ? #","extended_entities":{"media":[{"id_str":"m1","type":"photo","media_url_https":"https://pbs.twimg.com/media/m1.jpg"}]}"#
                : ""
            return #"""
            {"data":{"user":{"result":{"timeline_v2":{"timeline":{"instructions":[
              {"type":"TimelineAddEntries","entries":[
                {"entryId":"tweet-\#(id)","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
                  "rest_id":"\#(id)","core":{"user_results":{"result":{"legacy":{"name":"Author","screen_name":"author"}}}},
                  "legacy":{"full_text":"\#(text)","created_at":"Wed Oct 10 20:19:24 +0000 2018"\#(mediaPart)}
                }}}}}
              ]}
            ]}}}}}}
            """#
        }
        let transport = ReaderXWebFixtureTransport([
            "UserByRestId": (200, userResp),
            "UserByScreenName": (200, userResp),
            "UserTweets": (200, timelineJSON(id: "301", text: "post", withPhoto: false)),
            "UserRepliesTimeline": (200, timelineJSON(id: "302", text: "reply", withPhoto: false)),
            "UserMedia": (200, timelineJSON(id: "303", text: "photo", withPhoto: true)),
            "Likes": (200, timelineJSON(id: "304", text: "liked", withPhoto: false))
        ])
        let source = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: transport,
            queryIDs: [
                "UserByRestId": "1234567890123456",
                "UserByScreenName": "1234567890123456",
                "UserTweets": "1234567890123456",
                "UserRepliesTimeline": "1234567890123456",
                "UserTweetsAndReplies": "1234567890123456",
                "UserMedia": "1234567890123456",
                "Likes": "1234567890123456"
            ],
            bearer: "fixture-bearer"
        )
        let posts = try await source.browse(.profile(nil, tab: .posts), cursor: nil)
        let replies = try await source.browse(.profile(nil, tab: .replies), cursor: nil)
        let media = try await source.browse(.profile(nil, tab: .media), cursor: nil)
        let likes = try await source.browse(.profile(nil, tab: .likes), cursor: nil)
        precondition(posts.posts.map(\.id) == ["301"])
        precondition(replies.posts.map(\.id) == ["302"])
        precondition(media.posts.map(\.id) == ["303"])
        precondition(likes.posts.map(\.id) == ["304"])

        // Also verify 404 fallback from UserRepliesTimeline -> UserTweetsAndReplies.
        let fallbackTransport = ReaderXWebFixtureTransport([
            "UserByRestId": (200, userResp),
            "UserRepliesTimeline": (404, ""),
            "UserTweetsAndReplies": (200, timelineJSON(id: "305", text: "legacy reply", withPhoto: false))
        ])
        let fallbackSource = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: fallbackTransport,
            queryIDs: [
                "UserByRestId": "1234567890123456",
                "UserRepliesTimeline": "1234567890123456",
                "UserTweetsAndReplies": "1234567890123456"
            ],
            bearer: "fixture-bearer"
        )
        let fallbackReplies = try await fallbackSource.browse(.profile(nil, tab: .replies), cursor: nil)
        precondition(fallbackReplies.posts.map(\.id) == ["305"])
    }

    private static func emptyProfileTabsClearCursorsAndAvoidPaginationLoops() async throws {
        let userResp = #"{"data":{"user":{"result":{"rest_id":"1","legacy":{"name":"Author","screen_name":"author"}}}}}"#
        func emptyTimeline(cursor: String) -> String {
            #"""
            {"data":{"user":{"result":{"timeline_v2":{"timeline":{"instructions":[
              {"type":"TimelineAddEntries","entries":[
                {"entryId":"cursor-top-1","content":{"entryType":"TimelineTimelineCursor","cursorType":"Top","value":"TOP"}},
                {"entryId":"cursor-bottom-1","content":{"entryType":"TimelineTimelineCursor","cursorType":"Bottom","value":"\#(cursor)"}}
              ]}
            ]}}}}}}
            """#
        }
        func postTimeline(id: String, cursor: String) -> String {
            #"""
            {"data":{"user":{"result":{"timeline_v2":{"timeline":{"instructions":[
              {"type":"TimelineAddEntries","entries":[
                {"entryId":"tweet-\#(id)","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
                  "rest_id":"\#(id)","core":{"user_results":{"result":{"legacy":{"name":"Author","screen_name":"author"}}}},
                  "legacy":{"full_text":"hello \#(id)","created_at":"Wed Oct 10 20:19:24 +0000 2018"}
                }}}}},
                {"entryId":"cursor-bottom-1","content":{"entryType":"TimelineTimelineCursor","cursorType":"Bottom","value":"\#(cursor)"}}
              ]}
            ]}}}}}}
            """#
        }

        // 1. All 4 profile tabs returning 0 items + non-nil bottom cursor must terminate immediately.
        let emptyTransport = ReaderXWebFeedTransport([
            "UserByRestId": [userResp, userResp, userResp, userResp],
            "UserTweets": [emptyTimeline(cursor: "P-END-1"), emptyTimeline(cursor: "P-END-2")],
            "UserRepliesTimeline": [emptyTimeline(cursor: "R-END-1"), emptyTimeline(cursor: "R-END-2")],
            "UserMedia": [emptyTimeline(cursor: "M-END-1"), emptyTimeline(cursor: "M-END-2")],
            "Likes": [emptyTimeline(cursor: "L-END-1"), emptyTimeline(cursor: "L-END-2")]
        ])
        let emptySource = ReaderXWebSource(sessions: ReaderXWebFixtureSession(), transport: emptyTransport, bearer: "fixture")
        let emptyStore = ReaderStore(source: emptySource, account: "sample")
        for tab in ReaderProfileTab.allCases {
            let section = ReaderSection.profile(nil, tab: tab)
            await emptyStore.browse(section, initial: true)
            let state = emptyStore.sections[section]
            precondition(state?.loaded == true && state?.loading == false && state?.loadingMore == false)
            precondition(state?.ids.isEmpty == true && state?.next == nil && state?.failure == nil)
            precondition(state?.profile?.handle == "author")
            // Any subsequent load-more call must be a no-op with zero network requests.
            await emptyStore.browse(section, more: true)
        }
        let emptyRequests = await emptyTransport.requests()
        // Profile header lookup is cached across initial tab switches (1 UserByRestId + 4 tab requests = 5).
        precondition(emptyRequests.count == 5)
        precondition(emptyRequests.filter { $0.url?.lastPathComponent == "UserByRestId" }.count == 1)
        // Explicit pull-to-refresh invalidates the profile cache and refreshes UserByRestId.
        await emptyStore.browse(.profile(nil, tab: .posts), more: false, initial: false)
        let afterRefresh = await emptyTransport.requests()
        precondition(afterRefresh.filter { $0.url?.lastPathComponent == "UserByRestId" }.count == 2)

        // 2. Non-empty profile reaching an empty tail page with a fresh bottom cursor terminates cleanly
        //    and skips redundant UserByRestId lookups during pagination.
        let pagingTransport = ReaderXWebFeedTransport([
            "UserByRestId": [userResp],
            "UserTweets": [postTimeline(id: "401", cursor: "C1"), emptyTimeline(cursor: "C2")]
        ])
        let pagingSource = ReaderXWebSource(sessions: ReaderXWebFixtureSession(), transport: pagingTransport, bearer: "fixture")
        let pagingStore = ReaderStore(source: pagingSource, account: "sample")
        let postsSection = ReaderSection.profile(nil, tab: .posts)
        await pagingStore.browse(postsSection, initial: true)
        precondition(pagingStore.sections[postsSection]?.ids == ["401"])
        precondition(pagingStore.sections[postsSection]?.next == "C1")
        await pagingStore.browse(postsSection, more: true)
        precondition(pagingStore.sections[postsSection]?.ids == ["401"])
        precondition(pagingStore.sections[postsSection]?.next == nil)
        precondition(pagingStore.sections[postsSection]?.failure == nil)
        precondition(pagingStore.sections[postsSection]?.profile?.handle == "author")
        await pagingStore.browse(postsSection, more: true)
        let pagingRequests = await pagingTransport.requests()
        precondition(pagingRequests.count == 3)
        precondition(pagingRequests.filter { $0.url?.lastPathComponent == "UserByRestId" }.count == 1)

        // 3. Empty followers/following/list/notifications/bookmarkSearch clear trailing cursors,
        //    while Home .media preserves advancing cursors on text-only pages and stops on empty pages.
        let textOnlyHome = #"""
        {"data":{"home":{"home_timeline_urt":{"instructions":[
          {"entries":[
            {"entryId":"tweet-501","content":{"itemContent":{"tweet_results":{"result":{
              "rest_id":"501","core":{"user_results":{"result":{"legacy":{"name":"Author","screen_name":"author"}}}},
              "legacy":{"full_text":"text only"}
            }}}}},
            {"entryId":"cursor-bottom","content":{"entryType":"TimelineTimelineCursor","cursorType":"Bottom","value":"H1"}}
          ]}
        ]}}}}
        """#
        let emptyHome = #"""
        {"data":{"home":{"home_timeline_urt":{"instructions":[
          {"entries":[
            {"entryId":"cursor-bottom","content":{"entryType":"TimelineTimelineCursor","cursorType":"Bottom","value":"H2"}}
          ]}
        ]}}}}
        """#
        let emptyList = #"""
        {"data":{"list":{"tweets_timeline":{"timeline":{"instructions":[
          {"entries":[{"entryId":"cursor-bottom","content":{"entryType":"TimelineTimelineCursor","cursorType":"Bottom","value":"LST1"}}]}
        ]}}}}}
        """#
        let emptyUsers = #"""
        {"data":{"user":{"result":{"timeline":{"timeline":{"instructions":[
          {"entries":[{"entryId":"cursor-bottom","content":{"entryType":"TimelineTimelineCursor","cursorType":"Bottom","value":"0|999"}}]}
        ]}}}}}}
        """#
        let emptyNotices = #"""
        {"globalObjects":{"notifications":{},"tweets":{},"users":{}},
         "timeline":{"instructions":[{"addEntries":{"entries":[{"content":{"operation":{"cursor":{"cursorType":"Bottom","value":"N1"}}}}]}}]}}
        """#
        let emptyBookmarkSearch = #"""
        {"data":{"bookmark_timeline_v2":{"timeline":{"instructions":[
          {"entries":[{"entryId":"cursor-bottom","content":{"entryType":"TimelineTimelineCursor","cursorType":"Bottom","value":"BS1"}}]}
        ]}}}}
        """#
        let miscTransport = ReaderXWebFeedTransport([
            "HomeLatestTimeline": [textOnlyHome, emptyHome],
            "ListLatestTweetsTimeline": [emptyList],
            "Followers": [emptyUsers],
            "Following": [emptyUsers],
            "all.json": [emptyNotices],
            "BookmarkSearchTimeline": [emptyBookmarkSearch]
        ])
        let miscSource = ReaderXWebSource(sessions: ReaderXWebFixtureSession(), transport: miscTransport, bearer: "fixture")
        let miscStore = ReaderStore(source: miscSource, account: "sample")
        await miscStore.browse(.media, initial: true)
        precondition(miscStore.sections[.media]?.ids.isEmpty == true && miscStore.sections[.media]?.next == "H1")
        await miscStore.browse(.media, more: true)
        precondition(miscStore.sections[.media]?.ids.isEmpty == true && miscStore.sections[.media]?.next == nil)
        let listSection = ReaderSection.list(id: "12345", name: "List")
        let followersSection = ReaderSection.followers(handle: "author", userID: "1")
        let followingSection = ReaderSection.following(handle: "author", userID: "1")
        let bookmarkSearchSection = ReaderSection.bookmarkSearch("swift")
        for sec in [listSection, followersSection, followingSection, .notifications, bookmarkSearchSection] {
            await miscStore.browse(sec, initial: true)
            precondition(miscStore.sections[sec]?.loaded == true && miscStore.sections[sec]?.next == nil && miscStore.sections[sec]?.failure == nil)
        }

        // 4. Following/Followers non-empty final page with X's "0|..." sentinel cursor stops immediately,
        //    while non-zero cursors paginate once and terminate cleanly on the "0|..." page.
        func userListPage(handle: String, uid: String, cursor: String) -> String {
            #"""
            {"data":{"user":{"result":{"timeline":{"timeline":{"instructions":[
              {"entries":[
                {"entryId":"user-\#(uid)","content":{"itemContent":{"user_results":{"result":{
                  "rest_id":"\#(uid)","legacy":{"name":"\#(handle)","screen_name":"\#(handle)"}
                }}}}},
                {"entryId":"cursor-bottom","content":{"entryType":"TimelineTimelineCursor","cursorType":"Bottom","value":"\#(cursor)"}}
              ]}
            ]}}}}}}
            """#
        }
        let followTransport = ReaderXWebFeedTransport([
            "Following": [
                userListPage(handle: "alice", uid: "101", cursor: "1798000001|9001"),
                userListPage(handle: "bob", uid: "102", cursor: "0|9002")
            ],
            "Followers": [
                userListPage(handle: "carol", uid: "103", cursor: "0|9003")
            ]
        ])
        let followSource = ReaderXWebSource(sessions: ReaderXWebFixtureSession(), transport: followTransport, bearer: "fixture")
        let followStore = ReaderStore(source: followSource, account: "sample")
        await followStore.browse(followingSection, initial: true)
        precondition(followStore.sections[followingSection]?.accounts.map(\.handle) == ["alice"])
        precondition(followStore.sections[followingSection]?.next == "1798000001|9001")
        await followStore.browse(followingSection, more: true)
        precondition(followStore.sections[followingSection]?.accounts.map(\.handle) == ["alice", "bob"])
        precondition(followStore.sections[followingSection]?.next == nil)
        precondition(followStore.sections[followingSection]?.failure == nil)
        await followStore.browse(followingSection, more: true)
        await followStore.browse(followersSection, initial: true)
        precondition(followStore.sections[followersSection]?.accounts.map(\.handle) == ["carol"])
        precondition(followStore.sections[followersSection]?.next == nil)
        await followStore.browse(followersSection, more: true)
        let followRequests = await followTransport.requests()
        precondition(followRequests.count == 3)
    }

    private static func nxDiagnosticsPersistsAcrossLaunchesWhenEnabled() {
        let suiteName = "org.nx.test.diag.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nx-diag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("events.json")

        let log1 = NXDiagnostics(defaults: defaults, storageURL: fileURL)
        precondition(!log1.persistAcrossLaunches)
        log1.recordCompletedOperation(area: .reader, entry: .readerFeed, terminal: .complete, level: .success, elapsedMs: 120)
        precondition(!FileManager.default.fileExists(atPath: fileURL.path))

        log1.persistAcrossLaunches = true
        precondition(FileManager.default.fileExists(atPath: fileURL.path))
        log1.recordCompletedOperation(area: .reader, entry: .readerDetail, terminal: .timeout, level: .failure, elapsedMs: 500)

        let log2 = NXDiagnostics(defaults: defaults, storageURL: fileURL)
        precondition(log2.persistAcrossLaunches && log2.events.count == 4 && log2.recentIssues.count == 1)
        log2.recordCompletedOperation(area: .reader, entry: .readerSearch, terminal: .complete, level: .success, elapsedMs: 80)
        precondition(log2.events.last?.operation == 3)

        log2.persistAcrossLaunches = false
        precondition(!FileManager.default.fileExists(atPath: fileURL.path))
    }

    private static func requestPolicyPacingAndConcurrencyCap() async throws {
        let okTimeline = #"""
        {"data":{"home":{"home_timeline_urt":{"instructions":[
          {"type":"TimelineAddEntries","entries":[
            {"entryId":"tweet-1","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"1","core":{"user_results":{"result":{"legacy":{"name":"A","screen_name":"a"}}}},
              "legacy":{"full_text":"ok","created_at":"Wed Oct 10 20:19:24 +0000 2018"}
            }}}}}
          ]}
        ]}}}}
        """#

        final class ClockBox: @unchecked Sendable {
            private let lock = NSLock()
            var current: Date
            var sleeps: [TimeInterval] = []
            init(_ start: Date) { self.current = start }
            func now() -> Date { lock.withLock { current } }
            func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
            func recordSleep(_ seconds: TimeInterval) {
                lock.withLock {
                    sleeps.append(seconds)
                    current = current.addingTimeInterval(seconds)
                }
            }
            func recordedSleeps() -> [TimeInterval] { lock.withLock { sleeps } }
        }

        let clock = ClockBox(Date(timeIntervalSince1970: 1_700_000_000))
        let transport = ReaderXWebFixtureTransport(["HomeTimeline": (200, okTimeline)])
        let source = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: transport,
            queryIDs: ["HomeTimeline": "1234567890123456"],
            bearer: "fixture-bearer",
            policy: .live,
            now: { clock.now() },
            sleep: { seconds in clock.recordSleep(seconds) }
        )

        // First 2 requests use burst capacity (0 sleep); 3rd and 4th are paced by refillInterval.
        for _ in 0..<4 {
            _ = try await source.recommended(account: "A", request: .initial)
        }
        let sleeps = clock.recordedSleeps()
        precondition(sleeps.count == 2)
        precondition(sleeps.allSatisfy { abs($0 - ReaderXWebRequestPolicy.live.refillInterval) < 0.01 })

        // Verify concurrency cap: 5 simultaneous requests never exceed maxConcurrentRequests = 2.
        actor ConcurrencyProbeTransport: ReaderXWebTransport {
            var active = 0
            var maxObserved = 0
            let body: String
            init(body: String) { self.body = body }
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                active += 1
                if active > maxObserved { maxObserved = active }
                try await Task.sleep(for: .milliseconds(25))
                active -= 1
                let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(body.utf8), http)
            }
            func peak() -> Int { maxObserved }
        }
        let probe = ConcurrencyProbeTransport(body: okTimeline)
        let concurrentSource = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: probe,
            queryIDs: ["HomeTimeline": "1234567890123456"],
            bearer: "fixture-bearer",
            policy: .testing
        )
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<5 {
                group.addTask {
                    _ = try await concurrentSource.recommended(account: "A", request: .initial)
                }
            }
            try await group.waitForAll()
        }
        let peak = await probe.peak()
        precondition(peak <= 2 && peak >= 1)
    }

    private static func rateLimitHeadersDistinguishBurst429FromWindowExhaustion() async throws {
        let okTimeline = #"""
        {"data":{"home":{"home_timeline_urt":{"instructions":[
          {"type":"TimelineAddEntries","entries":[
            {"entryId":"tweet-1","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"1","core":{"user_results":{"result":{"legacy":{"name":"A","screen_name":"a"}}}},
              "legacy":{"full_text":"ok","created_at":"Wed Oct 10 20:19:24 +0000 2018"}
            }}}}}
          ]}
        ]}}}}
        """#

        final class ClockBox: @unchecked Sendable {
            private let lock = NSLock()
            var current: Date
            var sleeps: [TimeInterval] = []
            init(_ start: Date) { self.current = start }
            func now() -> Date { lock.withLock { current } }
            func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
            func recordSleep(_ seconds: TimeInterval) { lock.withLock { sleeps.append(seconds) } }
            func recordedSleeps() -> [TimeInterval] { lock.withLock { sleeps } }
        }

        actor HeaderQueueTransport: ReaderXWebTransport {
            var queue: [(Int, String, [String: String])]
            var calls = 0
            init(_ queue: [(Int, String, [String: String])]) { self.queue = queue }
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                calls += 1
                let item = queue.isEmpty ? (200, "{}", [:]) : queue.removeFirst()
                let http = HTTPURLResponse(url: request.url!, statusCode: item.0, httpVersion: nil, headerFields: item.2)!
                return (Data(item.1.utf8), http)
            }
            func callCount() -> Int { calls }
        }

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = ClockBox(start)
        let resetFar = String(Int(start.timeIntervalSince1970 + 800))
        let resetNear = String(Int(start.timeIntervalSince1970 + 600))
        let transport = HeaderQueueTransport([
            // 1. Burst 429 with remaining > 0 and far reset -> short 15s backoff, NOT 800s!
            (429, "", ["x-rate-limit-remaining": "42", "x-rate-limit-reset": resetFar]),
            // 2. Success after 16s with low remaining quota (remaining == 3) -> shouldDeferBackgroundRequest == true
            (200, okTimeline, ["x-rate-limit-limit": "50", "x-rate-limit-remaining": "3", "x-rate-limit-reset": resetFar]),
            // 3. Another interactive call while low quota -> incurs lowQuotaDelay, returns HTTP 200 code 88
            (200, #"{"errors":[{"code":88,"message":"Rate limit exceeded"}]}"#,
             ["x-rate-limit-remaining": "0", "x-rate-limit-reset": resetNear]),
            // 4. Success after reset window passes
            (200, okTimeline, ["x-rate-limit-limit": "50", "x-rate-limit-remaining": "49"])
        ])

        var policy = ReaderXWebRequestPolicy.testing
        policy.lowQuotaDelay = 0.75
        policy.lowRemainingThreshold = 5
        let source = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: transport,
            queryIDs: ["HomeTimeline": "1234567890123456"],
            bearer: "fixture-bearer",
            policy: policy,
            now: { clock.now() },
            sleep: { s in clock.recordSleep(s) }
        )

        // Step 1: Burst 429 with remaining=42 sets short 15s cooldown (not 800s).
        do {
            _ = try await source.recommended(account: "A", request: .initial)
            preconditionFailure("expected limited")
        } catch ReaderFailure.limited {}
        let blockedAfterBurst = await source.rateLimitBlockedUntil(for: "HomeTimeline")
        precondition(blockedAfterBurst != nil)
        precondition(blockedAfterBurst!.timeIntervalSince(start) == 15)
        let deferredAfterBurst = await source.shouldDeferBackgroundRequest(for: .recommended)
        precondition(deferredAfterBurst)

        // Immediate retry during 15s window short-circuits locally without hitting transport.
        do {
            _ = try await source.recommended(account: "A", request: .initial)
            preconditionFailure("expected local cooldown")
        } catch ReaderFailure.limited {}
        let callsAfterBurstRetry = await transport.callCount()
        precondition(callsAfterBurstRetry == 1)

        // Step 2: Advance 16s -> burst cooldown expired -> succeeds with remaining=3.
        clock.advance(16)
        _ = try await source.recommended(account: "A", request: .initial)
        let callsAfterStep2 = await transport.callCount()
        precondition(callsAfterStep2 == 2)
        // Low remaining (3 <= 5) defers background polling even on HTTP 200!
        let deferredLowQuota = await source.shouldDeferBackgroundRequest(for: .recommended)
        precondition(deferredLowQuota)

        // Step 3: Next interactive call incurs lowQuotaDelay and hits HTTP 200 body error code 88 with remaining=0.
        do {
            _ = try await source.recommended(account: "A", request: .initial)
            preconditionFailure("expected code 88 limited")
        } catch ReaderFailure.limited {}
        precondition(clock.recordedSleeps().contains(where: { abs($0 - 0.75) < 0.01 }))
        // Confirmed remaining=0 locks until resetNear (~584s from start+16).
        let blockedAfterExhaust = await source.rateLimitBlockedUntil(for: "HomeTimeline")
        precondition(blockedAfterExhaust != nil)
        precondition(blockedAfterExhaust!.timeIntervalSince(clock.now()) > 500)
        // Retry during exhaustion short-circuits locally.
        do {
            _ = try await source.recommended(account: "A", request: .initial)
            preconditionFailure("expected hard cooldown")
        } catch ReaderFailure.limited {}
        let callsAfterHardRetry = await transport.callCount()
        precondition(callsAfterHardRetry == 3)

        // Step 4: Advance past resetNear -> succeeds and clears deferral!
        clock.advance(600)
        _ = try await source.recommended(account: "A", request: .initial)
        let callsAfterStep4 = await transport.callCount()
        let deferredAfterReset = await source.shouldDeferBackgroundRequest(for: .recommended)
        precondition(callsAfterStep4 == 4)
        precondition(!deferredAfterReset)

        // Step 5: Explicit Retry-After header takes precedence.
        let retryTransport = HeaderQueueTransport([
            (429, "", ["Retry-After": "45", "x-rate-limit-remaining": "0", "x-rate-limit-reset": resetFar])
        ])
        let retrySource = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: retryTransport,
            queryIDs: ["HomeTimeline": "1234567890123456"],
            bearer: "fixture-bearer",
            policy: .testing,
            now: { clock.now() }
        )
        do {
            _ = try await retrySource.recommended(account: "A", request: .initial)
            preconditionFailure("expected retry-after limited")
        } catch ReaderFailure.limited {}
        let retryUntil = await retrySource.rateLimitBlockedUntil(for: "HomeTimeline")
        precondition(retryUntil != nil && abs(retryUntil!.timeIntervalSince(clock.now()) - 45) < 0.5)
    }

    private static func restEndpointsAndGuideHonorRateLimitsWithoutCascading() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        // guide.json returning 429 must throw .limited immediately and NEVER cascade to ExplorePage.
        let guideTransport = ReaderXWebFixtureTransport([
            "guide.json": (429, ""),
            "ExplorePage": (200, "{}")
        ])
        let guideSource = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: guideTransport,
            bearer: "fixture-bearer",
            policy: .testing,
            now: { now }
        )
        do {
            _ = try await guideSource.browse(.explore, cursor: nil)
            preconditionFailure("expected guide 429 limited")
        } catch ReaderFailure.limited {}
        let guideReqs = await guideTransport.requests()
        precondition(guideReqs.count == 1 && guideReqs[0].url?.lastPathComponent == "guide.json")
        let guideCooling = await guideSource.isCoolingDown(for: .explore)
        precondition(guideCooling)

        // Immediate repeat call short-circuits without hitting transport again.
        do {
            _ = try await guideSource.browse(.explore, cursor: nil)
            preconditionFailure("expected cached guide cooldown")
        } catch ReaderFailure.limited {}
        let guideReqsAfter = await guideTransport.requests()
        precondition(guideReqsAfter.count == 1)

        // notifications/all.json 429 also records cooldown and short-circuits repeat calls.
        let notifTransport = ReaderXWebFixtureTransport(["all.json": (429, "")])
        let notifSource = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: notifTransport,
            bearer: "fixture-bearer",
            policy: .testing,
            now: { now }
        )
        do {
            _ = try await notifSource.browse(.notifications, cursor: nil)
            preconditionFailure("expected notifications 429")
        } catch ReaderFailure.limited {}
        let notifCooling = await notifSource.isCoolingDown(for: .notifications)
        precondition(notifCooling)
        do {
            _ = try await notifSource.browse(.notifications, cursor: nil)
            preconditionFailure("expected notifications cooldown")
        } catch ReaderFailure.limited {}
        let notifReqs = await notifTransport.requests()
        precondition(notifReqs.count == 1)
    }

    private static func bootstrapAndTransactionBackoffPreventsHomeStorms() async throws {
        final class ClockBox: @unchecked Sendable {
            private let lock = NSLock()
            var current: Date
            init(_ start: Date) { self.current = start }
            func now() -> Date { lock.withLock { current } }
            func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
        }

        let clock = ClockBox(Date(timeIntervalSince1970: 1_700_000_000))
        // 1. Repeated 404 on optional operation triggers at most ONE /home refresh within cooldown,
        //    then caches unsupported operation so subsequent calls skip /home and 404 entirely.
        let transport = ReaderXWebFixtureTransport([
            "BookmarkSearchTimeline": (404, ""),
            "home": (500, "")
        ])
        let source = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: transport,
            bearer: "fixture-bearer",
            policy: .testing,
            now: { clock.now() }
        )
        for _ in 0..<3 {
            do {
                _ = try await source.browse(.bookmarkSearch("swift"), cursor: nil)
                preconditionFailure("expected 404 unavailable")
            } catch ReaderFailure.unavailable {}
        }
        let reqs = await transport.requests()
        precondition(reqs.filter { $0.url?.lastPathComponent == "home" }.count == 1)
        // First call did 404 -> /home -> 404; calls 2 & 3 hit unsupportedOperations cache (0 requests!).
        precondition(reqs.filter { $0.url?.lastPathComponent == "BookmarkSearchTimeline" }.count == 2)

        // 2. ReaderXWebTransactionIDProvider backs off after /home 429 instead of hammering /home on every API call.
        let txTransport = ReaderXWebFixtureTransport(["home": (429, "")])
        let txProvider = ReaderXWebTransactionIDProvider(
            sessions: ReaderXWebFixtureSession(),
            transport: txTransport,
            now: { clock.now() },
            failureBaseCooldown: 30,
            failureMaxCooldown: 300
        )
        for _ in 0..<5 {
            let id = await txProvider.transactionID(method: "GET", path: "/graphql/x/HomeTimeline")
            precondition(id == nil)
        }
        let txCount1 = (await txTransport.requests()).count
        precondition(txCount1 == 1)
        // After 31s backoff expires, next attempt tries once more (then backs off 60s).
        clock.advance(31)
        _ = await txProvider.transactionID(method: "GET", path: "/graphql/x/HomeTimeline")
        let txCount2 = (await txTransport.requests()).count
        precondition(txCount2 == 2)
        clock.advance(45) // still within 60s second backoff
        _ = await txProvider.transactionID(method: "GET", path: "/graphql/x/HomeTimeline")
        let txCount3 = (await txTransport.requests()).count
        precondition(txCount3 == 2)
        // invalidate() resets backoff immediately.
        await txProvider.invalidate()
        _ = await txProvider.transactionID(method: "GET", path: "/graphql/x/HomeTimeline")
        let txCount4 = (await txTransport.requests()).count
        precondition(txCount4 == 3)
    }

    private static func concurrentProfileLookupsCoalesceIntoSingleRequest() async throws {
        let userResp = #"{"data":{"user":{"result":{"rest_id":"77","legacy":{"name":"Alice","screen_name":"alice"}}}}}"#
        let emptyTimeline = #"{"data":{"user":{"result":{"timeline_v2":{"timeline":{"instructions":[]}}}}}}"#
        actor DelayedProfileTransport: ReaderXWebTransport {
            var recorded = [URLRequest]()
            let responses: [String: String]
            init(_ responses: [String: String]) { self.responses = responses }
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                recorded.append(request)
                let key = request.url?.lastPathComponent ?? ""
                if key == "UserByScreenName" {
                    try await Task.sleep(for: .milliseconds(30))
                }
                let body = responses[key] ?? "{}"
                let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(body.utf8), http)
            }
            func requests() -> [URLRequest] { recorded }
        }
        let transport = DelayedProfileTransport([
            "UserByScreenName": userResp,
            "UserTweets": emptyTimeline,
            "UserRepliesTimeline": emptyTimeline,
            "UserMedia": emptyTimeline
        ])
        let source = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: transport,
            bearer: "fixture-bearer",
            policy: .testing
        )
        try await withThrowingTaskGroup(of: Void.self) { group in
            for tab in [ReaderProfileTab.posts, .replies, .media] {
                group.addTask {
                    _ = try await source.browse(.profile("alice", tab: tab), cursor: nil)
                }
            }
            try await group.waitForAll()
        }
        let reqs = await transport.requests()
        precondition(reqs.filter { $0.url?.lastPathComponent == "UserByScreenName" }.count == 1)
    }

    private static func xWebTransactionDiscoveryAndHostScoping() async throws {
        // Host scoping matches X's x-web rules (attach on api.x.com, omit on caps.x.com & upload.x.com).
        precondition(ReaderXWebTransactionParser.shouldAttachTransactionID(to: URL(string: "https://api.x.com/graphql/abc/FavoriteTweet")!))
        precondition(ReaderXWebTransactionParser.shouldAttachTransactionID(to: URL(string: "https://x.com/i/api/graphql/abc/FavoriteTweet")!))
        precondition(!ReaderXWebTransactionParser.shouldAttachTransactionID(to: URL(string: "https://caps.x.com/v2/capi/passthrough/1")!))
        precondition(!ReaderXWebTransactionParser.shouldAttachTransactionID(to: URL(string: "https://upload.x.com/i/media/upload.json")!))

        // scriptURLs filters i18n/animation bundles and resolves relative ./ imports inside /assets/.
        let startupURL = URL(string: "https://abs.twimg.com/x-web/x-web/assets/startup-dynamic-123.js")!
        let startupJS = #"""
        import{a}from"./startup-core-456.js";
        import("./messages-logged-in-ar-999.js");
        import("./heart-flip-right-single-888.js");
        function nc(){return eve??=W(()=>import(`./ca6455a4269de.js`).then(e=>e.default()),__vite__mapDeps([0]))}
        function $0e(e){return async function(t,n){if(t.headers.has(`x-client-transaction-id`))return n(t)}}
        """#
        let parsedScripts = ReaderXWebRegistryParser.scriptURLs(in: startupJS, relativeTo: startupURL)
        precondition(parsedScripts.contains(URL(string: "https://abs.twimg.com/x-web/x-web/assets/startup-core-456.js")!))
        precondition(!parsedScripts.contains { $0.lastPathComponent.hasPrefix("messages-") })
        precondition(!parsedScripts.contains { $0.lastPathComponent.hasPrefix("heart-flip-") })
        let txURL = try require(
            ReaderXWebTransactionParser.xWebTransactionScriptURL(in: startupJS, relativeTo: startupURL),
            "x-web tx url"
        )
        precondition(txURL.absoluteString == "https://abs.twimg.com/x-web/x-web/assets/ca6455a4269de.js")

        // End-to-end x-web bootstrap discovers dynamic transaction indices AND write mutation queryIDs.
        let keyBytes = Array(UInt8(0)..<UInt8(48))
        let rows = (0..<16).map { row in
            (0..<11).map { column in String(10 + row + column * 10) }.joined(separator: " ")
        }
        let path = "M 10,30 C " + rows.joined(separator: " C ")
        let encodedKey = Data(keyBytes).base64EncodedString()
        let frames = (0..<4).map { index in
            #"<svg id="loading-x-anim-\#(index)"><g><path d="M 0 0"/><path d="\#(path)"/></g></svg>"#
        }.joined()
        let token = "AAAAAAAAAAAAAAAAAAAA" + String(repeating: "C", count: 44)
        let homeHTML = """
        <meta name="twitter-site-verification" content="\(encodedKey)">
        \(frames)
        <script src="https://abs.twimg.com/x-web/x-web/entry-client-logged-in-aaa.js"></script>
        """
        let entryJS = #"""
        const i18n = ["assets/messages-logged-in-zh-1.js", "assets/messages-logged-in-ja-2.js", "assets/heart-flip-1.js"];
        import "./assets/startup-dynamic-123.js";
        """#
        let coreJS = """
        const b = "Bearer \(token)";
        const q1 = {queryId:"QID_FAV_FRESH_123456",operationName:"FavoriteTweet"};
        const q2 = {queryId:"QID_UNFAV_FRESH_1234",operationName:"UnfavoriteTweet"};
        const q3 = {queryId:"QID_RT_FRESH_1234567",operationName:"CreateRetweet"};
        const q4 = {queryId:"QID_UNRT_FRESH_12345",operationName:"DeleteRetweet"};
        const q5 = {queryId:"QID_BM_FRESH_1234567",operationName:"CreateBookmark"};
        const q6 = {queryId:"QID_UNBM_FRESH_12345",operationName:"DeleteBookmark"};
        const q7 = {queryId:"QID_CREATE_FRESH_123",operationName:"CreateTweet"};
        const q8 = {queryId:"QID_DELETE_FRESH_123",operationName:"DeleteTweet"};
        """
        let txJS = #"var[ce,X]=[f(e[11],16),g(h(f(e[9],16),f(e[21],16)),f(e[27],16))];"#

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nx-xweb-tx-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cacheURL = dir.appendingPathComponent("bootstrap.json")

        // Verify legacy v1 and v2 cache files are ignored so stale/poisoned caches auto-refresh.
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for staleVersion in [1, 2] {
            try Data(#"{"version":\#(staleVersion),"registry":{"queryIDs":{"FavoriteTweet":"STALE_QID_12345678"},"bearer":"old","extraFeatures":{},"extraVariables":{}}}"#.utf8)
                .write(to: cacheURL)
            let staleCache = ReaderXWebBootstrapCache(url: cacheURL)
            precondition(staleCache.loadRegistry() == nil)
        }
        let cache = ReaderXWebBootstrapCache(url: cacheURL)

        let transport = ReaderXWebFixtureTransport([
            "home": (200, homeHTML),
            "entry-client-logged-in-aaa.js": (200, entryJS),
            "startup-dynamic-123.js": (200, startupJS),
            "startup-core-456.js": (200, coreJS),
            "ca6455a4269de.js": (200, txJS),
            "FavoriteTweet": (200, #"{"data":{"favorite_tweet":"Done"}}"#)
        ])
        let txProvider = ReaderXWebTransactionIDProvider(
            sessions: ReaderXWebFixtureSession(),
            transport: transport,
            storage: cache
        )
        let source = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: transport,
            transactionID: { method, path in await txProvider.transactionID(method: method, path: path) },
            storage: cache,
            onTransactionSnapshot: { snapshot in await txProvider.seed(snapshot) },
            onInvalidateTransaction: { await txProvider.invalidate() },
            policy: .testing
        )
        _ = try await source.submitSessionMutation(.like("123456", true))
        precondition(cache.loadTransactionSnapshot()?.keyByteIndices == [11, 9, 21, 27])
        precondition(cache.loadRegistry()?.queryIDs["FavoriteTweet"] == "QID_FAV_FRESH_123456")
        let reqs = await transport.requests()
        let favReq = try require(reqs.last, "fav request")
        precondition(favReq.url?.path == "/graphql/QID_FAV_FRESH_123456/FavoriteTweet")
        precondition(favReq.value(forHTTPHeaderField: "x-client-transaction-id")?.isEmpty == false)
        precondition(!reqs.contains { $0.url?.lastPathComponent.hasPrefix("messages-") == true })

        // Independent ReaderXWebTransactionIDProvider refresh also discovers x-web indices.
        let standaloneTx = ReaderXWebTransactionIDProvider(
            sessions: ReaderXWebFixtureSession(),
            transport: transport
        )
        let generated = await standaloneTx.transactionID(method: "POST", path: "/graphql/QID_FAV_FRESH_123456/FavoriteTweet")
        precondition(generated?.isEmpty == false)
    }

    private static func mutationErrorsAndIdempotentResponsesMapCleanly() async throws {
        // 1. Idempotent code 139 (already favorited) and 327 (already retweeted) with empty `"data":{}` succeed.
        let idemTransport = ReaderXWebFixtureTransport([
            "FavoriteTweet": (200, #"{"errors":[{"code":139,"message":"You have already favorited this status."}],"data":{}}"#),
            "CreateRetweet": (200, #"{"errors":[{"code":327,"message":"You have already retweeted this Tweet."}],"data":{}}"#),
            "DeleteBookmark": (200, #"{"data":{}}"#)
        ])
        let idemSource = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: idemTransport,
            bearer: "fixture-bearer",
            policy: .testing
        )
        _ = try await idemSource.submitSessionMutation(.like("101", true))
        _ = try await idemSource.submitSessionMutation(.repost("101", true))
        _ = try await idemSource.submitSessionMutation(.bookmark("101", false))

        // 2. GraphQL error codes with `"data":{}` are classified specifically (never dumped into .unknown!).
        let errorCases: [(Int, String, ReaderWriteError)] = [
            (200, #"{"errors":[{"code":326,"message":"Account locked"}],"data":{}}"#, .authorization),
            (200, #"{"errors":[{"code":88,"message":"Rate limit exceeded"}],"data":{}}"#, .limited),
            (200, #"{"errors":[{"code":226,"message":"This request looks like it might be automated"}],"data":{}}"#, .antiAutomation),
            (200, #"{"errors":[{"code":187,"message":"Status is a duplicate."}],"data":{}}"#, .duplicate),
            (200, #"{"errors":[{"code":186,"message":"Tweet needs to be a bit shorter."}],"data":{}}"#, .tooLong),
            (200, #"{"errors":[{"code":433,"message":"The original Tweet author restricted who can reply to this Tweet."}],"data":{}}"#, .replyRestricted),
            (200, #"{"errors":[{"code":385,"message":"You attempted to reply to a Tweet that is deleted or not visible to you."}],"data":{}}"#, .unavailableTarget),
            (400, #"{"errors":[{"message":"Bad request"}]}"#, .rejected),
            (503, "", .unknown)
        ]
        for (status, body, expected) in errorCases {
            let t = ReaderXWebFixtureTransport(["CreateTweet": (status, body)])
            let s = ReaderXWebSource(
                sessions: ReaderXWebFixtureSession(),
                transport: t,
                bearer: "fixture-bearer",
                policy: .testing
            )
            do {
                _ = try await s.submitSessionMutation(.publish(text: "测试内容", replyTo: nil))
                preconditionFailure("Expected \(expected) for status \(status) body \(body)")
            } catch let err as ReaderWriteError {
                precondition(err == expected, "Got \(err), expected \(expected) for \(body)")
            }
        }

        // 3. CreateTweet unwraps TweetWithVisibilityResults AND supports two-stage schema healing (features + var).
        actor CreateHealTransport: ReaderXWebTransport {
            var responses: [(Int, String)]
            var recorded = [URLRequest]()
            init(_ responses: [(Int, String)]) { self.responses = responses }
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                recorded.append(request)
                let (status, body) = responses.isEmpty ? (500, "") : responses.removeFirst()
                let http = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
                return (Data(body.utf8), http)
            }
            func requests() -> [URLRequest] { recorded }
        }
        let healTransport = CreateHealTransport([
            (400, #"{"errors":[{"message":"The following features cannot be null: new_create_feature_x"}]}"#),
            (422, #"{"errors":[{"message":"Variable \"$__relay_internal__pv__create_flag_y\" of required type \"Boolean!\" was not provided."}]}"#),
            (200, #"{"data":{"create_tweet":{"tweet_results":{"result":{"__typename":"TweetWithVisibilityResults","tweet":{"rest_id":"987654321"}}}}}}"#)
        ])
        let healSource = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: healTransport,
            bearer: "fixture-bearer",
            policy: .testing
        )
        let createdID = try await healSource.submitSessionMutation(.publish(text: "新帖", replyTo: nil))
        precondition(createdID == "987654321")
        let healReqs = await healTransport.requests()
        precondition(healReqs.count == 3)
        let lastBody = try require(healReqs.last?.httpBody, "post body")
        let lastJSON = try require(try JSONSerialization.jsonObject(with: lastBody) as? [String: Any], "json")
        let lastFeatures = lastJSON["features"] as? [String: Any]
        let lastVars = lastJSON["variables"] as? [String: Any]
        precondition(lastFeatures?["new_create_feature_x"] as? Bool == false)
        precondition(lastVars?["__relay_internal__pv__create_flag_y"] as? Bool == false)
    }

    private static func csrfRotationOn403Code353RetriesAndPersists() async throws {
        actor CSRFSession: ReaderXWebSessionProviding {
            var updatedTokens = [String]()
            func session() async -> ReaderXWebSession? {
                ReaderXWebSession(cookieHeader: "auth_token=fixture-auth; ct0=stale-csrf", csrfToken: "stale-csrf", userID: "1")
            }
            func updateCSRFToken(_ token: String) async {
                updatedTokens.append(token)
            }
            func tokens() -> [String] { updatedTokens }
        }
        actor CSRFRotatingTransport: ReaderXWebTransport {
            var recorded = [URLRequest]()
            var calls = 0
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                recorded.append(request)
                calls += 1
                if calls == 1 {
                    let headers = ["Set-Cookie": "ct0=rotated-csrf-999; Path=/; Domain=.x.com; Secure"]
                    let http = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: headers)!
                    let body = #"{"errors":[{"code":353,"message":"This request requires a matching csrf cookie and header."}]}"#
                    return (Data(body.utf8), http)
                }
                let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(#"{"data":{"favorite_tweet":"Done"}}"#.utf8), http)
            }
            func requests() -> [URLRequest] { recorded }
        }

        let sessionProvider = CSRFSession()
        let transport = CSRFRotatingTransport()
        let source = ReaderXWebSource(
            sessions: sessionProvider,
            transport: transport,
            bearer: "fixture-bearer",
            policy: .testing
        )
        _ = try await source.submitSessionMutation(.like("555", true))
        let reqs = await transport.requests()
        precondition(reqs.count == 2)
        precondition(reqs[0].value(forHTTPHeaderField: "x-csrf-token") == "stale-csrf")
        precondition(reqs[1].value(forHTTPHeaderField: "x-csrf-token") == "rotated-csrf-999")
        precondition(reqs[1].value(forHTTPHeaderField: "Cookie")?.contains("ct0=rotated-csrf-999") == true)
        let persisted = await sessionProvider.tokens()
        precondition(persisted == ["rotated-csrf-999"])
    }

    private static func pollCardPrefersCardURIAndOmitsTransactionHeaderOnCaps() async throws {
        let json = #"""
        {"data":{"home":{"home_timeline_urt":{"instructions":[
          {"type":"TimelineAddEntries","entries":[
            {"entryId":"tweet-700","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"700","core":{"user_results":{"result":{"legacy":{"name":"Voter","screen_name":"voter"}}}},
              "legacy":{"full_text":"Pick one","created_at":"Wed Oct 10 20:19:24 +0000 2018"},
              "card":{
                "rest_id":"card://987654321",
                "url":"https://t.co/pollshort",
                "legacy":{
                  "name":"poll2choice_text_only",
                  "url":"https://t.co/pollshort",
                  "binding_values":[
                    {"key":"choice1_label","value":{"string_value":"A"}},
                    {"key":"choice1_count","value":{"string_value":"10"}},
                    {"key":"choice2_label","value":{"string_value":"B"}},
                    {"key":"choice2_count","value":{"string_value":"5"}},
                    {"key":"counts_are_final","value":{"boolean_value":false}}
                  ]
                }
              }
            }}}}}
          ]}
        ]}}}}
        """#
        let obj = try require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], "root")
        let page = try ReaderXWebParsing.homePage(from: obj)
        let poll = try require(page.posts.first?.poll, "poll")
        precondition(poll.cardURI == "card://987654321")
        precondition(poll.cardName == "poll2choice_text_only")

        let capsTransport = ReaderXWebFixtureTransport(["1": (200, #"{"card":{}}"#)])
        let source = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: capsTransport,
            bearer: "fixture-bearer",
            transactionID: { _, _ in "should-not-attach-to-caps" },
            policy: .testing
        )
        _ = try await source.submitSessionMutation(
            .votePoll(tweetID: "700", cardURI: poll.cardURI!, cardName: poll.cardName!, choice: 1)
        )
        let capsReqs = await capsTransport.requests()
        let voteReq = try require(capsReqs.first, "vote req")
        precondition(voteReq.url?.host == "caps.x.com")
        precondition(voteReq.value(forHTTPHeaderField: "x-client-transaction-id") == nil)
    }

    private static func xWebRelayIsolationAndDualProtocolMutationFallback() async throws {
        // 1. Bootstrap from pure x-web Relay bundles must NEVER poison legacy queryIDs
        //    (e.g. UserByScreenName / TweetDetail / FavoriteTweet) while routing mutations
        //    through live Relay operations with camelCase `tweetId`.
        let keyBytes = Array(UInt8(0)..<UInt8(48))
        let rows = (0..<16).map { row in
            (0..<11).map { column in String(10 + row + column * 10) }.joined(separator: " ")
        }
        let path = "M 10,30 C " + rows.joined(separator: " C ")
        let encodedKey = Data(keyBytes).base64EncodedString()
        let frames = (0..<4).map { index in
            #"<svg id="loading-x-anim-\#(index)"><g><path d="M 0 0"/><path d="\#(path)"/></g></svg>"#
        }.joined()
        let token = "AAAAAAAAAAAAAAAAAAAA" + String(repeating: "R", count: 44)
        let homeHTML = """
        <meta name="twitter-site-verification" content="\(encodedKey)">
        \(frames)
        <script src="https://abs.twimg.com/x-web/x-web/entry-client-logged-in-relay.js"></script>
        """
        let entryJS = #"""
        import "./assets/startup-relay-1.js";
        import "./assets/startup-dynamic-relay.js";
        import "./assets/deed-actions-relay.js";
        """#
        let startupJS = """
        const auth = "Bearer \(token)";
        params:{id:`RELAY_USER_QID_123456`,metadata:{},name:`UserByScreenName`,operationKind:`query`};
        params:{id:`RELAY_DETAIL_QID_1234`,metadata:{},name:`TweetDetail`,operationKind:`query`};
        """
        let startupDynamicJS = #"""
        function nc(){return eve??=W(()=>import(`./tx-relay-999.js`).then(e=>e.default()))}
        function $0e(e){return async function(t,n){if(t.headers.has(`x-client-transaction-id`))return n(t)}}
        """#
        let deedJS = #"""
        params:{id:`RELAY_FAV_QID_1234567`,metadata:{},name:`FavoriteTweet`,operationKind:`mutation`};
        params:{id:`RELAY_UNFAV_QID_12345`,metadata:{},name:`likeButtonControlUnfavoriteMutation`,operationKind:`mutation`};
        params:{id:`RELAY_RT_QID_12345678`,metadata:{},name:`CreateRetweet`,operationKind:`mutation`};
        params:{id:`RELAY_UNRT_QID_123456`,metadata:{},name:`retweetButtonUnretweetMutation`,operationKind:`mutation`};
        params:{id:`RELAY_BM_ADD_QID_1234`,metadata:{},name:`BookmarkAdd`,operationKind:`mutation`};
        params:{id:`RELAY_BM_DEL_QID_1234`,metadata:{},name:`BookmarkDelete`,operationKind:`mutation`};
        """#
        let txJS = #"var[ce,X]=[f(e[13],16),g(h(f(e[12],16),f(e[14],16)),f(e[30],16))];"#
        let userJSON = #"{"data":{"user":{"result":{"rest_id":"42","legacy":{"name":"Alice","screen_name":"alice"}}}}}"#
        let userTweetsJSON = #"{"data":{"user":{"result":{"timeline":{"timeline":{"instructions":[]}}}}}}"#

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nx-relay-iso-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = ReaderXWebBootstrapCache(url: dir.appendingPathComponent("bootstrap.json"))

        let relayTransport = ReaderXWebFixtureTransport([
            "home": (200, homeHTML),
            "entry-client-logged-in-relay.js": (200, entryJS),
            "startup-relay-1.js": (200, startupJS),
            "startup-dynamic-relay.js": (200, startupDynamicJS),
            "deed-actions-relay.js": (200, deedJS),
            "tx-relay-999.js": (200, txJS),
            "UserByScreenName": (200, userJSON),
            "UserTweets": (200, userTweetsJSON),
            "FavoriteTweet": (200, #"{"data":{"favorite_tweet":"Done"}}"#),
            "likeButtonControlUnfavoriteMutation": (200, #"{"data":{"unfavorite_tweet":"Done"}}"#),
            "CreateRetweet": (200, #"{"data":{"create_retweet":{"retweet_results":{"result":{"rest_id":"99"}}}}}"#),
            "retweetButtonUnretweetMutation": (200, #"{"data":{"unretweet":{"source_tweet_results":{"result":{"rest_id":"101"}}}}}"#),
            "BookmarkAdd": (200, #"{"data":{"tweet_bookmark_put":"Done"}}"#),
            "BookmarkDelete": (200, #"{"data":{"tweet_bookmark_delete":"Done"}}"#)
        ])
        let relaySource = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: relayTransport,
            storage: cache,
            policy: .testing
        )
        _ = try await relaySource.submitSessionMutation(.like("101", true))
        _ = try await relaySource.submitSessionMutation(.like("101", false))
        _ = try await relaySource.submitSessionMutation(.repost("101", true))
        _ = try await relaySource.submitSessionMutation(.repost("101", false))
        _ = try await relaySource.submitSessionMutation(.bookmark("101", true))
        _ = try await relaySource.submitSessionMutation(.bookmark("101", false))
        _ = try await relaySource.browse(.profile("alice", tab: .posts), cursor: nil)

        let saved = try require(cache.loadRegistry(), "saved registry")
        precondition(saved.prefersRelayMutations == true)
        precondition(saved.queryIDs["UserByScreenName"] != "RELAY_USER_QID_123456")
        precondition(saved.queryIDs["TweetDetail"] != "RELAY_DETAIL_QID_1234")
        precondition(saved.queryIDs["FavoriteTweet"] != "RELAY_FAV_QID_1234567")
        precondition(saved.relayQueryIDs["FavoriteTweet"] == "RELAY_FAV_QID_1234567")
        precondition(saved.relayQueryIDs["BookmarkAdd"] == "RELAY_BM_ADD_QID_1234")

        let relayReqs = await relayTransport.requests()
        for op in [
            "FavoriteTweet", "likeButtonControlUnfavoriteMutation",
            "CreateRetweet", "retweetButtonUnretweetMutation",
            "BookmarkAdd", "BookmarkDelete"
        ] {
            let req = try require(relayReqs.first { $0.url?.lastPathComponent == op }, "req for \(op)")
            let body = try require(req.httpBody, "body for \(op)")
            let json = try require(try JSONSerialization.jsonObject(with: body) as? [String: Any], "json for \(op)")
            let vars = try require(json["variables"] as? [String: Any], "vars for \(op)")
            precondition(vars["tweetId"] as? String == "101", "Expected camelCase tweetId for \(op)")
            precondition(vars["tweet_id"] == nil, "Must not send snake_case tweet_id to Relay \(op)")
        }
        let profileReq = try require(relayReqs.first { $0.url?.lastPathComponent == "UserByScreenName" }, "profile req")
        precondition(profileReq.url?.path.contains("RELAY_USER_QID_123456") == false)

        // 2. Legacy-first mode falls back automatically to live Relay mutation on HTTP 404,
        //    and does NOT fall back redundantly on non-schema errors like rate-limit 429.
        let fallbackTransport = ReaderXWebFixtureTransport([
            "UnfavoriteTweet": (404, ""),
            "likeButtonControlUnfavoriteMutation": (200, #"{"data":{"unfavorite_tweet":"Done"}}"#),
            "CreateBookmark": (404, ""),
            "BookmarkAdd": (200, #"{"data":{"tweet_bookmark_put":"Done"}}"#),
            "DeleteRetweet": (404, ""),
            "retweetButtonUnretweetMutation": (200, #"{"data":{"unretweet":{}}}"#),
            "FavoriteTweet": (429, #"{"errors":[{"code":88,"message":"Rate limit"}]}"#)
        ])
        let fallbackSource = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: fallbackTransport,
            bearer: "fixture-bearer",
            policy: .testing
        )
        _ = try await fallbackSource.submitSessionMutation(.like("202", false))
        _ = try await fallbackSource.submitSessionMutation(.bookmark("202", true))
        _ = try await fallbackSource.submitSessionMutation(.repost("202", false))
        do {
            _ = try await fallbackSource.submitSessionMutation(.like("202", true))
            preconditionFailure("Expected .limited on 429")
        } catch ReaderWriteError.limited {}
        let fbReqs = await fallbackTransport.requests()
        precondition(fbReqs.contains { $0.url?.lastPathComponent == "likeButtonControlUnfavoriteMutation" })
        precondition(fbReqs.contains { $0.url?.lastPathComponent == "BookmarkAdd" })
        precondition(fbReqs.contains { $0.url?.lastPathComponent == "retweetButtonUnretweetMutation" })
        precondition(fbReqs.filter { $0.url?.lastPathComponent == "FavoriteTweet" }.count == 1)
    }

    private static func mutationNullDataExtensionsCodesAndEmpty403Recovery() async throws {
        // 1. HTTP 200 with null/empty mutation fields + errors must throw the classified error (never silently succeed).
        let nullErrorCases: [(ReaderMutation, String, String, ReaderWriteError)] = [
            (.like("301", true), "FavoriteTweet",
             #"{"data":{"favorite_tweet":null},"errors":[{"extensions":{"code":283},"message":"blocked"}]}"#,
             .antiAutomation),
            (.repost("301", true), "CreateRetweet",
             #"{"data":{"create_retweet":{"retweet_results":{}}},"errors":[{"code":226,"message":"automated"}]}"#,
             .antiAutomation),
            (.like("301", true), "FavoriteTweet",
             #"{"data":{"favorite_tweet":null},"errors":[{"code":143,"message":"favorite limit"}]}"#,
             .limited),
            (.bookmark("301", true), "CreateBookmark",
             #"{"data":{"tweet_bookmark_put":null},"errors":[{"code":406,"message":"protected"}]}"#,
             .unavailableTarget)
        ]
        for (mutation, op, body, expected) in nullErrorCases {
            let t = ReaderXWebFixtureTransport([op: (200, body)])
            let s = ReaderXWebSource(
                sessions: ReaderXWebFixtureSession(),
                transport: t,
                bearer: "fixture-bearer",
                policy: .testing
            )
            do {
                _ = try await s.submitSessionMutation(mutation)
                preconditionFailure("Expected \(expected) for \(op)")
            } catch let err as ReaderWriteError {
                precondition(err == expected, "Got \(err), expected \(expected) for \(op)")
            }
        }

        // 2. Official code 405 (DuplicateBookmark) with null data succeeds idempotently.
        let dupBookmarkTransport = ReaderXWebFixtureTransport([
            "CreateBookmark": (200, #"{"data":{"tweet_bookmark_put":null},"errors":[{"code":405,"message":"Already bookmarked"}]}"#)
        ])
        let dupBookmarkSource = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: dupBookmarkTransport,
            bearer: "fixture-bearer",
            policy: .testing
        )
        _ = try await dupBookmarkSource.submitSessionMutation(.bookmark("302", true))

        // 3. Empty-body HTTP 403 on a mutation refreshes /home + transaction snapshot and retries;
        //    if the retry still gets empty-body 403 despite /home succeeding (200), map to .antiAutomation
        //    instead of falsely logging the user out (.authorization).
        let keyBytes = Array(UInt8(0)..<UInt8(48))
        let rows = (0..<16).map { row in
            (0..<11).map { column in String(10 + row + column * 10) }.joined(separator: " ")
        }
        let svgPath = "M 10,30 C " + rows.joined(separator: " C ")
        let encodedKey = Data(keyBytes).base64EncodedString()
        let frames = (0..<4).map { index in
            #"<svg id="loading-x-anim-\#(index)"><g><path d="M 0 0"/><path d="\#(svgPath)"/></g></svg>"#
        }.joined()
        let homeHTML = #"<meta name="twitter-site-verification" content="\#(encodedKey)">\#(frames)"#

        actor Empty403Transport: ReaderXWebTransport {
            let homeHTML: String
            let recoverOnSecond: Bool
            var retweetCalls = 0
            var homeCalls = 0
            init(homeHTML: String, recoverOnSecond: Bool) {
                self.homeHTML = homeHTML
                self.recoverOnSecond = recoverOnSecond
            }
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let url = request.url!
                if url.path == "/home" {
                    homeCalls += 1
                    let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (Data(homeHTML.utf8), http)
                }
                retweetCalls += 1
                if retweetCalls == 1 || !recoverOnSecond {
                    let http = HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!
                    return (Data(), http)
                }
                let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(#"{"data":{"create_retweet":{"retweet_results":{"result":{"rest_id":"55"}}}}}"#.utf8), http)
            }
            func counts() -> (Int, Int) { (homeCalls, retweetCalls) }
        }

        let recoverTransport = Empty403Transport(homeHTML: homeHTML, recoverOnSecond: true)
        let recoverSource = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: recoverTransport,
            bearer: "fixture-bearer",
            policy: .testing
        )
        _ = try await recoverSource.submitSessionMutation(.repost("303", true))
        let (rHome, rRetweet) = await recoverTransport.counts()
        precondition(rHome == 1 && rRetweet == 2)

        let blockedTransport = Empty403Transport(homeHTML: homeHTML, recoverOnSecond: false)
        let blockedSource = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: blockedTransport,
            bearer: "fixture-bearer",
            policy: .testing
        )
        do {
            _ = try await blockedSource.submitSessionMutation(.repost("304", true))
            preconditionFailure("Expected .antiAutomation when /home is 200 but mutation still gets empty 403")
        } catch ReaderWriteError.antiAutomation {}

        // 4. ReaderXWebCookieSelection prefers newer expiresDate when duplicate ct0 cookies exist.
        let now = Date()
        let olderCT0 = HTTPCookie(properties: [
            .domain: ".x.com", .path: "/", .name: "ct0", .value: "older-token",
            .expires: now.addingTimeInterval(3600)
        ])!
        let newerCT0 = HTTPCookie(properties: [
            .domain: ".x.com", .path: "/", .name: "ct0", .value: "newer-token",
            .expires: now.addingTimeInterval(86_400)
        ])!
        let auth = HTTPCookie(properties: [
            .domain: ".x.com", .path: "/", .name: "auth_token", .value: "auth-ok",
            .expires: now.addingTimeInterval(86_400)
        ])!
        // Put olderCT0 AFTER newerCT0 so naive last-wins ordering would pick the wrong one.
        let picked = try require(
            ReaderXWebCookieSelection.sessionCookies(from: [auth, newerCT0, olderCT0], now: now),
            "picked cookies"
        )
        precondition(picked["ct0"]?.value == "newer-token")
    }

    private static func searchRelayMediaEntities2AndRouteDiscovery() async throws {
        // 1. x-web Relay SearchByRawQuery returns full media in `node.media_entities2` while
        //    `legacy.entities.media` only holds placeholder `expanded_url` stubs.
        let user = #"{"user_results":{"result":{"core":{"screen_name":"alice","name":"Alice"}}}}"#
        let quoteAuthor = #"{"user_results":{"result":{"core":{"screen_name":"bob","name":"Bob"}}}}"#
        let photoCaption = "看这组新图"
        let photoText = photoCaption + " https://t.co/pic99"
        let photoStart = photoCaption.utf16.count + 1
        let photoEnd = photoText.utf16.count

        let photoTweet = #"""
        {"rest_id":"901","core":\#(user),
         "legacy":{"lang":"zh","entities":{"media":[{"expanded_url":"https://x.com/alice/status/901/photo/1"}]}},
         "details":{"full_text":"\#(photoText)","created_at_ms":"1735689600123","display_text_range":[0,\#(photoCaption.utf16.count)]},
         "counts":{"reply_count":3,"favorite_count":120,"retweet_count":9},
         "media_entities2":[
           {"id_str":"m1","type":"photo","media_url_https":"https://pbs.twimg.com/media/search1.jpg",
            "ext_alt_text":"first photo","original_info":{"width":1200,"height":800},
            "indices":[\#(photoStart),\#(photoEnd)],
            "sensitive_media_warning":{"adult_content":true}},
           {"id_str":"m2","type":"photo","media_url_https":"https://pbs.twimg.com/media/search2.jpg",
            "ext_alt_text":"second photo","original_info":{"width":1000,"height":1000}}
         ]}
        """#

        // Video tweet in Relay `media_entities2` with `indices` only (no `legacy.entities.media`, no `display_text_range`)
        // plus Relay `quoted_tweet_results`.
        let videoCaption = "视频实拍"
        let videoText = videoCaption + " https://t.co/vid99"
        let videoStart = videoCaption.utf16.count + 1
        let videoEnd = videoText.utf16.count
        let quotedTweet = #"""
        {"rest_id":"903","core":\#(quoteAuthor),
         "details":{"full_text":"被引用内容 https://t.co/qpic","display_text_range":[0,5]},
         "media_entities2":[
           {"id_str":"qm1","type":"animated_gif","media_url_https":"https://pbs.twimg.com/tweet_video_thumb/q.jpg",
            "video_info":{"aspect_ratio":[16,9],"variants":[{"bitrate":0,"content_type":"video/mp4","url":"https://video.twimg.com/tweet_video/q.mp4"}]}}
         ]}
        """#
        let videoTweet = #"""
        {"rest_id":"902","core":\#(user),
         "details":{"full_text":"\#(videoText)","created_at_ms":"1735689700000"},
         "media_entities2":[
           {"id_str":"mv1","type":"video","media_url_https":"https://pbs.twimg.com/ext_tw_video_thumb/v.jpg",
            "indices":[\#(videoStart),\#(videoEnd)],
            "original_info":{"width":1920,"height":1080},
            "video_info":{"duration_millis":12500,"aspect_ratio":[16,9],"variants":[
              {"content_type":"application/x-mpegURL","url":"https://video.twimg.com/ext_tw_video/v.m3u8"},
              {"bitrate":2176000,"content_type":"video/mp4","url":"https://video.twimg.com/ext_tw_video/v_1080.mp4"}
            ]}}
         ],
         "quoted_tweet_results":{"result":\#(quotedTweet)}}
        """#

        // Retweet via plural `retweeted_status_results` + HLS fallback via `ext_playlists`.
        let innerPlaylistTweet = #"""
        {"rest_id":"904","core":\#(quoteAuthor),
         "details":{"full_text":"纯 HLS https://t.co/hls99","display_text_range":[0,5]},
         "media_entities2":[
           {"id_str":"mh1","type":"video","media_url_https":"https://pbs.twimg.com/ext_tw_video_thumb/h.jpg",
            "ext_playlists":[{"value":"https://video.twimg.com/amplify_video/h.m3u8"}]}
         ]}
        """#
        let repostTweet = #"""
        {"rest_id":"905","core":\#(user),
         "legacy":{"retweeted_status_results":{"result":\#(innerPlaylistTweet)}}}
        """#
        // Emoji-adjacent trailing media t.co shortlink without intervening whitespace
        let gluedCaption = "看完这个直接破防💔"
        let gluedToken = "https://t.co/gluedvid99"
        let gluedText = gluedCaption + gluedToken
        let gluedUTF16End = gluedCaption.utf16.count
        let gluedTokenEnd = gluedText.utf16.count
        let gluedEmojiTweet = #"""
        {"rest_id":"906","core":\#(user),
         "legacy":{"entities":{"media":[{"expanded_url":"https://x.com/alice/status/906/video/1"}]}},
         "details":{"full_text":"\#(gluedText)","created_at_ms":"1735689800000","display_text_range":[0,\#(gluedUTF16End)]},
         "media_entities2":[
           {"id_str":"m906","type":"video","media_url_https":"https://pbs.twimg.com/ext_tw_video_thumb/g.jpg",
            "indices":[\#(gluedUTF16End),\#(gluedTokenEnd)],
            "video_info":{"variants":[{"content_type":"application/x-mpegURL","url":"https://video.twimg.com/ext_tw_video/g.m3u8"}]}}
         ]}
        """#

        let searchTimeline = #"""
        {"data":{"search_by_raw_query":{"search_timeline":{"timeline":{"instructions":[{"entries":[
          {"content":{"itemContent":{"tweet_results":{"result":\#(photoTweet)}}}},
          {"content":{"itemContent":{"tweet_results":{"result":\#(videoTweet)}}}},
          {"content":{"itemContent":{"tweet_results":{"result":\#(repostTweet)}}}},
          {"content":{"itemContent":{"tweet_results":{"result":\#(gluedEmojiTweet)}}}}
        ]}]}}}}}
        """#
        let transport = ReaderXWebFixtureTransport(["SearchByRawQuery": (200, searchTimeline)])
        let source = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: transport,
            bearer: "fixture-bearer",
            policy: .testing
        )
        let store = ReaderStore(source: source, account: "A")
        await store.browse(.search("测试"))

        let photoPost = try require(store.post("901"), "photo search post")
        precondition(!photoPost.hasUnloadedMedia, "Relay media_entities2 must populate media instead of hasUnloadedMedia")
        precondition(photoPost.media.count == 2)
        precondition(photoPost.media[0].artwork == "https://pbs.twimg.com/media/search1.jpg")
        precondition(photoPost.media[0].description == "first photo")
        precondition(photoPost.media[0].sensitiveWarning == "可能包含成人内容")
        precondition(photoPost.media[1].artwork == "https://pbs.twimg.com/media/search2.jpg")
        precondition(photoPost.readingText == photoCaption, "Trailing media t.co link should be stripped from readingText")
        precondition(photoPost.text == photoText)

        let videoPost = try require(store.post("902"), "video search post")
        precondition(!videoPost.hasUnloadedMedia)
        precondition(videoPost.media.count == 1)
        precondition(videoPost.media[0].movie == "https://video.twimg.com/ext_tw_video/v.m3u8")
        precondition(videoPost.media[0].variants.count == 2)
        precondition(videoPost.media[0].duration == 12)
        precondition(videoPost.readingText == videoCaption)
        precondition(videoPost.quotedID == "903")

        let quotedPost = try require(store.post("903"), "quoted search post")
        precondition(!quotedPost.hasUnloadedMedia)
        precondition(quotedPost.media.count == 1 && quotedPost.media[0].isAnimatedGIF)
        precondition(quotedPost.media[0].movie == "https://video.twimg.com/tweet_video/q.mp4")
        precondition(quotedPost.readingText == "被引用内容")

        let playlistPost = try require(store.post("904"), "reposted hls search post")
        precondition(!playlistPost.hasUnloadedMedia)
        precondition(playlistPost.media.first?.movie == "https://video.twimg.com/amplify_video/h.m3u8")
        precondition(playlistPost.media.first?.variants.first?.adaptive == true)

        let gluedPost = try require(store.post("906"), "emoji-adjacent glued media t.co post")
        precondition(!gluedPost.hasUnloadedMedia)
        precondition(gluedPost.media.count == 1)
        precondition(gluedPost.media[0].movie == "https://video.twimg.com/ext_tw_video/g.m3u8")
        precondition(gluedPost.readingText == gluedCaption, "Emoji-adjacent trailing media t.co link should be stripped")
        precondition(gluedPost.text == gluedText)

        // 2. SearchByRawQuery 404 self-heal jumps straight to `/search` route chunks in startup-dynamic.js
        //    even when 60 unrelated route chunks appear earlier in the bundle.
        let dummyImports = (0..<60).map { #"import("./c_dummy_\#($0).js");"# }.joined(separator: "\n")
        let startupDynamicJS = """
        \(dummyImports)
        function xA(){const _S=()=>import(`./c_search_loader_99.js`);const bA=g(`/search`)({loader:_S});}
        """
        let searchLoaderJS = #"import { q } from "./c_search_query_99.js";"#
        let searchQueryJS = #"params:{id:`NEW_SEARCH_QID_987654`,metadata:{},name:`SearchByRawQuery`,operationKind:`query`};"#
        let bearerToken = "AAAAAAAAAAAAAAAAAAAA" + String(repeating: "S", count: 44)
        let entryJS = #"import "./assets/startup-dynamic-searchtest.js"; const b="Bearer \#(bearerToken)";"#
        let homeHTML = #"<script src="https://abs.twimg.com/x-web/x-web/entry-client-searchtest.js"></script>"#

        actor SearchHealTransport: ReaderXWebTransport {
            let responses: [String: (Int, String)]
            var seenURLs = [URL]()
            init(_ responses: [String: (Int, String)]) { self.responses = responses }
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let url = request.url!
                seenURLs.append(url)
                if url.path.contains("/NEW_SEARCH_QID_987654/SearchByRawQuery") {
                    let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (Data(responses["SearchOK"]!.1.utf8), http)
                }
                if url.lastPathComponent == "SearchByRawQuery" {
                    let http = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
                    return (Data(), http)
                }
                if let (status, body) = responses[url.lastPathComponent] {
                    let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
                    return (Data(body.utf8), http)
                }
                let http = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
                return (Data(), http)
            }
            func urls() -> [URL] { seenURLs }
        }

        let healTransport = SearchHealTransport([
            "home": (200, homeHTML),
            "entry-client-searchtest.js": (200, entryJS),
            "startup-dynamic-searchtest.js": (200, startupDynamicJS),
            "c_search_loader_99.js": (200, searchLoaderJS),
            "c_search_query_99.js": (200, searchQueryJS),
            "SearchOK": (200, searchTimeline)
        ])
        let healSource = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: healTransport,
            bearer: bearerToken,
            policy: .testing
        )
        let healedPage = try await healSource.browse(.search("自愈测试"), cursor: nil)
        precondition(healedPage.posts.map(\.id) == ["901", "902", "904", "906"])
        let fetchedURLs = await healTransport.urls()
        precondition(fetchedURLs.contains { $0.path.contains("/NEW_SEARCH_QID_987654/SearchByRawQuery") })
        precondition(fetchedURLs.filter { $0.lastPathComponent.hasPrefix("c_dummy_") }.isEmpty,
                     "Should prioritize /search route chunks instead of scanning unrelated routes")
    }

    private static func externalLinkVideoCardsExtractPlayableNativeMediaAndVMAP() async throws {
        // 1. Unified card (video_website), swipeable video carousel without details.title, photo-only unified_card,
        //    legacy dict-binding player_stream_url, and embed-only third-party player card.
        let videoWebsiteUnified = #"""
        {"type":"video_website","components":["media_1","details_1"],
          "component_objects":{
            "media_1":{"type":"media","data":{"id":"13_701","destination":"browser_1"}},
            "details_1":{"type":"details","data":{"title":{"content":"Full Feature Clip"},"subtitle":{"content":"Watch on Example"},"destination":"browser_1"}}
          },
          "destination_objects":{
            "browser_1":{"type":"browser_with_docked_media","data":{"media_id":"13_701","url_data":{"url":"https://example.org/watch/701","vanity":"example.org"}}}
          },
          "media_entities":{
            "13_701":{
              "id_str":"701","media_key":"13_701","type":"video",
              "media_url_https":"https://pbs.twimg.com/amplify_video_thumb/701/img/thumb.jpg",
              "original_info":{"width":1280,"height":720},
              "video_info":{"aspect_ratio":[16,9],"duration_millis":42000,"variants":[
                {"content_type":"application/x-mpegURL","url":"https://video.twimg.com/amplify_video/701/pl/master.m3u8?tag=14"},
                {"bitrate":2176000,"content_type":"video/mp4","url":"https://video.twimg.com/amplify_video/701/vid/avc1/1280x720/clip.mp4?tag=14"},
                {"bitrate":832000,"content_type":"video/mp4","url":"https://video.twimg.com/amplify_video/701/vid/avc1/640x360/clip.mp4?tag=14"}
              ]}
            }
          }
        }
        """#
        let swipeableUnified = #"""
        {"type":"video_carousel_website",
          "component_objects":{
            "swipe_1":{"type":"swipeable_media","data":{"media_list":[
              {"id":"13_702b","destination":"dest_1"},
              {"id":"13_702a","destination":"dest_1"}
            ]}}
          },
          "destination_objects":{
            "dest_1":{"type":"browser","data":{"url_data":{"url":"https://clips.example.net/reel","vanity":"clips.example.net"}}}
          },
          "media_entities":{
            "13_702a":{"id_str":"7021","type":"video","media_url_https":"https://pbs.twimg.com/amplify_video_thumb/7021/img/a.jpg",
              "video_info":{"duration_millis":15000,"variants":[{"bitrate":900000,"content_type":"video/mp4","url":"https://video.twimg.com/amplify_video/7021/vid/a.mp4"}]}},
            "13_702b":{"id_str":"7022","type":"video","media_url_https":"https://pbs.twimg.com/amplify_video_thumb/7022/img/b.jpg",
              "video_info":{"duration_millis":20000,"variants":[{"content_type":"application/x-mpegURL","url":"https://video.twimg.com/amplify_video/7022/pl/b.m3u8"}]}}
          }
        }
        """#
        let photoUnified = #"""
        {"type":"image_website","components":["media_1","details_1"],
          "component_objects":{
            "media_1":{"type":"media","data":{"id":"3_703","destination":"dest_1"}},
            "details_1":{"type":"details","data":{"title":{"content":"Photo Article"},"destination":"dest_1"}}
          },
          "destination_objects":{
            "dest_1":{"type":"browser","data":{"url_data":{"url":"https://news.example.org/story","vanity":"news.example.org"}}}
          },
          "media_entities":{
            "3_703":{"id_str":"703","type":"photo","media_url_https":"https://pbs.twimg.com/media/photo703.jpg"}
          }
        }
        """#

        func escapeJSON(_ raw: String) -> String {
            let data = try! JSONSerialization.data(withJSONObject: [raw])
            let arr = String(data: data, encoding: .utf8)!
            return String(arr.dropFirst().dropLast())
        }

        let cardsJSON = """
        {"data":{"home":{"home_timeline_urt":{"instructions":[
          {"type":"TimelineAddEntries","entries":[
            {"entryId":"tweet-701","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"701","core":{"user_results":{"result":{"legacy":{"name":"Clipper","screen_name":"clipper"}}}},
              "legacy":{"full_text":"Check out this video https://t.co/v701","created_at":"Wed Oct 10 20:19:24 +0000 2018"},
              "card":{"rest_id":"https://t.co/v701","legacy":{
                "name":"unified_card","url":"https://t.co/v701",
                "binding_values":[{"key":"unified_card","value":{"string_value":\(escapeJSON(videoWebsiteUnified))}}]
              }}
            }}}}},
            {"entryId":"tweet-702","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"702","core":{"user_results":{"result":{"legacy":{"name":"Carousel","screen_name":"carousel"}}}},
              "legacy":{"full_text":"Two videos","created_at":"Wed Oct 10 20:19:24 +0000 2018"},
              "card":{"legacy":{
                "name":"unified_card",
                "binding_values":[{"key":"unified_card","value":{"string_value":\(escapeJSON(swipeableUnified))}}]
              }}
            }}}}},
            {"entryId":"tweet-703","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"703","core":{"user_results":{"result":{"legacy":{"name":"News","screen_name":"news"}}}},
              "legacy":{"full_text":"Read story","created_at":"Wed Oct 10 20:19:24 +0000 2018"},
              "card":{"legacy":{
                "name":"unified_card",
                "binding_values":[{"key":"unified_card","value":{"string_value":\(escapeJSON(photoUnified))}}]
              }}
            }}}}},
            {"entryId":"tweet-704","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"704","core":{"user_results":{"result":{"legacy":{"name":"Player","screen_name":"player"}}}},
              "legacy":{"full_text":"Direct stream card","created_at":"Wed Oct 10 20:19:24 +0000 2018"},
              "card":{"legacy":{
                "name":"player",
                "binding_values":{
                  "title":{"string_value":"Streamable Clip"},
                  "website_url":{"string_value":"https://stream.example.com/v/704"},
                  "vanity_url":{"string_value":"stream.example.com"},
                  "player_stream_url":{"string_value":"https://cdn.example.com/v/704/video.mp4"},
                  "player_stream_content_type":{"string_value":"video/mp4"},
                  "player_image_large":{"image_value":{"url":"https://pbs.twimg.com/card_img/704/thumb.jpg","width":1280,"height":720}},
                  "content_duration_seconds":{"string_value":"35"}
                }
              }}
            }}}}},
            {"entryId":"tweet-705","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"705","core":{"user_results":{"result":{"legacy":{"name":"Embed","screen_name":"embed"}}}},
              "legacy":{"full_text":"Watch embed","created_at":"Wed Oct 10 20:19:24 +0000 2018"},
              "card":{"legacy":{
                "name":"player",
                "binding_values":[
                  {"key":"title","value":{"string_value":"External Embed Video"}},
                  {"key":"card_url","value":{"string_value":"https://video.example.org/watch?v=705"}},
                  {"key":"player_url","value":{"string_value":"https://video.example.org/embed/705"}},
                  {"key":"player_image_large","value":{"image_value":{"url":"https://pbs.twimg.com/card_img/705/thumb.jpg"}}}
                ]
              }}
            }}}}}
          ]}
        ]}}}}
        """
        let obj = try require(try JSONSerialization.jsonObject(with: Data(cardsJSON.utf8)) as? [String: Any], "cardsRoot")
        let page = try ReaderXWebParsing.homePage(from: obj)
        let byID = Dictionary(uniqueKeysWithValues: page.posts.map { ($0.id, $0) })

        // 701: unified_card video_website -> native playable video + compact link card (no duplicate thumbnail) + dangling t.co stripped
        let p701 = try require(byID["701"], "701")
        precondition(p701.media.count == 1)
        precondition(p701.media[0].movie == "https://video.twimg.com/amplify_video/701/pl/master.m3u8?tag=14")
        precondition(p701.media[0].variants.count == 3)
        precondition(p701.media[0].artwork == "https://pbs.twimg.com/amplify_video_thumb/701/img/thumb.jpg")
        precondition(p701.media[0].duration == 42)
        precondition(p701.readingText == "Check out this video")
        let card701 = try require(p701.linkCard, "card701")
        precondition(card701.url.absoluteString == "https://example.org/watch/701")
        precondition(card701.title == "Full Feature Clip")
        precondition(card701.imageURL == nil && !card701.largeImage && card701.isVideoCard)

        // 702: swipeable_media carousel preserves slide order (7022 before 7021) even without details.title
        let p702 = try require(byID["702"], "702")
        precondition(p702.media.map(\.mediaID) == ["7022", "7021"])
        precondition(p702.media[0].variants.first?.adaptive == true)
        precondition(p702.media[1].movie == "https://video.twimg.com/amplify_video/7021/vid/a.mp4")
        let card702 = try require(p702.linkCard, "card702")
        precondition(card702.domain == "clips.example.net" && card702.imageURL == nil && card702.isVideoCard)

        // 703: photo-only unified_card stays a normal image LinkCard and does not pollute post.media
        let p703 = try require(byID["703"], "703")
        precondition(p703.media.isEmpty)
        let card703 = try require(p703.linkCard, "card703")
        precondition(card703.imageURL?.absoluteString == "https://pbs.twimg.com/media/photo703.jpg")
        precondition(card703.largeImage && !card703.isVideoCard)

        // 704: legacy dict-binding player_stream_url extracts native video and strips duplicate thumbnail
        let p704 = try require(byID["704"], "704")
        precondition(p704.media.count == 1)
        precondition(p704.media[0].movie == "https://cdn.example.com/v/704/video.mp4")
        precondition(p704.media[0].duration == 35)
        precondition(p704.media[0].artwork == "https://pbs.twimg.com/card_img/704/thumb.jpg")
        let card704 = try require(p704.linkCard, "card704")
        precondition(card704.imageURL == nil && card704.isVideoCard)

        // 705: embed-only player card (no direct stream) retains thumbnail with isVideoCard badge flag
        let p705 = try require(byID["705"], "705")
        precondition(p705.media.isEmpty)
        let card705 = try require(p705.linkCard, "card705")
        precondition(card705.imageURL?.absoluteString == "https://pbs.twimg.com/card_img/705/thumb.jpg")
        precondition(card705.isVideoCard)

        // 2. Backward-compatible LinkCard Codable decoding without `isVideoCard` key
        let legacyCardJSON = #"{"url":"https://example.org","title":"Old","domain":"example.org","largeImage":true}"#
        let decodedLegacyCard = try JSONDecoder().decode(ReaderPost.LinkCard.self, from: Data(legacyCardJSON.utf8))
        precondition(!decodedLegacyCard.isVideoCard && decodedLegacyCard.largeImage)

        // 3. VMAP XML parsing & async ReaderXWebSource hydration with caching
        let vmapXML = #"""
        <?xml version="1.0" encoding="UTF-8"?>
        <vmap:VMAP xmlns:vmap="http://www.iab.net/vmap-1.0" xmlns:tw="http://twitter.com/schema/videoVMapV2.xsd">
          <vmap:Extensions>
            <tw:amplify>
              <tw:content>
                <MediaFiles>
                  <MediaFile><![CDATA[https://video.twimg.com/amplify_video/801/vid/640x360/fallback.mp4]]></MediaFile>
                </MediaFiles>
                <tw:videoVariants>
                  <tw:videoVariant url="https://video.twimg.com/amplify_video/801/pl/master.m3u8" content_type="application/x-mpegURL" />
                  <tw:videoVariant url="https://video.twimg.com/amplify_video/801/vid/1280x720/hd.mp4" content_type="video/mp4" bit_rate="2176000" />
                </tw:videoVariants>
              </tw:content>
            </tw:amplify>
          </vmap:Extensions>
        </vmap:VMAP>
        """#
        let parsedVMAP = ReaderXWebParsing.vmapVariants(from: Data(vmapXML.utf8))
        precondition(parsedVMAP.count == 3)
        precondition(parsedVMAP[0].adaptive && parsedVMAP[0].url.absoluteString == "https://video.twimg.com/amplify_video/801/pl/master.m3u8")
        precondition(parsedVMAP[1].bitrate == 2176000 && parsedVMAP[1].url.absoluteString.contains("1280x720"))

        let vmapTimeline = #"""
        {"data":{"home":{"home_timeline_urt":{"instructions":[
          {"type":"TimelineAddEntries","entries":[
            {"entryId":"tweet-801","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
              "rest_id":"801","core":{"user_results":{"result":{"legacy":{"name":"Amplify","screen_name":"amplify"}}}},
              "legacy":{"full_text":"Legacy amplify video card","created_at":"Wed Oct 10 20:19:24 +0000 2018"},
              "card":{"legacy":{
                "name":"promo_video_website",
                "binding_values":[
                  {"key":"amplify_url_vmap","value":{"string_value":"https://amp.twimg.com/prod/multibr_v_1/vmap/clip801.vmap"}},
                  {"key":"amplify_content_id","value":{"string_value":"801"}},
                  {"key":"website_url","value":{"string_value":"https://brand.example.org/page"}},
                  {"key":"website_title","value":{"string_value":"Amplify Landing"}},
                  {"key":"player_image_large","value":{"image_value":{"url":"https://pbs.twimg.com/amplify_video_thumb/801/img/p.jpg","width":800,"height":450}}},
                  {"key":"content_duration_seconds","value":{"string_value":"28"}}
                ]
              }}
            }}}}}
          ]}
        ]}}}}
        """#
        let vmapTransport = ReaderXWebFixtureTransport([
            "HomeLatestTimeline": (200, vmapTimeline),
            "clip801.vmap": (200, vmapXML)
        ])
        let vmapSource = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: vmapTransport,
            queryIDs: ["HomeLatestTimeline": "1234567890123456"],
            bearer: "AAAAAAAAAAAAAAAAAAAA" + String(repeating: "V", count: 44),
            policy: .testing
        )
        let firstVMAPPage = try await vmapSource.following(account: "1", request: .initial)
        let p801 = try require(firstVMAPPage.posts.first(where: { $0.id == "801" }), "801")
        precondition(p801.media.count == 1)
        precondition(p801.media[0].movie == "https://video.twimg.com/amplify_video/801/pl/master.m3u8")
        precondition(p801.media[0].variants.count == 3)
        precondition(p801.media[0].duration == 28)
        precondition(p801.linkCard?.imageURL == nil && p801.linkCard?.url.absoluteString == "https://brand.example.org/page")

        // Second fetch must reuse cached VMAP without refetching clip801.vmap
        _ = try await vmapSource.following(account: "1", request: .initial)
        let vmapReqs = await vmapTransport.requests().filter { $0.url?.lastPathComponent == "clip801.vmap" }
        precondition(vmapReqs.count == 1, "VMAP variants should be cached across fetches")
    }

    private static func coldBootstrapConcurrentWavesBudgetAndTransientHomeRetry() async throws {
        // 1. Transient error classifier retries TLS/socket drops only, never cert mismatch or offline/cancel.
        precondition(ReaderXWebSource.isTransientBootstrapTransportError(URLError(.secureConnectionFailed)))
        precondition(ReaderXWebSource.isTransientBootstrapTransportError(URLError(.networkConnectionLost)))
        precondition(ReaderXWebSource.isTransientBootstrapTransportError(URLError(.cannotConnectToHost)))
        precondition(ReaderXWebSource.isTransientBootstrapTransportError(URLError(.timedOut)))
        precondition(!ReaderXWebSource.isTransientBootstrapTransportError(URLError(.notConnectedToInternet)))
        precondition(!ReaderXWebSource.isTransientBootstrapTransportError(URLError(.cancelled)))
        precondition(!ReaderXWebSource.isTransientBootstrapTransportError(URLError(.serverCertificateUntrusted)))

        // 2. mf-manifest.js (unrelated xchat embed manifest) is filtered out of script discovery.
        let manifestHTML = """
        <script src="https://abs.twimg.com/x-web/x-web/entry-client-aaa.js"></script>
        <script src="https://abs.twimg.com/x-web/xchat/embed/deadbeef/mf-manifest.js"></script>
        """
        let discoveredScripts = ReaderXWebRegistryParser.scriptURLs(in: manifestHTML)
        precondition(discoveredScripts.count == 1 && discoveredScripts[0].lastPathComponent == "entry-client-aaa.js")

        // 3. Cold bootstrap retries transient /home SSL error once, fetches script waves concurrently,
        //    and stops scanning remaining lazy chunks once soft bootstrapScanBudget is reached.
        let bearerToken = "AAAAAAAAAAAAAAAAAAAA" + String(repeating: "B", count: 44)
        let txScriptJS = #"const f=(e)=>parseInt(e[1], 16)+parseInt(e[2], 16)+parseInt(e[3], 16)+parseInt(e[4], 16);"#
        let chunkImports = (0..<18).map { #"import "./c_lazy_\#($0).js";"# }.joined(separator: "\n")
        let entryJS = """
        import "./assets/startup-dynamic-wave.js";
        import "./assets/startup-vendor-wave.js";
        import "./assets/startup-wave.js";
        """
        let startupDynamicJS = """
        const tx=async()=>{const m=await import("./c_tx_99.js"); headers["x-client-transaction-id"]=m.g();};
        \(chunkImports)
        """
        let startupJS = #"const b="Bearer \#(bearerToken)";"#
        let verifyMeta = Data((0..<48).map { UInt8(($0 * 7 + 3) & 0xFF) }).base64EncodedString()
        let homeHTML = """
        <html><head>
        <meta name="twitter-site-verification" content="\(verifyMeta)">
        <script src="https://abs.twimg.com/x-web/x-web/entry-client-wave.js"></script>
        </head><body>
        <svg id="loading-x-anim-0"><g><path></path><path d="M 1 2 C 10 20 30 40 50 60 70 80 90 100 110 120"></path></g></svg>
        <svg id="loading-x-anim-1"><g><path></path><path d="M 2 3 C 11 21 31 41 51 61 71 81 91 101 111 121"></path></g></svg>
        <svg id="loading-x-anim-2"><g><path></path><path d="M 3 4 C 12 22 32 42 52 62 72 82 92 102 112 122"></path></g></svg>
        <svg id="loading-x-anim-3"><g><path></path><path d="M 4 5 C 13 23 33 43 53 63 73 83 93 103 113 123"></path></g></svg>
        </body></html>
        """
        let emptyFeedJSON = #"{"data":{"home":{"home_timeline_urt":{"instructions":[]}}}}"#

        actor ConcurrentBootstrapTransport: ReaderXWebTransport {
            let responses: [String: String]
            var homeAttempts = 0
            var activeChunks = 0
            var peakChunkConcurrency = 0
            var fetchedLazyCount = 0

            init(_ responses: [String: String]) { self.responses = responses }

            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let url = request.url!
                let name = url.lastPathComponent
                if name == "home" {
                    homeAttempts += 1
                    if homeAttempts == 1 {
                        throw URLError(.secureConnectionFailed)
                    }
                    let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (Data(responses["home"]!.utf8), http)
                }
                if name == "HomeLatestTimeline" {
                    let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (Data(responses["HomeLatestTimeline"]!.utf8), http)
                }
                if name.hasPrefix("startup") || name.hasPrefix("c_lazy_") {
                    activeChunks += 1
                    peakChunkConcurrency = max(peakChunkConcurrency, activeChunks)
                    if name.hasPrefix("c_lazy_") { fetchedLazyCount += 1 }
                    try? await Task.sleep(for: .milliseconds(35))
                    activeChunks -= 1
                }
                let body = responses[name] ?? "export const noop = 1;"
                let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(body.utf8), http)
            }

            func stats() -> (homeAttempts: Int, peakConcurrency: Int, lazyCount: Int) {
                (homeAttempts, peakChunkConcurrency, fetchedLazyCount)
            }
        }

        let transport = ConcurrentBootstrapTransport([
            "home": homeHTML,
            "entry-client-wave.js": entryJS,
            "startup-dynamic-wave.js": startupDynamicJS,
            "startup-vendor-wave.js": "export const v = 1;",
            "startup-wave.js": startupJS,
            "c_tx_99.js": txScriptJS,
            "HomeLatestTimeline": emptyFeedJSON
        ])
        var policy = ReaderXWebRequestPolicy.testing
        policy.bootstrapScriptConcurrency = 4
        policy.bootstrapScanBudget = 0.05 // 50ms budget: should stop right after startup wave + at most 1 lazy wave
        let source = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: transport,
            policy: policy
        )
        _ = try await source.following(account: "1", request: .initial)
        let stats = await transport.stats()
        precondition(stats.homeAttempts == 2, "Expected 1 transient SSL retry on /home, got \(stats.homeAttempts)")
        precondition(stats.peakConcurrency >= 2, "Expected concurrent script wave fetching, peak=\(stats.peakConcurrency)")
        precondition(stats.lazyCount < 18, "Soft bootstrapScanBudget should cut off remaining lazy chunks early, fetched=\(stats.lazyCount)")
    }

    private static func longTweetRoutesToNoteTweetAndLoginRedirectAndLiveVerify() async throws {
        // 1. Login / challenge redirect detection and live session verification.
        precondition(ReaderXWebSource.isLoginOrChallengeRedirect(URL(string: "https://x.com/i/flow/login?redirect_after_login=%2Fhome")))
        precondition(ReaderXWebSource.isLoginOrChallengeRedirect(URL(string: "https://x.com/account/access")))
        precondition(!ReaderXWebSource.isLoginOrChallengeRedirect(URL(string: "https://x.com/home")))

        actor RedirectAwareTransport: ReaderXWebTransport {
            var responseURL: URL
            var statusCode: Int
            var body: String
            var recordedOperations = [String]()
            var rejectNoteTweetWithNotFound = false

            init(responseURL: URL, statusCode: Int = 200, body: String = "<html></html>") {
                self.responseURL = responseURL
                self.statusCode = statusCode
                self.body = body
            }

            func setRedirect(_ url: URL, status: Int = 200, body: String = "<html></html>") {
                self.responseURL = url
                self.statusCode = status
                self.body = body
            }

            func setRejectNoteTweet(_ flag: Bool) {
                self.rejectNoteTweetWithNotFound = flag
            }

            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let op = request.url?.lastPathComponent ?? ""
                recordedOperations.append(op)
                if op == "CreateNoteTweet" {
                    if rejectNoteTweetWithNotFound {
                        let resp = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
                        return (Data(), resp)
                    }
                    let json = #"{"data":{"notetweet_create":{"tweet_results":{"result":{"rest_id":"9988776655"}}}}}"#
                    let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (Data(json.utf8), resp)
                }
                if op == "CreateTweet" {
                    let json = #"{"data":{"create_tweet":{"tweet_results":{"result":{"rest_id":"1122334455"}}}}}"#
                    let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (Data(json.utf8), resp)
                }
                let resp = HTTPURLResponse(url: responseURL, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
                return (Data(body.utf8), resp)
            }

            func operations() -> [String] { recordedOperations }
        }

        let transport = RedirectAwareTransport(
            responseURL: URL(string: "https://x.com/i/flow/login")!,
            statusCode: 200,
            body: "<html>login</html>"
        )
        let redirectSource = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: transport,
            policy: .testing
        )
        let okWhenRedirected = await redirectSource.verifyLiveSession()
        precondition(!okWhenRedirected, "Redirect to /i/flow/login must fail verifyLiveSession")

        do {
            _ = try await redirectSource.following(account: "1", request: .initial)
            preconditionFailure("Expected .forbidden when /home redirects to /i/flow/login")
        } catch let failure as ReaderFailure {
            precondition(failure == .forbidden, "Expected .forbidden on login redirect, got \(failure)")
        }

        await transport.setRedirect(
            URL(string: "https://x.com/home")!,
            status: 200,
            body: #"<html><meta name="twitter-site-verification" content="ok"></html>"#
        )
        let okWhenAuthenticated = await redirectSource.verifyLiveSession()
        precondition(okWhenAuthenticated, "Authenticated /home response should pass verifyLiveSession")

        // 2. Long post (>280 weighted chars) routes to CreateNoteTweet, and falls back to CreateTweet on 404.
        let writeSource = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: transport,
            queryIDs: ["CreateNoteTweet": "seOZkIS8AysCGfPo6yYPVA", "CreateTweet": "l4hk8uVGvR-a8kzQ4nOhPA"],
            bearer: "fixture-bearer",
            policy: .testing
        )
        let writer = try require(writeSource.makeSessionWriteTransport(userID: "1"), "session write transport")
        let longText = String(repeating: "长", count: 160) // 320 weighted chars > 280
        let createdNoteID = try await writer.submit(.publishRich(ReaderComposePayload(text: longText)))
        precondition(createdNoteID == "9988776655", "Long tweet should invoke CreateNoteTweet")

        await transport.setRejectNoteTweet(true)
        let fallbackID = try await writer.submit(.publishRich(ReaderComposePayload(text: longText)))
        precondition(fallbackID == "1122334455", "404 on CreateNoteTweet should fall back to CreateTweet")

        let ops = await transport.operations()
        precondition(ops.contains("CreateNoteTweet") && ops.contains("CreateTweet"))
    }

    private static func cookieVaultThreeWayReconcileAndPersistence() throws {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let future = now.addingTimeInterval(86_400)
        let past = now.addingTimeInterval(-60)

        func makeCookie(_ name: String, _ value: String, domain: String = ".x.com", expires: Date? = future) -> HTTPCookie {
            var props: [HTTPCookiePropertyKey: Any] = [
                .domain: domain,
                .path: "/",
                .name: name,
                .value: value,
                .secure: "TRUE"
            ]
            if let expires { props[.expires] = expires }
            return HTTPCookie(properties: props)!
        }

        // 1. Seed vault from WebKit cookies.
        let initialWK = [
            makeCookie("auth_token", "tok-alpha"),
            makeCookie("ct0", "csrf-v1"),
            makeCookie("twid", "u%3D424242"),
            makeCookie("kdt", "kdt-v1")
        ]
        let seeded = ReaderXWebCookieVault.reconcile(webKitCookies: initialWK, vault: nil, now: now)
        var vault = try require(seeded.vault, "seeded vault")
        precondition(seeded.needsPersistence)
        precondition(seeded.cookiesToPushToWebKit.isEmpty)
        precondition(vault.userID(at: now) == "424242")
        precondition(vault.session(at: now)?.csrfToken == "csrf-v1")

        // 2. Cold start: WebKit returns [] -> vault rescues session & emits cookies to rehydrate WebKit.
        let coldRescued = ReaderXWebCookieVault.reconcile(webKitCookies: [], vault: vault, now: now)
        precondition(coldRescued.vault?.authToken(at: now) == "tok-alpha")
        precondition(coldRescued.cookiesToPushToWebKit.count == 4)
        precondition(coldRescued.cookiesToPushToWebKit.allSatisfy { $0.toHTTPCookie() != nil })

        // 3. Native Set-Cookie rotation updates ct0, __cf_bm, kdt and deletes expired cookie.
        let rotated = [
            ReaderXWebStoredCookie(name: "ct0", value: "csrf-v2", domain: ".x.com", expiresAt: future, updatedAt: now),
            ReaderXWebStoredCookie(name: "__cf_bm", value: "cf-fresh", domain: ".x.com", expiresAt: future, updatedAt: now),
            ReaderXWebStoredCookie(name: "kdt", value: "kdt-v2", domain: ".x.com", expiresAt: future, updatedAt: now)
        ]
        let delta = vault.merge(rotated, at: now)
        precondition(delta.changed && delta.upserted.count == 3 && delta.deletedNames.isEmpty)

        // 4. Subsequent WebKit read still returns stale unflushed ct0="csrf-v1" & kdt="kdt-v1" ->
        //    3-way merge keeps natively rotated "csrf-v2" / "kdt-v2" / "__cf_bm" and queues push to WebKit.
        let staleWKReconcile = ReaderXWebCookieVault.reconcile(webKitCookies: initialWK, vault: vault, now: now)
        let keptVault = try require(staleWKReconcile.vault, "kept vault")
        precondition(keptVault.csrfToken(at: now) == "csrf-v2")
        precondition(keptVault.cookies["kdt"]?.value == "kdt-v2")
        precondition(keptVault.cookies["__cf_bm"]?.value == "cf-fresh")
        let pushedNames = Set(staleWKReconcile.cookiesToPushToWebKit.map(\.name))
        precondition(pushedNames.contains("ct0") && pushedNames.contains("kdt") && pushedNames.contains("__cf_bm"))

        // 5. Genuine WebView rotation (ct0 advances to "csrf-v3") is adopted over vault.
        let freshWK = [
            makeCookie("auth_token", "tok-alpha"),
            makeCookie("ct0", "csrf-v3"),
            makeCookie("twid", "u%3D424242")
        ]
        let webKitWon = ReaderXWebCookieVault.reconcile(webKitCookies: freshWK, vault: keptVault, now: now)
        precondition(webKitWon.vault?.csrfToken(at: now) == "csrf-v3")

        // 6. Re-login in WebView with a different auth_token replaces the entire vault.
        let reloginWK = [
            makeCookie("auth_token", "tok-beta"),
            makeCookie("ct0", "csrf-beta"),
            makeCookie("twid", "u%3D999999")
        ]
        let replaced = ReaderXWebCookieVault.reconcile(webKitCookies: reloginWK, vault: webKitWon.vault, now: now)
        var betaVault = try require(replaced.vault, "beta vault")
        precondition(betaVault.authToken(at: now) == "tok-beta")
        precondition(betaVault.userID(at: now) == "999999")
        precondition(betaVault.cookies["__cf_bm"] == nil)

        // 7. Server-side deletion (past expiry or empty value) removes the cookie from vault.
        let removal = betaVault.merge([
            ReaderXWebStoredCookie(name: "ct0", value: "", domain: ".x.com", expiresAt: past, updatedAt: now)
        ], at: now)
        precondition(removal.changed && removal.deletedNames == ["ct0"] && !betaVault.isValid(at: now))
    }

    private static func silentSessionRecoveryConcurrentCSRFAndSameOriginFallback() async throws {
        let emptyTimeline = #"""
        {"data":{"home":{"home_timeline_urt":{"instructions":[{"type":"TimelineAddEntries","entries":[
          {"entryId":"tweet-777","content":{"entryType":"TimelineTimelineItem","itemContent":{"tweet_results":{"result":{
            "rest_id":"777","core":{"user_results":{"result":{"legacy":{"name":"Recovered","screen_name":"recovered"}}}},
            "legacy":{"full_text":"Silent recovery worked","created_at":"Wed Oct 10 20:19:24 +0000 2018"}
          }}}}}
        ]}]}}}}
        """#
        let keyBytes = Array(UInt8(0)..<UInt8(48))
        let rows = (0..<16).map { row in
            (0..<11).map { col in String(10 + row + col * 10) }.joined(separator: " ")
        }
        let svgPath = "M 10,30 C " + rows.joined(separator: " C ")
        let encodedKey = Data(keyBytes).base64EncodedString()
        let frames = (0..<4).map { idx in
            #"<svg id="loading-x-anim-\#(idx)"><g><path d="M 0 0"/><path d="\#(svgPath)"/></g></svg>"#
        }.joined()
        let homeHTML = #"<meta name="twitter-site-verification" content="\#(encodedKey)">\#(frames)"#

        actor RecordingSessionProvider: ReaderXWebSessionProviding {
            var current: ReaderXWebSession?
            var mergedCookieNames = [String]()
            var updatedCSRFs = [String]()
            var invalidatedTokens = [String?]()

            init(_ initial: ReaderXWebSession?) {
                self.current = initial
            }

            func setCurrent(_ next: ReaderXWebSession?) { current = next }
            func session() async -> ReaderXWebSession? { current }
            func updateCSRFToken(_ token: String) async { updatedCSRFs.append(token) }
            func mergeResponseCookies(_ cookies: [ReaderXWebStoredCookie], forUserID userID: String?) async {
                mergedCookieNames.append(contentsOf: cookies.map(\.name))
            }
            func invalidateAuthSession(matchingAuthToken authToken: String?) async {
                invalidatedTokens.append(authToken)
            }
            func stats() -> (merged: [String], csrfs: [String], invalidated: [String?]) {
                (mergedCookieNames, updatedCSRFs, invalidatedTokens)
            }
        }

        // 1. Read 403 -> silent /home recovery rotates ct0 + __cf_bm + kdt, seeds transaction snapshot,
        //    and retries cleanly with unified UA and Safari Sec-Fetch headers.
        actor SilentRecoveryTransport: ReaderXWebTransport {
            let homeHTML: String
            let timelineJSON: String
            var homeCalls = 0
            var timelineCalls = 0
            var recorded = [URLRequest]()

            init(homeHTML: String, timelineJSON: String) {
                self.homeHTML = homeHTML
                self.timelineJSON = timelineJSON
            }

            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                recorded.append(request)
                let url = request.url!
                if url.path == "/home" {
                    homeCalls += 1
                    let setCookie = "ct0=csrf-recovered; Path=/; Domain=.x.com; Secure, __cf_bm=cf-recovered; Path=/; Domain=.x.com; Secure, kdt=kdt-recovered; Path=/; Domain=.x.com; Secure"
                    let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Set-Cookie": setCookie])!
                    return (Data(homeHTML.utf8), http)
                }
                timelineCalls += 1
                if timelineCalls == 1 {
                    let http = HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!
                    return (Data(), http)
                }
                let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(timelineJSON.utf8), http)
            }

            func snapshot() -> (home: Int, timeline: Int, requests: [URLRequest]) {
                (homeCalls, timelineCalls, recorded)
            }
        }

        let customUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Safari/605.1.15"
        let provider1 = RecordingSessionProvider(
            ReaderXWebSession(cookieHeader: "auth_token=tok-live; ct0=csrf-stale", csrfToken: "csrf-stale", userID: "42")
        )
        let recoveryTransport = SilentRecoveryTransport(homeHTML: homeHTML, timelineJSON: emptyTimeline)
        let txProvider = ReaderXWebTransactionIDProvider(
            sessions: provider1,
            transport: recoveryTransport,
            userAgent: customUA,
            failureBaseCooldown: 0
        )
        let recoverySource = ReaderXWebSource(
            sessions: provider1,
            transport: recoveryTransport,
            userAgent: customUA,
            queryIDs: ["HomeTimeline": "1234567890123456"],
            bearer: "fixture-bearer",
            transactionID: { method, path in await txProvider.transactionID(method: method, path: path) },
            onTransactionSnapshot: { snapshot in await txProvider.seed(snapshot) },
            policy: .testing
        )
        // Warm transaction provider via direct seed so first timeline call doesn't hit /home before 403.
        let initialTx = try require(ReaderXWebTransactionParser.snapshot(from: homeHTML), "tx snapshot")
        await txProvider.seed(initialTx)

        let page = try await recoverySource.recommended(account: "42", request: .initial)
        precondition(page.entries.map(\.postID) == ["777"])
        let recSnap = await recoveryTransport.snapshot()
        precondition(recSnap.home == 1 && recSnap.timeline == 2)
        let homeReq = try require(recSnap.requests.first(where: { $0.url?.path == "/home" }), "home req")
        precondition(homeReq.value(forHTTPHeaderField: "User-Agent") == customUA)
        precondition(homeReq.value(forHTTPHeaderField: "Sec-Fetch-Mode") == "navigate")
        precondition(homeReq.value(forHTTPHeaderField: "Accept-Language")?.isEmpty == false)
        let retryReq = try require(recSnap.requests.last, "retry req")
        precondition(retryReq.value(forHTTPHeaderField: "x-csrf-token") == "csrf-recovered")
        precondition(retryReq.value(forHTTPHeaderField: "Cookie")?.contains("__cf_bm=cf-recovered") == true)
        precondition(retryReq.value(forHTTPHeaderField: "Cookie")?.contains("kdt=kdt-recovered") == true)
        precondition(retryReq.value(forHTTPHeaderField: "Sec-Fetch-Site") == "same-site")
        precondition(retryReq.value(forHTTPHeaderField: "User-Agent") == customUA)
        let p1Stats = await provider1.stats()
        precondition(Set(p1Stats.merged).isSuperset(of: ["ct0", "__cf_bm", "kdt"]))
        precondition(p1Stats.csrfs == ["csrf-recovered"])

        // 2. Transient nil userID (missing twid) must NOT falsely throw .forbidden once activeUserID is set.
        await provider1.setCurrent(
            ReaderXWebSession(cookieHeader: "auth_token=tok-live; ct0=csrf-recovered", csrfToken: "csrf-recovered", userID: nil)
        )
        let pageWithoutTWID = try await recoverySource.recommended(account: "42", request: .initial)
        precondition(pageWithoutTWID.entries.map(\.postID) == ["777"])

        // 3. Same-origin fallback (`https://x.com/i/api/graphql/...`) when api.x.com keeps returning 403
        //    despite /home returning 200; subsequent requests remember same-origin host.
        actor SameOriginFallbackTransport: ReaderXWebTransport {
            let homeHTML: String
            let timelineJSON: String
            var recorded = [URLRequest]()

            init(homeHTML: String, timelineJSON: String) {
                self.homeHTML = homeHTML
                self.timelineJSON = timelineJSON
            }

            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                recorded.append(request)
                let url = request.url!
                if url.path == "/home" {
                    let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (Data(homeHTML.utf8), http)
                }
                if url.host == "api.x.com" {
                    let http = HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!
                    return (Data(), http)
                }
                let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(timelineJSON.utf8), http)
            }

            func requests() -> [URLRequest] { recorded }
        }

        let sameOriginTransport = SameOriginFallbackTransport(homeHTML: homeHTML, timelineJSON: emptyTimeline)
        let sameOriginSource = ReaderXWebSource(
            sessions: ReaderXWebFixtureSession(),
            transport: sameOriginTransport,
            queryIDs: ["HomeTimeline": "1234567890123456"],
            bearer: "fixture-bearer",
            policy: .testing
        )
        let fallbackPage = try await sameOriginSource.recommended(account: "1", request: .initial)
        precondition(fallbackPage.entries.map(\.postID) == ["777"])
        let secondPage = try await sameOriginSource.recommended(account: "1", request: .initial)
        precondition(secondPage.entries.map(\.postID) == ["777"])
        let soReqs = await sameOriginTransport.requests()
        let xComReqs = soReqs.filter { $0.url?.host == "x.com" && $0.url?.path.hasPrefix("/i/api/graphql/") == true }
        precondition(xComReqs.count == 2)
        precondition(xComReqs.allSatisfy { $0.value(forHTTPHeaderField: "Sec-Fetch-Site") == "same-origin" })
        // Second call should go straight to x.com without hitting api.x.com again.
        precondition(soReqs.last?.url?.host == "x.com")

        // 4. Genuine login redirect on /home during recovery invalidates stored auth session and throws .forbidden.
        actor RevokedSessionTransport: ReaderXWebTransport {
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                if request.url?.path == "/home" {
                    let loginURL = URL(string: "https://x.com/i/flow/login?redirect_after_login=%2Fhome")!
                    let http = HTTPURLResponse(url: loginURL, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (Data("<html>login</html>".utf8), http)
                }
                let http = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
                return (Data(), http)
            }
        }

        let providerRevoked = RecordingSessionProvider(
            ReaderXWebSession(cookieHeader: "auth_token=tok-revoked; ct0=csrf-revoked", csrfToken: "csrf-revoked", userID: "7")
        )
        let revokedSource = ReaderXWebSource(
            sessions: providerRevoked,
            transport: RevokedSessionTransport(),
            queryIDs: ["HomeTimeline": "1234567890123456"],
            bearer: "fixture-bearer",
            policy: .testing
        )
        do {
            _ = try await revokedSource.recommended(account: "7", request: .initial)
            preconditionFailure("Expected .forbidden on revoked /i/flow/login redirect")
        } catch let failure as ReaderFailure {
            precondition(failure == .forbidden)
        }
        let revokedStats = await providerRevoked.stats()
        precondition(revokedStats.invalidated == ["tok-revoked"])

        // 5. Concurrent request B getting 403 without a second Set-Cookie retries immediately once
        //    request A already rotated ct0 into the in-memory overlay (zero extra /home round-trips).
        actor ConcurrentCSRFRotatingTransport: ReaderXWebTransport {
            let timelineJSON: String
            var homeCalls = 0
            var calls = 0
            var requestsLog = [URLRequest]()
            init(timelineJSON: String) { self.timelineJSON = timelineJSON }

            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                requestsLog.append(request)
                if request.url?.path == "/home" {
                    homeCalls += 1
                    let http = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
                    return (Data(), http)
                }
                calls += 1
                let csrf = request.value(forHTTPHeaderField: "x-csrf-token")
                if csrf == "csrf-v1" {
                    if calls == 1 {
                        // First request gets 403 WITH rotated Set-Cookie
                        let headers = ["Set-Cookie": "ct0=csrf-v2; Path=/; Domain=.x.com; Secure"]
                        let http = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: headers)!
                        return (Data(), http)
                    }
                    // Second stale request gets 403 WITHOUT any Set-Cookie
                    let http = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
                    return (Data(), http)
                }
                let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(timelineJSON.utf8), http)
            }

            func summary() -> (homeCalls: Int, csrfs: [String?]) {
                (homeCalls, requestsLog.map { $0.value(forHTTPHeaderField: "x-csrf-token") })
            }
        }

        let concurrentProvider = RecordingSessionProvider(
            ReaderXWebSession(cookieHeader: "auth_token=tok-conc; ct0=csrf-v1", csrfToken: "csrf-v1", userID: "9")
        )
        let concurrentTransport = ConcurrentCSRFRotatingTransport(timelineJSON: emptyTimeline)
        let concurrentSource = ReaderXWebSource(
            sessions: concurrentProvider,
            transport: concurrentTransport,
            queryIDs: ["HomeTimeline": "1234567890123456", "HomeLatestTimeline": "1234567890123456"],
            bearer: "fixture-bearer",
            policy: .testing
        )
        async let pageA = concurrentSource.recommended(account: "9", request: .initial)
        async let pageB = concurrentSource.following(account: "9", request: .initial)
        let (resA, resB) = try await (pageA, pageB)
        precondition(resA.entries.map(\.postID) == ["777"] && resB.entries.map(\.postID) == ["777"])
        let concSummary = await concurrentTransport.summary()
        precondition(concSummary.homeCalls == 0, "Rotated ct0 should recover concurrent 403 without /home")
        precondition(concSummary.csrfs.contains("csrf-v2"))

        // 6. ReaderXWebTransactionIDProvider forwards Set-Cookie headers from /home to session store.
        let txSessionProvider = RecordingSessionProvider(
            ReaderXWebSession(cookieHeader: "auth_token=tok-tx; ct0=csrf-tx-old", csrfToken: "csrf-tx-old", userID: "11")
        )
        let txOnlyTransport = SilentRecoveryTransport(homeHTML: homeHTML, timelineJSON: emptyTimeline)
        let standaloneTxProvider = ReaderXWebTransactionIDProvider(
            sessions: txSessionProvider,
            transport: txOnlyTransport,
            userAgent: customUA,
            failureBaseCooldown: 0
        )
        let generatedTxID = await standaloneTxProvider.transactionID(method: "GET", path: "/graphql/x/HomeTimeline")
        precondition(generatedTxID?.isEmpty == false)
        let txProviderStats = await txSessionProvider.stats()
        precondition(Set(txProviderStats.merged).isSuperset(of: ["ct0", "__cf_bm", "kdt"]))
        precondition(txProviderStats.csrfs == ["csrf-recovered"])
    }

    private static func require<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw ReaderFailure.malformed }
        return value
    }
}
