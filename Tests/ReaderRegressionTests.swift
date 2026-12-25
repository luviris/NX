import Foundation

@MainActor
enum ReaderRegressionTests {
    static func run() async throws {
        let source = ReaderSamples(delay: 0)
        let store = ReaderStore(source: source, account: "A")
        store.choose(.following)
        await store.start()
        let first = store.timeline.entries
        precondition(first.count == 8 && first.first?.postID == "24")
        let handles = store.suggestedAuthors.map(\.handle)
        precondition(handles.first == "yizhou" && Set(handles).count == handles.count && handles.count <= 6)
        await store.start()
        await source.simulateNextPageFailure()
        await store.more()
        precondition(store.timeline.failure == .sample && store.timeline.entries == first)
        await store.more()
        precondition(store.timeline.failure == .sample && store.timeline.next == "16")
        await store.retry()
        precondition(store.timeline.entries.count == 16 && store.timeline.next == "8")
        await store.refresh()
        precondition(store.timeline.entries[1].id == first[0].id && store.timeline.next == "8")
        precondition(store.timeline.newCount == 1)
        store.clearNewCount()
        await store.more()
        await store.more()
        while store.timeline.next != nil && store.timeline.failure == nil {
            await store.more()
        }
        let ids = store.timeline.entries.map(\.id)
        precondition(ids == Array(source.order.dropFirst(2)) && store.timeline.next == nil)
        precondition(Set(ids).count == 1025)
        await store.refresh()
        await store.refresh()
        await store.refresh()
        precondition(store.timeline.entries.count == 1027 && store.timeline.newCount == 2)
        precondition(store.entries(in: .media).count > 200 && store.search("手记").count == 1000)
        let authorResults = store.search("@YIZHOU")
        precondition(!authorResults.isEmpty && authorResults.allSatisfy { $0.author.handle == "yizhou" })
        precondition(store.notifications.contains { $0.id == "24-0" })
        let quoteID = store.timeline.posts["20"]!.quotedID!
        precondition(store.timeline.posts[quoteID]?.media.first?.artwork == "lake0")
        precondition(store.timeline.posts["21"]?.media.first?.movie == "crossing")
        let media = store.timeline.posts.values.flatMap(\.media)
        let samplePath = "Sources/App/NativeReader/Samples/"
        for item in media {
            precondition(FileManager.default.fileExists(atPath: samplePath + item.artwork + ".jpg"))
            if let movie = item.movie {
                precondition(FileManager.default.fileExists(atPath: samplePath + movie + ".mp4"))
            }
        }
        await store.loadThread("24")
        precondition(store.threads["24"]?.replies.count == 3)
        await store.loadThread("24-0")
        precondition(store.threads["24-0"]?.ancestors.first?.id == "24")
        await store.loadThread("24-1-0")
        precondition(store.threads["24-1-0"]?.ancestors.map(\.id) == ["24", "24-1"])
        await store.loadThread("missing")
        precondition(store.threadErrors["missing"] == .unavailable && store.threads["24"] != nil)
        store.toggleSaved("24")
        precondition(store.saved == ["24"])
        store.select(account: "B")
        precondition(store.timeline.entries.isEmpty && store.saved.isEmpty &&
                     store.threads.isEmpty && store.threadErrors.isEmpty)
        precondition(store.suggestedAuthors.isEmpty)
        try validatePages(post: try await source.thread(account: "A", postID: "24").post)
        await recoverFromInvalidCursor()
        try await persistence()
        await lateResponses()
        await concurrentSearches()
        searchHistory()
        movieProgress()
        try await liveProgressIdentity()
        try await interruptedIdentity()
        try await resumeFollowing()
        try await deepReading()
        await automaticTimeline()
        await offlineTimeline()
        await interruptedTimeline()
        await refreshLiveDetails()
        try classifyRefresh()
        orderConversation()
        richTextParsing()
        await threadPaginationAndFilters()
        await nativeTranslationLifecycle()
        await mediaSaveHelpersAndIsolation()
        await contentFilterAndNativeURLRouting()
        try await requestPolicyStoreBackoffAndFreshness()
        try await nativeHomeSnapshotCaptureAndBanner()
        try await refreshGapDetectionAvoidsFalsePositives()
        try await crashHardeningAndMemoryBounds()
        temporaryWebFallbackRoutingAndPolicy()
        try await ReaderResponseTests.run()
        try await ReaderXWebTests.run()
        try await ReaderWriteTests.run()
        print("NX native reader regressions passed")
    }

    private static func movieProgress() {
        let progress = ReaderProgress()
        var records = [ReaderProgress.Mark]()
        progress.attach([]) { records = $0 }
        let a = URL(string: "https://example.test/a.mp4?variant=one")!
        let b = URL(string: "https://example.test/a.mp4?variant=two")!
        precondition(progress.movieTime(a, duration: 60) == 0)
        progress.rememberMovie(a, seconds: 19.25, duration: 60)
        progress.rememberMovie(a, seconds: .nan, duration: 60)
        progress.rememberMovie(a, seconds: 10, duration: .infinity)
        precondition(progress.movieTime(b, duration: 60) == 19.25 && records.count == 1)
        precondition(!records[0].key.contains("example.test") && !records[0].key.contains("variant"))
        precondition(progress.movieTime(a, duration: 18) == 0)
        progress.rememberMovie(b, seconds: 59, duration: 60)
        precondition(progress.movieTime(a, duration: 60) == 0 && records.isEmpty)
        let other = URL(string: "https://example.test/b.mp4")!
        var media = ReaderPost.Media(artwork: "", description: "", mediaID: "12345", variants: [
            .init(url: other, bitrate: 800000, adaptive: false), .init(url: b, bitrate: 200000, adaptive: false)
        ])
        progress.rememberMovie(a, seconds: 12, duration: 60)
        precondition(progress.movieTime(other, duration: 60, media: media) == 12 && records.count == 1)
        precondition(progress.movieTime(b, duration: 60) == 0)
        progress.rememberMovie(other, seconds: 25, duration: 60, media: media)
        media.variants.removeFirst()
        precondition(progress.movieTime(b, duration: 60, media: media) == 25)
        var unrelated = media
        unrelated.mediaID = "54321"
        precondition(progress.movieTime(b, duration: 60, media: unrelated) == 0)
        progress.rememberMovie(b, seconds: 57, duration: 60, media: media)
        precondition(progress.movieTime(other, duration: 60, media: media) == 0 && records.isEmpty)
        for n in 1...70 {
            progress.rememberMovie(URL(fileURLWithPath: "/clip-\(n).mp4"), seconds: 3, duration: 6)
        }
        precondition(records.count == 64)
        progress.detach()
        progress.rememberMovie(a, seconds: 2, duration: 60)
        precondition(records.count == 64 && records[0].offset == 3)
    }

