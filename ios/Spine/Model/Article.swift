import Foundation
import CryptoKit

/// One article in the library: where it came from, what it is, and how far
/// along the reader is. The article itself (its rebuilt text) and its notes
/// live in files beside it.
struct ArticleRecord: Codable, Identifiable, Hashable {
    enum State: String, Codable {
        /// Waiting to be fetched, or being fetched and read for its article.
        case finding
        case ready
        case failed
    }

    /// Why finding the article failed, which decides what the reader offers.
    enum Failure: String, Codable {
        /// The page didn't load, the site had an error or Spine wasn't ready.
        /// Trying again can work.
        case temporary
        /// Spine got the page and found no article in it.
        case noArticle
        /// Spine can't read the link: a page that's gone, a file that isn't a
        /// page or a PDF, or a PDF that is locked, scanned or too large.
        /// Safari can open it.
        case unreadable
        /// The site requires a subscriber sign-in or interactive verification.
        /// Signing in once inside Spine lets future articles open in full.
        case signIn
    }

    var id: String
    var url: URL
    var title: String
    var site: String
    var host: String
    var byline: String?
    var published: String?
    var excerpt: String?
    var favicon: URL?
    var image: URL?
    var words: Int?
    var addedAt: Date
    var openedAt: Date?
    var finishedAt: Date?
    var progress: Double = 0
    var supercutMinutes: Int?
    var outlineMinutes: Int?
    var hasNotes: Bool = false
    var state: State = .finding
    var failure: String?
    // Optional, as every field added later is, so an index saved before it
    // still loads.
    var failureKind: Failure?
    /// The site showed only the start of the piece, as it does to anyone not
    /// signed in.
    var preview: Bool?
    /// The Spine link it came from, by its id, and the name of who sent it.
    var link: String?
    var sharedBy: String?

    var inboxBookID: UUID?
    var kind: ItemKind?
    var subtitle: String?
    var publisher: String?
    var sourceFormat: String?
    var bookMode: BookMode?
    var chapterCount: Int?
    var currentChapterIndex: Int?
    var currentChapterTitle: String?
    var hasBookMap: Bool?
    var hasCover: Bool?
    /// The words the Supercut and the Outline keep, to time them at the
    /// reader's own pace.
    var supercutWords: Int?
    var outlineWords: Int?

    var isBook: Bool { kind == .book }

    // How long things take. Each has a pace to work it out at: the reader's
    // own comes from ReadingSpeedStore, and without one it's the average.

    var estimatedHoursText: String? { estimatedHoursText(at: ReadingSpeed.defaultWPM) }

    func estimatedHoursText(at wpm: Double) -> String? {
        guard let minutes = minutes(at: wpm) else { return nil }
        if minutes < 60 { return "\(minutes) min" }
        return "\(minutes / 60)h" + (minutes % 60 == 0 ? "" : " \(minutes % 60)m")
    }

    var bookProgressLabel: String? { bookProgressLabel(at: ReadingSpeed.defaultWPM) }

    func bookProgressLabel(at wpm: Double) -> String? {
        guard isBook else { return nil }
        if isFinished { return "Finished" }
        guard let count = chapterCount else { return estimatedHoursText(at: wpm) }
        if inProgress {
            return "Ch. \((currentChapterIndex ?? 0) + 1) of \(count) · \(Int((progress * 100).rounded()))%"
        }
        let chapters = count == 1 ? "1 chapter" : "\(count) chapters"
        return [chapters, estimatedHoursText(at: wpm)].compactMap { $0 }.joined(separator: " · ")
    }

