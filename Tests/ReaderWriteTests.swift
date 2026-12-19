import Foundation

private actor WriteFixture: ReaderWriteTransport, ReaderViewer {
    nonisolated let user: String
    var failure: ReaderWriteError?
    var calls = 0
    init(_ user: String = "42") { self.user = user }
    func viewerID() async throws -> String { user }
    func fail(_ error: ReaderWriteError?) { failure = error }
    func submit(_ action: ReaderMutation) async throws -> String? {
        calls += 1
        try await Task.sleep(for: .milliseconds(30))
        if let failure { throw failure }
        if case .publish = action { return "93" }
        return nil
    }
}

private actor PublicationFixture: ReaderBrowseSource {
    private let user = ReaderPost.Author(name: "A", handle: "tester")
    private var results: [ReaderPost] = []
    private var failDetail = false

    func show(_ posts: [ReaderPost], failDetail: Bool = false) {
        results = posts
        self.failDetail = failDetail
    }
    func following(account: String, request: ReaderRequest) async throws -> ReaderPage {
        throw ReaderFailure.unavailable
    }
    func browse(_ section: ReaderSection, cursor: String?) async throws -> ReaderSectionPage {
        precondition(section == .profile(nil))
        return ReaderSectionPage(posts: results.filter { $0.replyToID == nil }, profile: user)
    }
    func thread(account: String, postID: String) async throws -> ReaderThread {
        if postID == "7" {
            return ReaderThread(post: .init(id: "7", author: user, publishedAt: Date(), text: "原帖"),
                                replies: results.filter { $0.replyToID == "7" })
        }
        guard !failDetail, let post = results.first(where: { $0.id == postID }) else { throw ReaderFailure.offline }
        return ReaderThread(post: post)
    }
}

private actor SessionWriteFixture: ReaderViewer, ReaderSessionWriteProviding {
    nonisolated let user: String
    var calls = 0
    var failNextAuth = false
    init(_ user: String = "42") { self.user = user }
    func viewerID() async throws -> String { user }
    func setFailNextAuth(_ flag: Bool) { failNextAuth = flag }

    nonisolated func makeSessionWriteTransport(userID: String) -> (any ReaderWriteTransport)? {
        SessionTransport(user: userID, owner: self)
    }

    func perform(_ action: ReaderMutation) async throws -> String? {
        calls += 1
        if failNextAuth {
            failNextAuth = false
            throw ReaderWriteError.authorization
        }
        if case .publish = action { return "99" }
        return nil
    }

    private struct SessionTransport: ReaderWriteTransport {
        let user: String
        let owner: SessionWriteFixture
        func submit(_ action: ReaderMutation) async throws -> String? {
            try await owner.perform(action)
        }
    }
}

