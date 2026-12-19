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

@MainActor
enum ReaderWriteTests {
    static func run() async throws {
        let oauth = ReaderXOAuth(client: "fixture")
        let authURL = oauth.authorizationURL!
        let params = URLComponents(url: authURL, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(params.contains(.init(name: "code_challenge_method", value: "S256")))
        precondition(!authURL.absoluteString.contains("follows.write"))
        let query = "?state=" + oauth.state + "&code=a%2Bb"
        let request = try oauth.exchange(for: URL(string: ReaderXOAuth.callback + query)!)
        precondition(String(decoding: request.httpBody!, as: UTF8.self).contains("code=a%2Bb"))
        for url in ["org.nx.app://wrong/x" + query, ReaderXOAuth.callback + "?code=1&state=wrong",
                    ReaderXOAuth.callback + query + "&state=x", ReaderXOAuth.callback + query + "&code=2"] {
            do { _ = try oauth.exchange(for: URL(string: url)!); preconditionFailure() }
            catch ReaderWriteError.authorization {}
        }

        for add in [true, false] {
            for (action, suffix, flag) in [(ReaderMutation.bookmark("7", add), "bookmarks", "bookmarked"),
                                           (.like("7", add), "likes", "liked"),
                                           (.follow("7", add), "following", "following")] {
                let request = try action.request(user: "42")
                precondition(request.url?.path == "/2/users/42/" + suffix + (add ? "" : "/7"))
                precondition(request.httpMethod == (add ? "POST" : "DELETE"))
                precondition((request.httpBody != nil) == add)
                if let body = request.httpBody {
                    let object = try JSONSerialization.jsonObject(with: body) as! [String: String]
                    precondition(object[suffix == "following" ? "target_user_id" : "tweet_id"] == "7")
                }
                let data = try JSONSerialization.data(withJSONObject: ["data": [flag: add]])
                _ = try action.receipt(status: 200, data: data)
                do { _ = try action.receipt(status: 200, data: Data("{}".utf8)); preconditionFailure() }
                catch ReaderWriteError.unknown {}
            }
        }
        for bad in [ReaderMutation.like("../", false), .bookmark("file:1", true), .publish(text: " ", replyTo: nil)] {
            do { _ = try bad.request(user: "42"); preconditionFailure() } catch ReaderWriteError.invalid {}
        }
        let text = "中文 & A+B\n#试验"
        let reply = ReaderMutation.publish(text: text, replyTo: "7")
        let body = try reply.request(user: "42").httpBody!
        let object = try JSONSerialization.jsonObject(with: body) as! [String: Any]
        precondition((object["reply"] as? [String: String])?["in_reply_to_tweet_id"] == "7")
        let url = URLComponents(url: reply.composeURL!, resolvingAgainstBaseURL: false)!
        precondition(url.queryItems?.first?.value == text && url.queryItems?.last?.value == "7")
        let result = try reply.receipt(status: 201, data: Data(#"{"data":{"id":"93"}}"#.utf8))
        precondition(result == "93")
        for (status, failure) in [(401, ReaderWriteError.authorization), (403, .rejected), (429, .limited),
                                  (408, .unknown), (503, .unknown), (201, .unknown)] {
            do { _ = try reply.receipt(status: status, data: Data()); preconditionFailure() }
            catch let error as ReaderWriteError { precondition(error == failure) }
        }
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

        // Repost / undo repost + quote post mutations + OAuth refresh & token store persistence
        precondition(oauth.authorizationURL!.absoluteString.contains("offline.access"))
        let refreshReq = ReaderXOAuth.refreshRequest(client: "fixture", refreshToken: "rt+1")!
        precondition(refreshReq.httpMethod == "POST")
        let refreshBody = String(decoding: refreshReq.httpBody!, as: UTF8.self)
        precondition(refreshBody.contains("grant_type=refresh_token") && refreshBody.contains("refresh_token=rt%2B1"))

        for add in [true, false] {
            let repost = ReaderMutation.repost("7", add)
            let req = try repost.request(user: "42")
            precondition(req.url?.path == "/2/users/42/retweets" + (add ? "" : "/7"))
            precondition(req.httpMethod == (add ? "POST" : "DELETE"))
            let receiptData = try JSONSerialization.data(withJSONObject: ["data": ["retweeted": add]])
            _ = try repost.receipt(status: 200, data: receiptData)
        }
        precondition(ReaderMutation.repostIntentURL(postID: "7")?.absoluteString == "https://x.com/intent/retweet?tweet_id=7")
        precondition(ReaderMutation.repostIntentURL(postID: "bad") == nil)

        let quote = ReaderMutation.publish(text: "好观点", replyTo: nil, quoteID: "77")
        precondition(quote.key == "quote.77")
        let quoteBody = try JSONSerialization.jsonObject(with: quote.request(user: "42").httpBody!) as! [String: Any]
        precondition(quoteBody["quote_tweet_id"] as? String == "77" && quoteBody["text"] as? String == "好观点")
        let quoteURL = URLComponents(url: quote.composeURL!, resolvingAgainstBaseURL: false)!
        precondition(quoteURL.queryItems?.contains(.init(name: "url", value: "https://x.com/i/status/77")) == true)

        final class MemoryTokenStore: ReaderOAuthTokenStore, @unchecked Sendable {
            private let lock = NSLock()
            private var map = [String: ReaderStoredOAuthGrant]()
            func load(user: String) -> ReaderStoredOAuthGrant? {
                lock.lock(); defer { lock.unlock() }; return map[user]
            }
            func save(_ grant: ReaderStoredOAuthGrant) {
                lock.lock(); map[grant.user] = grant; lock.unlock()
            }
            func clear(user: String) {
                lock.lock(); map[user] = nil; lock.unlock()
            }
        }
        let tokenStore = MemoryTokenStore()
        tokenStore.save(ReaderStoredOAuthGrant(user: "42", clientID: "fixture", accessToken: "tok1",
                                               refreshToken: "ref1", expiresAt: Date().addingTimeInterval(3600)))
        let persistedWriter = ReaderWriter(identity: api, storage: db, tokenStore: tokenStore)
        let prepared = await persistedWriter.prepare()
        precondition(prepared)
        precondition(persistedWriter.transport?.user == "42" && persistedWriter.isPersistedGrant)
        persistedWriter.connect(nil)
        precondition(persistedWriter.transport == nil && tokenStore.load(user: "42") == nil)

        print("NX interaction, draft, read-back and OAuth regressions passed")
    }
}
