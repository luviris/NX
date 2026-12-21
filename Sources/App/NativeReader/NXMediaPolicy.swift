import Foundation

/// Effective playback audio modes ordered by priority across all native players.
enum NXAudioSessionMode: Int, Equatable, Comparable, Sendable {
    case inactive = 0
    case mutedMix = 1
    case audiblePlayback = 2

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Deterministic owner-keyed audio session arbiter shared by inline/gallery playback and
/// fullscreen/prewarm players. Prevents teardown of one player from deactivating audio
/// while another player is still active or starting up.
struct NXAudioSessionArbiter: Equatable, Sendable {
    private(set) var owners: [UUID: NXAudioSessionMode] = [:]
    private(set) var effectiveMode: NXAudioSessionMode = .inactive

    /// Updates an owner's requested mode and returns the new effective global mode
    /// only when a system-level transition is required.
    mutating func setMode(_ mode: NXAudioSessionMode, owner: UUID) -> NXAudioSessionMode? {
        if mode == .inactive {
            owners.removeValue(forKey: owner)
        } else {
            owners[owner] = mode
        }
        let next = owners.values.max() ?? .inactive
        guard next != effectiveMode else { return nil }
        effectiveMode = next
        return next
    }

    mutating func release(owner: UUID) -> NXAudioSessionMode? {
        setMode(.inactive, owner: owner)
    }
}

/// Shared media time formatting and playback rate presets for all native video players.
enum NXMediaFormatting {
    static let standardSpeeds: [Float] = [0.75, 1.0, 1.25, 1.5, 2.0]

    static func clock(_ seconds: Double) -> String {
        let clamped = seconds.isFinite ? Int(max(0, min(604_800, seconds))) : 0
        return String(format: "%d:%02d", clamped / 60, clamped % 60)
    }
}

/// Pure OS-version capability rules enforcing consistent iOS 16.0+ fallback behavior
/// for iOS 17+ system-dependent features (isolated WebKit containers & built-in proxy).
enum NXPlatformCapabilityPolicy {
    static let currentMajorOSVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion

    static func supportsMultiAccountContainers(majorOSVersion: Int = currentMajorOSVersion) -> Bool {
        majorOSVersion >= 17
    }

    static func supportsBuiltInProxy(majorOSVersion: Int = currentMajorOSVersion) -> Bool {
        majorOSVersion >= 17
    }

    static func effectiveProxyEnabled(requested: Bool, majorOSVersion: Int = currentMajorOSVersion) -> Bool {
        requested && supportsBuiltInProxy(majorOSVersion: majorOSVersion)
    }

    static func canSwitchAccount(
        from currentID: UUID,
        to targetID: UUID,
        availableIDs: [UUID],
        majorOSVersion: Int = currentMajorOSVersion
    ) -> Bool {
        guard supportsMultiAccountContainers(majorOSVersion: majorOSVersion),
              targetID != currentID else { return false }
        return availableIDs.contains(targetID)
    }

    static func visibleAccountIDs(
        all: [UUID],
        active: UUID,
        majorOSVersion: Int = currentMajorOSVersion
    ) -> [UUID] {
        if supportsMultiAccountContainers(majorOSVersion: majorOSVersion) {
            return all
        }
        return all.contains(active) ? [active] : all.prefix(1).map { $0 }
    }
}
