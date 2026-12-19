import Foundation

@main
enum EngineOptimizationTests {
    static func main() async {
        do {
            try await runAll()
            print("All NX engine optimization regression tests passed")
        } catch {
            fputs("EngineOptimizationTests failed: \(error)\n", stderr)
            exit(1)
        }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }

    private static func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String) throws {
        if actual != expected {
            throw Failure(description: "\(message): expected \(expected), got \(actual)")
        }
    }

    private static func runAll() async throws {
        try testHistoryItemMergeClipsPreservesGif()
        try testLibraryIndexSeparatesMergedGifFromVideo()
        try await testReaderDatabaseWALAndSchemaV2()
        try await testReaderDatabaseBackupExclusion()
        try await testReaderDatabaseCorruptionSelfHealing()
        try await testReaderDatabaseSharedConnectionPool()
        try await testReaderDatabaseCachedTimelineTable()
        try await testReaderDatabaseActorDebouncedWritesAndWipe()
    }

    // MARK: - Module A: GIF preservation in HistoryItem.mergeClips & NXLibraryIndex

    private static func testHistoryItemMergeClipsPreservesGif() throws {
        let gifStream = "https://video.twimg.com/tweet_video/AbCdEf123.mp4"
        let gifClip = NXClip(
            id: NXClip.identity(stream: gifStream, hint: ""),
            stream: gifStream,
            download: gifStream,
            poster: "https://pbs.twimg.com/tweet_video_thumb/AbCdEf123.jpg",
            duration: 3.5
        )
        try expect(gifClip.isAnimatedGif, "tweet_video URL should be detected as animated GIF")

        var gifPost = HistoryItem(
            url: "https://x.com/alice/status/1001",
            title: "Animated GIF post",
            isVideo: false,
            isGif: true
        )
        gifPost.mergeClips(nil, selection: gifClip)
        try expectEqual(gifPost.isGif, true, "mergeClips must preserve isGif for tweet_video GIF")
        try expectEqual(gifPost.isVideo, false, "merged GIF should not masquerade as video")
        try expectEqual(gifPost.kind, .tweet, "merged GIF should stay tweet kind")

        // Round-trip through JSON with explicit isGif flag on NXClip
        var flaggedClip = NXClip(
            id: "custom-gif",
            stream: "https://example.test/loop.mp4",
            download: "",
            poster: "",
            duration: 2.0,
            isGif: true
        )
        let roundTripped = try JSONDecoder().decode(NXClip.self, from: JSONEncoder().encode(flaggedClip))
        try expectEqual(roundTripped.isGif, true, "NXClip.isGif should round-trip cleanly")
        flaggedClip.isGif = nil
        let selected = NXClip.selecting(flaggedClip, in: [roundTripped])
        try expectEqual(selected.first?.isGif, true, "NXClip.selecting should retain existing isGif flag")

        // Explicit regular video must remain non-GIF video
        let videoStream = "https://video.twimg.com/ext_tw_video/987654321/vid/720/clip.mp4"
        let videoClip = NXClip(
            id: NXClip.identity(stream: videoStream, hint: ""),
            stream: videoStream,
            download: videoStream,
            poster: "https://pbs.twimg.com/ext_tw_video_thumb/987654321.jpg",
            duration: 42
        )
        try expect(!videoClip.isAnimatedGif, "ext_tw_video should not be treated as GIF")
        var videoPost = HistoryItem(url: "https://x.com/bob/status/1002", title: "Regular video", isGif: true)
        videoPost.mergeClips(nil, selection: videoClip)
        try expectEqual(videoPost.isGif, false, "explicit ext_tw_video clip must clear isGif")
        try expectEqual(videoPost.isVideo, true, "regular video clip must set isVideo")
        try expectEqual(videoPost.kind, .video, "regular video clip must set kind = .video")
    }

    private static func testLibraryIndexSeparatesMergedGifFromVideo() throws {
        let gifStream = "https://video.twimg.com/tweet_video/SampleGif99.mp4"
        let gifClip = NXClip(id: "cdn/tweet_video/SampleGif99", stream: gifStream, download: gifStream, poster: "", duration: 4)
        var gifItem = HistoryItem(url: "https://x.com/alice/status/2001", title: "Loop", isGif: true)
        gifItem.mergeClips(nil, selection: gifClip)

        let vidStream = "https://video.twimg.com/ext_tw_video/555/vid/720/a.mp4"
        let vidClip = NXClip(id: "cdn/ext_tw_video/555", stream: vidStream, download: vidStream, poster: "", duration: 25)
        var vidItem = HistoryItem(url: "https://x.com/bob/status/2002", title: "Clip")
        vidItem.mergeClips(nil, selection: vidClip)

        let owner = UUID()
        let index = NXLibraryIndex()
        let gifTiles = index.tiles(
            for: .init(owner: owner, revision: 1, tab: "GIF", query: "", minimum: 0, newest: true, savedRevision: 0),
            history: [gifItem, vidItem],
            savedURLs: { [] }
        )
        try expectEqual(gifTiles.count, 1, "GIF tab should contain merged GIF item")
        try expectEqual(gifTiles.first?.post.url, gifItem.url, "GIF tab matched wrong item")

        let videoTiles = index.tiles(
            for: .init(owner: owner, revision: 2, tab: "视频", query: "", minimum: 0, newest: true, savedRevision: 0),
            history: [gifItem, vidItem],
            savedURLs: { [] }
        )
        try expectEqual(videoTiles.count, 1, "Video tab should exclude merged GIF item")
        try expectEqual(videoTiles.first?.post.url, vidItem.url, "Video tab matched wrong item")
    }

    // MARK: - Module D: ReaderDatabase WAL, Backup Exclusion, Self-Healing, Cached Timeline, Actor Debounce

    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nx-engine-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private static func testReaderDatabaseWALAndSchemaV2() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("reader.sqlite")

        let db = try ReaderDatabase(url: dbURL)
        try expectEqual(db.journalMode.lowercased(), "wal", "ReaderDatabase must enable WAL journal mode")
        try expectEqual(db.schemaVersion, 2, "ReaderDatabase must migrate to user_version 2")
        try expect(db.databaseFileSizeBytes() > 0, "ReaderDatabase file size should be non-zero")
        try db.checkpointAndVacuum()
    }

    @MainActor
    private static func testReaderDatabaseBackupExclusion() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("reader.sqlite")

        _ = try ReaderDatabase(url: dbURL)
        // On macOS sandboxed CLI runs, com.apple.backupd.sandbox.xpc may reject Time Machine exclusion writes.
        var probe = dir.appendingPathComponent("probe")
        try Data().write(to: probe)
        var probeValues = URLResourceValues()
        probeValues.isExcludedFromBackup = true
        let backupExclusionSupported = (try? probe.setResourceValues(probeValues)) != nil
            && (try? probe.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) == true
        if backupExclusionSupported {
            let dirValues = try dir.resourceValues(forKeys: [.isExcludedFromBackupKey])
            let fileValues = try dbURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
            try expectEqual(dirValues.isExcludedFromBackup, true, "Database directory must be excluded from iCloud backup")
            try expectEqual(fileValues.isExcludedFromBackup, true, "reader.sqlite must be excluded from iCloud backup")
        }
    }

    @MainActor
    private static func testReaderDatabaseCorruptionSelfHealing() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("corrupt.sqlite")
        try Data("this is not a valid sqlite database header!!!".utf8).write(to: dbURL)

        let healed = try ReaderDatabase(url: dbURL)
        try expectEqual(healed.journalMode.lowercased(), "wal", "Healed DB must be valid WAL")
        try expectEqual(healed.schemaVersion, 2, "Healed DB must reach schema v2")
        try healed.write(["post-1"], key: .bookmarks, account: "acc-heal")
        let loaded: [String]? = try healed.read(.bookmarks, account: "acc-heal")
        try expectEqual(loaded, ["post-1"], "Healed DB must persist and read state")
    }

    @MainActor
    private static func testReaderDatabaseSharedConnectionPool() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("shared.sqlite")

        let first = try ReaderDatabase(url: dbURL)
        let second = try ReaderDatabase(url: dbURL)
        try first.write(["id-a", "id-b"], key: .bookmarks, account: "acc-pool")
        let seenBySecond: [String]? = try second.read(.bookmarks, account: "acc-pool")
        try expectEqual(seenBySecond, ["id-a", "id-b"], "Pooled ReaderDatabase handles must share live state")
    }

    @MainActor
    private static func testReaderDatabaseCachedTimelineTable() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("timeline.sqlite")
        let db = try ReaderDatabase(url: dbURL)

        let snapshots = (0..<125).map { idx in
            CachedTimelineSnapshot(
                entryID: "entry-\(idx)",
                postID: "post-\(idx)",
                payload: Data("payload-\(idx)".utf8),
                cachedAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(idx))
            )
        }
        try db.saveTimelineCache(snapshots, account: "acctA", lane: .following, limit: 100)
        try db.saveTimelineCache(Array(snapshots.prefix(5)), account: "acctA", lane: .recommended, limit: 100)
        try db.saveTimelineCache(Array(snapshots.prefix(3)), account: "acctB", lane: .following, limit: 100)

        let followingA = try db.loadTimelineCache(account: "acctA", lane: .following)
        try expectEqual(followingA.count, 100, "cached_timeline must cap rows to limit 100")
        try expectEqual(followingA.first?.entryID, "entry-0", "cached_timeline must preserve order (first)")
        try expectEqual(followingA.last?.entryID, "entry-99", "cached_timeline must preserve order (last)")

        let recommendedA = try db.loadTimelineCache(account: "acctA", lane: .recommended)
        try expectEqual(recommendedA.count, 5, "recommended lane must remain isolated")

        try db.clearTimelineCache(account: "acctA", lane: .following)
        try expectEqual(try db.loadTimelineCache(account: "acctA", lane: .following).count, 0, "Cleared lane must be empty")
        try expectEqual(try db.loadTimelineCache(account: "acctA", lane: .recommended).count, 5, "Other lane must stay intact")
        try expectEqual(try db.loadTimelineCache(account: "acctB", lane: .following).count, 3, "Other account must stay intact")
    }

    private static func testReaderDatabaseActorDebouncedWritesAndWipe() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("actor.sqlite")
        let actorDB = try ReaderDatabaseActor(url: dbURL)

        // Rapid burst simulating draft keystrokes
        for step in 1...10 {
            try await actorDB.writeDebounced(
                "draft-v\(step)",
                key: .outbox,
                account: "acct1",
                delayNanoseconds: 250_000_000
            )
        }
        // Reading before debounce fires must still reflect the newest queued value
        let immediate: String? = try await actorDB.read(.outbox, account: "acct1")
        try expectEqual(immediate, "draft-v10", "Actor read must reflect pending debounced write")

        // Flushing immediately commits final value to disk
        await actorDB.flushDebouncedWrites()
        let secondActor = try ReaderDatabaseActor(url: dbURL)
        let persisted: String? = try await secondActor.read(.outbox, account: "acct1")
        try expectEqual(persisted, "draft-v10", "Flushed debounced write must persist to SQLite")

        // Save timeline cache + state for two accounts, wipe acct1, verify acct2 survives
        try await actorDB.write(["saved-2"], key: .bookmarks, account: "acct2")
        try await actorDB.saveTimelineCache(
            [CachedTimelineSnapshot(entryID: "e1", postID: "p1", payload: Data("ok".utf8))],
            account: "acct1",
            lane: .following
        )
        try await actorDB.wipeAccount("acct1")

        let wipedDraft: String? = try await actorDB.read(.outbox, account: "acct1")
        let wipedTimeline = try await actorDB.loadTimelineCache(account: "acct1", lane: .following)
        let survivingBookmarks: [String]? = try await actorDB.read(.bookmarks, account: "acct2")
        try expectEqual(wipedDraft, nil, "wipeAccount must clear reader_state for target account")
        try expectEqual(wipedTimeline.count, 0, "wipeAccount must clear cached_timeline for target account")
        try expectEqual(survivingBookmarks, ["saved-2"], "wipeAccount must not touch other accounts")
    }
}
