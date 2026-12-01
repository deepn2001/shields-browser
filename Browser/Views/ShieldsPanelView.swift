import SwiftUI

/// Per-site Shields panel, opened from the shield button in the address bar.
struct ShieldsPanelView: View {
    @EnvironmentObject private var store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var tab: BrowserTab
    let url: URL

    private var isEnabled: Bool { store.shieldsEnabled(for: url) }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { store.shieldsEnabled(for: url) },
            set: { newValue in
                store.setShieldsEnabled(newValue, for: url)
                tab.reload()
            }
        )
    }

    private var siteSettingsBinding: Binding<ShieldSettings> {
        Binding(
            get: { store.siteSettings(for: url) },
            set: { newValue in
                store.updateSiteSettings(newValue, for: url)
                tab.reload()
            }
        )
    }

    private var blockedDomains: [TrackerCount] {
        tab.blockedByDomain
            .map { TrackerCount(domain: $0.key, count: $0.value) }
            .sorted { $0.count > $1.count }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: isEnabled ? "shield.lefthalf.filled" : "shield.slash")
                            .font(.system(size: 52))
                            .foregroundStyle(isEnabled ? Color.orange : Color.secondary)
                            .symbolEffect(.bounce, value: isEnabled)
                        Text(url.displayHost)
                            .font(.title3.bold())
                            .lineLimit(1)
                        if isEnabled {
                            Text("\(tab.blockedCount)")
                                .font(.system(size: 40, weight: .bold, design: .rounded))
                                .contentTransition(.numericText())
                            Text("Trackers & ads blocked on this page")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Shields are down for this site. Turn them back up to block trackers and ads.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)

                    Toggle(isOn: enabledBinding) {
                        Text(isEnabled ? "Shields are UP" : "Shields are DOWN")
                            .font(.headline)
                    }
                    .tint(.orange)
                } footer: {
                    Text("If a site isn\u{2019}t working properly, try turning Shields down for it.")
                }

                if isEnabled {
                    Section("Advanced Controls for This Site") {
                        ShieldToggles(settings: siteSettingsBinding)
                    }

                    if !blockedDomains.isEmpty {
                        Section("Blocked on This Page") {
                            ForEach(blockedDomains) { item in
                                LabeledContent(item.domain, value: "\(item.count)")
                            }
                        }
                    }
                }

                Section {
                    NavigationLink("Global Shields Defaults") {
                        Form {
                            Section {
                                ShieldToggles(settings: $store.globalShields)
                            } footer: {
                                Text("These apply to every site unless you change them for a site.")
                            }
                        }
                        .navigationTitle("Shields Defaults")
                    }
                }
            }
            .navigationTitle("Shields")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// The individual Shields switches, used per site and for global defaults.
struct ShieldToggles: View {
    @Binding var settings: ShieldSettings

    var body: some View {
        toggle("Block Trackers & Ads",
               detail: "Blocks known ad networks and trackers, and hides ad slots.",
               icon: "eye.slash", isOn: $settings.blockAdsAndTrackers)
        toggle("Upgrade Connections to HTTPS",
               detail: "Loads the secure version of sites when one exists.",
               icon: "lock", isOn: $settings.upgradeToHTTPS)
        toggle("Block Fingerprinting",
               detail: "Adds noise to canvas and audio readouts and hides device details.",
               icon: "hand.point.up.braille", isOn: $settings.blockFingerprinting)
        toggle("Block Cookie Consent Notices",
               detail: "Hides cookie banners and \u{201C}open in app\u{201D} pop-ups.",
               icon: "rectangle.badge.xmark", isOn: $settings.blockCookieNotices)
        toggle("Block Scripts",
               detail: "Turns off JavaScript. Many sites will break.",
               icon: "curlybraces", isOn: $settings.blockScripts)
    }

    private func toggle(_ title: String, detail: String, icon: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: icon)
            }
        }
        .tint(.orange)
    }
}
