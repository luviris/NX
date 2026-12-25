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
    func fillingSearchGaps(from previous: ReaderPost) -> ReaderPost {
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
    var fallbackURL: URL? = nil
}

/// Pure-Foundation URL mapper for temporary web fallback when native mode hits an error.
enum ReaderWebFallback {
    static let homeURL = URL(string: "https://x.com/home") ?? URL(fileURLWithPath: "/")

    private static func cleanHandle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "@ \t\n\r"))
        guard !trimmed.isEmpty, trimmed.count <= 30,
              trimmed.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else {
            return nil
        }
        return trimmed
    }

    static func url(for lane: ReaderLane) -> URL {
        switch lane {
        case .following, .recommended, .media, .imported:
            return homeURL
        case .saved:
            return URL(string: "https://x.com/i/bookmarks") ?? homeURL
        }
    }

    static func url(forPostID id: String, permalink: URL? = nil) -> URL {
        if let permalink, ReaderXRoute.parse(permalink) != nil {
            return permalink
        }
        if ReaderMutation.validID(id), let url = URL(string: "https://x.com/i/status/\(id)") {
            return url
        }
        return homeURL
    }

    static func url(forHandle handle: String) -> URL {
        guard let clean = cleanHandle(handle), let url = URL(string: "https://x.com/\(clean)") else {
            return homeURL
        }
        return url
    }

    static func url(for section: ReaderSection) -> URL {
        switch section {
        case .media:
            return homeURL
        case .bookmarks, .bookmarkSearch:
            return URL(string: "https://x.com/i/bookmarks") ?? homeURL
        case .notifications:
            return URL(string: "https://x.com/notifications") ?? homeURL
        case .explore:
            return URL(string: "https://x.com/explore") ?? homeURL
        case .list(let id, _):
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, trimmed.allSatisfy(\.isNumber),
               let url = URL(string: "https://x.com/i/lists/\(trimmed)") {
                return url
            }
            return URL(string: "https://x.com/i/lists") ?? homeURL
        case .search(let query, let order):
            var comps = URLComponents(string: "https://x.com/search")
            var items = [URLQueryItem(name: "q", value: query)]
            if order == .latest {
                items.append(URLQueryItem(name: "f", value: "live"))
            }
            comps?.queryItems = items
            return comps?.url ?? (URL(string: "https://x.com/search") ?? homeURL)
        case .accounts(let query):
            var comps = URLComponents(string: "https://x.com/search")
            comps?.queryItems = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "f", value: "user")
            ]
            return comps?.url ?? (URL(string: "https://x.com/search") ?? homeURL)
        case .profile(let handle, let tab):
            guard let clean = cleanHandle(handle) else { return homeURL }
            let suffix: String
            switch tab {
            case .posts: suffix = ""
            case .replies: suffix = "/with_replies"
            case .media: suffix = "/media"
            case .likes: suffix = "/likes"
            }
            return URL(string: "https://x.com/\(clean)\(suffix)") ?? homeURL
        case .followers(let handle, _):
            guard let clean = cleanHandle(handle) else { return homeURL }
            return URL(string: "https://x.com/\(clean)/followers") ?? homeURL
        case .following(let handle, _):
            guard let clean = cleanHandle(handle) else { return homeURL }
            return URL(string: "https://x.com/\(clean)/following") ?? homeURL
        }
    }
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
    var consumed = Set<String>()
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

    /// Whether temporarily opening X web fallback can help recover from this failure.
    var supportsWebFallback: Bool {
        switch self {
        case .offline, .cancelled:
            return false
        case .timedOut, .networkTimeout, .forbidden, .limited, .unavailable, .malformed, .invalidCursor, .sample:
            return true
        }
    }

    var message: String {
        switch self {
        case .offline: return nxL("网络已断开")
        case .timedOut: return nxL("等待时间线超时")
        case .networkTimeout: return nxL("网络请求超时")
        case .cancelled: return nxL("加载已取消")
        case .forbidden: return nxL("需要登录 X 账号或重新验证")
        case .limited: return nxL("请求过于频繁，请稍后再试")
        case .unavailable: return nxL("暂时无法读取内容")
        case .malformed: return nxL("内容格式异常")
        case .invalidCursor: return nxL("分页没有进展，请下拉刷新")
        case .sample: return nxL("模拟加载失败")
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
    var failedAt: Date?
    var automaticRetryAt: Date?
    var automaticBackoffUntil: Date?
    var resumePostID: String?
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
