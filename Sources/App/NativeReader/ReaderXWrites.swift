import Foundation
import Combine

// The write transport only accepts a separate, user-authorized API grant.
enum ReaderWriteError: Error, Equatable {
    case authorization, account, rejected, limited, offline, unknown, invalid, storage

    var message: String {
        switch self {
        case .authorization: return "请先授权 X 写入，或在 X 中确认。"
        case .account: return "当前账号与授权账号不一致，已停止操作。"
        case .rejected: return "X 未接受本次操作，请检查内容和权限。"
        case .limited: return "X 暂时限制了操作，请稍后再试。"
        case .offline: return "当前没有网络，未提交。"
        case .unknown: return "结果待核对，请先重新读取，避免重复提交。"
        case .invalid: return "无效的目标或内容。"
        case .storage: return "本机保存失败，已暂停提交。"
        }
    }
}

enum ReaderReplyAudience: String, CaseIterable, Equatable, Sendable {
    case everyone = "所有人"
    case following = "我关注的人"
    case verified = "认证账号"
    case mentioned = "仅提及的人"

    var graphQLMode: String? {
        switch self {
        case .everyone: return nil
        case .following: return "Community"
        case .verified: return "Verified"
        case .mentioned: return "ByInvitation"
        }
    }
}

struct ReaderComposePayload: Equatable, Sendable {
    var text: String
    var replyTo: String? = nil
    var quoteID: String? = nil
    var mediaIDs: [String] = []
    var replyAudience: ReaderReplyAudience = .everyone
    var pollOptions: [String] = []
    var pollDurationMinutes: Int = 1440
}

enum ReaderMutation: Equatable, Sendable {
    case bookmark(String, Bool), like(String, Bool), repost(String, Bool), follow(String, Bool)
    case publish(text: String, replyTo: String?, quoteID: String? = nil)
    case publishRich(ReaderComposePayload)
    case deletePost(String)
    case votePoll(tweetID: String, cardURI: String, cardName: String, choice: Int)

    /// Accurate X/Twitter weighted character count:
    /// - URLs count as 23 regardless of length
    /// - CJK / full-width / emoji grapheme clusters count as 2
    /// - Standard ASCII & Latin characters count as 1
    static func weightedLength(of text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        let urlPattern = try? NSRegularExpression(pattern: #"https?://\S+"#, options: [.caseInsensitive])
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var urlRanges: [Range<String.Index>] = []
        if let matches = urlPattern?.matches(in: text, options: [], range: nsRange) {
            urlRanges = matches.compactMap { Range($0.range, in: text) }
        }
        var total = 0
        var cursor = text.startIndex
        func countSegment(_ sub: Substring) {
            for char in sub {
                let scalars = char.unicodeScalars
                let isEmoji = scalars.contains {
                    $0.properties.isEmojiPresentation || $0.value == 0xFE0F || $0.value == 0x200D
                }
                if isEmoji {
                    total += 2
                    continue
                }
                if let first = scalars.first, Self.isDoubleWeightScalar(first.value) {
                    total += 2
                } else {
                    total += 1
                }
            }
        }
        for range in urlRanges {
            if range.lowerBound > cursor {
                countSegment(text[cursor..<range.lowerBound])
            }
            total += 23
            cursor = range.upperBound
        }
        if cursor < text.endIndex {
            countSegment(text[cursor...])
        }
        return total
    }

    private static func isDoubleWeightScalar(_ v: UInt32) -> Bool {
        switch v {
        case 0x1100...0x11FF, 0x2E80...0x9FFF, 0xA960...0xA97F,
             0xAC00...0xD7FF, 0xF900...0xFAFF, 0xFE10...0xFE1F,
             0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
             0x20000...0x2FA1F:
            return true
        default:
            return false
        }
    }

    static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 19 && id.utf8.allSatisfy { (48...57).contains($0) }
    }

    var key: String {
        switch self {
        case .bookmark(let id, _): return "bookmark." + id
        case .like(let id, _): return "like." + id
        case .repost(let id, _): return "repost." + id
        case .follow(let id, _): return "follow." + id
        case .deletePost(let id): return "delete." + id
        case .votePoll(let id, _, _, _): return "poll." + id
        case .publish(_, let replyID, let quoteID):
            if let replyID { return "reply." + replyID }
            if let quoteID { return "quote." + quoteID }
            return "post"
        case .publishRich(let payload):
            if let replyID = payload.replyTo { return "reply." + replyID }
            if let quoteID = payload.quoteID { return "quote." + quoteID }
            return "post"
        }
    }

