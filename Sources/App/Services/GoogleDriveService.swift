import Foundation
import AuthenticationServices
import CryptoKit
import Security
import UIKit

enum GoogleDriveError: LocalizedError {
    case invalidClientID
    case notConnected
    case cancelled
    case missingAuthCode
    case tokenExchangeFailed(String, status: Int? = nil)
    case uploadFailed(String, status: Int? = nil)
    case invalidResponse
    case destinationChanged
    case uncertainDuplicate

    var errorDescription: String? {
        switch self {
        case .invalidClientID:
            return "请输入有效的 Google OAuth Client ID（以 .apps.googleusercontent.com 结尾）。"
        case .notConnected:
            return "尚未绑定 Google Drive 账号，请先前往设置完成绑定。"
        case .cancelled:
            return "已取消 Google 账号授权。"
        case .missingAuthCode:
            return "未获取到 Google 授权码，请重试。"
        case .tokenExchangeFailed(let msg, _):
            return "Google 授权验证失败：\(msg)"
        case .uploadFailed(let msg, _):
            return "上传到 Google Drive 失败：\(msg)"
        case .invalidResponse:
            return "Google Drive 返回了无法解析的响应。"
        case .uncertainDuplicate:
            return "同名文件内容无法核实。请检查云盘，或选择另存一份。"
        case .destinationChanged:
            return "原云盘账号或文件夹已变更。请确认当前目标后再重试。"
        }
    }
}

extension NXDiagnostics.Trace {
    @MainActor func recordDriveError(_ error: Error, at step: NXDiagnostics.Step) {
        if let folderError = error as? DriveFolderResolver.Failure {
            record(.folder, .failure, http: folderError.httpStatus)
            return
        }
        guard let driveError = error as? GoogleDriveError else {
            record(step, .failure, error: error)
            return
        }
        switch driveError {
        case .cancelled: record(.cancel)
        case .tokenExchangeFailed(_, let status): record(.authorization, .failure, http: status)
        case .uploadFailed(_, let status): record(.upload, .failure, http: status)
        case .notConnected, .missingAuthCode: record(.authorization, .failure)
        case .invalidClientID, .destinationChanged: record(.config, .failure)
        case .uncertainDuplicate: record(.duplicate, .failure)
        case .invalidResponse: record(.response, .failure)
        }
    }
}

struct GoogleDriveUploadResult {
    let fileID: String
    let fileName: String
    let folderName: String
    let alreadyExisted: Bool

    init(fileID: String, fileName: String, folderName: String, alreadyExisted: Bool = false) {
        self.fileID = fileID
        self.fileName = fileName
        self.folderName = folderName
        self.alreadyExisted = alreadyExisted
    }
}

@MainActor
private final class BackgroundTaskToken {
    private var taskID: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        taskID = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            // UIKit requires endBackgroundTask synchronously before the expiration handler returns.
            MainActor.assumeIsolated {
                self?.end()
            }
        }
    }

    func end() {
        guard taskID != .invalid else { return }
        let id = taskID
        taskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }
}

@MainActor
private final class GoogleAuthPresentationAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = GoogleAuthPresentationAnchor()
    var activeSession: ASWebAuthenticationSession?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let active = scenes.first(where: { $0.activationState == .foregroundActive }),
           let keyWindow = active.windows.first(where: { $0.isKeyWindow }) ?? active.windows.first {
            return keyWindow
        }
        if let fallback = scenes.first?.windows.first {
            return fallback
        }
        return ASPresentationAnchor()
    }
}

/// Pure open-source Google Drive OAuth 2.0 (PKCE) & Resumable Upload client with zero third-party SDKs.
enum GoogleDriveService {
    private static let authEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    private static let tokenEndpoint = "https://oauth2.googleapis.com/token"
    private static let revokeEndpoint = "https://oauth2.googleapis.com/revoke"
    private static let driveFilesEndpoint = "https://www.googleapis.com/drive/v3/files"
    private static let driveUploadEndpoint = "https://www.googleapis.com/upload/drive/v3/files"
    private static let driveAboutEndpoint = "https://www.googleapis.com/drive/v3/about"
    private static let driveScope = "https://www.googleapis.com/auth/drive.file"
    private static let bindingKey = "nx.googleDrive.transferBindingID"

