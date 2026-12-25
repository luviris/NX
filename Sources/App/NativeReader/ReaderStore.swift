import Foundation
import Combine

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
    var rememberPosition: Bool = true
    var onAutoTranslateConsume: (() -> Bool)? = nil
    @Published private(set) var imported = [ReaderImport]()
    @Published var storageMessage: String?
    private var filePosts = [String: ReaderPost]()
    private var positions = [ReaderLane: ReaderPosition]()
    private(set) var progress = ReaderProgress()
    private var database: ReaderDatabase?
    private let debouncesLiveStateWrites: Bool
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
         initialLane: ReaderLane = .recommended,
         rememberPosition: Bool = true,
         onAutoTranslateConsume: (() -> Bool)? = nil,
         onHomeSnapshotCaptured: ((ReaderHomeSnapshotCapture) -> Bool)? = nil) {
        self.source = source
        self.translator = translator
        writer = (source as? any ReaderViewer).map {
            ReaderWriter(identity: $0, storage: database)
        }
        self.account = account
        self.database = database
        self.debouncesLiveStateWrites = (source as? ReaderSamples) == nil && database == nil
        self.storageAccount = database != nil && source is ReaderSamples ? account : nil
        self.pageTimeout = pageTimeout
        self.refreshPolicy = refreshPolicy
        self.lane = initialLane
        self.rememberPosition = rememberPosition
        self.onAutoTranslateConsume = onAutoTranslateConsume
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

    private func persist<T: Encodable & Sendable>(_ value: T, key: ReaderDatabase.Key, lane: ReaderLane? = nil) {
        guard let storageAccount, !isLive || key == .position else { return }
        if debouncesLiveStateWrites {
            database?.writeDebounced(value, key: key, account: storageAccount, lane: lane)
            return
        }
        do {
            try database?.write(value, key: key, account: storageAccount, lane: lane)
        }
        catch { storageMessage = "保存失败。本次更改可能无法在重启后恢复。" }
    }

    private func persistProgress(_ marks: [ReaderProgress.Mark], account: String) {
        guard storageAccount == account else { return }
        if debouncesLiveStateWrites {
            database?.writeDebounced(marks, key: .progress, account: account)
            return
        }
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

    func position(in column: ReaderLane) -> ReaderPosition? {
        guard rememberPosition else { return nil }
        return positions[column]
    }

    func remember(_ value: ReaderPosition, in column: ReaderLane) {
        guard rememberPosition else { return }
        guard positions[column] != value, value.y.isFinite, value.y >= 0 else { return }
        if column == .imported && filePosts[value.id] == nil { return }
        if column == .saved && !saved.contains(value.id) { return }
        positions[column] = value
        persist(value, key: .position, lane: column)
        if let feed = feed(for: column), timeline(for: feed).resumePostID != nil {
            updateTimeline(feed) { $0.resumePostID = nil }
        }
    }

    func setRememberPosition(_ enabled: Bool) {
        guard rememberPosition != enabled else { return }
        rememberPosition = enabled
        if !enabled {
            for column in [ReaderLane.following, .recommended] {
                positions[column] = nil
                persist(Optional<ReaderPosition>.none, key: .position, lane: column)
                if let feed = feed(for: column), timeline(for: feed).resumePostID != nil {
                    updateTimeline(feed) { $0.resumePostID = nil }
                }
            }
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
        listRevision &+= 1
        defer {
            if session == generation {
                updateTimeline(feed) { $0.loadingGaps.remove(entryID) }
                listRevision &+= 1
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

    private func safeActiveTrimCap(for column: ReaderLane, entries: [ReaderEntry], aggressive: Bool) -> Int? {
        guard !scrolling.contains(column) else { return nil }
        let inactiveCap = aggressive ? 150 : 400
        if lane != column { return inactiveCap }
        let limit = aggressive ? 450 : 1200
        guard entries.count > limit else { return nil }
        if let pos = positions[column],
           let currentIndex = entries.firstIndex(where: { $0.id == pos.id }),
           currentIndex >= limit - 40 {
            return nil
        }
        return limit
    }

    private func trimMemoryCaches(aggressive: Bool = false) {
        if aggressive {
            filteredCache.removeAll()
        }
        let trimFollowing = safeActiveTrimCap(for: .following, entries: timeline.entries, aggressive: aggressive)
        let trimRecommended = safeActiveTrimCap(for: .recommended, entries: recommendedTimeline.entries, aggressive: aggressive)
        timeline.pruneMemory(capEntries: trimFollowing)
        recommendedTimeline.pruneMemory(capEntries: trimRecommended)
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

    func showFeedback(_ message: String, isError: Bool = false, fallbackURL: URL? = nil) {
        feedbackClearTask?.cancel()
        actionFeedback = ReaderActionFeedback(message: message, isError: isError, fallbackURL: fallbackURL)
        let delayMs = isError ? (fallbackURL != nil ? 4500 : 3200) : 2000
        feedbackClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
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
            showFeedback(msg, isError: true, fallbackURL: post.permalink)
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
            showFeedback(msg, isError: true, fallbackURL: post.permalink)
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
            showFeedback(msg, isError: true, fallbackURL: post.permalink)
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
            showFeedback(msg, isError: true, fallbackURL: post.permalink)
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
            showFeedback(msg, isError: true, fallbackURL: post.permalink)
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
            showFeedback(msg, isError: true, fallbackURL: ReaderWebFallback.url(forHandle: handle))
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
        guard !autoTranslatedToday.contains(post.id) else { return }
        if let consume = onAutoTranslateConsume {
            guard consume() else { return }
            autoTranslatedToday.insert(post.id)
        } else {
            guard autoTranslatedToday.count < max(1, autoTranslateConfig.dailyQuota) else { return }
            guard autoTranslatedToday.insert(post.id).inserted else { return }
        }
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