    static func bookPlaceholder(from manifest: BookManifest) -> ArticleRecord {
        let meta = manifest.meta
        // Library validates the address before accepting a manifest.
        let url = URL(string: meta.url) ?? URL(fileURLWithPath: "/")
        var book = placeholder(for: url, title: meta.title)
        book.kind = .book
        book.site = meta.siteName
        book.byline = meta.byline
        book.published = meta.published
        book.excerpt = meta.description
        book.words = meta.words
        book.subtitle = meta.subtitle
        book.publisher = meta.publisher
        book.sourceFormat = meta.sourceFormat
        book.bookMode = meta.bookMode
        book.chapterCount = manifest.chapters.count
        book.hasCover = meta.cover?.isEmpty == false
        book.hasBookMap = false
        book.state = .ready
        return book
    }

    /// About how long the whole piece takes, at an unhurried pace.
    var minutes: Int? { minutes(at: ReadingSpeed.defaultWPM) }

    func minutes(at wpm: Double) -> Int? { words.map { ReadingSpeed.minutes(words: $0, wpm: wpm) } }

    /// How long the Supercut takes. Notes saved before Spine kept its words
    /// have only its minutes, at the average pace.
    func supercutMinutes(at wpm: Double) -> Int? {
        supercutWords.map { ReadingSpeed.minutes(words: $0, wpm: wpm) }
            ?? supercutMinutes.map { ReadingSpeed.scaleMinutes($0, wpm: wpm) }
    }

    var isPreview: Bool { preview == true }

    /// Who to name above the title: the publication, or for a personal site
    /// or a platform like Medium, the person who wrote it.
    var source: String {
        let platforms = ["medium", "substack", "mirror", "ghost", "wordpress", "blogspot", "tumblr", "github", "notion", "linkedin", "x", "twitter", "paragraph"]
        let name = site.lowercased()
        let isDomain = name.contains(".") && !name.contains(" ")
        let host = host.lowercased()
        let isPlatform = platforms.contains(name) || platforms.contains { host == "\($0).com" || host.hasSuffix(".\($0).com") }
        if isDomain || isPlatform, let byline, !byline.isEmpty, byline.count <= 40 { return byline }
        return site
    }

    /// The share of the page past which a piece is read to its end, as the
    /// reader counts it (END in ios/web/reader.js). Reading past it finishes
    /// a piece, and a preview as far as it goes. Short of it, Continue
    /// reading brings her back where she left off, so the piece is under way:
    /// at 97% the library called it not begun, with no Continue reading card,
    /// though the reader opened it where she left it (review of 79c7d24).
    static let end = 0.985

    var isFinished: Bool { finishedAt != nil }
    var inProgress: Bool {
        !isFinished && (isBook ? progress > 0 : progress > 0.03 && progress <= Self.end)
    }
    /// A preview read as far as Spine has it: nothing more to read until the
    /// whole piece comes from Safari, but not finished either.
    var previewRead: Bool { isPreview && progress > Self.end }

    var minutesLeft: Int? { minutesLeft(at: ReadingSpeed.defaultWPM) }

    func minutesLeft(at wpm: Double) -> Int? {
        words.map { ReadingSpeed.minutesLeft(words: $0, progress: progress, wpm: wpm) }
    }

    /// How long it takes, or how long is left of a piece already begun, as
    /// the library's cards say it.
    var readingTime: String? { readingTime(at: ReadingSpeed.defaultWPM) }

    func readingTime(at wpm: Double) -> String? {
        if isBook { return bookProgressLabel(at: wpm) }
        if inProgress, let left = minutesLeft(at: wpm) { return "\(left) min left" }
        return minutes(at: wpm).map { "\($0) min" }
    }

