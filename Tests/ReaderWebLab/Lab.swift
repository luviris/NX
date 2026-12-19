import SwiftUI
import UIKit
import WebKit

// Simulator-only entry point. The application target does not include Tests/.
@main
@MainActor
final class LabApp: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        self.window = window
        window.rootViewController = UINavigationController(rootViewController: Lab())
        window.makeKeyAndVisible()
        return true
    }
}

private struct Frame: Decodable {
    struct Card: Decodable {
        private static let epoch = Date().addingTimeInterval(-36 * 60)
        let id: Int
        let name: String
        let text: String
        let photo: Bool

        var post: ReaderPost {
            let handle = id.isMultiple(of: 2) ? "isle" : "yizhou"
            return ReaderPost(id: String(id), author: .init(name: name, handle: handle),
                              publishedAt: Self.epoch.addingTimeInterval(Double(id * 60)),
                              text: text, media: photo ? [.init(artwork: "Fixture/lake0", description: "湖上的帆船")] : [])
        }
    }
    let rows: [Card]
    let roundTrips: [Double]
}

// The real store applies these pages as initial and newer-than responses.
private actor LocalFeed: ReaderSource {
    private var page = ReaderPage(entries: [], posts: [], next: nil)
    private var posts = [String: ReaderPost]()

    func publish(_ batch: [ReaderPost]) {
        for post in batch { posts[post.id] = post }
        page = ReaderPage(entries: batch.map { ReaderEntry(id: $0.id, postID: $0.id) }, posts: batch, next: nil)
    }

    func following(account: String, request: ReaderRequest) -> ReaderPage { page }

    func thread(account: String, postID: String) throws -> ReaderThread {
        guard let post = posts[postID] else { throw ReaderFailure.malformed }
        return ReaderThread(post: post)
    }
}

private final class MeasuredTable: UITableView {
    var reloads = 0
    var inserts = [Int]()
    var edits = [Int]()

    override func reloadData() {
        reloads += 1
        super.reloadData()
    }

    override func insertRows(at indexPaths: [IndexPath], with animation: UITableView.RowAnimation) {
        inserts += indexPaths.map(\.row)
        super.insertRows(at: indexPaths, with: animation)
    }

    override func reconfigureRows(at indexPaths: [IndexPath]) {
        edits += indexPaths.map(\.row)
        super.reconfigureRows(at: indexPaths)
    }
}

