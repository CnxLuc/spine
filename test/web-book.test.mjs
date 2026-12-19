import { test } from 'node:test';
import assert from 'node:assert/strict';
import { crc32, deflateRawSync } from 'node:zlib';
import { importBookFile, parseEpub } from '../src/app/epub-browser.js';
import { bookURL, validateBookChapter } from '../share/lib/book-schema.js';
import { parseMarkup } from '../share/lib/web-book.js';

// Adapt the existing Node intake tree to the small DOM surface used by the
// browser importer. The ZIP reader, decompression, cleaner and hashing are real.
function dom(node, parentElement = null) {
  if (typeof node === 'string') return { nodeType: 3, data: node, textContent: node };
  const element = {
    nodeType: 1, localName: node.tag, parentElement,
    getAttribute: key => node.attrs[key] ?? null,
    get children() { return this.childNodes.filter(n => n.nodeType === 1); },
    get textContent() { return this.childNodes.map(n => n.textContent).join(''); },
    querySelectorAll() { return this.children.flatMap(n => [n, ...n.querySelectorAll('*')]); },
    remove() { parentElement.childNodes = parentElement.childNodes.filter(n => n !== this); },
  };
  element.childNodes = node.children.map(child => dom(child, element));
  return element;
}
globalThis.DOMParser = class {
  parseFromString(text, type) {
    assert.equal(type, 'application/xml');
    return dom(parseMarkup(text, true));
  }
};

function zip(files) {
  const entries = [], directory = [];
  let offset = 0;
  for (const [path, value] of Object.entries(files)) {
    const name = Buffer.from(path), data = Buffer.from(value);
    const packed = path === 'mimetype' ? data : deflateRawSync(data);
    const header = Buffer.alloc(30);
    header.writeUInt32LE(0x04034b50);
    header.writeUInt16LE(20, 4);
    header.writeUInt16LE(packed === data ? 0 : 8, 8);
    header.writeUInt32LE(crc32(data), 14);
    header.writeUInt32LE(packed.length, 18);
    header.writeUInt32LE(data.length, 22);
    header.writeUInt16LE(name.length, 26);
    const record = Buffer.alloc(46);
    record.writeUInt32LE(0x02014b50);
    header.copy(record, 6, 4);
    record.writeUInt32LE(offset, 42);
    directory.push(record, name);
    entries.push(header, name, packed);
    offset += header.length + name.length + packed.length;
  }
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50);
  end.writeUInt16LE(directory.length / 2, 8);
  end.writeUInt16LE(directory.length / 2, 10);
  end.writeUInt32LE(Buffer.concat(directory).length, 12);
  end.writeUInt32LE(offset, 16);
  return Buffer.concat([...entries, ...directory, end]);
}

function sample(version) {
  const nav = version === 3;
  return zip({
    mimetype: 'application/epub+zip',
    'META-INF/container.xml': '<container><rootfiles><rootfile full-path="OPS/book.opf"/></rootfiles></container>',
    'OPS/book.opf': `<package xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata>
      <dc:title>A &amp; B</dc:title><dc:creator>Ada</dc:creator><dc:subject>${nav ? 'Fiction' : 'Non-fiction'}</dc:subject>
      <dc:publisher>Press</dc:publisher><dc:language>fr</dc:language></metadata>
      <manifest><item id="toc" href="toc.xml" ${nav ? 'properties="nav"' : 'media-type="application/x-dtbncx+xml"'}/>
      <item id="p" href="part.xhtml"/><item id="c" href="text/ch%201.xhtml"/><item id="f" href="footnote_7.xhtml"/>
      <item id="n" href="endnotes.xhtml"/><item id="b" href="back.xhtml"/></manifest>
      <spine toc="toc"><itemref idref="p"/><itemref idref="c"/><itemref idref="f"/><itemref idref="b"/></spine></package>`,
    'OPS/toc.xml': nav
      ? '<nav xmlns:epub="http://www.idpf.org/2007/ops" epub:type="toc"><ol><li><a href="part.xhtml">Part I</a><ol><li><a href="text/ch%201.xhtml#one">Arrival</a></li><li><a href="text/ch%201.xhtml#two">Departure</a></li></ol></li></ol></nav>'
      : '<ncx><navMap><navPoint><navLabel><text>Part I</text></navLabel><content src="part.xhtml"/><navPoint><navLabel><text>Arrival</text></navLabel><content src="text/ch%201.xhtml#one"/></navPoint></navPoint></navMap></ncx>',
    'OPS/part.xhtml': '<body><h1>Part I</h1></body>',
    'OPS/text/ch 1.xhtml': `<body><div><h1 id="one">Arrival</h1><p onclick="evil()">A <i>light</i> shone.
      <sup><a href="../footnote_7.xhtml#fn7">7</a></sup><a href="#local">2</a><a href="../endnotes.xhtml#third">3</a></p>
      <aside role="doc-footnote" id="local">Local note.</aside><script>evil()</script>
      <p><img onerror="evil()" src="https://evil.example/"/><a href="javascript:evil()">Still here.</a></p>
      <h2 id="two">Departure</h2><p>Going home.</p></div></body>`,
    'OPS/footnote_7.xhtml': '<body><p><a id="fn7" href="text/ch%201.xhtml">7</a>Remote note.</p></body>',
    'OPS/endnotes.xhtml': '<body><ol><li id="third">Another note.</li></ol></body>',
    'OPS/back.xhtml': '<body><h1>Epilogue</h1><p>It went out.</p></body>',
  });
}

