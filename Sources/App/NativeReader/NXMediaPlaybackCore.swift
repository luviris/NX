import AVFoundation
import Foundation
#if os(iOS)
import MediaPlayer
#endif

/// Parses AVAudioSession system notifications identically for every native player surface.
enum NXAudioSessionEvent {
    enum Interruption: Equatable {
        case began
        case ended(shouldResume: Bool)
    }

    #if os(iOS)
    static func interruption(from notification: Notification) -> Interruption? {
        guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return nil }
        switch type {
        case .began:
            return .began
        case .ended:
            let optsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let opts = AVAudioSession.InterruptionOptions(rawValue: optsRaw)
            return .ended(shouldResume: opts.contains(.shouldResume))
        @unknown default:
            return nil
        }
    }

    static func isOldDeviceUnavailableRouteChange(_ notification: Notification) -> Bool {
        guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return false }
        return reason == .oldDeviceUnavailable
    }
    #endif
}

/// Single app-wide serial coordinator for `AVAudioSession.sharedInstance()`.
/// Replaces separate queues in ReaderPlayback and VideoPrewarmManager so handoffs between
/// timeline/gallery playback and external/library fullscreen players never race.
final class NXSharedAudioSession: @unchecked Sendable {
    static let shared = NXSharedAudioSession()

    private let queue = DispatchQueue(label: "org.nx.audioSession.shared", qos: .userInitiated)
    private var arbiter = NXAudioSessionArbiter()

    private init() {}

    func setMode(_ mode: NXAudioSessionMode, owner: UUID) {
        queue.async { [self] in
            guard let transition = arbiter.setMode(mode, owner: owner) else { return }
            Self.applySystemAudioSession(transition)
        }
    }

    func release(owner: UUID) {
        setMode(.inactive, owner: owner)
    }

    private static func clearSystemNowPlayingIndicator() {
        #if os(iOS)
        DispatchQueue.main.async {
            let center = MPNowPlayingInfoCenter.default()
            if center.nowPlayingInfo != nil {
                center.nowPlayingInfo = nil
            }
            if center.playbackState != .stopped {
                center.playbackState = .stopped
            }
        }
        #endif
    }

    private static func applySystemAudioSession(_ mode: NXAudioSessionMode) {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        switch mode {
        case .inactive:
            clearSystemNowPlayingIndicator()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        case .mutedMix:
            clearSystemNowPlayingIndicator()
            if session.category != .ambient || session.mode != .default || !session.categoryOptions.contains(.mixWithOthers) {
                try? session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            }
            try? session.setActive(true)
        case .audiblePlayback:
            clearSystemNowPlayingIndicator()
            if session.category != .playback || session.mode != .moviePlayback {
                try? session.setCategory(.playback, mode: .moviePlayback, options: [])
            }
            try? session.setActive(true)
        }
        #endif
    }
}
