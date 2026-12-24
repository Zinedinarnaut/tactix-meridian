import WebKit
import Network
import SwiftUI

enum RelayTarget {
    static func allowed(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased(),
              !host.hasSuffix(".ts.net"),
              host.range(of: #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]+$"#, options: .regularExpression) != nil,
              let suffix = host.split(separator: ".").last else { return false }
        return !["localhost","local","localdomain","arpa","lan","internal","onion","test","home","invalid"].contains(suffix)
    }

    static func resolve(_ input: String) -> URL? {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.contains(where: \.isNewline), raw.utf8.count <= 8192 else { return nil }
        if raw.contains("://") || (!raw.contains(" ") && raw.contains(".")) || raw.contains(":") ||
            raw.contains("@") || raw.hasPrefix("/") || raw.lowercased() == "localhost" {
            guard let url = URL(string: raw.contains("://") ? raw : "https://" + raw), allowed(url) else { return nil }
            return url
        }
        var parts = URLComponents(string: "https://duckduckgo.com/")
        parts?.queryItems = [URLQueryItem(name: "q", value: raw)]
        return parts?.url
    }
}

@MainActor final class RelayBrowser: NSObject, ObservableObject, WKNavigationDelegate {
    private let tunnel = AtlasRelay()
    @Published private(set) var browser: WKWebView?
    @Published private(set) var loading = false
    @Published private(set) var pageTitle = ""
    @Published private(set) var address = ""
    @Published private(set) var error: String?
    @Published private(set) var connecting = false
    private var generation = UUID()
    private var observers: [NSKeyValueObservation] = []

    func connect() async {
        close()
        let id = generation
        connecting = true
        error = nil
        defer { if generation == id { connecting = false } }
        tunnel.disconnected = { [weak self] in
            self?.close()
            self?.error = "The relay disconnected. Reconnect to start a new session."
        }
        guard let pairing = try? RelayPairing() else {
            error = "This Mac needs a paired relay."
            return
        }
        do {
            let port = try await tunnel.connect(pairing: pairing)
            let view = try await Self.makeBrowser(port: port)
            guard generation == id, !Task.isCancelled else { return }
            view.navigationDelegate = self
            view.allowsBackForwardNavigationGestures = true
            view.allowsLinkPreview = false
            browser = view
            observers = [
                view.observe(\.title) { [weak self] _, _ in
                    Task { @MainActor in self?.pageTitle = self?.browser?.title ?? "" }
                },
                view.observe(\.url) { [weak self] _, _ in
                    Task { @MainActor in self?.address = self?.browser?.url?.absoluteString ?? "" }
                },
                view.observe(\.isLoading) { [weak self] _, _ in
                    Task { @MainActor in self?.loading = self?.browser?.isLoading == true }
                }
            ]
        } catch {
            guard generation == id else { return }
            close()
            self.error = "Couldn’t connect. Check the paired exit and try again."
        }
    }

    static func makeBrowser(port: UInt16) async throws -> WKWebView {
        guard let port = NWEndpoint.Port(rawValue: port), port != .any else { throw RelayError.disconnected }
        let config = WKWebViewConfiguration()
        let data = WKWebsiteDataStore.nonPersistent()
        var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: port))
        proxy.allowFailover = false
        data.proxyConfigurations = [proxy]
        guard data.proxyConfigurations.count == 1 else { throw RelayError.disconnected }
        config.websiteDataStore = data
        // Also restrict subresources, including insecure redirects and loopback
        // targets that an OS proxy stack might otherwise exempt from tunnelling.
        func rule(_ pattern: String, _ action: String = "block") -> [String: [String: String]] {
            ["trigger": ["url-filter": pattern], "action": ["type": action]]
        }
        let filters = [
            rule(".*"),
            rule(#"^https://[a-z0-9.-]+\.[a-z][a-z0-9-]+(:443)?/"#, "ignore-previous-rules")
        ] + ["localhost","local","localdomain","arpa","lan","internal","onion","test","home","invalid",#"ts\.net"#].map {
            rule(#"^https://[a-z0-9.-]+\.\#($0)(:443)?/"#)
        }
        let rules = String(decoding: try JSONEncoder().encode(filters), as: UTF8.self)
        guard let list = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "atlas-relay-https-1", encodedContentRuleList: rules) else { throw RelayError.disconnected }
        config.userContentController.add(list)
        config.userContentController.addUserScript(WKUserScript(source: """
        for (const name of ['RTCPeerConnection','webkitRTCPeerConnection','WebTransport']) {
            try { Object.defineProperty(window, name, {value: undefined, configurable: false}); } catch {}
        }
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        return WKWebView(frame: .zero, configuration: config)
    }

    func close() {
        generation = UUID()
        observers.removeAll()
        browser?.navigationDelegate = nil
        browser?.stopLoading()
        browser = nil
        tunnel.stop()
        loading = false
        connecting = false
        pageTitle = ""
        address = ""
    }

    func visit(_ value: String) {
        guard let browser, let url = RelayTarget.resolve(value) else {
            error = "Use a public HTTPS address or a search term."
            return
        }
        error = nil
        address = url.absoluteString
        browser.load(URLRequest(url: url))
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, RelayTarget.allowed(url), !action.shouldPerformDownload else {
            if action.targetFrame?.isMainFrame == true { error = "This window only opens public HTTPS pages." }
            decisionHandler(.cancel)
            return
        }
        if action.targetFrame == nil {
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated { webView.load(action.request) }
            return
        }
        if action.targetFrame?.isMainFrame == true { error = nil }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled {
            address = webView.url?.absoluteString ?? ""
            self.error = "This page couldn’t load through the relay."
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        close()
        error = "This session ended. Reconnect to start again."
    }
}
