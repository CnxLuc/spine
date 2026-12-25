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
        let s1 = pageStream("Arrival", 1), s2 = pageStream("Departure", 2)
        var objects = [
            bookmarks ? "<< /Type /Catalog /Pages 2 0 R /Outlines 8 0 R >>" : "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 500 800] /Resources << /Font << /F1 5 0 R >> >> /Contents 6 0 R >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 500 800] /Resources << /Font << /F1 5 0 R >> >> /Contents 7 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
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
        var out = "%PDF-1.4\n"
        var offsets = [0]
        for (index, body) in objects.enumerated() {
            offsets.append(out.utf8.count)
            out += "\(index + 1) 0 obj\n\(body)\nendobj\n"
        }
        let xref = out.utf8.count
        out += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets.dropFirst() { out += String(format: "%010d 00000 n \n", offset) }
        out += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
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