@MainActor
enum ReaderWriteTests {
    static func run() async throws {
        for add in [true, false] {
            for action in [ReaderMutation.bookmark("7", add), .like("7", add), .repost("7", add), .follow("7", add)] {
                try action.validate(user: "42")
            }
        }
        try ReaderMutation.deletePost("7").validate(user: "42")
        try ReaderMutation.votePoll(tweetID: "7", cardURI: "card://1", cardName: "poll2choice", choice: 2).validate(user: "42")
        try ReaderMutation.publishRich(ReaderComposePayload(text: "", mediaIDs: ["100"])).validate(user: "42")
        for bad in [
            ReaderMutation.like("../", false),
            .bookmark("file:1", true),
            .repost("abc", true),
            .follow("", true),
            .deletePost("bad"),
            .publish(text: " ", replyTo: nil),
            .publish(text: "ok", replyTo: "bad"),
            .publish(text: "ok", replyTo: nil, quoteID: "bad"),
            .publishRich(ReaderComposePayload(text: "   ")),
            .votePoll(tweetID: "7", cardURI: "", cardName: "poll2", choice: 1),
            .votePoll(tweetID: "7", cardURI: "card://1", cardName: "poll2", choice: 5)
        ] {
            do { try bad.validate(user: "42"); preconditionFailure() } catch ReaderWriteError.invalid {}
        }
        do { try ReaderMutation.like("7", true).validate(user: "bad"); preconditionFailure() } catch ReaderWriteError.invalid {}

        let text = "中文 & A+B\n#试验"
        let reply = ReaderMutation.publish(text: text, replyTo: "7")
        try reply.validate(user: "42")
        let url = URLComponents(url: reply.composeURL!, resolvingAgainstBaseURL: false)!
        precondition(url.queryItems?.first?.value == text && url.queryItems?.last?.value == "7")
        let now = Date()
        func post(_ id: String, parent: String? = "7") -> ReaderPost {
            ReaderPost(id: id, author: .init(name: "Test", handle: "tester"), publishedAt: now,
                       text: text, replyToID: parent)
        }
        precondition(reply.matchingPost(in: [post("1"), post("1")], author: "tester", since: now) == "1")
        precondition(reply.matchingPost(in: [post("1"), post("2")], author: "tester", since: now) == nil)
        precondition(reply.matchingPost(in: [post("1", parent: "9")], author: "tester", since: now) == nil)
        precondition(reply.matchingPost(in: [post("1")], author: "other", since: now) == nil)
        precondition(reply.matchingPost(in: [post("1")], author: "tester", since: now.addingTimeInterval(1)) == nil)

        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let db = try ReaderDatabase(url: path)
        let api = WriteFixture(), other = WriteFixture("43")
        let writer = ReaderWriter(identity: api, storage: db)
        _ = await writer.prepare()
        writer.connect(other)
        precondition(writer.transport == nil)
        writer.connect(api)
        writer.draft("草稿", key: "post")
        writer.draft(text, key: reply.key)
        let cancelCalls = await api.calls
        precondition(cancelCalls == 0)
        await api.fail(.offline)
        _ = await writer.submit(reply)
        precondition(writer.state.drafts[reply.key] == text && writer.state.unresolved.isEmpty)
        await api.fail(.unknown)
        async let a = writer.submit(reply)
        async let b = writer.submit(reply)
        _ = await (a, b)
        _ = await writer.submit(reply)
        let calls = await api.calls
        precondition(calls == 2 && writer.state.unresolved[reply.key] != nil)
        try db.resetProgress(account: "42")
        let reopened = ReaderWriter(identity: api, storage: try ReaderDatabase(url: path))
        _ = await reopened.prepare()
        precondition(reopened.state.unresolved[reply.key] != nil && reopened.state.drafts["post"] == "草稿")
        let second = ReaderWriter(identity: other, storage: db)
        _ = await second.prepare()
        precondition(second.state.drafts.isEmpty && second.state.unresolved.isEmpty)
        reopened.connect(api)
        reopened.resolve(reply.key, clearDraft: false)
        await api.fail(nil)
        let id = await reopened.submit(reply)
        precondition(id == "93" && reopened.state.acceptedIDs?[reply.key] == id)
        precondition(!reopened.resolve(reply.key, clearDraft: false))
        precondition(reopened.state.drafts[reply.key] == text && reopened.state.unresolved[reply.key] != nil)
        _ = await reopened.submit(reply)
        let feed = PublicationFixture()
        let reader = ReaderStore(source: feed, account: "42")
        let publication = ReaderPost(id: "93", author: .init(name: "A", handle: "tester"),
                                     publishedAt: Date(), text: text, replyToID: "7")
        let otherID = ReaderPost(id: "92", author: publication.author, publishedAt: Date(),
                                 text: text, replyToID: "7")
        for records in [[], [otherID], [publication, otherID]] {
            await feed.show(records)
            let uncertain = await reopened.verifyPublication(reply, in: reader)
            precondition(uncertain == nil && reopened.state.drafts[reply.key] == text)
        }
        await feed.show([publication], failDetail: true)
        let unavailable = await reopened.verifyPublication(reply, in: reader)
        precondition(unavailable == nil && reopened.state.unresolved[reply.key] != nil)
        await feed.show([publication])
        let confirmed = await reopened.verifyPublication(reply, in: reader)
        precondition(confirmed == publication.id && reopened.state.unresolved[reply.key] == nil)
        precondition(reopened.state.drafts[reply.key] == nil && reopened.state.drafts["post"] == "草稿")
        _ = await reopened.submit(.like("7", true))
        _ = await reopened.submit(.like("7", true))
        let total = await api.calls
        precondition(total == 4 && reopened.state.unresolved["like.7"] != nil)
        precondition(!reopened.confirmFlag("like.7", actual: false))
        precondition(reopened.state.unresolved["like.7"] != nil)
        precondition(reopened.confirmFlag("like.7", actual: true))
        precondition(reopened.state.unresolved["like.7"] == nil)
        precondition(reopened.beginConfirmation("post") && !reopened.beginConfirmation("post"))
        let original = ReaderPost(id: "98", author: publication.author, publishedAt: Date(), text: "草稿")
        await feed.show([original])
        let found = await reopened.verifyPublication(.publish(text: "草稿", replyTo: nil), in: reader)
        precondition(found == original.id && reopened.state.drafts["post"] == nil)
        reopened.draft("草稿", key: "post")
        let late = Task { await reopened.submit(.publish(text: "草稿", replyTo: nil)) }
        while !reopened.busy { await Task.yield() }
        reopened.reset()
        let discarded = await late.value
        precondition(discarded == nil && reopened.state.drafts.isEmpty && reopened.transport == nil)

        // Repost / undo repost + quote post mutations + direct session transport recovery
        precondition(ReaderMutation.repostIntentURL(postID: "7")?.absoluteString == "https://x.com/intent/retweet?tweet_id=7")
        precondition(ReaderMutation.repostIntentURL(postID: "bad") == nil)

        let quote = ReaderMutation.publish(text: "好观点", replyTo: nil, quoteID: "77")
        precondition(quote.key == "quote.77")
        try quote.validate(user: "42")
        let quoteURL = URLComponents(url: quote.composeURL!, resolvingAgainstBaseURL: false)!
        precondition(quoteURL.queryItems?.contains(.init(name: "url", value: "https://x.com/i/status/77")) == true)

        let sessionSource = SessionWriteFixture("42")
        let sessionWriter = ReaderWriter(identity: sessionSource, storage: db)
        let prepared = await sessionWriter.prepare()
        precondition(prepared && sessionWriter.transport?.user == "42")
        await sessionSource.setFailNextAuth(true)
        do {
            _ = try await sessionWriter.submitDirect(.like("7", true))
            preconditionFailure("Expected authorization failure to clear stale session transport")
        } catch ReaderWriteError.authorization {
            precondition(sessionWriter.transport == nil)
        }
        // Subsequent prepare/submitDirect seamlessly re-attaches the basic session transport.
        _ = try await sessionWriter.submitDirect(.like("7", true))
        precondition(sessionWriter.transport?.user == "42")
        let sessionCalls = await sessionSource.calls
        precondition(sessionCalls == 2)

        print("NX interaction, draft, read-back and session-write regressions passed")
    }
}
