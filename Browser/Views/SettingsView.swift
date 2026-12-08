import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: BrowserStore
    @EnvironmentObject private var updater: UpdateChecker
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var confirmClearHistory = false
    @State private var missingInstaller: UpdateChecker.InstallerApp?
    @State private var confirmClearData = false
    @State private var showDataCleared = false

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }

    var body: some View {
        NavigationStack {
            Form {
                updatesSection

                Section {
                    ShieldToggles(settings: $store.globalShields)
                    NavigationLink {
                        SiteShieldsListView()
                    } label: {
                        LabeledContent("Sites with Custom Shields", value: "\(store.siteShields.count)")
                    }
                } header: {
                    Text("Shields Defaults")
                } footer: {
                    Text("Shields block \(ContentBlocker.blockedDomains.count) known ad and tracking networks. You can change Shields for any site with the shield button next to the address bar.")
                }

                Section {
                    Picker("Search Engine", selection: $store.searchEngine) {
                        ForEach(SearchEngine.allCases) { engine in
                            Text(engine.name).tag(engine)
                        }
                    }
                    if store.searchEngine == .custom {
                        TextField("https://example.com/search?q=%s", text: $store.customSearchTemplate)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.callout.monospaced())
                    }
                    Toggle("Show Search Suggestions", isOn: $store.showSearchSuggestions)
                } header: {
                    Text("Search")
                } footer: {
                    if store.searchEngine == .custom {
                        Text("Enter your search engine\u{2019}s address with %s where the search words go.")
                    } else {
                        Text("Suggestions send what you type to your search engine. They\u{2019}re never fetched in private tabs.")
                    }
                }

                Section("Browsing") {
                    Toggle(isOn: $store.isNightModeEnabled) {
                        Label("Night Mode", systemImage: "moon")
                    }
                    Toggle(isOn: $store.isPrivateBrowsingOnly) {
                        Label("Private Browsing Only", systemImage: "hand.raised")
                    }
                    Toggle(isOn: $store.allowsBackgroundAudio) {
                        Label("Play Audio in Background", systemImage: "speaker.wave.2")
                    }
                    Toggle(isOn: $store.longPressSavesMedia) {
                        Label("Long-Press to Save Pictures & Videos", systemImage: "square.and.arrow.down.on.square")
                    }
                }

                Section {
                    Toggle("Clear History & Cookies on Exit", isOn: $store.clearDataOnExit)
                    Button("Clear History", role: .destructive) {
                        confirmClearHistory = true
                    }
                    .disabled(store.history.isEmpty)
                    Button("Clear Cookies and Website Data", role: .destructive) {
                        confirmClearData = true
                    }
                } header: {
                    Text("Clear Private Data")
                } footer: {
                    Text("Private tabs never save history, and their data is erased when the last private tab closes.")
                }

                Section("About") {
                    LabeledContent("Version", value: appVersion)
                    LabeledContent("Engine", value: "WebKit")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Clear all browsing history?", isPresented: $confirmClearHistory, titleVisibility: .visible) {
                Button("Clear History", role: .destructive) { store.clearHistory() }
            }
            .confirmationDialog("Clear cookies and website data?", isPresented: $confirmClearData, titleVisibility: .visible) {
                Button("Clear Data", role: .destructive) {
                    Task {
                        await store.clearWebsiteData()
                        showDataCleared = true
                    }
                }
            } message: {
                Text("You\u{2019}ll be signed out of websites.")
            }
            .alert("Website data cleared", isPresented: $showDataCleared) {
                Button("OK", role: .cancel) {}
            }
            .alert(
                "\(missingInstaller?.rawValue ?? "Installer") isn\u{2019}t installed",
                isPresented: Binding(get: { missingInstaller != nil }, set: { if !$0 { missingInstaller = nil } })
            ) {
                Button("Learn How to Set It Up") {
                    if let site = missingInstaller?.website { openURL(site) }
                }
                Button("OK", role: .cancel) {}
            } message: {
                Text("Updates are installed by \(missingInstaller?.rawValue ?? "an installer app"). Set it up once using your PC, then you can update from your phone.")
            }
        }
    }
}

/// Sites where Shields were turned down or customised.
struct SiteShieldsListView: View {
    @EnvironmentObject private var store: BrowserStore

    var body: some View {
        let keys = store.siteShields.keys.sorted()
        List {
            if keys.isEmpty {
                Text("No sites have custom Shields.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(keys, id: \.self) { key in
                    let site = store.siteShields[key]
                    HStack {
                        Image(systemName: site?.isEnabled == false ? "shield.slash" : "shield.lefthalf.filled")
                            .foregroundStyle(site?.isEnabled == false ? Color.secondary : Color.orange)
                        Text(key)
                        Spacer()
                        Text(site?.isEnabled == false ? "Down" : "Custom")
                            .foregroundStyle(.secondary)
                    }
                    .swipeActions {
                        Button("Reset", role: .destructive) {
                            store.resetSiteShields(key: key)
                        }
                    }
                }
            }
        }
        .navigationTitle("Custom Shields")
        .toolbar {
            if !keys.isEmpty {
                Button("Reset All", role: .destructive) {
                    store.resetAllSiteShields()
                }
            }
        }
    }
}

// MARK: - Updates

extension SettingsView {
    @ViewBuilder
    var updatesSection: some View {
        Section {
            LabeledContent("Installed Version", value: "\(updater.currentVersion) (build \(updater.currentBuild))")

            if let update = updater.availableUpdate {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Update Available: \(update.title)", systemImage: "arrow.down.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.orange)
                    if !update.notes.isEmpty {
                        Text(update.notes)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)

                Button {
                    install(update, with: .sideStore)
                } label: {
                    Label("Install with SideStore", systemImage: "square.and.arrow.down")
                }
                Button {
                    install(update, with: .altStore)
                } label: {
                    Label("Install with AltStore", systemImage: "square.and.arrow.down")
                }
                Button {
                    UIApplication.shared.open(update.pageURL)
                } label: {
                    Label("Download from GitHub", systemImage: "safari")
                }
            }

            Button {
                Task { await updater.check() }
            } label: {
                HStack {
                    Text("Check for Updates")
                    Spacer()
                    if updater.isChecking {
                        ProgressView()
                    } else if updater.availableUpdate == nil, updater.lastChecked != nil, updater.lastError == nil {
                        Text("Up to date")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(updater.isChecking)

            if let error = updater.lastError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }

            Toggle("Check Automatically", isOn: $updater.checksAutomatically)

            Button {
                addSource()
            } label: {
                Label("Add Update Source to SideStore", systemImage: "plus.app")
            }
        } header: {
            Text("Updates")
        } footer: {
            Text("Every change published on GitHub becomes a new build. iPhone only lets an installer app like SideStore or AltStore install it. Checking for updates contacts GitHub.")
        }
    }

    private func install(_ update: UpdateChecker.Update, with app: UpdateChecker.InstallerApp) {
        guard let link = UpdateChecker.installLink(app: app, ipa: update.ipaURL) else { return }
        Task {
            let opened = await UIApplication.shared.open(link)
            if !opened { missingInstaller = app }
        }
    }

    private func addSource() {
        guard let link = UpdateChecker.addSourceLink(app: .sideStore) else { return }
        Task {
            let opened = await UIApplication.shared.open(link)
            if !opened { missingInstaller = .sideStore }
        }
    }
}
