import SwiftUI

/// The new tab page: a background that changes daily, privacy stats,
/// favourites and recent sites.
struct StartPageView: View {
    @EnvironmentObject private var store: BrowserStore
    let isPrivate: Bool
    let onOpen: (URL) -> Void
    let onShowPrivacyReport: () -> Void

    private let columns = [GridItem(.adaptive(minimum: 72, maximum: 96), spacing: 16)]

    private static let palettes: [[Color]] = [
        [Color(red: 0.98, green: 0.36, blue: 0.20), Color(red: 0.55, green: 0.12, blue: 0.45)],
        [Color(red: 0.13, green: 0.35, blue: 0.85), Color(red: 0.36, green: 0.10, blue: 0.55)],
        [Color(red: 0.05, green: 0.55, blue: 0.55), Color(red: 0.07, green: 0.18, blue: 0.40)],
        [Color(red: 0.90, green: 0.25, blue: 0.40), Color(red: 0.25, green: 0.10, blue: 0.45)],
        [Color(red: 0.20, green: 0.60, blue: 0.35), Color(red: 0.05, green: 0.20, blue: 0.30)],
        [Color(red: 0.95, green: 0.55, blue: 0.15), Color(red: 0.70, green: 0.15, blue: 0.25)],
        [Color(red: 0.35, green: 0.25, blue: 0.85), Color(red: 0.05, green: 0.08, blue: 0.25)],
    ]

    private var backgroundColors: [Color] {
        if isPrivate {
            return [Color(red: 0.22, green: 0.08, blue: 0.42), Color(red: 0.04, green: 0.02, blue: 0.10)]
        }
        let day = Calendar.current.ordinality(of: .day, in: .year, for: .now) ?? 0
        return Self.palettes[day % Self.palettes.count]
    }

    var body: some View {
        ZStack {
            background
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if isPrivate {
                        privateBanner
                    } else {
                        statsCard
                    }
                    if !isPrivate && !store.webApps.isEmpty {
                        WebAppsSection()
                    }
                    favoritesSection
                    if !isPrivate && !store.history.isEmpty {
                        recentSection
                    }
                }
                .padding(20)
                .padding(.top, 28)
                .frame(maxWidth: 700, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .environment(\.colorScheme, .dark)
    }

    private var background: some View {
        ZStack {
            LinearGradient(colors: backgroundColors, startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle()
                .fill(Color.white.opacity(0.10))
                .frame(width: 340, height: 340)
                .blur(radius: 60)
                .offset(x: 140, y: -260)
            Circle()
                .fill(Color.white.opacity(0.07))
                .frame(width: 280, height: 280)
                .blur(radius: 50)
                .offset(x: -150, y: 280)
        }
        .ignoresSafeArea()
    }

    private var statsCard: some View {
        Button(action: onShowPrivacyReport) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Privacy Stats", systemImage: "shield.lefthalf.filled")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.6))
                }
                HStack(alignment: .top, spacing: 8) {
                    stat(PrivacyFormat.count(store.stats.adsAndTrackersBlocked),
                         label: "Trackers & ads blocked", color: .orange)
                    stat(PrivacyFormat.bytes(store.stats.bandwidthSaved),
                         label: "Bandwidth saved", color: .mint)
                    stat(PrivacyFormat.duration(store.stats.timeSaved),
                         label: "Time saved", color: .white)
                }
            }
            .padding(16)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func stat(_ value: String, label: String, color: Color) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(label)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    private var privateBanner: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "hand.raised.fill")
                .font(.title)
                .foregroundStyle(.purple)
            VStack(alignment: .leading, spacing: 4) {
                Text("Private Window")
                    .font(.headline)
                Text("Pages you visit here aren\u{2019}t saved to history, and cookies and site data are erased when you close all private tabs. Shields still block trackers and ads.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var favoritesSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Favorites")
                .font(.title3.bold())
            if store.bookmarks.isEmpty {
                Text("Sites you bookmark will appear here.")
                    .foregroundStyle(.white.opacity(0.7))
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                    ForEach(store.bookmarks.prefix(12)) { bookmark in
                        Button {
                            onOpen(bookmark.url)
                        } label: {
                            FavoriteTile(title: bookmark.title, url: bookmark.url)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Recently Visited")
                .font(.title3.bold())
                .padding(.bottom, 8)
            ForEach(store.history.prefix(5)) { entry in
                Button {
                    onOpen(entry.url)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "clock")
                            .foregroundStyle(.white.opacity(0.6))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title).lineLimit(1)
                            Text(entry.url.displayHost)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.6))
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// A rounded icon with the site's touch icon, or its first letter as a fallback.
struct FavoriteTile: View {
    let title: String
    let url: URL

    private var host: String { url.displayHost }

    private var tint: Color {
        let palette: [Color] = [.blue, .orange, .pink, .green, .indigo, .teal, .red, .purple]
        let sum = host.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return palette[sum % palette.count]
    }

    private var iconURL: URL? {
        guard let scheme = url.scheme, let rawHost = url.host() else { return nil }
        return URL(string: "\(scheme)://\(rawHost)/apple-touch-icon.png")
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(tint.gradient)
                Text(String(host.prefix(1)).uppercased())
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                AsyncImage(url: iconURL) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .frame(width: 64, height: 64)
            .shadow(color: .black.opacity(0.2), radius: 4, y: 2)

            Text(title)
                .font(.caption)
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(maxWidth: 80)
        }
    }
}