@MainActor
private final class Lab: UIViewController, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    private let source = LocalFeed()
    private lazy var store = ReaderStore(source: source, account: "fixture")
    private let list = ReaderList.Controller(style: .plain)
    private let table = MeasuredTable(frame: .zero, style: .plain)
    private let status = UILabel()
    private let summary = UILabel()
    private let page = Bundle.main.url(forResource: "timeline", withExtension: "html", subdirectory: "Fixture")!
    private let web = WKWebView(frame: .zero, configuration: {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return configuration
    }())
    private let start = Date()
    private var phase = 0
    private var finished = false
    private var errors = [String]()
    private var maxDrift: CGFloat = 0
    private var initialOffset: CGFloat = 0
    private var reloadsAfterSeed = 0
    private var burst = [Double]()
    private var growth = [String: CGFloat]()
    private var measurements = [String: Double]()
    private var readingChecks = [String: Bool]()
    private var localEdits = 0
    private var displayChanges = 0
    private var appearanceReloads = 0
    private var minTintContrast: CGFloat = .infinity
    private var style = ReaderStyle(fontSize: 17, lineSpacing: 2, avatar: 42, accent: .blue)
    private var actions: ReaderActions {
        ReaderActions(style: style,
                      open: { [weak self] id in self?.detail(id) },
                      profile: { _ in }, media: { [weak self] media, index in
                          self?.present(UIHostingController(rootView: ReaderGallery(
                            selection: GallerySelection(media: media, index: index))), animated: true)
                      }, save: { [weak self] id in
                          guard let self else { return }
                          store.toggleSaved(id)
                          list.update(store, actions: actions, scrollRequest: 0)
                      })
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "网页同步验证"
        view.backgroundColor = .systemBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "重跑", style: .plain,
                                                            target: self, action: #selector(replay))
        navigationItem.rightBarButtonItem?.isEnabled = false
        web.scrollView.isScrollEnabled = false
        web.navigationDelegate = self
        web.configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "lakeTest")
        list.tableView = table
        // Assigning a test table can cause UIKit to load the default one first.
        table.register(UITableViewCell.self, forCellReuseIdentifier: "post")
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 186
        table.allowsSelection = false
        addChild(list)
        table.isUserInteractionEnabled = false
        status.font = .boldSystemFont(ofSize: 15)
        status.text = "等待本地页面"
        summary.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        summary.textColor = .secondaryLabel
        summary.text = "准备原生列表…"
        summary.numberOfLines = 2
        let header = UIStackView(arrangedSubviews: [status, summary])
        header.axis = .vertical
        header.spacing = 4
        header.isLayoutMarginsRelativeArrangement = true
        header.directionalLayoutMargins = .init(top: 10, leading: 18, bottom: 10, trailing: 18)
        header.backgroundColor = .secondarySystemBackground
        let stack = UIStackView(arrangedSubviews: [web, header, list.view])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            web.heightAnchor.constraint(equalToConstant: 110)
        ])
        list.didMove(toParent: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !finished, web.url == nil, readingChecks.isEmpty else { return }
        readingChecks["started"] = true
        Task {
            readingChecks = await ReadingChecks.run(in: self)
            let failed = readingChecks.filter { !$0.value }.keys.sorted()
            guard failed.isEmpty else { return fail("阅读检查失败 \(failed)") }
            web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self, !finished else { return }
            fail("第 \(phase) 步等待超时")
        }
    }

    @objc private func replay() {
        navigationController?.setViewControllers([Lab()], animated: false)
    }

    private func detail(_ id: String) {
        let screen = ReaderDetail(store: store, id: id, actions: actions)
        navigationController?.pushViewController(UIHostingController(rootView: screen), animated: true)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.targetFrame?.isMainFrame == true && action.request.url == page ? .allow : .cancel)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard !finished, message.webView === web, message.frameInfo.isMainFrame,
              message.frameInfo.request.url == page, let body = message.body as? String,
              body.utf8.count <= 16384,
              let frame = try? JSONDecoder().decode(Frame.self, from: Data(body.utf8)),
              frame.rows.allSatisfy({ (1...35).contains($0.id) && (1...200).contains($0.text.count)
                  && $0.name == ($0.id.isMultiple(of: 2) ? "小屿" : "陆一舟") }) else {
            replyHandler(nil, "Invalid fixture")
            fail("本地测试消息无效")
            return
        }
        Task {
            await apply(frame)
            replyHandler(true, nil)
        }
    }

    private func check(_ valid: Bool, _ message: String) {
        if !valid, errors.count < 10 { errors.append("第 \(phase) 步 " + message) }
    }

    private func index(_ id: Int) -> IndexPath {
        IndexPath(row: store.timeline.entries.count - id, section: 0)
    }

    private func readingOffset() -> CGFloat {
        let point = table.contentOffset.y + table.adjustedContentInset.top
        let row = table.indexPathForRow(at: CGPoint(x: 20, y: point + 1))
        check(row == index(19), "首个可见帖子变化")
        return point - table.rectForRow(at: index(19)).minY
    }

    private func measurePosition() {
        table.layoutIfNeeded()
        let drift = abs(readingOffset() - initialOffset)
        maxDrift = max(maxDrift, drift)
        check(drift * table.traitCollection.displayScale <= 1.01, "阅读位置偏移 \(drift) pt")
    }

    private func verifyTintContrast() {
        func luminance(_ color: Color) -> CGFloat {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            check(UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) && a == 1, "主题色无法解析")
            func linear(_ c: CGFloat) -> CGFloat {
                c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        for accent in AppThemeAccent.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let theme = ReaderStyle(fontSize: 17, lineSpacing: 2, avatar: 42, accent: accent, scheme: scheme)
                let first = luminance(theme.tint), second = luminance(theme.onTint)
                let ratio = (max(first, second) + 0.05) / (min(first, second) + 0.05)
                minTintContrast = min(ratio, minTintContrast)
                check(ratio >= 4.5, "\(accent.rawValue)前景与背景过于接近")
            }
        }
    }

    private func verifyAppearance() async {
        verifyTintContrast()
        let previous = style
        let oldReloads = table.reloads
        let initialHeight = table.rectForRow(at: index(19)).height
        var large = previous
        large.scheme = .dark
        large.contrast = .increased
        large.typeSize = .accessibility5
        for next in [large, previous] {
            style = next
            list.update(store, actions: actions, scrollRequest: 0)
            try? await Task.sleep(for: .milliseconds(120))
            measurePosition()
            let traits = table.traitCollection
            check(traits.userInterfaceStyle == UIUserInterfaceStyle(next.scheme), "列表明暗模式没有跟随")
            check(traits.accessibilityContrast == UIAccessibilityContrast(next.contrast), "列表对比度没有跟随")
            check(traits.preferredContentSizeCategory == UIContentSizeCategory(next.typeSize), "列表字号没有跟随")
            let height = table.rectForRow(at: index(19)).height
            check(next == large ? height > initialHeight : abs(height - initialHeight) < 1, "正文行高未正确缩放")
            displayChanges += 1
        }

        // Verify SwiftUI appearance changes while off-screen (e.g. inside ReaderAppearance) do not
        // re-entrantly reload the hidden UITableView, and flush cleanly on return without losing position.
        list.viewWillDisappear(false)
        let offscreenReloadsBefore = table.reloads
        for surface in [NXSurfaceTheme.paper, .dim, .oled, .light, .paper] {
            var staged = previous
            staged.surface = surface
            staged.scheme = surface.preferredColorScheme ?? previous.scheme
            style = staged
            list.scheduleUpdateFromSwiftUI(store, actions: actions, scrollRequest: 0)
        }
        try? await Task.sleep(for: .milliseconds(80))
        let skippedOffscreen = table.reloads == offscreenReloadsBefore
        readingChecks["appearanceDefersOffscreen"] = skippedOffscreen
        check(skippedOffscreen, "离屏调整阅读外观时误触发了列表重建")
        list.viewWillAppear(false)
        list.viewDidAppear(false)
        try? await Task.sleep(for: .milliseconds(120))
        let flushedOnReturn = table.reloads > offscreenReloadsBefore
            && table.backgroundColor == NXSurfaceTheme.paper.canvasUIColor
        readingChecks["appearanceFlushesOnReturn"] = flushedOnReturn
        check(flushedOnReturn, "返回时间线时未应用最新阅读外观")
        measurePosition()

        // Verify visible SwiftUI appearance changes coalesce asynchronously outside updateUIViewController.
        let syncReloadsBefore = table.reloads
        for size in [19, 21, previous.fontSize] {
            style = ReaderStyle(
                fontSize: size,
                lineSpacing: previous.lineSpacing,
                avatar: previous.avatar,
                accent: previous.accent,
                scheme: previous.scheme,
                contrast: previous.contrast,
                typeSize: previous.typeSize,
                surface: previous.surface,
                density: previous.density,
                fontDesign: previous.fontDesign,
                mediaRadius: previous.mediaRadius,
                zenMode: previous.zenMode,
                leadingSwipe: previous.leadingSwipe,
                trailingSwipe: previous.trailingSwipe
            )
            list.scheduleUpdateFromSwiftUI(store, actions: actions, scrollRequest: 0)
        }
        let noSyncReentrancy = table.reloads == syncReloadsBefore
        readingChecks["appearanceAsyncCoalesced"] = noSyncReentrancy
        check(noSyncReentrancy, "可见外观更新同步重入了 SwiftUI 视图更新")
        try? await Task.sleep(for: .milliseconds(120))
        check(table.reloads > syncReloadsBefore && table.backgroundColor == previous.surface.canvasUIColor,
              "可见外观异步合并刷新未生效")
        measurePosition()

        // Guard against stale indexPath queries during concurrent style/data transitions.
        let oobHeight = list.tableView(table, estimatedHeightForRowAt: IndexPath(row: 9999, section: 0))
        readingChecks["rowBoundsGuarded"] = oobHeight == table.estimatedRowHeight
        check(oobHeight == table.estimatedRowHeight, "越界行高查询未安全回退")

        appearanceReloads = table.reloads - oldReloads
    }

    private func apply(_ frame: Frame) async {
        let ids = frame.rows.map(\.id)
        let expected: [Int]
        switch phase {
        case 0: expected = Array((1...32).reversed())
        case 1, 5: expected = [35, 34, 33]
        case 2: expected = [19]
        case 3, 6...35: expected = [18]
        case 4: expected = [20]
        default: expected = []
        }
        guard ids == expected, frame.roundTrips.isEmpty == (phase != 36) else { return fail("事件顺序不符") }
        if phase > 0 { measurePosition() }
        if phase == 36 {
            check(frame.roundTrips.count == 30, "缺少往返测量")
            check(store.post("18")?.text == "湖面记录 · 第 30 次更新", "末条文字未更新")
            check(store.post("18")?.media.count == 1 && store.post("20")?.media.count == 1, "图片丢失")
            check(store.timeline.newCount == 3, "重复计算新增数量")
            check(localEdits == 33, "局部更新总数不符")
            await verifyAppearance()
            return finish(frame.roundTrips)
        }

        let begin = CACurrentMediaTime()
        let posts = frame.rows.map(\.post)
        let oldHeight = phase == 2 || phase == 3 ? table.rectForRow(at: index(ids[0])).height : 0
        let oldReloads = table.reloads
        table.edits.removeAll()
        await source.publish(posts)
        if phase == 1 { list.scrollViewWillBeginDragging(table) }
        if phase == 0 { await store.start() } else { await store.refresh() }
        list.update(store, actions: actions, scrollRequest: 0)
        if phase == 1 {
            let held = table.numberOfRows(inSection: 0) == 32 && table.reloads == oldReloads && table.inserts.isEmpty
            readingChecks["deferredWhileDragging"] = held
            check(held, "拖动中提前插入了新帖")
            list.scrollViewDidEndDragging(table, willDecelerate: true)
            check(table.numberOfRows(inSection: 0) == 32, "减速中提前插入了新帖")
            list.scrollViewDidEndDecelerating(table)
        }
        table.layoutIfNeeded()
        let count = phase == 0 ? 32 : 35
        guard store.timeline.entries.map(\.id) == (1...count).reversed().map(String.init),
              table.numberOfRows(inSection: 0) == count else { return fail("原生列表的数量或顺序错误") }
        check(posts.allSatisfy { store.post($0.id) == $0 }, "网页与原生内容不一致")
        let elapsed = (CACurrentMediaTime() - begin) * 1000

        if phase == 0 {
            let row = index(19)
            table.scrollToRow(at: row, at: .top, animated: false)
            table.layoutIfNeeded()
            table.contentOffset.y = table.rectForRow(at: row).minY - table.adjustedContentInset.top + 18
            table.layoutIfNeeded()
            initialOffset = readingOffset()
            check(abs(initialOffset - 18) < 1, "没有定位到正文中间")
            reloadsAfterSeed = table.reloads
        } else {
            measurePosition()
            if phase == 1 {
                check((table.reloads == oldReloads + 1 && table.inserts.isEmpty) ||
                      (table.reloads == oldReloads && table.inserts == [0, 1, 2]), "顶部插入异常")
            }
            if phase >= 2 {
                check(table.reloads == oldReloads, "整表刷新")
                check(table.edits == (phase == 5 ? [] : [index(ids[0]).row]), "局部刷新行错误")
                localEdits += table.edits.count
            }
            if phase == 2 || phase == 3 {
                let path = index(ids[0])
                let delta = table.rectForRow(at: path).height - oldHeight
                growth[phase == 2 ? "text" : "photo"] = delta
                check(table.cellForRow(at: path) != nil && delta > (phase == 2 ? 10 : 80), "可见卡片没有增高")
            }
            if phase == 3 { check(UIImage(named: "Fixture/lake0.jpg") != nil, "原生图片解码失败") }
            if phase == 4 { check(posts[0].media.count == 1, "上方图片未到达") }
            if phase >= 6 { check(posts[0].text == "湖面记录 · 第 \(phase - 5) 次更新", "连续更新内容不符") }
        }
        if phase < 6 {
            measurements[["seed", "prepend", "edit", "visiblePhoto", "earlierPhoto", "duplicate"][phase]] = elapsed
        } else {
            burst.append(elapsed)
        }
        phase += 1
        status.text = "原生时间线 · \(count) 条"
        summary.text = String(format: "已同步 %d 次   ·   最大偏移 %.2f pt", phase, maxDrift)
    }

    private func fail(_ text: String) {
        guard !finished else { return }
        errors.append(text)
        finish([])
    }

    private func finish(_ trips: [Double]) {
        finished = true
        web.configuration.userContentController.removeScriptMessageHandler(forName: "lakeTest", contentWorld: .page)
        table.isUserInteractionEnabled = true
        navigationItem.rightBarButtonItem?.isEnabled = true
        status.text = errors.isEmpty ? "原生时间线 · 35 条 · 验证通过" : "验证未通过"
        status.textColor = errors.isEmpty ? .systemGreen : .systemRed
        func stats(_ values: [Double]) -> [String: Double] {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return [:] }
            return ["p50": sorted[(sorted.count - 1) / 2],
                    "p95": sorted[Int(ceil(0.95 * Double(sorted.count))) - 1],
                    "max": sorted.last!]
        }
        summary.text = errors.first ?? String(format: "最大偏移 %.2f pt   ·   往返 P95 %.1f ms", maxDrift, stats(trips)["p95"] ?? 0)
        let report: [String: Any] = [
            "errors": errors, "frames": phase, "rows": store.timeline.entries.count,
            "readingChecks": readingChecks,
            "burstCount": burst.count, "nativeLayoutMs": stats(burst), "roundTripMs": stats(trips),
            "phaseLayoutMs": measurements, "growthPt": growth, "anchorOffsetPt": initialOffset,
            "maxDriftPt": maxDrift, "reloadsAfterSeed": table.reloads - reloadsAfterSeed - appearanceReloads,
            "displayChanges": displayChanges, "appearanceReloads": appearanceReloads,
            "minTintContrast": minTintContrast.isFinite ? minTintContrast : 0,
            "insertedRows": table.inserts, "reconfiguredRows": localEdits,
            "elapsedSeconds": Date().timeIntervalSince(start)
        ]
        let file = URL.documentsDirectory.appending(path: "result.json")
        do { try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: file, options: .atomic) }
        catch { summary.text = "无法保存测试结果" }
    }
}
