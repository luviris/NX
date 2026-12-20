import Foundation
import Combine
import NaturalLanguage

// Feed identity and post identity differ when two people share the same post.
struct ReaderEntry: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let postID: String
    var sharedBy: String? = nil
}

/// Decoupled playback quality preference passed into NativeReader from AppSettingsStore.
enum ReaderVideoQuality: Equatable, Sendable {
    case hlsUncapped
    case hlsBalanced
    case hlsDataSaver
    case mp4Direct

    /// Peak bitrate ceiling (bps) applied to adaptive HLS items (0 = uncapped).
    var hlsPeakBitRate: Double {
        switch self {
        case .hlsUncapped: return 0
        case .hlsBalanced: return 6_000_000
        case .hlsDataSaver: return 1_500_000
        case .mp4Direct: return 0
        }
    }

    var prefersMP4: Bool {
        self == .mp4Direct
    }
}

struct ReaderPost: Codable, Equatable, Sendable, Identifiable {
    struct Author: Codable, Equatable, Sendable {
        enum VerificationBadge: String, Codable, Equatable, Sendable {
            case blue, gold, gray
        }

        let name: String
        let handle: String
        var avatarURL: URL?
        var verified: VerificationBadge? = nil
        var isProtected: Bool = false
        var userID: String? = nil
    }

    struct Media: Codable, Equatable, Sendable {
        struct Variant: Codable, Equatable, Sendable {
            let url: URL
            let bitrate: Int?
            let adaptive: Bool

            var shortEdge: Int? {
                guard !adaptive else { return nil }
                for part in url.pathComponents {
                    let pair = part.split(separator: "x", omittingEmptySubsequences: false)
                    if pair.count == 2, let w = Int(pair[0]), let h = Int(pair[1]),
                       (16...16384).contains(w), (16...16384).contains(h) {
                        return min(w, h)
                    }
                }
                return nil
            }

            var label: String {
                if adaptive { return "自适应" }
                var parts = [String]()
                for part in url.pathComponents {
                    let pair = part.split(separator: "x", omittingEmptySubsequences: false)
                    if pair.count == 2, let w = Int(pair[0]), let h = Int(pair[1]),
                       (1...16384).contains(w), (1...16384).contains(h) {
                        parts.append("\(w)×\(h)")
                        break
                    }
                }
                if let bitrate { parts.append("\(max(1, bitrate / 1000)) kbps") }
                return parts.isEmpty ? "MP4" : parts.joined(separator: " · ")
            }

            func menuLabel(liveResolution: String?) -> String {
                guard adaptive else { return label }
                if let liveResolution, !liveResolution.isEmpty {
                    return "自适应（\(liveResolution)）"
                }
                return "自适应"
            }

            func pillLabel(liveResolution: String?) -> String {
                if adaptive {
                    if let liveResolution, !liveResolution.isEmpty {
                        return "自适应（\(liveResolution)）"
                    }
                    return "自适应"
                }
                return bitrate.map { "\(max(1, $0 / 1000)) kbps" } ?? "画质"
            }
        }

        let artwork: String
        let description: String
        var movie: String? = nil
        var aspectRatio: Double?
        var duration: Int?
        var mediaID: String?
        var variants: [Variant] = []
        var isAnimatedGIF: Bool = false
        var sensitiveWarning: String? = nil

        var mp4Variants: [Variant] {
            variants.filter { !$0.adaptive && $0.url.scheme?.lowercased() == "https" }
        }

        func preferredPlaybackURL(preferMP4: Bool = false) -> URL? {
            if preferMP4, let mp4 = variants.first(where: { !$0.adaptive }) {
                return mp4.url
            }
            if !preferMP4, let hls = variants.first(where: { $0.adaptive }) {
                return hls.url
            }
            if let first = variants.first { return first.url }
            guard let movie else { return nil }
            return Self.secureURL(movie) ?? Bundle.main.url(forResource: movie, withExtension: "mp4")
        }

        var movieURL: URL? {
            preferredPlaybackURL(preferMP4: false)
        }

        static func secureURL(_ value: String) -> URL? {
            guard let url = URL(string: value), url.scheme?.lowercased() == "https",
                  url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
            return url
        }

        /// Upgrade X media photo URLs to `name=orig` while preserving format and rejecting unsafe hosts.
        static func originalImageURL(from url: URL) -> URL {
            guard url.scheme?.lowercased() == "https",
                  url.host?.lowercased() == "pbs.twimg.com",
                  url.user == nil, url.password == nil, url.port == nil,
                  url.path.hasPrefix("/media/"),
                  var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                return url
            }
            if let colon = components.path.lastIndex(of: ":"),
               let slash = components.path.lastIndex(of: "/"), colon > slash {
                components.path = String(components.path[..<colon])
            }
            var items = components.queryItems ?? []
            if let idx = items.firstIndex(where: { $0.name == "name" }) {
                items[idx] = URLQueryItem(name: "name", value: "orig")
            } else {
                items.append(URLQueryItem(name: "name", value: "orig"))
            }
            components.queryItems = items
            return components.url ?? url
        }

        var previewRatio: Double {
            let ratio = aspectRatio ?? 1.75
            if movie != nil && ratio < 0.85 { return 1.12 }
            return min(2.1, max(0.85, ratio))
        }
    }

    struct LinkCard: Codable, Equatable, Sendable {
        let url: URL
        let title: String
        let description: String?
        let domain: String
        let imageURL: URL?
        let largeImage: Bool
        var isVideoCard: Bool = false

        init(
            url: URL,
            title: String,
            description: String?,
            domain: String,
            imageURL: URL?,
            largeImage: Bool,
            isVideoCard: Bool = false
        ) {
            self.url = url
            self.title = title
            self.description = description
            self.domain = domain
            self.imageURL = imageURL
            self.largeImage = largeImage
            self.isVideoCard = isVideoCard
        }

        private enum CodingKeys: String, CodingKey {
            case url, title, description, domain, imageURL, largeImage, isVideoCard
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            url = try c.decode(URL.self, forKey: .url)
            title = try c.decode(String.self, forKey: .title)
            description = try c.decodeIfPresent(String.self, forKey: .description)
            domain = try c.decodeIfPresent(String.self, forKey: .domain) ?? url.host ?? url.absoluteString
            imageURL = try c.decodeIfPresent(URL.self, forKey: .imageURL)
            largeImage = try c.decodeIfPresent(Bool.self, forKey: .largeImage) ?? false
            isVideoCard = try c.decodeIfPresent(Bool.self, forKey: .isVideoCard) ?? false
        }
    }

    struct Poll: Codable, Equatable, Sendable {
        struct Choice: Codable, Equatable, Sendable, Identifiable {
            let id: Int
            let label: String
            let count: Int
        }

        let choices: [Choice]
        let isFinal: Bool
        let endsAt: Date?
        let selectedChoice: Int?
        var cardURI: String? = nil
        var cardName: String? = nil

        var totalVotes: Int {
            choices.reduce(0) { sum, choice in
                let value = max(0, choice.count)
                let (next, overflow) = sum.addingReportingOverflow(value)
                return overflow ? Int.max : next
            }
        }

        var winningChoiceID: Int? {
            guard totalVotes > 0 else { return nil }
            let maxCount = choices.map(\.count).max() ?? 0
            guard maxCount > 0 else { return nil }
            return choices.first(where: { $0.count == maxCount })?.id
        }
    }

    struct CommunityNote: Codable, Equatable, Sendable {
        let title: String
        let body: String
    }

    struct Article: Codable, Equatable, Sendable {
        let title: String
        let preview: String?
        let coverURL: URL?
        let url: URL?
    }

    let id: String
    let author: Author
    let publishedAt: Date
    let text: String
    var media: [Media] = []
    var quotedID: String? = nil
    var replyCount: Int?
    var replyToID: String?
    var liked: Bool?
    var bookmarked: Bool?
    var likeCount: Int?
    var repostCount: Int?
    var reposted: Bool?
    // Keep the original text intact for search and publication verification.
    var displayText: String?
    var links: [URL] = []
    var hasUnloadedMedia = false
    var isLongForm = false
    var linkCard: LinkCard? = nil
    var poll: Poll? = nil
    var communityNote: CommunityNote? = nil
    var article: Article? = nil
    var isPinned: Bool = false
    var languageCode: String? = nil

    var readingText: String { displayText ?? text }
    // Sources use Unix epoch when no publishing time is supplied.
    var displayDate: Date? { publishedAt.timeIntervalSince1970 > 0 ? publishedAt : nil }
    var permalink: URL? {
        guard ReaderMutation.validID(id) else { return nil }
        return URL(string: "https://x.com/i/status/" + id)
    }
    /// Status URL including the author handle when available so saved filenames resolve to `NX_<handle>_<tweetID>.mp4`.
    var statusPermalink: URL? {
        guard ReaderMutation.validID(id) else { return nil }
        let handle = author.handle.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
        if !handle.isEmpty && handle.lowercased() != "i" && handle.lowercased() != "web" {
            return URL(string: "https://x.com/\(handle)/status/\(id)")
        }
        return permalink
    }

    // A search hit may have newer counters but omit the full text, quote, media or viewer state.
    // Prefer an explicit zero or false over a previous value. Only fill gaps for this same post.
    fileprivate func fillingSearchGaps(from previous: ReaderPost) -> ReaderPost {
        let usePreviousText = text.isEmpty || (previous.isLongForm && !isLongForm)
        let usePreviousDisplay = usePreviousText || (text == previous.text &&
            (links.count < previous.links.count || (displayText == nil && previous.displayText != nil)))
        var byline = author
        if byline.avatarURL == nil, byline.handle.lowercased() == previous.author.handle.lowercased() {
            byline.avatarURL = previous.author.avatarURL
        }
        if byline.verified == nil { byline.verified = previous.author.verified }
        if !byline.isProtected { byline.isProtected = previous.author.isProtected }
        if byline.userID == nil { byline.userID = previous.author.userID }
        let attachments = media.isEmpty ? previous.media : media
        return ReaderPost(id: id, author: byline, publishedAt: displayDate ?? previous.publishedAt,
            text: usePreviousText ? previous.text : text, media: attachments,
            quotedID: quotedID ?? previous.quotedID, replyCount: replyCount ?? previous.replyCount,
            replyToID: replyToID ?? previous.replyToID, liked: liked ?? previous.liked,
            bookmarked: bookmarked ?? previous.bookmarked, likeCount: likeCount ?? previous.likeCount,
            repostCount: repostCount ?? previous.repostCount, reposted: reposted ?? previous.reposted,
            displayText: usePreviousDisplay ? previous.displayText : displayText,
            links: usePreviousDisplay ? previous.links : links,
            hasUnloadedMedia: attachments.isEmpty && (hasUnloadedMedia || previous.hasUnloadedMedia),
            isLongForm: isLongForm || previous.isLongForm,
            linkCard: linkCard ?? previous.linkCard,
            poll: poll ?? previous.poll,
            communityNote: communityNote ?? previous.communityNote,
            article: article ?? previous.article,
            isPinned: isPinned || previous.isPinned,
            languageCode: languageCode ?? previous.languageCode)
    }

    static func shortCount(_ value: Int) -> String {
        guard value > 0 else { return "" }
        guard value >= 10_000 else { return String(value) }
        let unit = value >= 100_000_000 ? 100_000_000 : 10_000
        let tenths = value % unit / (unit / 10)
        let fraction = tenths == 0 || value / unit >= 100 ? "" : ".\(tenths)"
        return "\(value / unit)" + fraction + (unit == 10_000 ? "万" : "亿")
    }
}

struct ReaderPage: Sendable {
    let entries: [ReaderEntry]
    // Includes referenced posts, so a quote can open without another page load.
    let posts: [ReaderPost]
    let next: String?
    var top: String? = nil
}

struct ReaderThreadPage: Sendable {
    var posts: [ReaderPost] = []
    var references: [ReaderPost] = []
    var next: String? = nil
}

struct ReaderThread: Sendable {
    struct ReplyRow: Identifiable, Equatable, Sendable {
        let id: String
        let parentHandle: String?
        let depth: Int
    }

    enum ReplyFilter: String, CaseIterable, Hashable, Sendable {
        case all = "全部", author = "只看楼主"
    }

    let post: ReaderPost
    var ancestors: [ReaderPost] = []
    var replies: [ReaderPost] = []
    var otherPosts: [ReaderPost] = []
    var references: [ReaderPost] = []
    var next: String? = nil
    private var consumed = Set<String>()
    var checkedAt: Date?
    var freshReplies = 0
    var newlyVisibleReplies = 0

    init(post: ReaderPost, ancestors: [ReaderPost] = [], replies: [ReaderPost] = [],
         otherPosts: [ReaderPost] = [], references: [ReaderPost] = [], next: String? = nil,
         checkedAt: Date? = nil, freshReplies: Int = 0, newlyVisibleReplies: Int = 0) {
        self.post = post
        self.ancestors = ancestors
        self.replies = replies
        self.otherPosts = otherPosts
        self.references = references
        self.next = next
        self.checkedAt = checkedAt
        self.freshReplies = freshReplies
        self.newlyVisibleReplies = newlyVisibleReplies
    }

    func isAuthor(_ candidate: ReaderPost) -> Bool {
        candidate.author.handle.caseInsensitiveCompare(post.author.handle) == .orderedSame
    }

    var authorReplyCount: Int {
        replies.reduce(into: 0) { count, reply in
            if isAuthor(reply) { count += 1 }
        }
    }

    func filteredReplyRows(_ filter: ReplyFilter) -> [ReplyRow] {
        let rows = replyRows
        guard filter == .author else { return rows }
        let byID = Dictionary(replies.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let authorIDs = Set(replies.filter(isAuthor).map(\.id))
        var displayedDepth = [String: Int]()
        return rows.compactMap { row in
            guard let reply = byID[row.id], authorIDs.contains(reply.id) else { return nil }
            let depth = reply.replyToID.flatMap { displayedDepth[$0] }.map { min($0 + 1, 2) } ?? 0
            displayedDepth[row.id] = depth
            return ReplyRow(id: row.id, parentHandle: row.parentHandle, depth: depth)
        }
    }

    // Preserve the service's order among siblings, even if a child arrived before its parent.
    // Walk iteratively so long chains, cycles and missing parents never drop or repeat a row.
    var replyRows: [ReplyRow] {
        let ids = Set(replies.map(\.id))
        var children = [String: [ReaderPost]]()
        var roots = [ReaderPost]()
        for reply in replies {
            if let parent = reply.replyToID, parent != reply.id, ids.contains(parent) {
                children[parent, default: []].append(reply)
            } else {
                roots.append(reply)
            }
        }
        var rows = [ReplyRow]()
        var seen = Set([post.id] + ancestors.map(\.id))
        var pending = [(ReaderPost, String?, Int)]()
        for root in roots + replies where !seen.contains(root.id) {
            pending.append((root, nil, 0))
            while let (reply, handle, depth) = pending.popLast() {
                guard seen.insert(reply.id).inserted else { continue }
                rows.append(ReplyRow(id: reply.id, parentHandle: handle, depth: depth))
                for child in (children[reply.id] ?? []).reversed() {
                    pending.append((child, reply.author.handle, depth + 1))
                }
            }
        }
        return rows
    }

    mutating func compare(with previous: ReaderThread?, now: Date = Date()) {
        var seen: Set = [post.id]
        ancestors = ancestors.filter { seen.insert($0.id).inserted }
        replies = replies.filter { seen.insert($0.id).inserted }
        otherPosts = otherPosts.filter { seen.insert($0.id).inserted }
        checkedAt = now
        guard let previous, let baseline = previous.checkedAt else { return }
        let known = Set(previous.replies.map(\.id))
        let added = replies.filter { !known.contains($0.id) }
        newlyVisibleReplies = added.count
        freshReplies = added.filter {
            $0.replyToID == post.id && $0.publishedAt > baseline && $0.publishedAt <= now
        }.count
    }

    mutating func append(_ page: ReaderThreadPage, cursor: String) throws -> [ReaderPost] {
        let chain = Set([post.id] + ancestors.map(\.id))
        var existingIDs = chain
        var combined = [ReaderPost]()
        for item in replies + otherPosts where existingIDs.insert(item.id).inserted {
            combined.append(item)
        }
        var fresh = [ReaderPost]()
        for item in page.posts where existingIDs.insert(item.id).inserted {
            combined.append(item)
            fresh.append(item)
        }
        var nextCursor = page.next
        if nextCursor == cursor && fresh.isEmpty {
            nextCursor = nil
        }
        if let nextCursor, nextCursor.isEmpty || nextCursor == cursor || consumed.contains(nextCursor) {
            throw ReaderFailure.invalidCursor
        }
        var children = [String: [String]]()
        for item in combined {
            if let parent = item.replyToID { children[parent, default: []].append(item.id) }
        }
        var descendants = Set<String>()
        var pending = children[post.id] ?? []
        while let id = pending.popLast() {
            if descendants.insert(id).inserted { pending += children[id] ?? [] }
        }
        replies = combined.filter { descendants.contains($0.id) }
        otherPosts = combined.filter { !descendants.contains($0.id) }
        var seenRefs = Set(references.map(\.id))
        for ref in page.references where seenRefs.insert(ref.id).inserted {
            references.append(ref)
        }
        consumed.insert(cursor)
        next = nextCursor
        return page.references + page.posts
    }
}

enum ReaderSearchOrder: String, Sendable {
    case latest = "Latest", top = "Top"
}

enum ReaderProfileTab: String, CaseIterable, Hashable, Sendable {
    case posts, replies, media, likes

