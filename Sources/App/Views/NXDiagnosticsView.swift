import SwiftUI
import UniformTypeIdentifiers

struct NXDiagnosticsView: View {
    @ObservedObject var settings: AppSettingsStore
    @ObservedObject private var log = NXDiagnostics.shared
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var onlyIssues = true
    @State private var confirmClear = false
    @State private var preparedBundleJSON: String?
    @State private var showBundleShare = false

    var body: some View {
        let issues = log.events.filter(\.isIssue)
        Form {
            Section {
                Toggle("记录本机诊断日志", isOn: $log.enabled)
                if log.enabled {
                    Toggle("跨启动保留诊断日志", isOn: $log.persistAcrossLaunches)
                }
            } footer: {
                Text(log.persistAcrossLaunches
                     ? "最近 \(NXDiagnostics.limit) 条脱敏事件会不参与备份地保存在本机，重启后仍可导出排查闪退或冷启动问题。关闭开关或清空日志会立即删除磁盘文件，不会自动上传。"
                     : "仅在内存保留最近 \(NXDiagnostics.limit) 条记录。关闭、切换账号或退出进程后清空。不会自动上传。")
            }
            if log.enabled {
                Section {
                    LabeledContent("已记录", value: "\(log.events.count) 条")
                    LabeledContent("错误与警告", value: "\(issues.count) 条")
                    if typeSize.isAccessibilitySize {
                        scope.pickerStyle(.menu)
                    } else {
                        scope.pickerStyle(.segmented)
                    }
                    NavigationLink {
                        DiagnosticPreview(report: snapshot())
                    } label: {
                        Label("预览与导出日志", systemImage: "square.and.arrow.up")
                    }
                    .disabled(onlyIssues ? issues.isEmpty : log.events.isEmpty)
                    if !log.events.isEmpty {
                        Button {
                            if let text = try? snapshot(forceAll: true).json() {
                                preparedBundleJSON = text
                                showBundleShare = true
                            }
                        } label: {
                            Label("一键导出完整诊断包（JSON）", systemImage: "shippingbox")
                        }
                        .accessibilityIdentifier("diagnostics.exportBundle")
                    }
                } header: {
                    Text(log.persistAcrossLaunches ? "已保留记录" : "本次运行")
                } footer: {
                    if log.events.isEmpty {
                        Text("请返回出错页面复现问题，再回到这里查看。")
                    } else if onlyIssues && issues.isEmpty {
                        Text("尚未记录到异常，可选择“全部记录”查看过程。")
                    } else {
                        Text("异常相关会保留同一次操作的前后步骤。报告含版本、系统和网络状态，不含账号、密钥、链接、帖子或消息正文。")
                    }
                }

                if !issues.isEmpty {
                    Section {
                        ForEach(log.recentIssues, id: \.operation) { event in
                            NavigationLink {
                                DiagnosticPreview(report: snapshot(operation: event.operation))
                            } label: {
                                DiagnosticIssueRow(event: event)
                                    .accessibilityElement(children: .combine)
                                    .accessibilityHint("查看此操作的摘要和事件明细")
                            }
                        }
                    } header: {
                        Text("最近的错误与警告")
                    } footer: {
                        Text("点选一项可单独查看和导出这次操作的记录。")
                    }
                }
                Section {
                    Button("清空本次日志", role: .destructive) { confirmClear = true }
                        .accessibilityHint("将先询问是否清空，已导出的文件不会删除")
                        .disabled(log.events.isEmpty)
                        .confirmationDialog("清空本次诊断日志？", isPresented: $confirmClear, titleVisibility: .visible) {
                            Button("清空", role: .destructive) { log.clear() }
                            Button("取消", role: .cancel) {}
                        }
                }
            }
        }
        .navigationTitle(nxL(NXSetting.diagnostics.rawValue))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showBundleShare) {
            if let text = preparedBundleJSON {
                NavigationStack {
                    ScrollView {
                        Text(text)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                    .navigationTitle("NX 诊断包（JSON）")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("完成") { showBundleShare = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            ShareLink(item: text, preview: SharePreview("NX 诊断包（\(log.events.count) 条）"))
                        }
                    }
                }
            }
        }
    }

    private var scope: some View {
        Picker("导出范围", selection: $onlyIssues) {
            Text("异常相关").tag(true)
            Text("全部记录").tag(false)
        }
    }

    private func snapshot(operation: Int? = nil, forceAll: Bool = false) -> NXDiagnosticReport {
        log.report(onlyIssues: !forceAll && (onlyIssues || operation != nil), operation: operation, context: .init(
            version: NXBuildInfo.version, build: NXBuildInfo.build, systemVersion: UIDevice.current.systemVersion,
            proxyEnabled: settings.proxy.isEnabled, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
            nativePlayback: settings.enhancements.useNativeVideoPlayer, network: log.network
        ))
    }
}

