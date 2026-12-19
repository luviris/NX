import Foundation

/// The URLSession daemon owns the HTTP request. The app journals IDs and results only;
/// no cookies, access tokens, signed upload URLs, or external file paths are recorded here.
struct MediaTransferRecoveryContext: Equatable, Sendable {
    let recordID: UUID
    let attemptID: UUID
}

struct MediaSystemTransfer: Codable, Equatable, Sendable {
    enum Stage: String, Codable, Sendable { case download, upload }
    enum Outcome: String, Codable, Sendable { case pending, completed, failed, missing }

    let id: UUID
    let recordID: UUID
    let attemptID: UUID
    let stage: Stage
    let sessionID: String
    let taskID: Int
    let startedAt: Date
    var outcome: Outcome = .pending
    var statusCode: Int?
    var stagedExtension: String?
    var errorDomain: String?
    var errorCode: Int?

    var taskDescription: String { "NXTransfer-v1:\(id.uuidString)" }

    func matches(_ context: MediaTransferRecoveryContext) -> Bool {
        recordID == context.recordID && attemptID == context.attemptID
    }

    func matches(sessionID: String, taskID: Int, description: String?) -> Bool {
        self.sessionID == sessionID && self.taskID == taskID && taskDescription == description
    }
}

struct MediaPersistentAttempt: Codable, Sendable {
    enum Phase: String, Codable, Sendable {
        case downloading
        case writingPhotos
        case preparingDrive
        case sendingDrive
    }

    let id: UUID
    let requiresFreshCookies: Bool
    var phase: Phase = .downloading
    var destination: GoogleDriveDestination?
}

enum MediaBackgroundTransferPolicy {
    static func sanitizedErrorDomain(_ domain: String) -> String {
        switch domain {
        case NSURLErrorDomain, NSCocoaErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain,
             "kCFErrorDomainCFNetwork":
            return domain
        default:
            return "Other"
        }
    }

    /// Whether an error returned by an iOS `URLSessionConfiguration.background` (`nsurlsessiond`) task
    /// indicates a daemon, XPC, container, or temp-file staging failure where an in-process foreground
    /// ephemeral `URLSession` should be used instead.
    static func shouldFallbackToForeground(domain: String, code: Int) -> Bool {
        if domain == NSURLErrorDomain {
            switch code {
            case URLError.Code.unknown.rawValue,                                   // -1
                 URLError.Code.backgroundSessionRequiresSharedContainer.rawValue,  // -995
                 URLError.Code.backgroundSessionInUseByAnotherProcess.rawValue,    // -996
                 URLError.Code.backgroundSessionWasDisconnected.rawValue,          // -997
                 URLError.Code.cannotCreateFile.rawValue,                          // -3000
                 URLError.Code.cannotOpenFile.rawValue,                            // -3001
                 URLError.Code.cannotCloseFile.rawValue,                           // -3002
                 URLError.Code.cannotWriteToFile.rawValue,                         // -3003
                 URLError.Code.cannotRemoveFile.rawValue,                          // -3004
                 URLError.Code.cannotMoveFile.rawValue:                            // -3005
                return true
            default:
                return false
            }
        }
        if domain == NSCocoaErrorDomain {
            switch code {
            case CocoaError.Code.xpcConnectionInterrupted.rawValue,     // 4097
                 CocoaError.Code.xpcConnectionInvalid.rawValue,         // 4099
                 CocoaError.Code.xpcConnectionReplyInvalid.rawValue,    // 4101
                 CocoaError.Code.fileNoSuchFile.rawValue,               // 4
                 CocoaError.Code.fileReadNoPermission.rawValue,         // 257
                 CocoaError.Code.fileReadNoSuchFile.rawValue,           // 260
                 CocoaError.Code.fileWriteNoPermission.rawValue,        // 513
                 CocoaError.Code.fileWriteVolumeReadOnly.rawValue:      // 642
                return true
            default:
                return false
            }
        }
        if domain == NSPOSIXErrorDomain {
            switch code {
            case Int(POSIXError.Code.EPERM.rawValue),
                 Int(POSIXError.Code.ENOENT.rawValue),
                 Int(POSIXError.Code.EACCES.rawValue),
                 Int(POSIXError.Code.EXDEV.rawValue),
                 Int(POSIXError.Code.EROFS.rawValue):
                return true
            default:
                return false
            }
        }
        return false
    }

