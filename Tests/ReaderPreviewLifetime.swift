// The simulator harness appends the actual SwiftUI preview wrapper from NXApp.swift.
// No production settings, data source, web view or account is linked into this test.
import SwiftUI

@MainActor
final class ReaderXWebLiveModel: ObservableObject {
    final class Settings: ObservableObject {
        func flushPendingHistorySave() {}
    }
    struct ShieldRequest: Identifiable { let id = UUID() }
    let settings = Settings()
    static var creations = 0
    let source: Int
    let translator = 0
    let mediaSaver = 0
    let cachedViewerID: String? = nil
    let videoQuality = 0
    let playbackOptions = 0
    let contentFilter = 0
    let autoTranslateConfig = 0
    let transferBanner = 0
    let defaultLane = 0
    let rememberPosition = true
    let nativeTabOrder: [Int] = []
    let showTabBarLabels = true
    let autoHideHeaderOnScroll = true
    let accountSwitchToken = UUID()
    let clipboardDetectionEnabled = false
    let accountSummaries: [Int] = []
    @Published var activeShieldRequest: ShieldRequest? = nil

    init() {
        Self.creations += 1
        source = Self.creations
        // Match a settings store re-saving an unrelated default during init.
        // Bound the feedback even if eager construction regresses.
        if source <= 50 { UserDefaults.standard.set("default", forKey: "fixture.settings") }
    }

    func openExternalURL(_ url: URL) {}
    func rememberViewerID(_ id: String) {}
    func makePlayerItemFactory() -> Int { 0 }
    func makeSuperResolutionFactory() -> Int { 0 }
    func prewarmVideo(_ url: URL) {}
    func lookupSharedVideoResume(url: URL, media: Int?) -> Double? { nil }
    func syncSharedVideoProgress(url: URL, media: Int?, seconds: Double, duration: Double, ended: Bool) {}
    func switchAccount(idString: String) {}
    func signOutCurrentAccount() async {}
    func recordPostVisit(_ post: Int) {}
    func archiveHomeSnapshot(_ capture: Int) -> Bool { false }
    func toggleWatchLater(_ post: Int) -> Bool { false }
    func isWatchLater(_ postID: String) -> Bool { false }
    func authorNote(for handle: String) -> String { "" }
    func saveAuthorNote(_ text: String, for handle: String) {}
    func settingsSheet() -> Int { 0 }
    func librarySheet(onOpenURL: @escaping @MainActor (URL) -> Void) -> Int { 0 }
    func historySheet(onOpenURL: @escaping @MainActor (URL) -> Void) -> Int { 0 }
    func snapshotsSheet(currentEntries: [Int], onOpenURL: @escaping @MainActor (URL) -> Void) -> Int { 0 }
    func signInSheet(onComplete: @escaping @MainActor () -> Void) -> Int { 0 }
    func transfersSheet() -> Int { 0 }
    func reconcileTransfers(active: Bool) async {}
    func scheduleBackgroundMaintenance() {}
    func cancelActiveTransfer() {}
    func updateFeedKind(_ kind: Int) {}
    func consumeAutoTranslateQuota() -> Bool { true }
    func updateSuperResolutionMode(_ mode: Int) {}
    func updatePlaybackRate(_ rate: Float) {}
    func updateRepeatVideo(_ repeatVideo: Bool) {}
}

private struct ReaderCancelActiveTransferKey: EnvironmentKey {
    static let defaultValue: (@MainActor () -> Void)? = nil
}
private struct ReaderClipboardEnabledKey: EnvironmentKey {
    static let defaultValue: Bool = false
}
extension EnvironmentValues {
    var readerCancelActiveTransfer: (@MainActor () -> Void)? {
        get { self[ReaderCancelActiveTransferKey.self] }
        set { self[ReaderCancelActiveTransferKey.self] = newValue }
    }
    var readerClipboardDetectionEnabled: Bool {
        get { self[ReaderClipboardEnabledKey.self] }
        set { self[ReaderClipboardEnabledKey.self] = newValue }
    }
}

