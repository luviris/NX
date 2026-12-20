import Foundation
import Photos
import UIKit

@MainActor
private final class BackgroundTaskGuard {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            // UIKit requires endBackgroundTask synchronously before the expiration handler returns.
            MainActor.assumeIsolated {
                self?.end()
            }
        }
    }

    func end() {
        guard id != .invalid else { return }
        let current = id
        id = .invalid
        UIApplication.shared.endBackgroundTask(current)
    }
}

/// Centralized background-capable transfer queue & persistent history for all video downloads
/// (to System Photo Library and Google Drive).
///
/// Transfers are independent of view lifetimes. On relaunch, public downloads and
/// Drive PUTs with journaled system tasks can be checked without starting duplicate requests.
@MainActor
final class TransferManager: ObservableObject {
    static let shared = TransferManager()

    @Published private(set) var records: [TransferRecord] = []
    @Published private(set) var savedRevision: UInt64 = 0

    private struct ActiveAttempt {
        let id: UUID
        let task: Task<Void, Never>
    }

    private var activeTasks: [UUID: ActiveAttempt] = [:]
    private var attempts: [UUID: MediaPersistentAttempt] = [:]
    private var saveDebounceTask: Task<Void, Never>?
    private let storageKey = "nx.transfer.records"
    private let attemptStorageKey = "nx.mediaTransferRecovery.attempts.v1"
    private let maxRecords = 150
    private let downloads = TransferSlots(2)
    private let uploads = TransferSlots(1)
    private let reconciliation = TransferSlots(1)

    private init() {
        var loaded: [TransferRecord] = []
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([TransferRecord].self, from: data) {
            loaded = decoded
        }
        if let data = UserDefaults.standard.data(forKey: attemptStorageKey),
           let saved = try? JSONDecoder().decode([UUID: MediaPersistentAttempt].self, from: data) {
            attempts = saved
        }
        let now = Date()
        for i in loaded.indices where loaded[i].status.isActive {
            if attempts[loaded[i].id] != nil {
                loaded[i].stageLabel = "核对系统任务"
            } else {
                // Historical records from builds that did not record system task IDs.
                if loaded[i].status == .uploading {
                    loaded[i].stageLabel = "云盘结果未确认"
                    loaded[i].errorMessage = "旧版未记录上传结果，请先检查云盘是否已收到该文件。"
                } else if loaded[i].status == .saving {
                    loaded[i].stageLabel = "相册结果未确认"
                    loaded[i].errorMessage = "旧版未记录相册写入结果，请先检查相册。"
                } else {
                    loaded[i].stageLabel = "下载已中断"
                    loaded[i].errorMessage = "旧版未记录系统任务，可手动重试。"
                }
                loaded[i].status = .failed
            }
            loaded[i].updatedAt = now
        }
        for i in loaded.indices where !loaded[i].status.isActive {
            loaded[i].waiting = nil
            if loaded[i].issue == nil { loaded[i].issue = TransferIssue.legacy(loaded[i].stageLabel) }
        }
        self.records = loaded
        let recordIDs = Set(loaded.map(\.id))
        for orphan in attempts.keys.filter({ !recordIDs.contains($0) }) {
            discardAttempt(recordID: orphan)
        }
        reserveSystemSlots(BackgroundTransferManager.shared.currentRecoveryTasks())
        persistNow()
    }

    private func reserveSystemSlots(_ system: [MediaSystemTransfer]) {
        let external = system.filter {
            $0.outcome == .pending && activeTasks[$0.recordID] == nil && attempts[$0.recordID]?.id == $0.attemptID
        }
        downloads.restore(Set(external.filter { $0.stage == .download }.map(\.attemptID)))
        uploads.restore(Set(external.filter { $0.stage == .upload }.map(\.attemptID)))
    }

    var activeRecords: [TransferRecord] {
        records.filter { $0.status.isActive }
    }

    var hasActiveTransfers: Bool {
        !activeRecords.isEmpty
    }

    func visibleRecords(for owner: UUID) -> [TransferRecord] {
        records.filter { $0.ownerID == owner }
    }

    func activeRecords(for owner: UUID) -> [TransferRecord] {
        records.filter { $0.ownerID == owner && $0.status.isActive }
    }

    func requiresFreshCookies(for recordID: UUID) -> Bool {
        attempts[recordID]?.requiresFreshCookies == true
    }

