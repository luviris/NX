import Foundation

/// Cookies from the active NX web account. Never persisted by this type.
struct ReaderXWebSession: Sendable {
    let cookieHeader: String
    let csrfToken: String
    let userID: String?

    var authToken: String? {
        Self.cookieValue(named: "auth_token", in: cookieHeader)
    }

    static func cookieValue(named name: String, in cookieHeader: String) -> String? {
        for rawPart in cookieHeader.split(separator: ";") {
            let trimmed = rawPart.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            guard key == name else { continue }
            let val = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            return val.isEmpty ? nil : val
        }
        return nil
    }

    static func userID(fromTWID twid: String?) -> String? {
        guard let twid, !twid.isEmpty else { return nil }
        let decoded = twid.removingPercentEncoding ?? twid
        guard let range = decoded.range(of: #"\d{4,}"#, options: .regularExpression) else { return nil }
        return String(decoded[range])
    }
}

/// Serializable representation of a single X web cookie for Keychain backup and WebKit sync.
struct ReaderXWebStoredCookie: Codable, Equatable, Sendable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let expiresAt: Date?
    let isSecure: Bool
    let isHTTPOnly: Bool
    let updatedAt: Date

    func isExpired(at now: Date = Date()) -> Bool {
        expiresAt.map { $0 <= now } ?? false
    }

    init(
        name: String,
        value: String,
        domain: String,
        path: String = "/",
        expiresAt: Date? = nil,
        isSecure: Bool = true,
        isHTTPOnly: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path.isEmpty ? "/" : path
        self.expiresAt = expiresAt
        self.isSecure = isSecure
        self.isHTTPOnly = isHTTPOnly
        self.updatedAt = updatedAt
    }

    init(cookie: HTTPCookie, normalizedDomain: String? = nil, updatedAt: Date = Date()) {
        self.name = cookie.name
        self.value = cookie.value
        self.domain = normalizedDomain ?? cookie.domain
        self.path = cookie.path.isEmpty ? "/" : cookie.path
        self.expiresAt = cookie.expiresDate
        self.isSecure = cookie.isSecure
        self.isHTTPOnly = cookie.isHTTPOnly
        self.updatedAt = updatedAt
    }

    func toHTTPCookie() -> HTTPCookie? {
        var props: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: domain,
            .path: path
        ]
        if let expiresAt {
            props[.expires] = expiresAt
        }
        if isSecure {
            props[.secure] = "TRUE"
        }
        if isHTTPOnly {
            props[HTTPCookiePropertyKey("HttpOnly")] = "TRUE"
        }
        return HTTPCookie(properties: props)
    }
}

