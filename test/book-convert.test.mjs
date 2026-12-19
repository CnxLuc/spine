import { sampleMap } from './book-map-fixture.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { deflateRawSync, crc32 } from 'node:zlib';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { mkdtemp, readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { bookArguments, buildBook, convertToBook } from '../share/lib/book-convert.js';
import { openZip } from '../share/lib/epub-parser.js';
import { parsePdfXml } from '../share/lib/pdf-converter.js';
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
  const result = await run(process.execPath, ['tools/spine-intake.mjs', 'import', dir, '--dry-run', '--map']);
  assert.deepEqual(JSON.parse(result.stdout), inspectBook(folder));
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

test('MCP tool pagination and local-only file import interoperate with HTTP book retrieval', async t => {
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
  const cursor = (await rpc(request('tools/list', {}))).result.nextCursor;
  const list = request('tools/list', { cursor });
  assert.deepEqual((await rpc(list)).result.tools.map(t => t.name), ['spine_add_book', 'spine_get_book']);
  const file = join(await mkdtemp(join(tmpdir(), 'spine-book-test-')), 'book.md');
  await writeFile(file, '# Harbour\n## Morning\nA ship.');
  const add = request('tools/call', { name: 'spine_import_file', arguments: { path: file } });
  assert.equal((await rpc(add)).error.code, -32602);
  const result = await new Promise((resolve, reject) => {
    const child = execFile(process.execPath, ['mcp/spine-mcp.mjs'], {
      env: { PATH: process.env.PATH, SPINE_SYNC_SERVER: origin, SPINE_SYNC_CODE: code },
    }, (error, stdout) => error ? reject(error) : resolve(stdout.trim().split('\n').map(s => JSON.parse(s))));
    child.stdin.end(list + '\n' + add + '\n');
  });
  assert.equal(result[0].result.tools.at(-1).name, 'spine_import_file');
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
