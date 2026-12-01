import SwiftUI

@main
struct BrowserApp: App {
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
    }
}
