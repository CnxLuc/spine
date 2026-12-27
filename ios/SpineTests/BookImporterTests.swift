import PDFKit
import XCTest
import zlib
@testable import Spine

final class BookImporterTests: XCTestCase {
    private func file(_ data: Data, name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    // Alternate stored and raw DEFLATE members. Defer sizes to the central
    // directory, including ZIP64 extra fields in the EPUB 3 fixture.
    private func zip(_ files: [(String, Data)], wide: Bool) throws -> Data {
        func field(_ n: Int, _ width: Int = 4) -> Data {
            Data((0..<width).map { UInt8(truncatingIfNeeded: n >> (8 * $0)) })
        }
        func short(_ n: Int) -> Data { field(n, 2) }
        func long(_ n: Int) -> Data { field(n, 8) }
        func size(_ n: Int) -> Data { field(wide ? 0xffff_ffff : n) }
        var local = Data(), directory = Data()
        let version = short(wide ? 45 : 20)
        for (index, entry) in files.enumerated() {
            let (path, data) = entry
            let name = Data(path.utf8), offset = local.count
            let crc = data.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
            let method = index % 2 == 0 ? 0 : 8
            var packed = data
            if method == 8 {
                var count = compressBound(uLong(data.count))
                var buffer = [UInt8](repeating: 0, count: Int(count))
                let status = data.withUnsafeBytes {
                    compress2(&buffer, &count, $0.bindMemory(to: Bytef.self).baseAddress, uLong($0.count), 6)
                }
                XCTAssertEqual(status, Z_OK)
                packed = Data(buffer[2..<(Int(count) - 4)])
            }
            let header = version + short(8) + short(method) + field(0)
            local += field(0x04034b50) + header + Data(count: 12)
            local += short(name.count) + short(0) + name + packed
            local += field(0x08074b50) + field(Int(crc))
            local += field(packed.count, wide ? 8 : 4) + field(data.count, wide ? 8 : 4)
            let extra = wide ? short(1) + short(24) + long(data.count) + long(packed.count) + long(offset) : Data()
            directory += field(0x02014b50) + version + header + field(Int(crc))
            directory += size(packed.count) + size(data.count) + short(name.count) + short(extra.count)
            directory += Data(count: 10) + size(offset) + name + extra
        }
        let offset = local.count
        local += directory
        if wide {
            let record = local.count
            local += field(0x06064b50) + long(44) + version + version + long(0)
            local += long(files.count) + long(files.count) + long(directory.count) + long(offset)
            local += field(0x07064b50) + field(0) + long(record) + field(1)
        }
        let count = short(wide ? 0xffff : files.count)
        local += field(0x06054b50) + field(0) + count + count
        local += field(directory.count) + size(offset) + short(0)
        return local
    }

    private func epub(nav: Bool) throws -> Data {
        let cover = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="))
        let contents = nav ? """
            <nav xmlns:epub="http://www.idpf.org/2007/ops" epub:type="toc"><ol><li><a href="part.xhtml">Book One</a>
            <ol><li><a href="text/ch.xhtml#one">Arrival</a></li></ol></li></ol></nav>
            """ : """
            <ncx><navMap><navPoint><navLabel><text>Book One</text></navLabel><content src="part.xhtml"/>
            <navPoint><navLabel><text>Arrival</text></navLabel><content src="text/ch.xhtml#one"/></navPoint>
            </navPoint></navMap></ncx>
            """
        let package = """
            <package xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata>
            <dc:title>Lanterns</dc:title><dc:title>At Sea</dc:title><dc:creator>By Ada</dc:creator>
            <dc:subject>Fiction</dc:subject><dc:publisher>House</dc:publisher><dc:date>2025</dc:date>
            <dc:language>fr</dc:language><dc:description>&lt;b&gt;Story&lt;/b&gt;</dc:description>
            \(nav ? "" : "<meta name=\"cover\" content=\"img\"/>")</metadata>
            <manifest><item id="toc" href="toc" \(nav ? "properties=\"nav\"" : "media-type=\"application/x-dtbncx+xml\"")/>
            <item id="img" href="art.png" media-type="image/png" \(nav ? "properties=\"cover-image\"" : "")/>
            <item id="rights" href="copyright.xhtml"/><item id="part" href="part.xhtml"/>
            <item id="ch" href="text/ch.xhtml"/><item id="n" href="Footnote_7.xhtml"/>
            <item id="extra" href="other.xhtml"/><item id="end" href="end.xhtml"/></manifest>
            <spine toc="toc" page-progression-direction="rtl"><itemref idref="rights"/><itemref idref="part"/>
            <itemref idref="ch"/><itemref idref="n"/><itemref idref="end"/></spine></package>
            """
        let chapter = """
            <html xmlns:epub="http://www.idpf.org/2007/ops"><body><h1 id="one">Arrival</h1>
            <p onclick="evil()">A <i>light</i> <b>shone</b>.<sup><a href="../Footnote_7.xhtml#fn7">7</a></sup>
            <a href="#local">2</a><a epub:type="noteref" href="../other.xhtml#x">3</a>
            <a href="../Footnote_7.xhtml#fn7">7</a></p><aside id="local" epub:type="footnote">Local note.</aside>
            <script>evil()</script><svg><text>evil()</text></svg><style>evil()</style><form>evil()</form>
            <p><a href="javascript:evil()">Safe</a><a href="https://example.org/">Web</a></p>
            <figure><img src="../art.png" onerror="evil()"/></figure><table><tr><td>Cell</td></tr></table></body></html>
            """
        return try zip([
            ("META-INF/container.xml", Data("<container><rootfile full-path=\"OPS/book.opf\"/></container>".utf8)),
            ("OPS/book.opf", Data(package.utf8)), ("OPS/toc", Data(contents.utf8)), ("OPS/art.png", cover),
            ("OPS/copyright.xhtml", Data("<body>Rights</body>".utf8)), ("OPS/part.xhtml", Data("<body>Opening</body>".utf8)),
            ("OPS/text/ch.xhtml", Data(chapter.utf8)),
            ("OPS/Footnote_7.xhtml", Data("<body><p><a id=\"fn7\" href=\"text/ch.xhtml\">7</a>Remote note.</p></body>".utf8)),
            ("OPS/other.xhtml", Data("<body><p id=\"x\">Extra note.</p></body>".utf8)),
            ("OPS/end.xhtml", Data("<body><h1>Epilogue</h1><p>The end.</p></body>".utf8))
        ], wide: nav)
    }

    func testEPUB2And3() throws {
        for nav in [false, true] {
            let book = try BookImporter.importFile(at: file(epub(nav: nav), name: "sample.epub"))
            XCTAssertEqual(book.url.absoluteString, "https://read-with-spine.vercel.app/books/lanterns-64fdaa96270a51b6")
            XCTAssertEqual(book.title, "Lanterns")
            XCTAssertEqual(book.subtitle, "At Sea")
            XCTAssertEqual(book.byline, "Ada")
            XCTAssertEqual(book.publisher, "House")
            XCTAssertEqual(book.published, "2025")
            XCTAssertEqual(book.description, "Story")
            XCTAssertEqual(book.lang, "fr")
            XCTAssertEqual(book.dir, "rtl")
            XCTAssertEqual(book.bookMode, "fiction")
            XCTAssertEqual(book.chapters.map(\.title), ["Arrival", "Epilogue"])
            XCTAssertEqual(book.chapters.map(\.matter), ["body", "back"])
            XCTAssertNil(book.chapters.last?.part)
            let first = try XCTUnwrap(book.chapters.first)
            XCTAssertEqual(first.id, "ch-001")
            XCTAssertEqual(first.part, "Book One")
            XCTAssertEqual(first.footnotes.count, 3)
            XCTAssertEqual(first.footnotes["fn-1"], ImportedFootnote(label: "7", text: "Remote note."))
            XCTAssertEqual(first.footnotes["fn-2"]?.text, "Local note.")
            XCTAssertEqual(first.footnotes["fn-3"]?.text, "Extra note.")
            let html = first.blocks.joined()
            XCTAssertTrue(html.contains(##"<sup class="fn"><a href="#fn-1" class="jump" data-jump="fn-1">7</a></sup>"##))
            for unsafe in ["<sup><sup", "evil", "javascript", "onclick", "onerror", "note.", "<script", "<svg", "<form"] {
                XCTAssertFalse(html.contains(unsafe), unsafe)
            }
            for tag in ["<em>", "<strong>", "<table>", "<figure>", "<img src=\"data:image/jpeg", "https://example.org/"] {
                XCTAssertTrue(html.contains(tag), tag)
            }
            let cover = try XCTUnwrap(book.coverData)
            XCTAssertLessThanOrEqual(cover.count, 100_000)
            XCTAssertEqual(book.coverDataURL, "data:image/jpeg;base64," + cover.base64EncodedString())
        }
    }

    /// Imports an EPUB whose only page is exactly `page`.
    private func chapters(_ page: String) throws -> [ImportedChapter] {
        let data = try zip([
            ("META-INF/container.xml", Data("<container><rootfile full-path=\"book.opf\"/></container>".utf8)),
            ("book.opf", Data("""
                <package xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata><dc:title>Names</dc:title></metadata>
                <manifest><item id="ch" href="ch.xhtml"/></manifest><spine><itemref idref="ch"/></spine></package>
                """.utf8)),
            ("ch.xhtml", Data(page.utf8))
        ], wide: false)
        return try BookImporter.importFile(at: file(data, name: "names.epub")).chapters
    }

    private let doctypes = [
        #"<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">"#,
        "<!DOCTYPE html>"
    ]

    /// Books write accented letters and symbols as HTML names. The words around
    /// them must survive, under the XHTML 1.1 doctype and the HTML5 one alike.
    func testNamedHTMLEntitiesKeepTheirCharacters() throws {
        for doctype in doctypes {
            let chapter = try XCTUnwrap(chapters("""
                \(doctype)<html><body><h1>Caf&eacute; &Eacute;lys&eacute;e</h1>
                <p>Zo&euml; paid &pound;5 &times; 3 &rarr; &euro;17&frac12;, na&iuml;ve &alpha; &hearts;.</p>
                <p>Fish &amp; chips &lt;b&gt; &madeup; caf&#233; &mdash; co&shy;operate&nbsp;now.</p></body></html>
                """).first)
            XCTAssertEqual(chapter.title, "Café Élysée")
            let html = chapter.blocks.joined()
            XCTAssertTrue(html.contains("Zoë paid £5 × 3 → €17½, naïve α ♥."), html)
            XCTAssertTrue(html.contains("Fish &amp; chips &lt;b&gt; &amp;madeup; café — cooperate now."), html)
        }
    }

    /// In a CDATA section "&eacute;" is eight characters, not a letter: a book
    /// about HTML shows it as written. Text right beside it is still decoded.
    func testLiteralSectionsKeepTheirAmpersands() throws {
        for doctype in doctypes {
            let html = try chapters("""
                \(doctype)<html><body><h1>Names</h1>
                <p>Caf&eacute;: <![CDATA[&eacute; &madeup; &amp; <b> it's]]>&eacute;t&eacute; &madeup;</p>
                <!-- don't read &eacute; or <![CDATA[ or <p title=" in here -->
                <?note it's &eacute; > "?><p>Apr&egrave;s, <![CDATA[a]] ]> b]]> &ccedil;a.</p></body></html>
                """).flatMap(\.blocks).joined()
            XCTAssertTrue(html.contains("Café: &amp;eacute; &amp;madeup; &amp;amp; &lt;b&gt; it"), html)
            XCTAssertTrue(html.contains("été &amp;madeup;</p>"), html)
            XCTAssertTrue(html.contains("Après, a]] ]&gt; b ça."), html)
        }
    }

    /// A name can hold hyphens, underscores, dots, colons and letters of any script. One the
    /// book never explains stays as written: it is not dropped, and the book still opens.
    func testUnknownNamesOfEveryShapeStayAsWritten() throws {
        let names = ["foo-bar", "foo_bar", "foo.bar", "foo:bar", "_foo", "eacute-x", "amp-x", "\u{e9}t\u{e9}", "\u{540d}\u{524d}"]
        for doctype in doctypes {
            for name in names {
                let html = try chapters("""
                    \(doctype)<html><body><h1>Names</h1><p>a&\(name);b &eacute;&#233;&#xe9; &amp; &lt; <![CDATA[&\(name);]]>
                    <a href="https://example.com/?a=&\(name);">c</a></p><!-- &\(name); --></body></html>
                    """).flatMap(\.blocks).joined()
                XCTAssertTrue(html.contains("a&amp;\(name);b \u{e9}\u{e9}\u{e9} &amp; &lt; &amp;\(name);"), "\(name): \(html)")
                XCTAssertTrue(html.contains(#"?a=&amp;\#(name);""#), "\(name): \(html)")
            }
        }
    }

    func testAttributeValuesAreDecodedAndDoNotHideTheTextAfterThem() throws {
        let html = try chapters("""
            <!DOCTYPE html [ <!-- don't > --> <!ATTLIST p class CDATA "a>b"> ]><html><body><h1>Links</h1>
            <p title="it's 2 > 1 &madeup;" class='say "hi" &eacute;'>L'&eacute;t&eacute;:
            <a href="https://example.com/caf&eacute;?a=1&amp;b=&#50;&amp;c=&madeup;">ici</a> &agrave; <br/>No&euml;l.</p></body></html>
            """).flatMap(\.blocks).joined()
        XCTAssertTrue(html.contains(#"href="https://example.com/café?a=1&amp;b=2&amp;c=&amp;madeup;""#), html)
        XCTAssertTrue(html.contains("été:"), html)
        XCTAssertTrue(html.contains("Noël."), html)
    }

    /// A long chapter written almost entirely in names, as some converters do.
    func testLongChapterFullOfNames() throws {
        let line = "<p>&eacute;&agrave;&ccedil; <![CDATA[&eacute;]]> &madeup; &amp; &#233; &mdash;</p>"
        let html = try chapters("\(doctypes[1])<html><body><h1>Long</h1>"
            + String(repeating: line, count: 12_000) + "</body></html>").flatMap(\.blocks).joined()
        let expected = "<p>éàç &amp;eacute; &amp;madeup; &amp; é —</p>"
        XCTAssertEqual(html.components(separatedBy: expected).count - 1, 12_000)
    }

    func testMalformedArchiveAndTraversal() throws {
        let bad = try zip([("../escaped", Data("invalid".utf8))], wide: false)
        for data in [bad, Data(count: 10), Data(try epub(nav: true).dropLast())] {
            let url = try file(data, name: "bad.epub")
            XCTAssertThrowsError(try BookImporter.importFile(at: url)) { error in
                XCTAssertEqual(error as? BookImportError, .archive)
            }
        }
    }

    private func report(bookmarks: Bool = false) -> Data {
        func pageStream(_ heading: String, _ page: Int) -> String {
            """
            BT /F1 10 Tf 35 765 Td (Running header) Tj ET
            BT /F1 22 Tf 35 660 Td (\(heading)) Tj ET
            BT /F1 12 Tf 35 615 Td (An exam-) Tj ET
            BT /F1 12 Tf 35 599 Td (ple of a well-) Tj ET
            BT /F1 12 Tf 35 583 Td (known fact in a paragraph with enough words to establish the body font.) Tj ET
            BT /F1 10 Tf 35 55 Td (Internal draft) Tj ET
            BT /F1 10 Tf 35 25 Td (Page \(page) of 2) Tj ET
            """
        }
        return Self.pdf(pageStream("Arrival", 1), pageStream("Departure", 2), bookmarks: bookmarks)
    }

    /// Two pages, each given as its lines: size, x, y and text.
    static func pdf(_ pages: [[(Int, Int, Int, String)]], title: String? = nil) -> Data {
        let streams = pages.map { lines in
            // An en dash and curly quotes, as WinAnsiEncoding has them.
            lines.map { size, x, y, text in
                let octal = text.replacingOccurrences(of: "–", with: "\\226")
                    .replacingOccurrences(of: "“", with: "\\223").replacingOccurrences(of: "”", with: "\\224")
                return "BT /F1 \(size) Tf \(x) \(y) Td (\(octal)) Tj ET"
            }.joined(separator: "\n")
        }
        return pdf(streams[0], streams[1], title: title)
    }

    private static func pdf(_ s1: String, _ s2: String, bookmarks: Bool = false, title: String? = nil) -> Data {
        var objects = [
            bookmarks ? "<< /Type /Catalog /Pages 2 0 R /Outlines 8 0 R >>" : "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 500 800] /Resources << /Font << /F1 5 0 R >> >> /Contents 6 0 R >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 500 800] /Resources << /Font << /F1 5 0 R >> >> /Contents 7 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
            "<< /Length \(s1.utf8.count) >>\nstream\n\(s1)\nendstream",
            "<< /Length \(s2.utf8.count) >>\nstream\n\(s2)\nendstream"
        ]
        if bookmarks {
            objects += [
                "<< /Type /Outlines /First 9 0 R /Last 10 0 R /Count 2 >>",
                "<< /Title (Bookmark 1) /Parent 8 0 R /Next 10 0 R /Dest [3 0 R /XYZ 0 660 null] >>",
                "<< /Title (Bookmark 2) /Parent 8 0 R /Prev 9 0 R /A << /S /GoTo /D [4 0 R /XYZ 0 660 null] >> >>"
            ]
        }
        if let title { objects.append("<< /Title (\(title)) >>") }
        var out = "%PDF-1.4\n"
        var offsets = [0]
        for (index, body) in objects.enumerated() {
            offsets.append(out.utf8.count)
            out += "\(index + 1) 0 obj\n\(body)\nendobj\n"
        }
        let xref = out.utf8.count
        out += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets.dropFirst() { out += String(format: "%010d 00000 n \n", offset) }
        out += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R\(title == nil ? "" : " /Info \(objects.count) 0 R") >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(out.utf8)
    }

    func testPDFWithAndWithoutBookmarks() throws {
        let data = report(bookmarks: false)
        let annotated = report(bookmarks: true)
        for (bytes, expected) in [(data, ["Arrival", "Departure"]), (annotated, ["Bookmark 1", "Bookmark 2"])] {
            let book = try BookImporter.importFile(at: file(bytes, name: "Report.pdf"))
            XCTAssertEqual(book.chapters.map(\.title), expected)
            XCTAssertNotNil(book.coverData)
            for chapter in book.chapters {
                let html = chapter.blocks.joined()
                XCTAssertTrue(html.contains("<p>An example of a well-known fact"), html)
                for margin in ["Running header", "Internal draft", "Page 1", "Page 2"] {
                    XCTAssertFalse(html.contains(margin), html)
                }
            }
        }
    }

    /// A letter whose section carries on over the page, under its heading again.
    static func letter(title: String? = "[NO-ALPHA] Annual Letter") -> Data {
        pdf([
            [(18, 35, 660, "Search"),
             (12, 35, 615, "We look for people in the places where the historic ones were found before,"),
             (12, 35, 599, "and over half of the individuals had been affiliated with a talent cluster"),
             (12, 200, 583, "– this is why we study the clusters every year."),
             (12, 35, 555, "Three things matter most to us:"),
             (12, 45, 539, "– Curiosity that lasts"),
             (12, 45, 523, "– patience with hard work"),
             (12, 35, 480, "In the last decade we found that many of them originally")],
            [(18, 35, 660, "Search"),
             (12, 35, 615, "– this led us to look at the schools where they were taught, one by one."),
             (18, 35, 560, "Select"),
             (12, 35, 520, "Once we find a person with high potential, we begin our underwriting process.")],
        ], title: title)
    }

    func testPDFFromTheWebKeepsItsAddressAndReadsOnAcrossPages() throws {
        let source = URL(string: "https://Example.com/uploads/NO-ALPHA-Annual-Letter-2026.pdf?utm_source=x#page=2")!
        let book = try BookImporter.importPDF(data: Self.letter(), sourceURL: source, fallback: "NO-ALPHA-Annual-Letter-2026")
        XCTAssertEqual(book.url.absoluteString, "https://example.com/uploads/NO-ALPHA-Annual-Letter-2026.pdf")
        XCTAssertEqual(book.title, "[NO-ALPHA] Annual Letter")
        XCTAssertEqual(book.chapters.map(\.title), ["Search", "Select"], "The repeated heading carries its section on")
        let search = try XCTUnwrap(book.chapters.first).blocks
        XCTAssertEqual(search, [
            "<p>We look for people in the places where the historic ones were found before, and over half of the individuals had been affiliated with a talent cluster – this is why we study the clusters every year.</p>",
            "<p>Three things matter most to us:</p>",
            "<ul><li>Curiosity that lasts</li><li>patience with hard work</li></ul>",
            "<p>In the last decade we found that many of them originally – this led us to look at the schools where they were taught, one by one.</p>",
        ])
    }

    /// The letter over and over, for a PDF of any length.
    static func letter(pages: Int) throws -> Data {
        let source = try XCTUnwrap(PDFDocument(data: letter())), long = PDFDocument()
        for i in 0..<pages { long.insert(try XCTUnwrap(source.page(at: i % 2)?.copy() as? PDFPage), at: i) }
        long.documentAttributes = source.documentAttributes
        return try XCTUnwrap(long.dataRepresentation())
    }

    /// The same limits as isLongPdf in share/lib/book-convert.js.
    func testAPDFIsAnArticleUntilItIsVeryLong() throws {
        for (pages, words, long) in [(49, 14_999, false), (50, 1, true), (1, 15_000, true), (9, 1_592, false)] {
            XCTAssertEqual(BookImporter.isLongPDF(pageCount: pages, words: words), long, "\(pages) pages, \(words) words")
        }
        for (pages, long) in [(2, false), (49, false), (50, true)] {
            let url = try file(Self.letter(pages: pages), name: "letter.pdf")
            guard case .book = try BookImporter.importDocument(at: url) else {
                XCTAssertFalse(long, "\(pages) pages")
                continue
            }
            XCTAssertTrue(long, "\(pages) pages")
        }
        // Other files are books however short, and so is a PDF asked for as one.
        guard case .book(let notes) = try BookImporter.importDocument(at: file(Data("# Notes\n\nShort.".utf8), name: "notes.md")) else {
            return XCTFail("A Markdown file became an article")
        }
        XCTAssertEqual(notes.title, "Notes")
        XCTAssertEqual(try BookImporter.importFile(at: file(Self.letter(), name: "letter.pdf")).chapters.count, 2)
    }

    @MainActor
    func testAPDFArticleIsOnePieceWithAHeadingForEachSection() throws {
        let source = URL(string: "https://www.Example.com/letter.pdf?utm_source=x#page=2")!
        guard case .article(let web) = try BookImporter.importPDFDocument(
            data: Self.pdf(Self.covered, title: "[NO-ALPHA] Annual Letter (2026)"), sourceURL: source, fallback: "letter"),
            case .article(let local) = try BookImporter.importPDFDocument(data: Self.letter(), fallback: "letter"),
            case .article(let again) = try BookImporter.importPDFDocument(data: Self.letter(), fallback: "renamed") else {
            return XCTFail("A short PDF became a book")
        }
        XCTAssertEqual(web.url.absoluteString, "https://www.example.com/letter.pdf")
        XCTAssertEqual([web.title, web.byline, web.siteName, web.published],
                       ["[NO-ALPHA] Annual Letter (2026)", "Grace Hopper", "example.com", "December 31st, 2026"])
        XCTAssertEqual(web.blocks.filter { $0.hasPrefix("<h2>") }, ["<h2>Mission</h2>", "<h2>Search</h2>"])
        XCTAssertEqual(web.blocks.first, "<h2>Mission</h2>")

        XCTAssertEqual(local, again, "The same text has the same address")
        XCTAssertTrue(local.url.absoluteString.hasPrefix("https://read-with-spine.vercel.app/intake/no-alpha-annual-letter-"))
        XCTAssertEqual(local.siteName, "PDF")
        XCTAssertNil(local.byline)
        XCTAssertEqual(local.words, try BookImporter.importPDF(data: Self.letter(), fallback: "letter").words)

        let json = local.content.json
        XCTAssertTrue(JSONSerialization.isValidJSONObject(json))
        XCTAssertEqual(Set(json.keys), ["html", "meta", "words", "synced"], "As applySync writes a synced article")
        XCTAssertEqual(json["html"] as? String, local.blocks.joined())
        XCTAssertEqual(json["synced"] as? Bool, true)
        XCTAssertEqual(local.content.string("url"), local.url.absoluteString)
        XCTAssertEqual(local.content.string("host"), "read-with-spine.vercel.app")
        XCTAssertEqual(local.content.string("favicon"), "https://read-with-spine.vercel.app/favicon.ico")
        XCTAssertFalse(local.content.isPreview)
    }

    /// With no author, the line under a cover's title says who it is from.
    func testAPDFArticleTakesItsCoverSubtitleForAByline() throws {
        var pages = Self.covered
        pages[0].removeAll { $0.3.hasPrefix("By ") }
        guard case .article(let article) = try BookImporter.importPDFDocument(
            data: Self.pdf(pages, title: "Annual Letter (2026)"), fallback: "letter") else { return XCTFail("Not an article") }
        XCTAssertEqual(article.byline, "Nova Global")
        XCTAssertEqual(article.siteName, "Nova Global")
    }

    /// Words taken out of a letter leave its lines in pieces, with the
    /// punctuation after them on its own, sometimes lines away.
    func testPDFPiecesOfALineAreReadTogetherAndNoParagraphIsPunctuation() throws {
        let data = Self.pdf([
            [(18, 35, 660, "Search"),
             (12, 35, 615, "We look for people in the places where the historic ones were found before"),
             (12, 200, 599, ", and that"),
             (12, 35, 599, "in one school"),
             (12, 35, 583, "starts with a visit"),
             (12, 300, 555, "; our job is"),
             (12, 340, 513, "."),
             (12, 35, 480, "A second paragraph begins here and says what comes after the first one.")],
            [(12, 35, 615, ", or so we thought."),
             (18, 35, 560, "Select"),
             (12, 35, 520, "."),
             (12, 35, 480, "Once we find a person with high potential, we begin our underwriting process.")],
        ], title: "Letter")
        let book = try BookImporter.importPDF(data: data, fallback: "Letter")
        XCTAssertEqual(book.chapters.map(\.title), ["Search", "Select"])
        XCTAssertEqual(book.chapters.flatMap(\.blocks), [
            "<p>We look for people in the places where the historic ones were found before in one school, and that starts with a visit; our job is.</p>",
            "<p>A second paragraph begins here and says what comes after the first one., or so we thought.</p>",
            "<p>Once we find a person with high potential, we begin our underwriting process.</p>",
        ])
    }

    /// Two columns keep their order: the second is not read into the first.
    func testPDFColumnsStayApart() throws {
        func column(_ x: Int, _ name: String) -> [(Int, Int, Int, String)] {
            (0..<12).map { (10, x, 640 - $0 * 14, "\(name) row \($0) of the column of words") }
        }
        let data = Self.pdf([[(18, 35, 680, "Search")] + column(35, "left") + column(270, "right"),
                             [(18, 35, 660, "Select"), (10, 35, 615, "More text here.")]], title: "Paper")
        let text = try XCTUnwrap(BookImporter.importPDF(data: data, fallback: "Paper").chapters.first).blocks.joined()
        let last = try XCTUnwrap(text.range(of: "left row 11")), first = try XCTUnwrap(text.range(of: "right row 0"))
        XCTAssertLessThan(last.lowerBound, first.lowerBound, text)
    }

    private static let covered: [[(Int, Int, Int, String)]] = [
        [(18, 200, 700, "Annual Letter"), (12, 235, 680, "2026"), (12, 215, 655, "Nova Global"),
         (12, 215, 635, "By Grace Hopper"), (12, 195, 90, "December 31st, 2026")],
        [(18, 35, 660, "Mission"),
         (12, 35, 615, "We read the work of world makers, and a “power law” within the “power law”."),
         (12, 35, 575, "They call it the “swap test” and it matters to everybody who works here."),
         (12, 35, 535, "Another “quoted term” stands here, in a report that tells no story at all."),
         (18, 35, 480, "Search"),
         (12, 35, 440, "We look everywhere for the people who will do the work of a lifetime.")],
    ]

    func testPDFCoverDescribesTheBookAndIsNoChapter() throws {
        let book = try BookImporter.importPDF(data: Self.pdf(Self.covered, title: "[NO-ALPHA] Annual Letter (2026)"), fallback: "letter")
        XCTAssertEqual(book.title, "[NO-ALPHA] Annual Letter (2026)")
        XCTAssertEqual(book.subtitle, "Nova Global")
        XCTAssertEqual(book.byline, "Grace Hopper")
        XCTAssertEqual(book.published, "December 31st, 2026")
        XCTAssertEqual(book.chapters.map(\.title), ["Mission", "Search"])
        XCTAssertEqual(book.bookMode, "nonfiction", "Quoted terms are not speech")
        // With no title of its own, or one its program left, the cover names it.
        for title in [nil, "Microsoft Word - final_v3.docx"] {
            XCTAssertEqual(try BookImporter.importPDF(data: Self.pdf(Self.covered, title: title), fallback: "letter").title, "Annual Letter")
        }
    }

    func testPDFMetadataLeftByAProgramIsIgnored() {
        XCTAssertEqual(BookImporter.metadataTitle("Microsoft Word - The Long View.docx"), "The Long View")
        XCTAssertEqual(BookImporter.metadataTitle(" Annual  Letter (2026)"), "Annual Letter (2026)")
        for junk in ["untitled", "Untitled-1", "Microsoft Word - final_v3.docx", "Document1", #"C:\docs\x"#, "12345", "", nil] {
            XCTAssertNil(BookImporter.metadataTitle(junk), junk ?? "nil")
        }
        XCTAssertEqual(BookImporter.metadataAuthor("Ada Lovelace"), "Ada Lovelace")
        for junk in ["Microsoft Office User", "admin", " ", nil] { XCTAssertNil(BookImporter.metadataAuthor(junk), junk ?? "nil") }
    }

    func testPDFKeepsWebLinksAroundTheirOwnWords() throws {
        let document = try XCTUnwrap(PDFDocument(data: Self.letter()))
        let page = try XCTUnwrap(document.page(at: 0))
        let text = try XCTUnwrap(page.string) as NSString
        for (words, address) in [("historic ones", "https://example.org/a?b=1&c=2"), ("talent cluster", "javascript:alert(1)"),
                                 ("people", "https://me:pw@example.org/"), ("Curiosity", "http://example.org")] {
            let area = try XCTUnwrap(page.selection(for: text.range(of: words))).bounds(for: page)
            let link = PDFAnnotation(bounds: area, forType: .link, withProperties: nil)
            link.url = URL(string: address)
            page.addAnnotation(link)
        }
        let book = try BookImporter.importPDF(data: XCTUnwrap(document.dataRepresentation()), fallback: "Letter")
        let html = book.chapters.flatMap(\.blocks).joined()
        XCTAssertTrue(html.contains(#"where the <a href="https://example.org/a?b=1&amp;c=2">historic ones</a> were found before, and"#), html)
        XCTAssertTrue(html.contains(#"<li><a href="http://example.org/">Curiosity</a> that lasts</li>"#), html)
        XCTAssertEqual(html.components(separatedBy: "<a ").count, 3, html)
    }

    func testPDFTitleComesFromItsFilenameLast() throws {
        let plain = Self.letter(title: nil)
        for (name, title) in [("NO-ALPHA-Annual-Letter-2026", "NO ALPHA Annual Letter 2026"), ("board_minutes_2026-12-26", "board minutes 2026-12-26"),
                              ("Letter - final draft", "Letter - final draft"), ("2401.12345v2", "2401.12345v2")] {
            XCTAssertEqual(try BookImporter.importPDF(data: plain, fallback: name).title, title)
        }
        // Tidying the title must not move a book already imported from a file.
        let file = try BookImporter.importPDF(data: plain, fallback: "Annual-Letter")
        XCTAssertEqual(file.url.absoluteString, BookCanonical.url(title: "Annual-Letter", byline: nil, sourceFormat: "pdf"))
        XCTAssertThrowsError(try BookImporter.importPDF(data: Data("%PDF-1.4".utf8), fallback: "Broken")) {
            XCTAssertEqual($0 as? BookImportError, .document)
        }
    }

    /// Each expected address is what canonicalUrl in share/lib/article-text.js
    /// gives. A manifest with any other stops the whole sync.
    func testSyncAddressIsWrittenAsTheSyncIndexWritesIt() throws {
        let cases = [
            ("https://a.com/x.pdf", "https://a.com/x.pdf"),
            ("https://A.com:443/x.pdf?download", "https://a.com/x.pdf?download="),
            ("https://a.com/get?path=/docs/a%20b.pdf&b=1+2&a=%2B", "https://a.com/get?a=%2B&b=1+2&path=%2Fdocs%2Fa+b.pdf"),
            ("https://a.com/a%20b.pdf?utm_source=x&s=1#page=2", "https://a.com/a%20b.pdf"),
            ("https://a.com/x/../y.pdf?z=1&Z=2&z=0", "https://a.com/y.pdf?Z=2&z=1&z=0"),
            ("https://a.com:8443/x.pdf?q=caf%C3%A9~!", "https://a.com:8443/x.pdf?q=caf%C3%A9%7E%21"),
            ("http://a.com", "http://a.com/"),
            ("https://a.com/x/%2e%2E/y.pdf", "https://a.com/y.pdf"),
            ("https://a.com/x/%2E./.%2e/b/.", "https://a.com/b/"),
            ("https://a.com/x/..", "https://a.com/"),
            ("https://a.com/a//../b", "https://a.com/a/b"),
            ("https://a.com/.well-known/a..b/%2e%2ex", "https://a.com/.well-known/a..b/%2e%2ex"),
            ("https://www.ft.com/r.pdf?accessToken=1&k=100%25", "https://www.ft.com/r.pdf?k=100%25"),
        ]
        for (raw, expected) in cases {
            XCTAssertEqual(Canonical.syncURL(try XCTUnwrap(URL(string: raw))).absoluteString, expected)
        }
    }

    func testMarkdownAndText() throws {
        let markdown = "# A Book\n## One\nAlpha\n~~~\n# Literal\n~~~\n## Two\n**Beta**"
        let book = try BookImporter.importFile(at: file(Data(markdown.utf8), name: "sample.markdown"))
        XCTAssertEqual(book.url.absoluteString, "https://read-with-spine.vercel.app/books/a-book-40439c3a6debe3e9")
        XCTAssertEqual(book.chapters.map(\.title), ["One", "Two"])
        XCTAssertEqual(book.chapters.first?.blocks.last, "<pre><code># Literal</code></pre>")
        XCTAssertEqual(book.chapters.last?.blocks, ["<p><strong>Beta</strong></p>"])
        XCTAssertEqual(book.chapters.last?.fingerprint, "fe6efdef185b5108")
        let multi = "# One\nAlpha\n# Two\n[Bad](javascript:evil)"
        let md = try BookImporter.importFile(at: file(Data(multi.utf8), name: "Book.md"))
        XCTAssertEqual(md.title, "One")
        XCTAssertEqual(md.chapters.map(\.title), ["One", "Two"])
        XCTAssertFalse(try XCTUnwrap(md.chapters.last).blocks.joined().contains("javascript:"))
        let text = try BookImporter.importFile(at: file(Data("# Text\n\n<b>Plain</b>".utf8), name: "Reader.txt"))
        XCTAssertEqual(text.title, "Text")
        XCTAssertEqual(text.chapters.first?.blocks, ["<p>&lt;b&gt;Plain&lt;/b&gt;</p>"])
    }

    func testLargePlainParagraphPreservesWordsAcrossChapters() throws {
        let text = String(repeating: "pages ", count: 20_000)
        let book = try BookImporter.importFile(at: file(Data(text.utf8), name: "Long.txt"))
        XCTAssertEqual(book.words, 20_000)
        XCTAssertEqual(book.chapters.map(\.id), ["ch-001", "ch-002", "ch-003", "ch-004"])
        XCTAssertEqual(book.chapters.map(\.words), [6_000, 6_000, 6_000, 2_000])
    }

    func testTextTitleAndParagraphBoundaries() throws {
        for ext in ["md", "markdown", "txt"] {
            let first = String(repeating: "word ", count: 5_999)
            let text = "\n\n# Notes\n\n" + first + "\n\ntwo words"
            let book = try BookImporter.importFile(at: file(Data(text.utf8), name: "other." + ext))
            XCTAssertEqual(book.title, "Notes")
            XCTAssertEqual(book.chapters.map(\.title), ["Notes", "Notes (2)"])
            XCTAssertEqual(book.chapters.map(\.words), [5_999, 2])
            let fallback = try BookImporter.importFile(at: file(Data("Opening\n# Later\nText".utf8), name: "Diary." + ext))
            XCTAssertEqual(fallback.title, "Diary")
        }
    }

    func testPDFRejectsEncryptedAndScannedDocuments() throws {
        let pdf = try XCTUnwrap(PDFDocument(data: report()))
        let url = try file(Data(), name: "Locked.pdf")
        XCTAssertTrue(pdf.write(to: url, withOptions: [.ownerPasswordOption: "owner", .userPasswordOption: "reader"]))
        XCTAssertThrowsError(try BookImporter.importFile(at: url)) { XCTAssertEqual($0 as? BookImportError, .locked) }
        let blank = PDFDocument()
        blank.insert(PDFPage(), at: 0)
        let scanned = try file(XCTUnwrap(blank.dataRepresentation()), name: "Scan.pdf")
        XCTAssertThrowsError(try BookImporter.importFile(at: scanned)) { XCTAssertEqual($0 as? BookImportError, .scanned) }
    }

    func testBookInbox() throws {
        let data = Data("# A book\nText".utf8)
        let path = try file(data, name: "Shared.md")
        let item = try Inbox.putBook(fileURL: path)
        defer { Inbox.removeBook(item) }
        let copy = Inbox.bookFileURL(for: item)
        XCTAssertEqual(copy.lastPathComponent, "Shared.md")
        XCTAssertEqual(try Data(contentsOf: copy), data)
        XCTAssertTrue(Inbox.waitingBooks().contains { $0.id == item.id })
        XCTAssertFalse(Inbox.waiting().contains { $0.url == copy })
        Inbox.removeBook(item)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertFalse(Inbox.waitingBooks().contains { $0.id == item.id })
        XCTAssertTrue(FileManager.default.fileExists(atPath: path.path))
        let unsupported = try file(data, name: "bad.zip")
        XCTAssertThrowsError(try Inbox.putBook(fileURL: unsupported))
        let temp = try file(data, name: "provider-copy")
        let typed = try Inbox.copyBook(fileURL: temp, title: "../Original", providerExtension: "md")
        defer { Inbox.removeBook(typed) }
        XCTAssertEqual(typed.filename, "Original.md")
        XCTAssertEqual(try Data(contentsOf: Inbox.bookFileURL(for: typed)), data)
        let symlink = path.deletingLastPathComponent().appendingPathComponent("link.md")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: path)
        XCTAssertThrowsError(try Inbox.putBook(fileURL: symlink))
        let big = try file(data, name: "big.pdf")
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(Inbox.maxBookBytes + 1))
        try handle.close()
        XCTAssertThrowsError(try Inbox.putBook(fileURL: big)) {
            XCTAssertEqual($0 as? BookFileError, .tooLarge)
        }
    }
}
