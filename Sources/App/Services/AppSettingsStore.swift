import Foundation
import Combine
import Network
import WebKit
import UIKit

@MainActor
final class AppSettingsStore: ObservableObject {
    static let shared = AppSettingsStore()

    private struct AppliedProxy: Equatable {
        let settings: ProxySettings
        let password: String
    }

    @Published private var appliedProxy: AppliedProxy
    var proxy: ProxySettings { appliedProxy.settings }
    var proxyPassword: String { appliedProxy.password }

    @Published var translation: TranslationConfig {
        didSet {
            saveCodable(translation, key: Keys.translation)
            let endpoint = AITranslationEndpoint(config: translation)
            if AITranslationEndpoint(config: oldValue) != endpoint {
                // Automatic translation consent is scoped to the configured destination.
                if reader.automatic { reader.automatic = false }
                for account in accounts where account.id != activeAccountID {
                    let key = "nx.reader." + account.id.uuidString
                    var saved = Self.loadCodable(key: key, defaultValue: NXReader())
                    if saved.automatic {
                        saved.automatic = false
                        saveCodable(saved, key: key)
                    }
                }
                hasAIKey = Self.hasStoredAIKey(for: endpoint)
            }
        }
    }

    @Published private(set) var aiCredentialRevision = UUID()
    @Published private(set) var hasAIKey: Bool
    var translationReady: Bool { !translation.provider.requiresAPIKey || hasAIKey }

    private static func hasStoredAIKey(for endpoint: AITranslationEndpoint?) -> Bool {
        guard let endpoint, endpoint.provider.requiresAPIKey else { return false }
        return !KeychainStore.load(forKey: endpoint.keychainAccount).isEmpty
    }

    func aiAPIKey(for endpoint: AITranslationEndpoint) -> String {
        KeychainStore.load(forKey: endpoint.keychainAccount)
    }

    @discardableResult
    func saveAIKey(_ value: String, for endpoint: AITranslationEndpoint) -> Bool {
        // A delayed UI action must not bind the edit to a destination that is no longer shown.
        guard endpoint.provider.requiresAPIKey, AITranslationEndpoint(config: translation) == endpoint,
              KeychainStore.save(value, forKey: endpoint.keychainAccount) else { return false }
        hasAIKey = !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        aiCredentialRevision = UUID()
        return true
    }

    @Published var enhancements: BrowsingEnhancements {
        didSet {
            saveCodable(enhancements, key: Keys.enhancements)
            if oldValue.recordHomeSnapshots != enhancements.recordHomeSnapshots {
                homeEpoch += 1
                if !enhancements.recordHomeSnapshots { readingTask?.cancel(); pendingSpots.clear() }
            }
            if oldValue.videoQuality != enhancements.videoQuality ||
                (oldValue.enableVideoPrewarm && !enhancements.enableVideoPrewarm) ||
                (oldValue.useNativeVideoPlayer && !enhancements.useNativeVideoPlayer) {
                VideoPrewarmManager.shared.clearAll()
            }
        }
    }

    @Published var blockRules: [BlockRule] {
        didSet {
            saveCodable(blockRules, key: Keys.blockRules)
        }
    }

