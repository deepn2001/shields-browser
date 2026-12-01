# Shields Browser: a privacy-first browser for iPhone

A native iOS browser built with SwiftUI and Apple's WebKit, modelled on the features of Brave.

## Features

### Shields (per-site privacy protection)

- **Block trackers & ads**: blocks about 60 major ad and tracking networks and hides ad slots.
- **Live counter**: a badge on the shield button shows how many items were blocked on the current page, plus a list of which ones.
- **Shields UP/DOWN per site**: turn protection off for a site that misbehaves, and the app remembers your choice.
- **Advanced controls per site**: HTTPS upgrade, fingerprinting protection, cookie-banner blocking and script blocking.
- **Global defaults**: set them in Settings, and see or reset the sites you customised.

### Privacy

- **Upgrade connections to HTTPS**: if a site has no HTTPS version, the app falls back to HTTP and remembers it.
- **Fingerprinting protection**: adds per-site random noise to canvas and audio readouts and hides hardware details.
- **Cookie-consent and "open in app" banners**: hidden automatically.
- **Private tabs**: history is never saved, and cookies are erased when the last private tab closes. There's also a dark private UI.
- **Private Browsing Only mode** and **Clear history & cookies on exit**.
- **Privacy Report**: trackers & ads blocked, estimated bandwidth and time saved, HTTPS upgrades, and the most-blocked trackers.

### Browsing

- **New tab page**: a background that changes daily, privacy stats, favourites and recently visited sites.
- **Tabs**: a tab grid with page previews, separate normal and private groups, and links that open in a new window get their own tab. Tabs are restored on launch.
- **Brave Search by default**, plus DuckDuckGo, Google, Bing, Startpage, Ecosia and Qwant. Search suggestions are optional.
- **Smart address bar**: suggestions from your bookmarks and history.
- **Reader Mode** (like Speedreader): text size, light/sepia/dark themes and a serif font.
- **Night Mode**: forces dark pages, and leaves sites that are already dark alone.
- **Other tools**: Request Desktop Site, page zoom, Find on Page, Share and Copy Link.
- **Bookmarks & history**: search, swipe to delete, reordering, and history grouped by day.
- **Web page dialogs**: alerts, confirmations and prompts from pages work. `tel:`, `mailto:` and App Store links open the right app.

### Not included

Brave Rewards/BAT, Brave Wallet, Brave VPN, Tor windows, Leo AI, Sync and Brave News aren't included. They depend on Brave's own servers, crypto infrastructure or networks.

---

## Install it on your iPhone (no Mac, no paid account)

You need a **Windows PC**, a **free GitHub account**, your **iPhone + USB cable**, and a **free Apple ID**.

### Step 1: Put the code on GitHub

1. Unzip `ShieldsBrowser-Source.zip` on your PC.
2. Go to <https://github.com/new>, name the repository `shields-browser`, choose **Public**, and click **Create repository**.
   - Public repositories get free unlimited cloud-Mac build time. Private works too, but you get a limited number of free minutes per month.
3. On the new repository's page, click **"uploading an existing file"**.
4. Open the unzipped folder. Select **everything inside it**: the `.github` folder, `Browser`, `Browser.xcodeproj`, `Browser-Info.plist`, `README.md` and `.gitignore`. Drag it all into the browser window.
5. Click **Commit changes**.
6. Check that the file list now shows a `.github` folder. If it's missing:
   1. Click **Add file → Create new file**.
   2. Type `.github/workflows/build-ipa.yml` as the name.
   3. Paste in the contents of that file from the zip, and commit.

### Step 2: Let GitHub build the app

1. Open the **Actions** tab of your repository. If asked, click **"I understand my workflows, go ahead and enable them"**.
2. The **Build iPhone app** run starts automatically after each upload. To start one yourself, click **Build iPhone app**, then **Run workflow**.
3. Wait about 5–10 minutes for a green ✓.
4. Click the run. Under **Artifacts**, download **ShieldsBrowser-ipa**, then unzip it to get `ShieldsBrowser.ipa`.

If the run shows a red ✗, download the **build-log** artifact (or copy the red error lines) and send it to Claude to fix.

### Step 3: Install with Sideloadly

1. On Windows, install **iTunes** and **iCloud** from Apple's website, not the Microsoft Store versions:
   - <https://www.apple.com/itunes/>
   - <https://support.apple.com/en-us/103232>
2. Install **Sideloadly** from <https://sideloadly.io>.
3. Connect your iPhone with the cable, unlock it, and tap **Trust** on the iPhone.
4. Open Sideloadly. Drag `ShieldsBrowser.ipa` into it, type your Apple ID email, and click **Start**. Enter your Apple ID password and the 2-factor code when asked.
5. On the iPhone:
   1. Go to **Settings → Privacy & Security → Developer Mode**, turn it **on**, and restart when asked.
   2. Go to **Settings → General → VPN & Device Management**, tap your Apple ID, then tap **Trust**.
6. Open **Shields Browser** from your home screen.

### Updating from your phone (recommended: SideStore)

Every change pushed to GitHub builds a new version and publishes it under **Releases**. The browser checks for this automatically: you'll see an orange dot on the ⋯ button and an **Update Available** section in **Settings**.

iPhone only lets an installer app install updates for sideloaded apps, so set up **SideStore** once:

1. Follow the guide at <https://sidestore.io> using your Windows PC. You only need the PC for this first setup.
2. If you installed Shields Browser with Sideloadly, delete it, then install it again from SideStore. (This resets your bookmarks and settings once.)
3. In Shields Browser, go to **Settings → Updates → Add Update Source to SideStore**.

From then on, tap **Install with SideStore** whenever an update appears. SideStore also renews the 7-day signing on the phone, with no PC needed.

If you stay with Sideloadly, tap **Download from GitHub** to get the newest `.ipa`, then install it from your PC as before. Free-Apple-ID apps must be re-installed every 7 days.

---

## Project layout

```
.github/workflows/build-ipa.yml   Cloud build on a GitHub Mac
Browser.xcodeproj                 Xcode project
Browser-Info.plist                Allows http pages inside the browser view
Browser/
├── BrowserApp.swift              App entry point
├── Models/
│   ├── BrowserStore.swift        Tabs, Shields settings, stats, bookmarks, history
│   ├── BrowserTab.swift          One tab: WKWebView + Shields, HTTPS upgrade, dialogs
│   ├── ContentBlocker.swift      Ad/tracker and cookie-banner rule lists
│   ├── ShieldScripts.swift       Injected JS: blocked counter, fingerprint noise, Night Mode, Reader
│   ├── Shields.swift             Shield settings, privacy stats, reader article model
│   ├── JavaScriptDialogs.swift   alert/confirm/prompt for web pages
│   └── Models.swift              Bookmarks, history, search engines, address parsing
└── Views/                        All screens (browser, tabs, Shields panel, reader, settings…)
```

## Customising

- **Block more domains**: add them to `blockedDomains` in `ContentBlocker.swift`, and bump `adsIdentifier` (e.g. `v2`).
- **Default favourites**: edit `defaultBookmarks` in `BrowserStore.swift`.
- **App name**: change `INFOPLIST_KEY_CFBundleDisplayName` in `Browser.xcodeproj/project.pbxproj`.

Every time you upload changes to GitHub, a new `.ipa` is built automatically.
