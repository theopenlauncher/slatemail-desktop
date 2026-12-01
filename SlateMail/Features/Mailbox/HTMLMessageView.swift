import AppKit
import OSLog
import SwiftUI
import WebKit
import SlateMailEmail

/// Renders an HTML email body in a locked-down `WKWebView`. Used for message bodies only, never for app UI.
///
/// Layers of protection:
/// 1. JavaScript is disabled.
/// 2. The document carries a Content Security Policy (`SafeHTMLDocument`) that blocks every remote load except, when the
///    user asks, images.
/// 3. While remote content is blocked, a WebKit content rule list blocks every network request as well.
/// 4. A non-persistent website data store: no cookies, cache or local storage survive.
/// 5. Navigation inside the view is refused. Clicked links open in the default browser.
struct HTMLMessageView: NSViewRepresentable {
    let html: String
    let allowsRemoteImages: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsMagnification = true
        webView.setAccessibilityLabel("Message body")
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let key = "\(allowsRemoteImages)|\(html.hashValue)"
        guard context.coordinator.loadedKey != key else { return }
        context.coordinator.loadedKey = key
        let document = SafeHTMLDocument.make(html: html, allowRemoteImages: allowsRemoteImages)
        let allowsRemoteImages = self.allowsRemoteImages
        context.coordinator.loadTask?.cancel()
        context.coordinator.loadTask = Task { @MainActor in
            let controller = webView.configuration.userContentController
            controller.removeAllContentRuleLists()
            if !allowsRemoteImages {
                do {
                    controller.add(try await RemoteContentBlocker.ruleList())
                } catch {
                    // The CSP still blocks remote content; the rule list is defence in depth. Don't render without
                    // telling anyone, though: log it.
                    Logger(subsystem: "xyz.elipseday.slatemail", category: "HTMLMessage")
                        .error("Content rule list unavailable: \(error.localizedDescription, privacy: .public)")
                }
            }
            guard !Task.isCancelled else { return }
            context.coordinator.allowsInitialLoad = true
            webView.loadHTMLString(document, baseURL: nil)
        }
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.loadTask?.cancel()
        webView.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedKey: String?
        var loadTask: Task<Void, Never>?
        var allowsInitialLoad = false

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
                // The user clicked a link: open it outside SlateMail.
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            if allowsInitialLoad, navigationAction.targetFrame?.isMainFrame == true,
               navigationAction.request.url?.absoluteString == "about:blank" {
                allowsInitialLoad = false
                decisionHandler(.allow)
                return
            }
            // Meta refreshes, form posts, frames and anything else are refused.
            decisionHandler(.cancel)
        }
    }
}

/// A compiled WebKit content rule list that blocks every load except inline `data:` and `about:` URLs.
@MainActor
enum RemoteContentBlocker {
    private static var compiled: WKContentRuleList?

    static let rules = """
    [
      {"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
      {"trigger": {"url-filter": "^(data|about|cid):"}, "action": {"type": "ignore-previous-rules"}}
    ]
    """

    static func ruleList() async throws -> WKContentRuleList {
        if let compiled { return compiled }
        guard let store = WKContentRuleListStore.default() else { throw BlockerError.storeUnavailable }
        let list = try await store.compileContentRuleList(forIdentifier: "slatemail-block-remote-content-v1", encodedContentRuleList: rules)
        guard let list else { throw BlockerError.storeUnavailable }
        compiled = list
        return list
    }

    enum BlockerError: LocalizedError {
        case storeUnavailable
        var errorDescription: String? { "WebKit's content blocker store is unavailable." }
    }
}
