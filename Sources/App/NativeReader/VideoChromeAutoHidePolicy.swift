import Foundation

/// Shared auto-hide decision rules for full-screen video player top toolbars.
enum VideoChromeAutoHidePolicy {
    static let defaultDelay: Duration = .seconds(3)

    /// Returns true when the top toolbar should start or continue its countdown
    /// to auto-hide during active video playback.
    static func shouldScheduleAutoHide(
        autoHideEnabled: Bool,
        isVideoActive: Bool,
        isChromeVisible: Bool,
        isActivelyPlaying: Bool,
        isVoiceOverRunning: Bool,
        isOverlayPresented: Bool,
        hasError: Bool = false
    ) -> Bool {
        autoHideEnabled
            && isVideoActive
            && isChromeVisible
            && isActivelyPlaying
            && !isVoiceOverRunning
            && !isOverlayPresented
            && !hasError
    }

    /// Returns true when stopping playback or encountering a playback failure
    /// should automatically reveal a hidden top toolbar.
    static func shouldRevealChromeOnPlaybackStop(
        isVideoActive: Bool,
        isChromeVisible: Bool,
        wasPlaying: Bool,
        isPlaying: Bool,
        isFailed: Bool
    ) -> Bool {
        guard isVideoActive, !isChromeVisible else { return false }
        if isFailed { return true }
        return wasPlaying && !isPlaying
    }
}
