import Foundation
import SQLite3

/// Resolves localized display text from the app's compiled Localizable.strings
/// while safely falling back to the Chinese source key in headless CLI tests.
func nxL(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: key, table: nil)
}

func nxLF(_ key: String, _ args: CVarArg...) -> String {
    String(format: nxL(key), locale: Locale.current, arguments: args)
}

enum ReaderLane: String, Codable, CaseIterable, Sendable {
    case recommended, following, media, saved, imported

    var title: String {
        switch self {
        case .following: return nxL("关注")
        case .recommended: return nxL("推荐")
        case .media: return nxL("媒体")
        case .saved: return nxL("收藏")
        case .imported: return nxL("导入")
        }
    }
}

struct ReaderPosition: Codable, Equatable, Sendable {
    let id: String
    let y: Double
    // Zero-based continuation depth. Positions written before this field remain readable.
    var page: Int? = nil
    // A repost has a different entry ID. Only open a detail with a known original ID.
    var postID: String? = nil

    func searchLimit(in lane: ReaderLane) -> Int {
        let depth = min(6, max(0, page ?? 0))
        switch lane {
        case .following: return min(6, max(2, depth + 1))
        case .recommended: return min(2, depth)
        default: return 0
        }
    }
}

/// Only immutable local samples use this compact representation of a cached page range.
struct ReaderWindow: Codable, Sendable {
    let newest: String
    let oldest: String
}

/// Structured cold-start snapshot row stored in `cached_timeline` (up to 100 rows per account + lane).
struct CachedTimelineSnapshot: Codable, Equatable, Sendable {
    let entryID: String
    let postID: String
    let payload: Data
    let cachedAt: Date

    init(entryID: String, postID: String, payload: Data, cachedAt: Date = Date()) {
        self.entryID = entryID
        self.postID = postID
        self.payload = payload
        self.cachedAt = cachedAt
    }
}

/// Thread-safe pooled SQLite connection shared across `ReaderDatabase` and `ReaderDatabaseActor`
/// for the same database path, eliminating dual-connection lock races while supporting WAL,
/// busy timeouts, `user_version` migrations, backup exclusion, and corruption self-healing.
final class ReaderSQLiteEngine: @unchecked Sendable {
    static let currentSchemaVersion: Int32 = 2
    private static let copyValue = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private struct FileIdentity: Equatable {
        let device: Int32
        let inode: UInt64
    }

    private final class WeakBox {
        weak var value: ReaderSQLiteEngine?
        let identity: FileIdentity?
        init(_ value: ReaderSQLiteEngine, identity: FileIdentity?) {
            self.value = value
            self.identity = identity
        }
    }

    private static let poolLock = NSLock()
    private static var pool: [String: WeakBox] = [:]

    let url: URL
    private let lock = NSLock()
    private var connection: OpaquePointer
    private let poolKey: String

    static func acquire(url: URL) throws -> ReaderSQLiteEngine {
        let normalized = url.standardizedFileURL
        let key = normalized.path
        let currentIdentity = Self.fileIdentity(at: key)

        var releaseOutsideLock: ReaderSQLiteEngine?
        poolLock.lock()
        if let box = pool[key], let existing = box.value {
            if box.identity != nil, box.identity == currentIdentity {
                poolLock.unlock()
                return existing
            }
            // Keep any stale handle alive until after poolLock.unlock() so its deinit
            // can never re-enter the non-reentrant poolLock on the same thread.
            releaseOutsideLock = existing
        }
        poolLock.unlock()
        releaseOutsideLock = nil

        let created = try ReaderSQLiteEngine(url: normalized, poolKey: key)
        let createdIdentity = Self.fileIdentity(at: key)

        var winner: ReaderSQLiteEngine = created
        poolLock.lock()
        // If another caller raced to open the same file, prefer the existing live handle.
        if let box = pool[key], let existing = box.value,
           box.identity != nil, box.identity == createdIdentity {
            winner = existing
            // Keep `created` alive until after unlock so Release -O ARC cannot drop it under poolLock.
            releaseOutsideLock = created
        } else {
            if let stale = pool[key]?.value {
                releaseOutsideLock = stale
            }
            pool[key] = WeakBox(created, identity: createdIdentity)
        }
        poolLock.unlock()
        withExtendedLifetime(releaseOutsideLock) {}
        return winner
    }

