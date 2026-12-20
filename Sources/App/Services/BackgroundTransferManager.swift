import Foundation
import CryptoKit
import UIKit

struct TransferProgressUpdate: Sendable {
    let fraction: Double          // -1 when total size is unknown (chunked response), else 0.0...1.0
    let bytesCompleted: Int64
    let bytesExpected: Int64
}

struct BackgroundDownloadHTTPError: Error, Equatable {
    let statusCode: Int
}

enum BackgroundTransferStorageError: LocalizedError, Equatable {
    case insufficientDiskSpace(availableBytes: Int64, requiredBytes: Int64)

    var errorDescription: String? {
        switch self {
        case .insufficientDiskSpace(let available, let required):
            let availMB = max(0, available / (1024 * 1024))
            let reqMB = max(1, (required + 1024 * 1024 - 1) / (1024 * 1024))
            return "设备可用存储空间不足（剩余约 \(availMB) MB，至少需要 \(reqMB) MB），请清理空间后再试。"
        }
    }
}

/// Delegate-backed `URLSessionConfiguration.background` transfer engine.
///
/// Why this fixes both the "0% stuck" bug and iOS background kills:
/// 1. Standard `URLSession.download(for:delegate:)` only accepts `URLSessionTaskDelegate` and NEVER fires
///    `URLSessionDownloadDelegate.didWriteData`, leaving UI progress frozen at 0% until completion.
///    Using a dedicated delegate-driven `URLSession` fires real-time `didWriteData` and `didSendBodyData` callbacks!
/// 2. `URLSessionConfiguration.background` delegates long-running downloads and Google Drive file uploads directly
///    to iOS's `nsurlsessiond` system daemon so transfers continue reliably even when the user locks the screen
///    or switches to another app for minutes, waking NX via `handleEventsForBackgroundURLSession` upon completion.
final class BackgroundTransferManager: NSObject, URLSessionDownloadDelegate, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = BackgroundTransferManager()
    static let recoveryDidChange = Notification.Name("nx.mediaTransferRecovery.changed")

    private struct DownloadJob {
        let onProgress: @MainActor (TransferProgressUpdate) -> Void
        let continuation: CheckedContinuation<(URL, URLResponse), Error>
        var lastEmitTime: CFAbsoluteTime = 0
        var lastEmittedFraction: Double = -1
        var movedFileURL: URL?
        var moveError: Error?
    }

    private struct UploadJob {
        let onProgress: @MainActor (TransferProgressUpdate) -> Void
        let continuation: CheckedContinuation<(Data, URLResponse), Error>
        var lastEmitTime: CFAbsoluteTime = 0
        var lastEmittedFraction: Double = -1
        var maxBytesSent: Int64 = 0
        var responseBuffer = Data()
    }

    private struct UploadDaemonFallbackError: Error {
        let underlying: Error
    }

    private struct TaskKey: Hashable {
        let sessionID: String
        let taskID: Int
    }

    private let lock = NSLock()
    private let persistenceQueue = DispatchQueue(label: "org.nx.backgroundTransfer.persistence", qos: .utility)
    private var sessionsByIdentifier: [String: URLSession] = [:]
    private var sessionLastUsedAt: [String: Date] = [:]
    private var sessionReservations: [String: Int] = [:]
    private var invalidatingSessionIDs: Set<String> = []
    private var downloadJobs: [TaskKey: DownloadJob] = [:]
    private var uploadJobs: [TaskKey: UploadJob] = [:]
    private var activeTasks: [TaskKey: URLSessionTask] = [:]
    private var activeStagedPaths: Set<String> = []
    private var systemCompletionHandlers: [String: () -> Void] = [:]
    private var replayOnlyProxySessions: Set<String> = []
    private var foregroundFallbackUntil: Date?
    private let currentProcessSuffix = UUID().uuidString.lowercased()
    private let journalKey = "nx.mediaTransferRecovery.system.v1"
    private var journal: [UUID: MediaSystemTransfer] = [:]
    private var journalRevision: UInt64 = 0
    private var lastPersistedRevision: UInt64 = 0
    private let stagingDirectory: URL
    private let maxCachedBackgroundSessions = 8
    private static let defaultFallbackCooldown: TimeInterval = 15 * 60
    private static let minimumDownloadFreeBytes: Int64 = 50 * 1024 * 1024
    private static let minimumUploadFreeBytes: Int64 = 32 * 1024 * 1024
    private static let orphanMaxAge: TimeInterval = 24 * 60 * 60
    private static let unreferencedGraceAge: TimeInterval = 10 * 60
    private static let staleTerminalJournalAge: TimeInterval = 7 * 24 * 60 * 60

    private override init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        var dir = support.appendingPathComponent("NXManagedTransfers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        self.stagingDirectory = dir
        super.init()
        if let data = UserDefaults.standard.data(forKey: journalKey),
           let saved = try? JSONDecoder().decode([UUID: MediaSystemTransfer].self, from: data) {
            journal = saved
        }
    }

    private func nextJournalSnapshotLocked() -> ([UUID: MediaSystemTransfer], UInt64) {
        journalRevision &+= 1
        return (journal, journalRevision)
    }

    private func enqueueJournalPersist(_ snapshot: ([UUID: MediaSystemTransfer], UInt64)) {
        let (entries, revision) = snapshot
        let key = journalKey
        persistenceQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let shouldSkip = revision < self.lastPersistedRevision
            if !shouldSkip { self.lastPersistedRevision = revision }
            self.lock.unlock()
            guard !shouldSkip else { return }
            if let data = try? JSONEncoder().encode(entries) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    /// Synchronously flushes any pending journal writes (e.g., when transitioning to background).
    func flushJournal() {
        lock.lock()
        let snapshot = nextJournalSnapshotLocked()
        lock.unlock()
        let (entries, revision) = snapshot
        let key = journalKey
        persistenceQueue.sync {
            self.lock.lock()
            let shouldSkip = revision < self.lastPersistedRevision
            if !shouldSkip { self.lastPersistedRevision = revision }
            self.lock.unlock()
            guard !shouldSkip else { return }
            if let data = try? JSONEncoder().encode(entries) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    private func registerRecoveryLocked(
        _ context: MediaTransferRecoveryContext?, stage: MediaSystemTransfer.Stage, id: UUID,
        sessionID: String, task: URLSessionTask, fileExtension: String? = nil
    ) -> ([UUID: MediaSystemTransfer], UInt64)? {
        guard let context else { return nil }
        let entry = MediaSystemTransfer(
            id: id, recordID: context.recordID, attemptID: context.attemptID, stage: stage,
            sessionID: sessionID, taskID: task.taskIdentifier, startedAt: Date(), stagedExtension: fileExtension
        )
        task.taskDescription = entry.taskDescription
        journal[id] = entry
        return nextJournalSnapshotLocked()
    }

    private func recoveryEntryLocked(for key: TaskKey, task: URLSessionTask) -> MediaSystemTransfer? {
        guard let description = task.taskDescription, description.hasPrefix("NXTransfer-v1:"),
              let id = UUID(uuidString: String(description.dropFirst("NXTransfer-v1:".count))),
              let entry = journal[id], entry.matches(sessionID: key.sessionID, taskID: key.taskID, description: description) else {
            return nil
        }
        return entry
    }

    private func systemJournal() -> [MediaSystemTransfer] {
        lock.lock()
        defer { lock.unlock() }
        return journal.values.sorted { $0.startedAt < $1.startedAt }
    }

    private static func safeExtension(_ raw: String?) -> String {
        let ext = raw?.lowercased() ?? ""
        return ["mp4", "mov", "m4v", "webm", "ts"].contains(ext) ? ext : "mp4"
    }

    private func stagedURL(id: UUID, stage: MediaSystemTransfer.Stage, fileExtension: String?) -> URL {
        stagingDirectory.appendingPathComponent("\(stage.rawValue)_\(id.uuidString)")
            .appendingPathExtension(Self.safeExtension(fileExtension))
    }

    private func recoveryFileSize(_ file: URL) -> Int64 {
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return 0 }
        return Int64(values.fileSize ?? 0)
    }

    func localRecoveryFile(for entry: MediaSystemTransfer) -> URL? {
        guard entry.stage == .download, entry.outcome == .completed else { return nil }
        let file = stagedURL(id: entry.id, stage: .download, fileExtension: entry.stagedExtension)
        return recoveryFileSize(file) > 0 ? file : nil
    }

    func currentRecoveryTasks() -> [MediaSystemTransfer] { systemJournal() }

    private func tasks(in session: URLSession) async -> [URLSessionTask] {
        await withCheckedContinuation { continuation in
            session.getAllTasks { continuation.resume(returning: $0) }
        }
    }

    private func markMissing(_ id: UUID) {
        var snapshot: ([UUID: MediaSystemTransfer], UInt64)?
        lock.lock()
        if var entry = journal[id], entry.outcome == .pending {
            entry.outcome = .missing
            journal[id] = entry
            snapshot = nextJournalSnapshotLocked()
        }
        lock.unlock()
        if let snapshot { enqueueJournalPersist(snapshot) }
    }

    /// Reattach the existing daemon sessions; do not recreate requests from saved URLs.
    func reconcileRecoveryTasks() async -> [MediaSystemTransfer] {
        let pending = systemJournal().filter { $0.outcome == .pending }
        for (sessionID, entries) in Dictionary(grouping: pending, by: \.sessionID) {
            guard !Task.isCancelled else { break }
            let session = reconnectBackgroundSession(identifier: sessionID)
            let first = await tasks(in: session)
            guard !Task.isCancelled else { break }
            let missing = entries.filter { entry in
                !first.contains { entry.matches(sessionID: sessionID, taskID: $0.taskIdentifier, description: $0.taskDescription) }
            }
            guard !missing.isEmpty else { continue }
            // A delegate callback may already be queued while the last task disappears.
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return systemJournal() }
            let again = await tasks(in: session)
            guard !Task.isCancelled else { break }
            for entry in missing where !again.contains(where: {
                entry.matches(sessionID: sessionID, taskID: $0.taskIdentifier, description: $0.taskDescription)
            }) { markMissing(entry.id) }
        }
        pruneStaleTerminalJournalEntries()
        _ = cleanupOrphanedStagedFiles()
        return systemJournal()
    }

    private func pruneStaleTerminalJournalEntries(now: Date = Date()) {
        var snapshot: ([UUID: MediaSystemTransfer], UInt64)?
        lock.lock()
        let staleIDs = journal.values.compactMap { entry -> UUID? in
            guard entry.outcome != .pending else { return nil }
            let age = now.timeIntervalSince(entry.startedAt)
            guard age >= Self.staleTerminalJournalAge else { return nil }
            if entry.stage == .download && entry.outcome == .completed {
                let file = stagedURL(id: entry.id, stage: .download, fileExtension: entry.stagedExtension)
                if FileManager.default.fileExists(atPath: file.path) { return nil }
            }
            return entry.id
        }
        if !staleIDs.isEmpty {
            for id in staleIDs { journal.removeValue(forKey: id) }
            snapshot = nextJournalSnapshotLocked()
        }
        lock.unlock()
        if let snapshot { enqueueJournalPersist(snapshot) }
    }

    /// Removes orphaned files inside `Application Support/NXManagedTransfers` that are no longer
    /// referenced by any live transfer or active recovery journal entry.
    @discardableResult
    func cleanupOrphanedStagedFiles(
        maxAge: TimeInterval = BackgroundTransferManager.orphanMaxAge,
        includeRecentUnreferenced: Bool = false,
        now: Date = Date()
    ) -> Int {
        lock.lock()
        var protectedPaths = activeStagedPaths
        for entry in journal.values {
            let keep = entry.outcome == .pending || (entry.stage == .download && entry.outcome == .completed)
            if keep {
                let path = stagedURL(id: entry.id, stage: entry.stage, fileExtension: entry.stagedExtension).standardizedFileURL.path
                protectedPaths.insert(path)
            }
        }
        let hasLiveJobs = !downloadJobs.isEmpty || !uploadJobs.isEmpty
        lock.unlock()

        return Self.sweepOrphanedFiles(
            in: stagingDirectory,
            protectedPaths: protectedPaths,
            maxAge: maxAge,
            unreferencedGraceAge: (includeRecentUnreferenced || !hasLiveJobs) ? 0 : Self.unreferencedGraceAge,
            now: now
        )
    }

    /// Pure directory sweep helper so both runtime reconciliation and offline tests exercise the exact same policy.
    @discardableResult
    static func sweepOrphanedFiles(
        in directory: URL,
        protectedPaths: Set<String>,
        maxAge: TimeInterval = BackgroundTransferManager.orphanMaxAge,
        unreferencedGraceAge: TimeInterval = 0,
        now: Date = Date()
    ) -> Int {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var removed = 0
        for fileURL in contents {
            let normalizedPath = fileURL.standardizedFileURL.path
            if protectedPaths.contains(normalizedPath) { continue }
            guard let values = try? fileURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .creationDateKey]
            ), values.isRegularFile == true, values.isSymbolicLink != true else {
                continue
            }
            let modifiedAt = values.contentModificationDate ?? values.creationDate ?? .distantPast
            let age = max(0, now.timeIntervalSince(modifiedAt))
            if age >= maxAge || age >= unreferencedGraceAge {
                if (try? fm.removeItem(at: fileURL)) != nil {
                    removed += 1
                }
            }
        }
        return removed
    }

    /// Returns total disk bytes currently occupied by `NXManagedTransfers` staging files.
    func stagedDirectoryBytes() async -> Int64 {
        let dir = stagingDirectory
        return await Task.detached(priority: .utility) {
            Self.directoryByteSize(at: dir)
        }.value
    }

    static func directoryByteSize(at directory: URL) -> Int64 {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for url in contents {
            if let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }

    func discardRecovery(_ context: MediaTransferRecoveryContext, cancelPending: Bool = false) {
        var snapshot: ([UUID: MediaSystemTransfer], UInt64)?
        lock.lock()
        let entries = journal.values.filter { $0.matches(context) }
        for entry in entries { journal.removeValue(forKey: entry.id) }
        if !entries.isEmpty { snapshot = nextJournalSnapshotLocked() }
        lock.unlock()
        if let snapshot { enqueueJournalPersist(snapshot) }

        for entry in entries {
            if cancelPending && (entry.outcome == .pending || entry.outcome == .missing) {
                let key = TaskKey(sessionID: entry.sessionID, taskID: entry.taskID)
                cancelTask(key: key)
                let session = reconnectBackgroundSession(identifier: entry.sessionID)
                session.getAllTasks { tasks in
                    tasks.first(where: {
                        entry.matches(sessionID: entry.sessionID, taskID: $0.taskIdentifier, description: $0.taskDescription)
                    })?.cancel()
                }
            }
            try? FileManager.default.removeItem(at: stagedURL(id: entry.id, stage: entry.stage, fileExtension: entry.stagedExtension))
        }
    }

    /// Called by `NXAppDelegate.application(_:handleEventsForBackgroundURLSession:completionHandler:)`.
    func handleBackgroundEvents(identifier: String, completionHandler: @escaping () -> Void) {
        lock.lock()
        systemCompletionHandlers[identifier] = completionHandler
        let needsReconnect = (sessionsByIdentifier[identifier] == nil)
        lock.unlock()

        if needsReconnect {
            // Reconnect the background session with the exact identifier so iOS delivers pending events
            _ = reconnectBackgroundSession(identifier: identifier)
        }
    }

    func markBackgroundDaemonUnavailable(cooldown: TimeInterval = BackgroundTransferManager.defaultFallbackCooldown, now: Date = Date()) {
        lock.lock()
        let nextUntil = now.addingTimeInterval(max(0, cooldown))
        if let current = foregroundFallbackUntil {
            foregroundFallbackUntil = max(current, nextUntil)
        } else {
            foregroundFallbackUntil = nextUntil
        }
        lock.unlock()
    }

    func resetForegroundFallback() {
        lock.lock()
        foregroundFallbackUntil = nil
        lock.unlock()
    }

    var isUsingForegroundFallback: Bool {
        shouldUseForegroundSession()
    }

    func shouldUseForegroundSession(now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let until = foregroundFallbackUntil else { return false }
        if now >= until {
            foregroundFallbackUntil = nil
            return false
        }
        return true
    }

    private func ensureSufficientDiskSpace(minimumBytes: Int64) throws {
        try ensureStagingDirectory()
        let probeURL = stagingDirectory
        if let values = try? probeURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
            let available: Int64? = values.volumeAvailableCapacityForImportantUsage
                ?? values.volumeAvailableCapacity.map(Int64.init)
            if let available, available < minimumBytes {
                throw BackgroundTransferStorageError.insufficientDiskSpace(
                    availableBytes: available,
                    requiredBytes: minimumBytes
                )
            }
        }
    }

    private func ensureStagingDirectory() throws {
        var dir = stagingDirectory
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
    }

    private func stageFile(from source: URL, to dest: URL, copyOnly: Bool, preferHardLink: Bool = false) throws {
        try ensureStagingDirectory()
        if FileManager.default.fileExists(atPath: dest.path) {
            try? FileManager.default.removeItem(at: dest)
        }
        if copyOnly {
            if preferHardLink {
                do {
                    try FileManager.default.linkItem(at: source, to: dest)
                    return
                } catch {
                    if FileManager.default.fileExists(atPath: dest.path) {
                        try? FileManager.default.removeItem(at: dest)
                    }
                }
            }
            let needed = recoveryFileSize(source) + 16 * 1024 * 1024
            try ensureSufficientDiskSpace(minimumBytes: max(Self.minimumUploadFreeBytes, needed))
            try FileManager.default.copyItem(at: source, to: dest)
            return
        }
        do {
            try FileManager.default.moveItem(at: source, to: dest)
        } catch {
            // Moving out of nsurlsessiond's temp directory can fail across sandbox boundaries;
            // fall back to copying the downloaded file into our app-owned staging directory.
            if FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: source, to: dest)
            try? FileManager.default.removeItem(at: source)
        }
    }

    private func makeEphemeralSession(proxySettings: ProxySettings, proxyPassword: String) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 180
        config.timeoutIntervalForResource = 3600
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        if let proxy = ProxyManager.buildConfiguration(from: proxySettings, password: proxyPassword) {
            config.proxyConfigurations = [proxy]
        }
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    /// Downloads a URL to a persistent staging file with guaranteed real-time byte progress and background execution.
    func downloadFile(
        request: URLRequest,
        proxySettings: ProxySettings,
        proxyPassword: String,
        recovery: MediaTransferRecoveryContext? = nil,
        preferForeground: Bool = false,
        onProgress: @escaping @MainActor (TransferProgressUpdate) -> Void
    ) async throws -> (URL, URLResponse) {
        try ensureSufficientDiskSpace(minimumBytes: Self.minimumDownloadFreeBytes)
        if preferForeground || shouldUseForegroundSession() {
            let fallbackSession = makeEphemeralSession(proxySettings: proxySettings, proxyPassword: proxyPassword)
            defer { fallbackSession.finishTasksAndInvalidate() }
            return try await runDownload(
                request: request,
                session: fallbackSession,
                recovery: nil,
                onProgress: onProgress
            )
        }
        let (session, reservedID) = reserveSession(proxySettings: proxySettings, proxyPassword: proxyPassword)
        do {
            defer { releaseSessionReservation(reservedID) }
            return try await runDownload(
                request: request,
                session: session,
                recovery: recovery,
                onProgress: onProgress
            )
        } catch where !Task.isCancelled && MediaBackgroundTransferPolicy.shouldFallbackToForeground(error) {
            // Sideloaded / ad-hoc / container-mismatched environments can reject nsurlsessiond
            // (e.g. NSURLErrorCannotCreateFile -3000, NSURLErrorUnknown -1, XPC 4097/4099).
            // Fall back cleanly to a foreground ephemeral session with the exact same proxy config.
            markBackgroundDaemonUnavailable()
            if let recovery { discardRecovery(recovery, cancelPending: false) }
            let fallbackSession = makeEphemeralSession(proxySettings: proxySettings, proxyPassword: proxyPassword)
            defer { fallbackSession.finishTasksAndInvalidate() }
            return try await runDownload(
                request: request,
                session: fallbackSession,
                recovery: nil,
                onProgress: onProgress
            )
        }
    }

    private func sessionIdentifier(for session: URLSession) -> String {
        session.configuration.identifier ?? "ephemeral-\(ObjectIdentifier(session).hashValue)"
    }

    private func runDownload(
        request: URLRequest,
        session: URLSession,
        recovery: MediaTransferRecoveryContext?,
        onProgress: @escaping @MainActor (TransferProgressUpdate) -> Void
    ) async throws -> (URL, URLResponse) {
        try Task.checkCancellation()
        let sessionID = sessionIdentifier(for: session)
        let task = session.downloadTask(with: request)
        let key = TaskKey(sessionID: sessionID, taskID: task.taskIdentifier)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    task.cancel()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                lock.lock()
                downloadJobs[key] = DownloadJob(
                    onProgress: onProgress,
                    continuation: continuation
                )
                activeTasks[key] = task
                let snapshot = registerRecoveryLocked(recovery, stage: .download, id: UUID(), sessionID: sessionID, task: task,
                                       fileExtension: Self.safeExtension(request.url?.pathExtension))
                lock.unlock()
                if let snapshot { enqueueJournalPersist(snapshot) }
                if Task.isCancelled { task.cancel() } else { task.resume() }
            }
        } onCancel: {
            self.cancelTask(key: key)
        }
    }

    private func trackActiveStagedPath(_ path: String) {
        lock.withLock {
            _ = activeStagedPaths.insert(path)
        }
    }

    private func untrackActiveStagedPath(_ path: String) {
        lock.withLock {
            _ = activeStagedPaths.remove(path)
        }
    }

    /// Streams a local file to a remote upload URL (e.g. Google Drive resumable PUT) in the background with live progress.
    func uploadFile(
        request: URLRequest,
        fromFile fileURL: URL,
        proxySettings: ProxySettings,
        proxyPassword: String,
        recovery: MediaTransferRecoveryContext? = nil,
        preferForeground: Bool = false,
        onProgress: @escaping @MainActor (TransferProgressUpdate) -> Void
    ) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        if preferForeground || shouldUseForegroundSession() {
            let fallbackSession = makeEphemeralSession(proxySettings: proxySettings, proxyPassword: proxyPassword)
            defer { fallbackSession.finishTasksAndInvalidate() }
            return try await runUpload(
                request: request,
                fromFile: fileURL,
                session: fallbackSession,
                recovery: nil,
                uploadID: nil,
                onProgress: onProgress
            )
        }

        // Leave a stable, app-owned file for the daemon; hard-link first to avoid doubling disk usage.
        let uploadID = UUID()
        let fileExtension = Self.safeExtension(fileURL.pathExtension)
        let uploadSource = stagedURL(id: uploadID, stage: .upload, fileExtension: fileExtension)
        let uploadSourcePath = uploadSource.standardizedFileURL.path
        try ensureSufficientDiskSpace(minimumBytes: Self.minimumUploadFreeBytes)
        do {
            try stageFile(from: fileURL, to: uploadSource, copyOnly: true, preferHardLink: true)
        } catch where !Task.isCancelled && MediaBackgroundTransferPolicy.shouldFallbackToForeground(error) {
            markBackgroundDaemonUnavailable()
            let fallbackSession = makeEphemeralSession(proxySettings: proxySettings, proxyPassword: proxyPassword)
            defer { fallbackSession.finishTasksAndInvalidate() }
            return try await runUpload(
                request: request,
                fromFile: fileURL,
                session: fallbackSession,
                recovery: nil,
                uploadID: nil,
                onProgress: onProgress
            )
        }

        trackActiveStagedPath(uploadSourcePath)
        defer {
            untrackActiveStagedPath(uploadSourcePath)
            try? FileManager.default.removeItem(at: uploadSource)
        }

        let (session, reservedID) = reserveSession(proxySettings: proxySettings, proxyPassword: proxyPassword)
        do {
            defer { releaseSessionReservation(reservedID) }
            return try await runUpload(
                request: request,
                fromFile: uploadSource,
                session: session,
                recovery: recovery,
                uploadID: uploadID,
                onProgress: onProgress
            )
        } catch let fallback as UploadDaemonFallbackError {
            guard !Task.isCancelled else { throw fallback.underlying }
            markBackgroundDaemonUnavailable()
            if let recovery { discardRecovery(recovery, cancelPending: false) }
            let fallbackSession = makeEphemeralSession(proxySettings: proxySettings, proxyPassword: proxyPassword)
            defer { fallbackSession.finishTasksAndInvalidate() }
            return try await runUpload(
                request: request,
                fromFile: fileURL,
                session: fallbackSession,
                recovery: nil,
                uploadID: nil,
                onProgress: onProgress
            )
        }
    }

    private func runUpload(
        request: URLRequest,
        fromFile fileURL: URL,
        session: URLSession,
        recovery: MediaTransferRecoveryContext?,
        uploadID: UUID?,
        onProgress: @escaping @MainActor (TransferProgressUpdate) -> Void
    ) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        let sessionID = sessionIdentifier(for: session)
        let task = session.uploadTask(with: request, fromFile: fileURL)
        let key = TaskKey(sessionID: sessionID, taskID: task.taskIdentifier)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    task.cancel()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                lock.lock()
                uploadJobs[key] = UploadJob(
                    onProgress: onProgress,
                    continuation: continuation
                )
                activeTasks[key] = task
                var snapshot: ([UUID: MediaSystemTransfer], UInt64)?
                if let uploadID {
                    snapshot = registerRecoveryLocked(recovery, stage: .upload, id: uploadID, sessionID: sessionID, task: task,
                                           fileExtension: Self.safeExtension(fileURL.pathExtension))
                }
                lock.unlock()
                if let snapshot { enqueueJournalPersist(snapshot) }
                if Task.isCancelled { task.cancel() } else { task.resume() }
            }
        } onCancel: {
            self.cancelTask(key: key)
        }
    }

    private func cancelTask(key: TaskKey) {
        lock.lock()
        let task = activeTasks[key]
        lock.unlock()
        task?.cancel()
    }

    private func reserveSession(proxySettings: ProxySettings, proxyPassword: String) -> (URLSession, String) {
        let baseID = backgroundSessionIdentifier(for: proxySettings, password: proxyPassword)
        var evictedSessions: [URLSession] = []
        let resolved: URLSession
        let identifier: String
        lock.lock()
        // Existing system jobs already own their proxy configuration. A restored listener
        // without it must not accept new requests to a supposed proxy route.
        var candidate = replayOnlyProxySessions.contains(baseID) ? baseID + "." + currentProcessSuffix : baseID
        if invalidatingSessionIDs.contains(candidate) {
            candidate = baseID + "." + UUID().uuidString.lowercased()
        }
        identifier = candidate
        sessionLastUsedAt[identifier] = Date()
        sessionReservations[identifier, default: 0] += 1
        if let existing = sessionsByIdentifier[identifier] {
            resolved = existing
        } else {
            let config = sessionConfiguration(identifier: identifier)
            if let proxy = ProxyManager.buildConfiguration(from: proxySettings, password: proxyPassword) {
                config.proxyConfigurations = [proxy]
            }
            let created = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            sessionsByIdentifier[identifier] = created
            resolved = created
            evictedSessions = evictIdleSessionsLocked(keeping: identifier)
        }
        lock.unlock()
        for evicted in evictedSessions { evicted.finishTasksAndInvalidate() }
        return (resolved, identifier)
    }

    private func releaseSessionReservation(_ identifier: String) {
        lock.lock()
        if let count = sessionReservations[identifier] {
            if count <= 1 {
                sessionReservations.removeValue(forKey: identifier)
            } else {
                sessionReservations[identifier] = count - 1
            }
        }
        lock.unlock()
    }

    private func reconnectBackgroundSession(identifier: String) -> URLSession {
        var evictedSessions: [URLSession] = []
        let resolved: URLSession
        lock.lock()
        sessionLastUsedAt[identifier] = Date()
        if let existing = sessionsByIdentifier[identifier] {
            resolved = existing
        } else {
            let session = URLSession(configuration: sessionConfiguration(identifier: identifier), delegate: self, delegateQueue: nil)
            sessionsByIdentifier[identifier] = session
            if MediaBackgroundTransferPolicy.isProxySessionIdentifier(identifier) { replayOnlyProxySessions.insert(identifier) }
            resolved = session
            evictedSessions = evictIdleSessionsLocked(keeping: identifier)
        }
        lock.unlock()
        for evicted in evictedSessions { evicted.finishTasksAndInvalidate() }
        return resolved
    }

    private func evictIdleSessionsLocked(keeping protectedID: String) -> [URLSession] {
        guard sessionsByIdentifier.count > maxCachedBackgroundSessions else { return [] }
        let reservedIDs = Set(sessionReservations.compactMap { $0.value > 0 ? $0.key : nil })
        let busySessionIDs = Set(activeTasks.keys.map(\.sessionID))
            .union(reservedIDs)
            .union(journal.values.filter { $0.outcome == .pending }.map(\.sessionID))
            .union(systemCompletionHandlers.keys)
        let evictable = sessionsByIdentifier.keys
            .filter { $0 != protectedID && !busySessionIDs.contains($0) }
            .sorted { (sessionLastUsedAt[$0] ?? .distantPast) < (sessionLastUsedAt[$1] ?? .distantPast) }
        var evicted: [URLSession] = []
        var remaining = sessionsByIdentifier.count
        for id in evictable where remaining > maxCachedBackgroundSessions {
            if let session = sessionsByIdentifier.removeValue(forKey: id) {
                invalidatingSessionIDs.insert(id)
                evicted.append(session)
                remaining -= 1
            }
            sessionLastUsedAt.removeValue(forKey: id)
            replayOnlyProxySessions.remove(id)
        }
        return evicted
    }

    private func sessionConfiguration(identifier: String) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.background(withIdentifier: identifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 180
        config.timeoutIntervalForResource = 3600
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        return config
    }

    private func backgroundSessionIdentifier(for proxy: ProxySettings, password: String) -> String {
        guard proxy.isEnabled else {
            return MediaBackgroundTransferPolicy.backgroundSessionIdentifier(
                bundleID: Bundle.main.bundleIdentifier,
                proxyEnabled: false,
                proxyFingerprint: nil
            )
        }
        let raw = "\(proxy.type.rawValue)|\(proxy.host)|\(proxy.port)|\(proxy.username)|\(password)"
        let digest = SHA256.hash(data: Data(raw.utf8))
        let shortHex = digest.prefix(6).map { String(format: "%02x", $0) }.joined()
        return MediaBackgroundTransferPolicy.backgroundSessionIdentifier(
            bundleID: Bundle.main.bundleIdentifier,
            proxyEnabled: true,
            proxyFingerprint: shortHex
        )
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let key = TaskKey(sessionID: sessionIdentifier(for: session), taskID: downloadTask.taskIdentifier)
        let now = CFAbsoluteTimeGetCurrent()
        let fraction: Double = totalBytesExpectedToWrite > 0
            ? min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
            : -1.0

        var callback: (@MainActor (TransferProgressUpdate) -> Void)?
        lock.lock()
        if var job = downloadJobs[key] {
            let elapsed = now - job.lastEmitTime
            if elapsed >= 0.25 || (fraction >= 1 && job.lastEmittedFraction < 1) {
                job.lastEmitTime = now
                job.lastEmittedFraction = fraction
                downloadJobs[key] = job
                callback = job.onProgress
            }
        }
        lock.unlock()

        if let callback {
            let update = TransferProgressUpdate(
                fraction: fraction,
                bytesCompleted: totalBytesWritten,
                bytesExpected: totalBytesExpectedToWrite
            )
            Task { @MainActor in
                callback(update)
            }
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let key = TaskKey(sessionID: sessionIdentifier(for: session), taskID: downloadTask.taskIdentifier)
        lock.lock()
        let entry = recoveryEntryLocked(for: key, task: downloadTask)
        let hasLiveJob = downloadJobs[key] != nil
        lock.unlock()
        // Do not claim an unknown task (for example, one left over from an older app version).
        guard hasLiveJob || entry != nil else { return }
        let ext = entry?.stagedExtension ?? Self.safeExtension(downloadTask.originalRequest?.url?.pathExtension)
        let primaryDest = stagedURL(id: entry?.id ?? UUID(), stage: .download, fileExtension: ext)
        var finalDest = primaryDest
        var moveErr: Error?
        do {
            try stageFile(from: location, to: primaryDest, copyOnly: false)
        } catch {
            if hasLiveJob && entry == nil {
                let tmpDest = FileManager.default.temporaryDirectory
                    .appendingPathComponent("download_\(UUID().uuidString)")
                    .appendingPathExtension(ext)
                do {
                    if FileManager.default.fileExists(atPath: tmpDest.path) {
                        try? FileManager.default.removeItem(at: tmpDest)
                    }
                    do {
                        try FileManager.default.moveItem(at: location, to: tmpDest)
                    } catch {
                        try FileManager.default.copyItem(at: location, to: tmpDest)
                        try? FileManager.default.removeItem(at: location)
                    }
                    finalDest = tmpDest
                } catch {
                    moveErr = error
                }
            } else {
                moveErr = error
            }
        }

        var snapshot: ([UUID: MediaSystemTransfer], UInt64)?
        var strayFileToRemove: URL?
        lock.lock()
        if var job = downloadJobs[key] {
            if let moveErr {
                job.moveError = moveErr
            } else {
                job.movedFileURL = finalDest
                activeStagedPaths.insert(finalDest.standardizedFileURL.path)
            }
            downloadJobs[key] = job
        } else if var recoveredEntry = recoveryEntryLocked(for: key, task: downloadTask) {
            if let moveErr {
                let identity = MediaBackgroundTransferPolicy.recoverableErrorIdentity(for: moveErr)
                recoveredEntry.errorDomain = identity.domain
                recoveredEntry.errorCode = identity.code
                journal[recoveredEntry.id] = recoveredEntry
                snapshot = nextJournalSnapshotLocked()
            }
        } else if moveErr == nil {
            strayFileToRemove = finalDest
        }
        lock.unlock()
        if let snapshot { enqueueJournalPersist(snapshot) }
        if let strayFileToRemove { try? FileManager.default.removeItem(at: strayFileToRemove) }
    }

    // MARK: - URLSessionDataDelegate (for Upload responses) & URLSessionTaskDelegate

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        let key = TaskKey(sessionID: sessionIdentifier(for: session), taskID: task.taskIdentifier)
        let now = CFAbsoluteTimeGetCurrent()
        let fraction: Double = totalBytesExpectedToSend > 0
            ? min(1.0, max(0.0, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
            : -1.0

        var callback: (@MainActor (TransferProgressUpdate) -> Void)?
        lock.lock()
        if var job = uploadJobs[key] {
            job.maxBytesSent = max(job.maxBytesSent, totalBytesSent)
            let elapsed = now - job.lastEmitTime
            if elapsed >= 0.25 || (fraction >= 1 && job.lastEmittedFraction < 1) {
                job.lastEmitTime = now
                job.lastEmittedFraction = fraction
                callback = job.onProgress
            }
            uploadJobs[key] = job
        }
        lock.unlock()

        if let callback {
            let update = TransferProgressUpdate(
                fraction: fraction,
                bytesCompleted: totalBytesSent,
                bytesExpected: totalBytesExpectedToSend
            )
            Task { @MainActor in
                callback(update)
            }
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let key = TaskKey(sessionID: sessionIdentifier(for: session), taskID: dataTask.taskIdentifier)
        lock.lock()
        if var job = uploadJobs[key], job.responseBuffer.count + data.count <= 64 * 1024 {
            job.responseBuffer.append(data)
            uploadJobs[key] = job
        }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let key = TaskKey(sessionID: sessionIdentifier(for: session), taskID: task.taskIdentifier)
        let isBackgroundSession = session.configuration.identifier != nil
        var snapshot: ([UUID: MediaSystemTransfer], UInt64)?
        var filesToRemove: [URL] = []
        lock.lock()
        activeTasks.removeValue(forKey: key)
        let dlJob = downloadJobs.removeValue(forKey: key)
        let upJob = uploadJobs.removeValue(forKey: key)
        if let moved = dlJob?.movedFileURL {
            activeStagedPaths.remove(moved.standardizedFileURL.path)
        }
        var notifyRecovery = false
        if var entry = recoveryEntryLocked(for: key, task: task) {
            let response = task.response as? HTTPURLResponse
            let status = response?.statusCode
            entry.statusCode = status
            if let error {
                let identity = MediaBackgroundTransferPolicy.recoverableErrorIdentity(for: error)
                entry.errorDomain = identity.domain
                entry.errorCode = identity.code
            } else if let moveErr = dlJob?.moveError {
                let identity = MediaBackgroundTransferPolicy.recoverableErrorIdentity(for: moveErr)
                entry.errorDomain = identity.domain
                entry.errorCode = identity.code
            }
            let fileURL = stagedURL(id: entry.id, stage: entry.stage, fileExtension: entry.stagedExtension)
            let uploadReceipt = status.map { [200, 201].contains($0) } == true
                && (response?.url).map { GoogleDriveService.isExpectedUploadURL($0) } == true
            let downloadReceipt = response.map {
                MediaTransferResponse.validatesFile($0, byteCount: recoveryFileSize(fileURL))
            } == true
            let success = error == nil && (entry.stage == .upload ? uploadReceipt : downloadReceipt)
            if success {
                entry.outcome = .completed
            } else if entry.stage == .upload {
                let sent = max(task.countOfBytesSent, upJob?.maxBytesSent ?? 0)
                let definitivelyNotSent = status.map({ (400...499).contains($0) }) == true
                    || (error.map { MediaBackgroundTransferPolicy.canSafelyFallbackUpload($0, bytesSent: sent, hasResponse: task.response != nil) } == true)
                // Anything without definitive rejection or pre-transmission daemon failure may have reached Drive. Never auto-resend.
                entry.outcome = definitivelyNotSent ? .failed : .missing
            } else {
                entry.outcome = .failed
            }
            journal[entry.id] = entry
            snapshot = nextJournalSnapshotLocked()
            if entry.stage == .upload || (!success && dlJob == nil) {
                // Live MediaSaver needs the original response to detect extensionless HLS or a bad file.
                filesToRemove.append(fileURL)
            }
            notifyRecovery = dlJob == nil && upJob == nil
        }
        lock.unlock()

        if let snapshot { enqueueJournalPersist(snapshot) }
        for url in filesToRemove { try? FileManager.default.removeItem(at: url) }

        if notifyRecovery {
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.recoveryDidChange, object: nil) }
        }

        if let dlJob {
            if let error {
                if let moved = dlJob.movedFileURL {
                    try? FileManager.default.removeItem(at: moved)
                }
                dlJob.continuation.resume(throwing: error)
            } else if let moveErr = dlJob.moveError {
                dlJob.continuation.resume(throwing: moveErr)
            } else if let moved = dlJob.movedFileURL, let response = task.response {
                dlJob.continuation.resume(returning: (moved, response))
            } else if let http = task.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                dlJob.continuation.resume(throwing: BackgroundDownloadHTTPError(statusCode: http.statusCode))
            } else {
                dlJob.continuation.resume(throwing: URLError(.cannotCreateFile))
            }
            return
        }

        if let upJob {
            if let error {
                let sent = max(task.countOfBytesSent, upJob.maxBytesSent)
                if isBackgroundSession,
                   MediaBackgroundTransferPolicy.canSafelyFallbackUpload(error, bytesSent: sent, hasResponse: task.response != nil) {
                    upJob.continuation.resume(throwing: UploadDaemonFallbackError(underlying: error))
                } else {
                    upJob.continuation.resume(throwing: error)
                }
            } else if let response = task.response {
                upJob.continuation.resume(returning: (upJob.responseBuffer, response))
            } else {
                upJob.continuation.resume(throwing: URLError(.badServerResponse))
            }
        }
    }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
        let sessionID = sessionIdentifier(for: session)
        let failure: Error = error ?? URLError(.cancelled)
        var orphanedDownloads: [DownloadJob] = []
        var orphanedUploads: [UploadJob] = []
        var completionHandler: (() -> Void)?

        lock.lock()
        if sessionsByIdentifier[sessionID] === session {
            sessionsByIdentifier.removeValue(forKey: sessionID)
            sessionLastUsedAt.removeValue(forKey: sessionID)
            replayOnlyProxySessions.remove(sessionID)
        }
        invalidatingSessionIDs.remove(sessionID)

        let dlKeys = downloadJobs.keys.filter { $0.sessionID == sessionID }
        for key in dlKeys {
            if let job = downloadJobs.removeValue(forKey: key) {
                orphanedDownloads.append(job)
            }
            activeTasks.removeValue(forKey: key)
        }
        let upKeys = uploadJobs.keys.filter { $0.sessionID == sessionID }
        for key in upKeys {
            if let job = uploadJobs.removeValue(forKey: key) {
                orphanedUploads.append(job)
            }
            activeTasks.removeValue(forKey: key)
        }
        if let identifier = session.configuration.identifier {
            completionHandler = systemCompletionHandlers.removeValue(forKey: identifier)
        }
        lock.unlock()

        for job in orphanedDownloads {
            job.continuation.resume(throwing: failure)
        }
        for job in orphanedUploads {
            job.continuation.resume(throwing: failure)
        }
        if let completionHandler {
            DispatchQueue.main.async {
                completionHandler()
            }
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        guard let identifier = session.configuration.identifier else { return }
        lock.lock()
        let handler = systemCompletionHandlers.removeValue(forKey: identifier)
        lock.unlock()
        if let handler {
            DispatchQueue.main.async {
                handler()
            }
        }
    }
}