for (const version of [2, 3]) test('Web EPUB ' + version + ' reads the spine, TOC, parts and notes safely', async () => {
  const { manifest, chapters } = await importBookFile(new File([sample(version)], 'Book.epub'));
  const { meta } = manifest;
  assert.equal(meta.url, await bookURL('A & B', 'Ada', 'epub'));
  assert.equal(meta.title, 'A & B');
  assert.equal(meta.byline, 'Ada');
  assert.equal(meta.publisher, 'Press');
  assert.equal(meta.lang, 'fr');
  assert.equal(meta.bookMode, version === 3 ? 'fiction' : 'nonfiction');
  assert.deepEqual(manifest.chapters.map(c => c.title), version === 3 ? ['Arrival', 'Departure', 'Epilogue'] : ['Arrival', 'Epilogue']);
  assert.equal(meta.chapterCount, chapters.length);
  for (const chapter of chapters) validateBookChapter(chapter, meta.url, manifest.chapters[chapter.index].id);
  assert.equal(chapters[0].part, 'Part I');
  assert.equal(chapters.at(-1).matter, 'back');
  assert.equal(chapters.at(-1).part, null);
  assert.deepEqual(chapters[0].footnotes, {
    'fn-1': { label: '7', text: 'Remote note.' }, 'fn-2': { label: '2', text: 'Local note.' },
    'fn-3': { label: '3', text: 'Another note.' },
  });
  const html = chapters[0].blocks.join('');
  assert.match(html, /<em>light<\/em>/);
  assert.match(html, /<sup class="fn"><a href="#fn-1" class="jump" data-jump="fn-1">7<\/a><\/sup>/);
  assert.match(html, /Still here/);
  assert.doesNotMatch(html, /evil|javascript|onclick|onerror|script|note\.|<sup><sup/);
  if (version === 3) {
    assert.deepEqual(chapters[1].footnotes, {});
    assert.doesNotMatch(html, /Going home/);
  }
});

test('Web EPUB rejects invalid, encrypted and deceptively sized ZIP members', async () => {
  await assert.rejects(parseEpub(new Uint8Array(5)), /DRM-free/);
  for (const field of [8, 24]) {
    const bytes = sample(3);
    const directory = bytes.readUInt32LE(bytes.length - 6);
    const second = directory + 46 + 'mimetype'.length;
    bytes.writeUInt32LE(1, second + field);
    await assert.rejects(parseEpub(bytes), /DRM-free/);
  }
});

test('Web text imports share canonical Markdown IDs and split long paragraphs', async () => {
  for (const ext of ['txt', 'md', 'markdown']) {
    const book = await importBookFile(new File(['# Book\n## First\nA paragraph.\n## Next\n' + 'test '.repeat(21000)], 'book.' + ext));
    assert.equal(book.manifest.meta.url, await bookURL('Book', '', 'markdown'));
    assert.equal(book.chapters[0].title, 'First');
    assert.equal(book.manifest.meta.words, 21002);
    assert.ok(book.chapters.every(c => c.words <= 10000 && JSON.stringify(c).length < 1500000));
  }
  await assert.rejects(importBookFile(new File([''], 'empty.txt')), /no readable/);
  await assert.rejects(importBookFile(new File([''], 'book.pdf')), /DRM-free/);
});

test('A part introduction joins the next chapter without colliding footnotes', async () => {
  const bytes = zip({
    'META-INF/container.xml': '<container><rootfile full-path="book.opf"/></container>',
    'book.opf': '<package><metadata><title>Voyage</title></metadata><manifest>' +
      '<item id="p" href="part1.xhtml"/><item id="c" href="ch.xhtml"/><item id="n" href="notes.xhtml"/>' +
      '</manifest><spine><itemref idref="p"/><itemref idref="c"/><itemref idref="n"/></spine></package>',
    'part1.xhtml': '<body><h1>Part I</h1><p>We begin in the city where people have been arriving by river for hundreds of years.<a href="notes.xhtml#a">1</a></p></body>',
    'ch.xhtml': '<body><h1>The crossing</h1><p>The river was cold.<a href="notes.xhtml#b">2</a></p></body>',
    'notes.xhtml': '<body><p id="a">City archives.</p><p id="b">Observations.</p></body>',
  });
  const { chapters } = await parseEpub(bytes);
  assert.equal(chapters.length, 1);
  assert.equal(chapters[0].part, 'Part I');
  assert.equal(chapters[0].title, 'The crossing');
  assert.match(chapters[0].blocks[0], /We begin/);
  assert.equal(chapters[0].footnotes['fn-1'].text, 'City archives.');
  assert.equal(chapters[0].footnotes['fn-2'].text, 'Observations.');
});
