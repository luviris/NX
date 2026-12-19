import Foundation
import WebKit

/// Compiles and caches an iOS-native `WKContentRuleList` to block common ad networks,
/// pop-under ad scripts, and tracking domains at the WebKit network layer before they load.
@MainActor
final class ContentBlockerManager {
    static let shared = ContentBlockerManager()

    static func ruleListIdentifier(bundleID: String? = Bundle.main.bundleIdentifier) -> String {
        let trimmed = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let base = trimmed.isEmpty ? "org.nx.app" : trimmed
        return "\(base).adshield.v3"
    }

    private var identifier: String {
        Self.ruleListIdentifier()
    }
    private var cachedRuleList: WKContentRuleList?

    private static let blockedDomains: [String] = [
        "doubleclick.net",
        "googlesyndication.com",
        "googleadservices.com",
        "adservice.google.com",
        "pagead2.googlesyndication.com",
        "popads.net",
        "popcash.net",
        "exoclick.com",
        "exosrv.com",
        "realsrv.com",
        "magsrv.com",
        "tsyndicate.com",
        "juicyads.com",
        "trafficjunky.net",
        "trafficstars.com",
        "propellerads.com",
        "monetag.com",
        "adsterra.com",
        "highperformanceformat.com",
        "onclickalgo.com",
        "outbrain.com",
        "taboola.com",
        "mgid.com",
        "revcontent.com",
        "adnxs.com",
        "criteo.com",
        "criteo.net",
        "amazon-adsystem.com",
        "pubmatic.com",
        "rubiconproject.com",
        "openx.net",
        "adsrvr.org",
        "adroll.com",
        "scorecardresearch.com",
        "histats.com",
        "acscdn.com",
        "hilltopads.net",
        "clickadu.com",
        "adcash.com",
        "richpush.co",
        "pushame.com",
        "a-ads.com",
        "betterbanners.org",
        "chaturbate.com"
    ]

    private init() {}

    func loadRuleList() async -> WKContentRuleList? {
        if let cachedRuleList {
            return cachedRuleList
        }

        guard let store = WKContentRuleListStore.default() else { return nil }
        let existing: WKContentRuleList? = await withCheckedContinuation { continuation in
            store.lookUpContentRuleList(forIdentifier: identifier) { list, _ in
                continuation.resume(returning: list)
            }
        }
        if let existing {
            self.cachedRuleList = existing
            return existing
        }

        guard let json = buildRulesJSON() else { return nil }
        let compiled: WKContentRuleList? = await withCheckedContinuation { continuation in
            store.compileContentRuleList(
                forIdentifier: identifier,
                encodedContentRuleList: json
            ) { list, _ in
                continuation.resume(returning: list)
            }
        }
        if let compiled {
            self.cachedRuleList = compiled
            return compiled
        }
        return nil
    }

    private func buildRulesJSON() -> String? {
        let rules: [[String: Any]] = Self.blockedDomains.map { domain in
            let escaped = domain.replacingOccurrences(of: ".", with: "\\.")
            return [
                "trigger": [
                    "url-filter": "^https?://([a-z0-9-]+\\.)*\(escaped)/",
                    "load-type": ["third-party"]
                ],
                "action": [
                    "type": "block"
                ]
            ]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rules),
              let str = String(data: data, encoding: .utf8) else {
            return nil
        }
        return str
    }
}
