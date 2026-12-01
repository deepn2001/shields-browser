import Foundation

struct Bookmark: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var url: URL
}

struct HistoryEntry: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var url: URL
    var visitedAt: Date
}

/// A row shown under the address bar while typing.
struct Suggestion: Identifiable, Hashable {
    var id: URL { url }
    let title: String
    let url: URL
    let isBookmark: Bool
}

enum SearchEngine: String, CaseIterable, Identifiable, Codable {
    case brave, duckDuckGo, google, bing, startpage, ecosia, qwant, custom

    var id: String { rawValue }

    var name: String {
        switch self {
        case .brave: return "Brave Search"
        case .duckDuckGo: return "DuckDuckGo"
        case .google: return "Google"
        case .bing: return "Bing"
        case .startpage: return "Startpage"
        case .ecosia: return "Ecosia"
        case .qwant: return "Qwant"
        case .custom: return "Custom"
        }
    }

    private var search: (base: String, parameter: String) {
        switch self {
        case .brave: return ("https://search.brave.com/search", "q")
        case .duckDuckGo: return ("https://duckduckgo.com/", "q")
        case .google: return ("https://www.google.com/search", "q")
        case .bing: return ("https://www.bing.com/search", "q")
        case .startpage: return ("https://www.startpage.com/sp/search", "query")
        case .ecosia: return ("https://www.ecosia.org/search", "q")
        case .qwant: return ("https://www.qwant.com/", "q")
        case .custom: return ("https://duckduckgo.com/", "q")
        }
    }

    func searchURL(for query: String) -> URL? {
        guard var components = URLComponents(string: search.base) else { return nil }
        components.queryItems = [URLQueryItem(name: search.parameter, value: query)]
        return components.url
    }

    /// Endpoint returning OpenSearch-style JSON: ["query", ["suggestion", ...]].
    func suggestionsURL(for query: String) -> URL? {
        let base: String
        var items = [URLQueryItem]()
        switch self {
        case .brave:
            base = "https://search.brave.com/api/suggest"
            items = [URLQueryItem(name: "q", value: query)]
        case .google:
            base = "https://suggestqueries.google.com/complete/search"
            items = [URLQueryItem(name: "client", value: "firefox"), URLQueryItem(name: "q", value: query)]
        case .bing:
            base = "https://api.bing.com/osjson.aspx"
            items = [URLQueryItem(name: "query", value: query)]
        case .ecosia:
            base = "https://ac.ecosia.org/autocomplete"
            items = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "type", value: "list")]
        case .duckDuckGo, .startpage, .qwant, .custom:
            base = "https://duckduckgo.com/ac/"
            items = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "type", value: "list")]
        }
        guard var components = URLComponents(string: base) else { return nil }
        components.queryItems = items
        return components.url
    }
}

enum SearchSuggestionService {
    private static let session = URLSession(configuration: .ephemeral)

    static func fetch(_ query: String, engine: SearchEngine) async -> [String] {
        guard let url = engine.suggestionsURL(for: query) else { return [] }
        do {
            let (data, _) = try await session.data(from: url)
            guard let array = try JSONSerialization.jsonObject(with: data) as? [Any],
                  array.count > 1,
                  let list = array[1] as? [String] else { return [] }
            return Array(list.filter { $0.lowercased() != query.lowercased() }.prefix(5))
        } catch {
            return []
        }
    }
}

/// Turns whatever the user typed into the address bar into a URL:
/// either the site they meant, or a search.
enum AddressParser {
    static func destination(for input: String, search: (String) -> URL?) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("about:") {
            if let url = URL(string: text) { return url }
        }

        if !text.contains(" ") {
            if isLocalHost(text), let url = URL(string: "http://" + text) { return url }
            if looksLikeDomain(text), let url = URL(string: "https://" + text) { return url }
        }

        return search(text)
    }

    private static func isLocalHost(_ text: String) -> Bool {
        let pattern = #"^(localhost|(\d{1,3}\.){3}\d{1,3})(:\d+)?([/?#].*)?$"#
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func looksLikeDomain(_ text: String) -> Bool {
        let pattern = #"^([a-z0-9-]+\.)+[a-z]{2,}(:\d+)?([/?#].*)?$"#
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

extension URL {
    /// Host without a leading "www.", for compact display.
    var displayHost: String {
        var host = self.host() ?? absoluteString
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }
}

// MARK: - Session, reading list and per-site models

/// A tab saved when the app closes, including its back/forward history.
struct SessionTab: Codable {
    var url: URL
    var title: String
    var state: Data?
}

/// A recently closed tab that can be reopened.
struct ClosedTab: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    let state: Any?
}

struct ReadingItem: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var url: URL
    var addedAt: Date
    var isRead = false
    /// Article text saved for offline reading, when the page looked like an article.
    var article: ReaderArticle?

    static func == (lhs: ReadingItem, rhs: ReadingItem) -> Bool { lhs.id == rhs.id && lhs.isRead == rhs.isRead }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Page zoom and desktop-site choice remembered for each website.
struct SiteViewSettings: Codable, Equatable {
    var zoom: Double?
    var desktopMode: Bool?
}
