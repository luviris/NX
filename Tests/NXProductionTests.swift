import Foundation

private actor ProductionMockSource: ReaderBrowseSource, ReaderViewer, ReaderSessionWriteProviding, ReaderMediaUploading {
    let viewer: String
    var shouldFailWrite = false
    var submittedActions: [ReaderMutation] = []
    var uploadedMediaCount = 0
    var listsToReturn: [ReaderListSummary] = []

    init(viewer: String = "42") {
        self.viewer = viewer
    }

    func setFailWrite(_ fail: Bool) { shouldFailWrite = fail }
    func setLists(_ lists: [ReaderListSummary]) { listsToReturn = lists }
    func recordedActions() -> [ReaderMutation] { submittedActions }

    func viewerID() async throws -> String { viewer }

    nonisolated func makeSessionWriteTransport(userID: String) -> (any ReaderWriteTransport)? {
        MockSessionTransport(user: userID, parent: self)
    }

    func recordWrite(_ action: ReaderMutation) async throws -> String? {
        submittedActions.append(action)
        if shouldFailWrite { throw ReaderWriteError.offline }
        switch action {
        case .publish, .publishRich:
            return String(9000 + submittedActions.count)
        default:
            return nil
        }
    }

    func uploadMedia(data: Data, mimeType: String, isVideo: Bool, altText: String?) async throws -> String {
        uploadedMediaCount += 1
        return "77700\(uploadedMediaCount)"
    }

    func following(account: String, request: ReaderRequest) async throws -> ReaderPage {
        let post = ReaderPost(
            id: "1001",
            author: .init(name: "Alice", handle: "alice", verified: .blue, isProtected: false, userID: "42"),
            publishedAt: Date(),
            text: "Hello world $AAPL #Swift",
            liked: false,
            bookmarked: false,
            likeCount: 10,
            repostCount: 2,
            reposted: false,
            poll: .init(
                choices: [.init(id: 1, label: "Swift", count: 4), .init(id: 2, label: "Rust", count: 6)],
                isFinal: false,
                endsAt: Date().addingTimeInterval(3600),
                selectedChoice: nil,
                cardURI: "card://12345",
                cardName: "poll2choice_text_only"
            ),
            languageCode: "en"
        )
        return ReaderPage(entries: [ReaderEntry(id: "e-1001", postID: "1001")], posts: [post], next: nil)
    }

    func thread(account: String, postID: String) async throws -> ReaderThread {
        let page = try await following(account: account, request: .initial)
        return ReaderThread(post: page.posts[0])
    }

    func browse(_ section: ReaderSection, cursor: String?) async throws -> ReaderSectionPage {
        ReaderSectionPage()
    }

    func ownedLists() async throws -> [ReaderListSummary] {
        listsToReturn
    }
}

private struct MockSessionTransport: ReaderWriteTransport {
    let user: String
    let parent: ProductionMockSource

    func submit(_ action: ReaderMutation) async throws -> String? {
        try await parent.recordWrite(action)
    }
}

private final class MockTranslator: ReaderTranslator, @unchecked Sendable {
    var callCount = 0
    @MainActor func translate(text: String) async throws -> ReaderTranslationResult {
        callCount += 1
        return ReaderTranslationResult(text: "译文: \(text)", provider: "Mock")
    }
    @MainActor func summarize(text: String) async throws -> String {
        "摘要: \(text.prefix(12))"
    }
}

@main
@MainActor
struct NXProductionTests {
    static func main() async throws {
        try testWeightedCharacterCounter()
        try testDynamicTransactionScriptParser()
        try testRichMetadataAndCollectionsParsing()
        try testLanguageDetection()
        try testCashtagAndGranularNotifications()
        try await testColdStartTimelineCacheAndWipe()
        try await testOptimisticInteractionsAndRollback()
        try await testThreadPublishAndAutoTranslateQuota()
        print("All NX production feature regression tests passed")
    }