    var title: String {
        switch self {
        case .posts: return nxL("帖子")
        case .replies: return nxL("回复")
        case .media: return nxL("媒体")
        case .likes: return nxL("喜欢")
        }
    }
}

enum ReaderReplySort: String, CaseIterable, Hashable, Sendable {
    case relevance = "Relevance"
    case recency = "Recency"
    case likes = "Likes"

    var label: String {
        switch self {
        case .relevance: return nxL("相关")
        case .recency: return nxL("最新")
        case .likes: return nxL("热门")
        }
    }
}

struct ReaderListSummary: Codable, Equatable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    var description: String? = nil
    var memberCount: Int = 0
    var isPrivate: Bool = false
}

struct ReaderTrend: Codable, Equatable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let query: String
    var category: String? = nil
    var tweetCountText: String? = nil
}

struct ReaderActionFeedback: Identifiable, Equatable, Sendable {
    let id = UUID()
    let message: String
    let isError: Bool
}

struct ReaderAutoTranslateConfig: Equatable, Sendable {
    var enabled: Bool = false
    var targetLanguage: String = "简体中文"
    var sourceLanguageFilter: String = ""
    var dailyQuota: Int = 60
}

enum ReaderLanguageDetector {
    /// Returns ISO-639 base language code (e.g. "zh", "en", "ja", "ko") detected locally via NLLanguageRecognizer.
    static func detectLanguage(of text: String) -> String? {
        let cleaned = stripNonLinguisticTokens(text)
        guard cleaned.count >= 4 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(cleaned)
        guard let dominant = recognizer.dominantLanguage, dominant != .undetermined else { return nil }
        let raw = dominant.rawValue.lowercased()
        if raw.hasPrefix("zh") { return "zh" }
        return raw.split(separator: "-").first.map(String.init) ?? raw
    }

    /// True when the post text appears to be in a different language than the user's configured target language.
    static func needsTranslation(text: String, hintCode: String? = nil, targetLanguage: String) -> Bool {
        let cleaned = stripNonLinguisticTokens(text)
        guard cleaned.count >= 4 else { return false }
        let targetBase = targetBaseCode(for: targetLanguage)
        if let hint = hintCode?.lowercased(), !hint.isEmpty, hint != "und", hint != "zxx", hint != "qme", hint != "qam" {
            let normalizedHint = hint.hasPrefix("zh") ? "zh" : (hint.split(separator: "-").first.map(String.init) ?? hint)
            return normalizedHint != targetBase
        }
        guard let detected = detectLanguage(of: cleaned) else { return false }
        return detected != targetBase
    }

    static func targetBaseCode(for targetLanguage: String) -> String {
        switch targetLanguage {
        case "简体中文", "繁體中文", "中文": return "zh"
        case "English": return "en"
        case "日本語": return "ja"
        case "한국어": return "ko"
        default: return "zh"
        }
    }

    private static func stripNonLinguisticTokens(_ text: String) -> String {
        var result = text
        if let regex = try? NSRegularExpression(pattern: #"https?://\S+|@[A-Za-z0-9_]+|#[A-Za-z0-9_]+"#) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: " ")
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum ReaderSection: Hashable, Sendable {
    case media, bookmarks, notifications, accounts(String)
    case profile(String?, tab: ReaderProfileTab = .posts)
    case search(String, order: ReaderSearchOrder = .latest)
    case list(id: String, name: String)
    case explore
    case followers(handle: String, userID: String? = nil)
    case following(handle: String, userID: String? = nil)
    case bookmarkSearch(String)
}

struct ReaderNotice: Identifiable, Sendable {
    enum Kind: Sendable {
        case reply, mention, like, repost, follow, quote, post, update

        var isInteraction: Bool {
            switch self {
            case .reply, .mention, .like, .repost, .follow, .quote: return true
            case .post, .update: return false
            }
        }
    }

    enum Filter: String, CaseIterable {
        case all = "全部"
        case reply = "回复"
        case mention = "提及"
        case like = "点赞"
        case repost = "转发"
        case follow = "关注"
        case quote = "引用"
        case interactions = "互动"
        case updates = "其他"

        static var displayCases: [Filter] {
            [.all, .reply, .mention, .like, .repost, .follow, .quote]
        }

        func accepts(_ notice: ReaderNotice) -> Bool {
            switch self {
            case .all: return true
            case .reply: return notice.kind == .reply
            case .mention: return notice.kind == .mention
            case .like: return notice.kind == .like
            case .repost: return notice.kind == .repost
            case .follow: return notice.kind == .follow
            case .quote: return notice.kind == .quote
            case .interactions: return notice.kind.isInteraction
            case .updates: return !notice.kind.isInteraction
            }
        }
    }

    let id: String
    let text: String
    let postID: String?
    var kind: Kind = .update
    var author: ReaderPost.Author?
    var date: Date?
    var preview: String?
}

enum ReaderShortLink {
    // Match the whole token in the original text, never part of a longer URL.
    private static let pattern = try! NSRegularExpression(
        pattern: #"(?<![a-zA-Z0-9_./?&=:-])https?://t\.co/[a-zA-Z0-9]+(?![a-zA-Z0-9_/?#&=-])"#)

    static func ranges(in text: String) -> [Range<String.Index>] {
        guard text.contains("t.co/") else { return [] }
        return pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) }
    }
}

enum ReaderRichText {
    enum Token: Equatable, Sendable {
        case text(String)
        case mention(String)
        case hashtag(String)
        case cashtag(String)
        case link(URL, String)
    }

    enum Destination: Equatable, Sendable {
        case author(String)
        case search(String)
        case external(URL)
    }

    private static let tokenPattern = try! NSRegularExpression(
        pattern: #"(https?://[^\s<>()]+)|((?<![A-Za-z0-9_@])@[A-Za-z0-9_]{1,15}(?![A-Za-z0-9_]))|((?<![A-Za-z0-9_\p{L}\p{N}])#[\p{L}\p{N}_]*[\p{L}_][\p{L}\p{N}_]*)|((?<![A-Za-z0-9_$])\$[A-Za-z][A-Za-z0-9_]{0,14}(?![A-Za-z0-9_]))"#
    )
    private static let trailingPunctuation = CharacterSet(charactersIn: ".,;:!?)'\"」）】》>，。；：！？")

    private final class TokenCache: @unchecked Sendable {
        static let shared = TokenCache()
        private let lock = NSLock()
        private var store: [String: [Token]] = [:]
        private var order: [String] = []
        private let capacity = 600

        func get(_ text: String) -> [Token]? {
            lock.lock()
            let hit = store[text]
            lock.unlock()
            return hit
        }

        func set(_ tokens: [Token], for text: String) {
            guard text.utf8.count <= 8_192 else { return }
            lock.lock()
            if store[text] == nil {
                order.append(text)
                if order.count > capacity {
                    let evicted = order.removeFirst()
                    store.removeValue(forKey: evicted)
                }
            }
            store[text] = tokens
            lock.unlock()
        }

        func clear() {
            lock.lock()
            store.removeAll()
            order.removeAll()
            lock.unlock()
        }
    }

    static func clearCache() {
        TokenCache.shared.clear()
    }

    static func tokenize(_ text: String) -> [Token] {
        guard !text.isEmpty else { return [] }
        if let cached = TokenCache.shared.get(text) { return cached }
        let matches = tokenPattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !matches.isEmpty else {
            let result: [Token] = [.text(text)]
            TokenCache.shared.set(result, for: text)
            return result
        }
        var tokens = [Token]()
        var cursor = text.startIndex
        for match in matches {
            guard let range = Range(match.range, in: text), range.lowerBound >= cursor else { continue }
            if range.lowerBound > cursor {
                tokens.append(.text(String(text[cursor..<range.lowerBound])))
            }
            let raw = String(text[range])
            if match.range(at: 1).location != NSNotFound {
                let trimmed = trimTrailingPunctuation(raw)
                let remainder = String(raw.dropFirst(trimmed.count))
                if let url = safeExternalURL(trimmed) {
                    tokens.append(.link(url, trimmed))
                    if !remainder.isEmpty { tokens.append(.text(remainder)) }
                } else {
                    tokens.append(.text(raw))
                }
            } else if match.range(at: 2).location != NSNotFound {
                tokens.append(.mention(String(raw.dropFirst())))
            } else if match.range(at: 3).location != NSNotFound {
                tokens.append(.hashtag(String(raw.dropFirst())))
            } else if match.range(at: 4).location != NSNotFound {
                tokens.append(.cashtag(String(raw.dropFirst())))
            } else {
                tokens.append(.text(raw))
            }
            cursor = range.upperBound
        }
        if cursor < text.endIndex {
            tokens.append(.text(String(text[cursor...])))
        }
        TokenCache.shared.set(tokens, for: text)
        return tokens
    }

    static func internalURL(mention handle: String) -> URL? {
        var components = URLComponents()
        components.scheme = "nx-reader"
        components.host = "mention"
        components.path = "/" + handle
        return components.url
    }

    static func internalURL(hashtag tag: String) -> URL? {
        var components = URLComponents()
        components.scheme = "nx-reader"
        components.host = "hashtag"
        components.queryItems = [URLQueryItem(name: "q", value: "#" + tag)]
        return components.url
    }

    static func internalURL(cashtag tag: String) -> URL? {
        var components = URLComponents()
        components.scheme = "nx-reader"
        components.host = "hashtag"
        components.queryItems = [URLQueryItem(name: "q", value: "$" + tag)]
        return components.url
    }

    static func destination(for url: URL) -> Destination? {
        guard let scheme = url.scheme?.lowercased() else { return nil }
        if scheme == "nx-reader" {
            let host = url.host?.lowercased()
            if host == "mention" {
                let handle = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                guard !handle.isEmpty else { return nil }
                return .author(handle)
            }
            if host == "hashtag",
               let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let query = components.queryItems?.first(where: { $0.name == "q" })?.value,
               !query.isEmpty {
                return .search(query)
            }
            return nil
        }
        if (scheme == "https" || scheme == "http"), url.host?.isEmpty == false,
           url.user == nil, url.password == nil {
            return .external(url)
        }
        return nil
    }

    private static func trimTrailingPunctuation(_ raw: String) -> String {
        var result = raw
        while let last = result.unicodeScalars.last, trailingPunctuation.contains(last) {
            result.removeLast()
        }
        return result
    }

    private static func safeExternalURL(_ value: String) -> URL? {
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        return url
    }
}

/// Parses X/Twitter web URLs into native reader destinations when possible.
enum ReaderXRoute: Equatable, Sendable {
    case post(String)
    case author(String)
    case search(String)

    private static let reservedSegments: Set<String> = [
        "home", "explore", "notifications", "messages", "search", "compose",
        "settings", "login", "logout", "i", "intent", "hashtag", "tos", "privacy", "share"
    ]

    static func parse(_ url: URL) -> ReaderXRoute? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(),
              host == "x.com" || host == "twitter.com" || host == "www.x.com" ||
                host == "www.twitter.com" || host == "mobile.x.com" || host == "mobile.twitter.com",
              url.user == nil, url.password == nil else { return nil }

        let parts = url.path.split(separator: "/").map(String.init)
        if let idx = parts.firstIndex(where: { $0.lowercased() == "status" }),
           idx + 1 < parts.count,
           ReaderMutation.validID(parts[idx + 1]) {
            return .post(parts[idx + 1])
        }
        if parts.first?.lowercased() == "search",
           let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let q = comps.queryItems?.first(where: { $0.name == "q" })?.value?
            .replacingOccurrences(of: "+", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !q.isEmpty {
            return .search(q)
        }
        if parts.first?.lowercased() == "hashtag", parts.count >= 2 {
            let tag = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if !tag.isEmpty { return .search("#" + tag) }
        }
        if let first = parts.first,
           (parts.count == 1 || (parts.count == 2 && ["media", "with_replies", "likes"].contains(parts[1].lowercased()))),
           !reservedSegments.contains(first.lowercased()),
           (1...15).contains(first.count),
           first.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
            return .author(first)
        }
        return nil
    }
}

/// Content filtering rules mirrored from AppSettingsStore without coupling NativeReader to WebKit/settings.
struct ReaderContentFilter: Equatable, Sendable {
    enum Mode: String, Equatable, Sendable {
        case collapse
        case hide
    }

    enum FeedKind: String, CaseIterable, Equatable, Sendable {
        case all
        case original
        case media
        case video
        case text

        var label: String {
            switch self {
            case .all: return nxL("全部")
            case .original: return nxL("原创优先")
            case .media: return nxL("仅媒体")
            case .video: return nxL("仅视频")
            case .text: return nxL("仅文字")
            }
        }
    }

    struct Rule: Equatable, Sendable {
        let pattern: String
        let isRegex: Bool
        let mode: Mode
    }

    enum Disposition: Equatable, Sendable {
        case show
        case collapse(reason: String)
        case hide
    }

    var rules: [Rule] = []
    var feedKind: FeedKind = .all
    var mutedHandles: [String] = []
    var mutedUntil: Date? = nil
    var bodyOnly: Bool = false
    var language: String = ""

    private final class RegexCache: @unchecked Sendable {
        static let shared = RegexCache()
        private let lock = NSLock()
        private var compiled: [String: NSRegularExpression] = [:]
        private var invalid = Set<String>()

        func regex(for pattern: String) -> NSRegularExpression? {
            lock.lock()
            if let hit = compiled[pattern] {
                lock.unlock()
                return hit
            }
            if invalid.contains(pattern) {
                lock.unlock()
                return nil
            }
            lock.unlock()
            if let created = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                lock.lock()
                if compiled.count > 256 { compiled.removeAll() }
                compiled[pattern] = created
                lock.unlock()
                return created
            } else {
                lock.lock()
                if invalid.count > 256 { invalid.removeAll() }
                invalid.insert(pattern)
                lock.unlock()
                return nil
            }
        }
    }

