import SwiftUI
import UIKit

/// Short confirmation messages shown at the top of the screen ("Link copied").
@MainActor
final class ToastCenter: ObservableObject {
    static let shared = ToastCenter()

    struct Toast: Identifiable, Equatable {
        let id = UUID()
        let message: String
        let systemImage: String
    }

    @Published private(set) var current: Toast?
    private var hideTask: Task<Void, Never>?

    func show(_ message: String, systemImage: String = "checkmark.circle.fill") {
        let toast = Toast(message: message, systemImage: systemImage)
        current = toast
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, self?.current == toast else { return }
            self?.current = nil
        }
    }
}

struct ToastView: View {
    @ObservedObject var center = ToastCenter.shared

    var body: some View {
        VStack {
            if let toast = center.current {
                Label(toast.message, systemImage: toast.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .id(toast.id)
            }
            Spacer()
        }
        .padding(.top, 8)
        .animation(.snappy, value: center.current)
        .allowsHitTesting(false)
    }
}

/// Light vibration feedback for common actions.
@MainActor
enum Haptics {
    static func tap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    static func warning() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}