/// Per-account persistent cookie vault reconciled via 3-way merge with WKHTTPCookieStore.
/// Prevents unexpected logouts when WebKit's dormant cookie store returns empty on cold start
/// or when native URLSession requests rotate `auth_token`, `ct0`, `kdt`, `att` or `__cf_bm`.
struct ReaderXWebCookieVault: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    struct MergeDelta: Sendable {
        let changed: Bool
        let upserted: [ReaderXWebStoredCookie]
        let deletedNames: [String]
    }

    struct ReconciliationResult: Sendable {
        let vault: ReaderXWebCookieVault?
        let needsPersistence: Bool
        let cookiesToPushToWebKit: [ReaderXWebStoredCookie]
    }

    var version: Int = ReaderXWebCookieVault.currentSchemaVersion
    var originHost: String
    var cookies: [String: ReaderXWebStoredCookie]
    /// Values last directly observed from `WKHTTPCookieStore.getAllCookies` (never speculatively
    /// overwritten on push) so a 3-way merge can distinguish a genuine WebView update from an
    /// unflushed stale WebKit cookie after a native `Set-Cookie` rotation.
    var lastObservedWebKitValues: [String: String]
    var updatedAt: Date

    init(
        originHost: String,
        cookies: [String: ReaderXWebStoredCookie],
        lastObservedWebKitValues: [String: String] = [:],
        updatedAt: Date = Date()
    ) {
        self.originHost = originHost
        self.cookies = cookies
        self.lastObservedWebKitValues = lastObservedWebKitValues
        self.updatedAt = updatedAt
    }

    func authToken(at now: Date = Date()) -> String? {
        guard let cookie = cookies["auth_token"], !cookie.value.isEmpty, !cookie.isExpired(at: now) else {
            return nil
        }
        return cookie.value
    }

    func csrfToken(at now: Date = Date()) -> String? {
        guard let cookie = cookies["ct0"], !cookie.value.isEmpty, !cookie.isExpired(at: now) else {
            return nil
        }
        return cookie.value
    }

    func userID(at now: Date = Date()) -> String? {
        guard let cookie = cookies["twid"], !cookie.isExpired(at: now) else { return nil }
        return ReaderXWebSession.userID(fromTWID: cookie.value)
    }

    func isValid(at now: Date = Date()) -> Bool {
        authToken(at: now) != nil && csrfToken(at: now) != nil
    }

    func session(at now: Date = Date()) -> ReaderXWebSession? {
        guard authToken(at: now) != nil, let ct0 = csrfToken(at: now) else { return nil }
        let active = cookies.values
            .filter { !$0.value.isEmpty && !$0.isExpired(at: now) }
            .sorted { $0.name < $1.name }
        let header = active.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        return ReaderXWebSession(cookieHeader: header, csrfToken: ct0, userID: userID(at: now))
    }

    mutating func pruneExpired(at now: Date = Date()) {
        cookies = cookies.filter { !$0.value.value.isEmpty && !$0.value.isExpired(at: now) }
    }

    mutating func merge(_ incoming: [ReaderXWebStoredCookie], at now: Date = Date()) -> MergeDelta {
        var changed = false
        var upserted: [ReaderXWebStoredCookie] = []
        var deletedNames: [String] = []
        let canonicalDomain = ".\(originHost)"

        for raw in incoming {
            let trimmedHost = raw.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard trimmedHost == originHost else { continue }
            if raw.value.isEmpty || raw.isExpired(at: now) {
                if cookies.removeValue(forKey: raw.name) != nil {
                    changed = true
                    deletedNames.append(raw.name)
                }
                continue
            }
            let stored = ReaderXWebStoredCookie(
                name: raw.name,
                value: raw.value,
                domain: raw.domain.hasPrefix(".") ? raw.domain.lowercased() : canonicalDomain,
                path: raw.path,
                expiresAt: raw.expiresAt,
                isSecure: raw.isSecure,
                isHTTPOnly: raw.isHTTPOnly,
                updatedAt: now
            )
            if let existing = cookies[raw.name] {
                let expiryChanged: Bool = {
                    switch (existing.expiresAt, stored.expiresAt) {
                    case (nil, nil): return false
                    case (let lhs?, let rhs?): return abs(lhs.timeIntervalSince(rhs)) > 60
                    default: return true
                    }
                }()
                if existing.value != stored.value || existing.domain != stored.domain || expiryChanged {
                    cookies[raw.name] = stored
                    changed = true
                    upserted.append(stored)
                }
            } else {
                cookies[raw.name] = stored
                changed = true
                upserted.append(stored)
            }
        }
        if changed {
            updatedAt = now
        }
        return MergeDelta(changed: changed, upserted: upserted, deletedNames: deletedNames)
    }

    static func snapshotFromWebKit(
        _ webKitCookies: [HTTPCookie],
        now: Date = Date()
    ) -> ReaderXWebCookieVault? {
        guard let selected = ReaderXWebCookieSelection.sessionCookies(from: webKitCookies, now: now),
              let authCookie = selected["auth_token"] else {
            return nil
        }
        let originHost = authCookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let canonicalHost = originHost == "twitter.com" ? "twitter.com" : "x.com"
        let canonicalDomain = ".\(canonicalHost)"
        var stored: [String: ReaderXWebStoredCookie] = [:]
        var observed: [String: String] = [:]
        for (name, cookie) in selected {
            let domain = cookie.domain.hasPrefix(".") ? cookie.domain.lowercased() : canonicalDomain
            stored[name] = ReaderXWebStoredCookie(cookie: cookie, normalizedDomain: domain, updatedAt: now)
            observed[name] = cookie.value
        }
        return ReaderXWebCookieVault(
            originHost: canonicalHost,
            cookies: stored,
            lastObservedWebKitValues: observed,
            updatedAt: now
        )
    }

    static func reconcile(
        webKitCookies: [HTTPCookie],
        vault existingVault: ReaderXWebCookieVault?,
        now: Date = Date()
    ) -> ReconciliationResult {
        let wkSelected = ReaderXWebCookieSelection.sessionCookies(from: webKitCookies, now: now)
        var prunedVault = existingVault
        prunedVault?.pruneExpired(at: now)
        let validVault: ReaderXWebCookieVault? = (prunedVault?.isValid(at: now) == true) ? prunedVault : nil

        // Case A: WebKit has a valid session, no valid vault exists yet -> seed vault from WebKit.
        guard let vault = validVault else {
            guard let fresh = snapshotFromWebKit(webKitCookies, now: now) else {
                return ReconciliationResult(vault: nil, needsPersistence: false, cookiesToPushToWebKit: [])
            }
            return ReconciliationResult(vault: fresh, needsPersistence: true, cookiesToPushToWebKit: [])
        }

        // Case B: WebKit returned empty or incomplete cookies (cold start / purge) -> rescue from vault and rehydrate WebKit.
        guard let wkSelected, let wkAuthCookie = wkSelected["auth_token"] else {
            let toPush = vault.cookies.values.sorted { $0.name < $1.name }
            return ReconciliationResult(
                vault: vault,
                needsPersistence: vault != existingVault,
                cookiesToPushToWebKit: toPush
            )
        }

        // Case C: Both WebKit and vault have valid sessions.
        let wkHostRaw = wkAuthCookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let wkOriginHost = wkHostRaw == "twitter.com" ? "twitter.com" : "x.com"
        let wkAuth = wkAuthCookie.value
        let vaultAuth = vault.authToken(at: now) ?? ""
        let observedAuth = vault.lastObservedWebKitValues["auth_token"]

        // Subcase C1: User logged into a different session/origin via WebView -> WebKit replaces vault.
        if wkOriginHost != vault.originHost || (wkAuth != vaultAuth && wkAuth != observedAuth) {
            if let fresh = snapshotFromWebKit(webKitCookies, now: now) {
                return ReconciliationResult(vault: fresh, needsPersistence: true, cookiesToPushToWebKit: [])
            }
        }

        // Subcase C2: Same session -> 3-way merge preserving native rotations while adopting fresh WebView updates.
        var merged = vault
        let canonicalDomain = ".\(vault.originHost)"
        var toPush: [ReaderXWebStoredCookie] = []
        var updatedObserved = vault.lastObservedWebKitValues
        var mutated = (vault != existingVault)

        for (name, wkCookie) in wkSelected {
            let prevObserved = vault.lastObservedWebKitValues[name]
            updatedObserved[name] = wkCookie.value
            let wkDomain = wkCookie.domain.hasPrefix(".") ? wkCookie.domain.lowercased() : canonicalDomain
            let wkStored = ReaderXWebStoredCookie(cookie: wkCookie, normalizedDomain: wkDomain, updatedAt: now)

            if let vaultCookie = merged.cookies[name], !vaultCookie.isExpired(at: now) {
                if wkCookie.value == vaultCookie.value {
                    if let wkExp = wkCookie.expiresDate,
                       vaultCookie.expiresAt.map({ wkExp > $0.addingTimeInterval(60) }) ?? true {
                        merged.cookies[name] = wkStored
                        mutated = true
                    }
                } else if prevObserved == nil || wkCookie.value != prevObserved {
                    // WebKit genuinely changed this cookie since our last observation (e.g. WebView browse/re-verify).
                    merged.cookies[name] = wkStored
                    mutated = true
                } else {
                    // WebKit still holds the stale value we saw earlier; keep the natively rotated vault cookie and push it.
                    toPush.append(vaultCookie)
                }
            } else {
                merged.cookies[name] = wkStored
                mutated = true
            }
        }

        for (name, vaultCookie) in merged.cookies where wkSelected[name] == nil && !vaultCookie.isExpired(at: now) {
            toPush.append(vaultCookie)
        }

        if updatedObserved != merged.lastObservedWebKitValues {
            merged.lastObservedWebKitValues = updatedObserved
            mutated = true
        }
        if mutated {
            merged.updatedAt = now
        }
        toPush.sort { $0.name < $1.name }
        return ReconciliationResult(vault: merged, needsPersistence: mutated, cookiesToPushToWebKit: toPush)
    }
}

