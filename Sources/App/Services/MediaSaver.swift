import Foundation
import Photos
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import UIKit

struct MediaSaveResult: Equatable {
    let success: Bool
    let message: String
    let savedCount: Int
    let failedCount: Int
    let permissionDenied: Bool

    init(
        success: Bool,
        message: String,
        savedCount: Int = 0,
        failedCount: Int = 0,
        permissionDenied: Bool = false
    ) {
        self.success = success
        self.message = message
        self.savedCount = savedCount
        self.failedCount = failedCount
        self.permissionDenied = permissionDenied
    }
}

enum MediaDownloadError: LocalizedError {
    case message(String)
    case cancelled
    case playlistResponse

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .cancelled: return "已取消下载。"
        case .playlistResponse: return "服务器返回了 HLS 播放列表。"
        }
    }
}

private final class SendableExportBox: @unchecked Sendable {
    let exporter: AVAssetExportSession
    init(_ exporter: AVAssetExportSession) { self.exporter = exporter }

    @available(iOS 18.0, *)
    func estimatedBytes() async -> Int64 {
        (try? await exporter.estimatedOutputFileLengthInBytes) ?? 0
    }
}

/// Cookie-bearing transfers need redirect checks, which a background URLSession skips.
private final class ScopedMediaDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let originalURL: URL
    private let credentials: MediaRequestCredentials
    private let onProgress: (@MainActor (TransferProgressUpdate) -> Void)?
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var stagedFileURL: URL?
    private var lastProgressEmit: CFAbsoluteTime = 0

    init(
        originalURL: URL,
        credentials: MediaRequestCredentials,
        onProgress: (@MainActor (TransferProgressUpdate) -> Void)?
    ) {
        self.originalURL = originalURL
        self.credentials = credentials
        self.onProgress = onProgress
    }

    func bindContinuation(_ continuation: CheckedContinuation<(URL, URLResponse), Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    private func takeContinuation() -> CheckedContinuation<(URL, URLResponse), Error>? {
        lock.lock()
        let next = continuation
        continuation = nil
        lock.unlock()
        return next
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        guard let onProgress else { return }
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        let shouldEmit = (now - lastProgressEmit >= 0.25) || (totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite)
        if shouldEmit { lastProgressEmit = now }
        lock.unlock()
        guard shouldEmit else { return }
        let expected = max(0, totalBytesExpectedToWrite)
        let frac = expected > 0 ? min(0.99, max(0, Double(totalBytesWritten) / Double(expected))) : 0
        Task { @MainActor in
            onProgress(TransferProgressUpdate(fraction: frac, bytesCompleted: totalBytesWritten, bytesExpected: expected))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(originalURL.pathExtension.isEmpty ? "mp4" : originalURL.pathExtension)
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            lock.lock()
            stagedFileURL = dest
            lock.unlock()
        } catch {
            try? FileManager.default.removeItem(at: location)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let file = stagedFileURL
        stagedFileURL = nil
        lock.unlock()
        guard let cont = takeContinuation() else {
            if let file { try? FileManager.default.removeItem(at: file) }
            return
        }
        if let error {
            if let file { try? FileManager.default.removeItem(at: file) }
            cont.resume(throwing: error)
        } else if let file, let response = task.response {
            cont.resume(returning: (file, response))
        } else {
            if let file { try? FileManager.default.removeItem(at: file) }
            cont.resume(throwing: URLError(.cannotCreateFile))
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let url = request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil else {
            completionHandler(nil)
            return
        }
        var redirected = request
        redirected.setValue(credentials.cookieHeader(for: url), forHTTPHeaderField: "Cookie")
        if !MediaRequestCredentials.sameOrigin(originalURL, url) {
            redirected.setValue(nil, forHTTPHeaderField: "Referer")
            redirected.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(redirected)
    }
}

enum MediaSaver {
    @MainActor
    static func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    @MainActor
    static func saveImages(
        urlStrings: [String],
        referer: String? = nil,
        settings: AppSettingsStore,
        onProgress: (@MainActor (Int, Int) -> Void)? = nil
    ) async -> MediaSaveResult {
        let trace = NXDiagnostics.shared.start(.photos)
        trace.record(.images)
        guard !urlStrings.isEmpty else {
            return MediaSaveResult(success: false, message: "没有可保存的图片。")
        }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            trace.record(.authorization, .failure)
            return MediaSaveResult(
                success: false,
                message: "未获得相册写入权限，请在系统设置中开启。",
                savedCount: 0,
                failedCount: urlStrings.count,
                permissionDenied: true
            )
        }

        var stagedFiles: [URL] = []
        var downloadFailed = 0
        var cancelled = false
        let total = urlStrings.count

        defer {
            for file in stagedFiles {
                try? FileManager.default.removeItem(at: file)
            }
        }

        for (index, str) in urlStrings.enumerated() {
            if Task.isCancelled {
                cancelled = true
                trace.record(.cancel)
                break
            }
            guard let url = URL(string: str) else {
                downloadFailed += 1
                trace.record(.invalidMedia, .failure)
                onProgress?(index + 1, total)
                continue
            }
            var step: NXDiagnostics.Step = .download
            do {
                var request = URLRequest(url: url)
                let fallbackReferer: String? = {
                    if let safe = MediaRequestCredentials.safeReferer(referer, to: url) { return safe }
                    let host = url.host?.lowercased() ?? ""
                    if host == "pbs.twimg.com" || host.hasSuffix(".twimg.com") { return "https://x.com/" }
                    return nil
                }()
                if let fallbackReferer {
                    request.setValue(fallbackReferer, forHTTPHeaderField: "Referer")
                }

                let session = settings.makeURLSession(timeout: 60)
                let (tempURL, response) = try await session.download(for: request)
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: tempURL)
                    cancelled = true
                    trace.record(.cancel)
                    break
                }
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    try? FileManager.default.removeItem(at: tempURL)
                    downloadFailed += 1
                    trace.record(.download, .failure, http: http.statusCode)
                    onProgress?(index + 1, total)
                    continue
                }
                step = .staging
                let ext = inferredImageExtension(url: url, mimeType: response.mimeType)
                let destURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("nx_img_\(UUID().uuidString)")
                    .appendingPathExtension(ext)
                try? FileManager.default.removeItem(at: destURL)
                try FileManager.default.moveItem(at: tempURL, to: destURL)

                let finalURL = await Task.detached(priority: .userInitiated) {
                    autoreleasepool {
                        Self.transcodeWebPIfNeeded(at: destURL, inferredExt: ext)
                    }
                }.value
                if finalURL != destURL {
                    try? FileManager.default.removeItem(at: destURL)
                }
                stagedFiles.append(finalURL)
            } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled {
                    cancelled = true
                    trace.record(.cancel)
                    break
                }
                downloadFailed += 1
                trace.record(step, .failure, error: error)
            }
            onProgress?(index + 1, total)
        }

        if cancelled && stagedFiles.isEmpty {
            return MediaSaveResult(success: false, message: "已取消保存图片。", savedCount: 0, failedCount: 0)
        }

        var savedCount = 0
        var saveFailed = 0
        if !stagedFiles.isEmpty {
            let filesSnapshot = stagedFiles
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    for fileURL in filesSnapshot {
                        PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileURL)
                    }
                }
                savedCount = filesSnapshot.count
            } catch {
                // If a single malformed image breaks the batch transaction, fall back to per-file writes
                // so valid images still land in the library cleanly.
                for fileURL in filesSnapshot {
                    if Task.isCancelled { break }
                    do {
                        try await PHPhotoLibrary.shared().performChanges {
                            PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileURL)
                        }
                        savedCount += 1
                    } catch {
                        saveFailed += 1
                        trace.record(.save, .failure, error: error)
                    }
                }
            }
        }

        let failedCount = downloadFailed + saveFailed
        if savedCount == total && savedCount > 0 { trace.record(.complete, .success) }
        if savedCount == 0 {
            let suffix = failedCount > 1 ? "（共 \(failedCount) 张失败）" : ""
            return MediaSaveResult(
                success: false,
                message: "保存图片失败\(suffix)，请检查网络或代理设置。",
                savedCount: 0,
                failedCount: max(failedCount, total)
            )
        }
        if failedCount > 0 {
            return MediaSaveResult(
                success: true,
                message: "已保存 \(savedCount) 张原图，\(failedCount) 张保存失败。",
                savedCount: savedCount,
                failedCount: failedCount
            )
        }
        return MediaSaveResult(
            success: true,
            message: "已保存 \(savedCount) 张原图到相册。",
            savedCount: savedCount,
            failedCount: 0
        )
    }

    /// Detects WebP images (by extension, MIME, or `RIFF....WEBP` header) and transcodes them to
    /// Photos-safe PNG (when alpha is present) or high-quality JPEG so `PHPhotoLibrary` never rejects them.
    static func transcodeWebPIfNeeded(at fileURL: URL, inferredExt: String? = nil) -> URL {
        let isWebPByExt = (inferredExt ?? fileURL.pathExtension).lowercased() == "webp"
        let isWebPByHeader = hasWebPMagicHeader(at: fileURL)
        guard isWebPByExt || isWebPByHeader else { return fileURL }
        let srcOpts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, srcOpts),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, srcOpts) else {
            return fileURL
        }
        let hasAlpha: Bool = {
            switch cgImage.alphaInfo {
            case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
                return true
            default:
                return false
            }
        }()
        let utType = hasAlpha ? UTType.png : UTType.jpeg
        let outExt = hasAlpha ? "png" : "jpg"
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nx_transcoded_\(UUID().uuidString)")
            .appendingPathExtension(outExt)
        guard let dest = CGImageDestinationCreateWithURL(outputURL as CFURL, utType.identifier as CFString, 1, nil) else {
            return fileURL
        }
        let props: CFDictionary? = hasAlpha
            ? nil
            : ([kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        CGImageDestinationAddImage(dest, cgImage, props)
        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: outputURL)
            return fileURL
        }
        return outputURL
    }

    static func hasWebPMagicHeader(at fileURL: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 12), header.count == 12 else { return false }
        let riff = Data("RIFF".utf8)
        let webp = Data("WEBP".utf8)
        return header.prefix(4) == riff && header.suffix(4) == webp
    }

    /// Exports a short looping MP4 (such as an X `tweet_video` GIF) into a real animated `.gif` file.
    static func exportVideoToAnimatedGIF(
        videoURL: URL,
        maxFPS: Int = 12,
        maxDimension: CGFloat = 480
    ) async throws -> URL {
        let asset = AVURLAsset(url: videoURL)
        let duration = try await asset.load(.duration)
        let rawSeconds = CMTimeGetSeconds(duration)
        let seconds = rawSeconds.isFinite ? max(0.1, min(30.0, rawSeconds)) : 1.0
        let fps = max(6, min(15, maxFPS))
        let maxFrames = 120
        let frameCount = max(1, min(maxFrames, Int((seconds * Double(fps)).rounded(.up))))
        let frameDelay = seconds / Double(frameCount)
        let safeDimension = min(max(120, maxDimension), frameCount > 80 ? 400 : 480)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: safeDimension, height: safeDimension)
        generator.requestedTimeToleranceBefore = CMTime(seconds: frameDelay * 0.4, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: frameDelay * 0.4, preferredTimescale: 600)

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nx_gif_\(UUID().uuidString)")
            .appendingPathExtension("gif")
        try? FileManager.default.removeItem(at: outputURL)

        guard let destination = CGImageDestinationCreateWithURL(
            outputURL as CFURL,
            UTType.gif.identifier as CFString,
            frameCount,
            nil
        ) else {
            throw MediaDownloadError.message("无法初始化 GIF 编码器。")
        }

        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ]
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)

        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: frameDelay,
                kCGImagePropertyGIFUnclampedDelayTime: frameDelay
            ]
        ]

        var writtenFrames = 0
        for idx in 0..<frameCount {
            try Task.checkCancellation()
            let t = CMTime(seconds: Double(idx) * frameDelay, preferredTimescale: 600)
            if let result = try? await generator.image(at: t) {
                autoreleasepool {
                    CGImageDestinationAddImage(destination, result.image, frameProperties as CFDictionary)
                }
                writtenFrames += 1
            }
        }

        let finalized = autoreleasepool {
            CGImageDestinationFinalize(destination)
        }
        guard writtenFrames > 0, finalized else {
            try? FileManager.default.removeItem(at: outputURL)
            throw MediaDownloadError.message("无法生成动图 GIF 文件。")
        }
        return outputURL
    }

    @MainActor
    static func saveGIF(
        request: VideoPlaybackRequest,
        asAnimatedGIF: Bool = true,
        settings: AppSettingsStore,
        onProgress: (@MainActor (TransferProgressUpdate) -> Void)? = nil
    ) async -> MediaSaveResult {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            return MediaSaveResult(
                success: false,
                message: "未获得相册写入权限，请在系统设置中开启。",
                permissionDenied: true
            )
        }

        let downloadResult = await downloadVideoToTemporaryFile(
            request: request,
            settings: settings,
            onProgress: onProgress
        )
        switch downloadResult {
        case .failure(let err):
            return MediaSaveResult(success: false, message: err.localizedDescription)
        case .success(let mp4URL):
            defer { try? FileManager.default.removeItem(at: mp4URL) }
            if !asAnimatedGIF {
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: mp4URL)
                    }
                    return MediaSaveResult(success: true, message: "已将动图以 MP4 格式保存到系统相册。", savedCount: 1)
                } catch {
                    return MediaSaveResult(success: false, message: "写入相册失败：\(error.localizedDescription)")
                }
            }
            do {
                let gifURL = try await exportVideoToAnimatedGIF(videoURL: mp4URL)
                defer { try? FileManager.default.removeItem(at: gifURL) }
                try await PHPhotoLibrary.shared().performChanges {
                    let creation = PHAssetCreationRequest.forAsset()
                    creation.addResource(with: .photo, fileURL: gifURL, options: nil)
                }
                return MediaSaveResult(success: true, message: "已保存动图 GIF 到系统相册。", savedCount: 1)
            } catch {
                // Fall back to MP4 with an explicit message if GIF conversion fails.
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: mp4URL)
                    }
                    return MediaSaveResult(success: true, message: "GIF 转码失败，已改为 MP4 格式保存到相册。", savedCount: 1)
                } catch {
                    return MediaSaveResult(success: false, message: "保存动图失败：\(error.localizedDescription)")
                }
            }
        }
    }

    /// Downloads a video (direct MP4 preferred via background URLSession, or HLS exported cleanly to MP4)
    /// into a local temporary file, emitting real-time byte & percentage progress updates.
    /// Caller is responsible for deleting the returned file after use.
    @MainActor
    static func downloadVideoToTemporaryFile(
        request: VideoPlaybackRequest,
        overrideURL: URL? = nil,
        quality: VideoSaveQuality = .automatic,
        settings: AppSettingsStore,
        recovery: MediaTransferRecoveryContext? = nil,
        trace: NXDiagnostics.Trace? = nil,
        onProgress: (@MainActor (TransferProgressUpdate) -> Void)? = nil
    ) async -> Result<URL, MediaDownloadError> {
        let candidates = TransferPolicy.downloadCandidates(for: request, overrideURL: overrideURL, quality: quality)
        var lastError = MediaDownloadError.message("未找到可下载的视频地址。")
        if candidates.isEmpty { trace?.record(.noMedia, .failure) }
        for (index, candidateInfo) in candidates.enumerated() {
            let (candidate, isHLS) = candidateInfo
            guard !Task.isCancelled else { return .failure(.cancelled) }
            if index > 0 { trace?.record(.switchSource) }
            trace?.record(isHLS ? .hls : .direct)
            var result: Result<URL, MediaDownloadError>
            if isHLS {
                result = await exportHLSVideoToTemp(url: candidate, request: request, settings: settings, trace: trace, onProgress: onProgress)
            } else {
                result = await downloadDirectVideoToTemp(
                    url: candidate, request: request, settings: settings, recovery: recovery, trace: trace, onProgress: onProgress
                )
                if case .failure(.playlistResponse) = result, !Task.isCancelled {
                    if case .fixed = quality {
                        trace?.record(.playlist, .failure)
                        return .failure(.playlistResponse)
                    }
                    trace?.record(.playlist)
                    result = await exportHLSVideoToTemp(url: candidate, request: request, settings: settings, trace: trace, onProgress: onProgress)
                }
            }
            switch result {
            case .success, .failure(.cancelled):
                return result
            case .failure(let error):
                lastError = error
            }
        }
        return .failure(lastError)
    }

    @MainActor
    static func saveVideo(
        request: VideoPlaybackRequest,
        overrideURL: URL? = nil,
        settings: AppSettingsStore,
        onProgress: (@MainActor (TransferProgressUpdate) -> Void)? = nil
    ) async -> MediaSaveResult {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            return MediaSaveResult(
                success: false,
                message: "未获得相册写入权限，请在系统设置中开启。",
                permissionDenied: true
            )
        }

        let downloadResult = await downloadVideoToTemporaryFile(
            request: request,
            overrideURL: overrideURL,
            settings: settings,
            onProgress: onProgress
        )
        switch downloadResult {
        case .failure(let err):
            return MediaSaveResult(success: false, message: err.localizedDescription)
        case .success(let fileURL):
            defer { try? FileManager.default.removeItem(at: fileURL) }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL)
                }
                return MediaSaveResult(success: true, message: "视频已保存到系统相册。")
            } catch {
                return MediaSaveResult(success: false, message: "写入相册失败：\(error.localizedDescription)")
            }
        }
    }

    @MainActor
    private static func downloadDirectVideoToTemp(
        url: URL,
        request: VideoPlaybackRequest,
        settings: AppSettingsStore,
        recovery: MediaTransferRecoveryContext?,
        trace: NXDiagnostics.Trace?,
        onProgress: (@MainActor (TransferProgressUpdate) -> Void)?
    ) async -> Result<URL, MediaDownloadError> {
        var urlRequest = URLRequest(url: url)
        if let referer = MediaRequestCredentials.safeReferer(request.referer, to: url) {
            urlRequest.setValue(referer, forHTTPHeaderField: "Referer")
        }
        if let ua = request.userAgent, !ua.isEmpty {
            urlRequest.setValue(ua, forHTTPHeaderField: "User-Agent")
        }

        do {
            let result: (URL, URLResponse)
            if let credentials = request.mediaCredentials {
                result = try await downloadWithScopedCookies(
                    urlRequest, url: url, credentials: credentials, settings: settings, onProgress: onProgress
                )
            } else {
                result = try await BackgroundTransferManager.shared.downloadFile(
                    request: urlRequest,
                    proxySettings: settings.proxy,
                    proxyPassword: settings.proxyPassword,
                    recovery: recovery,
                    preferForeground: settings.enhancements.preferForegroundTransfer
                ) { update in
                    onProgress?(update)
                }
            }
            let (stagedFileURL, response) = result

            if Task.isCancelled {
                try? FileManager.default.removeItem(at: stagedFileURL)
                return .failure(.cancelled)
            }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                try? FileManager.default.removeItem(at: stagedFileURL)
                let code = (response as? HTTPURLResponse)?.statusCode
                trace?.record(.download, .failure, http: code)
                return .failure(.message(code.map { "视频下载失败（HTTP \($0)）。" } ?? "未收到有效的视频响应。"))
            }
            if MediaTransferResponse.isPlaylist(http) {
                try? FileManager.default.removeItem(at: stagedFileURL)
                return .failure(.playlistResponse)
            }
            let fileSize = ((try? FileManager.default.attributesOfItem(atPath: stagedFileURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
            guard MediaTransferResponse.validatesFile(http, byteCount: fileSize) else {
                try? FileManager.default.removeItem(at: stagedFileURL)
                trace?.record(.invalidMedia, .failure, http: http.statusCode)
                return .failure(.message("下载响应不是完整的视频文件。"))
            }
            onProgress?(TransferProgressUpdate(fraction: 1.0, bytesCompleted: fileSize, bytesExpected: fileSize))
            return .success(stagedFileURL)
        } catch is CancellationError {
            return .failure(.cancelled)
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            return .failure(.cancelled)
        } catch let httpErr as BackgroundDownloadHTTPError {
            trace?.record(.download, .failure, http: httpErr.statusCode)
            return .failure(.message("视频下载失败（HTTP \(httpErr.statusCode)）。"))
        } catch {
            trace?.record(.download, .failure, error: error)
            return .failure(.message("视频下载失败：\(error.localizedDescription)"))
        }
    }

    @MainActor
    private static func downloadWithScopedCookies(
        _ request: URLRequest,
        url: URL,
        credentials: MediaRequestCredentials,
        settings: AppSettingsStore,
        onProgress: (@MainActor (TransferProgressUpdate) -> Void)?
    ) async throws -> (URL, URLResponse) {
        var request = request
        request.setValue(credentials.cookieHeader(for: url), forHTTPHeaderField: "Cookie")
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 600
        ProxyManager.apply(to: config, settings: settings.proxy, password: settings.proxyPassword)
        let delegate = ScopedMediaDownloadDelegate(originalURL: url, credentials: credentials, onProgress: onProgress)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let downloadTask = session.downloadTask(with: request)
        let (destination, response) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.bindContinuation(continuation)
                if Task.isCancelled {
                    downloadTask.cancel()
                } else {
                    downloadTask.resume()
                }
            }
        } onCancel: {
            downloadTask.cancel()
        }
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: destination)
            throw CancellationError()
        }
        return (destination, response)
    }

    @MainActor private static let exportSlots = TransferSlots(1)

    @MainActor
    private static func exportHLSVideoToTemp(
        url: URL,
        request: VideoPlaybackRequest,
        settings: AppSettingsStore,
        trace: NXDiagnostics.Trace?,
        onProgress: (@MainActor (TransferProgressUpdate) -> Void)?
    ) async -> Result<URL, MediaDownloadError> {
        // Both known playlists and a direct URL that returns HLS pass this gate.
        let slot = UUID()
        do { try await exportSlots.acquire(slot) } catch { return .failure(.cancelled) }
        defer { exportSlots.release(slot) }
        trace?.record(.export)
        var headers: [String: String] = [:]
        if let referer = MediaRequestCredentials.safeReferer(request.referer, to: url) { headers["Referer"] = referer }
        if let ua = request.userAgent, !ua.isEmpty { headers["User-Agent"] = ua }

        var retainedLoader: ProxiedAssetResourceLoader?
        let loaderQueue = DispatchQueue(label: "org.nx.mediaSaver.hlsExport")
        let asset: AVURLAsset
        if settings.proxy.isEnabled,
           let proxiedURL = ProxiedAssetResourceLoader.proxiedURL(for: url) {
            let loader = ProxiedAssetResourceLoader(
                proxySettings: settings.proxy,
                proxyPassword: settings.proxyPassword,
                headers: headers,
                entryURL: url,
                mediaCredentials: request.mediaCredentials,
                callbackQueue: loaderQueue
            )
            let proxiedAsset = AVURLAsset(url: proxiedURL)
            proxiedAsset.resourceLoader.setDelegate(loader, queue: loaderQueue)
            retainedLoader = loader
            asset = proxiedAsset
        } else {
            var options: [String: Any] = [:]
            if !headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = headers }
            if let cookies = request.mediaCredentials?.nativeCookies(for: url), !cookies.isEmpty {
                options[AVURLAssetHTTPCookiesKey] = cookies
            }
            asset = AVURLAsset(url: url, options: options.isEmpty ? nil : options)
        }
        defer {
            asset.cancelLoading()
            retainedLoader?.cancelAll()
        }

        let destURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mp4")
        try? FileManager.default.removeItem(at: destURL)

        let preset = AVAssetExportPresetPassthrough
        guard let exporter = AVAssetExportSession(asset: asset, presetName: preset)
                ?? AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            trace?.record(.export, .failure)
            return .failure(.message("当前 HLS 流受限或加密，无法直接导出保存。"))
        }
        exporter.shouldOptimizeForNetworkUse = true

        if #available(iOS 18.0, *) {
            let exportBox = SendableExportBox(exporter)
            let estBytes = await exportBox.estimatedBytes()
            let progressTask: Task<Void, Never>? = onProgress.map { callback in
                Task { @MainActor in
                    for await state in exportBox.exporter.states(updateInterval: 0.15) {
                        if Task.isCancelled { break }
                        if case .exporting(let progress) = state {
                            let frac = min(1.0, max(0.0, progress.fractionCompleted))
                            let doneBytes = estBytes > 0 ? Int64(Double(estBytes) * frac) : 0
                            callback(TransferProgressUpdate(fraction: frac, bytesCompleted: doneBytes, bytesExpected: estBytes))
                        }
                    }
                }
            }
            defer { progressTask?.cancel() }
            do {
                try await exportBox.exporter.export(to: destURL, as: .mp4)
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: destURL)
                return .failure(.cancelled)
            } catch {
                try? FileManager.default.removeItem(at: destURL)
                if Task.isCancelled { return .failure(.cancelled) }
                trace?.record(.export, .failure, error: error)
                return .failure(.message("HLS 视频导出失败：\(error.localizedDescription)"))
            }
        } else {
            exporter.outputURL = destURL
            exporter.outputFileType = .mp4

            let progressPollTask: Task<Void, Never>? = onProgress.map { callback in
                Task { @MainActor in
                    while !Task.isCancelled {
                        let frac = Double(min(1.0, max(0.0, exporter.progress)))
                        let estBytes = exporter.estimatedOutputFileLength
                        let doneBytes = estBytes > 0 ? Int64(Double(estBytes) * frac) : 0
                        callback(TransferProgressUpdate(fraction: frac, bytesCompleted: doneBytes, bytesExpected: estBytes))
                        try? await Task.sleep(nanoseconds: 150_000_000)
                    }
                }
            }
            defer { progressPollTask?.cancel() }

            final class LegacyExportGate: @unchecked Sendable {
                private let lock = NSLock()
                private var state: Int = 0 // 0 = pending, 1 = started, 2 = cancelled
                private var resumed = false
                let exporter: AVAssetExportSession
                init(_ exporter: AVAssetExportSession) { self.exporter = exporter }

                func startIfNotCancelled(completion: @escaping @Sendable () -> Void) {
                    lock.lock()
                    if state == 2 {
                        let shouldResume = !resumed
                        resumed = true
                        lock.unlock()
                        if shouldResume { completion() }
                        return
                    }
                    state = 1
                    lock.unlock()
                    exporter.exportAsynchronously {
                        self.lock.lock()
                        let shouldResume = !self.resumed
                        self.resumed = true
                        self.lock.unlock()
                        if shouldResume { completion() }
                    }
                }

                func cancel() {
                    lock.lock()
                    let wasStarted = (state == 1)
                    state = 2
                    lock.unlock()
                    if wasStarted {
                        exporter.cancelExport()
                    }
                }
            }

            let gate = LegacyExportGate(exporter)
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    gate.startIfNotCancelled {
                        continuation.resume()
                    }
                }
            } onCancel: {
                gate.cancel()
            }

            if Task.isCancelled || exporter.status == .cancelled {
                try? FileManager.default.removeItem(at: destURL)
                return .failure(.cancelled)
            }

            guard exporter.status == .completed else {
                try? FileManager.default.removeItem(at: destURL)
                trace?.record(.export, .failure, error: exporter.error)
                let reason = exporter.error?.localizedDescription ?? "流媒体导出受限"
                return .failure(.message("HLS 视频导出失败：\(reason)"))
            }
        }

        let size = ((try? FileManager.default.attributesOfItem(atPath: destURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
        onProgress?(TransferProgressUpdate(fraction: 1.0, bytesCompleted: size, bytesExpected: size))
        return .success(destURL)
    }

    private static func inferredImageExtension(url: URL, mimeType: String?) -> String {
        if let mime = mimeType?.lowercased() {
            if mime.contains("png") { return "png" }
            if mime.contains("gif") { return "gif" }
            if mime.contains("webp") { return "webp" }
            if mime.contains("heic") { return "heic" }
        }
        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let fmt = comps.queryItems?.first(where: { $0.name == "format" })?.value,
           !fmt.isEmpty {
            return fmt
        }
        let ext = url.pathExtension.lowercased()
        return ext.isEmpty ? "jpg" : ext
    }
}