    /// Fills in what Spine found on the page. Returns how far the reader's
    /// place moved, as a share of where it was, when the whole piece replaced
    /// its preview: 0 for a preview read past its end.
    @discardableResult
    mutating func fill(from content: ArticleContent) -> Double? {
        // The whole piece in place of its preview: the reader puts her back
        // at the preview's sentence, as far down the whole piece as the
        // preview's words go into it. Kept as it was, the preview's share
        // showed the whole piece nearly read (app review of 4c60ed3). Read
        // past its end, the preview's place opens the whole piece at the top.
        var moved: Double?
        if isPreview, !content.isPreview {
            if progress > Self.end {
                moved = 0
            } else if let before = words, content.words > before {
                moved = Double(before) / Double(content.words)
            }
            if let moved { progress *= moved }
        }
        title = content.string("title") ?? title
        site = content.string("siteName") ?? site
        host = content.string("host") ?? host
        byline = content.string("byline")
        published = content.string("published")
        excerpt = content.string("summary")
        favicon = content.string("favicon").flatMap(URL.init(string:))
        image = content.string("image").flatMap(URL.init(string:))
        words = content.words
        preview = content.isPreview ? true : nil
        failure = nil
        failureKind = nil
        state = .ready
        return moved
    }

    /// Keeps the real headline and publication metadata from a subscriber
    /// barrier page so the library row shows the article's own title instead
    /// of "Subscribe to read" or a raw hostname.
    mutating func applyBarrier(_ barrier: BarrierInfo) {
        if let headline = barrier.string("title"), headline.caseInsensitiveCompare(host) != .orderedSame {
            title = headline
        }
        site = barrier.string("siteName") ?? site
        host = barrier.string("host") ?? host
        byline = barrier.string("byline") ?? byline
        published = barrier.string("published") ?? published
        excerpt = barrier.string("excerpt") ?? excerpt
        favicon = barrier.string("favicon").flatMap(URL.init(string:)) ?? favicon
        image = barrier.string("image").flatMap(URL.init(string:)) ?? image
    }

    /// The reader's place, as a share of the way down. Reaching the end
    /// finishes the piece, unless Spine has only a preview: the rest of it
    /// is still to read.
    mutating func read(to ratio: Double) {
        progress = ratio
        if ratio > Self.end, finishedAt == nil, !isPreview { finishedAt = Date() }
    }

    /// Finished or not, as she marks it in the library. Not finished, a piece
    /// read past the end starts again, as the reader opens it at the top.
    /// Short of the end, it keeps her place, where the reader opens it: at
    /// 97% to 98.5% it said not begun (app review of 4c60ed3).
    mutating func finish(_ finished: Bool) {
        finishedAt = finished ? Date() : nil
        if !finished && progress > Self.end { progress = 0 }
    }

    static func id(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(Canonical.url(url).absoluteString.utf8))
        return digest.prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    static func placeholder(for url: URL, title: String?) -> ArticleRecord {
        let host = url.host()?.replacingOccurrences(of: "www.", with: "") ?? url.absoluteString
        return ArticleRecord(
            id: id(for: url),
            url: url,
            title: title?.isEmpty == false ? title! : host,
            site: host,
            host: host,
            addedAt: Date()
        )
    }
}