    @Published var reader = NXReader() {
        didSet {
            saveCodable(reader, key: "nx.reader." + activeAccountID.uuidString)
            if !reader.rememberPosition {
                readingTask?.cancel()
                pendingSpots.clear()
            }
        }
    }
    @Published private(set) var shelf = NXLocalShelf() {
        didSet { saveCodable(shelf, key: "nx.shelf." + activeAccountID.uuidString) }
    }
    private var readingTask: Task<Void, Never>?
    private var pendingSpots = ReadingPositionBuffer()
    func rememberSpot(_ spot: NXReadingSpot, lane: String) {
        guard enhancements.recordHomeSnapshots, reader.rememberPosition,
              ["following", "forYou"].contains(lane) || shelf.pins.contains(where: { $0.listLane == lane }) else { return }
        pendingSpots.put(spot, lane: lane, owner: activeAccountID)
        readingTask?.cancel()
        readingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            self?.flushSpots()
        }
    }
    private func flushSpots() {
        readingTask?.cancel()
        readingTask = nil
        let spots = pendingSpots.take(for: activeAccountID)
        if !spots.isEmpty && reader.rememberPosition && enhancements.recordHomeSnapshots {
            shelf.spots.merge(spots) { _, new in new }
        }
    }
    func forgetSpots() {
        readingTask?.cancel()
        pendingSpots.clear()
        shelf.spots.removeAll()
    }
    func toggleLater(_ address: String, title: String) {
        guard let url = NXSavedLink.clean(address, postOnly: true) else { return }
        if shelf.later.contains(where: { $0.address == url }) { shelf.later.removeAll { $0.address == url } }
        else {
            shelf.later.insert(NXSavedLink(title: String(title.prefix(100)), address: url, icon: "bookmark"), at: 0)
            if shelf.later.count > 400 { shelf.later = Array(shelf.later.prefix(400)) }
        }
    }
    func pin(_ link: NXSavedLink) {
        guard let address = NXSavedLink.clean(link.address) else { return }
        var copy = link
        copy.address = address
        copy.title = String(link.title.prefix(45))
        var pins = shelf.pins.filter { $0.id != link.id && $0.address != address }
        pins.insert(copy, at: 0)
        if pins.count > 50 { pins = Array(pins.prefix(50)) }
        shelf.pins = pins
    }
    func unpin(_ id: UUID) {
        if let lane = shelf.pins.first(where: { $0.id == id })?.listLane {
            shelf.spots[lane] = nil
            pendingSpots.remove(lane)
        }
        shelf.pins.removeAll { $0.id == id }
    }
    func setNote(_ handle: String, text: String) {
        let key = handle.lowercased()
        guard !key.isEmpty else { return }
        shelf.notes[key] = text.isEmpty ? nil : String(text.prefix(180))
        if shelf.notes.count > 400 {
            let overflow = shelf.notes.count - 400
            for k in shelf.notes.keys.sorted().prefix(overflow) where k != key {
                shelf.notes.removeValue(forKey: k)
            }
        }
    }
    var todayCount: Int { Calendar.current.isDateInToday(shelf.quotaDay) ? shelf.used : 0 }
    func allowAutomaticTranslation() -> Bool {
        guard reader.automatic, translationReady, enhancements.inlineTranslation, todayCount < reader.dailyLimit else { return false }
        var next = shelf
        next.used = todayCount + 1
        next.quotaDay = Date()
        shelf = next
        return true
    }

    private let storage = BrowsingStorage()
    private struct Load {
        let session: UUID
        var skipHistory = false
        var skipSnapshots = false
    }
    private var loads: [UUID: Load] = [:]
    private var historyRevisions: [UUID: UInt64] = [:]
    var historyRevision: UInt64 { historyRevisions[activeAccountID, default: 0] }
    var loadingRecords: Bool { loads[activeAccountID] != nil }
    @Published private var historiesByAccount: [UUID: [HistoryItem]] = [:]
    @Published private(set) var homeEpoch = 0
    @Published private var snapshotsByAccount: [UUID: [HomeFeedSnapshot]] = [:]
    @Published private(set) var hasUnassignedBrowsingRecords: Bool

    var history: [HistoryItem] { historiesByAccount[activeAccountID] ?? [] }
    var homeSnapshots: [HomeFeedSnapshot] { snapshotsByAccount[activeAccountID] ?? [] }

    @Published var googleDrive: GoogleDriveConfig {
        didSet {
            if oldValue.folderName != googleDrive.folderName && !googleDrive.cachedFolderID.isEmpty {
                googleDrive.cachedFolderID = ""
                return
            }
            saveCodable(googleDrive, key: Keys.googleDrive)
        }
    }

    @Published var googleDriveClientSecret: String {
        didSet {
            KeychainStore.save(googleDriveClientSecret, forKey: Keys.googleDriveClientSecret)
        }
    }

    @Published var googleDriveAccessToken: String {
        didSet {
            KeychainStore.save(googleDriveAccessToken, forKey: Keys.googleDriveAccessToken)
        }
    }

    @Published var googleDriveRefreshToken: String {
        didSet {
            KeychainStore.save(googleDriveRefreshToken, forKey: Keys.googleDriveRefreshToken)
        }
    }

    @Published var accounts: [AccountProfile] {
        didSet {
            saveCodable(accounts, key: Keys.accounts)
        }
    }

    // Transient, never serialized. Native settings can also replace the web view.
    @Published var hasWebDraft = false

    static var supportsMultiAccountContainers: Bool {
        if #available(iOS 17.0, *) {
            return NXPlatformCapabilityPolicy.supportsMultiAccountContainers()
        }
        return false
    }

    func switchAccount(to id: UUID) {
        guard Self.supportsMultiAccountContainers,
              NXPlatformCapabilityPolicy.canSwitchAccount(
                  from: activeAccountID,
                  to: id,
                  availableIDs: accounts.map(\.id)
              ) else { return }
        // shelf.didSet still points to the outgoing account here.
        flushPendingHistorySave()
        activeAccountID = id
    }

    @Published private(set) var activeAccountID: UUID {
        didSet {
            guard activeAccountID != oldValue else { return }
            hasWebDraft = false
            NXDiagnostics.shared.clear()
            NXTimings.shared.clear()
            readingTask?.cancel()
            pendingSpots.clear()
            accountSessionGeneration = UUID()
            reader = Self.loadCodable(key: "nx.reader." + activeAccountID.uuidString, defaultValue: NXReader())
            shelf = Self.loadCodable(key: "nx.shelf." + activeAccountID.uuidString, defaultValue: NXLocalShelf())
            defaults.set(activeAccountID.uuidString, forKey: Keys.activeAccountID)
            loadActiveRecords()
            VideoPrewarmManager.shared.clearAll()
        }
    }

    private(set) var accountSessionGeneration = UUID()
    private let defaults = UserDefaults.standard
    private let maxHistoryCount = 400
    private var historySaveTask: Task<Void, Never>?
    private var dirtyHistoryAccounts: Set<UUID> = []
    private var cachedURLSessions: [TimeInterval: URLSession] = [:]

    private static let ignoredHistoryPaths: Set<String> = [
        "", "/", "/home", "/explore", "/notifications", "/messages",
        "/search", "/compose", "/settings", "/login", "/logout", "/bookmarks"
    ]

    private enum Keys {
        static let proxy = "nx.proxy"
        static let proxyPassword = "nx.proxy.password"
        static let translation = "nx.translation"
        static let enhancements = "nx.enhancements"
        static let blockRules = "nx.blockrules"
        // The old unscoped keys are retained, not assigned to whichever account is open.
        static let unassignedHistory = "nx.history"
        static let unassignedSnapshots = "nx.home.snapshots"
        static let googleDrive = "nx.gdrive.config"
        static let googleDriveClientSecret = "nx.gdrive.clientSecret"
        static let googleDriveAccessToken = "nx.gdrive.accessToken"
        static let googleDriveRefreshToken = "nx.gdrive.refreshToken"
        static let accounts = "nx.accounts"
        static let activeAccountID = "nx.accounts.active"
        static let migratedV1 = "nx.storage.migrated.v1"
    }

    private static func migrateLegacyStorageIfNeeded() {
        let ud = UserDefaults.standard
        guard !ud.bool(forKey: Keys.migratedV1) else { return }
        let legacyPrefix = "open" + "chirp"
        let pairs: [(String, String)] = [
            ("\(legacyPrefix).proxy", Keys.proxy),
            ("\(legacyPrefix).translation", Keys.translation),
            ("\(legacyPrefix).enhancements", Keys.enhancements),
            ("\(legacyPrefix).blockrules", Keys.blockRules),
            ("\(legacyPrefix).history", Keys.unassignedHistory),
            ("\(legacyPrefix).accounts", Keys.accounts),
            ("\(legacyPrefix).accounts.active", Keys.activeAccountID)
        ]
        for (oldKey, newKey) in pairs {
            if ud.object(forKey: newKey) == nil, let oldVal = ud.object(forKey: oldKey) {
                ud.set(oldVal, forKey: newKey)
            }
            ud.removeObject(forKey: oldKey)
        }
        let legacyService = "org.\(legacyPrefix).app.secrets"
        KeychainStore.migrateIfNeeded(fromLegacyService: legacyService, legacyKey: "\(legacyPrefix).proxy.password", toKey: Keys.proxyPassword)
        // Do not migrate old unscoped AI keys: their intended provider/endpoint is unknown.
        ud.set(true, forKey: Keys.migratedV1)
    }

    init() {
        Self.migrateLegacyStorageIfNeeded()
        let savedProxy = Self.loadCodable(key: Keys.proxy, defaultValue: ProxySettings())
        let proxyPassword = KeychainStore.load(forKey: Keys.proxyPassword)
        var initialProxy = savedProxy
        if !ProxyManager.isSupported {
            initialProxy.isEnabled = false
        } else if let normalized = Self.normalizedProxy(savedProxy) {
            initialProxy = normalized
        } else {
            initialProxy.isEnabled = false
        }
        self.appliedProxy = AppliedProxy(settings: initialProxy, password: proxyPassword)
        let initialTranslation = Self.loadCodable(key: Keys.translation, defaultValue: TranslationConfig())
        self.translation = initialTranslation
        self.hasAIKey = Self.hasStoredAIKey(for: AITranslationEndpoint(config: initialTranslation))
        self.enhancements = Self.loadCodable(key: Keys.enhancements, defaultValue: BrowsingEnhancements())
        self.blockRules = Self.loadCodable(key: Keys.blockRules, defaultValue: [])
        self.hasUnassignedBrowsingRecords =
            Self.hasStoredRecords(forKey: Keys.unassignedHistory) ||
            Self.hasStoredRecords(forKey: Keys.unassignedSnapshots)
        self.googleDrive = Self.loadCodable(key: Keys.googleDrive, defaultValue: GoogleDriveConfig())
        self.googleDriveClientSecret = KeychainStore.load(forKey: Keys.googleDriveClientSecret)
        self.googleDriveAccessToken = KeychainStore.load(forKey: Keys.googleDriveAccessToken)
        self.googleDriveRefreshToken = KeychainStore.load(forKey: Keys.googleDriveRefreshToken)

        let defaultAccount = AccountProfile(name: "默认账号", isDefault: true)
        let loadedAccounts = Self.loadCodable(key: Keys.accounts, defaultValue: [defaultAccount])
        let finalAccounts = loadedAccounts.isEmpty ? [defaultAccount] : loadedAccounts
        self.accounts = finalAccounts
        if Self.supportsMultiAccountContainers,
           let savedStr = UserDefaults.standard.string(forKey: Keys.activeAccountID),
           let savedUUID = UUID(uuidString: savedStr),
           finalAccounts.contains(where: { $0.id == savedUUID }) {
            self.activeAccountID = savedUUID
        } else {
            self.activeAccountID = finalAccounts.first(where: { $0.isDefault })?.id ?? finalAccounts[0].id
        }

        self.reader = Self.loadCodable(key: "nx.reader." + activeAccountID.uuidString, defaultValue: NXReader())
        self.shelf = Self.loadCodable(key: "nx.shelf." + activeAccountID.uuidString, defaultValue: NXLocalShelf())

        // Property observers do not run during initialization. Persist the default ID
        // so browsing records written before adding another account survive relaunch.
        saveCodable(finalAccounts, key: Keys.accounts)
        defaults.set(activeAccountID.uuidString, forKey: Keys.activeAccountID)
        loadActiveRecords()
        applyProxy()
    }

    private func loadActiveRecords() {
        let owner = activeAccountID
        guard historiesByAccount[owner] == nil || loads[owner] != nil else { return }
        let session = accountSessionGeneration
        // A rapid A → B → A switch can reuse the pending deltas but invalidates A's first read.
        loads[owner] = Load(session: session, skipHistory: loads[owner]?.skipHistory ?? false,
                            skipSnapshots: loads[owner]?.skipSnapshots ?? false)
        storage.load(owner) { [weak self] history, snapshots in
            guard let self, let state = self.loads[owner], state.session == session,
                  self.accounts.contains(where: { $0.id == owner }) else { return }
            self.loads[owner] = nil
            let pending = self.historiesByAccount[owner] ?? []
            let merged = BrowsingStorage.merge(pending, over: state.skipHistory ? [] : history, limit: self.maxHistoryCount)
            self.publishHistory(merged, for: owner)
            if self.dirtyHistoryAccounts.remove(owner) != nil {
                self.storage.saveHistory(merged, for: owner)
            }
            var batches = self.snapshotsByAccount[owner] ?? []
            let changed = !batches.isEmpty
            if !state.skipSnapshots {
                for batch in snapshots where batches.count < 5 {
                    if let last = batches.last, last.lane == batch.lane,
                       last.items.map(\.url) == batch.items.map(\.url) { continue }
                    batches.append(batch)
                }
            }
            self.snapshotsByAccount[owner] = batches
            if changed { self.storage.saveSnapshots(batches, for: owner) }
            if self.flushTask != .invalid { self.finishFlushWhenIdle() }
        }
    }

    private var cachedAccountDataStores: [UUID: WKWebsiteDataStore] = [:]
    private var appliedProxyByStoreKey: [String: AppliedProxy] = [:]

    var activeAccount: AccountProfile {
        accounts.first(where: { $0.id == activeAccountID })
            ?? accounts.first
            ?? AccountProfile(name: "默认账号", isDefault: true)
    }

    func activeWebsiteDataStore() -> WKWebsiteDataStore {
        let account = activeAccount
        let store: WKWebsiteDataStore
        let storeKey: String
        if account.isDefault || !Self.supportsMultiAccountContainers {
            store = WKWebsiteDataStore.default()
            storeKey = "default"
        } else if #available(iOS 17.0, *) {
            if let existing = cachedAccountDataStores[account.id] {
                store = existing
            } else {
                let created = WKWebsiteDataStore(forIdentifier: account.id)
                cachedAccountDataStores[account.id] = created
                store = created
            }
            storeKey = account.id.uuidString
        } else {
            store = WKWebsiteDataStore.default()
            storeKey = "default"
        }
        if appliedProxyByStoreKey[storeKey] != appliedProxy {
            ProxyManager.apply(to: store, settings: proxy, password: proxyPassword)
            appliedProxyByStoreKey[storeKey] = appliedProxy
        }
        return store
    }

    func addAccount(name: String) {
        guard Self.supportsMultiAccountContainers else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "账号 \(accounts.count + 1)" : trimmed
        let newAccount = AccountProfile(name: finalName, isDefault: false)
        accounts.append(newAccount)
        switchAccount(to: newAccount.id)
    }

    func removeAccount(_ account: AccountProfile) {
        guard Self.supportsMultiAccountContainers,
              !account.isDefault, accounts.count > 1,
              TransferManager.shared.activeRecords(for: account.id).isEmpty else { return }
        TransferManager.shared.clearFinished(for: account.id)
        accounts.removeAll(where: { $0.id == account.id })
        cachedAccountDataStores.removeValue(forKey: account.id)
        appliedProxyByStoreKey.removeValue(forKey: account.id.uuidString)
        loads[account.id] = nil
        historyRevisions[account.id] = nil
        dirtyHistoryAccounts.remove(account.id)
        historiesByAccount.removeValue(forKey: account.id)
        snapshotsByAccount.removeValue(forKey: account.id)
        defaults.removeObject(forKey: "nx.reader." + account.id.uuidString)
        defaults.removeObject(forKey: "nx.shelf." + account.id.uuidString)
        let viewerKey = "nx.reader.lastViewerID." + account.id.uuidString
        if let viewerID = defaults.string(forKey: viewerKey), ReaderMutation.validID(viewerID) {
            try? ReaderDatabase.open().wipeAccount(viewerID)
        }
        defaults.removeObject(forKey: viewerKey)
        _ = KeychainStore.delete(forKey: ReaderXWebAppSessionProvider.vaultKey(for: account.id))
        storage.clearHistory(account.id)
        storage.clearSnapshots(account.id)
        if flushTask != .invalid { finishFlushWhenIdle() }
        if activeAccountID == account.id, let fallback = accounts.first {
            activeAccountID = fallback.id
        }
        if #available(iOS 17.0, *) {
            Task {
                try? await WKWebsiteDataStore.remove(forIdentifier: account.id)
            }
        }
    }

    private static func normalizedProxy(_ settings: ProxySettings) -> ProxySettings? {
        var result = settings
        let rawHost = settings.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let bracketed = rawHost.hasPrefix("[") && rawHost.hasSuffix("]")
        let host = bracketed ? String(rawHost.dropFirst().dropLast()) : rawHost
        guard !host.isEmpty, (1...65_535).contains(settings.port) else { return nil }
        if IPv6Address(host) == nil {
            // A public DNS name is not required (e.g. localhost), but reject URLs and embedded ports.
            let labels = host.hasSuffix(".") ? host.dropLast().split(separator: ".", omittingEmptySubsequences: false)
                                             : host.split(separator: ".", omittingEmptySubsequences: false)
            let validLabels = !labels.isEmpty && labels.allSatisfy { label in
                (1...63).contains(label.utf8.count) &&
                label.first != "-" && label.last != "-" &&
                label.utf8.allSatisfy { byte in
                    (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45
                }
            }
            guard !bracketed, host.utf8.count <= 253, validLabels else { return nil }
            if host.contains("."), host.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
               IPv4Address(host) == nil {
                return nil
            }
        }
        result.host = host.lowercased()
        result.username = settings.username.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }

    /// Applies one validated proxy snapshot; typing into a settings draft is not a network change.
    func commitProxy(_ draft: ProxySettings, password: String) -> String? {
        var normalized = draft
        var secret = password.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.isEnabled {
            guard ProxyManager.isSupported else {
                return String(localized: "应用内内置代理仅支持 iOS 17 及以上系统；当前系统请直接使用系统代理或 VPN。")
            }
            guard let valid = Self.normalizedProxy(draft) else {
                return "请填写有效的主机地址与 1–65535 的端口。主机不需要协议或路径。"
            }
            normalized = valid
            if normalized.username.isEmpty { secret = "" }
        } else {
            // Disabling should work even if a previous or discarded draft is no longer valid.
            normalized = proxy
            normalized.isEnabled = false
            secret = proxyPassword
        }
        let next = AppliedProxy(settings: normalized, password: secret)
        guard next != appliedProxy else { return nil }
        if secret != proxyPassword, !KeychainStore.save(secret, forKey: Keys.proxyPassword) {
            return "无法写入 iOS Keychain；原代理设置未更改。"
        }
        saveCodable(normalized, key: Keys.proxy)
        appliedProxy = next
        // Delegate-less URLSessions have no retain cycle and reclaim automatically once in-flight tasks finish.
        // Never call finishTasksAndInvalidate() here because concurrent async callers may still hold a reference.
        cachedURLSessions.removeAll()
        applyProxy()
        VideoPrewarmManager.shared.clearAll()
        return nil
    }

    func applyProxy() {
        let defaultStore = WKWebsiteDataStore.default()
        ProxyManager.apply(to: defaultStore, settings: proxy, password: proxyPassword)
        appliedProxyByStoreKey["default"] = appliedProxy
        guard #available(iOS 17.0, *) else { return }
        for account in accounts where !account.isDefault {
            let store = cachedAccountDataStores[account.id] ?? {
                let created = WKWebsiteDataStore(forIdentifier: account.id)
                cachedAccountDataStores[account.id] = created
                return created
            }()
            ProxyManager.apply(to: store, settings: proxy, password: proxyPassword)
            appliedProxyByStoreKey[account.id.uuidString] = appliedProxy
        }
    }

    func makeURLSession(timeout: TimeInterval = 60) -> URLSession {
        let policy = timeout.isFinite && timeout > 0 ? timeout : 60
        if let existing = cachedURLSessions[policy] { return existing }
        let fresh = ProxyManager.makeURLSession(settings: proxy, password: proxyPassword, timeout: policy)
        cachedURLSessions[policy] = fresh
        return fresh
    }

    func selectProvider(_ provider: AIProvider) {
        guard translation.provider != provider else { return }
        var next = translation
        next.provider = provider
        next.baseURL = provider.defaultBaseURL
        next.model = provider.defaultModel
        translation = next
    }

    func validateRule(pattern: String, isRegex: Bool) -> String? {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "规则内容不能为空。" }
        if isRegex {
            do {
                _ = try NSRegularExpression(pattern: trimmed, options: [.caseInsensitive])
            } catch {
                return "正则表达式语法无效：\(error.localizedDescription)"
            }
        }
        return nil
    }

    func addBlockRule(pattern: String, isRegex: Bool, mode: BlockMode) -> String? {
        if let err = validateRule(pattern: pattern, isRegex: isRegex) {
            return err
        }
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !blockRules.contains(where: { $0.pattern == trimmed && $0.isRegex == isRegex }) else {
            return "已存在相同的屏蔽规则。"
        }
        blockRules.insert(BlockRule(pattern: trimmed, isRegex: isRegex, mode: mode, isEnabled: true), at: 0)
        return nil
    }

    func deleteBlockRules(at offsets: IndexSet) {
        blockRules.remove(atOffsets: offsets)
    }

    func recordVisit(
        url: URL,
        title: String,
        subtitle: String = "",
        kind: HistoryItemKind? = nil,
        meta: HistoryCardMeta = HistoryCardMeta(),
        accountID: UUID? = nil,
        enrichmentOnly: Bool = false,
        snapshot: HistoryItem? = nil
    ) {
        let owner = accountID ?? activeAccountID
        guard enhancements.recordBrowsingHistory, accounts.contains(where: { $0.id == owner }) else { return }
        var records = historiesByAccount[owner] ?? []
        let host = url.host?.lowercased() ?? ""
        let isXHost = (host == "x.com" || host == "twitter.com" || host.hasSuffix(".x.com") || host.hasSuffix(".twitter.com"))

        let resolvedKind: HistoryItemKind
        if let kind {
            resolvedKind = kind
        } else if isXHost {
            let path = url.path.lowercased()
            let trimmedPath = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
            // Always recognize tweet detail URLs first (including /i/status/<id> and /i/web/status/<id>)
            let isTweetDetail = trimmedPath.contains("/status/")
            if isTweetDetail {
                resolvedKind = .tweet
            } else {
                if Self.ignoredHistoryPaths.contains(trimmedPath) ||
                    trimmedPath.hasPrefix("/i/") ||
                    trimmedPath.hasPrefix("/settings/") ||
                    trimmedPath.hasPrefix("/compose/") ||
                    trimmedPath.hasPrefix("/messages/") ||
                    trimmedPath.hasPrefix("/notifications/") ||
                    trimmedPath.hasPrefix("/explore/") {
                    return
                }
                let pathSegments = trimmedPath.split(separator: "/")
                let isUserProfile = pathSegments.count == 1 && !pathSegments[0].isEmpty
                guard isUserProfile else { return }
                resolvedKind = .profile
            }
        } else {
            guard url.scheme?.lowercased() == "http" || url.scheme?.lowercased() == "https" else { return }
            resolvedKind = .external
        }

        let urlString = Self.canonicalHistoryURLString(for: url, isXHost: isXHost)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let isGenericXTitle = cleanTitle.isEmpty || cleanTitle == "X" || cleanTitle == "Home / X" ||
            cleanTitle == "首页 / X" || cleanTitle == "NX" || (isXHost && cleanTitle == url.absoluteString)
        let cleanSub = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)

        let key = NXRecordPolicy.key(urlString)
        // A selected snapshot can supply the card before WebKit receives the detail page.
        let fallback = snapshot.flatMap { key.hasPrefix("status:") && NXRecordPolicy.key($0.url) == key ? $0 : nil }
        if let existingIdx = records.firstIndex(where: { NXRecordPolicy.key($0.url) == key }) {
            let existing = records[existingIdx]
            let mergedAuthorName = meta.authorName.isEmpty ? existing.authorName : meta.authorName
            let mergedAuthorHandle = meta.authorHandle.isEmpty ? existing.authorHandle : meta.authorHandle
            let mergedAvatar = meta.authorAvatarURL.isEmpty ? existing.authorAvatarURL : meta.authorAvatarURL
            let mergedThumbs = meta.mediaThumbURLs.isEmpty ? existing.mediaThumbURLs : meta.mediaThumbURLs
            let mergedIsVideo = existing.isVideo || meta.isVideo
            let mergedIsGif = existing.isGif || meta.isGif
            let mergedDuration = meta.videoDurationSeconds > 0 ? meta.videoDurationSeconds : existing.videoDurationSeconds
            let mergedStream = meta.videoStreamURL.isEmpty ? existing.videoStreamURL : meta.videoStreamURL
            let mergedRetweetBy = meta.retweetBy.isEmpty ? existing.retweetBy : meta.retweetBy

            let mergedTitle = isGenericXTitle ? existing.title : cleanTitle
            let mergedSub = cleanSub.isEmpty ? existing.subtitle : cleanSub
            let mergedKind: HistoryItemKind = (existing.kind == .video && resolvedKind == .tweet) ? .video : resolvedKind
            let preserveOrder = enrichmentOnly || (existingIdx == 0 && Date().timeIntervalSince(existing.visitedAt) < 2)
            var merged = HistoryItem(
                    id: existing.id,
                    url: urlString.contains("/i/status/") ? existing.url : urlString,
                    title: mergedTitle,
                    subtitle: mergedSub,
                    kind: mergedKind,
                    visitedAt: preserveOrder ? existing.visitedAt : Date(),
                    authorName: mergedAuthorName,
                    authorHandle: mergedAuthorHandle,
                    authorAvatarURL: mergedAvatar,
                    mediaThumbURLs: mergedThumbs,
                    isVideo: mergedIsVideo,
                    isGif: mergedIsGif,
                    videoDurationSeconds: mergedDuration,
                    videoStreamURL: mergedStream,
                    retweetBy: mergedRetweetBy
                )
            if existing.clips != nil || meta.selection != nil {
                merged.attachedPhotos = existing.photosForLibrary()
            }
            merged.mergeClips(existing.clips, selection: meta.selection)
            if let fallback { merged.fillMissingDetails(from: fallback) }
            guard !preserveOrder || merged != existing else { return }
            records.remove(at: existingIdx)
            records.insert(merged, at: preserveOrder ? existingIdx : 0)
            updateHistory(records, for: owner)
            return
        }
        guard !enrichmentOnly else { return }

        let fallbackTitle: String
        if !isGenericXTitle {
            fallbackTitle = cleanTitle
        } else if !meta.authorName.isEmpty {
            fallbackTitle = meta.authorName
        } else if !meta.authorHandle.isEmpty {
            fallbackTitle = "@\(meta.authorHandle)"
        } else if resolvedKind == .profile {
            let seg = url.path.split(separator: "/").first.map(String.init) ?? host
            fallbackTitle = "@\(seg)"
        } else if resolvedKind == .tweet {
            let seg = url.path.split(separator: "/").first.map(String.init) ?? ""
            fallbackTitle = (seg.isEmpty || seg == "i") ? "推文详情" : "@\(seg)"
        } else {
            fallbackTitle = host.isEmpty ? urlString : host
        }

        records.insert(
            HistoryItem(
                url: urlString,
                title: fallbackTitle,
                subtitle: cleanSub,
                kind: resolvedKind,
                visitedAt: Date(),
                authorName: meta.authorName,
                authorHandle: meta.authorHandle,
                authorAvatarURL: meta.authorAvatarURL,
                mediaThumbURLs: meta.mediaThumbURLs,
                isVideo: meta.isVideo,
                isGif: meta.isGif,
                videoDurationSeconds: meta.videoDurationSeconds,
                videoStreamURL: meta.videoStreamURL,
                retweetBy: meta.retweetBy
            ),
            at: 0
        )
        records[0].mergeClips(nil, selection: meta.selection)
        if let fallback { records[0].fillMissingDetails(from: fallback) }
        if records.count > maxHistoryCount {
            records = Array(records.prefix(maxHistoryCount))
        }
        updateHistory(records, for: owner)
    }

    func playbackMark(post: String, clipID: String) -> (NXPlaybackMark, Double)? {
        guard enhancements.recordBrowsingHistory else { return nil }
        let postKey = NXRecordPolicy.key(post)
        guard let item = history.first(where: { NXRecordPolicy.key($0.url) == postKey }),
              let clip = item.clips?.first(where: { $0.id == clipID }) else { return nil }
        let mark = NXPlaybackMark(owner: activeAccountID, session: accountSessionGeneration,
                                  itemID: item.id, clipID: clip.id, source: item.url)
        return (mark, reader.resumeVideo ? clip.resume : 0)
    }

    func replay(_ item: HistoryItem, clip: NXClip) -> VideoPlaybackRequest? {
        guard !clip.stream.isEmpty, let url = URL(string: clip.stream),
              !NXClip.safeURL(clip.stream).isEmpty else { return nil }
        let state = playbackMark(post: item.url, clipID: clip.id)
        return VideoPlaybackRequest(url: url, qualityOptions: clip.qualityOptions ?? [],
                                    downloadURL: clip.download.isEmpty ? nil : URL(string: clip.download),
                                    startTime: state?.1 ?? 0, mark: state?.0, referer: "https://x.com/",
                                    title: item.subtitle.isEmpty ? item.displayAuthorName : item.subtitle,
                                    userAgent: nil, cookieHeader: nil)
    }

    func storeProgress(_ mark: NXPlaybackMark, seconds: Double, length: Double, ended: Bool = false) {
        guard enhancements.recordBrowsingHistory, reader.resumeVideo, mark.owner == activeAccountID,
              mark.session == accountSessionGeneration else { return }
        var list = history
        guard let i = list.firstIndex(where: { $0.id == mark.itemID }),
              var clips = list[i].clips, let j = clips.firstIndex(where: { $0.id == mark.clipID }) else { return }
        var updated = clips.remove(at: j)
        let prior = updated
        updated.update(seconds: seconds, length: length, ended: ended)
        guard prior.position != updated.position || prior.completed != updated.completed || prior.duration != updated.duration else { return }
        list[i].mergeClips([updated] + clips, selection: nil)
        publishHistory(list, for: mark.owner)
        if !dirtyHistoryAccounts.contains(mark.owner) && loads[mark.owner] == nil {
            storage.saveProgress(updated, mark: mark)
        }
    }

    private static func canonicalHistoryURLString(for url: URL, isXHost: Bool) -> String {
        guard isXHost else { return url.absoluteString }
        let parts = url.path.split(separator: "/").map(String.init)
        if let statusIdx = parts.firstIndex(where: { $0.lowercased() == "status" }),
           statusIdx + 1 < parts.count,
           parts[statusIdx + 1].allSatisfy(\.isNumber) {
            let tweetID = parts[statusIdx + 1]
            let userSeg = statusIdx >= 1 ? parts[statusIdx - 1] : "i"
            let normalizedUser = (userSeg.lowercased() == "web" || userSeg.isEmpty) ? "i" : userSeg
            return "https://x.com/\(normalizedUser)/status/\(tweetID)"
        }
        return url.absoluteString
    }

    @discardableResult
    func saveHomeSnapshot(_ items: [HistoryItem], at now: Date = Date(), accountID: UUID? = nil, lane: String? = nil) -> Bool {
        let owner = accountID ?? activeAccountID
        guard enhancements.recordHomeSnapshots, !items.isEmpty,
              accounts.contains(where: { $0.id == owner }) else { return false }
        var snapshots = snapshotsByAccount[owner] ?? []
        let capped = Array(items.prefix(15))
        let incomingURLs = capped.map(\.url)
        if let first = snapshots.first, first.lane == lane, first.items.map(\.url) == incomingURLs {
            snapshots[0] = HomeFeedSnapshot(id: first.id, capturedAt: now, items: capped, lane: lane)
        } else {
            snapshots.insert(HomeFeedSnapshot(capturedAt: now, items: capped, lane: lane), at: 0)
            if snapshots.count > 5 {
                snapshots = Array(snapshots.prefix(5))
            }
        }
        if loads[owner] == nil { storage.saveSnapshots(snapshots, for: owner) }
        snapshotsByAccount[owner] = snapshots
        return true
    }

    var isGoogleDriveConnected: Bool {
        if !googleDriveRefreshToken.isEmpty { return true }
        return !googleDriveAccessToken.isEmpty && googleDrive.tokenExpiresAt > Date()
    }

    func disconnectGoogleDrive() {
        googleDriveAccessToken = ""
        googleDriveRefreshToken = ""
        googleDrive.connectedEmail = ""
        googleDrive.connectedDisplayName = ""
        googleDrive.cachedFolderID = ""
        googleDrive.tokenExpiresAt = .distantPast
    }

    func clearHomeSnapshots() {
        forgetSpots()
        homeEpoch += 1
        let owner = activeAccountID
        snapshotsByAccount[owner] = []
        loads[owner]?.skipSnapshots = true
        storage.clearSnapshots(owner)
    }

    func removeHistoryItem(_ item: HistoryItem) {
        let owner = activeAccountID
        updateHistory(history.filter { $0.id != item.id }, for: owner)
    }

    func clearHistory() {
        loads[activeAccountID]?.skipHistory = true
        dirtyHistoryAccounts.remove(activeAccountID)
        publishHistory([], for: activeAccountID)
        storage.clearHistory(activeAccountID)
    }

    func clearUnassignedBrowsingRecords() {
        defaults.removeObject(forKey: Keys.unassignedHistory)
        defaults.removeObject(forKey: Keys.unassignedSnapshots)
        hasUnassignedBrowsingRecords = false
    }

    private var flushTask: UIBackgroundTaskIdentifier = .invalid
    private var flushGeneration = 0
    private var flushTimeoutTask: Task<Void, Never>?

    func flushPendingHistorySave() {
        flushSpots()
        historySaveTask?.cancel()
        historySaveTask = nil
        if UIApplication.shared.applicationState != .active, flushTask == .invalid {
            flushTask = UIApplication.shared.beginBackgroundTask(withName: "NXBrowsingSave") { [weak self] in
                // UIKit requires endBackgroundTask to be called synchronously before the expiration handler returns.
                MainActor.assumeIsolated {
                    self?.endFlush()
                }
            }
        }
        persistDirtyHistories()
        if flushTask != .invalid { finishFlushWhenIdle() }
    }

    private func endFlush() {
        flushTimeoutTask?.cancel()
        flushTimeoutTask = nil
        guard flushTask != .invalid else { return }
        let id = flushTask
        flushTask = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    private func finishFlushWhenIdle() {
        flushGeneration &+= 1
        let generation = flushGeneration
        flushTimeoutTask?.cancel()
        // Never leave a background assertion open indefinitely if a load is stalled; bound to 8 seconds.
        flushTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, self.flushGeneration == generation else { return }
            self.endFlush()
        }
        guard loads.isEmpty else { return }
        storage.afterWrites { [weak self] in
            guard let self, self.flushGeneration == generation else { return }
            self.endFlush()
        }
    }

    private func persistDirtyHistories() {
        for owner in Array(dirtyHistoryAccounts) where loads[owner] == nil {
            dirtyHistoryAccounts.remove(owner)
            if let records = historiesByAccount[owner] { storage.saveHistory(records, for: owner) }
        }
    }

    private func publishHistory(_ records: [HistoryItem], for owner: UUID) {
        historyRevisions[owner, default: 0] &+= 1
        historiesByAccount[owner] = records
    }

    private func updateHistory(_ records: [HistoryItem], for owner: UUID) {
        publishHistory(records, for: owner)
        dirtyHistoryAccounts.insert(owner)
        historySaveTask?.cancel()
        historySaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self else { return }
            self.historySaveTask = nil
            self.persistDirtyHistories()
        }
    }

    func buildInjectionConfigJSON() -> String {
        struct JSBlockRule: Encodable {
            let pattern: String
            let isRegex: Bool
            let mode: String
        }
        struct JSConfig: Encodable {
            let reader: NXReader
            let mutedEnds: Double
            let hidePromoted: Bool
            let hideUpsell: Bool
            let useNativeVideoPlayer: Bool
            let videoQuality: String
            let enableVideoPrewarm: Bool
            let timings: Bool
            let timingGeneration: Int
            let diagnostics: Bool
            let homeEpoch: Int
            let recordHomeSnapshots: Bool
            let resumeTimelineVideoProgress: Bool
            let blockVideoCardRedirects: Bool
            let inlineTranslation: Bool
            let useNativeImageViewer: Bool
            let hideWebBottomNav: Bool
            let preferFollowingTab: Bool
            let hideGrok: Bool
            let hideViewCounts: Bool
            let fontScale: Double
            let lineSpacing: Double
            let accentHex: String
            let targetLanguage: String
            let exploreTitleLanguage: String
            let rules: [JSBlockRule]
        }

        var injected = reader
        injected.resumeVideo = false
        injected.automatic = reader.automatic && translationReady && enhancements.inlineTranslation
        if injected.quickAction == "translate" && !enhancements.inlineTranslation { injected.quickAction = "off" }
        let payload = JSConfig(
            reader: injected, mutedEnds: reader.mutedUntil?.timeIntervalSince1970 ?? 0,
            hidePromoted: enhancements.hidePromotedTweets,
            hideUpsell: enhancements.hideUpsellBanners,
            useNativeVideoPlayer: enhancements.useNativeVideoPlayer,
            videoQuality: enhancements.videoQuality.jsValue,
            enableVideoPrewarm: enhancements.enableVideoPrewarm,
            timings: NXTimings.shared.enabled,
            timingGeneration: NXTimings.shared.generation,
            diagnostics: NXDiagnostics.shared.enabled,
            homeEpoch: homeEpoch,
            recordHomeSnapshots: enhancements.recordHomeSnapshots,
            resumeTimelineVideoProgress: enhancements.resumeTimelineVideoProgress,
            blockVideoCardRedirects: enhancements.blockVideoCardRedirects,
            inlineTranslation: enhancements.inlineTranslation,
            useNativeImageViewer: enhancements.useNativeImageViewer,
            hideWebBottomNav: enhancements.navigationStyle == .nativeTabBar,
            preferFollowingTab: enhancements.preferFollowingTab,
            hideGrok: enhancements.hideGrokButtons,
            hideViewCounts: enhancements.hideViewCounts,
            fontScale: enhancements.fontScale,
            lineSpacing: enhancements.lineSpacing,
            accentHex: enhancements.themeAccent.hexString,
            targetLanguage: translation.targetLanguage,
            exploreTitleLanguage: translation.exploreTitleLanguage,
            rules: blockRules.filter(\.isEnabled).map {
                JSBlockRule(
                    pattern: $0.pattern,
                    isRegex: $0.isRegex,
                    mode: $0.mode == .hide ? "hide" : "collapse"
                )
            }
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }

    private func saveCodable<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    private static func hasStoredRecords(forKey key: String) -> Bool {
        guard let data = UserDefaults.standard.data(forKey: key), !data.isEmpty else { return false }
        // Fast-path avoid full multi-MB JSON deserialization on cold launch when payload is a non-empty JSON array.
        if data.count > 64 {
            let trimmedFirst = data.first { $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }
            if trimmedFirst == UInt8(ascii: "[") {
                return true
            }
        }
        // Unknown old row types should still be visible as unassigned legacy data.
        let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Any]
        return rows?.isEmpty != true
    }

    private static func loadCodable<T: Decodable>(key: String, defaultValue: T) -> T {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode(T.self, from: data) else {
            return defaultValue
        }
        return decoded
    }
}
