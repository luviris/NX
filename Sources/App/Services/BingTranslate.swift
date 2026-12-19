import Foundation

/// Microsoft Edge / Bing free web translation service.
/// Uses the fixed keyless Edge translation endpoint with JSON POST bodies and no cookies.
enum BingTranslate {
    static let languages = ["简体中文", "繁體中文", "English", "日本語", "한국어"]
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    private static let codes = [
        "简体中文": "zh-Hans",
        "繁體中文": "zh-Hant",
        "English": "en",
        "日本語": "ja",
        "한국어": "ko"
    ]

    // User-initiated handoff only. No automatic requests use a URL containing text.
    static func page(text: String, target: String) -> URL? {
        guard !text.isEmpty, text.utf16.count <= 4000, let code = codes[target],
              var url = URLComponents(string: "https://www.bing.com/translator/") else { return nil }
        url.queryItems = [
            URLQueryItem(name: "from", value: "auto"),
            URLQueryItem(name: "to", value: code),
            URLQueryItem(name: "text", value: text)
        ]
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return url.url
    }

    static func request(text: String, target: String) -> URLRequest? {
        guard let code = codes[target], !text.isEmpty,
              var url = URLComponents(string: AIProvider.bingTranslate.defaultBaseURL) else { return nil }
        url.queryItems = [
            URLQueryItem(name: "from", value: ""),
            URLQueryItem(name: "to", value: code)
        ]
        guard let endpoint = url.url,
              let body = try? JSONEncoder().encode([text]) else { return nil }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = body
        return request
    }

    static func chunks(_ text: String, limit: Int = 4_000) -> [String] {
        GoogleTranslate.chunks(text, limit: limit)
    }

    static func decode(_ data: Data) -> String? {
        struct Entry: Decodable {
            struct Translation: Decodable { let text: String? }
            let translations: [Translation]?
        }
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return nil }
        let parts = entries.compactMap { $0.translations?.first?.text }
        guard !parts.isEmpty else { return nil }
        let text = parts.joined()
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }
}
