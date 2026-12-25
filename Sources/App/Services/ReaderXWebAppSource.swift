import AVFoundation
import Combine
import Foundation
import Network
import SwiftUI
import WebKit

actor ReaderXWebAppSessionProvider: ReaderXWebSessionProviding {
    private static let webKitSyncTTL: TimeInterval = 15

    private let settings: AppSettingsStore
    private var cachedAccountID: UUID?
    private var cachedVault: ReaderXWebCookieVault?
    private var lastWebKitSyncAt: Date?
    private var didColdRetryForAccountID: UUID?

    nonisolated static func vaultKey(for accountID: UUID) -> String {
        "nx.xsession.v1.\(accountID.uuidString)"
    }

    init(settings: AppSettingsStore) {
        self.settings = settings
    }

    func session() async -> ReaderXWebSession? {
        await loadAndReconcile(forceWebKitRead: false)
    }

    func forceReloadFromStore() async -> ReaderXWebSession? {
        await loadAndReconcile(forceWebKitRead: true)
    }

    func updateCSRFToken(_ token: String) async {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let originHost = cachedVault?.originHost ?? "x.com"
        let cookie = ReaderXWebStoredCookie(
            name: "ct0",
            value: trimmed,
            domain: ".\(originHost)",
            path: "/",
            expiresAt: Date().addingTimeInterval(365 * 24 * 3600),
            isSecure: true,
            isHTTPOnly: false,
            updatedAt: Date()
        )
        await mergeResponseCookies([cookie], forUserID: cachedVault?.userID())
    }

    func mergeResponseCookies(_ cookies: [ReaderXWebStoredCookie], forUserID userID: String?) async {
        guard !cookies.isEmpty else { return }
        let accountID: UUID
        if let existing = cachedAccountID {
            accountID = existing
        } else {
            let active = await MainActor.run { settings.activeAccountID }
            cachedAccountID = active
            cachedVault = Self.loadVaultFromKeychain(accountID: active)
            accountID = active
        }
        guard var vault = cachedVault ?? Self.loadVaultFromKeychain(accountID: accountID) else {
            return
        }
        let now = Date()
        let delta = vault.merge(cookies, at: now)
        guard delta.changed else { return }
        if vault.isValid(at: now) {
            cachedVault = vault
            Self.saveVaultToKeychain(vault, accountID: accountID)
        } else {
            cachedVault = nil
            _ = KeychainStore.delete(forKey: Self.vaultKey(for: accountID))
        }
        await Self.applyCookieDeltaToWebKit(
            upserted: delta.upserted,
            deletedNames: delta.deletedNames,
            originHost: vault.originHost,
            expectedAccountID: accountID,
            in: settings
        )
    }

    func invalidateAuthSession(matchingAuthToken authToken: String?) async {
        guard let accountID = cachedAccountID else { return }
        let now = Date()
        if let expected = authToken, !expected.isEmpty,
           let current = cachedVault?.authToken(at: now),
           current != expected {
            return
        }
        cachedVault = nil
        lastWebKitSyncAt = nil
        _ = KeychainStore.delete(forKey: Self.vaultKey(for: accountID))
    }

    @discardableResult
    func snapshotFromWebKitNow() async -> ReaderXWebSession? {
        let accountID = await MainActor.run { settings.activeAccountID }
        let cookies = await Self.readWebKitCookies(from: settings, expectedAccountID: accountID)
        let now = Date()
        guard let fresh = ReaderXWebCookieVault.snapshotFromWebKit(cookies, now: now) else {
            return await loadAndReconcile(forceWebKitRead: true)
        }
        let currentID = await MainActor.run { settings.activeAccountID }
        guard currentID == accountID else { return nil }
        cachedAccountID = accountID
        cachedVault = fresh
        lastWebKitSyncAt = now
        didColdRetryForAccountID = accountID
        Self.saveVaultToKeychain(fresh, accountID: accountID)
        return fresh.session(at: now)
    }

    func clearVault(for accountID: UUID) {
        if cachedAccountID == accountID {
            cachedVault = nil
            lastWebKitSyncAt = nil
            didColdRetryForAccountID = nil
        }
        _ = KeychainStore.delete(forKey: Self.vaultKey(for: accountID))
    }

    func invalidateMemoryCache() {
        cachedAccountID = nil
        cachedVault = nil
        lastWebKitSyncAt = nil
        didColdRetryForAccountID = nil
    }

    func markWebKitSyncStale() {
        lastWebKitSyncAt = nil
    }

    private func loadAndReconcile(forceWebKitRead: Bool) async -> ReaderXWebSession? {
        let accountID = await MainActor.run { settings.activeAccountID }
        if cachedAccountID != accountID {
            cachedAccountID = accountID
            cachedVault = Self.loadVaultFromKeychain(accountID: accountID)
            lastWebKitSyncAt = nil
            didColdRetryForAccountID = nil
        }

        let now = Date()
        if !forceWebKitRead,
           let vault = cachedVault,
           let session = vault.session(at: now),
           let syncedAt = lastWebKitSyncAt,
           now.timeIntervalSince(syncedAt) < Self.webKitSyncTTL {
            return session
        }

        var wkCookies = await Self.readWebKitCookies(from: settings, expectedAccountID: accountID)
        // Dormant WKWebsiteDataStore XPC daemons frequently return [] on the very first cold read
        // before SQLite cookies finish hydrating; wait briefly and probe once before giving up.
        if wkCookies.isEmpty && cachedVault == nil && didColdRetryForAccountID != accountID {
            didColdRetryForAccountID = accountID
            try? await Task.sleep(nanoseconds: 150_000_000)
            wkCookies = await Self.readWebKitCookies(from: settings, expectedAccountID: accountID)
        }

        let currentID = await MainActor.run { settings.activeAccountID }
        guard currentID == accountID else { return nil }

        let reconciledAt = Date()
        let result = ReaderXWebCookieVault.reconcile(
            webKitCookies: wkCookies,
            vault: cachedVault,
            now: reconciledAt
        )
        cachedVault = result.vault
        lastWebKitSyncAt = reconciledAt

        if result.needsPersistence {
            if let vault = result.vault {
                Self.saveVaultToKeychain(vault, accountID: accountID)
            } else {
                _ = KeychainStore.delete(forKey: Self.vaultKey(for: accountID))
            }
        }

        if !result.cookiesToPushToWebKit.isEmpty {
            await Self.applyCookieDeltaToWebKit(
                upserted: result.cookiesToPushToWebKit,
                deletedNames: [],
                originHost: result.vault?.originHost ?? "x.com",
                expectedAccountID: accountID,
                in: settings
            )
        }

        return result.vault?.session(at: reconciledAt)
    }

    private static func loadVaultFromKeychain(accountID: UUID) -> ReaderXWebCookieVault? {
        let raw = KeychainStore.load(forKey: vaultKey(for: accountID))
        guard !raw.isEmpty, let data = raw.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let vault = try? decoder.decode(ReaderXWebCookieVault.self, from: data),
              vault.version == ReaderXWebCookieVault.currentSchemaVersion else {
            return nil
        }
        return vault
    }

    private static func saveVaultToKeychain(_ vault: ReaderXWebCookieVault, accountID: UUID) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(vault),
              let encoded = String(data: data, encoding: .utf8) else { return }
        _ = KeychainStore.save(encoded, forKey: vaultKey(for: accountID))
    }

    @MainActor
    private static func readWebKitCookies(
        from settings: AppSettingsStore,
        expectedAccountID: UUID
    ) async -> [HTTPCookie] {
        guard settings.activeAccountID == expectedAccountID else { return [] }
        let store = settings.activeWebsiteDataStore().httpCookieStore
        return await withCheckedContinuation { continuation in
            store.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    @MainActor
    private static func applyCookieDeltaToWebKit(
        upserted: [ReaderXWebStoredCookie],
        deletedNames: [String],
        originHost: String,
        expectedAccountID: UUID,
        in settings: AppSettingsStore
    ) async {
        guard settings.activeAccountID == expectedAccountID else { return }
        let store = settings.activeWebsiteDataStore().httpCookieStore
        for stored in upserted {
            guard let cookie = stored.toHTTPCookie() else { continue }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                store.setCookie(cookie) {
                    continuation.resume()
                }
            }
        }
        guard !deletedNames.isEmpty else { return }
        let deleteSet = Set(deletedNames)
        let existing: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
        for cookie in existing {
            let trimmed = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard trimmed == originHost, deleteSet.contains(cookie.name) else { continue }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                store.delete(cookie) {
                    continuation.resume()
                }
            }
        }
    }
}

