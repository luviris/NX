import SwiftUI
import WebKit

/// Only mounted for an explicit handoff to X. No bridge, injected scripts or DOM reads.
struct ReaderXConfirmationPage: UIViewRepresentable {
    @EnvironmentObject private var settings: AppSettingsStore
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = settings.activeWebsiteDataStore()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let view = WKWebView(frame: .zero, configuration: config)
        var agent = XWebUserAgent(
            systemVersion: UIDevice.current.systemVersion,
            isPad: UIDevice.current.userInterfaceIdiom == .pad
        )
        view.customUserAgent = agent.value(for: url)
        view.allowsBackForwardNavigationGestures = true
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        if url.scheme == "https", let host = url.host?.lowercased(),
           host == "x.com" || host.hasSuffix(".x.com") || host == "twitter.com" || host.hasSuffix(".twitter.com") {
            view.load(URLRequest(url: url))
        }
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.stopLoading()
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil, let target = navigationAction.request.url,
               target.scheme?.lowercased() == "https" {
                webView.load(navigationAction.request)
            }
            return nil
        }
    }
}

/// Determines whether X session cookies already exist before mounting the login/verification WebView.
struct ReaderXLoginHost: View {
    let dataStore: WKWebsiteDataStore
    var verifySession: (@MainActor () async -> Bool)? = nil
    var prepareAuthenticated: (@MainActor () async -> Void)? = nil
    let onAuthenticated: @MainActor () -> Void
    @State private var hasExistingSession: Bool?

    var body: some View {
        Group {
            if let hasExistingSession {
                ReaderXLoginSheet(
                    dataStore: dataStore,
                    hasExistingSession: hasExistingSession,
                    verifySession: verifySession,
                    prepareAuthenticated: prepareAuthenticated,
                    onAuthenticated: onAuthenticated
                )
            } else {
                ProgressView("正在检查登录状态")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task {
                        var cookies = await withCheckedContinuation { continuation in
                            dataStore.httpCookieStore.getAllCookies { items in
                                continuation.resume(returning: items)
                            }
                        }
                        if cookies.isEmpty {
                            try? await Task.sleep(nanoseconds: 120_000_000)
                            cookies = await withCheckedContinuation { continuation in
                                dataStore.httpCookieStore.getAllCookies { items in
                                    continuation.resume(returning: items)
                                }
                            }
                        }
                        hasExistingSession = ReaderXWebCookieSelection.sessionCookies(from: cookies) != nil
                    }
            }
        }
    }
}

/// On-demand standalone login and session verification sheet for Native Reader.
/// Destroys its WKWebView on dismiss; no injected scripts, JS bridges or DOM reads.
struct ReaderXLoginSheet: View {
    let dataStore: WKWebsiteDataStore
    let hasExistingSession: Bool
    var verifySession: (@MainActor () async -> Bool)? = nil
    var prepareAuthenticated: (@MainActor () async -> Void)? = nil
    let onAuthenticated: @MainActor () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isLoading = true
    @State private var verifying = false
    @State private var sessionDetected = false
    @State private var statusHint: String?
    @State private var loadError: String?
    @State private var reloadToken = UUID()
    @State private var completed = false