    func primaryActiveBanner(for owner: UUID) -> DriveTransferState? {
        let activeRecords = self.activeRecords(for: owner)
        guard let active = activeRecords.first(where: { $0.waiting == nil }) ?? activeRecords.first else { return nil }
        let count = activeRecords.count
        return DriveTransferState(
            recordID: active.id,
            stageLabel: active.stageLabel,
            progress: active.progress,
            bytesSummary: active.formattedBytesProgress,
            itemSummary: count > 1 ? "共 \(count) 项进行中" : nil
        )
    }

    private func existingTransfer(owner: UUID, source: String, destination: TransferDestination,
                                  quality: VideoSaveQuality, target: GoogleDriveDestination?) -> UUID? {
        records.first { record in
            TransferPolicy.matches(record, owner: owner, destination: destination, source: source,
                                   pinned: attempts[record.id]?.destination, target: target, quality: quality)
        }?.id
    }

    @discardableResult
    func enqueueVideo(
        request: VideoPlaybackRequest,
        destination: TransferDestination,
        choice: VideoSaveChoice? = nil,
        overrideURL: URL? = nil,
        fileName: String? = nil,
        settings: AppSettingsStore,
        onFinished: (@MainActor (Bool, String) -> Void)? = nil
    ) -> UUID {
        let targetURL = choice?.url ?? overrideURL ?? request.downloadURL ?? request.url
        let quality = choice?.quality ?? .automatic
        let drive = destination == .googleDrive ? GoogleDriveService.captureDestination(settings: settings) : nil
        if let existing = existingTransfer(owner: settings.activeAccountID, source: targetURL.absoluteString,
                                           destination: destination, quality: quality, target: drive) { return existing }
        var resolvedName = fileName ?? Self.inferFileName(from: request, fallbackURL: targetURL)
        if case .fixed = quality {
            resolvedName = (resolvedName as NSString).deletingPathExtension + "_\(quality.label).mp4"
        }
        let record = TransferRecord(
            ownerID: settings.activeAccountID,
            destination: destination,
            title: request.title.isEmpty ? resolvedName : request.title,
            fileName: resolvedName,
            sourceURL: targetURL.absoluteString,
            selectedQuality: quality,
            fallbackURLs: choice == nil ? request.fallbackURLs.map(\.absoluteString) : [],
            referer: request.referer,
            targetFolder: drive?.displayFolder ?? destination.rawValue,
            status: .downloading,
            stageLabel: "等待下载", waiting: .download,
            progress: 0
        )
        createAttempt(for: record.id, credentialsRequired: request.mediaCredentials != nil, destination: drive)
        insertRecord(record)
        startAttempt(recordID: record.id, request: request, overrideURL: targetURL, settings: settings, onFinished: onFinished)
        return record.id
    }

    func retryConfirmation(for record: TransferRecord, settings: AppSettingsStore) -> String? {
        if record.issue == .photosUnknown {
            return "请先确认相册没有收到原视频。是否仍要重试？"
        }
        if record.issue == .duplicateUnknown {
            return "请先检查云盘。确认后会重新下载并以新文件名另存到当前绑定的目标，请核对账号和文件夹。"
        }
        guard record.destination == .googleDrive, settings.isGoogleDriveConnected else { return nil }
        if record.issue == .driveUnknown {
            return "请先确认云盘没有收到原文件。是否使用当前绑定的账号和目录重试？"
        }
        guard let target = attempts[record.id]?.destination,
              GoogleDriveService.isCurrent(target, settings: settings) else {
            return "原云盘目标不同或未记录。是否使用当前绑定的账号和目录重试？"
        }
        return nil
    }