private struct DiagnosticIssueRow: View {
    let event: NXDiagnostics.Event

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("\(event.area.rawValue) · \(event.step.rawValue)",
                  systemImage: event.level == .failure ? "xmark.circle" : "exclamationmark.triangle")
                .foregroundStyle(event.level == .failure ? Color.red : .orange)
            if let hint = event.hint { Text(hint).font(.subheadline) }
            Text("#\(event.operation) · \(event.time.formatted(date: .omitted, time: .standard)) · \(event.elapsedMs) ms")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            if let status = event.http { Text("HTTP \(status)").font(.caption.monospaced()) }
            if let code = event.serviceCode { Text(verbatim: "服务错误码 \(code)").font(.caption.monospaced()) }
            if !event.errors.isEmpty {
                Text(verbatim: event.errors.map { "\($0.domain) \($0.code)" }.joined(separator: " ← "))
                    .font(.caption.monospaced())
            }
        }
    }
}

struct LogFile: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText, .json]
    let data: Data

    init(_ text: String) { data = Data(text.utf8) }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// Freeze the preview so new events can never silently change the exported file.
private struct DiagnosticPreview: View {
    @State private var report: NXDiagnosticReport
    @State private var useJSON = false
    @State private var exporting = false
    @State private var notice = ""
    @Environment(\.dynamicTypeSize) private var typeSize

    init(report: NXDiagnosticReport) { _report = State(initialValue: report) }

    private func controls(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("格式", selection: $useJSON) {
                Text("文本").tag(false)
                Text("JSON").tag(true)
            }
            .pickerStyle(.segmented)
            .nxOnChange(of: useJSON) { _, _ in notice = "" }
            let actions = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(spacing: 10))
            actions {
                Text("\(report.events.count) 条记录").foregroundStyle(.secondary)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                ShareLink(item: text) {
                    Label("分享", systemImage: "square.and.arrow.up").frame(minHeight: 44)
                }.accessibilityLabel(useJSON ? "分享 JSON 日志" : "分享日志文本")
                Button("存储到文件") { exporting = true }
                    .buttonStyle(.borderedProminent)
                    .accessibilityHint(useJSON ? "保存 JSON 文件" : "保存文本文件")
            }
            .font(.subheadline)
            if !notice.isEmpty { Text(notice).font(.footnote) }
        }
    }

    var body: some View {
        let text = useJSON ? try? report.json() : report.text()
        Group {
            if let text {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if typeSize.isAccessibilitySize { controls(text) }
                        Text(verbatim: text)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .safeAreaInset(edge: .top, spacing: 12) {
                    if !typeSize.isAccessibilitySize {
                        controls(text).background(.background)
                    }
                }
                .fileExporter(isPresented: $exporting, document: LogFile(text),
                              contentType: useJSON ? .json : .plainText,
                              defaultFilename: "NX-log-\(Int(report.exportedAt.timeIntervalSince1970))") { result in
                    switch result {
                    case .success: notice = "已导出日志"
                    case .failure: notice = "未能保存，请检查存储空间或更换位置。"
                    }
                }
            } else {
                NXUnavailableView("无法生成 JSON", systemImage: "doc.badge.ellipsis")
            }
        }
        .padding()
        .navigationTitle(report.operation.map { "操作 #\($0) · 日志预览" } ?? "日志预览")
        .navigationBarTitleDisplayMode(.inline)
    }
}
