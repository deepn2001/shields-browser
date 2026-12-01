import SwiftUI

/// Checks GitHub for a newer build of the app and hands it to an installer app
/// (SideStore or AltStore) on the phone. iOS doesn't let sideloaded apps
/// install updates themselves, so those apps do the actual installing.
@MainActor
final class UpdateChecker: ObservableObject {
    struct Update: Equatable {
        let build: Int
        let title: String
        let notes: String
        let pageURL: URL
        let ipaURL: URL
    }

    /// The GitHub repository the app is built from.
    static let repository = "deepn2001/shields-browser"

    /// A SideStore/AltStore source that always lists the newest build.
    static let sourceURL = URL(string: "https://github.com/\(repository)/releases/latest/download/apps.json")!

    @Published private(set) var availableUpdate: Update?
    @Published private(set) var isChecking = false
    @Published private(set) var lastError: String?
    @Published private(set) var lastChecked: Date?
    @Published var checksAutomatically: Bool {
        didSet { UserDefaults.standard.set(checksAutomatically, forKey: Keys.auto) }
    }

    let currentBuild: Int
    let currentVersion: String

    private enum Keys {
        static let auto = "updates.checkAutomatically"
        static let lastChecked = "updates.lastChecked"
    }

    private let session = URLSession(configuration: .ephemeral)

    init() {
        let info = Bundle.main.infoDictionary
        currentBuild = Int(info?["CFBundleVersion"] as? String ?? "") ?? 0
        currentVersion = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        checksAutomatically = UserDefaults.standard.object(forKey: Keys.auto) as? Bool ?? true
        lastChecked = UserDefaults.standard.object(forKey: Keys.lastChecked) as? Date
    }

    /// Called at launch: checks once per launch if automatic checks are on.
    func checkOnLaunch() async {
        guard checksAutomatically else { return }
        await check()
    }

    func check() async {
        guard !isChecking else { return }
        isChecking = true
        lastError = nil
        defer { isChecking = false }

        guard let url = URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest") else { return }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.cachePolicy = .reloadIgnoringLocalCacheData

        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            markChecked()
            if status == 404 {
                // No releases published yet.
                availableUpdate = nil
                return
            }
            guard status == 200 else {
                lastError = "GitHub didn\u{2019}t respond (error \(status)). Try again later."
                return
            }
            let release = try JSONDecoder().decode(Release.self, from: data)
            guard let build = Int(release.tagName.replacingOccurrences(of: "build-", with: "")),
                  let asset = release.assets.first(where: { $0.name.hasSuffix(".ipa") }),
                  let ipaURL = URL(string: asset.browserDownloadURL),
                  let pageURL = URL(string: release.htmlURL) else {
                lastError = "The latest release doesn\u{2019}t contain an app file."
                return
            }
            if build > currentBuild {
                availableUpdate = Update(
                    build: build,
                    title: release.name ?? "Build \(build)",
                    notes: (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    pageURL: pageURL,
                    ipaURL: ipaURL
                )
            } else {
                availableUpdate = nil
            }
        } catch {
            lastError = "Couldn\u{2019}t check for updates. Check your internet connection."
        }
    }

    private func markChecked() {
        lastChecked = .now
        UserDefaults.standard.set(lastChecked, forKey: Keys.lastChecked)
    }

    // MARK: - Installer links

    /// Opens SideStore or AltStore and asks it to install the given .ipa.
    static func installLink(app: InstallerApp, ipa: URL) -> URL? {
        let encoded = ipa.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return URL(string: "\(app.scheme)://install?url=\(encoded)")
    }

    /// Adds this app's update source to SideStore or AltStore, so they show updates too.
    static func addSourceLink(app: InstallerApp) -> URL? {
        let encoded = sourceURL.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return URL(string: "\(app.scheme)://source?url=\(encoded)")
    }

    enum InstallerApp: String {
        case sideStore = "SideStore"
        case altStore = "AltStore"

        var scheme: String { self == .sideStore ? "sidestore" : "altstore" }
        var website: URL {
            URL(string: self == .sideStore ? "https://sidestore.io" : "https://altstore.io")!
        }
    }

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: String

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }

        let tagName: String
        let name: String?
        let body: String?
        let htmlURL: String
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name, body
            case htmlURL = "html_url"
            case assets
        }
    }
}