    private static func testWeightedCharacterCounter() throws {
        precondition(ReaderMutation.weightedLength(of: "") == 0)
        precondition(ReaderMutation.weightedLength(of: "Hello") == 5)
        precondition(ReaderMutation.weightedLength(of: "你好世界") == 8)
        precondition(ReaderMutation.weightedLength(of: "Hello 你好") == 10)
        // URL counts as 23 regardless of length
        let longURL = "https://example.com/very/long/path/with/many/segments?query=1234567890"
        precondition(ReaderMutation.weightedLength(of: longURL) == 23)
        precondition(ReaderMutation.weightedLength(of: "Hi " + longURL) == 26)
        // Emoji counts as 2
        precondition(ReaderMutation.weightedLength(of: "🚀") == 2)
        precondition(ReaderMutation.weightedLength(of: "👨‍👩‍👧‍👦") == 2)
    }

    private static func testDynamicTransactionScriptParser() throws {
        let directHTML = #"<script src="https://abs.twimg.com/responsive-web/client-web/ondemand.s.abcd1234a.js"></script>"#
        let directURL = ReaderXWebTransactionParser.ondemandScriptURL(in: directHTML)
        precondition(directURL?.absoluteString == "https://abs.twimg.com/responsive-web/client-web/ondemand.s.abcd1234a.js")

        let mapHTML = #"{"ondemand.s":"xyz98765"}"#
        let mapURL = ReaderXWebTransactionParser.ondemandScriptURL(in: mapHTML)
        precondition(mapURL?.absoluteString == "https://abs.twimg.com/responsive-web/client-web/ondemand.s.xyz98765a.js")

        let fakeScript = #"const r = (e[12], 16) + (e[5], 16) + (e[41], 16) + (e[19], 16);"#
        let indices = ReaderXWebTransactionParser.indices(fromOndemandScript: fakeScript)
        precondition(indices == [12, 5, 41, 19])
    }

    private static func testRichMetadataAndCollectionsParsing() throws {
        // 1. Pinned tweet + Gold verified + Protected + Language + Poll cardURI
        let userNode: [String: Any] = [
            "rest_id": "555",
            "is_blue_verified": true,
            "verification": ["verified": true, "verified_type": "Business"],
            "legacy": [
                "name": "Acme Corp",
                "screen_name": "acme",
                "protected": true,
                "following": true,
                "followed_by": true
            ]
        ]
        let cardNode: [String: Any] = [
            "legacy": [
                "name": "poll2choice_text_only",
                "url": "card://998877",
                "binding_values": [
                    ["key": "choice1_label", "value": ["string_value": "Option A"]],
                    ["key": "choice1_count", "value": ["string_value": "12"]],
                    ["key": "choice2_label", "value": ["string_value": "Option B"]],
                    ["key": "choice2_count", "value": ["string_value": "18"]],
                    ["key": "counts_are_final", "value": ["boolean_value": false]]
                ]
            ]
        ]
        let tweetNode: [String: Any] = [
            "rest_id": "8888",
            "core": ["user_results": ["result": userNode]],
            "card": cardNode,
            "legacy": [
                "full_text": "Announcement $ACME",
                "lang": "en",
                "favorite_count": 7,
                "retweet_count": 2
            ]
        ]
        let pinInstruction: [String: Any] = [
            "type": "TimelinePinEntry",
            "entry": [
                "entryId": "tweet-8888",
                "content": ["itemContent": ["tweet_results": ["result": tweetNode]]]
            ]
        ]
        let payload: [String: Any] = ["data": ["home_latest_timeline": ["instructions": [pinInstruction]]]]
        let page = try ReaderXWebParsing.homePage(from: payload)
        precondition(page.posts.count == 1)
        let parsed = page.posts[0]
        precondition(parsed.isPinned == true)
        precondition(parsed.author.verified == .gold)
        precondition(parsed.author.isProtected == true)
        precondition(parsed.author.userID == "555")
        precondition(parsed.languageCode == "en")
        precondition(parsed.poll?.cardURI == "card://998877")
        precondition(parsed.poll?.cardName == "poll2choice_text_only")

        // 2. Profile relationship flags
        let (uid, author, details) = try ReaderXWebParsing.user(from: ["data": ["user": ["result": userNode]]])
        precondition(uid == "555" && author.verified == .gold && details.isFollowing == true && details.followedBy == true && details.isProtected == true)

        // 3. Lists parser
        let listsPayload: [String: Any] = [
            "data": [
                "items": [
                    ["list": ["id_str": "123456", "name": "iOS Devs", "description": "Swift & UIKit", "member_count": 42, "mode": "Private"]]
                ]
            ]
        ]
        let parsedLists = ReaderXWebParsing.lists(from: listsPayload)
        precondition(parsedLists.count == 1 && parsedLists[0].id == "123456" && parsedLists[0].isPrivate && parsedLists[0].memberCount == 42)

        // 4. Trends parser
        let trendsPayload: [String: Any] = [
            "timeline": [
                "entries": [
                    [
                        "name": "#WWDC26",
                        "trend_metadata": [
                            "domain_context": "Technology · Trending",
                            "meta_description": "18.2K posts",
                            "url": ["url": "twitter://search?q=%23WWDC26"]
                        ]
                    ]
                ]
            ]
        ]
        let parsedTrends = ReaderXWebParsing.trends(from: trendsPayload)
        precondition(parsedTrends.count == 1 && parsedTrends[0].name == "#WWDC26" && parsedTrends[0].query == "#WWDC26")

        // 5. Followers / Following userList parser
        let followersPayload: [String: Any] = [
            "data": [
                "user": [
                    "result": [
                        "timeline": [
                            "timeline": [
                                "instructions": [
                                    [
                                        "entries": [
                                            ["entryId": "user-1", "content": ["itemContent": ["user_results": ["result": userNode]]]],
                                            ["entryId": "cursor-bottom-1", "content": ["cursorType": "Bottom", "value": "NEXT_CUR"]]
                                        ]
                                    ]
                                ]
                            ]
                        ]
                    ]
                ]
            ]
        ]
        let userPage = try ReaderXWebParsing.userList(from: followersPayload)
        precondition(userPage.accounts.count == 1 && userPage.accounts[0].handle == "acme" && userPage.next == "NEXT_CUR")
    }

