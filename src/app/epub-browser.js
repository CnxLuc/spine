// Book intake runs entirely on this device. Only the clean chapter blocks and
// the small images embedded in them go into the library.
import { bookURL } from '../../share/lib/book-schema.js';
import { squash, wordCount } from '../../share/lib/article-text.js';
import { allowedTag, cleanAttribute, DROP } from '../../share/lib/clean-policy.js';
import { cleanBlocks, escape } from '../../share/lib/intake-blocks.js';
import { markdownBlocks } from '../../share/lib/intake-markdown.js';

const decoder = new TextDecoder();
const encode = value => new TextEncoder().encode(JSON.stringify(value));
const invalid = () => { throw new Error('Cannot read this archive. Choose a valid, DRM-free EPUB.'); };

// Sizes in local headers can be zero when a ZIP uses data descriptors.
// Read the central directory, then inflate only the entries we need.
function archive(bytes) {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const short = offset => view.getUint16(offset, true);
  const long = offset => view.getUint32(offset, true);
  const wide = offset => Number(view.getBigUint64(offset, true));
  let end = bytes.length - 22;
  while (end >= 0 && end >= bytes.length - 65557 &&
    (long(end) !== 0x06054b50 || end + 22 + short(end + 20) !== bytes.length)) end--;
  if (end < 0 || end < bytes.length - 65557 || long(end + 4)) invalid();
  let count = short(end + 10), at = long(end + 16);
  if (end >= 20 && long(end - 20) === 0x07064b50) {
    const record = wide(end - 12);
    if (record + 56 > end || long(record) !== 0x06064b50) invalid();
    count = wide(record + 32);
    at = wide(record + 48);
  }
  if (count > 50000) invalid();
  const entries = new Map();
  for (let i = 0; i < count; i++) {
    if (at + 46 > end || long(at) !== 0x02014b50) invalid();
    const start = at + 46, extra = start + short(at + 28), stop = extra + short(at + 30);
    if (stop > end) invalid();
    const name = decoder.decode(bytes.subarray(start, extra));
    let size = long(at + 24), packed = long(at + 20), offset = long(at + 42);
    for (let p = extra; p + 4 <= stop; p += 4 + short(p + 2)) {
      if (short(p) !== 1) continue;
      let cursor = p + 4;
      const expand = n => {
        if (n !== 0xffffffff) return n;
        if (cursor + 8 > stop) invalid();
        cursor += 8;
        return wide(cursor - 8);
      };
      size = expand(size);
      packed = expand(packed);
      offset = expand(offset);
      break;
    }
    entries.set(name, { offset, size, packed, method: short(at + 10), encrypted: short(at + 8) & 1 });
    at = stop + short(at + 32);
  }
  let total = 0;
  return async path => {
    if (!entries.has(path)) return null;
    const { offset, size, packed, method, encrypted } = entries.get(path);
    total += size;
    if (encrypted || size > 32000000 || total > 256000000 || offset + 30 > end ||
        long(offset) !== 0x04034b50 || ![0, 8].includes(method)) invalid();
    const start = offset + 30 + short(offset + 26) + short(offset + 28);
    if (start + packed > end) invalid();
    const data = bytes.subarray(start, start + packed);
    if (!method) return data.length === size ? data : invalid();
    // Bound the actual output too, even if the directory understates it.
    const stream = new Blob([data]).stream().pipeThrough(new DecompressionStream('deflate-raw'));
    const output = new Uint8Array(size);
    let used = 0;
    await stream.pipeTo(new WritableStream({ write(chunk) {
      if (used + chunk.length > size) invalid();
      output.set(chunk, used);
      used += chunk.length;
    } }));
    if (used !== size) invalid();
    return output;
  };
}

function target(path, href) {
  if (!href || /^(?:[a-z][\w+.-]*:|\/\/)/i.test(href.trim())) return {};
  try {
    const url = new URL(href, 'https://book.invalid/' + path);
    return { path: decodeURIComponent(url.pathname.slice(1)), id: decodeURIComponent(url.hash.slice(1)) };
  } catch { return {}; }
}

