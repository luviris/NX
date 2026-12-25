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
            NXDiagnostics.shared.flushPersistedEvents()
            Self.scheduleTransferRefreshIfNeeded()
        }
    }
}

private struct TemporaryWebFallbackSession: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let reason: String?
}

@main
struct NXApp: App {
    @UIApplicationDelegateAdaptor(NXAppDelegate.self) private var appDelegate
    @State private var temporaryWebFallback: TemporaryWebFallbackSession?

    #if DEBUG
    private let useOfflineSamples: Bool = CommandLine.arguments.contains("--reader-samples")
    #endif

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if useOfflineSamples {
                    ReaderPreview(openWebFallback: { url, reason in
                        temporaryWebFallback = TemporaryWebFallbackSession(url: url, reason: reason)
                    })
                } else {
                    LiveReaderPreview(openWebFallback: { url, reason in
                        temporaryWebFallback = TemporaryWebFallbackSession(url: url, reason: reason)
                    })
                    .environment(\.readerXPage, { url in AnyView(ReaderXConfirmationPage(url: url)) })
                }
                #else
                LiveReaderPreview(openWebFallback: { url, reason in
                    temporaryWebFallback = TemporaryWebFallbackSession(url: url, reason: reason)
                })
                .environment(\.readerXPage, { url in AnyView(ReaderXConfirmationPage(url: url)) })
                #endif
            }
            .fullScreenCover(item: $temporaryWebFallback, onDismiss: {
                NotificationCenter.default.post(name: .nxWebFallbackDismissed, object: nil)
            }) { session in
                TemporaryWebFallbackRoot(session: session) {
                    temporaryWebFallback = nil
                }
            }
            .onOpenURL { url in
                guard let target = NXDeepLink.resolve(url) else { return }
                if temporaryWebFallback != nil {
                    if AppSettingsStore.shared.hasWebDraft {
                        NotificationCenter.default.post(name: .nxOpenPost, object: target)
                        return
                    }
                    temporaryWebFallback = nil
                }
                ReaderPendingDeepLink.shared.enqueue(target)
                NotificationCenter.default.post(name: .nxRouteURL, object: target)
            }
        }
    }
}

private struct TemporaryWebFallbackRoot: View {
    let session: TemporaryWebFallbackSession
    let onReturnToNative: () -> Void
    @ObservedObject private var settings = AppSettingsStore.shared
    @Environment(\.scenePhase) private var scenePhase

    @MainActor
    private func reconcileTransfers() async {
        await TransferManager.shared.reconcileBackgroundTransfers(
            settings: settings, resumeCompletedDownloads: scenePhase == .active
        )
    }

    var body: some View {
        ContentView(
            settings: settings,
            initialURL: session.url,
            fallbackReason: session.reason,
            onReturnToNative: onReturnToNative
        )
        .tint(settings.enhancements.themeAccent.color)
        .preferredColorScheme(settings.enhancements.colorSchemePreference.colorScheme)
        .task { await reconcileTransfers() }
        .nxOnChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await reconcileTransfers() }
            } else if phase == .background {
                settings.flushPendingHistorySave()
                NXDiagnostics.shared.flushPersistedEvents()
                NXAppDelegate.scheduleTransferRefreshIfNeeded()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: BackgroundTransferManager.recoveryDidChange)) { _ in
            Task { await reconcileTransfers() }
        }
    }
}
