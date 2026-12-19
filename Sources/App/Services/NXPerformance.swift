import Foundation

// Keep failures inside the same rolling window as successes. No URL, post ID,
// account name or free-form error message is accepted by this model.
struct NXPerformance {
    enum Metric: String, CaseIterable, Codable {
        case card = "进入首页到首张互动卡片"
        case detail = "打开详情到目标帖子可用"
        case restore = "返回到原帖位置确认"
        case scan = "页面增强扫描"
        case lookup = "点击到匹配视频"
        case tapToFirst = "网页点击到首帧就绪"
        case first = "播放器准备到首帧就绪"
        case seek = "手势跳转到播放器定位完成"
        case reuse = "打开前已预热的等待时长"
        case stall = "播放中等待后恢复"

        var tracksFailures: Bool { self == .card || self == .detail || self == .restore }
    }

    struct Summary: Encodable {
        let metric: Metric
        let successes: Int
        let failures: Int?
        let medianMs: Double?
        let p95Ms: Double?

        var line: String {
            var parts = ["\(successes) 次"]
            if let failures { parts.append("失败 \(failures) 次") }
            if let medianMs, let p95Ms {
                parts.append(String(format: "P50 %.1f ms · P95 %.1f ms", medianMs, p95Ms))
            }
            return parts.joined(separator: " · ")
        }
    }

    private var samples = [Metric: [Double?]]()
    private(set) var peakBytes: UInt64?
    private(set) var memorySamples = 0
    static let limit = 100

    mutating func record(_ metric: Metric, _ values: [Double]) {
        let valid = values.filter { $0.isFinite && (0...300_000).contains($0) }
        guard !valid.isEmpty else { return }
        samples[metric, default: []].append(contentsOf: valid.map(Optional.some))
        trim(metric)
    }

    mutating func fail(_ metric: Metric) {
        guard metric.tracksFailures else { return }
        samples[metric, default: []].append(nil)
        trim(metric)
    }

    private mutating func trim(_ metric: Metric) {
        let excess = (samples[metric]?.count ?? 0) - Self.limit
        if excess > 0 { samples[metric]?.removeFirst(excess) }
    }

    mutating func sampleMemory(_ bytes: UInt64) {
        guard bytes > 0 else { return }
        peakBytes = max(peakBytes ?? 0, bytes)
        memorySamples += 1
    }

    func summary(_ metric: Metric) -> Summary {
        let rows = samples[metric] ?? []
        let values = rows.compactMap { $0 }.sorted()
        let n = values.count
        return Summary(metric: metric, successes: n,
                       failures: metric.tracksFailures ? rows.count - n : nil,
                       medianMs: n == 0 ? nil : (values[(n - 1) / 2] + values[n / 2]) / 2,
                       p95Ms: n == 0 ? nil : values[Int(ceil(0.95 * Double(n))) - 1])
    }

    var summaries: [Summary] { Metric.allCases.map(summary) }
}

struct NXPerformanceReport: Encodable {
    let schemaVersion = 1
    let exportedAt = Date()
    let version: String
    let build: String
    let system: String
    let metrics: [NXPerformance.Summary]
    let appPeakResidentBytes: UInt64?
    let memorySamples: Int
    let videoTimeouts: [Int]
    let prewarmHits: Int
    let prewarmAttempts: Int
    let unusedPrewarms: Int

    func json() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    func text() -> String {
        var lines = ["NX \(version) (\(build)) · iOS \(system) · \(ISO8601DateFormatter().string(from: exportedAt))",
                     "每项最近 \(NXPerformance.limit) 次，P50 和 P95 仅统计成功样本，耗时单位为毫秒。"]
        if let bytes = appPeakResidentBytes {
            lines.append(String(format: "主应用常驻内存采样峰值 %.1f MiB · %d 次采样，不含网页子进程",
                                Double(bytes) / 1048576, memorySamples))
        }
        lines += metrics.map { "\($0.metric.rawValue) · \($0.line)" }
        lines.append("视频超时（匹配 / 首帧 / 卡顿） " + videoTimeouts.map(String.init).joined(separator: " / "))
        lines.append("视频预热命中 \(prewarmHits) / \(prewarmAttempts) · 未用释放 \(unusedPrewarms)")
        return lines.joined(separator: "\n")
    }
}