protocol ReaderXWebSessionProviding: Sendable {
    func session() async -> ReaderXWebSession?
    func updateCSRFToken(_ token: String) async
    func mergeResponseCookies(_ cookies: [ReaderXWebStoredCookie], forUserID userID: String?) async
    func forceReloadFromStore() async -> ReaderXWebSession?
    func invalidateAuthSession(matchingAuthToken authToken: String?) async
}

extension ReaderXWebSessionProviding {
    func updateCSRFToken(_ token: String) async {}
    func mergeResponseCookies(_ cookies: [ReaderXWebStoredCookie], forUserID userID: String?) async {}
    func forceReloadFromStore() async -> ReaderXWebSession? { await session() }
    func invalidateAuthSession(matchingAuthToken authToken: String?) async {}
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

    private static let promotedSubdomainCookieNames: Set<String> = [
        "auth_token", "ct0", "kdt", "twid", "att", "__cf_bm",
        "guest_id", "guest_id_ads", "guest_id_marketing", "personalization_id", "lang"
    ]

    /// Parses all `Set-Cookie` headers from an X / Twitter HTTP response, including cookie deletions
    /// (empty value or past expiration date) so persistent vaults stay synchronized with server rotations.
    static func extractResponseCookies(from response: HTTPURLResponse, now: Date = Date()) -> [ReaderXWebStoredCookie] {
        guard let url = response.url else { return [] }
        var headers: [String: String] = [:]
        for (rawKey, rawValue) in response.allHeaderFields {
            guard let key = rawKey as? String, let value = rawValue as? String else { continue }
            headers[key] = value
        }
        let parsed = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
        guard !parsed.isEmpty else { return [] }
        var result: [ReaderXWebStoredCookie] = []
        result.reserveCapacity(parsed.count)
        for cookie in parsed {
            let trimmed = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let canonicalDomain: String?
            if trimmed == "x.com" {
                canonicalDomain = ".x.com"
            } else if trimmed == "twitter.com" {
                canonicalDomain = ".twitter.com"
            } else if trimmed.hasSuffix(".x.com"), Self.promotedSubdomainCookieNames.contains(cookie.name) {
                canonicalDomain = ".x.com"
            } else if trimmed.hasSuffix(".twitter.com"), Self.promotedSubdomainCookieNames.contains(cookie.name) {
                canonicalDomain = ".twitter.com"
            } else {
                canonicalDomain = nil
            }
            guard let domain = canonicalDomain else { continue }
            result.append(ReaderXWebStoredCookie(cookie: cookie, normalizedDomain: domain, updatedAt: now))
        }
        return result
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
    /// Minimum cooldown between silent `/home` session recovery probes triggered by 401/403 responses.
    var sessionRecoveryCooldown: TimeInterval = 30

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
        bootstrapRetryDelay: 0.25,
        sessionRecoveryCooldown: 30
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
        bootstrapRetryDelay: 0,
        sessionRecoveryCooldown: 0
    )
}
