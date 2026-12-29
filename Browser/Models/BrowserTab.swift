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
    /// "Hide Toolbar" from the menu: keeps the bar shrunk to the site name until it is tapped.
    @Published private(set) var isToolbarHidden = false
    @Published private(set) var zoom: CGFloat = 1

    /// True while the tab is asleep to save memory. It wakes up when shown.
    @Published private(set) var isHibernated = false
    /// When the tab was last shown; the least recently used tabs sleep first.
    var lastActiveAt = Date()

    /// A URL restored from the last session (or a sleeping tab), loaded when the tab is shown.
    private(set) var pendingURL: URL?
    private var pendingTitle: String?
    /// Saved back/forward history to restore with the pending URL.
    private var pendingState: Any?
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
        messageProxy.onMessage = { [weak self] message in
            self?.handleShieldsMessage(message.body)
        }
        webView.configuration.userContentController.add(messageProxy, name: ShieldScripts.messageHandlerName)

        let mediaProxy = ScriptMessageProxy()
        mediaProxy.onMessage = { [weak self] message in
            self?.handleMediaLongPress(message)
        }
        webView.configuration.userContentController.add(mediaProxy, name: MediaScripts.messageHandlerName)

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
            // The empty page used while a tab sleeps isn't a real address.
            .map { $0?.absoluteString == "about:blank" ? nil : $0 }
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
        if let pendingTitle, !pendingTitle.isEmpty { return pendingTitle }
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

    func setPending(_ url: URL, title: String? = nil, state: Any? = nil) {
        pendingURL = url
        pendingTitle = title
        pendingState = state
        isBlank = false
    }

    func loadPendingIfNeeded() {
        lastActiveAt = Date()
        guard let pendingURL else { return }
        isHibernated = false
        if let state = pendingState {
            // Restores the page together with its back/forward history.
            pendingState = nil
            loadError = nil
            webView.interactionState = state
        } else {
            load(pendingURL)
        }
    }

    /// Puts the tab to sleep: frees the page's memory but keeps its history
    /// so it comes back exactly where it was.
    func hibernate() {
        guard !isBlank, !isHibernated, pendingURL == nil, let current = url else { return }
        pendingState = webView.interactionState
        pendingURL = current
        pendingTitle = title
        isHibernated = true
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
    }

    /// What to save for this tab when the app closes.
    var sessionEntry: SessionTab? {
        guard !isPrivate, let current = url ?? pendingURL else { return nil }
        let state = (url == nil ? pendingState : webView.interactionState) as? Data
        return SessionTab(url: current, title: displayTitle, state: state)
    }

    /// What to keep so a closed tab can be reopened.
    var closedRecord: ClosedTab? {
        guard !isPrivate, let current = url ?? pendingURL else { return nil }
        let state = url == nil ? pendingState : webView.interactionState
        return ClosedTab(url: current, title: displayTitle, state: state)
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
        // Scrolling up or loading a page must not bring back a toolbar the user hid.
        if isToolbarHidden && !collapsed { return }
        if isChromeCollapsed != collapsed { isChromeCollapsed = collapsed }
    }

    func setToolbarHidden(_ hidden: Bool) {
        isToolbarHidden = hidden
        setChromeCollapsed(hidden)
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
        if let url { store?.setDesktopMode(isDesktopMode, for: url) }
        reload()
    }

    func setZoom(_ value: CGFloat) {
        zoom = min(max(value, 0.5), 3)
        webView.pageZoom = zoom
        if let url { store?.setZoom(Double(zoom), for: url) }
    }

    // MARK: - Page tools

    func sharePDF() async {
        guard isWebPage else { return }
        do {
            let data = try await webView.pdf(configuration: WKPDFConfiguration())
            if let file = DownloadManager.temporaryFile(named: "\(displayTitle).pdf", data: data) {
                DownloadManager.share([file])
            }
        } catch {
            ToastCenter.shared.show("Couldn\u{2019}t create PDF", systemImage: "exclamationmark.triangle.fill")
        }
    }

    func shareScreenshot() async {
        guard isWebPage else { return }
        if let image = try? await webView.takeSnapshot(configuration: nil) {
            DownloadManager.share([image])
        }
    }

    /// Opens the page through Google Translate in the phone's language.
    func translate() {
        guard isWebPage, let url,
              var components = URLComponents(string: "https://translate.google.com/translate") else { return }
        let language = Locale.current.language.languageCode?.identifier ?? "en"
        components.queryItems = [
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: language),
            URLQueryItem(name: "u", value: url.absoluteString),
        ]
        if let translated = components.url { load(translated) }
    }

    func saveImage(from url: URL) async {
        await MediaGrabber.save([PageMedia(kind: .image, src: url.absoluteString)], from: webView, to: .photos)
    }

    // MARK: - Media downloads

    /// Pictures and videos currently on the page (including blob: files in web apps).
    func scanMedia() async -> [PageMedia] {
        guard isWebPage else { return [] }
        do {
            let result = try await webView.callAsyncJavaScript(
                MediaScripts.scanSource,
                arguments: [:],
                in: nil,
                contentWorld: .defaultClient
            )
            guard let json = result as? String, let data = json.data(using: .utf8) else { return [] }
            return try JSONDecoder().decode([PageMedia].self, from: data)
        } catch {
            return []
        }
    }

    func saveMedia(_ items: [PageMedia], to destination: MediaDestination) async {
        await MediaGrabber.save(items, from: webView, to: destination)
    }

    private func handleMediaLongPress(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let src = body["src"] as? String, !src.isEmpty,
              let kind = PageMedia.Kind(rawValue: body["kind"] as? String ?? "") else { return }
        let frame = message.frameInfo.isMainFrame ? nil : message.frameInfo
        MediaGrabber.showActions(for: PageMedia(kind: kind, src: src), webView: webView, frame: frame)
    }

    /// The picture inside a link, if the long-pressed link wraps an image.
    private func imageURL(insideLinkTo link: URL) async -> URL? {
        let script = """
        const a = Array.from(document.querySelectorAll('a[href]')).find(function (e) { return e.href === href; });
        const img = a ? a.querySelector('img') : null;
        return img ? (img.currentSrc || img.src || null) : null;
        """
        let result = try? await webView.callAsyncJavaScript(
            script,
            arguments: ["href": link.absoluteString],
            in: nil,
            contentWorld: .defaultClient
        )
        guard let string = result as? String else { return nil }
        return URL(string: string)
    }

    private func linkMenu(for link: URL, imageURL: URL?) -> UIMenu {
        let openActions: [UIMenuElement] = [
            UIAction(title: "Open in New Tab", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in
                guard let self else { return }
                self.store?.openLink(link, privateTab: self.isPrivate, inBackground: false)
            },
            UIAction(title: "Open in Background", image: UIImage(systemName: "square.stack")) { [weak self] _ in
                guard let self else { return }
                self.store?.openLink(link, privateTab: self.isPrivate, inBackground: true)
            },
            UIAction(title: "Open in Private Tab", image: UIImage(systemName: "hand.raised")) { [weak self] _ in
                self?.store?.openLink(link, privateTab: true, inBackground: false)
            },
        ]
        var otherActions: [UIMenuElement] = [
            UIAction(title: "Copy Link", image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.url = link
                Haptics.tap()
                ToastCenter.shared.show("Link copied")
            },
            UIAction(title: "Share Link", image: UIImage(systemName: "square.and.arrow.up")) { _ in
                DownloadManager.share([link])
            },
            UIAction(title: "Add to Reading List", image: UIImage(systemName: "eyeglasses")) { [weak self] _ in
                self?.store?.addToReadingList(url: link, title: link.displayHost)
            },
        ]
        if let imageURL {
            otherActions.append(UIAction(title: "Save Image", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
                Task { await self?.saveImage(from: imageURL) }
            })
        }
        return UIMenu(title: link.absoluteString, children: [
            UIMenu(title: "", options: .displayInline, children: openActions),
            UIMenu(title: "", options: .displayInline, children: otherActions),
        ])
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
                contentWorld: .defaultClient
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

        if store.longPressSavesMedia {
            controller.addUserScript(WKUserScript(
                source: MediaScripts.longPressSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))
        }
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
            isDesktopMode = store?.siteView(for: url).desktopMode ?? false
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
        if let committed = webView.url, ["http", "https"].contains(committed.scheme?.lowercased() ?? "") {
            pendingURL = nil
            pendingTitle = nil
            zoom = CGFloat(store?.siteView(for: committed).zoom ?? 1)
            webView.pageZoom = zoom
        }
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

    /// Long-press menu for links: open in new/background/private tab, copy, share, save image.
    func webView(_ webView: WKWebView,
                 contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo) async -> UIContextMenuConfiguration? {
        guard let link = elementInfo.linkURL,
              let scheme = link.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        let imageURL = await imageURL(insideLinkTo: link)
        let menu = linkMenu(for: link, imageURL: imageURL)
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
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
    var onMessage: ((WKScriptMessage) -> Void)?

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        onMessage?(message)
    }
}