struct ExternalVideoBrowserView: View {
    let request: ReaderXWebLiveModel.ShieldRequest
    let settings: ReaderXWebLiveModel.Settings
    var body: some View { EmptyView() }
}

struct ReaderPreview: View {
    var openWebFallback: ((URL, String?) -> Void)? = nil
    let source: Int
    var translator: Int = 0
    var mediaSaver: Int = 0
    var cachedViewerID: String? = nil
    var onViewerIDResolved: ((String) -> Void)? = nil
    var playerItemFactory: Int = 0
    var superResolutionFactory: Int = 0
    var prewarmVideo: ((URL) -> Void)? = nil
    var externalResumeLookup: ((URL, Int?) -> Double?)? = nil
    var onProgressSaved: ((URL, Int?, Double, Double, Bool) -> Void)? = nil
    var videoQuality: Int = 0
    var playbackOptions: Int = 0
    var contentFilter: Int = 0
    var autoTranslateConfig: Int = 0
    var transferBanner: Int = 0
    var defaultLane: Int = 0
    var rememberPosition: Bool = true
    var tabOrder: [Int]? = nil
    var showTabBarLabels: Bool = true
    var autoHideHeaderOnScroll: Bool = true
    var onFeedKindChanged: ((Int) -> Void)? = nil
    var onAutoTranslateConsume: (() -> Bool)? = nil
    var onSuperResolutionModeChanged: ((Int) -> Void)? = nil
    var onPlaybackRateChanged: ((Float) -> Void)? = nil
    var onRepeatVideoChanged: ((Bool) -> Void)? = nil
    var accountSwitchToken: UUID = UUID()
    var accounts: [Int] = []
    var onSwitchAccount: ((String) -> Void)? = nil
    var onSignOut: (() -> Void)? = nil
    var openExternalURL: ((URL) -> Void)? = nil
    var onVisitPost: ((Int) -> Void)? = nil
    var onHomeSnapshotCaptured: ((Int) -> Bool)? = nil
    var toggleWatchLater: ((Int) -> Bool)? = nil
    var isWatchLater: ((String) -> Bool)? = nil
    var authorNote: ((String) -> String)? = nil
    var saveAuthorNote: ((String, String) -> Void)? = nil
    var settingsSheet: Int = 0
    var librarySheet: (@MainActor (@escaping @MainActor (URL) -> Void) -> Int)? = nil
    var historySheet: (@MainActor (@escaping @MainActor (URL) -> Void) -> Int)? = nil
    var snapshotsSheet: (@MainActor ([Int], @escaping @MainActor (URL) -> Void) -> Int)? = nil
    var signInSheet: (@MainActor (@escaping @MainActor () -> Void) -> Int)? = nil
    var transfersSheet: Int = 0
    var body: some View { Text("本地测试 · 预览实例 \(source)") }
}

@main
struct PreviewLifetimeTest: App {
    @AppStorage("fixture.mode") private var revision = 0
    @State private var tick = 0
    @State private var mount = 0

    var body: some Scene {
        WindowGroup {
            VStack {
                LiveReaderPreview().id(mount)
                Text("本地设置版本 \(revision) · 刷新 \(tick)")
            }
            .task {
                do {
                    try await Task.sleep(for: .milliseconds(600))
                    let initial = ReaderXWebLiveModel.creations
                    for _ in 0..<12 {
                        tick += 1
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    let rebuilt = ReaderXWebLiveModel.creations
                    mount += 1
                    try await Task.sleep(for: .milliseconds(500))
                    let remounted = ReaderXWebLiveModel.creations
                    let result = [initial, rebuilt, remounted]
                    let report = URL.documentsDirectory.appending(path: "counts.json")
                    try JSONEncoder().encode(result).write(to: report, options: .atomic)
                } catch { return }
            }
        }
    }
}
