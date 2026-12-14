import SwiftUI
import WebKit
import AppIntents

/// A site added "as an app": it opens full screen, without the address bar,
/// from the start page, the Home Screen or the app icon's long-press menu.
struct WebApp: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var url: URL
    /// Square PNG icon.
    var icon: Data?
    /// Uses its own cookies, so you can be signed in to a second account.
    var separateLogin = false

    /// Opens this app from Shortcuts, a Home Screen icon or another app.
    var launchLink: URL {
        URL(string: "\(WebAppLibrary.scheme)://app/\(id.uuidString)")!
    }

    var iconImage: UIImage? {
        icon.flatMap { UIImage(data: $0) }
    }
}

/// Reads saved web apps (also used by Shortcuts, which may run before the browser loads).
enum WebAppLibrary {
    static let scheme = "shieldsbrowser"
    static let storageKey = "webApps"

    static func load() -> [WebApp] {
        guard let data = UserDefaults.standard.data(forKey: storageKey) else { return [] }
        return (try? JSONDecoder().decode([WebApp].self, from: data)) ?? []
    }
}

/// Requests to open something, coming from outside the browser screen
/// (Shortcuts, Home Screen icons, the app icon menu, links).
@MainActor
final class LaunchRouter: ObservableObject {
    enum Request: Equatable {
        case webApp(UUID)
        case url(URL)
    }

    static let shared = LaunchRouter()

    @Published var request: Request?
    private var lastRequest: (Request, Date)?

    func open(webAppID: UUID) {
        send(.webApp(webAppID))
    }

    /// The same link can arrive twice (scene and SwiftUI both report it): ignore repeats.
    private func send(_ new: Request) {
        if let (last, time) = lastRequest, last == new, Date().timeIntervalSince(time) < 1.5 { return }
        lastRequest = (new, Date())
        request = new
    }

    /// shieldsbrowser://app/<id> opens a web app; shieldsbrowser://open?url=… opens a page.
    @discardableResult
    func handle(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == WebAppLibrary.scheme else { return false }
        switch url.host()?.lowercased() {
        case "app":
            guard let id = UUID(uuidString: url.lastPathComponent) else { return false }
            send(.webApp(id))
            return true
        case "open":
            let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "url" })?.value
            guard let value, let target = URL(string: value),
                  ["http", "https"].contains(target.scheme?.lowercased() ?? "") else { return false }
            send(.url(target))
            return true
        default:
            return false
        }
    }
}

/// Web apps in the menu shown when you long-press the browser's icon.
@MainActor
enum QuickActions {
    static let type = "webapp"

    static func update(_ apps: [WebApp]) {
        UIApplication.shared.shortcutItems = apps.prefix(4).map { app in
            UIApplicationShortcutItem(
                type: type,
                localizedTitle: app.name,
                localizedSubtitle: app.url.displayHost,
                icon: UIApplicationShortcutIcon(systemImageName: "app.fill"),
                userInfo: ["id": app.id.uuidString as NSString]
            )
        }
    }

    @discardableResult
    static func handle(_ item: UIApplicationShortcutItem) -> Bool {
        guard item.type == type,
              let raw = item.userInfo?["id"] as? String,
              let id = UUID(uuidString: raw) else { return false }
        LaunchRouter.shared.open(webAppID: id)
        return true
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // Launched from the icon's long-press menu or a link while the app was closed.
        MainActor.assumeIsolated {
            if let item = options.shortcutItem {
                QuickActions.handle(item)
            }
            if let url = options.urlContexts.first?.url {
                LaunchRouter.shared.handle(url)
            }
        }
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene,
                     performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        let handled = MainActor.assumeIsolated { QuickActions.handle(shortcutItem) }
        completionHandler(handled)
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard let url = URLContexts.first?.url else { return }
        MainActor.assumeIsolated { _ = LaunchRouter.shared.handle(url) }
    }
}

// MARK: - Icons

/// Finds a site's app icon (web app manifest, Apple touch icon or favicon)
/// and turns it into a square Home Screen icon.
@MainActor
enum WebAppIconLoader {
    struct PageInfo {
        var name: String
        var icon: UIImage?
    }

