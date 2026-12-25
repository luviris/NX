import Foundation

actor ReaderXWebSource: ReaderBrowseSource, ReaderViewer, ReaderSessionWriteProviding, ReaderMediaUploading, ReaderRateLimitReporting {
    private static let defaultUserAgent: String = {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let major = max(16, os.majorVersion)
        let minor = max(0, os.minorVersion)
        return "Mozilla/5.0 (iPhone; CPU iPhone OS \(major)_\(minor) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(major).\(minor) Mobile/15E148 Safari/604.1"
    }()

    private static var acceptLanguageHeader: String {
        let langs = Locale.preferredLanguages.prefix(3)
        guard !langs.isEmpty else { return "en-US,en;q=0.9" }
        return langs.enumerated().map { idx, lang in
            idx == 0 ? lang : String(format: "%@;q=%.1f", lang, max(0.1, 1.0 - Double(idx) * 0.1))
        }.joined(separator: ",")
    }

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
    private let userAgent: String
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
    private var sessionRecoveryTask: Task<ReaderXWebSession?, Never>?
    private var lastSessionRecoveryAttemptAt: Date?
    private var lastForceRefreshAttemptAt: Date?
    private var lastWriteRefreshAttemptAt: Date?
    private var cookieOverlayKnownAuthTokens = Set<String>()
    private var cookieOverlay = [String: String]()
    private var prefersSameOriginGraphQL = false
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
        userAgent: String? = nil,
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
        let trimmedUA = userAgent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.userAgent = trimmedUA.isEmpty ? Self.defaultUserAgent : trimmedUA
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
        refreshTask?.cancel()
        refreshTask = nil
        sessionRecoveryTask?.cancel()
        sessionRecoveryTask = nil
        for task in inFlightUserLookups.values {
            task.cancel()
        }
        inFlightUserLookups.removeAll()
        activeUserID = nil
        seenTweetIDs.removeAll()
        seenTweetIDSets.removeAll()
        rateLimits.removeAll()
        resolvedUserIDs.removeAll()
        cachedProfiles.removeAll()
        vmapCache.removeAll()
        unsupportedOperations.removeAll()
        lastSessionRecoveryAttemptAt = nil
        lastForceRefreshAttemptAt = nil
        lastWriteRefreshAttemptAt = nil
        cookieOverlayKnownAuthTokens.removeAll()
        cookieOverlay.removeAll()
        prefersSameOriginGraphQL = false
        nextTokenAllowedAt = .distantPast
    }

    static func isDefinitiveLoginRedirect(_ url: URL?) -> Bool {
        guard let path = url?.path.lowercased() else { return false }
        return path.hasPrefix("/i/flow/login")
            || path == "/login"
            || path.hasPrefix("/login/")
    }

    static func isLoginOrChallengeRedirect(_ url: URL?) -> Bool {
        if isDefinitiveLoginRedirect(url) { return true }
        guard let path = url?.path.lowercased() else { return false }
        return path.hasPrefix("/account/access")
            || path.hasPrefix("/i/flow/consent")
    }

    private func homeNavigationRequest(for url: URL, session: ReaderXWebSession) -> URLRequest {
        let activeSession = effectiveSession(session)
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.httpShouldHandleCookies = false
        req.setValue(activeSession.cookieHeader, forHTTPHeaderField: "Cookie")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        req.setValue(Self.acceptLanguageHeader, forHTTPHeaderField: "Accept-Language")
        req.setValue("document", forHTTPHeaderField: "Sec-Fetch-Dest")
        req.setValue("navigate", forHTTPHeaderField: "Sec-Fetch-Mode")
        req.setValue("none", forHTTPHeaderField: "Sec-Fetch-Site")
        req.setValue("1", forHTTPHeaderField: "Upgrade-Insecure-Requests")
        return req
    }

    /// Performs a lightweight live network check against x.com/home to confirm that the
    /// current cookies are genuinely authenticated and not redirected to login/challenge.
    func verifyLiveSession() async -> Bool {
        guard let session = await sessions.session() else { return false }
        guard let homeURL = URL(string: "https://x.com/home") else { return false }
        let req = homeNavigationRequest(for: homeURL, session: session)
        do {
            let (data, resp) = try await transport.send(req)
            _ = await observeResponseCookies(in: resp, baseSession: session)
            guard (200...299).contains(resp.statusCode),
                  !Self.isLoginOrChallengeRedirect(resp.url) else {
                return false
            }
            if let html = String(data: data.prefix(8192), encoding: .utf8),
               html.localizedCaseInsensitiveContains("/account/access") && !html.contains("twitter-site-verification") {
                return false
            }
            if let fullHTML = String(data: data, encoding: .utf8),
               let snapshot = ReaderXWebTransactionParser.snapshot(from: fullHTML, loadedAt: now()) {
                await onTransactionSnapshot?(snapshot)
            }
            return true
        } catch {
            return false
        }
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
        exemptFromPacing: Bool = false,
        session: ReaderXWebSession? = nil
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
        _ = await observeResponseCookies(in: response, baseSession: session)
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
            let userAgent = self.userAgent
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
                    let (data, resp) = try await sendAuthenticatedRequest(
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
                    let (data, resp) = try await sendAuthenticatedRequest(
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
        let primaryOperation = ReaderMutation.weightedLength(of: payload.text) > 280
            ? "CreateNoteTweet"
            : "CreateTweet"
        let response: [String: Any]
        var usedOperation = primaryOperation
        do {
            response = try await graphQL(
                operation: primaryOperation,
                variables: variables,
                features: Self.createTweetFeatures,
                fieldToggles: nil,
                session: session,
                forcePOST: true,
                isMutation: true
            )
        } catch let failure as MutationFailure where primaryOperation == "CreateNoteTweet" && failure.isSchemaOrNotFound {
            usedOperation = "CreateTweet"
            response = try await graphQL(
                operation: "CreateTweet",
                variables: variables,
                features: Self.createTweetFeatures,
                fieldToggles: nil,
                session: session,
                forcePOST: true,
                isMutation: true
            )
        }
        if let id = Self.extractCreatedTweetID(from: response) {
            return id
        }
        if let errors = response["errors"] as? [[String: Any]], !errors.isEmpty,
           let classified = Self.classifyMutationErrors(errors, operation: usedOperation) {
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
        let (data, resp) = try await sendAuthenticatedRequest(bucket: "caps", session: session) { activeSession in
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
        let (initData, initResp) = try await sendAuthenticatedRequest(bucket: "media/upload", session: session) { activeSession in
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
            let (appendData, appendResp) = try await sendGoverned(appendReq, bucket: "media/upload", exemptFromPacing: true, session: session)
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
        let (finData, finResp) = try await sendGoverned(finReq, bucket: "media/upload", exemptFromPacing: true, session: session)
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
                let (sData, sResp) = try await sendGoverned(statusReq, bucket: "media/upload", exemptFromPacing: true, session: session)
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
            _ = try? await sendGoverned(metaReq, bucket: "media/metadata", exemptFromPacing: true, session: session)
        }
        return mediaID
    }

    func viewerID() async throws -> String {
        let session = try await requireSession()
        guard let id = session.userID ?? activeUserID else { throw ReaderFailure.forbidden }
        return id
    }

    private func requireSession() async throws -> ReaderXWebSession {
        guard let session = await sessions.session() else { throw ReaderFailure.forbidden }
        if let activeUserID, let currentID = session.userID, activeUserID != currentID {
            throw ReaderFailure.forbidden
        }
        if let currentID = session.userID {
            activeUserID = currentID
        }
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
            let (data, response) = try await sendAuthenticatedRequest(
                bucket: "search/typeahead",
                session: session
            ) { activeSession in
                await self.readRequest(endpoint, bearer: bearer, session: activeSession)
            }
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
        guard let bearer = current.bearer else {
            throw ReaderFailure.unavailable
        }
        let primaryBase = prefersSameOriginGraphQL
            ? "https://x.com/i/api/2/notifications/all.json"
            : "https://api.x.com/2/notifications/all.json"
        func makeEndpoint(_ base: String) -> URL? {
            guard var url = URLComponents(string: base) else { return nil }
            var items = [URLQueryItem(name: "count", value: "20"), URLQueryItem(name: "tweet_mode", value: "extended"),
                         URLQueryItem(name: "include_entities", value: "true")]
            if let cursor { items.append(URLQueryItem(name: "cursor", value: cursor)) }
            url.queryItems = items
            return url.url
        }
        guard let endpoint = makeEndpoint(primaryBase) else { throw ReaderFailure.unavailable }
        var (data, response) = try await sendAuthenticatedRequest(
            bucket: "notifications/all",
            session: session
        ) { activeSession in
            await self.readRequest(endpoint, bearer: bearer, session: activeSession)
        }
        if (response.statusCode == 401 || response.statusCode == 403),
           !prefersSameOriginGraphQL,
           let fallback = makeEndpoint("https://x.com/i/api/2/notifications/all.json"),
           let recovered = await recoverSessionSilently(failedSession: effectiveSession(session)) {
            let (fallbackData, fallbackResponse) = try await sendWithCSRFRetry(
                bucket: "notifications/all",
                session: recovered,
                exemptFromPacing: true
            ) { activeSession in
                await self.readRequest(fallback, bearer: bearer, session: activeSession)
            }
            data = fallbackData
            response = fallbackResponse
            if (200...299).contains(response.statusCode) {
                prefersSameOriginGraphQL = true
            }
        }
        try validate(status: response.statusCode)
        return try ReaderXWebParsing.notifications(from: data)
    }

    private func exploreTrends(session: ReaderXWebSession) async throws -> ReaderSectionPage {
        let current = try await ensureRegistry(session: session, force: false)
        guard let bearer = current.bearer else { throw ReaderFailure.unavailable }
        let guideHost = prefersSameOriginGraphQL ? "https://x.com/i/api/2/guide.json" : "https://api.x.com/2/guide.json"
        if let guideURL = URL(string: "\(guideHost)?include_profile_interstitial_type=1&include_blocking=1&include_blocked_by=1&include_followed_by=1&include_want_retweets=1&include_mute_edge=1&include_can_dm=1&skip_status=1&cards_platform=Web-12&include_cards=1&include_ext_alt_text=true&include_quote_count=true&include_reply_count=1&tweet_mode=extended&include_entities=true&include_user_entities=true&include_ext_media_color=true&send_error_codes=true&simple_quoted_tweet=true&count=20&candidate_source=trends&include_page_configuration=false&entity_tokens=false") {
            do {
                let (data, resp) = try await sendAuthenticatedRequest(bucket: "guide", session: session) { activeSession in
                    await self.readRequest(guideURL, bearer: bearer, session: activeSession)
                }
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
        var currentSession = session
        var didAttemptSessionRecovery = false
        var didRecoverSession = false
        var useSameOriginAPI = prefersSameOriginGraphQL
        var didTrySameOriginFallback = false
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
                    session: currentSession,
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
                session: currentSession
            ) { activeSession in
                guard let req = await self.makeRequest(
                    operation: operation,
                    queryID: queryID,
                    variables: effectiveVariables,
                    features: effectiveFeatures,
                    fieldToggles: fieldToggles,
                    bearer: bearer,
                    session: activeSession,
                    forcePOST: forcePOST,
                    sameOrigin: useSameOriginAPI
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
            let isAuthStatus = (http.statusCode == 401 || http.statusCode == 403)
            let isLoginHTMLResponse: Bool = {
                if let path = http.url?.path.lowercased(),
                   path.contains("/i/flow/login") || path == "/login" {
                    return true
                }
                guard object == nil,
                      let snippet = String(data: data.prefix(256), encoding: .utf8)?.lowercased() else {
                    return false
                }
                return snippet.contains("<!doctype html") || snippet.contains("<html") || snippet.contains("/i/flow/login")
            }()

            // Single-flight silent session recovery via `/home` for reads & non-empty 401/403 responses
            // (refreshes rotated `ct0`, `__cf_bm`, `auth_token`, `kdt` and transaction snapshot).
            if (isAuthStatus || isLoginHTMLResponse),
               !didAttemptSessionRecovery,
               !(isEmptyAuthless403 && allowRefresh) {
                didAttemptSessionRecovery = true
                if let recovered = await recoverSessionSilently(failedSession: effectiveSession(currentSession)) {
                    currentSession = recovered
                    didRecoverSession = true
                    continue
                }
            }

            // If `/home` confirmed cookies are valid yet cross-subdomain `api.x.com` still returned 401/403,
            // fall back once to X's same-origin endpoint (`https://x.com/i/api/graphql/...`).
            if isAuthStatus,
               (didRecoverSession || didRefreshRegistry),
               !useSameOriginAPI,
               !didTrySameOriginFallback {
                useSameOriginAPI = true
                didTrySameOriginFallback = true
                continue
            }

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
                    if isEmptyAuthless403 {
                        didAttemptSessionRecovery = true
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
                let decoded = try decode(
                    object,
                    status: http.statusCode,
                    rawData: data,
                    response: http,
                    mutationOperation: isMutation ? operation : nil,
                    didRefreshRegistry: didRefreshRegistry || didRecoverSession
                )
                if useSameOriginAPI && !prefersSameOriginGraphQL {
                    prefersSameOriginGraphQL = true
                }
                return decoded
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
        guard !cookieOverlay.isEmpty else { return base }
        if !cookieOverlayKnownAuthTokens.isEmpty,
           let baseAuth = base.authToken,
           !cookieOverlayKnownAuthTokens.contains(baseAuth) {
            return base
        }
        var merged = [String: String]()
        for rawPart in base.cookieHeader.split(separator: ";") {
            let trimmed = rawPart.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, !value.isEmpty {
                merged[name] = value
            }
        }
        for (name, value) in cookieOverlay {
            if value.isEmpty {
                merged.removeValue(forKey: name)
            } else {
                merged[name] = value
            }
        }
        let header = merged.keys.sorted().compactMap { key -> String? in
            guard let val = merged[key], !val.isEmpty else { return nil }
            return "\(key)=\(val)"
        }.joined(separator: "; ")
        let csrf = merged["ct0"] ?? base.csrfToken
        let uid = ReaderXWebSession.userID(fromTWID: merged["twid"]) ?? base.userID
        return ReaderXWebSession(cookieHeader: header, csrfToken: csrf, userID: uid)
    }

    @discardableResult
    private func observeResponseCookies(
        in response: HTTPURLResponse,
        baseSession: ReaderXWebSession?
    ) async -> (csrfChanged: Bool, cookiesChanged: Bool) {
        let currentNow = now()
        let parsed = ReaderXWebCookieSelection.extractResponseCookies(from: response, now: currentNow)
        guard !parsed.isEmpty else { return (false, false) }
        if let baseAuth = baseSession?.authToken {
            cookieOverlayKnownAuthTokens.insert(baseAuth)
        }
        let previousCT0 = cookieOverlay["ct0"] ?? baseSession?.csrfToken
        var csrfChanged = false
        var cookiesChanged = false
        var rotatedCT0: String?
        for cookie in parsed {
            if cookie.value.isEmpty || cookie.isExpired(at: currentNow) {
                if cookieOverlay[cookie.name] != "" {
                    cookieOverlay[cookie.name] = ""
                    cookiesChanged = true
                }
            } else {
                if cookie.name == "auth_token" {
                    cookieOverlayKnownAuthTokens.insert(cookie.value)
                }
                if cookieOverlay[cookie.name] != cookie.value {
                    cookieOverlay[cookie.name] = cookie.value
                    cookiesChanged = true
                }
                if cookie.name == "ct0", cookie.value != previousCT0 {
                    csrfChanged = true
                    rotatedCT0 = cookie.value
                }
            }
        }
        await sessions.mergeResponseCookies(parsed, forUserID: baseSession?.userID ?? activeUserID)
        if let rotatedCT0 {
            await sessions.updateCSRFToken(rotatedCT0)
        }
        return (csrfChanged, cookiesChanged)
    }

    /// Deduplicated single-flight session recovery via store reload and `GET https://x.com/home`.
    /// Refreshes rotated `ct0`, `__cf_bm`, `auth_token`, `kdt` and transaction key without surfacing
    /// a false sign-out when X cookies are still valid.
    private func recoverSessionSilently(failedSession: ReaderXWebSession) async -> ReaderXWebSession? {
        let overlaid = effectiveSession(failedSession)
        if overlaid.csrfToken != failedSession.csrfToken || overlaid.cookieHeader != failedSession.cookieHeader {
            return overlaid
        }
        if let existingTask = sessionRecoveryTask {
            return await existingTask.value
        }
        if let reloaded = await sessions.forceReloadFromStore() {
            let effectiveReloaded = effectiveSession(reloaded)
            if effectiveReloaded.authToken != failedSession.authToken
                || effectiveReloaded.csrfToken != failedSession.csrfToken
                || effectiveReloaded.cookieHeader != failedSession.cookieHeader {
                return effectiveReloaded
            }
        }
        let currentNow = now()
        if policy.sessionRecoveryCooldown > 0,
           let lastAttempt = lastSessionRecoveryAttemptAt,
           currentNow.timeIntervalSince(lastAttempt) < policy.sessionRecoveryCooldown {
            return nil
        }
        if isBucketBlocked(Self.bootstrapBucket, at: currentNow) {
            return nil
        }
        lastSessionRecoveryAttemptAt = currentNow
        let task = Task<ReaderXWebSession?, Never> {
            guard let homeURL = URL(string: "https://x.com/home") else { return nil }
            let req = self.homeNavigationRequest(for: homeURL, session: failedSession)
            guard let (data, resp) = try? await self.sendGoverned(
                req,
                bucket: Self.bootstrapBucket,
                exemptFromPacing: true,
                session: failedSession
            ) else {
                return nil
            }
            if Self.isDefinitiveLoginRedirect(resp.url) {
                await self.onInvalidateTransaction?()
                await self.sessions.invalidateAuthSession(matchingAuthToken: failedSession.authToken)
                return nil
            }
            if Self.isLoginOrChallengeRedirect(resp.url) || !(200...299).contains(resp.statusCode) {
                return nil
            }
            if let snippet = String(data: data.prefix(8192), encoding: .utf8),
               snippet.localizedCaseInsensitiveContains("/account/access") && !snippet.contains("twitter-site-verification") {
                return nil
            }
            if let html = String(data: data, encoding: .utf8),
               let snapshot = ReaderXWebTransactionParser.snapshot(from: html, loadedAt: self.now()) {
                await self.onTransactionSnapshot?(snapshot)
            }
            if let refreshedFromStore = await self.sessions.session() {
                return self.effectiveSession(refreshedFromStore)
            }
            return self.effectiveSession(failedSession)
        }
        sessionRecoveryTask = task
        defer { sessionRecoveryTask = nil }
        return await task.value
    }

    private func sendAuthenticatedRequest(
        bucket: String,
        session: ReaderXWebSession,
        exemptFromPacing: Bool = false,
        buildRequest: (ReaderXWebSession) async throws -> URLRequest
    ) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await sendWithCSRFRetry(
            bucket: bucket,
            session: session,
            exemptFromPacing: exemptFromPacing,
            buildRequest: buildRequest
        )
        guard response.statusCode == 401 || response.statusCode == 403 else {
            return (data, response)
        }
        guard let recovered = await recoverSessionSilently(failedSession: effectiveSession(session)) else {
            return (data, response)
        }
        return try await sendWithCSRFRetry(
            bucket: bucket,
            session: recovered,
            exemptFromPacing: true,
            buildRequest: buildRequest
        )
    }

    private func sendWithCSRFRetry(
        bucket: String,
        session: ReaderXWebSession,
        exemptFromPacing: Bool = false,
        buildRequest: (ReaderXWebSession) async throws -> URLRequest
    ) async throws -> (Data, HTTPURLResponse) {
        let initialSession = effectiveSession(session)
        let firstRequest = try await buildRequest(initialSession)
        let (data, response) = try await sendGoverned(
            firstRequest,
            bucket: bucket,
            exemptFromPacing: exemptFromPacing,
            session: session
        )
        let refreshedSession = effectiveSession(session)
        let csrfRotated = !refreshedSession.csrfToken.isEmpty && refreshedSession.csrfToken != initialSession.csrfToken
        let authRotated = refreshedSession.authToken != nil && refreshedSession.authToken != initialSession.authToken
        let shouldRetry = (response.statusCode == 403 && csrfRotated) || (response.statusCode == 401 && authRotated)
        guard shouldRetry else {
            return (data, response)
        }
        let retryRequest = try await buildRequest(refreshedSession)
        return try await sendGoverned(retryRequest, bucket: bucket, exemptFromPacing: true, session: session)
    }

    private func makeRequest(
        operation: String,
        queryID: String,
        variables: [String: Any],
        features: String?,
        fieldToggles: String?,
        bearer: String,
        session: ReaderXWebSession,
        forcePOST: Bool = false,
        sameOrigin: Bool = false
    ) async -> URLRequest? {
        let endpointString = sameOrigin
            ? "https://x.com/i/api/graphql/\(queryID)/\(operation)"
            : "https://api.x.com/graphql/\(queryID)/\(operation)"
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
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue(Self.acceptLanguageHeader, forHTTPHeaderField: "Accept-Language")
        request.setValue("empty", forHTTPHeaderField: "Sec-Fetch-Dest")
        request.setValue("cors", forHTTPHeaderField: "Sec-Fetch-Mode")
        let isSameOriginHost = url.host?.lowercased() == "x.com"
        request.setValue(isSameOriginHost ? "same-origin" : "same-site", forHTTPHeaderField: "Sec-Fetch-Site")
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
        let home = homeNavigationRequest(for: homeURL, session: session)
        let (homeData, homeResponse): (Data, HTTPURLResponse)
        do {
            (homeData, homeResponse) = try await {
                do {
                    return try await sendGoverned(home, bucket: Self.bootstrapBucket, session: session)
                } catch {
                    guard Self.isTransientBootstrapTransportError(error), !Task.isCancelled else {
                        throw error
                    }
                    if policy.bootstrapRetryDelay > 0 {
                        try? await sleep(policy.bootstrapRetryDelay)
                    }
                    guard !Task.isCancelled else { throw CancellationError() }
                    return try await sendGoverned(home, bucket: Self.bootstrapBucket, exemptFromPacing: true, session: session)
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
        if Self.isLoginOrChallengeRedirect(homeResponse.url) {
            let elapsed = Int(max(0, ProcessInfo.processInfo.systemUptime - started) * 1000)
            await onInvalidateTransaction?()
            if Self.isDefinitiveLoginRedirect(homeResponse.url) {
                await sessions.invalidateAuthSession(matchingAuthToken: activeSession.authToken)
            }
            diagnostics?.record(operation: .bootstrap, elapsedMs: elapsed,
                                outcome: .failed(failure: .forbidden, http: 401, error: nil))
            throw HTTPFailure(failure: .forbidden, status: 401)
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

        var dynamicIndices: [Int]?
        var seededTransactionWithDynamicIndices = false
        if let ondemandURL = ReaderXWebTransactionParser.ondemandScriptURL(in: html) {
            var ondemandReq = URLRequest(url: ondemandURL)
            ondemandReq.httpShouldHandleCookies = false
            ondemandReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            ondemandReq.setValue("*/*", forHTTPHeaderField: "Accept")
            ondemandReq.setValue("https://x.com/home", forHTTPHeaderField: "Referer")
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
        let userAgent = self.userAgent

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
                    || (hasTxIndices && ((hasAllCoreOps && hasWriteCoverage) || budgetExceeded)) {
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