    var composeURL: URL? {
        let text: String
        let parent: String?
        let quoteID: String?
        switch self {
        case .publish(let t, let p, let q):
            text = t; parent = p; quoteID = q
        case .publishRich(let payload):
            text = payload.text; parent = payload.replyTo; quoteID = payload.quoteID
        default:
            return nil
        }
        var url = URLComponents(string: "https://x.com/intent/tweet")
        var items = [URLQueryItem(name: "text", value: text)]
        if let parent {
            guard Self.validID(parent) else { return nil }
            items.append(.init(name: "in_reply_to", value: parent))
        }
        if let quoteID {
            guard Self.validID(quoteID) else { return nil }
            items.append(.init(name: "url", value: "https://x.com/i/status/" + quoteID))
        }
        url?.queryItems = items
        let encoded = url?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        url?.percentEncodedQuery = encoded
        return url?.url
    }

    static func repostIntentURL(postID: String) -> URL? {
        guard validID(postID) else { return nil }
        return URL(string: "https://x.com/intent/retweet?tweet_id=" + postID)
    }

    func matchingPost(in posts: [ReaderPost], author: String, since: Date) -> String? {
        guard case .publish(let text, let parent, let quoteID) = self, !author.isEmpty else { return nil }
        // Server timestamps have whole-second precision.
        let earliest = Date(timeIntervalSince1970: since.timeIntervalSince1970.rounded(.down))
        let normalizedDraft = Self.normalizeTextForLinkComparison(text)
        let matches = Set(posts.filter { post in
            guard post.author.handle.lowercased() == author.lowercased(),
                  post.replyToID == parent,
                  (quoteID == nil || post.quotedID == quoteID),
                  post.publishedAt >= earliest else { return false }
            if post.text == text || (quoteID != nil && post.readingText == text) {
                return true
            }
            // X rewrites outbound links into https://t.co/... short links.
            if Self.normalizeTextForLinkComparison(post.text) == normalizedDraft ||
               Self.normalizeTextForLinkComparison(post.readingText) == normalizedDraft {
                return true
            }
            return false
        }.map(\.id))
        return matches.count == 1 ? matches.first : nil
    }

