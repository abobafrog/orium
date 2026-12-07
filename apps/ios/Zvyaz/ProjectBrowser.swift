import SwiftUI
import WebKit

@MainActor
final class BrowserPageState: ObservableObject {
    @Published var loading = false
    @Published var failed = false
    @Published var diagnosticsEnabled = false
    @Published var httpStatus: Int?
    @Published var loadMilliseconds: Int?
    @Published var console = ""
    @Published var summary = ""
    var generation = UUID()
    var callbackOwner: UUID?
    var inspect: (() -> Void)?
    var clear: (() -> Void)?
}

struct ProjectBrowser: UIViewRepresentable {
    let port: UInt16
    var reload = 0
    @ObservedObject var state: BrowserPageState
    func makeCoordinator() -> Coordinator { Coordinator(port: port, state: state) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        if state.diagnosticsEnabled {
            config.userContentController.addUserScript(WKUserScript(source: DevToolsScript.install, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        // No script message handler, native object or Keychain bridge is exposed.
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        state.callbackOwner = context.coordinator.owner
        state.inspect = { [weak view, weak state] in
            guard let view, let state, state.diagnosticsEnabled else { return }
            let generation = state.generation
            view.evaluateJavaScript("window.__zvyazDevToolsSnapshot ? window.__zvyazDevToolsSnapshot() : null") { result, _ in
                guard state.diagnosticsEnabled, state.generation == generation, let value = result as? [String: Any] else { return }
                state.console = String((value["console"] as? String ?? "").prefix(65536))
                state.summary = String((value["summary"] as? String ?? "").prefix(256))
            }
        }
        state.clear = { [weak view] in view?.evaluateJavaScript("window.__zvyazDevToolsClear && window.__zvyazDevToolsClear()", completionHandler: nil) }
        view.allowsBackForwardNavigationGestures = true
        if let url = URL(string: "http://127.0.0.1:\(port)/") { view.load(URLRequest(url: url)) }
        return view
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.reload != reload { context.coordinator.reload = reload; uiView.reload() }
    }
    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        if coordinator.state.callbackOwner == coordinator.owner { coordinator.state.inspect = nil; coordinator.state.clear = nil; coordinator.state.callbackOwner = nil }
        uiView.stopLoading(); uiView.navigationDelegate = nil; uiView.loadHTMLString("", baseURL: nil)
    }
    final class Coordinator: NSObject, WKNavigationDelegate {
        let port: UInt16
        let state: BrowserPageState
        var reload = 0
        let owner = UUID()
        var started: ContinuousClock.Instant?
        init(port: UInt16, state: BrowserPageState) { self.port = port; self.state = state }
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { state.generation = UUID(); state.loading = true; state.failed = false; state.httpStatus = nil; state.loadMilliseconds = nil; state.console = ""; state.summary = ""; started = .now }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            state.loading = false
            if let started { let d = started.duration(to: .now).components; state.loadMilliseconds = Int(d.seconds * 1000 + d.attoseconds / 1_000_000_000_000_000) }
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { state.loading = false; state.failed = true }
        private func failed(_ error: Error) {
            if (error as NSError).code == NSURLErrorCancelled { return }
            state.loading = false; state.failed = true
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url, url.scheme == "http", url.host == "127.0.0.1", url.port == Int(port), url.user == nil, url.password == nil else { decisionHandler(.cancel); return }
            decisionHandler(.allow)
        }
        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
            guard let url = response.response.url, url.scheme == "http", url.host == "127.0.0.1", url.port == Int(port), url.user == nil, url.password == nil else { decisionHandler(.cancel); return }
            if response.isForMainFrame { state.httpStatus = (response.response as? HTTPURLResponse)?.statusCode }
            decisionHandler(.allow)
        }
        // Default TLS trust checks remain in force; there is no challenge bypass.
    }
}
