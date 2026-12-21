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
