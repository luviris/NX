import Foundation
import AVFoundation
import CryptoKit
import UniformTypeIdentifiers

fileprivate struct ProxyStreamTaskID: Hashable {
    let session: ObjectIdentifier
    let number: Int

    init(_ session: URLSession, _ task: URLSessionTask) {
        self.session = ObjectIdentifier(session)
        self.number = task.taskIdentifier
    }
}

fileprivate struct ProxyStreamTask {
    let id: ProxyStreamTaskID
    let task: URLSessionDataTask
}

/// Shared multiplexed `URLSession` hub for proxied video streaming so HTTP/2 + SOCKS5/HTTP CONNECT
/// + TLS 1.3 connections to `video.twimg.com` stay warm across prewarmed and played videos instead
/// of paying a cold proxy handshake on every single video tap.
private final class ProxyStreamSessionHub: NSObject, URLSessionDataDelegate {
    static let shared = ProxyStreamSessionHub()

    private let lock = NSLock()
    private var session: URLSession?
    private var proxySignature: String = ""
    private var handlersByTaskID: [ProxyStreamTaskID: ProxiedAssetResourceLoader] = [:]
    private lazy var delegateQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "org.nx.player.sharedProxyStreamQueue"
        q.maxConcurrentOperationCount = 1
        return q
    }()

    func dataTask(
        for request: URLRequest,
        proxySettings: ProxySettings,
        proxyPassword: String,
        owner: ProxiedAssetResourceLoader
    ) -> ProxyStreamTask {
        let passwordDigest = SHA256.hash(data: Data(proxyPassword.utf8)).map { String(format: "%02x", $0) }.joined()
        let sig = "\(proxySettings.isEnabled)|\(proxySettings.type.rawValue)|\(proxySettings.host)|\(proxySettings.port)|\(proxySettings.username)|\(passwordDigest)"
        lock.lock()
        let activeSession: URLSession
        if let existing = session, proxySignature == sig {
            activeSession = existing
        } else {
            session?.finishTasksAndInvalidate()
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 45
            config.timeoutIntervalForResource = 600
            config.httpCookieAcceptPolicy = .never
            config.httpShouldSetCookies = false
            config.httpMaximumConnectionsPerHost = 6
            ProxyManager.apply(to: config, settings: proxySettings, password: proxyPassword)
            let created = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
            session = created
            proxySignature = sig
            activeSession = created
        }
        let task = activeSession.dataTask(with: request)
        let id = ProxyStreamTaskID(activeSession, task)
        handlersByTaskID[id] = owner
        lock.unlock()
        return ProxyStreamTask(id: id, task: task)
    }

    func unregisterTask(_ taskID: ProxyStreamTaskID) {
        lock.lock()
        handlersByTaskID.removeValue(forKey: taskID)
        lock.unlock()
    }

    private func owner(for taskID: ProxyStreamTaskID) -> ProxiedAssetResourceLoader? {
        lock.lock()
        let owner = handlersByTaskID[taskID]
        lock.unlock()
        return owner
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let id = ProxyStreamTaskID(session, dataTask)
        guard let owner = owner(for: id) else {
            completionHandler(.cancel)
            return
        }
        owner.handleDidReceive(id: id, response: response, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let id = ProxyStreamTaskID(session, dataTask)
        owner(for: id)?.handleDidReceive(id: id, dataTask: dataTask, data: data)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(owner(for: ProxyStreamTaskID(session, task))?.requestForRedirect(request))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = ProxyStreamTaskID(session, task)
        lock.lock()
        let owner = handlersByTaskID.removeValue(forKey: id)
        lock.unlock()
        owner?.handleDidComplete(id: id, error: error)
    }
}

/// Streams `AVURLAsset` media requests (MP4 byte-ranges and HLS `.m3u8` playlists/segments)
/// through NX's persistent proxy-configured `URLSession` chunk-by-chunk using `URLSessionDataDelegate`.
final class ProxiedAssetResourceLoader: NSObject, AVAssetResourceLoaderDelegate {
    private final class PendingLoad {
        let loadingRequest: AVAssetResourceLoadingRequest
        let targetURL: URL
        let isPlaylistHint: Bool
        var isHLSPlaylist: Bool = false
        var finalResponseURL: URL?
        var playlistBuffer: Data = Data()

