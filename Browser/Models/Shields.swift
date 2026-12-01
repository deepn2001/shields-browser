import Foundation

/// The protections Shields can apply to a site.
struct ShieldSettings: Codable, Equatable {
    var blockAdsAndTrackers = true
    var upgradeToHTTPS = true
    var blockScripts = false
    var blockFingerprinting = true
    var blockCookieNotices = true

    static let allOff = ShieldSettings(
        blockAdsAndTrackers: false,
        upgradeToHTTPS: false,
        blockScripts: false,
        blockFingerprinting: false,
        blockCookieNotices: false
    )
}

/// A per-site override of the global Shields defaults.
struct SiteShields: Codable, Equatable {
    var isEnabled: Bool
    var settings: ShieldSettings
}

struct TrackerCount: Identifiable, Hashable {
    var id: String { domain }
    let domain: String
    let count: Int
}

/// Lifetime privacy stats shown on the new tab page.
struct PrivacyStats: Codable, Equatable {
    var adsAndTrackersBlocked = 0
    var httpsUpgrades = 0
    var trackerCounts: [String: Int] = [:]

    /// Estimates: about 50 KB and 50 ms saved per blocked request.
    var bandwidthSaved: Int64 { Int64(adsAndTrackersBlocked) * 50_000 }
    var timeSaved: TimeInterval { Double(adsAndTrackersBlocked) * 0.05 }

    var topTrackers: [TrackerCount] {
        trackerCounts
            .sorted { $0.value > $1.value }
            .prefix(15)
            .map { TrackerCount(domain: $0.key, count: $0.value) }
    }
}

enum PrivacyFormat {
    static func count(_ value: Int) -> String {
        value.formatted(.number.notation(.compactName))
    }

    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    static func duration(_ value: TimeInterval) -> String {
        let seconds = Int(value)
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m" }
        if seconds < 86_400 { return "\(seconds / 3600)h" }
        return "\(seconds / 86_400)d"
    }
}

/// Text extracted from a page for reader mode.
struct ReaderArticle: Decodable, Identifiable {
    struct Block: Decodable {
        enum Kind { case heading, paragraph, quote, listItem, code, image, caption }

        let type: String
        let text: String

        var kind: Kind {
            switch type {
            case "heading": return .heading
            case "quote": return .quote
            case "listItem": return .listItem
            case "code": return .code
            case "image": return .image
            case "caption": return .caption
            default: return .paragraph
            }
        }
    }

    let id = UUID()
    let title: String
    let byline: String
    let site: String
    let blocks: [Block]

    private enum CodingKeys: String, CodingKey {
        case title, byline, site, blocks
    }

    var readingMinutes: Int {
        let words = blocks.reduce(0) { $0 + $1.text.split(separator: " ").count }
        return max(1, words / 230)
    }
}
