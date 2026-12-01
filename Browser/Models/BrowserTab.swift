import SwiftUI
import WebKit
import Combine

/// One browser tab: owns a WKWebView, applies Shields to each page it loads,
/// and mirrors the web view's state for SwiftUI.
@MainActor
final class BrowserTab: NSObject, ObservableObject, Identifiable {
    struct LoadError: Equatable {
        let message: String
        let url: URL?
    }

    let id = UUID()
    let isPrivate: Bool
    let webView: WKWebView
    weak var store: BrowserStore?

    @Published private(set) var title = ""
    @Published private(set) var url: URL?
    @Published private(set) var progress: Double = 0
    @Published private(set) var isLoading = false
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var snapshot: UIImage?
    @Published private(set) var loadError: LoadError?
    /// True until the tab loads its first page (the new tab page is shown).
    @Published private(set) var isBlank = true

    // Shields state for the current page.
    @Published private(set) var shields = ShieldSettings()
    @Published private(set) var blockedCount = 0
    @Published private(set) var blockedByDomain: [String: Int] = [:]

    @Published private(set) var isDesktopMode = false
    /// True while the user scrolls down a page; the address bar shrinks to the site name.
    @Published private(set) var isChromeCollapsed = false
    @Published private(set) var zoom: CGFloat = 1

    /// A URL restored from the last session, loaded when the tab is first shown.
    private(set) var pendingURL: URL?
    /// Host we just upgraded from http to https, so we can fall back if https fails.
    private var upgradedHost: String?
    private var lastScrollOffset: CGFloat = 0
    private var cancellables = Set<AnyCancellable>()
    private let refreshControl = UIRefreshControl()

    var onPageFinished: ((BrowserTab) -> Void)?
    /// Creates a linked pop-up tab (target="_blank" links, window.open, sign-in windows).
    var onCreatePopup: ((WKWebViewConfiguration) -> BrowserTab?)?
    /// Called when the page asks to close its window (window.close()).
    var onRequestClose: ((BrowserTab) -> Void)?

    init(configuration: WKWebViewConfiguration, isPrivate: Bool) {
        self.isPrivate = isPrivate
        self.webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()

        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = true
        webView.isFindInteractionEnabled = true
        webView.navigationDelegate = self
        webView.uiDelegate = self

        let messageProxy = ScriptMessageProxy()
        messageProxy.onMessage = { [weak self] body in
            self?.handleShieldsMessage(body)
        }
        webView.configuration.userContentController.add(messageProxy, name: ShieldScripts.messageHandlerName)

        // Pull down to reload.
        refreshControl.addTarget(self, action: #selector(handlePullToRefresh), for: .valueChanged)
        webView.scrollView.refreshControl = refreshControl
        // Room for the floating address bar at the bottom of the page.
        webView.scrollView.contentInset.bottom = 56
        webView.scrollView.verticalScrollIndicatorInsets.bottom = 56
        webView.scrollView.publisher(for: \.contentOffset)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] offset in
                self?.handleScroll(offset.y)
            }
            .store(in: &cancellables)

