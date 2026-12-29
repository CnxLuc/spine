import Foundation

enum FetchError: LocalizedError {
    case status(Int)
    case unsupported(String)
    case empty
    /// A PDF at an http address whose site has no https.
    case insecurePDF

    var errorDescription: String? {
        switch self {
        case .status(let code) where code == 404 || code == 410: "This page doesn’t exist any more."
        case .status(let code) where code == 401 || code == 403: "This page needs a sign-in. Share it to Spine from Safari instead, where you’re signed in."
        case .status(let code): "The site answered with an error (\(code)). Try again later."
        case .unsupported(let message): message
        case .empty: "This page came back empty."
        case .insecurePDF: "This PDF’s site has no secure connection. Open it in Safari, save it to Files, then import it into Spine."
        }
    }
}

/// Fetches a page, or a PDF, as Safari on an iPhone would get it.
enum Fetcher {
    struct Page {
        let html: String
        let url: URL
    }

    enum Resource {
        case html(Page)
        case pdf(data: Data, url: URL, suggestedFilename: String?)
    }

    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 26_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.5 Mobile/15E148 Safari/604.1"

    /// Tests swap in a stand-in that answers with a set status.
    static var session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 25
        let languages = Locale.preferredLanguages.prefix(3).enumerated()
            .map { index, language in index == 0 ? language : "\(language);q=\(String(format: "%.1f", 1 - Double(index) * 0.2))" }
            .joined(separator: ",")
        configuration.httpAdditionalHeaders = [
            "User-Agent": userAgent,
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,application/pdf;q=0.8,*/*;q=0.7",
            "Accept-Language": languages.isEmpty ? "en" : languages,
        ]
        return URLSession(configuration: configuration)
    }()

    /// Public tweet metadata endpoint used for direct X status links so Spine
    /// gets the full note-tweet text, images and quoted post without hitting X's
    /// JavaScript shell. Tests may override or nil this out.
    static var fxTwitterBase: URL? = URL(string: "https://api.fxtwitter.com")

    /// The page at url, for callers that can only read one.
    static func page(for url: URL) async throws -> Page {
        guard case .html(let page) = try await resource(for: url) else {
            throw FetchError.unsupported("This link is a PDF, not a web page.")
        }
        return page
    }

    /// The most a link may send, as LARGEST in share/lib/remote-page.js. A file
    /// already on the device may be larger: Inbox.maxBookBytes.
    static let maxBytes = 50 * 1024 * 1024

    /// What url answers with, up to limit. A PDF's data is read from disk as it
    /// is used, rather than held in memory.
    static func resource(for url: URL, limit: Int = maxBytes) async throws -> Resource {
        var target = url
        // Plain http pages are asked for over https; the renderer handles the
        // few that only answer on http.
        if target.scheme == "http", var parts = URLComponents(url: target, resolvingAgainstBaseURL: false) {
            parts.scheme = "https"
            target = parts.url ?? target
        }
        if let status = xStatus(for: target), let page = await fetchXTweet(status, fallbackURL: target) {
            return .html(page)
        }
        let data: Data, whole: Bool, response: URLResponse?
        do {
            (data, whole, response) = try await Download(limit: limit).run(target, in: session)
        } catch let error as URLError where url.pathExtension.lowercased() == "pdf" && lacksHTTPS(error, upgraded: target != url) {
            throw FetchError.insecurePDF
        }
        guard let http = response as? HTTPURLResponse else { throw FetchError.empty }
        guard (200..<400).contains(http.statusCode) else { throw FetchError.status(http.statusCode) }
        let type = http.mimeType?.lowercased() ?? "text/html"
        // Many servers send a PDF as application/octet-stream, or with no type
        // or the wrong one. No web page starts with these bytes.
        let isPDF = type == "application/pdf" || data.starts(with: Data("%PDF-".utf8))
        guard whole else {
            throw FetchError.unsupported(isPDF ? "This PDF is too large to fetch. Save it to Files from Safari, then import it into Spine." : "This link is too large for Spine.")
        }
        if isPDF {
            return .pdf(data: data, url: http.url ?? target, suggestedFilename: http.suggestedFilename)
        }
        if !(type.contains("html") || type.contains("xml") || type.hasPrefix("text/")) {
            throw FetchError.unsupported("This link isn’t a web page Spine can read.")
        }
        let html = decode(data, encoding: http.textEncodingName)
        guard !html.isEmpty else { throw FetchError.empty }
        return .html(Page(html: html, url: http.url ?? target))
    }

    /// Whether the site answers on http alone. Being offline, or a name nobody
    /// knows, says nothing about that.
    private static func lacksHTTPS(_ error: URLError, upgraded: Bool) -> Bool {
        switch error.code {
        case .appTransportSecurityRequiresSecureConnection: true
        case .cannotConnectToHost, .networkConnectionLost, .timedOut, .secureConnectionFailed, .badServerResponse,
             .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid: upgraded
        default: false
        }
    }

    /// Whether html is only the page Safari and WebKit put around a PDF they
    /// are showing, with none of the PDF's text in it.
    static func isPDFViewer(_ html: String) -> Bool {
        html.utf8.count < 8_192
            && html.range(of: #"(?i)<embed\b[^>]*application/pdf"#, options: .regularExpression) != nil
    }

    /// The page's text, in the encoding it says it uses.
    static func decode(_ data: Data, encoding name: String?) -> String {
        if let encoding = encoding(named: name), let text = String(data: data, encoding: encoding) { return text }
        // A <meta charset> near the top.
        let head = String(decoding: data.prefix(4096), as: UTF8.self)
        if let range = head.range(of: #"charset=["']?([A-Za-z0-9_\-]+)"#, options: .regularExpression) {
            let declared = head[range].replacingOccurrences(of: #"charset=["']?"#, with: "", options: .regularExpression)
            if let encoding = encoding(named: declared), let text = String(data: data, encoding: encoding) { return text }
        }
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    private static func encoding(named name: String?) -> String.Encoding? {
        guard let name, !name.isEmpty else { return nil }
        let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard cf != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }

    // MARK: - X / Twitter status fetch via FxTwitter

    struct XStatus {
        let author: String
        let id: String
        var canonical: String {
            author.lowercased() == "i" ? "https://x.com/i/status/\(id)" : "https://x.com/\(author)/status/\(id)"
        }
    }

    static func xStatus(for url: URL) -> XStatus? {
        guard let host = url.host()?.lowercased(),
              host == "x.com" || host.hasSuffix(".x.com") || host == "twitter.com" || host.hasSuffix(".twitter.com") else {
            return nil
        }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 3,
              parts[1].lowercased() == "status" || parts[1].lowercased() == "statuses",
              parts[2].allSatisfy(\.isASCII) && parts[2].allSatisfy(\.isNumber),
              !parts[2].isEmpty else {
            return nil
        }
        return XStatus(author: parts[0], id: parts[2])
    }

    private static func fetchXTweet(_ status: XStatus, fallbackURL: URL) async -> Page? {
        guard let base = fxTwitterBase,
              let authorEncoded = status.author.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return nil
        }
        let apiURL = base.appendingPathComponent(authorEncoded).appendingPathComponent("status").appendingPathComponent(status.id)
        var request = URLRequest(url: apiURL)
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rendered = fxTweetToHTML(payload: payload, fallbackURL: status.canonical) else {
            return nil
        }
        return Page(html: rendered.html, url: URL(string: rendered.url) ?? fallbackURL)
    }

    /// Converts an FxTwitter JSON envelope into X-compatible HTML so
    /// Extractor / tweet.js renders direct links the same way as Safari shares.
    static func fxTweetToHTML(payload: [String: Any], fallbackURL: String) -> (url: String, html: String)? {
        guard let tweet = payload["tweet"] as? [String: Any] else { return nil }
        let author = tweet["author"] as? [String: Any] ?? [:]
        let screenName = (author["screen_name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let id = (tweet["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let canonical = (!screenName.isEmpty && !id.isEmpty)
            ? "https://x.com/\(screenName)/status/\(id)"
            : (safeWebURL(tweet["url"] as? String) ?? fallbackURL)
        let lang = escapeHTML(((tweet["lang"] as? String) ?? "en").replacingOccurrences(of: "_", with: "-"))
        let authorName = ((author["name"] as? String) ?? screenName).trimmingCharacters(in: .whitespacesAndNewlines)

        if let article = tweet["article"] as? [String: Any] {
            guard let content = article["content"] as? [String: Any],
                  let blocks = content["blocks"] as? [[String: Any]], !blocks.isEmpty else {
                return nil
            }
            let title = (article["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let coverMedia = article["cover_media"] as? [String: Any]
            let coverInfo = coverMedia?["media_info"] as? [String: Any]
            let cover = safeWebURL((coverInfo?["original_img_url"] as? String) ?? (coverMedia?["url"] as? String))
            let datetime = isoDate(tweet)
            let body = renderArticleBlocks(blocks)
            guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let coverHTML = cover.map { "<div data-testid=\"tweetPhoto\"><img src=\"\(escapeHTML($0))\" alt=\"\"></div>" } ?? ""
            let titleHTML = title.isEmpty ? "" : "<div data-testid=\"twitter-article-title\">\(escapeHTML(title))</div>"
            let timeHTML = datetime.isEmpty ? "" : "<time datetime=\"\(escapeHTML(datetime))\"></time>"
            let html = """
            <!doctype html>
            <html lang="\(lang)">
            <head>
            <meta charset="utf-8">
            <link rel="canonical" href="\(escapeHTML(canonical))">
            <meta property="og:site_name" content="X">
            <title>\(escapeHTML(title.isEmpty ? "\(authorName) on X" : title))</title>
            </head>
            <body>
            <main><article data-testid="tweet">
            <div data-testid="User-Name"><a href="https://x.com/\(escapeHTML(screenName))">\(escapeHTML(authorName))</a></div>
            \(timeHTML)
            <article data-testid="twitterArticleReadView">
            \(coverHTML)
            \(titleHTML)
            <div data-testid="twitterArticleRichTextView">\(body)</div>
            </article>
            </article></main>
            </body>
            </html>
            """
            return (canonical, html)
        }

        let hasText = !(tweet["text"] as? String ?? "").isEmpty || !((tweet["raw_text"] as? [String: Any])?["text"] as? String ?? "").isEmpty
        let hasPhotos = !(((tweet["media"] as? [String: Any])?["photos"] as? [[String: Any]]) ?? []).isEmpty
        guard hasText || hasPhotos else { return nil }
        let body = renderTweetBody(tweet, isQuote: false)
        let html = """
        <!doctype html>
        <html lang="\(lang)">
        <head>
        <meta charset="utf-8">
        <link rel="canonical" href="\(escapeHTML(canonical))">
        <meta property="og:site_name" content="X">
        <title>\(escapeHTML("\(authorName.isEmpty ? "X" : authorName) on X"))</title>
        </head>
        <body>
        <main><div aria-label="Timeline: Conversation">
        <article data-testid="tweet">
        \(body)
        </article>
        </div></main>
        </body>
        </html>
        """
        return (canonical, html)
    }

    private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func safeWebURL(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url.absoluteString
    }

    private static func isoDate(_ tweet: [String: Any]) -> String {
        if let ts = (tweet["created_timestamp"] as? NSNumber)?.doubleValue, ts > 0 {
            return ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: ts))
        }
        if let raw = tweet["created_at"] as? String {
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.dateFormat = "EEE MMM dd HH:mm:ss Z yyyy"
            if let date = parser.date(from: raw) {
                return ISO8601DateFormatter().string(from: date)
            }
        }
        return ""
    }

    private static func renderStyledSlice(_ scalars: [Unicode.Scalar], start: Int, end: Int,
                                          bold: [(Int, Int)], italic: [(Int, Int)]) -> String {
        guard end > start else { return "" }
        var cuts: Set<Int> = [start, end]
        for (a, b) in bold + italic {
            if a > start && a < end { cuts.insert(a) }
            if b > start && b < end { cuts.insert(b) }
        }
        let points = cuts.sorted()
        var out = ""
        for i in 0..<(points.count - 1) {
            let a = points[i], b = points[i + 1]
            let raw = String(String.UnicodeScalarView(scalars[a..<b]))
            let chunk = escapeHTML(raw)
            guard !chunk.isEmpty else { continue }
            let isBold = bold.contains { $0.0 <= a && b <= $0.1 }
            let isItalic = italic.contains { $0.0 <= a && b <= $0.1 }
            var wrapped = chunk
            if isItalic { wrapped = "<em>\(wrapped)</em>" }
            if isBold { wrapped = "<strong>\(wrapped)</strong>" }
            out += wrapped
        }
        return out
    }

    private static func renderRichText(_ tweet: [String: Any]) -> String {
        let rawObj = tweet["raw_text"] as? [String: Any]
        let text = (rawObj?["text"] as? String) ?? (tweet["text"] as? String) ?? ""
        guard !text.isEmpty else { return "" }
        let scalars = Array(text.unicodeScalars)
        let range = rawObj?["display_text_range"] as? [Any]
        let rangeEnd = (range?.count ?? 0) >= 2 ? (range?[1] as? NSNumber)?.intValue : nil
        let maxEnd = (rangeEnd ?? 0) > 0 ? min(rangeEnd!, scalars.count) : scalars.count
        let facets = rawObj?["facets"] as? [[String: Any]] ?? []

        var bold: [(Int, Int)] = []
        var italic: [(Int, Int)] = []
        struct Entity { let start: Int; let end: Int; let href: String?; let label: String; let drop: Bool }
        var entities: [Entity] = []

        for facet in facets {
            guard let indices = facet["indices"] as? [Any], indices.count >= 2,
                  let start = (indices[0] as? NSNumber)?.intValue,
                  let end = (indices[1] as? NSNumber)?.intValue,
                  start >= 0, end > start, start < maxEnd else { continue }
            let clampedEnd = min(end, maxEnd)
            let type = (facet["type"] as? String ?? "").lowercased()
            let sliceText = String(String.UnicodeScalarView(scalars[start..<clampedEnd]))
            switch type {
            case "bold": bold.append((start, clampedEnd))
            case "italic": italic.append((start, clampedEnd))
            case "media": entities.append(Entity(start: start, end: clampedEnd, href: nil, label: "", drop: true))
            case "url":
                if let href = safeWebURL((facet["replacement"] as? String) ?? (facet["original"] as? String)) {
                    let label = ((facet["display"] as? String) ?? (facet["replacement"] as? String) ?? sliceText).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !label.isEmpty { entities.append(Entity(start: start, end: clampedEnd, href: href, label: label, drop: false)) }
                }
            case "mention":
                let handle = sliceText.hasPrefix("@") ? String(sliceText.dropFirst()) : sliceText
                if !handle.isEmpty, let enc = handle.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) {
                    entities.append(Entity(start: start, end: clampedEnd, href: "https://x.com/\(enc)", label: "@\(handle)", drop: false))
                }
            case "hashtag":
                let tag = sliceText.hasPrefix("#") ? String(sliceText.dropFirst()) : sliceText
                if !tag.isEmpty, let enc = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) {
                    entities.append(Entity(start: start, end: clampedEnd, href: "https://x.com/hashtag/\(enc)", label: "#\(tag)", drop: false))
                }
            default: break
            }
        }

        entities.sort { $0.start != $1.start ? $0.start < $1.start : $0.end > $1.end }
        var filtered: [Entity] = []
        var cursor = 0
        for entity in entities where entity.start >= cursor {
            filtered.append(entity)
            cursor = entity.end
        }

        var html = ""
        var pos = 0
        for entity in filtered {
            if entity.start > pos { html += renderStyledSlice(scalars, start: pos, end: entity.start, bold: bold, italic: italic) }
            if !entity.drop, let href = entity.href {
                let isBold = bold.contains { $0.0 <= entity.start && entity.end <= $0.1 }
                let isItalic = italic.contains { $0.0 <= entity.start && entity.end <= $0.1 }
                var label = escapeHTML(entity.label)
                if isItalic { label = "<em>\(label)</em>" }
                if isBold { label = "<strong>\(label)</strong>" }
                html += "<a href=\"\(escapeHTML(href))\">\(label)</a>"
            }
            pos = entity.end
        }
        if pos < maxEnd { html += renderStyledSlice(scalars, start: pos, end: maxEnd, bold: bold, italic: italic) }
        return html
    }

    private static func renderMedia(_ tweet: [String: Any]) -> String {
        let media = tweet["media"] as? [String: Any]
        var parts: [String] = []
        for photo in media?["photos"] as? [[String: Any]] ?? [] {
            guard let src = safeWebURL(photo["url"] as? String) else { continue }
            let alt = escapeHTML((photo["altText"] as? String) ?? (photo["alt_text"] as? String) ?? "")
            let w = (photo["width"] as? NSNumber)?.intValue
            let h = (photo["height"] as? NSNumber)?.intValue
            let wAttr = (w ?? 0) > 0 ? " width=\"\(w!)\"" : ""
            let hAttr = (h ?? 0) > 0 ? " height=\"\(h!)\"" : ""
            parts.append("<div data-testid=\"tweetPhoto\"><img src=\"\(escapeHTML(src))\" alt=\"\(alt)\"\(wAttr)\(hAttr)></div>")
        }
        for video in media?["videos"] as? [[String: Any]] ?? [] {
            if let poster = safeWebURL((video["thumbnail_url"] as? String) ?? (video["poster"] as? String)) {
                parts.append("<div data-testid=\"videoPlayer\"><video poster=\"\(escapeHTML(poster))\"></video></div>")
            }
        }
        return parts.joined(separator: "\n")
    }

    private static func renderTweetBody(_ tweet: [String: Any], isQuote: Bool) -> String {
        let author = tweet["author"] as? [String: Any] ?? [:]
        let authorName = (author["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let screenName = (author["screen_name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let handle = screenName.isEmpty ? "" : "@\(screenName)"
        let id = (tweet["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let encoded = screenName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? screenName
        let profileURL = screenName.isEmpty ? "https://x.com" : "https://x.com/\(encoded)"
        let statusURL = (!screenName.isEmpty && !id.isEmpty) ? "https://x.com/\(encoded)/status/\(id)" : (safeWebURL(tweet["url"] as? String) ?? "")
        let datetime = isoDate(tweet)
        let lang = escapeHTML(((tweet["lang"] as? String) ?? "en").replacingOccurrences(of: "_", with: "-"))
        let rich = renderRichText(tweet)
        let media = renderMedia(tweet)

        var quoteHTML = ""
        if !isQuote, let quote = tweet["quote"] as? [String: Any], (quote["type"] as? String) != "tombstone" {
            let quoteHasText = !(quote["text"] as? String ?? "").isEmpty || !((quote["raw_text"] as? [String: Any])?["text"] as? String ?? "").isEmpty
            let quoteHasPhotos = !(((quote["media"] as? [String: Any])?["photos"] as? [[String: Any]]) ?? []).isEmpty
            if quoteHasText || quoteHasPhotos {
                quoteHTML = "<div data-testid=\"quoteTweet\">\(renderTweetBody(quote, isQuote: true))</div>"
            }
        }

        var parts: [String] = []
        var userInner: [String] = []
        if !authorName.isEmpty { userInner.append("<a href=\"\(escapeHTML(profileURL))\"><span>\(escapeHTML(authorName))</span></a>") }
        if !handle.isEmpty { userInner.append("<a href=\"\(escapeHTML(profileURL))\"><span>\(escapeHTML(handle))</span></a>") }
        parts.append("<div data-testid=\"User-Name\">\(userInner.joined())</div>")
        if !statusURL.isEmpty {
            let time = datetime.isEmpty ? "" : "<time datetime=\"\(escapeHTML(datetime))\"></time>"
            parts.append("<a href=\"\(escapeHTML(statusURL))\">\(time)</a>")
        }
        if !rich.isEmpty { parts.append("<div data-testid=\"tweetText\" lang=\"\(lang)\"><span>\(rich)</span></div>") }
        if !media.isEmpty { parts.append(media) }
        if !quoteHTML.isEmpty { parts.append(quoteHTML) }
        return parts.joined(separator: "\n")
    }

    private static func renderArticleBlocks(_ blocks: [[String: Any]]) -> String {
        var out: [String] = []
        var listTag: String?
        func closeList() {
            if let tag = listTag { out.append("</\(tag)>"); listTag = nil }
        }
        for block in blocks {
            let text = escapeHTML(block["text"] as? String ?? "")
            let type = block["type"] as? String ?? "unstyled"
            if type == "unordered-list-item" || type == "ordered-list-item" {
                let wanted = type == "ordered-list-item" ? "ol" : "ul"
                if listTag != wanted {
                    closeList()
                    listTag = wanted
                    out.append("<\(wanted)>")
                }
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append("<li>\(text)</li>") }
                continue
            }
            closeList()
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            switch type {
            case "header-one", "header-two": out.append("<h2>\(text)</h2>")
            case "header-three": out.append("<h3>\(text)</h3>")
            case "blockquote": out.append("<blockquote><p>\(text)</p></blockquote>")
            case "code-block": out.append("<pre><code>\(text)</code></pre>")
            default: out.append("<p>\(text)</p>")
            }
        }
        closeList()
        return out.joined(separator: "\n")
    }
}

/// One download, written to a temporary file, that stops as soon as it passes
/// its limit, whatever length the server gave. URLSession's own data(from:)
/// keeps everything it is sent in memory.
private nonisolated final class Download: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    // The session calls its delegate on one serial queue, and run only reads
    // these once the last call has come.
    private let limit: Int
    private var file: FileHandle?
    private var size = 0
    private var head = Data()
    private var response: URLResponse?
    private var tooLarge = false
    private var failure: Error?
    private var finished: CheckedContinuation<Void, Error>?

    init(limit: Int) { self.limit = limit }

    /// The bytes, and whether they are all of them. Past the limit, only
    /// enough to tell a PDF by is given.
    func run(_ url: URL, in session: URLSession) async throws -> (Data, Bool, URLResponse?) {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("download-" + UUID().uuidString)
        try Data().write(to: path)
        let file = try FileHandle(forWritingTo: path)
        self.file = file
        // Bytes mapped below stay readable once the file has no name, and leave
        // the disk with the last use of them.
        defer {
            try? file.close()
            try? FileManager.default.removeItem(at: path)
        }
        let task = session.dataTask(with: url)
        task.delegate = self
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                finished = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        return (tooLarge ? head : try Data(contentsOf: path, options: .alwaysMapped), !tooLarge, response)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        self.response = response
        tooLarge = response.expectedContentLength > Int64(limit)
        completionHandler(tooLarge ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard !tooLarge, failure == nil else { return }
        if head.count < 5 { head.append(chunk.prefix(5 - head.count)) }
        size += chunk.count
        tooLarge = size > limit
        do {
            if !tooLarge { try file?.write(contentsOf: chunk) }
        } catch {
            failure = error
        }
        if tooLarge || failure != nil { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = failure ?? error, !tooLarge { finished?.resume(throwing: error) } else { finished?.resume() }
        finished = nil
    }
}