    var isActive: Bool {
        !rules.isEmpty || feedKind != .all || !activeMutedHandles(now: Date()).isEmpty || !language.isEmpty
    }

    var summaryLabel: String {
        var parts = [String]()
        if feedKind != .all { parts.append(feedKind.label) }
        if !language.isEmpty {
            let langName: String
            switch language {
            case "zh": langName = "中文"
            case "en": langName = "英语"
            case "ja": langName = "日语"
            case "ko": langName = "韩语"
            default: langName = language.uppercased()
            }
            parts.append("仅\(langName)")
        }
        if !rules.isEmpty { parts.append("\(rules.count) 条屏蔽规则") }
        let muted = activeMutedHandles(now: Date()).count
        if muted > 0 { parts.append("静音 \(muted) 人") }
        return parts.joined(separator: " · ")
    }

    func activeMutedHandles(now: Date = Date()) -> Set<String> {
        if let mutedUntil, mutedUntil <= now { return [] }
        return Set(mutedHandles.map {
            $0.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "@"))).lowercased()
        }.filter { !$0.isEmpty })
    }

    private static func matchesLanguage(_ code: String, in text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        var cjk = 0, kana = 0, hangul = 0, latin = 0
        for scalar in trimmed.unicodeScalars {
            switch scalar.value {
            case 0x3040...0x30FF, 0x31F0...0x31FF: kana += 1
            case 0xAC00...0xD7AF, 0x1100...0x11FF: hangul += 1
            case 0x4E00...0x9FFF, 0x3400...0x4DBF: cjk += 1
            case 0x0041...0x005A, 0x0061...0x007A: latin += 1
            default: break
            }
        }
        switch code {
        case "zh": return cjk > 0 && kana == 0
        case "ja": return kana > 0
        case "ko": return hangul > 0
        case "en": return latin >= 3 && cjk == 0 && kana == 0 && hangul == 0
        default: return true
        }
    }

    func evaluate(post: ReaderPost, sharedBy: String?, quoted: ReaderPost?, now: Date = Date()) -> Disposition {
        switch feedKind {
        case .all: break
        case .original:
            if sharedBy != nil { return .hide }
        case .media:
            let hasMedia = !post.media.isEmpty || post.hasUnloadedMedia || (quoted?.media.isEmpty == false)
            if !hasMedia { return .hide }
        case .video:
            let hasVideo = post.media.contains(where: { $0.movie != nil }) ||
                (quoted?.media.contains(where: { $0.movie != nil }) == true)
            if !hasVideo { return .hide }
        case .text:
            let hasMedia = !post.media.isEmpty || post.hasUnloadedMedia
            if hasMedia { return .hide }
        }

        if !language.isEmpty && !Self.matchesLanguage(language, in: post.readingText) {
            return .hide
        }

        let muted = activeMutedHandles(now: now)
        if !muted.isEmpty {
            if muted.contains(post.author.handle.lowercased()) { return .hide }
            if let quoted, muted.contains(quoted.author.handle.lowercased()) { return .hide }
        }

        guard !rules.isEmpty else { return .show }
        var haystackParts: [String]
        if bodyOnly {
            haystackParts = [post.text]
            if let quoted { haystackParts.append(quoted.text) }
        } else {
            haystackParts = [post.author.name, "@" + post.author.handle, post.text]
            if let sharedBy, !sharedBy.isEmpty { haystackParts.append(sharedBy) }
            if let card = post.linkCard {
                haystackParts.append(card.title)
                if let desc = card.description { haystackParts.append(desc) }
                haystackParts.append(card.domain)
            }
            if let article = post.article {
                haystackParts.append(article.title)
                if let preview = article.preview { haystackParts.append(preview) }
            }
            if let quoted {
                haystackParts.append(quoted.author.name)
                haystackParts.append("@" + quoted.author.handle)
                haystackParts.append(quoted.text)
            }
        }
        let haystack = haystackParts.joined(separator: "\n")

        var collapseMatch: String?
        for rule in rules {
            let trimmed = rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let matched: Bool
            if rule.isRegex {
                if let regex = RegexCache.shared.regex(for: trimmed) {
                    let range = NSRange(haystack.startIndex..., in: haystack)
                    matched = regex.firstMatch(in: haystack, options: [], range: range) != nil
                } else {
                    matched = false
                }
            } else {
                matched = haystack.localizedCaseInsensitiveContains(trimmed)
            }
            if matched {
                if rule.mode == .hide { return .hide }
                if collapseMatch == nil { collapseMatch = trimmed }
            }
        }
        if let collapseMatch {
            return .collapse(reason: collapseMatch)
        }
        return .show
    }

    static func parseMutedHandles(_ raw: String) -> [String] {
        raw.components(separatedBy: CharacterSet(charactersIn: ",，\n\t "))
            .map { $0.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "@"))) }
            .filter { !$0.isEmpty }
    }
}

struct ReaderTranslationResult: Equatable, Sendable {
    let text: String
    let provider: String
}

protocol ReaderTranslator: Sendable {
    @MainActor var isCoolingDown: Bool { get }
    @MainActor func translate(text: String) async throws -> ReaderTranslationResult
    @MainActor func summarize(text: String) async throws -> String
}

extension ReaderTranslator {
    @MainActor var isCoolingDown: Bool { false }
    @MainActor func summarize(text: String) async throws -> String {
        throw ReaderFailure.unavailable
    }
}

enum ReaderTranslationState: Equatable, Sendable {
    case loading
    case translated(text: String, provider: String)
    case failed(String)
}

enum ReaderMediaSaveDestination: String, CaseIterable, Sendable, Hashable {
    case photoLibrary
    case googleDrive

    var title: String {
        switch self {
        case .photoLibrary: return nxL("保存到系统相册")
        case .googleDrive: return nxL("上传到 Google Drive")
        }
    }
}

struct ReaderMediaSaveFeedback: Equatable, Sendable {
    let success: Bool
    let message: String
}

struct ReaderActiveTransferBanner: Equatable, Sendable {
    let stageLabel: String
    let progress: Double       // < 0 when indeterminate, else 0...1
    let bytesSummary: String?
    let itemSummary: String?
    let isForegroundFallback: Bool
}

struct ReaderAccountSummary: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let isActive: Bool
}

struct ReaderVideoSaveConfirmation: Identifiable, Equatable, Sendable {
    let id: UUID
    let media: ReaderPost.Media
    let variant: ReaderPost.Media.Variant
    let destination: ReaderMediaSaveDestination
    let title: String
    let message: String
    let actionTitle: String
    let accountToken: String
    let sourcePermalink: URL?

    init(
        id: UUID = UUID(),
        media: ReaderPost.Media,
        variant: ReaderPost.Media.Variant,
        destination: ReaderMediaSaveDestination,
        title: String,
        message: String,
        actionTitle: String,
        accountToken: String,
        sourcePermalink: URL? = nil
    ) {
        self.id = id
        self.media = media
        self.variant = variant
        self.destination = destination
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.accountToken = accountToken
        self.sourcePermalink = sourcePermalink
    }
}

enum ReaderVideoSavePreparation: Equatable, Sendable {
    case confirm(ReaderVideoSaveConfirmation)
    case unavailable(ReaderMediaSaveFeedback)
}

@MainActor
protocol ReaderMediaSaver: AnyObject {
    var canUploadToDrive: Bool { get }
    func currentAccountToken() -> String
    func saveImages(_ urls: [URL], accountToken: String) async -> ReaderMediaSaveFeedback
    func prepareVideoSave(
        media: ReaderPost.Media,
        variant: ReaderPost.Media.Variant,
        destination: ReaderMediaSaveDestination,
        sourcePermalink: URL?
    ) -> ReaderVideoSavePreparation
    func commitVideoSave(
        _ confirmation: ReaderVideoSaveConfirmation,
        onFinished: (@MainActor (ReaderMediaSaveFeedback) -> Void)?
    ) -> ReaderMediaSaveFeedback
}

extension ReaderMediaSaver {
    func prepareVideoSave(
        media: ReaderPost.Media,
        variant: ReaderPost.Media.Variant,
        destination: ReaderMediaSaveDestination
    ) -> ReaderVideoSavePreparation {
        prepareVideoSave(media: media, variant: variant, destination: destination, sourcePermalink: nil)
    }
}

struct ReaderProfileDetails: Sendable, Equatable {
    var bannerURL: URL?
    var bio: String?
    var bioLinks = [String: URL]()
    var location: String?
    var joined: Date?
    var following: Int?
    var followers: Int?
    var posts: Int?
    var isFollowing: Bool? = nil
    var followedBy: Bool? = nil
    var isProtected: Bool = false
    var verified: ReaderPost.Author.VerificationBadge? = nil

    var biography: AttributedString? {
        guard let bio else { return nil }
        guard !bioLinks.isEmpty else { return AttributedString(bio) }
        var result = AttributedString()
        var cursor = bio.startIndex
        for range in ReaderShortLink.ranges(in: bio) {
            guard let url = bioLinks[String(bio[range])], let host = url.host else { continue }
            result += AttributedString(bio[cursor..<range.lowerBound])
            var link = AttributedString(host + (url.path == "/" ? "" : url.path))
            link.link = url
            result += link
            cursor = range.upperBound
        }
        result += AttributedString(bio[cursor...])
        return result
    }
}

struct ReaderSectionPage: Sendable {
    var searchScope: String?
    var accounts: [ReaderPost.Author] = []
    var posts: [ReaderPost] = []
    var references: [ReaderPost] = []
    var notices: [ReaderNotice] = []
    var trends: [ReaderTrend] = []
    var lists: [ReaderListSummary] = []
    var profile: ReaderPost.Author?
    var profileDetails: ReaderProfileDetails?
    var next: String?
}

protocol ReaderBrowseSource: ReaderSource {
    func browse(_ section: ReaderSection, cursor: String?) async throws -> ReaderSectionPage
    func ownedLists() async throws -> [ReaderListSummary]
}

extension ReaderBrowseSource {
    func ownedLists() async throws -> [ReaderListSummary] { [] }
}

/// Optional rate-limit telemetry & cache control protocol exposed by live X web sources.
protocol ReaderRateLimitReporting: Sendable {
    func shouldDeferBackgroundRequest(for feed: ReaderFeed) async -> Bool
    func isCoolingDown(for section: ReaderSection) async -> Bool
    func invalidateProfileCache(handle: String?) async
}

struct ReaderRefreshPolicy: Equatable, Sendable {
    var visibleInterval: TimeInterval = 60
    var periodicInterval: TimeInterval = 180
    var skipPeriodicWhenUnread: Bool = false

    static let standard = ReaderRefreshPolicy()
    static let liveConservative = ReaderRefreshPolicy(
        visibleInterval: 180,
        periodicInterval: 360,
        skipPeriodicWhenUnread: true
    )
}

struct ReaderSectionState {
    var searchScope: String?
    var accounts: [ReaderPost.Author] = []
    var ids: [String] = []
    var notices: [ReaderNotice] = []
    var trends: [ReaderTrend] = []
    var lists: [ReaderListSummary] = []
    var profile: ReaderPost.Author?
    var profileDetails: ReaderProfileDetails?
    var next: String?
    fileprivate var consumed = Set<String>()
    var loading = false
    var loadingMore = false
    var loaded = false
    var failure: ReaderFailure?
    var failedMore = false
    var updated: Date?
}

enum ReaderFeed: Hashable, Sendable {
    case following, recommended
}

struct ReaderHomeSnapshotEntry: Equatable, Sendable {
    let post: ReaderPost
    let sharedBy: String?
}

struct ReaderHomeSnapshotCapture: Equatable, Sendable {
    let feed: ReaderFeed
    let entries: [ReaderHomeSnapshotEntry]
    let capturedAt: Date

    var laneKey: String {
        switch feed {
        case .following: return "following"
        case .recommended: return "forYou"
        }
    }
}

struct ReaderRefreshRecoveryBanner: Identifiable, Equatable, Sendable {
    let id = UUID()
    let count: Int
    let lane: ReaderLane
}

enum ReaderRequest: Equatable, Sendable {
    case initial
    /// The first timeline entry ID, which can differ from the post ID.
    case newer(than: String, cursor: String?)
    /// Opaque continuation from the last initial or older page.
    case older(cursor: String)
}

/// Read-only account boundary. Return entries newest first and normalize service errors
/// to ReaderFailure. A nil continuation marks the end of the older items.
protocol ReaderSource: Sendable {
    func following(account: String, request: ReaderRequest) async throws -> ReaderPage
    func recommended(account: String, request: ReaderRequest) async throws -> ReaderPage
    func thread(account: String, postID: String) async throws -> ReaderThread
    func thread(account: String, postID: String, sort: ReaderReplySort) async throws -> ReaderThread
    func threadMore(account: String, postID: String, cursor: String) async throws -> ReaderThreadPage
    func threadMore(account: String, postID: String, cursor: String, sort: ReaderReplySort) async throws -> ReaderThreadPage
}

extension ReaderSource {
    /// Local fixtures keep one sample feed unless a source implements a separate recommendation feed.
    func recommended(account: String, request: ReaderRequest) async throws -> ReaderPage {
        try await following(account: account, request: request)
    }

    func thread(account: String, postID: String, sort: ReaderReplySort) async throws -> ReaderThread {
        try await thread(account: account, postID: postID)
    }

    func threadMore(account: String, postID: String, cursor: String) async throws -> ReaderThreadPage {
        ReaderThreadPage()
    }

    func threadMore(account: String, postID: String, cursor: String, sort: ReaderReplySort) async throws -> ReaderThreadPage {
        try await threadMore(account: account, postID: postID, cursor: cursor)
    }
}

struct ReaderBootstrapStatus: Equatable, Sendable {
    let cached: Bool
    let syncedAt: Date?
    let operationCount: Int
    let extraFeatureCount: Int
}

enum ReaderDiagnosticOperation: String, Sendable {
    case following, recommended, thread, threadMore
    case media, bookmarks, notifications, accounts, search, profile, lists, explore, write
    case bootstrap, transaction, auth
}

enum ReaderDiagnosticOutcome: Sendable {
    case succeeded(cacheHit: Bool)
    case schemaRetry(http: Int)
    case registryRefresh(http: Int)
    case failed(failure: ReaderFailure, http: Int?, error: Error?)
    case cancelled
}

protocol ReaderDiagnosticsReporting: Sendable {
    func record(operation: ReaderDiagnosticOperation, elapsedMs: Int, outcome: ReaderDiagnosticOutcome)
}

enum ReaderFailure: Error, Equatable {
    case offline, timedOut, networkTimeout, cancelled, forbidden, limited, unavailable, malformed, invalidCursor, sample

    var needsSignIn: Bool { self == .forbidden }

    var message: String {
        switch self {
        case .offline: return "网络已断开"
        case .timedOut: return "等待时间线超时"
        case .networkTimeout: return "网络请求超时"
        case .cancelled: return "加载已取消"
        case .forbidden: return "需要登录 X 账号或重新验证"
        case .limited: return "请求过于频繁，请稍后再试"
        case .unavailable: return "暂时无法读取内容"
        case .malformed: return "内容格式异常"
        case .invalidCursor: return "分页没有进展，请下拉刷新"
        case .sample: return "模拟加载失败"
        }
    }