/// Bridges closed-enum NativeReader operational telemetry into unified NXDiagnostics.
/// Never accepts free-form strings, URLs, handles, post IDs or response bodies.
struct ReaderAppDiagnosticsReporter: ReaderDiagnosticsReporting {
    func record(operation: ReaderDiagnosticOperation, elapsedMs: Int, outcome: ReaderDiagnosticOutcome) {
        let entry = Self.entryStep(for: operation)
        Task { @MainActor in
            switch outcome {
            case .succeeded(let cacheHit):
                NXDiagnostics.shared.recordCompletedOperation(
                    area: .reader,
                    entry: entry,
                    terminal: cacheHit ? .cacheHit : .complete,
                    level: .success,
                    elapsedMs: elapsedMs
                )
                switch operation {
                case .following, .recommended:
                    NXTimings.shared.record(.card, Double(elapsedMs))
                case .thread:
                    NXTimings.shared.record(.detail, Double(elapsedMs))
                default:
                    break
                }
            case .schemaRetry(let http):
                NXDiagnostics.shared.recordCompletedOperation(
                    area: .reader,
                    entry: entry,
                    terminal: .schemaRetry,
                    level: .warning,
                    elapsedMs: elapsedMs,
                    http: http
                )
            case .registryRefresh(let http):
                NXDiagnostics.shared.recordCompletedOperation(
                    area: .reader,
                    entry: entry,
                    terminal: .retry,
                    level: .warning,
                    elapsedMs: elapsedMs,
                    http: http
                )
            case .cancelled:
                NXDiagnostics.shared.recordCompletedOperation(
                    area: .reader,
                    entry: entry,
                    terminal: .cancel,
                    level: .info,
                    elapsedMs: elapsedMs
                )
            case .failed(let failure, let http, let error):
                let terminal = Self.failureStep(for: failure, operation: operation)
                NXDiagnostics.shared.recordCompletedOperation(
                    area: .reader,
                    entry: entry,
                    terminal: terminal,
                    level: .failure,
                    elapsedMs: elapsedMs,
                    http: http,
                    error: error
                )
                switch operation {
                case .following, .recommended:
                    NXTimings.shared.recordReading(.card, nil, failed: true)
                case .thread:
                    NXTimings.shared.recordReading(.detail, nil, failed: true)
                default:
                    break
                }
            }
        }
    }

    private static func entryStep(for operation: ReaderDiagnosticOperation) -> NXDiagnostics.Step {
        switch operation {
        case .following, .recommended: return .readerFeed
        case .thread, .threadMore: return .readerDetail
        case .search, .accounts: return .readerSearch
        case .media, .bookmarks, .notifications, .profile, .lists, .explore: return .readerBrowse
        case .write: return .webAPI
        case .bootstrap: return .readerBootstrap
        case .transaction: return .readerTransaction
        case .auth: return .readerAuth
        }
    }

    private static func failureStep(
        for failure: ReaderFailure,
        operation: ReaderDiagnosticOperation
    ) -> NXDiagnostics.Step {
        switch failure {
        case .offline: return .offline
        case .timedOut, .networkTimeout: return .timeout
        case .cancelled: return .cancel
        case .forbidden: return .readerAuth
        case .limited: return .rateLimit
        case .malformed, .invalidCursor: return .response
        case .unavailable, .sample:
            return operation == .bootstrap ? .readerBootstrap : .webAPI
        }
    }
}

final class ReaderAppTranslator: ReaderTranslator, @unchecked Sendable {
    private let settings: AppSettingsStore

    init(settings: AppSettingsStore) {
        self.settings = settings
    }

    @MainActor
    var isCoolingDown: Bool {
        AITranslationService.isCoolingDown(settings.translation.provider)
    }

    @MainActor
    func translate(text: String) async throws -> ReaderTranslationResult {
        let provider = settings.translation.provider.displayName
        let translated = try await AITranslationService.translate(text: text, settings: settings)
        return ReaderTranslationResult(text: translated, provider: provider)
    }

    @MainActor
    func summarize(text: String) async throws -> String {
        try await AITranslationService.summarize(text, settings: settings)
    }
}

@MainActor
final class ReaderAppMediaSaver: ReaderMediaSaver {
    private let settings: AppSettingsStore
    private var pinnedDestinations: [UUID: GoogleDriveDestination] = [:]

    private static func mediaUserAgent() -> String {
        var agent = XWebUserAgent(
            systemVersion: UIDevice.current.systemVersion,
            isPad: UIDevice.current.userInterfaceIdiom == .pad
        )
        let fallbackURL = URL(string: "https://x.com/home") ?? URL(fileURLWithPath: "/")
        return agent.value(for: fallbackURL)
    }

    init(settings: AppSettingsStore) {
        self.settings = settings
    }

    var canUploadToDrive: Bool {
        settings.isGoogleDriveConnected
    }

    func currentAccountToken() -> String {
        "\(settings.activeAccountID.uuidString):\(settings.accountSessionGeneration.uuidString)"
    }

    func saveImages(_ urls: [URL], accountToken: String) async -> ReaderMediaSaveFeedback {
        guard accountToken == currentAccountToken() else {
            return ReaderMediaSaveFeedback(success: false, message: "账号已切换，已取消本次保存。")
        }
        var seen = Set<String>()
        let upgraded = urls.compactMap { url -> String? in
            let original = ReaderPost.Media.originalImageURL(from: url).absoluteString
            return seen.insert(original).inserted ? original : nil
        }
        guard !upgraded.isEmpty else {
            return ReaderMediaSaveFeedback(success: false, message: "未找到可保存的图片地址。")
        }
        let result = await MediaSaver.saveImages(urlStrings: upgraded, settings: settings)
        guard accountToken == currentAccountToken() else {
            return ReaderMediaSaveFeedback(success: false, message: "账号已切换，已忽略旧结果。")
        }
        return ReaderMediaSaveFeedback(success: result.success, message: result.message)
    }

