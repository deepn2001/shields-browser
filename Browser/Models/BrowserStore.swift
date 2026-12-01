import SwiftUI
import WebKit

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
    }

    // MARK: Published state

    @Published private(set) var tabs: [BrowserTab] = []
    @Published var selectedTabID: UUID?
    @Published private(set) var bookmarks: [Bookmark] = []
    @Published private(set) var history: [HistoryEntry] = []
    @Published private(set) var siteShields: [String: SiteShields] = [:]
    @Published private(set) var stats = PrivacyStats()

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
    private var unsavedStatChanges = 0

    init() {
        let defaults = UserDefaults.standard
        searchEngine = SearchEngine(rawValue: defaults.string(forKey: Keys.searchEngine) ?? "") ?? .brave
        globalShields = Self.decode(ShieldSettings.self, key: Keys.globalShields) ?? ShieldSettings()
        isNightModeEnabled = defaults.bool(forKey: Keys.nightMode)
        isPrivateBrowsingOnly = defaults.bool(forKey: Keys.privateOnly)
        clearDataOnExit = defaults.bool(forKey: Keys.clearOnExit)
        showSearchSuggestions = defaults.bool(forKey: Keys.searchSuggestions)
        privateDataStore = WKWebsiteDataStore.nonPersistent()

        bookmarks = Self.decode([Bookmark].self, key: Keys.bookmarks) ?? Self.defaultBookmarks
        history = Self.decode([HistoryEntry].self, key: Keys.history) ?? []
        siteShields = Self.decode([String: SiteShields].self, key: Keys.siteShields) ?? [:]
        stats = Self.decode(PrivacyStats.self, key: Keys.stats) ?? PrivacyStats()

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
        if select { selectedTabID = tab.id }
        return tab
    }

    func select(_ tab: BrowserTab) {
        selectedTabID = tab.id
    }

    func closeTab(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        let modeIndex = visibleTabs(isPrivate: tab.isPrivate).firstIndex { $0.id == tab.id } ?? 0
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
        guard let url = AddressParser.destination(for: input, engine: searchEngine) else { return }
        tab.load(url)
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
            saveStats()
        case .background:
            saveSession()
            saveStats()
            if clearDataOnExit {
                clearHistory()
                Task { await clearWebsiteData() }
            }
        default:
            break
        }
    }

    func saveSession() {
        let normalTabs = visibleTabs(isPrivate: false)
        let urls = normalTabs.compactMap { ($0.url ?? $0.pendingURL)?.absoluteString }
        defaults.set(urls, forKey: Keys.session)
        if let selected = selectedTab, let index = normalTabs.firstIndex(where: { $0.id == selected.id }) {
            defaults.set(index, forKey: Keys.sessionSelected)
        }
    }

    private func restoreSession() {
        let urls = (defaults.stringArray(forKey: Keys.session) ?? []).compactMap(URL.init(string:))
        for url in urls {
            let tab = newTab(isPrivate: false, select: false)
            tab.setPending(url)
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

    func recordBlocked(domain: String) {
        stats.adsAndTrackersBlocked += 1
        stats.trackerCounts[domain, default: 0] += 1
        noteStatChange()
    }

    func recordHTTPSUpgrade() {
        stats.httpsUpgrades += 1
        noteStatChange()
    }

    func resetStats() {
        stats = PrivacyStats()
        saveStats()
    }

    private func noteStatChange() {
        unsavedStatChanges += 1
        if unsavedStatChanges >= 25 { saveStats() }
    }

    private func saveStats() {
        unsavedStatChanges = 0
        Self.encode(stats, key: Keys.stats)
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
        Self.encode(bookmarks, key: Keys.bookmarks)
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
        Self.encode(history, key: Keys.history)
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
