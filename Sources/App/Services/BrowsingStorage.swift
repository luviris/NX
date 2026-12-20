import Foundation

struct ReadingPositionBuffer {
    private var owner: UUID?
    private var spots = [String: NXReadingSpot]()

    mutating func put(_ spot: NXReadingSpot, lane: String, owner: UUID) {
        if self.owner != owner { clear() }
        self.owner = owner
        spots[lane] = spot
    }

    mutating func take(for account: UUID) -> [String: NXReadingSpot] {
        guard owner == account else { return [:] }
        defer { clear() }
        return spots
    }

    mutating func remove(_ lane: String) { spots[lane] = nil }
    mutating func clear() { spots.removeAll(); owner = nil }
}

/// Serial I/O keeps the existing history/snapshot format. In production (`UserDefaults.standard`),
/// large arrays are migrated to backup-excluded atomic JSON files in Application Support to avoid
/// iOS cfprefsd's 4 MB preference limit; custom test suites stay isolated in UserDefaults.
final class BrowsingStorage: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.nx.browsing.storage", qos: .userInitiated)
    private let defaults: UserDefaults
    private let storageDirectory: URL?
    private let lock = NSLock()
    private var revisions = [String: UInt64]()

    init(defaults: UserDefaults = .standard, storageDirectory: URL? = nil) {
        self.defaults = defaults
        if let storageDirectory {
            self.storageDirectory = storageDirectory
        } else if defaults === UserDefaults.standard {
            self.storageDirectory = Self.defaultStorageDirectory()
        } else {
            self.storageDirectory = nil
        }
    }

    private static func defaultStorageDirectory() -> URL? {
        let fm = FileManager.default
        guard let base = try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return nil }
        return base.appendingPathComponent("NX/BrowsingStorage", isDirectory: true)
    }

    private func fileURL(for key: String) -> URL? {
        storageDirectory?.appendingPathComponent("\(key).json", isDirectory: false)
    }

    private func history(_ owner: UUID) -> String { "nx.history.account.v1.\(owner.uuidString)" }
    private func snapshots(_ owner: UUID) -> String { "nx.home.snapshots.account.v1.\(owner.uuidString)" }
    private func progress(_ owner: UUID) -> String { "nx.history.progress.v1.\(owner.uuidString)" }

    private struct Progress: Codable {
        let item: UUID
        let clip: String
        let position: Double
        let duration: Double
        let completed: Bool
        let date: Date
    }

    private func read<T: Decodable>(_ key: String) -> [T] {
        if let url = fileURL(for: key), let data = try? Data(contentsOf: url) {
            return (try? JSONDecoder().decode([T].self, from: data)) ?? []
        }
        guard let legacyData = defaults.data(forKey: key) else { return [] }
        let decoded = (try? JSONDecoder().decode([T].self, from: legacyData)) ?? []
        if let url = fileURL(for: key), !decoded.isEmpty {
            if writeAtomicFile(legacyData, to: url) {
                defaults.removeObject(forKey: key)
            }
        }
        return decoded
    }

    @discardableResult
    private func writeAtomicFile(_ data: Data, to url: URL) -> Bool {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var dirURL = dir
            var dirValues = URLResourceValues()
            dirValues.isExcludedFromBackup = true
            try? dirURL.setResourceValues(dirValues)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var fileURL = url
            var fileValues = URLResourceValues()
            fileValues.isExcludedFromBackup = true
            try? fileURL.setResourceValues(fileValues)
            return true
        } catch {
            return false
        }
    }

    func load(_ owner: UUID, completion: @escaping @MainActor ([HistoryItem], [HomeFeedSnapshot]) -> Void) {
        queue.async { [self] in
            var records: [HistoryItem] = read(history(owner))
            let saved: [HomeFeedSnapshot] = read(snapshots(owner))
            let updates: [Progress] = read(progress(owner))
            let byItem = Dictionary(grouping: updates, by: \.item)
            for i in records.indices {
                guard let changes = byItem[records[i].id], var clips = records[i].clips else { continue }
                for change in changes {
                    guard let j = clips.firstIndex(where: { $0.id == change.clip }) else { continue }
                    var clip = clips.remove(at: j)
                    clip.position = change.position
                    clip.duration = change.duration
                    clip.completed = change.completed
                    clip.playedAt = change.date
                    clips.insert(clip, at: 0)
                }
                records[i].mergeClips(clips, selection: nil)
            }
            let result = records
            DispatchQueue.main.async { completion(result, saved) }
        }
    }

    // A clear may arrive during encoding. Only the short commit shares its lock.
    private func version(_ key: String, advance: Bool) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        if advance { revisions[key, default: 0] &+= 1 }
        return revisions[key, default: 0]
    }

    private func commit(_ data: Data, key: String, versionKey: String, revision: UInt64, remove: String? = nil) {
        lock.lock()
        let isCurrent = revisions[versionKey, default: 0] == revision
        lock.unlock()
        guard isCurrent else { return }
        if let url = fileURL(for: key) {
            if writeAtomicFile(data, to: url) {
                defaults.removeObject(forKey: key)
            }
            if let remove {
                if let removeURL = fileURL(for: remove) {
                    try? FileManager.default.removeItem(at: removeURL)
                }
                defaults.removeObject(forKey: remove)
            }
        } else {
            lock.lock()
            defer { lock.unlock() }
            guard revisions[versionKey, default: 0] == revision else { return }
            defaults.set(data, forKey: key)
            if let remove { defaults.removeObject(forKey: remove) }
        }
    }

    func saveHistory(_ items: [HistoryItem], for owner: UUID) {
        guard !items.isEmpty else { clearHistory(owner); return }
        let key = history(owner)
        let revision = version(key, advance: true)
        queue.async { [self] in
            guard version(key, advance: false) == revision,
                  let data = try? JSONEncoder().encode(items) else { return }
            commit(data, key: key, versionKey: key, revision: revision, remove: progress(owner))
        }
    }

    func saveProgress(_ clip: NXClip, mark: NXPlaybackMark) {
        let key = history(mark.owner)
        let revision = version(key, advance: false)
        queue.async { [self] in
            guard version(key, advance: false) == revision else { return }
            let journal = progress(mark.owner)
            var updates: [Progress] = read(journal)
            updates.removeAll { $0.item == mark.itemID && $0.clip == mark.clipID }
            updates.append(Progress(item: mark.itemID, clip: mark.clipID, position: clip.position,
                                    duration: clip.duration, completed: clip.completed, date: clip.playedAt))
            guard let data = try? JSONEncoder().encode(updates) else { return }
            commit(data, key: journal, versionKey: key, revision: revision)
        }
    }

    func saveSnapshots(_ items: [HomeFeedSnapshot], for owner: UUID) {
        let key = snapshots(owner)
        let revision = version(key, advance: true)
        queue.async { [self] in
            guard version(key, advance: false) == revision,
                  let data = try? JSONEncoder().encode(items) else { return }
            commit(data, key: key, versionKey: key, revision: revision)
        }
    }

    private func invalidate(_ key: String, also: String? = nil) {
        lock.lock()
        revisions[key, default: 0] &+= 1
        lock.unlock()
        defaults.removeObject(forKey: key)
        if let also { defaults.removeObject(forKey: also) }
        let keyURL = fileURL(for: key)
        let alsoURL = also.flatMap { fileURL(for: $0) }
        queue.async {
            if let keyURL { try? FileManager.default.removeItem(at: keyURL) }
            if let alsoURL { try? FileManager.default.removeItem(at: alsoURL) }
        }
    }
    func clearHistory(_ owner: UUID) { invalidate(history(owner), also: progress(owner)) }
    func clearSnapshots(_ owner: UUID) { invalidate(snapshots(owner)) }

    func afterWrites(_ completion: @escaping @MainActor () -> Void) {
        queue.async { DispatchQueue.main.async { completion() } }
    }

    /// Visits arriving during a cold load keep their IDs (the player may already
    /// hold a mark) and take precedence over stale metadata on disk.
    static func merge(_ pending: [HistoryItem], over stored: [HistoryItem], limit: Int) -> [HistoryItem] {
        guard !pending.isEmpty else { return Array(stored.prefix(limit)) }
        var byKey = [String: HistoryItem]()
        for item in stored { byKey[NXRecordPolicy.key(item.url)] = item }
        var fresh = pending
        for i in fresh.indices {
            guard let prior = byKey.removeValue(forKey: NXRecordPolicy.key(fresh[i].url)) else { continue }
            fresh[i].fillMissingDetails(from: prior)
            guard var clips = prior.clips else { continue }
            for selected in (fresh[i].clips ?? []).reversed() {
                clips = NXClip.selecting(selected, in: clips)
                if selected.position > 0 || selected.completed { clips[0] = selected }
            }
            fresh[i].mergeClips(clips, selection: nil)
        }
        fresh += stored.filter { byKey[NXRecordPolicy.key($0.url)] != nil }
        return Array(fresh.prefix(limit))
    }
}
