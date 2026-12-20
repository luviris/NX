import Foundation

/// Cookies from the active NX web account. Never persisted by this type.
struct ReaderXWebSession: Sendable {
    let cookieHeader: String
    let csrfToken: String
    let userID: String?
}

protocol ReaderXWebSessionProviding: Sendable {
    func session() async -> ReaderXWebSession?
    func updateCSRFToken(_ token: String) async
}

extension ReaderXWebSessionProviding {
    func updateCSRFToken(_ token: String) async {}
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
                if let existing = selected[cookie.name] {
                    if Self.shouldPrefer(cookie, over: existing) {
                        selected[cookie.name] = cookie
                    }
                } else {
                    selected[cookie.name] = cookie
                }
            }
            if selected["auth_token"] != nil, selected["ct0"] != nil { return selected }
        }
        return nil
    }

    private static func shouldPrefer(_ candidate: HTTPCookie, over existing: HTTPCookie) -> Bool {
        let candidateRoot = candidate.path == "/"
        let existingRoot = existing.path == "/"
        if candidateRoot != existingRoot { return candidateRoot }
        switch (candidate.expiresDate, existing.expiresDate) {
        case (let lhs?, let rhs?) where lhs != rhs:
            return lhs > rhs
        case (nil, _?):
            return false
        case (_?, nil):
            return true
        default:
            break
        }
        let candidateDotted = candidate.domain.hasPrefix(".")
        let existingDotted = existing.domain.hasPrefix(".")
        if candidateDotted != existingDotted { return candidateDotted }
        return false
    }
}

