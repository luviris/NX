import CryptoKit
import Foundation

protocol ReaderXWebTransactionIDProviding: Sendable {
    func transactionID(method: String, path: String) async -> String?
}

struct ReaderXWebTransactionSnapshot: Codable, Equatable, Sendable {
    let keyBytes: [UInt8]
    let animationKey: String
    var loadedAt: Date = Date()
    var keyByteIndices: [Int]? = nil

    var isValid: Bool {
        let maxIndex = max(5, keyByteIndices?.max() ?? 34)
        return keyBytes.count > maxIndex && !animationKey.isEmpty
    }
}

protocol ReaderXWebTransactionStoring: Sendable {
    func loadTransactionSnapshot() -> ReaderXWebTransactionSnapshot?
    func saveTransactionSnapshot(_ snapshot: ReaderXWebTransactionSnapshot?)
}

actor ReaderXWebTransactionIDProvider: ReaderXWebTransactionIDProviding {
    private static let defaultUserAgent: String = {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let major = max(16, os.majorVersion)
        let minor = max(0, os.minorVersion)
        return "Mozilla/5.0 (iPhone; CPU iPhone OS \(major)_\(minor) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(major).\(minor) Mobile/15E148 Safari/604.1"
    }()

    private static var acceptLanguageHeader: String {
        let langs = Locale.preferredLanguages.prefix(3)
        guard !langs.isEmpty else { return "en-US,en;q=0.9" }
        return langs.enumerated().map { idx, lang in
            idx == 0 ? lang : String(format: "%@;q=%.1f", lang, max(0.1, 1.0 - Double(idx) * 0.1))
        }.joined(separator: ",")
    }

    private let sessions: any ReaderXWebSessionProviding
    private let transport: any ReaderXWebTransport
    private let userAgent: String
    private let lifetime: TimeInterval
    private let storage: (any ReaderXWebTransactionStoring)?
    private let diagnostics: (any ReaderDiagnosticsReporting)?
    private let now: @Sendable () -> Date
    private let failureBaseCooldown: TimeInterval
    private let failureMaxCooldown: TimeInterval
    private var snapshot: ReaderXWebTransactionSnapshot?
    private var loadedAt: Date?
    private var failedUntil: Date?
    private var consecutiveFailures = 0
    private var loadTask: Task<ReaderXWebTransactionSnapshot?, Never>?

    init(
        sessions: any ReaderXWebSessionProviding,
        transport: any ReaderXWebTransport = ReaderXWebURLSessionTransport(),
        userAgent: String? = nil,
        lifetime: TimeInterval = 6 * 3600,
        storage: (any ReaderXWebTransactionStoring)? = nil,
        diagnostics: (any ReaderDiagnosticsReporting)? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        failureBaseCooldown: TimeInterval = 30,
        failureMaxCooldown: TimeInterval = 300
    ) {
        self.sessions = sessions
        self.transport = transport
        let trimmedUA = userAgent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.userAgent = trimmedUA.isEmpty ? Self.defaultUserAgent : trimmedUA
        self.lifetime = lifetime
        self.storage = storage
        self.diagnostics = diagnostics
        self.now = now
        self.failureBaseCooldown = max(0, failureBaseCooldown)
        self.failureMaxCooldown = max(failureBaseCooldown, failureMaxCooldown)
        if let cached = storage?.loadTransactionSnapshot(), cached.isValid {
            self.snapshot = cached
            self.loadedAt = cached.loadedAt
        }
    }

    func transactionID(method: String, path: String) async -> String? {
        guard let snapshot = await currentSnapshot() else { return nil }
        return ReaderXWebTransactionGenerator.transactionID(
            method: method,
            path: path,
            keyBytes: snapshot.keyBytes,
            animationKey: snapshot.animationKey
        )
    }

    func seed(_ fresh: ReaderXWebTransactionSnapshot) {
        guard fresh.isValid else { return }
        snapshot = fresh
        loadedAt = fresh.loadedAt
        failedUntil = nil
        consecutiveFailures = 0
        storage?.saveTransactionSnapshot(fresh)
    }

    func invalidate() {
        loadTask?.cancel()
        loadTask = nil
        snapshot = nil
        loadedAt = nil
        failedUntil = nil
        consecutiveFailures = 0
        storage?.saveTransactionSnapshot(nil)
    }

    func hasWarmSnapshot(now: Date = Date()) -> Bool {
        guard let snapshot, snapshot.isValid, let loadedAt else { return false }
        return now.timeIntervalSince(loadedAt) < lifetime
    }

    private func currentSnapshot() async -> ReaderXWebTransactionSnapshot? {
        let currentTime = now()
        if let snapshot, let loadedAt,
           currentTime.timeIntervalSince(loadedAt) < lifetime {
            return snapshot
        }
        if let failedUntil, currentTime < failedUntil {
            return snapshot
        }
        if let loadTask { return await loadTask.value }
        let staleFallback = snapshot
        let task = Task { await self.loadSnapshot() }
        loadTask = task
        defer { loadTask = nil }
        let value = await task.value
        if let value {
            snapshot = value
            loadedAt = value.loadedAt
            failedUntil = nil
            consecutiveFailures = 0
            storage?.saveTransactionSnapshot(value)
            return value
        }
        return staleFallback
    }

    private func recordFailureBackoff(response: HTTPURLResponse? = nil) {
        guard failureBaseCooldown > 0 else { return }
        let currentTime = now()
        consecutiveFailures += 1
        if let response, response.statusCode == 429 {
            if let retryAfter = Self.retryAfterSeconds(from: response, now: currentTime) {
                failedUntil = currentTime.addingTimeInterval(min(failureMaxCooldown, max(10, retryAfter)))
                return
            }
            if let remRaw = response.value(forHTTPHeaderField: "x-rate-limit-remaining"),
               Int(remRaw.trimmingCharacters(in: .whitespacesAndNewlines)) == 0,
               let resetRaw = response.value(forHTTPHeaderField: "x-rate-limit-reset"),
               let epoch = TimeInterval(resetRaw.trimmingCharacters(in: .whitespacesAndNewlines)),
               epoch > currentTime.timeIntervalSince1970 {
                let delay = min(failureMaxCooldown, max(15, epoch - currentTime.timeIntervalSince1970))
                failedUntil = currentTime.addingTimeInterval(delay)
                return
            }
        }
        let multiplier = pow(2.0, Double(min(consecutiveFailures - 1, 4)))
        let delay = min(failureMaxCooldown, failureBaseCooldown * multiplier)
        failedUntil = currentTime.addingTimeInterval(delay)
    }

    private static func retryAfterSeconds(from response: HTTPURLResponse, now: Date) -> TimeInterval? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let seconds = TimeInterval(raw), seconds.isFinite, seconds > 0 {
            return seconds
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
        if let date = formatter.date(from: raw), date > now {
            return date.timeIntervalSince(now)
        }
        return nil
    }

    private func loadSnapshot() async -> ReaderXWebTransactionSnapshot? {
        let started = ProcessInfo.processInfo.systemUptime
        guard let session = await sessions.session(),
              let url = URL(string: "https://x.com/home") else {
            diagnostics?.record(operation: .transaction, elapsedMs: 0,
                                outcome: .failed(failure: .forbidden, http: nil, error: nil))
            return nil
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(
            "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            forHTTPHeaderField: "Accept"
        )
        request.setValue(Self.acceptLanguageHeader, forHTTPHeaderField: "Accept-Language")
        request.setValue("document", forHTTPHeaderField: "Sec-Fetch-Dest")
        request.setValue("navigate", forHTTPHeaderField: "Sec-Fetch-Mode")
        request.setValue("none", forHTTPHeaderField: "Sec-Fetch-Site")
        request.setValue("1", forHTTPHeaderField: "Upgrade-Insecure-Requests")
        request.setValue(session.cookieHeader, forHTTPHeaderField: "Cookie")
        do {
            let (data, response): (Data, HTTPURLResponse) = try await {
                do {
                    return try await transport.send(request)
                } catch {
                    guard ReaderXWebSource.isTransientBootstrapTransportError(error), !Task.isCancelled else {
                        throw error
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { throw CancellationError() }
                    return try await transport.send(request)
                }
            }()
            let currentNow = now()
            let responseCookies = ReaderXWebCookieSelection.extractResponseCookies(from: response, now: currentNow)
            if !responseCookies.isEmpty {
                await sessions.mergeResponseCookies(responseCookies, forUserID: session.userID)
                if let rotatedCT0 = responseCookies.last(where: { $0.name == "ct0" && !$0.value.isEmpty && !$0.isExpired(at: currentNow) }),
                   rotatedCT0.value != session.csrfToken {
                    await sessions.updateCSRFToken(rotatedCT0.value)
                }
            }
            let elapsed = Int(max(0, ProcessInfo.processInfo.systemUptime - started) * 1000)
            if Self.isLoginRedirect(response) {
                recordFailureBackoff(response: response)
                diagnostics?.record(operation: .transaction, elapsedMs: elapsed,
                                    outcome: .failed(failure: .forbidden, http: response.statusCode, error: nil))
                return nil
            }
            guard (200...299).contains(response.statusCode),
                  let html = String(data: data, encoding: .utf8) else {
                recordFailureBackoff(response: response)
                let failure: ReaderFailure = (response.statusCode == 401 || response.statusCode == 403)
                    ? .forbidden : (response.statusCode == 429 ? .limited : .unavailable)
                diagnostics?.record(operation: .transaction, elapsedMs: elapsed,
                                    outcome: .failed(failure: failure, http: response.statusCode, error: nil))
                return nil
            }
            let dynamicIndices = await fetchDynamicIndices(from: html)
            guard let parsed = ReaderXWebTransactionParser.snapshot(
                from: html,
                keyByteIndices: dynamicIndices ?? snapshot?.keyByteIndices,
                loadedAt: now()
            ) else {
                recordFailureBackoff()
                diagnostics?.record(operation: .transaction, elapsedMs: elapsed,
                                    outcome: .failed(failure: .unavailable, http: response.statusCode, error: nil))
                return nil
            }
            diagnostics?.record(operation: .transaction, elapsedMs: elapsed, outcome: .succeeded(cacheHit: false))
            return parsed
        } catch {
            let elapsed = Int(max(0, ProcessInfo.processInfo.systemUptime - started) * 1000)
            let failure = ReaderFailure(error)
            if failure == .cancelled {
                diagnostics?.record(operation: .transaction, elapsedMs: elapsed, outcome: .cancelled)
            } else {
                recordFailureBackoff()
                diagnostics?.record(operation: .transaction, elapsedMs: elapsed,
                                    outcome: .failed(failure: failure, http: nil, error: error))
            }
            return nil
        }
    }

    private func fetchDynamicIndices(from html: String) async -> [Int]? {
        if let scriptURL = ReaderXWebTransactionParser.ondemandScriptURL(in: html),
           let script = await fetchPublicScript(scriptURL),
           let indices = ReaderXWebTransactionParser.indices(fromOndemandScript: script) {
            return indices
        }
        // Modern x-web loads the transaction generator dynamically from startup-dynamic-*.js.
        var queue = ReaderXWebRegistryParser.scriptURLs(in: html)
            .filter {
                let name = $0.lastPathComponent
                return name.contains("entry-client") || name.hasPrefix("startup") || name.hasPrefix("main.")
            }
        var seen = Set<URL>()
        while !queue.isEmpty, seen.count < 6 {
            if Task.isCancelled { break }
            let url = queue.removeFirst()
            guard seen.insert(url).inserted else { continue }
            guard let script = await fetchPublicScript(url) else { continue }
            if let txURL = ReaderXWebTransactionParser.xWebTransactionScriptURL(in: script, relativeTo: url),
               let txScript = await fetchPublicScript(txURL),
               let indices = ReaderXWebTransactionParser.indices(fromOndemandScript: txScript) {
                return indices
            }
            let nextScripts = ReaderXWebRegistryParser.scriptURLs(in: script, relativeTo: url)
                .filter {
                    let name = $0.lastPathComponent
                    return name.hasPrefix("startup") || name.contains("entry-client")
                }
            for next in nextScripts where !seen.contains(next) {
                queue.append(next)
            }
        }
        return nil
    }

    private func fetchPublicScript(_ url: URL) async -> String? {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.httpShouldHandleCookies = false
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        req.setValue("https://x.com/home", forHTTPHeaderField: "Referer")
        req.setValue("script", forHTTPHeaderField: "Sec-Fetch-Dest")
        req.setValue("no-cors", forHTTPHeaderField: "Sec-Fetch-Mode")
        req.setValue("cross-site", forHTTPHeaderField: "Sec-Fetch-Site")
        guard let (data, response) = try? await transport.send(req),
              (200...299).contains(response.statusCode),
              let script = String(data: data, encoding: .utf8) else {
            return nil
        }
        return script
    }

    private static func isLoginRedirect(_ response: HTTPURLResponse) -> Bool {
        if (300...399).contains(response.statusCode) {
            let loc = response.value(forHTTPHeaderField: "Location")?.lowercased() ?? ""
            if loc.contains("/login") || loc.contains("/i/flow/login") { return true }
        }
        let path = response.url?.path.lowercased() ?? ""
        return path.contains("/i/flow/login") || path == "/login"
    }
}

enum ReaderXWebTransactionParser {
    static let defaultKeyByteIndices = [13, 12, 14, 30]

    static func shouldAttachTransactionID(to url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if host == "caps.x.com" || host == "caps.twitter.com"
            || host == "upload.x.com" || host == "upload.twitter.com" {
            return false
        }
        return host == "api.x.com" || host == "api.twitter.com"
            || host == "x.com" || host == "twitter.com"
            || host == "mobile.x.com" || host == "mobile.twitter.com"
            || host == "jf.x.com" || host == "grok.x.com"
    }

    static func ondemandScriptURL(in html: String) -> URL? {
        // Direct script URL in HTML
        let directPattern = #"https://abs\.twimg\.com/responsive-web/client-web(?:-[a-z]+)?/ondemand\.s\.[A-Za-z0-9_-]+a?\.js"#
        if let direct = matches(directPattern, in: html).first?.first,
           let url = URL(string: direct), url.host == "abs.twimg.com" {
            return url
        }
        // Webpack chunk hash mapping: "ondemand.s":"<hash>"
        let mapPattern = #"["']ondemand\.s["']\s*:\s*["']([A-Za-z0-9_-]{5,32})["']"#
        if let hash = matches(mapPattern, in: html).first?[1], !hash.isEmpty {
            return URL(string: "https://abs.twimg.com/responsive-web/client-web/ondemand.s.\(hash)a.js")
        }
        return nil
    }

    /// Locate the Vite-bundled x-web transaction module imported right beside `x-client-transaction-id`.
    static func xWebTransactionScriptURL(in script: String, relativeTo baseURL: URL) -> URL? {
        guard let marker = script.range(of: "x-client-transaction-id") else { return nil }
        let start = script.index(marker.lowerBound, offsetBy: -2400, limitedBy: script.startIndex) ?? script.startIndex
        let end = script.index(marker.upperBound, offsetBy: 400, limitedBy: script.endIndex) ?? script.endIndex
        let beforeSlice = String(script[start..<marker.lowerBound])
        let importPattern = #"import\s*\(\s*["'`](\.?\/?[A-Za-z0-9_./~-]+\.js)["'`]\s*\)"#
        let beforeMatches = matches(importPattern, in: beforeSlice)
        let candidateRaw = beforeMatches.last.flatMap { $0.count > 1 ? $0[1] : nil }
            ?? matches(importPattern, in: String(script[marker.upperBound..<end])).first.flatMap { $0.count > 1 ? $0[1] : nil }
        guard let raw = candidateRaw,
              let resolved = URL(string: raw, relativeTo: baseURL)?.absoluteURL,
              resolved.scheme == "https",
              resolved.host == "abs.twimg.com" else {
            return nil
        }
        return resolved
    }

    static func indices(fromOndemandScript script: String) -> [Int]? {
        let pattern = #"\(\w\[(\d{1,2})\],\s*16\)"#
        let values = matches(pattern, in: script).compactMap { match -> Int? in
            guard match.count > 1 else { return nil }
            return Int(match[1])
        }
        guard values.count >= 4 else { return nil }
        return Array(values.prefix(4))
    }

    static func snapshot(
        from html: String,
        keyByteIndices: [Int]? = nil,
        loadedAt: Date = Date()
    ) -> ReaderXWebTransactionSnapshot? {
        let indices = (keyByteIndices?.count == 4 ? keyByteIndices! : defaultKeyByteIndices)
        let maxIndex = max(5, indices.max() ?? 34)
        guard let encodedKey = siteVerification(in: html),
              let keyData = Data(base64Encoded: encodedKey),
              keyData.count > maxIndex,
              let paths = loadingPaths(in: html),
              let animationKey = animationKey(
                keyBytes: Array(keyData),
                paths: paths,
                keyByteIndices: indices
              ) else {
            return nil
        }
        return ReaderXWebTransactionSnapshot(
            keyBytes: Array(keyData),
            animationKey: animationKey,
            loadedAt: loadedAt,
            keyByteIndices: indices
        )
    }

    static func siteVerification(in html: String) -> String? {
        let pattern = #"<meta\b[^>]*name\s*=\s*["']twitter-site-verification["'][^>]*>"#
        guard let tag = matches(pattern, in: html).first?[0] else { return nil }
        return attribute("content", in: tag)
    }

    static func loadingPaths(in html: String) -> [Int: String]? {
        let pattern = #"<svg\b[^>]*id\s*=\s*["']loading-x-anim-([0-9]+)["'][^>]*>(.*?)</svg>"#
        var paths: [Int: String] = [:]
        for match in matches(pattern, in: html, options: [.dotMatchesLineSeparators]) {
            guard match.count > 2, let index = Int(match[1]) else { continue }
            let values = matches(#"\bd\s*=\s*["']([^"']+)["']"#, in: match[2])
                .compactMap { $0.count > 1 ? $0[1] : nil }
            guard values.count > 1 else { continue }
            paths[index] = values[1]
        }
        guard (0..<4).allSatisfy({ paths[$0] != nil }) else { return nil }
        return paths
    }

    static func frameRows(from path: String) -> [[Int]] {
        guard let firstC = path.firstIndex(of: "C") else { return [] }
        let tail = path[path.index(after: firstC)...]
        return tail.split(separator: "C", omittingEmptySubsequences: true).map { part in
            matches(#"\d+"#, in: String(part)).compactMap { match in
                guard let value = match.first else { return nil }
                return Int(value)
            }
        }
    }

    static func animationKey(
        keyBytes: [UInt8],
        paths: [Int: String],
        keyByteIndices: [Int] = defaultKeyByteIndices
    ) -> String? {
        let indices = keyByteIndices.count == 4 ? keyByteIndices : defaultKeyByteIndices
        let maxIndex = max(5, indices.max() ?? 34)
        guard keyBytes.count > maxIndex,
              let path = paths[Int(keyBytes[5] % 4)] else { return nil }
        let rows = frameRows(from: path)
        let rowIndex = Int(keyBytes[indices[0]] % 16)
        guard rows.indices.contains(rowIndex), rows[rowIndex].count >= 11 else { return nil }
        let row = rows[rowIndex]
        let product = indices.dropFirst().reduce(1) { partial, index in
            partial * Int(keyBytes[index] % 16)
        }
        let frameTime = Int(jsRound(Double(product) / 10)) * 10
        let targetTime = Double(frameTime) / 4096
        let curves = row.dropFirst(7).enumerated().map { index, value in
            solve(Double(value), minimum: index % 2 == 1 ? -1 : 0, maximum: 1, rounding: false)
        }
        guard curves.count >= 4 else { return nil }
        let fraction = cubic(curves, at: targetTime)
        let fromColor = [row[0], row[1], row[2], 255].map(Double.init)
        let toColor = [row[3], row[4], row[5], 255].map(Double.init)
        let color = zip(fromColor, toColor).map { from, to in
            min(255, max(0, from + (to - from) * fraction))
        }
        let targetRotation = solve(
            Double(row[6]), minimum: 60, maximum: 360, rounding: true
        )
        let rotation = targetRotation * fraction
        let radians = rotation * .pi / 180
        let matrix = [
            cos(radians), -sin(radians), sin(radians), cos(radians)
        ]

        var parts = color.prefix(3).map { String(Int(jsRound($0)), radix: 16) }
        for value in matrix {
            var rounded = jsRound(value * 100) / 100
            if rounded < 0 { rounded = -rounded }
            let hex = floatToHex(rounded)
            if hex.hasPrefix(".") {
                parts.append(("0" + hex).lowercased())
            } else if hex.isEmpty {
                parts.append("0")
            } else {
                parts.append(hex.lowercased())
            }
        }
        parts.append(contentsOf: ["0", "0"])
        return parts.joined().replacingOccurrences(of: ".", with: "")
            .replacingOccurrences(of: "-", with: "")
    }

    private static func matches(
        _ pattern: String,
        in text: String,
        options: NSRegularExpression.Options = []
    ) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return []
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).map { match in
            (0..<match.numberOfRanges).map { index in
                guard let valueRange = Range(match.range(at: index), in: text) else {
                    return ""
                }
                return String(text[valueRange])
            }
        }
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        let pattern = #"\b"# + escaped + #"\s*=\s*["']([^"']+)["']"#
        return matches(pattern, in: tag).first?[1]
    }

    private static func solve(
        _ value: Double,
        minimum: Double,
        maximum: Double,
        rounding: Bool
    ) -> Double {
        let result = value * (maximum - minimum) / 255 + minimum
        return rounding ? floor(result) : jsRound(result * 100) / 100
    }

    private static func cubic(_ curves: [Double], at time: Double) -> Double {
        if time <= 0 {
            if curves[0] > 0 {
                return curves[1] / curves[0] * time
            }
            if curves[1] == 0, curves[2] > 0 {
                return curves[3] / curves[2] * time
            }
            return 0
        }
        if time >= 1 {
            if curves[2] < 1 {
                return 1 + (curves[3] - 1) / (curves[2] - 1) * (time - 1)
            }
            return 1
        }
        var start = 0.0
        var end = 1.0
        var middle = 0.0
        for _ in 0..<60 {
            middle = (start + end) / 2
            let estimate = cubicValue(curves[0], curves[2], middle)
            if abs(time - estimate) < 0.00001 {
                return cubicValue(curves[1], curves[3], middle)
            }
            if estimate < time {
                start = middle
            } else {
                end = middle
            }
        }
        return cubicValue(curves[1], curves[3], middle)
    }

    private static func cubicValue(_ a: Double, _ b: Double, _ m: Double) -> Double {
        3 * a * (1 - m) * (1 - m) * m
            + 3 * b * (1 - m) * m * m
            + m * m * m
    }

    private static func jsRound(_ value: Double) -> Double {
        floor(value + 0.5)
    }

    private static func floatToHex(_ value: Double) -> String {
        let whole = Int(value)
        var result = whole > 0 ? String(whole, radix: 16) : ""
        var fraction = value - Double(whole)
        if fraction == 0 { return result }
        result += "."
        for _ in 0..<32 where fraction > 0 {
            fraction *= 16
            let digit = Int(fraction)
            fraction -= Double(digit)
            result += String(digit, radix: 16)
        }
        return result
    }
}

enum ReaderXWebTransactionGenerator {
    static let timeBase = 1_682_924_400
    static let keyword = "obfiowerehiring"

    static func transactionID(
        method: String,
        path: String,
        keyBytes: [UInt8],
        animationKey: String,
        now: Date = Date(),
        randomByte: UInt8? = nil
    ) -> String? {
        guard keyBytes.count > 34, !animationKey.isEmpty else { return nil }
        let time = Int(floor(now.timeIntervalSince1970)) - timeBase
        guard time >= 0 else { return nil }
        let timeBytes = (0..<4).map { UInt8((time >> ($0 * 8)) & 0xFF) }
        let message = "\(method)!\(path)!\(time)\(keyword)\(animationKey)"
        let digest = Array(SHA256.hash(data: Data(message.utf8)).prefix(16))
        let body = keyBytes + timeBytes + digest + [3]
        let random = randomByte ?? UInt8.random(in: 0...255)
        let output = [random] + body.map { $0 ^ random }
        return Data(output).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
    }
}
