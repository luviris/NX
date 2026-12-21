import SwiftUI
import Combine
import UIKit
import BackgroundTasks

enum NXDeepLink {
    static func allowedSchemes(from urlTypes: [[String: Any]]?) -> Set<String> {
        var schemes: Set<String> = []
        if let urlTypes {
            for entry in urlTypes {
                if let list = entry["CFBundleURLSchemes"] as? [String] {
                    for item in list {
                        let normalized = item.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        if !normalized.isEmpty { schemes.insert(normalized) }
                    }
                }
            }
        }
        return schemes.isEmpty ? ["nx"] : schemes
    }

    private static var allowedSchemes: Set<String> {
        allowedSchemes(from: Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])
    }

    static func resolve(_ url: URL, allowedSchemes: Set<String>? = nil) -> URL? {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "http" || scheme == "https" {
            return ExternalLinkRouter.isWebURL(url) ? url : nil
        }
        let validSchemes = allowedSchemes ?? self.allowedSchemes
        guard validSchemes.contains(scheme) else { return nil }
        let host = url.host?.lowercased() ?? ""
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        switch host {
        case "open":
            guard let raw = comps?.queryItems?.first(where: { $0.name == "url" })?.value,
                  let target = URL(string: raw), ExternalLinkRouter.isWebURL(target) else { return nil }
            return target
        case "post", "status":
            let id = url.pathComponents.dropFirst().first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !id.isEmpty, id.allSatisfy(\.isNumber) else { return nil }
            return URL(string: "https://x.com/i/status/\(id)")
        case "user", "profile":
            let handle = url.pathComponents.dropFirst().first?
                .trimmingCharacters(in: CharacterSet(charactersIn: "@ \t\n")) ?? ""
            guard !handle.isEmpty else { return nil }
            return URL(string: "https://x.com/\(handle)")
        case "search":
            guard let query = comps?.queryItems?.first(where: { $0.name == "q" })?.value,
                  !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            var search = URLComponents(string: "https://x.com/search")
            search?.queryItems = [URLQueryItem(name: "q", value: query)]
            return search?.url
        default:
            return nil
        }
    }
}

final class NXAppDelegate: NSObject, UIApplicationDelegate {
    private static var didRegisterTransferRefreshTask = false

    static func transferRefreshTaskID(bundleID: String? = Bundle.main.bundleIdentifier) -> String {
        let trimmed = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let prefix = trimmed.isEmpty ? "org.nx.app" : trimmed
        return "\(prefix).transfer.refresh"
    }

    static var transferRefreshTaskID: String {
        if let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String],
           let match = permitted.first(where: { $0.hasSuffix(".transfer.refresh") }) {
            return match
        }
        return transferRefreshTaskID(bundleID: Bundle.main.bundleIdentifier)
    }

    @MainActor
    static func scheduleTransferRefreshIfNeeded() {
        TransferManager.shared.persistNow()
        guard didRegisterTransferRefreshTask, TransferManager.shared.hasActiveTransfers else { return }
        let req = BGProcessingTaskRequest(identifier: transferRefreshTaskID)
        req.requiresNetworkConnectivity = true
        req.requiresExternalPower = false
        try? BGTaskScheduler.shared.submit(req)
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        Self.didRegisterTransferRefreshTask = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.transferRefreshTaskID,
            using: nil
        ) { task in
            let work = Task { @MainActor in
                await TransferManager.shared.reconcileBackgroundTransfers(
                    settings: AppSettingsStore.shared, resumeCompletedDownloads: false
                )
                task.setTaskCompleted(success: !Task.isCancelled)
            }
            task.expirationHandler = { work.cancel() }
        }
        return true
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        BackgroundTransferManager.shared.handleBackgroundEvents(
            identifier: identifier,
            completionHandler: completionHandler
        )
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        Task { @MainActor in
            Self.scheduleTransferRefreshIfNeeded()
        }
    }
}

@main
struct NXApp: App {
    @UIApplicationDelegateAdaptor(NXAppDelegate.self) private var appDelegate
    @AppStorage("nx.nativeMode") private var nativePreview = true
    @AppStorage("nx.readerLive") private var readerLive = true

    #if DEBUG
    init() {
        if CommandLine.arguments.contains("--web-fallback") { nativePreview = false }
        if CommandLine.arguments.contains("--reader-preview") { nativePreview = true }
        if CommandLine.arguments.contains("--reader-live") { readerLive = true }
    }
    #endif

