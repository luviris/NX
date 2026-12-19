import SwiftUI
import UIKit
import WebKit

struct TranslationSheetView: View {
    let request: TranslationRequest
    @ObservedObject var settings: AppSettingsStore

    @Environment(\.dismiss) private var dismiss
    @State private var translatedText: String = ""
    @State private var errorMessage: String?
    @State private var isLoading: Bool = true
    @State private var copied: Bool = false
    @State private var translationTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Label(
                            settings.translation.displayName,
                            systemImage: "sparkles"
                        )
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                        Spacer()
                        Text("目标语言：\(settings.translation.targetLanguage)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("译文")
                            .font(.subheadline.bold())
                            .foregroundStyle(settings.enhancements.themeAccent.color)

                        if isLoading && translatedText.isEmpty {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("正在翻译…")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 12)
                        } else if let errorMessage {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(errorMessage)
                                    .font(.subheadline)
                                    .foregroundStyle(.red)
                                FreeTranslationPageButton(text: request.originalText, settings: settings)
                                HStack(spacing: 10) {
                                    Button("重试") {
                                        startTranslation(bypassCache: true)
                                    }
                                    .buttonStyle(.bordered)
                                    if settings.translation.provider == .googleTranslate {
                                        Button("改用微软必应翻译") {
                                            settings.selectProvider(.bingTranslate)
                                            startTranslation(bypassCache: true)
                                        }
                                        .buttonStyle(.borderedProminent)
                                    }
                                }
                            }
                        } else {
                            Text(translatedText)
                                .font(.body)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )

                    VStack(alignment: .leading, spacing: 8) {
                        Text("原文")
                            .font(.subheadline.bold())
                            .foregroundStyle(.secondary)
                        Text(request.originalText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                    )
                }
                .padding(16)
            }
            .navigationTitle("翻译")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = translatedText
                        copied = true
                    } label: {
                        Label(copied ? "已复制" : "复制译文", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .disabled(translatedText.isEmpty)
                }
            }
            .onAppear {
                startTranslation(bypassCache: false)
            }
            .onDisappear {
                translationTask?.cancel()
                translationTask = nil
            }
        }
    }

    private func startTranslation(bypassCache: Bool) {
        translationTask?.cancel()
        translationTask = Task {
            await runTranslation(bypassCache: bypassCache)
        }
    }

    private func runTranslation(bypassCache: Bool) async {
        isLoading = true
        translatedText = ""
        errorMessage = nil
        copied = false
        do {
            translatedText = try await AITranslationService.translateStream(
                text: request.originalText,
                settings: settings,
                bypassCache: bypassCache
            ) { partial in
                translatedText = partial
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

/// Offered only after a failed free web translation request. Text enters the provider
/// page URL only after an explicit native tap. No X data store, script bridge or history is shared.
struct FreeTranslationPageButton: View {
    let text: String
    let settings: AppSettingsStore
    @State private var presented = false
    @State private var part = 0
    @State private var failed = false

    private var provider: AIProvider { settings.translation.provider }

    private var buttonTitle: String {
        provider == .bingTranslate ? "用必应翻译网页版查看" : "用谷歌翻译网页版查看"
    }

    private var sheetTitle: String {
        provider == .bingTranslate ? "必应翻译网页版" : "谷歌翻译网页版"
    }

    private var unavailableTitle: String {
        provider == .bingTranslate ? "暂时无法载入必应翻译" : "暂时无法载入谷歌翻译"
    }

    private func fallbackURL(for chunk: String) -> URL? {
        switch provider {
        case .bingTranslate:
            return BingTranslate.page(text: chunk, target: settings.translation.targetLanguage)
        case .googleTranslate:
            return GoogleTranslate.page(text: chunk, target: settings.translation.targetLanguage)
        default:
            return nil
        }
    }

    var body: some View {
        if provider.hasWebFallbackPage {
            Button(buttonTitle) {
                part = 0
                failed = false
                presented = true
            }
            .sheet(isPresented: $presented) {
                let parts = GoogleTranslate.chunks(text)
                NavigationStack {
                    VStack {
                        if parts.count > 1 {
                            Picker("原文分段", selection: $part) {
                                ForEach(parts.indices, id: \.self) { i in
                                    Text("第 \(i + 1) 段").tag(i)
                                }
                            }
                            .onChange(of: part) { _, _ in failed = false }
                        }
                        if failed || !parts.indices.contains(part) {
                            ContentUnavailableView(unavailableTitle, systemImage: "network.slash")
                            Button("重新加载") { failed = false }
                        } else if let url = fallbackURL(for: parts[part]) {
                            FreeTranslationWebPage(url: url, settings: settings, failed: $failed)
                                .id(part)
                        }
                    }
                    .navigationTitle(sheetTitle)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { presented = false }
                        }
                    }
                }
            }
        }
    }
}

private struct FreeTranslationWebPage: UIViewRepresentable {
    let url: URL
    let settings: AppSettingsStore
    @Binding var failed: Bool

    func makeCoordinator() -> Delegate { Delegate(failed: $failed) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        ProxyManager.apply(to: config.websiteDataStore, settings: settings.proxy, password: settings.proxyPassword)
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Delegate) {
        view.navigationDelegate = nil
        view.stopLoading()
    }

    final class Delegate: NSObject, WKNavigationDelegate {
        let failed: Binding<Bool>
        init(failed: Binding<Bool>) { self.failed = failed }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { failed.wrappedValue = true }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            self.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
        }
    }
}
