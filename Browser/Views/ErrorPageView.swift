import SwiftUI

struct ErrorPageView: View {
    let error: BrowserTab.LoadError
    let onRetry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Can\u{2019}t Open Page", systemImage: "exclamationmark.triangle")
        } description: {
            VStack(spacing: 6) {
                if let host = error.url?.host() {
                    Text(host).font(.headline)
                }
                Text(error.message)
            }
        } actions: {
            Button("Try Again", action: onRetry)
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }
}
