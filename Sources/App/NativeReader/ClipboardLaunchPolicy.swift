import Foundation

/// Restricts clipboard web-link detection to a single attempt per app launch
/// once the app first becomes active, so in-app navigation, tab switches,
/// view reloads, and warm foreground resumes never re-prompt.
struct ClipboardLaunchPolicy {
    private(set) var hasEvaluatedLaunch = false

    mutating func beginLaunchCheck(enabled: Bool, isActive: Bool) -> Bool {
        guard isActive, !hasEvaluatedLaunch else { return false }
        hasEvaluatedLaunch = true
        return enabled
    }
}

@MainActor
final class ClipboardLaunchGate {
    static let shared = ClipboardLaunchGate()
    private var policy = ClipboardLaunchPolicy()

    func beginLaunchCheck(enabled: Bool, isActive: Bool) -> Bool {
        policy.beginLaunchCheck(enabled: enabled, isActive: isActive)
    }
}
