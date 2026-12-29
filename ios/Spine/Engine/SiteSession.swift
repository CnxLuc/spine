import Foundation
import Observation
import WebKit

/// Keeps one on-device WebKit session for subscriber sites (such as Financial
/// Times) shared between the visible sign-in browser and the hidden renderer.
/// Cookies stay on this device, Spine never reads or stores passwords, and
/// sign-ins never sync.
@Observable
final class SiteSession {
    static let shared = SiteSession()

    private static let defaultsKey = "signedInSites"
    private static let storeIdentifier = UUID(uuidString: "A7F3C9E2-54B1-4D8A-9B0C-3E6F1D2A8C41")!

    /// Shared WebKit cookie and storage jar used by both SiteBrowser and Renderer.
    let dataStore: WKWebsiteDataStore

    /// Normalized site domains the reader has signed into inside Spine (e.g. "ft.com").
    private(set) var sites: [String] = []

    /// Marks inline divs and X bold/italic runs before snapshotting HTML, matching ShareExtension/Preprocess.js.
    nonisolated static let captureScript = """
        const inline = [...document.getElementsByTagName('div')].filter(div => getComputedStyle(div).display === 'inline');
        const strong = [];
        const em = [];
        for (const box of document.querySelectorAll('[data-testid="tweetText"]')) {
          const base = getComputedStyle(box);
          const baseWeight = parseInt(base.fontWeight, 10) || 400;
          for (const span of box.querySelectorAll('span')) {
            const cs = getComputedStyle(span);
            const w = cs.fontWeight === 'bold' || cs.fontWeight === 'bolder' ? 700 : parseInt(cs.fontWeight, 10) || 400;
            if (w >= 600 && w > baseWeight) strong.push(span);
            if (cs.fontStyle === 'italic' && base.fontStyle !== 'italic') em.push(span);
          }
        }
        for (const div of inline) div.setAttribute('data-spine-inline', '');
        for (const span of strong) span.setAttribute('data-spine-strong', '');
        for (const span of em) span.setAttribute('data-spine-em', '');
        const html = document.documentElement.outerHTML;
        for (const div of inline) div.removeAttribute('data-spine-inline');
        for (const span of strong) span.removeAttribute('data-spine-strong');
        for (const span of em) span.removeAttribute('data-spine-em');
        return html;
        """

    /// Lightweight probe so the hidden renderer can tell whether a page has
    /// finished hydrating, hit a Cloudflare verification screen, or settled on
    /// a subscriber barrier.
    nonisolated static let readinessScript = """
        const title = (document.title || '').trim();
        const bodyText = (document.body?.innerText || '').trim();
        const words = bodyText ? bodyText.split(/\\s+/).length : 0;
        const challenged = Boolean(
          document.querySelector('#challenge-running, #cf-wrapper, form#challenge-form') ||
          (/^(just a moment|attention required|checking your browser|security check)\\b/i.test(title) && words < 160)
        );
        const paragraphs = document.querySelectorAll(
          'article p, main p, .n-content-body p, .article__content-body p, .js-article__content-body p, .article__content p, .o-editorial-layout-body p, [data-trackable="article-body"] p, [itemprop="articleBody"] p'
        ).length + (document.querySelector('[data-testid="tweetText"], [data-testid="twitterArticleRichTextView"]') ? 4 : 0);
        const hasBarrier = paragraphs < 4 && Boolean(
          /^subscribe to read$/i.test(title) ||
          document.querySelector('[data-component="heroOffer"], .o-barrier, [class*="barrier"]')
        );
        return {
          readyState: document.readyState || 'loading',
          challenged,
          paragraphs,
          hasBarrier,
          url: location.href,
          title
        };
        """

    private init() {
        dataStore = WKWebsiteDataStore(forIdentifier: Self.storeIdentifier)
        load()
    }