    static func shouldFallbackToForeground(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        var depth = 0
        var sawOutOfSpace = false
        var matchedDaemonFailure = false
        while let ns = current, depth < 6 {
            if (ns.domain == NSCocoaErrorDomain && ns.code == CocoaError.Code.fileWriteOutOfSpace.rawValue) ||
               (ns.domain == NSPOSIXErrorDomain && ns.code == Int(POSIXError.Code.ENOSPC.rawValue)) {
                sawOutOfSpace = true
            }
            if shouldFallbackToForeground(domain: ns.domain, code: ns.code) {
                matchedDaemonFailure = true
            }
            current = ns.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return matchedDaemonFailure && !sawOutOfSpace
    }

    /// Returns a sanitized `(domain, code)` suitable for persisting in recovery journals.
    /// Preserves out-of-space errors over wrapper codes, and surfaces nested daemon/file-staging
    /// errors so foreground recovery can recognize them after relaunch.
    static func recoverableErrorIdentity(for error: Error) -> (domain: String, code: Int) {
        let top = error as NSError
        var current: NSError? = top
        var depth = 0
        var firstDaemonMatch: (String, Int)?
        while let ns = current, depth < 6 {
            if (ns.domain == NSCocoaErrorDomain && ns.code == CocoaError.Code.fileWriteOutOfSpace.rawValue) ||
               (ns.domain == NSPOSIXErrorDomain && ns.code == Int(POSIXError.Code.ENOSPC.rawValue)) {
                return (sanitizedErrorDomain(ns.domain), ns.code)
            }
            if firstDaemonMatch == nil && shouldFallbackToForeground(domain: ns.domain, code: ns.code) {
                firstDaemonMatch = (sanitizedErrorDomain(ns.domain), ns.code)
            }
            current = ns.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return firstDaemonMatch ?? (sanitizedErrorDomain(top.domain), top.code)
    }

    /// Upload fallback is ONLY safe when the background daemon failed before any request bytes
    /// were transmitted and before any server response was received, preventing duplicate uploads.
    static func canSafelyFallbackUpload(_ error: Error, bytesSent: Int64, hasResponse: Bool) -> Bool {
        guard bytesSent == 0, !hasResponse else { return false }
        return shouldFallbackToForeground(error)
    }

    static func shouldAutoRecoverDownload(_ transfer: MediaSystemTransfer) -> Bool {
        guard transfer.stage == .download, transfer.outcome == .failed,
              let domain = transfer.errorDomain, let code = transfer.errorCode else {
            return false
        }
        return shouldFallbackToForeground(domain: domain, code: code)
    }

    static func backgroundSessionIdentifier(
        bundleID: String?,
        proxyEnabled: Bool,
        proxyFingerprint: String?
    ) -> String {
        let trimmed = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = (trimmed?.isEmpty == false ? trimmed : nil) ?? "org.nx.app"
        guard proxyEnabled, let proxyFingerprint, !proxyFingerprint.isEmpty else {
            return "\(base).bgtransfer.direct"
        }
        return "\(base).bgtransfer.proxy.\(proxyFingerprint)"
    }

    static func isProxySessionIdentifier(_ identifier: String) -> Bool {
        identifier.contains(".bgtransfer.proxy.")
    }

    static func failedRecoveryMessage(for transfer: MediaSystemTransfer) -> String {
        if let code = transfer.statusCode, !(200...299).contains(code) {
            return transfer.stage == .upload
                ? "系统后台上传失败（HTTP \(code)），可手动重试。"
                : "系统后台下载失败（HTTP \(code)），可手动重试。"
        }
        if let domain = transfer.errorDomain, let code = transfer.errorCode {
            if domain == NSURLErrorDomain && code == URLError.Code.cannotCreateFile.rawValue {
                return "系统后台下载无法创建临时文件，可手动重试。"
            }
            if domain == NSURLErrorDomain && code == URLError.Code.timedOut.rawValue {
                return "系统后台传输超时，可手动重试。"
            }
            if domain == NSURLErrorDomain && code == URLError.Code.notConnectedToInternet.rawValue {
                return "系统后台传输时网络不可用，可手动重试。"
            }
        }
        return transfer.stage == .upload
            ? "系统已报告上传失败，可手动重试。"
            : "系统已报告下载失败，可手动重试。"
    }
}