    private static let infoScript = #"""
    function pick(selector) {
      var best = null, bestSize = -1;
      document.querySelectorAll(selector).forEach(function (el) {
        var size = parseInt(((el.getAttribute('sizes') || '').split('x')[0]) || '0', 10) || 0;
        if (size > bestSize) { best = el.href; bestSize = size; }
      });
      return best;
    }
    function meta(selector) {
      var el = document.querySelector(selector);
      return el ? el.getAttribute('content') : null;
    }
    var manifest = document.querySelector('link[rel="manifest"]');
    return JSON.stringify({
      manifest: manifest ? manifest.href : null,
      touch: pick('link[rel~="apple-touch-icon"], link[rel~="apple-touch-icon-precomposed"]'),
      icon: pick('link[rel~="icon"]'),
      name: meta('meta[name="apple-mobile-web-app-title"]') || meta('meta[name="application-name"]') || meta('meta[property="og:site_name"]'),
      title: document.title || ''
    });
    """#

    private struct Info: Decodable {
        let manifest: String?
        let touch: String?
        let icon: String?
        let name: String?
        let title: String
    }

    private struct Manifest: Decodable {
        struct Icon: Decodable {
            let src: String
            let sizes: String?
        }
        let name: String?
        let short_name: String?
        let icons: [Icon]?
    }

    static func load(from webView: WKWebView) async -> PageInfo {
        let pageURL = webView.url
        let fallbackName = pageURL?.displayHost ?? "Web App"
        var info: Info?
        if let json = try? await webView.callAsyncJavaScript(infoScript, arguments: [:], in: nil, contentWorld: .defaultClient) as? String,
           let data = json.data(using: .utf8) {
            info = try? JSONDecoder().decode(Info.self, from: data)
        }

        var candidates: [URL] = []
        var manifestName: String?
        if let link = info?.manifest, let manifestURL = URL(string: link),
           let (data, _) = try? await URLSession.shared.data(from: manifestURL),
           let manifest = try? JSONDecoder().decode(Manifest.self, from: data) {
            manifestName = manifest.short_name ?? manifest.name
            let icons = (manifest.icons ?? []).sorted { size(of: $0.sizes) > size(of: $1.sizes) }
            candidates += icons.compactMap { URL(string: $0.src, relativeTo: manifestURL)?.absoluteURL }
        }
        if let touch = info?.touch, let url = URL(string: touch) { candidates.append(url) }
        if let scheme = pageURL?.scheme, let host = pageURL?.host() {
            candidates.append(URL(string: "\(scheme)://\(host)/apple-touch-icon.png")!)
        }
        if let icon = info?.icon, let url = URL(string: icon) { candidates.append(url) }
        if let scheme = pageURL?.scheme, let host = pageURL?.host() {
            candidates.append(URL(string: "\(scheme)://\(host)/favicon.ico")!)
        }

        var image: UIImage?
        for candidate in candidates {
            if let (data, _) = try? await URLSession.shared.data(from: candidate),
               let found = UIImage(data: data), found.size.width >= 16 {
                image = found
                break
            }
        }

        let name = cleanName(info?.name ?? manifestName ?? info?.title ?? "", fallback: fallbackName)
        return PageInfo(name: name, icon: image.map { squareIcon(from: $0) } ?? letterIcon(for: name))
    }

    private static func size(of sizes: String?) -> Int {
        Int(sizes?.split(separator: " ").first?.split(separator: "x").first ?? "") ?? 0
    }

    /// "Instagram • Photos and videos" → "Instagram".
    private static func cleanName(_ raw: String, fallback: String) -> String {
        var name = raw
        for separator in [" | ", " • ", " - ", " — ", " · ", ": "] {
            if let range = name.range(of: separator) {
                name = String(name[..<range.lowerBound])
            }
        }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name.count > 30 { name = fallback }
        return name
    }

    /// A 512×512 icon. Small favicons are centred on a light background.
    static func squareIcon(from image: UIImage) -> UIImage {
        let side: CGFloat = 512
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            let small = max(image.size.width, image.size.height) * image.scale < 120
            let box = small ? side * 0.56 : side
            let ratio = min(box / image.size.width, box / image.size.height)
            let drawSize = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
            let origin = CGPoint(x: (side - drawSize.width) / 2, y: (side - drawSize.height) / 2)
            image.draw(in: CGRect(origin: origin, size: drawSize))
        }
    }

    /// First letter on an orange background, when a site has no icon.
    static func letterIcon(for name: String) -> UIImage {
        let side: CGFloat = 512
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            let colors = [UIColor.systemOrange.cgColor, UIColor.systemRed.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient, start: .zero,
                                                     end: CGPoint(x: side, y: side), options: [])
            }
            let letter = String(name.prefix(1)).uppercased() as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 260, weight: .bold),
                .foregroundColor: UIColor.white,
            ]
            let size = letter.size(withAttributes: attributes)
            letter.draw(at: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2), withAttributes: attributes)
        }
    }
}

// MARK: - Shortcuts

struct WebAppEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Web App"
    static var defaultQuery = WebAppQuery()

    var id: UUID
    var name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

struct WebAppQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [WebAppEntity] {
        WebAppLibrary.load()
            .filter { identifiers.contains($0.id) }
            .map { WebAppEntity(id: $0.id, name: $0.name) }
    }

    func suggestedEntities() async throws -> [WebAppEntity] {
        WebAppLibrary.load().map { WebAppEntity(id: $0.id, name: $0.name) }
    }
}

/// "Open Web App" action in the Shortcuts app, used to put a web app on the Home Screen.
struct OpenWebAppIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Web App"
    static var description = IntentDescription("Opens a site you added to Shields Browser as an app.")
    static var openAppWhenRun = true

    @Parameter(title: "Web App")
    var app: WebAppEntity

    init() {}

    init(app: WebAppEntity) {
        self.app = app
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        LaunchRouter.shared.open(webAppID: app.id)
        return .result()
    }
}

struct ShieldsAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenWebAppIntent(),
            phrases: ["Open a web app in \(.applicationName)"],
            shortTitle: "Open Web App",
            systemImageName: "app.badge"
        )
    }
}
