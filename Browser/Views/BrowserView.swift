import SwiftUI

/// The main browsing screen: the page fills the screen and a single floating
/// address bar sits at the bottom. While scrolling down it shrinks to the
/// site name; everything else lives in the ⋯ menu.
struct BrowserView: View {
    @EnvironmentObject private var store: BrowserStore
    @EnvironmentObject private var updater: UpdateChecker
    @Environment(\.colorScheme) private var systemColorScheme
    @ObservedObject var tab: BrowserTab

    var onShowTabs: () -> Void
    var onShowSheet: (ContentView.ActiveSheet) -> Void

    @State private var addressText = ""
    @FocusState private var isEditing: Bool
    @State private var showShields = false
    @State private var readerArticle: ReaderArticle?
    @State private var showReaderUnavailable = false

    private var trimmedAddress: String {
        addressText.trimmingCharacters(in: .whitespaces)
    }

    private var shieldsUp: Bool {
        guard let url = tab.url else { return true }
        return store.shieldsEnabled(for: url)
    }

    private var isCollapsed: Bool {
        tab.isChromeCollapsed && !isEditing && !tab.isBlank && tab.loadError == nil
    }

    private var tabCount: Int {
        store.visibleTabs(isPrivate: tab.isPrivate).count
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            content
            bottomChrome
                .environment(\.colorScheme, tab.isPrivate ? .dark : systemColorScheme)
        }
        .background(tab.isPrivate ? Color.black : Color(.systemBackground))
        .task {
            await store.waitForContentBlockers()
            tab.loadPendingIfNeeded()
        }
        .onAppear {
            addressText = tab.addressDisplay
        }
        .onChange(of: isEditing) { _, editing in
            addressText = editing ? (tab.url?.absoluteString ?? "") : tab.addressDisplay
        }
        .onChange(of: tab.url) { _, _ in
            if !isEditing { addressText = tab.addressDisplay }
        }
        .sheet(isPresented: $showShields) {
            if let url = tab.url {
                ShieldsPanelView(tab: tab, url: url)
                    .environmentObject(store)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
        .fullScreenCover(item: $readerArticle) { article in
            ReaderView(article: article)
        }
        .alert("Reader Mode Unavailable", isPresented: $showReaderUnavailable) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This page doesn\u{2019}t look like an article.")
        }
    }

    // MARK: - Page content