enum ReaderXWebRegistryParser {
    static func isValidQueryID(_ value: String) -> Bool {
        (16...64).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func isIgnoredAsset(_ filename: String) -> Bool {
        let lower = filename.lowercased()
        return lower.hasPrefix("messages-")
            || lower.hasPrefix("heart-flip-")
            || lower.hasPrefix("lottie-")
            || lower.hasPrefix("emoji-")
            || lower.hasPrefix("mf-manifest")
    }

    static func scriptURLs(in text: String, relativeTo baseURL: URL? = nil) -> [URL] {
        guard let xWebBase = URL(string: "https://abs.twimg.com/x-web/x-web/") else { return [] }
        let relativeBase = baseURL ?? xWebBase
        var found = [URL]()
        var seen = Set<URL>()
        let patterns: [(String, Int, Bool)] = [
            (#"https://abs\.twimg\.com/[A-Za-z0-9_./~-]+\.js"#, 0, false),
            (#"(?:\./)?assets/[A-Za-z0-9_.-]+\.js"#, 0, false),
            (#"(?:from|import\s*\(?)\s*["'`](\./[A-Za-z0-9_.-]+\.js)["'`]"#, 1, true)
        ]
        for (pattern, groupIndex, useRelativeBase) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in regex.matches(in: text, range: range) {
                guard match.numberOfRanges > groupIndex,
                      let value = Range(match.range(at: groupIndex), in: text) else { continue }
                let raw = String(text[value])
                let url: URL?
                if raw.hasPrefix("https://") {
                    url = URL(string: raw)
                } else if useRelativeBase {
                    url = URL(string: raw, relativeTo: relativeBase)?.absoluteURL
                } else {
                    url = URL(string: raw, relativeTo: xWebBase)?.absoluteURL
                }
                guard let url, url.scheme == "https", url.host == "abs.twimg.com",
                      !isIgnoredAsset(url.lastPathComponent),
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

    /// Extract lazy Vite route chunk imports immediately associated with the `/search` route
    /// (e.g. inside `startup-dynamic-*.js`) so `SearchByRawQuery` rediscovery can jump directly
    /// to the search chunk instead of exhausting the script scan cap on unrelated routes.
    static func searchRouteScriptURLs(in text: String, relativeTo baseURL: URL? = nil) -> [URL] {
        guard let xWebBase = URL(string: "https://abs.twimg.com/x-web/x-web/") else { return [] }
        let relativeBase = baseURL ?? xWebBase
        let markers = ["(`/search`)", "(\"/search\")", "('/search')"]
        var found = [URL]()
        var seen = Set<URL>()
        for marker in markers {
            var searchStart = text.startIndex
            while let range = text.range(of: marker, range: searchStart..<text.endIndex) {
                let fallbackStart = text.index(range.lowerBound, offsetBy: -800, limitedBy: text.startIndex) ?? text.startIndex
                let windowStart: String.Index
                if let fnStart = text.range(of: "function ", options: .backwards, range: fallbackStart..<range.lowerBound)?.lowerBound {
                    windowStart = fnStart
                } else {
                    windowStart = fallbackStart
                }
                let window = String(text[windowStart..<range.upperBound])
                for url in scriptURLs(in: window, relativeTo: relativeBase).reversed() where seen.insert(url).inserted {
                    found.append(url)
                }
                searchStart = range.upperBound
            }
        }
        return found
    }

    private static func priority(_ name: String) -> Int {
        if name.contains("entry-client") { return 0 }
        if name.hasPrefix("startup-dynamic") { return 1 }
        if name.hasPrefix("startup") { return 2 }
        if name.hasPrefix("main.") || name.hasPrefix("api.") || name.hasPrefix("bundle.") || name.hasPrefix("ondemand") {
            return 3
        }
        return 4
    }

    /// Classic `client-web` persisted operations (`queryId`/`operationName`, snake_case variables).
    static func legacyQueryIDs(in script: String) -> [String: String] {
        let between = #"\s*,\s*(?:["'`]?operationType["'`]?\s*:\s*["'`](?:query|mutation|subscription)["'`]\s*,\s*)?"#
        let patterns = [
            (#"(?<![\w$])["'`]?queryId["'`]?\s*:\s*["'`]([A-Za-z0-9_-]{16,64})["'`]"# + between + #"["'`]?operationName["'`]?\s*:\s*["'`]([A-Za-z0-9_]+)["'`]"#, 1, 2),
            (#"(?<![\w$])["'`]?operationName["'`]?\s*:\s*["'`]([A-Za-z0-9_]+)["'`]"# + between + #"["'`]?queryId["'`]?\s*:\s*["'`]([A-Za-z0-9_-]{16,64})["'`]"#, 2, 1)
        ]
        return extractQueryIDs(in: script, patterns: patterns)
    }

    /// Modern Vite/Relay `x-web` persisted operations (`params:{id,metadata,name}`, camelCase variables).
    static func relayQueryIDs(in script: String) -> [String: String] {
        let patterns = [
            (#"(?<![\w$])["'`]?id["'`]?\s*:\s*["'`]([A-Za-z0-9_-]{16,64})["'`]\s*,\s*(?:["'`]?metadata["'`]?\s*:\s*\{[^{}]*\}\s*,\s*)?["'`]?name["'`]?\s*:\s*["'`]([A-Za-z0-9_]+)["'`]"#, 1, 2)
        ]
        return extractQueryIDs(in: script, patterns: patterns)
    }

    static func queryIDs(in script: String) -> [String: String] {
        var operations = relayQueryIDs(in: script)
        operations.merge(legacyQueryIDs(in: script)) { _, legacy in legacy }
        return operations
    }

    private static func extractQueryIDs(
        in script: String,
        patterns: [(String, Int, Int)]
    ) -> [String: String] {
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
    var relayQueryIDs: [String: String]
    var prefersRelayMutations: Bool
    var bearer: String?
    var syncedAt: Date?
    var extraFeatures: [String: Bool]
    var extraVariables: [String: [String: Bool]]

    init(
        queryIDs: [String: String],
        relayQueryIDs: [String: String] = [:],
        prefersRelayMutations: Bool = false,
        bearer: String?,
        syncedAt: Date?,
        extraFeatures: [String: Bool] = [:],
        extraVariables: [String: [String: Bool]] = [:]
    ) {
        self.queryIDs = queryIDs
        self.relayQueryIDs = relayQueryIDs
        self.prefersRelayMutations = prefersRelayMutations
        self.bearer = bearer
        self.syncedAt = syncedAt
        self.extraFeatures = extraFeatures
        self.extraVariables = extraVariables
    }

    private enum CodingKeys: String, CodingKey {
        case queryIDs, relayQueryIDs, prefersRelayMutations, bearer, syncedAt, extraFeatures, extraVariables
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        queryIDs = try container.decode([String: String].self, forKey: .queryIDs)
        relayQueryIDs = try container.decodeIfPresent([String: String].self, forKey: .relayQueryIDs) ?? [:]
        prefersRelayMutations = try container.decodeIfPresent(Bool.self, forKey: .prefersRelayMutations) ?? false
        bearer = try container.decodeIfPresent(String.self, forKey: .bearer)
        syncedAt = try container.decodeIfPresent(Date.self, forKey: .syncedAt)
        extraFeatures = try container.decodeIfPresent([String: Bool].self, forKey: .extraFeatures) ?? [:]
        extraVariables = try container.decodeIfPresent([String: [String: Bool]].self, forKey: .extraVariables) ?? [:]
    }
}

protocol ReaderXWebRegistryStoring: Sendable {
    func loadRegistry() -> ReaderXWebRegistry?
    func saveRegistry(_ registry: ReaderXWebRegistry?)
}

/// Atomic disk cache for public X web GraphQL query IDs, feature flags and transaction key.
/// Never stores cookies, session tokens, user IDs or user content.
final class ReaderXWebBootstrapCache: ReaderXWebRegistryStoring, ReaderXWebTransactionStoring, @unchecked Sendable {
    private static let currentSchemaVersion = 3

    private struct Payload: Codable {
        var version: Int = ReaderXWebBootstrapCache.currentSchemaVersion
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
              decoded.version == Self.currentSchemaVersion else { return nil }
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

struct ReaderXWebRequestPolicy: Sendable {
    /// Maximum concurrent in-flight API calls to X endpoints.
    var maxConcurrentRequests: Int
    /// Token-bucket burst allowance before pacing engages (keeps 1-2 call user actions instant).
    var burstCapacity: Int
    /// Sustained spacing between API dispatches once burst tokens are consumed.
    var refillInterval: TimeInterval
    /// Extra pacing delay when an endpoint's remaining quota drops to or below `lowRemainingThreshold`.
    var lowQuotaDelay: TimeInterval
    /// Remaining quota threshold below which background/automatic requests defer and interactive calls slow down.
    var lowRemainingThreshold: Int
    /// Minimum interval between forced `/home` + JS registry refreshes triggered by 404/422.
    var registryRefreshCooldown: TimeInterval
    /// How long to remember an operation that still returns 404 after a fresh registry sync.
    var unsupportedOperationTTL: TimeInterval
    /// Cache TTL for resolved profile headers (`UserByRestId` / `UserByScreenName`) across tab switches.
    var profileCacheTTL: TimeInterval
    /// Base backoff for transient burst 429s when `x-rate-limit-remaining > 0`.
    var burst429BaseDelay: TimeInterval
    /// Maximum backoff for transient burst 429s when `x-rate-limit-remaining > 0`.
    var burst429MaxDelay: TimeInterval
    /// Maximum cooldown for true window exhaustion (`x-rate-limit-remaining == 0` or explicit `Retry-After`).
    var hard429MaxDelay: TimeInterval
    /// Number of static `abs.twimg.com` JS bundle chunks fetched concurrently per wave during bootstrap.
    var bootstrapScriptConcurrency: Int = 6
    /// Soft time budget (seconds) for scanning additional lazy chunks once bearer + transaction indices are ready (0 disables).
    var bootstrapScanBudget: TimeInterval = 8.0
    /// Delay before the single transient transport retry on `GET https://x.com/home` (e.g. proxy TLS reset).
    var bootstrapRetryDelay: TimeInterval = 0.25

    static let live = ReaderXWebRequestPolicy(
        maxConcurrentRequests: 2,
        burstCapacity: 2,
        refillInterval: 0.30,
        lowQuotaDelay: 0.75,
        lowRemainingThreshold: 5,
        registryRefreshCooldown: 300,
        unsupportedOperationTTL: 900,
        profileCacheTTL: 300,
        burst429BaseDelay: 15,
        burst429MaxDelay: 60,
        hard429MaxDelay: 900,
        bootstrapScriptConcurrency: 6,
        bootstrapScanBudget: 8.0,
        bootstrapRetryDelay: 0.25
    )

    static let testing = ReaderXWebRequestPolicy(
        maxConcurrentRequests: 2,
        burstCapacity: 100,
        refillInterval: 0,
        lowQuotaDelay: 0,
        lowRemainingThreshold: 5,
        registryRefreshCooldown: 300,
        unsupportedOperationTTL: 900,
        profileCacheTTL: 300,
        burst429BaseDelay: 15,
        burst429MaxDelay: 60,
        hard429MaxDelay: 900,
        bootstrapScriptConcurrency: 6,
        bootstrapScanBudget: 0,
        bootstrapRetryDelay: 0
    )
}

actor ReaderXWebSource: ReaderBrowseSource, ReaderViewer, ReaderSessionWriteProviding, ReaderMediaUploading, ReaderRateLimitReporting {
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

    private static let writeOperations: Set<String> = [
        "FavoriteTweet", "UnfavoriteTweet",
        "CreateRetweet", "DeleteRetweet",
        "CreateBookmark", "DeleteBookmark",
        "CreateTweet", "DeleteTweet"
    ]

    private static let relayWriteOperations: Set<String> = [
        "FavoriteTweet", "likeButtonControlUnfavoriteMutation",
        "CreateRetweet", "retweetButtonUnretweetMutation",
        "BookmarkAdd", "BookmarkDelete"
    ]

    private static let defaultRelayQueryIDs: [String: String] = [
        "SearchByRawQuery": "QdL99vVCm2_RvhKJ4Bdd5g",
        "FavoriteTweet": "gWHQmsY1Atd_XuOoMR2v5A",
        "likeButtonControlUnfavoriteMutation": "jd_5MSDRzKH4MJ3c4BmrqQ",
        "CreateRetweet": "lBRHQaQKWQwF0eaGzH209w",
        "retweetButtonUnretweetMutation": "TSIYEnua4u_yleM5nrWzFw",
        "BookmarkAdd": "9559L3Eb62SZndMSVHIeNw",
        "BookmarkDelete": "jTTS9lZmxUq-eYwmY8pHiA"
    ]

    private static let defaultQueryIDs: [String: String] = [
        "HomeLatestTimeline": "lAKISuk_McyDUlhS2Zmv4A",
        "HomeTimeline": "Dw2wl35E3OV4X6UlEAf0bg",
        "TweetDetail": "lAupyVZsL-_LtGuRfwzAaQ",
        "UserByRestId": "mxaYWwt52eAb6OAzYHMVzg",
        "UserByScreenName": "AMIBMjtxEEATh4z8V9GtRg",
        "UserTweets": "mN2hRhHZqFTDnh7vOo1O7A",
        "UserTweetsAndReplies": "JttRpZ1SFc67ffAiIdivOw",
        "UserRepliesTimeline": "h-KouIis2bIeU7N4KW99sw",
        "UserMedia": "o3AFZstutfMe1EMu7T_Rqg",
        "Likes": "T3d9dQSqYsXq277yhUgNJQ",
        "Bookmarks": "-o3LMml9J5Q8INq3-2dxlw",
        "SearchByRawQuery": "QdL99vVCm2_RvhKJ4Bdd5g",
        "FavoriteTweet": "lI07N6Otwv1PhnEgXILM7A",
        "UnfavoriteTweet": "ZYKSe-w7KEslx3JhSIk5LA",
        "CreateRetweet": "mbRO74GrOvSfRcJnlMapnQ",
        "DeleteRetweet": "ZyZigVsNiFO6v1dEks1eWg",
        "CreateBookmark": "aoDbu3RHznuiSkQ9aNM67Q",
        "DeleteBookmark": "Wlmlj2-xzyS1GN3a6cj-mQ",
        "CreateTweet": "l4hk8uVGvR-a8kzQ4nOhPA",
        "CreateNoteTweet": "seOZkIS8AysCGfPo6yYPVA",
        "DeleteTweet": "nxpZCY2K-I6QoFHAHeojFQ",
        "ListLatestTweetsTimeline": "2TemLyqrMpTeAmysdbnVqw",
        "ListsManagementPageTimeline": "R6o3R_S8_j44hF2-r-c0-A",
        "Followers": "RE3xM4v1QcKYtlhEEcEuig",
        "Following": "28TzLNUpOoduwH1w8n3vlw",
        "BookmarkSearchTimeline": "3oJut4IhGMVdPga7KzAbRw",
        "ExplorePage": "pacRL-pH8WzSkAzhWAJoGQ"
    ]

    private static let timelineFeatures = #"{"rweb_video_screen_enabled":false,"rweb_cashtags_enabled":true,"profile_label_improvements_pcf_label_in_post_enabled":true,"responsive_web_profile_redirect_enabled":true,"rweb_tipjar_consumption_enabled":false,"verified_phone_label_enabled":false,"creator_subscriptions_tweet_preview_api_enabled":true,"responsive_web_graphql_timeline_navigation_enabled":true,"responsive_web_graphql_exclude_directive_enabled":true,"responsive_web_graphql_skip_user_profile_image_extensions_enabled":false,"premium_content_api_read_enabled":false,"communities_web_enable_tweet_community_results_fetch":true,"c9s_tweet_anatomy_moderator_badge_enabled":true,"responsive_web_grok_analyze_button_fetch_trends_enabled":false,"responsive_web_grok_analyze_post_followups_enabled":true,"rweb_cashtags_composer_attachment_enabled":true,"responsive_web_jetfuel_frame":true,"rweb_sports_post_context_enabled":true,"x_elections_post_context_enabled":true,"responsive_web_grok_share_attachment_enabled":true,"responsive_web_grok_annotations_enabled":true,"articles_preview_enabled":true,"responsive_web_edit_tweet_api_enabled":true,"rweb_conversational_replies_downvote_enabled":false,"graphql_is_translatable_rweb_tweet_is_translatable_enabled":true,"view_counts_everywhere_api_enabled":true,"longform_notetweets_consumption_enabled":true,"responsive_web_twitter_article_tweet_consumption_enabled":true,"content_disclosure_indicator_enabled":true,"content_disclosure_ai_generated_indicator_enabled":true,"responsive_web_grok_show_grok_translated_post":true,"responsive_web_grok_analysis_button_from_backend":true,"post_ctas_fetch_enabled":true,"freedom_of_speech_not_reach_fetch_enabled":true,"standardized_nudges_misinfo":true,"tweet_with_visibility_results_prefer_gql_limited_actions_policy_enabled":true,"longform_notetweets_rich_text_read_enabled":true,"longform_notetweets_inline_media_enabled":true,"responsive_web_nested_quote_preview_enabled":true,"responsive_web_grok_image_annotation_enabled":true,"responsive_web_grok_imagine_annotation_enabled":true,"responsive_web_made_on_x_label_enabled":false,"responsive_web_grok_community_note_auto_translation_is_enabled":true,"responsive_web_enhance_cards_enabled":false,"rweb_video_timestamps_enabled":true,"tweet_awards_web_tipping_enabled":false,"tweetypie_unmention_optimization_enabled":true,"responsive_web_media_download_video_enabled":false}"#

    private static let createTweetFeatures: String = ReaderXWebRegistryParser.mergedFeaturesJSON(
        base: timelineFeatures,
        extras: [
            "creator_subscriptions_quote_tweet_preview_enabled": false,
            "responsive_web_grok_bio_auto_translation_is_enabled": false,
            "responsive_web_twitter_article_notes_tab_enabled": true
        ]
    )

    private static let tweetFieldToggles =
        #"{"withArticleRichContentState":true,"withArticlePlainText":false,"withGrokAnalyze":false,"withDisallowedReplyControls":false}"#

    private struct RateLimitBucket {
        var limit: Int?
        var remaining: Int?
        var resetAt: Date?
        var blockedUntil: Date?
        var consecutive429Count = 0
    }

    private struct CachedProfile {
        let userID: String
        let author: ReaderPost.Author
        let details: ReaderProfileDetails
        let fetchedAt: Date
    }

    private static let bootstrapBucket = "__bootstrap__"
    private static let optionalOperations: Set<String> = [
        "ExplorePage", "BookmarkSearchTimeline", "UserRepliesTimeline", "SearchByRawQuery"
    ]

    private let sessions: any ReaderXWebSessionProviding
    private let transport: any ReaderXWebTransport
    private let transactionID: (@Sendable (String, String) async -> String?)?
    private let storage: (any ReaderXWebRegistryStoring)?
    private let registryLifetime: TimeInterval
    private let onTransactionSnapshot: (@Sendable (ReaderXWebTransactionSnapshot) async -> Void)?
    private let onInvalidateTransaction: (@Sendable () async -> Void)?
    private let diagnostics: (any ReaderDiagnosticsReporting)?
    private let policy: ReaderXWebRequestPolicy
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var registry: ReaderXWebRegistry
    private var refreshTask: Task<ReaderXWebRegistry, Error>?
    private var lastForceRefreshAttemptAt: Date?
    private var lastWriteRefreshAttemptAt: Date?
    private var rotatedCSRFSource: String?
    private var rotatedCSRFToken: String?
    private var unsupportedOperations = [String: Date]()
    private var seenTweetIDs = [ReaderFeed: [String]]()
    private var seenTweetIDSets = [ReaderFeed: Set<String>]()
    private var rateLimits = [String: RateLimitBucket]()
    private var resolvedUserIDs = [String: String]()
    private var cachedProfiles = [String: CachedProfile]()
    private var inFlightUserLookups = [String: Task<(String, ReaderPost.Author, ReaderProfileDetails), Error>]()
    private var vmapCache = [URL: [ReaderPost.Media.Variant]]()
    private var activeUserID: String?
    private var activeRequestCount = 0
    private var slotWaiters = [(id: UUID, continuation: CheckedContinuation<Void, Error>)]()
    private var cancelledSlotWaiters = Set<UUID>()
    private var nextTokenAllowedAt: Date = .distantPast
    private enum SearchError: Error { case endpointMissing }
    private struct HTTPFailure: Error {
        let failure: ReaderFailure
        let status: Int
    }
    private struct MutationFailure: Error {
        let writeError: ReaderWriteError
        let status: Int?
        var isSchemaOrNotFound: Bool = false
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
        diagnostics: (any ReaderDiagnosticsReporting)? = nil,
        policy: ReaderXWebRequestPolicy = .live,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            guard seconds > 0 else { return }
            let nanos = UInt64(min(seconds, 30) * 1_000_000_000)
            try await Task.sleep(nanoseconds: nanos)
        }
    ) {
        self.sessions = sessions
        self.transport = transport
        self.transactionID = transactionID
        self.storage = storage
        self.registryLifetime = registryLifetime
        self.onTransactionSnapshot = onTransactionSnapshot
        self.onInvalidateTransaction = onInvalidateTransaction
        self.diagnostics = diagnostics
        self.policy = policy
        self.now = now
        self.sleep = sleep
        var seeded = Self.defaultQueryIDs
        var seededRelay = Self.defaultRelayQueryIDs
        var prefersRelay = false
        var resolvedBearer = bearer
        var resolvedSyncedAt: Date? = bearer == nil ? nil : now()
        var extraFeatures: [String: Bool] = [:]
        var extraVariables: [String: [String: Bool]] = [:]
        if let cached = storage?.loadRegistry() {
            for (name, value) in cached.queryIDs where ReaderXWebRegistryParser.isValidQueryID(value) {
                seeded[name] = value
            }
            for (name, value) in cached.relayQueryIDs where ReaderXWebRegistryParser.isValidQueryID(value) {
                seededRelay[name] = value
            }
            prefersRelay = cached.prefersRelayMutations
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
            if name == Self.searchOperation || (Self.relayWriteOperations.contains(name) && !Self.writeOperations.contains(name)) {
                seededRelay[name] = value
            }
        }
        registry = ReaderXWebRegistry(
            queryIDs: seeded,
            relayQueryIDs: seededRelay,
            prefersRelayMutations: prefersRelay,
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
        rateLimits.removeAll()
        resolvedUserIDs.removeAll()
        cachedProfiles.removeAll()
        vmapCache.removeAll()
        unsupportedOperations.removeAll()
        lastForceRefreshAttemptAt = nil
        lastWriteRefreshAttemptAt = nil
        rotatedCSRFSource = nil
        rotatedCSRFToken = nil
        nextTokenAllowedAt = .distantPast
    }

    func clearBootstrapCache() async {
        registry = ReaderXWebRegistry(
            queryIDs: Self.defaultQueryIDs,
            relayQueryIDs: Self.defaultRelayQueryIDs,
            prefersRelayMutations: false,
            bearer: nil,
            syncedAt: nil
        )
        lastForceRefreshAttemptAt = nil
        lastWriteRefreshAttemptAt = nil
        unsupportedOperations.removeAll()
        storage?.saveRegistry(nil)
        await onInvalidateTransaction?()
    }

    func invalidateProfileCache(handle: String?) async {
        if let handle {
            let key = "handle:\(handle.lowercased())"
            if let existing = cachedProfiles.removeValue(forKey: key) {
                cachedProfiles.removeValue(forKey: "id:\(existing.userID)")
            }
        } else if let uid = activeUserID {
            if let existing = cachedProfiles.removeValue(forKey: "id:\(uid)") {
                cachedProfiles.removeValue(forKey: "handle:\(existing.author.handle.lowercased())")
            }
        } else {
            cachedProfiles.removeAll()
        }
    }

    func shouldDeferBackgroundRequest(for feed: ReaderFeed) async -> Bool {
        let op = feed == .following ? "HomeLatestTimeline" : "HomeTimeline"
        let current = now()
        if isBucketBlocked(Self.bootstrapBucket, at: current) || isBucketBlocked(op, at: current) {
            return true
        }
        return isLowRemainingQuota(for: op, at: current)
    }

    func isCoolingDown(for section: ReaderSection) async -> Bool {
        let current = now()
        if isBucketBlocked(Self.bootstrapBucket, at: current) { return true }
        let bucket: String
        switch section {
        case .media: bucket = "HomeLatestTimeline"
        case .bookmarks: bucket = "Bookmarks"
        case .bookmarkSearch: bucket = "BookmarkSearchTimeline"
        case .list: bucket = "ListLatestTweetsTimeline"
        case .explore: bucket = "guide"
        case .followers: bucket = "Followers"
        case .following: bucket = "Following"
        case .notifications: bucket = "notifications/all"
        case .accounts: bucket = "search/typeahead"
        case .search: bucket = Self.searchOperation
        case .profile(_, let tab):
            switch tab {
            case .posts: bucket = "UserTweets"
            case .replies: bucket = "UserRepliesTimeline"
            case .media: bucket = "UserMedia"
            case .likes: bucket = "Likes"
            }
        }
        return isBucketBlocked(bucket, at: current)
    }

    func rateLimitBlockedUntil(for bucket: String) -> Date? {
        guard let until = rateLimits[bucket]?.blockedUntil, until > now() else { return nil }
        return until
    }

    private func isBucketBlocked(_ bucket: String, at current: Date) -> Bool {
        guard let until = rateLimits[bucket]?.blockedUntil else { return false }
        return until > current
    }

    private func isLowRemainingQuota(for bucket: String, at current: Date) -> Bool {
        guard policy.lowRemainingThreshold > 0,
              let state = rateLimits[bucket],
              let remaining = state.remaining,
              remaining <= policy.lowRemainingThreshold else {
            return false
        }
        if let resetAt = state.resetAt, resetAt <= current {
            return false
        }
        return true
    }

    private func cancelSlotWaiter(_ id: UUID) {
        if let idx = slotWaiters.firstIndex(where: { $0.id == id }) {
            let waiter = slotWaiters.remove(at: idx)
            waiter.continuation.resume(throwing: CancellationError())
        } else {
            cancelledSlotWaiters.insert(id)
        }
    }

    private func acquireRequestSlot(bucket: String, exemptFromPacing: Bool) async throws {
        try Task.checkCancellation()
        let maxConcurrent = max(1, policy.maxConcurrentRequests)
        if activeRequestCount >= maxConcurrent {
            let waiterID = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled || cancelledSlotWaiters.remove(waiterID) != nil {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    slotWaiters.append((waiterID, continuation))
                }
            } onCancel: {
                Task { await self.cancelSlotWaiter(waiterID) }
            }
            cancelledSlotWaiters.remove(waiterID)
            if Task.isCancelled {
                releaseRequestSlot()
                throw CancellationError()
            }
        } else {
            activeRequestCount += 1
        }

        guard !exemptFromPacing else { return }
        let current = now()
        var delay: TimeInterval = 0
        if policy.refillInterval > 0 {
            let burstWindow = Double(max(0, policy.burstCapacity - 1)) * policy.refillInterval
            let earliestAllowed = nextTokenAllowedAt.addingTimeInterval(-burstWindow)
            if current < earliestAllowed {
                delay = earliestAllowed.timeIntervalSince(current)
            }
            nextTokenAllowedAt = max(nextTokenAllowedAt, current).addingTimeInterval(policy.refillInterval)
        }
        if isLowRemainingQuota(for: bucket, at: current), policy.lowQuotaDelay > 0 {
            delay += policy.lowQuotaDelay
        }
        if delay > 0 {
            do {
                try await sleep(delay)
                try Task.checkCancellation()
            } catch {
                releaseRequestSlot()
                throw error
            }
        }
    }

    private func releaseRequestSlot() {
        if !slotWaiters.isEmpty {
            let next = slotWaiters.removeFirst()
            next.continuation.resume()
        } else {
            activeRequestCount = max(0, activeRequestCount - 1)
        }
    }

    private func sendGoverned(
        _ request: URLRequest,
        bucket: String,
        exemptFromPacing: Bool = false
    ) async throws -> (Data, HTTPURLResponse) {
        if isBucketBlocked(bucket, at: now()) {
            throw HTTPFailure(failure: .limited, status: 429)
        }
        try await acquireRequestSlot(bucket: bucket, exemptFromPacing: exemptFromPacing)
        defer { releaseRequestSlot() }
        if isBucketBlocked(bucket, at: now()) {
            throw HTTPFailure(failure: .limited, status: 429)
        }
        let (data, response) = try await transport.send(request)
        observeRateLimitHeaders(bucket: bucket, response: response)
        return (data, response)
    }

    private static func parseRetryAfter(_ header: String?, now: Date) -> TimeInterval? {
        guard let raw = header?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let seconds = TimeInterval(raw), seconds.isFinite, seconds > 0 {
            return seconds
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
        if let date = formatter.date(from: raw), date > now {
            return date.timeIntervalSince(now)
        }
        return nil
    }

    private func observeRateLimitHeaders(bucket: String, response: HTTPURLResponse) {
        let current = now()
        var state = rateLimits[bucket] ?? RateLimitBucket()
        if let rawLimit = response.value(forHTTPHeaderField: "x-rate-limit-limit"),
           let limit = Int(rawLimit.trimmingCharacters(in: .whitespacesAndNewlines)), limit >= 0 {
            state.limit = limit
        }
        var headerRemaining: Int?
        if let rawRem = response.value(forHTTPHeaderField: "x-rate-limit-remaining"),
           let rem = Int(rawRem.trimmingCharacters(in: .whitespacesAndNewlines)), rem >= 0 {
            headerRemaining = rem
            state.remaining = rem
        }
        var headerResetAt: Date?
        if let rawReset = response.value(forHTTPHeaderField: "x-rate-limit-reset"),
           let epoch = TimeInterval(rawReset.trimmingCharacters(in: .whitespacesAndNewlines)),
           epoch.isFinite, epoch > 0 {
            let date = Date(timeIntervalSince1970: epoch)
            headerResetAt = date
            state.resetAt = date
        }
        if (200...299).contains(response.statusCode) {
            state.consecutive429Count = 0
            state.blockedUntil = nil
            rateLimits[bucket] = state
            return
        }
        if response.statusCode == 429 {
            applyRateLimitBackoff(
                to: &state,
                response: response,
                headerRemaining: headerRemaining,
                headerResetAt: headerResetAt,
                now: current
            )
            rateLimits[bucket] = state
            return
        }
        if state.limit != nil || state.remaining != nil || state.resetAt != nil {
            rateLimits[bucket] = state
        }
    }

    private func recordBodyRateLimit(bucket: String, response: HTTPURLResponse?) {
        let current = now()
        var state = rateLimits[bucket] ?? RateLimitBucket()
        let headerRemaining = response?
            .value(forHTTPHeaderField: "x-rate-limit-remaining")
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let headerResetAt = response?
            .value(forHTTPHeaderField: "x-rate-limit-reset")
            .flatMap { TimeInterval($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .flatMap { ($0.isFinite && $0 > 0) ? Date(timeIntervalSince1970: $0) : nil }
        applyRateLimitBackoff(
            to: &state,
            response: response,
            headerRemaining: headerRemaining,
            headerResetAt: headerResetAt,
            now: current
        )
        rateLimits[bucket] = state
    }

    private func applyRateLimitBackoff(
        to state: inout RateLimitBucket,
        response: HTTPURLResponse?,
        headerRemaining: Int?,
        headerResetAt: Date?,
        now current: Date
    ) {
        state.consecutive429Count += 1
        let cooldown: TimeInterval
        if let retrySeconds = Self.parseRetryAfter(response?.value(forHTTPHeaderField: "Retry-After"), now: current) {
            cooldown = min(policy.hard429MaxDelay, max(2, retrySeconds))
        } else if let rem = headerRemaining, rem == 0,
                  let resetAt = headerResetAt, resetAt > current {
            // Confirmed 15-minute window exhaustion from X server headers.
            cooldown = min(policy.hard429MaxDelay, max(5, resetAt.timeIntervalSince(current)))
        } else if let rem = headerRemaining, rem > 0 {
            // Transient edge / burst 429 while window quota remains: short escalating backoff,
            // never lock the user out for the full 15-minute x-rate-limit-reset window.
            let exp = policy.burst429BaseDelay * pow(2.0, Double(min(state.consecutive429Count - 1, 3)))
            cooldown = min(policy.burst429MaxDelay, max(5, exp))
        } else if let resetAt = headerResetAt, resetAt > current, resetAt.timeIntervalSince(current) <= 120 {
            cooldown = max(10, resetAt.timeIntervalSince(current))
        } else {
            let exp = 20.0 * pow(2.0, Double(min(state.consecutive429Count - 1, 3)))
            cooldown = min(180, max(10, exp))
        }
        state.blockedUntil = current.addingTimeInterval(cooldown)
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
        } catch let mutation as MutationFailure {
            let elapsed = Int(max(0, ProcessInfo.processInfo.systemUptime - started) * 1000)
            let failure: ReaderFailure
            switch mutation.writeError {
            case .authorization, .account: failure = .forbidden
            case .limited, .antiAutomation: failure = .limited
            case .offline: failure = .offline
            default: failure = .unavailable
            }
            diagnostics?.record(operation: operation, elapsedMs: elapsed,
                                outcome: .failed(failure: failure, http: mutation.status, error: nil))
            throw mutation.writeError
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
        let parsed = try ReaderXWebParsing.homePageWithPendingVMAPs(from: payload)
        let page = await hydrateVMAPs(in: parsed.page, pending: parsed.pendingVMAPs)
        if case .initial = request {
            seenTweetIDs[feed] = []
            seenTweetIDSets[feed] = []
        }
        recordSeen(page.entries, in: feed)
        return page
    }

    private func hydrateVMAPs(
        in page: ReaderPage,
        pending: [String: ReaderXWebParsing.PendingCardVMAP]
    ) async -> ReaderPage {
        guard !pending.isEmpty else { return page }
        let posts = await hydrateVMAPs(in: page.posts, pending: pending)
        return ReaderPage(entries: page.entries, posts: posts, next: page.next, top: page.top)
    }

    private func hydrateVMAPs(
        in thread: ReaderThread,
        pending: [String: ReaderXWebParsing.PendingCardVMAP]
    ) async -> ReaderThread {
        guard !pending.isEmpty else { return thread }
        let all = [thread.post] + thread.ancestors + thread.replies + thread.otherPosts + thread.references
        let hydrated = await hydrateVMAPs(in: all, pending: pending)
        let byID = Dictionary(hydrated.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ReaderThread(
            post: byID[thread.post.id] ?? thread.post,
            ancestors: thread.ancestors.map { byID[$0.id] ?? $0 },
            replies: thread.replies.map { byID[$0.id] ?? $0 },
            otherPosts: thread.otherPosts.map { byID[$0.id] ?? $0 },
            references: thread.references.map { byID[$0.id] ?? $0 },
            next: thread.next
        )
    }

    private func hydrateVMAPs(
        in page: ReaderThreadPage,
        pending: [String: ReaderXWebParsing.PendingCardVMAP]
    ) async -> ReaderThreadPage {
        guard !pending.isEmpty else { return page }
        let hydrated = await hydrateVMAPs(in: page.posts + page.references, pending: pending)
        let byID = Dictionary(hydrated.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ReaderThreadPage(
            posts: page.posts.map { byID[$0.id] ?? $0 },
            references: page.references.map { byID[$0.id] ?? $0 },
            next: page.next
        )
    }

    private func hydrateVMAPs(
        in posts: [ReaderPost],
        pending: [String: ReaderXWebParsing.PendingCardVMAP]
    ) async -> [ReaderPost] {
        guard !pending.isEmpty else { return posts }
        var uncachedURLs = [URL]()
        var seenURLs = Set<URL>()
        for info in pending.values where vmapCache[info.url] == nil {
            if seenURLs.insert(info.url).inserted {
                uncachedURLs.append(info.url)
                if uncachedURLs.count >= 8 { break }
            }
        }
        if !uncachedURLs.isEmpty {
            let transport = self.transport
            let userAgent = Self.userAgent
            let fetched = await withTaskGroup(of: (URL, [ReaderPost.Media.Variant]?).self) { group in
                for url in uncachedURLs {
                    group.addTask {
                        var request = URLRequest(url: url)
                        request.httpMethod = "GET"
                        request.timeoutInterval = 8
                        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                        request.setValue("application/xml, text/xml;q=0.9, */*;q=0.8", forHTTPHeaderField: "Accept")
                        guard let (data, response) = try? await transport.send(request),
                              (200...299).contains(response.statusCode) else {
                            return (url, nil)
                        }
                        let variants = ReaderXWebParsing.vmapVariants(from: data)
                        return (url, variants.isEmpty ? nil : variants)
                    }
                }
                var results = [URL: [ReaderPost.Media.Variant]]()
                for await (url, variants) in group {
                    if let variants { results[url] = variants }
                }
                return results
            }
            if !fetched.isEmpty {
                if vmapCache.count + fetched.count > 128 {
                    vmapCache.removeAll(keepingCapacity: true)
                }
                for (url, variants) in fetched {
                    vmapCache[url] = variants
                }
            }
        }
        return posts.map { post in
            guard let info = pending[post.id],
                  let variants = vmapCache[info.url], !variants.isEmpty,
                  let movie = variants.first?.url.absoluteString else {
                return post
            }
            var updated = post
            let mediaItem = ReaderPost.Media(
                artwork: info.artwork,
                description: info.description,
                movie: movie,
                aspectRatio: info.aspectRatio,
                duration: info.duration,
                mediaID: info.mediaID,
                variants: variants,
                isAnimatedGIF: false,
                sensitiveWarning: nil
            )
            if updated.media.isEmpty || !updated.media.contains(where: {
                ($0.mediaID != nil && $0.mediaID == mediaItem.mediaID) || $0.movie == mediaItem.movie
            }) {
                updated.media.append(mediaItem)
            }
            updated.hasUnloadedMedia = false
            if let existingCard = updated.linkCard {
                updated.linkCard = ReaderPost.LinkCard(
                    url: existingCard.url,
                    title: existingCard.title,
                    description: existingCard.description,
                    domain: existingCard.domain,
                    imageURL: nil,
                    largeImage: false,
                    isVideoCard: true
                )
            }
            return updated
        }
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
            let parsed = try ReaderXWebParsing.threadWithPendingVMAPs(from: payload, postID: postID)
            return await hydrateVMAPs(in: parsed.thread, pending: parsed.pendingVMAPs)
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
            let parsed = try ReaderXWebParsing.threadPageWithPendingVMAPs(from: payload, postID: postID)
            return await hydrateVMAPs(in: parsed.page, pending: parsed.pendingVMAPs)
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
                    try await submitToggleMutation(
                        legacyOp: add ? "FavoriteTweet" : "UnfavoriteTweet",
                        legacyVariables: ["tweet_id": id],
                        relayOp: add ? "FavoriteTweet" : "likeButtonControlUnfavoriteMutation",
                        relayVariables: ["tweetId": id],
                        session: session
                    )
                    return nil
                case .repost(let id, let add):
                    guard ReaderMutation.validID(id) else { throw ReaderWriteError.invalid }
                    try await submitToggleMutation(
                        legacyOp: add ? "CreateRetweet" : "DeleteRetweet",
                        legacyVariables: add
                            ? ["tweet_id": id, "dark_request": false]
                            : ["source_tweet_id": id, "dark_request": false],
                        relayOp: add ? "CreateRetweet" : "retweetButtonUnretweetMutation",
                        relayVariables: ["tweetId": id],
                        session: session
                    )
                    return nil
                case .bookmark(let id, let add):
                    guard ReaderMutation.validID(id) else { throw ReaderWriteError.invalid }
                    try await submitToggleMutation(
                        legacyOp: add ? "CreateBookmark" : "DeleteBookmark",
                        legacyVariables: ["tweet_id": id],
                        relayOp: add ? "BookmarkAdd" : "BookmarkDelete",
                        relayVariables: ["tweetId": id],
                        session: session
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
                        forcePOST: true,
                        isMutation: true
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
                    let (data, resp) = try await sendWithCSRFRetry(
                        bucket: "friendships",
                        session: session
                    ) { activeSession in
                        var req = await self.authorizedRequest(
                            endpoint,
                            method: "POST",
                            body: formBody,
                            bearer: bearer,
                            session: activeSession
                        )
                        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                        return req
                    }
                    try mapWriteResponse(status: resp.statusCode, data: data)
                    if let cached = cachedProfiles.removeValue(forKey: "id:\(targetUserID)") {
                        cachedProfiles.removeValue(forKey: "handle:\(cached.author.handle.lowercased())")
                    }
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
                    let bodyData = Data(encoded.utf8)
                    let (data, resp) = try await sendWithCSRFRetry(
                        bucket: "caps",
                        session: session
                    ) { activeSession in
                        var req = await self.authorizedRequest(
                            endpoint,
                            method: "POST",
                            body: bodyData,
                            bearer: bearer,
                            session: activeSession
                        )
                        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                        return req
                    }
                    try mapWriteResponse(status: resp.statusCode, data: data)
                    return nil
                case .publish(let text, let replyTo, let quoteID):
                    return try await createTweet(
                        payload: ReaderComposePayload(text: text, replyTo: replyTo, quoteID: quoteID),
                        session: session
                    )
                case .publishRich(let payload):
                    return try await createTweet(payload: payload, session: session)
                }
            } catch let mutation as MutationFailure {
                throw mutation
            } catch let writeErr as ReaderWriteError {
                throw MutationFailure(writeError: writeErr, status: nil)
            } catch let http as HTTPFailure {
                let mapped: ReaderWriteError
                switch http.failure {
                case .forbidden: mapped = .authorization
                case .limited: mapped = .limited
                case .offline: mapped = .offline
                default:
                    mapped = (400..<500).contains(http.status) ? .rejected : .unknown
                }
                throw MutationFailure(writeError: mapped, status: http.status)
            } catch let failure as ReaderFailure {
                let mapped: ReaderWriteError
                switch failure {
                case .forbidden: mapped = .authorization
                case .limited: mapped = .limited
                case .offline: mapped = .offline
                default: mapped = .unknown
                }
                throw MutationFailure(writeError: mapped, status: nil)
            } catch {
                if let urlError = error as? URLError,
                   urlError.code == .notConnectedToInternet || urlError.code == .networkConnectionLost {
                    throw MutationFailure(writeError: .offline, status: nil)
                }
                throw MutationFailure(writeError: .unknown, status: nil)
            }
        }
    }

    private func submitToggleMutation(
        legacyOp: String,
        legacyVariables: [String: Any],
        relayOp: String,
        relayVariables: [String: Any],
        session: ReaderXWebSession
    ) async throws {
        // Ensure initial bootstrap has populated prefersRelayMutations before picking the primary protocol.
        if registry.bearer == nil || registry.syncedAt == nil {
            _ = try? await ensureRegistry(session: session, force: false)
        }
        let preferRelay = registry.prefersRelayMutations
        let attempts: [(op: String, vars: [String: Any], useRelay: Bool)] = preferRelay
            ? [(relayOp, relayVariables, true), (legacyOp, legacyVariables, false)]
            : [(legacyOp, legacyVariables, false), (relayOp, relayVariables, true)]

        var lastError: Error?
        for (index, attempt) in attempts.enumerated() {
            do {
                _ = try await graphQL(
                    operation: attempt.op,
                    variables: attempt.vars,
                    features: nil,
                    fieldToggles: nil,
                    session: session,
                    forcePOST: true,
                    isMutation: true,
                    useRelayQueryID: attempt.useRelay
                )
                return
            } catch {
                lastError = error
                let isLast = index == attempts.count - 1
                guard !isLast, Self.shouldFallbackMutationVariant(after: error) else {
                    throw error
                }
            }
        }
        if let lastError { throw lastError }
    }

    private static func shouldFallbackMutationVariant(after error: Error) -> Bool {
        if let mutation = error as? MutationFailure {
            return mutation.isSchemaOrNotFound
        }
        if let http = error as? HTTPFailure {
            return http.status == 404 || http.status == 422
        }
        return false
    }

    private func mapWriteResponse(status: Int, data: Data) throws {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let errors = object?["errors"] as? [[String: Any]] ?? []
        if !errors.isEmpty, let specific = Self.classifyMutationErrors(errors, operation: nil) {
            if case .limited = specific {
                throw MutationFailure(writeError: .limited, status: 429)
            }
            if !(200..<300).contains(status) {
                throw MutationFailure(writeError: specific, status: status)
            }
            // Some REST/card endpoints return HTTP 200 with a top-level errors array on failure.
            if object?["id_str"] == nil && object?["card"] == nil && object?["card_uri"] == nil
                && object?["media_id_string"] == nil && object?["media_id"] == nil {
                throw MutationFailure(writeError: specific, status: status)
            }
        }
        switch status {
        case 200..<300: return
        case 401: throw MutationFailure(writeError: .authorization, status: status)
        case 403:
            let codes = Self.extractErrorCodes(from: errors)
            if !codes.isDisjoint(with: [27, 32, 64, 89, 99, 215, 239, 326, 353, 392]) {
                throw MutationFailure(writeError: .authorization, status: status)
            }
            throw MutationFailure(writeError: .rejected, status: status)
        case 429: throw MutationFailure(writeError: .limited, status: status)
        case 400..<500: throw MutationFailure(writeError: .rejected, status: status)
        default: throw MutationFailure(writeError: .unknown, status: status)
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
            "semantic_annotation_ids": [],
            "disallowed_reply_options": NSNull()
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
            let cardURI = try await createPollCard(
                options: payload.pollOptions,
                durationMinutes: payload.pollDurationMinutes,
                session: session
            )
            variables["card_uri"] = cardURI
        }
        let response = try await graphQL(
            operation: "CreateTweet",
            variables: variables,
            features: Self.createTweetFeatures,
            fieldToggles: nil,
            session: session,
            forcePOST: true,
            isMutation: true
        )
        if let id = Self.extractCreatedTweetID(from: response) {
            return id
        }
        if let errors = response["errors"] as? [[String: Any]], !errors.isEmpty,
           let classified = Self.classifyMutationErrors(errors, operation: "CreateTweet") {
            throw MutationFailure(writeError: classified, status: 200)
        }
        throw ReaderWriteError.unknown
    }

    private static func extractCreatedTweetID(from response: [String: Any]) -> String? {
        guard let data = response["data"] as? [String: Any] else { return nil }
        for containerKey in ["create_tweet", "notetweet_create"] {
            guard let created = data[containerKey] as? [String: Any],
                  let results = created["tweet_results"] as? [String: Any],
                  let rawResult = results["result"] as? [String: Any] else { continue }
            let result = (rawResult["tweet"] as? [String: Any]) ?? rawResult
            if let id = result["rest_id"] as? String, ReaderMutation.validID(id) {
                return id
            }
            if let legacy = result["legacy"] as? [String: Any],
               let id = legacy["id_str"] as? String, ReaderMutation.validID(id) {
                return id
            }
        }
        return nil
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
        let (data, resp) = try await sendWithCSRFRetry(bucket: "caps", session: session) { activeSession in
            var req = await self.authorizedRequest(endpoint, method: "POST", body: formBody, bearer: bearer, session: activeSession)
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            return req
        }
        try mapWriteResponse(status: resp.statusCode, data: data)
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
        let (initData, initResp) = try await sendWithCSRFRetry(bucket: "media/upload", session: session) { activeSession in
            var initReq = await self.authorizedRequest(
                uploadURL,
                method: "POST",
                body: Data((initComps.percentEncodedQuery ?? "").utf8),
                bearer: bearer,
                session: activeSession
            )
            initReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            return initReq
        }
        try mapWriteResponse(status: initResp.statusCode, data: initData)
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
            let chunk = data[(data.startIndex + offset)..<(data.startIndex + end)]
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
            let (appendData, appendResp) = try await sendGoverned(appendReq, bucket: "media/upload", exemptFromPacing: true)
            try mapWriteResponse(status: appendResp.statusCode, data: appendData)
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
        let (finData, finResp) = try await sendGoverned(finReq, bucket: "media/upload", exemptFromPacing: true)
        try mapWriteResponse(status: finResp.statusCode, data: finData)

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
                let (sData, sResp) = try await sendGoverned(statusReq, bucket: "media/upload", exemptFromPacing: true)
                try mapWriteResponse(status: sResp.statusCode, data: sData)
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
            _ = try? await sendGoverned(metaReq, bucket: "media/metadata", exemptFromPacing: true)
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
            } else if let cached = resolvedUserIDs[handle.lowercased()] {
                resolvedID = cached
            } else {
                let (uid, _, _) = try await resolveUserProfile(handle: handle, session: session)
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
            let (data, response) = try await sendGoverned(request, bucket: "search/typeahead")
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
            let uid: String
            if cursor != nil, handle == nil {
                guard let id = session.userID else { throw ReaderFailure.forbidden }
                uid = id
            } else if cursor != nil, let handle, let cachedUID = resolvedUserIDs[handle.lowercased()] {
                uid = cachedUID
            } else {
                let (resolvedUID, author, details) = try await resolveUserProfile(handle: handle, session: session)
                uid = resolvedUID
                profile = author
                profileDetails = details
            }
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
        let parsed = try ReaderXWebParsing.sectionWithPendingVMAPs(from: payload, section: section)
        let page = await hydrateVMAPs(in: parsed.page, pending: parsed.pendingVMAPs)
        let index = Dictionary(page.posts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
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
        "__relay_internal__pv__brandpartnerreviewenabledrelayprovider": false,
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
        let parsed = try ReaderXWebParsing.sectionWithPendingVMAPs(from: payload, section: .search(term, order: order))
        let page = await hydrateVMAPs(in: parsed.page, pending: parsed.pendingVMAPs)
        let index = Dictionary(page.posts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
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
        let parsed = try ReaderXWebParsing.homePageWithPendingVMAPs(from: payload)
        let page = await hydrateVMAPs(in: parsed.page, pending: parsed.pendingVMAPs)
        let index = Dictionary(page.posts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        candidates += page.entries.compactMap { index[$0.postID] }
        var seen = Set<String>()
        let posts = candidates.filter {
            (matches($0.author) || $0.text.localizedStandardContains(term)) && seen.insert($0.id).inserted
        }.sorted { $0.publishedAt > $1.publishedAt }
        return ReaderSectionPage(searchScope: scope, posts: posts, references: references + page.posts)
    }

    private func resolveUserProfile(
        handle: String?,
        session: ReaderXWebSession
    ) async throws -> (String, ReaderPost.Author, ReaderProfileDetails) {
        let cacheKey: String
        var lookup: [String: Any] = ["withSafetyModeUserFields": true]
        if let handle {
            cacheKey = "handle:\(handle.lowercased())"
            lookup["screen_name"] = handle
        } else if let id = session.userID {
            cacheKey = "id:\(id)"
            lookup["userId"] = id
        } else {
            throw ReaderFailure.forbidden
        }

        let currentTime = now()
        if policy.profileCacheTTL > 0,
           let cached = cachedProfiles[cacheKey],
           currentTime.timeIntervalSince(cached.fetchedAt) < policy.profileCacheTTL {
            return (cached.userID, cached.author, cached.details)
        }
        if let existing = inFlightUserLookups[cacheKey] {
            return try await existing.value
        }

        let op = handle == nil ? "UserByRestId" : "UserByScreenName"
        let lookupVars = lookup
        let task = Task<(String, ReaderPost.Author, ReaderProfileDetails), Error> {
            let user = try await self.graphQL(
                operation: op,
                variables: lookupVars,
                features: Self.timelineFeatures,
                fieldToggles: nil,
                session: session
            )
            let parsed = try ReaderXWebParsing.user(from: user)
            if handle == nil, parsed.0 != session.userID { throw ReaderFailure.forbidden }
            return parsed
        }
        inFlightUserLookups[cacheKey] = task
        defer { inFlightUserLookups.removeValue(forKey: cacheKey) }

        let (resolvedUID, author, details) = try await task.value
        resolvedUserIDs[author.handle.lowercased()] = resolvedUID
        if let handle { resolvedUserIDs[handle.lowercased()] = resolvedUID }
        if policy.profileCacheTTL > 0 {
            if cachedProfiles.count > 128 {
                let cutoff = now().addingTimeInterval(-policy.profileCacheTTL)
                cachedProfiles = cachedProfiles.filter { $0.value.fetchedAt > cutoff }
            }
            let entry = CachedProfile(userID: resolvedUID, author: author, details: details, fetchedAt: now())
            cachedProfiles["id:\(resolvedUID)"] = entry
            cachedProfiles["handle:\(author.handle.lowercased())"] = entry
            if let handle {
                cachedProfiles["handle:\(handle.lowercased())"] = entry
            }
        }
        return (resolvedUID, author, details)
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
        let (data, response) = try await sendGoverned(request, bucket: "notifications/all")
        try validate(status: response.statusCode)
        return try ReaderXWebParsing.notifications(from: data)
    }

    private func exploreTrends(session: ReaderXWebSession) async throws -> ReaderSectionPage {
        let current = try await ensureRegistry(session: session, force: false)
        guard let bearer = current.bearer else { throw ReaderFailure.unavailable }
        if let guideURL = URL(string: "https://api.x.com/2/guide.json?include_profile_interstitial_type=1&include_blocking=1&include_blocked_by=1&include_followed_by=1&include_want_retweets=1&include_mute_edge=1&include_can_dm=1&skip_status=1&cards_platform=Web-12&include_cards=1&include_ext_alt_text=true&include_quote_count=true&include_reply_count=1&tweet_mode=extended&include_entities=true&include_user_entities=true&include_ext_media_color=true&send_error_codes=true&simple_quoted_tweet=true&count=20&candidate_source=trends&include_page_configuration=false&entity_tokens=false") {
            let req = await readRequest(guideURL, bearer: bearer, session: session)
            do {
                let (data, resp) = try await sendGoverned(req, bucket: "guide")
                if resp.statusCode == 429 {
                    throw HTTPFailure(failure: .limited, status: 429)
                }
                if resp.statusCode == 401 || resp.statusCode == 403 {
                    throw HTTPFailure(failure: .forbidden, status: resp.statusCode)
                }
                if (200...299).contains(resp.statusCode),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let parsed = ReaderXWebParsing.trends(from: obj)
                    if !parsed.isEmpty {
                        return ReaderSectionPage(trends: parsed)
                    }
                }
            } catch let http as HTTPFailure where http.failure == .limited || http.failure == .forbidden {
                throw http
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Fall back to ExplorePage only on non-auth, non-rate-limit errors.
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
        forcePOST: Bool = false,
        isMutation: Bool = false,
        useRelayQueryID: Bool = false
    ) async throws -> [String: Any] {
        var remainingSchemaHeals = 2
        var allowRefresh = true
        var forceRefreshNext = false
        var didRefreshRegistry = false
        var dynamicFeaturesBase = features
        let entryTime = now()
        if isBucketBlocked(operation, at: entryTime) {
            throw HTTPFailure(failure: .limited, status: 429)
        }
        if !isMutation, let until = unsupportedOperations[operation], until > entryTime {
            if operation == Self.searchOperation { throw SearchError.endpointMissing }
            throw HTTPFailure(failure: .unavailable, status: 404)
        }
        while true {
            let current: ReaderXWebRegistry
            let wasForcedRefresh = forceRefreshNext
            do {
                current = try await ensureRegistry(
                    session: session,
                    force: forceRefreshNext,
                    requiredOperation: forceRefreshNext ? operation : nil
                )
                if wasForcedRefresh {
                    didRefreshRegistry = true
                }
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
            let resolvedQueryID: String?
            if useRelayQueryID {
                resolvedQueryID = current.relayQueryIDs[operation] ?? Self.defaultRelayQueryIDs[operation]
            } else if operation == Self.searchOperation {
                resolvedQueryID = current.relayQueryIDs[operation] ?? current.queryIDs[operation]
            } else {
                resolvedQueryID = current.queryIDs[operation]
            }
            guard let bearer = current.bearer, !bearer.isEmpty,
                  let queryID = resolvedQueryID,
                  ReaderXWebRegistryParser.isValidQueryID(queryID) else {
                throw ReaderFailure.unavailable
            }
            var effectiveVariables = variables
            if let extraVars = current.extraVariables[operation] {
                for (key, value) in extraVars where effectiveVariables[key] == nil {
                    effectiveVariables[key] = value
                }
            }
            let effectiveFeatures = dynamicFeaturesBase.map {
                ReaderXWebRegistryParser.mergedFeaturesJSON(base: $0, extras: current.extraFeatures)
            }
            let (data, http) = try await sendWithCSRFRetry(
                bucket: operation,
                session: session
            ) { activeSession in
                guard let req = await self.makeRequest(
                    operation: operation,
                    queryID: queryID,
                    variables: effectiveVariables,
                    features: effectiveFeatures,
                    fieldToggles: fieldToggles,
                    bearer: bearer,
                    session: activeSession,
                    forcePOST: forcePOST
                ) else { throw ReaderFailure.unavailable }
                return req
            }
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if http.statusCode == 404, !allowRefresh {
                if !isMutation, Self.optionalOperations.contains(operation), policy.unsupportedOperationTTL > 0 {
                    unsupportedOperations[operation] = now().addingTimeInterval(policy.unsupportedOperationTTL)
                }
                if operation == Self.searchOperation { throw SearchError.endpointMissing }
            }

            if remainingSchemaHeals > 0,
               [400, 422].contains(http.statusCode) || isQueryError(object) {
                var healed = false
                let missing = ReaderXWebRegistryParser.missingFeatures(in: object)
                if !missing.isEmpty {
                    if dynamicFeaturesBase == nil {
                        dynamicFeaturesBase = "{}"
                        healed = true
                    }
                    if registry.extraFeatures.count >= 64 {
                        // Evict oldest accumulated flags so 422 self-healing never freezes permanently.
                        registry.extraFeatures.removeAll()
                    }
                    for key in missing where registry.extraFeatures[key] == nil && registry.extraFeatures.count < 64 {
                        registry.extraFeatures[key] = false
                        healed = true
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
                    remainingSchemaHeals -= 1
                    continue
                }
            }

            let isEmptyAuthless403 = isMutation
                && http.statusCode == 403
                && ((object?["errors"] as? [[String: Any]])?.isEmpty != false)
            let retryable = [404, 422].contains(http.statusCode) || isQueryError(object) || isEmptyAuthless403
            if retryable, allowRefresh {
                let currentNow = now()
                let isWriteOp = isMutation || Self.writeOperations.contains(operation) || Self.relayWriteOperations.contains(operation)
                let lastRefresh = isWriteOp ? lastWriteRefreshAttemptAt : lastForceRefreshAttemptAt
                let cooldown = isWriteOp ? min(policy.registryRefreshCooldown, 60) : policy.registryRefreshCooldown
                let canForceRefresh = !isBucketBlocked(Self.bootstrapBucket, at: currentNow)
                    && (lastRefresh == nil || currentNow.timeIntervalSince(lastRefresh!) >= cooldown)
                if canForceRefresh {
                    diagnostics?.record(operation: .bootstrap, elapsedMs: 0,
                                        outcome: .registryRefresh(http: http.statusCode))
                    if isWriteOp {
                        lastWriteRefreshAttemptAt = currentNow
                    } else {
                        lastForceRefreshAttemptAt = currentNow
                    }
                    allowRefresh = false
                    forceRefreshNext = true
                    continue
                } else {
                    if http.statusCode == 404 {
                        if !isMutation, Self.optionalOperations.contains(operation), policy.unsupportedOperationTTL > 0 {
                            unsupportedOperations[operation] = currentNow.addingTimeInterval(policy.unsupportedOperationTTL)
                        }
                        if operation == Self.searchOperation { throw SearchError.endpointMissing }
                    }
                }
            }
            do {
                return try decode(
                    object,
                    status: http.statusCode,
                    rawData: data,
                    response: http,
                    mutationOperation: isMutation ? operation : nil,
                    didRefreshRegistry: didRefreshRegistry
                )
            } catch let failure as HTTPFailure where failure.failure == .limited && http.statusCode != 429 {
                recordBodyRateLimit(bucket: operation, response: http)
                throw failure
            } catch let mutation as MutationFailure where mutation.writeError == .limited && http.statusCode != 429 {
                recordBodyRateLimit(bucket: operation, response: http)
                throw mutation
            }
        }
    }

    private func effectiveSession(_ base: ReaderXWebSession) -> ReaderXWebSession {
        guard let rotated = rotatedCSRFToken,
              !rotated.isEmpty,
              rotatedCSRFSource == base.csrfToken,
              rotated != base.csrfToken else {
            return base
        }
        let updatedCookie = Self.replacingCookie(named: "ct0", with: rotated, in: base.cookieHeader)
        return ReaderXWebSession(cookieHeader: updatedCookie, csrfToken: rotated, userID: base.userID)
    }

    private static func replacingCookie(named name: String, with value: String, in header: String) -> String {
        var replaced = false
        var parts = header.split(separator: ";").map { raw -> String in
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("\(name)=") {
                replaced = true
                return "\(name)=\(value)"
            }
            return trimmed
        }.filter { !$0.isEmpty }
        if !replaced {
            parts.append("\(name)=\(value)")
        }
        return parts.joined(separator: "; ")
    }

    private static func extractRotatedCSRFToken(from response: HTTPURLResponse) -> String? {
        guard let url = response.url else { return nil }
        var headers: [String: String] = [:]
        for (rawKey, rawValue) in response.allHeaderFields {
            guard let key = rawKey as? String, let value = rawValue as? String else { continue }
            headers[key] = value
        }
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: headers, for: url) {
            if cookie.name == "ct0", !cookie.value.isEmpty {
                return cookie.value
            }
        }
        return nil
    }

    private static func responseContainsCSRFError(_ data: Data) -> Bool {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let errors = object["errors"] as? [[String: Any]] else { return false }
        return errors.contains { error in
            if (error["code"] as? Int) == 353 { return true }
            let message = (error["message"] as? String ?? "").lowercased()
            return message.contains("csrf")
        }
    }

    private func observeRotatedCSRF(
        in response: HTTPURLResponse,
        baseSession: ReaderXWebSession,
        currentToken: String
    ) async -> String? {
        guard let freshToken = Self.extractRotatedCSRFToken(from: response),
              freshToken != currentToken else {
            return nil
        }
        rotatedCSRFSource = baseSession.csrfToken
        rotatedCSRFToken = freshToken
        await sessions.updateCSRFToken(freshToken)
        return freshToken
    }

    private func sendWithCSRFRetry(
        bucket: String,
        session: ReaderXWebSession,
        exemptFromPacing: Bool = false,
        buildRequest: (ReaderXWebSession) async throws -> URLRequest
    ) async throws -> (Data, HTTPURLResponse) {
        let initialSession = effectiveSession(session)
        let firstRequest = try await buildRequest(initialSession)
        let (data, response) = try await sendGoverned(firstRequest, bucket: bucket, exemptFromPacing: exemptFromPacing)
        let rotated = await observeRotatedCSRF(in: response, baseSession: session, currentToken: initialSession.csrfToken)
        guard response.statusCode == 403,
              Self.responseContainsCSRFError(data),
              rotated != nil else {
            return (data, response)
        }
        let refreshedSession = effectiveSession(session)
        let retryRequest = try await buildRequest(refreshedSession)
        let (retryData, retryResponse) = try await sendGoverned(retryRequest, bucket: bucket, exemptFromPacing: true)
        _ = await observeRotatedCSRF(in: retryResponse, baseSession: session, currentToken: refreshedSession.csrfToken)
        return (retryData, retryResponse)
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
        let activeSession = effectiveSession(session)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        request.setValue(activeSession.cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue(activeSession.csrfToken, forHTTPHeaderField: "x-csrf-token")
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
        if ReaderXWebTransactionParser.shouldAttachTransactionID(to: url),
           let value = await transactionID?(method, url.path), !value.isEmpty {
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

    private static func extractErrorCodes(from errors: [[String: Any]]) -> Set<Int> {
        var codes = Set<Int>()
        for error in errors {
            if let code = error["code"] as? Int {
                codes.insert(code)
            } else if let str = error["code"] as? String, let code = Int(str) {
                codes.insert(code)
            }
            if let ext = error["extensions"] as? [String: Any] {
                if let code = ext["code"] as? Int {
                    codes.insert(code)
                } else if let str = ext["code"] as? String, let code = Int(str) {
                    codes.insert(code)
                }
            }
        }
        return codes
    }

    private static func isIdempotentMutationSuccess(
        errors: [[String: Any]],
        operation: String
    ) -> Bool {
        let codes = extractErrorCodes(from: errors)
        let messages = errors.compactMap { ($0["message"] as? String)?.lowercased() }
        switch operation {
        case "FavoriteTweet":
            return codes.contains(139) || messages.contains { $0.contains("already favorited") }
        case "CreateRetweet":
            return codes.contains(327) || messages.contains { $0.contains("already retweeted") }
        case "CreateBookmark", "BookmarkAdd":
            return codes.contains(405) || messages.contains { $0.contains("already bookmarked") }
        case "UnfavoriteTweet", "likeButtonControlUnfavoriteMutation":
            return messages.contains { $0.contains("not favorited") || $0.contains("already unfavorited") }
        case "DeleteRetweet", "retweetButtonUnretweetMutation":
            return messages.contains { $0.contains("not retweeted") || $0.contains("already unretweeted") }
        case "DeleteBookmark", "BookmarkDelete":
            return messages.contains { $0.contains("not bookmarked") || $0.contains("bookmark does not exist") }
        default:
            return false
        }
    }

    private static func classifyMutationErrors(
        _ errors: [[String: Any]],
        operation: String?
    ) -> ReaderWriteError? {
        let codes = extractErrorCodes(from: errors)
        let messages = errors.compactMap { ($0["message"] as? String)?.lowercased() }
        let extNames = Set(errors.compactMap { (($0["extensions"] as? [String: Any])?["name"] as? String)?.lowercased() })
        if !codes.isDisjoint(with: [27, 32, 64, 89, 99, 215, 239, 326, 353, 392])
            || !extNames.isDisjoint(with: ["authorizationerror", "accessdeniedbybouncer"]) {
            return .authorization
        }
        if !codes.isDisjoint(with: [88, 143, 161, 185, 205, 344, 501])
            || extNames.contains("ratelimitexceeded") {
            return .limited
        }
        if !codes.isDisjoint(with: [225, 226, 227, 228, 283, 292, 381, 382, 429])
            || messages.contains(where: { $0.contains("automated") }) {
            return .antiAutomation
        }
        if codes.contains(187) || messages.contains(where: { $0.contains("duplicate") }) {
            return .duplicate
        }
        if codes.contains(186) || messages.contains(where: { $0.contains("bit shorter") || $0.contains("too long") }) {
            return .tooLong
        }
        if !codes.isDisjoint(with: [432, 433, 444, 499])
            || messages.contains(where: { $0.contains("restricted who can reply") || ($0.contains("reply") && $0.contains("not allowed")) }) {
            return .replyRestricted
        }
        if !codes.isDisjoint(with: [34, 50, 63, 108, 111, 136, 142, 144, 168, 179, 328, 385, 406, 421, 422, 425, 442, 451, 456, 460, 461, 462, 463, 465, 496])
            || extNames.contains("genericnotfound") {
            return .unavailableTarget
        }
        if !codes.isDisjoint(with: [158, 160, 162, 386]) {
            return .rejected
        }
        if operation != nil && !errors.isEmpty {
            return .rejected
        }
        return nil
    }

    private static func hasNonEmptyMutationData(
        _ dataMap: [String: Any]?,
        operation: String
    ) -> Bool {
        guard let dataMap, !dataMap.isEmpty else { return false }
        if operation == "CreateTweet" || operation == "CreateNoteTweet" {
            return extractCreatedTweetID(from: ["data": dataMap]) != nil
        }
        func containsValue(_ node: Any) -> Bool {
            if node is NSNull { return false }
            if let dict = node as? [String: Any] {
                return dict.values.contains { containsValue($0) }
            }
            if let array = node as? [Any] {
                return !array.isEmpty
            }
            return true
        }
        return dataMap.values.contains { containsValue($0) }
    }

    private func decode(
        _ object: [String: Any]?,
        status: Int,
        rawData: Data? = nil,
        response: HTTPURLResponse? = nil,
        mutationOperation: String? = nil,
        didRefreshRegistry: Bool = false
    ) throws -> [String: Any] {
        if let mutationOperation, !(200...299).contains(status) {
            let schemaMismatch = status == 404 || status == 422 || isQueryError(object)
            if let errors = object?["errors"] as? [[String: Any]], !errors.isEmpty,
               let classified = Self.classifyMutationErrors(errors, operation: mutationOperation) {
                throw MutationFailure(
                    writeError: classified,
                    status: status,
                    isSchemaOrNotFound: schemaMismatch && classified == .rejected
                )
            }
            if status == 401 {
                throw MutationFailure(writeError: .authorization, status: status)
            }
            if status == 403 {
                // If /home succeeded with 200 right before this retry, cookies are valid and an
                // empty-body 403 indicates edge/anti-automation rejection rather than sign-out.
                throw MutationFailure(
                    writeError: didRefreshRegistry ? .antiAutomation : .authorization,
                    status: status
                )
            }
            if status == 429 {
                throw MutationFailure(writeError: .limited, status: 429)
            }
            if (400..<500).contains(status) {
                throw MutationFailure(
                    writeError: .rejected,
                    status: status,
                    isSchemaOrNotFound: schemaMismatch
                )
            }
            throw MutationFailure(writeError: .unknown, status: status)
        }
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
        let dataMap = object["data"] as? [String: Any]
        let hasData = (dataMap?.isEmpty == false)
        if let errors = object["errors"] as? [[String: Any]], !errors.isEmpty {
            if let mutationOperation {
                if Self.isIdempotentMutationSuccess(errors: errors, operation: mutationOperation) {
                    return object
                }
                if Self.hasNonEmptyMutationData(dataMap, operation: mutationOperation) {
                    return object
                }
                if let classified = Self.classifyMutationErrors(errors, operation: mutationOperation) {
                    throw MutationFailure(
                        writeError: classified,
                        status: status,
                        isSchemaOrNotFound: isQueryError(object) && classified == .rejected
                    )
                }
            }
            if !hasData {
                let codes = Self.extractErrorCodes(from: errors)
                if !codes.isDisjoint(with: [27, 32, 64, 89, 99, 215, 239, 326, 353, 392]) {
                    throw HTTPFailure(failure: .forbidden, status: status)
                }
                if codes.contains(88) {
                    throw HTTPFailure(failure: .limited, status: 429)
                }
                throw ReaderFailure.malformed
            }
        }
        if mutationOperation != nil && dataMap != nil {
            // Void/toggle mutations (like/bookmark/delete) may return HTTP 200 with `"data":{}` and no errors.
            return object
        }
        guard hasData else {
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

    private func ensureRegistry(
        session: ReaderXWebSession,
        force: Bool,
        requiredOperation: String? = nil
    ) async throws -> ReaderXWebRegistry {
        let currentNow = now()
        if !force, registry.bearer != nil,
           let synced = registry.syncedAt,
           currentNow.timeIntervalSince(synced) < registryLifetime {
            return registry
        }
        if isBucketBlocked(Self.bootstrapBucket, at: currentNow) {
            if registry.bearer != nil { return registry }
            throw HTTPFailure(failure: .limited, status: 429)
        }
        if let task = refreshTask { return try await task.value }
        let task = Task { try await self.fetchRegistry(session: session, requiredOperation: requiredOperation) }
        refreshTask = task
        defer { refreshTask = nil }
        let fresh = try await task.value
        registry = fresh
        storage?.saveRegistry(fresh)
        return fresh
    }

    static func isTransientBootstrapTransportError(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .secureConnectionFailed, .networkConnectionLost, .cannotConnectToHost, .timedOut:
                return true
            default:
                return false
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorSecureConnectionFailed,
                 NSURLErrorNetworkConnectionLost,
                 NSURLErrorCannotConnectToHost,
                 NSURLErrorTimedOut:
                return true
            default:
                return false
            }
        }
        return false
    }

    private func fetchRegistry(
        session: ReaderXWebSession,
        requiredOperation: String? = nil
    ) async throws -> ReaderXWebRegistry {
        let started = ProcessInfo.processInfo.systemUptime
        guard let homeURL = URL(string: "https://x.com/home") else { throw ReaderFailure.unavailable }
        let activeSession = effectiveSession(session)
        var home = URLRequest(url: homeURL)
        home.httpShouldHandleCookies = false
        home.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        home.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        home.setValue(activeSession.cookieHeader, forHTTPHeaderField: "Cookie")
        let (homeData, homeResponse): (Data, HTTPURLResponse)
        do {
            (homeData, homeResponse) = try await {
                do {
                    return try await sendGoverned(home, bucket: Self.bootstrapBucket)
                } catch {
                    guard Self.isTransientBootstrapTransportError(error), !Task.isCancelled else {
                        throw error
                    }
                    if policy.bootstrapRetryDelay > 0 {
                        try? await sleep(policy.bootstrapRetryDelay)
                    }
                    guard !Task.isCancelled else { throw CancellationError() }
                    return try await sendGoverned(home, bucket: Self.bootstrapBucket, exemptFromPacing: true)
                }
            }()
        } catch let http as HTTPFailure {
            let elapsed = Int(max(0, ProcessInfo.processInfo.systemUptime - started) * 1000)
            diagnostics?.record(operation: .bootstrap, elapsedMs: elapsed,
                                outcome: .failed(failure: http.failure, http: http.status, error: nil))
            throw http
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
            if failure == .forbidden {
                await onInvalidateTransaction?()
            }
            diagnostics?.record(operation: .bootstrap, elapsedMs: elapsed,
                                outcome: .failed(failure: failure, http: homeResponse.statusCode, error: nil))
            throw HTTPFailure(failure: failure, status: homeResponse.statusCode)
        }

        _ = await observeRotatedCSRF(in: homeResponse, baseSession: session, currentToken: activeSession.csrfToken)

        var dynamicIndices: [Int]?
        var seededTransactionWithDynamicIndices = false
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

        var queue = ReaderXWebRegistryParser.scriptURLs(in: html)
        let hasXWebScripts = queue.contains { $0.path.contains("/x-web/") }
        var seen = Set<URL>()
        var prioritizedSearchScripts = Set<URL>()
        var ids = registry.queryIDs
        var relayIDs = registry.relayQueryIDs
        var discoveredLegacy = ReaderXWebRegistryParser.legacyQueryIDs(in: html)
        var discoveredRelay = ReaderXWebRegistryParser.relayQueryIDs(in: html)
        var discoveredBearer = ReaderXWebRegistryParser.bearer(in: html)
        let maxScannedScripts = 48
        let batchSize = max(1, policy.bootstrapScriptConcurrency)
        let activeTransport = self.transport
        let userAgent = Self.userAgent

        scanLoop: while !queue.isEmpty, seen.count < maxScannedScripts {
            if Task.isCancelled { break }
            var wave = [URL]()
            let firstIsPrioritized = requiredOperation == Self.searchOperation
                && prioritizedSearchScripts.contains(queue[0])
            while !queue.isEmpty, wave.count < batchSize, seen.count < maxScannedScripts {
                if firstIsPrioritized && !prioritizedSearchScripts.contains(queue[0]) {
                    break
                }
                let candidate = queue.removeFirst()
                if seen.insert(candidate).inserted {
                    wave.append(candidate)
                }
            }
            guard !wave.isEmpty else { continue }

            let fetchedWave: [(Int, URL, String?)]
            if wave.count == 1 {
                let url = wave[0]
                var request = URLRequest(url: url)
                request.httpShouldHandleCookies = false
                request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                let script: String?
                if let (data, response) = try? await activeTransport.send(request),
                   (200...299).contains(response.statusCode) {
                    script = String(data: data, encoding: .utf8)
                } else {
                    script = nil
                }
                fetchedWave = [(0, url, script)]
            } else {
                fetchedWave = await withTaskGroup(of: (Int, URL, String?).self) { group in
                    for (index, url) in wave.enumerated() {
                        group.addTask {
                            if Task.isCancelled { return (index, url, nil) }
                            var request = URLRequest(url: url)
                            request.httpShouldHandleCookies = false
                            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                            guard let (data, response) = try? await activeTransport.send(request),
                                  (200...299).contains(response.statusCode),
                                  let script = String(data: data, encoding: .utf8) else {
                                return (index, url, nil)
                            }
                            return (index, url, script)
                        }
                    }
                    var collected = [(Int, URL, String?)]()
                    collected.reserveCapacity(wave.count)
                    for await item in group {
                        collected.append(item)
                    }
                    return collected.sorted { $0.0 < $1.0 }
                }
            }

            var wavePrioritizedNext = [URL]()
            var waveRegularNext = [URL]()
            for (_, url, maybeScript) in fetchedWave {
                if Task.isCancelled { break scanLoop }
                guard let script = maybeScript else { continue }
                var foundTxURL: URL?
                var prioritizedNext: [URL] = []
                var regularNext: [URL] = []
                autoreleasepool {
                    discoveredLegacy.merge(ReaderXWebRegistryParser.legacyQueryIDs(in: script)) { _, new in new }
                    discoveredRelay.merge(ReaderXWebRegistryParser.relayQueryIDs(in: script)) { _, new in new }
                    if discoveredBearer == nil {
                        discoveredBearer = ReaderXWebRegistryParser.bearer(in: script)
                    }
                    if dynamicIndices == nil {
                        foundTxURL = ReaderXWebTransactionParser.xWebTransactionScriptURL(in: script, relativeTo: url)
                    }
                    if requiredOperation == Self.searchOperation {
                        prioritizedNext = ReaderXWebRegistryParser.searchRouteScriptURLs(in: script, relativeTo: url)
                            .filter { !seen.contains($0) }
                        if prioritizedSearchScripts.contains(url) {
                            for child in ReaderXWebRegistryParser.scriptURLs(in: script, relativeTo: url)
                                where !seen.contains(child) && !prioritizedNext.contains(child) {
                                prioritizedNext.append(child)
                            }
                        }
                    }
                    regularNext = ReaderXWebRegistryParser.scriptURLs(in: script, relativeTo: url)
                }
                if dynamicIndices == nil, let txURL = foundTxURL {
                    var txReq = URLRequest(url: txURL)
                    txReq.httpShouldHandleCookies = false
                    txReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                    if let (txData, txResp) = try? await activeTransport.send(txReq),
                       (200...299).contains(txResp.statusCode),
                       let txScript = String(data: txData, encoding: .utf8),
                       let parsedIndices = autoreleasepool(invoking: { ReaderXWebTransactionParser.indices(fromOndemandScript: txScript) }) {
                        dynamicIndices = parsedIndices
                        if let snapshot = ReaderXWebTransactionParser.snapshot(
                            from: html,
                            keyByteIndices: parsedIndices,
                            loadedAt: now()
                        ) {
                            await onTransactionSnapshot?(snapshot)
                            seededTransactionWithDynamicIndices = true
                        }
                    }
                }
                for next in prioritizedNext where !wavePrioritizedNext.contains(next) {
                    wavePrioritizedNext.append(next)
                }
                for next in regularNext where !waveRegularNext.contains(next) {
                    waveRegularNext.append(next)
                }
                let hasAllCoreOps = Self.coreOperations.allSatisfy { op in
                    if op == "UserRepliesTimeline" {
                        return discoveredLegacy["UserRepliesTimeline"] != nil || discoveredLegacy["UserTweetsAndReplies"] != nil
                    }
                    if op == Self.searchOperation {
                        return discoveredRelay[op] != nil || discoveredLegacy[op] != nil
                    }
                    return discoveredLegacy[op] != nil
                }
                let hasAllLegacyWriteOps = Self.writeOperations.allSatisfy { discoveredLegacy[$0] != nil }
                let hasAllRelayWriteOps = Self.relayWriteOperations.allSatisfy { discoveredRelay[$0] != nil }
                let hasTargetOp = requiredOperation.map {
                    discoveredLegacy[$0] != nil || discoveredRelay[$0] != nil
                } ?? true
                let hasTxIndices = dynamicIndices != nil || !hasXWebScripts
                let hasWriteCoverage = hasAllLegacyWriteOps || (hasXWebScripts && hasAllRelayWriteOps)
                let satisfiedTargetedSearch = requiredOperation == Self.searchOperation
                    && (discoveredRelay[Self.searchOperation] != nil || discoveredLegacy[Self.searchOperation] != nil)
                let budgetExceeded = policy.bootstrapScanBudget > 0
                    && (ProcessInfo.processInfo.systemUptime - started) >= policy.bootstrapScanBudget
                if (discoveredBearer ?? registry.bearer) != nil,
                   hasTargetOp,
                   satisfiedTargetedSearch
                    || (hasTxIndices && ((hasAllCoreOps && hasWriteCoverage) || (hasXWebScripts && hasAllRelayWriteOps) || budgetExceeded)) {
                    break scanLoop
                }
            }
            if !wavePrioritizedNext.isEmpty {
                prioritizedSearchScripts.formUnion(wavePrioritizedNext)
                queue.removeAll { wavePrioritizedNext.contains($0) }
                queue.insert(contentsOf: wavePrioritizedNext, at: 0)
            }
            for next in waveRegularNext where !seen.contains(next) && !queue.contains(next) {
                queue.append(next)
            }
            let postWaveTargetOK = requiredOperation.map {
                discoveredLegacy[$0] != nil || discoveredRelay[$0] != nil
            } ?? true
            let postWaveTxOK = dynamicIndices != nil || !hasXWebScripts
            if policy.bootstrapScanBudget > 0,
               (ProcessInfo.processInfo.systemUptime - started) >= policy.bootstrapScanBudget,
               (discoveredBearer ?? registry.bearer) != nil,
               postWaveTxOK,
               postWaveTargetOK {
                break scanLoop
            }
        }

        if !seededTransactionWithDynamicIndices,
           let snapshot = ReaderXWebTransactionParser.snapshot(
               from: html,
               keyByteIndices: dynamicIndices,
               loadedAt: now()
           ) {
            await onTransactionSnapshot?(snapshot)
        }

        var updatedExtraVars = registry.extraVariables
        for (op, newID) in discoveredLegacy where ids[op] != newID {
            updatedExtraVars.removeValue(forKey: op)
            unsupportedOperations.removeValue(forKey: op)
        }
        for (op, newID) in discoveredRelay where relayIDs[op] != newID {
            updatedExtraVars.removeValue(forKey: op)
            unsupportedOperations.removeValue(forKey: op)
        }
        let updatedExtraFeatures = registry.extraFeatures.count >= 48 ? [:] : registry.extraFeatures
        // Keep legacy `client-web` and Relay `x-web` query IDs strictly segregated so Relay
        // operations (which use camelCase variables such as `tweetId` / `screenName`) never
        // overwrite legacy snake_case endpoints.
        ids.merge(discoveredLegacy) { _, new in new }
        relayIDs.merge(discoveredRelay) { _, new in new }
        let foundLegacyWrite = Self.writeOperations.contains { discoveredLegacy[$0] != nil }
        let foundRelayWrite = Self.relayWriteOperations.contains { discoveredRelay[$0] != nil }
        let prefersRelayMutations: Bool
        if foundLegacyWrite {
            prefersRelayMutations = false
        } else if foundRelayWrite {
            prefersRelayMutations = true
        } else {
            prefersRelayMutations = registry.prefersRelayMutations
        }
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
            relayQueryIDs: relayIDs,
            prefersRelayMutations: prefersRelayMutations,
            bearer: bearer,
            syncedAt: now(),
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
        guard let result = object(payload, "data", "user", "result")
            ?? object(payload, "data", "user_result_by_screen_name", "result"),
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
                    nextCursor = (val == "0" || val.hasPrefix("0|")) ? nil : val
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
        try sectionWithPendingVMAPs(from: payload, section: section).page
    }

    static func sectionWithPendingVMAPs(
        from payload: [String: Any],
        section: ReaderSection
    ) throws -> (page: ReaderPage, pendingVMAPs: [String: PendingCardVMAP]) {
        let timeline: Object?
        switch section {
        case .media: return try homePageWithPendingVMAPs(from: payload)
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
        return pageWithPendingVMAPs(from: instructions)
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

    struct PendingCardVMAP: Sendable {
        let url: URL
        let artwork: String
        let description: String
        let aspectRatio: Double?
        let duration: Int?
        let mediaID: String?
    }

    private struct ParsedTweet {
        let entryID: String
        let post: ReaderPost
        let sharedBy: String?
        let references: [ReaderPost]
        let pendingVMAPs: [String: PendingCardVMAP]
    }

    static func homePage(from payload: [String: Any]) throws -> ReaderPage {
        try homePageWithPendingVMAPs(from: payload).page
    }

    static func homePageWithPendingVMAPs(
        from payload: [String: Any]
    ) throws -> (page: ReaderPage, pendingVMAPs: [String: PendingCardVMAP]) {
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
        return pageWithPendingVMAPs(from: instructions)
    }

    private static func pageWithPendingVMAPs(
        from instructions: [Object]
    ) -> (page: ReaderPage, pendingVMAPs: [String: PendingCardVMAP]) {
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
        return (
            ReaderPage(entries: entries, posts: Array(posts.values), next: collected.next, top: collected.top),
            collected.pendingVMAPs
        )
    }

    static func thread(from payload: [String: Any], postID: String) throws -> ReaderThread {
        try threadWithPendingVMAPs(from: payload, postID: postID).thread
    }

    static func threadWithPendingVMAPs(
        from payload: [String: Any],
        postID: String
    ) throws -> (thread: ReaderThread, pendingVMAPs: [String: PendingCardVMAP]) {
        let instructions = try threadInstructions(from: payload)
        let collected = collectTweets(from: instructions)
        // The response can interleave recommendations, siblings and actual descendants.
        // A position before or after the focal post does not establish a relationship.
        var seen = Set<String>()
        let posts = collected.tweets.map(\.post).filter { seen.insert($0.id).inserted }
        let index = Dictionary(posts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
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
        return (
            ReaderThread(post: focal, ancestors: ancestors.reversed(), replies: replies,
                         otherPosts: other, references: references,
                         next: collected.next ?? collected.showMore),
            collected.pendingVMAPs
        )
    }

    static func threadPage(from payload: [String: Any], postID: String) throws -> ReaderThreadPage {
        try threadPageWithPendingVMAPs(from: payload, postID: postID).page
    }

    static func threadPageWithPendingVMAPs(
        from payload: [String: Any],
        postID: String
    ) throws -> (page: ReaderThreadPage, pendingVMAPs: [String: PendingCardVMAP]) {
        let instructions = try threadInstructions(from: payload)
        let collected = collectTweets(from: instructions)
        var seen = Set<String>()
        let posts = collected.tweets.map(\.post).filter { seen.insert($0.id).inserted }
        let references = collected.references.filter { seen.insert($0.id).inserted }
        return (
            ReaderThreadPage(posts: posts, references: references,
                             next: collected.next ?? collected.showMore),
            collected.pendingVMAPs
        )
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
        ) -> (tweets: [ParsedTweet], references: [ReaderPost], next: String?, top: String?, showMore: String?, pendingVMAPs: [String: PendingCardVMAP]) {
        var tweets = [ParsedTweet]()
        var references = [ReaderPost]()
        var pendingVMAPs = [String: PendingCardVMAP]()
        var next: String?
        var top: String?
        var showMore: String?

        func append(_ raw: [String: Any], pinned: Bool = false) {
            guard var parsed = parseTweet(raw) else { return }
            if pinned {
                var p = parsed.post
                p.isPinned = true
                parsed = ParsedTweet(entryID: parsed.entryID, post: p, sharedBy: parsed.sharedBy,
                                     references: parsed.references, pendingVMAPs: parsed.pendingVMAPs)
            }
            tweets.append(parsed)
            references.append(contentsOf: parsed.references)
            for (postID, vmap) in parsed.pendingVMAPs where pendingVMAPs[postID] == nil {
                pendingVMAPs[postID] = vmap
            }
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
        return (tweets, references, next, top, showMore, pendingVMAPs)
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
           let retweet = (node["retweeted_status_result"] as? [String: Any])
            ?? (node["retweeted_status_results"] as? [String: Any])
            ?? (legacy["retweeted_status_result"] as? [String: Any])
            ?? (legacy["retweeted_status_results"] as? [String: Any]),
           let innerRaw = retweet["result"] as? [String: Any],
           let inner = parseTweet(innerRaw, depth: depth + 1) {
            return ParsedTweet(entryID: id, post: inner.post,
                               sharedBy: author?.name ?? inner.sharedBy ?? "其他用户",
                               references: inner.references,
                               pendingVMAPs: inner.pendingVMAPs)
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
        let relayMediaItems = (node["media_entities2"] as? [Object])
            ?? (node["media_entities"] as? [Object])
            ?? []
        let directMedia = parseMedia(from: node, legacy: legacy)
        let placeholders = baseEntities?["media"] as? [Object] ?? []
        let initialMissingMedia = directMedia.isEmpty && !placeholders.isEmpty
        // Display offsets refer to the original, encoded text. Keep it intact for copying and search.
        var visibleText: String?
        if !isLongForm, let details, text == details["full_text"] as? String {
            if initialMissingMedia,
               let suffix = mediaSuffix(text, id: id, details: details, placeholders: placeholders, entities: entities) {
                visibleText = decodeEntities(String(text[..<suffix]))
            } else if !directMedia.isEmpty, !relayMediaItems.isEmpty,
                      let suffix = relayMediaSuffix(text, id: id, details: details, mediaItems: relayMediaItems,
                                                    placeholders: placeholders, entities: entities) {
                visibleText = decodeEntities(String(text[..<suffix]))
            }
        }
        text = decodeEntities(text)

        var references = [ReaderPost]()
        var pendingVMAPs = [String: PendingCardVMAP]()
        var quotedID: String?
        let quoteContainer = (node["quoted_status_result"] as? [String: Any])
            ?? (node["quoted_tweet_results"] as? [String: Any])
            ?? (legacy["quoted_status_result"] as? [String: Any])
            ?? (legacy["quoted_tweet_results"] as? [String: Any])
        if depth < 1, let quoteRaw = quoteContainer?["result"] as? [String: Any],
           let quote = parseTweet(quoteRaw, depth: depth + 1) {
            quotedID = quote.post.id
            references.append(quote.post)
            references.append(contentsOf: quote.references)
            for (postID, vmap) in quote.pendingVMAPs where pendingVMAPs[postID] == nil {
                pendingVMAPs[postID] = vmap
            }
        }

        var display = presentation(visibleText ?? text, entities: entities, legacy: legacy,
                                   relayMedia: relayMediaItems, media: directMedia, quote: quotedID)
        let parsedCard = parseCard(from: node, legacy: legacy, links: display.links)
        if !parsedCard.cardShortURLs.isEmpty,
           (parsedCard.linkCard != nil || !parsedCard.media.isEmpty),
           parsedCard.cardShortURLs.contains(where: { display.text.contains($0) }) {
            display = presentation(visibleText ?? text, entities: entities, legacy: legacy,
                                   relayMedia: relayMediaItems, media: directMedia, quote: quotedID,
                                   extraAttachments: Set(parsedCard.cardShortURLs))
        }
        let media = mergeMedia(primary: directMedia, supplementary: parsedCard.media)
        if media.isEmpty, let vmap = parsedCard.vmapRequest {
            pendingVMAPs[id] = vmap
        }
        let missingMedia = media.isEmpty && !placeholders.isEmpty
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
        return ParsedTweet(entryID: id, post: post, sharedBy: nil, references: references, pendingVMAPs: pendingVMAPs)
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

    /// Strip a trailing media short link in Relay `x-web` search results (`media_entities2`),
    /// where `media` was already resolved from Relay entities and `url` is typically omitted.
    private static func relayMediaSuffix(_ text: String, id: String, details: Object, mediaItems: [Object],
                                         placeholders: [Object], entities: Object) -> String.Index? {
        if let matched = mediaSuffix(text, id: id, details: details,
                                     placeholders: placeholders + mediaItems, entities: entities) {
            return matched
        }
        guard let range = ReaderShortLink.ranges(in: text).last,
              text[range.upperBound...].allSatisfy(\.isWhitespace) else { return nil }
        let prefix = text[..<range.lowerBound]
        let token = String(text[range])
        let urls = entities["urls"] as? [Object] ?? []
        guard !urls.contains(where: { $0["url"] as? String == token }) else { return nil }
        let last = prefix.lastIndex(where: { !$0.isWhitespace })
        let body = prefix[..<(last.map { text.index(after: $0) } ?? text.startIndex)]

        let tokenScalarStart = text[..<range.lowerBound].unicodeScalars.count
        let tokenScalarEnd = text[..<range.upperBound].unicodeScalars.count
        let tokenUTF16Start = text[..<range.lowerBound].utf16.count
        let tokenUTF16End = text[..<range.upperBound].utf16.count
        for item in mediaItems {
            if let key = item["url"] as? String, key == token { return body.endIndex }
            if let indices = item["indices"] as? [NSNumber], indices.count == 2,
               indices.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() }),
               let start = indices[0] as? Int, let end = indices[1] as? Int,
               (start == tokenScalarStart && end == tokenScalarEnd)
                || (start == tokenUTF16Start && end == tokenUTF16End) {
                return body.endIndex
            }
        }
        if let bounds = details["display_text_range"] as? [NSNumber], bounds.count == 2,
           bounds.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() }),
           let start = bounds[0] as? Int, let end = bounds[1] as? Int, start >= 0, end >= start,
           end == body.unicodeScalars.count || end == body.utf16.count {
            return body.endIndex
        }
        return nil
    }

    // Only hide a short link when the same attachment or a tappable link is rendered.
    private static func presentation(_ text: String, entities: Object?, legacy: Object,
                                     relayMedia: [Object] = [], media: [ReaderPost.Media],
                                     quote: String?, extraAttachments: Set<String> = []) -> (text: String, links: [URL]) {
        guard text.contains("t.co/") else { return (text, []) }
        var attachments = extraAttachments
        var allMediaItems = [[Object]]()
        for name in ["extended_entities", "entities"] {
            if let items = (legacy[name] as? Object)?["media"] as? [Object] {
                allMediaItems.append(items)
            }
        }
        if !relayMedia.isEmpty {
            allMediaItems.append(relayMedia)
        }
        for items in allMediaItems {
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

    private static func intValue(_ raw: Any?) -> Int? {
        if let value = raw as? Int { return value }
        if let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() { return num.intValue }
        if let str = raw as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = Int(trimmed) { return value }
            if let doubleVal = Double(trimmed), doubleVal.isFinite {
                return Int(exactly: doubleVal.rounded())
            }
        }
        return nil
    }

    private static func isHLSURL(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        return path.hasSuffix(".m3u8") || path.hasSuffix(".m3u") || path.contains(".m3u8/")
    }

    private static func isDirectVideoURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ["mp4", "mov", "m4v"].contains(ext) { return true }
        let path = url.path.lowercased()
        return path.contains(".mp4/") || path.contains(".mov/") || path.contains(".m4v/")
    }

    private static func isHardwareFriendlyMP4(_ url: URL) -> Bool {
        let lower = url.absoluteString.lowercased()
        return !lower.contains("/av01/") && !lower.contains("/vp9/") && !lower.contains("av01.")
    }

    private static func videoVariants(_ raw: [Object]) -> [ReaderPost.Media.Variant] {
        var seen = Set<URL>()
        return raw.compactMap { entry -> ReaderPost.Media.Variant? in
            guard let address = entry["url"] as? String, let url = ReaderPost.Media.secureURL(address) else {
                return nil
            }
            let mime = (entry["content_type"] as? String)?.lowercased().split(separator: ";").first.map(String.init)
            let adaptive: Bool
            if let mime, !mime.isEmpty {
                let isM3U = mime == "application/x-mpegurl" || mime == "application/vnd.apple.mpegurl" || mime == "audio/mpegurl"
                let isMP4 = mime == "video/mp4" || mime == "video/quicktime" || mime == "video/x-m4v"
                guard isM3U || isMP4 else { return nil }
                adaptive = isM3U
            } else if isHLSURL(url) {
                adaptive = true
            } else if isDirectVideoURL(url) {
                adaptive = false
            } else {
                return nil
            }
            let rate = intValue(entry["bit_rate"]) ?? intValue(entry["bitrate"]) ?? 0
            return .init(url: url, bitrate: rate > 0 ? rate : nil, adaptive: adaptive)
        }.sorted {
            if $0.adaptive != $1.adaptive { return $0.adaptive }
            if !$0.adaptive {
                let lhsCompat = isHardwareFriendlyMP4($0.url)
                let rhsCompat = isHardwareFriendlyMP4($1.url)
                if lhsCompat != rhsCompat { return lhsCompat }
            }
            return ($0.bitrate ?? 0) > ($1.bitrate ?? 0)
        }.filter { seen.insert($0.url).inserted }
    }

    private static func mergeMedia(primary: [ReaderPost.Media], supplementary: [ReaderPost.Media]) -> [ReaderPost.Media] {
        guard !supplementary.isEmpty else { return primary }
        if primary.isEmpty { return supplementary }
        var merged = primary
        for item in supplementary {
            let duplicate = merged.contains { existing in
                if let lhsID = existing.mediaID, let rhsID = item.mediaID, !lhsID.isEmpty, lhsID == rhsID {
                    return true
                }
                if let lhsMovie = existing.movie, let rhsMovie = item.movie, lhsMovie == rhsMovie {
                    return true
                }
                if !existing.artwork.isEmpty && existing.artwork == item.artwork && existing.movie != nil && item.movie != nil {
                    return true
                }
                return false
            }
            if !duplicate {
                merged.append(item)
            }
        }
        return merged
    }

    private static func parseMedia(from node: [String: Any], legacy: [String: Any]) -> [ReaderPost.Media] {
        let candidates: [[[String: Any]]?] = [
            (legacy["extended_entities"] as? [String: Any])?["media"] as? [[String: Any]],
            node["media_entities2"] as? [[String: Any]],
            node["media_entities"] as? [[String: Any]],
            (legacy["entities"] as? [String: Any])?["media"] as? [[String: Any]]
        ]
        for items in candidates {
            guard let items, !items.isEmpty else { continue }
            let parsed = parseMediaItems(items)
            if !parsed.isEmpty { return parsed }
        }
        return []
    }

    private static func parseMediaItems(_ items: [[String: Any]]) -> [ReaderPost.Media] {
        items.compactMap { item in
            let artwork = item["media_url_https"] as? String ?? item["media_url"] as? String ?? ""
            let description = item["ext_alt_text"] as? String ?? ""
            let type = (item["type"] as? String ?? "").lowercased()
            var choices = [ReaderPost.Media.Variant]()
            if type == "video" || type == "animated_gif" || item["video_info"] != nil || item["ext_playlists"] != nil {
                if let info = item["video_info"] as? [String: Any],
                   let variants = info["variants"] as? [[String: Any]] {
                    choices = videoVariants(variants)
                }
                if choices.isEmpty, let playlists = item["ext_playlists"] as? [[String: Any]] {
                    var seen = Set<URL>()
                    choices = playlists.compactMap { entry -> ReaderPost.Media.Variant? in
                        guard let raw = entry["value"] as? String,
                              let url = ReaderPost.Media.secureURL(raw),
                              url.path.lowercased().contains(".m3u8") || url.absoluteString.lowercased().contains("m3u8"),
                              seen.insert(url).inserted else { return nil }
                        return .init(url: url, bitrate: nil, adaptive: true)
                    }
                }
            }
            let movie = choices.first?.url.absoluteString
            guard !artwork.isEmpty || movie != nil else { return nil }
            let original = item["original_info"] as? Object
            let dimensions = (item["video_info"] as? Object)?["aspect_ratio"] as? [Any]
            let dimW = dimensions.flatMap { $0.count >= 2 ? intValue($0[0]) : nil }
            let dimH = dimensions.flatMap { $0.count >= 2 ? intValue($0[1]) : nil }
            let width = intValue(original?["width"]) ?? dimW ?? 0
            let height = intValue(original?["height"]) ?? dimH ?? 0
            let duration = intValue((item["video_info"] as? Object)?["duration_millis"])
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

    private struct ParsedCardResult {
        var linkCard: ReaderPost.LinkCard? = nil
        var poll: ReaderPost.Poll? = nil
        var media: [ReaderPost.Media] = []
        var vmapRequest: PendingCardVMAP? = nil
        var cardShortURLs: [String] = []
    }

    private static func safeVMAPURL(_ raw: String?) -> URL? {
        guard let url = safeWebURL(raw),
              url.scheme?.lowercased() == "https",
              url.port == nil,
              let host = url.host?.lowercased(),
              host == "amp.twimg.com" || host == "video.twimg.com" || host.hasSuffix(".twimg.com") else {
            return nil
        }
        return url
    }

    private final class VMAPXMLDelegate: NSObject, XMLParserDelegate {
        var variantEntries = [Object]()
        private var insideMediaFile = false
        private var currentMediaFileText = ""

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let local = (elementName.split(separator: ":").last.map(String.init) ?? elementName).lowercased()
            if local == "videovariant" {
                if let url = attributeDict["url"]?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
                    var entry: Object = ["url": url]
                    if let ct = attributeDict["content_type"] ?? attributeDict["contentType"] {
                        entry["content_type"] = ct
                    }
                    if let br = attributeDict["bit_rate"] ?? attributeDict["bitrate"] {
                        entry["bit_rate"] = br
                    }
                    variantEntries.append(entry)
                }
            } else if local == "mediafile" {
                insideMediaFile = true
                currentMediaFileText = ""
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if insideMediaFile { currentMediaFileText += string }
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            if insideMediaFile, let text = String(data: CDATABlock, encoding: .utf8) {
                currentMediaFileText += text
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let local = (elementName.split(separator: ":").last.map(String.init) ?? elementName).lowercased()
            if local == "mediafile" {
                let raw = currentMediaFileText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty {
                    variantEntries.append(["url": raw])
                }
                insideMediaFile = false
                currentMediaFileText = ""
            }
        }
    }

    static func vmapVariants(from data: Data) -> [ReaderPost.Media.Variant] {
        guard !data.isEmpty, data.count <= 2 * 1024 * 1024 else { return [] }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        let delegate = VMAPXMLDelegate()
        parser.delegate = delegate
        _ = parser.parse()
        return videoVariants(delegate.variantEntries)
    }

    private static func normalizedCardBindings(from card: Object, cardLegacy: Object) -> [String: Object] {
        var bindings = [String: Object]()
        if let bindingList = (cardLegacy["binding_values"] as? [Object]) ?? (card["binding_values"] as? [Object]) {
            for item in bindingList {
                if let key = item["key"] as? String, let val = item["value"] as? Object {
                    bindings[key] = val
                }
            }
        } else if let bindingMap = (cardLegacy["binding_values"] as? [String: Object]) ?? (card["binding_values"] as? [String: Object]) {
            bindings = bindingMap
        }
        return bindings
    }

    private static func parseCard(
        from node: Object,
        legacy tweetLegacy: Object,
        links: [URL]
    ) -> ParsedCardResult {
        let rawCard = (node["card"] as? Object)
            ?? object(node, "card_results", "result")
            ?? (tweetLegacy["card"] as? Object)
        guard let card = rawCard else { return ParsedCardResult() }
        let legacy = (card["legacy"] as? Object) ?? card
        let name = (legacy["name"] as? String ?? card["name"] as? String ?? "").lowercased()
        let bindings = normalizedCardBindings(from: card, cardLegacy: legacy)

        func stringValue(_ key: String) -> String? {
            guard let raw = (bindings[key]?["string_value"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { return nil }
            return decodeEntities(raw)
        }
        func numberValue(_ key: String) -> Int? {
            if let entry = bindings[key] {
                if let num = intValue(entry["integer_value"]) ?? intValue(entry["number_value"]) ?? intValue(entry["string_value"]) {
                    return num
                }
            }
            return nil
        }
        func boolValue(_ key: String) -> Bool? {
            if let value = bindings[key]?["boolean_value"] as? Bool { return value }
            if let str = bindings[key]?["string_value"] as? String {
                if str.lowercased() == "true" { return true }
                if str.lowercased() == "false" { return false }
            }
            return nil
        }
        func imageDetail(_ keys: [String]) -> (url: URL, width: Int?, height: Int?)? {
            for key in keys {
                guard let image = bindings[key]?["image_value"] as? Object,
                      let url = profileImageURL(image["url"]) else { continue }
                return (url, intValue(image["width"]), intValue(image["height"]))
            }
            return nil
        }

        let cardShortURLs: [String] = [
            card["rest_id"] as? String,
            card["url"] as? String,
            legacy["url"] as? String,
            stringValue("card_url")
        ].compactMap { raw -> String? in
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let parsed = URL(string: trimmed),
                  parsed.host?.lowercased() == "t.co" else { return nil }
            return trimmed
        }

        if name.contains("poll") {
            guard !bindings.isEmpty else { return ParsedCardResult() }
            var choices = [ReaderPost.Poll.Choice]()
            for idx in 1...4 {
                guard let label = stringValue("choice\(idx)_label") else { continue }
                let count = Int(stringValue("choice\(idx)_count") ?? "0") ?? 0
                choices.append(.init(id: idx, label: label, count: max(0, count)))
            }
            guard choices.count >= 2 else { return ParsedCardResult() }
            let isFinal = boolValue("counts_are_final") ?? false
            let endsAt = parseISO8601(stringValue("end_datetime_utc"))
            let selected = stringValue("selected_choice").flatMap(Int.init)
            let candidateURIs = [
                card["rest_id"] as? String,
                card["url"] as? String,
                legacy["url"] as? String,
                stringValue("card_url")
            ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let cardURI = candidateURIs.first(where: { $0.hasPrefix("card://") }) ?? candidateURIs.first
            let rawCardName = legacy["name"] as? String
            return ParsedCardResult(
                poll: ReaderPost.Poll(choices: choices, isFinal: isFinal, endsAt: endsAt, selectedChoice: selected,
                                      cardURI: cardURI, cardName: rawCardName)
            )
        }

        // Unified card (either in binding_values["unified_card"], direct object on card/legacy, or JSON string binding)
        var unifiedObject: Object? = (card["unified_card"] as? Object) ?? (legacy["unified_card"] as? Object)
        if unifiedObject == nil,
           let rawJSON = stringValue("unified_card"),
           let data = rawJSON.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? Object {
            unifiedObject = parsed
        }
        if unifiedObject == nil {
            for key in bindings.keys.sorted() {
                guard let raw = bindings[key]?["string_value"] as? String,
                      raw.first == "{",
                      raw.contains("media_entities") && raw.contains("component_objects"),
                      let data = raw.data(using: .utf8),
                      let parsed = try? JSONSerialization.jsonObject(with: data) as? Object else { continue }
                unifiedObject = parsed
                break
            }
        }
        if let unifiedObject {
            var result = parseUnifiedCard(unifiedObject, fallbackLinks: links)
            result.cardShortURLs = cardShortURLs
            return result
        }

        guard !bindings.isEmpty else { return ParsedCardResult() }

        let largeKeys = ["player_image_x_large", "player_image_large", "player_image_original", "player_image",
                         "summary_photo_image_large", "photo_image_full_size_large",
                         "summary_photo_image_x_large", "summary_photo_image"]
        let smallKeys = ["thumbnail_image_large", "thumbnail_image_original", "thumbnail_image"]
        let largeImageDetail = imageDetail(largeKeys)
        let resolvedImageDetail = largeImageDetail ?? imageDetail(smallKeys)
        let isLarge = name.contains("large_image") || largeImageDetail != nil

        // Extract playable video streams embedded directly in card bindings or legacy media_entities.
        var cardMedia = [ReaderPost.Media]()
        if let rawMediaMap = (legacy["media_entities"] as? [String: Object]) ?? (card["media_entities"] as? [String: Object]) {
            let items = rawMediaMap.keys.sorted().compactMap { rawMediaMap[$0] }
            cardMedia = parseMediaItems(items).filter { $0.movie != nil }
        }
        if cardMedia.isEmpty {
            for key in bindings.keys.sorted() {
                guard let raw = bindings[key]?["string_value"] as? String,
                      raw.first == "{",
                      raw.contains("video_info"),
                      let data = raw.data(using: .utf8),
                      let parsed = try? JSONSerialization.jsonObject(with: data) as? Object else { continue }
                let extracted = extractVideosFromArbitraryCardObject(parsed)
                if !extracted.isEmpty {
                    cardMedia = extracted
                    break
                }
            }
        }

        let posterWidth = numberValue("player_width") ?? resolvedImageDetail?.width ?? 0
        let posterHeight = numberValue("player_height") ?? resolvedImageDetail?.height ?? 0
        let posterAspect: Double? = (posterWidth > 0 && posterHeight > 0) ? Double(posterWidth) / Double(posterHeight) : nil
        let rawDuration = numberValue("content_duration_seconds")
            ?? numberValue("media_duration")
            ?? numberValue("duration_seconds")
        let normalizedDuration: Int? = rawDuration.flatMap { value -> Int? in
            guard value > 0 else { return nil }
            return value > 86_400 ? max(1, value / 1000) : value
        }
        let cardMediaID = stringValue("amplify_content_id")
            ?? stringValue("content_id")
            ?? (card["rest_id"] as? String)

        if cardMedia.isEmpty {
            let streamContentType = (stringValue("player_stream_content_type") ?? "").lowercased()
            let streamCandidates = ["player_stream_url", "stream_url", "hls_url", "video_url"]
            for streamKey in streamCandidates {
                guard let rawStream = stringValue(streamKey),
                      let streamURL = ReaderPost.Media.secureURL(rawStream) else { continue }
                let isHTML = streamContentType.contains("text/html")
                let ctAdaptive = streamContentType.contains("mpegurl")
                let ctVideo = streamContentType.contains("video/mp4")
                    || streamContentType.contains("video/quicktime")
                    || streamContentType.contains("video/x-m4v")
                let urlAdaptive = isHLSURL(streamURL)
                let urlDirect = isDirectVideoURL(streamURL)
                guard !isHTML, ctAdaptive || ctVideo || urlAdaptive || urlDirect else { continue }
                let adaptive = ctAdaptive || urlAdaptive
                let variant = ReaderPost.Media.Variant(url: streamURL, bitrate: nil, adaptive: adaptive)
                let item = ReaderPost.Media(
                    artwork: resolvedImageDetail?.url.absoluteString ?? "",
                    description: stringValue("title") ?? stringValue("website_title") ?? "",
                    movie: streamURL.absoluteString,
                    aspectRatio: posterAspect,
                    duration: normalizedDuration,
                    mediaID: cardMediaID,
                    variants: [variant],
                    isAnimatedGIF: false,
                    sensitiveWarning: nil
                )
                cardMedia = [item]
                break
            }
        }

        var vmapRequest: PendingCardVMAP? = nil
        if cardMedia.isEmpty,
           let vmapURL = safeVMAPURL(stringValue("amplify_url_vmap") ?? stringValue("vmap_url")) {
            vmapRequest = PendingCardVMAP(
                url: vmapURL,
                artwork: resolvedImageDetail?.url.absoluteString ?? "",
                description: stringValue("title") ?? stringValue("website_title") ?? "",
                aspectRatio: posterAspect,
                duration: normalizedDuration,
                mediaID: cardMediaID
            )
        }

        let playerEmbedURL = safeWebURL(stringValue("player_url"))
        let candidateRawURLs = [
            stringValue("website_dest_url"),
            stringValue("website_url"),
            stringValue("card_url")
        ]
        let nonShortURL = candidateRawURLs.compactMap(safeWebURL).first(where: { $0.host?.lowercased() != "t.co" })
        let fallbackRawURL = candidateRawURLs.compactMap(safeWebURL).first
        let resolvedURL = nonShortURL ?? links.first ?? fallbackRawURL ?? playerEmbedURL

        let isVideoCard = !cardMedia.isEmpty
            || vmapRequest != nil
            || playerEmbedURL != nil
            || name.contains("player")
            || name.contains("video")
            || name.contains("amplify")
            || name.contains("broadcast")

        let domain = resolvedURL.map { url in
            stringValue("vanity_url") ?? stringValue("domain") ?? url.host ?? url.absoluteString
        }
        let title = stringValue("title")
            ?? stringValue("website_title")
            ?? ((cardMedia.isEmpty && vmapRequest == nil) ? nil : domain)

        var linkCard: ReaderPost.LinkCard? = nil
        if let url = resolvedURL, let title, let domain {
            let description = stringValue("description") ?? stringValue("website_shortened_url")
            let showThumbnail = cardMedia.isEmpty
            linkCard = ReaderPost.LinkCard(
                url: url,
                title: title,
                description: description,
                domain: domain,
                imageURL: showThumbnail ? resolvedImageDetail?.url : nil,
                largeImage: showThumbnail && isLarge,
                isVideoCard: isVideoCard
            )
        }

        return ParsedCardResult(
            linkCard: linkCard,
            media: cardMedia,
            vmapRequest: vmapRequest,
            cardShortURLs: cardShortURLs
        )
    }

    private static func extractVideosFromArbitraryCardObject(_ root: Object) -> [ReaderPost.Media] {
        var rawItems = [Object]()
        var stack: [Any] = [root]
        var visited = 0
        while let current = stack.popLast(), visited < 500 {
            visited += 1
            if let dict = current as? Object {
                if dict["video_info"] is Object || dict["ext_playlists"] is [Object] {
                    rawItems.append(dict)
                    continue
                }
                for key in dict.keys.sorted().reversed() {
                    if let child = dict[key], child is Object || child is [Any] {
                        stack.append(child)
                    }
                }
            } else if let array = current as? [Any] {
                for child in array.reversed() where child is Object || child is [Any] {
                    stack.append(child)
                }
            }
        }
        return parseMediaItems(rawItems).filter { $0.movie != nil }
    }

    private static func parseUnifiedCard(_ unified: Object, fallbackLinks: [URL]) -> ParsedCardResult {
        let components = unified["component_objects"] as? [String: Object] ?? [:]
        let destinations = unified["destination_objects"] as? [String: Object] ?? [:]
        let mediaEntities = unified["media_entities"] as? [String: Object] ?? [:]

        // Build deterministic display order from unified_card layout / components before dictionary iteration.
        var orderedComponentKeys = [String]()
        var seenComponentKeys = Set<String>()
        func addComponentKey(_ key: String) {
            if components[key] != nil, seenComponentKeys.insert(key).inserted {
                orderedComponentKeys.append(key)
            }
        }
        if let topComponents = unified["components"] as? [String] {
            topComponents.forEach(addComponentKey)
        }
        if let layoutData = object(unified, "layout", "data") {
            if let layoutComponents = layoutData["components"] as? [String] {
                layoutComponents.forEach(addComponentKey)
            }
            if let slides = layoutData["slides"] as? [[String]] {
                for slide in slides { slide.forEach(addComponentKey) }
            }
        }
        for key in components.keys.sorted() {
            addComponentKey(key)
        }

        var title: String?
        var subtitle: String?
        var buttonFallbackTitle: String?
        var destinationID: String?
        var orderedMediaIDs = [String]()
        var seenMediaIDs = Set<String>()
        func addMediaID(_ id: String?) {
            guard let id, !id.isEmpty, mediaEntities[id] != nil, seenMediaIDs.insert(id).inserted else { return }
            orderedMediaIDs.append(id)
        }

        for key in orderedComponentKeys {
            guard let component = components[key] else { continue }
            let type = (component["type"] as? String ?? "").lowercased()
            let data = component["data"] as? Object ?? [:]
            if type == "details" || type == "app_store_details" {
                if title == nil, let t = (data["title"] as? Object)?["content"] as? String, !t.isEmpty {
                    title = decodeEntities(t)
                }
                if subtitle == nil, let s = (data["subtitle"] as? Object)?["content"] as? String, !s.isEmpty {
                    subtitle = decodeEntities(s)
                }
                if destinationID == nil { destinationID = data["destination"] as? String }
            } else if type == "media" {
                addMediaID(data["id"] as? String)
                if destinationID == nil { destinationID = data["destination"] as? String }
            } else if type == "swipeable_media" {
                if let list = data["media_list"] as? [Object] {
                    for entry in list {
                        addMediaID(entry["id"] as? String)
                        if destinationID == nil { destinationID = entry["destination"] as? String }
                    }
                }
            } else if type == "button_group" {
                if let buttons = data["buttons"] as? [Object] {
                    for btn in buttons {
                        if destinationID == nil { destinationID = btn["destination"] as? String }
                        if buttonFallbackTitle == nil {
                            let label = ((btn["text"] as? Object)?["content"] as? String)
                                ?? (btn["content"] as? String)
                            if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                                buttonFallbackTitle = decodeEntities(label)
                            }
                        }
                    }
                }
            }
        }

        var orderedDestinationKeys = [String]()
        if let destinationID, destinations[destinationID] != nil {
            orderedDestinationKeys.append(destinationID)
        }
        for key in destinations.keys.sorted() where key != destinationID {
            orderedDestinationKeys.append(key)
        }

        var destinationURL: URL?
        var vanity: String?
        for key in orderedDestinationKeys {
            guard let dest = destinations[key], let data = dest["data"] as? Object else { continue }
            addMediaID(data["media_id"] as? String)
            if destinationURL == nil, let urlData = data["url_data"] as? Object,
               let url = safeWebURL(urlData["url"] as? String) {
                destinationURL = url
                vanity = (urlData["vanity"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        for key in mediaEntities.keys.sorted() {
            addMediaID(key)
        }

        // Extract all playable videos / animated GIFs from unified_card media_entities so they play natively!
        let orderedEntities = orderedMediaIDs.compactMap { mediaEntities[$0] }
        let cardVideos = parseMediaItems(orderedEntities).filter { $0.movie != nil }

        let resolvedURL = destinationURL ?? fallbackLinks.first
        let domain = resolvedURL.map { url in
            (vanity?.isEmpty == false ? vanity! : nil) ?? url.host ?? url.absoluteString
        }

        if !cardVideos.isEmpty {
            let linkCard: ReaderPost.LinkCard?
            if let url = resolvedURL, let domain {
                let resolvedTitle = title ?? buttonFallbackTitle ?? domain
                linkCard = ReaderPost.LinkCard(
                    url: url,
                    title: resolvedTitle,
                    description: subtitle,
                    domain: domain,
                    imageURL: nil,
                    largeImage: false,
                    isVideoCard: true
                )
            } else {
                linkCard = nil
            }
            return ParsedCardResult(linkCard: linkCard, media: cardVideos)
        }

        guard let title, let url = resolvedURL, let domain else {
            return ParsedCardResult()
        }
        var imageURL: URL?
        if let firstEntity = orderedEntities.first {
            imageURL = profileImageURL(firstEntity["media_url_https"])
        }
        let unifiedType = (unified["type"] as? String ?? "").lowercased()
        let isVideoHint = unifiedType.contains("video")
        return ParsedCardResult(
            linkCard: ReaderPost.LinkCard(
                url: url,
                title: title,
                description: subtitle,
                domain: domain,
                imageURL: imageURL,
                largeImage: imageURL != nil,
                isVideoCard: isVideoHint
            )
        )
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