const tag = node => node?.localName?.toLowerCase().split(':').at(-1);
const attr = (node, name) => node?.getAttribute(name) || '';
const tokens = (node, name, token) => attr(node, name).split(/\s+/).includes(token);
const children = (node, name) => [...(node?.children ?? [])].filter(n => tag(n) === name);
const all = (node, name) => [...(node?.querySelectorAll('*') ?? [])].filter(n => !name || tag(n) === name);
const first = (node, name) => all(node, name)[0];
const plain = node => squash(node?.textContent);
const imageRef = node => attr(node, 'src') || attr(node, 'xlink:href') || attr(node, 'href');
const semantics = node => [attr(node, 'epub:type'), attr(node, 'role'), attr(node, 'class')].join(' ');

function parse(data) {
  if (!data) invalid();
  const encoding = data[0] === 255 ? 'utf-16le' : data[0] === 254 ? 'utf-16be' : 'utf-8';
  const source = new TextDecoder(encoding).decode(data);
  if (/<!ENTITY\b/i.test(source)) invalid();
  const doc = new DOMParser().parseFromString(source, 'application/xml');
  if (!first(doc, 'parsererror')) return doc;
  // Older XHTML often has HTML entities or an unbound epub: prefix. A
  // template parses those without fetching images or activating scripts.
  const template = document.createElement('template');
  template.innerHTML = source;
  return template.content;
}

function contents(doc, path, ncx) {
  const rows = [];
  function visit(node, part) {
    const link = children(node, ncx ? 'content' : 'a')[0];
    const label = plain(ncx ? children(node, 'navlabel')[0] : link || children(node, 'span')[0]);
    const href = attr(link, ncx ? 'src' : 'href');
    const sub = ncx ? children(node, 'navpoint') : children(node, 'ol').flatMap(ol => children(ol, 'li'));
    if (href && label) rows.push({ ...target(path, href), label, part, divider: sub.length > 0 });
    for (const child of sub) visit(child, label || part);
  }
  const navs = all(doc, 'nav');
  const nav = navs.find(n => tokens(n, 'epub:type', 'toc') || attr(n, 'role') === 'doc-toc') || navs[0];
  const root = ncx ? first(doc, 'navmap') : first(nav, 'ol');
  for (const item of children(root, ncx ? 'navpoint' : 'li')) visit(item, '');
  return rows;
}

async function jpeg(bytes, cover, limit) {
  if (!bytes?.length || limit < 1000) return null;
  // Decode only raster formats. Never hand SVG or external URLs to an image.
  if (!(bytes[0] === 255 && bytes[1] === 216 || bytes[0] === 137 && bytes[1] === 80 ||
      decoder.decode(bytes.subarray(0, 3)) === 'GIF' || decoder.decode(bytes.subarray(8, 12)) === 'WEBP')) return null;
  let image;
  try {
    image = await createImageBitmap(new Blob([bytes]));
    const canvas = document.createElement('canvas');
    const ctx = canvas.getContext('2d');
    for (const scale of [1, 0.75, 0.5, 0.3]) {
      const factor = Math.min(1, (cover ? 420 : 1200) / Math.max(image.width, image.height)) * scale;
      canvas.width = Math.max(1, Math.round(image.width * factor));
      canvas.height = Math.max(1, Math.round(image.height * factor));
      ctx.fillStyle = '#fff';
      ctx.fillRect(0, 0, canvas.width, canvas.height);
      ctx.drawImage(image, 0, 0, canvas.width, canvas.height);
      const url = canvas.toDataURL('image/jpeg', 0.5 + scale * 0.3);
      if (url.startsWith('data:image/jpeg;') && url.length <= limit) return url;
    }
  } catch { /* A broken illustration shouldn't prevent reading the text. */ }
  finally { image?.close(); }
  return null;
}

const noteType = /\b(?:footnote|endnote|rearnote)\b/i;
const noteTitle = /^(?:footnotes?|endnotes?|notes)\s*\d*$/i;
const noteFile = /(?:^|[./_-])(?:footnotes?|endnotes?|rearnotes?|notes?|fn|nts)(?:[-_ ]*\d+)?\.x?html?$/i;
const partTitle = /^(?:part|book|section)\s+(?:[ivxlcdm]+|\d+|one|two|three|four|five|six|seven|eight|nine|ten)\b/i;
const skipTitle = /^(?:front cover|cover|copyright|half[ -]?title|title ?page|(?:table of )?contents|also by\b.*)$/i;

