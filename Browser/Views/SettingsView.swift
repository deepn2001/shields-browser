import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClearHistory = false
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
                    Toggle("Show Search Suggestions", isOn: $store.showSearchSuggestions)
                } header: {
                    Text("Search")
                } footer: {
                    Text("Suggestions send what you type to your search engine. They\u{2019}re never fetched in private tabs.")
                }

                Section("Browsing") {
                    Toggle(isOn: $store.isNightModeEnabled) {
                        Label("Night Mode", systemImage: "moon")
                    }
                    Toggle(isOn: $store.isPrivateBrowsingOnly) {
                        Label("Private Browsing Only", systemImage: "hand.raised")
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
