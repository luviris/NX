import SwiftUI
import UIKit

/// Dedicated Download & Google Drive Upload History manager view.
/// Tracks active transfers with live MB/percentage progress, cancellation, one-tap retry, and status filtering.
struct TransferHistoryView: View {
    @ObservedObject var settings: AppSettingsStore
    @ObservedObject private var transferManager = TransferManager.shared
    var showDismissButton: Bool = true
    var onNeedGoogleDriveBinding: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var selectedFilter: TransferFilter = .all
    @State private var showClearConfirm: Bool = false
    @State private var clearOwner: UUID?
    @State private var showRetryConfirm = false
    @State private var pendingRetry: RetryConfirmation?

    private struct RetryConfirmation {
        let record: TransferRecord
        let message: String
        let destination: GoogleDriveDestination?
    }

    private enum TransferFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case legacy = "未归属（只读）"
        case active = "进行中"
        case drive = "Google Drive"
        case photos = "相册"
        case failed = "失败/取消"

        var id: String { rawValue }
    }

    private var accentColor: Color {
        settings.enhancements.themeAccent.color
    }

    private var filteredRecords: [TransferRecord] {
        transferManager.records.filter { rec in
            if selectedFilter == .legacy { return rec.ownerID == nil }
            guard rec.ownerID == settings.activeAccountID else { return false }
            switch selectedFilter {
            case .legacy: return false
            case .all: return true
            case .active: return rec.status.isActive
            case .drive: return rec.destination == .googleDrive
            case .photos: return rec.destination == .photoLibrary
            case .failed: return rec.status == .failed || rec.status == .cancelled
            }
        }
    }

    var body: some View {
        if showDismissButton {
            NavigationStack { content }
        } else {
            content
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            // Filter bar
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(TransferFilter.allCases.filter { $0 != .legacy || transferManager.records.contains(where: { $0.ownerID == nil }) }) { filter in
                        let selected = (selectedFilter == filter)
                        let activeCount = (filter == .active) ? transferManager.activeRecords(for: settings.activeAccountID).count : 0
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            selectedFilter = filter
                        } label: {
                            HStack(spacing: 4) {
                                Text(nxL(filter.rawValue))
                                if activeCount > 0 {
                                    Text("\(activeCount)")
                                        .font(.caption2.bold().monospacedDigit())
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(selected ? Color.white.opacity(0.24) : accentColor.opacity(0.18), in: Capsule())
                                }
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(selected ? accentColor : Color(.secondarySystemFill), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(activeCount > 0 ? nxLF("%@，%lld 项进行中", nxL(filter.rawValue), activeCount) : nxL(filter.rawValue))
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                        .accessibilityHint("筛选传输记录分类")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }

            if filteredRecords.isEmpty {
                NXUnavailableView(
                    selectedFilter == .all ? "暂无下载与上传记录" : "该分类下暂无记录",
                    systemImage: "arrow.down.circle",
                    description: Text("保存视频时会记录进度。系统后台任务可在下次打开 NX 时核对；登录媒体与 HLS 导出中断后可能需要重试。")
                )
            } else {
                List {
                    ForEach(filteredRecords) { record in
                        TransferRecordRow(
                            record: record,
                            accentColor: accentColor,
                            requiresFreshCookies: transferManager.requiresFreshCookies(for: record.id),
                            onCancel: {
                                guard record.ownerID == settings.activeAccountID else { return }
                                transferManager.cancel(recordID: record.id)
                            },
                            onRetry: { requestRetry(record) }
                        )
                        .swipeActions(edge: .trailing) {
                            if record.status != .saving && record.ownerID == settings.activeAccountID {
                                Button(role: .destructive) {
                                    guard record.ownerID == settings.activeAccountID else { return }
                                    transferManager.remove(recordID: record.id)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .nxOnChange(of: settings.activeAccountID) { _, _ in
            selectedFilter = .all
            showClearConfirm = false
            showRetryConfirm = false
            pendingRetry = nil
        }
        .navigationTitle("下载与传输记录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showDismissButton {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") { dismiss() }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if selectedFilter != .legacy && transferManager.visibleRecords(for: settings.activeAccountID).contains(where: { !$0.status.isActive }) {
                    Button("清空已结束") {
                        clearOwner = settings.activeAccountID
                        showClearConfirm = true
                    }
                    .font(.subheadline)
                }
            }
        }
        .confirmationDialog("清空当前账号已结束的传输记录？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清空已结束记录", role: .destructive) {
                if clearOwner == settings.activeAccountID { transferManager.clearFinished(for: settings.activeAccountID) }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("确认重新传输", isPresented: $showRetryConfirm, titleVisibility: .visible) {
            Button(pendingRetry?.record.issue == .duplicateUnknown ? "另存一份" : "继续重试") {
                guard let retry = pendingRetry else { return }
                pendingRetry = nil
                transferManager.retry(
                    record: retry.record, settings: settings, onNeedBinding: onNeedGoogleDriveBinding,
                    confirmed: true, confirmedDestination: retry.destination
                )
            }
            Button("取消", role: .cancel) { pendingRetry = nil }
        } message: {
            if let pendingRetry { Text(pendingRetry.message) }
        }
    }

    private func requestRetry(_ record: TransferRecord) {
        if let message = transferManager.retryConfirmation(for: record, settings: settings) {
            let destination = record.destination == .googleDrive ? GoogleDriveService.captureDestination(settings: settings) : nil
            let target: String
            if let destination {
                let email = settings.googleDrive.connectedEmail
                target = "\n\(email.isEmpty ? "当前云盘" : email) / \(destination.displayFolder)"
            } else {
                target = ""
            }
            pendingRetry = RetryConfirmation(record: record, message: message + target, destination: destination)
            showRetryConfirm = true
        } else {
            transferManager.retry(record: record, settings: settings, onNeedBinding: onNeedGoogleDriveBinding)
        }
    }
}

private struct TransferRecordRow: View {
    let record: TransferRecord
    let accentColor: Color
    let requiresFreshCookies: Bool
    let onCancel: () -> Void
    let onRetry: () -> Void

    private var isPhotoPermissionFailure: Bool {
        record.status == .failed && record.destination == .photoLibrary && record.stageLabel == "权限不足"
    }

    private var statusTint: Color {
        switch record.status {
        case .downloading, .uploading, .saving:
            return accentColor
        case .completed, .skippedDuplicate:
            return Color.green
        case .cancelled:
            return Color.orange
        case .failed:
            return Color.red
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: record.destination.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(statusTint)
                    .frame(width: 32, height: 32)
                    .background(statusTint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(record.transferSummary)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(record.fileName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)

                    if !record.title.isEmpty && record.title != record.fileName {
                        Text(record.title)
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 6) {
                        if !record.targetFolder.isEmpty && record.destination == .googleDrive {
                            Text(record.targetFolder)
                                .font(.caption2)
                                .foregroundStyle(Color.secondary)
                                .lineLimit(1)
                            Text("·")
                                .font(.caption2)
                                .foregroundStyle(Color.secondary)
                        }
                        Text(record.updatedAt, style: .relative)
                            .font(.caption2)
                            .foregroundStyle(Color.secondary)
                    }
                }

                Spacer(minLength: 4)

                Text(record.waiting == nil ? nxL(record.status.rawValue) : nxL("排队中"))
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(statusTint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(statusTint.opacity(0.13), in: Capsule())
                    .accessibilityLabel(nxLF("状态：%@", record.waiting == nil ? nxL(record.status.rawValue) : nxL("排队中")))
            }

            if !record.status.isActive && (record.status == .failed || record.status == .cancelled) && requiresFreshCookies {
                HStack(spacing: 6) {
                    Image(systemName: "key.fill")
                        .font(.caption2)
                        .accessibilityHidden(true)
                    Text("此视频依赖原页面登录凭据，请重新打开原视频再保存。")
                        .font(.caption2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(Color.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if record.status.isActive {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(record.stageLabel)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.primary)
                        if let bytesText = record.formattedBytesProgress {
                            Text("(\(bytesText))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(Color.secondary)
                        }
                        Spacer()
                        if record.totalBytes > 0 || record.progress > 0 {
                            Text(record.progressLabel)
                                .font(.caption2.monospacedDigit().weight(.bold))
                                .foregroundStyle(accentColor)
                        } else {
                            Text(record.progressLabel)
                                .font(.caption2)
                                .foregroundStyle(Color.secondary)
                        }
                    }

                    HStack(spacing: 10) {
                        if record.totalBytes > 0 || record.progress > 0 {
                            ProgressView(value: min(1.0, max(0.0, record.progress)), total: 1.0)
                                .tint(accentColor)
                        } else {
                            ProgressView()
                                .progressViewStyle(.linear)
                                .tint(accentColor)
                        }

                        if record.ownerID != nil && record.status != .saving {
                            Button("取消", action: onCancel)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.red)
                                .buttonStyle(.borderless)
                                .accessibilityLabel("取消传输 \(record.fileName)")
                        }
                    }
                }
            } else {
                HStack(spacing: 10) {
                    if let err = record.errorMessage, !err.isEmpty {
                        Text(err)
                            .font(.caption2)
                            .foregroundStyle(Color.red)
                            .lineLimit(2)
                    } else if let bytesText = record.formattedBytesProgress {
                        Text("\(record.stageLabel) · \(bytesText)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Color.secondary)
                    } else {
                        Text(record.stageLabel)
                            .font(.caption2)
                            .foregroundStyle(Color.secondary)
                    }

                    Spacer()

                    if isPhotoPermissionFailure {
                        Button("前往设置") {
                            MediaSaver.openSystemSettings()
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .accessibilityLabel("前往系统设置开启相册权限")
                    } else if record.ownerID != nil && (record.status == .failed || record.status == .cancelled) && !requiresFreshCookies {
                        Button(record.issue == .duplicateUnknown ? "另存" : "重试", action: onRetry)
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .accessibilityLabel("\(record.issue == .duplicateUnknown ? "另存" : "重试") \(record.fileName)")
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            if record.ownerID != nil && !record.sourceURL.isEmpty {
                Button {
                    UIPasteboard.general.string = record.sourceURL
                } label: {
                    Label("复制视频源链接", systemImage: "link")
                }
            }
            if record.ownerID != nil && (record.status == .failed || record.status == .cancelled) {
                Button(action: onRetry) {
                    Label("重新下载/上传", systemImage: "arrow.clockwise")
                }
            }
        }
    }
}