    private static func testLanguageDetection() throws {
        precondition(!ReaderLanguageDetector.needsTranslation(text: "这是一段流畅的简体中文测试内容，用来验证语言检测。", targetLanguage: "简体中文"))
        precondition(ReaderLanguageDetector.needsTranslation(text: "This is a clear English sentence about SwiftUI performance.", targetLanguage: "简体中文"))
        precondition(ReaderLanguageDetector.needsTranslation(text: "今日はとても良い天気ですね。散歩に行きましょう。", targetLanguage: "简体中文"))
        precondition(ReaderLanguageDetector.needsTranslation(text: "这是一段中文内容，英文读者需要翻译。", targetLanguage: "English"))
        precondition(!ReaderLanguageDetector.needsTranslation(text: "https://x.com/test @alice", targetLanguage: "简体中文"))
    }

    private static func testCashtagAndGranularNotifications() throws {
        let tokens = ReaderRichText.tokenize("Watching $NVDA and $AAPL today")
        precondition(tokens.contains(.cashtag("NVDA")))
        precondition(tokens.contains(.cashtag("AAPL")))
        let url = ReaderRichText.internalURL(cashtag: "NVDA")!
        precondition(ReaderRichText.destination(for: url) == .search("$NVDA"))

        let followNotice = ReaderNotice(id: "n1", text: "followed you", postID: nil, kind: .follow)
        let likeNotice = ReaderNotice(id: "n2", text: "liked", postID: "1", kind: .like)
        precondition(ReaderNotice.Filter.follow.accepts(followNotice) && !ReaderNotice.Filter.follow.accepts(likeNotice))
        precondition(ReaderNotice.Filter.like.accepts(likeNotice) && !ReaderNotice.Filter.like.accepts(followNotice))
        precondition(ReaderNotice.Filter.displayCases.count == 7)
    }

    private static func testColdStartTimelineCacheAndWipe() async throws {
        let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("nx-prod-cache-\(UUID().uuidString).sqlite")
        defer {
            try? FileManager.default.removeItem(at: tmpURL)
            try? FileManager.default.removeItem(atPath: tmpURL.path + "-wal")
            try? FileManager.default.removeItem(atPath: tmpURL.path + "-shm")
        }
        let db = try ReaderDatabase(url: tmpURL)
        let source = ProductionMockSource(viewer: "42")
        let store1 = ReaderStore(source: source, account: "x-web", database: db)
        await store1.start(.following)
        precondition(store1.timeline.entries.count == 1)
        // Wait briefly for detached cache write to land
        try await Task.sleep(for: .milliseconds(250))

        // Cold-start new store with cachedViewerID should hydrate immediately before start()!
        let store2 = ReaderStore(source: source, account: "x-web", database: db, cachedViewerID: "42")
        precondition(store2.isShowingCachedTimeline == true)
        precondition(store2.timeline.entries.count == 1)
        precondition(store2.timeline.entries[0].postID == "1001")

        // Wiping account 42 removes cached timeline completely
        try db.wipeAccount("42")
        let store3 = ReaderStore(source: source, account: "x-web", database: db, cachedViewerID: "42")
        precondition(store3.timeline.entries.isEmpty)
        precondition(store3.isShowingCachedTimeline == false)
    }

