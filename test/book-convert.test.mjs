import { sampleMap } from './book-map-fixture.mjs';
import { needsPoppler, samplePdf } from './pdf-fixture.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { deflateRawSync, crc32 } from 'node:zlib';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { createServer } from 'node:http';
import { mkdtemp, readdir, readFile, symlink, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { bookArguments, buildBook, convertImport, convertToBook } from '../share/lib/book-convert.js';
import { openZip } from '../share/lib/epub-parser.js';
import { isLongPdf, parsePdfImport, parsePdfInfo, parsePdfXml, pdfToArticle, pdfToBook } from '../share/lib/pdf-converter.js';
import { loadPage, nameFromURL, privateHost } from '../share/lib/remote-page.js';
import { markdownToBook, urlsToBook } from '../share/lib/web-book.js';
import { callTool, refreshBookMap } from '../share/lib/intake.js';
import { mcpRequest } from '../share/api/mcp.js';
import { connect, createCode } from '../src/shared/sync-transport.js';
import { startShareServer } from './share-server.mjs';
import { inspectBook } from '../tools/spine-book.mjs';

const run = promisify(execFile);
const uint = (n, size = 4) => {
  const bytes = Buffer.alloc(size);
  if (size === 8) bytes.writeBigUInt64LE(BigInt(n));
  else bytes.writeUIntLE(n, 0, size);
  return bytes;
};
const short = n => uint(n, 2), long = n => uint(n, 8);

// Alternate stored and deflated members. Data descriptors deliberately leave
// local sizes empty, and ZIP64 fixtures place all offsets in extra fields.
function archive(files, wide = false) {
  const local = [], directory = [];
  let offset = 0;
  for (const [name, input] of Object.entries(files)) {
    const key = Buffer.from(name), data = Buffer.from(input);
    const method = local.length % 2 ? 8 : 0;
    const packed = method ? deflateRawSync(data) : data;
    const version = short(wide ? 45 : 20);
    const header = [version, short(8), short(method), uint(0)];
    const record = Buffer.concat([uint(0x04034b50), ...header, Buffer.alloc(12), short(key.length), short(0), key, packed,
      uint(0x08074b50), uint(crc32(data)), (wide ? long : uint)(packed.length), (wide ? long : uint)(data.length)]);
    local.push(record);
    const extra = wide ? Buffer.concat([short(1), short(24), long(data.length), long(packed.length), long(offset)]) : Buffer.alloc(0);
    const field = n => uint(wide ? 0xffffffff : n);
    directory.push(Buffer.concat([uint(0x02014b50), version, ...header, uint(crc32(data)), field(packed.length), field(data.length),
      short(key.length), short(extra.length), Buffer.alloc(10), field(offset), key, extra]));
    offset += record.length;
  }
  const dir = Buffer.concat(directory), count = directory.length;
  const records = wide ? [uint(0x06064b50), long(44), short(45), short(45), uint(0), uint(0), long(count), long(count),
    long(dir.length), long(offset), uint(0x07064b50), uint(0), long(offset + dir.length), uint(1)] : [];
  return Buffer.concat([...local, dir, ...records, uint(0x06054b50), uint(0), short(wide ? 65535 : count),
    short(wide ? 65535 : count), uint(dir.length), uint(wide ? 0xffffffff : offset), short(0)]);
}

function sampleEpub(nav) {
  const pixel = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=', 'base64');
  const resources = ['copyright.htm', 'Part_1.htm', 'chapter.htm', 'Footnote_7.xhtml', 'endnotes.htm', 'epilogue.htm'];
  const contents = nav
    ? '<nav epub:type="toc"><ol><li><a href="Part_1.htm">Book One</a><ol><li><a href="chapter.htm#one">One</a></li></ol></li></ol></nav>'
    : '<ncx><navMap><navPoint><navLabel><text>Book One</text></navLabel><content src="Part_1.htm"/>' +
      '<navPoint><navLabel><text>One</text></navLabel><content src="chapter.htm#one"/></navPoint></navPoint></navMap></ncx>';
  const opf = '<package><metadata><dc:title>Lanterns</dc:title><dc:creator>Ada</dc:creator><dc:subject>Fiction</dc:subject>' +
    (nav ? '' : '<meta name="cover" content="img"/>') + '</metadata><manifest>' +
    resources.map((f, i) => '<item id="c' + i + '" href="' + f + '" media-type="application/xhtml+xml"/>').join('') +
    '<item id="contents" href="toc" ' + (nav ? 'properties="nav"' : 'media-type="application/x-dtbncx+xml"') + '/>' +
    '<item id="img" href="art.png" media-type="image/png" ' + (nav ? 'properties="cover-image"' : '') + '/>' +
    '<item id="image" href="other.png" media-type="image/png"/></manifest><spine toc="contents">' +
    resources.map((f, i) => '<itemref idref="c' + i + '"/>').join('') + '</spine></package>';
  return archive({
    'META-INF/container.xml': '<container><rootfiles><rootfile full-path="OPS/book.opf"/></rootfiles></container>',
    'OPS/book.opf': opf, 'OPS/toc': contents, 'OPS/art.png': pixel, 'OPS/other.png': pixel,
    'OPS/copyright.htm': '<body><p>Discard this</p></body>',
    'OPS/Part_1.htm': '<body epub:type="part"><h1>Book One</h1></body>',
    'OPS/chapter.htm': '<body><div><h1 id="one">One</h1><p onclick="evil()">A <i>light</i> <b>shone</b>.' +
      '<sup><a href="Footnote_7.xhtml#fn7">7</a></sup><a href="#local">2</a><a href="endnotes.htm#n">3</a></p>' +
      '<aside epub:type="footnote" id="local"><p>Local note.</p></aside><h3>Evidence</h3><blockquote>A quote.</blockquote>' +
      '<table><tr><td>Cell</td></tr></table><figure><img src="other.png" onerror="evil()"/></figure>' +
      '<p><a href="javascript:evil()">Safe</a><script>evil()</script></p></div></body>',
    'OPS/Footnote_7.xhtml': '<body><p class="footnote"><a id="fn7" href="chapter.htm#back">7</a>Remote note.</p></body>',
    'OPS/endnotes.htm': '<body><h2>Endnotes</h2><ol><li id="n" epub:type="endnote">Another note.</li></ol></body>',
    'OPS/epilogue.htm': '<body><h1>Epilogue</h1><p>It went out.</p></body>',
  }, nav);
}

for (const nav of [false, true]) test(nav ? 'EPUB 3 Nav and ZIP64' : 'EPUB 2 NCX and data descriptors', async () => {
  const book = await convertToBook(sampleEpub(nav));
  const { meta, chapters } = book.manifest;
  assert.equal(meta.bookMode, 'fiction');
  assert.equal(meta.byline, 'Ada');
  assert.match(meta.cover, /^data:image\/(png|jpeg);base64,/);
  assert.ok(meta.cover.length <= 60000);
  assert.deepEqual(chapters.map(c => [c.title, c.matter]), [['One', 'body'], ['Epilogue', 'back']]);
  assert.equal(chapters[0].part, 'Book One');
  const first = book.chapters[0], html = first.blocks.join('');
  assert.equal(first.id, 'ch-001');
  assert.equal(first.footnotes['fn-1'].text, 'Remote note.');
  assert.equal(first.footnotes['fn-2'].text, 'Local note.');
  assert.equal(first.footnotes['fn-3'].text, 'Another note.');
  assert.match(html, /<sup class="fn"><a href="#fn-1" class="jump" data-jump="fn-1">7<\/a><\/sup>/);
  assert.doesNotMatch(html, /onclick|onerror|evil|javascript|script|note\.|<sup><sup/);
  for (const tag of ['h3', 'em', 'strong', 'blockquote', 'table', 'figure', 'img']) assert.ok(html.includes('<' + tag));
  assert.match(html, /src="data:image\//);
  const input = bookArguments(book);
  assert.deepEqual(buildBook(input, input.chapters), book);
  assert.throws(() => openZip(Buffer.alloc(50)), /EPUB/);
});

test('PDF XML recovers outline, paragraphs, typography, lists and removes repeated margins', () => {
  const line = (top, text, font = 1, left = 40) => '<text top="' + top + '" left="' + left + '" width="320" font="' + font + '">' + text + '</text>';
  const page = (n, body) => '<page height="800" number="' + n + '">' + line(10, 'Running header') + body +
    line(751, 'Internal draft') + line(780, 'Page ' + n + ' of 2') + '</page>';
  const xml = '<pdf2xml><fontspec id="1" size="12"/><fontspec id="2" size="21"/><fontspec id="3" size="14"/>' +
    page(1, line(100, 'Arrival', 2) + line(150, 'An exam-') + line(166, 'ple of a well-') + line(182, 'known fact.') +
      line(215, 'Other findings', 3) + line(240, '• The first item') + line(255, '• Another item')) +
    page(2, line(100, 'Departure', 2) + line(150, 'A paragraph with enough words to establish body font size.') +
      line(180, '“A quoted passage.”', 1, 80) + line(212, '1. First') + line(228, '2. Second')) +
    '<outline><item page="1">Arrival</item><item page="2">Departure</item></outline></pdf2xml>';
  const book = parsePdfXml(xml, { title: 'Journeys' });
  assert.deepEqual(book.chapters.map(c => c.title), ['Arrival', 'Departure']);
  const html = book.chapters.flatMap(c => c.blocks).join('');
  assert.match(html, /An example of a well-known fact\./);
  assert.match(html, /<h3>Other findings<\/h3>/);
  for (const tag of ['ul', 'blockquote', 'ol']) assert.ok(html.includes('<' + tag + '>'));
  assert.doesNotMatch(html, /Running header|Internal draft|Page [12]/);
  assert.throws(() => parsePdfXml('<page></page>'), /OCR/);
});

// Each line is [top, text, left, font, width]. Font 1 is the body, 2 a chapter heading.
const pdfXml = (...pages) => '<pdf2xml><fontspec id="1" size="17"/><fontspec id="2" size="23"/>' + pages.map((lines, i) =>
  '<page height="1263" number="' + (i + 1) + '">' + lines.map(([top, text, left = 45, font = 1, width = text.replace(/<[^>]*>/g, '').length * 8]) =>
    '<text top="' + top + '" left="' + left + '" width="' + width + '" font="' + font + '">' + text + '</text>').join('') + '</page>').join('') + '</pdf2xml>';
const heading = text => [134, '<b>' + text + '</b>', 45, 2];
const htmlOf = book => book.chapters.flatMap(c => c.blocks).join('');

test('PDF sections that repeat their heading on every page stay one chapter', () => {
  const book = parsePdfXml(pdfXml(
    [heading('Search'), [178, 'We found that many originally']],
    [heading(' SEARCH '), [178, 'came from the same place.']],
    [heading('Select'), [178, 'We begin with the person.']],
    [heading('Select'), [178, 'Then we look at the work.']],
    [[178, 'More on the work.'], [400, '<b>Search</b>', 45, 2], [440, 'A later section may reuse a name.']],
  ), { title: 'Letter' });
  assert.deepEqual(book.chapters.map(c => c.title), ['Search', 'Select', 'Search']);
  assert.deepEqual(book.chapters[0].blocks, ['<p>We found that many originally came from the same place.</p>']);
  assert.deepEqual(book.chapters[1].blocks, ['<p>We begin with the person.</p>', '<p>Then we look at the work.</p>', '<p>More on the work.</p>']);
});

test('a section heading on many neighbouring pages survives, a title on every page does not', () => {
  const pages = ['Search', 'Search', 'Search', 'Search', 'Serve', 'Serve'].map((name, i) => [[20, 'The Letter', 45, 2], heading(name), [178, 'Page ' + 'abcdef'[i] + ' has a full sentence.']]);
  const book = parsePdfXml(pdfXml(...pages), { title: 'T' });
  assert.deepEqual(book.chapters.map(c => c.title), ['Search', 'Serve']);
  assert.equal(book.chapters[0].blocks.length, 4);
  assert.doesNotMatch(htmlOf(book), /The Letter/);
});

test('PDF dashes open lists only where a list stands', () => {
  const convert = (...lines) => htmlOf(parsePdfXml(pdfXml([heading('One'), ...lines], [heading('Two'), [178, 'More text here.']]), { title: 'T' }));
  assert.match(convert([178, 'This work proved highly accretive'], [199, '– as of today, almost half of them stayed.']),
    /<p>This work proved highly accretive – as of today, almost half of them stayed\.<\/p>/);
  assert.match(convert([178, 'Providing both creates output:'], [199, '– a flywheel. It is part of how we work.', 211]), /<p>Providing both creates output: – a flywheel\. It is part of how we work\.<\/p>/);
  assert.doesNotMatch(convert([178, 'Providing both creates output:'], [199, '– a flywheel. It is part of how we work.', 211]), /<ul>/);
  assert.match(convert([178, 'We offer:'], [199, '– hiring help'], [220, '– introductions']), /<ul><li>hiring help<\/li><li>introductions<\/li><\/ul>/);
  assert.match(convert([178, 'We offer three things.'], [199, '- Hiring help'], [220, '- Introductions']), /<ul><li>Hiring help<\/li><li>Introductions<\/li><\/ul>/);
  assert.match(convert([178, '• Research on the past'], [199, '– this is why we read – and notes', 60]),
    /<ul><li>Research on the past – this is why we read – and notes<\/li><\/ul>/);
});

test('PDF gaps in prose are not tables, and aligned or numeric rows still are', () => {
  const convert = (...lines) => htmlOf(parsePdfXml(pdfXml([heading('One'), ...lines], [heading('Two'), [178, 'More text here.']]), { title: 'T' }));
  const prose = convert([178, 'helps us conceptualize the individual', 216, 1, 336], [178, '– this', 756, 1, 54],
    [199, 'also helps us calibrate', 45, 1, 196], [199, '. Our analysis begins', 493, 1, 333],
    [220, 'dense', 45, 1, 56], [220, '; about', 285, 1, 65], [220, 'of the individuals were', 383, 1, 212], [220, '– defined by', 721, 1, 118],
    [241, 'overall set and hence why', 45, 1, 213], [241, 'talent clusters are', 577, 1, 224],
    [262, 'over', 45, 1, 45], [262, 'of the historic individuals.', 134, 1, 552]);
  assert.doesNotMatch(prose, /<table|<ul/);
  assert.match(prose, /individual – this also helps us calibrate\. Our analysis begins dense; about of/);
  const table = convert([178, 'Region', 45, 1, 60], [178, 'Partner', 300, 1, 60], [199, 'Europe', 45, 1, 60], [199, 'Ada', 300, 1, 30],
    [220, 'Asia', 45, 1, 60], [220, 'Grace', 300, 1, 50]);
  assert.match(table, /<table><tbody><tr><td>Region<\/td><td>Partner<\/td><\/tr><tr><td>Europe<\/td><td>Ada<\/td><\/tr><tr><td>Asia<\/td>/);
  const figures = convert([178, 'Year', 45, 1, 40], [178, 'Return', 400, 1, 60], [199, '2025', 45, 1, 40], [199, '12.5%', 440, 1, 40],
    [220, '2026', 45, 1, 40], [220, '–', 470, 1, 8], [241, '2027', 45, 1, 40], [241, '(3%)', 445, 1, 35]);
  assert.match(figures, /<td>Return<\/td>.*<td>12\.5%<\/td>/);
});

test('PDF links keep their extent through line joins, and only web links survive', () => {
  const book = parsePdfXml(pdfXml([heading('One'),
    [178, 'He wrote a <a href="https://example.org/a?b=1&amp;c=2">descrip-</a>'], [199, '<a href="https://example.org/a?b=1&amp;c=2">tion</a>: a frank one.'],
    [241, '<a href="javascript:alert(1)">Run</a> <a href="file:///etc/passwd">file</a> <a href="https://me:pw@example.org/">login</a> <a href="letter.html#3">page</a> 1 &lt; 2.']],
  [heading('Two'), [178, 'More text here.']]), { title: 'T' });
  assert.deepEqual(book.chapters[0].blocks, [
    '<p>He wrote a <a href="https://example.org/a?b=1&amp;c=2">description</a>: a frank one.</p>',
    '<p>Run file login page 1 &lt; 2.</p>',
  ]);
});

test('PDF metadata and a cover page fill in what the caller left out', () => {
  const info = parsePdfInfo('Title:           Annual  Letter (2026)\nSubject:         Venture\nAuthor:          Ada Lovelace\nCreationDate:    2026-12-30T10:00:00Z\n');
  assert.deepEqual(info, { title: 'Annual Letter (2026)', author: 'Ada Lovelace', subject: 'Venture', created: '2026-12-30' });
  assert.equal(parsePdfInfo('Title: Microsoft Word - The Long View.docx').title, 'The Long View');
  for (const junk of ['untitled', 'Microsoft Word - final_v3.docx', 'Document1', 'C:\\docs\\x', '12345', '']) {
    assert.equal(parsePdfInfo('Title: ' + junk + '\nAuthor: Microsoft Office User').title, '', junk);
  }
  assert.equal(parsePdfInfo('Author: Microsoft Office User').author, '');
  const xml = pdfXml([[166, 'Annual Letter', 378, 2], [196, '2026', 428], [233, 'Nova', 400], [260, 'By Grace Hopper', 385], [1112, 'December 31st, 2026', 369]],
    [heading('Mission'), [178, 'We look for people.']], [heading('Search'), [178, 'We look everywhere.']]);
  const { manifest: { meta, chapters } } = parsePdfXml(xml, { fallback: 'file' }, info);
  assert.deepEqual(chapters.map(c => c.title), ['Mission', 'Search']);
  assert.deepEqual([meta.title, meta.byline, meta.published, meta.subtitle], ['Annual Letter (2026)', 'Ada Lovelace', 'December 31st, 2026', 'Nova']);
  const bare = parsePdfXml(xml, { fallback: 'file' }).manifest.meta;
  assert.deepEqual([bare.title, bare.byline], ['Annual Letter', 'Grace Hopper']);
  const given = parsePdfXml(xml, { title: 'Mine', byline: 'Me', published: '2020' }, info).manifest.meta;
  assert.deepEqual([given.title, given.byline, given.published], ['Mine', 'Me', '2020']);
});

test('a PDF is an article until 50 pages or 15,000 words, unless told otherwise', () => {
  for (const [pageCount, words, long] of [[49, 14999, false], [50, 1, true], [1, 15000, true], [9, 1592, false]]) {
    assert.equal(isLongPdf({ pageCount, words }), long, pageCount + ' pages, ' + words + ' words');
  }
  const xml = pdfXml([heading('Mission'), [178, 'We look for people.']], [heading('Search'), [178, 'We look everywhere.']]);
  const kind = (options, info) => parsePdfImport(xml, { title: 'Letter', ...options }, info).kind;
  assert.equal(kind(), 'article');
  assert.equal(kind({}, { pages: 49 }), 'article');
  assert.equal(kind({}, { pages: 50 }), 'book');
  assert.equal(kind({ as: 'article' }, { pages: 50 }), 'article');
  assert.equal(kind({ as: 'book' }), 'book');
  assert.throws(() => kind({ as: 'poem' }), /auto, article or book/);
  assert.equal(parsePdfInfo('Pages:           9\n').pages, 9);
  const wordy = pdfXml(...['One', 'Two'].map(t => [heading(t), [178, 'word '.repeat(7600)]]));
  const { kind: long, book } = parsePdfImport(wordy, { title: 'Long' });
  assert.deepEqual([long, book.pageCount, book.manifest.meta.words], ['book', 2, 15200]);
});

test('a PDF article is one piece with a heading for each section, links and metadata', () => {
  const cover = [[166, 'Annual Letter', 378, 2], [196, '2026', 428], [233, 'Nova', 400], [1112, 'December 31st, 2026', 369]];
  const xml = pdfXml(cover, [heading('R&amp;D'), [178, 'We <a href="https://example.org/a?b=1&amp;c=2">look</a> for people.']],
    [heading('Search'), [178, 'We look everywhere.']]);
  const { article } = parsePdfImport(xml, { fallback: 'file' }, { title: 'Annual Letter (2026)' });
  assert.deepEqual(article, {
    title: 'Annual Letter (2026)', byline: 'Nova', siteName: 'Nova', published: 'December 31st, 2026', pageCount: 3, words: 7,
    blocks: ['<h2>R&amp;D</h2>', '<p>We <a href="https://example.org/a?b=1&amp;c=2">look</a> for people.</p>', '<h2>Search</h2>', '<p>We look everywhere.</p>'],
  });
  const given = parsePdfImport(xml, { url: 'https://www.example.org/a.pdf?utm_source=x#page=2', byline: 'By Ada', published: '2020' }).article;
  assert.deepEqual([given.url, given.siteName, given.byline, given.published], ['https://www.example.org/a.pdf', 'example.org', 'Ada', '2020']);
  assert.equal(parsePdfImport(xml, { url: 'https://example.org/a.pdf', siteName: 'Nova Global' }).article.siteName, 'Nova Global');
  assert.throws(() => parsePdfImport(xml, { url: 'file:///a.pdf' }), /HTTP/);
  // A heading that would only say the title again is left out.
  const lone = parsePdfImport(pdfXml([heading('Search'), [178, 'We look everywhere.']]), { title: 'Letter' }).article;
  assert.deepEqual([lone.blocks, lone.siteName], [['<p>We look everywhere.</p>'], 'PDF']);
  const named = parsePdfImport(pdfXml([heading('Search'), [178, 'We look everywhere.']], [heading('Select'), [178, 'We choose with care.']]), { title: 'search' }).article;
  assert.deepEqual(named.blocks, ['<p>We look everywhere.</p>', '<h2>Select</h2>', '<p>We choose with care.</p>']);
});

test('a PDF converts the same from a path and a Buffer, and leaves no temporary files', needsPoppler, async () => {
  const pdf = samplePdf(), file = join(await mkdtemp(join(tmpdir(), 'spine-book-test-')), 'harbour.pdf');
  await writeFile(file, pdf);
  const leftovers = async () => (await readdir(tmpdir())).filter(f => f.startsWith('spine-pdf-')).sort();
  const before = await leftovers();
  const book = await convertToBook(file);
  assert.deepEqual([book.manifest.meta.title, book.manifest.meta.byline], ['Harbour Lights', 'Ada']);
  assert.deepEqual(book.chapters.map(c => c.title), ['One part', 'Two part']);
  assert.deepEqual(await pdfToBook(pdf, { fallback: 'harbour' }), book);
  assert.deepEqual(await convertToBook(pdf), book);
  assert.equal(book.pageCount, 2);
  const { kind, article } = await convertImport(file);
  assert.equal(kind, 'article');
  assert.deepEqual(article.blocks.filter(b => b.startsWith('<h2>')), ['<h2>One part</h2>', '<h2>Two part</h2>']);
  assert.ok(!('url' in article));
  assert.deepEqual(await pdfToArticle(pdf, { fallback: 'harbour' }), article);
  assert.equal((await convertImport(file, { as: 'book' })).kind, 'book');
  assert.equal((await convertImport(samplePdf(50))).kind, 'book');
  assert.equal((await convertImport(samplePdf(49))).kind, 'article');
  await assert.rejects(pdfToBook(Buffer.from('%PDF-1.4 broken')), /PDF/);
  assert.deepEqual(await leftovers(), before);
});

async function website(t, routes) {
  const server = createServer((request, response) => {
    const [status, headers, body] = routes[request.url] ?? [404, {}, ''];
    response.writeHead(status, headers).end(body);
  });
  await new Promise(done => server.listen(0, '127.0.0.1', done));
  t.after(() => server.close());
  return 'http://127.0.0.1:' + server.address().port;
}

test('PDF links import by type, extension or signature, and web pages still take the web route', needsPoppler, async t => {
  const pdf = samplePdf(), octets = { 'content-type': 'application/octet-stream' };
  const origin = await website(t, {
    '/typed': [200, { 'content-type': 'application/pdf; charset=binary' }, pdf],
    '/On-Talent_Investing.pdf': [200, octets, pdf], '/bytes': [200, { 'content-type': 'text/plain' }, pdf],
    '/moved': [302, { location: '/typed' }, ''], '/store': [302, { location: '/typed?X-Amz-Signature=abc' }, ''],
    '/typed?X-Amz-Signature=abc': [200, { 'content-type': 'application/pdf' }, pdf],
    '/page': [200, { 'content-type': 'text/html' }, '<article><h1>Essay</h1><p>On <a href="/more">light</a>, not %PDF-.</p></article>'],
    '/loop': [302, { location: '/loop' }, ''], '/inward': [302, { location: 'file:///etc/passwd' }, ''],
  });
  const local = { local: true };
  // The link as given is the book's address, wherever it redirects.
  for (const path of ['/typed', '/On-Talent_Investing.pdf', '/bytes', '/moved', '/store']) {
    const { manifest: { meta } } = await convertToBook(origin + path, local);
    assert.deepEqual([meta.url, meta.sourceFormat, meta.title], [origin + path, 'pdf', 'Harbour Lights'], path);
  }
  const { article } = await convertImport(origin + '/store', local);
  assert.deepEqual([article.url, article.siteName, article.title], [origin + '/store', '127.0.0.1', 'Harbour Lights']);
  assert.equal((await convertImport(origin + '/page', local)).kind, 'book');
  await assert.rejects(convertImport(origin + '/page', { ...local, as: 'article' }), /Only a PDF/);
  assert.equal((await convertToBook([origin + '/typed'], { ...local, url: 'https://example.org/letter' })).manifest.meta.url, 'https://example.org/letter');
  const page = await convertToBook(origin + '/page', local);
  assert.equal(page.manifest.meta.sourceFormat, 'web');
  assert.deepEqual(page.chapters[0].blocks, ['<p>On <a href="' + origin + '/more">light</a>, not %PDF-.</p>']);
  await assert.rejects(convertToBook(origin + '/page', { ...local, pdfOnly: true }), /isn’t a PDF/);
  await assert.rejects(convertToBook([origin + '/page', origin + '/typed'], local), /on its own/);
  await assert.rejects(convertToBook(origin + '/missing', local), /404/);
  await assert.rejects(convertToBook(origin + '/loop', local), /too many/);
  await assert.rejects(convertToBook(origin + '/inward', local), /can’t open/);
  await assert.rejects(loadPage(origin + '/typed', { ...local, largest: 100 }), /too big/);
  const fetchPage = async () => new Response(pdf, { headers: { 'content-type': 'application/pdf' } });
  assert.equal((await convertToBook('https://example.org/a.pdf', { fetchPage })).manifest.meta.url, 'https://example.org/a.pdf');
  assert.equal(nameFromURL('https://example.org/files/On-Talent_Investing.pdf?x=1'), 'On Talent Investing');
});

test('downloads refuse private addresses, by name, number or lookup', async t => {
  let asked = 0;
  const server = createServer((_, response) => { asked++; response.end('secret'); });
  await new Promise(done => server.listen(0, '127.0.0.1', done));
  t.after(() => server.close());
  const { port } = server.address();
  for (const host of ['127.0.0.1', 'localhost', 'localhost.', '2130706433', '[::1]', '[::ffff:127.0.0.1]', '0.0.0.0']) {
    await assert.rejects(convertToBook('http://' + host + ':' + port + '/a.pdf'), /private network/, host);
  }
  await assert.rejects(convertToBook(['http://localhost:' + port + '/1', 'http://localhost:' + port + '/2']), /private network/);
  assert.equal(asked, 0);
  for (const host of ['10.1.2.3', '192.168.1.1', '172.20.0.1', '169.254.169.254', '100.100.1.1', '[fd00::1]', '[fe80::1]', 'nas.local',
    '198.18.0.1', '198.19.255.1', '[64:ff9b::a00:1]', '[2002:a00:1::1]', '[fec0::1]', '[::ffff:10.0.0.1]']) assert.ok(privateHost(host), host);
  for (const host of ['example.org', '93.184.216.34', '172.32.0.1', '198.20.0.1', '[2606:2800::1]', '10.example.org', 'local.example.org']) assert.ok(!privateHost(host), host);
});

test('Markdown hierarchy, code fences, URL identity and natural folder order', async () => {
  const book = markdownToBook('# A Book\n## One\nAlpha\n~~~\n# Literal\n~~~\n## Two\n**Beta**', { byline: 'By Ada' });
  assert.deepEqual(book.chapters.map(c => c.title), ['One', 'Two']);
  assert.match(book.manifest.meta.url, /^https:\/\/read-with-spine.vercel.app\/books\/a-book-[0-9a-f]{16}$/);
  assert.equal(book.manifest.meta.url, markdownToBook('# One\nText\n# Two\nMore', { title: 'A  BOOK', byline: 'ada' }).manifest.meta.url);
  const dir = await mkdtemp(join(tmpdir(), 'spine-book-test-'));
  await writeFile(join(dir, '10.md'), '# Last\nLater.');
  await writeFile(join(dir, '2.md'), '# First\nEarlier.');
  const folder = await convertToBook(dir);
  assert.deepEqual(folder.chapters.map(c => c.title), ['First', 'Last']);
  const out = join(dir, 'out');
  await run(process.execPath, ['tools/spine-book.mjs', 'convert', dir, '--out', out]);
  assert.deepEqual(JSON.parse(await readFile(join(out, 'manifest.json'))), folder.manifest);
  assert.deepEqual(JSON.parse(await readFile(join(out, 'ch-001.json'))), folder.chapters[0]);
  const link = join(dir, 'spine-book');
  await symlink(join(process.cwd(), 'tools/spine-book.mjs'), link);
  assert.deepEqual(JSON.parse((await run(link, ['inspect', dir])).stdout), inspectBook(folder));
  const result = await run(process.execPath, ['tools/spine-intake.mjs', 'import', dir, '--dry-run', '--map', '--published', 'May 2026']);
  assert.deepEqual(JSON.parse(result.stdout), { ...inspectBook(folder), published: 'May 2026' });
});

test('web series extracts articles, resolves relative links and strips navigation and active content', async () => {
  const urls = ['https://example.org/one?utm_source=abc', 'https://example.org/two'];
  const book = await urlsToBook(urls, { title: 'Paths' }, { fetchPage: async url =>
    '<main><nav>Menu</nav><article><h1>Part ' + (urls.indexOf(url) + 1) + '</h1><p>Page <a href="/more">link</a></p>' +
    '<script>alert(1)</script><footer>Subscribe</footer></article></main>' });
  assert.equal(book.manifest.meta.url, 'https://example.org/one');
  assert.deepEqual(book.chapters.map(c => c.title), ['Part 1', 'Part 2']);
  assert.deepEqual(book.chapters[0].blocks, ['<p>Page <a href="https://example.org/more">link</a></p>']);
  await assert.rejects(urlsToBook(['file:///etc']), /HTTP/);
});

const sample = { title: 'Lanterns', chapters: [{ title: 'First', markdown: 'A bright **lamp**.' },
  { title: 'Second', blocks: ['<p>The last light.</p>'] }] };
const bookMap = sampleMap(10, 'A light.');
async function library(t) {
  const server = await startShareServer();
  t.after(() => server.close());
  const code = await createCode(server.origin, server.key);
  return { ...server, code, remote: await connect(server.origin, code) };
}

test('mixed encrypted library, paginated text, progress, concurrent overwrite, map and retirement', async t => {
  const { remote, files } = await library(t);
  const call = (name, args) => callTool(remote, 'spine_' + name, args);
  const article = await call('add', { title: 'Signal', markdown: 'Text.' });
  const { url } = await call('add_book', { ...sample, bookMap });
  assert.equal(files.size, 6);
  assert.doesNotMatch(JSON.stringify([...files]), /Lanterns|light|Signal/);
  const page = await call('list', { format: 'json' });
  assert.deepEqual(page.items.map(c => c.kind).sort(), ['article', 'book']);
  assert.equal(page.items.find(c => c.url === url).chapterCount, 2);
  assert.equal((await call('get_book', { url })).bookMap.thesis, 'A light.');
  const first = await call('get_book', { url, chapter: 'ch-001', max_chars: 3, include_map: true });
  assert.equal(first.text, 'A b');
  assert.deepEqual(first.bookMap, bookMap);
  assert.equal((await call('get_book', { url, chapter: 1, offset: first.next_offset })).text, 'right lamp.');
  await assert.rejects(call('add_book', sample), /overwrite/);
  await assert.rejects(call('add', { url, title: 'Article', markdown: 'Text', overwrite: true }), /different kind/);
  await assert.rejects(call('add_book', { ...sample, chapters: [{ title: 'Empty', blocks: [1] }] }), /Invalid/);
  const old = await remote.read();
  const item = old.value.items[url];
  item.position = { chapter: 'ch-001', bookRatio: 0.25, at: 20 };
  item.chapterProgress['ch-001'] = { ratio: 0.5, at: 20 };
  const notes = 'a'.repeat(32);
  await remote.write(notes, { text: 'notes' });
  item.chapterNotes['ch-001'] = { blob: notes, at: 20 };
  await remote.write('index', old.value, old.version);
  let attempts = 0, uploads = 0;
  const race = { ...remote, async write(name, ...args) {
    if (name !== 'index') uploads++;
    else if (++attempts === 1) {
      const { value, version } = await remote.read();
      value.items[url].marks.a = { chapter: 'ch-001', note: 'Look here', at: 21 };
      await remote.write('index', value, version);
    }
    return remote.write(name, ...args);
  }, async remove(name) {
    assert.notEqual((await remote.read()).value.items[url].manifest, item.manifest);
    return remote.remove(name);
  } };
  await callTool(race, 'spine_add_book', { ...sample, overwrite: true });
  assert.equal(attempts, 2);
  assert.equal(uploads, 3);
  assert.equal(files.size, 5);
  const updated = await call('get_book', { url });
  assert.equal(updated.progress, 0.25);
  assert.equal(updated.marks.a.note, 'Look here');
  assert.equal(updated.chapterProgress['ch-001'].ratio, 0.5);
  assert.equal(updated.hasBookMap, false);
  await refreshBookMap(remote, url, async book => {
    assert.equal(book.chapters.length, 2);
    return bookMap;
  });
  assert.equal(files.size, 6);
  await call('add_book', { ...sample, bookMap, overwrite: true, resetReadingState: true });
  assert.deepEqual((await call('get_book', { url })).marks, {});
  const saved = await remote.read();
  await remote.write(notes, {});
  saved.value.items[url].chapterNotes['ch-001'] = { blob: notes, at: 30 };
  await remote.write('index', saved.value, saved.version);
  await call('remove', { url });
  assert.equal(files.size, 2);
  assert.equal((await call('get', { url: article.url })).text, 'Text.');
});

test('failed publish cleans only guaranteed unpublished uploads', async t => {
  const { remote, files } = await library(t);
  const conflict = { ...remote, write(name, ...args) {
    if (name === 'index') throw Object.assign(new Error('retry'), { status: 409 });
    return remote.write(name, ...args);
  } };
  await assert.rejects(callTool(conflict, 'spine_add_book', sample), /four attempts/);
  assert.equal(files.size, 0);
  const uncertain = { ...remote, async write(name, ...args) {
    await remote.write(name, ...args);
    if (name === 'index') throw new Error('interrupted');
  } };
  await assert.rejects(callTool(uncertain, 'spine_add_book', sample), /interrupted/);
  assert.equal(files.size, 4);
  const url = Object.keys((await remote.read()).value.items)[0];
  assert.equal((await callTool(remote, 'spine_get_book', { url, chapter: 2 })).text, 'The last light.');
});

test('MCP tool discovery and local-only file import interoperate with HTTP book retrieval', async t => {
  const { code, key, syncStore, origin } = await library(t);
  const request = (method, params) => JSON.stringify({ id: 1, jsonrpc: '2.0', method, params });
  const rpc = async body => (await mcpRequest(new Request('https://example.org/api/mcp', {
    method: 'POST', headers: { authorization: 'Bearer ' + code }, body,
  }), { key, store: syncStore })).json();
  const invalid = await rpc(request('tools/call', {
    name: 'spine_add_book', arguments: { ...sample, bookMap: { v: 1, synthesis: {}, chapters: {} } },
  }));
  assert.equal(invalid.result.isError, true);
  assert.match(invalid.result.content[0].text, /book map/);
  const list = request('tools/list', {});
  const discovery = (await rpc(list)).result;
  assert.equal(discovery.nextCursor, undefined);
  assert.deepEqual(discovery.tools.map(t => t.name).filter(name => name.endsWith('_book')), ['spine_add_book', 'spine_get_book']);
  const file = join(await mkdtemp(join(tmpdir(), 'spine-book-test-')), 'book.md');
  await writeFile(file, '# Harbour\n## Morning\nA ship.');
  const add = request('tools/call', { name: 'spine_import_file', arguments: { path: file } });
  const remotePdf = request('tools/call', { name: 'spine_import_url', arguments: { url: 'http://127.0.0.1:9/a.pdf' } });
  const notFile = request('tools/call', { name: 'spine_import_file', arguments: { path: 'https://example.org/a.pdf' } });
  assert.equal((await rpc(add)).error.code, -32602);
  const result = await new Promise((resolve, reject) => {
    const child = execFile(process.execPath, ['mcp/spine-mcp.mjs'], {
      env: { PATH: process.env.PATH, SPINE_SYNC_SERVER: origin, SPINE_SYNC_CODE: code },
    }, (error, stdout) => error ? reject(error) : resolve(stdout.trim().split('\n').map(s => JSON.parse(s))));
    child.stdin.end([list, add, remotePdf, notFile].join('\n') + '\n');
  });
  assert.equal(result[0].result.tools.at(-1).name, 'spine_import_file');
  assert.equal(result[0].result.tools.at(-2).name, 'spine_import_url');
  assert.match(result[2].result.content[0].text, /private network/);
  assert.match(result[3].result.content[0].text, /local file path/);
  assert.equal((await rpc(remotePdf)).error.code, -32602);
  const { url } = result[1].result.structuredContent;
  const get = await rpc(request('tools/call', { name: 'spine_get_book', arguments: { url, chapter: 1 } }));
  assert.equal(get.result.structuredContent.text, 'A ship.');
});

test('a very long text block splits safely and keeps each word in order', () => {
  const words = Array.from({ length: 22000 }, (_, i) => 'line' + i);
  const book = markdownToBook(words.join(' '), { title: 'Long draft' });
  assert.ok(book.chapters.length >= 3);
  assert.equal(book.manifest.meta.words, words.length);
  assert.equal(book.chapters.flatMap(c => c.blocks).map(p => p.slice(3, -4)).join(' '), words.join(' '));
  assert.ok(inspectBook(book).largestChapterBytes < 1500000);
});

test('CLI remapping follows the paired mode and discards a result when it changes mid-run', async t => {
  const { remote, files } = await library(t);
  const { url } = await callTool(remote, 'spine_add_book', { ...sample, bookMode: 'nonfiction' });
  async function changeMode(mode) {
    const { value, version } = await remote.read();
    const item = value.items[url];
    item.bookMode = { value: mode, at: item.bookMode.at + 1 };
    await remote.write('index', value, version);
  }
  await changeMode('fiction');
  const fiction = { ...bookMap, synthesis: { ...bookMap.synthesis, bookMode: 'fiction' } };
  await refreshBookMap(remote, url, ({ manifest }) => {
    assert.equal(manifest.meta.bookMode, 'fiction');
    return fiction;
  });
  const before = (await remote.read()).value.items[url];
  const keys = [...files.keys()];
  await assert.rejects(refreshBookMap(remote, url, async ({ manifest }) => {
    assert.equal(manifest.meta.bookMode, 'fiction');
    await changeMode('nonfiction');
    return fiction;
  }), /changed/);
  const after = (await remote.read()).value.items[url];
  assert.equal(after.bookMode.value, 'nonfiction');
  assert.deepEqual(after.bookMap, before.bookMap);
  assert.deepEqual([...files.keys()], keys);
});

test('intake rejects incomplete or mistyped persisted maps before uploading any content', async t => {
  const { remote, files } = await library(t);
  for (const invalidate of [
    m => delete m.model, m => { m.model = ' '; }, m => delete m.createdAt, m => { m.createdAt = Infinity; },
    m => delete m.synthesis, m => delete m.synthesis.arc, m => { m.synthesis.thesis = ''; },
    m => { m.synthesis.bookMode = 'unknown'; }, m => delete m.synthesis.readingPaths.deepPath.note,
    m => { m.synthesis.readingPaths.fastPath.minutes = 1.5; }, m => { m.synthesis.readingPaths.fastPath.chapters = [2]; },
    m => delete m.synthesis.coreConcepts[0].summary, m => { m.synthesis.tensionsAndLimits = [null]; },
    m => delete m.synthesis.parts[0].chapters, m => { m.chapters['ch-001'].chapterId = 'ch-002'; },
    m => delete m.chapters['ch-001'].recommendedWhy, m => delete m.chapters['ch-001'].keyTerms[0].definition,
    m => { m.chapters['ch-001'].callbacks = [{ chapterId: 'ch-001' }]; },
  ]) {
    const invalid = structuredClone(bookMap);
    invalidate(invalid);
    await assert.rejects(callTool(remote, 'spine_add_book', { ...sample, bookMap: invalid }), /book map/);
  }
  assert.equal(files.size, 0);
});

test('CLI preserves both citations when joining a short part introduction to the next chapter', async () => {
  const bytes = archive({
    'META-INF/container.xml': '<container><rootfile full-path="book.opf"/></container>',
    'book.opf': '<package><metadata><title>Voyage</title></metadata><manifest>' +
      '<item id="p" href="part1.xhtml"/><item id="c" href="ch.xhtml"/><item id="n" href="notes.xhtml"/>' +
      '</manifest><spine><itemref idref="p"/><itemref idref="c"/><itemref idref="n"/></spine></package>',
    'part1.xhtml': '<body><h1>Part I</h1><p>We begin in the city where people have been arriving by river for hundreds of years.<a href="notes.xhtml#a">1</a></p></body>',
    'ch.xhtml': '<body><h1>The crossing</h1><p>The river was cold.<a href="notes.xhtml#b">2</a></p></body>',
    'notes.xhtml': '<body><p id="a">City archives.</p><p id="b">Observations.</p></body>',
  });
  const { chapters } = await convertToBook(bytes);
  assert.equal(chapters.length, 1);
  const [chapter] = chapters;
  assert.equal(chapter.part, 'Part I');
  assert.equal(chapter.title, 'The crossing');
  assert.match(chapter.blocks[0], /We begin.*href="#fn-1"[^>]*data-jump="fn-1">1/);
  assert.match(chapter.blocks[1], /river was cold.*href="#fn-2"[^>]*data-jump="fn-2">2/);
  assert.deepEqual(chapter.footnotes, {
    'fn-1': { label: '1', text: 'City archives.' }, 'fn-2': { label: '2', text: 'Observations.' },
  });
});
