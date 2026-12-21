import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private var extractedURL: URL?
    private var didStart = false
    private var isFinishing = false
    private let statusLabel = UILabel()
    private let openButton = UIButton(type: .system)
    private let copyButton = UIButton(type: .system)

    private var appDisplayName: String {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? "NX" : raw
    }

    private var appURLScheme: String {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "NXURLScheme") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        return raw.isEmpty ? "nx" : raw
    }

    private static var prefersChinese: Bool {
        Bundle.preferredLocalizations(from: ["zh-Hans", "en"]).first?.hasPrefix("zh") == true
    }

    private func tr(_ zh: String, _ en: String) -> String {
        Self.prefersChinese ? zh : en
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        statusLabel.text = tr("正在读取分享的网页链接…", "Reading shared web link…")
        statusLabel.textAlignment = .center
        statusLabel.font = .preferredFont(forTextStyle: .headline)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.numberOfLines = 0

        var openConfig = UIButton.Configuration.filled()
        openConfig.title = tr("尝试打开 \(appDisplayName)", "Open in \(appDisplayName)")
        openConfig.cornerStyle = .capsule
        openButton.configuration = openConfig
        openButton.isHidden = true
        openButton.addTarget(self, action: #selector(openInMainApp), for: .touchUpInside)

        var copyConfig = UIButton.Configuration.bordered()
        copyConfig.title = tr("复制链接并关闭", "Copy Link & Close")
        copyConfig.cornerStyle = .capsule
        copyButton.configuration = copyConfig
        copyButton.isHidden = true
        copyButton.addTarget(self, action: #selector(copyAndClose), for: .touchUpInside)

        let cancelButton = UIButton(type: .system)
        cancelButton.setTitle(tr("关闭", "Close"), for: .normal)
        cancelButton.addTarget(self, action: #selector(close), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [statusLabel, openButton, copyButton, cancelButton])
        stack.axis = .vertical
        stack.spacing = 12
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24)
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didStart else { return }
        didStart = true
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        let candidates = [UTType.url.identifier, UTType.plainText.identifier].flatMap { type in
            providers.filter { $0.hasItemConformingToTypeIdentifier(type) }.map { ($0, type) }
        }
        readLink(in: candidates[...])
    }

    private func readLink(in candidates: ArraySlice<(NSItemProvider, String)>) {
        guard !isFinishing else { return }
        guard let (provider, type) = candidates.first else {
            statusLabel.text = tr("分享内容没有可打开的网页链接。", "No openable web link found in shared content.")
            return
        }
        provider.loadItem(forTypeIdentifier: type, options: nil) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self, !self.isFinishing else { return }
                guard let url = self.extractWebURL(item) else {
                    self.readLink(in: candidates.dropFirst())
                    return
                }
                self.extractedURL = url
                self.statusLabel.text = self.tr(
                    "可尝试打开 \(self.appDisplayName)，也可以复制链接，切回 \(self.appDisplayName) 后再粘贴。",
                    "Open in \(self.appDisplayName), or copy the link and paste it after switching to \(self.appDisplayName)."
                )
                self.openButton.isHidden = false
                self.copyButton.isHidden = false
            }
        }
    }

    private func extractWebURL(_ item: NSSecureCoding?) -> URL? {
        func isWebURL(_ url: URL) -> Bool {
            let scheme = url.scheme?.lowercased()
            return (scheme == "http" || scheme == "https") &&
                url.host?.isEmpty == false && url.user == nil && url.password == nil
        }
        if let url = item as? URL, isWebURL(url) { return url }
        let text = (item as? String) ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
        guard let text,
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .lazy.compactMap(\.url).first(where: isWebURL)
    }

    @objc private func copyAndClose() {
        guard let extractedURL, !isFinishing else { return }
        UIPasteboard.general.string = extractedURL.absoluteString
        close()
    }

    @objc private func close() {
        guard !isFinishing else { return }
        isFinishing = true
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    @objc private func openInMainApp() {
        guard let extractedURL, let extensionContext, !isFinishing else { return }
        var components = URLComponents()
        components.scheme = appURLScheme
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "url", value: extractedURL.absoluteString)]
        guard let deepLink = components.url else { return }
        openButton.isEnabled = false
        extensionContext.open(deepLink) { [weak self] opened in
            DispatchQueue.main.async {
                guard let self, !self.isFinishing else { return }
                if opened {
                    self.close()
                } else {
                    self.statusLabel.text = self.tr(
                        "未能直接打开 \(self.appDisplayName)。可复制链接，切回 \(self.appDisplayName) 后再粘贴。",
                        "Couldn't open \(self.appDisplayName) directly. Copy the link and paste it after switching to \(self.appDisplayName)."
                    )
                    self.openButton.isHidden = true
                }
            }
        }
    }
}
