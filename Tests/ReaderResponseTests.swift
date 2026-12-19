import Foundation

/// Data contract test only. No HTTP client, authorization, web view or external account.
private struct ReaderResponseFixture: ReaderSource {
    struct Response: Sendable {
        let status: Int
        let body: String

        func decode<Value: Decodable>(_ type: Value.Type) throws -> Value {
            switch status {
            case 200: break
            case 401, 403: throw ReaderFailure.forbidden
            case 429: throw ReaderFailure.limited
            default: throw ReaderFailure.unavailable
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .custom { decoder in
                let text = try decoder.singleValueContainer().decode(String.self)
                let fractional = ISO8601DateFormatter()
                fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                guard let date = fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text) else {
                    throw ReaderFailure.malformed
                }
                return date
            }
            return try decoder.decode(type, from: Data(body.utf8))
        }
    }

    private struct User: Decodable {
        let id, name, username: String
    }

    private struct Post: Decodable {
        struct Link: Decodable { let type, id: String }
        struct Note: Decodable { let text: String }
        let id, text, author_id: String
        let created_at: Date
        let referenced_tweets: [Link]?
        let note_tweet: Note?

        func normalized(_ users: [String: User]) throws -> ReaderPost {
            guard !id.isEmpty, let user = users[author_id] else { throw ReaderFailure.malformed }
            return ReaderPost(id: id, author: .init(name: user.name, handle: user.username),
                              publishedAt: created_at, text: note_tweet?.text ?? text,
                              quotedID: referenced_tweets?.first { $0.type == "quoted" }?.id)
        }
    }

    private struct Includes: Decodable {
        let users: [User]?
        let tweets: [Post]?
    }

    private struct Meta: Decodable {
        let next_token: String?
        let result_count: Int?
    }

    private struct Envelope<T: Decodable>: Decodable {
        let data: T?
        let includes: Includes?
        let meta: Meta?
        let errors: [Problem]?
        struct Problem: Decodable { let title: String? }