        init(loadingRequest: AVAssetResourceLoadingRequest, targetURL: URL, isPlaylistHint: Bool) {
            self.loadingRequest = loadingRequest
            self.targetURL = targetURL
            self.isPlaylistHint = isPlaylistHint
        }
    }

    private let proxySettings: ProxySettings
    private let proxyPassword: String
    private let customHeaders: [String: String]
    private let entryURL: URL
    private let mediaCredentials: MediaRequestCredentials?
    private let preferredQuality: VideoQualityPreference
    private let callbackQueue: DispatchQueue?
    private let lock = NSLock()
    private var pendingByTaskID: [ProxyStreamTaskID: PendingLoad] = [:]
    private var taskByRequestKey: [ObjectIdentifier: ProxyStreamTask] = [:]
    private var isCancelled: Bool = false

    private static let httpProxyScheme = "ocproxy-http"
    private static let httpsProxyScheme = "ocproxy-https"
    private static let maxPlaylistBufferBytes = 4 * 1024 * 1024

    init(
        proxySettings: ProxySettings,
        proxyPassword: String,
        headers: [String: String],
        entryURL: URL,
        mediaCredentials: MediaRequestCredentials? = nil,
        preferredQuality: VideoQualityPreference = .autoFast,
        callbackQueue: DispatchQueue? = nil
    ) {
        self.proxySettings = proxySettings
        self.proxyPassword = proxyPassword
        self.customHeaders = headers.filter {
            !["cookie", "authorization", "proxy-authorization"].contains($0.key.lowercased())
        }
        self.entryURL = entryURL
        self.mediaCredentials = mediaCredentials
        self.preferredQuality = preferredQuality
        self.callbackQueue = callbackQueue
        super.init()
    }