    init(_ error: Error) {
        if let known = error as? Self { self = known }
        else if error is CancellationError { self = .cancelled }
        else if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .networkConnectionLost: self = .offline
            case .timedOut: self = .networkTimeout
            case .cancelled: self = .cancelled
            default: self = .unavailable
            }
        } else if error is DecodingError { self = .malformed }
        else { self = .unavailable }
    }
}

struct ReaderTimeline {
    var entries = [ReaderEntry]()
    var posts = [String: ReaderPost]()
    var next: String?
    var top: String?
    var gaps = [String: String]()
    var loadingGaps = Set<String>()
    var hasLoaded = false
    var pending: ReaderRequest?
    var failure: ReaderFailure?
    var failedRequest: ReaderRequest?
    fileprivate var failedAt: Date?
    fileprivate var automaticRetryAt: Date?
    fileprivate var automaticBackoffUntil: Date?
    fileprivate(set) var resumePostID: String?
    var newCount = 0
    var refreshedAt: Date?
    private(set) var checkedAt: Date?
    private(set) var lastRefresh: Refresh?
    struct Refresh {
        let added: Int
        let published: Int
        let reposts: Int
    }
    private var consumed = Set<String>()
    var olderPageCount: Int { consumed.count }
    private var pageStarts = [Int]()

    mutating func pruneMemory(capEntries: Int?) {
        if let capEntries, entries.count > capEntries {
            entries = Array(entries.prefix(capEntries))
            pageStarts = pageStarts.filter { $0 < entries.count }
            let remainingEntryIDs = Set(entries.map(\.id))
            gaps = gaps.filter { remainingEntryIDs.contains($0.key) }
            loadingGaps = loadingGaps.intersection(remainingEntryIDs)
        }
        var referenced = Set<String>()
        referenced.reserveCapacity(entries.count * 2)
        for entry in entries {
            referenced.insert(entry.postID)
            if let quotedID = posts[entry.postID]?.quotedID {
                referenced.insert(quotedID)
            }
        }
        if posts.count > referenced.count + 40 {
            posts = posts.filter { referenced.contains($0.key) }
        }
    }

    func depth(at row: Int) -> Int {
        pageStarts.firstIndex(where: { $0 > row }) ?? pageStarts.count
    }

    func shouldPrefetch(visibleRow: Int) -> Bool {
        guard pending == nil, failure == nil, next != nil, entries.indices.contains(visibleRow) else { return false }
        // Leave short pages usable without cascading through the entire feed.
        let pageSize = entries.count - (pageStarts.last ?? 0)
        let lead = min(10, max(2, pageSize / 4))
        return visibleRow >= max(1, entries.count - lead)
    }

    /// Minimum non-overlapping entries in a single chronological refresh before treating it
    /// as a saturated page that may have left unseen posts between the new batch and old head.
    /// Normal incremental refreshes (e.g. 1–17 new posts returned strictly newer than `Top`)
    /// must not spawn a false gap banner.
    static let gapMinimumBatchCount = 18

    private static func snowflakeDate(from entryID: String) -> Date? {
        guard entryID.utf8.count >= 15, entryID.utf8.count <= 20,
              let snowflake = UInt64(entryID), snowflake >= 1_000_000_000_000_000 else {
            return nil
        }
        let ms = (snowflake >> 22) &+ 1_288_834_974_657
        return Date(timeIntervalSince1970: Double(ms) / 1000.0)
    }

    private static func chronologicalDate(
        for entry: ReaderEntry,
        primary: [String: ReaderPost],
        fallback: [String: ReaderPost] = [:]
    ) -> Date? {
        let post = primary[entry.postID] ?? fallback[entry.postID]
        if post?.isPinned == true { return nil }
        if entry.sharedBy != nil {
            // Reposts carry the original tweet's publishedAt; use the retweet's own snowflake timestamp.
            return snowflakeDate(from: entry.id)
        }
        return post?.displayDate ?? snowflakeDate(from: entry.id)
    }

    mutating func apply(
        _ page: ReaderPage,
        request: ReaderRequest,
        now: Date = Date(),
        detectGaps: Bool = true
    ) throws {
        // Validate the entire page before touching the current screen.
        var incoming = [String: ReaderPost]()
        for post in page.posts {
            guard !post.id.isEmpty else { throw ReaderFailure.malformed }
            incoming[post.id] = post
        }
        if page.next?.isEmpty == true { throw ReaderFailure.invalidCursor }
        var identities = request == .initial ? [:] : Dictionary(entries.map { ($0.id, $0.postID) }, uniquingKeysWith: { first, _ in first })
        var additions = [ReaderEntry]()
        for entry in page.entries {
            guard !entry.id.isEmpty, incoming[entry.postID] != nil || posts[entry.postID] != nil else {
                throw ReaderFailure.malformed
            }
            if let prior = identities[entry.id] {
                guard prior == entry.postID else { throw ReaderFailure.malformed }
                continue
            }
            identities[entry.id] = entry.postID
            additions.append(entry)
        }

        switch request {
        case .initial:
            guard !additions.isEmpty || page.next == nil else { throw ReaderFailure.malformed }
            checkedAt = now
            lastRefresh = nil
            refreshedAt = nil
            entries = additions
            next = page.next
            top = page.top
            gaps.removeAll()
            loadingGaps.removeAll()
            newCount = 0
            consumed.removeAll()
            pageStarts.removeAll()
        case .newer:
            let existingPosts = posts
            let priorTopDate = entries.lazy
                .compactMap { Self.chronologicalDate(for: $0, primary: existingPosts) }
                .first
            let hadPriorEntries = !entries.isEmpty
            let hadOverlap = additions.count < page.entries.count
            let baseline = checkedAt ?? now
            let published = additions.filter { entry in
                guard entry.sharedBy == nil, let date = incoming[entry.postID]?.publishedAt else { return false }
                return date > baseline && date <= now
            }.count
            lastRefresh = Refresh(added: additions.count, published: published,
                                  reposts: additions.filter { $0.sharedBy != nil }.count)
            checkedAt = now
            entries.insert(contentsOf: additions, at: 0)
            for index in pageStarts.indices { pageStarts[index] += additions.count }
            if detectGaps, hadPriorEntries, !hadOverlap,
               additions.count >= Self.gapMinimumBatchCount,
               let boundary = additions.last?.id,
               let gapCursor = page.next, !gapCursor.isEmpty,
               gapCursor != next, !consumed.contains(gapCursor) {
                let batchOldestDate = additions
                    .compactMap { Self.chronologicalDate(for: $0, primary: incoming, fallback: posts) }
                    .min()
                let strictlyNewerThanPriorHead: Bool
                if let batchOldestDate, let priorTopDate {
                    strictlyNewerThanPriorHead = batchOldestDate > priorTopDate
                } else {
                    strictlyNewerThanPriorHead = true
                }
                if strictlyNewerThanPriorHead {
                    gaps[boundary] = gapCursor
                }
            }
            newCount += additions.count
            refreshedAt = additions.isEmpty ? now : nil
            if let newTop = page.top { top = newTop }
            // A header refresh must not overwrite the cursor at the tail.
        case .older(let cursor):
            guard cursor == next, !consumed.contains(cursor),
                  page.next != cursor, !consumed.contains(page.next ?? ""),
                  !additions.isEmpty || page.next == nil else { throw ReaderFailure.invalidCursor }
            consumed.insert(cursor)
            if !additions.isEmpty { pageStarts.append(entries.count) }
            entries.append(contentsOf: additions)
            next = page.next
        }
        posts.merge(incoming) { _, updated in updated }
        hasLoaded = true
    }

    mutating func applyGap(_ page: ReaderPage, afterEntryID: String, detectGaps: Bool = true) throws {
        var incoming = [String: ReaderPost]()
        for post in page.posts {
            guard !post.id.isEmpty else { throw ReaderFailure.malformed }
            incoming[post.id] = post
        }
        guard let anchorIndex = entries.firstIndex(where: { $0.id == afterEntryID }) else {
            gaps.removeValue(forKey: afterEntryID)
            return
        }
        var identities = Dictionary(entries.map { ($0.id, $0.postID) }, uniquingKeysWith: { first, _ in first })
        var additions = [ReaderEntry]()
        var hitExisting = false
        for entry in page.entries {
            guard !entry.id.isEmpty, incoming[entry.postID] != nil || posts[entry.postID] != nil else {
                continue
            }
            if identities[entry.id] != nil {
                hitExisting = true
                continue
            }
            identities[entry.id] = entry.postID
            additions.append(entry)
        }
        let previousCursor = gaps.removeValue(forKey: afterEntryID)
        let existingPosts = posts
        let belowDate: Date? = (anchorIndex + 1 < entries.count)
            ? entries[(anchorIndex + 1)...].lazy
                .compactMap { Self.chronologicalDate(for: $0, primary: existingPosts) }
                .first
            : nil
        if !additions.isEmpty {
            let insertAt = anchorIndex + 1
            entries.insert(contentsOf: additions, at: insertAt)
            for idx in pageStarts.indices where pageStarts[idx] >= insertAt {
                pageStarts[idx] += additions.count
            }
            if detectGaps, !hitExisting,
               additions.count >= Self.gapMinimumBatchCount,
               let nextCursor = page.next, !nextCursor.isEmpty,
               nextCursor != previousCursor, nextCursor != next, !consumed.contains(nextCursor),
               let newBoundary = additions.last?.id {
                let batchOldestDate = additions
                    .compactMap { Self.chronologicalDate(for: $0, primary: incoming, fallback: posts) }
                    .min()
                let stillAbovePriorEntries: Bool
                if let batchOldestDate, let belowDate {
                    stillAbovePriorEntries = batchOldestDate > belowDate
                } else {
                    stillAbovePriorEntries = true
                }
                if stillAbovePriorEntries {
                    gaps[newBoundary] = nextCursor
                }
            }
        }
        posts.merge(incoming) { _, updated in updated }
    }
}

@MainActor
final class ReaderStore: ObservableObject {
    @Published private(set) var timeline = ReaderTimeline()
    @Published private(set) var recommendedTimeline = ReaderTimeline()
    @Published private(set) var saved = [String]() {
        didSet { savedSet = Set(saved) }
    }
    private var savedSet = Set<String>()
    func isSaved(_ id: String) -> Bool { savedSet.contains(id) }
    private var filteredCache: [ReaderLane: (revision: UInt64, count: Int, rows: [(entry: ReaderEntry, collapsedReason: String?)])] = [:]
    private var connectedPostOrder = [String]()
    private var threadOrder = [String]()
    private var translationOrder = [String]()
    @Published private(set) var threads = [String: ReaderThread]()
    @Published private(set) var threadErrors = [String: ReaderFailure]()
    @Published private(set) var threadMoreErrors = [String: ReaderFailure]()
    @Published private(set) var translations = [String: ReaderTranslationState]()
    @Published private(set) var hiddenTranslations = Set<String>()
    @Published private(set) var sections = [ReaderSection: ReaderSectionState]()
    @Published private(set) var contentFilter = ReaderContentFilter()
    @Published private(set) var expandedFilteredEntries = Set<String>()
    // Live searches and local stars are session-only, even when progress is persisted.
    @Published private(set) var recentSearches = [String]()
    private var connectedPosts = [String: ReaderPost]()
    var canBrowse: Bool { source is any ReaderBrowseSource }
    @Published private(set) var lane = ReaderLane.recommended
    @Published private(set) var imported = [ReaderImport]()
    @Published var storageMessage: String?
    private var filePosts = [String: ReaderPost]()
    private var positions = [ReaderLane: ReaderPosition]()
    private(set) var progress = ReaderProgress()
    private var database: ReaderDatabase?
    private var storageAccount: String?
    private let source: any ReaderSource
    private let translator: (any ReaderTranslator)?
    var canTranslate: Bool { translator != nil }
    let writer: ReaderWriter?
    private let pageTimeout: Duration
    private let refreshPolicy: ReaderRefreshPolicy
    private struct LoadedPage: Sendable {
        let page: ReaderPage
        let viewerID: String?
    }
    private var pendingPages = [ReaderFeed: AsyncThrowingStream<LoadedPage, Error>.Continuation]()
    var samples: ReaderSamples? { source as? ReaderSamples }
    var isLive: Bool { samples == nil }
    private var account: String

    func isOwnAuthor(_ author: ReaderPost.Author) -> Bool {
        if let uid = author.userID, !uid.isEmpty, uid == account { return true }
        if let own = sections[.profile(nil, tab: .posts)]?.profile,
           own.handle.caseInsensitiveCompare(author.handle) == .orderedSame {
            return true
        }
        return false
    }
    private(set) var generation = UUID()
    private var scrolling = Set<ReaderLane>()
    private(set) var listRevision: UInt64 = 0
    @Published private(set) var loadingThreads = Set<String>()
    @Published private(set) var loadingMoreThreads = Set<String>()
    private struct CachedTimelineRecord: Codable, Sendable {
        let entry: ReaderEntry
        let post: ReaderPost
        let quoted: ReaderPost?
    }

    private var threadGenerations = [String: UUID]()
    private var loadedThreadSort = [String: ReaderReplySort]()
    private var translationTasks = [String: Task<Void, Never>]()
    private var cachedViewerID: String?
    var onViewerIDResolved: ((String) -> Void)?
    var onHomeSnapshotCaptured: ((ReaderHomeSnapshotCapture) -> Bool)?
    @Published private(set) var refreshRecoveryBanner: ReaderRefreshRecoveryBanner?
    private var refreshRecoveryBannerTask: Task<Void, Never>?
    @Published private(set) var isShowingCachedTimeline = false
    @Published private(set) var inFlightActions = Set<String>()
    @Published var actionFeedback: ReaderActionFeedback? = nil
    @Published private(set) var pinnedLists = [ReaderListSummary]()
    @Published private(set) var availableLists = [ReaderListSummary]()
    @Published private(set) var loadingLists = false
    @Published private(set) var replySort = [String: ReaderReplySort]()
    @Published var autoTranslateConfig = ReaderAutoTranslateConfig()
    @Published private(set) var unreadNoticeCount: Int = 0
    private var lastSeenNoticeID: String?
    private var autoTranslatedToday: Set<String> = []
    private var autoTranslateDateKey: String = ""
    private var feedbackClearTask: Task<Void, Never>?
    private var lastNetworkRecoveryAt: Date?

    init(source: any ReaderSource, account: String, database: ReaderDatabase? = nil,
         pageTimeout: Duration = .seconds(20), translator: (any ReaderTranslator)? = nil,
         cachedViewerID: String? = nil,
         onViewerIDResolved: ((String) -> Void)? = nil,
         refreshPolicy: ReaderRefreshPolicy = .standard,
         onHomeSnapshotCaptured: ((ReaderHomeSnapshotCapture) -> Bool)? = nil) {
        self.source = source
        self.translator = translator
        writer = (source as? any ReaderViewer).map {
            ReaderWriter(identity: $0, storage: database)
        }
        self.account = account
        self.database = database
        self.storageAccount = database != nil && source is ReaderSamples ? account : nil
        self.pageTimeout = pageTimeout
        self.refreshPolicy = refreshPolicy
        self.cachedViewerID = cachedViewerID
        self.onViewerIDResolved = onViewerIDResolved
        self.onHomeSnapshotCaptured = onHomeSnapshotCaptured
        restoreLocalState()
        hydrateCachedTimelineIfAvailable()
    }

