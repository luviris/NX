// Simulator-only test entry point. Compile instead of NXApp.swift in a separate
// test bundle. Never open X or borrow a data store from either installed app.
import SwiftUI
import WebKit

@main
struct WebKitRecoverySmoke: App {
    @StateObject private var settings = AppSettingsStore()
    @State private var completed = false

    var body: some Scene {
        WindowGroup {
            if completed {
                SettingsView(settings: settings, onReloadWebView: {}, onClearWebCache: { $0(true) },
                             onSelectHistoryItem: { _ in }, onOpenHomeSnapshots: {})
                    .environment(\.dynamicTypeSize, .accessibility3)
            } else {
                Fixture(settings: settings, completed: $completed)
            }
        }
    }
}

private struct Fixture: UIViewRepresentable {
    let settings: AppSettingsStore
    @Binding var completed: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let controller = config.userContentController
        controller.add(context.coordinator, name: "nx")
        let setup = "window.__nxInitialConfig={diagnostics:true,recordHomeSnapshots:true,reader:{rememberPosition:true}};"
        let script = try! String(contentsOf: Bundle.main.url(forResource: "nx_inject", withExtension: "js")!, encoding: .utf8)
        controller.addUserScript(WKUserScript(source: setup + script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.loadHTMLString("""
        <!doctype html><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>body{margin:0}main{min-height:9000px}article{height:340px}</style><main></main>
        """, baseURL: URL(string: "https://x.com/home"))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let fixture: Fixture
        var drafts = [Bool]()
        var restored = [Bool]()
        init(_ fixture: Fixture) { self.fixture = fixture }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any] else { return }
            if body["type"] as? String == "draftState", let active = body["active"] as? Bool {
                if drafts.last != active { drafts.append(active) }
            }
            if body["type"] as? String == "readingRestore", let matched = body["matched"] as? Bool {
                restored.append(matched)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task {
                let documents = URL.documentsDirectory
                var status: String
                let statusURL = documents.appending(path: "status.txt")
                try "RUNNING".write(to: statusURL, atomically: true, encoding: .utf8)
                do {
                    let source = try String(contentsOf: Bundle.main.url(forResource: "recovery_fixture", withExtension: "js")!, encoding: .utf8)
                    let result = try await webView.callAsyncJavaScript(source + "\nreturn await runRecoveryFixture()", arguments: [:], in: nil, contentWorld: .page)
                    let report = try auditLog(documents, webView: webView)
                    let routes = result as? String ?? "missing"
                    let passed = routes.hasPrefix("routes=60 ") && drafts == [false, true, false]
                        && restored == [true, true] && report
                    status = "\(passed ? "PASS" : "FAIL") \(routes) drafts=\(drafts) restored=\(restored) audit=\(report)"
                } catch {
                    status = "Failed \((error as NSError).userInfo)"
                }
                try status.write(to: statusURL, atomically: true, encoding: .utf8)
                fixture.completed = true
            }
        }

        private func auditLog(_ documents: URL, webView: WKWebView) throws -> Bool {
            let log = NXDiagnostics.shared
            log.enabled = true
            let old = log.start(.web)
            old.record(.post)
            let meter = NXTimings.shared
            meter.enabled = true
            defer { meter.enabled = false }
            meter.record(.card, 50)
            let generation = meter.generation
            let controller = XWebViewController(settings: fixture.settings)
            controller.webView = webView
            controller.isToolbarHidden = true
            var departures = 0
            fixture.settings.hasWebDraft = true
            guard !webView.allowsBackForwardNavigationGestures && !controller.isToolbarHidden else { return false }
            controller.leavePage { departures += 1 }
            guard controller.departure != nil, departures == 0 else { return false }
            controller.departure = nil // User chose to keep their input.
            fixture.settings.hasWebDraft = false
            guard webView.allowsBackForwardNavigationGestures else { return false }
            controller.leavePage { departures += 1 }
            guard departures == 1 else { return false }
            fixture.settings.hasWebDraft = true
            controller.leavePage { departures += 1 }
            guard let pending = controller.departure else { return false }
            let frozen = meter.report()
            if let other = fixture.settings.accounts.first(where: { $0.id != fixture.settings.activeAccountID }) {
                fixture.settings.switchAccount(to: other.id)
            } else {
                fixture.settings.addAccount(name: "fixture-private")
            }
            pending.perform()
            guard departures == 1, webView.allowsBackForwardNavigationGestures else { return false }
            for (name, data) in [("performance.txt", frozen.text()), ("performance.json", try frozen.json())] {
                let url = documents.appending(path: name)
                try data.write(to: url, atomically: true, encoding: .utf8)
                let copy = try String(contentsOf: url, encoding: .utf8)
                guard copy == data, copy.contains("50"), !copy.contains("fixture-private") else { return false }
            }
            guard frozen.metrics.first(where: { $0.metric == .card })?.medianMs == 50 else { return false }
            old.record(.content, .success)
            guard !old.isCurrent && log.events.isEmpty && !fixture.settings.hasWebDraft,
                  meter.performance.summary(.card).successes == 0, meter.generation != generation else { return false }
            let op = log.start(.web)
            op.record(.languages)
            op.record(.webAPI, .failure, http: 429, error: NSError(domain: "fixture-private", code: 9))
            op.record(.reload)
            op.record(.documentLoaded)
            op.record(.content, .success)
            log.start(.web).record(.archive, .warning)
            let snapshot = log.report(onlyIssues: true, operation: op.operation, context: .init(
                version: NXBuildInfo.version, build: NXBuildInfo.build, systemVersion: UIDevice.current.systemVersion,
                proxyEnabled: false, lowPower: false, nativePlayback: true, network: nil))
            op.record(.pageError, .failure)
            for (name, data) in [("report.txt", snapshot.text()), ("report.json", try snapshot.json())] {
                let url = documents.appending(path: name)
                try data.write(to: url, atomically: true, encoding: .utf8)
                let text = try String(contentsOf: url, encoding: .utf8)
                guard text == data, !text.contains("fixture-private"), text.contains("429") else { return false }
            }
            return snapshot.events.count == 5 && snapshot.events.allSatisfy { $0.operation == op.operation }
                && snapshot.summaries.count == 1 && snapshot.summaries[0].outcome == .recovered
        }
    }
}
