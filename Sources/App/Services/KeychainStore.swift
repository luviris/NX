import Foundation
import Security

enum KeychainStore {
    enum LoadResult: Equatable {
        case value(String)
        case notFound
        case unavailable(OSStatus)
    }

    /// Scopes Keychain items by Bundle Identifier so parallel installs with
    /// distinct bundle IDs stay isolated even under shared Keychain access groups,
    /// while preserving `"org.nx.app.secrets"` for the default public app.
    static func serviceIdentifier(bundleID: String? = Bundle.main.bundleIdentifier) -> String {
        let trimmed = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let base = trimmed.isEmpty ? "org.nx.app" : trimmed
        return "\(base).secrets"
    }

    private static var service: String {
        serviceIdentifier()
    }

    @discardableResult
    static func save(_ value: String, forKey key: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return delete(forKey: key)
        }

        let data = Data(trimmed.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let updated = SecItemUpdate(
            query as CFDictionary,
            attributes as CFDictionary
        )
        guard updated == errSecItemNotFound else { return updated == errSecSuccess }

        var insertQuery = query
        insertQuery[kSecValueData as String] = data
        insertQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(insertQuery as CFDictionary, nil) == errSecSuccess
    }

    static func load(forKey key: String) -> String {
        switch loadResult(forKey: key) {
        case .value(let text): return text
        case .notFound, .unavailable: return ""
        }
    }

    static func loadResult(forKey key: String) -> LoadResult {
        loadResult(service: service, key: key)
    }

    @discardableResult
    static func delete(forKey key: String) -> Bool {
        delete(service: service, key: key)
    }

    static func migrateIfNeeded(fromLegacyService legacyService: String, legacyKey: String, toKey newKey: String) {
        guard case .notFound = loadResult(service: service, key: newKey) else { return }
        let legacyVal = load(service: legacyService, key: legacyKey)
        guard !legacyVal.isEmpty else { return }
        if save(legacyVal, forKey: newKey) {
            _ = delete(service: legacyService, key: legacyKey)
        }
    }

    private static func load(service: String, key: String) -> String {
        switch loadResult(service: service, key: key) {
        case .value(let text): return text
        case .notFound, .unavailable: return ""
        }
    }

    private static func loadResult(service: String, key: String) -> LoadResult {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return .notFound
        }
        guard status == errSecSuccess else {
            return .unavailable(status)
        }
        guard let data = result as? Data, let text = String(data: data, encoding: .utf8) else {
            return .notFound
        }
        return .value(text)
    }

    private static func delete(service: String, key: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
