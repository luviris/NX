import SwiftUI

/// Per-process aggregate samples only. Never retain URLs, titles or account identifiers.
@MainActor
final class NXTimings: ObservableObject {
    static let shared = NXTimings()
    @Published var enabled = false {
        didSet {
            guard enabled != oldValue else { return }
            memoryTask?.cancel()
            if enabled { startMemorySampling() } else { clear() }
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }
    static let changed = Notification.Name("NX.timings.changed")
    typealias Metric = NXPerformance.Metric
    @Published private(set) var performance = NXPerformance()
    private(set) var generation = 0
    private var memoryTask: Task<Void, Never>?

    func record(_ metric: Metric, _ milliseconds: Double) {
        guard enabled else { return }
        performance.record(metric, [milliseconds])
    }

    func recordScans(_ values: [Double]) {
        guard enabled else { return }
        performance.record(.scan, Array(values.prefix(20)))
    }

    func recordReading(_ metric: Metric, _ milliseconds: Double?, failed: Bool) {
        guard enabled, metric.tracksFailures else { return }
        if failed { performance.fail(metric) }
        else if let milliseconds { record(metric, milliseconds) }
    }

    private func startMemorySampling() {
        memoryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                if UIApplication.shared.applicationState == .active {
                    var info = mach_task_basic_info_data_t()
                    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
                    let result = withUnsafeMutablePointer(to: &info) { pointer in
                        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
                        }
                    }
                    if result == KERN_SUCCESS { self?.performance.sampleMemory(info.resident_size) }
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    func report() -> NXPerformanceReport {
        NXPerformanceReport(version: NXBuildInfo.version, build: NXBuildInfo.build,
            system: UIDevice.current.systemVersion, metrics: performance.summaries,
            appPeakResidentBytes: performance.peakBytes, memorySamples: performance.memorySamples,
            videoTimeouts: [Timeout.lookup, .startup, .stall].map { reason in timeouts.filter { $0 == reason }.count },
            prewarmHits: predictions.filter { $0 != .launch }.count, prewarmAttempts: predictions.count,
            unusedPrewarms: unused.count)
    }

    @Published private(set) var predictions: [VideoWarmSource] = []
    @Published private(set) var unused: [VideoWarmSource] = []
    enum Timeout { case lookup, startup, stall }
    @Published private(set) var timeouts: [Timeout] = []
    func recordPrediction(_ source: VideoWarmSource?) {
        guard enabled else { return }
        predictions = Array((predictions + [source ?? .launch]).suffix(100))
    }
    func recordUnused(_ source: VideoWarmSource) {
        guard enabled, source != .launch else { return }
        unused = Array((unused + [source]).suffix(100))
    }
    func recordTimeout(_ reason: Timeout) {
        guard enabled else { return }
        timeouts = Array((timeouts + [reason]).suffix(100))
    }
    func clear() {
        generation &+= 1
        performance = NXPerformance()
        predictions.removeAll()
        unused.removeAll()
        timeouts.removeAll()
        if enabled { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }
}

struct NXTimingView: View {
    @ObservedObject private var meter = NXTimings.shared
    @State private var file: LogFile?
    @State private var exporting = false
    @State private var useJSON = false
    @State private var notice = ""

    private func export(json: Bool) {
        let report = meter.report()
        do {
            let data = json ? try report.json() : report.text()
            file = LogFile(data)
            useJSON = json
            notice = ""
            exporting = true
        } catch { notice = "无法生成性能报告" }
    }

    var body: some View {
        Form {
            Section {
                Toggle("本次运行记录耗时", isOn: $meter.enabled)
            } footer: {
                Text("默认关闭。每项仅在内存保留最近 100 次测量。关闭、切换账号或重启即清除。开启后，从其他页面返回首页可测首张卡片。导出只包含汇总结果和版本信息。")
            }
            if !meter.predictions.isEmpty {
                let hits = meter.predictions.filter { $0 != .launch }.count
                let total = meter.predictions.count
                LabeledContent("播放命中提前预热", value: "\(hits) / \(total) · \(hits * 100 / total)%")
                Text("按首次触发来源统计，点击后才创建的条目不计入命中。").font(.caption)
            }
            if !meter.predictions.isEmpty || !meter.unused.isEmpty {
                ForEach([VideoWarmSource.viewport, .touch], id: \.rawValue) { source in
                    let hits = meter.predictions.filter { $0 == source }.count
                    let unused = meter.unused.filter { $0 == source }.count
                    LabeledContent(source == .viewport ? "滚动预热" : "按下预热", value: "取用 \(hits) · 未用释放 \(unused)")
                }
            }
            if !meter.timeouts.isEmpty {
                let counts = meter.timeouts
                LabeledContent("超时（匹配 / 首帧 / 卡顿）",
                               value: "\(counts.filter { $0 == .lookup }.count) / \(counts.filter { $0 == .startup }.count) / \(counts.filter { $0 == .stall }.count)")
            }
            Section("耗时统计") {
                ForEach(meter.performance.summaries, id: \.metric) { row in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(row.metric.rawValue)
                        Text(row.successes + (row.failures ?? 0) == 0 ? "暂无样本" : row.line)
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Section {
                if let peak = meter.performance.peakBytes {
                    LabeledContent("主应用内存峰值", value: String(format: "%.1f MiB", Double(peak) / 1048576))
                }
                Menu("导出性能报告") {
                    Button("文本") { export(json: false) }
                    Button("JSON") { export(json: true) }
                }
                .disabled(!meter.enabled)
                if !notice.isEmpty { Text(notice).font(.footnote) }
                Button("清空样本", role: .destructive) { meter.clear(); notice = "" }
            } footer: {
                Text("首页和详情从进入页面起计时，15 秒未就绪记为失败。回位耗时含布局校正。P50 和 P95 只统计成功样本。页面扫描每 20 次汇总，主应用常驻内存每 2 秒采样，不含网页子进程。")
            }
        }.navigationTitle("本机性能测量")
        .fileExporter(isPresented: $exporting, document: file, contentType: useJSON ? .json : .plainText,
                      defaultFilename: "NX-performance-\(Int(Date().timeIntervalSince1970))") { result in
            switch result {
            case .success: notice = "已导出性能报告"
            case .failure: notice = "未能保存，请检查可用空间或更换位置。"
            }
            file = nil
        }
    }
}