    func retry(
        record: TransferRecord, settings: AppSettingsStore, onNeedBinding: (() -> Void)? = nil,
        confirmed: Bool = false, confirmedDestination: GoogleDriveDestination? = nil
    ) {
        guard let current = records.first(where: { $0.id == record.id && $0.ownerID == settings.activeAccountID }),
              current.status == .failed || current.status == .cancelled,
              activeTasks[current.id] == nil else { return }
        guard let url = URL(string: current.sourceURL), ExternalLinkRouter.isWebURL(url) else {
            updateRecord(id: current.id) { $0.errorMessage = "临时地址已过期，请重新打开原视频保存。" }
            return
        }
        if current.destination == .googleDrive && !settings.isGoogleDriveConnected {
            onNeedBinding?()
            return
        }
        if current.issue == .duplicateUnknown && !confirmed { return }
        if attempts[current.id]?.requiresFreshCookies == true {
            updateRecord(id: current.id) { $0.errorMessage = "此视频需要当前页面的访问凭据。请重新打开原视频并保存。" }
            return
        }
        let prompt = retryConfirmation(for: current, settings: settings)
        guard prompt == nil || confirmed else { return }
        let target: GoogleDriveDestination?
        if current.destination == .googleDrive {
            if prompt != nil {
                guard let confirmedDestination, GoogleDriveService.isCurrent(confirmedDestination, settings: settings) else {
                    updateRecord(id: current.id) { $0.errorMessage = "当前云盘目标已更改，请重新确认。" }
                    return
                }
                target = confirmedDestination
            } else {
                target = attempts[current.id]?.destination
            }
            guard target != nil else { onNeedBinding?(); return }
        } else {
            target = nil
        }

        if existingTransfer(owner: settings.activeAccountID, source: current.sourceURL,
                            destination: current.destination, quality: current.selectedQuality ?? .automatic, target: target) != nil {
            updateRecord(id: current.id) { $0.errorMessage = "相同视频已在此目标的传输队列中。" }
            return
        }
        if current.issue == .duplicateUnknown {
            guard confirmed else { return }
            updateRecord(id: current.id) {
                $0.fileName = ($0.fileName as NSString).deletingPathExtension + "_" + String(UUID().uuidString.prefix(8)) + ".mp4"
            }
        }
        let request = VideoPlaybackRequest(
            url: url,
            fallbackURLs: current.fallbackURLs.compactMap { URL(string: $0) },
            referer: current.referer,
            title: current.title,
            userAgent: nil,
            cookieHeader: nil
        )
        discardSystemTasks(for: current.id, cancelPending: true)
        createAttempt(for: current.id, credentialsRequired: false, destination: target)
        updateRecord(id: current.id) { rec in
            rec.status = .downloading
            rec.stageLabel = "等待下载"
            rec.waiting = .download
            rec.issue = nil
            rec.progress = 0
            rec.bytesTransferred = 0
            rec.totalBytes = 0
            rec.errorMessage = nil
            if let target { rec.targetFolder = target.displayFolder }
        }
        startAttempt(recordID: current.id, request: request, overrideURL: url, settings: settings, firstStep: .retry)
    }

    func cancel(recordID: UUID) {
        guard let record = records.first(where: { $0.id == recordID }), record.status.isActive,
              attempts[recordID]?.phase != .writingPhotos else { return }
        let mayHaveUploaded = attempts[recordID]?.phase == .sendingDrive
        activeTasks.removeValue(forKey: recordID)?.task.cancel()
        discardSystemTasks(for: recordID, cancelPending: true)
        updateRecord(id: recordID) { rec in
            rec.status = .cancelled
            rec.waiting = nil
            rec.issue = mayHaveUploaded ? .driveUnknown : nil
            rec.stageLabel = mayHaveUploaded ? "云盘结果未确认" : "已取消"
            rec.errorMessage = mayHaveUploaded ? "若云盘已收到文件，取消不会撤回；重试前请先检查云盘。" : nil
        }
    }

    func cancelAllActive(for owner: UUID) {
        for id in activeRecords(for: owner).map(\.id) { cancel(recordID: id) }
    }

    func remove(recordID: UUID) {
        if records.first(where: { $0.id == recordID })?.status.isActive == true {
            cancel(recordID: recordID)
            guard records.first(where: { $0.id == recordID })?.status.isActive != true else { return }
        }
        discardAttempt(recordID: recordID)
        records.removeAll { $0.id == recordID }
        savedRevision &+= 1
        persistNow()
    }

    func clearFinished(for owner: UUID) {
        for id in records.filter({ $0.ownerID == owner && !$0.status.isActive }).map(\.id) { discardAttempt(recordID: id) }
        records.removeAll { $0.ownerID == owner && !$0.status.isActive }
        savedRevision &+= 1
        persistNow()
    }

    // MARK: - Private Pipelines

    private func persistAttempts() {
        if let data = try? JSONEncoder().encode(attempts) {
            UserDefaults.standard.set(data, forKey: attemptStorageKey)
        }
    }

    private func createAttempt(
        for recordID: UUID, credentialsRequired: Bool, destination: GoogleDriveDestination? = nil
    ) {
        attempts[recordID] = MediaPersistentAttempt(id: UUID(), requiresFreshCookies: credentialsRequired, destination: destination)
        persistAttempts()
    }

    private func context(recordID: UUID, attemptID: UUID) -> MediaTransferRecoveryContext {
        MediaTransferRecoveryContext(recordID: recordID, attemptID: attemptID)
    }