    private var initialURL: URL {
        URL(string: hasExistingSession ? "https://x.com/home" : "https://x.com/i/flow/login")
            ?? URL(fileURLWithPath: "/")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let statusHint {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.orange)
                        Text(statusHint)
                            .font(.footnote)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .accessibilityIdentifier("reader.login.hint")
                    Divider()
                }
                if let loadError {
                    HStack(spacing: 8) {
                        Image(systemName: "wifi.exclamationmark")
                            .foregroundStyle(.red)
                        Text(loadError)
                            .font(.footnote)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                        Button("重试") {
                            self.loadError = nil
                            reloadToken = UUID()
                        }
                        .font(.footnote.weight(.semibold))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color(uiColor: .secondarySystemBackground))
                    Divider()
                }
                ZStack {
                    ReaderXLoginWebView(
                        dataStore: dataStore,
                        initialURL: initialURL,
                        reloadToken: reloadToken,
                        isLoading: $isLoading,
                        onPageFinished: { url in
                            loadError = nil
                            Task { @MainActor in
                                await inspectSession(at: url)
                            }
                        },
                        onLoadFailed: { message in
                            loadError = message
                        }
                    )
                    if isLoading || verifying {
                        ProgressView(verifying ? "正在核验登录状态…" : "")
                            .padding(14)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            .navigationTitle(hasExistingSession ? "验证 X 会话" : "登录 X 账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .accessibilityIdentifier("reader.login.cancel")
                }
                ToolbarItemGroup(placement: .confirmationAction) {
                    Button {
                        statusHint = nil
                        reloadToken = UUID()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("重新加载")
                    Button("完成") {
                        Task { @MainActor in
                            await verifyAndComplete()
                        }
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("reader.login.done")
                }
            }
        }
        .interactiveDismissDisabled(false)
    }

    @MainActor
    private func inspectSession(at url: URL?) async {
        let valid = await hasValidCookies()
        sessionDetected = valid
        if valid { statusHint = nil }
        guard !hasExistingSession, valid, Self.isAuthenticatedHome(url) else { return }
        await finishAuthenticated()
    }

    @MainActor
    private func verifyAndComplete() async {
        guard !verifying else { return }
        guard await hasValidCookies() else {
            statusHint = "尚未检测到有效 X 登录状态，请完成登录或验证后再点「完成」。"
            return
        }
        if let verifySession {
            verifying = true
            defer { verifying = false }
            let ok = await verifySession()
            guard ok else {
                statusHint = "X 会话核验未通过，请刷新或重新完成后再点「完成」。"
                return
            }
        }
        await finishAuthenticated()
    }

    @MainActor
    private func finishAuthenticated() async {
        guard !completed else { return }
        completed = true
        await prepareAuthenticated?()
        onAuthenticated()
        dismiss()
    }

    @MainActor
    private func hasValidCookies() async -> Bool {
        let cookies = await withCheckedContinuation { continuation in
            dataStore.httpCookieStore.getAllCookies { items in
                continuation.resume(returning: items)
            }
        }
        return ReaderXWebCookieSelection.sessionCookies(from: cookies) != nil
    }

    private static func isAuthenticatedHome(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              host == "x.com" || host == "mobile.x.com" || host == "twitter.com" || host == "mobile.twitter.com" else {
            return false
        }
        let path = url.path.lowercased()
        return path == "/home" || path == "/home/"
    }
}

private struct ReaderXLoginWebView: UIViewRepresentable {
    let dataStore: WKWebsiteDataStore
    let initialURL: URL
    let reloadToken: UUID
    @Binding var isLoading: Bool
    let onPageFinished: (URL?) -> Void
    var onLoadFailed: ((String) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(isLoading: $isLoading, onPageFinished: onPageFinished, onLoadFailed: onLoadFailed)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let view = WKWebView(frame: .zero, configuration: config)
        var agent = XWebUserAgent(
            systemVersion: UIDevice.current.systemVersion,
            isPad: UIDevice.current.userInterfaceIdiom == .pad
        )
        view.customUserAgent = agent.value(for: initialURL)
        view.allowsBackForwardNavigationGestures = true
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        context.coordinator.lastReloadToken = reloadToken
        view.load(URLRequest(url: initialURL))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            uiView.reload()
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.stopLoading()
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
        uiView.loadHTMLString("", baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        @Binding var isLoading: Bool
        let onPageFinished: (URL?) -> Void
        let onLoadFailed: ((String) -> Void)?
        var lastReloadToken = UUID()

        init(isLoading: Binding<Bool>, onPageFinished: @escaping (URL?) -> Void,
             onLoadFailed: ((String) -> Void)?) {
            self._isLoading = isLoading
            self.onPageFinished = onPageFinished
            self.onLoadFailed = onLoadFailed
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "about" {
                webView.load(navigationAction.request)
            }
            return nil
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "https" || scheme == "about" {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            isLoading = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoading = false
            onPageFinished(webView.url)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            isLoading = false
            reportLoadError(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            isLoading = false
            reportLoadError(error)
        }

        private func reportLoadError(_ error: Error) {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
            if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return }
            onLoadFailed?("页面加载失败：\(error.localizedDescription)")
        }
    }
}
