import SwiftUI

@main
struct BrowserApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = BrowserStore()
    @StateObject private var updater = UpdateChecker()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(updater)
                .tint(.orange)
                .task { await updater.checkOnLaunch() }
        }
        .onChange(of: scenePhase) { _, phase in
            store.handleScenePhase(phase)
        }
        .commands {
            BrowserCommands(store: store)
        }
    }
}

/// Keyboard shortcuts for iPad (and iPhone with a keyboard). Hold ⌘ to see them.
struct BrowserCommands: Commands {
    let store: BrowserStore

    var body: some Commands {
        CommandMenu("Tabs") {
            Button("New Tab") { store.newTab(isPrivate: false) }
                .keyboardShortcut("t", modifiers: .command)
            Button("New Private Tab") { store.newTab(isPrivate: true) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Close Tab") {
                if let tab = store.selectedTab { store.closeTab(tab) }
            }
            .keyboardShortcut("w", modifiers: .command)
            Button("Reopen Closed Tab") { store.reopenClosedTab() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            Divider()
            Button("Next Tab") {
                if let tab = store.selectedTab { store.selectAdjacentTab(to: tab, offset: 1) }
            }
            .keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Tab") {
                if let tab = store.selectedTab { store.selectAdjacentTab(to: tab, offset: -1) }
            }
            .keyboardShortcut("[", modifiers: [.command, .shift])
        }
        CommandMenu("Page") {
            Button("Open Location") { store.requestAddressBarFocus() }
                .keyboardShortcut("l", modifiers: .command)
            Button("Reload") { store.selectedTab?.reload() }
                .keyboardShortcut("r", modifiers: .command)
            Button("Back") { store.selectedTab?.goBack() }
                .keyboardShortcut("[", modifiers: .command)
            Button("Forward") { store.selectedTab?.goForward() }
                .keyboardShortcut("]", modifiers: .command)
            Button("Find on Page") { store.selectedTab?.showFindInPage() }
                .keyboardShortcut("f", modifiers: .command)
            Divider()
            Button("Zoom In") {
                if let tab = store.selectedTab { tab.setZoom(tab.zoom + 0.1) }
            }
            .keyboardShortcut("+", modifiers: .command)
            Button("Zoom Out") {
                if let tab = store.selectedTab { tab.setZoom(tab.zoom - 0.1) }
            }
            .keyboardShortcut("-", modifiers: .command)
            Button("Actual Size") { store.selectedTab?.setZoom(1) }
                .keyboardShortcut("0", modifiers: .command)
        }
    }
}