function pageInfo(path, doc, rows) {
  const body = first(doc, 'body') || doc;
  const anchors = new Map(), hidden = new Set();
  let heading;
  for (const n of all(body)) {
    if (DROP.has(tag(n)) && tag(n) !== 'svg') { n.remove(); continue; }
    const id = attr(n, 'id') || attr(n, 'xml:id') || attr(n, 'name');
    if (id) anchors.set(id, n);
    if (noteType.test(semantics(n)) && !/^(a|sup|span)$/.test(tag(n))) hidden.add(n);
    if (/^h[1-4]$/.test(tag(n)) && !heading) heading = n;
  }
  const title = rows[0]?.label || plain(heading) || plain(first(doc, 'title')) || path.split('/').at(-1).split('.')[0];
  const types = [body, first(body, 'section')].map(semantics).join(' ');
  const notes = noteFile.test(path) || noteTitle.test(title) || /\b(?:foot|end|rear)notes?\b/i.test(types);
  return { path, body, title, types, rows, notes, anchors, hidden, links: new Map() };
}

function resolveNotes(page, pages) {
  for (const a of all(page.body, 'a')) {
    const { path, id } = target(page.path, attr(a, 'href'));
    const dest = pages.get(path);
    if (!dest) continue;
    const node = dest.anchors.get(id) || (dest.notes && !id && dest.body);
    if (!node) continue;
    let block, marked;
    for (let n = node; n && n !== dest.body; n = n.parentElement) {
      if (!block && /^(p|li|aside|dd)$/.test(tag(n))) block = n;
      if (dest.hidden.has(n)) { marked = n; break; }
    }
    if (!dest.notes && !marked && !/noteref/i.test(semantics(a)) && !/^(fn|(?:end|foot)?note)[_-]?\d+/i.test(id)) continue;
    const note = marked || block || node;
    if (note === page.body || note === a) continue;
    const label = plain(a).replace(/^\[|\]$/g, '') || '*';
    const prefix = plain(first(note, 'a'));
    let text = plain(note);
    if (prefix && text.startsWith(prefix) && /^[\s\d.*†‡↩←↑()[\]-]+$/u.test(prefix)) text = squash(text.slice(prefix.length));
    if (!text || text === label) continue;
    dest.hidden.add(note);
    page.links.set(a, { note, label, text });
  }
}

