import SwiftUI
import WebKit
import Combine
import AVFAudio

/// App-wide state: tabs, Shields, bookmarks, history, stats and settings.
@MainActor
final class BrowserStore: ObservableObject {
    private enum Keys {
        static let bookmarks = "bookmarks"
        static let history = "history"
        static let searchEngine = "searchEngine"
        static let session = "sessionURLs"
        static let sessionSelected = "sessionSelectedIndex"
        static let globalShields = "globalShields"
        static let siteShields = "siteShields"
        static let stats = "privacyStats"
        static let nightMode = "nightMode"
        static let privateOnly = "privateBrowsingOnly"
        static let clearOnExit = "clearDataOnExit"
        static let searchSuggestions = "searchSuggestions"
        static let sessionTabs = "sessionTabs.v2"
        static let readingList = "readingList"
        static let siteView = "siteViewSettings"
        static let customSearch = "customSearchTemplate"
        static let backgroundAudio = "backgroundAudio"
        static let longPressMedia = "longPressSavesMedia"
        static let webApps = WebAppLibrary.storageKey
    }

    // MARK: Published state

    @Published private(set) var tabs: [BrowserTab] = []
    @Published var selectedTabID: UUID?
    @Published private(set) var bookmarks: [Bookmark] = []
    @Published private(set) var history: [HistoryEntry] = []
    @Published private(set) var siteShields: [String: SiteShields] = [:]
    @Published private(set) var stats = PrivacyStats()
    @Published private(set) var recentlyClosed: [ClosedTab] = []
    @Published private(set) var readingList: [ReadingItem] = []
    /// Sites added as apps (full screen, from the start page or Home Screen).
    @Published private(set) var webApps: [WebApp] = []
    /// The web app showing full screen, if any.
    @Published var activeWebApp: WebApp?
    /// Each web app keeps its own tab, so switching back is instant.
    private var webAppTabs: [UUID: BrowserTab] = [:]
    /// Incremented to ask the browser screen to focus the address bar (⌘L).
    @Published private(set) var focusAddressBarRequest = 0

    /// Search URL with %s where the search words go, used when the engine is "Custom".
    @Published var customSearchTemplate: String {
        didSet { defaults.set(customSearchTemplate, forKey: Keys.customSearch) }
    }

    /// Long-press pictures and videos (also in Telegram and WhatsApp Web) to save them.
    @Published var longPressSavesMedia: Bool {
        didSet {
            UserDefaults.standard.set(longPressSavesMedia, forKey: Keys.longPressMedia)
        }
    }

    @Published var allowsBackgroundAudio: Bool {
        didSet {
            defaults.set(allowsBackgroundAudio, forKey: Keys.backgroundAudio)
            Self.applyAudioSession(allowsBackgroundAudio)
        }
    }

    @Published var searchEngine: SearchEngine {
        didSet { defaults.set(searchEngine.rawValue, forKey: Keys.searchEngine) }
    }

    @Published var globalShields: ShieldSettings {
        didSet { Self.encode(globalShields, key: Keys.globalShields) }
    }

    @Published var isNightModeEnabled: Bool {
        didSet {
            defaults.set(isNightModeEnabled, forKey: Keys.nightMode)
            for tab in tabs { tab.applyNightMode(isNightModeEnabled) }
        }
    }

    @Published var isPrivateBrowsingOnly: Bool {
        didSet { defaults.set(isPrivateBrowsingOnly, forKey: Keys.privateOnly) }
    }

    @Published var clearDataOnExit: Bool {
        didSet { defaults.set(clearDataOnExit, forKey: Keys.clearOnExit) }
    }

    @Published var showSearchSuggestions: Bool {
        didSet { defaults.set(showSearchSuggestions, forKey: Keys.searchSuggestions) }
    }

    // MARK: Private state

