import AppKit
import Network
import WebKit

// Keep links inside this transient view, including links in the context menu.
private final class PortalWebView: WKWebView {
    override func menu(for event: NSEvent) -> NSMenu? { nil }
}

@available(macOS 14.0, *)
@MainActor
final class Portal: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    private let activate: Bool
    private var window: NSWindow?
    private var browser: WKWebView?
    private var opened = false
    private var completion: ((String) -> Void)?
    private var timeout: Timer?
    private var currentNavigation: WKNavigation?
    private var committed = false

    var alive: Bool { window != nil }

    init(activate: Bool = true) {
        self.activate = activate
        super.init()
    }

    private func allowed(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host?.isEmpty == false else { return false }
        return url.user == nil && url.password == nil
    }

    func open(url: URL, port: UInt16, report: @escaping (String) -> Void) {
        guard !opened, allowed(url), port != 0, let endpointPort = NWEndpoint.Port(rawValue: port) else {
            report("failed reason=invalid-request")
            return
        }
        opened = true

        // Supply the original URL to WebKit. Never resolve the portal here or
        // retry it through an unconfigured view, URLSession or another browser.
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: endpointPort)
        var proxy = ProxyConfiguration(socksv5Proxy: endpoint)
        proxy.allowFailover = false
        let store = WKWebsiteDataStore.nonPersistent()
        store.proxyConfigurations = [proxy]
        guard store.proxyConfigurations.count == 1, store.proxyConfigurations.first?.allowFailover == false else {
            report("failed reason=proxy-unavailable")
            return
        }

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = PortalWebView(frame: .zero, configuration: configuration)
        view.uiDelegate = self
        view.navigationDelegate = self
        browser = view

        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1024, height: 768)
        let size = NSSize(width: min(840, screen.width * 0.9), height: min(720, screen.height * 0.85))
        let panel = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
        panel.title = "Wi-Fi Fix · 网络认证"
        panel.subtitle = "正在加载认证页…"
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.tabbingMode = .disallowed
        panel.delegate = self
        panel.contentView = view
        panel.center()
        window = panel
        completion = report
        if activate {
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFront(nil)
        }
        report("started")
        guard alive else { return }

        let timer = Timer(timeInterval: 20, target: self, selector: #selector(timedOut),
                          userInfo: nil, repeats: false)
        timeout = timer
        RunLoop.main.add(timer, forMode: .common)
        currentNavigation = view.load(URLRequest(url: url))
        if currentNavigation == nil { fail("navigation-error") }
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        browser?.navigationDelegate = nil
        browser?.uiDelegate = nil
        browser?.stopLoading()
        browser = nil
        window?.contentView = nil
        window = nil
        currentNavigation = nil
        finish("closed")
    }

    @objc private func timedOut() {
        // A slow page may still be usable. End only the observation, not the session.
        finish("unconfirmed")
    }

    private func finish(_ result: String) {
        guard let callback = completion else { return }
        completion = nil
        timeout?.invalidate()
        timeout = nil
        DispatchQueue.main.async { callback(result) }
    }

    private func fail(_ reason: String) {
        window?.subtitle = "认证页未能加载，请检查网络和证书。"
        finish("failed reason=" + reason)
    }

    // targetFrame == nil is a new-window request. Never forward a URL to the OS.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard webView === browser, let frame = action.targetFrame else { return .cancel }
        guard allowed(action.request.url), !action.shouldPerformDownload else {
            if frame.isMainFrame { fail(action.shouldPerformDownload ? "download" : "blocked-url") }
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard webView === browser else { return .cancel }
        guard allowed(response.response.url), response.canShowMIMEType else {
            if response.isForMainFrame { fail("unsupported-response") }
            return .cancel
        }
        // An HTTP error document may contain the hotel's own sign-in form.
        // Leave it visible without reporting a successful navigation.
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 400 {
            fail("http-error")
        }
        return .allow
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        nil
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // No custom trust decisions, credentials, or certificate overrides.
        completionHandler(.performDefaultHandling, nil)
    }

    func webView(_ webView: WKWebView, authenticationChallenge challenge: URLAuthenticationChallenge,
                 shouldAllowDeprecatedTLS decisionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
        decisionHandler(false)
    }

    // WebKit sends these lifecycle callbacks only for the main frame. Ignore
    // superseded navigations when a script redirects before the first load ends.
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView === browser else { return }
        currentNavigation = navigation
        committed = false
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard webView === browser, navigation === currentNavigation, allowed(webView.url) else { return }
        committed = true
        // The local title bar shows only the origin, never the query or fragment.
        if let url = webView.url, let scheme = url.scheme, let host = url.host {
            window?.subtitle = scheme + "://" + host + (url.port.map { ":\($0)" } ?? "")
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === browser, navigation === currentNavigation, committed, allowed(webView.url) else { return }
        finish("loaded")
    }

    private func navigationFailed(_ webView: WKWebView, _ navigation: WKNavigation?, _ error: Error) {
        guard webView === browser, navigation === currentNavigation else { return }
        // A provisional request can be cancelled by a valid JavaScript redirect.
        // Only constant reasons are allowed on the control pipe.
        let error = error as NSError
        guard error.domain == NSURLErrorDomain else { fail("navigation-error"); return }
        switch URLError.Code(rawValue: error.code) {
        case .cancelled: break
        case .cannotFindHost, .dnsLookupFailed: fail("dns-error")
        case .timedOut: fail("navigation-timeout")
        case .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet: fail("connection-error")
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
             .clientCertificateRequired: fail("tls-error")
        default: fail("navigation-error")
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationFailed(webView, navigation, error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationFailed(webView, navigation, error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === browser { fail("content-process-terminated") }
    }
}