    private static func liveProgressIdentity() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let fixture = IdentityFeed(viewer: "42")
        let db = try ReaderDatabase(url: path)
        let movie = URL(string: "https://example.test/clip.mp4")!
        let store = ReaderStore(source: fixture, account: "x-web", database: db)
        await store.start()
        store.remember(ReaderPosition(id: "1", y: 22), in: .following)
        store.progress.rememberMovie(movie, seconds: 8, duration: 30)
        store.toggleSaved("1")
        store.choose(.recommended)
        let stars: [String]? = try db.read(.bookmarks, account: "42")
        let lane: ReaderLane? = try db.read(.lane, account: "42")
        precondition(stars == nil && lane == nil)
        let reopened = ReaderStore(source: fixture, account: "x-web", database: db)
        await reopened.start()
        precondition(reopened.position(in: .following)?.y == 22)
        precondition(reopened.progress.movieTime(movie, duration: 30) == 8)
        let other = ReaderStore(source: IdentityFeed(viewer: "43"), account: "x-web", database: db)
        await other.start()
        precondition(other.position(in: .following) == nil)
        precondition(other.progress.movieTime(movie, duration: 30) == 0)
        other.remember(ReaderPosition(id: "1", y: 17), in: .following)
        other.progress.rememberMovie(movie, seconds: 5, duration: 30)
        let oldProgress = reopened.progress
        try reopened.resetProgress()
        oldProgress.rememberMovie(movie, seconds: 11, duration: 30)
        reopened.remember(ReaderPosition(id: "1", y: 50), in: .following)
        let reset = ReaderStore(source: fixture, account: "x-web", database: db)
        await reset.start()
        precondition(reset.position(in: .following) == nil && reset.progress.movieTime(movie, duration: 30) == 0)
        let untouched = ReaderStore(source: IdentityFeed(viewer: "43"), account: "x-web", database: db)
        await untouched.start()
        precondition(untouched.position(in: .following)?.y == 17 && untouched.progress.movieTime(movie, duration: 30) == 5)
        let unknown = ReaderStore(source: IdentityFeed(viewer: "x-web"), account: "x-web", database: db)
        await unknown.start()
        unknown.remember(ReaderPosition(id: "1", y: 3), in: .following)
        unknown.progress.rememberMovie(movie, seconds: 4, duration: 30)
        let position: ReaderPosition? = try db.read(.position, account: "x-web", lane: .following)
        let marks: [ReaderProgress.Mark]? = try db.read(.progress, account: "x-web")
        precondition(position == nil && marks == nil && unknown.position(in: .following)?.y == 3)
    }

    private static func interruptedIdentity() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let db = try ReaderDatabase(url: path)
        let feed = IdentityFeed(viewer: "42")
        let store = ReaderStore(source: feed, account: "A", database: db)
        await feed.holdNextIdentity()
        let first = Task { await store.start() }
        await feed.waitForPause()
        precondition(store.timeline.pending == .initial)
        store.select(account: "B")
        await feed.changeViewer("43")
        await store.start()
        store.remember(ReaderPosition(id: "1", y: 24), in: .following)
        await feed.release()
        await first.value
        let a: ReaderPosition? = try db.read(.position, account: "42", lane: .following)
        let b: ReaderPosition? = try db.read(.position, account: "43", lane: .following)
        precondition(a == nil && b?.y == 24 && store.position(in: .following) == b)
        let old = store.progress
        store.select(account: "A")
        await feed.changeViewer("42")
        await store.start()
        old.rememberMovie(URL(fileURLWithPath: "/a.mp4"), seconds: 2, duration: 10)
        let marks: [ReaderProgress.Mark]? = try db.read(.progress, account: "43")
        precondition(marks == nil && store.position(in: .following) == nil)
    }

    private static func resumeFollowing() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let db = try ReaderDatabase(url: path)
        let feed = IdentityFeed(viewer: "42", pages: ReaderSamples(delay: 0))
        for (id, pages) in [("24", 0), ("16", 1), ("8", 2), ("removed", 2)] {
            let target = ReaderPosition(id: id, y: 7)
            try db.write(target, key: .position, account: "42", lane: .following)
            let store = ReaderStore(source: feed, account: "x-web", database: db)
            store.choose(.following)
            await store.start()
            precondition(store.timeline.olderPageCount == pages && store.position(in: .following) == target)
            precondition(store.timeline.entries.contains { $0.id == id } == (id != "removed"))
            precondition(store.timeline.failure == nil && store.timeline.pending == nil)
        }
        // A manual scroll during the first continuation must prevent the next automatic one.
        try db.write(ReaderPosition(id: "8", y: 12), key: .position, account: "42", lane: .following)
        await feed.holdNextContinuation()
        let store = ReaderStore(source: feed, account: "x-web", database: db)
        store.choose(.following)
        let loading = Task { await store.start() }
        await feed.waitForPause()
        let manual = ReaderPosition(id: "22", y: 6)
        store.remember(manual, in: .following)
        await feed.release()
        await loading.value
        precondition(store.timeline.olderPageCount == 1 && store.position(in: .following) == manual)
    }

    private static func deepReading() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let db = try ReaderDatabase(url: path)
        let samples = ReaderSamples(delay: 0)
        let feed = IdentityFeed(viewer: "42", pages: samples)
        let legacy = try JSONDecoder().decode(ReaderPosition.self, from: Data(#"{"id":"8","y":12}"#.utf8))
        precondition(legacy.page == nil && legacy.searchLimit(in: .following) == 2)
        let deep = ReaderPosition(id: samples.order[132], y: 13, page: 5)
        try db.write(deep, key: .position, account: "42", lane: .following)
        let store = ReaderStore(source: feed, account: "A", database: db)
        store.choose(.following)
        await samples.simulateNextPageFailure()
        await store.start()
        precondition(store.timeline.failure == .sample && store.timeline.entries.count == 8)
        await store.retry()
        let loaded = store.timeline
        precondition(loaded.olderPageCount == 5 && loaded.entries[129].id == deep.id)
        precondition(loaded.depth(at: 129) == 5 && loaded.depth(at: 7) == 0 && loaded.depth(at: 8) == 1)
        precondition(!loaded.shouldPrefetch(visibleRow: loaded.entries.count - 11))
        precondition(loaded.shouldPrefetch(visibleRow: loaded.entries.count - 10))
        await store.refresh()
        precondition(store.timeline.depth(at: 8) == 0 && store.timeline.depth(at: 9) == 1)
        precondition(store.timeline.depth(at: 130) == 5 && store.timeline.entries[130].id == deep.id)
        let missing = ReaderPosition(id: "999", y: 3, page: Int.max, postID: "121")
        try db.write(missing, key: .position, account: "42", lane: .following)
        try db.write(missing, key: .position, account: "42", lane: .recommended)
        let bounded = ReaderStore(source: feed, account: "A", database: db)
        bounded.choose(.following)
        await bounded.start()
        precondition(bounded.timeline.olderPageCount == 6 && bounded.timeline.resumePostID == "121")
        bounded.choose(.recommended)
        await bounded.start(.recommended)
        precondition(bounded.recommendedTimeline.olderPageCount == 2 && bounded.recommendedTimeline.resumePostID == "121")
        bounded.dismissResume(in: .recommended)
        let cleared: ReaderPosition? = try db.read(.position, account: "42", lane: .recommended)
        precondition(cleared == nil && bounded.recommendedTimeline.resumePostID == nil)
        precondition(bounded.position(in: .following) == missing && bounded.timeline.resumePostID == "121")
        bounded.select(account: "B")
        precondition(bounded.timeline.resumePostID == nil && bounded.recommendedTimeline.resumePostID == nil)
        let rec = ReaderPosition(id: "16", y: 12, page: 1, postID: "16")
        try db.write(rec, key: .position, account: "42", lane: .recommended)
        let reopened = ReaderStore(source: feed, account: "A", database: db)
        reopened.choose(.recommended)
        await reopened.start(.recommended)
        precondition(reopened.recommendedTimeline.olderPageCount == 1 && reopened.position(in: .recommended) == rec)
        precondition(reopened.recommendedTimeline.entries.contains { $0.id == rec.id })
        precondition(reopened.recommendedTimeline.resumePostID == nil)
        let missingRec = ReaderPosition(id: "16", y: 12, page: 0, postID: "16")
        try db.write(missingRec, key: .position, account: "42", lane: .recommended)
        let later = ReaderStore(source: feed, account: "A", database: db)
        later.choose(.recommended)
        await later.start(.recommended)
        precondition(later.recommendedTimeline.resumePostID == "16")
        await later.more(.recommended)
        precondition(later.recommendedTimeline.resumePostID == nil)
        let manual = ReaderStore(source: feed, account: "A", database: db)
        manual.choose(.recommended)
        await manual.start(.recommended)
        manual.remember(ReaderPosition(id: "20", y: 2), in: .recommended)
        precondition(manual.recommendedTimeline.resumePostID == nil)
        let switched = ReaderStore(source: feed, account: "A", database: db)
        switched.choose(.following)
        await feed.holdNextContinuation()
        let loading = Task { await switched.start() }
        await feed.waitForPause()
        switched.choose(.recommended)
        await feed.release()
        await loading.value
        precondition(switched.timeline.olderPageCount == 1 && !switched.recommendedTimeline.hasLoaded)
    }

    private actor IdentityFeed: ReaderSource, ReaderViewer {
        var viewer: String
        private let pages: ReaderSamples?
        private var pauseIdentity = false
        private var pauseContinuation = false
        private var held: CheckedContinuation<Void, Never>?
        init(viewer: String, pages: ReaderSamples? = nil) {
            self.viewer = viewer
            self.pages = pages
        }
        func holdNextIdentity() { pauseIdentity = true }
        func holdNextContinuation() { pauseContinuation = true }
        func changeViewer(_ id: String) { viewer = id }
        func waitForPause() async {
            let deadline = ContinuousClock.now + .seconds(2)
            while held == nil {
                precondition(ContinuousClock.now < deadline)
                await Task.yield()
            }
        }
        func release() {
            held?.resume()
            held = nil
        }
        func viewerID() async throws -> String {
            let id = viewer
            if pauseIdentity {
                pauseIdentity = false
                await withCheckedContinuation { held = $0 }
            }
            return id
        }
        func following(account: String, request: ReaderRequest) async throws -> ReaderPage {
            if case .older = request, pauseContinuation {
                pauseContinuation = false
                await withCheckedContinuation { held = $0 }
            }
            if let pages { return try await pages.following(account: account, request: request) }
            let post = ReaderPost(id: "1", author: .init(name: "测试", handle: "test"),
                                  publishedAt: Date(), text: "身份隔离")
            return ReaderPage(entries: [ReaderEntry(id: "1", postID: "1")], posts: [post], next: nil)
        }
        func thread(account: String, postID: String) async throws -> ReaderThread {
            throw ReaderFailure.unavailable
        }
    }

    private static func persistence() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = ReaderSamples(delay: 0)
        let text = #"[{"id":"24","name":"测试","handle":"test","text":"入口验证","publishedAt":"2026-12-10T09:30:00Z"}]"#
        let records = try ReaderImport.decode(Data(text.utf8))
        let example = try await ReaderImport.read(URL(fileURLWithPath: "Tests/reader-example.json"))
        precondition(example.count == 2 && example[0].post.author.handle == "beacon")
        let position = ReaderPosition(id: "walk-250", y: 29.75)
        do {
            let store = ReaderStore(source: source, account: "A", database: try ReaderDatabase(url: url))
            await store.start()
            await store.refresh()
            for _ in 0..<9 { await store.more() }
            store.remember(position, in: .following)
            store.remember(ReaderPosition(id: "22", y: 43), in: .media)
            store.toggleSaved("24-1-0")
            try store.addImports(records)
            store.toggleSaved("file:24")
            store.choose(.media)
            store.select(account: "B")
            precondition(store.saved.isEmpty && store.imported.isEmpty && store.position(in: .following) == nil)
            precondition(store.timeline.entries.isEmpty && store.lane == .recommended)
        }
        let db = try ReaderDatabase(url: url)
        let store = ReaderStore(source: source, account: "A", database: db)
        precondition(store.lane == .media && store.saved == ["file:24", "24-1-0"])
        precondition(store.position(in: .media)?.id == "22" && store.position(in: .following) == position)
        precondition(store.timeline.entries.first?.id == "25" && store.timeline.entries.last?.id == "walk-280")
        await store.more()
        precondition(store.timeline.entries.last?.id == "walk-320")
        precondition(store.post("24")?.author.handle == "yizhou" && store.search("入口验证").count == 1)
        await store.loadThread("file:24")
        precondition(store.threads["file:24"]?.post.author.handle == "test")
        do { try store.addImports(records); preconditionFailure() } catch ReaderImport.Failure.duplicate {}
        do { _ = try ReaderImport.decode(Data("[]".utf8)); preconditionFailure() } catch ReaderImport.Failure.format {}
        do { _ = try ReaderImport.decode(Data(count: 2_097_153)); preconditionFailure() } catch ReaderImport.Failure.size {}
        try store.resetProgress()
        store.remember(position, in: .media)
        let reset = ReaderStore(source: source, account: "A", database: db)
        precondition(reset.saved == store.saved && reset.imported.count == 1 && reset.timeline.entries.isEmpty)
        precondition(reset.lane == .recommended && reset.position(in: .media) == nil)
        precondition(Array(ReaderLane.allCases.prefix(2)) == [.recommended, .following])
        try reset.clearImports()
        let cleared = ReaderStore(source: source, account: "A", database: db)
        precondition(cleared.storageMessage == nil && cleared.saved == ["24-1-0"] && cleared.imported.isEmpty)
        try cleared.addImports(example.reversed())
        precondition(cleared.lane == .imported && cleared.entries(in: .imported).first?.id == "file:lighthouse-2")
        let reopened = ReaderStore(source: source, account: "A", database: db)
        precondition(reopened.search("五座小岛").count == 1 && reopened.lane == .imported)
    }

    private actor ChangingSource: ReaderBrowseSource {
        var count = 0
        var fail = false
        var loads = 0
        func update(_ count: Int, fail: Bool = false) { self.count = count; self.fail = fail }
        private func post(_ id: String) -> ReaderPost {
            ReaderPost(id: id, author: .init(name: "Test", handle: "test"),
                       publishedAt: Date(timeIntervalSince1970: 0), text: id, replyCount: count)
        }
        func following(account: String, request: ReaderRequest) async throws -> ReaderPage {
            ReaderPage(entries: [.init(id: "1", postID: "1")], posts: [post("1")], next: nil)
        }
        func thread(account: String, postID: String) async throws -> ReaderThread {
            loads += 1
            if fail { throw ReaderFailure.offline }
            return ReaderThread(post: post(postID), replies: (0..<count).map { post("r\($0)") })
        }
        func browse(_ section: ReaderSection, cursor: String?) async throws -> ReaderSectionPage {
            if fail { throw ReaderFailure.limited }
            return ReaderSectionPage(posts: cursor == nil ? [post("1")] : [post("1"), post("2")],
                                     next: cursor == nil ? "next" : nil)
        }
    }

    private static func refreshLiveDetails() async {
        let source = ChangingSource()
        let store = ReaderStore(source: source, account: "A")
        store.choose(.following)
        await store.start()
        await store.loadThread("1")
        precondition(store.threads["1"]?.replies.isEmpty == true)
        await source.update(1)
        await store.refresh()
        precondition(store.timeline.newCount == 0 && store.timeline.refreshedAt != nil)
        precondition(store.post("1")?.replyCount == 1)
        await store.loadThread("1")
        precondition(store.threads["1"]?.replies.map(\.id) == ["r0"])
        let calls = await source.loads
        precondition(calls == 2)
        await store.browse(.bookmarks)
        await store.browse(.bookmarks, more: true)
        precondition(store.sections[.bookmarks]?.ids == ["1", "2"] && store.saved.isEmpty)
        await source.update(2, fail: true)
        await store.loadThread("1")
        precondition(store.threadErrors["1"] == .offline && store.threads["1"]?.replies.count == 1)
        await store.browse(.bookmarks)
        precondition(store.sections[.bookmarks]?.ids == ["1", "2"] && store.sections[.bookmarks]?.failure == .limited)
        await source.update(2)
        store.toggleSaved("1")
        await store.refreshSaved()
        precondition(store.threadErrors.isEmpty && store.threads["1"]?.replies.count == 2)
        await store.browse(.bookmarks)
        precondition(store.sections[.bookmarks]?.ids == ["1"] && store.sections[.bookmarks]?.failure == nil)
        store.select(account: "B")
        precondition(store.sections.isEmpty && store.post("1") == nil && store.threads.isEmpty)

        let slow = SlowSource()
        let timed = ReaderStore(source: slow, account: "slow", pageTimeout: .milliseconds(100))
        await timed.loadThread("24")
        precondition(timed.threadErrors["24"] == .networkTimeout && timed.loadingThreads.isEmpty)
        await timed.browse(.media)
        precondition(timed.sections[.media]?.failure == .networkTimeout && timed.sections[.media]?.loading == false)
        await slow.resume()
        precondition(timed.threads.isEmpty && timed.sections[.media]?.ids.isEmpty == true)
    }

    private static func recoverFromInvalidCursor() async {
        let store = ReaderStore(source: BrokenCursorSource(), account: "samples")
        await store.start()
        let first = store.timeline.entries
        await store.more()
        precondition(store.timeline.failure == .invalidCursor && store.timeline.entries == first)
        await store.retry()
        precondition(store.timeline.failure == nil && store.timeline.entries == first)
        await store.more()
        precondition(store.timeline.entries.count == 16 && store.timeline.next == "8")
    }

    private actor BrokenCursorSource: ReaderSource {
        let samples = ReaderSamples(delay: 0)
        var loads = 0

        func following(account: String, request: ReaderRequest) async throws -> ReaderPage {
            if request == .initial { loads += 1 }
            if case .older(let cursor) = request, loads == 1 {
                return ReaderPage(entries: [], posts: [], next: cursor)
            }
            return try await samples.following(account: account, request: request)
        }

        func thread(account: String, postID: String) async throws -> ReaderThread {
            try await samples.thread(account: account, postID: postID)
        }
    }

    private static func classifyRefresh() throws {
        let base = Date(timeIntervalSince1970: 100)
        func item(_ id: String, _ offset: Double, parent: String? = nil) -> ReaderPost {
            ReaderPost(id: id, author: .init(name: "A", handle: "a"), publishedAt: base.addingTimeInterval(offset),
                       text: id, replyToID: parent)
        }
        let root = item("1", -10), fresh = item("2", 1, parent: "1")
        var feed = ReaderTimeline()
        try feed.apply(.init(entries: [.init(id: "1", postID: "1")], posts: [root], next: "A"),
                       request: .initial, now: base)
        let page = ReaderPage(entries: [.init(id: "2", postID: "2"), .init(id: "2", postID: "2"),
                                        .init(id: "3", postID: "3"), .init(id: "4", postID: "1", sharedBy: "B")],
                              posts: [root, fresh, item("3", -20)], next: nil)
        try feed.apply(page, request: .newer(than: "1", cursor: nil), now: base.addingTimeInterval(3))
        precondition(feed.lastRefresh?.published == 1 && feed.lastRefresh?.reposts == 1)
        precondition(feed.newCount == 3 && feed.entries.map(\.id) == ["2", "3", "4", "1"])
        try feed.apply(page, request: .newer(than: "2", cursor: nil), now: base.addingTimeInterval(4))
        precondition(feed.lastRefresh?.added == 0 && feed.newCount == 3 && feed.next == "A")
        let before = ReaderThread(post: root, checkedAt: base)
        var after = ReaderThread(post: root, replies: [fresh, root, fresh, item("3", -2), item("4", 2, parent: "2")])
        after.compare(with: before, now: base.addingTimeInterval(4))
        precondition(after.replies.count == 3 && after.newlyVisibleReplies == 3 && after.freshReplies == 1)
    }

    private static func orderConversation() {
        func item(_ id: String, parent: String? = nil) -> ReaderPost {
            ReaderPost(id: id, author: .init(name: id, handle: "user" + id), publishedAt: Date(),
                       text: id, replyToID: parent)
        }
        let root = item("1"), first = item("a", parent: "1"), before = item("0")
        var thread = ReaderThread(post: root, ancestors: [before, root, before],
            replies: [item("aa", parent: "a"), item("b", parent: "1"), first,
                      item("ab", parent: "a"), item("aaa", parent: "aa"), first, root, before,
                      item("orphan", parent: "gone"), item("self", parent: "self"),
                      item("loop1", parent: "loop2"), item("loop2", parent: "loop1")])
        thread.compare(with: nil)
        let rows = thread.replyRows
        precondition(thread.ancestors.map(\.id) == ["0"])
        precondition(rows.map(\.id) == ["b", "a", "aa", "aaa", "ab", "orphan", "self", "loop1", "loop2"])
        precondition(rows.map(\.depth) == [0, 0, 1, 2, 1, 0, 0, 0, 1])
        precondition(rows[3].parentHandle == "useraa" && rows[5].parentHandle == nil)
        let chain = (2...2001).map { item(String($0), parent: String($0 - 1)) }
        let deep = ReaderThread(post: root, replies: chain.reversed()).replyRows
        precondition(deep.count == 2000 && deep.last?.depth == 1999)
    }

    private static func validatePages(post: ReaderPost) throws {
        let entry = ReaderEntry(id: "1", postID: post.id)
        let shared = ReaderEntry(id: "2", postID: post.id, sharedBy: "Guest")
        var feed = ReaderTimeline()
        try feed.apply(ReaderPage(entries: [], posts: [], next: nil), request: .initial)
        precondition(feed.hasLoaded && feed.entries.isEmpty)
        try feed.apply(ReaderPage(entries: [entry,entry,shared], posts: [post], next: "a"), request: .initial)
        precondition(feed.entries == [entry,shared] && feed.posts.count == 1)
        let tail = ReaderEntry(id: "3", postID: post.id)
        try feed.apply(ReaderPage(entries: [tail], posts: [], next: "b"), request: .older(cursor: "a"))
        for cursor in ["a", "b", "c", ""] {
            do {
                try feed.apply(ReaderPage(entries: [cursor == "c" ? entry : ReaderEntry(id: "4", postID: post.id)],
                                          posts: [], next: cursor), request: .older(cursor: "b"))
                preconditionFailure("cursor loop or duplicate page accepted")
            } catch ReaderFailure.invalidCursor {}
        }
        do {
            try feed.apply(ReaderPage(entries: [ReaderEntry(id: "4", postID: "missing")], posts: [], next: nil),
                           request: .older(cursor: "b"))
            preconditionFailure("missing reference accepted")
        } catch ReaderFailure.malformed {}
        precondition(feed.entries == [entry,shared,tail] && feed.next == "b")
        try feed.apply(ReaderPage(entries: [entry], posts: [post], next: "a"), request: .initial)
        try feed.apply(ReaderPage(entries: [tail], posts: [], next: nil), request: .older(cursor: "a"))
        precondition(feed.entries == [entry,tail] && feed.next == nil)
        precondition(ReaderFailure(URLError(.notConnectedToInternet)) == .offline)
    }

    private static func offlineTimeline() async {
        let source = PausedFeed(pauseFirst: false)
        let store = ReaderStore(source: source, account: "A")
        store.choose(.following)
        await store.start()
        let anchor = ReaderPosition(id: "24", y: 14)
        store.remember(anchor, in: .following)
        for refresh in [true, false] {
            let before = store.timeline
            await source.pauseNext()
            let pending = Task {
                if refresh { await store.refresh() } else { await store.more() }
            }
            await source.waitForPage()
            await source.interrupt(URLError(refresh ? .notConnectedToInternet : .networkConnectionLost))
            await pending.value
            precondition(store.timeline.failure == .offline && store.timeline.entries == before.entries)
            precondition(store.timeline.next == before.next && store.timeline.olderPageCount == 0)
            precondition(store.position(in: .following) == anchor)
            await store.retry()
            precondition(store.timeline.failure == nil && store.timeline.failedRequest == nil)
            precondition(store.timeline.olderPageCount == (refresh ? 0 : 1))
            precondition(store.timeline.entries.count == (refresh ? 9 : 17))
        }
        await store.more()
        let ids = store.timeline.entries.map(\.id)
        precondition(store.timeline.olderPageCount == 2 && Set(ids).count == ids.count && ids.count == 25)
    }

    private static func automaticTimeline() async {
        let source = PausedFeed(pauseFirst: false)
        let store = ReaderStore(source: source, account: "A")
        store.choose(.following)
        await store.start()
        let revision = store.listRevision
        let start = store.timeline.checkedAt!
        let future = start.addingTimeInterval(300)
        await store.checkTimeline(.following, on: .visible, now: start.addingTimeInterval(59))
        await store.checkTimeline(.following, on: .interval, now: start.addingTimeInterval(179))
        store.setScrolling(true, in: .following)
        await store.checkTimeline(.following, on: .visible, now: future)
        store.setScrolling(false, in: .following)
        store.choose(.recommended)
        await store.checkTimeline(.following, on: .interval, now: future)
        precondition(store.listRevision == revision && store.timeline.lastRefresh == nil)
        await store.start(.recommended)
        await store.checkTimeline(.recommended, on: .visible, now: future)
        precondition(store.recommendedTimeline.newCount == 1 && store.timeline.newCount == 0)
        store.choose(.following)
        await store.checkTimeline(.following, on: .interval, now: start.addingTimeInterval(180))
        precondition(store.timeline.newCount == 1 && store.timeline.next == "16")
        let anchor = ReaderPosition(id: "22", y: 3)
        store.remember(anchor, in: .following)
        await source.pauseNext()
        let load = Task { await store.more() }
        await source.waitForPage()
        await store.checkTimeline(.following, on: .visible, now: future)
        precondition(store.timeline.pending == .older(cursor: "16") && !store.timeline.shouldPrefetch(visibleRow: 8))
        await source.interrupt(URLError(.networkConnectionLost))
        await load.value
        precondition(store.timeline.failure == .offline && store.timeline.entries.count == 9)
        await store.checkTimeline(.following, on: .interval)
        precondition(store.timeline.failure == .offline && !store.timeline.shouldPrefetch(visibleRow: 8))
        await store.checkTimeline(.following, on: .visible)
        precondition(store.timeline.failure == nil && store.timeline.entries.count == 17)
        precondition(store.timeline.newCount == 1 && store.position(in: .following) == anchor)

        for failure in [ReaderFailure.offline, .networkTimeout, .timedOut, .limited, .forbidden,
                        .invalidCursor, .malformed, .unavailable, .cancelled] {
            let input = PausedFeed()
            let reader = ReaderStore(source: input, account: "A")
            reader.choose(.following)
            let initial = Task { await reader.start() }
            await input.waitForPage()
            await input.interrupt(failure)
            await initial.value
            await reader.checkTimeline(.following, on: .interval, now: future)
            if [.offline, .networkTimeout, .timedOut].contains(failure) {
                precondition(reader.timeline.hasLoaded && reader.timeline.failure == nil)
            } else {
                await reader.checkTimeline(.following, on: .visible, now: future)
                precondition(!reader.timeline.hasLoaded && reader.timeline.failure == failure)
            }
        }
        await source.pauseNext()
        let refresh = Task { await store.checkTimeline(.following, on: .visible, now: future) }
        await source.waitForPage()
        await source.interrupt(ReaderFailure.offline)
        await refresh.value
        await source.pauseNext()
        let retry = Task { await store.checkTimeline(.following, on: .visible, now: future) }
        await source.waitForPage()
        await source.interrupt(ReaderFailure.networkTimeout)
        await retry.value
        await store.checkTimeline(.following, on: .interval, now: future.addingTimeInterval(300))
        await store.checkTimeline(.following, on: .visible, now: future.addingTimeInterval(59))
        precondition(store.timeline.failure == .networkTimeout && store.timeline.newCount == 1)
        await store.checkTimeline(.following, on: .visible, now: future.addingTimeInterval(60))
        precondition(store.timeline.failure == nil && store.timeline.newCount == 2)

        await source.pauseNext()
        let hidden = Task { await store.checkTimeline(.following, on: .visible, now: future) }
        await source.waitForPage()
        hidden.cancel()
        await hidden.value
        await source.release()
        precondition(store.timeline.failure == nil && store.timeline.pending == nil && store.timeline.newCount == 2)
        await source.pauseNext()
        let stale = Task { await store.checkTimeline(.following, on: .interval, now: future) }
        await source.waitForPage()
        store.select(account: "B")
        await store.start()
        await source.release()
        await stale.value
        precondition(store.timeline.entries.count == 8 && store.timeline.newCount == 0 && store.timeline.failure == nil)
        let local = ReaderStore(source: ReaderSamples(delay: 0), account: "offline")
        await local.start()
        await local.checkTimeline(.following, on: .visible, now: future)
        precondition(local.timeline.lastRefresh == nil && local.timeline.entries.count == 8)
    }

    private static func interruptedTimeline() async {
        precondition(ReaderFailure(URLError(.timedOut)) == .networkTimeout)
        precondition(ReaderFailure.networkTimeout.message != ReaderFailure.timedOut.message)
        precondition(ReaderFailure(URLError(.cancelled)) == .cancelled)
        enum Interruption: CaseIterable { case source, view, button, timeout }
        for reason in Interruption.allCases {
            let source = PausedFeed()
            let store = ReaderStore(source: source, account: "A",
                                    pageTimeout: reason == .timeout ? .milliseconds(200) : .seconds(3))
            let initial = Task { await store.start() }
            await source.waitForPage()
            switch reason {
            case .source: await source.interrupt()
            case .view: initial.cancel()
            case .button: store.cancelTimeline()
            case .timeout: break // Keep the first request suspended beyond the deadline.
            }
            await initial.value
            precondition(store.timeline.failure == (reason == .timeout ? .timedOut : .cancelled))
            precondition(store.timeline.pending == nil && store.timeline.failedRequest == .initial)
            await store.retry()
            precondition(store.timeline.failure == nil && store.timeline.next == "16")
            let recovered = store.timeline.entries
            precondition(recovered.count == 8)
            await source.release()
            await store.more()
            precondition(store.timeline.entries.starts(with: recovered) && store.timeline.entries.count == 16)
        }
        let source = PausedFeed(pauseFirst: false)
        let store = ReaderStore(source: source, account: "A", pageTimeout: .milliseconds(200))
        await store.start()
        await source.pauseNext()
        let first = store.timeline.entries
        await store.more()
        precondition(store.timeline.failure == .timedOut && store.timeline.failedRequest == .older(cursor: "16"))
        precondition(store.timeline.entries == first && store.timeline.next == "16")
        await store.retry()
        await source.release()
        precondition(store.timeline.failure == nil && store.timeline.entries.count == 16)

        await source.pauseNext()
        let before = store.timeline.entries
        await store.refresh()
        precondition(store.timeline.failure == .timedOut &&
                     store.timeline.failedRequest == .newer(than: "24", cursor: nil))
        precondition(store.timeline.entries == before && store.timeline.next == "8")
        await store.retry()
        await source.release()
        precondition(store.timeline.failure == nil && store.timeline.entries.first?.id == "25")
        precondition(store.timeline.next == "8" && store.timeline.newCount == 1)
    }

    // Ignores task cancellation until released, like a source waiting on a callback.
    private actor PausedFeed: ReaderSource {
        private let samples = ReaderSamples(delay: 0)
        private var pause: Bool
        private var held: CheckedContinuation<ReaderPage, Error>?

        init(pauseFirst: Bool = true) { pause = pauseFirst }
        func pauseNext() { pause = true }
        func waitForPage() async {
            let deadline = ContinuousClock.now + .seconds(2)
            while held == nil {
                precondition(ContinuousClock.now < deadline, "first page was never requested")
                await Task.yield()
            }
        }
        func interrupt(_ error: Error = CancellationError()) {
            held?.resume(throwing: error)
            held = nil
        }
        func release() {
            held?.resume(returning: ReaderPage(entries: [], posts: [], next: nil))
            held = nil
        }
        func following(account: String, request: ReaderRequest) async throws -> ReaderPage {
            if pause {
                pause = false
                // Bound the test itself if the production deadline stops firing.
                let watchdog = Task {
                    try await Task.sleep(for: .seconds(5))
                    preconditionFailure("timeline request never finished")
                }
                defer { watchdog.cancel() }
                return try await withCheckedThrowingContinuation { held = $0 }
            }
            return try await samples.following(account: account, request: request)
        }
        func thread(account: String, postID: String) async throws -> ReaderThread {
            throw ReaderFailure.unavailable
        }
    }

    private static func lateResponses() async {
        let source = SlowSource()
        let store = ReaderStore(source: source, account: "A")
        let pending = Task { await store.start() }
        let detail = Task { await store.loadThread("24") }
        let browse = Task { await store.browse(.notifications) }
        while await !source.started { await Task.yield() }
        await store.start()
        await store.loadThread("24")
        store.select(account: "B")
        store.select(account: "A")
        await source.resume()
        await pending.value
        await detail.value
        await browse.value
        precondition(store.sections.isEmpty && store.post("24") == nil)
        precondition(!store.timeline.hasLoaded && store.threads.isEmpty && store.timeline.pending == nil)
        let count = await source.calls
        precondition(count == 3)
    }

    private static func searchHistory() {
        let store = ReaderStore(source: ReaderSamples(delay: 0), account: "A")
        for query in [" Swift ", "中文", "swift", "\n "] { store.rememberSearch(query) }
        precondition(store.recentSearches == ["swift", "中文"])
        store.removeSearch("swift")
        precondition(store.recentSearches == ["中文"])
        for i in 0..<13 { store.rememberSearch("term\(i)") }
        precondition(store.recentSearches.count == 10 && store.recentSearches.first == "term12")
        store.clearSearches()
        precondition(store.recentSearches.isEmpty)
        store.rememberSearch("@alice")
        store.select(account: "B")
        precondition(store.recentSearches.isEmpty)
    }

    private static func concurrentSearches() async {
        let source = SlowSource()
        let store = ReaderStore(source: source, account: "A")
        let first = ReaderSection.search("first")
        let second = ReaderSection.search("second")
        let delayed = Task { await store.browse(first) }
        while await source.calls == 0 { await Task.yield() }
        await store.browse(first) // Double submit while the original is in flight.
        await store.browse(second)
        precondition(store.sections[second]?.ids == ["23"] && store.sections[first]?.loading == true)
        await source.resume()
        await delayed.value
        let calls = await source.calls
        precondition(calls == 2 && store.sections[first]?.ids == ["24"])
        precondition(store.sections[second]?.ids == ["23"] && store.sections[second]?.failure == nil)
    }

    private actor SlowSource: ReaderBrowseSource {
        var calls = 0
        var started: Bool { waiting.count == 3 }
        func browse(_ section: ReaderSection, cursor: String?) async throws -> ReaderSectionPage {
            calls += 1
            if section == .search("second") {
                return ReaderSectionPage(posts: [ReaderSamples(delay: 0).posts["23"]!])
            }
            await withCheckedContinuation { waiting.append($0) }
            return ReaderSectionPage(posts: [ReaderSamples(delay: 0).posts["24"]!])
        }
        var waiting = [CheckedContinuation<Void, Never>]()
        func resume() {
            for item in waiting { item.resume() }
            waiting.removeAll()
        }

        func following(account: String, request: ReaderRequest) async throws -> ReaderPage {
            calls += 1
            await withCheckedContinuation { waiting.append($0) }
            return try await ReaderSamples(delay: 0).following(account: account, request: request)
        }

        func thread(account: String, postID: String) async throws -> ReaderThread {
            calls += 1
            await withCheckedContinuation { waiting.append($0) }
            return try await ReaderSamples(delay: 0).thread(account: account, postID: postID)
        }
    }

    private static func richTextParsing() {
        let tokens = ReaderRichText.tokenize(
            "你好 @alice_1，看看 #人工智能 和 #SwiftUI，忽略 a@b.com 与 #123，访问 https://example.com/path#frag。"
        )
        precondition(tokens.contains(.mention("alice_1")))
        precondition(tokens.contains(.hashtag("人工智能")))
        precondition(tokens.contains(.hashtag("SwiftUI")))
        precondition(!tokens.contains(.mention("b")))
        precondition(!tokens.contains(.hashtag("123")))
        precondition(!tokens.contains(.hashtag("frag")))
        let expectedURL = URL(string: "https://example.com/path#frag")!
        precondition(tokens.contains(.link(expectedURL, "https://example.com/path#frag")))
        precondition(tokens.last == .text("。"))

        let unsafe = ReaderRichText.tokenize("bad https://user:pass@example.com/x")
        precondition(unsafe.allSatisfy { if case .link = $0 { return false } else { return true } })

        let mentionURL = ReaderRichText.internalURL(mention: "alice_1")!
        precondition(ReaderRichText.destination(for: mentionURL) == .author("alice_1"))
        let tagURL = ReaderRichText.internalURL(hashtag: "人工智能")!
        precondition(ReaderRichText.destination(for: tagURL) == .search("#人工智能"))
        precondition(ReaderRichText.destination(for: expectedURL) == .external(expectedURL))
        precondition(ReaderRichText.destination(for: URL(string: "javascript:alert(1)")!) == nil)
    }

    private actor PagedThreadSource: ReaderSource {
        var mode = 0
        var waiting: CheckedContinuation<ReaderThreadPage, Error>?
        func following(account: String, request: ReaderRequest) async throws -> ReaderPage {
            ReaderPage(entries: [], posts: [], next: nil)
        }
        func thread(account: String, postID: String) async throws -> ReaderThread {
            let now = Date()
            let op = ReaderPost(id: "1", author: .init(name: "Op", handle: "op"), publishedAt: now, text: "root")
            let r1 = ReaderPost(id: "2", author: .init(name: "U1", handle: "u1"), publishedAt: now, text: "r1", replyToID: "1")
            return ReaderThread(post: op, replies: [r1], next: "C1")
        }
        func threadMore(account: String, postID: String, cursor: String) async throws -> ReaderThreadPage {
            if mode == 0 {
                mode = 1
                throw ReaderFailure.offline
            }
            if mode == 1 {
                mode = 2
                let r2 = ReaderPost(id: "3", author: .init(name: "Op", handle: "OP"), publishedAt: Date(), text: "op reply", replyToID: "2")
                let r3 = ReaderPost(id: "4", author: .init(name: "Op", handle: "op"), publishedAt: Date(), text: "op nested", replyToID: "3")
                return ReaderThreadPage(posts: [r2, r3], next: "C2")
            }
            if mode == 2 {
                mode = 3
                let loopPost = ReaderPost(id: "5", author: .init(name: "U2", handle: "u2"), publishedAt: Date(), text: "loop", replyToID: "1")
                return ReaderThreadPage(posts: [loopPost], next: "C1")
            }
            return try await withCheckedThrowingContinuation { waiting = $0 }
        }
        func finishWaiting(_ page: ReaderThreadPage) {
            waiting?.resume(returning: page)
            waiting = nil
        }
        func hasWaiter() -> Bool { waiting != nil }
    }

    private static func threadPaginationAndFilters() async {
        let source = PagedThreadSource()
        let store = ReaderStore(source: source, account: "A")
        await store.loadThread("1")
        precondition(store.threads["1"]?.replies.map(\.id) == ["2"])

        // First loadMore fails offline -> preserves existing replies and cursor.
        await store.loadMoreReplies("1")
        precondition(store.threadMoreErrors["1"] == .offline)
        precondition(store.threads["1"]?.replies.map(\.id) == ["2"] && store.threads["1"]?.next == "C1")

        // Retry succeeds and author filter preserves author-to-author nesting while flattening root author reply.
        await store.loadMoreReplies("1")
        precondition(store.threadMoreErrors["1"] == nil)
        let thread = store.threads["1"]!
        precondition(thread.replies.map(\.id) == ["2", "3", "4"])
        precondition(thread.authorReplyCount == 2)
        let authorOnly = thread.filteredReplyRows(.author)
        precondition(authorOnly.map(\.id) == ["3", "4"])
        precondition(authorOnly[0].depth == 0 && authorOnly[0].parentHandle == "u1")
        precondition(authorOnly[1].depth == 1 && authorOnly[1].parentHandle == "OP")

        // Consumed cursor loop with new posts raises invalidCursor and keeps prior replies intact.
        await store.loadMoreReplies("1")
        precondition(store.threadMoreErrors["1"] == .invalidCursor)
        precondition(store.threads["1"]?.replies.map(\.id) == ["2", "3", "4"])

        // Refresh supersedes an in-flight loadMoreReplies.
        let slowMore = Task { await store.loadMoreReplies("1") }
        while !(await source.hasWaiter()) { await Task.yield() }
        await store.loadThread("1")
        let stale = ReaderPost(id: "99", author: .init(name: "Late", handle: "late"), publishedAt: Date(), text: "stale", replyToID: "1")
        await source.finishWaiting(ReaderThreadPage(posts: [stale], next: nil))
        await slowMore.value
        precondition(store.threads["1"]?.replies.map(\.id) == ["2"])

        store.select(account: "B")
        precondition(store.threads.isEmpty && store.threadMoreErrors.isEmpty && store.loadingMoreThreads.isEmpty)
    }

    private final class MockTranslator: ReaderTranslator, @unchecked Sendable {
        enum Mode { case immediate, gated, failRateLimit }
        var mode: Mode = .gated
        var coolingDown = false
        var calls = 0
        var waiting: CheckedContinuation<ReaderTranslationResult, Error>?

        @MainActor var isCoolingDown: Bool { coolingDown }

        @MainActor
        func translate(text: String) async throws -> ReaderTranslationResult {
            calls += 1
            switch mode {
            case .immediate:
                return ReaderTranslationResult(text: "译:\(text)", provider: "测试翻译")
            case .failRateLimit:
                throw ReaderFailure.limited
            case .gated:
                return try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in
                        waiting = continuation
                    }
                } onCancel: {
                    Task { @MainActor in
                        self.waiting?.resume(throwing: CancellationError())
                        self.waiting = nil
                    }
                }
            }
        }

        @MainActor
        func complete(_ value: String) {
            waiting?.resume(returning: ReaderTranslationResult(text: value, provider: "测试翻译"))
            waiting = nil
        }
    }

    private static func nativeTranslationLifecycle() async {
        let translator = MockTranslator()
        let store = ReaderStore(source: ReaderSamples(delay: 0), account: "A", translator: translator)
        let post = ReaderPost(id: "t1", author: .init(name: "A", handle: "a"), publishedAt: Date(), text: "Hello world")

        // Double tap while loading must only issue one translation request.
        store.toggleTranslation(for: post)
        store.toggleTranslation(for: post)
        while translator.waiting == nil { await Task.yield() }
        precondition(translator.calls == 1 && store.translations["t1"] == .loading)

        translator.complete("你好世界")
        while store.translations["t1"] == .loading { await Task.yield() }
        precondition(store.translations["t1"] == .translated(text: "你好世界", provider: "测试翻译"))

        // Hiding and showing cached translation must not re-bill/re-call translator.
        store.toggleTranslation(for: post)
        precondition(store.hiddenTranslations.contains("t1") && translator.calls == 1)
        store.toggleTranslation(for: post)
        precondition(!store.hiddenTranslations.contains("t1") && translator.calls == 1)

        // Cancel in-flight translation cleanly resets loading state.
        let post2 = ReaderPost(id: "t2", author: .init(name: "A", handle: "a"), publishedAt: Date(), text: "Second")
        store.toggleTranslation(for: post2)
        while translator.waiting == nil { await Task.yield() }
        store.cancelTranslation("t2")
        while store.translations["t2"] != nil { await Task.yield() }
        precondition(translator.calls == 2)

        // Rate limit failure surfaces error without auto-retry; manual retry succeeds.
        translator.mode = .failRateLimit
        store.toggleTranslation(for: post2)
        while store.translations["t2"] == .loading { await Task.yield() }
        if case .failed(let message) = store.translations["t2"] {
            precondition(message.contains("频繁"))
        } else {
            preconditionFailure("expected failed translation")
        }
        precondition(translator.calls == 3)
        translator.mode = .immediate
        store.toggleTranslation(for: post2)
        while store.translations["t2"] == .loading { await Task.yield() }
        precondition(store.translations["t2"] == .translated(text: "译:Second", provider: "测试翻译"))

        // Account switch cancels in-flight translation and discards late responses.
        translator.mode = .gated
        let post3 = ReaderPost(id: "t3", author: .init(name: "A", handle: "a"), publishedAt: Date(), text: "Third")
        store.toggleTranslation(for: post3)
        while translator.waiting == nil { await Task.yield() }
        store.select(account: "B")
        translator.complete("迟到的译文")
        await Task.yield()
        precondition(store.translations.isEmpty && store.hiddenTranslations.isEmpty)

        // Auto-translate skips while provider is cooling down without consuming quota.
        store.autoTranslateConfig = ReaderAutoTranslateConfig(
            enabled: true, targetLanguage: "简体中文", sourceLanguageFilter: "en", dailyQuota: 5
        )
        translator.mode = .immediate
        translator.coolingDown = true
        let callsBeforeCooldown = translator.calls
        let post4 = ReaderPost(id: "t4", author: .init(name: "A", handle: "a"), publishedAt: Date(),
                               text: "This is an English post for cooldown testing.", languageCode: "en")
        store.autoTranslateIfNeeded(for: post4)
        await Task.yield()
        precondition(translator.calls == callsBeforeCooldown && store.translations["t4"] == nil)
        translator.coolingDown = false
        store.autoTranslateIfNeeded(for: post4)
        while store.translations["t4"] == .loading { await Task.yield() }
        precondition(translator.calls == callsBeforeCooldown + 1)
    }

    private static func mediaSaveHelpersAndIsolation() async {
        let queryPhoto = URL(string: "https://pbs.twimg.com/media/Abc123?format=jpg&name=small")!
        let upgradedQuery = ReaderPost.Media.originalImageURL(from: queryPhoto)
        let queryItems = URLComponents(url: upgradedQuery, resolvingAgainstBaseURL: false)?.queryItems ?? []
        precondition(queryItems.contains(URLQueryItem(name: "format", value: "jpg")))
        precondition(queryItems.contains(URLQueryItem(name: "name", value: "orig")))

        let plainPhoto = URL(string: "https://pbs.twimg.com/media/Abc123.png")!
        precondition(ReaderPost.Media.originalImageURL(from: plainPhoto).absoluteString ==
                     "https://pbs.twimg.com/media/Abc123.png?name=orig")

        let legacySuffix = URL(string: "https://pbs.twimg.com/media/Abc123.jpg:large")!
        precondition(ReaderPost.Media.originalImageURL(from: legacySuffix).absoluteString ==
                     "https://pbs.twimg.com/media/Abc123.jpg?name=orig")

        let avatar = URL(string: "https://pbs.twimg.com/profile_images/1/a_normal.jpg")!
        precondition(ReaderPost.Media.originalImageURL(from: avatar) == avatar)

        let foreign = URL(string: "https://example.com/media/Abc123.jpg")!
        precondition(ReaderPost.Media.originalImageURL(from: foreign) == foreign)

        let insecure = URL(string: "http://pbs.twimg.com/media/Abc123.jpg")!
        precondition(ReaderPost.Media.originalImageURL(from: insecure) == insecure)

        let cred = URL(string: "https://user:pass@pbs.twimg.com/media/Abc123.jpg")!
        precondition(ReaderPost.Media.originalImageURL(from: cred) == cred)

        let portrait = ReaderPost.Media.Variant(
            url: URL(string: "https://video.twimg.com/ext_tw_video/1/pu/vid/avc1/720x1280/a.mp4")!,
            bitrate: 2_176_000, adaptive: false
        )
        let landscape = ReaderPost.Media.Variant(
            url: URL(string: "https://video.twimg.com/ext_tw_video/1/pu/vid/avc1/1920x1080/b.mp4")!,
            bitrate: 5_000_000, adaptive: false
        )
        let hls = ReaderPost.Media.Variant(
            url: URL(string: "https://video.twimg.com/ext_tw_video/1/pu/pl/720x1280/a.m3u8")!,
            bitrate: nil, adaptive: true
        )
        let plainMP4 = ReaderPost.Media.Variant(
            url: URL(string: "https://video.twimg.com/tweet_video/clip.mp4")!,
            bitrate: nil, adaptive: false
        )
        precondition(portrait.shortEdge == 720)
        precondition(landscape.shortEdge == 1080)
        precondition(hls.shortEdge == nil)
        precondition(plainMP4.shortEdge == nil)
        precondition(hls.menuLabel(liveResolution: "1080P") == "自适应（1080P）")
        precondition(hls.menuLabel(liveResolution: nil) == "自适应")
        precondition(hls.pillLabel(liveResolution: "720P") == "自适应（720P）")
        precondition(portrait.menuLabel(liveResolution: "1080P") == "720×1280 · 2176 kbps")
        precondition(ReaderVideoQuality.hlsUncapped.hlsPeakBitRate == 0 && !ReaderVideoQuality.hlsUncapped.prefersMP4)
        precondition(ReaderVideoQuality.hlsBalanced.hlsPeakBitRate == 6_000_000)
        precondition(ReaderVideoQuality.hlsDataSaver.hlsPeakBitRate == 1_500_000)
        precondition(ReaderVideoQuality.mp4Direct.prefersMP4)

        // Verify confirmation model retains exact variant and account token for cross-account safety.
        let media = ReaderPost.Media(
            artwork: "https://pbs.twimg.com/media/thumb.jpg",
            description: "Clip",
            movie: hls.url.absoluteString,
            mediaID: "m1",
            variants: [hls, landscape, portrait]
        )
        precondition(media.mp4Variants == [landscape, portrait])
        precondition(media.preferredPlaybackURL(preferMP4: false) == hls.url)
        precondition(media.preferredPlaybackURL(preferMP4: true) == landscape.url)
        let confirmation = ReaderVideoSaveConfirmation(
            media: media,
            variant: portrait,
            destination: .photoLibrary,
            title: "下载到系统相册？",
            message: "test",
            actionTitle: "确认下载",
            accountToken: "acct-A"
        )
        precondition(confirmation.variant == portrait && confirmation.accountToken == "acct-A")
        precondition(confirmation.sourcePermalink == nil)

        let post = ReaderPost(
            id: "1234567890",
            author: .init(name: "Alice", handle: "alice_dev"),
            publishedAt: Date(),
            text: "Video clip"
        )
        precondition(post.permalink?.absoluteString == "https://x.com/i/status/1234567890")
        precondition(post.statusPermalink?.absoluteString == "https://x.com/alice_dev/status/1234567890")
        let fallbackPost = ReaderPost(
            id: "1234567890",
            author: .init(name: "Anon", handle: "i"),
            publishedAt: Date(),
            text: "Video clip"
        )
        precondition(fallbackPost.statusPermalink?.absoluteString == "https://x.com/i/status/1234567890")
        let webHandlePost = ReaderPost(
            id: "1234567890",
            author: .init(name: "Web", handle: "web"),
            publishedAt: Date(),
            text: "Video clip"
        )
        precondition(webHandlePost.statusPermalink?.absoluteString == "https://x.com/i/status/1234567890")
        let attributedConfirmation = ReaderVideoSaveConfirmation(
            media: media,
            variant: portrait,
            destination: .googleDrive,
            title: "上传到 Google Drive？",
            message: "test",
            actionTitle: "确认上传",
            accountToken: "acct-A",
            sourcePermalink: post.statusPermalink
        )
        precondition(attributedConfirmation.sourcePermalink?.absoluteString == "https://x.com/alice_dev/status/1234567890")

        let banner = ReaderActiveTransferBanner(
            stageLabel: "上传到 Google Drive",
            progress: 0.42,
            bytesSummary: "4.2 MB / 10 MB",
            itemSummary: "共 2 项进行中",
            isForegroundFallback: true
        )
        precondition(banner.stageLabel == "上传到 Google Drive" && banner.progress == 0.42 && banner.isForegroundFallback)
        precondition(banner == ReaderActiveTransferBanner(
            stageLabel: "上传到 Google Drive",
            progress: 0.42,
            bytesSummary: "4.2 MB / 10 MB",
            itemSummary: "共 2 项进行中",
            isForegroundFallback: true
        ))
    }

    private static func contentFilterAndNativeURLRouting() async {
        // Native X URL routing
        precondition(ReaderXRoute.parse(URL(string: "https://x.com/alice/status/123456789")!) == .post("123456789"))
        precondition(ReaderXRoute.parse(URL(string: "https://twitter.com/i/web/status/987654321?s=20")!) == .post("987654321"))
        precondition(ReaderXRoute.parse(URL(string: "https://x.com/swiftlang")!) == .author("swiftlang"))
        precondition(ReaderXRoute.parse(URL(string: "https://x.com/swiftlang/media")!) == .author("swiftlang"))
        precondition(ReaderXRoute.parse(URL(string: "https://x.com/search?q=iOS+17")!) == .search("iOS 17"))
        precondition(ReaderXRoute.parse(URL(string: "https://x.com/home")!) == nil)
        precondition(ReaderXRoute.parse(URL(string: "https://x.com/i/bookmarks")!) == nil)
        precondition(ReaderXRoute.parse(URL(string: "https://example.org/status/123")!) == nil)

        // Content filter evaluation (keyword collapse/hide, regex, invalid regex safety, muted handles, feed kind)
        let plainPost = ReaderPost(id: "p1", author: .init(name: "Alice", handle: "alice"),
                                   publishedAt: Date(), text: "Hello Swift world")
        let spamPost = ReaderPost(id: "p2", author: .init(name: "Promo", handle: "promo_bot"),
                                  publishedAt: Date(), text: "Buy CRYPTO123 now")
        let videoPost = ReaderPost(id: "p3", author: .init(name: "Bob", handle: "bob"),
                                   publishedAt: Date(), text: "Watch clip",
                                   media: [.init(artwork: "a", description: "", movie: "https://video.twimg.com/a.mp4")])
        let quoteHolder = ReaderPost(id: "p4", author: .init(name: "Carol", handle: "carol"),
                                     publishedAt: Date(), text: "Interesting", quotedID: "p2")

        let filter = ReaderContentFilter(
            rules: [
                .init(pattern: "swift", isRegex: false, mode: .collapse),
                .init(pattern: "crypto\\d+", isRegex: true, mode: .hide),
                .init(pattern: "[invalid(regex", isRegex: true, mode: .hide)
            ],
            feedKind: .all,
            mutedHandles: ["muted_user"],
            mutedUntil: Date().addingTimeInterval(3600)
        )
        precondition(filter.evaluate(post: plainPost, sharedBy: nil, quoted: nil) == .collapse(reason: "swift"))
        precondition(filter.evaluate(post: spamPost, sharedBy: nil, quoted: nil) == .hide)
        precondition(filter.evaluate(post: quoteHolder, sharedBy: nil, quoted: spamPost) == .hide)
        precondition(filter.evaluate(post: videoPost, sharedBy: nil, quoted: nil) == .show)

        // Muted handle expiration
        let mutedPost = ReaderPost(id: "p5", author: .init(name: "M", handle: "MUTED_USER"),
                                   publishedAt: Date(), text: "hi")
        precondition(filter.evaluate(post: mutedPost, sharedBy: nil, quoted: nil) == .hide)
        let expiredFilter = ReaderContentFilter(mutedHandles: ["muted_user"],
                                                mutedUntil: Date().addingTimeInterval(-60))
        precondition(expiredFilter.evaluate(post: mutedPost, sharedBy: nil, quoted: nil) == .show)

        // Feed kind filters
        let originalOnly = ReaderContentFilter(feedKind: .original)
        precondition(originalOnly.evaluate(post: plainPost, sharedBy: "Someone", quoted: nil) == .hide)
        precondition(originalOnly.evaluate(post: plainPost, sharedBy: nil, quoted: nil) == .show)

        let videoOnly = ReaderContentFilter(feedKind: .video)
        precondition(videoOnly.evaluate(post: plainPost, sharedBy: nil, quoted: nil) == .hide)
        precondition(videoOnly.evaluate(post: videoPost, sharedBy: nil, quoted: nil) == .show)

        let textOnly = ReaderContentFilter(feedKind: .text)
        precondition(textOnly.evaluate(post: plainPost, sharedBy: nil, quoted: nil) == .show)
        precondition(textOnly.evaluate(post: videoPost, sharedBy: nil, quoted: nil) == .hide)

        // Store integration: filtering never mutates raw timeline entries; collapse expand toggles cleanly.
        let store = ReaderStore(source: ReaderSamples(delay: 0), account: "A")
        await store.start()
        let rawCount = store.timeline.entries.count
        precondition(rawCount == 8)
        let firstID = store.timeline.entries[0].id
        let firstHandle = store.post(store.timeline.entries[0].postID)!.author.handle
        store.updateContentFilter(ReaderContentFilter(rules: [.init(pattern: firstHandle, isRegex: false, mode: .collapse)]))
        let collapsed = store.filteredEntries(in: .following)
        precondition(collapsed.count == rawCount)
        precondition(collapsed[0].collapsedReason == firstHandle)
        store.toggleExpandedFilteredEntry(firstID)
        precondition(store.filteredEntries(in: .following)[0].collapsedReason == nil)
        store.updateContentFilter(ReaderContentFilter(feedKind: .video))
        precondition(store.timeline.entries.count == rawCount) // Raw pagination entries untouched
        precondition(store.filteredEntries(in: .following).count < rawCount)
    }

    private static func requestPolicyStoreBackoffAndFreshness() async throws {
        actor PolicyFeedSource: ReaderBrowseSource, ReaderViewer, ReaderRateLimitReporting {
            var deferBackground = false
            var failWithLimited = false
            var failWithOffline = false
            var timelineCalls = 0
            var threadCalls = 0
            var browseCalls = [ReaderSection: Int]()
            private var seq = 10

            func setDefer(_ flag: Bool) { deferBackground = flag }
            func setFailLimited(_ flag: Bool) { failWithLimited = flag }
            func setFailOffline(_ flag: Bool) { failWithOffline = flag }
            func viewerID() async throws -> String { "42" }
            func shouldDeferBackgroundRequest(for feed: ReaderFeed) async -> Bool { deferBackground }
            func isCoolingDown(for section: ReaderSection) async -> Bool { deferBackground }
            func invalidateProfileCache(handle: String?) async {}

            private func makePost(_ id: String) -> ReaderPost {
                ReaderPost(id: id, author: .init(name: "A", handle: "a"), publishedAt: Date(), text: "post \(id)")
            }

            func following(account: String, request: ReaderRequest) async throws -> ReaderPage {
                timelineCalls += 1
                if failWithOffline { throw ReaderFailure.offline }
                if failWithLimited { throw ReaderFailure.limited }
                switch request {
                case .initial:
                    return ReaderPage(entries: [.init(id: "10", postID: "10")], posts: [makePost("10")], next: "C1", top: "T1")
                case .newer:
                    seq += 1
                    let id = String(seq)
                    return ReaderPage(entries: [.init(id: id, postID: id)], posts: [makePost(id)], next: "C1", top: "T\(seq)")
                case .older(let cursor):
                    let id = "older-\(cursor)"
                    return ReaderPage(entries: [.init(id: id, postID: id)], posts: [makePost(id)], next: nil)
                }
            }

            func thread(account: String, postID: String) async throws -> ReaderThread {
                threadCalls += 1
                return ReaderThread(post: makePost(postID), checkedAt: Date())
            }

            func thread(account: String, postID: String, sort: ReaderReplySort) async throws -> ReaderThread {
                threadCalls += 1
                return ReaderThread(post: makePost(postID), checkedAt: Date())
            }

            func browse(_ section: ReaderSection, cursor: String?) async throws -> ReaderSectionPage {
                browseCalls[section, default: 0] += 1
                if failWithOffline { throw ReaderFailure.offline }
                return ReaderSectionPage(posts: [makePost("1")])
            }
        }

        // 1. liveConservative refresh intervals (180s visible, 360s periodic, skip periodic when unread > 0)
        let source = PolicyFeedSource()
        let store = ReaderStore(source: source, account: "x-web", refreshPolicy: .liveConservative)
        store.choose(.following)
        await store.start(.following)
        let t0 = store.timeline.checkedAt!
        let c1 = await source.timelineCalls
        precondition(c1 == 1)

        await store.checkTimeline(.following, on: .visible, now: t0.addingTimeInterval(179))
        await store.checkTimeline(.following, on: .interval, now: t0.addingTimeInterval(359))
        let c2 = await source.timelineCalls
        precondition(c2 == 1)

        await store.checkTimeline(.following, on: .visible, now: t0.addingTimeInterval(180))
        let c3 = await source.timelineCalls
        precondition(c3 == 2 && store.timeline.newCount == 1)

        // Periodic poll skips while unread newCount > 0!
        await store.checkTimeline(.following, on: .interval, now: t0.addingTimeInterval(1000))
        let c4 = await source.timelineCalls
        precondition(c4 == 2)
        store.clearNewCount(.following)

        // 2. Background automatic check hitting .limited must NOT splash error banner over loaded feed
        await source.setFailLimited(true)
        await store.checkTimeline(.following, on: .visible, now: t0.addingTimeInterval(2000))
        let c5 = await source.timelineCalls
        precondition(c5 == 3)
        precondition(store.timeline.failure == nil && !store.timeline.entries.isEmpty)
        // Automatic backoff prevents immediate subsequent automatic checks.
        await store.checkTimeline(.following, on: .visible, now: t0.addingTimeInterval(2010))
        let c6 = await source.timelineCalls
        precondition(c6 == 3)

        // 3. Low remaining quota (shouldDeferBackgroundRequest == true) defers automatic checks and resumeReading
        await source.setFailLimited(false)
        await source.setDefer(true)
        await store.checkTimeline(.following, on: .visible, now: t0.addingTimeInterval(5000))
        let c7 = await source.timelineCalls
        precondition(c7 == 3)

        let path = FileManager.default.temporaryDirectory.appendingPathComponent("nx-resume-defer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: path) }
        let db = try ReaderDatabase(url: path)
        try db.write(ReaderPosition(id: "missing-old", y: 5, page: 4, postID: "12345"), key: .position, account: "42", lane: .following)
        let deferredResumeStore = ReaderStore(source: source, account: "x-web", database: db, refreshPolicy: .liveConservative)
        deferredResumeStore.choose(.following)
        let callsBeforeResume = await source.timelineCalls
        await deferredResumeStore.start(.following)
        // Only initial page was fetched; speculative older chase deferred and surfaced resumePostID pill.
        let callsAfterResume = await source.timelineCalls
        precondition(callsAfterResume == callsBeforeResume + 1)
        precondition(deferredResumeStore.timeline.olderPageCount == 0 && deferredResumeStore.timeline.resumePostID == "12345")
        await source.setDefer(false)

        // 4. loadThread(freshWithin:) skips redundant fetches within window, reloads on sort change or explicit reload
        await store.loadThread("10", freshWithin: 45)
        let tc1 = await source.threadCalls
        precondition(tc1 == 1)
        await store.loadThread("10", freshWithin: 45)
        let tc2 = await source.threadCalls
        precondition(tc2 == 1)
        await store.loadThread("10", sort: .recency, freshWithin: 45)
        let tc3 = await source.threadCalls
        precondition(tc3 == 2)
        await store.loadThread("10")
        let tc4 = await source.threadCalls
        precondition(tc4 == 3)

        // 5. handleNetworkRestored retries ONLY active lane, clears stale offline on inactive sections, and debounces flaps
        let recoverySource = PolicyFeedSource()
        let recoveryStore = ReaderStore(source: recoverySource, account: "x-web")
        await recoverySource.setFailOffline(true)
        recoveryStore.choose(.following)
        await recoveryStore.start(.following)
        await recoveryStore.start(.recommended)
        await recoveryStore.browse(.bookmarks)
        precondition(recoveryStore.timeline.failure == .offline)
        precondition(recoveryStore.recommendedTimeline.failure == .offline)
        precondition(recoveryStore.sections[.bookmarks]?.failure == .offline)

        await recoverySource.setFailOffline(false)
        let recoveryBase = Date(timeIntervalSince1970: 1_700_000_000)
        let callsBeforeRecovery = await recoverySource.timelineCalls
        await recoveryStore.handleNetworkRestored(now: recoveryBase)
        // Active lane (.following) recovered; inactive .recommended and .bookmarks did NOT eagerly fire!
        precondition(recoveryStore.timeline.failure == nil && recoveryStore.timeline.hasLoaded)
        let callsAfterRecovery = await recoverySource.timelineCalls
        let bookmarkCalls = await recoverySource.browseCalls[.bookmarks]
        precondition(callsAfterRecovery == callsBeforeRecovery + 1)
        precondition(bookmarkCalls == 1)
        precondition(recoveryStore.sections[.bookmarks]?.failure == nil && recoveryStore.sections[.bookmarks]?.loaded == false)
        // Immediate second flap within 5s is debounced.
        await recoveryStore.handleNetworkRestored(now: recoveryBase.addingTimeInterval(2))
        let callsAfterFlap = await recoverySource.timelineCalls
        precondition(callsAfterFlap == callsBeforeRecovery + 1)
    }

    private static func nativeHomeSnapshotCaptureAndBanner() async throws {
        actor SnapshotFeedSource: ReaderSource {
            var newerBatches: [[String]] = []
            var nextRecommendedInitial: [String] = []

            private func makePost(_ id: String) -> ReaderPost {
                ReaderPost(
                    id: id,
                    author: .init(name: "Author \(id)", handle: "author_\(id)"),
                    publishedAt: Date(),
                    text: "Post body \(id)"
                )
            }

            private func makePage(_ ids: [String], next: String? = "NEXT", top: String? = "TOP") -> ReaderPage {
                var entries: [ReaderEntry] = []
                var posts: [ReaderPost] = []
                for (index, id) in ids.enumerated() {
                    let shared = index == 0 ? "Booster" : nil
                    entries.append(.init(id: "entry-\(id)-\(index)", postID: id, sharedBy: shared))
                    posts.append(makePost(id))
                }
                return ReaderPage(entries: entries, posts: posts, next: next, top: top)
            }

            func queueNewer(_ ids: [String]) {
                newerBatches.append(ids)
            }

            func setRecommendedInitial(_ ids: [String]) {
                nextRecommendedInitial = ids
            }

            func following(account: String, request: ReaderRequest) async throws -> ReaderPage {
                switch request {
                case .initial:
                    // 18 items plus one duplicate ID to verify top-15 dedupe cap.
                    let ids = (100..<118).map(String.init) + ["100"]
                    return makePage(ids, next: "F-OLD-1", top: "F-TOP-1")
                case .newer:
                    let batch = newerBatches.isEmpty ? [] : newerBatches.removeFirst()
                    return makePage(batch, next: "F-OLD-1", top: "F-TOP-2")
                case .older:
                    return makePage(["90", "91"], next: nil, top: nil)
                }
            }

            func recommended(account: String, request: ReaderRequest) async throws -> ReaderPage {
                switch request {
                case .initial:
                    let ids = nextRecommendedInitial.isEmpty ? ["201", "202", "203"] : nextRecommendedInitial
                    return makePage(ids, next: "R-OLD-1", top: "R-TOP-1")
                case .newer:
                    let batch = newerBatches.isEmpty ? [] : newerBatches.removeFirst()
                    return makePage(batch, next: "R-OLD-1", top: "R-TOP-2")
                case .older:
                    return makePage(["190", "191"], next: nil, top: nil)
                }
            }

            func thread(account: String, postID: String) async throws -> ReaderThread {
                ReaderThread(post: makePost(postID), checkedAt: Date())
            }
        }

        let source = SnapshotFeedSource()
        var captures = [ReaderHomeSnapshotCapture]()
        var allowArchive = true
        let store = ReaderStore(
            source: source,
            account: "x-web",
            refreshPolicy: .liveConservative,
            onHomeSnapshotCaptured: { capture in
                guard allowArchive else { return false }
                captures.append(capture)
                return true
            }
        )

        // 1. Initial load from empty feed never archives a snapshot or shows a banner.
        store.choose(.following)
        await store.start(.following)
        precondition(captures.isEmpty)
        precondition(store.refreshRecoveryBanner == nil)

        // Current top-15 entries are capped at 15, deduped, and preserve retweet metadata.
        let currentTop = store.currentHomeSnapshotEntries()
        precondition(currentTop.count == 15)
        precondition(currentTop.first?.post.id == "100" && currentTop.first?.sharedBy == "Booster")
        precondition(currentTop.last?.post.id == "114")

        // 2. Loading older page (.older) must NOT archive a snapshot.
        await store.more(.following)
        precondition(captures.isEmpty)
        precondition(store.refreshRecoveryBanner == nil)

        // 3. Manual refresh with NO new posts must NOT archive a snapshot.
        await source.queueNewer([])
        await store.refresh(.following)
        precondition(captures.isEmpty)
        precondition(store.refreshRecoveryBanner == nil)

        // 4. Manual refresh with new posts archives prior top 15 and shows recovery banner.
        await source.queueNewer(["300", "301"])
        await store.refresh(.following)
        precondition(captures.count == 1)
        precondition(captures[0].laneKey == "following")
        precondition(captures[0].entries.count == 15)
        precondition(captures[0].entries.first?.post.id == "100")
        precondition(store.refreshRecoveryBanner?.count == 15 && store.refreshRecoveryBanner?.lane == .following)
        store.dismissRefreshRecoveryBanner()
        precondition(store.refreshRecoveryBanner == nil)

        // 5. Automatic background poll (automatic == true) does NOT archive snapshots or show banner.
        let baseChecked = store.timeline.checkedAt!
        await source.queueNewer(["302"])
        await store.checkTimeline(.following, on: .visible, now: baseChecked.addingTimeInterval(200))
        precondition(captures.count == 1)
        precondition(store.refreshRecoveryBanner == nil)

        // 6. Recommended ("forYou") lane archives with laneKey == "forYou".
        store.choose(.recommended)
        await store.start(.recommended)
        precondition(captures.count == 1)
        await source.queueNewer(["400"])
        await store.refresh(.recommended)
        precondition(captures.count == 2)
        precondition(captures[1].laneKey == "forYou")
        precondition(captures[1].entries.map(\.post.id) == ["201", "202", "203"])
        precondition(store.refreshRecoveryBanner?.count == 3 && store.refreshRecoveryBanner?.lane == .recommended)

        // 7. When snapshot recording is disabled (callback returns false), no banner appears.
        store.dismissRefreshRecoveryBanner()
        allowArchive = false
        await source.queueNewer(["401"])
        await store.refresh(.recommended)
        precondition(captures.count == 2)
        precondition(store.refreshRecoveryBanner == nil)

        // 8. Account switch clears any visible recovery banner.
        allowArchive = true
        await source.queueNewer(["402"])
        await store.refresh(.recommended)
        precondition(store.refreshRecoveryBanner != nil)
        store.resetForAccountSwitch()
        precondition(store.refreshRecoveryBanner == nil)

        // 9. Settings search index exposes both browsing history and home snapshots.
        precondition(NXSetting.search("浏览历史").contains(.history))
        precondition(NXSetting.search("首页快照").contains(.snapshots))
    }

    private static func refreshGapDetectionAvoidsFalsePositives() async throws {
        let base = Date(timeIntervalSince1970: 1_735_689_600)
        func makePage(ids: [Int], baseOffset: TimeInterval, next: String?, top: String?) -> ReaderPage {
            let posts = ids.map { id in
                ReaderPost(
                    id: String(id),
                    author: .init(name: "User \(id)", handle: "user\(id)"),
                    publishedAt: base.addingTimeInterval(baseOffset + Double(id)),
                    text: "Post \(id)"
                )
            }
            let entries = posts.map { ReaderEntry(id: $0.id, postID: $0.id) }
            return ReaderPage(entries: entries, posts: posts, next: next, top: top)
        }

        actor GapTestSource: ReaderSource {
            var followingQueue = [ReaderPage]()
            var recommendedQueue = [ReaderPage]()

            func enqueueFollowing(_ pages: [ReaderPage]) { followingQueue.append(contentsOf: pages) }
            func enqueueRecommended(_ pages: [ReaderPage]) { recommendedQueue.append(contentsOf: pages) }

            func following(account: String, request: ReaderRequest) async throws -> ReaderPage {
                guard !followingQueue.isEmpty else { throw ReaderFailure.unavailable }
                return followingQueue.removeFirst()
            }

            func recommended(account: String, request: ReaderRequest) async throws -> ReaderPage {
                guard !recommendedQueue.isEmpty else { throw ReaderFailure.unavailable }
                return recommendedQueue.removeFirst()
            }

            func thread(account: String, postID: String) async throws -> ReaderThread {
                throw ReaderFailure.unavailable
            }
        }

        let source = GapTestSource()
        // Initial recommended load (20 items) + refresh returning 20 completely disjoint items with a Bottom cursor.
        await source.enqueueRecommended([
            makePage(ids: Array((1...20).reversed()), baseOffset: 0, next: "R_OLD", top: "R_TOP_1"),
            makePage(ids: Array((101...120).reversed()), baseOffset: 1000, next: "R_BOTTOM_2", top: "R_TOP_2")
        ])

        // Initial following load (20 items: 20..1):
        // 1. Small incremental refresh (5 brand-new items 25..21, zero overlap, with Bottom cursor) -> NO gap!
        // 2. Saturated refresh (20 items 45..26, zero overlap, but oldest timestamp <= prior head) -> NO gap!
        // 3. Genuine chronological jump (20 items 220..201, all strictly newer than prior head) -> 1 gap at "201"!
        // 4. fillGap("201") returns 6 intermediate items (190..185) + Bottom cursor -> short page clears gap!
        await source.enqueueFollowing([
            makePage(ids: Array((1...20).reversed()), baseOffset: 0, next: "F_OLD", top: "F_TOP_1"),
            makePage(ids: Array((21...25).reversed()), baseOffset: 0, next: "F_SMALL_BOTTOM", top: "F_TOP_2"),
            makePage(ids: Array((26...45).reversed()), baseOffset: -100, next: "F_OLDER_BOTTOM", top: "F_TOP_3"),
            makePage(ids: Array((201...220).reversed()), baseOffset: 500, next: "F_REAL_GAP", top: "F_TOP_4"),
            makePage(ids: Array((185...190).reversed()), baseOffset: 200, next: "F_AFTER_GAP", top: nil)
        ])

        let store = ReaderStore(source: source, account: "A")

        // 1. Recommended ("For You") algorithmic feed NEVER creates gap banners on refresh.
        store.choose(.recommended)
        await store.start(.recommended)
        precondition(store.recommendedTimeline.entries.count == 20)
        await store.refresh(.recommended)
        precondition(store.recommendedTimeline.entries.count == 40)
        precondition(store.recommendedTimeline.gaps.isEmpty,
                     "Recommended feed must never spawn '加载中间遗漏帖子' banners on refresh")

        // 2. Following small incremental refresh (e.g. 5 new posts from cursor:Top + seenTweetIds) -> NO gap!
        store.choose(.following)
        await store.start(.following)
        precondition(store.timeline.entries.count == 20)
        await store.refresh(.following)
        precondition(store.timeline.entries.count == 25)
        precondition(store.timeline.gaps.isEmpty,
                     "Small incremental following refresh must not spawn a false gap banner")

        // 3. Saturated batch whose oldest item is not newer than prior head -> NO gap!
        await store.refresh(.following)
        precondition(store.timeline.entries.count == 45)
        precondition(store.timeline.gaps.isEmpty,
                     "Refresh batch already overlapping prior head timestamp must not spawn a gap banner")

        // 4. Genuine full-page chronological jump -> creates gap at boundary "201", and fillGap clears it cleanly.
        await store.refresh(.following)
        precondition(store.timeline.gaps == ["201": "F_REAL_GAP"],
                     "Genuine saturated chronological jump should record a single gap cursor")
        await store.fillGap(after: "201", in: .following)
        precondition(store.timeline.gaps.isEmpty,
                     "Short gap-fill page should close the gap instead of chaining banners")
        let boundaryIndex = store.timeline.entries.firstIndex { $0.id == "201" }!
        precondition(store.timeline.entries[boundaryIndex + 1].id == "190")
        precondition(store.timeline.entries[boundaryIndex + 6].id == "185")

        // 5. Direct unit test: applyGap reaching or passing the timestamp below the gap closes it even on a 20-item page.
        var timeline = ReaderTimeline()
        try timeline.apply(makePage(ids: Array((1...20).reversed()), baseOffset: 0, next: "TAIL", top: "T1"),
                           request: .initial, detectGaps: true)
        try timeline.apply(makePage(ids: Array((201...220).reversed()), baseOffset: 500, next: "GAP_1", top: "T2"),
                           request: .newer(than: "20", cursor: "T1"), detectGaps: true)
        precondition(timeline.gaps == ["201": "GAP_1"])
        try timeline.applyGap(makePage(ids: Array((101...120).reversed()), baseOffset: -100, next: "GAP_2", top: nil),
                              afterEntryID: "201", detectGaps: true)
        precondition(timeline.gaps.isEmpty,
                     "Gap-fill page whose oldest item reaches prior entries must close the gap")
    }

    private static func crashHardeningAndMemoryBounds() async throws {
        // 1. Poll totalVotes saturates instead of trapping on overflow.
        let hugePoll = ReaderPost.Poll(
            choices: [
                .init(id: 1, label: "A", count: Int.max - 2),
                .init(id: 2, label: "B", count: 100)
            ],
            isFinal: true,
            endsAt: nil,
            selectedChoice: nil
        )
        precondition(hugePoll.totalVotes == Int.max)

        // 2. ReaderThread.filteredReplyRows(.author) tolerates duplicate reply IDs safely.
        let author = ReaderPost.Author(name: "Alice", handle: "alice")
        let focal = ReaderPost(id: "100", author: author, publishedAt: Date(), text: "Root")
        let dupReply = ReaderPost(id: "101", author: author, publishedAt: Date(), text: "Reply", replyToID: "100")
        let thread = ReaderThread(post: focal, ancestors: [], replies: [dupReply, dupReply], otherPosts: [], next: nil)
        precondition(!thread.filteredReplyRows(.author).isEmpty)

        // 3. ReaderXWebParsing handles huge overflow/scientific numeric metadata without Double->Int crash.
        let overflowPayload: [String: Any] = [
            "data": [
                "home": [
                    "home_timeline_urt": [
                        "instructions": [
                            [
                                "type": "TimelineAddEntries",
                                "entries": [
                                    [
                                        "entryId": "tweet-99001",
                                        "content": [
                                            "entryType": "TimelineTimelineItem",
                                            "itemContent": [
                                                "tweet_results": [
                                                    "result": [
                                                        "__typename": "Tweet",
                                                        "rest_id": "99001",
                                                        "core": [
                                                            "user_results": [
                                                                "result": [
                                                                    "rest_id": "77",
                                                                    "legacy": ["name": "Test", "screen_name": "tester"]
                                                                ]
                                                            ]
                                                        ],
                                                        "legacy": [
                                                            "id_str": "99001",
                                                            "full_text": "Overflow test",
                                                            "created_at": "Sat Dec 19 10:00:00 +0000 2026"
                                                        ],
                                                        "card": [
                                                            "legacy": [
                                                                "name": "player",
                                                                "binding_values": [
                                                                    ["key": "title", "value": ["string_value": "Huge Card"]],
                                                                    ["key": "card_url", "value": ["string_value": "https://example.org/v"]],
                                                                    ["key": "player_stream_url", "value": ["string_value": "https://cdn.example.org/v.mp4"]],
                                                                    ["key": "player_width", "value": ["string_value": "1e30"]],
                                                                    ["key": "player_height", "value": ["string_value": "9999999999999999999999999"]],
                                                                    ["key": "content_duration_seconds", "value": ["string_value": "1e25"]]
                                                                ]
                                                            ]
                                                        ]
                                                    ]
                                                ]
                                            ]
                                        ]
                                    ]
                                ]
                            ]
                        ]
                    ]
                ]
            ]
        ]
        let parsedOverflow = try ReaderXWebParsing.homePage(from: overflowPayload)
        precondition(parsedOverflow.posts.count == 1 && parsedOverflow.posts[0].id == "99001")

        // 4. ReaderDatabase stale-inode re-acquire never deadlocks poolLock, deduplicates cached entries, and checkpoints WAL.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nx-db-crash-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("reader.sqlite")

        var db1: ReaderDatabase? = try ReaderDatabase(url: dbURL)
        try db1?.write("hello", key: .lane, account: "42")
        // Replace underlying file with a fresh inode while db1 is still referenced, then acquire again.
        let replacementURL = dir.appendingPathComponent("replacement.sqlite")
        do {
            let fresh = try ReaderDatabase(url: replacementURL)
            try fresh.write("world", key: .lane, account: "42")
            await fresh.checkpointWALPassive()
        }
        try FileManager.default.removeItem(at: dbURL)
        try? FileManager.default.removeItem(atPath: dbURL.path + "-wal")
        try? FileManager.default.removeItem(atPath: dbURL.path + "-shm")
        try FileManager.default.moveItem(at: replacementURL, to: dbURL)
        let db2 = try ReaderDatabase(url: dbURL)
        db1 = nil
        await db2.checkpointWALPassive()

        // Duplicate entry_id rows persisted in cached_timeline must deduplicate on hydration and not crash apply().
        struct WireCachedRecord: Encodable {
            let entry: ReaderEntry
            let post: ReaderPost
            let quoted: ReaderPost?
        }
        let dupPost = ReaderPost(id: "501", author: author, publishedAt: Date(), text: "Cached")
        let dupEntry = ReaderEntry(id: "dup-entry-501", postID: "501")
        let encoded = try JSONEncoder().encode(WireCachedRecord(entry: dupEntry, post: dupPost, quoted: nil))
        let snap = CachedTimelineSnapshot(entryID: dupEntry.id, postID: dupPost.id, payload: encoded, cachedAt: Date())
        try db2.saveTimelineCache([snap, snap], account: "42", lane: .following, limit: 100)
        let hydratedStore = ReaderStore(source: IdentityFeed(viewer: "42"), account: "x-web", database: db2, cachedViewerID: "42")
        precondition(hydratedStore.timeline.entries.count == 1, "Hydration must deduplicate cached entry IDs")

        // 5. handleMemoryWarning() prunes inactive lane entries and unreferenced posts without crashing.
        let memStore = ReaderStore(source: ReaderSamples(delay: 0), account: "mem")
        memStore.choose(.following)
        await memStore.start(.following)
        for _ in 0..<40 {
            if memStore.timeline.next == nil { break }
            await memStore.more(.following)
        }
        precondition(memStore.timeline.entries.count > 250)
        memStore.choose(.recommended)
        memStore.handleMemoryWarning()
        precondition(memStore.timeline.entries.count <= 200, "Inactive lane should trim to <= 200 entries on memory warning")
    }

    private static func temporaryWebFallbackRoutingAndPolicy() {
        // 1. Offline & user cancellation should not offer temporary web fallback; API/auth/schema/timeout errors should.
        precondition(!ReaderFailure.offline.supportsWebFallback)
        precondition(!ReaderFailure.cancelled.supportsWebFallback)
        for recoverable in [
            ReaderFailure.timedOut, .networkTimeout, .forbidden,
            .limited, .unavailable, .malformed, .invalidCursor, .sample
        ] {
            precondition(recoverable.supportsWebFallback, "Expected web fallback support for \(recoverable)")
        }

        // 2. Lane / post / handle / section URLs resolve accurately and sanitize invalid handles or IDs.
        precondition(ReaderWebFallback.url(for: .recommended).absoluteString == "https://x.com/home")
        precondition(ReaderWebFallback.url(for: .following).absoluteString == "https://x.com/home")
        precondition(ReaderWebFallback.url(for: .saved).absoluteString == "https://x.com/i/bookmarks")

        let canonicalPermalink = URL(string: "https://x.com/alice/status/1234567890")!
        precondition(ReaderWebFallback.url(forPostID: "1234567890", permalink: canonicalPermalink) == canonicalPermalink)
        precondition(ReaderWebFallback.url(forPostID: "1234567890", permalink: URL(string: "https://evil.example/status/1"))
            .absoluteString == "https://x.com/i/status/1234567890")
        precondition(ReaderWebFallback.url(forPostID: "bad-id").absoluteString == "https://x.com/home")

        precondition(ReaderWebFallback.url(forHandle: "@Alice_01").absoluteString == "https://x.com/Alice_01")
        precondition(ReaderWebFallback.url(forHandle: "../bad/path").absoluteString == "https://x.com/home")

        precondition(ReaderWebFallback.url(for: .bookmarks).absoluteString == "https://x.com/i/bookmarks")
        precondition(ReaderWebFallback.url(for: .notifications).absoluteString == "https://x.com/notifications")
        precondition(ReaderWebFallback.url(for: .explore).absoluteString == "https://x.com/explore")
        precondition(ReaderWebFallback.url(for: .list(id: "42", name: "Tech")).absoluteString == "https://x.com/i/lists/42")
        precondition(ReaderWebFallback.url(for: .list(id: "bad", name: "X")).absoluteString == "https://x.com/i/lists")
        precondition(ReaderWebFallback.url(for: .profile("alice", tab: .posts)).absoluteString == "https://x.com/alice")
        precondition(ReaderWebFallback.url(for: .profile("alice", tab: .replies)).absoluteString == "https://x.com/alice/with_replies")
        precondition(ReaderWebFallback.url(for: .profile("alice", tab: .media)).absoluteString == "https://x.com/alice/media")
        precondition(ReaderWebFallback.url(for: .profile("alice", tab: .likes)).absoluteString == "https://x.com/alice/likes")
        precondition(ReaderWebFallback.url(for: .profile(nil, tab: .posts)).absoluteString == "https://x.com/home")
        precondition(ReaderWebFallback.url(for: .followers(handle: "alice", userID: nil)).absoluteString == "https://x.com/alice/followers")
        precondition(ReaderWebFallback.url(for: .following(handle: "alice", userID: nil)).absoluteString == "https://x.com/alice/following")

        let latestSearch = ReaderWebFallback.url(for: .search("swift", order: .latest)).absoluteString
        precondition(latestSearch.contains("https://x.com/search?") && latestSearch.contains("q=swift") && latestSearch.contains("f=live"))
        let topSearch = ReaderWebFallback.url(for: .search("swift", order: .top)).absoluteString
        precondition(topSearch.contains("https://x.com/search?") && topSearch.contains("q=swift") && !topSearch.contains("f=live"))
        let accountSearch = ReaderWebFallback.url(for: .accounts("swift")).absoluteString
        precondition(accountSearch.contains("https://x.com/search?") && accountSearch.contains("f=user"))

        // 3. Action feedback stores optional fallback URL for failed native mutations.
        let errFeedback = ReaderActionFeedback(message: "点赞失败", isError: true, fallbackURL: canonicalPermalink)
        precondition(errFeedback.isError && errFeedback.fallbackURL == canonicalPermalink)
    }
}
