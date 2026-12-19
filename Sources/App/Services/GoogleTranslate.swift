import Foundation

/// The free service shares a single request slot across inline, sheet and test requests.
/// Keep a cancelled page from holding up a fresh manual translation.
@MainActor
final class GoogleWebQueue {
    private var busy = false
    private var waiting: [(UUID, CheckedContinuation<Void, Error>)] = []
    private var cancelledBeforeEnqueue: Set<UUID> = []
    private var nextStart = ContinuousClock.now
    private let spacing: Duration

    init(spacing: Duration = .milliseconds(750)) { self.spacing = spacing }

    func acquire() async throws {
        try Task.checkCancellation()
        if busy {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled || cancelledBeforeEnqueue.remove(id) != nil {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    waiting.append((id, continuation))
                }
            } onCancel: {
                Task { @MainActor in
                    if let index = self.waiting.firstIndex(where: { $0.0 == id }) {
                        self.waiting.remove(at: index).1.resume(throwing: CancellationError())
                    } else {
                        self.cancelledBeforeEnqueue.insert(id)
                    }
                }
            }
            cancelledBeforeEnqueue.remove(id)
        }
        busy = true
        do {
            try await Task.sleep(until: nextStart, clock: .continuous)
            try Task.checkCancellation()
            nextStart = .now + spacing
        } catch {
            release()
            throw error
        }
    }

    func release() {
        if waiting.isEmpty { busy = false }
        else { waiting.removeFirst().1.resume() }
    }
}

/// Web translation and Cloud Translation Basic have separate, fixed destinations.
/// Automatic translation requests use a POST body and do not accept cookies.
enum GoogleTranslate {
    static let languages = ["简体中文", "繁體中文", "English", "日本語", "한국어"]
    static let fallbackBaseURL = "https://clients5.google.com/translate_a/t"
    private static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    private static let codes = ["简体中文": "zh-CN", "繁體中文": "zh-TW", "English": "en",
                                "日本語": "ja", "한국어": "ko"]

    // User-initiated handoff only. No automatic requests use a URL containing text.
    static func page(text: String, target: String) -> URL? {
        guard !text.isEmpty, text.utf16.count <= 4000, let code = codes[target],
              var url = URLComponents(string: "https://translate.google.com/") else { return nil }
        url.queryItems = [URLQueryItem(name: "sl", value: "auto"), URLQueryItem(name: "tl", value: code),
                          URLQueryItem(name: "text", value: text), URLQueryItem(name: "op", value: "translate")]
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return url.url
    }

    private static func formBody(for text: String) -> Data? {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard let encoded = text.addingPercentEncoding(withAllowedCharacters: safe) else { return nil }
        return Data("q=\(encoded.replacingOccurrences(of: "%20", with: "+"))".utf8)
    }

    static func request(text: String, target: String) -> URLRequest? {
        guard let code = codes[target], !text.isEmpty,
              var url = URLComponents(string: AIProvider.googleTranslate.defaultBaseURL) else { return nil }
        url.queryItems = [
            URLQueryItem(name: "client", value: "gtx"), URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: code), URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "dj", value: "1")
        ]
        guard let endpoint = url.url, let body = formBody(for: text) else { return nil }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = body
        return request
    }

    /// Same-vendor Google Translate secondary endpoint used when `translate_a/single` is throttled or transiently failing.
    static func fallbackRequest(text: String, target: String) -> URLRequest? {
        guard let code = codes[target], !text.isEmpty,
              var url = URLComponents(string: fallbackBaseURL) else { return nil }
        url.queryItems = [
            URLQueryItem(name: "client", value: "dict-chrome-ex"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: code)
        ]
        guard let endpoint = url.url, let body = formBody(for: text) else { return nil }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = body
        return request
    }

    static func cloudRequest(text: String, target: String, key: String) -> URLRequest? {
        guard let code = codes[target], !key.isEmpty, !text.isEmpty,
              let endpoint = URL(string: AIProvider.googleCloudTranslation.defaultBaseURL),
              let body = try? JSONEncoder().encode(["q": text, "target": code, "format": "text"]) else { return nil }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "X-Goog-Api-Key")
        request.httpBody = body
        return request
    }

    // Keep graphemes intact and prefer a sentence or paragraph boundary on long excerpts.
    static func chunks(_ text: String, limit: Int = 4_000) -> [String] {
        var parts: [String] = []
        var start = text.startIndex
        while start < text.endIndex {
            var end = start
            var boundary: String.Index?
            var size = 0
            while end < text.endIndex {
                let char = text[end]
                size += char.utf16.count
                if size > limit { break }
                end = text.index(after: end)
                if size > limit / 2, "\n。！？.!?".contains(char) { boundary = end }
            }
            guard end > start else { return [] }
            if end < text.endIndex, let boundary { end = boundary }
            parts.append(String(text[start..<end]))
            start = end
        }
        return parts
    }

    static func decode(_ data: Data) -> String? {
        struct Reply: Decodable {
            struct Sentence: Decodable { let trans: String? }
            let sentences: [Sentence]
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return nil }
        let translated = reply.sentences.compactMap(\.trans)
        guard !translated.isEmpty else { return nil }
        let text = translated.joined()
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    static func decodeFallback(_ data: Data) -> String? {
        if let pairs = try? JSONDecoder().decode([[String]].self, from: data) {
            let text = pairs.compactMap(\.first).joined()
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        }
        if let strings = try? JSONDecoder().decode([String].self, from: data) {
            let text = strings.joined()
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        }
        return nil
    }

    static func decodeCloud(_ data: Data) -> String? {
        struct Reply: Decodable {
            struct Results: Decodable {
                struct Translation: Decodable { let translatedText: String }
                let translations: [Translation]
            }
            let data: Results
        }
        guard let values = try? JSONDecoder().decode(Reply.self, from: data).data.translations,
              values.count == 1, !values[0].translatedText.isEmpty else { return nil }
        return values[0].translatedText
    }

    static func retryDate(header: String?, now: Date) -> Date {
        let fallback = now.addingTimeInterval(60)
        guard let header else { return fallback }
        if let seconds = TimeInterval(header), seconds.isFinite, seconds >= 0 {
            return now.addingTimeInterval(max(1, seconds))
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
        guard let date = formatter.date(from: header), date > now else { return fallback }
        return date
    }
}
