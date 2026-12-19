import Foundation
import CryptoKit

struct ReaderStoredOAuthGrant: Codable, Equatable, Sendable {
    let user: String
    let clientID: String
    let accessToken: String
    let refreshToken: String?
    let expiresAt: Date?
}

protocol ReaderOAuthTokenStore: Sendable {
    func load(user: String) -> ReaderStoredOAuthGrant?
    func save(_ grant: ReaderStoredOAuthGrant)
    func clear(user: String)
}

struct ReaderXOAuth {
    static func callbackScheme(bundleID: String? = Bundle.main.bundleIdentifier) -> String {
        let trimmed = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "org.nx.app" : trimmed
    }

    static var callbackScheme: String {
        callbackScheme(bundleID: Bundle.main.bundleIdentifier)
    }

    static var callback: String {
        "\(callbackScheme)://oauth/x"
    }
    let client: String
    let state = UUID().uuidString
    private let verifier = UUID().uuidString + UUID().uuidString

    fileprivate static let authorizeBaseURL = "https://x.com/i/oauth2/authorize"
    fileprivate static let tokenEndpointURL = URL(string: "https://api.x.com/2/oauth2/token")
    fileprivate static let meEndpointURL = URL(string: "https://api.x.com/2/users/me")

    var authorizationURL: URL? {
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        guard var url = URLComponents(string: Self.authorizeBaseURL) else { return nil }
        url.queryItems = [
            .init(name: "response_type", value: "code"), .init(name: "client_id", value: client),
            .init(name: "redirect_uri", value: Self.callback), .init(name: "state", value: state),
            .init(name: "scope", value: "users.read tweet.read tweet.write like.read like.write bookmark.read bookmark.write offline.access"),
            .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256")
        ]
        return url.url
    }