    private func discardSystemTasks(for recordID: UUID, cancelPending: Bool = false) {
        guard let attemptID = attempts[recordID]?.id else { return }
        downloads.forgetRestored(attemptID)
        uploads.forgetRestored(attemptID)
        BackgroundTransferManager.shared.discardRecovery(context(recordID: recordID, attemptID: attemptID), cancelPending: cancelPending)
    }

    private func discardAttempt(recordID: UUID) {
        discardSystemTasks(for: recordID, cancelPending: true)
        if attempts.removeValue(forKey: recordID) != nil { persistAttempts() }
    }

    private func updateAttempt(recordID: UUID, attemptID: UUID, _ mutate: (inout MediaPersistentAttempt) -> Void) {
        guard activeTasks[recordID]?.id == attemptID, var attempt = attempts[recordID], attempt.id == attemptID else { return }
        mutate(&attempt)
        attempts[recordID] = attempt
        persistAttempts()
    }

    private func currentAttempt(_ context: MediaTransferRecoveryContext) -> Bool {
        activeTasks[context.recordID]?.id == context.attemptID
    }

    private func updateActiveRecord(_ context: MediaTransferRecoveryContext, _ update: TransferProgressUpdate, status: TransferStatus) {
        guard currentAttempt(context),
              records.first(where: { $0.id == context.recordID })?.status == status else { return }
        updateRecord(id: context.recordID, persistImmediately: false) { rec in
            rec.progress = max(0, update.fraction)
            rec.bytesTransferred = update.bytesCompleted
            rec.totalBytes = max(0, update.bytesExpected)
        }
    }