    private func hydrateCachedTimelineIfAvailable() {
        guard isLive, let id = cachedViewerID, ReaderMutation.validID(id) else { return }
        guard let db = try? (database ?? ReaderDatabase.open()) else { return }
        self.database = db
        let decoder = JSONDecoder()
        var hydratedAny = false
        for (feed, column) in [(ReaderFeed.following, ReaderLane.following), (.recommended, .recommended)] {
            guard let rows = try? db.loadTimelineCache(account: id, lane: column, limit: 100), !rows.isEmpty else {
                continue
            }
            var entries = [ReaderEntry]()
            var seenEntryIDs = Set<String>()
            var posts = [String: ReaderPost]()
            for row in rows {
                guard let record = try? decoder.decode(CachedTimelineRecord.self, from: row.payload) else { continue }
                guard seenEntryIDs.insert(record.entry.id).inserted else { continue }
                entries.append(record.entry)
                posts[record.post.id] = record.post
                if let quoted = record.quoted {
                    posts[quoted.id] = quoted
                }
            }
            guard !entries.isEmpty else { continue }
            updateTimeline(feed) { state in
                state.entries = entries
                state.posts = posts
                // Keep hasLoaded == false so start(_:) immediately refreshes fresh live items in background.
                state.hasLoaded = false
            }
            hydratedAny = true
        }
        if let savedSearches: [String] = try? db.read(.searches, account: id), !savedSearches.isEmpty {
            recentSearches = savedSearches
        }
        if let lists: [ReaderListSummary] = try? db.read(.pinnedLists, account: id), !lists.isEmpty {
            pinnedLists = lists
        }
        if hydratedAny {
            isShowingCachedTimeline = true
            listRevision &+= 1
        }
    }

    private var timelineCacheSaveTasks: [ReaderFeed: Task<Void, Never>] = [:]

    private func scheduleTimelineCacheSave(for feed: ReaderFeed) {
        guard isLive, let accountID = storageAccount, ReaderMutation.validID(accountID),
              let actor = database?.asyncEngine else { return }
        let column: ReaderLane = feed == .following ? .following : .recommended
        let state = timeline(for: feed)
        guard !state.entries.isEmpty else { return }
        let records: [CachedTimelineRecord] = state.entries.prefix(100).compactMap { entry in
            guard let post = self.post(entry.postID) else { return nil }
            let quoted = post.quotedID.flatMap { self.post($0) }
            return CachedTimelineRecord(entry: entry, post: post, quoted: quoted)
        }
        guard !records.isEmpty else { return }
        let now = Date()
        timelineCacheSaveTasks[feed]?.cancel()
        timelineCacheSaveTasks[feed] = Task.detached(priority: .utility) {
            do { try await Task.sleep(nanoseconds: 80_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            let encoder = JSONEncoder()
            let snapshots: [CachedTimelineSnapshot] = records.compactMap { record in
                guard let data = try? encoder.encode(record) else { return nil }
                return CachedTimelineSnapshot(
                    entryID: record.entry.id,
                    postID: record.post.id,
                    payload: data,
                    cachedAt: now
                )
            }
            guard !Task.isCancelled, !snapshots.isEmpty else { return }
            try? await actor.saveTimelineCache(snapshots, account: accountID, lane: column, limit: 100)
        }
    }

    func flushPersistence() async {
        let pendingSaves = Array(timelineCacheSaveTasks.values)
        timelineCacheSaveTasks.removeAll()
        for task in pendingSaves { task.cancel() }
        // Persist latest top timeline slices synchronously via actor before checkpointing WAL.
        if isLive, let accountID = storageAccount, ReaderMutation.validID(accountID),
           let actor = database?.asyncEngine {
            let now = Date()
            let encoder = JSONEncoder()
            for (feed, column) in [(ReaderFeed.following, ReaderLane.following), (.recommended, .recommended)] {
                let state = timeline(for: feed)
                guard !state.entries.isEmpty else { continue }
                let snapshots: [CachedTimelineSnapshot] = state.entries.prefix(100).compactMap { entry in
                    guard let post = self.post(entry.postID) else { return nil }
                    let quoted = post.quotedID.flatMap { self.post($0) }
                    let record = CachedTimelineRecord(entry: entry, post: post, quoted: quoted)
                    guard let data = try? encoder.encode(record) else { return nil }
                    return CachedTimelineSnapshot(entryID: entry.id, postID: post.id, payload: data, cachedAt: now)
                }
                if !snapshots.isEmpty {
                    try? await actor.saveTimelineCache(snapshots, account: accountID, lane: column, limit: 100)
                }
            }
        }
        await database?.flushDebouncedWrites()
        await database?.checkpointWALPassive()
    }

    static func offline() -> ReaderStore {
        let account = "offline-v1"
        do {
            let database = try ReaderDatabase.open()
            let existing: Date? = try database.read(.epoch, account: account)
            let seed = existing ?? Date()
            if existing == nil { try database.write(seed, key: .epoch, account: account) }
            return ReaderStore(source: ReaderSamples(now: seed), account: account, database: database)
        } catch {
            let store = ReaderStore(source: ReaderSamples(), account: account)
            store.storageMessage = "本地数据库不可用。当前仅能临时浏览，重启后不会保留修改。"
            return store
        }
    }

    private func restoreLocalState() {
        guard let database else { return }
        guard !isLive else { return }
        do {
            let records: [ReaderImport] = try database.read(.imported, account: account) ?? []
            setImports(records)
            saved = try database.read(.bookmarks, account: account) ?? []
            lane = try database.read(.lane, account: account) ?? .recommended
            if lane == .imported && imported.isEmpty { lane = .recommended }
            for column in ReaderLane.allCases {
                positions[column] = try database.read(.position, account: account, lane: column)
            }
            if source is ReaderSamples {
                let storageAccount = account
                let records: [ReaderProgress.Mark] = try database.read(.progress, account: storageAccount) ?? []
                progress.attach(records) { [weak self] marks in
                    self?.persistProgress(marks, account: storageAccount)
                }
            }
            if let samples, let window: ReaderWindow = try database.read(.window, account: account),
               let page = samples.restore(window) {
                try timeline.apply(page, request: .initial)
            }
        } catch {
            self.database = nil
            storageMessage = "无法完整读取本地记录。已暂停保存，原有记录仍保留在设备上。"
        }
    }

    private func persist<T: Encodable>(_ value: T, key: ReaderDatabase.Key, lane: ReaderLane? = nil) {
        guard let storageAccount, !isLive || key == .position else { return }
        do {
            try database?.write(value, key: key, account: storageAccount, lane: lane)
        }
        catch { storageMessage = "保存失败。本次更改可能无法在重启后恢复。" }
    }

    private func persistProgress(_ marks: [ReaderProgress.Mark], account: String) {
        guard storageAccount == account else { return }
        do { try database?.write(marks, key: .progress, account: account) }
        catch { storageMessage = "保存视频进度失败。本次进度可能无法恢复。" }
    }

    private func prepareProgress(viewerID: String?) {
        guard isLive, storageAccount == nil, let id = viewerID, ReaderMutation.validID(id) else { return }
        let session = generation
        do {
            let database = try database ?? ReaderDatabase.open()
            let records: [ReaderProgress.Mark] = try database.read(.progress, account: id) ?? []
            var restored = [ReaderLane: ReaderPosition]()
            for column in ReaderLane.allCases {
                restored[column] = try database.read(.position, account: id, lane: column)
            }
            self.database = database
            storageAccount = id
            cachedViewerID = id
            onViewerIDResolved?(id)
            positions = restored
            if recentSearches.isEmpty,
               let savedSearches: [String] = try? database.read(.searches, account: id),
               !savedSearches.isEmpty {
                recentSearches = savedSearches
            }
            if pinnedLists.isEmpty,
               let lists: [ReaderListSummary] = try? database.read(.pinnedLists, account: id),
               !lists.isEmpty {
                pinnedLists = lists
            }
            progress.attach(records) { [weak self] marks in
                guard let self, self.generation == session else { return }
                self.persistProgress(marks, account: id)
            }
        } catch {
            storageMessage = "读取进度失败。本次阅读进度仅在当前会话保留。"
        }
    }

    func choose(_ column: ReaderLane) {
        guard lane != column else { return }
        lane = column
        persist(column, key: .lane)
    }

    func position(in column: ReaderLane) -> ReaderPosition? { positions[column] }

    func remember(_ value: ReaderPosition, in column: ReaderLane) {
        guard positions[column] != value, value.y.isFinite, value.y >= 0 else { return }
        if column == .imported && filePosts[value.id] == nil { return }
        if column == .saved && !saved.contains(value.id) { return }
        positions[column] = value
        persist(value, key: .position, lane: column)
        if let feed = feed(for: column), timeline(for: feed).resumePostID != nil {
            updateTimeline(feed) { $0.resumePostID = nil }
        }
    }

    func dismissResume(in column: ReaderLane) {
        guard let feed = feed(for: column), timeline(for: feed).resumePostID != nil else { return }
        positions[column] = nil
        persist(Optional<ReaderPosition>.none, key: .position, lane: column)
        updateTimeline(feed) { $0.resumePostID = nil }
    }

    func resetProgress() throws {
        if let storageAccount { try database?.resetProgress(account: storageAccount) }
        progress.detach()
        positions.removeAll()
        // Disappearing old controllers and pending page loads must not rewrite the cleared progress.
        database = nil
        storageAccount = nil
        generation = UUID()
        dismissRefreshRecoveryBanner()
        cancelAllTimelines()
        cancelAllTranslations()
        loadingThreads.removeAll()
        loadingMoreThreads.removeAll()
        threadErrors.removeAll()
        threadMoreErrors.removeAll()
        threadGenerations.removeAll()
        loadedThreadSort.removeAll()
    }

    func bootstrapStatus() async -> ReaderBootstrapStatus? {
        guard let webSource = source as? ReaderXWebSource else { return nil }
        return await webSource.bootstrapStatus()
    }

    func clearBootstrapCache() async {
        guard let webSource = source as? ReaderXWebSource else { return }
        await webSource.clearBootstrapCache()
    }

    func resetForAccountSwitch(newAccount: String? = nil) {
        if let newAccount, !newAccount.isEmpty {
            account = newAccount
        }
        generation = UUID()
        dismissRefreshRecoveryBanner()
        cancelAllTimelines()
        cancelAllTranslations()
        progress.detach()
        writer?.reset()
        timelineCacheSaveTasks.values.forEach { $0.cancel() }
        timelineCacheSaveTasks.removeAll()
        timeline = ReaderTimeline()
        recommendedTimeline = ReaderTimeline()
        connectedPosts.removeAll()
        connectedPostOrder.removeAll()
        threads.removeAll()
        threadOrder.removeAll()
        translationOrder.removeAll()
        filteredCache.removeAll()
        autoTranslatedToday.removeAll()
        threadErrors.removeAll()
        threadMoreErrors.removeAll()
        threadGenerations.removeAll()
        loadedThreadSort.removeAll()
        loadingThreads.removeAll()
        loadingMoreThreads.removeAll()
        sections.removeAll()
        expandedFilteredEntries.removeAll()
        recentSearches.removeAll()
        saved.removeAll()
        positions.removeAll()
        database = nil
        storageAccount = nil
        cachedViewerID = nil
        isShowingCachedTimeline = false
        pinnedLists.removeAll()
        availableLists.removeAll()
        inFlightActions.removeAll()
        unreadNoticeCount = 0
        lastSeenNoticeID = nil
        replySort.removeAll()
        lastNetworkRecoveryAt = nil
        listRevision &+= 1
    }

    func fillGap(after entryID: String, in column: ReaderLane) async {
        guard let feed = feed(for: column) else { return }
        let state = timeline(for: feed)
        guard let cursor = state.gaps[entryID], !state.loadingGaps.contains(entryID) else { return }
        let session = generation
        updateTimeline(feed) { $0.loadingGaps.insert(entryID) }
        defer {
            if session == generation {
                updateTimeline(feed) { $0.loadingGaps.remove(entryID) }
            }
        }
        do {
            let loaded = try await readWithDeadline(timeout: .timedOut) { [source, account] in
                let page: ReaderPage
                switch feed {
                case .following: page = try await source.following(account: account, request: .older(cursor: cursor))
                case .recommended: page = try await source.recommended(account: account, request: .older(cursor: cursor))
                }
                return page
            }
            guard session == generation else { return }
            try updateTimeline(feed) {
                try $0.applyGap(loaded, afterEntryID: entryID, detectGaps: feed == .following)
            }
            if canBrowse { rememberPosts(loaded.posts) }
            else { listRevision &+= 1 }
        } catch {
            // Keep gap retryable on failure.
        }
    }

    func recoverAfterSignIn() async {
        guard isLive else { return }
        let currentViewer = try? await (source as? any ReaderViewer)?.viewerID()
        if let previousAccount = storageAccount,
           let currentViewer, currentViewer != previousAccount {
            resetForAccountSwitch()
            _ = await writer?.prepare()
            await start(lane)
            return
        }
        if storageAccount != nil, currentViewer == nil {
            resetForAccountSwitch()
        } else if currentViewer != nil {
            _ = await writer?.prepare()
        }
        cancelAllTimelines()
        storageAccount = nil
        loadingThreads.removeAll()
        loadingMoreThreads.removeAll()
        for (id, failure) in threadErrors where failure.needsSignIn {
            threadErrors.removeValue(forKey: id)
        }
        for (id, failure) in threadMoreErrors where failure.needsSignIn {
            threadMoreErrors.removeValue(forKey: id)
        }
        for feed in [ReaderFeed.following, .recommended] {
            updateTimeline(feed) { state in
                if state.failure?.needsSignIn == true {
                    state.failure = nil
                    state.failedRequest = nil
                    state.failedAt = nil
                    state.automaticRetryAt = nil
                    state.automaticBackoffUntil = nil
                }
            }
        }
        for (section, var state) in sections where state.failure?.needsSignIn == true {
            state.failure = nil
            state.failedMore = false
            state.loading = false
            state.loadingMore = false
            state.loaded = false
            sections[section] = state
        }
        if lane == .following || lane == .recommended {
            let state = state(for: lane)
            if state.entries.isEmpty {
                await start(lane)
            } else {
                await refresh(lane)
            }
        } else if canBrowse && (lane == .media || lane == .saved) {
            await browse(lane == .media ? .media : .bookmarks)
        }
    }

    func post(_ id: String) -> ReaderPost? {
        connectedPosts[id] ?? timeline.posts[id] ?? recommendedTimeline.posts[id] ?? filePosts[id] ?? samples?.posts[id]
    }

    var localPosts: [ReaderPost] {
        guard let samples else { return timeline.entries.compactMap { post($0.postID) } }
        let newest = timeline.entries.first?.id ?? "24"
        let start = samples.order.firstIndex(of: newest) ?? 3
        return samples.order[start...].compactMap { samples.posts[$0] }
    }

    func updateContentFilter(_ filter: ReaderContentFilter) {
        guard contentFilter != filter else { return }
        contentFilter = filter
        listRevision &+= 1
    }

    func toggleExpandedFilteredEntry(_ entryID: String) {
        if expandedFilteredEntries.contains(entryID) {
            expandedFilteredEntries.remove(entryID)
        } else {
            expandedFilteredEntries.insert(entryID)
        }
        listRevision &+= 1
    }

    func filterDisposition(for entry: ReaderEntry, in column: ReaderLane) -> ReaderContentFilter.Disposition {
        guard column == .following || column == .recommended,
              let post = post(entry.postID) else { return .show }
        return contentFilter.evaluate(
            post: post,
            sharedBy: entry.sharedBy,
            quoted: post.quotedID.flatMap { self.post($0) }
        )
    }

    func filteredEntries(in column: ReaderLane) -> [(entry: ReaderEntry, collapsedReason: String?)] {
        let raw = entries(in: column)
        if let cached = filteredCache[column],
           cached.revision == listRevision, cached.count == raw.count {
            return cached.rows
        }
        let rows: [(entry: ReaderEntry, collapsedReason: String?)]
        if (column == .following || column == .recommended), contentFilter.isActive {
            rows = raw.compactMap { entry in
                switch filterDisposition(for: entry, in: column) {
                case .show:
                    return (entry, nil)
                case .collapse(let reason):
                    return (entry, expandedFilteredEntries.contains(entry.id) ? nil : reason)
                case .hide:
                    return nil
                }
            }
        } else {
            rows = raw.map { ($0, nil) }
        }
        filteredCache[column] = (listRevision, raw.count, rows)
        return rows
    }

    func handleMemoryWarning() {
        ReaderRichText.clearCache()
        trimMemoryCaches(aggressive: true)
    }

    private func trimMemoryCaches(aggressive: Bool = false) {
        if aggressive {
            filteredCache.removeAll()
            // Trim distant entries on the inactive lane and drop unreferenced posts on both lanes.
            let trimFollowing = (lane != .following && !scrolling.contains(.following)) ? 200 : nil
            let trimRecommended = (lane != .recommended && !scrolling.contains(.recommended)) ? 200 : nil
            timeline.pruneMemory(capEntries: trimFollowing)
            recommendedTimeline.pruneMemory(capEntries: trimRecommended)
        } else {
            timeline.pruneMemory(capEntries: nil)
            recommendedTimeline.pruneMemory(capEntries: nil)
        }
        let maxConnected = aggressive ? 350 : 1200
        if connectedPosts.count > maxConnected {
            var protected = Set<String>()
            for e in timeline.entries { protected.insert(e.postID) }
            for e in recommendedTimeline.entries { protected.insert(e.postID) }
            var kept = [String]()
            var removeCount = connectedPosts.count - maxConnected
            for id in connectedPostOrder {
                if removeCount > 0, !protected.contains(id) {
                    connectedPosts.removeValue(forKey: id)
                    removeCount -= 1
                } else if connectedPosts[id] != nil {
                    kept.append(id)
                }
            }
            connectedPostOrder = kept
        }
        let maxThreads = aggressive ? 8 : 24
        while threadOrder.count > maxThreads {
            let evicted = threadOrder.removeFirst()
            if !loadingThreads.contains(evicted) {
                threads.removeValue(forKey: evicted)
                threadErrors.removeValue(forKey: evicted)
                threadMoreErrors.removeValue(forKey: evicted)
            }
        }
        let maxTranslations = aggressive ? 60 : 220
        while translationOrder.count > maxTranslations {
            let evicted = translationOrder.removeFirst()
            if translationTasks[evicted] == nil {
                translations.removeValue(forKey: evicted)
                hiddenTranslations.remove(evicted)
            }
        }
        let maxSections = aggressive ? 6 : 12
        if sections.count > maxSections {
            let inactive = sections.keys.filter { !($0 == .bookmarks || $0 == .notifications) }
            for key in inactive.prefix(sections.count - maxSections) {
                if sections[key]?.loading != true {
                    sections.removeValue(forKey: key)
                }
            }
        }
    }

    func entries(in column: ReaderLane) -> [ReaderEntry] {
        switch column {
        case .following: return timeline.entries
        case .recommended: return recommendedTimeline.entries
        case .media: return localPosts.filter { !$0.media.isEmpty }.map { ReaderEntry(id: $0.id, postID: $0.id) }
        case .saved: return saved.map { ReaderEntry(id: $0, postID: $0) }
        case .imported: return imported.map { ReaderEntry(id: "file:" + $0.id, postID: "file:" + $0.id) }
        }
    }

    func rememberSearch(_ query: String) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        let other = recentSearches.filter { $0.caseInsensitiveCompare(term) != .orderedSame }
        recentSearches = [term] + other.prefix(9)
        persistSearches()
    }

    func removeSearch(_ term: String) {
        recentSearches.removeAll { $0 == term }
        persistSearches()
    }

    func clearSearches() {
        recentSearches.removeAll()
        persistSearches()
    }

    private func persistSearches() {
        guard let storageAccount, ReaderMutation.validID(storageAccount) else { return }
        database?.writeDebounced(recentSearches, key: .searches, account: storageAccount)
    }

    // Search starts from what the reader already has. Opening the tab makes no live query.
    var suggestedAuthors: [ReaderPost.Author] {
        var seen = Set<String>()
        var authors = [ReaderPost.Author]()
        for feed in [timeline, recommendedTimeline] {
            for entry in feed.entries.prefix(40) {
                guard let author = post(entry.postID)?.author,
                      seen.insert(author.handle.lowercased()).inserted else { continue }
                authors.append(author)
                if authors.count == 6 { return authors }
            }
        }
        return authors
    }

    func search(_ query: String) -> [ReaderPost] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        var known = Set<String>()
        let extra = canBrowse ? recommendedTimeline.entries.compactMap { post($0.postID) } : []
        return (imported.map(\.post) + localPosts + extra).filter { known.insert($0.id).inserted }.filter {
            $0.text.localizedStandardContains(term) || $0.author.name.localizedStandardContains(term)
                || ("@" + $0.author.handle).localizedStandardContains(term)
        }
    }

