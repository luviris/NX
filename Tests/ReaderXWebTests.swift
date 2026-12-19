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
        nxDiagnosticsPersistsAcrossLaunchesWhenEnabled()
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
        let snapshot = try require(ReaderXWebTransactionParser.snapshot(from: html),
                                   "transaction snapshot")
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
            precondition(blockedRequests.count == 1)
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

    private static func require<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw ReaderFailure.malformed }
        return value
    }
}
