import Foundation

/// FIFO admission on the same actor as TransferManager. Restored system tasks
/// occupy slots even when this process has no Swift task for them.
@MainActor
final class TransferSlots {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }
    private let capacity: Int
    private var active = Set<UUID>()
    private var restored = Set<UUID>()
    private var waiters = [Waiter]()

    init(_ capacity: Int) { self.capacity = capacity }

    func restore(_ ids: Set<UUID>) {
        restored = ids
        drain()
    }

    func forgetRestored(_ id: UUID) {
        if restored.remove(id) != nil { drain() }
    }

    func acquire(_ id: UUID) async throws {
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiters.append(Waiter(id: id, continuation: continuation))
                drain()
            }
        } onCancel: {
            Task { @MainActor in
                guard let i = self.waiters.firstIndex(where: { $0.id == id }) else { return }
                self.waiters.remove(at: i).continuation.resume(throwing: CancellationError())
            }
        }
        if Task.isCancelled {
            release(id)
            throw CancellationError()
        }
    }

    func release(_ id: UUID) {
        if active.remove(id) != nil { drain() }
    }

    private func drain() {
        while !waiters.isEmpty && active.count + restored.count < capacity {
            let waiter = waiters.removeFirst()
            active.insert(waiter.id)
            waiter.continuation.resume()
        }
    }
}

enum TransferPolicy {
    static func sameMedia(_ a: String, _ b: String) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        // Only the known CDN path layout has a variant-independent identity.
        let key = NXClip.identity(stream: a, hint: "")
        return key.hasPrefix("cdn/") && key == NXClip.identity(stream: b, hint: "")
    }

    static func matches(_ record: TransferRecord, owner: UUID, destination: TransferDestination,
                        source: String, pinned: GoogleDriveDestination?, target: GoogleDriveDestination?,
                        quality: VideoSaveQuality = .automatic) -> Bool {
        guard record.ownerID == owner, record.status.isActive, record.destination == destination,
              (record.selectedQuality ?? .automatic) == quality,
              sameMedia(record.sourceURL, source) else { return false }
        if destination == .photoLibrary { return true }
        guard let pinned, let target else { return false }
        return pinned.bindingID == target.bindingID && pinned.clientID == target.clientID &&
            pinned.folderName == target.folderName &&
            (target.folderID == nil || pinned.folderID == nil || pinned.folderID == target.folderID)
    }

    /// Manual choices pin the file even when the player is using another rendition.
    /// Automatic and older jobs keep their original direct-file-first fallback policy.
    static func downloadCandidates(for request: VideoPlaybackRequest, overrideURL: URL?,
                                   quality: VideoSaveQuality) -> [(url: URL, isHLS: Bool)] {
        let knownHLS = Set(request.qualityOptions.filter(\.isHLS).map(\.url))
        let urls = quality == .automatic
            ? [overrideURL].compactMap { $0 } + [request.url] + request.fallbackURLs
            : [overrideURL ?? request.url]
        var seen = Set<URL>()
        var files = [(URL, Bool)](), playlists = [(URL, Bool)]()
        for url in urls where MediaRequestCredentials.acceptsMediaURL(url) && seen.insert(url).inserted {
            if quality == .hls || knownHLS.contains(url) || url.pathExtension.lowercased() == "m3u8" {
                if case .fixed = quality { continue }
                playlists.append((url, true))
            } else {
                files.append((url, false))
            }
        }
        return files + playlists
    }

    /// Only confirmed, never-started public jobs can be recreated from disk.
    static func queuedRequest(_ record: TransferRecord, attempt: MediaPersistentAttempt) -> VideoPlaybackRequest? {
        guard record.waiting == .download else { return nil }
        return publicDownloadRequest(record, attempt: attempt)
    }

    /// Public downloads that failed solely due to `nsurlsessiond` daemon/file-staging errors
    /// have not started any Photos or Drive side effects and can safely retry in foreground.
    static func recoverableFailedDownloadRequest(_ record: TransferRecord, attempt: MediaPersistentAttempt) -> VideoPlaybackRequest? {
        publicDownloadRequest(record, attempt: attempt)
    }

    private static func publicDownloadRequest(_ record: TransferRecord, attempt: MediaPersistentAttempt) -> VideoPlaybackRequest? {
        guard record.status == .downloading, record.ownerID != nil,
              attempt.phase == .downloading, !attempt.requiresFreshCookies,
              let url = URL(string: record.sourceURL), url.scheme == "https",
              url.host == "video.twimg.com", !NXClip.safeURL(record.sourceURL).isEmpty else { return nil }
        let fallbacks = (record.selectedQuality ?? .automatic) == .automatic ? record.fallbackURLs.compactMap { raw -> URL? in
            guard let url = URL(string: raw), url.host == "video.twimg.com",
                  !NXClip.safeURL(raw).isEmpty else { return nil }
            return url
        } : []
        return VideoPlaybackRequest(url: url, fallbackURLs: fallbacks, referer: record.referer,
                                    title: record.title, userAgent: nil, cookieHeader: nil)
    }
}