    var notifications: [ReaderPost] {
        guard let samples else { return [] }
        return samples.posts.values.filter { item in
            guard item.author.handle != "yizhou",
                  let target = samples.parents[item.id] ?? item.quotedID else { return false }
            return samples.posts[target]?.author.handle == "yizhou"
        }.sorted { $0.publishedAt > $1.publishedAt }
    }

    private func setImports(_ rows: [ReaderImport]) {
        filePosts = Dictionary(rows.map { ("file:" + $0.id, $0.post) }, uniquingKeysWith: { first, _ in first })
        imported = rows
    }

    func addImports(_ rows: [ReaderImport]) throws {
        guard let database else { throw ReaderDatabase.Failure.storage }
        let combined = rows + imported
        guard combined.count <= 2000, try JSONEncoder().encode(combined).count <= ReaderImport.limit else {
            throw ReaderImport.Failure.size
        }
        guard Set(combined.map(\.id)).count == combined.count else { throw ReaderImport.Failure.duplicate }
        let ordered = combined.sorted { $0.publishedAt > $1.publishedAt }
        try database.write(ordered, key: .imported, account: account)
        setImports(ordered)
        choose(.imported)
    }

    func clearImports() throws {
        guard let database else { throw ReaderDatabase.Failure.storage }
        let remaining = saved.filter { filePosts[$0] == nil }
        try database.clearImports(account: account, remaining: remaining)
        threads = threads.filter { filePosts[$0.key] == nil }
        saved = remaining
        positions[.imported] = nil
        setImports([])
        if lane == .imported { choose(.recommended) }
    }

    func select(account: String) {
        writer?.reset()
        progress.detach()
        progress = ReaderProgress()
        storageAccount = !isLive && database != nil ? account : nil
        generation = UUID()
        scrolling.removeAll()
        listRevision &+= 1
        cancelAllTimelines()
        self.account = account
        timelineCacheSaveTasks.values.forEach { $0.cancel() }
        timelineCacheSaveTasks.removeAll()
        timeline = ReaderTimeline()
        recommendedTimeline = ReaderTimeline()
        threads.removeAll()
        threadOrder.removeAll()
        translationOrder.removeAll()
        filteredCache.removeAll()
        autoTranslatedToday.removeAll()
        sections.removeAll()
        clearSearches()
        connectedPosts.removeAll()
        connectedPostOrder.removeAll()
        loadingThreads.removeAll()
        loadingMoreThreads.removeAll()
        threadErrors.removeAll()
        threadMoreErrors.removeAll()
        threadGenerations.removeAll()
        loadedThreadSort.removeAll()
        cancelAllTranslations()
        expandedFilteredEntries.removeAll()
        saved.removeAll()
        positions.removeAll()
        lane = .recommended
        setImports([])
        restoreLocalState()
    }

    func toggleSaved(_ id: String) {
        guard post(id) != nil else { return }
        listRevision &+= 1
        if let index = saved.firstIndex(of: id) { saved.remove(at: index) }
        else { saved.insert(id, at: 0) }
        persist(saved, key: .bookmarks)
    }

    func refreshSaved() async {
        let session = generation
        for id in saved where !id.hasPrefix("file:") {
            guard generation == session, !Task.isCancelled else { return }
            guard saved.contains(id) else { continue }
            await loadThread(id)
            guard generation == session else { return }
            if let failure = threadErrors[id] {
                storageMessage = "收藏刷新中断，已保留原内容。\(failure.message)"
                return
            }
        }
    }

    func state(for column: ReaderLane) -> ReaderTimeline {
        switch column {
        case .following: return timeline
        case .recommended: return recommendedTimeline
        default: return ReaderTimeline()
        }
    }

    private func timeline(for feed: ReaderFeed) -> ReaderTimeline {
        switch feed {
        case .following: return timeline
        case .recommended: return recommendedTimeline
        }
    }

    @discardableResult
    private func updateTimeline<T>(_ feed: ReaderFeed,
                                   _ change: (inout ReaderTimeline) throws -> T) rethrows -> T {
        switch feed {
        case .following: return try change(&timeline)
        case .recommended: return try change(&recommendedTimeline)
        }
    }

    private func feed(for column: ReaderLane) -> ReaderFeed? {
        switch column {
        case .following: return .following
        case .recommended: return .recommended
        default: return nil
        }
    }

    func clearNewCount(_ column: ReaderLane = .following) {
        guard let feed = feed(for: column) else { return }
        if timeline(for: feed).newCount != 0 {
            updateTimeline(feed) {
                $0.newCount = 0
                $0.refreshedAt = nil
            }
        }
    }

    func start(_ column: ReaderLane = .following) async {
        guard let feed = feed(for: column) else { return }
        let state = timeline(for: feed)
        if !state.hasLoaded && state.failure == nil { await loadInitial(in: feed) }
    }

    private func loadInitial(in feed: ReaderFeed, automatic: Bool = false) async {
        guard timeline(for: feed).pending == nil else { return }
        let session = generation
        await fetch(.initial, in: feed, automatic: automatic)
        guard generation == session else { return }
        await resumeReading(in: feed, automatic: automatic)
    }

    private func resumeReading(in feed: ReaderFeed, automatic: Bool) async {
        let column: ReaderLane = feed == .following ? .following : .recommended
        guard isLive, storageAccount != nil, let target = positions[column] else { return }
        let session = generation
        let limit = target.searchLimit(in: column)
        while session == generation, !Task.isCancelled, lane == column,
              positions[column] == target, !scrolling.contains(column) {
            let state = timeline(for: feed)
            guard state.pending == nil, state.failure == nil,
                  !state.entries.contains(where: { $0.id == target.id }) else { return }
            if let reporter = source as? any ReaderRateLimitReporting,
               await reporter.shouldDeferBackgroundRequest(for: feed) {
                if let id = target.postID, ReaderMutation.validID(id) {
                    updateTimeline(feed) { $0.resumePostID = id }
                }
                return
            }
            guard state.olderPageCount < limit, let cursor = state.next else {
                if let id = target.postID, ReaderMutation.validID(id) {
                    updateTimeline(feed) { $0.resumePostID = id }
                }
                return
            }
            let beforeCount = state.olderPageCount
            await fetch(.older(cursor: cursor), in: feed, automatic: automatic, suppressRateLimitOverlay: true)
            if timeline(for: feed).olderPageCount == beforeCount {
                if timeline(for: feed).failure == nil,
                   let id = target.postID, ReaderMutation.validID(id) {
                    updateTimeline(feed) { $0.resumePostID = id }
                }
                return
            }
        }
    }

    func shouldDeferBackgroundRequest(for column: ReaderLane) async -> Bool {
        guard let feed = feed(for: column),
              let reporter = source as? any ReaderRateLimitReporting else { return false }
        return await reporter.shouldDeferBackgroundRequest(for: feed)
    }

    func isCoolingDown(for section: ReaderSection) async -> Bool {
        guard let reporter = source as? any ReaderRateLimitReporting else { return false }
        return await reporter.isCoolingDown(for: section)
    }

    func setScrolling(_ moving: Bool, in column: ReaderLane) {
        if moving { scrolling.insert(column) }
        else { scrolling.remove(column) }
    }

    enum Check { case visible, interval }

    // Called only while the live home page is foregrounded and the network path is satisfied.
    func checkTimeline(_ column: ReaderLane, on event: Check, now: Date = Date()) async {
        guard isLive, lane == column, !scrolling.contains(column), !Task.isCancelled,
              let feed = feed(for: column) else { return }
        let state = timeline(for: feed)
        guard state.pending == nil else { return }
        if let reporter = source as? any ReaderRateLimitReporting,
           await reporter.shouldDeferBackgroundRequest(for: feed) {
            return
        }
        if let backoffUntil = state.automaticBackoffUntil, now < backoffUntil {
            return
        }
        if let failure = state.failure {
            guard [.offline, .timedOut, .networkTimeout].contains(failure),
                  let failedAt = state.failedAt else { return }
            // A path can recover before the failed request finishes. Allow one delayed retry
            // even without another path callback. Repeated visibility changes are throttled.
            if let last = state.automaticRetryAt {
                guard event == .visible, now.timeIntervalSince(last) >= 60 else { return }
            } else if event == .interval && now.timeIntervalSince(failedAt) < 15 { return }
            updateTimeline(feed) { $0.automaticRetryAt = now }
            await retry(column, automatic: true)
            return
        }
        if event == .interval && refreshPolicy.skipPeriodicWhenUnread && state.newCount > 0 {
            return
        }
        let minInterval = event == .visible ? refreshPolicy.visibleInterval : refreshPolicy.periodicInterval
        guard let checked = state.checkedAt,
              now.timeIntervalSince(checked) >= minInterval else { return }
        let request = (state.hasLoaded ? state.entries.first : nil).map { ReaderRequest.newer(than: $0.id, cursor: state.top) } ?? .initial
        await fetch(request, in: feed, automatic: true, now: now)
    }

    func refresh(_ column: ReaderLane = .following) async {
        guard let feed = feed(for: column) else { return }
        let state = timeline(for: feed)
        guard state.hasLoaded, state.failure != .invalidCursor, let first = state.entries.first else {
            return await fetch(.initial, in: feed)
        }
        await fetch(.newer(than: first.id, cursor: state.top), in: feed)
    }

    func more(_ column: ReaderLane = .following) async {
        guard let feed = feed(for: column) else { return }
        let state = timeline(for: feed)
        guard let cursor = state.next, state.failure == nil else { return }
        await fetch(.older(cursor: cursor), in: feed)
    }

    func retry(_ column: ReaderLane = .following, automatic: Bool = false) async {
        guard let feed = feed(for: column) else { return }
        let state = timeline(for: feed)
        guard state.pending == nil, let request = state.failedRequest else { return }
        let session = generation
        if state.failure == .invalidCursor { await refresh(column) }
        else if request == .initial { await loadInitial(in: feed, automatic: automatic) }
        else {
            await fetch(request, in: feed, automatic: automatic)
            if case .older = request, session == generation {
                await resumeReading(in: feed, automatic: automatic)
            }
        }
    }

    func cancelTimeline(_ column: ReaderLane = .following) {
        guard let feed = feed(for: column) else { return }
        pendingPages.removeValue(forKey: feed)?.finish(throwing: ReaderFailure.cancelled)
    }

    private func cancelAllTimelines() {
        for feed in [ReaderFeed.following, .recommended] {
            pendingPages.removeValue(forKey: feed)?.finish(throwing: ReaderFailure.cancelled)
            updateTimeline(feed) { $0.pending = nil }
        }
    }

