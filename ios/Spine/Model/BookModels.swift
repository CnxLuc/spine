import CryptoKit
import Foundation

nonisolated enum ItemKind: String, Codable, Sendable, Hashable { case article, book }
nonisolated enum BookMode: String, Codable, Sendable, Hashable { case nonfiction, fiction }
nonisolated enum ChapterMatter: String, Codable, Sendable, Hashable { case front, body, back }

nonisolated struct BookManifest: Codable, Sendable, Hashable {
    var v = 1
    var kind: ItemKind = .book
    var meta: BookMeta
    var chapters: [BookChapterEntry]
}

nonisolated struct BookMeta: Codable, Sendable, Hashable {
    var url: String
    var title: String
    var subtitle: String?
    var byline: String?
    var siteName = "Book"
    var publisher: String?
    var published: String?
    var lang = "en"
    var dir = "ltr"
    var sourceFormat: String
    var bookMode: BookMode = .nonfiction
    var cover: String?
    var description: String?
    var words: Int
    var chapterCount: Int
}

nonisolated struct BookChapterEntry: Codable, Sendable, Hashable, Identifiable {
    var id: String
    var index: Int
    var title: String
    var part: String?
    var matter: ChapterMatter = .body
    var words: Int
    // Local imports have no server blob ID until the first successful sync.
    var body: String?
    var fingerprint: String?
}

nonisolated struct BookFootnote: Codable, Sendable, Hashable {
    var label: String
    var text: String
}

nonisolated struct BookChapterContent: Codable, Sendable, Hashable {
    var v = 1
    var bookUrl: String
    var chapterId: String
    var index: Int
    var title: String
    var part: String?
    var matter: ChapterMatter = .body
    var words: Int
    var blocks: [String]
    var footnotes: [String: BookFootnote] = [:]
}

nonisolated struct BookTerm: Codable, Sendable, Hashable {
    var term: String
    var definition: String
}

nonisolated struct BookCallback: Codable, Sendable, Hashable {
    var chapterId: String
    var note: String
}

nonisolated struct BookChapterDigest: Codable, Sendable, Hashable {
    var chapterId: String
    var summary: String
    var role: String
    var recommendedLens: String
    var recommendedWhy: String
    var keyClaims: [String]
    var keyTerms: [BookTerm]
    var callbacks: [BookCallback]
}

nonisolated struct BookReadingPath: Codable, Sendable, Hashable {
    var minutes: Int
    var chapters: [String]?
    var note: String
}

nonisolated struct BookReadingPaths: Codable, Sendable, Hashable {
    var fastPath: BookReadingPath
    var deepPath: BookReadingPath
}

nonisolated struct BookConcept: Codable, Sendable, Hashable {
    var name: String
    var summary: String
    var chapters: [String]
}

nonisolated struct BookPartSummary: Codable, Sendable, Hashable {
    var title: String
    var summary: String
    var chapters: [String]
}

nonisolated struct BookSynthesis: Codable, Sendable, Hashable {
    var bookMode: BookMode
    var thesis: String
    var arc: String
    var readingPaths: BookReadingPaths
    var coreConcepts: [BookConcept]
    var tensionsAndLimits: [String]
    var parts: [BookPartSummary]
}

nonisolated struct BookMapData: Codable, Sendable, Hashable {
    var v = 1
    var model: String
    var createdAt: Double
    var synthesis: BookSynthesis
    var chapters: [String: BookChapterDigest]
}

nonisolated struct BookRecapEntity: Codable, Sendable, Hashable {
    var name: String
    var note: String
}

nonisolated struct BookRecap: Codable, Sendable, Hashable {
    var headline: String
    var recap: String
    var lastThread: String
    var entities: [BookRecapEntity]
    var at: Double
    var chapterId: String
    var sentenceN: Int
}

nonisolated struct ChapterProgressState: Codable, Sendable, Hashable {
    var ratio: Double
    var finished: Bool
    var lens: String?
    var at: Double
}

nonisolated struct BookHighlightRecord: Codable, Sendable, Hashable, Identifiable {
    var id: String
    var chapter: String
    var color: String
    var quote: String?
    var note: String?
    var sentenceN: Int?
    var at: Double
}

nonisolated struct BookSearchHit: Codable, Sendable, Hashable, Identifiable {
    var id: String
    var chapterId: String
    var chapterIndex: Int
    var chapterTitle: String
    var sentenceN: Int
    var snippet: String
}

