import Foundation
import AVFoundation
import UniformTypeIdentifiers

/// Parses and reorders HLS Master `.m3u8` playlists so `AVPlayer` starts directly on the user's
/// preferred resolution (e.g., 1080p for `.high`, 720p for `.autoFast`, 480p for `.dataSaver`)
/// instead of X's default lowest-bitrate 360p first entry — while keeping all other variants
/// available for graceful ABR step-down and instant 2-second HLS scrubbing.
enum HLSPlaylistHelper {
    private static let variantTag = "#EXT-X-STREAM-INF:"
    private static let variantAttributePattern = try? NSRegularExpression(
        pattern: #"(?:^|,)[ \t]*([A-Z0-9-]+)=("[^"]*"|[^",]+)(?=,|$)"#
    )

    private struct VariantPair {
        let infLine: String
        let uriLine: String
        let shortEdge: Int
        let bandwidth: Int
    }

    static func rewriteMasterPlaylist(
        _ text: String,
        baseURL: URL,
        quality: VideoQualityPreference,
        urlTransform: (URL) -> URL
    ) -> String {
        let lines = text.components(separatedBy: .newlines)
        let isMaster = lines.contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix(variantTag) }

        // If this is a media sub-playlist (segments, not master), only resolve/transform URIs.
        if !isMaster {
            return lines.map { line in
                rewriteLineURI(line, baseURL: baseURL, urlTransform: urlTransform)
            }.joined(separator: "\n")
        }

        var headerLines: [String] = []
        var variants: [VariantPair] = []
        var trailerLines: [String] = []
        var seenFirstVariant = false

        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix(variantTag) {
                seenFirstVariant = true
                // Find the corresponding URI line immediately following #EXT-X-STREAM-INF
                var uriIdx = i + 1
                while uriIdx < lines.count && lines[uriIdx].trimmingCharacters(in: .whitespaces).isEmpty {
                    uriIdx += 1
                }
                if uriIdx < lines.count {
                    let rawURI = lines[uriIdx].trimmingCharacters(in: .whitespaces)
                    let rewrittenURI = resolveAndTransformURI(rawURI, baseURL: baseURL, urlTransform: urlTransform)
                    let attributes = parseVariantAttributes(String(trimmed.dropFirst(variantTag.count)))
                    variants.append(VariantPair(
                        infLine: line,
                        uriLine: rewrittenURI,
                        shortEdge: attributes.shortEdge,
                        bandwidth: attributes.bandwidth
                    ))
                    i = uriIdx + 1
                    continue
                }
            }

            let rewritten = rewriteLineURI(line, baseURL: baseURL, urlTransform: urlTransform)
            if !seenFirstVariant {
                headerLines.append(rewritten)
            } else {
                trailerLines.append(rewritten)
            }
            i += 1
        }

        let orderedVariants = orderVariants(variants, for: quality)
        var output = headerLines
        for v in orderedVariants {
            output.append(v.infLine)
            output.append(v.uriLine)
        }
        output.append(contentsOf: trailerLines)
        return output.joined(separator: "\n")
    }

    private static func orderVariants(_ variants: [VariantPair], for quality: VideoQualityPreference) -> [VariantPair] {
        guard variants.count > 1 else { return variants }
        let desc = variants.sorted { lhs, rhs in
            if lhs.shortEdge != rhs.shortEdge { return lhs.shortEdge > rhs.shortEdge }
            return lhs.bandwidth > rhs.bandwidth
        }

        let preferredIndex: Int?
        switch quality {
        case .high, .mp4Direct:
            return desc
        case .autoFast:
            preferredIndex = desc.firstIndex { $0.shortEdge > 0 && $0.shortEdge <= 760 }
        case .dataSaver:
            preferredIndex = desc.firstIndex { $0.shortEdge > 0 && $0.shortEdge <= 500 }
            if preferredIndex == nil { return Array(desc.reversed()) }
        }

        guard let preferredIndex, preferredIndex > 0 else { return desc }
        var ordered = desc
        let preferred = ordered.remove(at: preferredIndex)
        ordered.insert(preferred, at: 0)
        return ordered
    }

    private static func parseVariantAttributes(_ attributes: String) -> (shortEdge: Int, bandwidth: Int) {
        guard let variantAttributePattern else { return (0, 0) }
        var shortEdge = 0
        var bandwidth = 0
        let range = NSRange(attributes.startIndex..., in: attributes)
        for match in variantAttributePattern.matches(in: attributes, range: range) {
            guard let name = Range(match.range(at: 1), in: attributes),
                  let value = Range(match.range(at: 2), in: attributes) else { continue }
            let rawValue = attributes[value].trimmingCharacters(in: .whitespaces)
            switch attributes[name] {
            case "RESOLUTION":
                let parts = rawValue.split(separator: "x", omittingEmptySubsequences: false)
                if parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]) {
                    shortEdge = min(width, height)
                }
            case "BANDWIDTH":
                bandwidth = Int(rawValue) ?? 0
            default:
                break
            }
        }
        return (shortEdge, bandwidth)
    }

    private static func rewriteLineURI(
        _ line: String,
        baseURL: URL,
        urlTransform: (URL) -> URL
    ) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return line }
        if trimmed.hasPrefix("#") {
            return rewriteURIAttributes(in: line, baseURL: baseURL, urlTransform: urlTransform)
        }
        return resolveAndTransformURI(trimmed, baseURL: baseURL, urlTransform: urlTransform)
    }

    private static func resolveAndTransformURI(
        _ rawURI: String,
        baseURL: URL,
        urlTransform: (URL) -> URL
    ) -> String {
        guard let resolved = URL(string: rawURI, relativeTo: baseURL)?.absoluteURL else {
            return rawURI
        }
        return urlTransform(resolved).absoluteString
    }

    private static func rewriteURIAttributes(
        in line: String,
        baseURL: URL,
        urlTransform: (URL) -> URL
    ) -> String {
        guard line.contains("URI=\""),
              let regex = try? NSRegularExpression(pattern: #"URI="([^"]+)""#) else {
            return line
        }
        let nsLine = line as NSString
        let matches = regex.matches(in: line, range: NSRange(location: 0, length: nsLine.length))
        guard !matches.isEmpty else { return line }

        var mutable = line
        for match in matches.reversed() {
            guard match.numberOfRanges >= 2,
                  let range = Range(match.range(at: 1), in: mutable) else {
                continue
            }
            let rawURI = String(mutable[range])
            let transformed = resolveAndTransformURI(rawURI, baseURL: baseURL, urlTransform: urlTransform)
            mutable.replaceSubrange(range, with: transformed)
        }
        return mutable
    }
}