    private let defaults = UserDefaults.standard
    private let maxHistoryEntries = 2000
    private(set) var adBlockRuleList: WKContentRuleList?
    private(set) var cookieNoticeRuleList: WKContentRuleList?
    private var contentBlockerTask: Task<Void, Never>?
    /// Shared, in-memory-only storage for private tabs. Replaced when the last private tab closes.
    private var privateDataStore: WKWebsiteDataStore
    private var httpsUnavailableHosts: Set<String> = []
    private var fingerprintSeeds: [String: UInt32] = [:]
    private var siteViewSettings: [String: SiteViewSettings] = [:]
    private var pendingBlockedCount = 0
    private var pendingTrackerCounts: [String: Int] = [:]
    private var pendingHTTPSUpgrades = 0
    private var statsFlushTask: Task<Void, Never>?
    private var saveTasks: [String: Task<Void, Never>] = [:]
    private var cancellables = Set<AnyCancellable>()
    /// Background tabs kept fully loaded; older ones go to sleep to save memory.
    private let maxLiveBackgroundTabs = 5

    init() {
        let defaults = UserDefaults.standard
        searchEngine = SearchEngine(rawValue: defaults.string(forKey: Keys.searchEngine) ?? "") ?? .brave
        globalShields = Self.decode(ShieldSettings.self, key: Keys.globalShields) ?? ShieldSettings()
        isNightModeEnabled = defaults.bool(forKey: Keys.nightMode)
        isPrivateBrowsingOnly = defaults.bool(forKey: Keys.privateOnly)
        clearDataOnExit = defaults.bool(forKey: Keys.clearOnExit)
        showSearchSuggestions = defaults.bool(forKey: Keys.searchSuggestions)
        customSearchTemplate = defaults.string(forKey: Keys.customSearch) ?? "https://duckduckgo.com/?q=%s"
        allowsBackgroundAudio = defaults.bool(forKey: Keys.backgroundAudio)
        longPressSavesMedia = defaults.object(forKey: Keys.longPressMedia) as? Bool ?? true
        privateDataStore = WKWebsiteDataStore.nonPersistent()

        bookmarks = Self.decode([Bookmark].self, key: Keys.bookmarks) ?? Self.defaultBookmarks
        history = Self.decode([HistoryEntry].self, key: Keys.history) ?? []
        siteShields = Self.decode([String: SiteShields].self, key: Keys.siteShields) ?? [:]
        stats = Self.decode(PrivacyStats.self, key: Keys.stats) ?? PrivacyStats()
        readingList = Self.decode([ReadingItem].self, key: Keys.readingList) ?? []
        siteViewSettings = Self.decode([String: SiteViewSettings].self, key: Keys.siteView) ?? [:]
        webApps = Self.decode([WebApp].self, key: Keys.webApps) ?? []
        QuickActions.update(webApps)
        Self.applyAudioSession(allowsBackgroundAudio)

        NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.hibernateBackgroundTabs()
            }
            .store(in: &cancellables)

        restoreSession()
        if tabs.isEmpty { newTab(isPrivate: false) }

