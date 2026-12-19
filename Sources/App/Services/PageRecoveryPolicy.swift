import Foundation

/// Only read-only X routes are eligible. Keep the allowance across SPA changes,
/// including redirects that change the query but still lead to the same post.
struct PageRecoveryPolicy {
    private var attempts: [String: TimeInterval] = [:]

    // A pending confirmation may never act on another document or account.
    struct Page: Equatable {
        let session: UUID
        let route: Int
        let document: String?
    }

    // A navigation finishing only means the document has loaded. Stable errors
    // require two samples so transient overlays don't displace usable content.
    struct Observation {
        enum Result: Equatable { case content, emptyList, error, verification, timedOut }
        private var previousError = false
        private(set) var last: Result?

        mutating func observe(_ value: String, final: Bool) -> Result? {
            defer { previousError = value == "error" }
            let result: Result
            switch value {
            case "content": result = .content
            case "emptyList": result = .emptyList
            case "verification": result = .verification
            case "error" where previousError: result = .error
            case "pending" where final: result = .timedOut
            default: return nil
            }
            guard result != last else { return nil }
            last = result
            return result
        }
    }

    static func allowsAutomaticRecovery(path: String, readOnly: Bool, hasDraft: Bool, offline: Bool) -> Bool {
        readOnly && !hasDraft && !offline && allows(path: path)
    }

    static func allows(path: String) -> Bool {
        if ["/", "/home", "/explore", "/i/bookmarks", "/notifications"].contains(path) { return true }
        return path.range(of: #"^/[A-Za-z0-9_]+/status/[0-9]+/?$"#, options: .regularExpression) != nil
    }

    mutating func reserve(path: String, now: TimeInterval) -> Bool {
        guard Self.allows(path: path) else { return false }
        attempts = attempts.filter { now - $0.value < 60 }
        // /i/status/42 and /author/status/42 are the same post across redirects.
        let key: String
        if path.contains("/status/"), let post = path.split(separator: "/").last {
            key = "/status/" + post
        } else {
            key = path == "/" ? "/home" : path
        }
        guard attempts[key] == nil else { return false }
        attempts[key] = now
        return true
    }
}
