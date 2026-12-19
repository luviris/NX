import SwiftUI
import WebKit

struct XWebView: UIViewRepresentable {
    @ObservedObject var controller: XWebViewController

    func makeUIView(context: Context) -> WKWebView {
        controller.makeWebView()
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        // State updates are pushed via XWebViewController directly.
    }
}