/// Zero-overhead `AVAssetResourceLoaderDelegate` for direct (non-proxy) HLS playback:
/// Intercepts ONLY the single ~1 KB Master `.m3u8` playlist to put the user's preferred quality
/// tier first, while rewriting all sub-playlists and segments to native `https://` URLs so
/// Apple CoreMedia downloads every single media chunk directly over HTTP/2 & HTTP/3.
final class HLSMasterRewriteLoader: NSObject, AVAssetResourceLoaderDelegate {
    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config)
    }()

    private let quality: VideoQualityPreference
    private let callbackQueue: DispatchQueue?
    private let lock = NSLock()
    private var activeTasks: [ObjectIdentifier: URLSessionDataTask] = [:]
    private var isCancelled = false

    private static let httpScheme = "nxhls-http"
    private static let httpsScheme = "nxhls-https"

    init(quality: VideoQualityPreference, callbackQueue: DispatchQueue? = nil) {
        self.quality = quality
        self.callbackQueue = callbackQueue
        super.init()
    }

    static func rewriteURL(for originalURL: URL) -> URL? {
        guard var comps = URLComponents(url: originalURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        switch comps.scheme?.lowercased() {
        case "http": comps.scheme = httpScheme
        case "https": comps.scheme = httpsScheme
        default: return nil
        }
        return comps.url
    }

    static func originalURL(from customURL: URL) -> URL? {
        guard var comps = URLComponents(url: customURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        switch comps.scheme?.lowercased() {
        case httpScheme: comps.scheme = "http"
        case httpsScheme: comps.scheme = "https"
        default: return customURL
        }
        return comps.url
    }

    func cancelAll() {
        lock.lock()
        if isCancelled {
            lock.unlock()
            return
        }
        isCancelled = true
        let tasks = Array(activeTasks.values)
        activeTasks.removeAll()
        lock.unlock()
        tasks.forEach { $0.cancel() }
    }

    deinit {
        cancelAll()
    }

    private func deliverOnCallbackQueue(_ work: @escaping () -> Void) {
        if let callbackQueue {
            callbackQueue.async(execute: work)
        } else {
            work()
        }
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard let reqURL = loadingRequest.request.url,
              let targetURL = Self.originalURL(from: reqURL) else {
            return false
        }

        let key = ObjectIdentifier(loadingRequest)
        let qualityPref = self.quality

        lock.lock()
        guard !isCancelled else {
            lock.unlock()
            return false
        }
        let task = Self.sharedSession.dataTask(with: targetURL) { [weak self] data, response, error in
            guard let self else { return }
            self.removeTask(for: key)
            self.deliverOnCallbackQueue { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let cancelled = self.isCancelled
                self.lock.unlock()
                guard !cancelled, !loadingRequest.isCancelled, !loadingRequest.isFinished else { return }

                if let error {
                    if (error as NSError).code != NSURLErrorCancelled {
                        loadingRequest.finishLoading(with: error)
                    }
                    return
                }
                guard let httpResp = response as? HTTPURLResponse,
                      (200...299).contains(httpResp.statusCode),
                      let data,
                      let text = String(data: data, encoding: .utf8) else {
                    loadingRequest.finishLoading(with: URLError(.badServerResponse))
                    return
                }

                let baseURL = httpResp.url ?? targetURL
                let rewritten = HLSPlaylistHelper.rewriteMasterPlaylist(
                    text,
                    baseURL: baseURL,
                    quality: qualityPref,
                    urlTransform: { $0 } // Keep native https:// URLs so all segments bypass Swift completely!
                )
                let outData = Data(rewritten.utf8)
                guard !loadingRequest.isCancelled, !loadingRequest.isFinished else { return }
                if let info = loadingRequest.contentInformationRequest {
                    info.contentType = UTType(mimeType: "application/vnd.apple.mpegurl")?.identifier ?? UTType.m3uPlaylist.identifier
                    info.contentLength = Int64(outData.count)
                    info.isByteRangeAccessSupported = false
                }
                loadingRequest.dataRequest?.respond(with: outData)
                loadingRequest.finishLoading()
            }
        }
        activeTasks[key] = task
        lock.unlock()

        task.resume()
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        let key = ObjectIdentifier(loadingRequest)
        removeTask(for: key)?.cancel()
    }

    @discardableResult
    private func removeTask(for key: ObjectIdentifier) -> URLSessionDataTask? {
        lock.lock()
        let task = activeTasks.removeValue(forKey: key)
        lock.unlock()
        return task
    }
}