    @MainActor private static var inflightTokenRefresh: (key: String, task: Task<String, Error>)?

    @MainActor
    private static func currentBinding(settings: AppSettingsStore) -> UUID? {
        guard settings.isGoogleDriveConnected else { return nil }
        if let raw = UserDefaults.standard.string(forKey: bindingKey), let id = UUID(uuidString: raw) { return id }
        let id = UUID() // Assign an identity once for users already connected before this change.
        UserDefaults.standard.set(id.uuidString, forKey: bindingKey)
        return id
    }

    @MainActor
    static func captureDestination(settings: AppSettingsStore) -> GoogleDriveDestination? {
        guard let id = currentBinding(settings: settings) else { return nil }
        return GoogleDriveDestination(
            bindingID: id,
            clientID: settings.googleDrive.clientID.trimmingCharacters(in: .whitespacesAndNewlines),
            folderName: settings.googleDrive.folderName.trimmingCharacters(in: .whitespacesAndNewlines),
            folderID: nil
        )
    }

    @MainActor
    static func isCurrent(_ destination: GoogleDriveDestination, settings: AppSettingsStore) -> Bool {
        guard let live = captureDestination(settings: settings) else { return false }
        return live.bindingID == destination.bindingID && live.clientID == destination.clientID
            && live.folderName == destination.folderName
    }

    @MainActor
    private static func assertCurrent(_ destination: GoogleDriveDestination, settings: AppSettingsStore) throws {
        try Task.checkCancellation()
        guard isCurrent(destination, settings: settings) else { throw GoogleDriveError.destinationChanged }
    }

    /// Resolve an unpinned folder before downloading. Never swap a previously pinned folder
    /// for one with the same name if it was deleted or access disappeared.
    @MainActor
    static func resolveDestination(_ target: GoogleDriveDestination, settings: AppSettingsStore) async throws -> GoogleDriveDestination {
        try assertCurrent(target, settings: settings)
        if target.folderName.isEmpty || target.folderID != nil { return target }
        let token = try await validAccessToken(settings: settings)
        try assertCurrent(target, settings: settings)
        var resolved = target
        resolved.folderID = try await ensureFolderID(for: target, accessToken: token, settings: settings)
        try assertCurrent(resolved, settings: settings)
        return resolved
    }

    /// Derives Google's native iOS reversed-client-ID scheme (e.g. `com.googleusercontent.apps.12345-abc`).
    static func callbackScheme(for clientID: String) -> String? {
        let trimmed = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = ".apps.googleusercontent.com"
        guard trimmed.hasSuffix(suffix) else { return nil }
        let prefix = String(trimmed.dropLast(suffix.count))
        guard !prefix.isEmpty else { return nil }
        return "com.googleusercontent.apps.\(prefix)"
    }