    private static func normalizeTextForLinkComparison(_ raw: String) -> String {
        guard raw.contains("http://") || raw.contains("https://") else { return raw }
        guard let regex = try? NSRegularExpression(pattern: #"https?://\S+"#, options: [.caseInsensitive]) else {
            return raw
        }
        let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        return regex.stringByReplacingMatches(in: raw, range: range, withTemplate: "<url>")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func request(user: String) throws -> URLRequest {
        guard Self.validID(user) else { throw ReaderWriteError.invalid }
        var path = "users/\(user)/"
        var body: [String: Any]?
        switch self {
        case .like(let id, let add), .bookmark(let id, let add), .repost(let id, let add), .follow(let id, let add):
            guard Self.validID(id) else { throw ReaderWriteError.invalid }
            let field: String
            switch self {
            case .like: path += "likes"; field = "tweet_id"
            case .bookmark: path += "bookmarks"; field = "tweet_id"
            case .repost: path += "retweets"; field = "tweet_id"
            default: path += "following"; field = "target_user_id"
            }
            if add { body = [field: id] } else { path += "/" + id }
        case .publish(let text, let parent, let quoteID):
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ReaderWriteError.invalid }
            path = "tweets"
            body = ["text": text]
            if let parent {
                guard Self.validID(parent) else { throw ReaderWriteError.invalid }
                body?["reply"] = ["in_reply_to_tweet_id": parent]
            }
            if let quoteID {
                guard Self.validID(quoteID) else { throw ReaderWriteError.invalid }
                body?["quote_tweet_id"] = quoteID
            }
        case .publishRich(let payload):
            let hasText = !payload.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard hasText || !payload.mediaIDs.isEmpty else { throw ReaderWriteError.invalid }
            path = "tweets"
            var map: [String: Any] = ["text": payload.text]
            if let parent = payload.replyTo {
                guard Self.validID(parent) else { throw ReaderWriteError.invalid }
                map["reply"] = ["in_reply_to_tweet_id": parent]
            }
            if let quoteID = payload.quoteID {
                guard Self.validID(quoteID) else { throw ReaderWriteError.invalid }
                map["quote_tweet_id"] = quoteID
            }
            if !payload.mediaIDs.isEmpty {
                map["media"] = ["media_ids": payload.mediaIDs]
            }
            if payload.pollOptions.count >= 2 {
                map["poll"] = [
                    "options": payload.pollOptions,
                    "duration_minutes": max(5, min(10_080, payload.pollDurationMinutes))
                ]
            }
            body = map
        case .deletePost(let id):
            guard Self.validID(id) else { throw ReaderWriteError.invalid }
            path = "tweets/" + id
            body = nil
        case .votePoll(let tweetID, let cardURI, _, let choice):
            guard Self.validID(tweetID), !cardURI.isEmpty, (1...4).contains(choice) else {
                throw ReaderWriteError.invalid
            }
            throw ReaderWriteError.authorization
        }
        guard let endpointURL = URL(string: "https://api.x.com/2/" + path) else {
            throw ReaderWriteError.invalid
        }
        var request = URLRequest(url: endpointURL, timeoutInterval: 20)
        request.httpMethod = body == nil ? "DELETE" : "POST"
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    func receipt(status: Int, data: Data) throws -> String? {
        switch status {
        case 401: throw ReaderWriteError.authorization
        case 429: throw ReaderWriteError.limited
        case 408: throw ReaderWriteError.unknown
        case 400..<500: throw ReaderWriteError.rejected
        case 200..<300: break
        default: throw ReaderWriteError.unknown
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["errors"] == nil, let object = root["data"] as? [String: Any] else {
            throw ReaderWriteError.unknown
        }
        switch self {
        case .publish, .publishRich:
            guard let id = object["id"] as? String, Self.validID(id) else { throw ReaderWriteError.unknown }
            return id
        case .deletePost:
            guard object["deleted"] as? Bool == true else { throw ReaderWriteError.unknown }
        case .votePoll:
            return nil
        case .like(_, let value): guard object["liked"] as? Bool == value else { throw ReaderWriteError.unknown }
        case .bookmark(_, let value): guard object["bookmarked"] as? Bool == value else { throw ReaderWriteError.unknown }
        case .repost(_, let value): guard object["retweeted"] as? Bool == value else { throw ReaderWriteError.unknown }
        case .follow(_, let value): guard object["following"] as? Bool == value else { throw ReaderWriteError.unknown }
        }
        return nil
    }
}

protocol ReaderViewer: Sendable {
    func viewerID() async throws -> String
}

protocol ReaderWriteTransport: Sendable {
    var user: String { get }
    func submit(_ action: ReaderMutation) async throws -> String?
}

protocol ReaderSessionWriteProviding: Sendable {
    func makeSessionWriteTransport(userID: String) -> (any ReaderWriteTransport)?
}

protocol ReaderMediaUploading: Sendable {
    func uploadMedia(data: Data, mimeType: String, isVideo: Bool, altText: String?) async throws -> String
}

struct ReaderOutbox: Codable {
    var drafts = [String: String]()
    // A crash or timeout must never turn a submitted draft into an automatic retry.
    var unresolved = [String: Date]()
    var acceptedIDs: [String: String]?
    var expectedFlags: [String: Bool]?

    mutating func finish(_ key: String, clearDraft: Bool = false) {
        unresolved[key] = nil
        expectedFlags?[key] = nil
        acceptedIDs?[key] = nil
        if clearDraft { drafts[key] = nil }
    }
}

@MainActor
final class ReaderWriter: ObservableObject {
    @Published private(set) var state = ReaderOutbox()
    @Published private(set) var viewer: String?
    @Published private(set) var busy = false
    @Published private(set) var transport: (any ReaderWriteTransport)?
    @Published var message: String?
    private let identity: any ReaderViewer
    private var storage: ReaderDatabase?
    let tokenStore: (any ReaderOAuthTokenStore)?
    private var generation = UUID()

    init(identity: any ReaderViewer, storage: ReaderDatabase? = nil,
         tokenStore: (any ReaderOAuthTokenStore)? = nil) {
        self.identity = identity
        self.storage = storage
        self.tokenStore = tokenStore
    }

    var isPersistedGrant: Bool { tokenStore != nil && transport is ReaderXGrant }
    var isSessionTransport: Bool { transport != nil && !(transport is ReaderXGrant) }
    var canUploadMedia: Bool { identity is any ReaderMediaUploading }

    func reset() {
        generation = UUID()
        transport = nil
        viewer = nil
        message = nil
        state = ReaderOutbox()
        busy = false
    }

    @discardableResult
    func prepare() async -> Bool {
        let session = generation
        do {
            let id = try await identity.viewerID()
            guard generation == session else { return false }
            guard ReaderMutation.validID(id), viewer == nil || viewer == id else {
                reset()
                message = ReaderWriteError.account.message
                return false
            }
            if viewer == nil {
                if storage == nil { storage = try ReaderDatabase.open() }
                state = try storage?.read(.outbox, account: id) ?? ReaderOutbox()
                viewer = id
                if transport == nil, let stored = tokenStore?.load(user: id), stored.user == id {
                    transport = ReaderXGrant(stored: stored, tokenStore: tokenStore)
                }
                if transport == nil,
                   let sessionProvider = identity as? any ReaderSessionWriteProviding,
                   let sessionTransport = sessionProvider.makeSessionWriteTransport(userID: id) {
                    transport = sessionTransport
                }
            }
            return true
        } catch {
            if generation == session {
                let storageFailure = error is ReaderDatabase.Failure || error is DecodingError
                if !storageFailure { reset() }
                message = (storageFailure ? ReaderWriteError.storage : .account).message
            }
            return false
        }
    }

    func connect(_ grant: (any ReaderWriteTransport)?) {
        guard !busy else { return }
        guard grant == nil || grant?.user == viewer else { message = ReaderWriteError.account.message; return }
        if grant == nil, let viewer {
            tokenStore?.clear(user: viewer)
        }
        transport = grant
        message = nil
    }

    @discardableResult
    private func persist(_ next: ReaderOutbox) -> Bool {
        guard let viewer, let storage else { return false }
        do {
            try storage.write(next, key: .outbox, account: viewer)
            state = next
            return true
        } catch {
            message = ReaderWriteError.storage.message
            return false
        }
    }

    private var draftPersistTask: Task<Void, Never>?
    private var hasPendingDraftWrite = false

    func flushDrafts() {
        draftPersistTask?.cancel()
        draftPersistTask = nil
        guard hasPendingDraftWrite else { return }
        hasPendingDraftWrite = false
        _ = persist(state)
    }

    func draftDebounced(_ text: String, key: String) {
        guard !busy, state.unresolved[key] == nil else { return }
        var next = state
        next.drafts[key] = text.isEmpty ? nil : text
        state = next
        hasPendingDraftWrite = true
        draftPersistTask?.cancel()
        let session = generation
        draftPersistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, self.generation == session else { return }
            self.flushDrafts()
        }
    }

    func draft(_ text: String, key: String) {
        guard !busy, state.unresolved[key] == nil else { return }
        draftPersistTask?.cancel()
        draftPersistTask = nil
        hasPendingDraftWrite = false
        var next = state
        next.drafts[key] = text.isEmpty ? nil : text
        persist(next)
    }

    @discardableResult
    func resolve(_ key: String, clearDraft: Bool) -> Bool {
        guard !busy, state.unresolved[key] != nil, clearDraft || state.acceptedIDs?[key] == nil else { return false }
        var next = state
        next.finish(key, clearDraft: clearDraft)
        guard persist(next) else { return false }
        message = nil
        return true
    }

    func confirmFlag(_ key: String, actual: Bool) -> Bool {
        guard state.unresolved[key] != nil else { return true }
        guard state.expectedFlags?[key] == actual else { return false }
        return resolve(key, clearDraft: false)
    }

    func beginConfirmation(_ key: String) -> Bool {
        guard !busy, state.unresolved[key] == nil, state.drafts[key]?.isEmpty == false else { return false }
        var next = state
        next.unresolved[key] = Date()
        return persist(next)
    }

    // A confirmed API response may precede a read replica. Keep toggle actions locked until read back.
    func submit(_ action: ReaderMutation) async -> String? {
        guard !busy, state.unresolved[action.key] == nil else { return nil }
        guard let transport else { message = ReaderWriteError.authorization.message; return nil }
        let session = generation
        busy = true
        defer { if generation == session { busy = false } }
        guard await prepare(), generation == session, transport.user == viewer else { return nil }
        if case .publish(let text, _, _) = action, state.drafts[action.key] != text { return nil }
        do { _ = try action.request(user: transport.user) }
        catch { message = ReaderWriteError.invalid.message; return nil }
        var next = state
        next.unresolved[action.key] = Date()
        switch action {
        case .bookmark(_, let flag), .like(_, let flag), .repost(_, let flag), .follow(_, let flag):
            if next.expectedFlags == nil { next.expectedFlags = [:] }
            next.expectedFlags?[action.key] = flag
        case .publish, .publishRich, .deletePost, .votePoll: break
        }
        guard persist(next) else { return nil }
        message = nil
        do {
            let id = try await transport.submit(action)
            guard generation == session else { return nil }
            switch action {
            case .publish, .publishRich:
                guard let id, ReaderMutation.validID(id) else { throw ReaderWriteError.unknown }
                if next.acceptedIDs == nil { next.acceptedIDs = [:] }
                next.acceptedIDs?[action.key] = id
                guard persist(next) else { return nil }
                message = "X 已接受，正在核对发布结果。"
                return id
            case .deletePost, .votePoll:
                next.finish(action.key)
                _ = persist(next)
                return id
            default:
                message = "X 已接受操作，正在核对最新状态。"
            }
        } catch {
            guard generation == session else { return nil }
            let failure = error as? ReaderWriteError ?? .unknown
            if failure == .authorization {
                if let viewer { tokenStore?.clear(user: viewer) }
                self.transport = nil
            }
            if failure != .unknown {
                next.finish(action.key)
                guard persist(next) else { return nil }
            }
            message = failure.message
        }
        return nil
    }

    func verifyPublication(_ action: ReaderMutation, in store: ReaderStore) async -> String? {
        let key = action.key
        guard !busy, case .publish(let text, let parent, _) = action,
              let since = state.unresolved[key], state.drafts[key] == text,
              await prepare(), let owner = viewer else { return nil }
        let session = generation
        let started = Date()
        let expected = state.acceptedIDs?[key]
        message = ReaderWriteError.unknown.message
        await store.browse(.profile(nil))
        guard generation == session, owner == viewer,
              let profile = store.sections[.profile(nil)], profile.failure == nil, !profile.loading,
              let updated = profile.updated, updated >= started,
              let author = profile.profile?.handle else { return nil }
        var candidates = profile.ids.compactMap(store.post)
        if let parent {
            await store.loadThread(parent)
            guard generation == session, let thread = store.threads[parent],
                  store.threadErrors[parent] == nil, let time = thread.checkedAt, time >= started else { return nil }
            candidates = thread.replies
        }
        guard let id = action.matchingPost(in: candidates, author: author, since: since),
              expected == nil || expected == id else {
            message = "未找到唯一匹配的内容。请查看 X 核对结果，草稿已保留。"
            return nil
        }
        let opened = Date()
        await store.loadThread(id)
        guard generation == session, owner == viewer, state.unresolved[key] == since,
              let detail = store.threads[id], store.threadErrors[id] == nil,
              let checked = detail.checkedAt, checked >= opened,
              action.matchingPost(in: [detail.post], author: author, since: since) == id,
              resolve(key, clearDraft: true) else { return nil }
        message = "已在 X 核对发布结果。"
        return id
    }

    /// Direct non-blocking write path used by per-post optimistic interactions (like, repost,
    /// bookmark, poll vote, delete, follow, rich publish) so multiple posts can be acted on rapidly.
    func submitDirect(_ action: ReaderMutation) async throws -> String? {
        if transport == nil {
            _ = await prepare()
        }
        guard let activeTransport = transport else {
            throw ReaderWriteError.authorization
        }
        return try await activeTransport.submit(action)
    }

    func uploadMedia(data: Data, mimeType: String, isVideo: Bool, altText: String?) async throws -> String {
        guard let uploader = identity as? any ReaderMediaUploading else {
            throw ReaderWriteError.authorization
        }
        return try await uploader.uploadMedia(data: data, mimeType: mimeType, isVideo: isVideo, altText: altText)
    }
}