        contentBlockerTask = Task { [weak self] in
            await self?.compileContentBlockers()
        }
    }

    // MARK: - Tabs

    var selectedTab: BrowserTab? {
        tabs.first { $0.id == selectedTabID }
    }

    func visibleTabs(isPrivate: Bool) -> [BrowserTab] {
        tabs.filter { $0.isPrivate == isPrivate }
    }

    @discardableResult
    func newTab(isPrivate requestedPrivate: Bool, url: URL? = nil, select: Bool = true,
                popupConfiguration: WKWebViewConfiguration? = nil) -> BrowserTab {
        let isPrivate = requestedPrivate || isPrivateBrowsingOnly
        let configuration: WKWebViewConfiguration
        if let popupConfiguration {
            // Keep WebKit's configuration (it links the pop-up to its opener),
            // but give the tab its own scripts and content rules.
            popupConfiguration.userContentController = WKUserContentController()
            popupConfiguration.applicationNameForUserAgent = Self.safariUserAgentSuffix
            configuration = popupConfiguration
        } else {
            configuration = makeConfiguration(isPrivate: isPrivate)
        }
        let tab = BrowserTab(configuration: configuration, isPrivate: isPrivate)
        if popupConfiguration != nil { tab.markOpenedByPage() }
        tab.store = self
        tab.onPageFinished = { [weak self] tab in
            self?.recordVisit(tab)
        }
        tab.onCreatePopup = { [weak self] configuration in
            self?.newTab(isPrivate: isPrivate, popupConfiguration: configuration)
        }
        tab.onRequestClose = { [weak self] tab in
            self?.closeTab(tab)
        }
        if isNightModeEnabled {
            tab.webView.overrideUserInterfaceStyle = .dark
        }
        tabs.append(tab)
        if let url { tab.load(url) }
        if select {
            selectedTabID = tab.id
            enforceLiveTabLimit()
        }
        return tab
    }

    func select(_ tab: BrowserTab) {
        tab.lastActiveAt = Date()
        selectedTabID = tab.id
        enforceLiveTabLimit()
    }

    /// Switches to the next (+1) or previous (-1) tab of the same kind.
    @discardableResult
    func selectAdjacentTab(to tab: BrowserTab, offset: Int) -> Bool {
        let group = visibleTabs(isPrivate: tab.isPrivate)
        guard let index = group.firstIndex(where: { $0.id == tab.id }),
              group.indices.contains(index + offset) else { return false }
        select(group[index + offset])
        Haptics.tap()
        return true
    }

    /// Opens a link from a page's long-press menu.
    func openLink(_ url: URL, privateTab: Bool, inBackground: Bool) {
        newTab(isPrivate: privateTab, url: url, select: !inBackground)
        Haptics.tap()
        if inBackground {
            ToastCenter.shared.show("Opened in background tab", systemImage: "square.stack.fill")
        }
    }

    func reopenClosedTab(_ record: ClosedTab? = nil) {
        guard let record = record ?? recentlyClosed.first else { return }
        recentlyClosed.removeAll { $0.id == record.id }
        let tab = newTab(isPrivate: false)
        tab.setPending(record.url, title: record.title, state: record.state)
        Haptics.tap()
    }

    // MARK: - Web apps

    func addWebApp(_ app: WebApp) {
        webApps.removeAll { $0.id == app.id }
        webApps.append(app)
        saveWebApps()
    }

    func removeWebApp(_ app: WebApp) {
        webApps.removeAll { $0.id == app.id }
        webAppTabs[app.id] = nil
        if activeWebApp?.id == app.id { activeWebApp = nil }
        saveWebApps()
        if app.separateLogin {
            WKWebsiteDataStore.remove(forIdentifier: app.id) { _ in }
        }
    }

    func openWebApp(id: UUID) {
        guard let app = webApps.first(where: { $0.id == id }) else {
            ToastCenter.shared.show("That app was removed", systemImage: "exclamationmark.triangle.fill")
            return
        }
        activeWebApp = app
    }

    func closeWebApp() {
        activeWebApp = nil
    }

    /// Leaves the web app and opens the page in a normal browser tab.
    func openInBrowser(_ url: URL) {
        activeWebApp = nil
        newTab(isPrivate: false, url: url)
    }

    func webAppTab(for app: WebApp) -> BrowserTab {
        if let tab = webAppTabs[app.id] { return tab }
        let configuration = makeConfiguration(isPrivate: false)
        if app.separateLogin {
            configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: app.id)
        }
        let tab = BrowserTab(configuration: configuration, isPrivate: false)
        tab.store = self
        // Pop-ups (e.g. "Log in with Facebook") open inside the app window.
        tab.onCreatePopup = nil
        if isNightModeEnabled {
            tab.webView.overrideUserInterfaceStyle = .dark
        }
        tab.load(app.url)
        webAppTabs[app.id] = tab
        return tab
    }

    /// Handles a request from Shortcuts, a Home Screen icon, the app icon menu or a link.
    func handle(_ request: LaunchRouter.Request) {
        switch request {
        case .webApp(let id):
            openWebApp(id: id)
        case .url(let url):
            openInBrowser(url)
        }
    }

    private func saveWebApps() {
        if let data = try? JSONEncoder().encode(webApps) {
            defaults.set(data, forKey: Keys.webApps)
        }
        QuickActions.update(webApps)
    }

    func requestAddressBarFocus() {
        focusAddressBarRequest += 1
    }

    // MARK: - Memory: sleeping tabs

    /// Keeps only the most recently used background tabs loaded.
    private func enforceLiveTabLimit() {
        let live = tabs
            .filter { $0.id != selectedTabID && !$0.isBlank && !$0.isHibernated && $0.pendingURL == nil }
            .sorted { $0.lastActiveAt > $1.lastActiveAt }
        guard live.count > maxLiveBackgroundTabs else { return }
        for tab in live.dropFirst(maxLiveBackgroundTabs) {
            Task {
                await tab.captureSnapshot()
                tab.hibernate()
            }
        }
    }

    /// Called when iOS warns about low memory: every background tab goes to sleep.
    func hibernateBackgroundTabs() {
        for tab in tabs where tab.id != selectedTabID {
            tab.hibernate()
        }
    }

    func closeTab(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        let modeIndex = visibleTabs(isPrivate: tab.isPrivate).firstIndex { $0.id == tab.id } ?? 0
        if let record = tab.closedRecord {
            recentlyClosed.insert(record, at: 0)
            if recentlyClosed.count > 15 { recentlyClosed.removeLast(recentlyClosed.count - 15) }
        }
        tab.stop()
        tabs.remove(at: index)

        if tab.isPrivate && visibleTabs(isPrivate: true).isEmpty {
            // Throw away cookies & cache from the private session.
            privateDataStore = WKWebsiteDataStore.nonPersistent()
        }

        if selectedTabID == tab.id {
            let sameMode = visibleTabs(isPrivate: tab.isPrivate)
            let neighbour = sameMode.isEmpty ? nil : sameMode[min(modeIndex, sameMode.count - 1)]
            selectedTabID = neighbour?.id ?? tabs.last?.id
        }

        if tabs.isEmpty { newTab(isPrivate: false) }
    }

    func closeAllTabs(isPrivate: Bool) {
        for tab in visibleTabs(isPrivate: isPrivate) {
            closeTab(tab)
        }
    }

    func submit(_ input: String, in tab: BrowserTab) {
        guard let url = AddressParser.destination(for: input, search: { [weak self] query in
            self?.searchURL(for: query)
        }) else { return }
        tab.load(url)
    }

    func searchURL(for query: String) -> URL? {
        guard searchEngine == .custom else { return searchEngine.searchURL(for: query) }
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)?
            .replacingOccurrences(of: "&", with: "%26")
            .replacingOccurrences(of: "+", with: "%2B") ?? query
        let template = customSearchTemplate.trimmingCharacters(in: .whitespaces)
        if template.contains("%s"), let url = URL(string: template.replacingOccurrences(of: "%s", with: encoded)) {
            return url
        }
        return SearchEngine.duckDuckGo.searchURL(for: query)
    }

    private static func applyAudioSession(_ background: Bool) {
        // .playback keeps web audio playing when the app is in the background or the phone is locked.
        try? AVAudioSession.sharedInstance().setCategory(background ? .playback : .soloAmbient, mode: .default)
    }

    /// Makes the browser identify itself like Safari. Without the "Version/… Safari/…"
    /// part, Google (and some other sites) treat it as an embedded web view and
    /// refuse to sign in.
    static let safariUserAgentSuffix: String = {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        return "Version/\(major).0 Mobile/15E148 Safari/604.1"
    }()

    private func makeConfiguration(isPrivate: Bool) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = isPrivate ? privateDataStore : WKWebsiteDataStore.default()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.applicationNameForUserAgent = Self.safariUserAgentSuffix
        config.mediaTypesRequiringUserActionForPlayback = .audio
        return config
    }

    // MARK: - App lifecycle

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .inactive:
            saveSession()
            flushStats()
            flushPendingSaves()
        case .background:
            saveSession()
            flushStats()
            flushPendingSaves()
            if clearDataOnExit {
                clearHistory()
                Task { await clearWebsiteData() }
            }
        default:
            break
        }
    }

    func saveSession() {
        let entries = visibleTabs(isPrivate: false).compactMap { $0.sessionEntry }
        Self.encode(entries, key: Keys.sessionTabs)
        let saved = visibleTabs(isPrivate: false).filter { $0.sessionEntry != nil }
        if let selected = selectedTab, let index = saved.firstIndex(where: { $0.id == selected.id }) {
            defaults.set(index, forKey: Keys.sessionSelected)
        }
    }

    private func restoreSession() {
        if let entries = Self.decode([SessionTab].self, key: Keys.sessionTabs) {
            for entry in entries {
                let tab = newTab(isPrivate: false, select: false)
                tab.setPending(entry.url, title: entry.title, state: entry.state)
            }
        } else {
            // Older versions only saved addresses.
            let urls = (defaults.stringArray(forKey: Keys.session) ?? []).compactMap(URL.init(string:))
            for url in urls {
                let tab = newTab(isPrivate: false, select: false)
                tab.setPending(url)
            }
        }
        let index = defaults.integer(forKey: Keys.sessionSelected)
        selectedTabID = tabs.indices.contains(index) ? tabs[index].id : tabs.last?.id
    }

    // MARK: - Shields

    /// Waits until the ad-block and cookie-notice rule lists are ready.
    func waitForContentBlockers() async {
        await contentBlockerTask?.value
    }

    private func compileContentBlockers() async {
        let ruleStore: WKContentRuleListStore = WKContentRuleListStore.default()
        do {
            adBlockRuleList = try await ruleStore.compileContentRuleList(
                forIdentifier: ContentBlocker.adsIdentifier,
                encodedContentRuleList: ContentBlocker.adsRulesJSON()
            )
        } catch {
            print("Ad-block rules failed to compile: \(error)")
        }
        do {
            cookieNoticeRuleList = try await ruleStore.compileContentRuleList(
                forIdentifier: ContentBlocker.cookieNoticesIdentifier,
                encodedContentRuleList: ContentBlocker.cookieNoticeRulesJSON()
            )
        } catch {
            print("Cookie-notice rules failed to compile: \(error)")
        }
    }

    static func siteKey(for url: URL) -> String? {
        guard let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The protections that apply to a URL, taking per-site changes into account.
    func effectiveShields(for url: URL) -> ShieldSettings {
        guard let key = Self.siteKey(for: url) else { return globalShields }
        if let site = siteShields[key] {
            return site.isEnabled ? site.settings : .allOff
        }
        return globalShields
    }

    func shieldsEnabled(for url: URL) -> Bool {
        guard let key = Self.siteKey(for: url) else { return true }
        return siteShields[key]?.isEnabled ?? true
    }

    func siteSettings(for url: URL) -> ShieldSettings {
        guard let key = Self.siteKey(for: url) else { return globalShields }
        return siteShields[key]?.settings ?? globalShields
    }

    func setShieldsEnabled(_ enabled: Bool, for url: URL) {
        guard let key = Self.siteKey(for: url) else { return }
        var site = siteShields[key] ?? SiteShields(isEnabled: true, settings: globalShields)
        site.isEnabled = enabled
        storeSiteShields(site, key: key)
    }

    func updateSiteSettings(_ settings: ShieldSettings, for url: URL) {
        guard let key = Self.siteKey(for: url) else { return }
        var site = siteShields[key] ?? SiteShields(isEnabled: true, settings: globalShields)
        site.settings = settings
        storeSiteShields(site, key: key)
    }

    func resetSiteShields(key: String) {
        siteShields[key] = nil
        Self.encode(siteShields, key: Keys.siteShields)
    }

    func resetAllSiteShields() {
        siteShields.removeAll()
        Self.encode(siteShields, key: Keys.siteShields)
    }

    private func storeSiteShields(_ site: SiteShields, key: String) {
        // A site that matches the global defaults doesn't need its own entry.
        if site.isEnabled && site.settings == globalShields {
            siteShields[key] = nil
        } else {
            siteShields[key] = site
        }
        Self.encode(siteShields, key: Keys.siteShields)
    }

    /// A random seed per site per app session, used for fingerprinting noise.
    func fingerprintSeed(for url: URL) -> UInt32 {
        let key = Self.siteKey(for: url) ?? ""
        if let seed = fingerprintSeeds[key] { return seed }
        let seed = UInt32.random(in: 1...UInt32.max)
        fingerprintSeeds[key] = seed
        return seed
    }

    func isHTTPSUnavailable(_ host: String) -> Bool {
        httpsUnavailableHosts.contains(host)
    }

    func markHTTPSUnavailable(_ host: String) {
        httpsUnavailableHosts.insert(host)
    }

    // MARK: - Privacy stats

    // Blocked-request counts arrive in bursts while a page loads, so they're
    // collected and applied together to avoid redrawing the screen for each one.
    func recordBlocked(domain: String) {
        pendingBlockedCount += 1
        pendingTrackerCounts[domain, default: 0] += 1
        scheduleStatsFlush()
    }

    func recordHTTPSUpgrade() {
        pendingHTTPSUpgrades += 1
        scheduleStatsFlush()
    }

    func resetStats() {
        pendingBlockedCount = 0
        pendingTrackerCounts = [:]
        pendingHTTPSUpgrades = 0
        stats = PrivacyStats()
        Self.encode(stats, key: Keys.stats)
    }

    private func scheduleStatsFlush() {
        guard statsFlushTask == nil else { return }
        statsFlushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.flushStats()
        }
    }

    private func flushStats() {
        statsFlushTask?.cancel()
        statsFlushTask = nil
        guard pendingBlockedCount > 0 || pendingHTTPSUpgrades > 0 else { return }
        var updated = stats
        updated.adsAndTrackersBlocked += pendingBlockedCount
        updated.httpsUpgrades += pendingHTTPSUpgrades
        for (domain, count) in pendingTrackerCounts {
            updated.trackerCounts[domain, default: 0] += count
        }
        pendingBlockedCount = 0
        pendingHTTPSUpgrades = 0
        pendingTrackerCounts = [:]
        stats = updated
        Self.encode(stats, key: Keys.stats)
    }

    // MARK: - Per-site zoom and desktop mode

    func siteView(for url: URL) -> SiteViewSettings {
        guard let key = Self.siteKey(for: url) else { return SiteViewSettings() }
        return siteViewSettings[key] ?? SiteViewSettings()
    }

    func setZoom(_ zoom: Double, for url: URL) {
        guard let key = Self.siteKey(for: url) else { return }
        var settings = siteViewSettings[key] ?? SiteViewSettings()
        settings.zoom = abs(zoom - 1) < 0.01 ? nil : zoom
        storeSiteView(settings, key: key)
    }

    func setDesktopMode(_ desktop: Bool, for url: URL) {
        guard let key = Self.siteKey(for: url) else { return }
        var settings = siteViewSettings[key] ?? SiteViewSettings()
        settings.desktopMode = desktop ? true : nil
        storeSiteView(settings, key: key)
    }

    private func storeSiteView(_ settings: SiteViewSettings, key: String) {
        siteViewSettings[key] = (settings.zoom == nil && settings.desktopMode == nil) ? nil : settings
        scheduleSave(siteViewSettings, key: Keys.siteView)
    }

    // MARK: - Reading list

    func isInReadingList(_ url: URL?) -> Bool {
        guard let url else { return false }
        return readingList.contains { $0.url == url }
    }

    /// Saves the page for later, including its article text for offline reading.
    func addToReadingList(tab: BrowserTab) async {
        guard let url = tab.url, !isInReadingList(url) else { return }
        let article = await tab.extractReaderArticle()
        readingList.insert(ReadingItem(title: tab.displayTitle, url: url, addedAt: .now, article: article), at: 0)
        scheduleSave(readingList, key: Keys.readingList)
        Haptics.success()
        ToastCenter.shared.show(article == nil ? "Added to Reading List" : "Saved for offline reading",
                                systemImage: "eyeglasses")
    }

    func addToReadingList(url: URL, title: String) {
        guard !isInReadingList(url) else { return }
        readingList.insert(ReadingItem(title: title, url: url, addedAt: .now), at: 0)
        scheduleSave(readingList, key: Keys.readingList)
        Haptics.success()
        ToastCenter.shared.show("Added to Reading List", systemImage: "eyeglasses")
    }

    func setRead(_ item: ReadingItem, _ read: Bool) {
        guard let index = readingList.firstIndex(where: { $0.id == item.id }) else { return }
        readingList[index].isRead = read
        scheduleSave(readingList, key: Keys.readingList)
    }

    func deleteReadingItems(ids: [UUID]) {
        readingList.removeAll { ids.contains($0.id) }
        scheduleSave(readingList, key: Keys.readingList)
    }

    // MARK: - Bookmarks

    func isBookmarked(_ url: URL?) -> Bool {
        guard let url else { return false }
        return bookmarks.contains { $0.url == url }
    }

    func toggleBookmark(for tab: BrowserTab) {
        guard let url = tab.url else { return }
        if let index = bookmarks.firstIndex(where: { $0.url == url }) {
            bookmarks.remove(at: index)
        } else {
            bookmarks.append(Bookmark(title: tab.displayTitle, url: url))
        }
        saveBookmarks()
    }

    func deleteBookmarks(ids: [UUID]) {
        bookmarks.removeAll { ids.contains($0.id) }
        saveBookmarks()
    }

    func moveBookmarks(from source: IndexSet, to destination: Int) {
        bookmarks.move(fromOffsets: source, toOffset: destination)
        saveBookmarks()
    }

    private func saveBookmarks() {
        scheduleSave(bookmarks, key: Keys.bookmarks)
    }

    private static let defaultBookmarks: [Bookmark] = [
        Bookmark(title: "Brave Search", url: URL(string: "https://search.brave.com")!),
        Bookmark(title: "Wikipedia", url: URL(string: "https://www.wikipedia.org")!),
        Bookmark(title: "YouTube", url: URL(string: "https://m.youtube.com")!),
        Bookmark(title: "Reddit", url: URL(string: "https://www.reddit.com")!),
        Bookmark(title: "GitHub", url: URL(string: "https://github.com")!),
        Bookmark(title: "Apple", url: URL(string: "https://www.apple.com")!),
    ]

    // MARK: - History

    private func recordVisit(_ tab: BrowserTab) {
        guard !tab.isPrivate,
              let url = tab.webView.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return }

        let pageTitle = tab.webView.title ?? ""
        let title = pageTitle.isEmpty ? url.displayHost : pageTitle

        if let first = history.first, first.url == url {
            history[0].title = title
            history[0].visitedAt = .now
        } else {
            history.insert(HistoryEntry(title: title, url: url, visitedAt: .now), at: 0)
        }
        if history.count > maxHistoryEntries {
            history.removeLast(history.count - maxHistoryEntries)
        }
        scheduleSave(history, key: Keys.history)
    }

    func deleteHistory(_ entry: HistoryEntry) {
        history.removeAll { $0.id == entry.id }
        Self.encode(history, key: Keys.history)
    }

    func clearHistory() {
        history.removeAll()
        Self.encode(history, key: Keys.history)
    }

    func clearWebsiteData() async {
        await WKWebsiteDataStore.default().removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        )
    }

    /// Bookmarks first, then history, matching title or URL.
    func suggestions(for query: String, limit: Int = 6) -> [Suggestion] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }

        func matches(_ title: String, _ url: URL) -> Bool {
            title.lowercased().contains(q) || url.absoluteString.lowercased().contains(q)
        }

        var seen = Set<URL>()
        var results: [Suggestion] = []
        for bookmark in bookmarks where matches(bookmark.title, bookmark.url) {
            if seen.insert(bookmark.url).inserted {
                results.append(Suggestion(title: bookmark.title, url: bookmark.url, isBookmark: true))
            }
        }
        for entry in history where matches(entry.title, entry.url) {
            if results.count >= limit { break }
            if seen.insert(entry.url).inserted {
                results.append(Suggestion(title: entry.title, url: entry.url, isBookmark: false))
            }
        }
        return Array(results.prefix(limit))
    }

    // MARK: - Persistence helpers

    private var pendingSaves: [String: () -> Void] = [:]

    /// Saves after a short pause, so rapid changes are written once instead of many times.
    private func scheduleSave<T: Encodable>(_ value: T, key: String) {
        pendingSaves[key] = { Self.encode(value, key: key) }
        saveTasks[key]?.cancel()
        saveTasks[key] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.performSave(key: key)
        }
    }

    private func performSave(key: String) {
        saveTasks[key] = nil
        pendingSaves.removeValue(forKey: key)?()
    }

    /// Writes everything waiting to be saved right away (when the app goes to the background).
    private func flushPendingSaves() {
        for key in Array(pendingSaves.keys) {
            saveTasks[key]?.cancel()
            performSave(key: key)
        }
    }

    private static func decode<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func encode<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
