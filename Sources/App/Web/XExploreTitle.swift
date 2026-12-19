import Foundation

/// Read only the public page title, without loading the story into the user's WebView.
enum XExploreTitle {
    // Scoped to one controller and account. Failed lookups never poison a later visit.
    struct Cache {
        private struct Key: Hashable { let story: String; let language: String }
        private var titles: [Key: (text: String, expires: Date)] = [:]
        var count: Int { titles.count }

        mutating func title(for story: String, language: String, now: Date = Date()) -> String? {
            let key = Key(story: story, language: language)
            guard let entry = titles[key] else { return nil }
            guard entry.expires > now else { titles.removeValue(forKey: key); return nil }
            return entry.text
        }

        mutating func insert(_ title: String, for story: String, language: String, now: Date = Date()) {
            titles[Key(story: story, language: language)] = (title, now.addingTimeInterval(600))
            if titles.count > 120, let oldest = titles.min(by: { $0.value.expires < $1.value.expires }) {
                titles.removeValue(forKey: oldest.key)
            }
        }
    }

    static func request(id: String, language: String) -> URLRequest? {
        guard (8...24).contains(id.utf8.count), id.utf8.allSatisfy({ (48...57).contains($0) }),
              ["zh-cn", "zh-tw"].contains(language),
              let url = URL(string: "https://x.com/i/trending/\(id)?lang=\(language)") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        request.httpShouldHandleCookies = false
        request.setValue(language, forHTTPHeaderField: "Accept-Language")
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        return request
    }

    static func parse(_ head: String) -> String? {
        guard let start = head.range(of: "<title>", options: .caseInsensitive)?.upperBound,
              let end = head.range(of: "</title>", options: .caseInsensitive, range: start..<head.endIndex)?.lowerBound
        else { return nil }
        var title = String(head[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard title.hasSuffix(" / X"), title.count <= 600, !title.contains("<"), !title.contains("\u{FFFD}"),
              title.range(of: #"[\u3400-\u9fff]"#, options: .regularExpression) != nil else { return nil }
        title.removeLast(4)
        return title.replacingOccurrences(of: "&amp;amp;", with: "&amp;")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static let noRedirects = NoRedirects()
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func load(id: String, language: String, session: URLSession) async throws -> String? {
        guard let request = request(id: id, language: language) else { return nil }
        let (bytes, response) = try await session.bytes(for: request, delegate: noRedirects)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.mimeType == "text/html", http.url == request.url else { return nil }
        var head = Data()
        let close = "</title>".utf8
        for try await byte in bytes {
            head.append(byte)
            if byte == 62, head.suffix(close.count).elementsEqual(close) {
                return parse(String(decoding: head, as: UTF8.self))
            }
            if head.count >= 16_384 { break }
        }
        return nil
    }
}
