import Foundation

/// The exact HTTPS endpoint is part of the key's identity. Editing a Base URL
/// never gives the new destination access to a key that was saved for another.
struct AITranslationEndpoint: Hashable, Sendable {
    let provider: AIProvider
    let url: URL

    init?(config: TranslationConfig) {
        let suffix: String
        switch config.provider.apiStyle {
        case .bingTranslate, .googleTranslate:
            guard let fixed = URL(string: config.provider.defaultBaseURL) else { return nil }
            provider = config.provider
            url = fixed
            return
        case .anthropic: suffix = "/messages"
        case .openAICompatible: suffix = "/chat/completions"
        }
        let raw = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              var components = URLComponents(string: raw),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.port.map({ (1...65_535).contains($0) }) ?? true else {
            return nil
        }
        components.scheme = "https"
        components.host = host
        if components.port == 443 {
            components.port = nil
        }

        var path = components.percentEncodedPath
        while path.last == "/" { path.removeLast() }
        if !path.hasSuffix(suffix) { path += suffix }
        components.percentEncodedPath = path

        guard let url = components.url else { return nil }
        self.provider = config.provider
        self.url = url
    }

    var keychainAccount: String {
        let identity = "\(provider.rawValue)\n\(url.absoluteString)"
        return "nx.ai.apikey.endpoint.v1.\(Data(identity.utf8).base64EncodedString())"
    }
}