    private static func validatedSourcePermalink(_ url: URL?) -> URL? {
        guard let url,
              ExternalLinkRouter.isWebURL(url),
              ExternalLinkRouter.isXHost(url.host),
              NXRecordPolicy.canPersist(url.absoluteString) else {
            return nil
        }
        let parts = url.path.split(separator: "/").map(String.init)
        guard let statusIndex = parts.firstIndex(where: { $0.lowercased() == "status" }),
              statusIndex + 1 < parts.count,
              !parts[statusIndex + 1].isEmpty,
              parts[statusIndex + 1].allSatisfy(\.isNumber) else {
            return nil
        }
        return url
    }

    func prepareVideoSave(
        media: ReaderPost.Media,
        variant: ReaderPost.Media.Variant,
        destination: ReaderMediaSaveDestination,
        sourcePermalink: URL?
    ) -> ReaderVideoSavePreparation {
        guard MediaRequestCredentials.acceptsMediaURL(variant.url) else {
            return .unavailable(ReaderMediaSaveFeedback(success: false, message: "该视频地址不受支持，无法保存。"))
        }
        let isHLS = variant.adaptive || variant.url.pathExtension.lowercased() == "m3u8"
        let token = currentAccountToken()
        let qualityName = isHLS ? "HLS 原画" : variant.label
        let subject = "当前视频（\(qualityName)）"
        let confirmationID = UUID()
        let validatedPermalink = Self.validatedSourcePermalink(sourcePermalink)

        switch destination {
        case .photoLibrary:
            return .confirm(ReaderVideoSaveConfirmation(
                id: confirmationID,
                media: media,
                variant: variant,
                destination: destination,
                title: "下载到系统相册？",
                message: isHLS
                    ? "将\(subject)导出为 MP4 后保存到这台设备的系统相册。"
                    : "将\(subject)保存到这台设备的系统相册。",
                actionTitle: "确认下载",
                accountToken: token,
                sourcePermalink: validatedPermalink
            ))
        case .googleDrive:
            guard let drive = GoogleDriveService.captureDestination(settings: settings) else {
                return .unavailable(ReaderMediaSaveFeedback(success: false, message: "请先在应用设置中绑定 Google Drive 账号。"))
            }
            if pinnedDestinations.count > 16 { pinnedDestinations.removeAll() }
            pinnedDestinations[confirmationID] = drive
            let email = settings.googleDrive.connectedEmail
            let accountText = email.isEmpty ? "当前绑定的账号（未提供邮箱）" : email
            return .confirm(ReaderVideoSaveConfirmation(
                id: confirmationID,
                media: media,
                variant: variant,
                destination: destination,
                title: "上传到 Google Drive？",
                message: "将\(subject)上传到以下位置。\n\n账号  \(accountText)\n文件夹  \(drive.displayFolder)",
                actionTitle: "确认上传",
                accountToken: token,
                sourcePermalink: validatedPermalink
            ))
        }
    }

    func commitVideoSave(
        _ confirmation: ReaderVideoSaveConfirmation,
        onFinished: (@MainActor (ReaderMediaSaveFeedback) -> Void)?
    ) -> ReaderMediaSaveFeedback {
        let pinnedDrive = pinnedDestinations.removeValue(forKey: confirmation.id)
        guard confirmation.accountToken == currentAccountToken() else {
            return ReaderMediaSaveFeedback(success: false, message: "当前账号已更改，请重新选择保存。")
        }
        let transferDestination: TransferDestination
        switch confirmation.destination {
        case .photoLibrary:
            transferDestination = .photoLibrary
        case .googleDrive:
            guard let pinnedDrive, GoogleDriveService.isCurrent(pinnedDrive, settings: settings) else {
                return ReaderMediaSaveFeedback(success: false, message: "云盘目标已更改，请重新确认保存。")
            }
            transferDestination = .googleDrive
        }

        let variant = confirmation.variant
        let isHLS = variant.adaptive || variant.url.pathExtension.lowercased() == "m3u8"
        let saveQuality: VideoSaveQuality
        if isHLS {
            saveQuality = .hls
        } else if let edge = variant.shortEdge {
            saveQuality = .fixed(edge)
        } else {
            saveQuality = .original
        }
        let choice = VideoSaveChoice(url: variant.url, quality: saveQuality)

        var options = confirmation.media.mp4Variants.map { item in
            VideoQualityOption(
                label: item.shortEdge.map { "\($0)p" } ?? item.label,
                url: item.url,
                bitrate: item.bitrate ?? 0,
                isHLS: false
            )
        }
        if isHLS && !options.contains(where: { $0.url == variant.url }) {
            options.append(VideoQualityOption(
                label: "HLS 自动",
                url: variant.url,
                bitrate: variant.bitrate ?? 0,
                isHLS: true
            ))
        }
        let trimmedDescription = confirmation.media.description.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmedDescription.isEmpty ? "X 视频" : String(trimmedDescription.prefix(48))
        let request = VideoPlaybackRequest(
            url: variant.url,
            fallbackURLs: [],
            qualityOptions: options,
            downloadURL: isHLS ? nil : variant.url,
            referer: Self.validatedSourcePermalink(confirmation.sourcePermalink)?.absoluteString ?? "https://x.com/",
            title: title,
            userAgent: Self.mediaUserAgent(),
            cookieHeader: nil
        )

        let activeBefore = Set(TransferManager.shared.activeRecords(for: settings.activeAccountID).map(\.id))
        let expectedToken = confirmation.accountToken
        let id = TransferManager.shared.enqueueVideo(
            request: request,
            destination: transferDestination,
            choice: choice,
            settings: settings
        ) { [weak self] success, message in
            guard let self, self.currentAccountToken() == expectedToken else { return }
            onFinished?(ReaderMediaSaveFeedback(success: success, message: message))
        }

        if activeBefore.contains(id) {
            return ReaderMediaSaveFeedback(success: true, message: "相同画质的视频已在传输队列中。")
        }
        switch transferDestination {
        case .photoLibrary:
            return ReaderMediaSaveFeedback(success: true, message: "已加入相册保存队列，可在设置 → 下载与传输查看进度。")
        case .googleDrive:
            return ReaderMediaSaveFeedback(success: true, message: "已加入 Google Drive 传输队列。")
        }
    }
}

private struct ReaderTransfersSheetHost: View {
    @ObservedObject var settings: AppSettingsStore
    @State private var showDriveSettings = false

    var body: some View {
        TransferHistoryView(
            settings: settings,
            showDismissButton: true,
            onNeedGoogleDriveBinding: { showDriveSettings = true }
        )
        .sheet(isPresented: $showDriveSettings) {
            GoogleDriveSettingsView(settings: settings, showDismissButton: true)
                .nxPresentationCornerRadius(24)
        }
    }
}

/// Bridges MetalSuperResolutionOverlay into NativeReader without coupling NativeReader to MetalKit/AppServices.
@MainActor
final class ReaderAppSuperResolutionHost: ReaderSuperResolutionHost {
    private let settings: AppSettingsStore
    private let overlay = MetalSuperResolutionOverlay()
    var onStateChanged: ((_ bypassed: Bool, _ resolutionTag: String?) -> Void)?