    private func startAttempt(
        recordID: UUID, request: VideoPlaybackRequest? = nil, overrideURL: URL? = nil,
        recoveredFile: URL? = nil, settings: AppSettingsStore, firstStep: NXDiagnostics.Step = .queue,
        onFinished: (@MainActor (Bool, String) -> Void)? = nil
    ) {
        guard let record = records.first(where: { $0.id == recordID }),
              let attempt = attempts[recordID], activeTasks[recordID] == nil else { return }
        let context = context(recordID: recordID, attemptID: attempt.id)
        let trace = record.ownerID == settings.activeAccountID
            ? NXDiagnostics.shared.start(record.destination == .googleDrive ? .drive : .photos) : nil
        trace?.record(firstStep, quality: record.selectedQuality)
        let scopedCompletion: (@MainActor (Bool, String) -> Void)? = { [weak settings] success, message in
            guard let settings, record.ownerID == settings.activeAccountID else { return }
            onFinished?(success, message)
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            var backgroundGuard: BackgroundTaskGuard?
            defer {
                self.downloads.release(attempt.id)
                self.uploads.release(attempt.id)
                backgroundGuard?.end()
                if self.currentAttempt(context) { self.activeTasks.removeValue(forKey: recordID) }
            }
            var stage = firstStep
            var ownedFile = recoveredFile
            defer { if let ownedFile { try? FileManager.default.removeItem(at: ownedFile) } }

            do {
                if recoveredFile == nil {
                    try await self.downloads.acquire(attempt.id)
                    try Task.checkCancellation()
                    guard self.currentAttempt(context) else { return }
                    self.updateRecord(id: recordID) {
                        $0.waiting = nil
                        $0.stageLabel = record.destination == .googleDrive ? "核对云盘目标" : "准备下载"
                    }
                }
                backgroundGuard = BackgroundTaskGuard(name: "NXMediaTransfer")
                try Task.checkCancellation()
                var target = attempt.destination
                if record.destination == .photoLibrary {
                    stage = .authorization
                    trace?.record(stage)
                    let auth: PHAuthorizationStatus
                    if recoveredFile == nil {
                        auth = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                    } else {
                        let currentAuth = PHPhotoLibrary.authorizationStatus(for: .addOnly)
                        if currentAuth == .notDetermined && UIApplication.shared.applicationState == .active {
                            auth = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                        } else {
                            // A recovered task cannot start a new permission prompt from the background.
                            auth = currentAuth
                        }
                    }
                    try Task.checkCancellation()
                    guard self.currentAttempt(context) else { return }
                    guard auth == .authorized || auth == .limited else {
                        trace?.record(stage, .failure)
                        self.finish(context, status: .failed, label: "权限不足", message: "未获得相册写入权限，请在系统设置中开启。", callback: scopedCompletion)
                        return
                    }
                } else {
                    stage = .folder
                    trace?.record(stage)
                    guard let destination = target else { throw GoogleDriveError.notConnected }
                    target = try await GoogleDriveService.resolveDestination(destination, settings: settings)
                    try Task.checkCancellation()
                    guard self.currentAttempt(context) else { return }
                    self.updateAttempt(recordID: recordID, attemptID: attempt.id) { $0.destination = target }
                }

                if ownedFile == nil {
                    stage = .download
                    trace?.record(stage)
                    guard let request else {
                        trace?.record(.download, .failure)
                        self.finish(context, status: .failed, label: "下载已中断", message: "未找到完整的本地下载文件，请重试。", callback: scopedCompletion)
                        return
                    }
                    self.updateRecord(id: recordID) { rec in
                        if request.mediaCredentials != nil { rec.stageLabel = "需登录 · 请保留前台" }
                        else if (overrideURL ?? request.url).pathExtension.lowercased() == "m3u8" {
                            rec.stageLabel = "导出视频 · 请保留前台"
                        } else { rec.stageLabel = "下载视频" }
                    }
                    let result = await MediaSaver.downloadVideoToTemporaryFile(
                        request: request, overrideURL: overrideURL, quality: record.selectedQuality ?? .automatic,
                        settings: settings, recovery: context, trace: trace
                    ) { [weak self] update in
                        self?.updateActiveRecord(context, update, status: .downloading)
                    }
                    switch result {
                    case .success(let file):
                        // Own the file before checking for cancellation to avoid a leaked result.
                        ownedFile = file
                        trace?.record(.download, .success)
                    case .failure(.cancelled):
                        throw CancellationError()
                    case .failure(let error):
                        trace?.record(.stop)
                        self.finish(context, status: .failed, label: "下载失败", message: error.localizedDescription, callback: scopedCompletion)
                        return
                    }
                }

                try Task.checkCancellation()
                guard self.currentAttempt(context), let file = ownedFile else { return }
                if record.destination == .photoLibrary {
                    stage = .save
                    trace?.record(stage)
                    self.updateAttempt(recordID: recordID, attemptID: attempt.id) { $0.phase = .writingPhotos }
                    self.updateRecord(id: recordID) {
                        $0.status = .saving
                        $0.stageLabel = "写入相册"
                        $0.progress = 1
                    }
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: file)
                    }
                    trace?.record(.complete, .success)
                    self.finish(context, status: .completed, label: "已存入相册", message: "视频已保存到系统相册。", callback: scopedCompletion)
                } else {
                    guard let target else { throw GoogleDriveError.notConnected }
                    self.updateAttempt(recordID: recordID, attemptID: attempt.id) { $0.phase = .preparingDrive }
                    self.updateRecord(id: recordID) {
                        $0.waiting = .upload
                        $0.stageLabel = "等待上传"
                        $0.status = .uploading
                        $0.progress = 0
                        $0.bytesTransferred = 0
                        $0.totalBytes = 0
                    }
                    // Retain the download slot until upload admission to bound staged files.
                    try await self.uploads.acquire(attempt.id)
                    self.downloads.release(attempt.id)
                    try Task.checkCancellation()
                    guard self.currentAttempt(context) else { return }
                    let fileSize = ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? 0
                    self.updateRecord(id: recordID) {
                        $0.waiting = nil
                        $0.stageLabel = "核对云盘文件"
                    }
                    stage = .duplicate
                    trace?.record(stage)
                    let result = try await GoogleDriveService.uploadVideoFile(
                        fileURL: file, fileName: record.fileName, destination: target, settings: settings,
                        recovery: context,
                        onBeforeUpload: { [weak self] in
                            guard let self, self.currentAttempt(context) else { return }
                            trace?.record(.upload)
                            self.updateAttempt(recordID: recordID, attemptID: attempt.id) { $0.phase = .sendingDrive }
                            self.updateRecord(id: recordID) { $0.stageLabel = "上传云盘"; $0.totalBytes = fileSize }
                        }
                    ) { [weak self] update in
                        self?.updateActiveRecord(context, update, status: .uploading)
                    }
                    guard self.currentAttempt(context) else { return }
                    self.updateRecord(id: recordID) {
                        $0.fileName = result.fileName
                        $0.remoteFileID = result.fileID
                    }
                    trace?.record(result.alreadyExisted ? .duplicate : .complete, .success)
                    let message = result.alreadyExisted
                        ? "云盘（\(result.folderName)）已有相同视频，已跳过重复上传。"
                        : "已保存视频至 Google Drive（\(result.folderName)）。"
                    self.finish(context, status: result.alreadyExisted ? .skippedDuplicate : .completed,
                                label: result.alreadyExisted ? "云盘已存在" : "已上传云盘",
                                message: message, callback: scopedCompletion)
                }
            } catch GoogleDriveError.uncertainDuplicate {
                trace?.record(.duplicate, .failure)
                self.finish(context, status: .failed, label: "同名待核对",
                            message: GoogleDriveError.uncertainDuplicate.localizedDescription, issue: .duplicateUnknown, callback: scopedCompletion)
            } catch {
                guard self.currentAttempt(context) else { return }
                let phase = self.attempts[recordID]?.phase ?? .downloading
                let recovered = BackgroundTransferManager.shared.currentRecoveryTasks()
                    .last(where: { $0.matches(context) && $0.stage == .upload })
                if phase == .sendingDrive { stage = .upload }
                let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
                if cancelled { trace?.record(.cancel) }
                else if record.destination == .googleDrive { trace?.recordDriveError(error, at: stage) }
                else { trace?.record(stage, .failure, error: error) }
                let definitivelyRejected: Bool = {
                    if recovered?.outcome == .failed { return true }
                    if case GoogleDriveError.uploadFailed(_, let status) = error,
                       let status, (400...499).contains(status) { return true }
                    return false
                }()
                if phase == .sendingDrive && !definitivelyRejected {
                    trace?.record(.unknown, .warning)
                    self.finish(context, status: .failed, label: "云盘结果未确认",
                                message: "无法确认云盘是否收到文件，请检查后再决定是否重试。",
                                issue: .driveUnknown, preserveSystemRecord: true, callback: scopedCompletion)
                } else if cancelled {
                    self.finish(context, status: .cancelled, label: "已取消", message: nil, callback: nil)
                } else {
                    let label: String
                    if let driveError = error as? GoogleDriveError, case .destinationChanged = driveError {
                        label = "需确认上传目标"
                    } else if phase == .writingPhotos {
                        label = "写入相册失败"
                    } else {
                        label = "传输失败"
                    }
                    self.finish(context, status: .failed, label: label, message: error.localizedDescription, callback: scopedCompletion)
                }
            }
        }
        activeTasks[recordID] = ActiveAttempt(id: attempt.id, task: task)
    }

    private func finish(
        _ context: MediaTransferRecoveryContext, status: TransferStatus, label: String,
        message: String?, issue: TransferIssue? = nil, preserveSystemRecord: Bool = false, callback: (@MainActor (Bool, String) -> Void)?
    ) {
        guard currentAttempt(context) else { return }
        let success = status == .completed || status == .skippedDuplicate
        updateRecord(id: context.recordID) { rec in
            rec.status = status
            rec.waiting = nil
            rec.issue = issue
            rec.stageLabel = label
            rec.errorMessage = success ? nil : message
            if success { rec.progress = 1 }
        }
        if !preserveSystemRecord { discardSystemTasks(for: context.recordID) }
        if let message { callback?(success, message) }
    }

    /// Runs on app launch/activation or after a restored delegate result, not when a player closes.
    func reconcileBackgroundTransfers(settings: AppSettingsStore?, resumeCompletedDownloads: Bool) async {
        let ticket = UUID()
        do { try await reconciliation.acquire(ticket) } catch { return }
        defer { reconciliation.release(ticket) }
        let system = await BackgroundTransferManager.shared.reconcileRecoveryTasks()
        guard !Task.isCancelled else { return }
        reserveSystemSlots(system)
        let resumeDownloads = resumeCompletedDownloads && UIApplication.shared.applicationState == .active
        for record in records.reversed() {
            guard !Task.isCancelled else { return }
            let isUncertain = record.status == .failed &&
                (record.issue == .driveUnknown || record.issue == .downloadUnknown)
            guard activeTasks[record.id] == nil, record.status.isActive || isUncertain,
                  let attempt = attempts[record.id] else { continue }
            let context = context(recordID: record.id, attemptID: attempt.id)
            let tasks = system.filter { $0.matches(context) }
            func reportRecovery(_ step: NXDiagnostics.Step, status: Int? = nil, error: Error? = nil) {
                guard let settings, settings.activeAccountID == record.ownerID,
                      !isUncertain || step != .unknown else { return }
                let trace = NXDiagnostics.shared.start(record.destination == .googleDrive ? .drive : .photos)
                trace.record(.recovery, quality: record.selectedQuality)
                trace.record(step, step == .complete ? .success : .failure, http: status, error: error)
            }
            if let upload = tasks.last(where: { $0.stage == .upload }) {
                switch upload.outcome {
                case .completed:
                    reportRecovery(.complete, status: upload.statusCode)
                    setRecoveredResult(record.id, status: .completed, label: "已上传云盘", message: nil)
                    discardSystemTasks(for: record.id)
                case .pending:
                    setRecoveredResult(record.id, status: .uploading, label: "系统后台上传", message: nil)
                case .failed:
                    let uploadError = upload.errorDomain.flatMap { domain in
                        upload.errorCode.map { NSError(domain: domain, code: $0) }
                    }
                    reportRecovery(.upload, status: upload.statusCode, error: uploadError)
                    setRecoveredResult(
                        record.id,
                        status: .failed,
                        label: "上传失败",
                        message: MediaBackgroundTransferPolicy.failedRecoveryMessage(for: upload)
                    )
                    discardSystemTasks(for: record.id)
                case .missing:
                    reportRecovery(.unknown)
                    setRecoveredResult(record.id, status: .failed, label: "云盘结果未确认", message: "未找到系统上传结果，请先检查云盘。", issue: .driveUnknown)
                }
                continue
            }
            if attempt.phase == .writingPhotos {
                reportRecovery(.unknown)
                setRecoveredResult(record.id, status: .failed, label: "相册结果未确认", message: "无法确认相册写入是否完成，请先检查相册。", issue: .photosUnknown)
                discardSystemTasks(for: record.id)
            } else if attempt.phase == .sendingDrive {
                reportRecovery(.unknown)
                setRecoveredResult(record.id, status: .failed, label: "云盘结果未确认", message: "没有系统上传结果，请先检查云盘。", issue: .driveUnknown)
            } else if let download = tasks.last(where: { $0.stage == .download }) {
                switch download.outcome {
                case .completed:
                    if let file = BackgroundTransferManager.shared.localRecoveryFile(for: download) {
                        if resumeDownloads, let settings {
                            setRecoveredResult(record.id, status: .downloading, label: "恢复已下载文件", message: nil)
                            startAttempt(recordID: record.id, recoveredFile: file, settings: settings, firstStep: .recovery)
                        } else {
                            // Preserve the finished file. Start the next stage only when the app is active.
                            setRecoveredResult(record.id, status: .downloading, label: "下载完成，打开 NX 继续", message: nil)
                        }
                    } else {
                        reportRecovery(.missingFile)
                        setRecoveredResult(record.id, status: .failed, label: "下载文件已不可用", message: "本地暂存文件不存在，请重试。")
                        discardSystemTasks(for: record.id)
                    }
                case .pending:
                    setRecoveredResult(record.id, status: .downloading, label: "系统后台下载", message: nil)
                case .failed:
                    let downloadError = download.errorDomain.flatMap { domain in
                        download.errorCode.map { NSError(domain: domain, code: $0) }
                    }
                    if resumeDownloads, let settings,
                       MediaBackgroundTransferPolicy.shouldAutoRecoverDownload(download),
                       settings.accounts.contains(where: { $0.id == record.ownerID }),
                       record.destination == .photoLibrary || (attempt.destination.map { GoogleDriveService.isCurrent($0, settings: settings) } == true),
                       let request = TransferPolicy.recoverableFailedDownloadRequest(record, attempt: attempt) {
                        BackgroundTransferManager.shared.markBackgroundDaemonUnavailable()
                        discardSystemTasks(for: record.id)
                        createAttempt(for: record.id, credentialsRequired: false, destination: attempt.destination)
                        setRecoveredResult(record.id, status: .downloading, label: "切换前台重试下载", message: nil)
                        startAttempt(recordID: record.id, request: request, overrideURL: request.url, settings: settings, firstStep: .recovery)
                    } else if MediaBackgroundTransferPolicy.shouldAutoRecoverDownload(download),
                              !resumeDownloads,
                              TransferPolicy.recoverableFailedDownloadRequest(record, attempt: attempt) != nil {
                        setRecoveredResult(record.id, status: .downloading, label: "打开 NX 继续下载", message: nil)
                    } else {
                        reportRecovery(.download, status: download.statusCode, error: downloadError)
                        setRecoveredResult(
                            record.id,
                            status: .failed,
                            label: "下载失败",
                            message: MediaBackgroundTransferPolicy.failedRecoveryMessage(for: download)
                        )
                        discardSystemTasks(for: record.id)
                    }
                case .missing:
                    reportRecovery(.unknown)
                    setRecoveredResult(record.id, status: .failed, label: "下载结果未确认", message: "系统未返回下载任务，强制关闭应用也可能取消下载。", issue: .downloadUnknown)
                }
            } else if record.waiting == .download && tasks.isEmpty,
                      let request = TransferPolicy.queuedRequest(record, attempt: attempt) {
                // The persisted waiting flag was cleared before any side effect.
                // Do not replay uncertain, credential-dependent or already-started jobs.
                guard resumeDownloads, let settings else { continue }
                guard settings.accounts.contains(where: { $0.id == record.ownerID }) else {
                    reportRecovery(.missingFile)
                    setRecoveredResult(record.id, status: .failed, label: "下载已中断", message: "来源账号已移除。")
                    continue
                }
                startAttempt(recordID: record.id, request: request, overrideURL: request.url, settings: settings, firstStep: .recovery)
            } else {
                let message = attempt.requiresFreshCookies
                    ? "受保护的视频不能跨进程续传。请重新打开原视频并保存。"
                    : "未找到可恢复的系统下载。HLS 导出或尚未开始下载的任务需要手动重试。"
                reportRecovery(.missingFile)
                setRecoveredResult(record.id, status: .failed, label: "下载已中断", message: message)
            }
        }
    }

    private func setRecoveredResult(_ id: UUID, status: TransferStatus, label: String, message: String?, issue: TransferIssue? = nil) {
        guard let current = records.first(where: { $0.id == id }),
              current.status != status || current.stageLabel != label || current.errorMessage != message || current.issue != issue || current.waiting != nil else { return }
        updateRecord(id: id) {
            $0.status = status
            $0.waiting = nil
            $0.issue = issue
            $0.stageLabel = label
            $0.errorMessage = message
            if status == .completed { $0.progress = 1 }
        }
    }

    private func insertRecord(_ record: TransferRecord) {
        records.insert(record, at: 0)
        if let owner = record.ownerID, visibleRecords(for: owner).count > maxRecords {
            // Active system transfers must never disappear just because the history is full.
            var remainingFinished = max(0, maxRecords - activeRecords(for: owner).count)
            records = records.filter { record in
                if record.ownerID != owner || record.status.isActive { return true }
                if remainingFinished > 0 { remainingFinished -= 1; return true }
                discardAttempt(recordID: record.id)
                return false
            }
            savedRevision &+= 1
        }
        persistNow()
    }

    private func updateRecord(id: UUID, persistImmediately: Bool = true, mutate: (inout TransferRecord) -> Void) {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        var next = records[idx]
        mutate(&next)
        next.updatedAt = Date()
        let becameSaved = (next.status == .completed || next.status == .skippedDuplicate) && records[idx].status != next.status
        records[idx] = next
        if becameSaved { savedRevision &+= 1 }
        if persistImmediately {
            persistNow()
        } else {
            scheduleDebouncedPersist()
        }
    }

    private func scheduleDebouncedPersist() {
        saveDebounceTask?.cancel()
        saveDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled, let self else { return }
            self.persistNow()
        }
    }

    func persistNow() {
        saveDebounceTask?.cancel()
        saveDebounceTask = nil
        // Never persist temporary signed query strings. Refuse a broken replay after relaunch.
        let journal = records.map { record -> TransferRecord in
            var clean = record
            if !NXRecordPolicy.canPersist(clean.sourceURL) { clean.sourceURL = "" }
            clean.fallbackURLs.removeAll { !NXRecordPolicy.canPersist($0) }
            if let ref = clean.referer, !NXRecordPolicy.canPersist(ref) { clean.referer = nil }
            return clean
        }
        if let data = try? JSONEncoder().encode(journal) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
        BackgroundTransferManager.shared.flushJournal()
    }

    static func inferFileName(from request: VideoPlaybackRequest, fallbackURL: URL) -> String {
        if let referer = request.referer,
           let url = URL(string: referer) {
            let parts = url.path.split(separator: "/").map(String.init)
            if let statusIdx = parts.firstIndex(where: { $0.lowercased() == "status" }),
               statusIdx + 1 < parts.count,
               parts[statusIdx + 1].allSatisfy(\.isNumber) {
                let tweetID = parts[statusIdx + 1]
                let handle = statusIdx >= 1
                    ? parts[statusIdx - 1].filter { $0.isLetter || $0.isNumber || $0 == "_" }
                    : ""
                if !handle.isEmpty && handle.lowercased() != "i" && handle.lowercased() != "web" {
                    return "NX_\(handle)_\(tweetID).mp4"
                }
                return "NX_\(tweetID).mp4"
            }
        }
        let stem = fallbackURL.deletingPathExtension().lastPathComponent
            .filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        if !stem.isEmpty && stem.count <= 40 {
            return "NX_\(stem).mp4"
        }
        return "NX_video_\(Int(Date().timeIntervalSince1970)).mp4"
    }
}