    @MainActor
    static func authorize(settings: AppSettingsStore) async throws -> String {
        let clientID = settings.googleDrive.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let scheme = callbackScheme(for: clientID) else {
            throw GoogleDriveError.invalidClientID
        }
        let redirectURI = "\(scheme):/oauth2redirect/google"

        let verifier = generateCodeVerifier()
        let challenge = makeCodeChallenge(from: verifier)
        let state = UUID().uuidString

        guard var comps = URLComponents(string: authEndpoint) else {
            throw GoogleDriveError.invalidClientID
        }
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: driveScope),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "state", value: state)
        ]
        guard let authURL = comps.url else {
            throw GoogleDriveError.invalidClientID
        }

        GoogleAuthPresentationAnchor.shared.activeSession?.cancel()
        GoogleAuthPresentationAnchor.shared.activeSession = nil

        final class AuthContinuationGate: @unchecked Sendable {
            private let lock = NSLock()
            private var resumed = false
            weak var session: ASWebAuthenticationSession?

            func tryResume(_ work: () -> Void) {
                lock.lock()
                guard !resumed else {
                    lock.unlock()
                    return
                }
                resumed = true
                lock.unlock()
                work()
            }
        }

        let gate = AuthContinuationGate()
        let callbackURL: URL = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let session = ASWebAuthenticationSession(
                    url: authURL,
                    callbackURLScheme: scheme
                ) { url, error in
                    Task { @MainActor in
                        if GoogleAuthPresentationAnchor.shared.activeSession === gate.session {
                            GoogleAuthPresentationAnchor.shared.activeSession = nil
                        }
                    }
                    gate.tryResume {
                        if let error {
                            if let authErr = error as? ASWebAuthenticationSessionError, authErr.code == .canceledLogin {
                                continuation.resume(throwing: GoogleDriveError.cancelled)
                            } else {
                                continuation.resume(throwing: GoogleDriveError.tokenExchangeFailed(error.localizedDescription))
                            }
                            return
                        }
                        guard let url else {
                            continuation.resume(throwing: GoogleDriveError.missingAuthCode)
                            return
                        }
                        continuation.resume(returning: url)
                    }
                }
                gate.session = session
                session.presentationContextProvider = GoogleAuthPresentationAnchor.shared
                session.prefersEphemeralWebBrowserSession = false
                GoogleAuthPresentationAnchor.shared.activeSession = session
                if !session.start() {
                    GoogleAuthPresentationAnchor.shared.activeSession = nil
                    gate.tryResume {
                        continuation.resume(throwing: GoogleDriveError.tokenExchangeFailed("无法启动 Google 授权窗口，请稍后重试。"))
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in
                gate.session?.cancel()
            }
        }

        guard let cbComps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
            throw GoogleDriveError.missingAuthCode
        }
        if let errParam = cbComps.queryItems?.first(where: { $0.name == "error" })?.value {
            throw GoogleDriveError.tokenExchangeFailed(errParam)
        }
        let returnedState = cbComps.queryItems?.first(where: { $0.name == "state" })?.value
        guard returnedState == state else {
            throw GoogleDriveError.tokenExchangeFailed("授权状态校验失败，请重新发起授权。")
        }
        guard let code = cbComps.queryItems?.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw GoogleDriveError.missingAuthCode
        }

        var params: [String: String] = [
            "client_id": clientID,
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI
        ]
        let secret = settings.googleDriveClientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        if !secret.isEmpty {
            params["client_secret"] = secret
        }

        let token = try await requestToken(params: params, settings: settings)
        guard settings.googleDrive.clientID.trimmingCharacters(in: .whitespacesAndNewlines) == clientID else {
            throw GoogleDriveError.destinationChanged
        }
        let bindingID = UUID()
        UserDefaults.standard.set(bindingID.uuidString, forKey: bindingKey)
        settings.googleDriveAccessToken = token.accessToken
        settings.googleDriveRefreshToken = token.refreshToken ?? ""
        settings.googleDrive.tokenExpiresAt = Date().addingTimeInterval(TimeInterval(max(60, token.expiresIn - 60)))
        settings.googleDrive.cachedFolderID = ""
        settings.googleDrive.connectedEmail = ""
        settings.googleDrive.connectedDisplayName = ""

        // Fetch bound Google account identity for display in Settings
        let accountLabel = (try? await fetchUserIdentity(accessToken: token.accessToken, bindingID: bindingID, settings: settings)) ?? "Google Drive"
        return accountLabel
    }

    @MainActor
    static func testConnection(settings: AppSettingsStore) async throws -> String {
        guard let binding = currentBinding(settings: settings) else { throw GoogleDriveError.notConnected }
        let token = try await validAccessToken(settings: settings)
        do {
            return try await fetchUserIdentity(accessToken: token, bindingID: binding, settings: settings)
        } catch GoogleDriveError.tokenExchangeFailed(_, let status) where status == 401 {
            let refreshed = try await validAccessToken(settings: settings, forceRefresh: true)
            return try await fetchUserIdentity(accessToken: refreshed, bindingID: binding, settings: settings)
        }
    }

    @MainActor
    static func revokeAndDisconnect(settings: AppSettingsStore) async {
        let tokenToRevoke = [
            settings.googleDriveRefreshToken.trimmingCharacters(in: .whitespacesAndNewlines),
            settings.googleDriveAccessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        ].first(where: { !$0.isEmpty })
        inflightTokenRefresh?.task.cancel()
        inflightTokenRefresh = nil
        let session = settings.makeURLSession(timeout: 12)
        settings.disconnectGoogleDrive()
        guard let tokenToRevoke, let url = URL(string: revokeEndpoint) else { return }
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = formEncodedBody(["token": tokenToRevoke])
        _ = try? await session.data(for: req)
    }

    @MainActor
    static func queryResumableOffset(uploadURL: URL, totalSize: Int64, settings: AppSettingsStore) async -> Int64? {
        guard isExpectedUploadURL(uploadURL), totalSize > 0 else { return nil }
        var req = URLRequest(url: uploadURL, timeoutInterval: 20)
        req.httpMethod = "PUT"
        req.setValue("bytes */\(totalSize)", forHTTPHeaderField: "Content-Range")
        req.setValue("0", forHTTPHeaderField: "Content-Length")
        let session = settings.makeURLSession(timeout: 20)
        guard let (_, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse else { return nil }
        if http.statusCode == 308 {
            guard let range = http.value(forHTTPHeaderField: "Range"),
                  let dash = range.lastIndex(of: "-"),
                  let lastByte = Int64(range[range.index(after: dash)...]) else {
                return 0
            }
            return min(totalSize, lastByte + 1)
        }
        return nil
    }

    @MainActor
    static func uploadVideoFile(
        fileURL: URL,
        fileName: String,
        mimeType: String = "video/mp4",
        destination: GoogleDriveDestination,
        settings: AppSettingsStore,
        recovery: MediaTransferRecoveryContext? = nil,
        onBeforeUpload: (@MainActor () -> Void)? = nil,
        onProgress: (@MainActor (TransferProgressUpdate) -> Void)? = nil
    ) async throws -> GoogleDriveUploadResult {
        let bgToken = BackgroundTaskToken(name: "NXGoogleDriveUpload")
        defer { bgToken.end() }

        try assertCurrent(destination, settings: settings)
        let accessToken = try await validAccessToken(settings: settings)
        try assertCurrent(destination, settings: settings)
        let displayFolder = destination.displayFolder
        let folderID = destination.folderID
        if !destination.folderName.isEmpty && folderID == nil { throw GoogleDriveError.destinationChanged }

        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard fileSize > 0 else {
            throw GoogleDriveError.uploadFailed("本地视频文件为空。")
        }

        // Compare file contents only on collisions. Never overwrite a cloud file.
        let directory = folderID ?? "root"
        var uploadName = fileName
        var digest: String?
        for pass in 0...1 {
            try Task.checkCancellation()
            let matches = try await findExistingFiles(named: uploadName, inFolderID: directory,
                                                       accessToken: accessToken, settings: settings)
            try assertCurrent(destination, settings: settings)
            if matches.isEmpty { break }
            if digest == nil { digest = try await fileDigest(fileURL) }
            try assertCurrent(destination, settings: settings)
            var ambiguous = false
            for candidate in matches {
                switch NXDriveMatch.compare(bytes: fileSize, hash: digest, remoteBytes: candidate.bytes,
                                             remoteHash: candidate.hash) {
                case .identical:
                    return GoogleDriveUploadResult(fileID: candidate.id, fileName: uploadName,
                                                   folderName: displayFolder, alreadyExisted: true)
                case .different: continue
                case .uncertain: ambiguous = true
                }
            }
            guard !ambiguous, pass == 0, let local = digest else { throw GoogleDriveError.uncertainDuplicate }
            uploadName = (fileName as NSString).deletingPathExtension + "_" + String(local.prefix(10)) + ".mp4"
        }
        try Task.checkCancellation()
        try assertCurrent(destination, settings: settings)
        // Step 1: Initiate Google Drive Resumable Upload session (zero full-file RAM buffering!)
        guard var initComps = URLComponents(string: driveUploadEndpoint) else {
            throw GoogleDriveError.invalidResponse
        }
        initComps.queryItems = [
            URLQueryItem(name: "uploadType", value: "resumable"),
            URLQueryItem(name: "fields", value: "id,name")
        ]
        guard let initURL = initComps.url else {
            throw GoogleDriveError.invalidResponse
        }

        var metadata: [String: Any] = ["name": uploadName]
        if let folderID, !folderID.isEmpty {
            metadata["parents"] = [folderID]
        }
        let metaBody = try JSONSerialization.data(withJSONObject: metadata)

        var activeToken = accessToken
        var initReq = URLRequest(url: initURL)
        initReq.httpMethod = "POST"
        initReq.setValue("Bearer \(activeToken)", forHTTPHeaderField: "Authorization")
        initReq.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        initReq.setValue(mimeType, forHTTPHeaderField: "X-Upload-Content-Type")
        initReq.setValue(String(fileSize), forHTTPHeaderField: "X-Upload-Content-Length")
        initReq.httpBody = metaBody

        let session = settings.makeURLSession(timeout: 60)
        var (initData, initResp) = try await session.data(for: initReq)
        try assertCurrent(destination, settings: settings)
        if let http = initResp as? HTTPURLResponse, http.statusCode == 401 {
            activeToken = try await validAccessToken(settings: settings, forceRefresh: true)
            try assertCurrent(destination, settings: settings)
            initReq.setValue("Bearer \(activeToken)", forHTTPHeaderField: "Authorization")
            (initData, initResp) = try await session.data(for: initReq)
            try assertCurrent(destination, settings: settings)
        }
        guard let initHTTP = initResp as? HTTPURLResponse else {
            throw GoogleDriveError.invalidResponse
        }
        guard initHTTP.statusCode == 200,
              let location = initHTTP.value(forHTTPHeaderField: "Location"),
              let uploadURL = URL(string: location),
              isExpectedUploadURL(uploadURL) else {
            let errDetail = parseGoogleError(from: initData) ?? "HTTP \(initHTTP.statusCode)"
            throw GoogleDriveError.uploadFailed(errDetail, status: initHTTP.statusCode)
        }

        // Step 2: Stream file directly from disk via background URLSession, with resumable offset recovery on drop.
        var putReq = URLRequest(url: uploadURL)
        putReq.httpMethod = "PUT"
        putReq.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        putReq.setValue(String(fileSize), forHTTPHeaderField: "Content-Length")

        onBeforeUpload?()
        let uploadData: Data
        let uploadResp: URLResponse
        do {
            (uploadData, uploadResp) = try await BackgroundTransferManager.shared.uploadFile(
                request: putReq,
                fromFile: fileURL,
                proxySettings: settings.proxy,
                proxyPassword: settings.proxyPassword,
                recovery: recovery,
                preferForeground: settings.enhancements.preferForegroundTransfer
            ) { update in
                onProgress?(update)
            }
        } catch {
            try Task.checkCancellation()
            guard let offset = await queryResumableOffset(uploadURL: uploadURL, totalSize: fileSize, settings: settings),
                  offset > 0, offset < fileSize else {
                throw error
            }
            let remainingLength = fileSize - offset
            let tailURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("nx_drive_resume_\(UUID().uuidString)")
                .appendingPathExtension("part")
            defer { try? FileManager.default.removeItem(at: tailURL) }
            try Self.copyFileTail(from: fileURL, offset: offset, to: tailURL)
            var resumeReq = URLRequest(url: uploadURL)
            resumeReq.httpMethod = "PUT"
            resumeReq.setValue(mimeType, forHTTPHeaderField: "Content-Type")
            resumeReq.setValue(String(remainingLength), forHTTPHeaderField: "Content-Length")
            resumeReq.setValue("bytes \(offset)-\(fileSize - 1)/\(fileSize)", forHTTPHeaderField: "Content-Range")
            (uploadData, uploadResp) = try await BackgroundTransferManager.shared.uploadFile(
                request: resumeReq,
                fromFile: tailURL,
                proxySettings: settings.proxy,
                proxyPassword: settings.proxyPassword,
                recovery: recovery,
                preferForeground: true
            ) { update in
                let totalDone = min(fileSize, offset + update.bytesCompleted)
                let frac = fileSize > 0 ? min(0.99, Double(totalDone) / Double(fileSize)) : update.fraction
                onProgress?(TransferProgressUpdate(fraction: frac, bytesCompleted: totalDone, bytesExpected: fileSize))
            }
        }
        try Task.checkCancellation()
        guard let uploadHTTP = uploadResp as? HTTPURLResponse else {
            throw GoogleDriveError.invalidResponse
        }
        guard [200, 201].contains(uploadHTTP.statusCode),
              let responseURL = uploadHTTP.url, isExpectedUploadURL(responseURL) else {
            let errDetail = parseGoogleError(from: uploadData) ?? "HTTP \(uploadHTTP.statusCode)"
            throw GoogleDriveError.uploadFailed(errDetail, status: uploadHTTP.statusCode)
        }
        guard let uploadedJSON = (try? JSONSerialization.jsonObject(with: uploadData)) as? [String: Any],
              let fileID = uploadedJSON["id"] as? String, !fileID.isEmpty else {
            throw GoogleDriveError.invalidResponse
        }

        onProgress?(TransferProgressUpdate(fraction: 1.0, bytesCompleted: fileSize, bytesExpected: fileSize))
        let savedName = (uploadedJSON["name"] as? String) ?? uploadName
        return GoogleDriveUploadResult(
            fileID: fileID,
            fileName: savedName,
            folderName: displayFolder,
            alreadyExisted: false
        )
    }

    static func isExpectedUploadURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == "www.googleapis.com"
            && (url.port == nil || url.port == 443) && url.user == nil && url.password == nil
            && url.path == "/upload/drive/v3/files"
    }

    private struct DriveCandidate {
        let id: String
        let bytes: Int64?
        let hash: String?
    }

    nonisolated private static func copyFileTail(from source: URL, offset: Int64, to destination: URL) throws {
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        try reader.seek(toOffset: UInt64(offset))
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let writer = try FileHandle(forWritingTo: destination)
        defer { try? writer.close() }
        while let chunk = try reader.read(upToCount: 512 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            try writer.write(contentsOf: chunk)
        }
    }

    nonisolated private static func fileDigest(_ url: URL) async throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var sha = SHA256()
        while let data = try handle.read(upToCount: 512 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            sha.update(data: data)
        }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    @MainActor
    private static func findExistingFiles(
        named fileName: String, inFolderID folderID: String,
        accessToken: String, settings: AppSettingsStore
    ) async throws -> [DriveCandidate] {
        let escaped = fileName.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
        let q = "name='\(escaped)' and trashed=false and '\(folderID)' in parents"
        let session = settings.makeURLSession(timeout: 15)
        var candidates = [DriveCandidate]()
        var token: String?
        var pages = Set<String>()
        var activeToken = accessToken
        var didRefreshToken = false
        repeat {
            try Task.checkCancellation()
            guard pages.count < 10, pages.insert(token ?? "").inserted else { throw GoogleDriveError.uncertainDuplicate }
            guard var parts = URLComponents(string: driveFilesEndpoint) else { throw GoogleDriveError.invalidResponse }
            var query = [
                URLQueryItem(name: "q", value: q),
                URLQueryItem(name: "fields", value: "nextPageToken,incompleteSearch,files(id,size,sha256Checksum)"),
                URLQueryItem(name: "pageSize", value: "100")
            ]
            if let token { query.append(URLQueryItem(name: "pageToken", value: token)) }
            parts.queryItems = query
            guard let url = parts.url else { throw GoogleDriveError.invalidResponse }
            var req = URLRequest(url: url, timeoutInterval: 15)
            req.setValue("Bearer \(activeToken)", forHTTPHeaderField: "Authorization")
            var (data, response) = try await session.data(for: req)
            if let http = response as? HTTPURLResponse, http.statusCode == 401, !didRefreshToken {
                didRefreshToken = true
                activeToken = try await validAccessToken(settings: settings, forceRefresh: true)
                req.setValue("Bearer \(activeToken)", forHTTPHeaderField: "Authorization")
                (data, response) = try await session.data(for: req)
            }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let files = json["files"] as? [[String: Any]] else { throw GoogleDriveError.invalidResponse }
            guard json["incompleteSearch"] as? Bool != true else { throw GoogleDriveError.uncertainDuplicate }
            for item in files {
                guard let id = item["id"] as? String, !id.isEmpty else { throw GoogleDriveError.invalidResponse }
                candidates.append(DriveCandidate(id: id, bytes: (item["size"] as? String).flatMap { Int64($0) },
                                                 hash: item["sha256Checksum"] as? String))
            }
            token = json["nextPageToken"] as? String
        } while token?.isEmpty == false
        return candidates
    }

    @MainActor
    private static func validAccessToken(settings: AppSettingsStore, forceRefresh: Bool = false) async throws -> String {
        guard let binding = currentBinding(settings: settings) else { throw GoogleDriveError.notConnected }
        let currentToken = settings.googleDriveAccessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !forceRefresh && !currentToken.isEmpty && settings.googleDrive.tokenExpiresAt > Date().addingTimeInterval(60) {
            return currentToken
        }

        let refreshToken = settings.googleDriveRefreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientID = settings.googleDrive.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !refreshToken.isEmpty, !clientID.isEmpty else {
            throw GoogleDriveError.notConnected
        }

        let refreshKey = "\(binding.uuidString)|\(clientID)"
        if let existing = inflightTokenRefresh, existing.key == refreshKey {
            return try await existing.task.value
        }

        let task = Task<String, Error> { @MainActor in
            defer {
                if inflightTokenRefresh?.key == refreshKey {
                    inflightTokenRefresh = nil
                }
            }
            var params: [String: String] = [
                "client_id": clientID,
                "refresh_token": refreshToken,
                "grant_type": "refresh_token"
            ]
            let secret = settings.googleDriveClientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
            if !secret.isEmpty {
                params["client_secret"] = secret
            }

            let token = try await requestToken(params: params, settings: settings)
            try Task.checkCancellation()
            guard currentBinding(settings: settings) == binding,
                  settings.googleDrive.clientID.trimmingCharacters(in: .whitespacesAndNewlines) == clientID else {
                throw GoogleDriveError.destinationChanged
            }
            settings.googleDriveAccessToken = token.accessToken
            if let newRefresh = token.refreshToken, !newRefresh.isEmpty {
                settings.googleDriveRefreshToken = newRefresh
            }
            settings.googleDrive.tokenExpiresAt = Date().addingTimeInterval(TimeInterval(max(60, token.expiresIn - 60)))
            return token.accessToken
        }
        inflightTokenRefresh = (refreshKey, task)
        return try await task.value
    }

    @MainActor
    private static func fetchUserIdentity(accessToken: String, bindingID: UUID, settings: AppSettingsStore) async throws -> String {
        guard var comps = URLComponents(string: driveAboutEndpoint) else {
            throw GoogleDriveError.invalidResponse
        }
        comps.queryItems = [URLQueryItem(name: "fields", value: "user(displayName,emailAddress)")]
        guard let url = comps.url else { throw GoogleDriveError.invalidResponse }

        var req = URLRequest(url: url)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let session = settings.makeURLSession(timeout: 25)
        let (data, resp) = try await session.data(for: req)
        guard currentBinding(settings: settings) == bindingID else { throw GoogleDriveError.destinationChanged }
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let errDetail = parseGoogleError(from: data) ?? "无法验证账号信息"
            throw GoogleDriveError.tokenExchangeFailed(errDetail, status: (resp as? HTTPURLResponse)?.statusCode)
        }
        if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let user = json["user"] as? [String: Any] {
            let email = (user["emailAddress"] as? String) ?? ""
            let name = (user["displayName"] as? String) ?? ""
            if !email.isEmpty { settings.googleDrive.connectedEmail = email }
            if !name.isEmpty { settings.googleDrive.connectedDisplayName = name }
            if !email.isEmpty { return email }
            if !name.isEmpty { return name }
        }
        return "Google Drive"
    }

    @MainActor private static let folderResolver = DriveFolderResolver()

    @MainActor
    private static func ensureFolderID(
        for target: GoogleDriveDestination,
        accessToken: String,
        settings: AppSettingsStore
    ) async throws -> String {
        try assertCurrent(target, settings: settings)
        let session = settings.makeURLSession(timeout: 30)
        let cached = settings.googleDrive.cachedFolderID.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = try await folderResolver.resolve(target, cachedID: cached) { request in
            try assertCurrent(target, settings: settings)
            var request = request
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request)
            try assertCurrent(target, settings: settings)
            guard let http = response as? HTTPURLResponse else { throw GoogleDriveError.invalidResponse }
            return (http.statusCode, data)
        }
        try assertCurrent(target, settings: settings)
        if settings.googleDrive.cachedFolderID != id { settings.googleDrive.cachedFolderID = id }
        return id
    }

    private struct TokenResponse {
        let accessToken: String
        let refreshToken: String?
        let expiresIn: Int
    }

    @MainActor
    private static func requestToken(params: [String: String], settings: AppSettingsStore) async throws -> TokenResponse {
        guard let url = URL(string: tokenEndpoint) else {
            throw GoogleDriveError.invalidResponse
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = formEncodedBody(params)

        let session = settings.makeURLSession(timeout: 30)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw GoogleDriveError.invalidResponse
        }
        guard (200...299).contains(http.statusCode),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let accessToken = json["access_token"] as? String, !accessToken.isEmpty else {
            let errDetail = parseGoogleError(from: data) ?? "HTTP \(http.statusCode)"
            throw GoogleDriveError.tokenExchangeFailed(errDetail, status: http.statusCode)
        }
        let refresh = json["refresh_token"] as? String
        let expires = (json["expires_in"] as? Int) ?? 3600
        return TokenResponse(accessToken: accessToken, refreshToken: refresh, expiresIn: expires)
    }

    private static func formEncodedBody(_ params: [String: String]) -> Data {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=/?")
        let encoded = params.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }

    private static func parseGoogleError(from data: Data) -> String? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let desc = json["error_description"] as? String, !desc.isEmpty {
            return desc
        }
        if let errObj = json["error"] as? [String: Any], let msg = errObj["message"] as? String, !msg.isEmpty {
            return msg
        }
        if let errStr = json["error"] as? String, !errStr.isEmpty {
            return errStr
        }
        return nil
    }

    private static func generateCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URLEncode(Data(bytes))
    }

    private static func makeCodeChallenge(from verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