nonisolated enum BookCanonical {
    static func url(title: String, byline: String?, sourceFormat: String, disambiguator: String? = nil) -> String {
        // ECMAScript \s includes BOM and excludes U+0085. Squash before NFKC.
        func normalize(_ value: String) -> String {
            value.replacingOccurrences(of: #"[\p{Z}\x09-\x0D\uFEFF]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " "))
                .precomposedStringWithCompatibilityMapping.lowercased()
        }
        let name = normalize(title)
        let slug = String(name.replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .prefix(64)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        var identity = [name, normalize(byline ?? ""), sourceFormat]
        if let disambiguator { identity.append(disambiguator) }
        let bytes = try! encoder.encode(identity)
        let hash = SHA256.hash(data: bytes).prefix(8).map { String(format: "%02x", $0) }.joined()
        return "https://read-with-spine.vercel.app/books/\(slug.isEmpty ? "book" : slug)-\(hash)"
    }
}

/// Plain text for search and mapping, without loading a web view or fetching
/// anything referenced by the allowlisted chapter HTML.
nonisolated enum BookText {
    // The web reader numbers paragraphs and list items individually. Match
    // excluded containers first so their descendants cannot consume numbers.
    private static let searchBlocks = try! NSRegularExpression(
        pattern: #"(?is)<(figure|table|pre|figcaption)(?:\s[^>]*)?>.*?</\1>|<(p|li)(?:\s[^>]*)?>(.*?)</\2>"#)

    static func searchableParagraphs(_ block: String) -> [String] {
        let matches = searchBlocks.matches(in: block, range: NSRange(block.startIndex..., in: block))
        return matches.compactMap { match in
            guard let range = Range(match.range(at: 3), in: block) else { return nil }
            let text = plain(String(block[range]))
            return text.isEmpty ? nil : text
        }
    }

    /// A chapter's sentences, near enough for an excerpt. The page's own
    /// numbers differ: never use these to find the reader's place exactly.
    static func sentences(_ chapter: BookChapterContent) -> [String] {
        var result: [String] = []
        for text in chapter.blocks.map(plain) {
            text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
                if let sentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines), !sentence.isEmpty { result.append(sentence) }
            }
        }
        return result
    }

    static func match(_ term: String, in text: String) -> Range<String.Index>? {
        text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive])
    }

    /// The words around a match, with an ellipsis where the paragraph goes on.
    static func snippet(_ text: String, around match: Range<String.Index>, before: Int = 65, after: Int = 95) -> String {
        let start = text.index(match.lowerBound, offsetBy: -before, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(match.upperBound, offsetBy: after, limitedBy: text.endIndex) ?? text.endIndex
        return (start == text.startIndex ? "" : "…") + text[start..<end] + (end == text.endIndex ? "" : "…")
    }

    /// Accented Latin letters that are one plain letter and its marks.
    private static let accented: [Unicode.Scalar: UInt8] = Dictionary(uniqueKeysWithValues: (UInt32(0xC0)...0x17F).compactMap { value in
        guard let scalar = Unicode.Scalar(value) else { return nil }
        let parts = Array(String(scalar).decomposedStringWithCanonicalMapping.unicodeScalars)
        guard parts.count > 1, parts[0].properties.isAlphabetic, parts[0].isASCII,
              parts.dropFirst().allSatisfy({ (0x300...0x36F).contains($0.value) }) else { return nil }
        return (scalar, UInt8(parts[0].value) | 0x20)
    })

    /// The text with case and accents taken off, one byte a character. A search
    /// that ignores both can only match where these bytes do. Nil when the text
    /// has a character this doesn't cover, such as a ligature or a mark of its own.
    static func folded(_ text: String) -> [UInt8]? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x41...0x5A: bytes.append(UInt8(scalar.value) | 0x20)
            case 0x20...0x7E: bytes.append(UInt8(scalar.value))
            // The word joiner is invisible: a match never needs one to be there.
            case 0x2060: continue
            // Dashes, curly quotes and the ellipsis match only themselves.
            case 0x2013, 0x2014, 0x2018, 0x2019, 0x201C, 0x201D, 0x2026: bytes.append(UInt8(scalar.value & 0x7F) | 0x80)
            default:
                guard let letter = accented[scalar] else { return nil }
                bytes.append(letter)
            }
        }
        return bytes
    }

    private static let tags = try! NSRegularExpression(pattern: #"<[^>]*>"#)
    private static let spaces = try! NSRegularExpression(pattern: #"\s+"#)
    private static let entities = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’", "mdash": "—", "ndash": "–", "hellip": "…"]

    static func plain(_ html: String) -> String {
        var source = html
        if source.contains("<sup") {
            source = source.replacingOccurrences(of: #"(?is)<sup\b[^>]*\bclass=["']fn["'][^>]*>.*?</sup>"#, with: "", options: .regularExpression)
        }
        if source.contains("<br") || source.contains("<li") || source.contains("</p><") {
            source = source.replacingOccurrences(of: #"<(?:br\b[^>]*|/li|/p)>"#, with: " ", options: .regularExpression)
        }
        var text = tags.stringByReplacingMatches(in: source, range: NSRange(source.startIndex..., in: source), withTemplate: "")
        if text.contains("&") {
            text = text.replacing(/&(#(?:[xX][0-9a-fA-F]+|[0-9]+)|[a-z]+);/) { match in
                let name = String(match.1)
                if let value = entities[name] { return value }
                let hex = name.lowercased().hasPrefix("#x")
                if name.hasPrefix("#"), let n = UInt32(name.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10),
                   let scalar = UnicodeScalar(n) { return String(scalar) }
                return String(match.0)
            }
        }
        return spaces.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