    init(settings: AppSettingsStore) {
        self.settings = settings
        overlay.onBypassStateChanged = { [weak self] bypassed in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onStateChanged?(bypassed, self.overlay.currentResolutionInfo?.compactTag)
            }
        }
        overlay.onResolutionInfoChanged = { [weak self] info in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onStateChanged?(self.overlay.isBypassedForHD, info?.compactTag)
            }
        }
    }

    var overlayView: UIView? { overlay.mtkView }

    func configure(
        player: AVPlayer,
        mode: ReaderSuperResolutionMode,
        videoGravity: AVLayerVideoGravity,
        suspendedForPiP: Bool,
        splitCompare: Bool
    ) {
        let thermalBlocked = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
            || ProcessInfo.processInfo.isLowPowerModeEnabled
        let mapped: VideoSuperResolutionMode
        if thermalBlocked {
            mapped = .off
        } else {
            switch mode {
            case .off: mapped = .off
            case .realistic: mapped = .realistic
            case .anime: mapped = .anime
            }
        }
        overlay.mode = mapped
        overlay.strength = settings.enhancements.videoSuperResolutionStrength
        overlay.autoBypassHD = settings.enhancements.videoSuperResolutionAutoBypassHD
        overlay.splitCompare = splitCompare
        overlay.videoGravity = videoGravity
        overlay.isSuspendedForPiP = suspendedForPiP
        overlay.attach(to: player)
    }

    func notifyScrubbed() {
        overlay.notifyScrubbed()
    }

    func tearDown() {
        overlay.onBypassStateChanged = nil
        overlay.onResolutionInfoChanged = nil
        overlay.tearDown()
    }
}

private final class ReaderProxySessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var session: URLSession
    private var signature: String

    init(proxy: ProxySettings, password: String) {
        self.signature = Self.makeSignature(proxy: proxy, password: password)
        self.session = Self.buildSession(proxy: proxy, password: password)
    }

    func current() -> URLSession {
        lock.lock()
        let active = session
        lock.unlock()
        return active
    }

    func update(proxy: ProxySettings, password: String) {
        let nextSig = Self.makeSignature(proxy: proxy, password: password)
        lock.lock()
        if signature == nextSig {
            lock.unlock()
            return
        }
        signature = nextSig
        // Delegate-less URLSessions reclaim automatically once in-flight tasks finish;
        // never call finishTasksAndInvalidate() while async callers may still hold the prior session.
        session = Self.buildSession(proxy: proxy, password: password)
        lock.unlock()
    }

    private static func makeSignature(proxy: ProxySettings, password: String) -> String {
        "\(proxy.isEnabled)|\(proxy.type.rawValue)|\(proxy.host)|\(proxy.port)|\(proxy.username)|\(password)"
    }

    private static func buildSession(proxy: ProxySettings, password: String) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 30
        ProxyManager.apply(to: config, settings: proxy, password: password)
        return URLSession(configuration: config)
    }
}

@MainActor
final class ReaderXWebLiveModel: ObservableObject {
    private static let schemeKey = "reader.scheme"
    private static let surfaceKey = "reader.surface"
    private static let accentKey = "reader.accent"

    let settings: AppSettingsStore
    let source: ReaderXWebSource
    let translator: ReaderAppTranslator
    let mediaSaver: ReaderAppMediaSaver
    let transferBanner = ReaderTransferBannerModel()
    @Published private(set) var videoQuality: ReaderVideoQuality = .hlsUncapped
    @Published private(set) var playbackOptions = ReaderPlaybackOptions()
    @Published private(set) var contentFilter = ReaderContentFilter()
    @Published private(set) var autoTranslateConfig = ReaderAutoTranslateConfig()
    @Published private(set) var defaultLane: ReaderLane = .recommended
    @Published private(set) var rememberPosition: Bool = true
    @Published private(set) var nativeTabOrder: [ReaderTab] = [.home, .search, .notifications, .bookmarks, .profile]
    @Published private(set) var showTabBarLabels: Bool = true
    @Published private(set) var autoHideHeaderOnScroll: Bool = true
    @Published private(set) var accountSwitchToken = UUID()
    @Published private(set) var clipboardDetectionEnabled: Bool = false
    @Published var activeShieldRequest: ExternalBrowserRequest?
    private var wasOffline = false
    private let proxySessionBox: ReaderProxySessionBox
    private let bootstrapCache: ReaderXWebBootstrapCache?
    private let sessionProvider: ReaderXWebAppSessionProvider
    private let transactions: ReaderXWebTransactionIDProvider
    private let diagnosticsReporter: ReaderAppDiagnosticsReporter
    private let networkMonitor = NWPathMonitor()
    private let networkQueue = DispatchQueue(label: "org.nx.reader.diagnosticsNetwork")
    private var cancellables = Set<AnyCancellable>()
    private var syncingAppearance = false
    private var lastReaderScheme: String?
    private var lastReaderAccent: String?
    private var lastAccountID: UUID
    private var lastSessionGeneration: UUID

    init(settings: AppSettingsStore? = nil) {
        let settings = settings ?? AppSettingsStore.shared
        self.settings = settings
        self.lastAccountID = settings.activeAccountID
        self.lastSessionGeneration = settings.accountSessionGeneration
        self.translator = ReaderAppTranslator(settings: settings)
        self.mediaSaver = ReaderAppMediaSaver(settings: settings)
        let diagnosticsReporter = ReaderAppDiagnosticsReporter()
        self.diagnosticsReporter = diagnosticsReporter
        let bootstrapCache = ReaderXWebBootstrapCache.openDefault()
        self.bootstrapCache = bootstrapCache

        let proxySessionBox = ReaderProxySessionBox(proxy: settings.proxy, password: settings.proxyPassword)
        self.proxySessionBox = proxySessionBox
        ImageMemoryCache.shared.setSessionProvider { [proxySessionBox] in
            proxySessionBox.current()
        }
        let transport = ReaderXWebURLSessionTransport(sessionProvider: {
            proxySessionBox.current()
        })
        var uaBuilder = XWebUserAgent(
            systemVersion: UIDevice.current.systemVersion,
            isPad: UIDevice.current.userInterfaceIdiom == .pad
        )
        let sharedUserAgent = uaBuilder.value(for: URL(string: "https://x.com/home") ?? URL(fileURLWithPath: "/"))
        let sessions = ReaderXWebAppSessionProvider(settings: settings)
        self.sessionProvider = sessions
        let transactions = ReaderXWebTransactionIDProvider(
            sessions: sessions,
            transport: transport,
            userAgent: sharedUserAgent,
            storage: bootstrapCache,
            diagnostics: diagnosticsReporter
        )
        self.transactions = transactions
        self.source = ReaderXWebSource(
            sessions: sessions,
            transport: transport,
            userAgent: sharedUserAgent,
            transactionID: { method, path in
                await transactions.transactionID(method: method, path: path)
            },
            storage: bootstrapCache,
            onTransactionSnapshot: { snapshot in
                await transactions.seed(snapshot)
            },
            onInvalidateTransaction: {
                await transactions.invalidate()
            },
            diagnostics: diagnosticsReporter
        )

        syncAppearanceFromSettings(settings.enhancements)
        syncVideoQuality(settings.enhancements)
        syncPlaybackOptions(settings.reader, enhancements: settings.enhancements)
        syncContentFilter(blockRules: settings.blockRules, reader: settings.reader)
        syncAutoTranslateConfig(translation: settings.translation, reader: settings.reader)
        syncNavigationAndReadingPreferences(enhancements: settings.enhancements, reader: settings.reader)
        clipboardDetectionEnabled = settings.enhancements.enableClipboardDetection
        observeSettings()
        startNetworkObservation()
    }