    // A source may stay suspended even after cancellation. Give each request its
    // own one-shot stream so a timeout can release the UI without joining it.
    private func readWithDeadline<Value: Sendable>(
        register: ((AsyncThrowingStream<Value, Error>.Continuation) -> Void)? = nil,
        timeout: ReaderFailure = .networkTimeout,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let (pages, result) = AsyncThrowingStream<Value, Error>.makeStream()
        register?(result)
        let worker = Task {
            do {
                try Task.checkCancellation()
                result.yield(try await operation())
                result.finish()
            } catch {
                result.finish(throwing: error)
            }
        }
        let deadline = Task { [pageTimeout] in
            try await Task.sleep(for: pageTimeout)
            result.finish(throwing: timeout)
        }
        defer {
            worker.cancel()
            deadline.cancel()
        }
        var iterator = pages.makeAsyncIterator()
        guard let page = try await iterator.next() else { throw CancellationError() }
        return page
    }

    private func readPage(_ request: ReaderRequest, in feed: ReaderFeed) async throws -> LoadedPage {
        // Include identity lookup in the same cancellation, timeout and account boundary as the page.
        let identity = storageAccount == nil && request == .initial ? source as? any ReaderViewer : nil
        return try await readWithDeadline(register: { self.pendingPages[feed] = $0 }, timeout: .timedOut) {
            [source, account] in
            let viewerID = try? await identity?.viewerID()
            try Task.checkCancellation()
            let page: ReaderPage
            switch feed {
            case .following: page = try await source.following(account: account, request: request)
            case .recommended: page = try await source.recommended(account: account, request: request)
            }
            return LoadedPage(page: page, viewerID: viewerID)
        }
    }

    static func shouldArchiveSnapshot(
        prior: [ReaderHomeSnapshotEntry],
        next: [ReaderHomeSnapshotEntry]
    ) -> Bool {
        guard !prior.isEmpty, !next.isEmpty else { return false }
        let old = prior.map(\.post.id)
        let fresh = next.map(\.post.id)
        return !old.starts(with: fresh) && !fresh.starts(with: old)
    }

    func topSnapshotEntries(for feed: ReaderFeed, limit: Int = 15) -> [ReaderHomeSnapshotEntry] {
        guard limit > 0 else { return [] }
        let state = timeline(for: feed)
        var result = [ReaderHomeSnapshotEntry]()
        var seen = Set<String>()
        for entry in state.entries {
            guard seen.insert(entry.postID).inserted,
                  let post = state.posts[entry.postID] ?? connectedPosts[entry.postID] else { continue }
            result.append(ReaderHomeSnapshotEntry(post: post, sharedBy: entry.sharedBy))
            if result.count >= limit { break }
        }
        return result
    }

    func currentHomeSnapshotEntries(limit: Int = 15) -> [ReaderHomeSnapshotEntry] {
        if let activeFeed = feed(for: lane) {
            let items = topSnapshotEntries(for: activeFeed, limit: limit)
            if !items.isEmpty { return items }
        }
        let fallbackFeeds: [ReaderFeed] = lane == .following ? [.recommended, .following] : [.following, .recommended]
        for fallback in fallbackFeeds {
            let items = topSnapshotEntries(for: fallback, limit: limit)
            if !items.isEmpty { return items }
        }
        return []
    }

    func dismissRefreshRecoveryBanner() {
        refreshRecoveryBannerTask?.cancel()
        refreshRecoveryBannerTask = nil
        refreshRecoveryBanner = nil
    }

