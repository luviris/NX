import Foundation
import Network
import WebKit

enum ProxyManager {
    static var isSupported: Bool {
        if #available(iOS 17.0, *) {
            return NXPlatformCapabilityPolicy.supportsBuiltInProxy()
        }
        return false
    }

    @available(iOS 17.0, *)
    static func buildConfiguration(from settings: ProxySettings, password: String) -> ProxyConfiguration? {
        guard settings.isEnabled else { return nil }
        let host = settings.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty,
              settings.port > 0,
              settings.port <= 65535,
              let port = NWEndpoint.Port(rawValue: UInt16(settings.port)) else {
            return nil
        }

        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: port)
        var configuration: ProxyConfiguration
        switch settings.type {
        case .http:
            configuration = ProxyConfiguration(httpCONNECTProxy: endpoint)
        case .socks5:
            configuration = ProxyConfiguration(socksv5Proxy: endpoint)
        }

        let user = settings.username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !user.isEmpty {
            configuration.applyCredential(username: user, password: password)
        }

        return configuration
    }

    @MainActor
    static func apply(to dataStore: WKWebsiteDataStore, settings: ProxySettings, password: String) {
        guard #available(iOS 17.0, *) else { return }
        if let proxy = buildConfiguration(from: settings, password: password) {
            dataStore.proxyConfigurations = [proxy]
        } else {
            dataStore.proxyConfigurations = []
        }
    }

    @MainActor
    static func applyToDefaultWebDataStore(settings: ProxySettings, password: String) {
        apply(to: WKWebsiteDataStore.default(), settings: settings, password: password)
    }

    static func apply(to config: URLSessionConfiguration, settings: ProxySettings, password: String) {
        guard #available(iOS 17.0, *) else { return }
        if let proxy = buildConfiguration(from: settings, password: password) {
            config.proxyConfigurations = [proxy]
        }
    }

    static func makeURLSession(settings: ProxySettings, password: String, timeout: TimeInterval = 45) -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = max(timeout * 2, 120)
        apply(to: config, settings: settings, password: password)
        return URLSession(configuration: config)
    }
}
