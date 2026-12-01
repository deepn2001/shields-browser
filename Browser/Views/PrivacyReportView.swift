import SwiftUI

struct PrivacyReportView: View {
    @EnvironmentObject private var store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmReset = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 8) {
                        tile(PrivacyFormat.count(store.stats.adsAndTrackersBlocked),
                             label: "Trackers & ads blocked", color: .orange)
                        tile(PrivacyFormat.bytes(store.stats.bandwidthSaved),
                             label: "Bandwidth saved", color: .mint)
                        tile(PrivacyFormat.duration(store.stats.timeSaved),
                             label: "Time saved", color: .blue)
                    }
                    .padding(.vertical, 6)
                    LabeledContent("Connections upgraded to HTTPS", value: PrivacyFormat.count(store.stats.httpsUpgrades))
                    LabeledContent("Sites with custom Shields", value: "\(store.siteShields.count)")
                } footer: {
                    Text("Bandwidth and time saved are estimates based on the average size of blocked requests.")
                }

                Section("Most Blocked Trackers") {
                    let top = store.stats.topTrackers
                    if top.isEmpty {
                        Text("Nothing blocked yet. Browse a few sites and check back.")
                            .foregroundStyle(.secondary)
                    } else {
                        let maxCount = Double(top.first?.count ?? 1)
                        ForEach(top) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(item.domain)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(PrivacyFormat.count(item.count))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                                GeometryReader { geo in
                                    Capsule()
                                        .fill(Color.orange.gradient)
                                        .frame(width: max(6, geo.size.width * Double(item.count) / maxCount))
                                }
                                .frame(height: 6)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section {
                    Button("Reset Privacy Stats", role: .destructive) {
                        confirmReset = true
                    }
                }
            }
            .navigationTitle("Privacy Report")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Reset all privacy stats?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Reset Stats", role: .destructive) { store.resetStats() }
            }
        }
    }

    private func tile(_ value: String, label: String, color: Color) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }
}