        webView.publisher(for: \.title).map { $0 ?? "" }
            .receive(on: DispatchQueue.main).assign(to: &$title)
        webView.publisher(for: \.url)
            .receive(on: DispatchQueue.main).assign(to: &$url)
        webView.publisher(for: \.estimatedProgress)
            .receive(on: DispatchQueue.main).assign(to: &$progress)
        webView.publisher(for: \.isLoading)
            .receive(on: DispatchQueue.main).assign(to: &$isLoading)
        webView.publisher(for: \.canGoBack)
            .receive(on: DispatchQueue.main).assign(to: &$canGoBack)
        webView.publisher(for: \.canGoForward)
            .receive(on: DispatchQueue.main).assign(to: &$canGoForward)
    }

    // MARK: - Display helpers

    var displayTitle: String {
        if !title.isEmpty { return title }
        if let current = url ?? pendingURL { return current.displayHost }
        return isPrivate ? "Private Tab" : "New Tab"
    }

    var addressDisplay: String {
        (url ?? pendingURL)?.displayHost ?? ""
    }

    var isSecure: Bool { url?.scheme?.lowercased() == "https" }

    var isWebPage: Bool {
        guard !isBlank, let scheme = url?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    // MARK: - Navigation

    func load(_ url: URL) {
        pendingURL = nil
        isBlank = false
        loadError = nil
        webView.load(URLRequest(url: url))
    }

    /// Used for pop-ups, which WebKit loads itself instead of through load(_:).
    func markOpenedByPage() {
        isBlank = false
    }

    func setPending(_ url: URL) {
        pendingURL = url
        isBlank = false
    }

    func loadPendingIfNeeded() {
        if let pendingURL { load(pendingURL) }
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func stop() { webView.stopLoading() }

    func reload() {
        if let failed = loadError?.url {
            load(failed)
        } else if let pendingURL {
            load(pendingURL)
        } else if webView.url != nil {
            webView.reload()
        }
    }

    func setChromeCollapsed(_ collapsed: Bool) {
        if isChromeCollapsed != collapsed { isChromeCollapsed = collapsed }
    }

    private func handleScroll(_ y: CGFloat) {
        let scrollView = webView.scrollView
        let delta = y - lastScrollOffset
        lastScrollOffset = y
        // Only react to the user's own scrolling, not page-driven jumps.
        guard scrollView.isTracking || scrollView.isDecelerating else { return }
        if y <= 10 {
            setChromeCollapsed(false)
        } else if delta > 6 {
            setChromeCollapsed(true)
        } else if delta < -6 {
            setChromeCollapsed(false)
        }
    }

    @objc private func handlePullToRefresh() {
        reload()
    }

    private func endRefreshing() {
        if refreshControl.isRefreshing { refreshControl.endRefreshing() }
    }

    func showFindInPage() {
        webView.findInteraction?.presentFindNavigator(showingReplace: false)
    }

    func toggleDesktopMode() {
        isDesktopMode.toggle()
        reload()
    }

    func setZoom(_ value: CGFloat) {
        zoom = min(max(value, 0.5), 3)
        webView.pageZoom = zoom
    }

    func captureSnapshot() async {
        guard !isBlank, pendingURL == nil else { return }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = NSNumber(value: 400)
        if let image = try? await webView.takeSnapshot(configuration: config) {
            snapshot = image
        }
    }

    // MARK: - Night Mode

    func applyNightMode(_ enabled: Bool) {
        webView.overrideUserInterfaceStyle = enabled ? .dark : .unspecified
        guard isWebPage else { return }
        let script = enabled ? ShieldScripts.nightModeSource : ShieldScripts.nightModeRemovalSource
        webView.evaluateJavaScript(script, completionHandler: nil)
        // Keep the injected scripts in sync for the next page in this tab.
        if let url {
            configureContent(for: url)
        }
    }

    // MARK: - Reader Mode

    func extractReaderArticle() async -> ReaderArticle? {
        guard isWebPage else { return nil }
        do {
            let result = try await webView.callAsyncJavaScript(
                ShieldScripts.readerSource,
                arguments: [:],
                in: nil,
                in: .defaultClient
            )
            guard let json = result as? String, let data = json.data(using: .utf8) else { return nil }
            let article = try JSONDecoder().decode(ReaderArticle.self, from: data)
            return article.blocks.isEmpty ? nil : article
        } catch {
            return nil
        }
    }

    // MARK: - Shields

    /// Installs the content rules and scripts for the site about to load.
    @discardableResult
    private func configureContent(for url: URL) -> ShieldSettings {
        let settings = store?.effectiveShields(for: url) ?? .allOff
        shields = settings

        let controller = webView.configuration.userContentController
        controller.removeAllContentRuleLists()
        controller.removeAllUserScripts()

        guard let store else { return settings }

        if settings.blockAdsAndTrackers {
            if let list = store.adBlockRuleList { controller.add(list) }
            controller.addUserScript(WKUserScript(
                source: ShieldScripts.counterSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))
        }
        if settings.blockCookieNotices, let list = store.cookieNoticeRuleList {
            controller.add(list)
        }
        if settings.blockFingerprinting {
            controller.addUserScript(WKUserScript(
                source: ShieldScripts.fingerprintSource(seed: store.fingerprintSeed(for: url)),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))
        }
        if store.isNightModeEnabled {
            controller.addUserScript(WKUserScript(
                source: ShieldScripts.nightModeSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            ))
        }
        return settings
    }

    private func handleShieldsMessage(_ body: Any) {
        guard let message = body as? [String: Any],
              let domain = message["domain"] as? String else { return }
        blockedCount += 1
        blockedByDomain[domain, default: 0] += 1
        store?.recordBlocked(domain: domain)
    }

    private func httpsUpgrade(for url: URL) -> URL? {
        guard url.scheme?.lowercased() == "http",
              url.port == nil,
              let host = url.host()?.lowercased(),
              host.contains("."),
              host.range(of: #"^[\d.]+$"#, options: .regularExpression) == nil,
              !host.hasSuffix(".local"),
              store?.isHTTPSUnavailable(host) != true,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = "https"
        return components.url
    }

    private func handle(_ error: Error) {
        let nsError = error as NSError
        // Cancelled loads and "frame load interrupted" (e.g. downloads) aren't real failures.
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return }

        let failingURL = nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL

        // An https upgrade failed: remember the site and fall back to http.
        if let failingURL,
           failingURL.scheme?.lowercased() == "https",
           let host = failingURL.host()?.lowercased(),
           host == upgradedHost,
           var components = URLComponents(url: failingURL, resolvingAgainstBaseURL: false) {
            upgradedHost = nil
            store?.markHTTPSUnavailable(host)
            components.scheme = "http"
            if let httpURL = components.url {
                webView.load(URLRequest(url: httpURL))
                return
            }
        }

        loadError = LoadError(message: nsError.localizedDescription, url: failingURL ?? webView.url)
    }
}

// MARK: - WKNavigationDelegate

extension BrowserTab: WKNavigationDelegate {
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        // Links marked as downloads (<a download>) are saved instead of opened.
        if navigationAction.shouldPerformDownload {
            return (.download, preferences)
        }

        guard let url = navigationAction.request.url,
              let scheme = url.scheme?.lowercased() else { return (.allow, preferences) }

        let webSchemes: Set<String> = ["http", "https", "about", "data", "blob", "file", "javascript"]
        guard webSchemes.contains(scheme) else {
            // tel:, mailto:, maps:, App Store links, etc. are handed to iOS.
            _ = await UIApplication.shared.open(url)
            return (.cancel, preferences)
        }

        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        if isMainFrame && (scheme == "http" || scheme == "https") {
            let settings = store?.effectiveShields(for: url) ?? .allOff
            if settings.upgradeToHTTPS, let secureURL = httpsUpgrade(for: url) {
                upgradedHost = secureURL.host()?.lowercased()
                store?.recordHTTPSUpgrade()
                Task { @MainActor [weak self] in
                    self?.webView.load(URLRequest(url: secureURL))
                }
                return (.cancel, preferences)
            }
            configureContent(for: url)
        }

        preferences.allowsContentJavaScript = !shields.blockScripts
        preferences.preferredContentMode = isDesktopMode ? .desktop : .mobile
        return (.allow, preferences)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loadError = nil
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        setChromeCollapsed(false)
        blockedCount = 0
        blockedByDomain = [:]
        if zoom != 1 { webView.pageZoom = zoom }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        endRefreshing()
        if webView.url?.scheme?.lowercased() == "https" { upgradedHost = nil }
        onPageFinished?(self)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        endRefreshing()
        handle(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        endRefreshing()
    }

    /// Files the page can't display, or that the server marks as attachments, are downloaded.
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if let http = navigationResponse.response as? HTTPURLResponse,
           let disposition = http.value(forHTTPHeaderField: "Content-Disposition"),
           disposition.lowercased().hasPrefix("attachment") {
            return .download
        }
        return navigationResponse.canShowMIMEType ? .allow : .download
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        DownloadManager.shared.track(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        DownloadManager.shared.track(download)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // The page's process crashed (often memory pressure); reload it.
        webView.reload()
    }
}

// MARK: - WKUIDelegate

extension BrowserTab: WKUIDelegate {
    /// Links with target="_blank" (or window.open) open in a new tab.
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil else { return nil }
        // Return a real web view built from WebKit's configuration so the pop-up
        // stays linked to this page (window.opener). Google and other sign-in
        // flows depend on this.
        if let popup = onCreatePopup?(configuration) {
            return popup.webView
        }
        webView.load(navigationAction.request)
        return nil
    }

    func webViewDidClose(_ webView: WKWebView) {
        onRequestClose?(self)
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        await JavaScriptDialogs.alert(message: message, host: frame.request.url?.host())
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await JavaScriptDialogs.confirm(message: message, host: frame.request.url?.host())
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        await JavaScriptDialogs.prompt(message: prompt, defaultText: defaultText, host: frame.request.url?.host())
    }
}

/// Forwards script messages without the user content controller retaining the tab.
@MainActor
final class ScriptMessageProxy: NSObject, WKScriptMessageHandler {
    var onMessage: ((Any) -> Void)?

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        onMessage?(message.body)
    }
}