// Never copy source markup or image URLs. Rebuild only allowed tags and
// attributes, then use the shared block cleaner as the final boundary.
async function render(page, read, part, firstNote = 1) {
  const images = new Map(), ids = new Map(), footnotes = {};
  const pictures = all(page.body).filter(n => /^(img|image)$/.test(tag(n)));
  let budget = 1100000;
  for (const n of pictures) {
    const { path } = target(page.path, imageRef(n));
    if (!path || !budget || attr(n, 'role') === 'presentation') continue;
    const limit = Math.min(budget, 260000, Math.max(16000, Math.floor(1100000 / pictures.length)));
    const src = await jpeg(await read(path), false, limit);
    if (src) {
      budget -= src.length;
      images.set(n, '<img src="' + src + '" alt="' + escape(attr(n, 'alt')) + '" loading="lazy">');
    }
  }
  const breaks = new Map(page.rows.slice(1).filter(r => r.id && !r.divider).map(r => [r.id, r]));
  let current = { title: page.title, part, blocks: [], footnotes };
  const groups = [current];
  function markup(n, depth = 0) {
    if (depth > 100) invalid();
    if (n.nodeType === 3 || n.nodeType === 4) return escape(n.data);
    if (n.nodeType !== 1 || page.hidden.has(n) || attr(n, 'aria-hidden') === 'true') return '';
    let name = tag(n);
    if (name === 'svg') return images.get(first(n, 'image')) || '';
    if (DROP.has(name) || name === 'video') return '';
    if (name === 'image' || name === 'img') return images.get(n) || '';
    if (name === 'br' || name === 'hr') return '<' + name + '>';
    const ref = page.links.get(n) || (name === 'sup' && page.links.get(first(n, 'a')));
    if (ref) {
      if (!ids.has(ref.note)) ids.set(ref.note, 'fn-' + (ids.size + firstNote));
      const key = ids.get(ref.note);
      footnotes[key] = { label: ref.label, text: ref.text };
      return '<sup class="fn"><a href="#' + key + '" class="jump" data-jump="' + key + '">' + escape(ref.label) + '</a></sup>';
    }
    const inner = [...n.childNodes].map(child => markup(child, depth + 1)).join('');
    const id = attr(n, 'id');
    const marker = breaks.has(id) ? '<hr data-anchor="' + escape(id) + '">' : '';
    if (/^(div|section|article|main|blockquote)$/.test(name) && inner.trim() &&
        !/<(?:p|ol|ul|table|blockquote|figure|h\d|pre|hr)\b/.test(inner)) {
      return marker + (name === 'blockquote' ? '<blockquote><p>' + inner + '</p></blockquote>' : '<p>' + inner + '</p>');
    }
    if (name === 'b') name = 'strong';
    if (name === 'i') name = 'em';
    if (!allowedTag(name) || /^(div|span)$/.test(name)) return marker + inner;
    let attributes = '';
    if (name === 'a') {
      const href = cleanAttribute(name, 'href', attr(n, 'href'));
      if (!href || href.startsWith('#')) return inner;
      attributes = ' href="' + escape(href) + '" target="_blank" rel="noopener noreferrer"';
    }
    for (const key of ['start', 'colspan', 'rowspan']) {
      const value = cleanAttribute(name, key, attr(n, key));
      if (value) attributes += ' ' + key + '="' + value + '"';
    }
    return marker + '<' + name + attributes + '>' + inner + '</' + name + '>';
  }
  const html = [...page.body.childNodes].map(n => markup(n)).join('');
  const hasBlocks = /<(?:p|ol|ul|table|blockquote|figure|h\d|pre|hr)\b/.test(html);
  for (const block of cleanBlocks(hasBlocks ? html : '<p>' + html + '</p>')) {
    const row = breaks.get(block.html.match(/^<hr data-anchor="([^"]+)"/)?.[1]);
    if (row) {
      current = { title: row.label, part: row.part || part, blocks: [], footnotes };
      groups.push(current);
      continue;
    }
    if (!current.blocks.length && /^h\d$/.test(block.tag) && squash(block.text).toLowerCase() === current.title.toLowerCase()) continue;
    if (block.text.trim() || /<img src=|<hr>/.test(block.html)) current.blocks.push(block);
  }
  return groups;
}

function matterFor(title) {
  if (/^(?:preface|foreword|introduction|prologue|dedication|epigraph|author.s note|maps?)\b/i.test(title)) return 'front';
  if (/^(?:appendix|appendices|epilogue|afterword|acknowledg[e]?ments|references|bibliography|index|about the author)\b/i.test(title)) return 'back';
  return 'body';
}

