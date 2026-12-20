import SwiftUI
import WebKit

struct XWebView: UIViewRepresentable {
    @ObservedObject var controller: XWebViewController

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeUIView(context: Context) -> WKWebView {
        context.coordinator.controller = controller
        return controller.makeWebView()
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.controller = controller
        // State updates are pushed via XWebViewController directly.
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.controller?.tearDownWebView(uiView)
    }

    final class Coordinator {
        weak var controller: XWebViewController?
        init(controller: XWebViewController) { self.controller = controller }
    }
}
