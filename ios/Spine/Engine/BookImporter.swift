import CryptoKit
import Foundation
import ImageIO
import PDFKit
import UIKit
import UniformTypeIdentifiers
import zlib

nonisolated struct ImportedFootnote: Codable, Sendable, Equatable {
    var label: String
    var text: String
}

nonisolated struct ImportedChapter: Codable, Sendable, Equatable {
    var id: String
    var index: Int
    var title: String
    var part: String?
    var matter: String
    var words: Int
    var blocks: [String]
    var footnotes: [String: ImportedFootnote]
    var fingerprint: String
}

nonisolated struct ImportedBook: Codable, Sendable, Equatable {
    var url: URL
    var title: String
    var subtitle: String?
    var byline: String?
    var publisher: String?
    var published: String?
    var lang: String
    var dir: String
    var sourceFormat: String
    var bookMode: String
    var coverData: Data?
    var coverDataURL: String?
    var description: String?
    var words: Int
    var chapters: [ImportedChapter]
}

/// A PDF as one continuous piece, with a heading where each section begins.
nonisolated struct ImportedArticle: Sendable, Equatable {
    var url: URL
    var title: String
    var byline: String?
    var siteName: String
    var published: String?
    var lang: String
    var dir: String
    var excerpt: String
    var words: Int
    var blocks: [String]

    /// What article.json holds: the shape a synced article has, so the reader
    /// cleans it and sync uploads it like any other. Match snapshotOf in
    /// share/lib/intake.js for meta.
    @MainActor var content: ArticleContent {
        let host = (url.host() ?? "").replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
        var origin = URLComponents()
        origin.scheme = url.scheme
        origin.host = url.host()
        origin.port = url.port
        let meta: [String: Any] = ["url": url.absoluteString, "host": host, "title": title, "byline": byline ?? "",
            "siteName": siteName, "published": published ?? "", "lang": lang, "dir": dir, "excerpt": excerpt,
            "summary": "", "preview": false, "favicon": (origin.string ?? "") + "/favicon.ico"]
        return ArticleContent(json: ["html": blocks.joined(), "meta": meta, "words": words, "synced": true])
    }
}

nonisolated enum ImportedPDF: Sendable {
    case article(ImportedArticle)
    case book(ImportedBook)
}

nonisolated enum BookImportError: LocalizedError {
    case archive, document, locked, scanned, empty, oversized

    var errorDescription: String? {
        switch self {
        case .archive: "Spine couldn’t open this archive. Choose a valid, DRM-free EPUB."
        case .document: "Spine couldn’t read this document. Check that the file is complete."
        case .locked: "This PDF is encrypted. Save an unlocked, unencrypted copy first."
        case .scanned: "This PDF has no selectable text. Run text recognition (OCR) before importing it."
        case .empty: "This book has no readable chapters."
        case .oversized: "This book is too large to process safely. Try splitting it into smaller files."
        }
    }
}

nonisolated enum BookImporter {
    /// A PDF is an article unless it is this long. Match share/lib/book-convert.js.
    static let pdfBookMinPages = 50
    static let pdfBookMinWords = 15_000

    static func isLongPDF(pageCount: Int, words: Int) -> Bool {
        pageCount >= pdfBookMinPages || words >= pdfBookMinWords
    }

    /// Always a book, however short.
    static func importFile(at url: URL) throws -> ImportedBook {
        try reading(url) { try importBook(url, format: $0, fallback: $1) }
    }

    /// A PDF as the article or book its length makes it, any other file as a book.
    static func importDocument(at url: URL) throws -> ImportedPDF {
        try reading(url) { format, fallback in
            format == "pdf" ? try importPDFDocument(at: url, fallback: fallback)
                : .book(try importBook(url, format: format, fallback: fallback))
        }
    }

    private static func importBook(_ url: URL, format: String, fallback: String) throws -> ImportedBook {
        switch format {
        case "epub": return try importEPUB(url, fallback: fallback)
        case "pdf": return try importPDF(url, fallback: fallback)
        case "md", "markdown", "txt": return try importMarkdown(url, fallback: fallback)
        default: throw BookFileError.unsupported
        }
    }

    /// Checks the file, then hands its extension and name to read.
    private static func reading<T>(_ url: URL, _ read: (String, String) throws -> T) throws -> T {
        guard url.isFileURL else { throw BookFileError.unsupported }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true, let size = info.fileSize else { throw BookFileError.unreadable }
        guard size <= Inbox.maxBookBytes else { throw BookFileError.tooLarge }
        let fallback = url.deletingPathExtension().lastPathComponent.squashed.nonempty ?? "Book"
        return try read(url.pathExtension.lowercased(), fallback)
    }
}