        var users: [String: User] {
            Dictionary((includes?.users ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }

        // Optional expansions may be absent even on a successful response.
        var references: [ReaderPost] {
            let index = users
            return (includes?.tweets ?? []).compactMap { try? $0.normalized(index) }
        }
    }

    let first: Response
    var older: [String: Response] = [:]
    var details: [String: Response] = [:]

    func following(account: String, request: ReaderRequest) async throws -> ReaderPage {
        let response: Response
        switch request {
        case .initial: response = first
        case .older(let cursor):
            guard let next = older[cursor] else { throw ReaderFailure.invalidCursor }
            response = next
        case .newer: throw ReaderFailure.unavailable
        }
        let result = try response.decode(Envelope<[Post]>.self)
        guard let data = result.data, !data.isEmpty else {
            guard result.meta?.result_count == 0, result.errors?.isEmpty != false,
                  result.meta?.next_token == nil else { throw ReaderFailure.malformed }
            return ReaderPage(entries: [], posts: [], next: nil)
        }
        let users = result.users
        let posts = try data.map { try $0.normalized(users) }
        return ReaderPage(entries: posts.map { ReaderEntry(id: $0.id, postID: $0.id) },
                          posts: result.references + posts, next: result.meta?.next_token)
    }

    func thread(account: String, postID: String) async throws -> ReaderThread {
        guard let response = details[postID] else { throw ReaderFailure.unavailable }
        let result = try response.decode(Envelope<Post>.self)
        guard let item = result.data, item.id == postID else { throw ReaderFailure.malformed }
        return ReaderThread(post: try item.normalized(result.users), references: result.references)
    }
}

@MainActor
enum ReaderResponseTests {
    static func run() async throws {
        typealias Response = ReaderResponseFixture.Response
        let user = #"{"id":"1","name":"Example","username":"sample"}"#
        let post = #"{"id":"103","author_id":"1","text":"short","note_tweet":{"text":"complete"},"created_at":"2026-09-10T10:00:00.000Z","referenced_tweets":[{"type":"quoted","id":"91"}]}"#
        let quote = #"{"id":"91","author_id":"1","text":"quote","created_at":"2026-09-01T10:00:00Z"}"#
        let includes = #"{"users":[\#(user)],"tweets":[\#(quote)]}"#
        let first = Response(status: 200, body: #"{"data":[\#(post)],"includes":\#(includes),"meta":{"next_token":"A+/"}}"#)
        let second = Response(status: 200, body: #"{"data":[{"id":"102","author_id":"1","created_at":"2026-09-09T10:00:00Z","text":"middle"}],"includes":{"users":[\#(user)]},"meta":{"next_token":"B"}}"#)
        let third = Response(status: 200, body: #"{"data":[\#(quote)],"includes":{"users":[\#(user)]}}"#)
        let detail = Response(status: 200, body: #"{"data":\#(post),"includes":\#(includes)}"#)
        let source = ReaderResponseFixture(first: first, older: ["A+/": second, "B": third], details: ["103": detail])
        let store = ReaderStore(source: source, account: "test")
        await store.start()
        precondition(store.timeline.posts["103"]?.text == "complete")
        precondition(store.timeline.posts["91"]?.author.handle == "sample")
        await store.more()
        await store.more()
        precondition(store.timeline.entries.map(\.id) == ["103", "102", "91"] && store.timeline.next == nil)
        await store.loadThread("103")
        precondition(store.threads["103"]?.references.first?.id == "91")
        precondition(store.threads["103"]?.replies.isEmpty == true)

        let empty = Response(status: 200, body: #"{"meta":{"result_count":0}}"#)
        let emptyStore = ReaderStore(source: ReaderResponseFixture(first: empty), account: "test")
        await emptyStore.start()
        precondition(emptyStore.timeline.hasLoaded && emptyStore.timeline.entries.isEmpty)
        let partial = Response(status: 200, body: #"{"data":[\#(post)],"includes":{"users":[\#(user)]},"errors":[{"title":"missing quote"}]}"#)
        let page = try await ReaderResponseFixture(first: partial).following(account: "test", request: .initial)
        precondition(page.posts.count == 1 && page.posts.first?.quotedID == "91")
        let failures: [(Response, ReaderFailure)] = [
            (.init(status: 401, body: ""), .forbidden), (.init(status: 403, body: ""), .forbidden),
            (.init(status: 429, body: ""), .limited), (.init(status: 503, body: ""), .unavailable),
            (.init(status: 200, body: "<html>"), .malformed),
            (.init(status: 200, body: #"{"errors":[{"title":"failed"}]}"#), .malformed),
            (.init(status: 200, body: #"{"data":[\#(post)]}"#), .malformed)
        ]
        for (response, failure) in failures {
            let test = ReaderStore(source: ReaderResponseFixture(first: first, older: ["A+/": response]), account: "test")
            await test.start()
            await test.more()
            precondition(test.timeline.failure == failure && test.timeline.entries.map(\.id) == ["103"])
        }

        let date = "Sun Oct 31 23:37:48 +0000 2021"
        let author = #"{"name":"Sample","screen_name":"test"}"#
        let archive = #"Grailbird.data.tweets_2021_10 = [{"id_str":"10","created_at":"\#(date)","user":\#(author),"full_text":"body"}];"#
        let parsed = try ReaderArchiveProbe(data: Data(archive.utf8), account: "A")
        let thread = try await parsed.thread(account: "A", postID: "10")
        precondition(thread.post.text == "body")
        do {
            _ = try await parsed.thread(account: "B", postID: "10")
            preconditionFailure()
        } catch ReaderFailure.forbidden {}
        do {
            _ = try ReaderArchiveProbe(data: Data((archive + " extra").utf8), account: "A")
            preconditionFailure()
        } catch is DecodingError {}
        print("NX archive and synthetic X v2 response tests passed")
    }
}