    static func proxiedURL(for originalURL: URL) -> URL? {
        guard var comps = URLComponents(url: originalURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        switch comps.scheme?.lowercased() {
        case "http":
            comps.scheme = httpProxyScheme
        case "https":
            comps.scheme = httpsProxyScheme
        default:
            return nil
        }
        return comps.url
    }

    static func originalURL(from proxiedURL: URL) -> URL? {
        guard var comps = URLComponents(url: proxiedURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        switch comps.scheme?.lowercased() {
        case httpProxyScheme:
            comps.scheme = "http"
        case httpsProxyScheme:
            comps.scheme = "https"
        default:
            return proxiedURL
        }
        return comps.url
    }

    func cancelAll() {
        lock.lock()
        isCancelled = true
        let tasks = Array(taskByRequestKey.values)
        taskByRequestKey.removeAll()
        pendingByTaskID.removeAll()
        lock.unlock()

        for task in tasks {
            ProxyStreamSessionHub.shared.unregisterTask(task.id)
            task.task.cancel()
        }
    }

    private static func allowsRefererSharing(entryURL: URL, targetURL: URL) -> Bool {
        if MediaRequestCredentials.sameOrigin(entryURL, targetURL) { return true }
        guard entryURL.scheme?.lowercased() == targetURL.scheme?.lowercased(),
              let h1 = entryURL.host?.lowercased(),
              let h2 = targetURL.host?.lowercased() else {
            return false
        }
        let r1 = PublicSuffixHelper.registrableDomain(of: h1)
        let r2 = PublicSuffixHelper.registrableDomain(of: h2)
        return !r1.isEmpty && r1 == r2
    }

    private static func isPlaylistURLHint(_ url: URL) -> Bool {
        if url.pathExtension.lowercased() == "m3u8" { return true }
        let lowerPath = url.path.lowercased()
        if lowerPath.contains(".m3u8") { return true }
        if let query = url.query?.lowercased(), query.contains("m3u8") { return true }
        return false
    }

    fileprivate func requestForRedirect(_ request: URLRequest) -> URLRequest? {
        guard let url = request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil else { return nil }
        var redirected = request
        redirected.setValue(mediaCredentials?.cookieHeader(for: url), forHTTPHeaderField: "Cookie")
        if !Self.allowsRefererSharing(entryURL: entryURL, targetURL: url) {
            redirected.setValue(nil, forHTTPHeaderField: "Referer")
        }
        if !MediaRequestCredentials.sameOrigin(entryURL, url) {
            redirected.setValue(nil, forHTTPHeaderField: "Authorization")
            redirected.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
        }
        return redirected
    }

    deinit {
        cancelAll()
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard let reqURL = loadingRequest.request.url,
              let targetURL = Self.originalURL(from: reqURL), MediaRequestCredentials.acceptsMediaURL(targetURL) else {
            return false
        }

        lock.lock()
        let cancelled = isCancelled
        lock.unlock()
        guard !cancelled else { return false }

        var urlRequest = URLRequest(url: targetURL)
        urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
        for (k, v) in customHeaders {
            if k.caseInsensitiveCompare("Referer") != .orderedSame || Self.allowsRefererSharing(entryURL: entryURL, targetURL: targetURL) {
                urlRequest.setValue(v, forHTTPHeaderField: k)
            }
        }
        urlRequest.setValue(mediaCredentials?.cookieHeader(for: targetURL), forHTTPHeaderField: "Cookie")

        let isPlaylistHint = Self.isPlaylistURLHint(targetURL)
        if !isPlaylistHint, let dataReq = loadingRequest.dataRequest {
            let start = dataReq.requestedOffset
            if dataReq.requestsAllDataToEndOfResource {
                urlRequest.setValue("bytes=\(start)-", forHTTPHeaderField: "Range")
            } else if dataReq.requestedLength > 0 {
                let end = start + Int64(dataReq.requestedLength) - 1
                urlRequest.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
            }
        }

        let task = ProxyStreamSessionHub.shared.dataTask(
            for: urlRequest,
            proxySettings: proxySettings,
            proxyPassword: proxyPassword,
            owner: self
        )
        let pending = PendingLoad(loadingRequest: loadingRequest, targetURL: targetURL, isPlaylistHint: isPlaylistHint)
        let requestKey = ObjectIdentifier(loadingRequest)

        lock.lock()
        guard !isCancelled else {
            lock.unlock()
            ProxyStreamSessionHub.shared.unregisterTask(task.id)
            task.task.cancel()
            return false
        }
        pendingByTaskID[task.id] = pending
        taskByRequestKey[requestKey] = task
        lock.unlock()

        task.task.resume()
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        let key = ObjectIdentifier(loadingRequest)
        lock.lock()
        let task = taskByRequestKey.removeValue(forKey: key)
        if let task {
            pendingByTaskID.removeValue(forKey: task.id)
        }
        lock.unlock()
        if let task {
            ProxyStreamSessionHub.shared.unregisterTask(task.id)
            task.task.cancel()
        }
    }

    private func deliverOnCallbackQueue(_ work: @escaping () -> Void) {
        if let callbackQueue {
            callbackQueue.async(execute: work)
        } else {
            work()
        }
    }

    private func isLoaderCancelled() -> Bool {
        lock.lock()
        let cancelled = isCancelled
        lock.unlock()
        return cancelled
    }

    fileprivate func handleDidReceive(
        id: ProxyStreamTaskID,
        response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let pending = lookupPending(for: id), !isLoaderCancelled() else {
            completionHandler(.cancel)
            return
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            _ = removePending(for: id)
            let req = pending.loadingRequest
            deliverOnCallbackQueue {
                guard !req.isCancelled, !req.isFinished else { return }
                req.finishLoading(with: URLError(.badServerResponse))
            }
            completionHandler(.cancel)
            return
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            _ = removePending(for: id)
            let statusCode = httpResponse.statusCode
            let req = pending.loadingRequest
            deliverOnCallbackQueue {
                guard !req.isCancelled, !req.isFinished else { return }
                req.finishLoading(
                    with: NSError(
                        domain: "NX.ProxiedLoader",
                        code: statusCode,
                        userInfo: [NSLocalizedDescriptionKey: "媒体服务器返回 HTTP \(statusCode)"]
                    )
                )
            }
            completionHandler(.cancel)
            return
        }

        let mime = httpResponse.mimeType?.lowercased() ?? ""
        pending.finalResponseURL = httpResponse.url ?? pending.targetURL
        pending.isHLSPlaylist = pending.isPlaylistHint || mime.contains("mpegurl")

        if !pending.isHLSPlaylist {
            let contentType: String
            if let uti = UTType(mimeType: mime)?.identifier {
                contentType = uti
            } else if pending.targetURL.pathExtension.lowercased() == "ts" {
                contentType = UTType.mpeg2TransportStream.identifier
            } else {
                contentType = UTType.mpeg4Movie.identifier
            }
            let acceptRanges = (httpResponse.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased()
            let hasContentRange = httpResponse.value(forHTTPHeaderField: "Content-Range") != nil
            let byteRangeSupported = (acceptRanges == "bytes") || hasContentRange || httpResponse.statusCode == 206
            let totalLen = Self.resolveTotalLength(from: httpResponse)
            let req = pending.loadingRequest
            deliverOnCallbackQueue {
                guard !req.isCancelled, !req.isFinished, let info = req.contentInformationRequest else { return }
                info.contentType = contentType
                info.isByteRangeAccessSupported = byteRangeSupported
                if totalLen > 0 {
                    info.contentLength = totalLen
                }
            }
        }

        completionHandler(.allow)
    }

    fileprivate func handleDidReceive(id: ProxyStreamTaskID, dataTask: URLSessionDataTask, data: Data) {
        guard let pending = lookupPending(for: id), !isLoaderCancelled() else {
            dataTask.cancel()
            return
        }

        if pending.isHLSPlaylist {
            if pending.playlistBuffer.count + data.count <= Self.maxPlaylistBufferBytes {
                pending.playlistBuffer.append(data)
            }
        } else {
            let req = pending.loadingRequest
            deliverOnCallbackQueue { [weak dataTask] in
                guard !req.isCancelled, !req.isFinished else {
                    dataTask?.cancel()
                    return
                }
                req.dataRequest?.respond(with: data)
            }
        }
    }

    fileprivate func handleDidComplete(id: ProxyStreamTaskID, error: Error?) {
        guard let pending = removePending(for: id) else { return }
        let req = pending.loadingRequest
        let isHLS = pending.isHLSPlaylist
        let playlistBuffer = isHLS ? pending.playlistBuffer : Data()
        let baseURL = pending.finalResponseURL ?? pending.targetURL
        let quality = preferredQuality

        deliverOnCallbackQueue { [weak self] in
            guard let self, !self.isLoaderCancelled(), !req.isCancelled, !req.isFinished else { return }

            if let error {
                if (error as NSError).code != NSURLErrorCancelled {
                    req.finishLoading(with: error)
                }
                return
            }

            if isHLS, let playlistText = String(data: playlistBuffer, encoding: .utf8) {
                let rewritten = HLSPlaylistHelper.rewriteMasterPlaylist(
                    playlistText,
                    baseURL: baseURL,
                    quality: quality,
                    urlTransform: { Self.proxiedURL(for: $0) ?? $0 }
                )
                let rewrittenData = Data(rewritten.utf8)
                guard !req.isCancelled, !req.isFinished else { return }
                if let info = req.contentInformationRequest {
                    info.contentType = UTType(mimeType: "application/vnd.apple.mpegurl")?.identifier ?? UTType.m3uPlaylist.identifier
                    info.contentLength = Int64(rewrittenData.count)
                    info.isByteRangeAccessSupported = false
                }
                req.dataRequest?.respond(with: rewrittenData)
            }

            guard !req.isCancelled, !req.isFinished else { return }
            req.finishLoading()
        }
    }

    private func lookupPending(for taskID: ProxyStreamTaskID) -> PendingLoad? {
        lock.lock()
        let item = pendingByTaskID[taskID]
        lock.unlock()
        return item
    }

    private func removePending(for taskID: ProxyStreamTaskID) -> PendingLoad? {
        lock.lock()
        let item = pendingByTaskID.removeValue(forKey: taskID)
        if let item {
            taskByRequestKey.removeValue(forKey: ObjectIdentifier(item.loadingRequest))
        }
        lock.unlock()
        return item
    }

    private static func resolveTotalLength(from response: HTTPURLResponse) -> Int64 {
        if let rangeHeader = response.value(forHTTPHeaderField: "Content-Range"),
           let slashIdx = rangeHeader.lastIndex(of: "/") {
            let totalStr = String(rangeHeader[rangeHeader.index(after: slashIdx)...]).trimmingCharacters(in: .whitespaces)
            if let total = Int64(totalStr), total > 0 {
                return total
            }
        }
        if response.expectedContentLength > 0 {
            return response.expectedContentLength
        }
        return 0
    }
}