    func makePlayerItemFactory() -> ReaderPlayerItemFactory {
        let settings = self.settings
        return { @MainActor url in
            if let prewarmed = VideoPrewarmManager.shared.takePrewarmed(
                for: url,
                referer: "https://x.com/",
                userAgent: nil,
                mediaCredentials: nil
            ) {
                let loader = prewarmed.resourceLoader
                let hlsLoader = prewarmed.hlsRewriteLoader
                return ReaderPlayerItemHandle(item: prewarmed.item, player: prewarmed.player) {
                    loader?.cancelAll()
                    hlsLoader?.cancelAll()
                }
            }
            let prepared = VideoPrewarmManager.shared.buildPlayerItem(
                url: url,
                referer: "https://x.com/",
                userAgent: nil,
                cookieHeader: nil,
                mediaCredentials: nil,
                settings: settings,
                forPrewarm: false
            )
            let loader = prepared.resourceLoader
            let hlsLoader = prepared.hlsRewriteLoader
            return ReaderPlayerItemHandle(item: prepared.item) {
                loader?.cancelAll()
                hlsLoader?.cancelAll()
            }
        }
    }

    func makeSuperResolutionFactory() -> @MainActor () -> any ReaderSuperResolutionHost {
        let settings = self.settings
        return { @MainActor in
            ReaderAppSuperResolutionHost(settings: settings)
        }
    }

    func prewarmVideo(_ url: URL) {
        VideoPrewarmManager.shared.prewarm(
            url: url,
            referer: "https://x.com/",
            userAgent: nil,
            cookieHeader: nil,
            mediaCredentials: nil,
            settings: settings,
            source: .viewport
        )
    }

    func lookupSharedVideoResume(url: URL, media: ReaderPost.Media?) -> Double? {
        guard settings.reader.resumeVideo else { return nil }
        let targetClipID = NXClip.identity(stream: url.absoluteString, hint: media?.mediaID ?? "")
        for item in settings.history {
            if let clip = item.clips?.first(where: { $0.id == targetClipID || $0.stream == url.absoluteString }),
               clip.resume > 0 {
                return clip.resume
            }
        }
        return nil
    }

    func syncSharedVideoProgress(url: URL, media: ReaderPost.Media?, seconds: Double, duration: Double, ended: Bool) {
        guard settings.enhancements.recordBrowsingHistory, settings.reader.resumeVideo else { return }
        let targetClipID = NXClip.identity(stream: url.absoluteString, hint: media?.mediaID ?? "")
        for item in settings.history {
            if let clip = item.clips?.first(where: { $0.id == targetClipID || $0.stream == url.absoluteString }) {
                let mark = NXPlaybackMark(
                    owner: settings.activeAccountID,
                    session: settings.accountSessionGeneration,
                    itemID: item.id,
                    clipID: clip.id,
                    source: item.url
                )
                settings.storeProgress(mark, seconds: seconds, length: duration, ended: ended)
                return
            }
        }
    }

    deinit {
        networkMonitor.cancel()
    }

    func openExternalURL(_ url: URL) {
        ExternalLinkRouter.open(
            url,
            title: url.host ?? "网页",
            useShieldBrowser: settings.enhancements.openExternalLinksInShieldBrowser,
            presentShield: { [weak self] request in
                self?.activeShieldRequest = request
            }
        )
    }

    private struct PostHistoryPayload {
        let url: URL
        let title: String
        let subtitle: String
        let isVideoKind: Bool
        let meta: HistoryCardMeta
        let attachedPhotos: [String]
    }

    private static func postHistoryPayload(
        from post: ReaderPost,
        sharedBy: String? = nil
    ) -> PostHistoryPayload? {
        guard let url = post.statusPermalink ?? post.permalink else { return nil }
        let thumbs = post.media.compactMap { media -> String? in
            guard let secure = ReaderPost.Media.secureURL(media.artwork) else { return nil }
            return secure.absoluteString
        }
        var photos: [String] = []
        for media in post.media where media.movieURL == nil && !media.isAnimatedGIF {
            if let secure = ReaderPost.Media.secureURL(media.artwork) {
                let raw = ReaderPost.Media.originalImageURL(from: secure).absoluteString
                if !photos.contains(raw) {
                    photos.append(raw)
                }
            }
        }
        let videoMedia = post.media.first(where: { $0.movieURL != nil })
        var selection: NXClip? = nil
        var streamURL = ""
        if let media = videoMedia, let stream = media.movieURL,
           !NXClip.safeURL(stream.absoluteString).isEmpty {
            streamURL = stream.absoluteString
            let mp4 = media.variants.first(where: { !$0.adaptive })?.url.absoluteString ?? ""
            let options = media.variants.map { item in
                VideoQualityOption(
                    label: item.adaptive ? "HLS 自动" : (item.shortEdge.map { "\($0)p" } ?? item.label),
                    url: item.url,
                    bitrate: item.bitrate ?? 0,
                    isHLS: item.adaptive
                )
            }
            let poster = ReaderPost.Media.secureURL(media.artwork)?.absoluteString ?? ""
            let clipID = NXClip.identity(stream: streamURL, hint: media.mediaID ?? "")
            selection = NXClip(
                id: clipID,
                stream: streamURL,
                download: NXClip.safeURL(mp4),
                poster: NXClip.safeURL(poster),
                duration: Double(media.duration ?? 0),
                qualityOptions: options.isEmpty ? nil : options
            )
        }
        let meta = HistoryCardMeta(
            authorName: post.author.name,
            authorHandle: post.author.handle,
            authorAvatarURL: post.author.avatarURL?.absoluteString ?? "",
            mediaThumbURLs: thumbs,
            isVideo: videoMedia != nil && videoMedia?.isAnimatedGIF != true,
            isGif: videoMedia?.isAnimatedGIF == true,
            videoDurationSeconds: videoMedia?.duration ?? 0,
            videoStreamURL: streamURL,
            retweetBy: sharedBy?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            selection: selection
        )
        let title = post.author.name.isEmpty ? "@\(post.author.handle)" : post.author.name
        let subtitle = String(post.readingText.prefix(240))
        return PostHistoryPayload(
            url: url,
            title: title,
            subtitle: subtitle,
            isVideoKind: videoMedia != nil,
            meta: meta,
            attachedPhotos: photos
        )
    }

    static func historyItems(
        from entries: [ReaderHomeSnapshotEntry],
        at now: Date = Date()
    ) -> [HistoryItem] {
        var items: [HistoryItem] = []
        var seen = Set<String>()
        for entry in entries {
            guard let payload = postHistoryPayload(from: entry.post, sharedBy: entry.sharedBy) else { continue }
            let urlString = payload.url.absoluteString
            guard seen.insert(NXRecordPolicy.key(urlString)).inserted else { continue }
            let meta = payload.meta
            let clips = meta.selection.map { [$0] }
            var item = HistoryItem(
                url: urlString,
                title: payload.title,
                subtitle: payload.subtitle,
                kind: payload.isVideoKind ? .video : .tweet,
                visitedAt: now,
                authorName: meta.authorName,
                authorHandle: meta.authorHandle,
                authorAvatarURL: meta.authorAvatarURL,
                mediaThumbURLs: meta.mediaThumbURLs,
                isVideo: meta.isVideo,
                isGif: meta.isGif,
                videoDurationSeconds: meta.videoDurationSeconds,
                videoStreamURL: meta.videoStreamURL,
                retweetBy: meta.retweetBy
            )
            item.clips = clips
            item.attachedPhotos = payload.attachedPhotos.isEmpty ? nil : payload.attachedPhotos
            items.append(item)
            if items.count >= 15 { break }
        }
        return items
    }

