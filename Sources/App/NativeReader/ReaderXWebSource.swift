import Foundation

/// Cookies from the active NX web account. Never persisted by this type.
struct ReaderXWebSession: Sendable {
    let cookieHeader: String
    let csrfToken: String
    let userID: String?
}

protocol ReaderXWebSessionProviding: Sendable {
    func session() async -> ReaderXWebSession?
}

protocol ReaderXWebTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct ReaderXWebURLSessionTransport: ReaderXWebTransport, @unchecked Sendable {
    private let fallbackSession: URLSession
    private let sessionProvider: (@Sendable () -> URLSession)?

    init(timeout: TimeInterval = 30, sessionProvider: (@Sendable () -> URLSession)? = nil) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        fallbackSession = URLSession(configuration: config)
        self.sessionProvider = sessionProvider
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let activeSession = sessionProvider?() ?? fallbackSession
        let (data, response) = try await activeSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ReaderFailure.unavailable }
        return (data, http)
    }
}

enum ReaderXWebCookieSelection {
    /// Prefer a complete pair from one web origin; never combine x.com and twitter.com cookies.
    static func sessionCookies(from cookies: [HTTPCookie], now: Date = Date()) -> [String: HTTPCookie]? {
        for host in ["x.com", "twitter.com"] {
            var selected: [String: HTTPCookie] = [:]
            for cookie in cookies {
                let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                guard domain == host, cookie.expiresDate.map({ $0 > now }) ?? true, !cookie.value.isEmpty else { continue }
                if selected[cookie.name] == nil || cookie.path == "/" {
                    selected[cookie.name] = cookie
                }
            }
            if selected["auth_token"] != nil, selected["ct0"] != nil { return selected }
        }
        return nil
    }
}

enum ReaderXWebRegistryParser {
    static func isValidQueryID(_ value: String) -> Bool {
        (16...64).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func scriptURLs(in text: String) -> [URL] {
        guard let base = URL(string: "https://abs.twimg.com/x-web/x-web/") else { return [] }
        var found = [URL]()
        var seen = Set<URL>()
        let patterns = [
            #"https://abs\.twimg\.com/[A-Za-z0-9_./~-]+\.js"#,
            #"(?:\./)?assets/[A-Za-z0-9_-]+\.js"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in regex.matches(in: text, range: range) {
                guard let value = Range(match.range, in: text) else { continue }
                let raw = String(text[value])
                let url: URL?
                if raw.hasPrefix("https://") {
                    url = URL(string: raw)
                } else {
                    url = URL(string: raw, relativeTo: base)?.absoluteURL
                }
                guard let url, url.scheme == "https", url.host == "abs.twimg.com",
                      seen.insert(url).inserted else { continue }
                found.append(url)
            }
        }
        return found.enumerated().sorted {
            let left = priority($0.element.lastPathComponent)
            let right = priority($1.element.lastPathComponent)
            return left == right ? $0.offset < $1.offset : left < right
        }.map(\.element)
    }

    private static func priority(_ name: String) -> Int {
        if name.contains("entry-client") { return 0 }
        if name.hasPrefix("startup") { return 1 }
        if name.hasPrefix("main.") || name.hasPrefix("api.") || name.hasPrefix("ondemand") { return 2 }
        return 3
    }

    static func queryIDs(in script: String) -> [String: String] {
        let between = #"\s*,\s*(?:["'`]?operationType["'`]?\s*:\s*["'`](?:query|mutation|subscription)["'`]\s*,\s*)?"#
        let patterns = [
            (#"(?<![\w$])["'`]?queryId["'`]?\s*:\s*["'`]([A-Za-z0-9_-]{16,64})["'`]"# + between + #"["'`]?operationName["'`]?\s*:\s*["'`]([A-Za-z0-9_]+)["'`]"#, 1, 2),
            (#"(?<![\w$])["'`]?operationName["'`]?\s*:\s*["'`]([A-Za-z0-9_]+)["'`]"# + between + #"["'`]?queryId["'`]?\s*:\s*["'`]([A-Za-z0-9_-]{16,64})["'`]"#, 2, 1),
            (#"(?<![\w$])["'`]?id["'`]?\s*:\s*["'`]([A-Za-z0-9_-]{16,64})["'`]\s*,\s*(?:["'`]?metadata["'`]?\s*:\s*\{[^{}]*\}\s*,\s*)?["'`]?name["'`]?\s*:\s*["'`]([A-Za-z0-9_]+)["'`]"#, 1, 2)
        ]
        let fullRange = NSRange(script.startIndex..<script.endIndex, in: script)
        var operations: [String: String] = [:]
        for (pattern, idIndex, nameIndex) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: script, range: fullRange) {
                guard let idRange = Range(match.range(at: idIndex), in: script),
                      let nameRange = Range(match.range(at: nameIndex), in: script) else { continue }
                operations[String(script[nameRange])] = String(script[idRange])
            }
        }
        return operations
    }

    static func bearer(in script: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"AAAAAAAAAAAAAAAAAAAA[A-Za-z0-9%._-]{40,}"#) else {
            return nil
        }
        let range = NSRange(script.startIndex..<script.endIndex, in: script)
        guard let match = regex.firstMatch(in: script, range: range),
              let value = Range(match.range, in: script) else { return nil }
        return String(script[value])
    }

    static func isValidIdentifier(_ value: String, maxLength: Int = 160) -> Bool {
        (2...maxLength).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95
        }
    }

    /// Extract GraphQL feature names reported in "The following features cannot be null: ...".
    static func missingFeatures(in object: [String: Any]?) -> [String] {
        guard let errors = object?["errors"] as? [[String: Any]], !errors.isEmpty,
              let regex = try? NSRegularExpression(
                pattern: #"features\s+cannot\s+be\s+null\s*:\s*([^\n;]+)"#,
                options: [.caseInsensitive]
              ) else { return [] }
        var found = [String]()
        var seen = Set<String>()
        for error in errors {
            guard let message = error["message"] as? String else { continue }
            let range = NSRange(message.startIndex..<message.endIndex, in: message)
            for match in regex.matches(in: message, range: range) {
                guard match.numberOfRanges > 1,
                      let listRange = Range(match.range(at: 1), in: message) else { continue }
                for part in message[listRange].split(separator: ",") {
                    let key = part.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "\"'`.)")))
                    if isValidIdentifier(key, maxLength: 120), seen.insert(key).inserted {
                        found.append(key)
                    }
                }
            }
        }
        return found
    }

    /// Extract missing required Relay boolean variables from GraphQL validation errors.
    static func missingBooleanVariables(in object: [String: Any]?) -> [String] {
        guard let errors = object?["errors"] as? [[String: Any]], !errors.isEmpty,
              let regex = try? NSRegularExpression(
                pattern: #"Variable\s+"?\$?([A-Za-z0-9_]{2,160})"?\s+of\s+required\s+type\s+"?Boolean!"?\s+was\s+not\s+provided"#,
                options: [.caseInsensitive]
              ) else { return [] }
        var found = [String]()
        var seen = Set<String>()
        for error in errors {
            guard let message = error["message"] as? String else { continue }
            let range = NSRange(message.startIndex..<message.endIndex, in: message)
            for match in regex.matches(in: message, range: range) {
                guard match.numberOfRanges > 1,
                      let nameRange = Range(match.range(at: 1), in: message) else { continue }
                let key = String(message[nameRange])
                if isValidIdentifier(key, maxLength: 160), seen.insert(key).inserted {
                    found.append(key)
                }
            }
        }
        return found
    }

    static func mergedFeaturesJSON(base: String, extras: [String: Bool]) -> String {
        guard !extras.isEmpty,
              let data = base.data(using: .utf8),
              var map = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return base
        }
        var changed = false
        for (key, value) in extras where isValidIdentifier(key, maxLength: 120) && map[key] == nil {
            map[key] = value
            changed = true
        }
        guard changed,
              let encoded = try? JSONSerialization.data(withJSONObject: map, options: [.sortedKeys]),
              let string = String(data: encoded, encoding: .utf8) else {
            return base
        }
        return string
    }
}

struct ReaderXWebRegistry: Codable, Equatable, Sendable {
    var queryIDs: [String: String]
    var bearer: String?
    var syncedAt: Date?
    var extraFeatures: [String: Bool]
    var extraVariables: [String: [String: Bool]]

    init(
        queryIDs: [String: String],
        bearer: String?,
        syncedAt: Date?,
        extraFeatures: [String: Bool] = [:],
        extraVariables: [String: [String: Bool]] = [:]
    ) {
        self.queryIDs = queryIDs
        self.bearer = bearer
        self.syncedAt = syncedAt
        self.extraFeatures = extraFeatures
        self.extraVariables = extraVariables
    }
}

protocol ReaderXWebRegistryStoring: Sendable {
    func loadRegistry() -> ReaderXWebRegistry?
    func saveRegistry(_ registry: ReaderXWebRegistry?)
}

/// Atomic disk cache for public X web GraphQL query IDs, feature flags and transaction key.
/// Never stores cookies, session tokens, user IDs or user content.
final class ReaderXWebBootstrapCache: ReaderXWebRegistryStoring, ReaderXWebTransactionStoring, @unchecked Sendable {
    private struct Payload: Codable {
        var version: Int = 1
        var registry: ReaderXWebRegistry?
        var transaction: ReaderXWebTransactionSnapshot?
    }

    private let url: URL
    private let lock = NSLock()
    private var payload: Payload

    init(url: URL) {
        self.url = url
        self.payload = Self.readPayload(from: url) ?? Payload()
    }

    static func openDefault() -> ReaderXWebBootstrapCache? {
        let fm = FileManager.default
        guard let base = try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return nil }
        let directory = base.appendingPathComponent("NXReader", isDirectory: true)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var dirURL = directory
            try? dirURL.setResourceValues(values)
        } catch {
            return nil
        }
        return ReaderXWebBootstrapCache(url: directory.appendingPathComponent("xweb-bootstrap-v1.json"))
    }

    func loadRegistry() -> ReaderXWebRegistry? {
        lock.lock()
        defer { lock.unlock() }
        return payload.registry
    }

    func saveRegistry(_ registry: ReaderXWebRegistry?) {
        lock.lock()
        payload.registry = registry
        let snapshot = payload
        lock.unlock()
        writePayload(snapshot)
    }

    func loadTransactionSnapshot() -> ReaderXWebTransactionSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return payload.transaction
    }

    func saveTransactionSnapshot(_ snapshot: ReaderXWebTransactionSnapshot?) {
        lock.lock()
        payload.transaction = snapshot
        let current = payload
        lock.unlock()
        writePayload(current)
    }

    func clear() {
        lock.lock()
        payload = Payload()
        lock.unlock()
        try? FileManager.default.removeItem(at: url)
    }

    private static func readPayload(from url: URL) -> Payload? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(Payload.self, from: data),
              decoded.version == 1 else { return nil }
        return decoded
    }

    private func writePayload(_ snapshot: Payload) {
        if snapshot.registry == nil && snapshot.transaction == nil {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(snapshot) else { return }
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic])
        var fileURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? fileURL.setResourceValues(values)
    }
}

struct ReaderXWebSessionWriter: ReaderWriteTransport {
    let user: String
    private let source: ReaderXWebSource

    init(user: String, source: ReaderXWebSource) {
        self.user = user
        self.source = source
    }

    func submit(_ action: ReaderMutation) async throws -> String? {
        try await source.submitSessionMutation(action)
    }
}