    var body: some Scene {
        WindowGroup {
            Group {
                if nativePreview {
                    if readerLive {
                        LiveReaderPreview { nativePreview = false }
                            .environment(\.readerXPage, { url in AnyView(ReaderXConfirmationPage(url: url)) })
                    } else {
                        #if DEBUG
                        ReaderPreview { nativePreview = false }
                        #else
                        LiveReaderPreview { nativePreview = false }
                            .environment(\.readerXPage, { url in AnyView(ReaderXConfirmationPage(url: url)) })
                        #endif
                    }
                } else {
                    WebRoot()
                }
            }
            .onOpenURL { url in
                guard nativePreview, let target = NXDeepLink.resolve(url) else { return }
                NotificationCenter.default.post(name: .nxRouteURL, object: target)
            }
        }
    }
}

@MainActor
private struct LiveReaderPreview: View {
    // Settings initialization writes defaults. Only run it once per mounted preview,
    // even when those writes cause the parent to rebuild this view.
    @StateObject private var model = ReaderXWebLiveModel()
    @Environment(\.scenePhase) private var scenePhase
    let exit: () -> Void

    var body: some View {
        ReaderPreview(
            exit: exit,
            source: model.source,
            translator: model.translator,
            mediaSaver: model.mediaSaver,
            cachedViewerID: model.cachedViewerID,
            onViewerIDResolved: { model.rememberViewerID($0) },
            playerItemFactory: model.makePlayerItemFactory(),
            superResolutionFactory: model.makeSuperResolutionFactory(),
            prewarmVideo: { model.prewarmVideo($0) },
            externalResumeLookup: { url, media in model.lookupSharedVideoResume(url: url, media: media) },
            onProgressSaved: { url, media, seconds, duration, ended in
                model.syncSharedVideoProgress(url: url, media: media, seconds: seconds, duration: duration, ended: ended)
            },
            videoQuality: model.videoQuality,
            playbackOptions: model.playbackOptions,
            contentFilter: model.contentFilter,
            autoTranslateConfig: model.autoTranslateConfig,
            activeTransfer: model.activeTransfer,
            accountSwitchToken: model.accountSwitchToken,
            accounts: model.accountSummaries,
            onSwitchAccount: { model.switchAccount(idString: $0) },
            onSignOut: { Task { await model.signOutCurrentAccount() } },
            openExternalURL: { model.openExternalURL($0) },
            onVisitPost: { model.recordPostVisit($0) },
            onHomeSnapshotCaptured: { model.archiveHomeSnapshot($0) },
            toggleWatchLater: { model.toggleWatchLater($0) },
            isWatchLater: { model.isWatchLater($0) },
            authorNote: { model.authorNote(for: $0) },
            saveAuthorNote: { handle, text in model.saveAuthorNote(text, for: handle) },
            settingsSheet: model.settingsSheet(exit: exit),
            librarySheet: { onOpenURL in model.librarySheet(onOpenURL: onOpenURL) },
            historySheet: { onOpenURL in model.historySheet(onOpenURL: onOpenURL) },
            snapshotsSheet: { entries, onOpenURL in
                model.snapshotsSheet(currentEntries: entries, onOpenURL: onOpenURL)
            },
            signInSheet: { onComplete in model.signInSheet(onComplete: onComplete) },
            transfersSheet: model.transfersSheet()
        )
        .environmentObject(model.settings)
        .environment(\.readerCancelActiveTransfer, { model.cancelActiveTransfer() })
        .environment(\.readerClipboardDetectionEnabled, model.clipboardDetectionEnabled)
        .sheet(item: $model.activeShieldRequest) { request in
            ExternalVideoBrowserView(request: request, settings: model.settings)
                .nxPresentationCornerRadius(24)
        }
        .task { await model.reconcileTransfers(active: scenePhase == .active) }
        .nxOnChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await model.reconcileTransfers(active: true) }
            } else if phase == .background {
                model.settings.flushPendingHistorySave()
                model.scheduleBackgroundMaintenance()
            }
        }
    }
}

private struct WebRoot: View {
    @ObservedObject private var settings = AppSettingsStore.shared
    @Environment(\.scenePhase) private var scenePhase

    @MainActor
    private func reconcileTransfers() async {
        await TransferManager.shared.reconcileBackgroundTransfers(
            settings: settings, resumeCompletedDownloads: scenePhase == .active
        )
    }

    var body: some View {
        ContentView(settings: settings)
            .tint(settings.enhancements.themeAccent.color)
            .preferredColorScheme(settings.enhancements.colorSchemePreference.colorScheme)
            .task { await reconcileTransfers() }
            .nxOnChange(of: scenePhase) { _, phase in
                if phase == .active {
                    Task { await reconcileTransfers() }
                } else if phase == .background {
                    settings.flushPendingHistorySave()
                    NXAppDelegate.scheduleTransferRefreshIfNeeded()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: BackgroundTransferManager.recoveryDidChange)) { _ in
                Task { await reconcileTransfers() }
            }
    }
}
