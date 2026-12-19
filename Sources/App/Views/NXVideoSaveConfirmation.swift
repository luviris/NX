import SwiftUI

enum NXVideoSaveTarget {
    case album
    case drive(GoogleDriveDestination)

    var destination: TransferDestination {
        switch self {
        case .album: return .photoLibrary
        case .drive: return .googleDrive
        }
    }
}

/// Only the confirmed selection may be submitted. Never fall back to another destination.
struct NXVideoSavePrompt<Selection> {
    let selection: Selection
    let target: NXVideoSaveTarget
    let subject: String
    private let owner: UUID
    private let session: UUID
    private let email: String

    @MainActor
    init(_ selection: Selection, target: NXVideoSaveTarget, subject: String, settings: AppSettingsStore) {
        self.selection = selection
        self.target = target
        self.subject = subject
        owner = settings.activeAccountID
        session = settings.accountSessionGeneration
        email = settings.googleDrive.connectedEmail
    }

    @MainActor
    func isCurrent(_ settings: AppSettingsStore) -> Bool {
        guard settings.activeAccountID == owner, settings.accountSessionGeneration == session else { return false }
        switch target {
        case .album:
            return true
        case .drive(let destination):
            return email == settings.googleDrive.connectedEmail &&
                GoogleDriveService.isCurrent(destination, settings: settings)
        }
    }

    var title: String { target.destination.actionTitle + "？" }

    var actionTitle: String {
        switch target {
        case .album: return "确认下载"
        case .drive: return "确认上传"
        }
    }

    var message: String {
        switch target {
        case .album:
            return "将\(subject)保存到这台设备的系统相册。"
        case .drive(let destination):
            let account = email.isEmpty ? "当前绑定的账号（未提供邮箱）" : email
            return "将\(subject)上传到以下位置。\n\n账号  \(account)\n文件夹  \(destination.displayFolder)"
        }
    }
}

extension View {
    /// Present on the hosting view, not the transient menu or its auto-hiding controls.
    @MainActor
    func videoSaveConfirmation<Selection>(
        _ pending: Binding<NXVideoSavePrompt<Selection>?>,
        confirm: @escaping @MainActor (NXVideoSavePrompt<Selection>) -> Void
    ) -> some View {
        let presented = Binding<Bool>(
            get: { pending.wrappedValue != nil },
            set: { if !$0 { pending.wrappedValue = nil } }
        )
        return background(
            Color.clear.alert(pending.wrappedValue?.title ?? "", isPresented: presented, presenting: pending.wrappedValue) { prompt in
                Button("取消", role: .cancel) { pending.wrappedValue = nil }
                Button(prompt.actionTitle) {
                    pending.wrappedValue = nil
                    confirm(prompt)
                }
            } message: { prompt in
                Text(prompt.message)
            }
        )
    }
}
