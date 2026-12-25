import SwiftUI

@MainActor
struct LiveReaderPreview: View {
    // Settings initialization writes defaults. Only run it once per mounted preview,
    // even when those writes cause the parent to rebuild this view.
    @StateObject private var model = ReaderXWebLiveModel()
    @Environment(\.scenePhase) private var scenePhase
    var openWebFallback: ((URL, String?) -> Void)? = nil

    var body: some View {
        ReaderPreview(
            openWebFallback: openWebFallback,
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
            transferBanner: model.transferBanner,
            defaultLane: model.defaultLane,
            rememberPosition: model.rememberPosition,
            tabOrder: model.nativeTabOrder,
            showTabBarLabels: model.showTabBarLabels,
            autoHideHeaderOnScroll: model.autoHideHeaderOnScroll,
            onFeedKindChanged: { model.updateFeedKind($0) },
            onAutoTranslateConsume: { model.consumeAutoTranslateQuota() },
            onSuperResolutionModeChanged: { model.updateSuperResolutionMode($0) },
            onPlaybackRateChanged: { model.updatePlaybackRate($0) },
            onRepeatVideoChanged: { model.updateRepeatVideo($0) },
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
            settingsSheet: model.settingsSheet(),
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
