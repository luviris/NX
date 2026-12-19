// Standalone macOS WebKit benchmark. Never uses the installed NX account or data store.
// Run from the current worktree with a local inject script and an output directory.
import AppKit
import WebKit

@MainActor
final class ReadingBenchmark: NSObject, WKScriptMessageHandler {
    let source: URL
    let output: URL
    let duration: Int
    var view: WKWebView!
    var window: NSWindow!
    var samples = [[String: Any]]()
    var scan = [Double]()
    var browsing = false
    var started = Date()
    let clock = ContinuousClock()
    var cycleStart = ContinuousClock.now
    var documents = 0
    var finishTask: Task<Void,Never>?

    init(_ args: [String]) {
        source = URL(fileURLWithPath: args[1])
        output = URL(fileURLWithPath: args[2], isDirectory: true)
        duration = Int(args[3])!
    }

    func run() throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let page = WKWebViewConfiguration()
        page.websiteDataStore = .nonPersistent()
        if #available(macOS 14, *) { page.preferences.inactiveSchedulingPolicy = .none }
        let c = page.userContentController
        c.add(self, name: "nx")
        c.add(self, name: "measure")
        let probe = try String(contentsOfFile:"Tests/reading_benchmark.js", encoding:.utf8)
        let original = try String(contentsOf: source, encoding:.utf8)
        // Timestamp completion of the same scan phase on both revisions.
        let marker = "      resumeCardRestore();"
        precondition(original.components(separatedBy:marker).count == 2)
        let script = original.replacingOccurrences(of:marker, with:marker+"\n      window.benchmarkScan();")
        c.addUserScript(WKUserScript(source:probe+"\n"+script, injectionTime:.atDocumentStart, forMainFrameOnly:true))
        let rect = NSRect(x:25,y:30,width:390,height:800)
        window = NSWindow(contentRect: rect, styleMask:[.titled], backing:.buffered, defer:false)
        window.title = "NX · 本地阅读测试"
        window.ignoresMouseEvents = true
        view = WKWebView(frame:rect, configuration:page)
        window.contentView = view
        window.orderBack(nil)
        next()
    }

    func next() {
        cycleStart = clock.now
        documents += 1
        finishTask?.cancel()
        finishTask = Task {
            do { try await Task.sleep(for:.seconds(12)) } catch { return }
            if !browsing { print("timeout",documents); exit(2) }
        }
        let html = """
        <!doctype html><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:">
        <style>body{margin:0}main{min-height:12000px}article{height:360px}img{width:240px;height:150px}</style><main></main>
        """
        view.loadHTMLString(html,baseURL:URL(string:"https://x.com/home"))
    }

    func save(_ name: String, _ data: Any) {
        let json = try! JSONSerialization.data(withJSONObject:data, options:[.sortedKeys])
        try! json.write(to:output.appendingPathComponent(name+".json"),options:.atomic)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let data = message.body as? [String:Any] else { return }
        if message.name == "nx" {
            if browsing, data["type"] as? String == "scanSamples", let ms = data["values"] as? [Double] {
                scan.append(contentsOf:ms)
            }
            return
        }
        if data["failure"] != nil { print(data); exit(3) }
        if let count = data["ticks"] as? Int {
            let seconds = Date().timeIntervalSince(started)
            save("progress",["seconds":seconds,"ticks":count,"scanCount":scan.count])
            if count >= duration {
                save("scans",scan)
                print("done",seconds,count)
                exit(0)
            }
            return
        }
        if documents > 2 { samples.append(data) } // two warmups
        save("navigation",samples)
        finishTask?.cancel()
        // A faster route must not pack more WKWebView reloads into the
        // interval before RSS sampling. Pace both builds identically.
        finishTask = Task {
            do { try await clock.sleep(until: cycleStart + .milliseconds(1700)) } catch { return }
            if samples.count < 30 { next(); return }
            if duration == 0 { exit(0) }
            startScrolling()
        }
    }

    func startScrolling() {
        browsing = true
        started = Date()
        view.evaluateJavaScript("beginScrolling(\(duration))") { _,error in
            if let error { print(error); exit(4) }
        }
    }
}

@main struct ReadingTestApp {
    @MainActor static func main() throws {
        precondition(CommandLine.arguments.count == 4)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let test = ReadingBenchmark(CommandLine.arguments)
        try test.run()
        withExtendedLifetime(test) { app.run() }
    }
}