    private static func testOptimisticInteractionsAndRollback() async throws {
        let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("nx-prod-opt-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tmpURL) }
        let db = try ReaderDatabase(url: tmpURL)
        let source = ProductionMockSource(viewer: "42")
        let store = ReaderStore(source: source, account: "x-web", database: db)
        await store.start(.following)
        guard let initial = store.post("1001") else { preconditionFailure("Missing fixture post") }

        // Optimistic Like succeeds
        let likedOK = await store.toggleLikeOptimistic(initial)
        precondition(likedOK)
        precondition(store.post("1001")?.liked == true && store.post("1001")?.likeCount == 11)

        // Optimistic Bookmark succeeds
        let bookmarkedOK = await store.toggleBookmarkOptimistic(store.post("1001")!)
        precondition(bookmarkedOK && store.post("1001")?.bookmarked == true)

        // Optimistic Poll Vote succeeds
        let votedOK = await store.votePollOptimistic(store.post("1001")!, choice: 1)
        precondition(votedOK && store.post("1001")?.poll?.selectedChoice == 1 && store.post("1001")?.poll?.choices[0].count == 5)

        // Optimistic Repost rolls back cleanly on network failure
        await source.setFailWrite(true)
        let repostOK = await store.toggleRepostOptimistic(store.post("1001")!)
        precondition(!repostOK)
        precondition(store.post("1001")?.reposted == false && store.post("1001")?.repostCount == 2)

        // Delete own post removes from timeline
        await source.setFailWrite(false)
        let deletedOK = await store.deleteOwnPost(store.post("1001")!)
        precondition(deletedOK && store.post("1001") == nil && store.timeline.entries.isEmpty)
    }

    private static func testThreadPublishAndAutoTranslateQuota() async throws {
        let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("nx-prod-thread-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tmpURL) }
        let db = try ReaderDatabase(url: tmpURL)
        let source = ProductionMockSource(viewer: "42")
        let translator = MockTranslator()
        let store = ReaderStore(source: source, account: "x-web", database: db, translator: translator)
        await store.start(.following)

        // Thread publish chains replyTo IDs
        let ids = try await store.publishThread([
            ReaderComposePayload(text: "Part 1"),
            ReaderComposePayload(text: "Part 2")
        ])
        precondition(ids.count == 2)
        let actions = await source.recordedActions()
        if case .publishRich(let second) = actions.last {
            precondition(second.replyTo == ids[0])
        } else {
            preconditionFailure("Expected chained publishRich action")
        }

        // Auto-translate respects quota = 1
        store.autoTranslateConfig = ReaderAutoTranslateConfig(
            enabled: true, targetLanguage: "简体中文", sourceLanguageFilter: "en", dailyQuota: 1
        )
        let p1 = ReaderPost(id: "2001", author: .init(name: "A", handle: "a"), publishedAt: Date(), text: "Hello world from Swift", languageCode: "en")
        let p2 = ReaderPost(id: "2002", author: .init(name: "B", handle: "b"), publishedAt: Date(), text: "Another English tweet", languageCode: "en")
        store.autoTranslateIfNeeded(for: p1)
        store.autoTranslateIfNeeded(for: p2)
        try await Task.sleep(for: .milliseconds(100))
        precondition(translator.callCount == 1)
        if case .translated = store.translations["2001"] {} else { preconditionFailure("Expected p1 translated") }
        precondition(store.translations["2002"] == nil)

        // Pinned lists
        await source.setLists([ReaderListSummary(id: "55", name: "Swift", memberCount: 10)])
        await store.loadOwnedLists()
        precondition(store.availableLists.count == 1)
        store.togglePinnedList(store.availableLists[0])
        precondition(store.isListPinned("55"))
    }
}