    /// One WebKit configuration shared by SiteBrowser and Renderer so cookies
    /// and Cloudflare clearance tokens match the same user agent on iPhone and iPad.
    func makeConfiguration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.applicationNameForUserAgent = "Version/26.5 Mobile/15E148 Safari/604.1"
        return configuration
    }

    func hasSession(for url: URL) -> Bool {
        guard let key = Self.siteKey(for: url) else { return false }
        return sites.contains(key)
    }

    func recordSignIn(for url: URL) {
        guard let key = Self.siteKey(for: url) else { return }
        recordSignIn(site: key)
    }

    func recordSignIn(site raw: String) {
        guard let key = Self.siteKey(forHost: raw), !sites.contains(key) else { return }
        sites = (sites + [key]).sorted()
        save()
    }

    /// True if WebKit's cookie jar currently holds a known subscriber session
    /// cookie (e.g. FT's `FTSession` / `FTSession_s`), even if the browser is
    /// still sitting on a post-login prompt such as passkey enrollment.
    func hasAuthSessionCookie(for site: String) async -> Bool {
        guard let key = Self.siteKey(forHost: site) else { return false }
        let cookies = await dataStore.httpCookieStore.allCookies()
        let now = Date()
        return cookies.contains { cookie in
            if let expires = cookie.expiresDate, expires <= now { return false }
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            guard domain == key || domain.hasSuffix(".\(key)") else { return false }
            if key == "ft.com" {
                return cookie.name == "FTSession" || cookie.name == "FTSession_s"
            }
            return false
        }
    }

    /// True if WebKit's cookie jar currently holds any non-expired cookie for `site`.
    func hasCookies(for site: String) async -> Bool {
        guard let key = Self.siteKey(forHost: site) else { return false }
        let cookies = await dataStore.httpCookieStore.allCookies()
        let now = Date()
        return cookies.contains { cookie in
            if let expires = cookie.expiresDate, expires <= now { return false }
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            return domain == key || domain.hasSuffix(".\(key)")
        }
    }

    func signOut(site raw: String) async {
        guard let key = Self.siteKey(forHost: raw) else { return }
        sites.removeAll { $0 == key }
        save()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await dataStore.dataRecords(ofTypes: types)
        let matching = records.filter { record in
            let name = record.displayName.lowercased()
            return name == key || name.hasSuffix(".\(key)") || Self.siteKey(forHost: name) == key
        }
        if !matching.isEmpty {
            await dataStore.removeData(ofTypes: types, for: matching)
        }
        let cookies = await dataStore.httpCookieStore.allCookies()
        for cookie in cookies {
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            if domain == key || domain.hasSuffix(".\(key)") {
                await dataStore.httpCookieStore.deleteCookie(cookie)
            }
        }
    }

    func signOutAll() async {
        sites = []
        AppGroup.defaults.removeObject(forKey: Self.defaultsKey)
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        await dataStore.removeData(ofTypes: types, modifiedSince: .distantPast)
    }

    /// Clears recorded hosts synchronously (e.g. on fresh install / test reset)
    /// and removes persisted WebKit records in the background.
    func reset() {
        sites = []
        AppGroup.defaults.removeObject(forKey: Self.defaultsKey)
        Task { await signOutAll() }
    }

    private func load() {
        let saved = AppGroup.defaults.stringArray(forKey: Self.defaultsKey) ?? []
        sites = Array(Set(saved.compactMap(Self.siteKey(forHost:)))).sorted()
    }

    private func save() {
        AppGroup.defaults.set(sites, forKey: Self.defaultsKey)
    }

    // MARK: Host helpers

    private nonisolated static let compoundPublicSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk",
        "com.au", "net.au", "org.au",
        "co.nz", "co.jp", "ne.jp", "or.jp",
        "com.br", "com.sg", "com.hk", "co.in", "com.mx",
    ]

    nonisolated static func siteKey(for url: URL) -> String? {
        guard let host = url.host() else { return nil }
        return siteKey(forHost: host)
    }

    /// Normalizes a host to its registrable site domain so subdomains like
    /// `www.ft.com`, `on.ft.com`, and `accounts.ft.com` share one session key (`ft.com`).
    nonisolated static func siteKey(forHost raw: String) -> String? {
        let host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        guard !host.isEmpty else { return nil }
        // IP addresses or single-label hosts stay as-is.
        if host == "localhost" || host.allSatisfy({ $0.isNumber || $0 == "." || $0 == ":" }) {
            return host
        }
        let parts = host.split(separator: ".").map(String.init)
        guard parts.count >= 2 else { return host }
        let lastTwo = parts.suffix(2).joined(separator: ".")
        if parts.count >= 3, compoundPublicSuffixes.contains(lastTwo) {
            return parts.suffix(3).joined(separator: ".")
        }
        return lastTwo
    }

    nonisolated static func displayName(for site: String) -> String {
        switch site.lowercased() {
        case "ft.com": "Financial Times"
        case "wsj.com": "The Wall Street Journal"
        case "nytimes.com": "The New York Times"
        case "economist.com": "The Economist"
        case "bloomberg.com": "Bloomberg"
        case "lemonde.fr": "Le Monde"
        case "stratechery.com": "Stratechery"
        default: site
        }
    }

    nonisolated static func isAuthURL(_ url: URL) -> Bool {
        let host = (url.host() ?? "").lowercased()
        let path = url.path().lowercased()
        if host.hasPrefix("accounts.") || host.hasPrefix("login.") || host.hasPrefix("auth.") || host.hasPrefix("signin.") || host.hasPrefix("id.") || host.hasPrefix("sso.") {
            return true
        }
        return path.contains("/login") || path.contains("/signin") || path.contains("/sign-in") || path.contains("/oauth") || path.contains("/sso")
    }

    /// True for publisher friend/gift invite links (such as FT's `on.ft.com/…`
    /// and `?shareType=gift` / `?accessToken=…` URLs) that unlock the article
    /// without requiring the recipient to sign in.
    nonisolated static func isGiftLink(_ url: URL) -> Bool {
        let host = (url.host() ?? "").lowercased()
        let path = url.path().lowercased()
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let hasParam: (Set<String>) -> Bool = { names in
            items.contains { item in
                names.contains(item.name.lowercased()) && !(item.value ?? "").isEmpty
            }
        }
        let paramValue: (String) -> String? = { name in
            items.first { $0.name.lowercased() == name }?.value?.lowercased()
        }

        // FT short gift links (https://on.ft.com/<code>)
        if host == "on.ft.com", !path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty {
            return true
        }
        // FT direct gift links (?shareType=gift, ?accessToken=…, ?giftToken=…, /gift/…)
        if host == "ft.com" || host.hasSuffix(".ft.com") {
            if paramValue("sharetype") == "gift" { return true }
            if hasParam(["accesstoken", "gifttoken", "token"]) { return true }
            if path.contains("/gift/") { return true }
            return false
        }
        // Common gift/friend-share link conventions on other publications.
        if hasParam(["unlocked_article_code", "gift_id", "pwapi_token", "gift", "giftcode", "gift_token"]) {
            return true
        }
        if (host == "wsj.com" || host.hasSuffix(".wsj.com")), hasParam(["st"]) { return true }
        if (host == "bloomberg.com" || host.hasSuffix(".bloomberg.com")), hasParam(["sref"]) { return true }
        if (host == "economist.com" || host.hasSuffix(".economist.com")), path.contains("/gift/") { return true }
        return false
    }

    /// True when a resolved FT URL explicitly declares `shareType=nongift`,
    /// distinguishing regular `on.ft.com` short links from expired gift links.
    nonisolated static func isExplicitNonGift(_ url: URL) -> Bool {
        let host = (url.host() ?? "").lowercased()
        guard host == "ft.com" || host.hasSuffix(".ft.com") else { return false }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.first { $0.name.lowercased() == "sharetype" }?.value?.lowercased() == "nongift"
    }
}
