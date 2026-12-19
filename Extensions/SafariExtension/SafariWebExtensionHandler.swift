import SafariServices

final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    private static func appConfig(from info: [String: Any]?) -> [String: String] {
        let rawScheme = (info?["NXURLScheme"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        let scheme = rawScheme.isEmpty ? "nx" : rawScheme

        let rawDisplay = (info?["CFBundleDisplayName"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let appName: String
        if rawDisplay.hasSuffix(" Safari") {
            let trimmed = String(rawDisplay.dropLast(" Safari".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            appName = trimmed.isEmpty ? "NX" : trimmed
        } else {
            appName = rawDisplay.isEmpty ? "NX" : rawDisplay
        }
        return ["status": "ok", "scheme": scheme, "appName": appName]
    }

    func beginRequest(with context: NSExtensionContext) {
        let response = NSExtensionItem()
        response.userInfo = [SFExtensionMessageKey: Self.appConfig(from: Bundle.main.infoDictionary)]
        context.completeRequest(returningItems: [response], completionHandler: nil)
    }
}
