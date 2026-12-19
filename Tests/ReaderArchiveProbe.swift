import Foundation

/// Test-only compatibility check against an author-published, historical Twitter export.
/// The network is used once for the file. Pagination and conversations are local.
struct ReaderArchiveProbe: ReaderSource {
    private struct Author: Decodable {
        let name: String
        let screen_name: String
    }

    private final class Item: Decodable {
        let id_str: String
        let user: Author
        let created_at: String
        let full_text: String?
        let text: String?
        let in_reply_to_status_id_str: String?
        let quoted_status: Item?

        func post(_ formatter: DateFormatter) throws -> ReaderPost {
            guard !id_str.isEmpty, let date = formatter.date(from: created_at),
                  let body = full_text ?? text, !body.isEmpty else { throw ReaderFailure.malformed }
            return ReaderPost(id: id_str, author: .init(name: user.name, handle: user.screen_name),
                              publishedAt: date, text: body)
        }
    }

    private let order: [String]
    private let posts: [String: ReaderPost]
    private let parents: [String: String]
    private let children: [String: [String]]
    private let pageSize: Int
    let account: String

    init(data: Data, account: String, pageSize: Int = 16) throws {
        guard pageSize > 0, data.count <= 2_097_152, let string = String(data: data, encoding: .utf8) else {
            throw ReaderFailure.malformed
        }
        // Accept an array or a single known archive assignment. Never execute JavaScript.
        var json = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if let prefix = json.range(of: #"^Grailbird\.data\.tweets_[0-9]{4}_[0-9]{2}\s*=\s*"#,
                                   options: .regularExpression) {
            json.removeSubrange(prefix)
            if json.last == ";" { json.removeLast() }
        }
        let bytes = Data(json.utf8)
        let items = try JSONDecoder().decode([Item].self, from: bytes)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE MMM dd HH:mm:ss Z yyyy"
        var index = [String: ReaderPost]()
        var links = [String: String]()
        var replies = [String: [String]]()
        var ids = Set<String>()
        for item in items {
            guard ids.insert(item.id_str).inserted else { throw ReaderFailure.malformed }
            var post = try item.post(formatter)
            if let quote = try item.quoted_status?.post(formatter) {
                post.quotedID = quote.id
                if index[quote.id] == nil { index[quote.id] = quote }
            }
            if let parent = item.in_reply_to_status_id_str {
                links[post.id] = parent
                replies[parent, default: []].append(post.id)
            }
            index[post.id] = post
        }
        for (parent, ids) in replies { index[parent]?.replyCount = ids.count }
        order = items.compactMap { index[$0.id_str] }.sorted { $0.publishedAt > $1.publishedAt }.map(\.id)
        posts = index
        parents = links
        children = replies
        self.pageSize = pageSize
        self.account = account
    }

    func following(account: String, request: ReaderRequest) async throws -> ReaderPage {
        guard self.account == account else { throw ReaderFailure.forbidden }
        let start: Int
        switch request {
        case .initial: start = 0
        case .newer: return ReaderPage(entries: [], posts: [], next: nil)
        case .older(let cursor):
            guard let offset = order.firstIndex(of: cursor) else { throw ReaderFailure.invalidCursor }
            start = offset
        }
        let end = min(order.count, start + pageSize)
        let entries = order[start..<end].map { ReaderEntry(id: $0, postID: $0) }
        let batch = entries.compactMap { posts[$0.postID] }
        let quotes = batch.compactMap { $0.quotedID.flatMap { posts[$0] } }
        return ReaderPage(entries: entries, posts: batch + quotes, next: end < order.count ? order[end] : nil)
    }

    func thread(account: String, postID: String) async throws -> ReaderThread {
        guard self.account == account else { throw ReaderFailure.forbidden }
        guard let post = posts[postID] else { throw ReaderFailure.unavailable }
        var visited: Set<String> = [postID]
        var ancestors = [ReaderPost]()
        var parent = parents[postID]
        while let id = parent, let item = posts[id] {
            guard visited.insert(id).inserted else { throw ReaderFailure.malformed }
            ancestors.append(item)
            parent = parents[id]
        }
        let replies = (children[postID] ?? []).compactMap { posts[$0] }
        let references = (ancestors + [post] + replies).compactMap { $0.quotedID.flatMap { posts[$0] } }
        return ReaderThread(post: post, ancestors: ancestors.reversed(), replies: replies, references: references)
    }
}