/// The address an article is known by: without its fragment or the tracking
/// parameters that differ between shares, as the extension does
/// (canonicalUrl in share/lib/article-text.js).
nonisolated enum Canonical {
    private static let tracking = try! NSRegularExpression(
        pattern: "^(utm_\\w+|fbclid|gclid|dclid|mc_cid|mc_eid|ref|ref_src|ref_url|s|igshid|si|smid|cmpid|_hsenc|_hsmi|mkt_tok|source|sharetype)$",
        options: [.caseInsensitive]
    )
    private static let ftShareParams = try! NSRegularExpression(
        pattern: "^(accesstoken|gifttoken|segmentid|token)$",
        options: [.caseInsensitive]
    )

    private static func isFT(_ host: String?) -> Bool {
        let host = (host ?? "").lowercased()
        return host == "ft.com" || host.hasSuffix(".ft.com")
    }

    /// Whether a parameter only says how the address was shared.
    private static func dropped(_ name: String, isFT: Bool) -> Bool {
        let range = NSRange(name.startIndex..., in: name)
        return tracking.firstMatch(in: name, range: range) != nil
            || (isFT && ftShareParams.firstMatch(in: name, range: range) != nil)
    }

    static func url(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.fragment = nil
        let isFT = isFT(parts.host)
        if let items = parts.queryItems {
            let kept = items
                .filter { !dropped($0.name, isFT: isFT) }
                .sorted { $0.name < $1.name }
            parts.queryItems = kept.isEmpty ? nil : kept
        }
        return parts.url ?? url
    }

    /// The address of url in the sync index, letter for letter as canonicalUrl
    /// writes it. A book's manifest has to give exactly this address, or the
    /// whole sync stops, and url(_:) above writes some queries another way:
    /// "?download" is "?download=" there, and "a/b" in a value is "a%2Fb".
    /// Records are still known by url(_:), so none of their ids change.
    static func syncURL(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        parts.fragment = nil
        parts.scheme = parts.scheme?.lowercased()
        parts.encodedHost = parts.encodedHost?.lowercased()
        if parts.port == (parts.scheme == "https" ? 443 : 80) { parts.port = nil }
        // "." and ".." in the path, which "%2e" writes too.
        let segments = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        var path: [Substring] = []
        for (i, segment) in zip(segments.indices, segments) {
            let dots = segment.count > 6 ? "" : segment.lowercased().replacingOccurrences(of: "%2e", with: ".")
            guard dots == "." || dots == ".." else { path.append(segment); continue }
            if dots == ".." { _ = path.popLast() }
            if i == segments.indices.last { path.append("") }
        }
        parts.percentEncodedPath = "/" + path.joined(separator: "/")
        func decoded(_ text: Substring) -> String {
            var bytes: [UInt8] = []
            let source = Array(text.utf8)
            var i = 0
            while i < source.count {
                if source[i] == UInt8(ascii: "%"), i + 2 < source.count,
                   source[i + 1] != UInt8(ascii: "+"), source[i + 1] != UInt8(ascii: "-"),
                   let byte = UInt8(String(decoding: source[(i + 1)...(i + 2)], as: UTF8.self), radix: 16) {
                    bytes.append(byte)
                    i += 3
                } else {
                    bytes.append(source[i] == UInt8(ascii: "+") ? UInt8(ascii: " ") : source[i])
                    i += 1
                }
            }
            return String(decoding: bytes, as: UTF8.self)
        }
        func encoded(_ text: String) -> String {
            text.utf8.map { byte in
                switch byte {
                case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                     UInt8(ascii: "*"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"): String(UnicodeScalar(byte))
                case UInt8(ascii: " "): "+"
                default: String(format: "%%%02X", byte)
                }
            }.joined()
        }
        let pairs = (parts.percentEncodedQuery ?? "").split(separator: "&").map { pair in
            let halves = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return (name: decoded(halves[0]), value: halves.count > 1 ? decoded(halves[1]) : "")
        }.filter { !dropped($0.name, isFT: isFT(parts.host)) }
        // In the order of UTF-16 units, with equal names left as they came.
        let sorted = pairs.enumerated().sorted { a, b in
            let one = Array(a.element.name.utf16), other = Array(b.element.name.utf16)
            return one == other ? a.offset < b.offset : one.lexicographicallyPrecedes(other)
        }
        parts.percentEncodedQuery = sorted.isEmpty ? nil
            : sorted.map { encoded($0.element.name) + "=" + encoded($0.element.value) }.joined(separator: "&")
        return parts.url ?? url
    }
}

/// The article as the reader rebuilt it: its blocks of HTML from an allowlist,
/// and what the header shows. Kept as the JSON the reader made.
struct ArticleContent {
    var json: [String: Any]

    var meta: [String: Any] { json["meta"] as? [String: Any] ?? [:] }
    var words: Int { json["words"] as? Int ?? 0 }
    /// The extractor found the site's paywall: this is only the part a
    /// visitor who isn't signed in sees.
    var isPreview: Bool { meta["preview"] as? Bool == true }

    func string(_ key: String) -> String? {
        guard let value = meta[key] as? String, !value.isEmpty else { return nil }
        return value
    }
}