actor ReaderXWebSource: ReaderBrowseSource, ReaderViewer, ReaderSessionWriteProviding, ReaderMediaUploading {
    private static let userAgent: String = {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let major = max(17, os.majorVersion)
        let minor = max(0, os.minorVersion)
        return "Mozilla/5.0 (iPhone; CPU iPhone OS \(major)_\(minor) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(major).\(minor) Mobile/15E148 Safari/604.1"
    }()

    private static var clientLanguage: String {
        let preferred = Locale.preferredLanguages.first?.lowercased() ?? "zh-cn"
        if preferred.hasPrefix("zh-hant") || preferred.hasPrefix("zh-tw") || preferred.hasPrefix("zh-hk") {
            return "zh-tw"
        }
        if preferred.hasPrefix("zh") { return "zh-cn" }
        let code = preferred.split(separator: "-").first.map(String.init) ?? "en"
        return code.isEmpty ? "en" : code
    }

    private static let coreOperations: Set<String> = [
        "HomeLatestTimeline", "HomeTimeline", "TweetDetail",
        "UserByRestId", "UserByScreenName", "UserTweets",
        "UserRepliesTimeline", "UserMedia", "Likes",
        "Bookmarks", "SearchByRawQuery"
    ]

    private static let defaultQueryIDs: [String: String] = [
        "HomeLatestTimeline": "lAKISuk_McyDUlhS2Zmv4A",
        "HomeTimeline": "Dw2wl35E3OV4X6UlEAf0bg",
        "TweetDetail": "97JF30KziU00483E_8elBA",
        "UserByRestId": "mxaYWwt52eAb6OAzYHMVzg",
        "UserByScreenName": "AMIBMjtxEEATh4z8V9GtRg",
        "UserTweets": "mN2hRhHZqFTDnh7vOo1O7A",
        "UserTweetsAndReplies": "JttRpZ1SFc67ffAiIdivOw",
        "UserRepliesTimeline": "h-KouIis2bIeU7N4KW99sw",
        "UserMedia": "o3AFZstutfMe1EMu7T_Rqg",
        "Likes": "T3d9dQSqYsXq277yhUgNJQ",
        "Bookmarks": "-o3LMml9J5Q8INq3-2dxlw",
        "SearchByRawQuery": "4wKDHuoq6WAjrJg21z5VAg",
        "FavoriteTweet": "lI07N6Otwv1PhnEgXILM7A",
        "UnfavoriteTweet": "ZYKSe-w7KEslx3Jh4gwBtg",
        "CreateRetweet": "ojPdsZsimiJrUGLR1sjUtA",
        "DeleteRetweet": "iQtK4dl5hBmXewYZuEOKVw",
        "CreateBookmark": "aoDbu3RHznuiSkQ9aNM67Q",
        "DeleteBookmark": "Wlmlj2-xzyS1GN3a6cj-mQ",
        "CreateTweet": "a1p9RWpkYKBjWv_I3WzS-A",
        "DeleteTweet": "VaenaVgh5q5ih7kvyVjgtg",
        "ListLatestTweetsTimeline": "2TemLyqrMpTeAmysdbnVqw",
        "ListsManagementPageTimeline": "R6o3R_S8_j44hF2-r-c0-A",
        "Followers": "gC_lyAxZOptAMWOAW5zesw",
        "Following": "t-BPOrgpBjcmJboRmFX_EA",
        "BookmarkSearchTimeline": "6u3-b5qK50hF6c5H4L1k0A",
        "ExplorePage": "kheq_s7x8s5m1t0h4x2c3A"
    ]

    private static let timelineFeatures = #"{"rweb_video_screen_enabled":false,"rweb_cashtags_enabled":true,"profile_label_improvements_pcf_label_in_post_enabled":true,"responsive_web_profile_redirect_enabled":true,"rweb_tipjar_consumption_enabled":false,"verified_phone_label_enabled":false,"creator_subscriptions_tweet_preview_api_enabled":true,"responsive_web_graphql_timeline_navigation_enabled":true,"responsive_web_graphql_exclude_directive_enabled":true,"responsive_web_graphql_skip_user_profile_image_extensions_enabled":false,"premium_content_api_read_enabled":false,"communities_web_enable_tweet_community_results_fetch":true,"c9s_tweet_anatomy_moderator_badge_enabled":true,"responsive_web_grok_analyze_button_fetch_trends_enabled":false,"responsive_web_grok_analyze_post_followups_enabled":true,"rweb_cashtags_composer_attachment_enabled":true,"responsive_web_jetfuel_frame":true,"rweb_sports_post_context_enabled":true,"x_elections_post_context_enabled":true,"responsive_web_grok_share_attachment_enabled":true,"responsive_web_grok_annotations_enabled":true,"articles_preview_enabled":true,"responsive_web_edit_tweet_api_enabled":true,"rweb_conversational_replies_downvote_enabled":false,"graphql_is_translatable_rweb_tweet_is_translatable_enabled":true,"view_counts_everywhere_api_enabled":true,"longform_notetweets_consumption_enabled":true,"responsive_web_twitter_article_tweet_consumption_enabled":true,"content_disclosure_indicator_enabled":true,"content_disclosure_ai_generated_indicator_enabled":true,"responsive_web_grok_show_grok_translated_post":true,"responsive_web_grok_analysis_button_from_backend":true,"post_ctas_fetch_enabled":true,"freedom_of_speech_not_reach_fetch_enabled":true,"standardized_nudges_misinfo":true,"tweet_with_visibility_results_prefer_gql_limited_actions_policy_enabled":true,"longform_notetweets_rich_text_read_enabled":true,"longform_notetweets_inline_media_enabled":true,"responsive_web_nested_quote_preview_enabled":true,"responsive_web_grok_image_annotation_enabled":true,"responsive_web_grok_imagine_annotation_enabled":true,"responsive_web_made_on_x_label_enabled":false,"responsive_web_grok_community_note_auto_translation_is_enabled":true,"responsive_web_enhance_cards_enabled":false,"rweb_video_timestamps_enabled":true,"tweet_awards_web_tipping_enabled":false,"tweetypie_unmention_optimization_enabled":true,"responsive_web_media_download_video_enabled":false}"#

    private static let tweetFieldToggles =
        #"{"withArticleRichContentState":true,"withArticlePlainText":false,"withGrokAnalyze":false,"withDisallowedReplyControls":false}"#

    private let sessions: any ReaderXWebSessionProviding
    private let transport: any ReaderXWebTransport
    private let transactionID: (@Sendable (String, String) async -> String?)?
    private let storage: (any ReaderXWebRegistryStoring)?
    private let registryLifetime: TimeInterval
    private let onTransactionSnapshot: (@Sendable (ReaderXWebTransactionSnapshot) async -> Void)?
    private let onInvalidateTransaction: (@Sendable () async -> Void)?
    private let diagnostics: (any ReaderDiagnosticsReporting)?
    private var registry: ReaderXWebRegistry
    private var refreshTask: Task<ReaderXWebRegistry, Error>?
    private var seenTweetIDs = [ReaderFeed: [String]]()
    private var seenTweetIDSets = [ReaderFeed: Set<String>]()
    private var rateLimitedUntil = [String: Date]()
    private var activeUserID: String?
    private enum SearchError: Error { case endpointMissing }
    private struct HTTPFailure: Error {
        let failure: ReaderFailure
        let status: Int
    }

    private static func isUnavailableOrNotFound(_ error: Error) -> Bool {
        if let http = error as? HTTPFailure {
            return http.status == 404 || http.failure == .unavailable
        }
        return (error as? ReaderFailure) == .unavailable
    }

    init(
        sessions: any ReaderXWebSessionProviding,
        transport: any ReaderXWebTransport = ReaderXWebURLSessionTransport(),
        queryIDs: [String: String] = [:],
        bearer: String? = nil,
        transactionID: (@Sendable (String, String) async -> String?)? = nil,
        storage: (any ReaderXWebRegistryStoring)? = nil,
        registryLifetime: TimeInterval = 24 * 3600,
        onTransactionSnapshot: (@Sendable (ReaderXWebTransactionSnapshot) async -> Void)? = nil,
        onInvalidateTransaction: (@Sendable () async -> Void)? = nil,
        diagnostics: (any ReaderDiagnosticsReporting)? = nil
    ) {
        self.sessions = sessions
        self.transport = transport
        self.transactionID = transactionID
        self.storage = storage
        self.registryLifetime = registryLifetime
        self.onTransactionSnapshot = onTransactionSnapshot
        self.onInvalidateTransaction = onInvalidateTransaction
        self.diagnostics = diagnostics
        var seeded = Self.defaultQueryIDs
        var resolvedBearer = bearer
        var resolvedSyncedAt: Date? = bearer == nil ? nil : Date()
        var extraFeatures: [String: Bool] = [:]
        var extraVariables: [String: [String: Bool]] = [:]
        if let cached = storage?.loadRegistry() {
            for (name, value) in cached.queryIDs where ReaderXWebRegistryParser.isValidQueryID(value) {
                seeded[name] = value
            }
            if resolvedBearer == nil, let cachedBearer = cached.bearer, !cachedBearer.isEmpty {
                resolvedBearer = cachedBearer
                resolvedSyncedAt = cached.syncedAt
            }
            for (key, value) in cached.extraFeatures where ReaderXWebRegistryParser.isValidIdentifier(key, maxLength: 120) {
                extraFeatures[key] = value
            }
            for (op, vars) in cached.extraVariables {
                let filtered = vars.filter { ReaderXWebRegistryParser.isValidIdentifier($0.key, maxLength: 160) }
                if !filtered.isEmpty { extraVariables[op] = filtered }
            }
        }
        for (name, value) in queryIDs where ReaderXWebRegistryParser.isValidQueryID(value) {
            seeded[name] = value
        }
        registry = ReaderXWebRegistry(
            queryIDs: seeded,
            bearer: resolvedBearer,
            syncedAt: resolvedSyncedAt,
            extraFeatures: extraFeatures,
            extraVariables: extraVariables
        )
    }

    func resetSession() {
        activeUserID = nil
        seenTweetIDs.removeAll()
        seenTweetIDSets.removeAll()
        rateLimitedUntil.removeAll()
    }

    func clearBootstrapCache() async {
        registry = ReaderXWebRegistry(queryIDs: Self.defaultQueryIDs, bearer: nil, syncedAt: nil)
        storage?.saveRegistry(nil)
        await onInvalidateTransaction?()
    }

    func bootstrapStatus() -> ReaderBootstrapStatus {
        ReaderBootstrapStatus(
            cached: registry.bearer != nil && registry.syncedAt != nil,
            syncedAt: registry.syncedAt,
            operationCount: registry.queryIDs.count,
            extraFeatureCount: registry.extraFeatures.count
        )
    }

    private func tracked<Value>(
        _ operation: ReaderDiagnosticOperation,
        body: () async throws -> Value
    ) async throws -> Value {
        let started = ProcessInfo.processInfo.systemUptime
        do {
            let value = try await body()
            let elapsed = Int(max(0, ProcessInfo.processInfo.systemUptime - started) * 1000)
            diagnostics?.record(operation: operation, elapsedMs: elapsed, outcome: .succeeded(cacheHit: false))
            return value
        } catch let http as HTTPFailure {
            let elapsed = Int(max(0, ProcessInfo.processInfo.systemUptime - started) * 1000)
            diagnostics?.record(operation: operation, elapsedMs: elapsed,
                                outcome: .failed(failure: http.failure, http: http.status, error: nil))
            throw http.failure
        } catch {
            let elapsed = Int(max(0, ProcessInfo.processInfo.systemUptime - started) * 1000)
            let failure = ReaderFailure(error)
            if failure == .cancelled {
                diagnostics?.record(operation: operation, elapsedMs: elapsed, outcome: .cancelled)
            } else {
                diagnostics?.record(operation: operation, elapsedMs: elapsed,
                                    outcome: .failed(failure: failure, http: nil, error: error))
            }
            throw error
        }
    }

    func following(account: String, request: ReaderRequest) async throws -> ReaderPage {
        try await tracked(.following) {
            try await timeline(.following, account: account, request: request)
        }
    }

    func recommended(account: String, request: ReaderRequest) async throws -> ReaderPage {
        try await tracked(.recommended) {
            try await timeline(.recommended, account: account, request: request)
        }
    }

    private func timeline(_ feed: ReaderFeed, account: String,
                          request: ReaderRequest) async throws -> ReaderPage {
        let session = try await requireSession()
        var variables: [String: Any] = [
            "count": 20,
            "includePromotedContent": false,
            "latestControlAvailable": true,
            "requestContext": "launch",
            "withCommunity": true
        ]
        let seen = seenTweetIDs[feed] ?? []
        switch request {
        case .initial:
            break
        case .newer(_, let cursor):
            variables["requestContext"] = "ptr"
            if let cursor, !cursor.isEmpty { variables["cursor"] = cursor }
            if !seen.isEmpty { variables["seenTweetIds"] = seen }
        case .older(let cursor):
            variables["cursor"] = cursor
            variables["requestContext"] = "scroll"
        }
        let operation = feed == .following ? "HomeLatestTimeline" : "HomeTimeline"
        let payload = try await graphQL(
            operation: operation,
            variables: variables,
            features: Self.timelineFeatures,
            fieldToggles: nil,
            session: session
        )
        let page = try ReaderXWebParsing.homePage(from: payload)
        if case .initial = request {
            seenTweetIDs[feed] = []
            seenTweetIDSets[feed] = []
        }
        recordSeen(page.entries, in: feed)
        return page
    }

    private func recordSeen(_ entries: [ReaderEntry], in feed: ReaderFeed) {
        var ids = seenTweetIDs[feed] ?? []
        var known = seenTweetIDSets[feed] ?? []
        for entry in entries where known.insert(entry.postID).inserted {
            ids.append(entry.postID)
        }
        let overflow = ids.count - 1500
        if overflow > 0 {
            for id in ids.prefix(overflow) { known.remove(id) }
            ids.removeFirst(overflow)
        }
        seenTweetIDs[feed] = ids
        seenTweetIDSets[feed] = known
    }

    func thread(account: String, postID: String) async throws -> ReaderThread {
        try await thread(account: account, postID: postID, sort: .relevance)
    }

    func thread(account: String, postID: String, sort: ReaderReplySort) async throws -> ReaderThread {
        try await tracked(.thread) {
            let session = try await requireSession()
            let payload = try await graphQL(
                operation: "TweetDetail",
                variables: threadVariables(postID: postID, cursor: nil, sort: sort),
                features: Self.timelineFeatures,
                fieldToggles: Self.tweetFieldToggles,
                session: session
            )
            return try ReaderXWebParsing.thread(from: payload, postID: postID)
        }
    }

    func threadMore(account: String, postID: String, cursor: String) async throws -> ReaderThreadPage {
        try await threadMore(account: account, postID: postID, cursor: cursor, sort: .relevance)
    }

    func threadMore(account: String, postID: String, cursor: String, sort: ReaderReplySort) async throws -> ReaderThreadPage {
        try await tracked(.threadMore) {
            let session = try await requireSession()
            let payload = try await graphQL(
                operation: "TweetDetail",
                variables: threadVariables(postID: postID, cursor: cursor, sort: sort),
                features: Self.timelineFeatures,
                fieldToggles: Self.tweetFieldToggles,
                session: session
            )
            return try ReaderXWebParsing.threadPage(from: payload, postID: postID)
        }
    }

    private func threadVariables(postID: String, cursor: String?, sort: ReaderReplySort = .relevance) -> [String: Any] {
        var variables: [String: Any] = [
            "focalTweetId": postID,
            "with_rux_injections": false,
            "rankingMode": sort.rawValue,
            "includePromotedContent": false,
            "withCommunity": true,
            "withQuickPromoteEligibilityTweetFields": false,
            "withBirdwatchNotes": true,
            "withVoice": true
        ]
        if let cursor, !cursor.isEmpty {
            variables["cursor"] = cursor
            variables["referrer"] = "tweet"
        }
        return variables
    }

    nonisolated func makeSessionWriteTransport(userID: String) -> (any ReaderWriteTransport)? {
        guard ReaderMutation.validID(userID) else { return nil }
        return ReaderXWebSessionWriter(user: userID, source: self)
    }

    func submitSessionMutation(_ action: ReaderMutation) async throws -> String? {
        try await tracked(.write) {
            let session = try await requireSession()
            do {
                switch action {
                case .like(let id, let add):
                    guard ReaderMutation.validID(id) else { throw ReaderWriteError.invalid }
                    _ = try await graphQL(
                        operation: add ? "FavoriteTweet" : "UnfavoriteTweet",
                        variables: ["tweet_id": id],
                        features: nil,
                        fieldToggles: nil,
                        session: session,
                        forcePOST: true
                    )
                    return nil
                case .repost(let id, let add):
                    guard ReaderMutation.validID(id) else { throw ReaderWriteError.invalid }
                    let op = add ? "CreateRetweet" : "DeleteRetweet"
                    let vars: [String: Any] = add
                        ? ["tweet_id": id, "dark_request": false]
                        : ["source_tweet_id": id, "dark_request": false]
                    _ = try await graphQL(operation: op, variables: vars, features: nil, fieldToggles: nil, session: session, forcePOST: true)
                    return nil
                case .bookmark(let id, let add):
                    guard ReaderMutation.validID(id) else { throw ReaderWriteError.invalid }
                    _ = try await graphQL(
                        operation: add ? "CreateBookmark" : "DeleteBookmark",
                        variables: ["tweet_id": id],
                        features: nil,
                        fieldToggles: nil,
                        session: session,
                        forcePOST: true
                    )
                    return nil
                case .deletePost(let id):
                    guard ReaderMutation.validID(id) else { throw ReaderWriteError.invalid }
                    _ = try await graphQL(
                        operation: "DeleteTweet",
                        variables: ["tweet_id": id, "dark_request": false],
                        features: nil,
                        fieldToggles: nil,
                        session: session,
                        forcePOST: true
                    )
                    return nil
                case .follow(let targetUserID, let add):
                    guard ReaderMutation.validID(targetUserID) else { throw ReaderWriteError.invalid }
                    let current = try await ensureRegistry(session: session, force: false)
                    guard let bearer = current.bearer,
                          let endpoint = URL(string: add
                            ? "https://api.x.com/1.1/friendships/create.json"
                            : "https://api.x.com/1.1/friendships/destroy.json") else {
                        throw ReaderWriteError.unknown
                    }
                    let formBody = Data("include_profile_interstitial_type=1&skip_status=true&user_id=\(targetUserID)".utf8)
                    var req = await authorizedRequest(endpoint, method: "POST", body: formBody, bearer: bearer, session: session)
                    req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                    let (_, resp) = try await transport.send(req)
                    try mapWriteStatus(resp.statusCode)
                    return nil
                case .votePoll(let tweetID, let cardURI, let cardName, let choice):
                    guard ReaderMutation.validID(tweetID), !cardURI.isEmpty, (1...4).contains(choice) else {
                        throw ReaderWriteError.invalid
                    }
                    let current = try await ensureRegistry(session: session, force: false)
                    guard let bearer = current.bearer,
                          let endpoint = URL(string: "https://caps.x.com/v2/capi/passthrough/1") else {
                        throw ReaderWriteError.unknown
                    }
                    var comps = URLComponents()
                    comps.queryItems = [
                        URLQueryItem(name: "twitter:string:card_uri", value: cardURI),
                        URLQueryItem(name: "twitter:long:original_tweet_id", value: tweetID),
                        URLQueryItem(name: "twitter:string:response_card_name", value: cardName),
                        URLQueryItem(name: "twitter:string:cards_platform", value: "Web-12"),
                        URLQueryItem(name: "twitter:string:selected_choice", value: String(choice))
                    ]
                    let encoded = comps.percentEncodedQuery ?? ""
                    var req = await authorizedRequest(endpoint, method: "POST", body: Data(encoded.utf8), bearer: bearer, session: session)
                    req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                    let (_, resp) = try await transport.send(req)
                    try mapWriteStatus(resp.statusCode)
                    return nil
                case .publish(let text, let replyTo, let quoteID):
                    return try await createTweet(
                        payload: ReaderComposePayload(text: text, replyTo: replyTo, quoteID: quoteID),
                        session: session
                    )
                case .publishRich(let payload):
                    return try await createTweet(payload: payload, session: session)
                }
            } catch let writeErr as ReaderWriteError {
                throw writeErr
            } catch let http as HTTPFailure {
                switch http.failure {
                case .forbidden: throw ReaderWriteError.authorization
                case .limited: throw ReaderWriteError.limited
                case .offline: throw ReaderWriteError.offline
                default: throw ReaderWriteError.rejected
                }
            } catch let failure as ReaderFailure {
                switch failure {
                case .forbidden: throw ReaderWriteError.authorization
                case .limited: throw ReaderWriteError.limited
                case .offline: throw ReaderWriteError.offline
                default: throw ReaderWriteError.unknown
                }
            } catch {
                if let urlError = error as? URLError,
                   urlError.code == .notConnectedToInternet || urlError.code == .networkConnectionLost {
                    throw ReaderWriteError.offline
                }
                throw ReaderWriteError.unknown
            }
        }
    }

    private func mapWriteStatus(_ status: Int) throws {
        switch status {
        case 200..<300: return
        case 401: throw ReaderWriteError.authorization
        case 429: throw ReaderWriteError.limited
        case 400..<500: throw ReaderWriteError.rejected
        default: throw ReaderWriteError.unknown
        }
    }

    private func createTweet(payload: ReaderComposePayload, session: ReaderXWebSession) async throws -> String {
        let trimmed = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !payload.mediaIDs.isEmpty else { throw ReaderWriteError.invalid }
        var variables: [String: Any] = [
            "tweet_text": payload.text,
            "dark_request": false,
            "media": [
                "media_entities": payload.mediaIDs.map { ["media_id": $0, "tagged_users": []] },
                "possibly_sensitive": false
            ],
            "semantic_annotation_ids": []
        ]
        if let replyTo = payload.replyTo {
            guard ReaderMutation.validID(replyTo) else { throw ReaderWriteError.invalid }
            variables["reply"] = [
                "in_reply_to_tweet_id": replyTo,
                "exclude_reply_user_ids": []
            ]
        }
        if let quoteID = payload.quoteID {
            guard ReaderMutation.validID(quoteID) else { throw ReaderWriteError.invalid }
            variables["attachment_url"] = "https://x.com/i/status/\(quoteID)"
        }
        if let mode = payload.replyAudience.graphQLMode {
            variables["conversation_control"] = ["mode": mode]
        }
        if payload.pollOptions.count >= 2 {
            if let cardURI = try? await createPollCard(options: payload.pollOptions, durationMinutes: payload.pollDurationMinutes, session: session) {
                variables["card_uri"] = cardURI
            }
        }
        let response = try await graphQL(
            operation: "CreateTweet",
            variables: variables,
            features: Self.timelineFeatures,
            fieldToggles: nil,
            session: session,
            forcePOST: true
        )
        if let data = response["data"] as? [String: Any],
           let created = data["create_tweet"] as? [String: Any],
           let results = created["tweet_results"] as? [String: Any],
           let result = results["result"] as? [String: Any],
           let id = result["rest_id"] as? String,
           ReaderMutation.validID(id) {
            return id
        }
        throw ReaderWriteError.unknown
    }

    private func createPollCard(options: [String], durationMinutes: Int, session: ReaderXWebSession) async throws -> String {
        let cleaned = options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard (2...4).contains(cleaned.count) else { throw ReaderWriteError.invalid }
        let current = try await ensureRegistry(session: session, force: false)
        guard let bearer = current.bearer,
              let endpoint = URL(string: "https://caps.x.com/v2/cards/create.json") else {
            throw ReaderWriteError.unknown
        }
        var cardDict: [String: Any] = [
            "twitter:card": "poll\(cleaned.count)choice_text_only",
            "twitter:api:api:endpoint": "1",
            "twitter:long:duration_minutes": max(5, min(10_080, durationMinutes))
        ]
        for (idx, option) in cleaned.enumerated() {
            cardDict["twitter:string:choice\(idx + 1)_label"] = String(option.prefix(25))
        }
        let cardData = try JSONSerialization.data(withJSONObject: cardDict)
        let cardJSON = String(data: cardData, encoding: .utf8) ?? "{}"
        var comps = URLComponents()
        comps.queryItems = [URLQueryItem(name: "card_data", value: cardJSON)]
        let formBody = Data((comps.percentEncodedQuery ?? "").utf8)
        var req = await authorizedRequest(endpoint, method: "POST", body: formBody, bearer: bearer, session: session)
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let (data, resp) = try await transport.send(req)
        try mapWriteStatus(resp.statusCode)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cardURI = obj["card_uri"] as? String, !cardURI.isEmpty else {
            throw ReaderWriteError.unknown
        }
        return cardURI
    }

    func uploadMedia(data: Data, mimeType: String, isVideo: Bool, altText: String?) async throws -> String {
        guard !data.isEmpty else { throw ReaderWriteError.invalid }
        let session = try await requireSession()
        let current = try await ensureRegistry(session: session, force: false)
        guard let bearer = current.bearer,
              let uploadURL = URL(string: "https://upload.x.com/i/media/upload.json") else {
            throw ReaderWriteError.unknown
        }
        let category = isVideo ? "tweet_video" : "tweet_image"

        // 1. INIT
        var initComps = URLComponents()
        initComps.queryItems = [
            URLQueryItem(name: "command", value: "INIT"),
            URLQueryItem(name: "total_bytes", value: String(data.count)),
            URLQueryItem(name: "media_type", value: mimeType),
            URLQueryItem(name: "media_category", value: category)
        ]
        var initReq = await authorizedRequest(
            uploadURL,
            method: "POST",
            body: Data((initComps.percentEncodedQuery ?? "").utf8),
            bearer: bearer,
            session: session
        )
        initReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let (initData, initResp) = try await transport.send(initReq)
        try mapWriteStatus(initResp.statusCode)
        guard let initObj = try? JSONSerialization.jsonObject(with: initData) as? [String: Any],
              let mediaID = (initObj["media_id_string"] as? String) ?? (initObj["media_id"] as? NSNumber)?.stringValue,
              ReaderMutation.validID(mediaID) else {
            throw ReaderWriteError.unknown
        }

        // 2. APPEND in 1 MB chunks
        let chunkSize = 1_048_576
        var offset = 0
        var segmentIndex = 0
        while offset < data.count {
            let end = min(data.count, offset + chunkSize)
            let chunk = data[offset..<end]
            let boundary = "NXBoundary-\(UUID().uuidString)"
            var multipart = Data()
            func appendField(_ name: String, _ value: String) {
                multipart.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
            }
            appendField("command", "APPEND")
            appendField("media_id", mediaID)
            appendField("segment_index", String(segmentIndex))
            multipart.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"media\"; filename=\"upload\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
            multipart.append(chunk)
            multipart.append(Data("\r\n--\(boundary)--\r\n".utf8))

            var appendReq = await authorizedRequest(uploadURL, method: "POST", body: multipart, bearer: bearer, session: session)
            appendReq.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            let (_, appendResp) = try await transport.send(appendReq)
            try mapWriteStatus(appendResp.statusCode)
            offset = end
            segmentIndex += 1
        }

        // 3. FINALIZE
        var finComps = URLComponents()
        finComps.queryItems = [
            URLQueryItem(name: "command", value: "FINALIZE"),
            URLQueryItem(name: "media_id", value: mediaID)
        ]
        var finReq = await authorizedRequest(
            uploadURL,
            method: "POST",
            body: Data((finComps.percentEncodedQuery ?? "").utf8),
            bearer: bearer,
            session: session
        )
        finReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let (finData, finResp) = try await transport.send(finReq)
        try mapWriteStatus(finResp.statusCode)

        // 4. STATUS polling if async video processing is required
        if var info = ((try? JSONSerialization.jsonObject(with: finData)) as? [String: Any])?["processing_info"] as? [String: Any] {
            for _ in 0..<15 {
                let state = (info["state"] as? String)?.lowercased() ?? ""
                if state == "succeeded" { break }
                if state == "failed" { throw ReaderWriteError.rejected }
                let waitSecs = max(1, min(5, info["check_after_secs"] as? Int ?? 2))
                try await Task.sleep(for: .seconds(waitSecs))
                var statusURL = URLComponents(string: "https://upload.x.com/i/media/upload.json")
                statusURL?.queryItems = [
                    URLQueryItem(name: "command", value: "STATUS"),
                    URLQueryItem(name: "media_id", value: mediaID)
                ]
                guard let url = statusURL?.url else { break }
                let statusReq = await readRequest(url, bearer: bearer, session: session)
                let (sData, sResp) = try await transport.send(statusReq)
                try mapWriteStatus(sResp.statusCode)
                guard let nextInfo = ((try? JSONSerialization.jsonObject(with: sData)) as? [String: Any])?["processing_info"] as? [String: Any] else {
                    break
                }
                info = nextInfo
            }
        }

        // 5. Optional Alt-Text metadata
        if let alt = altText?.trimmingCharacters(in: .whitespacesAndNewlines), !alt.isEmpty,
           let metaURL = URL(string: "https://api.x.com/1.1/media/metadata/create.json"),
           let metaBody = try? JSONSerialization.data(withJSONObject: [
               "media_id": mediaID,
               "alt_text": ["text": String(alt.prefix(1000))]
           ]) {
            let metaReq = await authorizedRequest(metaURL, method: "POST", body: metaBody, bearer: bearer, session: session)
            _ = try? await transport.send(metaReq)
        }
        return mediaID
    }

    func viewerID() async throws -> String {
        guard let id = try await requireSession().userID else { throw ReaderFailure.forbidden }
        return id
    }

    private func requireSession() async throws -> ReaderXWebSession {
        guard let session = await sessions.session() else { throw ReaderFailure.forbidden }
        if let activeUserID, activeUserID != session.userID { throw ReaderFailure.forbidden }
        activeUserID = session.userID
        return session
    }

    func ownedLists() async throws -> [ReaderListSummary] {
        try await tracked(.lists) {
            let session = try await requireSession()
            let payload = try await graphQL(
                operation: "ListsManagementPageTimeline",
                variables: ["count": 100],
                features: Self.timelineFeatures,
                fieldToggles: nil,
                session: session
            )
            return ReaderXWebParsing.lists(from: payload)
        }
    }

    func browse(_ section: ReaderSection, cursor: String?) async throws -> ReaderSectionPage {
        let op: ReaderDiagnosticOperation
        switch section {
        case .media: op = .media
        case .bookmarks, .bookmarkSearch: op = .bookmarks
        case .notifications: op = .notifications
        case .accounts: op = .accounts
        case .search: op = .search
        case .profile, .followers, .following: op = .profile
        case .list: op = .lists
        case .explore: op = .explore
        }
        return try await tracked(op) {
            try await browseInternal(section, cursor: cursor)
        }
    }

    private func browseInternal(_ section: ReaderSection, cursor: String?) async throws -> ReaderSectionPage {
        let session = try await requireSession()
        var variables: [String: Any] = ["count": 20, "includePromotedContent": false]
        if let cursor { variables["cursor"] = cursor }
        let operation: String
        var profile: ReaderPost.Author?
        var profileDetails: ReaderProfileDetails?
        switch section {
        case .media:
            operation = "HomeLatestTimeline"
            variables["latestControlAvailable"] = true
            variables["withCommunity"] = true
            variables["requestContext"] = cursor == nil ? "launch" : "scroll"
        case .bookmarks:
            operation = "Bookmarks"
        case .bookmarkSearch(let query):
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw ReaderFailure.malformed }
            operation = "BookmarkSearchTimeline"
            variables["raw_query"] = trimmed
        case .list(let listID, _):
            guard ReaderMutation.validID(listID) else { throw ReaderFailure.malformed }
            operation = "ListLatestTweetsTimeline"
            variables["listId"] = listID
        case .explore:
            return try await exploreTrends(session: session)
        case .followers(let handle, let userID), .following(let handle, let userID):
            let resolvedID: String
            if let userID, ReaderMutation.validID(userID) {
                resolvedID = userID
            } else {
                let userPayload = try await graphQL(
                    operation: "UserByScreenName",
                    variables: ["screen_name": handle, "withSafetyModeUserFields": true],
                    features: Self.timelineFeatures,
                    fieldToggles: nil,
                    session: session
                )
                let (uid, _, _) = try ReaderXWebParsing.user(from: userPayload)
                resolvedID = uid
            }
            let isFollowers: Bool
            if case .followers = section { isFollowers = true } else { isFollowers = false }
            let payload = try await graphQL(
                operation: isFollowers ? "Followers" : "Following",
                variables: ["userId": resolvedID, "count": 20, "includePromotedContent": false]
                    .merging(cursor.map { ["cursor": $0] } ?? [:]) { _, new in new },
                features: Self.timelineFeatures,
                fieldToggles: nil,
                session: session
            )
            return try ReaderXWebParsing.userList(from: payload)
        case .notifications:
            return try await notifications(session: session, cursor: cursor)
        case .accounts(let term):
            let current = try await ensureRegistry(session: session, force: false)
            let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty, let bearer = current.bearer,
                  var url = URLComponents(string: "https://api.x.com/1.1/search/typeahead.json") else {
                throw ReaderFailure.malformed
            }
            url.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "src", value: "search_box"),
                              URLQueryItem(name: "result_type", value: "users,topics")]
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            guard let endpoint = url.url else { throw ReaderFailure.malformed }
            let request = await readRequest(endpoint, bearer: bearer, session: session)
            let (data, response) = try await transport.send(request)
            try validate(status: response.statusCode)
            guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let users = result["users"] as? [[String: Any]] else { throw ReaderFailure.malformed }
            var seen = Set<String>()
            let accounts = users.compactMap { user -> ReaderPost.Author? in
                guard let handle = user["screen_name"] as? String, !handle.isEmpty,
                      seen.insert(handle.lowercased()).inserted else { return nil }
                return ReaderPost.Author(name: user["name"] as? String ?? handle, handle: handle,
                                         avatarURL: ReaderXWebParsing.avatarURL(user))
            }
            return ReaderSectionPage(accounts: accounts)
        case .search(let term, let order):
            guard !term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ReaderFailure.malformed
            }
            return try await search(term, order: order, cursor: cursor, session: session)
        case .profile(let handle, let tab):
            var lookup: [String: Any] = ["withSafetyModeUserFields": true]
            if let handle { lookup["screen_name"] = handle }
            else if let id = session.userID { lookup["userId"] = id }
            else { throw ReaderFailure.forbidden }
            let user = try await graphQL(operation: handle == nil ? "UserByRestId" : "UserByScreenName",
                                         variables: lookup, features: Self.timelineFeatures,
                                         fieldToggles: nil, session: session)
            let (uid, author, details) = try ReaderXWebParsing.user(from: user)
            if handle == nil, uid != session.userID { throw ReaderFailure.forbidden }
            profile = author
            profileDetails = details
            switch tab {
            case .posts:
                operation = "UserTweets"
                variables["withVoice"] = true
                variables["withCommunity"] = true
            case .replies:
                operation = "UserRepliesTimeline"
                variables["withClientEventToken"] = false
                variables["withBirdwatchNotes"] = false
                variables["withVoice"] = true
                variables["withCommunity"] = true
            case .media:
                operation = "UserMedia"
                variables["withClientEventToken"] = false
                variables["withBirdwatchNotes"] = false
                variables["withVoice"] = true
            case .likes:
                operation = "Likes"
                variables["withClientEventToken"] = false
                variables["withBirdwatchNotes"] = false
                variables["withVoice"] = true
            }
            variables["userId"] = uid
        }
        let payload: [String: Any]
        if case .profile(_, tab: .replies) = section {
            do {
                payload = try await graphQL(operation: operation, variables: variables,
                                            features: Self.timelineFeatures, fieldToggles: nil,
                                            session: session)
            } catch let error where Self.isUnavailableOrNotFound(error) {
                var fallbackVars = variables
                fallbackVars.removeValue(forKey: "withClientEventToken")
                fallbackVars.removeValue(forKey: "withBirdwatchNotes")
                payload = try await graphQL(operation: "UserTweetsAndReplies", variables: fallbackVars,
                                            features: Self.timelineFeatures, fieldToggles: nil,
                                            session: session)
            }
        } else {
            payload = try await graphQL(operation: operation, variables: variables,
                                        features: Self.timelineFeatures, fieldToggles: nil, session: session)
        }
        let page = try ReaderXWebParsing.section(from: payload, section: section)
        let index = Dictionary(uniqueKeysWithValues: page.posts.map { ($0.id, $0) })
        let mediaOnly: Bool
        switch section {
        case .media, .profile(_, tab: .media): mediaOnly = true
        default: mediaOnly = false
        }
        let posts = page.entries.compactMap { index[$0.postID] }
            .filter { !mediaOnly || !$0.media.isEmpty }
        return ReaderSectionPage(posts: posts, references: page.posts, profile: profile,
                                 profileDetails: profileDetails, next: page.next)
    }

    // A missing global search endpoint is distinct from zero matches, auth failure or throttling.
    private static let searchOperation = "SearchByRawQuery"

    /// The persisted operation declares these Relay feature-switch variables. The server rejects the
    /// request with GRAPHQL_VALIDATION_FAILED when any of them is missing. False omits the optional
    /// selections; the reader does not use them.
    private static let searchProvidedVariables: [String: Bool] = [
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

    /// The current web client sends exactly these variables and no feature or field toggles.
    private func search(_ term: String, order: ReaderSearchOrder, cursor: String?,
                        session: ReaderXWebSession) async throws -> ReaderSectionPage {
        var variables: [String: Any] = [
            "rawQuery": term,
            "product": order.rawValue,
            "querySource": "typed_query",
            "count": 20,
            "withMediaGridTweet": false
        ]
        variables["cursor"] = cursor ?? NSNull()
        for (key, value) in Self.searchProvidedVariables { variables[key] = value }
        let payload: [String: Any]
        do {
            payload = try await graphQL(operation: Self.searchOperation, variables: variables,
                                       features: nil, fieldToggles: nil, session: session)
        } catch SearchError.endpointMissing {
            guard cursor == nil else { throw ReaderFailure.unavailable }
            return try await scopedSearch(term, session: session)
        }
        let page = try ReaderXWebParsing.section(from: payload, section: .search(term, order: order))
        let index = Dictionary(uniqueKeysWithValues: page.posts.map { ($0.id, $0) })
        let posts = page.entries.compactMap { index[$0.postID] }
        return ReaderSectionPage(posts: posts, references: page.posts, next: page.next)
    }

    // Fetch fresh data without consuming either home timeline's cursors or seen IDs.
    private func scopedSearch(_ term: String, session: ReaderXWebSession) async throws -> ReaderSectionPage {
        let result = try await browseInternal(.accounts(term), cursor: nil)
        let matches: (ReaderPost.Author) -> Bool = { author in
            author.name.localizedStandardContains(term) || ("@" + author.handle).localizedStandardContains(term)
        }
        let account = result.accounts.first { $0.handle.caseInsensitiveCompare(term) == .orderedSame }
            ?? result.accounts.first(where: matches)
        var scope = "最新关注动态"
        var candidates = [ReaderPost]()
        var references = [ReaderPost]()
        if let account {
            let recent = try await browseInternal(.profile(account.handle), cursor: nil)
            candidates = recent.posts
            references = recent.references
            scope += "和 @\(account.handle) 的近期帖子"
        }
        let payload = try await graphQL(operation: "HomeLatestTimeline",
            variables: ["count": 20, "includePromotedContent": false, "latestControlAvailable": true,
                        "requestContext": "launch", "withCommunity": true],
            features: Self.timelineFeatures, fieldToggles: nil, session: session)
        let page = try ReaderXWebParsing.homePage(from: payload)
        let index = Dictionary(uniqueKeysWithValues: page.posts.map { ($0.id, $0) })
        candidates += page.entries.compactMap { index[$0.postID] }
        var seen = Set<String>()
        let posts = candidates.filter {
            (matches($0.author) || $0.text.localizedStandardContains(term)) && seen.insert($0.id).inserted
        }.sorted { $0.publishedAt > $1.publishedAt }
        return ReaderSectionPage(searchScope: scope, posts: posts, references: references + page.posts)
    }

    private func notifications(session: ReaderXWebSession, cursor: String?) async throws -> ReaderSectionPage {
        let current = try await ensureRegistry(session: session, force: false)
        guard let bearer = current.bearer,
              var url = URLComponents(string: "https://api.x.com/2/notifications/all.json") else {
            throw ReaderFailure.unavailable
        }
        var items = [URLQueryItem(name: "count", value: "20"), URLQueryItem(name: "tweet_mode", value: "extended"),
                     URLQueryItem(name: "include_entities", value: "true")]
        if let cursor { items.append(URLQueryItem(name: "cursor", value: cursor)) }
        url.queryItems = items
        guard let endpoint = url.url else { throw ReaderFailure.unavailable }
        let request = await readRequest(endpoint, bearer: bearer, session: session)
        let (data, response) = try await transport.send(request)
        try validate(status: response.statusCode)
        return try ReaderXWebParsing.notifications(from: data)
    }

    private func exploreTrends(session: ReaderXWebSession) async throws -> ReaderSectionPage {
        let current = try await ensureRegistry(session: session, force: false)
        guard let bearer = current.bearer else { throw ReaderFailure.unavailable }
        if let guideURL = URL(string: "https://api.x.com/2/guide.json?include_profile_interstitial_type=1&include_blocking=1&include_blocked_by=1&include_followed_by=1&include_want_retweets=1&include_mute_edge=1&include_can_dm=1&skip_status=1&cards_platform=Web-12&include_cards=1&include_ext_alt_text=true&include_quote_count=true&include_reply_count=1&tweet_mode=extended&include_entities=true&include_user_entities=true&include_ext_media_color=true&send_error_codes=true&simple_quoted_tweet=true&count=20&candidate_source=trends&include_page_configuration=false&entity_tokens=false") {
            let req = await readRequest(guideURL, bearer: bearer, session: session)
            if let (data, resp) = try? await transport.send(req), (200...299).contains(resp.statusCode),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let parsed = ReaderXWebParsing.trends(from: obj)
                if !parsed.isEmpty {
                    return ReaderSectionPage(trends: parsed)
                }
            }
        }
        let payload = try await graphQL(
            operation: "ExplorePage",
            variables: ["includePromotedContent": false],
            features: Self.timelineFeatures,
            fieldToggles: nil,
            session: session
        )
        return ReaderSectionPage(trends: ReaderXWebParsing.trends(from: payload))
    }

    private func graphQL(
        operation: String,
        variables: [String: Any],
        features: String?,
        fieldToggles: String?,
        session: ReaderXWebSession,
        forcePOST: Bool = false
    ) async throws -> [String: Any] {
        var allowSchemaHeal = true
        var allowRefresh = true
        var forceRefreshNext = false
        if let until = rateLimitedUntil[operation], until > Date() {
            throw HTTPFailure(failure: .limited, status: 429)
        }
        while true {
            let current: ReaderXWebRegistry
            do {
                current = try await ensureRegistry(session: session, force: forceRefreshNext)
            } catch let http as HTTPFailure where http.failure == .forbidden || http.failure == .limited {
                throw http
            } catch ReaderFailure.forbidden {
                throw ReaderFailure.forbidden
            } catch ReaderFailure.limited {
                throw ReaderFailure.limited
            } catch {
                // Keep the last known identifiers only on transient non-auth rediscovery failure.
                current = registry
            }
            forceRefreshNext = false
            guard let bearer = current.bearer, !bearer.isEmpty,
                  let queryID = current.queryIDs[operation],
                  ReaderXWebRegistryParser.isValidQueryID(queryID) else {
                throw ReaderFailure.unavailable
            }
            var effectiveVariables = variables
            if let extraVars = current.extraVariables[operation] {
                for (key, value) in extraVars where effectiveVariables[key] == nil {
                    effectiveVariables[key] = value
                }
            }
            let effectiveFeatures = features.map {
                ReaderXWebRegistryParser.mergedFeaturesJSON(base: $0, extras: current.extraFeatures)
            }
            guard let request = await makeRequest(
                operation: operation,
                queryID: queryID,
                variables: effectiveVariables,
                features: effectiveFeatures,
                fieldToggles: fieldToggles,
                bearer: bearer,
                session: session,
                forcePOST: forcePOST
            ) else { throw ReaderFailure.unavailable }

            let (data, http) = try await transport.send(request)
            if http.statusCode == 429 {
                recordRateLimit(operation: operation, response: http)
            }
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if operation == Self.searchOperation, http.statusCode == 404,
               !allowRefresh { throw SearchError.endpointMissing }

            if allowSchemaHeal,
               [400, 422].contains(http.statusCode) || isQueryError(object) {
                var healed = false
                if features != nil {
                    let missing = ReaderXWebRegistryParser.missingFeatures(in: object)
                    if !missing.isEmpty {
                        if registry.extraFeatures.count >= 64 {
                            // Evict oldest accumulated flags so 422 self-healing never freezes permanently.
                            registry.extraFeatures.removeAll()
                        }
                        for key in missing where registry.extraFeatures[key] == nil && registry.extraFeatures.count < 64 {
                            registry.extraFeatures[key] = false
                            healed = true
                        }
                    }
                }
                let missingVars = ReaderXWebRegistryParser.missingBooleanVariables(in: object)
                if !missingVars.isEmpty {
                    var opVars = registry.extraVariables[operation] ?? [:]
                    if opVars.count >= 64 { opVars.removeAll() }
                    for key in missingVars where opVars[key] == nil && opVars.count < 64 {
                        opVars[key] = false
                        healed = true
                    }
                    if healed { registry.extraVariables[operation] = opVars }
                }
                if healed {
                    storage?.saveRegistry(registry)
                    diagnostics?.record(operation: .bootstrap, elapsedMs: 0,
                                        outcome: .schemaRetry(http: http.statusCode))
                    allowSchemaHeal = false
                    continue
                }
            }

            let retryable = [404, 422].contains(http.statusCode) || isQueryError(object)
            if retryable, allowRefresh {
                diagnostics?.record(operation: .bootstrap, elapsedMs: 0,
                                    outcome: .registryRefresh(http: http.statusCode))
                await onInvalidateTransaction?()
                allowRefresh = false
                forceRefreshNext = true
                continue
            }
            return try decode(object, status: http.statusCode, rawData: data, response: http)
        }
    }

    private func recordRateLimit(operation: String, response: HTTPURLResponse) {
        let now = Date()
        if let retryAfter = response.value(forHTTPHeaderField: "Retry-After"),
           let seconds = TimeInterval(retryAfter.trimmingCharacters(in: .whitespacesAndNewlines)),
           seconds.isFinite, seconds > 0 {
            rateLimitedUntil[operation] = now.addingTimeInterval(min(900, max(5, seconds)))
            return
        }
        if let resetRaw = response.value(forHTTPHeaderField: "x-rate-limit-reset"),
           let epoch = TimeInterval(resetRaw.trimmingCharacters(in: .whitespacesAndNewlines)),
           epoch > now.timeIntervalSince1970 {
            let delay = min(900, max(5, epoch - now.timeIntervalSince1970))
            rateLimitedUntil[operation] = now.addingTimeInterval(delay)
            return
        }
        rateLimitedUntil[operation] = now.addingTimeInterval(30)
    }

    private func makeRequest(
        operation: String,
        queryID: String,
        variables: [String: Any],
        features: String?,
        fieldToggles: String?,
        bearer: String,
        session: ReaderXWebSession,
        forcePOST: Bool = false
    ) async -> URLRequest? {
        let endpointString = "https://api.x.com/graphql/\(queryID)/\(operation)"
        guard var components = URLComponents(string: endpointString) else {
            return nil
        }
        let variableData = try? JSONSerialization.data(withJSONObject: variables)
        let variableString = variableData.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        var items = [URLQueryItem(name: "variables", value: variableString)]
        if let features, !features.isEmpty {
            items.append(URLQueryItem(name: "features", value: features))
        }
        if let fieldToggles, !fieldToggles.isEmpty {
            items.append(URLQueryItem(name: "fieldToggles", value: fieldToggles))
        }
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")

        let candidateGET = components.url
        let shouldUsePOST = forcePOST || (candidateGET?.absoluteString.utf8.count ?? Int.max) > 3500
        if shouldUsePOST, let postURL = URL(string: endpointString) {
            var payload: [String: Any] = [
                "variables": variables,
                "queryId": queryID
            ]
            if let features, let data = features.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) {
                payload["features"] = parsed
            }
            if let fieldToggles, let data = fieldToggles.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) {
                payload["fieldToggles"] = parsed
            }
            guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
            return await authorizedRequest(postURL, method: "POST", body: body, bearer: bearer, session: session)
        }
        guard let url = candidateGET else { return nil }
        return await readRequest(url, bearer: bearer, session: session)
    }

    private func readRequest(_ url: URL, bearer: String, session: ReaderXWebSession) async -> URLRequest {
        await authorizedRequest(url, method: "GET", body: nil, bearer: bearer, session: session)
    }

    private func authorizedRequest(
        _ url: URL,
        method: String,
        body: Data?,
        bearer: String,
        session: ReaderXWebSession
    ) async -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        request.setValue(session.cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue(session.csrfToken, forHTTPHeaderField: "x-csrf-token")
        request.setValue("OAuth2Session", forHTTPHeaderField: "x-twitter-auth-type")
        request.setValue("yes", forHTTPHeaderField: "x-twitter-active-user")
        request.setValue(Self.clientLanguage, forHTTPHeaderField: "x-twitter-client-language")
        request.setValue("https://x.com/home", forHTTPHeaderField: "Referer")
        request.setValue("https://x.com", forHTTPHeaderField: "Origin")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let value = await transactionID?(method, url.path), !value.isEmpty {
            request.setValue(value, forHTTPHeaderField: "x-client-transaction-id")
        }
        return request
    }

    private func validate(status: Int) throws {
        guard (200...299).contains(status) else {
            switch status {
            case 401, 403: throw HTTPFailure(failure: .forbidden, status: status)
            case 429: throw HTTPFailure(failure: .limited, status: status)
            default: throw HTTPFailure(failure: .unavailable, status: status)
            }
        }
    }

    private func decode(
        _ object: [String: Any]?,
        status: Int,
        rawData: Data? = nil,
        response: HTTPURLResponse? = nil
    ) throws -> [String: Any] {
        try validate(status: status)
        if let responsePath = response?.url?.path.lowercased(),
           responsePath.contains("/i/flow/login") || responsePath == "/login" {
            throw HTTPFailure(failure: .forbidden, status: status)
        }
        guard let object else {
            if let rawData,
               let snippet = String(data: rawData.prefix(256), encoding: .utf8)?.lowercased(),
               snippet.contains("<!doctype html") || snippet.contains("<html") || snippet.contains("/i/flow/login") {
                throw HTTPFailure(failure: .forbidden, status: status)
            }
            throw ReaderFailure.malformed
        }
        if let errors = object["errors"] as? [[String: Any]], !errors.isEmpty {
            let codes = Set(errors.compactMap { $0["code"] as? Int })
            if object["data"] == nil {
                if !codes.isDisjoint(with: [32, 64, 239, 326, 353]) {
                    throw HTTPFailure(failure: .forbidden, status: status)
                }
                if codes.contains(88) {
                    throw HTTPFailure(failure: .limited, status: 429)
                }
                throw ReaderFailure.malformed
            }
        }
        guard let data = object["data"] as? [String: Any], !data.isEmpty else {
            throw ReaderFailure.malformed
        }
        return object
    }

    private func isQueryError(_ object: [String: Any]?) -> Bool {
        guard let errors = object?["errors"] as? [[String: Any]], !errors.isEmpty else { return false }
        return errors.contains { error in
            let message = (error["message"] as? String ?? "").lowercased()
            return message.contains("query") || message.contains("operation")
                || message.contains("feature") || message.contains("variable")
        }
    }

    private func ensureRegistry(session: ReaderXWebSession, force: Bool) async throws -> ReaderXWebRegistry {
        if !force, registry.bearer != nil,
           let synced = registry.syncedAt,
           Date().timeIntervalSince(synced) < registryLifetime {
            return registry
        }
        if let task = refreshTask { return try await task.value }
        let task = Task { try await self.fetchRegistry(session: session) }
        refreshTask = task
        defer { refreshTask = nil }
        let fresh = try await task.value
        registry = fresh
        storage?.saveRegistry(fresh)
        return fresh
    }

    private func fetchRegistry(session: ReaderXWebSession) async throws -> ReaderXWebRegistry {
        let started = ProcessInfo.processInfo.systemUptime
        guard let homeURL = URL(string: "https://x.com/home") else { throw ReaderFailure.unavailable }
        var home = URLRequest(url: homeURL)
        home.httpShouldHandleCookies = false
        home.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        home.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        home.setValue(session.cookieHeader, forHTTPHeaderField: "Cookie")
        let (homeData, homeResponse): (Data, HTTPURLResponse)
        do {
            (homeData, homeResponse) = try await transport.send(home)
        } catch {
            let elapsed = Int(max(0, ProcessInfo.processInfo.systemUptime - started) * 1000)
            diagnostics?.record(operation: .bootstrap, elapsedMs: elapsed,
                                outcome: .failed(failure: ReaderFailure(error), http: nil, error: error))
            throw error
        }
        guard (200...299).contains(homeResponse.statusCode),
              let html = String(data: homeData, encoding: .utf8) else {
            let elapsed = Int(max(0, ProcessInfo.processInfo.systemUptime - started) * 1000)
            let failure: ReaderFailure = (homeResponse.statusCode == 401 || homeResponse.statusCode == 403)
                ? .forbidden : (homeResponse.statusCode == 429 ? .limited : .unavailable)
            diagnostics?.record(operation: .bootstrap, elapsedMs: elapsed,
                                outcome: .failed(failure: failure, http: homeResponse.statusCode, error: nil))
            throw HTTPFailure(failure: failure, status: homeResponse.statusCode)
        }

        var dynamicIndices: [Int]?
        if let ondemandURL = ReaderXWebTransactionParser.ondemandScriptURL(in: html) {
            var ondemandReq = URLRequest(url: ondemandURL)
            ondemandReq.httpShouldHandleCookies = false
            ondemandReq.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await transport.send(ondemandReq),
               (200...299).contains(resp.statusCode),
               let script = String(data: data, encoding: .utf8) {
                dynamicIndices = ReaderXWebTransactionParser.indices(fromOndemandScript: script)
            }
        }
        if let snapshot = ReaderXWebTransactionParser.snapshot(from: html, keyByteIndices: dynamicIndices) {
            await onTransactionSnapshot?(snapshot)
        }

        var queue = ReaderXWebRegistryParser.scriptURLs(in: html)
        var seen = Set<URL>()
        var ids = registry.queryIDs
        var discovered = ReaderXWebRegistryParser.queryIDs(in: html)
        var discoveredBearer = ReaderXWebRegistryParser.bearer(in: html)
        while !queue.isEmpty, seen.count < 64 {
            let url = queue.removeFirst()
            guard seen.insert(url).inserted else { continue }
            var request = URLRequest(url: url)
            request.httpShouldHandleCookies = false
            request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await transport.send(request),
                  (200...299).contains(response.statusCode),
                  let script = String(data: data, encoding: .utf8) else { continue }
            discovered.merge(ReaderXWebRegistryParser.queryIDs(in: script)) { _, new in new }
            if discoveredBearer == nil {
                discoveredBearer = ReaderXWebRegistryParser.bearer(in: script)
            }
            let hasAllCoreOps = Self.coreOperations.allSatisfy { discovered[$0] != nil }
            if (discoveredBearer ?? registry.bearer) != nil, hasAllCoreOps {
                break
            }
            for next in ReaderXWebRegistryParser.scriptURLs(in: script) where !seen.contains(next) {
                queue.append(next)
            }
        }

        var updatedExtraVars = registry.extraVariables
        for (op, newID) in discovered where ids[op] != newID {
            updatedExtraVars.removeValue(forKey: op)
        }
        let updatedExtraFeatures = registry.extraFeatures.count >= 48 ? [:] : registry.extraFeatures
        ids.merge(discovered) { _, new in new }
        guard let bearer = discoveredBearer ?? registry.bearer, !bearer.isEmpty else {
            let elapsed = Int(max(0, ProcessInfo.processInfo.systemUptime - started) * 1000)
            diagnostics?.record(operation: .bootstrap, elapsedMs: elapsed,
                                outcome: .failed(failure: .unavailable, http: nil, error: nil))
            throw ReaderFailure.unavailable
        }
        let elapsed = Int(max(0, ProcessInfo.processInfo.systemUptime - started) * 1000)
        diagnostics?.record(operation: .bootstrap, elapsedMs: elapsed, outcome: .succeeded(cacheHit: false))
        return ReaderXWebRegistry(
            queryIDs: ids,
            bearer: bearer,
            syncedAt: Date(),
            extraFeatures: updatedExtraFeatures,
            extraVariables: updatedExtraVars
        )
    }
}