    func recordPostVisit(_ post: ReaderPost) {
        guard settings.enhancements.recordBrowsingHistory,
              let payload = Self.postHistoryPayload(from: post) else { return }
        settings.recordVisit(
            url: payload.url,
            title: payload.title,
            subtitle: payload.subtitle,
            kind: payload.isVideoKind ? .video : .tweet,
            meta: payload.meta
        )
    }

    @discardableResult
    func archiveHomeSnapshot(_ capture: ReaderHomeSnapshotCapture) -> Bool {
        guard settings.enhancements.recordHomeSnapshots else { return false }
        let items = Self.historyItems(from: capture.entries, at: capture.capturedAt)
        guard !items.isEmpty else { return false }
        return settings.saveHomeSnapshot(
            items,
            at: capture.capturedAt,
            accountID: settings.activeAccountID,
            lane: capture.laneKey
        )
    }

    func isWatchLater(_ postID: String) -> Bool {
        let target = "https://x.com/i/status/" + postID
        return settings.shelf.later.contains(where: { $0.address == target })
    }

    func toggleWatchLater(_ post: ReaderPost) -> Bool {
        guard let url = post.permalink else { return false }
        let titleSource = post.readingText.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = titleSource.isEmpty ? "@\(post.author.handle)" : titleSource
        let existed = isWatchLater(post.id)
        settings.toggleLater(url.absoluteString, title: title)
        return !existed
    }

    func authorNote(for handle: String) -> String {
        settings.shelf.notes[handle.lowercased()] ?? ""
    }

    func saveAuthorNote(_ text: String, for handle: String) {
        settings.setNote(handle, text: text)
    }

    func librarySheet(onOpenURL: @escaping @MainActor (URL) -> Void) -> AnyView {
        AnyView(
            NXLibraryView(settings: settings, onOpenURL: onOpenURL, readerMode: true)
        )
    }

    func historySheet(onOpenURL: @escaping @MainActor (URL) -> Void) -> AnyView {
        AnyView(
            HistoryView(settings: settings, showDismissButton: true) { item in
                guard let url = URL(string: item.url), ExternalLinkRouter.isWebURL(url) else { return }
                onOpenURL(url)
            }
        )
    }

    func snapshotsSheet(
        currentEntries: [ReaderHomeSnapshotEntry],
        onOpenURL: @escaping @MainActor (URL) -> Void
    ) -> AnyView {
        let currentFeed = Self.historyItems(from: currentEntries)
        return AnyView(
            RefreshSnapshotSheetView(
                settings: settings,
                accentColor: settings.enhancements.themeAccent.color,
                currentFeedItems: currentFeed,
                onSelectItem: { [weak self] item in
                    guard let url = URL(string: item.url), ExternalLinkRouter.isWebURL(url) else { return }
                    if let self, NXSavedLink.clean(item.url, postOnly: true) != nil {
                        self.settings.recordVisit(url: url, title: "", snapshot: item)
                    }
                    onOpenURL(url)
                }
            )
        )
    }

    func transfersSheet() -> @MainActor () -> AnyView {
        { [weak self] in
            guard let self else { return AnyView(EmptyView()) }
            return AnyView(ReaderTransfersSheetHost(settings: self.settings))
        }
    }

    func reconcileTransfers(active: Bool) async {
        await TransferManager.shared.reconcileBackgroundTransfers(
            settings: settings,
            resumeCompletedDownloads: active
        )
    }

    func scheduleBackgroundMaintenance() {
        NXAppDelegate.scheduleTransferRefreshIfNeeded()
        NXDiagnostics.shared.flushPersistedEvents()
    }

    func cancelActiveTransfer() {
        TransferManager.shared.cancelAllActive(for: settings.activeAccountID)
    }

    func signInSheet(onComplete: @escaping @MainActor () -> Void) -> AnyView {
        let dataStore = settings.activeWebsiteDataStore()
        return AnyView(
            ReaderXLoginHost(
                dataStore: dataStore,
                verifySession: { [weak self] in
                    guard let self else { return false }
                    _ = await self.sessionProvider.snapshotFromWebKitNow()
                    await self.source.resetSession()
                    guard (try? await self.source.viewerID()) != nil else { return false }
                    return await self.source.verifyLiveSession()
                },
                prepareAuthenticated: { [weak self] in
                    guard let self else { return }
                    _ = await self.sessionProvider.snapshotFromWebKitNow()
                    await self.source.resetSession()
                },
                onAuthenticated: { [weak self] in
                    guard let self else { return }
                    self.diagnosticsReporter.record(
                        operation: .auth,
                        elapsedMs: 0,
                        outcome: .succeeded(cacheHit: false)
                    )
                    onComplete()
                }
            )
        )
    }

    private static func viewerIDDefaultsKey(for accountID: UUID) -> String {
        "nx.reader.lastViewerID.\(accountID.uuidString)"
    }

    var cachedViewerID: String? {
        let value = UserDefaults.standard.string(forKey: Self.viewerIDDefaultsKey(for: settings.activeAccountID))
        return value.flatMap { ReaderMutation.validID($0) ? $0 : nil }
    }

    func rememberViewerID(_ viewerID: String) {
        guard ReaderMutation.validID(viewerID) else { return }
        UserDefaults.standard.set(viewerID, forKey: Self.viewerIDDefaultsKey(for: settings.activeAccountID))
    }

