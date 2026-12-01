import Foundation

/// Builds a WebKit content-blocking rule list (the same format Safari
/// content blockers use) from a list of known ad and tracker domains.
enum ContentBlocker {
    static let adsIdentifier = "Browser.Shields.Ads.v2"
    static let cookieNoticesIdentifier = "Browser.Shields.CookieNotices.v1"

    static let blockedDomains: [String] = [
        // Ad networks
        "doubleclick.net", "googlesyndication.com", "googleadservices.com",
        "googletagservices.com", "adservice.google.com", "adnxs.com",
        "adsrvr.org", "advertising.com", "amazon-adsystem.com",
        "criteo.com", "criteo.net", "taboola.com", "outbrain.com",
        "pubmatic.com", "rubiconproject.com", "openx.net", "casalemedia.com",
        "smartadserver.com", "adform.net", "yieldmo.com", "media.net",
        "zedo.com", "adroll.com", "bidswitch.net", "sharethrough.com",
        "teads.tv", "33across.com", "indexww.com", "moatads.com",
        "serving-sys.com", "contextweb.com", "lijit.com", "sovrn.com",
        "revcontent.com", "mgid.com", "propellerads.com", "popads.net",
        // Trackers & analytics
        "google-analytics.com", "googletagmanager.com", "scorecardresearch.com",
        "quantserve.com", "hotjar.com", "mixpanel.com", "segment.io",
        "fullstory.com", "chartbeat.com", "crazyegg.com", "mouseflow.com",
        "connect.facebook.net", "ads-twitter.com", "analytics.twitter.com",
        "bat.bing.com", "ads.linkedin.com", "px.ads.linkedin.com",
        "analytics.tiktok.com", "branch.io", "adjust.com", "appsflyer.com",
        // More ad exchanges and ad-tech
        "adsafeprotected.com", "doubleverify.com", "everesttech.net", "mathtag.com",
        "tapad.com", "liadm.com", "crwdcntrl.net", "eyeota.net", "adition.com",
        "yieldlab.net", "smartclip.net", "stickyadstv.com", "spotxchange.com",
        "springserve.com", "lkqd.net", "undertone.com", "gumgum.com", "triplelift.com",
        "3lift.com", "sonobi.com", "districtm.io", "emxdgt.com", "rhythmone.com",
        "nativo.com", "zemanta.com", "adblade.com", "adsterra.com", "exoclick.com",
        "juicyads.com", "trafficjunky.net", "hilltopads.net", "onclickads.net",
        "popcash.net", "adcash.com", "clickadu.com", "propellerclick.com", "a-ads.com",
        "bidvertiser.com", "infolinks.com", "vibrantmedia.com", "skimresources.com",
        "viglink.com", "zergnet.com", "adskeeper.co.uk", "media6degrees.com",
        "dotomi.com", "conversantmedia.com", "adsymptotic.com", "rfihub.com",
        "w55c.net", "simpli.fi", "steelhousemedia.com", "ml314.com", "bttrack.com",
        "postrelease.com", "ntv.io", "zeotap.com", "id5-sync.com", "permutive.com",
        "agkn.com", "rlcdn.com", "bluekai.com", "exelator.com", "krxd.net",
        "demdex.net", "omtrdc.net", "imrworldwide.com", "turn.com", "outbrainimg.com",
        "adhigh.net", "adkernel.com", "admixer.net", "adnium.com", "adspirit.de",
        // More analytics and tracking pixels
        "quantcount.com", "comscore.com", "parsely.com", "nr-data.net",
        "kissmetrics.com", "heapanalytics.com", "clarity.ms", "mc.yandex.ru",
        "top-fwz1.mail.ru", "counter.yadro.ru", "statcounter.com", "histats.com",
        "addthis.com", "sharethis.com", "bounceexchange.com", "bouncex.net",
        "hs-analytics.net", "hsadspixel.net", "tr.snapchat.com", "ct.pinterest.com",
        "analytics.pinterest.com", "alb.reddit.com", "events.redditmedia.com",
        "googleoptimize.com", "luckyorange.com", "inspectlet.com", "smartlook.com",
        "logrocket.io", "sessioncam.com", "clicktale.net", "contentsquare.net",
    ]

    /// Hides common ad containers that slip through network blocking.
    static let cosmeticSelectors: [String] = [
        ".adsbygoogle",
        "[id^='google_ads_iframe']",
        "[id^='div-gpt-ad']",
        "iframe[src*='doubleclick.net']",
        "iframe[src*='googlesyndication.com']",
        ".ad-banner",
        ".advertisement",
    ]

    static func adsRulesJSON() -> String {
        var rules: [[String: Any]] = blockedDomains.map { domain in
            let escaped = domain.replacingOccurrences(of: ".", with: "\\.")
            let trigger: [String: Any] = [
                "url-filter": "^https?://([^/]+\\.)?\(escaped)[:/]",
                "load-type": ["third-party"],
            ]
            let action: [String: Any] = ["type": "block"]
            return ["trigger": trigger, "action": action]
        }

        let cosmeticTrigger: [String: Any] = ["url-filter": ".*"]
        let cosmeticAction: [String: Any] = [
            "type": "css-display-none",
            "selector": cosmeticSelectors.joined(separator: ", "),
        ]
        rules.append(["trigger": cosmeticTrigger, "action": cosmeticAction])

        guard let data = try? JSONSerialization.data(withJSONObject: rules) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Cookie-consent pop-ups and "open in app" banners from common providers.
    static let cookieNoticeSelectors: [String] = [
        "#onetrust-banner-sdk", "#onetrust-consent-sdk", ".onetrust-pc-dark-filter",
        "#CybotCookiebotDialog", "#CybotCookiebotDialogBodyUnderlay",
        ".fc-consent-root", "#qc-cmp2-container", ".qc-cmp2-container",
        "#truste-consent-track", "#usercentrics-root", "#didomi-host",
        ".osano-cm-window", ".cc-window", ".cc-banner", "#cookie-law-info-bar",
        "#cookie-notice", ".cookie-notice", "#cookie-banner", ".cookie-banner",
        "#cookieConsent", ".cookie-consent", "#gdpr-cookie-message",
        "#sp_message_container_main", "[id^='sp_message_container']",
        ".smartbanner", "#smartbanner", ".smart-app-banner",
    ]

    static func cookieNoticeRulesJSON() -> String {
        let trigger: [String: Any] = ["url-filter": ".*"]
        let action: [String: Any] = [
            "type": "css-display-none",
            "selector": cookieNoticeSelectors.joined(separator: ", "),
        ]
        let rules: [[String: Any]] = [["trigger": trigger, "action": action]]
        guard let data = try? JSONSerialization.data(withJSONObject: rules) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }
}