    private func showRefreshRecoveryBanner(count: Int, lane: ReaderLane) {
        guard count > 0 else { return }
        refreshRecoveryBannerTask?.cancel()
        let banner = ReaderRefreshRecoveryBanner(count: count, lane: lane)
        refreshRecoveryBanner = banner
        refreshRecoveryBannerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self else { return }
            if self.refreshRecoveryBanner?.id == banner.id {
                self.refreshRecoveryBanner = nil
            }
        }
    }

    private func fetch(
        _ request: ReaderRequest,
        in feed: ReaderFeed,
        automatic: Bool = false,
        suppressRateLimitOverlay: Bool = false,
        now: Date = Date()
    ) async {
        guard timeline(for: feed).pending == nil else { return }
        let session = generation
        let previous = (timeline(for: feed).failure, timeline(for: feed).failedRequest, timeline(for: feed).failedAt)
        let isNewerRequest: Bool
        if case .newer = request { isNewerRequest = true } else { isNewerRequest = false }
        let shouldConsiderSnapshot = request == .initial || (isNewerRequest && !automatic)
        let priorSnapshotEntries = shouldConsiderSnapshot ? topSnapshotEntries(for: feed, limit: 15) : []
        let wasShowingCached = isShowingCachedTimeline
        updateTimeline(feed) {
            $0.pending = request
            $0.failure = nil
            $0.failedRequest = nil
            $0.failedAt = nil
            if !automatic {
                $0.automaticRetryAt = nil
                $0.automaticBackoffUntil = nil
            }
        }
        defer {
            if session == generation {
                pendingPages.removeValue(forKey: feed)
                updateTimeline(feed) { $0.pending = nil }
            }
        }
        do {
            let loaded = try await readPage(request, in: feed)
            guard session == generation else { return }
            guard pendingPages[feed] != nil, !Task.isCancelled else { throw CancellationError() }
            let page = loaded.page
            if let id = loaded.viewerID, let storageAccount, id != storageAccount { throw ReaderFailure.forbidden }
            try updateTimeline(feed) {
                try $0.apply(page, request: request, detectGaps: feed == .following)
                $0.automaticRetryAt = nil
                $0.automaticBackoffUntil = nil
                let column: ReaderLane = feed == .following ? .following : .recommended
                if $0.resumePostID != nil, let target = positions[column],
                   page.entries.contains(where: { $0.id == target.id }) { $0.resumePostID = nil }
            }
            if !priorSnapshotEntries.isEmpty {
                let afterSnapshotEntries = topSnapshotEntries(for: feed, limit: 15)
                if Self.shouldArchiveSnapshot(prior: priorSnapshotEntries, next: afterSnapshotEntries) {
                    let capture = ReaderHomeSnapshotCapture(
                        feed: feed,
                        entries: priorSnapshotEntries,
                        capturedAt: now
                    )
                    if onHomeSnapshotCaptured?(capture) == true, (!automatic || wasShowingCached) {
                        let column: ReaderLane = feed == .following ? .following : .recommended
                        showRefreshRecoveryBanner(count: priorSnapshotEntries.count, lane: column)
                    }
                }
            }
            prepareProgress(viewerID: loaded.viewerID)
            if isShowingCachedTimeline { isShowingCachedTimeline = false }
            if canBrowse { rememberPosts(page.posts) }
            else { listRevision &+= 1 }
            // Timeline cache only persists the top 100 entries; avoid redundant SQLite rewrites on every older page.
            switch request {
            case .initial, .newer:
                scheduleTimelineCacheSave(for: feed)
            case .older:
                if timeline(for: feed).entries.count <= 100 {
                    scheduleTimelineCacheSave(for: feed)
                }
            }
            if samples != nil, feed == .following,
               let first = timeline.entries.first, let last = timeline.entries.last {
                persist(ReaderWindow(newest: first.id, oldest: last.id), key: .window)
            }
        } catch {
            guard session == generation else { return }
            let mapped = Task.isCancelled ? ReaderFailure.cancelled : ReaderFailure(error)
            updateTimeline(feed) {
                if automatic, Task.isCancelled {
                    ($0.failure, $0.failedRequest, $0.failedAt) = previous
                    $0.automaticRetryAt = nil
                    return
                }
                if (automatic || suppressRateLimitOverlay), mapped == .limited, !$0.entries.isEmpty {
                    // Never disrupt an already-loaded timeline with a rate-limit banner from
                    // background polling or speculative cold-start resume chasing.
                    ($0.failure, $0.failedRequest, $0.failedAt) = previous
                    $0.automaticBackoffUntil = now.addingTimeInterval(max(120, refreshPolicy.visibleInterval))
                    return
                }
                $0.failedRequest = request
                $0.failure = mapped
                $0.failedAt = Date()
            }
        }
    }

    private func rememberPosts(_ posts: [ReaderPost], partial: Bool = false) {
        listRevision &+= 1
        for var post in posts where !post.id.hasPrefix("file:") {
            if partial, let current = self.post(post.id) {
                post = post.fillingSearchGaps(from: current)
            }
            if connectedPosts[post.id] == nil {
                connectedPostOrder.append(post.id)
            }
            connectedPosts[post.id] = post
        }
        trimMemoryCaches()
    }

    func browse(_ section: ReaderSection, more: Bool = false, initial: Bool = false) async {
        guard let source = source as? any ReaderBrowseSource else { return }
        var state = sections[section] ?? ReaderSectionState()
        guard !state.loading, !(initial && state.loaded), !more || state.next != nil else { return }
        if !more && !initial, case .profile(let handle, _) = section,
           let reporter = source as? any ReaderRateLimitReporting {
            await reporter.invalidateProfileCache(handle: handle)
        }
        let session = generation
        let cursor = more ? state.next : nil
        state.loading = true
        state.loadingMore = more
        state.failure = nil
        sections[section] = state
        do {
            let page = try await readWithDeadline {
                try await source.browse(section, cursor: cursor)
            }
            guard generation == session else { return }
            try Task.checkCancellation()
            var seen = Set(more ? state.ids : [])
            let fresh = page.posts.map(\.id).filter { seen.insert($0).inserted }
            var knownNotices = Set(more ? state.notices.map(\.id) : [])
            let notices = page.notices.filter { knownNotices.insert($0.id).inserted }
            var seenHandles = Set(more ? state.accounts.map { $0.handle.lowercased() } : [])
            let freshAccounts = page.accounts.filter { seenHandles.insert($0.handle.lowercased()).inserted }
            // A terminal page can echo the last cursor or emit a fresh empty cursor with no entries.
            // Preserve advancing cursors on sparse client-filtered home media pages when raw tweets exist.
            var next = page.next
            switch section {
            case .search, .bookmarks, .bookmarkSearch, .profile, .list:
                if page.posts.isEmpty { next = nil }
            case .media:
                if page.posts.isEmpty && page.references.isEmpty { next = nil }
            case .followers, .following:
                if page.accounts.isEmpty { next = nil }
            case .notifications:
                if page.notices.isEmpty { next = nil }
            case .accounts, .explore:
                next = nil
            }
            if let cursor, next == cursor, fresh.isEmpty, notices.isEmpty, freshAccounts.isEmpty {
                next = nil
            }
            if let next, next.isEmpty || next == cursor || (more && state.consumed.contains(next)) {
                throw ReaderFailure.invalidCursor
            }
            if case .search = section {
                rememberPosts(page.references + page.posts, partial: true)
            } else {
                rememberPosts(page.references + page.posts)
            }
            state.ids = (more ? state.ids : []) + fresh
            state.accounts = (more ? state.accounts : []) + freshAccounts
            state.searchScope = page.searchScope
            state.notices = (more ? state.notices : []) + notices
            if more {
                var seenTrendIDs = Set(state.trends.map(\.id))
                state.trends += page.trends.filter { seenTrendIDs.insert($0.id).inserted }
            } else {
                state.trends = page.trends
            }
            if !page.lists.isEmpty {
                state.lists = page.lists
            }
            state.profile = page.profile ?? (more ? state.profile : nil)
            state.profileDetails = page.profileDetails ?? (more ? state.profileDetails : nil)
            if section == .notifications && !more, let newestID = state.notices.first?.id {
                if let lastSeen = lastSeenNoticeID {
                    if let idx = state.notices.firstIndex(where: { $0.id == lastSeen }) {
                        unreadNoticeCount = idx
                    } else {
                        unreadNoticeCount = min(state.notices.count, 99)
                    }
                } else {
                    lastSeenNoticeID = newestID
                }
            }
            if let cursor { state.consumed.insert(cursor) }
            else { state.consumed.removeAll() }
            state.next = next
            state.loaded = true
            state.failedMore = false
            state.updated = Date()
        } catch {
            guard generation == session else { return }
            if !Task.isCancelled {
                state.failure = ReaderFailure(error)
                state.failedMore = more
            }
        }
        state.loading = false
        state.loadingMore = false
        sections[section] = state
    }

    func loadThread(_ id: String, sort: ReaderReplySort? = nil, freshWithin: TimeInterval? = nil) async {
        if let sort { replySort[id] = sort }
        let activeSort = replySort[id] ?? .relevance
        if let local = filePosts[id] {
            threads[id] = ReaderThread(post: local)
            return
        }
        if let freshWithin, freshWithin > 0,
           let existing = threads[id],
           threadErrors[id] == nil,
           loadedThreadSort[id] == activeSort,
           let checkedAt = existing.checkedAt,
           Date().timeIntervalSince(checkedAt) < freshWithin {
            return
        }
        guard !id.hasPrefix("file:"), (isLive || threads[id] == nil),
              loadingThreads.insert(id).inserted else { return }
        let session = generation
        let token = UUID()
        threadGenerations[id] = token
        threadErrors[id] = nil
        threadMoreErrors[id] = nil
        loadingMoreThreads.remove(id)
        defer { if session == generation { loadingThreads.remove(id) } }
        do {
            var value = try await readWithDeadline { [source, account] in
                if activeSort == .relevance {
                    return try await source.thread(account: account, postID: id)
                }
                return try await source.thread(account: account, postID: id, sort: activeSort)
            }
            guard session == generation, threadGenerations[id] == token else { return }
            try Task.checkCancellation()
            guard value.post.id == id else { throw ReaderFailure.malformed }
            value.compare(with: threads[id])
            let all = value.references + value.otherPosts + value.ancestors + value.replies + [value.post]
            storeThreadPosts(all)
            if threads[id] == nil { threadOrder.append(id) }
            threads[id] = value
            loadedThreadSort[id] = activeSort
            trimMemoryCaches()
        } catch {
            guard session == generation, threadGenerations[id] == token else { return }
            threadErrors[id] = ReaderFailure(error)
        }
    }

    func loadMoreReplies(_ id: String) async {
        guard !id.hasPrefix("file:"), !loadingThreads.contains(id),
              let existing = threads[id], let cursor = existing.next, !cursor.isEmpty,
              loadingMoreThreads.insert(id).inserted else { return }
        let activeSort = replySort[id] ?? .relevance
        let session = generation
        let token = threadGenerations[id] ?? {
            let created = UUID()
            threadGenerations[id] = created
            return created
        }()
        threadMoreErrors[id] = nil
        defer {
            if session == generation, threadGenerations[id] == token {
                loadingMoreThreads.remove(id)
            }
        }
        do {
            let page = try await readWithDeadline { [source, account] in
                if activeSort == .relevance {
                    return try await source.threadMore(account: account, postID: id, cursor: cursor)
                }
                return try await source.threadMore(account: account, postID: id, cursor: cursor, sort: activeSort)
            }
            guard session == generation, threadGenerations[id] == token else { return }
            try Task.checkCancellation()
            var updated = threads[id] ?? existing
            let merged = try updated.append(page, cursor: cursor)
            storeThreadPosts(merged)
            threads[id] = updated
        } catch {
            guard session == generation, threadGenerations[id] == token else { return }
            if !Task.isCancelled {
                threadMoreErrors[id] = ReaderFailure(error)
            }
        }
    }

    private func storeThreadPosts(_ all: [ReaderPost]) {
        guard !all.isEmpty else { return }
        if canBrowse { rememberPosts(all) }
        else {
            listRevision &+= 1
            for post in all {
                if timeline.posts[post.id] != post { timeline.posts[post.id] = post }
                if recommendedTimeline.posts[post.id] != post {
                    recommendedTimeline.posts[post.id] = post
                }
            }
        }
    }

    func toggleTranslation(for post: ReaderPost) {
        guard let translator else { return }
        let text = post.readingText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let postID = post.id
        switch translations[postID] {
        case .translated:
            if hiddenTranslations.contains(postID) { hiddenTranslations.remove(postID) }
            else { hiddenTranslations.insert(postID) }
            listRevision &+= 1
            return
        case .loading:
            return
        case .failed, nil:
            break
        }
        hiddenTranslations.remove(postID)
        translations[postID] = .loading
        listRevision &+= 1
        let session = generation
        translationTasks[postID]?.cancel()
        translationTasks[postID] = Task { @MainActor [weak self] in
            do {
                let result = try await translator.translate(text: text)
                guard let self, self.generation == session, !Task.isCancelled else { return }
                self.translations[postID] = .translated(text: result.text, provider: result.provider)
                if !self.translationOrder.contains(postID) { self.translationOrder.append(postID) }
                self.trimMemoryCaches()
                self.listRevision &+= 1
                self.translationTasks.removeValue(forKey: postID)
            } catch is CancellationError {
                guard let self, self.generation == session else { return }
                if case .loading = self.translations[postID] {
                    self.translations.removeValue(forKey: postID)
                    self.listRevision &+= 1
                }
                self.translationTasks.removeValue(forKey: postID)
            } catch {
                guard let self, self.generation == session, !Task.isCancelled else { return }
                let message = (error as? LocalizedError)?.errorDescription ?? ReaderFailure(error).message
                self.translations[postID] = .failed(message)
                self.listRevision &+= 1
                self.translationTasks.removeValue(forKey: postID)
            }
        }
    }

    func cancelTranslation(_ postID: String) {
        translationTasks.removeValue(forKey: postID)?.cancel()
        if case .loading = translations[postID] {
            translations.removeValue(forKey: postID)
            listRevision &+= 1
        }
    }

    private func cancelAllTranslations() {
        for task in translationTasks.values { task.cancel() }
        translationTasks.removeAll()
        translations.removeAll()
        hiddenTranslations.removeAll()
    }

    // MARK: - Per-Post Optimistic Interactions (Session Direct)

    func showFeedback(_ message: String, isError: Bool = false) {
        feedbackClearTask?.cancel()
        actionFeedback = ReaderActionFeedback(message: message, isError: isError)
        feedbackClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(isError ? 3200 : 2000))
            if !Task.isCancelled { self?.actionFeedback = nil }
        }
    }

    private func mutateStoredPost(_ postID: String, transform: (inout ReaderPost) -> Void) {
        var changed = false
        if var p = timeline.posts[postID] {
            transform(&p)
            timeline.posts[postID] = p
            changed = true
        }
        if var p = recommendedTimeline.posts[postID] {
            transform(&p)
            recommendedTimeline.posts[postID] = p
            changed = true
        }
        if var p = connectedPosts[postID] {
            transform(&p)
            connectedPosts[postID] = p
            changed = true
        }
        if let thread = threads[postID] {
            var p = thread.post
            transform(&p)
            threads[postID] = ReaderThread(
                post: p,
                ancestors: thread.ancestors,
                replies: thread.replies,
                otherPosts: thread.otherPosts,
                references: thread.references,
                next: thread.next,
                checkedAt: thread.checkedAt,
                freshReplies: thread.freshReplies,
                newlyVisibleReplies: thread.newlyVisibleReplies
            )
            changed = true
        }
        for (tid, existing) in threads where tid != postID {
            var updated = existing
            var touched = false
            for idx in updated.ancestors.indices where updated.ancestors[idx].id == postID {
                transform(&updated.ancestors[idx]); touched = true
            }
            for idx in updated.replies.indices where updated.replies[idx].id == postID {
                transform(&updated.replies[idx]); touched = true
            }
            if touched {
                threads[tid] = updated
                changed = true
            }
        }
        if changed { listRevision &+= 1 }
    }

    func toggleLikeOptimistic(_ post: ReaderPost) async -> Bool {
        let key = "like.\(post.id)"
        guard ReaderMutation.validID(post.id), let writer, inFlightActions.insert(key).inserted else { return false }
        defer { inFlightActions.remove(key) }
        let prevLiked = post.liked ?? false
        let prevCount = post.likeCount
        let nextLiked = !prevLiked
        let nextCount = prevCount.map { max(0, $0 + (nextLiked ? 1 : -1)) }
        mutateStoredPost(post.id) {
            $0.liked = nextLiked
            $0.likeCount = nextCount
        }
        do {
            _ = try await writer.submitDirect(.like(post.id, nextLiked))
            return true
        } catch {
            mutateStoredPost(post.id) {
                $0.liked = prevLiked
                $0.likeCount = prevCount
            }
            let msg = (error as? ReaderWriteError)?.message ?? "点赞操作失败，已恢复原状态"
            showFeedback(msg, isError: true)
            return false
        }
    }

    func toggleRepostOptimistic(_ post: ReaderPost) async -> Bool {
        let key = "repost.\(post.id)"
        guard ReaderMutation.validID(post.id), let writer, inFlightActions.insert(key).inserted else { return false }
        defer { inFlightActions.remove(key) }
        let prevReposted = post.reposted ?? false
        let prevCount = post.repostCount
        let nextReposted = !prevReposted
        let nextCount = prevCount.map { max(0, $0 + (nextReposted ? 1 : -1)) }
        mutateStoredPost(post.id) {
            $0.reposted = nextReposted
            $0.repostCount = nextCount
        }
        do {
            _ = try await writer.submitDirect(.repost(post.id, nextReposted))
            showFeedback(nextReposted ? "已转发" : "已取消转发")
            return true
        } catch {
            mutateStoredPost(post.id) {
                $0.reposted = prevReposted
                $0.repostCount = prevCount
            }
            let msg = (error as? ReaderWriteError)?.message ?? "转发操作失败，已恢复原状态"
            showFeedback(msg, isError: true)
            return false
        }
    }

    func toggleBookmarkOptimistic(_ post: ReaderPost) async -> Bool {
        let key = "bookmark.\(post.id)"
        guard ReaderMutation.validID(post.id), let writer, inFlightActions.insert(key).inserted else { return false }
        defer { inFlightActions.remove(key) }
        let prevBookmarked = post.bookmarked ?? false
        let nextBookmarked = !prevBookmarked
        mutateStoredPost(post.id) {
            $0.bookmarked = nextBookmarked
        }
        do {
            _ = try await writer.submitDirect(.bookmark(post.id, nextBookmarked))
            showFeedback(nextBookmarked ? "已加入 X 书签" : "已移出 X 书签")
            return true
        } catch {
            mutateStoredPost(post.id) {
                $0.bookmarked = prevBookmarked
            }
            let msg = (error as? ReaderWriteError)?.message ?? "书签操作失败，已恢复原状态"
            showFeedback(msg, isError: true)
            return false
        }
    }

    func votePollOptimistic(_ post: ReaderPost, choice: Int) async -> Bool {
        guard let poll = post.poll, !poll.isFinal, poll.selectedChoice == nil,
              let cardURI = poll.cardURI, let cardName = poll.cardName,
              ReaderMutation.validID(post.id), let writer else { return false }
        let key = "poll.\(post.id)"
        guard inFlightActions.insert(key).inserted else { return false }
        defer { inFlightActions.remove(key) }
        let prevPoll = poll
        let updatedChoices = poll.choices.map { item in
            ReaderPost.Poll.Choice(id: item.id, label: item.label, count: item.id == choice ? item.count + 1 : item.count)
        }
        let optimisticPoll = ReaderPost.Poll(
            choices: updatedChoices,
            isFinal: poll.isFinal,
            endsAt: poll.endsAt,
            selectedChoice: choice,
            cardURI: poll.cardURI,
            cardName: poll.cardName
        )
        mutateStoredPost(post.id) { $0.poll = optimisticPoll }
        do {
            _ = try await writer.submitDirect(.votePoll(tweetID: post.id, cardURI: cardURI, cardName: cardName, choice: choice))
            showFeedback("投票已提交")
            return true
        } catch {
            mutateStoredPost(post.id) { $0.poll = prevPoll }
            let msg = (error as? ReaderWriteError)?.message ?? "投票失败，请稍后重试"
            showFeedback(msg, isError: true)
            return false
        }
    }

    func deleteOwnPost(_ post: ReaderPost) async -> Bool {
        let key = "delete.\(post.id)"
        guard ReaderMutation.validID(post.id), let writer, inFlightActions.insert(key).inserted else { return false }
        defer { inFlightActions.remove(key) }
        do {
            _ = try await writer.submitDirect(.deletePost(post.id))
            timeline.entries.removeAll { $0.postID == post.id }
            timeline.posts.removeValue(forKey: post.id)
            recommendedTimeline.entries.removeAll { $0.postID == post.id }
            recommendedTimeline.posts.removeValue(forKey: post.id)
            connectedPosts.removeValue(forKey: post.id)
            threads.removeValue(forKey: post.id)
            for (sec, var state) in sections {
                let before = state.ids.count
                state.ids.removeAll { $0 == post.id }
                if state.ids.count != before { sections[sec] = state }
            }
            listRevision &+= 1
            showFeedback("帖子已删除")
            return true
        } catch {
            let msg = (error as? ReaderWriteError)?.message ?? "删除帖子失败"
            showFeedback(msg, isError: true)
            return false
        }
    }

    func toggleFollowOptimistic(userID: String, handle: String, currentlyFollowing: Bool) async -> Bool {
        let key = "follow.\(userID)"
        guard ReaderMutation.validID(userID), let writer, inFlightActions.insert(key).inserted else { return false }
        defer { inFlightActions.remove(key) }
        let nextFollowing = !currentlyFollowing
        func updateProfileSections(following: Bool, delta: Int) {
            for (sec, var state) in sections {
                guard case .profile(let h, _) = sec,
                      let target = h, target.caseInsensitiveCompare(handle) == .orderedSame,
                      var details = state.profileDetails else { continue }
                details.isFollowing = following
                if let count = details.followers { details.followers = max(0, count + delta) }
                state.profileDetails = details
                sections[sec] = state
            }
        }
        updateProfileSections(following: nextFollowing, delta: nextFollowing ? 1 : -1)
        do {
            _ = try await writer.submitDirect(.follow(userID, nextFollowing))
            await (source as? any ReaderRateLimitReporting)?.invalidateProfileCache(handle: handle)
            showFeedback(nextFollowing ? "已关注 @\(handle)" : "已取消关注 @\(handle)")
            return true
        } catch {
            updateProfileSections(following: currentlyFollowing, delta: nextFollowing ? -1 : 1)
            let msg = (error as? ReaderWriteError)?.message ?? "关注操作失败"
            showFeedback(msg, isError: true)
            return false
        }
    }

    func publishThread(_ payloads: [ReaderComposePayload]) async throws -> [String] {
        guard let writer, !payloads.isEmpty else { throw ReaderWriteError.authorization }
        var createdIDs = [String]()
        var previousID: String? = payloads.first?.replyTo
        for (index, rawPayload) in payloads.enumerated() {
            var payload = rawPayload
            if index > 0 {
                payload.replyTo = previousID
                payload.quoteID = nil
            }
            guard let id = try await writer.submitDirect(.publishRich(payload)),
                  ReaderMutation.validID(id) else {
                throw ReaderWriteError.unknown
            }
            createdIDs.append(id)
            previousID = id
        }
        showFeedback(payloads.count > 1 ? "已发布 \(payloads.count) 条串推" : "发布成功")
        return createdIDs
    }

    // MARK: - Pinned Lists

    func loadOwnedLists() async {
        guard let browseSource = source as? any ReaderBrowseSource, !loadingLists else { return }
        loadingLists = true
        defer { loadingLists = false }
        do {
            let lists = try await readWithDeadline {
                try await browseSource.ownedLists()
            }
            availableLists = lists
        } catch {
            // Keep existing lists on transient failure.
        }
    }

    func togglePinnedList(_ list: ReaderListSummary) {
        if let idx = pinnedLists.firstIndex(where: { $0.id == list.id }) {
            pinnedLists.remove(at: idx)
        } else if pinnedLists.count < 8 {
            pinnedLists.append(list)
        }
        if let storageAccount, ReaderMutation.validID(storageAccount) {
            database?.writeDebounced(pinnedLists, key: .pinnedLists, account: storageAccount)
        }
    }

    func isListPinned(_ listID: String) -> Bool {
        pinnedLists.contains(where: { $0.id == listID })
    }

    // MARK: - Auto-Translate on Dwell & Unread Notifications & Network Recovery

    func shouldOfferTranslation(for post: ReaderPost) -> Bool {
        guard canTranslate else { return false }
        let text = post.readingText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        return ReaderLanguageDetector.needsTranslation(
            text: text,
            hintCode: post.languageCode,
            targetLanguage: autoTranslateConfig.targetLanguage
        )
    }

    func autoTranslateIfNeeded(for post: ReaderPost) {
        guard autoTranslateConfig.enabled, canTranslate, translations[post.id] == nil else { return }
        guard !(translator?.isCoolingDown ?? false), translationTasks.count < 2 else { return }
        let text = post.readingText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard shouldOfferTranslation(for: post) else { return }
        let filterLang = autoTranslateConfig.sourceLanguageFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !filterLang.isEmpty {
            let detected = post.languageCode?.lowercased() ?? ReaderLanguageDetector.detectLanguage(of: text) ?? ""
            if !detected.hasPrefix(filterLang) { return }
        }
        let today = Self.dayKey()
        if autoTranslateDateKey != today {
            autoTranslateDateKey = today
            autoTranslatedToday.removeAll()
        }
        guard autoTranslatedToday.count < max(1, autoTranslateConfig.dailyQuota) else { return }
        guard autoTranslatedToday.insert(post.id).inserted else { return }
        toggleTranslation(for: post)
    }

    private static func dayKey() -> String {
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month, .day], from: Date())
        return "\(comps.year ?? 0)-\(comps.month ?? 0)-\(comps.day ?? 0)"
    }

    func markNotificationsRead() {
        unreadNoticeCount = 0
        if let newest = sections[.notifications]?.notices.first?.id {
            lastSeenNoticeID = newest
        }
    }

    func handleNetworkRestored(now: Date = Date()) async {
        guard isLive else { return }
        if let last = lastNetworkRecoveryAt, now.timeIntervalSince(last) < 5 {
            return
        }
        lastNetworkRecoveryAt = now
        // Only actively retry the currently visible lane; clear stale offline flags on background
        // sections so they reload lazily if and when the user actually visits them.
        if lane == .following && timeline.failure == .offline {
            await retry(.following, automatic: true)
        } else if lane == .recommended && recommendedTimeline.failure == .offline {
            await retry(.recommended, automatic: true)
        } else if canBrowse && lane == .media, let state = sections[.media], state.failure == .offline {
            await browse(.media, more: state.failedMore)
        } else if canBrowse && lane == .saved, let state = sections[.bookmarks], state.failure == .offline {
            await browse(.bookmarks, more: state.failedMore)
        }
        for (sec, var state) in sections where state.failure == .offline {
            if (lane == .media && sec == .media) || (lane == .saved && sec == .bookmarks) {
                continue
            }
            state.failure = nil
            state.failedMore = false
            if state.ids.isEmpty && state.accounts.isEmpty && state.notices.isEmpty && state.trends.isEmpty {
                state.loaded = false
            }
            sections[sec] = state
        }
    }
}