enum ReaderXWebParsing {
    private typealias Object = [String: Any]

    private static func object(_ root: Object, _ keys: String...) -> Object? {
        keys.reduce(Optional(root)) { $0?[$1] as? Object }
    }

    static func user(from payload: [String: Any]) throws -> (String, ReaderPost.Author, ReaderProfileDetails) {
        guard let result = object(payload, "data", "user", "result"),
              let id = result["rest_id"] as? String, !id.isEmpty else {
            throw ReaderFailure.unavailable
        }
        let core = result["core"] as? Object ?? [:]
        let legacy = result["legacy"] as? Object ?? [:]
        func field(_ value: Any?) -> String? {
            guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return nil }
            return decodeEntities(text)
        }
        func count(_ group: String, _ key: String, legacy old: String) -> Int? {
            for raw in [object(result, group)?[key], legacy[old]] {
                if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { continue }
                if let value = raw as? Int, value >= 0 { return value }
                if let text = raw as? String, let value = Int(text), value >= 0 { return value }
            }
            return nil
        }
        guard let handle = field(core["screen_name"]) ?? field(legacy["screen_name"]) else {
            throw ReaderFailure.unavailable
        }
        let verified = parseVerificationBadge(result)
        let isProtected = (legacy["protected"] as? Bool) ?? (object(result, "privacy")?["protected"] as? Bool) ?? false
        let relationship = object(result, "relationship_perspectives")
        let isFollowing = (relationship?["following"] as? Bool) ?? (legacy["following"] as? Bool)
        let followedBy = (relationship?["followed_by"] as? Bool) ?? (legacy["followed_by"] as? Bool)
        let author = ReaderPost.Author(name: field(core["name"]) ?? field(legacy["name"]) ?? handle,
                                       handle: handle, avatarURL: avatarURL(result),
                                       verified: verified, isProtected: isProtected, userID: id)
        let date = parseDate(field(core["created_at"]) ?? field(legacy["created_at"]))
        let bioEntities = object(result, "profile_bio", "entities", "description")
            ?? object(result, "profile_bio", "entities") ?? object(legacy, "entities", "description")
        var links = [String: URL]()
        for entity in bioEntities?["urls"] as? [Object] ?? [] {
            guard let key = field(entity["url"]), key.hasPrefix("https://t.co/"),
                  let raw = field(entity["expanded_url"]), let url = URL(string: raw),
                  url.scheme == "https", url.host?.isEmpty == false,
                  url.user == nil, url.password == nil else { continue }
            links[key] = url
        }
        let details = ReaderProfileDetails(
            bannerURL: profileImageURL(object(result, "banner")?["image_url"])
                ?? profileImageURL(legacy["profile_banner_url"]),
            bio: field(object(result, "profile_bio")?["description"]) ?? field(legacy["description"]),
            bioLinks: links,
            location: field(object(result, "location")?["location"]) ?? field(legacy["location"]),
            joined: date.timeIntervalSince1970 > 0 ? date : nil,
            following: count("relationship_counts", "following", legacy: "friends_count"),
            followers: count("relationship_counts", "followers", legacy: "followers_count"),
            posts: count("tweet_counts", "tweets", legacy: "statuses_count"),
            isFollowing: isFollowing,
            followedBy: followedBy,
            isProtected: isProtected,
            verified: verified
        )
        return (id, author, details)
    }

    private static func parseVerificationBadge(_ user: Object?) -> ReaderPost.Author.VerificationBadge? {
        guard let user else { return nil }
        let legacy = user["legacy"] as? Object
        let verification = user["verification"] as? Object
        let vType = ((verification?["verified_type"] as? String)
            ?? (legacy?["verified_type"] as? String)
            ?? (user["verified_type"] as? String))?.lowercased() ?? ""
        if vType == "business" { return .gold }
        if vType == "government" { return .gray }
        let isBlue = (user["is_blue_verified"] as? Bool) == true
            || (verification?["verified"] as? Bool) == true
            || (legacy?["verified"] as? Bool) == true
        return isBlue ? .blue : nil
    }

    static func lists(from payload: [String: Any]) -> [ReaderListSummary] {
        var found = [ReaderListSummary]()
        var seen = Set<String>()
        func walk(_ node: Any) {
            if let dict = node as? [String: Any] {
                if let listObj = dict["list"] as? [String: Any],
                   let id = (listObj["id_str"] as? String) ?? (listObj["id"] as? String),
                   ReaderMutation.validID(id),
                   let name = (listObj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !name.isEmpty,
                   seen.insert(id).inserted {
                    let desc = (listObj["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let members = listObj["member_count"] as? Int ?? 0
                    let isPrivate = (listObj["mode"] as? String)?.lowercased() == "private"
                    found.append(ReaderListSummary(
                        id: id,
                        name: decodeEntities(name),
                        description: desc?.isEmpty == false ? decodeEntities(desc!) : nil,
                        memberCount: max(0, members),
                        isPrivate: isPrivate
                    ))
                }
                for value in dict.values { walk(value) }
            } else if let array = node as? [Any] {
                for item in array { walk(item) }
            }
        }
        walk(payload)
        return found
    }

    static func trends(from payload: [String: Any]) -> [ReaderTrend] {
        var found = [ReaderTrend]()
        var seen = Set<String>()
        func walk(_ node: Any) {
            if let dict = node as? [String: Any] {
                if let name = (dict["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !name.isEmpty,
                   (dict["trend_metadata"] != nil || dict["trendMetadata"] != nil || dict["itemType"] as? String == "TimelineTrend" || dict["__typename"] as? String == "TimelineTrend") {
                    let key = name.lowercased()
                    if seen.insert(key).inserted {
                        let meta = (dict["trend_metadata"] as? [String: Any]) ?? (dict["trendMetadata"] as? [String: Any])
                        let domain = (meta?["domain_context"] as? String) ?? (meta?["domainContext"] as? String)
                        let metaDesc = (meta?["meta_description"] as? String) ?? (meta?["metaDescription"] as? String)
                            ?? (dict["social_context"] as? [String: Any])?["text"] as? String
                        let query = ((meta?["url"] as? [String: Any])?["url"] as? String)
                            .flatMap { URLComponents(string: $0)?.queryItems?.first(where: { $0.name == "q" })?.value }
                            ?? name
                        found.append(ReaderTrend(
                            id: key,
                            name: decodeEntities(name),
                            query: decodeEntities(query),
                            category: domain.map(decodeEntities),
                            tweetCountText: metaDesc.map(decodeEntities)
                        ))
                    }
                }
                for value in dict.values { walk(value) }
            } else if let array = node as? [Any] {
                for item in array { walk(item) }
            }
        }
        walk(payload)
        return found
    }

    static func userList(from payload: [String: Any]) throws -> ReaderSectionPage {
        let timeline = object(payload, "data", "user", "result", "timeline", "timeline")
            ?? object(payload, "data", "user", "result", "timeline_v2", "timeline")
        guard let instructions = timeline?["instructions"] as? [Object] else {
            throw ReaderFailure.malformed
        }
        var accounts = [ReaderPost.Author]()
        var seen = Set<String>()
        var nextCursor: String?
        for instruction in instructions {
            let entries = instruction["entries"] as? [Object] ?? []
            for entry in entries {
                guard let content = entry["content"] as? Object else { continue }
                let entryID = entry["entryId"] as? String ?? ""
                let cType = ((content["cursorType"] as? String) ?? (content["cursor_type"] as? String))?.lowercased() ?? ""
                if cType == "bottom" || entryID.hasPrefix("cursor-bottom"),
                   let val = content["value"] as? String, !val.isEmpty {
                    nextCursor = val
                    continue
                }
                if let itemContent = content["itemContent"] as? Object,
                   let userResult = object(itemContent, "user_results", "result") {
                    let core = userResult["core"] as? Object
                    let legacy = userResult["legacy"] as? Object
                    let handle = (core?["screen_name"] as? String) ?? (legacy?["screen_name"] as? String) ?? ""
                    guard !handle.isEmpty, seen.insert(handle.lowercased()).inserted else { continue }
                    let name = (core?["name"] as? String) ?? (legacy?["name"] as? String) ?? handle
                    let isProt = (legacy?["protected"] as? Bool) ?? false
                    accounts.append(ReaderPost.Author(
                        name: decodeEntities(name),
                        handle: handle,
                        avatarURL: avatarURL(userResult),
                        verified: parseVerificationBadge(userResult),
                        isProtected: isProt,
                        userID: userResult["rest_id"] as? String
                    ))
                }
            }
        }
        return ReaderSectionPage(accounts: accounts, next: nextCursor)
    }

    private static func profileImageURL(_ candidate: Any?) -> URL? {
        guard let raw = candidate as? String, let url = URL(string: raw),
              url.scheme == "https", url.host?.lowercased() == "pbs.twimg.com",
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        return url
    }

    static func avatarURL(_ user: [String: Any]) -> URL? {
        let legacy = user["legacy"] as? Object
        let avatar = user["avatar"] as? Object
        for candidate in [avatar?["image_url"], legacy?["profile_image_url_https"], user["profile_image_url_https"]] {
            if let url = profileImageURL(candidate) { return url }
        }
        return nil
    }

    static func section(from payload: [String: Any], section: ReaderSection) throws -> ReaderPage {
        let timeline: Object?
        switch section {
        case .media: return try homePage(from: payload)
        case .search:
            timeline = object(payload, "data", "search_by_raw_query", "search_timeline", "timeline")
        case .profile:
            timeline = object(payload, "data", "user", "result", "timeline", "timeline")
                ?? object(payload, "data", "user", "result", "timeline_v2", "timeline")
        case .bookmarks:
            timeline = object(payload, "data", "bookmark_timeline_v2", "timeline")
                ?? object(payload, "data", "bookmark_timeline", "timeline")
        case .bookmarkSearch:
            timeline = object(payload, "data", "search_by_raw_query", "bookmarks_search_timeline", "timeline")
                ?? object(payload, "data", "bookmark_search_timeline", "timeline")
                ?? object(payload, "data", "bookmark_timeline_v2", "timeline")
        case .list:
            timeline = object(payload, "data", "list", "tweets_timeline", "timeline")
        case .notifications, .accounts, .explore, .followers, .following: throw ReaderFailure.malformed
        }
        guard let instructions = timeline?["instructions"] as? [Object] else { throw ReaderFailure.malformed }
        return page(from: instructions)
    }

    static func notifications(from data: Data) throws -> ReaderSectionPage {
        guard let root = try JSONSerialization.jsonObject(with: data) as? Object,
              let global = root["globalObjects"] as? Object,
              let instructions = object(root, "timeline")?["instructions"] as? [Object] else {
            throw ReaderFailure.malformed
        }
        let messages = global["notifications"] as? [String: Object] ?? [:]
        let tweets = global["tweets"] as? [String: Object] ?? [:]
        let users = global["users"] as? [String: Object] ?? [:]
        var page = ReaderSectionPage()
        var recorded = Set<String>()
        func author(_ userID: String?) -> ReaderPost.Author? {
            guard let userID, let user = users[userID],
                  let handle = user["screen_name"] as? String, !handle.isEmpty else { return nil }
            return .init(name: user["name"] as? String ?? handle, handle: handle, avatarURL: avatarURL(user))
        }
        func validPostID(_ value: Any?) -> String? {
            guard let id = value as? String, ReaderMutation.validID(id) else { return nil }
            return id
        }
        func appendNotice(_ id: String) {
            guard let note = messages[id], let text = object(note, "message")?["text"] as? String,
                  !text.isEmpty, recorded.insert(id).inserted else { return }
            let aggregate = object(note, "template", "aggregateUserActionsV1")
            let target = (aggregate?["targetObjects"] as? [Object])?.first
            let postID = target.flatMap { validPostID(object($0, "tweet")?["id"]) }
            let sender = (aggregate?["fromUsers"] as? [Object])?.first
            let who = sender.flatMap { author(object($0, "user")?["id"] as? String) }
            let icon = object(note, "icon")?["id"] as? String
            let kind: ReaderNotice.Kind
            switch icon?.lowercased() {
            case "heart", "favorite", "like": kind = .like
            case "retweet", "repost": kind = .repost
            case "person", "follow": kind = .follow
            case "reply": kind = .reply
            case "mention": kind = .mention
            case "quote": kind = .quote
            default: kind = postID == nil ? .update : .post
            }
            let preview = postID.flatMap { tweets[$0]?["full_text"] as? String }
            page.notices.append(ReaderNotice(id: id, text: decodeEntities(text), postID: postID,
                kind: kind, author: who, date: milliseconds(note["timestampMs"]), preview: preview.map(decodeEntities)))
        }
        for instruction in instructions {
            let entries = object(instruction, "addEntries")?["entries"] as? [Object] ?? []
            for entry in entries {
                guard let content = entry["content"] as? Object else { continue }
                if let cursor = object(content, "operation", "cursor"),
                   cursor["cursorType"] as? String == "Bottom" {
                    page.next = cursor["value"] as? String
                }
                guard let item = object(content, "item", "content") else { continue }
                if let id = object(item, "notification")?["id"] as? String { appendNotice(id) }
                if let id = validPostID(object(item, "tweet")?["id"]), let tweet = tweets[id],
                   let text = tweet["full_text"] as? String, !text.isEmpty,
                   recorded.insert("tweet-" + id).inserted {
                    let who = author(tweet["user_id_str"] as? String)
                    let date = parseDate(tweet["created_at"] as? String)
                    let kind: ReaderNotice.Kind
                    if validPostID(tweet["in_reply_to_status_id_str"]) != nil { kind = .reply }
                    else if validPostID(tweet["quoted_status_id_str"]) != nil { kind = .quote }
                    // The notification feed can contain suggested posts without any interaction.
                    else { kind = .post }
                    page.notices.append(ReaderNotice(id: "tweet-" + id, text: decodeEntities(text), postID: id,
                        kind: kind, author: who, date: date.timeIntervalSince1970 > 0 ? date : nil))
                }
            }
        }
        for key in messages.keys.sorted(by: {
            let lhs = milliseconds(messages[$0]?["timestampMs"]) ?? .distantPast
            let rhs = milliseconds(messages[$1]?["timestampMs"]) ?? .distantPast
            return lhs == rhs ? $0 < $1 : lhs > rhs
        }) { appendNotice(key) }
        if !messages.isEmpty && page.notices.isEmpty { throw ReaderFailure.malformed }
        return page
    }

    private struct ParsedTweet {
        let entryID: String
        let post: ReaderPost
        let sharedBy: String?
        let references: [ReaderPost]
    }

    static func homePage(from payload: [String: Any]) throws -> ReaderPage {
        guard let data = payload["data"] as? [String: Any] else { throw ReaderFailure.malformed }
        let instructions: [[String: Any]]?
        if let home = data["home"] as? [String: Any],
           let timeline = home["home_timeline_urt"] as? [String: Any],
           let value = timeline["instructions"] as? [[String: Any]] {
            instructions = value
        } else if let latest = data["home_latest_timeline"] as? [String: Any],
                  let value = latest["instructions"] as? [[String: Any]] {
            instructions = value
        } else if let latest = data["home_latest_timeline"] as? [String: Any],
                  let timeline = latest["timeline"] as? [String: Any],
                  let value = timeline["instructions"] as? [[String: Any]] {
            instructions = value
        } else {
            instructions = nil
        }
        guard let instructions else { throw ReaderFailure.malformed }
        return page(from: instructions)
    }

    private static func page(from instructions: [Object]) -> ReaderPage {
        let collected = collectTweets(from: instructions)
        var posts = Dictionary(collected.tweets.map { ($0.post.id, $0.post) },
                               uniquingKeysWith: { first, _ in first })
        for reference in collected.references where posts[reference.id] == nil {
            posts[reference.id] = reference
        }
        var seen = Set<String>()
        var entries = [ReaderEntry]()
        for tweet in collected.tweets where seen.insert(tweet.entryID).inserted {
            entries.append(ReaderEntry(id: tweet.entryID, postID: tweet.post.id, sharedBy: tweet.sharedBy))
        }
        return ReaderPage(entries: entries, posts: Array(posts.values), next: collected.next,
                          top: collected.top)
    }

    static func thread(from payload: [String: Any], postID: String) throws -> ReaderThread {
        let instructions = try threadInstructions(from: payload)
        let collected = collectTweets(from: instructions)
        // The response can interleave recommendations, siblings and actual descendants.
        // A position before or after the focal post does not establish a relationship.
        var seen = Set<String>()
        let posts = collected.tweets.map(\.post).filter { seen.insert($0.id).inserted }
        let index = Dictionary(uniqueKeysWithValues: posts.map { ($0.id, $0) })
        guard let focal = index[postID] else { throw ReaderFailure.malformed }
        var chain: Set = [postID]
        var ancestors = [ReaderPost]()
        var parentID = focal.replyToID
        while let id = parentID, let parent = index[id], chain.insert(id).inserted {
            ancestors.append(parent)
            parentID = parent.replyToID
        }
        var children = [String: [String]]()
        for post in posts where !chain.contains(post.id) {
            if let id = post.replyToID { children[id, default: []].append(post.id) }
        }
        var descendants = Set<String>()
        var pending = children[postID] ?? []
        while let id = pending.popLast() {
            if descendants.insert(id).inserted { pending += children[id] ?? [] }
        }
        let replies = posts.filter { descendants.contains($0.id) }
        let other = posts.filter { !chain.contains($0.id) && !descendants.contains($0.id) }
        let references = collected.references.filter { seen.insert($0.id).inserted }
        return ReaderThread(post: focal, ancestors: ancestors.reversed(), replies: replies,
                            otherPosts: other, references: references,
                            next: collected.next ?? collected.showMore)
    }

    static func threadPage(from payload: [String: Any], postID: String) throws -> ReaderThreadPage {
        let instructions = try threadInstructions(from: payload)
        let collected = collectTweets(from: instructions)
        var seen = Set<String>()
        let posts = collected.tweets.map(\.post).filter { seen.insert($0.id).inserted }
        let references = collected.references.filter { seen.insert($0.id).inserted }
        return ReaderThreadPage(posts: posts, references: references,
                                next: collected.next ?? collected.showMore)
    }

    private static func threadInstructions(from payload: [String: Any]) throws -> [[String: Any]] {
        guard let data = payload["data"] as? [String: Any] else { throw ReaderFailure.malformed }
        if let thread = data["threaded_conversation_with_injections_v2"] as? [String: Any],
           let value = thread["instructions"] as? [[String: Any]] {
            return value
        }
        if let thread = data["threaded_conversation_with_injections"] as? [String: Any],
           let value = thread["instructions"] as? [[String: Any]] {
            return value
        }
        throw ReaderFailure.malformed
    }

    private static func collectTweets(
        from instructions: [[String: Any]]
        ) -> (tweets: [ParsedTweet], references: [ReaderPost], next: String?, top: String?, showMore: String?) {
        var tweets = [ParsedTweet]()
        var references = [ReaderPost]()
        var next: String?
        var top: String?
        var showMore: String?

        func append(_ raw: [String: Any], pinned: Bool = false) {
            guard var parsed = parseTweet(raw) else { return }
            if pinned {
                var p = parsed.post
                p.isPinned = true
                parsed = ParsedTweet(entryID: parsed.entryID, post: p, sharedBy: parsed.sharedBy, references: parsed.references)
            }
            tweets.append(parsed)
            references.append(contentsOf: parsed.references)
        }

        func captureCursor(_ cursorObject: [String: Any], entryID: String) -> Bool {
            let type = cursorObject["entryType"] as? String ?? cursorObject["__typename"] as? String ?? ""
            guard type == "TimelineTimelineCursor" || entryID.hasPrefix("cursor-") else { return false }
            guard let value = cursorObject["value"] as? String, !value.isEmpty else { return true }
            // Current timelines send `cursor_type` and no entryId; older ones send `cursorType`.
            let cursorType = ((cursorObject["cursor_type"] as? String)
                ?? (cursorObject["cursorType"] as? String))?.lowercased() ?? ""
            if cursorType == "top" || entryID.hasPrefix("cursor-top") { top = value }
            else if cursorType == "bottom" || entryID.hasPrefix("cursor-bottom") { next = value }
            else if cursorType == "showmorethreads" || cursorType == "showmorethreadsprompt"
                        || cursorType == "showmore" || entryID.hasPrefix("cursor-showmore") {
                showMore = value
            }
            return true
        }

        func isPromoted(_ itemContent: [String: Any], entryID: String) -> Bool {
            if entryID.hasPrefix("promoted-") || entryID.hasPrefix("promotedTweet-") { return true }
            return itemContent["promotedMetadata"] != nil || itemContent["promoted_metadata"] != nil
        }

        func consume(_ content: [String: Any], entryID: String, pinned: Bool = false) {
            if captureCursor(content, entryID: entryID) { return }
            if let itemContent = content["itemContent"] as? [String: Any] {
                if captureCursor(itemContent, entryID: entryID) { return }
                if isPromoted(itemContent, entryID: entryID) { return }
                if let results = itemContent["tweet_results"] as? [String: Any],
                   let raw = results["result"] as? [String: Any] {
                    append(raw, pinned: pinned)
                }
            }
            if let items = content["items"] as? [[String: Any]] {
                for sub in items {
                    let subID = sub["entryId"] as? String ?? ""
                    guard let item = sub["item"] as? [String: Any],
                          let itemContent = item["itemContent"] as? [String: Any] else { continue }
                    if isPromoted(itemContent, entryID: subID) { continue }
                    if let results = itemContent["tweet_results"] as? [String: Any],
                       let raw = results["result"] as? [String: Any] {
                        append(raw)
                    } else if let cursorType = ((itemContent["cursor_type"] as? String)
                        ?? (itemContent["cursorType"] as? String))?.lowercased(),
                              cursorType == "showmorethreads" || cursorType == "showmorethreadsprompt" {
                        _ = captureCursor(itemContent, entryID: subID)
                    }
                }
            }
        }

        for instruction in instructions {
            let isPinnedInstruction = (instruction["type"] as? String) == "TimelinePinEntry"
            if let entry = instruction["entry"] as? Object, let content = entry["content"] as? Object {
                consume(content, entryID: entry["entryId"] as? String ?? "", pinned: isPinnedInstruction)
            }
            if let entries = instruction["entries"] as? [[String: Any]] {
                for entry in entries {
                    guard let content = entry["content"] as? [String: Any] else { continue }
                    consume(content, entryID: entry["entryId"] as? String ?? "")
                }
            }
            if let moduleItems = instruction["moduleItems"] as? [[String: Any]] {
                for sub in moduleItems {
                    let subID = sub["entryId"] as? String ?? ""
                    guard let item = sub["item"] as? [String: Any],
                          let itemContent = item["itemContent"] as? [String: Any] else { continue }
                    if let results = itemContent["tweet_results"] as? [String: Any],
                       let raw = results["result"] as? [String: Any] {
                        append(raw)
                    } else if let cursorType = ((itemContent["cursor_type"] as? String)
                        ?? (itemContent["cursorType"] as? String))?.lowercased(),
                              cursorType == "showmorethreads" || cursorType == "showmorethreadsprompt" {
                        _ = captureCursor(itemContent, entryID: subID)
                    }
                }
            }
        }
        return (tweets, references, next, top, showMore)
    }

    private static func parseTweet(_ raw: [String: Any], depth: Int = 0) -> ParsedTweet? {
        guard depth <= 2 else { return nil }
        let node: [String: Any]
        if let inner = raw["tweet"] as? [String: Any] {
            node = inner
        } else {
            node = raw
        }
        let legacy = node["legacy"] as? Object ?? [:]
        guard !legacy.isEmpty || node["details"] is Object,
              let id = (node["rest_id"] as? String) ?? (legacy["id_str"] as? String),
              !id.isEmpty else { return nil }
        let author = parseAuthor(node)

        if depth < 1,
           let retweet = legacy["retweeted_status_result"] as? [String: Any],
           let innerRaw = retweet["result"] as? [String: Any],
           let inner = parseTweet(innerRaw, depth: depth + 1) {
            return ParsedTweet(entryID: id, post: inner.post,
                               sharedBy: author?.name ?? inner.sharedBy ?? "其他用户",
                               references: inner.references)
        }
        guard let author else { return nil }

        // Some search results retain only language and conversation ID in legacy.
        let details = node["details"] as? Object
        let counts = node["counts"] as? Object ?? [:]
        let perspective = node["perspective"] as? Object ?? [:]
        var text = details?["full_text"] as? String ?? legacy["full_text"] as? String ?? ""
        var isLongForm = false
        let baseEntities = legacy["entities"] as? Object
        var entities = baseEntities ?? [:]
        if let urls = node["url_entities"] as? [Object], !urls.isEmpty { entities["urls"] = urls }
        if let note = node["note_tweet"] as? [String: Any],
           let result = note["note_tweet_results"] as? [String: Any],
           let object = result["result"] as? [String: Any],
           let long = object["text"] as? String, !long.isEmpty {
            text = long
            isLongForm = true
            entities = object["entity_set"] as? Object ?? entities
        }
        let media = parseMedia(from: legacy)
        let placeholders = baseEntities?["media"] as? [Object] ?? []
        let missingMedia = media.isEmpty && !placeholders.isEmpty
        // Display offsets refer to the original, encoded text. Keep it intact for copying and search.
        var visibleText: String?
        if missingMedia, !isLongForm, let details, text == details["full_text"] as? String,
           let suffix = mediaSuffix(text, id: id, details: details, placeholders: placeholders, entities: entities) {
            visibleText = decodeEntities(String(text[..<suffix]))
        }
        text = decodeEntities(text)

        var references = [ReaderPost]()
        var quotedID: String?
        let quoteContainer = node["quoted_status_result"] as? [String: Any]
            ?? legacy["quoted_status_result"] as? [String: Any]
        if depth < 1, let quoteRaw = quoteContainer?["result"] as? [String: Any],
           let quote = parseTweet(quoteRaw, depth: depth + 1) {
            quotedID = quote.post.id
            references.append(quote.post)
            references.append(contentsOf: quote.references)
        }

        let display = presentation(visibleText ?? text, entities: entities, legacy: legacy, media: media, quote: quotedID)
        let parsedCard = parseCard(from: node, links: display.links)
        let article = parseArticle(from: node, links: display.links)
        let communityNote = parseCommunityNote(from: node)
        var filteredLinks = display.links
        if let cardURL = parsedCard.linkCard?.url {
            filteredLinks.removeAll { normalizedLinkKey($0) == normalizedLinkKey(cardURL) }
        }
        if let articleURL = article?.url {
            filteredLinks.removeAll { normalizedLinkKey($0) == normalizedLinkKey(articleURL) }
        }
        let post = ReaderPost(
            id: id,
            author: author,
            publishedAt: milliseconds(details?["created_at_ms"]) ?? parseDate(legacy["created_at"] as? String),
            text: text,
            media: media,
            quotedID: quotedID,
            replyCount: counts["reply_count"] as? Int ?? legacy["reply_count"] as? Int,
            replyToID: object(node, "reply_to_results")?["rest_id"] as? String
                ?? legacy["in_reply_to_status_id_str"] as? String,
            liked: perspective["favorited"] as? Bool ?? legacy["favorited"] as? Bool,
            bookmarked: perspective["bookmarked"] as? Bool ?? legacy["bookmarked"] as? Bool,
            likeCount: counts["favorite_count"] as? Int ?? legacy["favorite_count"] as? Int,
            repostCount: counts["retweet_count"] as? Int ?? legacy["retweet_count"] as? Int,
            reposted: perspective["retweeted"] as? Bool ?? legacy["retweeted"] as? Bool,
            displayText: display.text == text ? nil : display.text,
            links: filteredLinks,
            hasUnloadedMedia: missingMedia,
            isLongForm: isLongForm,
            linkCard: article == nil ? parsedCard.linkCard : nil,
            poll: parsedCard.poll,
            communityNote: communityNote,
            article: article,
            languageCode: (legacy["lang"] as? String) ?? (details?["lang"] as? String)
        )
        return ParsedTweet(entryID: id, post: post, sharedBy: nil, references: references)
    }

    private static func parseAuthor(_ node: [String: Any]) -> ReaderPost.Author? {
        let user = ((node["core"] as? [String: Any])?["user_results"] as? [String: Any])?["result"] as? [String: Any]
        let core = user?["core"] as? [String: Any]
        let legacy = user?["legacy"] as? [String: Any]
        let fallback = (node["legacy"] as? [String: Any])?["user"] as? [String: Any]
        let name = core?["name"] as? String ?? legacy?["name"] as? String ?? fallback?["name"] as? String ?? ""
        let handle = core?["screen_name"] as? String
            ?? legacy?["screen_name"] as? String
            ?? fallback?["screen_name"] as? String
            ?? ""
        guard !name.isEmpty || !handle.isEmpty else { return nil }
        let isProtected = (legacy?["protected"] as? Bool) ?? ((user?["privacy"] as? [String: Any])?["protected"] as? Bool) ?? false
        let userID = (user?["rest_id"] as? String) ?? (fallback?["id_str"] as? String)
        return ReaderPost.Author(name: name.isEmpty ? handle : name, handle: handle.isEmpty ? name : handle,
                                 avatarURL: avatarURL(user ?? [:]) ?? avatarURL(fallback ?? [:]),
                                 verified: parseVerificationBadge(user),
                                 isProtected: isProtected,
                                 userID: userID)
    }

    // Compact results may identify the post's media without giving its t.co token. Only collapse
    // one trailing token outside the declared body, with a matching attachment and no external URL.
    private static func mediaSuffix(_ text: String, id: String, details: Object, placeholders: [Object],
                                    entities: Object) -> String.Index? {
        guard let bounds = details["display_text_range"] as? [NSNumber], bounds.count == 2,
              bounds.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() }),
              let start = bounds[0] as? Int, let end = bounds[1] as? Int, start >= 0, end >= start,
              let range = ReaderShortLink.ranges(in: text).last,
              text[range.upperBound...].allSatisfy(\.isWhitespace) else { return nil }
        let prefix = text[..<range.lowerBound]
        guard prefix.isEmpty || prefix.last?.isWhitespace == true else { return nil }
        let last = prefix.lastIndex(where: { !$0.isWhitespace })
        let body = prefix[..<(last.map { text.index(after: $0) } ?? text.startIndex)]
        guard end == body.unicodeScalars.count || end == body.utf16.count else { return nil }
        let token = String(text[range])
        let urls = entities["urls"] as? [Object] ?? []
        guard !urls.contains(where: { $0["url"] as? String == token }) else { return nil }
        for item in placeholders {
            if let key = item["url"] as? String, key != token { continue }
            guard let raw = item["expanded_url"] as? String, let url = URL(string: raw),
                  url.scheme == "https", let host = url.host?.lowercased(),
                  ["x.com", "twitter.com", "www.twitter.com", "www.x.com"].contains(host) else { continue }
            let path = Array(url.pathComponents.suffix(4))
            if path.count == 4, path[0] == "status", path[1] == id,
               ["photo", "video"].contains(path[2]), let index = Int(path[3]), index > 0 {
                return body.endIndex
            }
        }
        return nil
    }

    // Only hide a short link when the same attachment or a tappable link is rendered.
    private static func presentation(_ text: String, entities: Object?, legacy: Object,
                                     media: [ReaderPost.Media], quote: String?) -> (text: String, links: [URL]) {
        guard text.contains("t.co/") else { return (text, []) }
        var attachments = Set<String>()
        for name in ["extended_entities", "entities"] {
            let items = (legacy[name] as? Object)?["media"] as? [Object] ?? []
            for item in items {
                guard let key = item["url"] as? String,
                      let image = item["media_url_https"] as? String ?? item["media_url"] as? String,
                      media.contains(where: { $0.artwork == image }) else { continue }
                attachments.insert(key)
            }
        }
        if quote != nil, let key = (legacy["quoted_status_permalink"] as? Object)?["url"] as? String {
            attachments.insert(key)
        }
        var destinations = [String: URL]()
        for entity in entities?["urls"] as? [Object] ?? [] {
            guard let key = entity["url"] as? String, let raw = entity["expanded_url"] as? String,
                  let url = URL(string: raw), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil else { continue }
            if let quote, ["x.com", "twitter.com", "www.twitter.com", "www.x.com"].contains(host),
               url.path.hasSuffix("/status/" + quote) {
                attachments.insert(key)
            } else { destinations[key] = url }
        }
        var links = [URL]()
        var fragments = [String]()
        var end = text.endIndex
        var hasFollowingText = false
        for range in ReaderShortLink.ranges(in: text).reversed() {
            let key = String(text[range])
            let tail = text[range.upperBound..<end]
            fragments.append(String(tail))
            hasFollowingText = hasFollowingText || tail.contains { !$0.isWhitespace }
            if !attachments.contains(key) {
                if let url = destinations[key] {
                    links.append(url)
                    if hasFollowingText { fragments.append(url.host ?? key) }
                } else {
                    fragments.append(key)
                    hasFollowingText = true
                }
            }
            end = range.lowerBound
        }
        fragments.append(String(text[..<end]))
        let body = fragments.reversed().joined().trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<URL>()
        return (body, links.reversed().filter { seen.insert($0).inserted })
    }

    private static func videoVariants(_ raw: [Object]) -> [ReaderPost.Media.Variant] {
        var seen = Set<URL>()
        return raw.compactMap { entry -> ReaderPost.Media.Variant? in
            guard let address = entry["url"] as? String, let url = ReaderPost.Media.secureURL(address),
                  let mime = (entry["content_type"] as? String)?.lowercased().split(separator: ";").first else {
                return nil
            }
            let adaptive = mime == "application/x-mpegurl" || mime == "application/vnd.apple.mpegurl"
            guard adaptive || mime == "video/mp4" else { return nil }
            let rate = entry["bit_rate"] as? Int ?? entry["bitrate"] as? Int ?? 0
            return .init(url: url, bitrate: rate > 0 ? rate : nil, adaptive: adaptive)
        }.sorted {
            if $0.adaptive != $1.adaptive { return $0.adaptive }
            return ($0.bitrate ?? 0) > ($1.bitrate ?? 0)
        }.filter { seen.insert($0.url).inserted }
    }

    private static func parseMedia(from legacy: [String: Any]) -> [ReaderPost.Media] {
        let extended = (legacy["extended_entities"] as? [String: Any])?["media"] as? [[String: Any]]
        let fallback = (legacy["entities"] as? [String: Any])?["media"] as? [[String: Any]]
        let items = extended ?? fallback ?? []
        return items.compactMap { item in
            let artwork = item["media_url_https"] as? String ?? item["media_url"] as? String ?? ""
            let description = item["ext_alt_text"] as? String ?? ""
            let type = item["type"] as? String ?? ""
            var choices = [ReaderPost.Media.Variant]()
            if type == "video" || type == "animated_gif",
               let info = item["video_info"] as? [String: Any],
               let variants = info["variants"] as? [[String: Any]] {
                choices = videoVariants(variants)
            }
            let movie = choices.first?.url.absoluteString
            guard !artwork.isEmpty || movie != nil else { return nil }
            let original = item["original_info"] as? Object
            let dimensions = (item["video_info"] as? Object)?["aspect_ratio"] as? [Int]
            let width = original?["width"] as? Int ?? dimensions?.first ?? 0
            let height = original?["height"] as? Int ?? dimensions?.last ?? 0
            let duration = (item["video_info"] as? Object)?["duration_millis"] as? Int
            let mediaID = (item["id_str"] as? String) ?? (item["media_key"] as? String)
            let isGIF = type == "animated_gif"
            let warning = sensitiveMediaLabel(item)
            return ReaderPost.Media(artwork: artwork, description: description, movie: movie,
                                    aspectRatio: width > 0 && height > 0 ? Double(width) / Double(height) : nil,
                                    duration: isGIF ? nil : duration.map { max(1, $0 / 1000) },
                                    mediaID: mediaID?.isEmpty == false ? mediaID : nil,
                                    variants: choices,
                                    isAnimatedGIF: isGIF,
                                    sensitiveWarning: warning)
        }
    }

    private static func sensitiveMediaLabel(_ item: Object) -> String? {
        guard let warning = item["sensitive_media_warning"] as? Object else { return nil }
        let adult = (warning["adult_content"] as? Bool) == true
        let graphic = (warning["graphic_violence"] as? Bool) == true
        let other = (warning["other"] as? Bool) == true
        guard adult || graphic || other else { return nil }
        if adult && graphic { return "可能包含成人或敏感画面" }
        if adult { return "可能包含成人内容" }
        if graphic { return "可能包含敏感画面" }
        return "可能包含敏感内容"
    }

    private static func normalizedLinkKey(_ url: URL) -> String {
        var value = url.absoluteString.lowercased()
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    private static func safeWebURL(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }

    private static func parseCard(
        from node: Object,
        links: [URL]
    ) -> (linkCard: ReaderPost.LinkCard?, poll: ReaderPost.Poll?) {
        guard let card = node["card"] as? Object else { return (nil, nil) }
        let legacy = (card["legacy"] as? Object) ?? card
        let name = (legacy["name"] as? String ?? "").lowercased()
        let bindingList = legacy["binding_values"] as? [Object] ?? []
        var bindings = [String: Object]()
        for item in bindingList {
            if let key = item["key"] as? String, let val = item["value"] as? Object {
                bindings[key] = val
            }
        }
        guard !bindings.isEmpty else { return (nil, nil) }

        func stringValue(_ key: String) -> String? {
            guard let raw = (bindings[key]?["string_value"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { return nil }
            return decodeEntities(raw)
        }
        func boolValue(_ key: String) -> Bool? {
            if let value = bindings[key]?["boolean_value"] as? Bool { return value }
            if let str = bindings[key]?["string_value"] as? String {
                if str.lowercased() == "true" { return true }
                if str.lowercased() == "false" { return false }
            }
            return nil
        }
        func imageValue(_ keys: [String]) -> URL? {
            for key in keys {
                guard let image = bindings[key]?["image_value"] as? Object,
                      let url = profileImageURL(image["url"]) else { continue }
                return url
            }
            return nil
        }

        if name.contains("poll") {
            var choices = [ReaderPost.Poll.Choice]()
            for idx in 1...4 {
                guard let label = stringValue("choice\(idx)_label") else { continue }
                let count = Int(stringValue("choice\(idx)_count") ?? "0") ?? 0
                choices.append(.init(id: idx, label: label, count: max(0, count)))
            }
            guard choices.count >= 2 else { return (nil, nil) }
            let isFinal = boolValue("counts_are_final") ?? false
            let endsAt = parseISO8601(stringValue("end_datetime_utc"))
            let selected = stringValue("selected_choice").flatMap(Int.init)
            let cardURI = (card["url"] as? String) ?? (legacy["url"] as? String)
            let rawCardName = legacy["name"] as? String
            return (nil, ReaderPost.Poll(choices: choices, isFinal: isFinal, endsAt: endsAt, selectedChoice: selected,
                                         cardURI: cardURI, cardName: rawCardName))
        }

        if name.contains("unified_card"),
           let rawJSON = stringValue("unified_card"),
           let data = rawJSON.data(using: .utf8),
           let unified = try? JSONSerialization.jsonObject(with: data) as? Object {
            return (parseUnifiedLinkCard(unified, fallbackLinks: links), nil)
        }

        guard let title = stringValue("title") else { return (nil, nil) }
        let rawCardURL = stringValue("card_url")
        let resolvedURL: URL?
        if let candidate = safeWebURL(rawCardURL), candidate.host?.lowercased() != "t.co" {
            resolvedURL = candidate
        } else {
            resolvedURL = links.first ?? safeWebURL(rawCardURL)
        }
        guard let url = resolvedURL else { return (nil, nil) }
        let domain = stringValue("vanity_url") ?? stringValue("domain") ?? url.host ?? url.absoluteString
        let description = stringValue("description")
        let largeKeys = ["summary_photo_image_large", "photo_image_full_size_large",
                         "summary_photo_image_x_large", "player_image_large", "summary_photo_image"]
        let smallKeys = ["thumbnail_image_large", "thumbnail_image_original", "thumbnail_image"]
        let largeImageURL = imageValue(largeKeys)
        let imageURL = largeImageURL ?? imageValue(smallKeys)
        let isLarge = name.contains("large_image") || largeImageURL != nil
        return (ReaderPost.LinkCard(url: url, title: title, description: description,
                                    domain: domain, imageURL: imageURL, largeImage: isLarge), nil)
    }

    private static func parseUnifiedLinkCard(_ unified: Object, fallbackLinks: [URL]) -> ReaderPost.LinkCard? {
        let components = unified["component_objects"] as? [String: Object] ?? [:]
        let destinations = unified["destination_objects"] as? [String: Object] ?? [:]
        let mediaEntities = unified["media_entities"] as? [String: Object] ?? [:]

        var title: String?
        var subtitle: String?
        var destinationID: String?
        var mediaID: String?

        for (_, component) in components {
            let type = (component["type"] as? String ?? "").lowercased()
            let data = component["data"] as? Object ?? [:]
            if type == "details" {
                if let t = (data["title"] as? Object)?["content"] as? String, !t.isEmpty {
                    title = decodeEntities(t)
                }
                if let s = (data["subtitle"] as? Object)?["content"] as? String, !s.isEmpty {
                    subtitle = decodeEntities(s)
                }
                if destinationID == nil { destinationID = data["destination"] as? String }
            } else if type == "media" {
                if mediaID == nil { mediaID = data["id"] as? String }
                if destinationID == nil { destinationID = data["destination"] as? String }
            }
        }
        guard let title else { return nil }

        var destinationURL: URL?
        var vanity: String?
        if let destinationID, let dest = destinations[destinationID],
           let data = dest["data"] as? Object,
           let urlData = data["url_data"] as? Object {
            destinationURL = safeWebURL(urlData["url"] as? String)
            vanity = (urlData["vanity"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if destinationURL == nil {
            for (_, dest) in destinations {
                if let urlData = (dest["data"] as? Object)?["url_data"] as? Object,
                   let url = safeWebURL(urlData["url"] as? String) {
                    destinationURL = url
                    vanity = (urlData["vanity"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    break
                }
            }
        }
        guard let url = destinationURL ?? fallbackLinks.first else { return nil }
        var imageURL: URL?
        if let mediaID, let entity = mediaEntities[mediaID] {
            imageURL = profileImageURL(entity["media_url_https"])
        } else if let firstEntity = mediaEntities.values.first {
            imageURL = profileImageURL(firstEntity["media_url_https"])
        }
        let domain = (vanity?.isEmpty == false ? vanity! : nil) ?? url.host ?? url.absoluteString
        return ReaderPost.LinkCard(url: url, title: title, description: subtitle,
                                   domain: domain, imageURL: imageURL, largeImage: imageURL != nil)
    }

    private static func parseCommunityNote(from node: Object) -> ReaderPost.CommunityNote? {
        guard let pivot = node["birdwatch_pivot"] as? Object else { return nil }
        let body = ((pivot["subtitle"] as? Object)?["text"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !body.isEmpty else { return nil }
        let rawTitle = (pivot["title"] as? String ?? pivot["shorttitle"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let title = rawTitle.isEmpty ? "读者添加了背景信息" : decodeEntities(rawTitle)
        return ReaderPost.CommunityNote(title: title, body: decodeEntities(body))
    }

    private static func parseArticle(from node: Object, links: [URL]) -> ReaderPost.Article? {
        guard let result = object(node, "article", "article_results", "result") else { return nil }
        guard let rawTitle = (result["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawTitle.isEmpty else { return nil }
        let preview = (result["preview_text"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let coverURL = profileImageURL(object(result, "cover_media", "media_info")?["original_img_url"])
        let restID = result["rest_id"] as? String
        let articleLink = links.first(where: { $0.path.contains("/article") })
            ?? restID.flatMap { ReaderMutation.validID($0) ? URL(string: "https://x.com/i/article/\($0)") : nil }
        return ReaderPost.Article(
            title: decodeEntities(rawTitle),
            preview: preview?.isEmpty == false ? decodeEntities(preview!) : nil,
            coverURL: coverURL,
            url: articleLink
        )
    }

    private static func parseISO8601(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    private static func decodeEntities(_ value: String) -> String {
        value.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
    }

    private static func milliseconds(_ value: Any?) -> Date? {
        let raw = value as? String ?? (value as? NSNumber)?.stringValue
        guard let raw, let ms = Int64(raw), (1_000_000_000_000...9_999_999_999_999).contains(ms) else {
            return nil
        }
        return Date(timeIntervalSince1970: Double(ms) / 1000)
    }

    private static func parseDate(_ value: String?) -> Date {
        guard let value else { return Date(timeIntervalSince1970: 0) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE MMM dd HH:mm:ss Z yyyy"
        return formatter.date(from: value) ?? Date(timeIntervalSince1970: 0)
    }
}