    func exchange(for url: URL) throws -> URLRequest {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let query = parts.queryItems else { throw ReaderWriteError.authorization }
        parts.query = nil
        let codes = query.filter { $0.name == "code" }
        guard parts.string == Self.callback, !query.contains(where: { $0.name == "error" }),
              query.filter({ $0.name == "state" }) == [URLQueryItem(name: "state", value: state)],
              codes.count == 1, let code = codes.first?.value, !code.isEmpty else {
            throw ReaderWriteError.authorization
        }
        var form = URLComponents()
        form.queryItems = [
            .init(name: "grant_type", value: "authorization_code"), .init(name: "client_id", value: client),
            .init(name: "redirect_uri", value: Self.callback), .init(name: "code", value: code),
            .init(name: "code_verifier", value: verifier)
        ]
        guard let tokenURL = Self.tokenEndpointURL else { throw ReaderWriteError.authorization }
        var request = URLRequest(url: tokenURL, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        return request
    }

    static func refreshRequest(client: String, refreshToken: String) -> URLRequest? {
        guard let tokenURL = Self.tokenEndpointURL else { return nil }
        var form = URLComponents()
        form.queryItems = [
            .init(name: "grant_type", value: "refresh_token"),
            .init(name: "client_id", value: client),
            .init(name: "refresh_token", value: refreshToken)
        ]
        var request = URLRequest(url: tokenURL, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        return request
    }
}

private final class ReaderNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

actor ReaderXGrant: ReaderWriteTransport {
    nonisolated let user: String
    private let clientID: String
    private var accessToken: String
    private var refreshToken: String?
    private var expiresAt: Date?
    private let tokenStore: (any ReaderOAuthTokenStore)?

    init(stored: ReaderStoredOAuthGrant, tokenStore: (any ReaderOAuthTokenStore)? = nil) {
        self.user = stored.user
        self.clientID = stored.clientID
        self.accessToken = stored.accessToken
        self.refreshToken = stored.refreshToken
        self.expiresAt = stored.expiresAt
        self.tokenStore = tokenStore
    }

    private init(user: String, clientID: String, accessToken: String, refreshToken: String?,
                 expiresAt: Date?, tokenStore: (any ReaderOAuthTokenStore)?) {
        self.user = user
        self.clientID = clientID
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.tokenStore = tokenStore
    }

    private static func send(_ request: URLRequest) async throws -> (Data, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config, delegate: ReaderNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.url == request.url else { throw ReaderWriteError.unknown }
            return (data, http.statusCode)
        } catch let error as URLError where error.code == .notConnectedToInternet {
            throw ReaderWriteError.offline
        }
    }

    static func authorize(_ flow: ReaderXOAuth, callback: URL, viewer: String,
                          tokenStore: (any ReaderOAuthTokenStore)? = nil) async throws -> ReaderXGrant {
        let (data, status) = try await send(flow.exchange(for: callback))
        guard status == 200, let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = response["access_token"] as? String, !token.isEmpty else { throw ReaderWriteError.authorization }
        let refresh = response["refresh_token"] as? String
        let expiresIn = response["expires_in"] as? Double ?? (response["expires_in"] as? Int).map(Double.init)
        let expiresAt = expiresIn.map { Date().addingTimeInterval(max(60, $0 - 60)) }
        guard let meURL = ReaderXOAuth.meEndpointURL else { throw ReaderWriteError.authorization }
        var me = URLRequest(url: meURL, timeoutInterval: 20)
        me.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (body, code) = try await send(me)
        guard code == 200, let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let user = root["data"] as? [String: Any], user["id"] as? String == viewer else {
            throw ReaderWriteError.account
        }
        let stored = ReaderStoredOAuthGrant(user: viewer, clientID: flow.client, accessToken: token,
                                            refreshToken: refresh, expiresAt: expiresAt)
        tokenStore?.save(stored)
        return ReaderXGrant(user: viewer, clientID: flow.client, accessToken: token,
                            refreshToken: refresh, expiresAt: expiresAt, tokenStore: tokenStore)
    }

    private enum RefreshOutcome {
        case refreshed
        case revoked
        case transientFailure
    }

    private func refreshAccessTokenIfPossible() async -> RefreshOutcome {
        guard let refreshToken, !refreshToken.isEmpty, !clientID.isEmpty,
              let req = ReaderXOAuth.refreshRequest(client: clientID, refreshToken: refreshToken) else {
            return .revoked
        }
        guard let (data, status) = try? await Self.send(req) else {
            return .transientFailure
        }
        guard status == 200, let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newToken = response["access_token"] as? String, !newToken.isEmpty else {
            if status == 400 || status == 401 {
                tokenStore?.clear(user: user)
                return .revoked
            }
            return .transientFailure
        }
        self.accessToken = newToken
        if let nextRefresh = response["refresh_token"] as? String, !nextRefresh.isEmpty {
            self.refreshToken = nextRefresh
        }
        let expiresIn = response["expires_in"] as? Double ?? (response["expires_in"] as? Int).map(Double.init)
        self.expiresAt = expiresIn.map { Date().addingTimeInterval(max(60, $0 - 60)) }
        tokenStore?.save(ReaderStoredOAuthGrant(
            user: user, clientID: clientID, accessToken: self.accessToken,
            refreshToken: self.refreshToken, expiresAt: self.expiresAt
        ))
        return .refreshed
    }

    func submit(_ action: ReaderMutation) async throws -> String? {
        if case .follow = action { throw ReaderWriteError.rejected }
        if let expiresAt, expiresAt <= Date() {
            let outcome = await refreshAccessTokenIfPossible()
            if outcome == .transientFailure { throw ReaderWriteError.unknown }
        }
        var request = try action.request(user: user)
        request.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
        var (data, status) = try await Self.send(request)
        if status == 401 {
            switch await refreshAccessTokenIfPossible() {
            case .refreshed:
                var retryRequest = try action.request(user: user)
                retryRequest.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
                (data, status) = try await Self.send(retryRequest)
            case .transientFailure:
                // Never destroy Keychain OAuth tokens when refresh failed due to a transient 5xx/network error.
                throw ReaderWriteError.unknown
            case .revoked:
                throw ReaderWriteError.authorization
            }
        }
        return try action.receipt(status: status, data: data)
    }
}