    private static func fileIdentity(at path: String) -> FileIdentity? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return FileIdentity(device: info.st_dev, inode: UInt64(info.st_ino))
    }

    private init(url: URL, poolKey: String) throws {
        self.url = url
        self.poolKey = poolKey
        Self.hardenDirectory(url.deletingLastPathComponent())
        self.connection = try Self.openConfiguredAndRecoverIfCorrupt(at: url)
        Self.hardenDatabaseFiles(at: url)
    }

    deinit {
        let key = poolKey
        Self.poolLock.lock()
        if Self.pool[key]?.value === self || Self.pool[key]?.value == nil {
            Self.pool.removeValue(forKey: key)
        }
        Self.poolLock.unlock()
        sqlite3_close_v2(connection)
    }

    private enum OpenError: Error {
        case corrupt
        case transient
    }

    private static func isCorruptionCode(_ code: Int32) -> Bool {
        let primary = code & 0xFF
        return primary == SQLITE_CORRUPT || primary == SQLITE_NOTADB || primary == SQLITE_FORMAT
    }

    private static func openConfiguredAndRecoverIfCorrupt(at url: URL) throws -> OpaquePointer {
        do {
            return try openAndMigrate(at: url)
        } catch OpenError.corrupt {
            // Self-heal only verified corrupt/truncated database files; never wipe on transient SQLITE_BUSY/IO errors.
            removeDatabaseArtifacts(at: url)
            do {
                return try openAndMigrate(at: url)
            } catch {
                throw ReaderDatabase.Failure.storage
            }
        } catch {
            throw ReaderDatabase.Failure.storage
        }
    }

    private static func openAndMigrate(at url: URL) throws -> OpaquePointer {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let openRC = sqlite3_open_v2(url.path, &db, flags, nil)
        guard openRC == SQLITE_OK, let db else {
            if let db { sqlite3_close_v2(db) }
            throw isCorruptionCode(openRC) ? OpenError.corrupt : OpenError.transient
        }

        do {
            sqlite3_busy_timeout(db, 3000)

            let currentVersion: Int32
            do {
                currentVersion = try queryInt32(db, sql: "PRAGMA user_version;")
            } catch {
                throw isCorruptionCode(sqlite3_errcode(db)) ? OpenError.corrupt : OpenError.transient
            }
            if currentVersion == 0 {
                // Must be set before creating initial tables to take effect without a full VACUUM.
                _ = sqlite3_exec(db, "PRAGMA auto_vacuum = INCREMENTAL;", nil, nil, nil)
            }
            for pragma in [
                "PRAGMA journal_mode = WAL;",
                "PRAGMA synchronous = NORMAL;",
                "PRAGMA temp_store = MEMORY;",
                "PRAGMA foreign_keys = ON;"
            ] {
                let rc = sqlite3_exec(db, pragma, nil, nil, nil)
                if rc != SQLITE_OK {
                    throw isCorruptionCode(rc) ? OpenError.corrupt : OpenError.transient
                }
            }

            // Fast structural check catches corrupt pages or non-SQLite headers immediately on open.
            let health: String
            do {
                health = try queryString(db, sql: "PRAGMA quick_check(1);")
            } catch {
                throw isCorruptionCode(sqlite3_errcode(db)) ? OpenError.corrupt : OpenError.transient
            }
            guard health.lowercased() == "ok" else {
                throw OpenError.corrupt
            }

            try migrateIfNeeded(db, from: currentVersion)
            return db
        } catch {
            let errCode = sqlite3_errcode(db)
            sqlite3_close_v2(db)
            if error is OpenError { throw error }
            throw isCorruptionCode(errCode) ? OpenError.corrupt : OpenError.transient
        }
    }

    private static func migrateIfNeeded(_ db: OpaquePointer, from version: Int32) throws {
        guard sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK else {
            throw ReaderDatabase.Failure.storage
        }
        do {
            let stateTableSQL = """
            CREATE TABLE IF NOT EXISTS reader_state (
                account TEXT NOT NULL,
                section TEXT NOT NULL,
                payload BLOB NOT NULL,
                PRIMARY KEY(account, section)
            ) WITHOUT ROWID;
            """
            guard sqlite3_exec(db, stateTableSQL, nil, nil, nil) == SQLITE_OK else {
                throw ReaderDatabase.Failure.storage
            }

            if version < 2 {
                let timelineCacheSQL = """
                CREATE TABLE IF NOT EXISTS cached_timeline (
                    account TEXT NOT NULL,
                    lane TEXT NOT NULL,
                    position INTEGER NOT NULL,
                    entry_id TEXT NOT NULL,
                    post_id TEXT NOT NULL,
                    payload BLOB NOT NULL,
                    cached_at REAL NOT NULL,
                    PRIMARY KEY(account, lane, position)
                ) WITHOUT ROWID;
                CREATE INDEX IF NOT EXISTS idx_cached_timeline_account_lane
                    ON cached_timeline(account, lane);
                """
                guard sqlite3_exec(db, timelineCacheSQL, nil, nil, nil) == SQLITE_OK else {
                    throw ReaderDatabase.Failure.storage
                }
            }

            if version < currentSchemaVersion {
                guard sqlite3_exec(db, "PRAGMA user_version = \(currentSchemaVersion);", nil, nil, nil) == SQLITE_OK else {
                    throw ReaderDatabase.Failure.storage
                }
            }
            guard sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK else {
                throw ReaderDatabase.Failure.storage
            }
        } catch {
            sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            throw error
        }
    }

    private static func removeDatabaseArtifacts(at url: URL) {
        let fm = FileManager.default
        let paths = [url.path, url.path + "-wal", url.path + "-shm"]
        for path in paths where fm.fileExists(atPath: path) {
            try? fm.removeItem(atPath: path)
        }
    }

    static func hardenDirectory(_ folder: URL) {
        var dir = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        #if os(iOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: dir.path
        )
        #endif
    }

    private static func hardenDatabaseFiles(at url: URL) {
        let fm = FileManager.default
        let candidates = [
            url,
            URL(fileURLWithPath: url.path + "-wal"),
            URL(fileURLWithPath: url.path + "-shm")
        ]
        for candidate in candidates where fm.fileExists(atPath: candidate.path) {
            var file = candidate
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? file.setResourceValues(values)
            #if os(iOS)
            try? fm.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: file.path
            )
            #endif
        }
    }

    private static func queryInt32(_ db: OpaquePointer, sql: String) throws -> Int32 {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt,
              sqlite3_step(stmt) == SQLITE_ROW else {
            throw ReaderDatabase.Failure.storage
        }
        return sqlite3_column_int(stmt, 0)
    }

    private static func queryString(_ db: OpaquePointer, sql: String) throws -> String {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt,
              sqlite3_step(stmt) == SQLITE_ROW,
              let cStr = sqlite3_column_text(stmt, 0) else {
            throw ReaderDatabase.Failure.storage
        }
        return String(cString: cStr)
    }

    var schemaVersion: Int {
        lock.lock()
        defer { lock.unlock() }
        return Int((try? Self.queryInt32(connection, sql: "PRAGMA user_version;")) ?? 0)
    }

    var journalMode: String {
        lock.lock()
        defer { lock.unlock() }
        return (try? Self.queryString(connection, sql: "PRAGMA journal_mode;")) ?? ""
    }

    func databaseFileSizeBytes() -> Int64 {
        let fm = FileManager.default
        let paths = [url.path, url.path + "-wal", url.path + "-shm"]
        var total: Int64 = 0
        for path in paths {
            if let attrs = try? fm.attributesOfItem(atPath: path),
               let size = attrs[.size] as? NSNumber {
                total += size.int64Value
            }
        }
        return total
    }

    func readData(key: ReaderDatabase.Key, account: String, lane: ReaderLane? = nil) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        let sql = "SELECT payload FROM reader_state WHERE account = ? AND section = ?"
        let stmt = try statementLocked(sql, key, account, lane)
        defer { sqlite3_finalize(stmt) }
        switch sqlite3_step(stmt) {
        case SQLITE_DONE: return nil
        case SQLITE_ROW:
            guard let bytes = sqlite3_column_blob(stmt, 0) else { throw ReaderDatabase.Failure.storage }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
        default: throw ReaderDatabase.Failure.storage
        }
    }

    func writeData(_ data: Data, key: ReaderDatabase.Key, account: String, lane: ReaderLane? = nil) throws {
        lock.lock()
        defer { lock.unlock() }
        try writeDataLocked(data, key: key, account: account, lane: lane)
    }

    private func writeDataLocked(_ data: Data, key: ReaderDatabase.Key, account: String, lane: ReaderLane? = nil) throws {
        let sql = "INSERT OR REPLACE INTO reader_state (account, section, payload) VALUES (?, ?, ?)"
        let stmt = try statementLocked(sql, key, account, lane)
        defer { sqlite3_finalize(stmt) }
        try data.withUnsafeBytes { buffer in
            guard sqlite3_bind_blob(stmt, 3, buffer.baseAddress, Int32(buffer.count), Self.copyValue) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_DONE else { throw ReaderDatabase.Failure.storage }
        }
    }

    func clearImports(account: String, remainingData: Data, emptyImportsData: Data, emptyPositionData: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        guard sqlite3_exec(connection, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else {
            throw ReaderDatabase.Failure.storage
        }
        do {
            try writeDataLocked(emptyImportsData, key: .imported, account: account)
            try writeDataLocked(remainingData, key: .bookmarks, account: account)
            try writeDataLocked(emptyPositionData, key: .position, account: account, lane: .imported)
            guard sqlite3_exec(connection, "COMMIT", nil, nil, nil) == SQLITE_OK else {
                throw ReaderDatabase.Failure.storage
            }
        } catch {
            sqlite3_exec(connection, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    func resetProgress(account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard sqlite3_exec(connection, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else {
            throw ReaderDatabase.Failure.storage
        }
        do {
            let stateSQL = "DELETE FROM reader_state WHERE account = ? AND section NOT IN ('bookmarks', 'imported', 'outbox')"
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(connection, stateSQL, -1, &stmt, nil) == SQLITE_OK,
                  sqlite3_bind_text(stmt, 1, account, -1, Self.copyValue) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_DONE else {
                throw ReaderDatabase.Failure.storage
            }
            try clearTimelineCacheLocked(account: account, lane: nil)
            guard sqlite3_exec(connection, "COMMIT", nil, nil, nil) == SQLITE_OK else {
                throw ReaderDatabase.Failure.storage
            }
        } catch {
            sqlite3_exec(connection, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    func wipeAccount(_ account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard sqlite3_exec(connection, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else {
            throw ReaderDatabase.Failure.storage
        }
        do {
            let stateSQL = "DELETE FROM reader_state WHERE account = ?"
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(connection, stateSQL, -1, &stmt, nil) == SQLITE_OK,
                  sqlite3_bind_text(stmt, 1, account, -1, Self.copyValue) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_DONE else {
                throw ReaderDatabase.Failure.storage
            }
            try clearTimelineCacheLocked(account: account, lane: nil)
            guard sqlite3_exec(connection, "COMMIT", nil, nil, nil) == SQLITE_OK else {
                throw ReaderDatabase.Failure.storage
            }
        } catch {
            sqlite3_exec(connection, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    func saveTimelineCache(
        _ items: [CachedTimelineSnapshot],
        account: String,
        lane: ReaderLane,
        limit: Int = 100
    ) throws {
        let bounded = Array(items.prefix(max(0, limit)))
        lock.lock()
        defer { lock.unlock() }
        guard sqlite3_exec(connection, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else {
            throw ReaderDatabase.Failure.storage
        }
        do {
            try clearTimelineCacheLocked(account: account, lane: lane)
            if !bounded.isEmpty {
                let insertSQL = """
                INSERT OR REPLACE INTO cached_timeline
                (account, lane, position, entry_id, post_id, payload, cached_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """
                var stmt: OpaquePointer?
                defer { sqlite3_finalize(stmt) }
                guard sqlite3_prepare_v2(connection, insertSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                    throw ReaderDatabase.Failure.storage
                }
                for (index, item) in bounded.enumerated() {
                    sqlite3_reset(stmt)
                    sqlite3_clear_bindings(stmt)
                    guard sqlite3_bind_text(stmt, 1, account, -1, Self.copyValue) == SQLITE_OK,
                          sqlite3_bind_text(stmt, 2, lane.rawValue, -1, Self.copyValue) == SQLITE_OK,
                          sqlite3_bind_int(stmt, 3, Int32(index)) == SQLITE_OK,
                          sqlite3_bind_text(stmt, 4, item.entryID, -1, Self.copyValue) == SQLITE_OK,
                          sqlite3_bind_text(stmt, 5, item.postID, -1, Self.copyValue) == SQLITE_OK,
                          sqlite3_bind_double(stmt, 7, item.cachedAt.timeIntervalSince1970) == SQLITE_OK else {
                        throw ReaderDatabase.Failure.storage
                    }
                    try item.payload.withUnsafeBytes { buffer in
                        guard sqlite3_bind_blob(stmt, 6, buffer.baseAddress, Int32(buffer.count), Self.copyValue) == SQLITE_OK,
                              sqlite3_step(stmt) == SQLITE_DONE else {
                            throw ReaderDatabase.Failure.storage
                        }
                    }
                }
            }
            guard sqlite3_exec(connection, "COMMIT", nil, nil, nil) == SQLITE_OK else {
                throw ReaderDatabase.Failure.storage
            }
        } catch {
            sqlite3_exec(connection, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    func loadTimelineCache(
        account: String,
        lane: ReaderLane,
        limit: Int = 100
    ) throws -> [CachedTimelineSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        let sql = """
        SELECT entry_id, post_id, payload, cached_at
        FROM cached_timeline
        WHERE account = ? AND lane = ?
        ORDER BY position ASC
        LIMIT ?
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK, let stmt,
              sqlite3_bind_text(stmt, 1, account, -1, Self.copyValue) == SQLITE_OK,
              sqlite3_bind_text(stmt, 2, lane.rawValue, -1, Self.copyValue) == SQLITE_OK,
              sqlite3_bind_int(stmt, 3, Int32(max(1, limit))) == SQLITE_OK else {
            throw ReaderDatabase.Failure.storage
        }
        var results: [CachedTimelineSnapshot] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_DONE:
                return results
            case SQLITE_ROW:
                guard let entryPtr = sqlite3_column_text(stmt, 0),
                      let postPtr = sqlite3_column_text(stmt, 1),
                      let blobPtr = sqlite3_column_blob(stmt, 2) else {
                    throw ReaderDatabase.Failure.storage
                }
                let entryID = String(cString: entryPtr)
                let postID = String(cString: postPtr)
                let payload = Data(bytes: blobPtr, count: Int(sqlite3_column_bytes(stmt, 2)))
                let timestamp = sqlite3_column_double(stmt, 3)
                results.append(CachedTimelineSnapshot(
                    entryID: entryID,
                    postID: postID,
                    payload: payload,
                    cachedAt: Date(timeIntervalSince1970: timestamp)
                ))
            default:
                throw ReaderDatabase.Failure.storage
            }
        }
    }

    func clearTimelineCache(account: String, lane: ReaderLane? = nil) throws {
        lock.lock()
        defer { lock.unlock() }
        try clearTimelineCacheLocked(account: account, lane: lane)
    }

    func clearAllTimelineCaches() throws {
        lock.lock()
        defer { lock.unlock() }
        guard sqlite3_exec(connection, "DELETE FROM cached_timeline;", nil, nil, nil) == SQLITE_OK else {
            throw ReaderDatabase.Failure.storage
        }
    }

    private func clearTimelineCacheLocked(account: String, lane: ReaderLane?) throws {
        let sql = lane == nil
            ? "DELETE FROM cached_timeline WHERE account = ?"
            : "DELETE FROM cached_timeline WHERE account = ? AND lane = ?"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK, let stmt,
              sqlite3_bind_text(stmt, 1, account, -1, Self.copyValue) == SQLITE_OK else {
            throw ReaderDatabase.Failure.storage
        }
        if let lane {
            guard sqlite3_bind_text(stmt, 2, lane.rawValue, -1, Self.copyValue) == SQLITE_OK else {
                throw ReaderDatabase.Failure.storage
            }
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw ReaderDatabase.Failure.storage
        }
    }

    func checkpointWALPassive() {
        lock.lock()
        defer { lock.unlock() }
        _ = sqlite3_wal_checkpoint_v2(connection, nil, SQLITE_CHECKPOINT_PASSIVE, nil, nil)
    }

    func checkpointAndVacuum() throws {
        lock.lock()
        defer { lock.unlock() }
        guard sqlite3_exec(connection, "PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil) == SQLITE_OK else {
            throw ReaderDatabase.Failure.storage
        }
        _ = sqlite3_exec(connection, "PRAGMA incremental_vacuum;", nil, nil, nil)
        Self.hardenDatabaseFiles(at: url)
    }

    private func statementLocked(_ sql: String, _ key: ReaderDatabase.Key, _ account: String, _ lane: ReaderLane?) throws -> OpaquePointer {
        let section = lane.map { "\(key.rawValue).\($0.rawValue)" } ?? key.rawValue
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK, let stmt,
              sqlite3_bind_text(stmt, 1, account, -1, Self.copyValue) == SQLITE_OK,
              sqlite3_bind_text(stmt, 2, section, -1, Self.copyValue) == SQLITE_OK else {
            sqlite3_finalize(stmt)
            throw ReaderDatabase.Failure.storage
        }
        return stmt
    }
}

/// Off-main-thread SQLite actor with 300ms debounced write coalescing for drafts & reading positions
/// and structured `cached_timeline` read/write support for `<300ms` cold-start rendering.
actor ReaderDatabaseActor {
    private struct DebounceKey: Hashable {
        let key: ReaderDatabase.Key
        let account: String
        let lane: ReaderLane?
    }

    private struct PendingWrite {
        let data: Data
        let task: Task<Void, Never>
    }

    private let engine: ReaderSQLiteEngine
    private var pendingDebounced: [DebounceKey: PendingWrite] = [:]

    init(engine: ReaderSQLiteEngine) {
        self.engine = engine
    }

    init(url: URL) throws {
        self.engine = try ReaderSQLiteEngine.acquire(url: url)
    }

    static func open() throws -> ReaderDatabaseActor {
        let url = try ReaderDatabase.defaultDatabaseURL()
        return try ReaderDatabaseActor(url: url)
    }

    func read<T: Decodable & Sendable>(_ key: ReaderDatabase.Key, account: String, lane: ReaderLane? = nil) throws -> T? {
        let debounceKey = DebounceKey(key: key, account: account, lane: lane)
        if let pending = pendingDebounced[debounceKey] {
            return try JSONDecoder().decode(T?.self, from: pending.data)
        }
        guard let data = try engine.readData(key: key, account: account, lane: lane) else { return nil }
        return try JSONDecoder().decode(T?.self, from: data)
    }

    func write<T: Encodable & Sendable>(_ value: T, key: ReaderDatabase.Key, account: String, lane: ReaderLane? = nil) throws {
        let debounceKey = DebounceKey(key: key, account: account, lane: lane)
        pendingDebounced.removeValue(forKey: debounceKey)?.task.cancel()
        let data = try JSONEncoder().encode(value)
        try engine.writeData(data, key: key, account: account, lane: lane)
    }

    /// Coalesces high-frequency writes (such as composer draft edits or scroll anchors) onto the
    /// background actor after `delayNanoseconds` (default 300ms) so the main thread never blocks on fsync.
    func writeDebounced<T: Encodable & Sendable>(
        _ value: T,
        key: ReaderDatabase.Key,
        account: String,
        lane: ReaderLane? = nil,
        delayNanoseconds: UInt64 = 300_000_000
    ) throws {
        let data = try JSONEncoder().encode(value)
        let debounceKey = DebounceKey(key: key, account: account, lane: lane)
        pendingDebounced[debounceKey]?.task.cancel()
        let task = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: delayNanoseconds) } catch { return }
            await self?.commitDebounced(for: debounceKey, expectedData: data)
        }
        pendingDebounced[debounceKey] = PendingWrite(data: data, task: task)
    }

    private func commitDebounced(for debounceKey: DebounceKey, expectedData: Data) {
        guard let entry = pendingDebounced[debounceKey], entry.data == expectedData else { return }
        pendingDebounced.removeValue(forKey: debounceKey)
        try? engine.writeData(entry.data, key: debounceKey.key, account: debounceKey.account, lane: debounceKey.lane)
    }

    /// Flushes all queued debounced writes immediately (e.g. on background transition or before submit).
    func flushDebouncedWrites() {
        let entries = pendingDebounced
        pendingDebounced.removeAll()
        for (debounceKey, entry) in entries {
            entry.task.cancel()
            try? engine.writeData(entry.data, key: debounceKey.key, account: debounceKey.account, lane: debounceKey.lane)
        }
    }

    func saveTimelineCache(
        _ items: [CachedTimelineSnapshot],
        account: String,
        lane: ReaderLane,
        limit: Int = 100
    ) throws {
        try engine.saveTimelineCache(items, account: account, lane: lane, limit: limit)
    }

    func loadTimelineCache(
        account: String,
        lane: ReaderLane,
        limit: Int = 100
    ) throws -> [CachedTimelineSnapshot] {
        try engine.loadTimelineCache(account: account, lane: lane, limit: limit)
    }

    func clearTimelineCache(account: String, lane: ReaderLane? = nil) throws {
        try engine.clearTimelineCache(account: account, lane: lane)
    }

    func clearAllTimelineCaches() throws {
        try engine.clearAllTimelineCaches()
    }

    func wipeAccount(_ account: String) throws {
        let matchingKeys = pendingDebounced.keys.filter { $0.account == account }
        for key in matchingKeys {
            pendingDebounced.removeValue(forKey: key)?.task.cancel()
        }
        try engine.wipeAccount(account)
    }

    func checkpointWALPassive() {
        flushDebouncedWrites()
        engine.checkpointWALPassive()
    }

    func checkpointAndVacuum() throws {
        flushDebouncedWrites()
        try engine.checkpointAndVacuum()
    }

    func databaseFileSizeBytes() -> Int64 {
        engine.databaseFileSizeBytes()
    }
}

/// Small, independent records backed by a pooled WAL-mode SQLite engine shared across callers.
/// Existing synchronous APIs remain source-compatible while `asyncEngine` exposes off-main-thread
/// actor operations, 300ms debounced draft writes, and structured cold-start timeline caching.
@MainActor
final class ReaderDatabase {
    enum Key: String, Hashable, Sendable {
        case epoch, bookmarks, lane, window, imported, position, progress, outbox, searches, pinnedLists
    }
    enum Failure: Error { case storage }

    private let engine: ReaderSQLiteEngine
    lazy var asyncEngine: ReaderDatabaseActor = ReaderDatabaseActor(engine: engine)

    nonisolated static func currentDatabaseSizeBytes() -> Int64 {
        guard let url = try? defaultDatabaseURL() else { return 0 }
        let fm = FileManager.default
        var total: Int64 = 0
        for path in [url.path, url.path + "-wal", url.path + "-shm"] {
            if let attrs = try? fm.attributesOfItem(atPath: path),
               let size = attrs[.size] as? NSNumber {
                total += size.int64Value
            }
        }
        return total
    }

    static func clearAllTimelineCachesAsync() async {
        guard let db = try? open() else { return }
        try? await db.asyncEngine.clearAllTimelineCaches()
        try? await db.asyncEngine.checkpointAndVacuum()
    }

    nonisolated static func defaultDatabaseURL() throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: true)
        let folder = root.appendingPathComponent("NXNativeReader", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        ReaderSQLiteEngine.hardenDirectory(folder)
        return folder.appendingPathComponent("reader.sqlite")
    }

    static func open() throws -> ReaderDatabase {
        return try ReaderDatabase(url: try defaultDatabaseURL())
    }

    init(url: URL) throws {
        self.engine = try ReaderSQLiteEngine.acquire(url: url)
    }

    var schemaVersion: Int { engine.schemaVersion }
    var journalMode: String { engine.journalMode }

    func databaseFileSizeBytes() -> Int64 {
        engine.databaseFileSizeBytes()
    }

    func read<T: Decodable>(_ key: Key, account: String, lane: ReaderLane? = nil) throws -> T? {
        guard let data = try engine.readData(key: key, account: account, lane: lane) else { return nil }
        return try JSONDecoder().decode(T?.self, from: data)
    }

    func write<T: Encodable>(_ value: T, key: Key, account: String, lane: ReaderLane? = nil) throws {
        let data = try JSONEncoder().encode(value)
        try engine.writeData(data, key: key, account: account, lane: lane)
    }

    func writeDebounced<T: Encodable & Sendable>(
        _ value: T,
        key: Key,
        account: String,
        lane: ReaderLane? = nil,
        delayNanoseconds: UInt64 = 300_000_000
    ) {
        let actor = asyncEngine
        Task {
            try? await actor.writeDebounced(value, key: key, account: account, lane: lane, delayNanoseconds: delayNanoseconds)
        }
    }

    func flushDebouncedWrites() async {
        await asyncEngine.flushDebouncedWrites()
    }

    func checkpointWALPassive() async {
        await asyncEngine.checkpointWALPassive()
    }

    func saveTimelineCache(
        _ items: [CachedTimelineSnapshot],
        account: String,
        lane: ReaderLane,
        limit: Int = 100
    ) throws {
        try engine.saveTimelineCache(items, account: account, lane: lane, limit: limit)
    }

    func loadTimelineCache(
        account: String,
        lane: ReaderLane,
        limit: Int = 100
    ) throws -> [CachedTimelineSnapshot] {
        try engine.loadTimelineCache(account: account, lane: lane, limit: limit)
    }

    func clearTimelineCache(account: String, lane: ReaderLane? = nil) throws {
        try engine.clearTimelineCache(account: account, lane: lane)
    }

    func clearAllTimelineCaches() throws {
        try engine.clearAllTimelineCaches()
    }

    func clearImports(account: String, remaining: [String]) throws {
        let emptyImports = try JSONEncoder().encode([ReaderImport]())
        let remainingData = try JSONEncoder().encode(remaining)
        let emptyPosition = try JSONEncoder().encode(Optional<ReaderPosition>.none)
        try engine.clearImports(
            account: account,
            remainingData: remainingData,
            emptyImportsData: emptyImports,
            emptyPositionData: emptyPosition
        )
    }

    func resetProgress(account: String) throws {
        try engine.resetProgress(account: account)
    }

    func wipeAccount(_ account: String) throws {
        try engine.wipeAccount(account)
    }

    func checkpointAndVacuum() throws {
        try engine.checkpointAndVacuum()
    }
}