    private var content: some View {
        ZStack {
            WebView(webView: tab.webView)
                .opacity(tab.isBlank ? 0 : 1)

            if tab.isBlank {
                StartPageView(
                    isPrivate: tab.isPrivate,
                    onOpen: { url in open(url) },
                    onShowPrivacyReport: { onShowSheet(.privacyReport) }
                )
                .contentMargins(.bottom, 80, for: .scrollContent)
            }

            if let error = tab.loadError {
                ErrorPageView(error: error) { tab.reload() }
            }

            if isEditing && !trimmedAddress.isEmpty && trimmedAddress != tab.url?.absoluteString {
                SuggestionsView(
                    query: trimmedAddress,
                    searchEngine: store.searchEngine,
                    allowsRemoteSuggestions: store.showSearchSuggestions && !tab.isPrivate,
                    onSearchTyped: submit,
                    onSearchTerm: { term in
                        addressText = term
                        submit()
                    },
                    onSelect: { url in open(url) }
                )
                .contentMargins(.bottom, 80, for: .scrollContent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            // A thin loading line along the top edge.
            ProgressView(value: tab.progress)
                .progressViewStyle(.linear)
                .tint(.orange)
                .scaleEffect(x: 1, y: 0.6, anchor: .top)
                .opacity(tab.isLoading ? 1 : 0)
                .animation(.easeOut(duration: 0.2), value: tab.isLoading)
        }
    }

    // MARK: - Floating address bar

    @ViewBuilder
    private var bottomChrome: some View {
        Group {
            if isCollapsed {
                collapsedBar
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottom)))
            } else {
                expandedBar
                    .transition(.opacity)
            }
        }
        .padding(.bottom, 6)
        .animation(.snappy(duration: 0.25), value: isCollapsed)
        .animation(.snappy(duration: 0.25), value: isEditing)
    }

    /// Just the site name, shown while scrolling down. Tap to bring the bar back.
    private var collapsedBar: some View {
        Button {
            tab.setChromeCollapsed(false)
        } label: {
            HStack(spacing: 4) {
                if tab.isPrivate {
                    Image(systemName: "hand.raised.fill").font(.system(size: 9))
                } else if tab.isSecure {
                    Image(systemName: "lock.fill").font(.system(size: 9))
                }
                Text(tab.addressDisplay)
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show address bar, \(tab.addressDisplay)")
    }

    private var expandedBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                leadingControl

                TextField("Search or enter address", text: $addressText)
                    .focused($isEditing)
                    .keyboardType(.webSearch)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .multilineTextAlignment(isEditing ? .leading : .center)
                    .font(.callout)
                    .onSubmit(submit)

                trailingControl
            }
            .padding(.horizontal, 6)
            .frame(height: 46)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
            // Swipe up on the bar to see your tabs.
            .simultaneousGesture(
                DragGesture(minimumDistance: 24).onEnded { value in
                    if !isEditing && value.translation.height < -30
                        && abs(value.translation.width) < abs(value.translation.height) {
                        onShowTabs()
                    }
                }
            )

            if isEditing {
                Button("Cancel") { isEditing = false }
                    .font(.callout)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 12)
    }

    @ViewBuilder
    private var leadingControl: some View {
        if isEditing {
            Image(systemName: "magnifyingglass")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 34, height: 34)
        } else if tab.isWebPage {
            Button {
                showShields = true
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: shieldsUp ? "shield.lefthalf.filled" : "shield.slash")
                        .font(.body)
                        .foregroundStyle(shieldsUp ? Color.orange : Color.secondary)
                        .frame(width: 34, height: 34)
                    if shieldsUp && tab.blockedCount > 0 {
                        Text(tab.blockedCount > 99 ? "99+" : "\(tab.blockedCount)")
                            .font(.system(size: 8, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 3)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.red))
                            .offset(x: 2, y: 2)
                    }
                }
            }
            .accessibilityLabel(shieldsUp ? "Shields up, \(tab.blockedCount) blocked" : "Shields down")
        } else {
            Image(systemName: tab.isPrivate ? "hand.raised.fill" : "magnifyingglass")
                .font(.subheadline)
                .foregroundStyle(tab.isPrivate ? Color.purple : Color.secondary)
                .frame(width: 34, height: 34)
        }
    }

    @ViewBuilder
    private var trailingControl: some View {
        if isEditing {
            if !addressText.isEmpty {
                Button {
                    addressText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("Clear text")
            }
        } else {
            mainMenu
        }
    }

    // MARK: - ⋯ menu

    private var mainMenu: some View {
        Menu {
            ControlGroup {
                Button {
                    tab.goBack()
                } label: {
                    Label("Back", systemImage: "chevron.backward")
                }
                .disabled(!tab.canGoBack)
                Button {
                    tab.goForward()
                } label: {
                    Label("Forward", systemImage: "chevron.forward")
                }
                .disabled(!tab.canGoForward)
                Button(action: onShowTabs) {
                    Label("Tabs (\(tabCount))", systemImage: "square.on.square")
                }
                Button {
                    tab.reload()
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
                .disabled(tab.isBlank)
            }

            if let url = tab.url, tab.isWebPage {
                Section {
                    ShareLink(item: url) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        store.toggleBookmark(for: tab)
                    } label: {
                        if store.isBookmarked(url) {
                            Label("Remove Bookmark", systemImage: "star.slash")
                        } else {
                            Label("Add Bookmark", systemImage: "star")
                        }
                    }
                    Button {
                        UIPasteboard.general.url = url
                    } label: {
                        Label("Copy Link", systemImage: "doc.on.doc")
                    }
                }
                Section {
                    Button(action: openReader) {
                        Label("Reader Mode", systemImage: "doc.plaintext")
                    }
                    Button {
                        tab.showFindInPage()
                    } label: {
                        Label("Find on Page", systemImage: "doc.text.magnifyingglass")
                    }
                    Button {
                        tab.toggleDesktopMode()
                    } label: {
                        if tab.isDesktopMode {
                            Label("Request Mobile Site", systemImage: "iphone")
                        } else {
                            Label("Request Desktop Site", systemImage: "desktopcomputer")
                        }
                    }
                    Menu {
                        Button {
                            tab.setZoom(tab.zoom + 0.1)
                        } label: {
                            Label("Zoom In", systemImage: "plus.magnifyingglass")
                        }
                        Button {
                            tab.setZoom(tab.zoom - 0.1)
                        } label: {
                            Label("Zoom Out", systemImage: "minus.magnifyingglass")
                        }
                        Button {
                            tab.setZoom(1)
                        } label: {
                            Label("Actual Size", systemImage: "1.magnifyingglass")
                        }
                    } label: {
                        Label("Page Zoom (\(Int((tab.zoom * 100).rounded()))%)", systemImage: "textformat.size")
                    }
                }
            }

            Section {
                Button {
                    store.newTab(isPrivate: false)
                } label: {
                    Label("New Tab", systemImage: "plus.square.on.square")
                }
                Button {
                    store.newTab(isPrivate: true)
                } label: {
                    Label("New Private Tab", systemImage: "hand.raised")
                }
            }

            Section {
                Button {
                    onShowSheet(.library)
                } label: {
                    Label("Bookmarks & History", systemImage: "book")
                }
                Toggle(isOn: $store.isNightModeEnabled) {
                    Label("Night Mode", systemImage: "moon")
                }
                Button {
                    onShowSheet(.privacyReport)
                } label: {
                    Label("Privacy Report", systemImage: "chart.bar.xaxis")
                }
                Button {
                    onShowSheet(.settings)
                } label: {
                    if updater.availableUpdate != nil {
                        Label("Settings \u{2022} Update Available", systemImage: "arrow.down.circle")
                    } else {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 34, height: 34)
                if updater.availableUpdate != nil {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 8, height: 8)
                        .offset(x: -4, y: 6)
                }
            }
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Menu")
    }

    // MARK: - Actions

    private func submit() {
        store.submit(addressText, in: tab)
        isEditing = false
    }

    private func open(_ url: URL) {
        tab.load(url)
        isEditing = false
    }

    private func openReader() {
        Task {
            if let article = await tab.extractReaderArticle() {
                readerArticle = article
            } else {
                showReaderUnavailable = true
            }
        }
    }
}