private nonisolated extension String {
    var nonempty: String? { isEmpty ? nil : self }
    var squashed: String { split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    var escaped: String {
        replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
    func matches(_ pattern: String) -> Bool { range(of: pattern, options: .regularExpression) != nil }
    func sub(_ pattern: String, _ replacement: String = "") -> String {
        replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
    }

    var matter: String {
        if matches(#"(?i)^(preface|foreword|introduction|prologue|dedication|epigraphs?|author.s note|maps?)\b"#) { return "front" }
        if matches(#"(?i)^(appendix|appendices|epilogue|afterword|acknowledgements?|acknowledgments?|(?:end)?notes|references|bibliography|index|about the author)\b"#) { return "back" }
        return "body"
    }

    var wordCount: Int {
        let cjk = unicodeScalars.lazy.filter {
            switch $0.value {
            case 0x3040...0x30ff, 0x3400...0x9fff, 0xac00...0xd7af: true
            default: false
            }
        }.count
        return split(whereSeparator: \.isWhitespace).count + (cjk + 1) / 2
    }

    /// Only used on HTML we generated, never as a sanitizer.
    var visible: String {
        sub(#"</(?:li|p|blockquote|td|th|figcaption|h[234])>|<br>"#, " ").sub("<[^>]*>")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&").squashed
    }

    /// Split long plain exports without ever cutting an HTML tag or entity.
    var paragraphChunks: [String] {
        guard utf8.count >= 30_000, hasPrefix("<p>"), hasSuffix("</p>"),
              !dropFirst(3).dropLast(4).contains("<") else { return [self] }
        var rest = visible[...]
        var result: [String] = []
        while let limit = rest.index(rest.startIndex, offsetBy: 30_000, limitedBy: rest.endIndex), limit < rest.endIndex {
            let split = rest[..<limit].suffix(15_000).lastIndex(of: " ") ?? limit
            result.append("<p>" + String(rest[..<split]).escaped + "</p>")
            rest = rest[split...].drop(while: \.isWhitespace)
        }
        if !rest.isEmpty { result.append("<p>" + String(rest).escaped + "</p>") }
        return result
    }
}

private nonisolated extension Data {
    var jpegURL: String { "data:image/jpeg;base64," + base64EncodedString() }
}

private nonisolated struct SectionDraft {
    var title: String
    var part: String?
    var matter: String?
    var blocks: [String] = []
    var notes: [String: ImportedFootnote] = [:]
}

/// Common identity, size limits and classification for all three readers.
/// Match share/lib/book-convert.js, including JSON.stringify's unescaped slashes.
private nonisolated struct BookDraft {
    var title: String
    var format: String
    /// Where on the web the book came from. Its address is then its own, the
    /// same on every device, not one made from its title.
    var sourceURL: URL?
    /// The title that address is made from, where the one shown was tidied.
    var identity: String?
    var subtitle: String?
    var byline: String?
    var publisher: String?
    var published: String?
    var lang = "en"
    var dir = "ltr"
    var description: String?
    var subjects = ""
    var cover: Data?
    var sections: [SectionDraft] = []

    private func hash(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private func mode(_ chapters: [ImportedChapter]) -> String {
        if subjects.matches(#"(?i)\bnon[- ]?fiction\b"#) { return "nonfiction" }
        if subjects.matches(#"(?i)\b(fiction|novels?|fantasy|thriller|romance)\b"#) { return "fiction" }
        var dialogue = 0, evidence = 0, paragraphs = 0
        // PDFs are mostly letters, papers and reports, full of “quoted terms”.
        // Only a quoted sentence counts as speech there.
        let speech = format == "pdf" ? #"[“"][^”"<>]+[.,!?…—][”"]"# : #"[“"][^”"<>]{2,}[”"]"#
        for chapter in chapters {
            evidence += chapter.footnotes.count
            for block in chapter.blocks {
                if block.hasPrefix("<p>") {
                    paragraphs += 1
                    if block.visible.matches(speech) { dialogue += 1 }
                }
                if block.matches(#"<(?:table|h[234])\b|\[\d+\]|\(\w+,? (?:19|20)\d\d\)"#) { evidence += 1 }
            }
        }
        return dialogue >= 3 && Double(dialogue - evidence) > Double(paragraphs) * 0.12 ? "fiction" : "nonfiction"
    }

    private var author: String? { byline?.squashed.sub(#"(?i)^by\s+"#).nonempty }
    private var web: URL? {
        sourceURL.flatMap { ["http", "https"].contains($0.scheme?.lowercased()) ? Canonical.syncURL($0) : nil }
    }

    /// The same sections as one piece. A lone section, or one named after the
    /// document, needs no heading. Match articleFrom in share/lib/pdf-converter.js.
    func article(words: Int) throws -> ImportedArticle {
        let blocks = sections.flatMap { section -> [String] in
            let name = section.title.squashed
            let opening = section.blocks.first ?? ""
            let headed = sections.count == 1 || name.lowercased() == title.squashed.lowercased()
                || opening.hasPrefix("<h2>") && opening.visible.lowercased() == name.lowercased()
            return headed ? section.blocks : ["<h2>\(name.escaped)</h2>"] + section.blocks
        }
        guard !blocks.isEmpty else { throw BookImportError.empty }
        let name = title.squashed, author = author ?? subtitle
        // A file has no address of its own. One made from its text is the same
        // at every import, and never another document's.
        var slug = String(name.lowercased().sub("[^a-z0-9]+", "-").prefix(64)).sub("^-|-$")
        if slug.isEmpty { slug = "article" }
        let id = hash(try JSONEncoder().encode([name, author ?? "", blocks.joined()]))
        guard let url = web ?? URL(string: "https://read-with-spine.vercel.app/intake/\(slug)-\(id)") else {
            throw BookImportError.document
        }
        let site = web?.host()?.sub(#"^www\."#) ?? subtitle ?? "PDF"
        let opening = blocks.first { $0.hasPrefix("<p>") }?.visible ?? ""
        let excerpt = opening.count > 200 ? String(opening.prefix(200)).sub(#"\s+\S*$"#) + "…" : opening
        return ImportedArticle(url: url, title: name, byline: author, siteName: site, published: published.map(Self.longDate),
            lang: lang, dir: dir, excerpt: excerpt, words: words, blocks: blocks)
    }

    /// "2026-01-02" as "January 2, 2026", as articles give their dates. A date
    /// printed on a cover stays as it was printed.
    private static func longDate(_ text: String) -> String {
        guard text.matches(#"^\d{4}-\d\d-\d\d$"#), let date = try? Date(text, strategy: .iso8601.year().month().day()) else { return text }
        var style = Date.FormatStyle(date: .long, time: .omitted, locale: Locale(identifier: "en_US"))
        style.timeZone = .gmt
        return date.formatted(style)
    }

    func finish() throws -> ImportedBook {
        guard let url = web ?? URL(string: BookCanonical.url(title: identity ?? title, byline: author, sourceFormat: format)) else {
            throw BookImportError.document
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        var chapters: [ImportedChapter] = []
        for section in sections {
            var blocks: [String] = []
            var words = 0, bytes = 0, number = 0
            func flush() throws {
                guard !blocks.isEmpty else { return }
                let index = chapters.count
                let refs = Set(blocks.flatMap { $0.matches(of: /data-jump="(fn-\d+)"/).map { String($0.1) } })
                let notes = section.notes.filter { refs.contains($0.key) }
                // JS inserts fn-1, fn-2, ... in reading order, including beyond fn-9.
                let pairs = try notes.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map {
                    "\"\($0)\":" + String(decoding: try encoder.encode(notes[$0]), as: UTF8.self)
                }
                let json = "[" + String(decoding: try encoder.encode(blocks), as: UTF8.self) + ",{" + pairs.joined(separator: ",") + "}]"
                let chapter = ImportedChapter(id: String(format: "ch-%03d", index + 1), index: index,
                    title: section.title + (number == 0 ? "" : " (\(number + 1))"), part: section.part,
                    matter: section.matter ?? section.title.matter, words: words, blocks: blocks,
                    footnotes: notes, fingerprint: hash(Data(json.utf8)))
                guard try encoder.encode(chapter).count < 1_500_000 else { throw BookImportError.oversized }
                chapters.append(chapter)
                number += 1
                blocks = []
                words = 0
                bytes = 0
            }
            let parts = section.blocks.flatMap(\.paragraphChunks).map { ($0, $0.visible.wordCount) }
            var remaining = parts.reduce(0) { $0 + $1.1 }
            for (block, count) in parts {
                let size = try encoder.encode(block).count + 1
                let halfway = words + remaining > 10_000 && words >= remaining
                let heading = remaining >= 2_000 && block.hasPrefix("<h2>")
                if bytes + size > 1_350_000 || words >= 6_000 && (words + count > 10_000 || halfway || heading) {
                    try flush()
                }
                blocks.append(block)
                words += count
                remaining -= count
                bytes += size
            }
            try flush()
        }
        guard !chapters.isEmpty else { throw BookImportError.empty }
        return ImportedBook(url: url, title: title, subtitle: subtitle, byline: author, publisher: publisher,
            published: published, lang: lang, dir: dir, sourceFormat: format, bookMode: mode(chapters),
            coverData: cover, coverDataURL: cover?.jpegURL, description: description,
            words: chapters.reduce(0) { $0 + $1.words }, chapters: chapters)
    }
}

// Downsample during decoding. Only the newly encoded raster ever reaches WebKit.
private nonisolated func jpeg(_ data: Data, cover: Bool, budget: Int = 100_000) -> Data? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let type = CGImageSourceGetType(source) as String?,
          [UTType.jpeg, .png, .gif, .webP].contains(where: { $0.identifier == type }) else { return nil }
    for (size, quality) in cover ? [(420, 0.78), (350, 0.65), (260, 0.52)] : [(1200, 0.8), (900, 0.68), (600, 0.56)] {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: size]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { continue }
        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { continue }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        if CGImageDestinationFinalize(dest), output.length * 4 / 3 + 28 <= budget { return output as Data }
    }
    return nil
}

// MARK: - ZIP. No archive member is ever written to the filesystem.

private nonisolated final class BookArchive {
    private struct Member {
        let offset, packed, size, method, crc: Int
    }
    private let bytes: Data
    private var members: [String: Member] = [:]
    private var expanded = 0
    private var xmlBytes = 0
    private var xmlNodes = 0
    private var directory = 0

    // Bound all 64-bit fields before doing any offset arithmetic.
    private func integer(_ position: Int, _ width: Int = 4) throws -> Int {
        guard position >= 0, position <= bytes.count - width else { throw BookImportError.archive }
        var value: UInt64 = 0
        for i in (position..<(position + width)).reversed() { value = (value << 8) | UInt64(bytes[i]) }
        guard value <= UInt32.max else { throw BookImportError.archive }
        return Int(value)
    }

    init(_ url: URL) throws {
        bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        let fail = BookImportError.archive
        var end = bytes.count - 22
        let minimum = max(0, bytes.count - 65_557)
        while end >= minimum {
            if try integer(end) == 0x06054b50, try integer(end + 20, 2) + end + 22 == bytes.count { break }
            end -= 1
        }
        guard end >= minimum, try integer(end + 4) == 0 else { throw fail }
        var count = try integer(end + 10, 2)
        directory = try integer(end + 16)
        if end >= 20, try integer(end - 20) == 0x07064b50 {
            let record = try integer(end - 12, 8)
            guard record + 56 <= end - 20, try integer(record) == 0x06064b50,
                  try integer(record + 16, 8) == 0 else { throw fail }
            count = try integer(record + 32, 8)
            directory = try integer(record + 48, 8)
            end = record
        }
        guard count <= 50_000 else { throw fail }
        var pos = directory
        for _ in 0..<count {
            guard pos + 46 <= end, try integer(pos) == 0x02014b50, try integer(pos + 8, 2) & 1 == 0 else { throw fail }
            let start = pos + 46
            var extra = try start + integer(pos + 28, 2)
            let stop = try extra + integer(pos + 30, 2)
            let next = try stop + integer(pos + 32, 2)
            guard next <= end, let path = String(data: bytes[start..<extra], encoding: .utf8),
                  !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0"),
                  !path.contains(":"), !path.split(separator: "/").contains(".."), members[path] == nil else { throw fail }
            var size = try integer(pos + 24), packed = try integer(pos + 20), offset = try integer(pos + 42)
            while extra + 4 <= stop {
                let limit = try extra + 4 + integer(extra + 2, 2)
                guard limit <= stop else { throw fail }
                if try integer(extra, 2) == 1 {
                    var cursor = extra + 4
                    func expand(_ field: inout Int) throws {
                        guard field == 0xffff_ffff else { return }
                        guard cursor + 8 <= limit else { throw fail }
                        field = try integer(cursor, 8)
                        cursor += 8
                    }
                    try expand(&size)
                    try expand(&packed)
                    try expand(&offset)
                    break
                }
                extra = limit
            }
            members[path] = try Member(offset: offset, packed: packed, size: size,
                                       method: integer(pos + 10, 2), crc: integer(pos + 16))
            pos = next
        }
    }

    func read(_ path: String) throws -> Data {
        guard let entry = members[path] else { throw BookImportError.archive }
        expanded += entry.size
        guard entry.size <= 64_000_000, expanded <= 512_000_000 else { throw BookImportError.oversized }
        let pos = entry.offset
        guard pos + 30 <= directory, try integer(pos) == 0x04034b50,
              try integer(pos + 6, 2) & 1 == 0, try integer(pos + 8, 2) == entry.method else { throw BookImportError.archive }
        let nameEnd = try pos + 30 + integer(pos + 26, 2)
        let start = try nameEnd + integer(pos + 28, 2)
        guard start + entry.packed <= directory, String(data: bytes[(pos + 30)..<nameEnd], encoding: .utf8) == path else {
            throw BookImportError.archive
        }
        let data: Data
        switch entry.method {
        case 0:
            guard entry.packed == entry.size else { throw BookImportError.archive }
            data = bytes.subdata(in: start..<(start + entry.size))
        case 8:
            var stream = z_stream()
            guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                throw BookImportError.archive
            }
            defer { inflateEnd(&stream) }
            var output = Data(count: entry.size + 1)
            let status = bytes.withUnsafeBytes { input in
                output.withUnsafeMutableBytes { buffer in
                    stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress?.advanced(by: start))
                    stream.avail_in = uInt(entry.packed)
                    stream.next_out = buffer.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(buffer.count)
                    return inflate(&stream, Z_FINISH)
                }
            }
            guard status == Z_STREAM_END, stream.total_out == entry.size, stream.total_in == entry.packed else {
                throw BookImportError.archive
            }
            output.removeLast()
            data = output
        default: throw BookImportError.archive
        }
        let checksum = data.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
        guard checksum == entry.crc else { throw BookImportError.archive }
        return data
    }

    func xml(_ path: String) throws -> BookNode {
        // Unlike raster data, the cross-file note index retains parsed trees.
        // Bound their combined size, even for a ZIP of many small documents.
        xmlBytes += members[path]?.size ?? 0
        guard xmlBytes <= 48_000_000 else { throw BookImportError.oversized }
        return try BookXML.parse(read(path), totalNodes: &xmlNodes)
    }
}

/// Resolve only local EPUB references. Permit ../ between sibling directories,
/// never above the archive root or into a URL scheme.
private nonisolated struct BookTarget {
    let path, id: String
    init?(_ base: String, _ href: String) {
        let pair = href.components(separatedBy: "#")
        guard !href.isEmpty, let file = pair[0].components(separatedBy: "?")[0].removingPercentEncoding,
              !file.hasPrefix("/"), !file.contains(":"), !file.contains("\\"), !file.contains("\0") else { return nil }
        var parts = base.split(separator: "/").map(String.init)
        if !file.isEmpty {
            _ = parts.popLast()
            for part in file.split(separator: "/") where part != "." {
                if part == ".." {
                    guard parts.popLast() != nil else { return nil }
                } else { parts.append(String(part)) }
            }
        }
        path = parts.joined(separator: "/")
        id = pair.count > 1 ? pair[1].removingPercentEncoding ?? "" : ""
    }
}

// MARK: - EPUB metadata, navigation and XHTML

private nonisolated final class BookNode {
    let tag: String
    let attrs: [String: String]
    weak var parent: BookNode?
    var children: [BookNode] = []
    var text = ""
    var hidden = false

    init(_ tag: String, _ attributes: [String: String] = [:]) {
        self.tag = tag
        attrs = attributes
    }
    subscript(_ key: String) -> String { attrs[key] ?? "" }
    var id: String { attrs["id"] ?? attrs["xml:id"] ?? self["name"] }
    var types: String { self["epub:type"] + " " + self["role"] + " " + self["class"] }
    var imageRef: String { attrs["src"] ?? attrs["xlink:href"] ?? self["href"] }
    var plain: String {
        if tag == "#text" { return text }
        let value = children.map(\.plain).joined()
        return ["p", "li", "div", "br", "h1", "h2", "h3", "h4", "td", "th"].contains(tag) ? value + " " : value
    }
    var label: String { plain.squashed }
    func elements(_ name: String? = nil) -> [BookNode] {
        var result: [BookNode] = []
        func visit(_ node: BookNode) {
            if name == nil || node.tag == name { result.append(node) }
            for child in node.children where child.tag != "#text" { visit(child) }
        }
        visit(self)
        return result
    }
    func first(_ name: String) -> BookNode? {
        if tag == name { return self }
        for child in children {
            if let match = child.first(name) { return match }
        }
        return nil
    }
}

/// The named characters of HTML 4 and XHTML 1, which XML does not know. Books
/// use them for accents, currency and maths, from a DTD Spine never loads.
private nonisolated enum HTMLEntities {
    /// U+00A0 to U+00FF, in order.
    private static let latin = """
        nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2
        sup3 acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave Aacute Acirc
        Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve
        Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig agrave aacute
        acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml eth ntilde
        ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml
        """
    private static let others = """
        OElig:152 oelig:153 Scaron:160 scaron:161 Yuml:178 fnof:192 circ:2C6 tilde:2DC Alpha:391 Beta:392
        Gamma:393 Delta:394 Epsilon:395 Zeta:396 Eta:397 Theta:398 Iota:399 Kappa:39A Lambda:39B Mu:39C
        Nu:39D Xi:39E Omicron:39F Pi:3A0 Rho:3A1 Sigma:3A3 Tau:3A4 Upsilon:3A5 Phi:3A6 Chi:3A7 Psi:3A8
        Omega:3A9 alpha:3B1 beta:3B2 gamma:3B3 delta:3B4 epsilon:3B5 zeta:3B6 eta:3B7 theta:3B8 iota:3B9
        kappa:3BA lambda:3BB mu:3BC nu:3BD xi:3BE omicron:3BF pi:3C0 rho:3C1 sigmaf:3C2 sigma:3C3 tau:3C4
        upsilon:3C5 phi:3C6 chi:3C7 psi:3C8 omega:3C9 thetasym:3D1 upsih:3D2 piv:3D6 ensp:2002 emsp:2003
        thinsp:2009 zwnj:200C zwj:200D lrm:200E rlm:200F ndash:2013 mdash:2014 lsquo:2018 rsquo:2019
        sbquo:201A ldquo:201C rdquo:201D bdquo:201E dagger:2020 Dagger:2021 bull:2022 hellip:2026
        permil:2030 prime:2032 Prime:2033 lsaquo:2039 rsaquo:203A oline:203E frasl:2044 euro:20AC image:2111
        weierp:2118 real:211C trade:2122 alefsym:2135 larr:2190 uarr:2191 rarr:2192 darr:2193 harr:2194
        crarr:21B5 lArr:21D0 uArr:21D1 rArr:21D2 dArr:21D3 hArr:21D4 forall:2200 part:2202 exist:2203
        empty:2205 nabla:2207 isin:2208 notin:2209 ni:220B prod:220F sum:2211 minus:2212 lowast:2217
        radic:221A prop:221D infin:221E ang:2220 and:2227 or:2228 cap:2229 cup:222A int:222B there4:2234
        sim:223C cong:2245 asymp:2248 ne:2260 equiv:2261 le:2264 ge:2265 sub:2282 sup:2283 nsub:2284
        sube:2286 supe:2287 oplus:2295 otimes:2297 perp:22A5 sdot:22C5 lceil:2308 rceil:2309 lfloor:230A
        rfloor:230B lang:2329 rang:232A loz:25CA spades:2660 clubs:2663 hearts:2665 diams:2666
        """
    private static let xml: Set<String> = ["amp", "lt", "gt", "quot", "apos"]
    private static let named: [String: String] = {
        var table: [String: String] = [:]
        for (offset, name) in latin.split(whereSeparator: \.isWhitespace).enumerated() {
            table[String(name)] = String(UnicodeScalar(UInt8(160 + offset)))
        }
        for entry in others.split(whereSeparator: \.isWhitespace) {
            let pair = entry.split(separator: ":")
            table[String(pair[0])] = UInt32(pair[1], radix: 16).flatMap(UnicodeScalar.init).map { String($0) }
        }
        // The importer reads a no-break space as a space, and drops soft hyphens.
        table["nbsp"] = " "
        table["shy"] = ""
        return table
    }()

    /// Replaces each name in text and attribute values with its character, in one pass.
    /// A name Spine does not know stays as text: the parser would drop it, or refuse the
    /// whole book. XML's own names and numbers are left for the parser.
    static func decode(_ source: String) -> Data {
        var source = source
        return source.withUTF8 { bytes in
            var result = Data(capacity: bytes.count)
            var copied = 0, index = 0
            var inTag = false
            var quote: UInt8?
            while index < bytes.count {
                let byte = bytes[index]
                switch byte {
                case UInt8(ascii: "<") where !inTag:
                    if let end = literalEnd(bytes, from: index) { index = end; continue }
                    inTag = true
                case UInt8(ascii: ">") where quote == nil:
                    inTag = false
                case UInt8(ascii: "\""), UInt8(ascii: "'"):
                    if inTag { quote = quote == nil ? byte : quote == byte ? nil : quote }
                case UInt8(ascii: "&") where !inTag || quote != nil:
                    var end = index + 1
                    while end < bytes.count, bytes[end] >= 0x80 || isName(UnicodeScalar(bytes[end])) { end += 1 }
                    guard end > index + 1, end < bytes.count, bytes[end] == UInt8(ascii: ";") else { break }
                    let name = String(decoding: bytes[(index + 1)..<end], as: UTF8.self)
                    guard name.unicodeScalars.allSatisfy(isName) else { break }
                    if !xml.contains(name) {
                        result.append(contentsOf: bytes[copied..<index])
                        result.append(contentsOf: (named[name] ?? "&amp;\(name);").utf8)
                        copied = end + 1
                    }
                    index = end
                default: break
                }
                index += 1
            }
            result.append(contentsOf: bytes[copied...])
            return result
        }
    }

    /// The characters XML allows in a name. Stopping short of one leaves the parser a
    /// reference it drops or refuses.
    private static func isName(_ scalar: UnicodeScalar) -> Bool {
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9", "-", ".", "_", ":", "\u{B7}", "\u{C0}"..."\u{D6}", "\u{D8}"..."\u{F6}",
             "\u{F8}"..."\u{37D}", "\u{37F}"..."\u{1FFF}", "\u{200C}"..."\u{200D}", "\u{203F}"..."\u{2040}",
             "\u{2070}"..."\u{218F}", "\u{2C00}"..."\u{2FEF}", "\u{3001}"..."\u{D7FF}", "\u{F900}"..."\u{FDCF}",
             "\u{FDF0}"..."\u{FFFD}", "\u{10000}"..."\u{EFFFF}": true
        default: false
        }
    }

    /// Where the comment, CDATA section, processing instruction or doctype at `start` ends.
    /// "&eacute;" means nothing inside one, and a quote or ">" there closes nothing outside it.
    private static func literalEnd(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int) -> Int? {
        func starts(_ text: StaticString, at index: Int) -> Bool {
            index + text.utf8CodeUnitCount <= bytes.count
                && memcmp(bytes.baseAddress! + index, text.utf8Start, text.utf8CodeUnitCount) == 0
        }
        func end(of close: StaticString, after index: Int) -> Int {
            var index = index
            while index < bytes.count, !starts(close, at: index) { index += 1 }
            return min(index + close.utf8CodeUnitCount, bytes.count)
        }
        if starts("<!--", at: start) { return end(of: "-->", after: start + 4) }
        if starts("<![CDATA[", at: start) { return end(of: "]]>", after: start + 9) }
        if starts("<?", at: start) { return end(of: "?>", after: start + 2) }
        guard starts("<!", at: start) else { return nil }
        // A doctype can hold declarations of its own, each with quotes and comments.
        var index = start + 2, depth = 1
        while index < bytes.count, depth > 0 {
            switch bytes[index] {
            case UInt8(ascii: "\""): index = end(of: "\"", after: index + 1)
            case UInt8(ascii: "'"): index = end(of: "'", after: index + 1)
            case UInt8(ascii: "<"):
                if starts("<!--", at: index) {
                    index = end(of: "-->", after: index + 4)
                } else if starts("<?", at: index) {
                    index = end(of: "?>", after: index + 2)
                } else {
                    depth += 1
                    index += 1
                }
            case UInt8(ascii: ">"):
                depth -= 1
                index += 1
            default: index += 1
            }
        }
        return index
    }
}

private nonisolated final class BookXML: NSObject, XMLParserDelegate {
    // clean-policy.js DROP. Keep metadata's meta element for EPUB 2 covers.
    private static let drop: Set<String> = [
        "script", "style", "template", "noscript", "iframe", "frame", "frameset", "object", "embed",
        "math", "link", "base", "form", "input", "button", "select", "textarea", "canvas", "dialog",
        "audio", "source", "track"
    ]
    private var stack = [BookNode("root")]
    private var skipping = 0
    private var nodes = 0

    static func parse(_ bytes: Data, totalNodes: inout Int) throws -> BookNode {
        let encoding: String.Encoding = bytes.starts(with: [255, 254]) || bytes.starts(with: [254, 255]) ? .utf16 : .utf8
        guard var source = String(data: bytes, encoding: encoding), !source.contains("<!ENTITY") else {
            throw BookImportError.archive
        }
        source = source.sub(#"^\s*<\?xml[^>]*\?>"#)
        let delegate = BookXML()
        let parser = XMLParser(data: HTMLEntities.decode(source))
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = delegate
        guard parser.parse(), delegate.stack.count == 1 else { throw BookImportError.archive }
        totalNodes += delegate.nodes
        guard totalNodes <= 500_000 else { throw BookImportError.oversized }
        return delegate.stack[0]
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        let tag = elementName.lowercased().components(separatedBy: ":").last ?? ""
        if skipping > 0 || Self.drop.contains(tag) { skipping += 1; return }
        nodes += 1
        guard stack.count < 100, nodes <= 250_000 else { parser.abortParsing(); return }
        let node = BookNode(tag, attributeDict)
        node.parent = stack.last
        stack.last?.children.append(node)
        stack.append(node)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if skipping > 0 { skipping -= 1 } else if stack.count > 1 { stack.removeLast() }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard skipping == 0, let parent = stack.last else { return }
        if let last = parent.children.last, last.tag == "#text" { last.text += string; return }
        let node = BookNode("#text")
        node.text = string
        parent.children.append(node)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        self.parser(parser, foundCharacters: String(decoding: CDATABlock, as: UTF8.self))
    }
}

private nonisolated struct ContentsRow {
    let target: BookTarget
    let title: String
    let parent: String?
    let divider: Bool

    static func read(_ archive: BookArchive, path: String, ncx: Bool) throws -> [ContentsRow] {
        let doc = try archive.xml(path)
        let navs = doc.elements("nav")
        let nav = navs.first { $0.types.matches(#"\btoc\b"#) } ?? navs.first
        let root = ncx ? doc.first("navmap") : nav?.first("ol")
        var rows: [ContentsRow] = []
        func visit(_ node: BookNode, parent: String?) {
            let link = node.children.first { $0.tag == (ncx ? "content" : "a") }
            let name = ncx ? node.first("navlabel") : link ?? node.children.first { $0.tag == "span" }
            let title = name?.label.nonempty ?? ""
            let children = ncx ? node.children.filter { $0.tag == "navpoint" } :
                node.children.filter { $0.tag == "ol" }.flatMap { $0.children.filter { $0.tag == "li" } }
            if let link, let target = BookTarget(path, link[ncx ? "src" : "href"]), !title.isEmpty {
                rows.append(ContentsRow(target: target, title: title, parent: parent, divider: !children.isEmpty))
            }
            for child in children { visit(child, parent: title.nonempty ?? parent) }
        }
        for child in root?.children ?? [] where child.tag == (ncx ? "navpoint" : "li") { visit(child, parent: nil) }
        return rows
    }
}

private nonisolated final class EPUBPage {
    let path, title, types: String
    let body: BookNode
    let rows: [ContentsRow]
    let standalone, notes: Bool
    var anchors: [String: BookNode] = [:]
    var links: [ObjectIdentifier: (ObjectIdentifier, ImportedFootnote)] = [:]

    init(_ path: String, doc: BookNode, rows: [ContentsRow]) {
        self.path = path
        self.rows = rows
        body = doc.first("body") ?? doc
        types = body["epub:type"] + " " + (body.first("section")?["epub:type"] ?? "")
        let elements = body.elements()
        let heading = elements.first { ["h1", "h2", "h3", "h4"].contains($0.tag) && !$0.label.isEmpty }
        title = rows.first?.title ?? heading?.label ?? doc.first("title")?.label.nonempty ??
            URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        standalone = path.matches(#"(?i)(^|[_/.-])(footnote|endnote|fn)([-_ ][^/]*|\d*)\.x?html?$"#)
            || body.types.matches(#"(?i)\b(footnote|endnote|rearnote)\b"#) || title.matches(#"(?i)^footnote\s*\d*$"#)
        notes = standalone || title.matches(#"(?i)^(notes|endnotes|footnotes)\b"#) ||
            body.types.matches(#"(?i)\b(footnotes|endnotes|rearnotes)\b"#) ||
            path.matches(#"(?i)(^|[_/.-])(notes|endnotes|footnotes|nts)(_r\d+)?\.x?html?$"#)
        for element in elements {
            if !element.id.isEmpty { anchors[element.id] = element }
            if !["a", "sup"].contains(element.tag), element.types.matches(#"(?i)\b(footnote|endnote|rearnote)\b"#) {
                element.hidden = true
            }
        }
    }

    func resolve(_ pages: [String: EPUBPage]) {
        guard !notes else { return }
        for link in body.elements("a") {
            guard let ref = BookTarget(path, link["href"]), let dest = pages[ref.path],
                  let anchor = dest.anchors[ref.id] ?? (dest.standalone ? dest.body : nil) else { continue }
            var cursor: BookNode? = anchor
            var container: BookNode?, marked: BookNode?
            while let node = cursor {
                if container == nil, ["p", "li", "aside", "dt", "dd"].contains(node.tag) { container = node }
                if node.hidden { marked = node; break }
                if node.types.matches(#"(?i)\b(footnotes|endnotes|rearnotes)\b"#), let container { marked = container; break }
                cursor = node.parent
            }
            let node = marked ?? container ?? anchor
            guard node !== body, node !== link,
                  dest.notes || marked != nil || link.types.contains("noteref")
                    || ref.id.matches(#"(?i)^(fn|(foot|end)?note)[-_]?\d+"#) else { continue }
            let label = link.label.sub(#"^\[|\]$"#).nonempty ?? "*"
            var text = node.label
            if let prefix = node.first("a")?.label.nonempty, text.hasPrefix(prefix),
               prefix.matches(#"^[\s\d.*†‡↩←↑()\[\]-]+$"#) {
                text = String(text.dropFirst(prefix.count)).squashed
            }
            guard !text.isEmpty, text != label else { continue }
            node.hidden = true
            links[ObjectIdentifier(link)] = (ObjectIdentifier(node), ImportedFootnote(label: label, text: text))
        }
    }

    var skip: Bool {
        standalone || path.matches(#"(?i)(^|[_/.-])(cover|cvi|cop|copyright|half[-_]?title|title[-_]?page|tp|toc|contents|next-reads|also_by|about_the_publisher)(_r\d+)?\.x?html?$"#)
            || title.matches(#"(?i)^(front cover|cover|copyright|half[ -]?title( page)?|title ?page|(table of )?contents|about the publisher|other books by\b.*|also by\b.*|next reads?)$"#)
            || types.matches(#"\b(cover|copyright-page|halftitlepage|titlepage|toc)\b"#)
    }

    var divider: Bool {
        guard body.label.wordCount < 80 else { return false }
        let part = #"(?i)^(part|book|section)\s+([ivxlcdm]+|\d+|one|two|three|four|five|six|seven|eight|nine|ten)\b"#
        return rows.first?.divider == true || title.matches(part) || body.label.matches(part)
            || types.matches(#"\bpart\b"#) || path.matches(#"(?i)(^|[_/.-])(part|section|p)[-_]?\d+"#)
    }

    /// Rebuild from a closed list. No source tag, class, event handler, URL
    /// scheme or style can enter the reader by copying a fragment verbatim.
    func render(_ archive: BookArchive, part: String?, decorative: Set<String>,
                introduction: SectionDraft? = nil) -> [SectionDraft] {
        var budget = 1_100_000
        let limit = min(260_000, max(20_000, budget / max(1, body.elements("img").count)))
        let matter = types.contains("backmatter") ? "back" : types.contains("frontmatter") ? "front" : title.matter
        var section = SectionDraft(title: title, part: part, matter: matter == "body" ? part?.matter : matter)
        section.notes = introduction?.notes ?? [:]
        var groups: [SectionDraft] = []
        var ids: [ObjectIdentifier: String] = [:]
        let allowed: Set<String> = ["p", "h2", "h3", "h4", "ul", "ol", "li", "blockquote", "pre", "code",
            "figure", "figcaption", "table", "caption", "tbody", "tr", "td", "th", "em", "strong", "s",
            "sup", "sub", "mark", "small", "q", "abbr"]
        let aliases = ["h1": "h2", "h5": "h4", "h6": "h4", "i": "em", "b": "strong", "strike": "s"]
        func html(_ node: BookNode) -> String {
            if node.hidden { return "" }
            let tag = aliases[node.tag] ?? node.tag
            switch tag {
            case "#text": return node.text.escaped
            case "head", "svg", "meta", "nav", "title": return ""
            case "hr", "br": return "<\(tag)>"
            case "img", "image":
                guard budget > 100, let target = BookTarget(path, node.imageRef),
                      !node["alt"].isEmpty || (node["role"] != "presentation" && !decorative.contains(target.path)),
                      let data = try? archive.read(target.path),
                      let image = jpeg(data, cover: false, budget: min(limit, budget)) else { return "" }
                let src = image.jpegURL
                budget -= src.utf8.count
                return "<img src=\"\(src)\" alt=\"\(node["alt"].escaped)\" loading=\"lazy\">"
            default: break
            }
            if let (target, note) = links[ObjectIdentifier(node)] {
                let key = ids[target] ?? "fn-\(section.notes.count + 1)"
                ids[target] = key
                section.notes[key] = note
                return "<sup class=\"fn\"><a href=\"#\(key)\" class=\"jump\" data-jump=\"\(key)\">\(note.label.escaped)</a></sup>"
            }
            let content = node.children.map(html).joined()
            if tag == "a", node["href"].matches(#"(?i)^(https?://|mailto:)"#) {
                return "<a href=\"\(node["href"].escaped)\">\(content)</a>"
            }
            guard allowed.contains(tag), !(tag == "sup" && content.contains("<sup class=\"fn\">")) else { return content }
            var attributes = ""
            for key in tag == "ol" ? ["start"] : ["td", "th"].contains(tag) ? ["colspan", "rowspan"] : [] {
                if node[key].matches(#"^\d{1,5}$"#) { attributes += " \(key)=\"\(node[key])\"" }
            }
            return "<\(tag)\(attributes)>\(content)</\(tag)>"
        }
        let wrappers: Set<String> = ["root", "html", "body", "article", "main", "section", "div", "aside", "header", "footer"]
        let blocks: Set<String> = ["p", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "ul", "ol", "pre", "hr", "figure", "table", "img"]
        func append(_ value: String) {
            guard !value.visible.isEmpty || value.contains("<img ") || value.contains("<hr>") else { return }
            if section.blocks.isEmpty, value.matches("^<h[234]>"), value.visible.lowercased() == section.title.lowercased() { return }
            section.blocks.append(value)
        }
        func visit(_ node: BookNode) {
            if node.hidden { return }
            if !node.id.isEmpty, let row = rows.dropFirst().first(where: {
                !$0.divider && $0.target.id == node.id && $0.parent == rows.first?.parent
            }) {
                if !section.blocks.isEmpty { groups.append(section) }
                section = SectionDraft(title: row.title, part: row.parent ?? part, matter: matter)
                ids = [:]
            }
            guard wrappers.contains(node.tag) else { append(html(node)); return }
            var inline = ""
            func flush() {
                if !inline.isEmpty { append("<p>\(inline)</p>"); inline = "" }
            }
            for child in node.children {
                if wrappers.contains(child.tag) || blocks.contains(child.tag) { flush(); visit(child) }
                else { inline += html(child) }
            }
            flush()
        }
        visit(body)
        if !section.blocks.isEmpty { groups.append(section) }
        if notes { groups.removeAll { $0.blocks.allSatisfy { $0.matches("^<h[234]>") } } }
        if let introduction, !groups.isEmpty { groups[0].blocks.insert(contentsOf: introduction.blocks, at: 0) }
        return groups
    }
}

private nonisolated extension BookImporter {
    static func importEPUB(_ url: URL, fallback: String) throws -> ImportedBook {
        let archive = try BookArchive(url)
        guard let root = try archive.xml("META-INF/container.xml").first("rootfile"),
              let opf = BookTarget("", root["full-path"])?.path else { throw BookImportError.archive }
        let package = try archive.xml(opf)
        guard let manifest = package.first("manifest"), let spine = package.first("spine") else { throw BookImportError.archive }
        let metadata = package.first("metadata")
        func fields(_ name: String) -> [String] { metadata?.elements(name).compactMap { $0.label.nonempty } ?? [] }
        let titles = fields("title")
        var book = BookDraft(title: titles.first ?? fallback, format: "epub", subtitle: titles.dropFirst().first,
            byline: fields("creator").joined(separator: ", "), publisher: fields("publisher").first,
            published: fields("date").first, lang: fields("language").first ?? "en",
            dir: spine["page-progression-direction"] == "rtl" ? "rtl" : "ltr",
            description: fields("description").first?.visible, subjects: fields("subject").joined(separator: " "))
        let items = manifest.elements("item")
        var paths: [String: String] = [:]
        for item in items { paths[item.id] = BookTarget(opf, item["href"])?.path }
        let order = spine.elements("itemref").compactMap { paths[$0["idref"]] }
        func property(_ token: String) -> String? {
            items.first { $0["properties"].split(whereSeparator: \.isWhitespace).contains(Substring(token)) }.flatMap { paths[$0.id] }
        }
        let nav = property("nav")
        let ncx = paths[spine["toc"]] ?? items.first { $0["media-type"] == "application/x-dtbncx+xml" }.flatMap { paths[$0.id] }
        var rows: [ContentsRow] = []
        if let nav { rows = (try? ContentsRow.read(archive, path: nav, ncx: false)) ?? [] }
        if rows.isEmpty, let ncx { rows = (try? ContentsRow.read(archive, path: ncx, ncx: true)) ?? [] }
        let byFile = Dictionary(grouping: rows, by: { $0.target.path })
        var pages: [String: EPUBPage] = [:]
        var frequency: [String: Int] = [:]
        for item in items {
            guard let path = paths[item.id], path != nav, pages[path] == nil,
                  item["media-type"].contains("html") || path.matches(#"(?i)\.x?html?$"#) else { continue }
            let page = try EPUBPage(path, doc: archive.xml(path), rows: byFile[path] ?? [])
            pages[path] = page
            let images = Set(page.body.elements("img").compactMap { BookTarget(path, $0.imageRef)?.path })
            for image in images { frequency[image, default: 0] += 1 }
        }
        let decorative = Set(frequency.filter { $0.value >= 5 }.keys)
        let coverID = metadata?.elements("meta").first { $0["name"] == "cover" }?["content"]
        var cover = property("cover-image") ?? coverID.flatMap { paths[$0] } ?? items.first {
            $0["media-type"].hasPrefix("image/") && $0["href"].lowercased().contains("cover")
        }.flatMap { paths[$0.id] }
        if let page = (cover ?? order.first).flatMap({ pages[$0] }),
           cover != nil || page.body.label.isEmpty || page.title.lowercased().contains("cover"),
           let image = page.body.first("img") ?? page.body.first("image") {
            cover = BookTarget(page.path, image.imageRef)?.path
        }
        if let cover, let data = try? archive.read(cover) { book.cover = jpeg(data, cover: true) }
        for page in pages.values { page.resolve(pages) }
        var part: String?
        var introduction: SectionDraft?
        for path in order {
            guard let page = pages[path], !page.skip else { continue }
            if page.body.label.isEmpty, path == order.first, book.cover != nil { continue }
            if page.divider {
                part = page.rows.first?.title ?? page.body.label.nonempty ?? page.title
                if page.body.label.wordCount > 15 {
                    introduction = page.render(archive, part: part, decorative: decorative, introduction: introduction).first
                }
                continue
            }
            if page.title.matter != "body" || page.title.lowercased().hasPrefix("conclusion") ||
                page.types.matches(#"\b(frontmatter|backmatter)\b"#) { part = nil }
            let groups = page.render(archive, part: page.rows.first?.parent ?? part, decorative: decorative, introduction: introduction)
            if !groups.isEmpty { introduction = nil }
            book.sections += groups
        }
        return try book.finish()
    }
}

// MARK: - PDF

/// Text travels as runs, so a link keeps its extent while lines are cut,
/// joined and dehyphenated.
private nonisolated struct BookRun {
    var text: String
    var href: String?
}

private nonisolated extension [BookRun] {
    var plain: String { map(\.text).joined() }
    var html: String {
        filter { !$0.text.isEmpty }.map { run in
            run.href.map { "<a href=\"\($0.escaped)\">\(run.text.escaped)</a>" } ?? run.text.escaped
        }.joined()
    }

    mutating func add(_ text: String, _ href: String?) {
        if let last = indices.last, self[last].href == href { self[last].text += text }
        else if !text.isEmpty { append(BookRun(text: text, href: href)) }
    }

    /// Adds the next piece of a sentence: after a space, or none before
    /// punctuation, or without the hyphen that only broke the line.
    mutating func join(_ added: [BookRun]) {
        guard let last = indices.last, let first = added.first else { return append(contentsOf: added) }
        let before = String(self[last].text.suffix(60))
        if before.hasSuffix("\u{ad}") { self[last].text.removeLast() }
        else if before.matches(#"\p{L}-$"#), first.text.first?.isLowercase == true {
            let keep = before.matches(#"(?i)(\b(well|self|long|short|non|full|real|high|low|cross|pre|post|multi|co|state|up|two|three|first|second|third|risk|year)|-\w+)-$"#)
            if !keep { self[last].text.removeLast() }
        } else if !before.matches(#"[(\[/“‘]$"#), !added.plain.matches(#"^[,.:;!?%)\]](?!\w)"#) {
            add(" ", self[last].href == first.href ? first.href : nil)
        }
        for run in added { add(run.text, run.href) }
    }

    func dropping(_ count: Int) -> [BookRun] {
        var left = count
        return compactMap { run in
            let text = String(run.text.dropFirst(left))
            left = Swift.max(0, left - run.text.count)
            return text.isEmpty ? nil : BookRun(text: text, href: run.href)
        }
    }
}

private nonisolated struct BookLine {
    let page: Int
    let runs: [BookRun]
    let text: String
    let size: CGFloat
    let bold: Bool
    let bounds: CGRect
    let margin: String?
    /// Wide gaps part it into cells, so it is no heading.
    var parted = false
    /// Cut from a line PDFKit made of several, so out of order.
    var loose = false
    var level = 0

    var runningKey: String? { margin.map { $0 + text.lowercased().sub(#"\d+"#, "#") } }
    var numbered: Bool { text.matches(#"(?i)^(chapter\s+([ivxlcdm]+|\d+)\b|\d{1,2}\.\s+[a-z])"#) }
    var pageNumber: Bool { text.matches(#"(?i)^(page\s*)?[-–—]?\s*\d{1,5}(\s*(of|/)\s*\d+)?\s*[-–—]?$"#) }
    var ended: Bool { text.matches(#"[.!?:;…]["”'’)\]]*$"#) }

    static func read(_ page: PDFPage, index: Int) -> [BookLine] {
        guard let rich = page.attributedString else { return [] }
        let string = rich.string as NSString
        let box = page.bounds(for: .mediaBox)
        let links = links(on: page)
        var pieces: [BookLine] = []
        var start = 0
        while start < rich.length {
            let range = string.lineRange(for: NSRange(location: start, length: 0))
            start = NSMaxRange(range)
            guard !string.substring(with: range).squashed.isEmpty else { continue }
            var font: UIFont?
            var longest = 0
            rich.enumerateAttribute(.font, in: range) { value, run, _ in
                if run.length > longest, let candidate = value as? UIFont { font = candidate; longest = run.length }
            }
            let points = font?.pointSize ?? 12
            let selection = page.selection(for: range)
            var parts = [(range: range, bounds: selection?.bounds(for: page) ?? .zero)]
            // Around a gap, PDFKit can give words from two or three lines as one.
            if let selection, parts[0].bounds.height > points * 1.9 {
                let split = selection.selectionsByLine().flatMap { line in
                    (0..<line.numberOfTextRanges(on: page)).map { line.range(at: $0, on: page) }
                }
                if split.count > 1 { parts = split.map { ($0, page.selection(for: $0)?.bounds(for: page) ?? .zero) } }
            }
            for (range, rect) in parts {
                let runs = runs(string, range, rect, points, page, links)
                guard !runs.isEmpty else { continue }
                let top = box.maxY - rect.midY
                let margin = rect.isEmpty ? nil : top < box.height * 0.12 ? "top" : top > box.height * 0.88 ? "bottom" : nil
                pieces.append(BookLine(page: index, runs: runs, text: runs.plain, size: points.rounded(),
                    bold: font?.fontDescriptor.symbolicTraits.contains(.traitBold) == true, bounds: rect, margin: margin, loose: parts.count > 1))
            }
        }
        return rows(pieces)
    }

    /// Where each web link is on the page. One link over two lines has a
    /// rectangle for each.
    private static func links(on page: PDFPage) -> [(area: CGRect, href: String)] {
        let kind = PDFAnnotationSubtype.link.rawValue.sub("^/")
        return page.annotations.flatMap { note -> [(area: CGRect, href: String)] in
            guard note.type?.sub("^/") == kind, let url = note.url ?? (note.action as? PDFActionURL)?.url,
                  var parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
                  ["http", "https"].contains(parts.scheme?.lowercased()), parts.host?.isEmpty == false,
                  parts.user == nil, parts.password == nil else { return [] }
            if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
            guard let href = parts.string else { return [] }
            let corners = (note.quadrilateralPoints ?? []).map(\.cgPointValue)
            let quads = stride(from: 0, to: corners.count - corners.count % 4, by: 4).map { i in
                corners[i..<(i + 4)].reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
                    .offsetBy(dx: note.bounds.minX, dy: note.bounds.minY)
            }.filter { !$0.isEmpty && note.bounds.insetBy(dx: -2, dy: -2).contains($0) }
            return (quads.isEmpty ? [note.bounds] : quads).map { ($0, href) }
        }
    }

    private static func runs(_ string: NSString, _ range: NSRange, _ rect: CGRect, _ size: CGFloat,
                             _ page: PDFPage, _ links: [(area: CGRect, href: String)]) -> [BookRun] {
        func bounds(_ range: NSRange) -> CGRect { page.selection(for: range)?.bounds(for: page) ?? .zero }
        // PDFKit writes any gap as one space. Before punctuation, a wide one is
        // something left out, not the space some languages put there.
        var gaps = IndexSet()
        for match in Self.spacedMark.matches(in: string as String, range: range) {
            let before = bounds(NSRange(location: match.range.location, length: 1))
            let mark = bounds(NSRange(location: NSMaxRange(match.range) - 1, length: 1))
            if mark.minX - before.maxX > size * 0.6 { gaps.insert(integersIn: Range(match.range(at: 1))!) }
        }
        let near = links.filter { $0.area.minY < rect.midY && $0.area.maxY > rect.midY && $0.area.intersects(rect) }
        var raw: [BookRun] = []
        if near.isEmpty && gaps.isEmpty {
            raw = [BookRun(text: string.substring(with: range), href: nil)]
        } else {
            var at = range.location
            while at < NSMaxRange(range) {
                let character = NSIntersectionRange(string.rangeOfComposedCharacterSequence(at: at), range)
                at = max(at + 1, NSMaxRange(character))
                guard !gaps.contains(character.location) else { continue }
                let text = string.substring(with: character)
                let box = near.isEmpty ? .zero : bounds(character)
                raw.add(text, near.first { $0.area.minX < box.midX && $0.area.maxX > box.midX && !box.isEmpty }?.href
                    ?? (text.squashed.isEmpty ? raw.last?.href : nil))
            }
        }
        var runs: [BookRun] = []
        var space = false
        for run in raw {
            let text = run.text.precomposedStringWithCompatibilityMapping
            let words = text.squashed
            space = space || text.first?.isWhitespace == true
            guard !words.isEmpty else { continue }
            // The space beside a link is outside it.
            if space, !runs.isEmpty { runs.add(" ", runs.last?.href == run.href ? run.href : nil) }
            runs.add(words, run.href)
            space = text.last?.isWhitespace == true
        }
        return runs
    }

    private static let spacedMark = try! NSRegularExpression(pattern: #"\S(\s+)[,.;:!?%)\]](?![\w.])"#)

    /// Puts the pieces of each visual line together, left to right. PDFKit gives
    /// one for every gap, not always in order. A piece well above the last is
    /// the next column, not part of a line before it.
    private static func rows(_ pieces: [BookLine]) -> [BookLine] {
        var rows: [[BookLine]] = []
        func level(_ a: BookLine, _ b: BookLine) -> Bool { abs(a.bounds.midY - b.bounds.midY) <= min(a.size, b.size) * 0.36 }
        for piece in pieces {
            var at = rows.count
            while at > 0, let row = rows[at - 1].first, !level(row, piece), row.bounds.midY < piece.bounds.midY { at -= 1 }
            let climb = piece.bounds.midY - (rows.last?.first?.bounds.midY ?? piece.bounds.midY)
            let reach: CGFloat = rows[at...].contains { $0.contains(where: \.loose) } ? 8 : 3
            guard !piece.bounds.isEmpty, climb <= piece.size * reach else { rows.append([piece]); continue }
            if at > 0, level(rows[at - 1][0], piece), rows[at - 1].allSatisfy({
                min($0.bounds.maxX, piece.bounds.maxX) - max($0.bounds.minX, piece.bounds.minX) < piece.size * 0.5
            }) { rows[at - 1].append(piece) } else { rows.insert([piece], at: at) }
        }
        return rows.map { row in
            guard row.count > 1 else { return row[0] }
            let cells = row.sorted { $0.bounds.minX < $1.bounds.minX }
            let main = cells.max { $0.text.count < $1.text.count }!
            var runs: [BookRun] = []
            for cell in cells { runs.join(cell.runs) }
            var line = BookLine(page: main.page, runs: runs, text: runs.plain, size: main.size, bold: main.bold,
                bounds: cells.reduce(CGRect.null) { $0.union($1.bounds) }, margin: main.margin)
            line.parted = zip(cells, cells.dropFirst()).contains { $1.bounds.minX - $0.bounds.maxX > main.size * 1.35 }
            return line
        }
    }

    /// The item line begins. A dash also carries a sentence on: before lower
    /// case it does, unless other dashes stand in the same column.
    private func item(after previous: BookLine?, marker: CGFloat?, before following: ArraySlice<BookLine>) -> (list: String, runs: [BookRun])? {
        guard let match = text.firstMatch(of: /^(?:([•●▪◦‣])|([–-])|\d{1,3}[.)])\s+(.+)/) else { return nil }
        if match.2 != nil, !String(match.3).matches(#"^["“'‘(\[\p{Lu}\p{N}]"#) {
            func under(_ left: CGFloat) -> Bool { abs(bounds.minX - left) < size * 0.5 }
            let opens = (previous.map { $0.level > 0 || $0.ended } ?? true)
                && following.contains { $0.text.matches(#"^[–-]\s+\S"#) && under($0.bounds.minX) }
            guard opens || marker.map(under) == true else { return nil }
        }
        return (match.1 ?? match.2 == nil ? "ol" : "ul", runs.dropping(text.count - match.3.count))
    }

    static func paragraphs(_ lines: [BookLine], size: CGFloat, left: CGFloat) -> [String] {
        var result: [String] = []
        var previous: BookLine?
        var prose: [BookRun] = [], tag = "p", list = "", marker: CGFloat?
        var items: [[BookRun]] = []
        func flush() {
            if !prose.isEmpty { result.append("<\(tag)>\(prose.html)</\(tag)>") }
            if !items.isEmpty { result.append("<\(list)>" + items.map { "<li>\($0.html)</li>" }.joined() + "</\(list)>") }
            prose = []
            items = []
            marker = nil
        }
        for (i, line) in lines.enumerated() {
            let before = previous
            previous = line
            if line.level > 0 {
                flush()
                result.append("<h\(line.level + 1)>\(line.runs.html)</h\(line.level + 1)>")
                continue
            }
            // No paragraph begins with a comma or a full stop: it ends what came
            // before, however far a gap or a new page pushed it.
            if line.text.matches(#"^[,.;:!?)\]](?![\w.])|^[–—-]+$"#) {
                if !prose.isEmpty { prose.join(line.runs) }
                else if !items.isEmpty { items[items.count - 1].join(line.runs) }
                else {
                    let mark = line.text.count - line.text.sub(#"^[,.;:!?)\]–—\s-]+"#).count
                    prose = line.runs.dropping(mark)
                    tag = "p"
                }
                continue
            }
            if let item = line.item(after: before, marker: list == "ul" ? marker : nil, before: lines[(i + 1)...].prefix(6)) {
                if list != item.list || !prose.isEmpty { flush() }
                list = item.list
                marker = line.bounds.minX
                items.append(item.runs)
                continue
            }
            let ended = before?.ended ?? true
            let gap = before?.page == line.page ? before!.bounds.midY - line.bounds.midY : 0
            let indent = line.bounds.minX - left
            if !items.isEmpty, gap >= 0, gap <= size * 1.8, indent > size || !ended {
                items[items.count - 1].join(line.runs)
                continue
            }
            // Lower case after an unfinished line is the same sentence too, and
            // so is a dash that opened no list.
            if !prose.isEmpty, gap >= 0, gap <= size * 5, !ended && line.text.matches(#"^[\p{Ll}–—]"#)
                || before?.text.matches("[:;]$") == true && line.text.matches(#"^[–—-]\s+\p{Ll}"#) {
                prose.join(line.runs)
                continue
            }
            let quote = indent > size * 2 && (line.size < size || line.text.matches("^[“\"]") || tag == "blockquote" && !prose.isEmpty)
            let kind = quote ? "blockquote" : "p"
            if let before, !items.isEmpty || kind != tag || gap < 0 || gap > size * 1.8 ||
                line.bounds.minX - before.bounds.minX > size * 0.8 ||
                (ended && (gap == 0 || before.bounds.maxX < line.bounds.maxX - size * 3)) { flush() }
            tag = kind
            prose.join(line.runs)
        }
        flush()
        return result
    }
}

nonisolated extension BookImporter {
    /// A PDF already in memory, such as one fetched from sourceURL.
    static func importPDF(data: Data, sourceURL: URL? = nil, fallback: String) throws -> ImportedBook {
        guard let document = PDFDocument(data: data) else { throw BookImportError.document }
        return try draft(document, sourceURL: sourceURL, fallback: fallback).finish()
    }

    /// The article or book a PDF's length makes it.
    static func importPDFDocument(data: Data, sourceURL: URL? = nil, fallback: String) throws -> ImportedPDF {
        guard let document = PDFDocument(data: data) else { throw BookImportError.document }
        return try importPDFDocument(document, sourceURL: sourceURL, fallback: fallback)
    }

    static func importPDFDocument(at url: URL, sourceURL: URL? = nil, fallback: String) throws -> ImportedPDF {
        guard let document = PDFDocument(url: url) else { throw BookImportError.document }
        return try importPDFDocument(document, sourceURL: sourceURL, fallback: fallback)
    }

    private static func importPDFDocument(_ document: PDFDocument, sourceURL: URL?, fallback: String) throws -> ImportedPDF {
        let draft = try draft(document, sourceURL: sourceURL, fallback: fallback)
        // Finishing the book checks the text and counts its words, whichever it becomes.
        let book = try draft.finish()
        if isLongPDF(pageCount: document.pageCount, words: book.words) { return .book(book) }
        return .article(try draft.article(words: book.words))
    }

    /// A PDF's own title, unless it is left over from the program that made it.
    /// Match metadataTitle in share/lib/pdf-converter.js.
    static func metadataTitle(_ raw: String?) -> String? {
        let title = (raw ?? "").squashed.sub(#"(?i)^microsoft (?:word|powerpoint|excel) - "#)
            .sub(#"(?i)\.(?:pdf|docx?|pptx?|xlsx?|rtf|odt|indd|pages|tex|dvi|qxd|md|html?)$"#)
        let junk = #"(?i)^(?:untitled|document|presentation|slides?|book|layout|title|unknown|none|null|temp|scan)[\s_-]*\d*$"#
        guard title.matches(#"\p{L}{2}"#), !title.matches(junk),
              !title.matches(#"^\S*[_\\/]\S*$|^\w+:[\\/]|\x{FFFD}"#) else { return nil }
        return title
    }

    static func metadataAuthor(_ raw: String?) -> String? {
        let author = (raw ?? "").squashed
        let junk = #"(?i)^(?:unknown|author|user|admin(?:istrator)?|owner|anonymous|none|n/a|(?:microsoft(?: office)?|windows) user)$"#
        return author.matches(#"\p{L}"#) && !author.matches(junk) ? author : nil
    }
}

/// A first page with a few display lines and no sentence, before a page that
/// opens on a heading, is a cover if it names the document or keeps clear of
/// the body's margin. Match coverOf in share/lib/pdf-converter.js.
private nonisolated struct PDFCover {
    let count: Int
    let title: String
    let byline: String?
    let published: String?
    let others: [String]

    private static let date = {
        let month = #"(?:jan|feb|mar|apr|may|june?|july?|aug|sep|oct|nov|dec)[a-z]*\.?"#
        return #"(?i)^(?:"# + month + #"(?: \d{1,2}(?:st|nd|rd|th)?)?,? \d{4}|\d{1,2}(?:st|nd|rd|th)? "# + month + #",? \d{4}|\d{4}-\d\d-\d\d)$"#
    }()

    init?(_ lines: [BookLine], size: CGFloat, left: CGFloat, outline: [String], known: String?) {
        guard let count = lines.firstIndex(where: { $0.page != lines[0].page }), count <= 10 else { return nil }
        let cover = lines[..<count], next = lines[count]
        let labels = Set(outline.map { $0.lowercased() })
        guard !cover.contains(where: { $0.text.count > 90 || $0.text.matches(#"[.!?]$|^(?:[•●▪◦‣–-]|\d{1,3}[.)])\s+\S"#) }),
              next.size >= size * 1.12 || next.bold || next.numbered,
              let largest = cover.map(\.size).max(), largest >= size * 1.12,
              !cover.contains(where: { labels.contains($0.text.lowercased()) }) else { return nil }
        let title = cover.filter { $0.size == largest }.map(\.text).joined(separator: " ")
        guard known?.lowercased().contains(title.lowercased()) == true
            || !cover.contains(where: { abs($0.bounds.minX - left) < size }) else { return nil }
        self.count = count
        self.title = title
        byline = cover.lazy.compactMap { $0.text.firstMatch(of: /(?i)^(?:written )?by (.{3,80})$/).map { String($0.1) } }.first
        let published = cover.first { $0.text.matches(Self.date) }?.text
        self.published = published
        others = cover.map(\.text).filter { $0 != published && !$0.matches("(?i)^by | by$") }
    }
}

private nonisolated extension BookImporter {
    static func importPDF(_ url: URL, fallback: String) throws -> ImportedBook {
        guard let document = PDFDocument(url: url) else { throw BookImportError.document }
        return try draft(document, sourceURL: nil, fallback: fallback).finish()
    }

    /// A filename as a title: "Annual-Letter_2026" is "Annual Letter 2026".
    /// One with spaces keeps its hyphens, and a date always does.
    static func title(fromFilename name: String) -> String {
        let spaced = name.replacingOccurrences(of: "_", with: " ").squashed
        guard !name.contains(where: \.isWhitespace) else { return spaced.nonempty ?? name }
        return spaced.sub(#"(?<!\d)-+|-+(?!\d)"#, " ").squashed.nonempty ?? name
    }

    static func outline(_ document: PDFDocument) -> [(page: Int, title: String)] {
        var found: [(page: Int, title: String)] = []
        func visit(_ node: PDFOutline, depth: Int) {
            guard depth <= 32 else { return }
            let destination = node.destination ?? (node.action as? PDFActionGoTo)?.destination
            if let title = node.label?.squashed.nonempty, let page = destination?.page {
                let index = document.index(for: page)
                if index != NSNotFound { found.append((index, title)) }
            }
            for i in 0..<node.numberOfChildren {
                if let child = node.child(at: i) { visit(child, depth: depth + 1) }
            }
        }
        if let root = document.outlineRoot { visit(root, depth: 0) }
        return found
    }

    static func draft(_ document: PDFDocument, sourceURL: URL?, fallback: String) throws -> BookDraft {
        guard !document.isLocked, !document.isEncrypted else { throw BookImportError.locked }
        let attributes = document.documentAttributes
        let named = metadataTitle(attributes?[PDFDocumentAttribute.titleAttribute] as? String)
        var lines: [BookLine] = []
        var repeats: [String: Set<Int>] = [:]
        for index in 0..<document.pageCount {
            try autoreleasepool {
                guard let page = document.page(at: index) else { throw BookImportError.document }
                for line in BookLine.read(page, index: index) {
                    if let key = line.runningKey { repeats[key, default: []].insert(index) }
                    lines.append(line)
                }
            }
        }
        func mode(_ key: (BookLine) -> CGFloat) -> CGFloat {
            var frequencies: [CGFloat: Int] = [:]
            for line in lines { frequencies[key(line), default: 0] += line.text.count }
            return frequencies.keys.sorted().max { frequencies[$0]! < frequencies[$1]! } ?? 0
        }
        let threshold = max(2, Int(ceil(Double(document.pageCount) * 0.35)))
        let common = mode(\.size)
        lines.removeAll { line in
            guard let key = line.runningKey, let pages = repeats[key] else { return false }
            // A large heading on a run of neighbouring pages is one long section.
            // On nearly every page, it's the document's title.
            let section = line.size >= common * 1.2 && pages.max()! - pages.min()! == pages.count - 1
                && Double(pages.count) < Double(document.pageCount) * 0.8
            return line.pageNumber || (!line.numbered && !section && pages.count >= threshold)
        }
        guard !lines.isEmpty else { throw BookImportError.scanned }
        let size = max(1, mode(\.size)), left = mode { $0.bounds.minX.rounded() }
        let outline = outline(document)
        let cover = PDFCover(lines, size: size, left: left, outline: outline.map(\.title), known: named)
        if let cover { lines.removeFirst(cover.count) }
        for i in lines.indices {
            let line = lines[i], text = line.text
            guard text.count <= 155, !line.parted || line.numbered else { continue }
            let capitals = text.matches("[A-Z]{3}") && text == text.uppercased()
            if line.size >= size * 1.32 && text.count > 4 && !text.matches("^[~0-9+%. -]+$") ||
                line.numbered && (capitals || text.lowercased().hasPrefix("chapter")) { lines[i].level = 1 }
            else if !text.matches("[.!?]$") {
                if line.size >= size * 1.12 && (line.bold || text.count < 65) { lines[i].level = 2 }
                else if (line.bold || capitals) && text.count < 80 { lines[i].level = 3 }
            }
        }
        let pages = Dictionary(grouping: lines.indices, by: { lines[$0].page })
        var cuts: [Int: String] = [:]
        for (page, title) in outline {
            guard let indices = pages[page], let start = indices.first else { continue }
            if let match = indices.first(where: { lines[$0].text.lowercased() == title.lowercased() }) { cuts[match] = title }
            else if cuts[start] == nil { cuts[start] = title }
        }
        // The title, in order: the PDF's own, its cover's, a heading larger than
        // any other near the start, its filename.
        let given = named == fallback ? nil : named
        var titleIndex: Int?
        let major = lines.indices.filter { lines[$0].level == 1 }
        if cover == nil, let i = major.first, i < 6, !lines[i].numbered, cuts[i] == nil, lines[i].size >= size * 1.5,
           major.dropFirst().allSatisfy({ lines[$0].size < lines[i].size }),
           given?.lowercased().contains(lines[i].text.lowercased()) != false { titleIndex = i }
        let found = given ?? cover?.title ?? titleIndex.map { lines[$0].text } ?? named
        var book = BookDraft(title: found ?? title(fromFilename: fallback), format: "pdf", sourceURL: sourceURL,
            identity: found == nil ? fallback : nil,
            byline: metadataAuthor(attributes?[PDFDocumentAttribute.authorAttribute] as? String) ?? cover?.byline,
            subjects: attributes?[PDFDocumentAttribute.subjectAttribute] as? String ?? "")
        let title = book.title.lowercased()
        book.subtitle = cover?.others.filter { !title.contains($0.lowercased()) }.joined(separator: " · ").nonempty
        book.published = cover?.published ?? (attributes?[PDFDocumentAttribute.creationDateAttribute] as? Date).map {
            $0.formatted(.iso8601.year().month().day())
        }
        if cuts.count < 2 {
            let numbered = major.filter { lines[$0].numbered }
            for i in numbered.count >= 2 ? numbered : major where i != titleIndex { cuts[i] = lines[i].text }
            if cuts.count < 2 {
                for i in lines.indices where lines[i].level == 2 { cuts[i] = lines[i].text }
            }
        }
        var current: [BookLine] = []
        var name = book.title, started = false
        func finish() {
            let blocks = BookLine.paragraphs(current, size: size, left: left)
            if !blocks.isEmpty { book.sections.append(SectionDraft(title: name, blocks: blocks)) }
            current = []
        }
        for (i, line) in lines.enumerated() where i != titleIndex {
            func same(_ text: String?) -> Bool { text?.lowercased() == name.lowercased() }
            // The section's heading again, at the top of its next page.
            if started, same(cuts[i]) || cuts[i] == nil && line.level > 0 && same(line.text) {
                if same(line.text) { continue }
            } else if let cut = cuts[i] {
                if started || current.reduce(0, { $0 + $1.text.count }) > 240 { finish() }
                started = true
                name = cut
                if same(line.text) { continue }
            } else if cuts.isEmpty && current.count > 100 && current.last?.page != line.page {
                finish()
                name = "Page \(line.page + 1)"
            }
            current.append(line)
        }
        finish()
        if let page = document.page(at: 0) {
            let image = page.thumbnail(of: CGSize(width: 420, height: 600), for: .mediaBox)
            if let data = image.pngData() { book.cover = jpeg(data, cover: true) }
        }
        return book
    }
}

// MARK: - Markdown and plain text

private nonisolated extension BookImporter {
    static func inlineMarkdown(_ value: String) -> String {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let parsed = try? AttributedString(markdown: value, options: options) else { return value.escaped }
        return parsed.runs.map { run in
            var text = String(parsed.characters[run.range]).escaped
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) { text = "<code>\(text)</code>" }
                if intent.contains(.emphasized) { text = "<em>\(text)</em>" }
                if intent.contains(.stronglyEmphasized) { text = "<strong>\(text)</strong>" }
                if intent.contains(.strikethrough) { text = "<s>\(text)</s>" }
            }
            if let link = run.link, ["https", "http", "mailto"].contains(link.scheme?.lowercased() ?? "") {
                text = "<a href=\"\(link.absoluteString.escaped)\">\(text)</a>"
            }
            return text
        }.joined()
    }

    static func importMarkdown(_ url: URL, fallback: String) throws -> ImportedBook {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let encoding: String.Encoding = data.starts(with: [255, 254]) || data.starts(with: [254, 255]) ? .utf16 : .utf8
        guard let text = String(data: data, encoding: encoding) else { throw BookImportError.document }
        let plain = url.pathExtension.lowercased() == "txt"
        let lines = text.trimmingPrefix("\u{FEFF}").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var blocks: [String] = []
        var paragraph: [String] = []
        var i = 0
        func flush() {
            guard !paragraph.isEmpty else { return }
            let value = paragraph.joined(separator: " ")
            blocks.append("<p>" + (plain ? value.squashed.escaped : inlineMarkdown(value)) + "</p>")
            paragraph = []
        }
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            i += 1
            if line.isEmpty { flush(); continue }
            if plain && !line.matches(#"^#{1,2}\s+.+"#) { paragraph.append(line); continue }
            if let fence = line.firstMatch(of: /^(~{3,}|\x60{3,})/) {
                flush()
                let start = i
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence.1) { i += 1 }
                blocks.append("<pre><code>" + lines[start..<i].joined(separator: "\n").escaped + "</code></pre>")
                i += 1
            } else if let heading = line.firstMatch(of: /^(#{1,6})\s+(.+)/) {
                flush()
                let tag = "h\(min(heading.1.count, 4))"
                blocks.append("<\(tag)>" + inlineMarkdown(String(heading.2).sub(" +#+$")) + "</\(tag)>")
            } else if line.matches(#"^(-{3,}|\*{3,}|_{3,})$"#) {
                flush()
                blocks.append("<hr>")
            } else if line.hasPrefix(">") {
                flush()
                var quote = [String(line.dropFirst()).squashed]
                while i < lines.count, lines[i].hasPrefix(">") {
                    quote.append(String(lines[i].dropFirst()).squashed)
                    i += 1
                }
                blocks.append("<blockquote><p>" + inlineMarkdown(quote.joined(separator: " ")) + "</p></blockquote>")
            } else if let first = line.firstMatch(of: /^(?:([-*+])|(\d{1,5})[.)])\s+(.+)/) {
                flush()
                let tag = first.1 == nil ? "ol" : "ul"
                let start = first.2.flatMap { $0 == "1" ? nil : " start=\"\($0)\"" } ?? ""
                var list = "<\(tag)\(start)><li>" + inlineMarkdown(String(first.3)) + "</li>"
                while i < lines.count, let next = lines[i].firstMatch(of: /^\s*(?:([-*+])|\d{1,5}[.)])\s+(.+)/),
                      (next.1 == nil) == (first.1 == nil) {
                    list += "<li>" + inlineMarkdown(String(next.2)) + "</li>"
                    i += 1
                }
                blocks.append(list + "</\(tag)>")
            } else if line.contains("|"), i < lines.count, lines[i].contains("|"), lines[i].matches(#"^[\s|:-]+$"#) {
                flush()
                func row(_ line: String, _ cell: String) -> String {
                    "<tr>" + line.split(separator: "|").map {
                        "<\(cell)>" + inlineMarkdown(String($0).squashed) + "</\(cell)>"
                    }.joined() + "</tr>"
                }
                var table = "<table><tbody>" + row(line, "th")
                i += 1
                while i < lines.count && lines[i].contains("|") { table += row(lines[i], "td"); i += 1 }
                blocks.append(table + "</tbody></table>")
            } else { paragraph.append(line) }
        }
        flush()
        let title = blocks.first?.hasPrefix("<h1>") == true ? blocks.removeFirst().visible.nonempty ?? fallback : fallback
        var book = BookDraft(title: title, format: "markdown")
        var section = SectionDraft(title: title)
        let level = blocks.contains { $0.hasPrefix("<h1>") } ? "<h1>" : "<h2>"
        let headed = blocks.contains { $0.hasPrefix(level) }
        var words = 0
        func append(_ block: String, count: Int) {
            if !headed, !section.blocks.isEmpty, words + count > 6_000 {
                book.sections.append(section)
                section = SectionDraft(title: "\(title) (\(book.sections.count + 1))")
                words = 0
            }
            section.blocks.append(block)
            words += count
        }
        for block in blocks {
            if block.hasPrefix(level) {
                if !section.blocks.isEmpty { book.sections.append(section) }
                section = SectionDraft(title: block.visible.nonempty ?? title)
                continue
            }
            let text = block.visible
            guard !text.isEmpty || block == "<hr>" else { continue }
            let count = text.wordCount
            // Only break inside a paragraph when it alone exceeds the limit.
            // Keep inline tags intact, including links and emphasis.
            if !headed, count > 6_000, block.hasPrefix("<p>"), block.hasSuffix("</p>"),
               !block.dropFirst(3).dropLast(4).contains("<") {
                let tokens = text.split(separator: " ")
                for start in stride(from: 0, to: tokens.count, by: 6_000) {
                    let chunk = tokens[start...].prefix(6_000).joined(separator: " ")
                    append("<p>\(chunk.escaped)</p>", count: chunk.wordCount)
                }
            } else {
                append(block, count: count)
            }
        }
        if !section.blocks.isEmpty { book.sections.append(section) }
        return try book.finish()
    }
}
