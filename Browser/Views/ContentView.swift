import SwiftUI

struct ContentView: View {
    enum ActiveSheet: String, Identifiable {
        case library, settings, privacyReport
        var id: String { rawValue }
    }

    @EnvironmentObject private var store: BrowserStore
    @EnvironmentObject private var updater: UpdateChecker
    @State private var sheet: ActiveSheet?
    @State private var showingTabs = false

    var body: some View {
        Group {
            if let tab = store.selectedTab {
                BrowserView(
                    tab: tab,
                    onShowTabs: openTabSwitcher,
                    onShowSheet: { sheet = $0 }
                )
                .id(tab.id)
            } else {
                Color(.systemBackground)
            }
        }
        .sheet(item: $sheet) { sheet in
            Group {
                switch sheet {
                case .library:
                    LibraryView { url in store.selectedTab?.load(url) }
                case .settings:
                    SettingsView()
                case .privacyReport:
                    PrivacyReportView()
                }
            }
            .environmentObject(store)
            .environmentObject(updater)
        }
        .overlay(alignment: .top) {
            ToastView()
        }
        .overlay {
            MediaDownloadView()
        }
        .fullScreenCover(item: $store.activeWebApp) { app in
            WebAppView(app: app, tab: store.webAppTab(for: app))
                .environmentObject(store)
                .tint(.orange)
        }
        .onReceive(LaunchRouter.shared.$request) { request in
            guard let request else { return }
            LaunchRouter.shared.request = nil
            showingTabs = false
            sheet = nil
            store.handle(request)
        }
        .onOpenURL { url in
            LaunchRouter.shared.handle(url)
        }
        .fullScreenCover(isPresented: $showingTabs) {
            TabSwitcherView(startInPrivate: store.selectedTab?.isPrivate ?? false)
                .environmentObject(store)
        }
    }

    private func openTabSwitcher() {
        let tab = store.selectedTab
        Task {
            await tab?.captureSnapshot()
            showingTabs = true
        }
    }
}
