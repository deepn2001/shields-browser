import SwiftUI

/// The main browsing screen for a single tab: page content plus the
/// address bar (with the Shields button) and toolbar at the bottom.
struct BrowserView: View {
    @EnvironmentObject private var store: BrowserStore
    @Environment(\.colorScheme) private var systemColorScheme
    @ObservedObject var tab: BrowserTab

    var onShowTabs: () -> Void
    var onShowSheet: (ContentView.ActiveSheet) -> Void

    @State private var addressText = ""
    @FocusState private var isEditing: Bool
    @State private var showShields = false
    @State private var readerArticle: ReaderArticle?
    @State private var showReaderUnavailable = false
    @State private var isLoadingReader = false

    private var trimmedAddress: String {
        addressText.trimmingCharacters(in: .whitespaces)
    }

    private var shieldsUp: Bool {
        guard let url = tab.url else { return true }
        return store.shieldsEnabled(for: url)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                WebView(webView: tab.webView)
                    .opacity(tab.isBlank ? 0 : 1)

                if tab.isBlank {
                    StartPageView(
                        isPrivate: tab.isPrivate,
                        onOpen: { url in open(url) },
                        onShowPrivacyReport: { onShowSheet(.privacyReport) }
                    )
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
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            bottomBar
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

    // MARK: - Bottom bar

    private var bottomBar: some View {
        VStack(spacing: 6) {
            addressBar
            if !isEditing { toolbar }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .background(.bar)
        .overlay(alignment: .top) {
            ProgressView(value: tab.progress)
                .progressViewStyle(.linear)
                .tint(.orange)
                .opacity(tab.isLoading ? 1 : 0)
                .animation(.easeOut(duration: 0.2), value: tab.isLoading)
        }
    }

    private var addressBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                if !isEditing {
                    leadingIcon
                }

                TextField("Search or enter address", text: $addressText)
                    .focused($isEditing)
                    .keyboardType(.webSearch)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .multilineTextAlignment(isEditing ? .leading : .center)
                    .onSubmit(submit)

                if isEditing {
                    if !addressText.isEmpty {
                        Button {
                            addressText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityLabel("Clear text")
                    }
                } else if !tab.isBlank {
                    Button {
                        if tab.isLoading { tab.stop() } else { tab.reload() }
                    } label: {
                        Image(systemName: tab.isLoading ? "xmark" : "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                    }
                    .tint(.primary)
                    .accessibilityLabel(tab.isLoading ? "Stop loading" : "Reload")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if isEditing {
                Button("Cancel") { isEditing = false }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if tab.isWebPage {
                shieldsButton
            }
        }
        .animation(.snappy(duration: 0.25), value: isEditing)
    }

    private var shieldsButton: some View {
        Button {
            showShields = true
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: shieldsUp ? "shield.lefthalf.filled" : "shield.slash")
                    .font(.title2)
                    .foregroundStyle(shieldsUp ? Color.orange : Color.secondary)
                    .frame(width: 40, height: 44)
                if shieldsUp && tab.blockedCount > 0 {
                    Text(tab.blockedCount > 99 ? "99+" : "\(tab.blockedCount)")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.red))
                        .offset(x: 2, y: 4)
                }
            }
        }
        .accessibilityLabel(shieldsUp ? "Shields up, \(tab.blockedCount) blocked" : "Shields down")
    }

    @ViewBuilder
    private var leadingIcon: some View {
        if tab.isPrivate {
            Image(systemName: "hand.raised.fill")
                .font(.footnote)
                .foregroundStyle(.purple)
        } else if tab.isSecure {
            Image(systemName: "lock.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if tab.isBlank {
            Image(systemName: "magnifyingglass")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Not secure")
        }
    }

    private var toolbar: some View {
        HStack {
            toolbarButton("chevron.backward", label: "Back", disabled: !tab.canGoBack) { tab.goBack() }
            Spacer()
            toolbarButton("chevron.forward", label: "Forward", disabled: !tab.canGoForward) { tab.goForward() }
            Spacer()
            pageMenu
            Spacer()
            toolbarButton("book", label: "Bookmarks and History") { onShowSheet(.library) }
            Spacer()
            tabsButton
        }
        .font(.title3)
        .padding(.horizontal, 10)
        .frame(height: 40)
    }

    private func toolbarButton(_ systemImage: String, label: String, disabled: Bool = false,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .frame(width: 44, height: 40)
        }
        .disabled(disabled)
        .accessibilityLabel(label)
    }

    private var pageMenu: some View {
        Menu {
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
                Toggle(isOn: $store.isNightModeEnabled) {
                    Label("Night Mode", systemImage: "moon")
                }
                Button {
                    onShowSheet(.privacyReport)
                } label: {
                    Label("Privacy Report", systemImage: "chart.bar.xaxis")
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
            Button {
                onShowSheet(.settings)
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
        } label: {
            Image(systemName: isLoadingReader ? "hourglass" : "ellipsis.circle")
                .frame(width: 44, height: 40)
        }
        .accessibilityLabel("More")
    }

    private var tabsButton: some View {
        let count = store.visibleTabs(isPrivate: tab.isPrivate).count
        return Button(action: onShowTabs) {
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(lineWidth: 1.8)
                    .frame(width: 22, height: 22)
                Text(count > 99 ? ":)" : "\(count)")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
            }
            .frame(width: 44, height: 40)
        }
        .accessibilityLabel("Tabs, \(count) open")
        .contextMenu {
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
            Button(role: .destructive) {
                store.closeTab(tab)
            } label: {
                Label("Close This Tab", systemImage: "xmark")
            }
        }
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
        isLoadingReader = true
        Task {
            let article = await tab.extractReaderArticle()
            isLoadingReader = false
            if let article {
                readerArticle = article
            } else {
                showReaderUnavailable = true
            }
        }
    }
}