    func signOutCurrentAccount() async {
        let viewerToWipe = (try? await source.viewerID()) ?? cachedViewerID
        if let viewer = viewerToWipe {
            try? ReaderDatabase.open().wipeAccount(viewer)
        }
        UserDefaults.standard.removeObject(forKey: Self.viewerIDDefaultsKey(for: settings.activeAccountID))
        let cookieStore = settings.activeWebsiteDataStore().httpCookieStore
        let cookies = await withCheckedContinuation { continuation in
            cookieStore.getAllCookies { items in
                continuation.resume(returning: items)
            }
        }
        let xCookies = cookies.filter { cookie in
            let host = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return host == "x.com" || host.hasSuffix(".x.com")
                || host == "twitter.com" || host.hasSuffix(".twitter.com")
        }
        for cookie in xCookies {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                cookieStore.delete(cookie) {
                    continuation.resume()
                }
            }
        }
        await sessionProvider.clearVault(for: settings.activeAccountID)
        await source.resetSession()
        await transactions.invalidate()
        AITranslationService.clearCachedTranslations()
        accountSwitchToken = UUID()
    }

    var accountSummaries: [ReaderAccountSummary] {
        let visibleAccounts = AppSettingsStore.supportsMultiAccountContainers
            ? settings.accounts
            : [settings.activeAccount]
        return visibleAccounts.map { account in
            ReaderAccountSummary(
                id: account.id.uuidString,
                name: account.name,
                isActive: account.id == settings.activeAccountID
            )
        }
    }

    func switchAccount(idString: String) {
        guard let uuid = UUID(uuidString: idString), uuid != settings.activeAccountID else { return }
        settings.switchAccount(to: uuid)
    }

    func settingsSheet() -> ReaderSettingsSheetBuilder {
        { [weak self] callbacks in
            guard let self else { return AnyView(EmptyView()) }
            return AnyView(
                SettingsView(
                    settings: self.settings,
                    onReloadWebView: { [weak self] in
                        guard let self else { return }
                        self.proxySessionBox.update(proxy: self.settings.proxy, password: self.settings.proxyPassword)
                        Task {
                            await self.source.resetSession()
                            await self.transactions.invalidate()
                        }
                    },
                    onClearWebCache: { [weak self] completion in
                        self?.clearCaches(completion: completion)
                    },
                    onSelectHistoryItem: { item in
                        guard let url = URL(string: item.url), ExternalLinkRouter.isWebURL(url) else { return }
                        callbacks.onOpenURL(url)
                    },
                    onOpenHomeSnapshots: callbacks.onOpenHomeSnapshots,
                    readerMode: true,
                    onEnterWebMode: callbacks.onEnterWebMode
                )
            )
        }
    }

    private func startNetworkObservation() {
        networkMonitor.pathUpdateHandler = { [weak self] path in
            let isOffline = path.status != .satisfied
            let policy = VideoNetworkPolicy(
                constrained: path.isConstrained,
                expensive: path.isExpensive,
                offline: isOffline
            )
            Task { @MainActor in
                NXDiagnostics.shared.network = policy
                guard let self else { return }
                let restored = self.wasOffline && !isOffline
                self.wasOffline = isOffline
                if restored {
                    NotificationCenter.default.post(name: .nxNetworkRestored, object: nil)
                }
            }
        }
        networkMonitor.start(queue: networkQueue)
    }

    private func clearCaches(completion: @escaping (Bool) -> Void) {
        let dataStore = settings.activeWebsiteDataStore()
        let cacheTypes: Set<String> = [
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeFetchCache,
            WKWebsiteDataTypeOfflineWebApplicationCache,
            WKWebsiteDataTypeServiceWorkerRegistrations
        ]
        dataStore.removeData(ofTypes: cacheTypes, modifiedSince: .distantPast) { [weak self] in
            Task { @MainActor in
                ImageMemoryCache.shared.clearMemory()
                ImageMemoryCache.shared.clearDiskCache()
                AITranslationService.clearCachedTranslations()
                await self?.source.clearBootstrapCache()
                completion(true)
            }
        }
    }

    private func observeSettings() {
        settings.$enhancements
            .dropFirst()
            .sink { [weak self] next in
                guard let self else { return }
                self.syncAppearanceFromSettings(next)
                self.syncVideoQuality(next)
                self.syncPlaybackOptions(self.settings.reader, enhancements: next)
                self.syncAutoTranslateConfig(translation: self.settings.translation, reader: self.settings.reader)
                self.syncNavigationAndReadingPreferences(enhancements: next, reader: self.settings.reader)
                if self.clipboardDetectionEnabled != next.enableClipboardDetection {
                    self.clipboardDetectionEnabled = next.enableClipboardDetection
                }
            }
            .store(in: &cancellables)

        settings.$activeAccountID
            .dropFirst()
            .sink { [weak self] activeID in
                guard let self else { return }
                let sessionGen = self.settings.accountSessionGeneration
                guard activeID != self.lastAccountID || sessionGen != self.lastSessionGeneration else { return }
                self.lastAccountID = activeID
                self.lastSessionGeneration = sessionGen
                AITranslationService.clearCachedTranslations()
                Task {
                    await self.sessionProvider.invalidateMemoryCache()
                    await self.source.resetSession()
                    await self.transactions.invalidate()
                    await MainActor.run {
                        self.accountSwitchToken = UUID()
                    }
                }
            }
            .store(in: &cancellables)

        settings.objectWillChange
            .sink { [weak self] _ in
                guard let self else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.proxySessionBox.update(proxy: self.settings.proxy, password: self.settings.proxyPassword)
                }
            }
            .store(in: &cancellables)

        Publishers.CombineLatest3(settings.$blockRules, settings.$reader, settings.$translation)
            .dropFirst()
            .sink { [weak self] blockRules, reader, translation in
                guard let self else { return }
                self.syncContentFilter(blockRules: blockRules, reader: reader)
                self.syncPlaybackOptions(reader, enhancements: self.settings.enhancements)
                self.syncAutoTranslateConfig(translation: translation, reader: reader)
                self.syncNavigationAndReadingPreferences(enhancements: self.settings.enhancements, reader: reader)
            }
            .store(in: &cancellables)

        Publishers.CombineLatest3(TransferManager.shared.$records, settings.$activeAccountID, settings.$enhancements)
            .sink { [weak self] records, activeAccountID, enhancements in
                self?.syncActiveTransfer(
                    records: records,
                    activeAccountID: activeAccountID,
                    enhancements: enhancements
                )
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncAppearanceToSettings()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: BackgroundTransferManager.recoveryDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let active = UIApplication.shared.applicationState == .active
                Task { await self.reconcileTransfers(active: active) }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
            .receive(on: DispatchQueue.main)
            .sink { _ in
                AITranslationService.clearCachedTranslations()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                Task {
                    await self.sessionProvider.markWebKitSyncStale()
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .nxWebFallbackDismissed)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                Task {
                    _ = await self.sessionProvider.snapshotFromWebKitNow()
                    await self.source.resetSession()
                    await self.transactions.invalidate()
                }
            }
            .store(in: &cancellables)
    }

    private func syncActiveTransfer(
        records: [TransferRecord],
        activeAccountID: UUID,
        enhancements: BrowsingEnhancements
    ) {
        let activeRecords = records.filter { $0.ownerID == activeAccountID && $0.status.isActive }
        guard let active = activeRecords.first(where: { $0.waiting == nil }) ?? activeRecords.first else {
            if transferBanner.activeTransfer != nil { transferBanner.activeTransfer = nil }
            return
        }
        let count = activeRecords.count
        let next = ReaderActiveTransferBanner(
            stageLabel: active.stageLabel,
            progress: active.progress,
            bytesSummary: active.formattedBytesProgress,
            itemSummary: count > 1 ? "共 \(count) 项进行中" : nil,
            isForegroundFallback: enhancements.preferForegroundTransfer || BackgroundTransferManager.shared.isUsingForegroundFallback
        )
        if transferBanner.activeTransfer != next {
            transferBanner.activeTransfer = next
        }
    }

    func updateFeedKind(_ kind: ReaderContentFilter.FeedKind) {
        guard let mapped = NXFeed(rawValue: kind.rawValue), settings.reader.feed != mapped else { return }
        settings.reader.feed = mapped
    }

    func consumeAutoTranslateQuota() -> Bool {
        settings.allowAutomaticTranslation()
    }

    func updateSuperResolutionMode(_ mode: ReaderSuperResolutionMode) {
        let mapped: VideoSuperResolutionMode
        switch mode {
        case .off: mapped = .off
        case .realistic: mapped = .realistic
        case .anime: mapped = .anime
        }
        if settings.enhancements.videoSuperResolution != mapped {
            settings.enhancements.videoSuperResolution = mapped
        }
    }

    func updatePlaybackRate(_ rate: Float) {
        if settings.enhancements.lastPlaybackRate != rate {
            settings.enhancements.lastPlaybackRate = rate
        }
    }

    func updateRepeatVideo(_ repeatVideo: Bool) {
        if settings.reader.repeatVideo != repeatVideo {
            settings.reader.repeatVideo = repeatVideo
        }
    }

    private static func mapNativeTabs(from routes: [XTabRoute]) -> [ReaderTab] {
        let nativeRoutes = XTabRoute.nativeTabs(from: routes)
        var result: [ReaderTab] = []
        for route in nativeRoutes {
            let mapped: ReaderTab?
            switch route {
            case .home: mapped = .home
            case .explore: mapped = .search
            case .notifications: mapped = .notifications
            case .bookmarks: mapped = .bookmarks
            case .profile: mapped = .profile
            default: mapped = nil
            }
            if let mapped, !result.contains(mapped) {
                result.append(mapped)
            }
        }
        if !result.contains(.home) {
            result.insert(.home, at: 0)
        }
        return result.isEmpty ? [.home, .search, .notifications, .bookmarks, .profile] : result
    }

    private func syncNavigationAndReadingPreferences(enhancements: BrowsingEnhancements, reader: NXReader) {
        let lane: ReaderLane = enhancements.preferFollowingTab ? .following : .recommended
        if defaultLane != lane { defaultLane = lane }
        if rememberPosition != reader.rememberPosition { rememberPosition = reader.rememberPosition }
        let tabs = Self.mapNativeTabs(from: enhancements.customTabBarItems)
        if nativeTabOrder != tabs { nativeTabOrder = tabs }
        if showTabBarLabels != enhancements.showTabBarLabels { showTabBarLabels = enhancements.showTabBarLabels }
        if autoHideHeaderOnScroll != enhancements.autoHideBottomBar { autoHideHeaderOnScroll = enhancements.autoHideBottomBar }
    }

    private func syncContentFilter(blockRules: [BlockRule], reader: NXReader) {
        let rules = blockRules
            .filter(\.isEnabled)
            .map { rule in
                ReaderContentFilter.Rule(
                    pattern: rule.pattern,
                    isRegex: rule.isRegex,
                    mode: rule.mode == .hide ? .hide : .collapse
                )
            }
        let feedKind = ReaderContentFilter.FeedKind(rawValue: reader.feed.rawValue) ?? .all
        let mutedHandles = ReaderContentFilter.parseMutedHandles(reader.mutedHandles)
        let next = ReaderContentFilter(
            rules: rules,
            feedKind: feedKind,
            mutedHandles: mutedHandles,
            mutedUntil: reader.mutedUntil,
            bodyOnly: reader.bodyOnly,
            language: reader.language
        )
        if contentFilter != next {
            contentFilter = next
        }
    }

    private func syncPlaybackOptions(_ reader: NXReader, enhancements: BrowsingEnhancements) {
        let srMode: ReaderSuperResolutionMode
        switch enhancements.videoSuperResolution {
        case .off: srMode = .off
        case .realistic: srMode = .realistic
        case .anime: srMode = .anime
        }
        let savedRate = enhancements.lastPlaybackRate
        let validRate = NXMediaFormatting.standardSpeeds.contains(savedRate) ? savedRate : 1.0
        let next = ReaderPlaybackOptions(
            resumeVideo: reader.resumeVideo && enhancements.resumeTimelineVideoProgress,
            seekStep: reader.seekStep,
            scrub: reader.scrub,
            repeatVideo: reader.repeatVideo,
            autoPlayInline: true,
            autoHideControls: enhancements.autoHidePlayerControls,
            defaultRate: validRate,
            superResolutionMode: srMode
        )
        if playbackOptions != next {
            playbackOptions = next
        }
    }

    private func syncAutoTranslateConfig(translation: TranslationConfig, reader: NXReader) {
        let next = ReaderAutoTranslateConfig(
            enabled: reader.automatic && settings.enhancements.inlineTranslation && settings.translationReady,
            targetLanguage: translation.targetLanguage,
            sourceLanguageFilter: reader.autoLanguage,
            dailyQuota: reader.dailyLimit
        )
        if autoTranslateConfig != next {
            autoTranslateConfig = next
        }
    }

    private func syncVideoQuality(_ enhancements: BrowsingEnhancements) {
        let next: ReaderVideoQuality
        switch enhancements.videoQuality {
        case .high: next = .hlsUncapped
        case .autoFast: next = .hlsBalanced
        case .dataSaver: next = .hlsDataSaver
        case .mp4Direct: next = .mp4Direct
        }
        if videoQuality != next {
            videoQuality = next
        }
    }

    private func syncAppearanceFromSettings(_ enhancements: BrowsingEnhancements) {
        guard !syncingAppearance else { return }
        syncingAppearance = true
        defer { syncingAppearance = false }
        let defaults = UserDefaults.standard
        let schemeRaw = enhancements.colorSchemePreference.rawValue
        lastReaderScheme = schemeRaw
        if defaults.string(forKey: Self.schemeKey) != schemeRaw {
            defaults.set(schemeRaw, forKey: Self.schemeKey)
        }
        // Reconcile native surface with requested color scheme so Settings theme changes take effect cleanly.
        let currentSurface = defaults.string(forKey: Self.surfaceKey).flatMap(NXSurfaceTheme.init(rawValue:)) ?? .auto
        let reconciledSurface: NXSurfaceTheme
        switch enhancements.colorSchemePreference {
        case .system:
            reconciledSurface = .auto
        case .light:
            reconciledSurface = (currentSurface == .light || currentSurface == .paper) ? currentSurface : .light
        case .dark:
            reconciledSurface = (currentSurface == .dim || currentSurface == .oled) ? currentSurface : .oled
        }
        if defaults.string(forKey: Self.surfaceKey) != reconciledSurface.rawValue {
            defaults.set(reconciledSurface.rawValue, forKey: Self.surfaceKey)
        }
        let accentRaw = enhancements.themeAccent.rawValue
        lastReaderAccent = accentRaw
        if defaults.string(forKey: Self.accentKey) != accentRaw {
            defaults.set(accentRaw, forKey: Self.accentKey)
        }
    }

    private func syncAppearanceToSettings() {
        guard !syncingAppearance else { return }
        let defaults = UserDefaults.standard
        let currentScheme = defaults.string(forKey: Self.schemeKey)
        let currentAccent = defaults.string(forKey: Self.accentKey)
        guard currentScheme != lastReaderScheme || currentAccent != lastReaderAccent else { return }
        syncingAppearance = true
        defer { syncingAppearance = false }
        if let raw = currentScheme, raw != lastReaderScheme,
           let value = AppColorSchemePreference(rawValue: raw) {
            lastReaderScheme = raw
            if settings.enhancements.colorSchemePreference != value {
                settings.enhancements.colorSchemePreference = value
            }
        }
        if let raw = currentAccent, raw != lastReaderAccent,
           let value = AppThemeAccent(rawValue: raw) {
            lastReaderAccent = raw
            if settings.enhancements.themeAccent != value {
                settings.enhancements.themeAccent = value
            }
        }
    }
}