function modeFor(subjects, sources) {
  if (/\bnon[- ]?fiction\b/i.test(subjects)) return 'nonfiction';
  if (/\b(fiction|novels?|fantasy|thriller|romance)\b/i.test(subjects)) return 'fiction';
  let dialogue = 0, paragraphs = 0, evidence = 0;
  for (const source of sources) {
    evidence += Object.keys(source.footnotes ?? {}).length;
    for (const block of source.blocks) {
      if (block.tag === 'p') {
        paragraphs++;
        if (/[“"][^”"]{2,}[”"]/.test(block.text)) dialogue++;
      }
      if (/^(table|h[234])$/.test(block.tag) || /\[\d+\]|\(\w+,? (?:19|20)\d\d\)/.test(block.text)) evidence++;
    }
  }
  return dialogue >= 3 && dialogue > paragraphs * 0.12 + evidence ? 'fiction' : 'nonfiction';
}

// A single very long paragraph is common in plain-text exports.
function* paragraphs(parts) {
  for (const block of parts) {
    if (block.text.length < 30000 || !/^<p>[^<]*<\/p>$/.test(block.html)) { yield block; continue; }
    let text = block.text.trim();
    while (text) {
      let end = text.length > 30000 ? text.lastIndexOf(' ', 30000) : text.length;
      if (end < 15000 && text.length > 30000) end = 30000;
      if (end < text.length && /[\uD800-\uDBFF]/.test(text[end - 1])) end--;
      const chunk = text.slice(0, end);
      yield { tag: 'p', text: chunk, html: '<p>' + escape(chunk) + '</p>' };
      text = text.slice(end).trimStart();
    }
  }
}

async function assemble(meta, sources, subjects = '') {
  meta.url = await bookURL(meta.title, meta.byline, meta.sourceFormat);
  meta.bookMode = modeFor(subjects, sources);
  const chapters = [], toc = [];
  for (const source of sources) {
    let blocks = [], words = 0, bytes = 0, number = 0, footnotes = {};
    async function flush() {
      if (!blocks.length) return;
      const index = chapters.length;
      const id = 'ch-' + String(index + 1).padStart(3, '0');
      const title = source.title + (number ? ' (' + (number + 1) + ')' : '');
      const part = source.part || null, matter = source.matter || matterFor(source.title);
      const chapter = { v: 1, bookUrl: meta.url, chapterId: id, index, title, part, matter, words, blocks, footnotes };
      if (encode(chapter).length > 1500000) throw new Error('A chapter is too large. Split the text or reduce the images.');
      const hash = await crypto.subtle.digest('SHA-256', encode([blocks, footnotes]));
      const fingerprint = Array.from(new Uint8Array(hash, 0, 8), b => b.toString(16).padStart(2, '0')).join('');
      toc.push({ id, index, title, part, matter, words, fingerprint });
      chapters.push(chapter);
      number++;
      blocks = [];
      footnotes = {};
      words = bytes = 0;
    }
    for (const block of paragraphs(source.blocks)) {
      const count = wordCount(block.text);
      const size = encode(block.html).length + 1;
      const notes = {};
      for (const [, key] of block.html.matchAll(/data-jump="(fn-\d+)"/g)) {
        if (source.footnotes?.[key]) notes[key] = source.footnotes[key];
      }
      const cost = size + encode(notes).length;
      if (bytes + cost > 1450000 || words + count > 10000) await flush();
      blocks.push(block.html);
      Object.assign(footnotes, notes);
      bytes += cost;
      words += count;
    }
    await flush();
  }
  if (!chapters.length) throw new Error('This book has no readable chapters. Check that it is DRM-free.');
  meta.words = chapters.reduce((sum, ch) => sum + ch.words, 0);
  meta.chapterCount = chapters.length;
  return { manifest: { v: 1, kind: 'book', meta, chapters: toc }, chapters };
}

export async function parseEpub(input, fallback = 'Book') {
  const read = archive(input instanceof Uint8Array ? input : new Uint8Array(input));
  const container = parse(await read('META-INF/container.xml'));
  const opf = attr(first(container, 'rootfile'), 'full-path');
  const pkg = parse(await read(opf)), metadata = first(pkg, 'metadata'), spine = first(pkg, 'spine');
  const fields = name => all(metadata, name).map(plain).filter(Boolean);
  const files = all(first(pkg, 'manifest'), 'item').map(item => ({
    id: attr(item, 'id'), path: target(opf, attr(item, 'href')).path, type: attr(item, 'media-type'),
    nav: tokens(item, 'properties', 'nav'), cover: tokens(item, 'properties', 'cover-image'),
  })).filter(f => f.path);
  const entries = new Map(files.map(f => [f.id, f]));
  const order = all(spine, 'itemref').map(ref => entries.get(attr(ref, 'idref'))).filter(Boolean);
  const nav = files.find(f => f.nav);
  const ncx = entries.get(attr(spine, 'toc')) || files.find(f => f.type === 'application/x-dtbncx+xml');
  let rows = nav ? contents(parse(await read(nav.path)), nav.path, false) : [];
  if (!rows.length && ncx) rows = contents(parse(await read(ncx.path)), ncx.path, true);
  const pages = new Map();
  for (const file of files) {
    if (file === nav || !/html/i.test(file.type) && !/\.x?html?$/i.test(file.path)) continue;
    const data = await read(file.path);
    if (!data && !order.includes(file)) continue;
    const page = pageInfo(file.path, parse(data), rows.filter(r => r.path === file.path));
    pages.set(file.path, page);
  }
  const coverId = attr(all(metadata, 'meta').find(n => attr(n, 'name') === 'cover'), 'content');
  const coverFile = files.find(f => f.cover) || entries.get(coverId) || files.find(f => /cover/i.test(f.path) && f.type.startsWith('image/'));
  const coverPage = pages.get(coverFile?.path) || pages.get(order[0]?.path);
  const picture = first(coverPage?.body, 'img') || first(coverPage?.body, 'image');
  const coverPath = coverFile && !pages.has(coverFile.path) ? coverFile.path :
    picture && (coverFile || !plain(coverPage.body) || /cover/i.test(coverPage.title)) && target(coverPage.path, imageRef(picture)).path;
  const cover = coverPath ? await jpeg(await read(coverPath), true, 60000) : null;
  for (const page of pages.values()) if (!page.notes) resolveNotes(page, pages);
  const sources = [];
  let part = '', intro = [], notes = {};
  for (const item of order) {
    const page = pages.get(item.path);
    if (!page || page.notes || skipTitle.test(page.title) || /\b(?:cover|copyright-page|halftitlepage|titlepage|toc)\b/.test(page.types)) continue;
    const text = plain(page.body);
    if (!text && coverPage === page && coverPath) continue;
    const row = page.rows[0];
    const divider = page.rows.length <= 1 && wordCount(text) < 80 &&
      (row?.divider || partTitle.test(page.title) || /\bpart\b/i.test(page.types) || /(?:^|[/_.-])(?:part|section)[_-]?\d+/i.test(item.path));
    const matter = /\bbackmatter\b/.test(page.types) ? 'back' : /\bfrontmatter\b/.test(page.types) ? 'front' : matterFor(page.title);
    if (matter !== 'body' || /^conclusion/i.test(page.title)) part = '';
    if (divider) part = row?.label || (wordCount(text) <= 15 ? text : page.title) || page.title;
    for (const group of await render(page, read, row?.part || part, Object.keys(notes).length + 1)) {
      if (divider) {
        // Carry a short part introduction into the first chapter, keeping
        // its note numbers separate from the chapter's own references.
        if (wordCount(text) > 15) {
          intro.push(...group.blocks);
          Object.assign(notes, group.footnotes);
        }
        continue;
      }
      if (!group.blocks.some(block => block.tag !== 'hr')) continue;
      if (intro.length) {
        group.blocks.unshift(...intro);
        group.footnotes = { ...notes, ...group.footnotes };
        intro = [];
        notes = {};
      }
      sources.push({ ...group, matter });
    }
  }
  return assemble({
    title: fields('title')[0] || fallback, subtitle: fields('title')[1] || '',
    byline: fields('creator').join(', ').replace(/^by\s+/i, ''), siteName: 'Book', sourceFormat: 'epub', cover,
    publisher: fields('publisher')[0] || '', published: fields('date')[0] || '',
    description: squash(fields('description')[0]?.replace(/<[^>]*>/g, ' ')),
    lang: fields('language')[0] || 'en', dir: attr(spine, 'page-progression-direction') === 'rtl' ? 'rtl' : 'ltr',
  }, sources, fields('subject').join(' '));
}

export async function importBookFile(file) {
  if (!/\.(epub|md|markdown|txt)$/i.test(file?.name)) throw new Error('Choose a DRM-free EPUB, Markdown or plain text book.');
  const fallback = squash(file.name.replace(/\.[^.]+$/, '')) || 'Book';
  if (/\.epub$/i.test(file.name)) return parseEpub(await file.arrayBuffer(), fallback);
  // The shared parser keeps headings inside fences and quotations in the prose.
  const blocks = markdownBlocks(await file.text());
  const h1 = blocks.filter(block => block.startsWith('<h1>')).length;
  const split = h1 > 1 ? '<h1>' : '<h2>';
  const heading = block => squash(cleanBlocks(block)[0]?.text);
  const title = h1 === 1 && blocks[0]?.startsWith('<h1>') && heading(blocks.shift()) || fallback;
  const sources = [];
  let group = { title, blocks: [] };
  for (const block of blocks) {
    if (block.startsWith(split)) {
      if (group.blocks.length) sources.push(group);
      group = { title: heading(block) || title, blocks: [] };
    } else group.blocks.push(...cleanBlocks(block));
  }
  if (group.blocks.length) sources.push(group);
  return assemble({ title, byline: '', siteName: 'Book', lang: 'en', sourceFormat: 'markdown' }, sources);
}
