import SwiftUI
import UIKit
import Vision

struct NXReviewSource: Identifiable {
    let id = UUID()
    var text = ""
    var image: UIImage? = nil
}

struct NXReviewView: View {
    let source: NXReviewSource
    @ObservedObject var settings: AppSettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var output = ""
    @State private var error = ""
    @State private var busy = false
    @State private var job: Task<Void,Never>?
    @State private var revision = UUID()
    @State private var summary = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text:$text).frame(minHeight:146).disabled(busy)
                    if !text.isEmpty {
                        Button("复制原文") { UIPasteboard.general.string = text }
                    }
                } header: { Text(source.image == nil ? "当前页摘录 · 可修改" : "设备端识别结果 · 可修改") } footer: {
                    Text(source.image == nil ? "含原帖和本页已加载的最多 11 条相关内容，可能包含其他推荐。请删去无关或不宜发送的文字。" : "识别在本机运行。只有点击发送后才会将上方文字交给翻译服务，图片不会发送。")
                }
                Section {
                    HStack {
                        Button("发送并翻译") { start(false) }
                        Spacer()
                        if settings.translation.provider.supportsSummary {
                            Button("发送并总结") { start(true) }
                        }
                    }.buttonStyle(.bordered).disabled(busy || text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || text.count > 10000)
                    if busy {
                        ProgressView()
                        if job != nil { Button("取消请求") { stop() } }
                    }
                } footer: {
                    Text(!settings.translation.provider.requiresAPIKey
                         ? "文字将发送给\(settings.translation.provider.displayName)，最多 10000 字。如需摘要，请在翻译设置中选择 AI 模型。"
                         : "收件服务为 \(settings.translation.displayName)。最多 10000 字，可能产生服务费用。")
                }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                if !output.isEmpty {
                    Section(summary ? "AI 摘要" : "译文") {
                        Text(output).textSelection(.enabled)
                        Button("复制结果") { UIPasteboard.general.string = output }
                        ShareLink(item:output)
                    }
                }
            }.navigationTitle(source.image == nil ? "阅读摘录" : "识别图片文字")
             .navigationBarTitleDisplayMode(.inline)
             .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } } }
        }
        .task {
            text = source.text
            guard let data = source.image?.jpegData(compressionQuality:0.92) else { return }
            busy = true
            let result = await Task.detached(priority:.userInitiated) { () -> String in
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.automaticallyDetectsLanguage = true
                do { try VNImageRequestHandler(data:data, options:[:]).perform([request]) }
                catch { return "" }
                return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator:"\n")
            }.value
            guard !Task.isCancelled else { return }
            busy = false
            text = result
            if result.isEmpty { error = "未识别到文字，可手动输入。" }
        }
        .onDisappear { stop() }
        .nxOnChange(of:settings.activeAccountID) { _,_ in stop(); dismiss() }
    }
    private func stop() {
        revision = UUID()
        job?.cancel()
        job = nil
        busy = false
    }
    private func start(_ summarize: Bool) {
        stop()
        output = ""
        error = ""
        busy = true
        summary = summarize
        let input = text
        let current = revision
        let session = settings.accountSessionGeneration
        let service = settings.translation
        job = Task { @MainActor in
            guard !Task.isCancelled, session == settings.accountSessionGeneration, service == settings.translation else {
                if revision == current { busy = false; job = nil }
                return
            }
            do {
                let result: String
                if summarize { result = try await AITranslationService.summarize(input,settings:settings) }
                else { result = try await AITranslationService.translate(text:input,settings:settings) }
                guard !Task.isCancelled, revision == current, session == settings.accountSessionGeneration else { return }
                output = result
            } catch {
                guard !Task.isCancelled, revision == current else { return }
                self.error = error.localizedDescription
            }
            busy = false
            job = nil
        }
    }
}
