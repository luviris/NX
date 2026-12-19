import Foundation

/// Opt in explicitly. Does not contact a logged-in service, store posts, or execute archive code.
@main
struct ReaderLiveCheck {
    static func get(_ address: String) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        guard let url = URL(string: address) else { throw ReaderFailure.malformed }
        let (bytes, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw ReaderFailure.unavailable
        }
        return bytes
    }

    @MainActor static func main() async {
        guard CommandLine.arguments.dropFirst() == ["--public-archive"] else {
            print("Pass --public-archive for the two public GETs. No account or credentials required.")
            return
        }
        do {
            let data = try await get("https://raw.githubusercontent.com/debbiediscovers/twitter/master/data/js/tweets/2021_10.js")
            let source = try ReaderArchiveProbe(data: data, account: "public-archive")
            let store = ReaderStore(source: source, account: source.account)
            await store.start()
            var sizes = [store.timeline.entries.count]
            for _ in 0..<2 {
                guard store.timeline.next != nil else { throw ReaderFailure.invalidCursor }
                let previous = store.timeline.entries.count
                await store.more()
                sizes.append(store.timeline.entries.count - previous)
            }
            let ids = store.timeline.entries.map(\.postID)
            guard sizes.allSatisfy({ $0 > 0 }), Set(ids).count == ids.count, store.timeline.failure == nil,
                  store.timeline.next == nil else { throw ReaderFailure.malformed }
            var quoteCount = 0, replyEdges = 0, withAncestors = 0
            for id in ids {
                await store.loadThread(id)
                guard let thread = store.threads[id], thread.post.id == id,
                      store.timeline.posts[id] == thread.post else { throw ReaderFailure.malformed }
                if let quoted = thread.post.quotedID {
                    guard store.timeline.posts[quoted] != nil else { throw ReaderFailure.malformed }
                    quoteCount += 1
                }
                if !thread.ancestors.isEmpty { withAncestors += 1 }
                replyEdges += thread.replies.count
            }
            guard quoteCount > 0, replyEdges > 0, withAncestors > 0 else { throw ReaderFailure.malformed }
            print("Archive HTTP 200, one file, local page sizes \(sizes), distinct entries \(ids.count)")
            print("Local details \(store.threads.count), quotes \(quoteCount), replies to available posts \(withAncestors), reply edges \(replyEdges)")
        } catch {
            print("Archive test failed:", error)
            exit(1)
        }
        do {
            let data = try await get("https://publish.x.com/oembed?url=https%3A%2F%2Fx.com%2FInterior%2Fstatus%2F463440424141459456&omit_script=true")
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let html = object?["html"] as? String, !html.isEmpty else { throw ReaderFailure.malformed }
            print("oEmbed HTTP 200, HTML present, structured post list:", object?["data"] is [Any])
        } catch {
            print("oEmbed check failed:", error)
            exit(1)
        }
    }
}
