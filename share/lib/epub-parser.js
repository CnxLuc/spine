import { inflateRawSync } from 'node:zlib';
import { posix } from 'node:path';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { mkdtemp, readFile, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { buildBook, matterFor } from './book-convert.js';
import { squash, wordCount } from './article-text.js';
import { cleanBlocks, escape, IntakeError } from './intake-blocks.js';
import { elements, first, markup, parseMarkup, plain } from './web-book.js';

// Read only the central directory and requested members. Sizes here are final
// even when the local header defers them to a trailing data descriptor.
export function openZip(bytes) {
  const fail = () => { throw new IntakeError('Invalid or unsupported EPUB archive. Use a DRM-free EPUB.'); };
  const u16 = i => bytes.readUInt16LE(i);
  const u32 = i => bytes.readUInt32LE(i);
  function u64(i) {
    const value = Number(bytes.readBigUInt64LE(i));
    if (!Number.isSafeInteger(value)) fail();
    return value;
  }
  let end = bytes.length - 22;
  while (end >= 0 && end >= bytes.length - 65557 && (u32(end) !== 0x06054b50 || end + 22 + u16(end + 20) !== bytes.length)) end--;
  if (end < 0 || end < bytes.length - 65557) fail();
  let count = u16(end + 10), at = u32(end + 16);
  if (end >= 20 && u32(end - 20) === 0x07064b50) {
    const record = u64(end - 12);
    if (u32(record) !== 0x06064b50) fail();
    count = u64(record + 32);
    at = u64(record + 48);
  }
  if (count > 50000) fail();
  const entries = new Map();
  for (let i = 0; i < count; i++) {
    if (at + 46 > end || u32(at) !== 0x02014b50) fail();
    const start = at + 46, extra = start + u16(at + 28), stop = extra + u16(at + 30);
    const name = bytes.toString('utf8', start, extra);
    let size = u32(at + 24), compressed = u32(at + 20), offset = u32(at + 42);
    for (let p = extra; p + 4 <= stop; p += 4 + u16(p + 2)) {
      if (u16(p) !== 1) continue;
      let cursor = p + 4;
      const expand = n => n === 0xffffffff ? u64((cursor += 8) - 8) : n;
      size = expand(size);
      compressed = expand(compressed);
      offset = expand(offset);
      if (cursor > stop) fail();
      break;
    }
    entries.set(name, { size, compressed, offset, method: u16(at + 10), flags: u16(at + 8) });
    at = stop + u16(at + 32);
  }
  let expanded = 0;
  return name => {
    const entry = entries.get(name);
    if (!entry) return null;
    const { size, compressed, offset, method, flags } = entry;
    expanded += size;
    if ((flags & 1) || size > 64000000 || expanded > 512000000 || offset + 30 > end ||
        u32(offset) !== 0x04034b50 || ![0, 8].includes(method)) fail();
    const start = offset + 30 + u16(offset + 26) + u16(offset + 28);
    if (start + compressed > end) fail();
    const data = bytes.subarray(start, start + compressed);
    const value = method === 8 ? inflateRawSync(data, { maxOutputLength: size || 1 }) : data;
    if (value.length !== size) fail();
    return value;
  };
}

function target(path, href = '') {
  if (/^(?:[a-z][\w+.-]*:|\/\/)/i.test(href)) return {};
  let [file, id] = href.split('#');
  try {
    file = decodeURIComponent(file.split('?')[0]);
    id = decodeURIComponent(id || '');
  } catch { return {}; }
  return { file: file ? posix.resolve('/', posix.dirname(path), file).slice(1) : path, id };
}
const has = (s, token) => s?.split(/\s+/).includes(token);
const children = (n, tag) => n.children.filter(c => c.tag === tag);

function contents(doc, path, ncx) {
  const rows = [];
  function visit(node, parent) {
    const link = ncx ? first(node, 'content') : children(node, 'a')[0];
    const label = plain(ncx ? first(node, 'navlabel') : link || children(node, 'span')[0]);
    const href = ncx ? link?.attrs.src : link?.attrs.href;
    const sub = ncx ? children(node, 'navpoint') : children(node, 'ol').flatMap(ol => children(ol, 'li'));
    if (href) rows.push({ ...target(path, href), label, parent, divider: sub.length > 0 });
    for (const child of sub) visit(child, label || parent);
  }
  const nav = ncx ? first(doc, 'navmap') : [...elements(doc, 'nav')].find(n => has(n.attrs['epub:type'], 'toc') ||
    n.attrs.role === 'doc-toc') || first(doc, 'nav');
  const root = ncx ? nav : first(nav, 'ol');
  if (root) for (const child of children(root, ncx ? 'navpoint' : 'li')) visit(child, '');
  return rows;
}

const run = promisify(execFile);
const asURL = (data, type) => 'data:image/' + type + ';base64,' + data.toString('base64');
async function jpeg(bytes, type, width, quality) {
  // Prefer a pipe when ImageMagick is present, keeping book images off disk.
  try {
    const task = run('magick', ['-limit', 'area', '64MP', type + ':-[0]', '-auto-orient', '-resize', width + 'x' + width + '>',
      '-background', 'white', '-alpha', 'remove', '-strip', '-quality', String(quality), 'jpeg:-'],
    { encoding: 'buffer', timeout: 12000, maxBuffer: 5000000 });
    task.child.stdin.on('error', () => {});
    task.child.stdin.end(bytes);
    return (await task).stdout;
  } catch {
    if (process.platform !== 'darwin') return null;
    const dir = await mkdtemp(posix.join(tmpdir(), 'spine-image-'));
    try {
      const file = posix.join(dir, 'image.' + type);
      await writeFile(file, bytes);
      await run('/usr/bin/sips', ['-Z', String(width), '-s', 'format', 'jpeg', '-s', 'formatOptions', String(quality),
        file, '--out', file + '.jpg'], { timeout: 12000 });
      return await readFile(file + '.jpg');
    } catch { return null; }
    finally { await run('/usr/bin/trash', [dir]); }
  }
}

export async function optimizeImage(bytes, cover = false, limit = cover ? 60000 : 260000) {
  if (!bytes?.length || limit < 100) return null;
  const type = bytes[0] === 255 && bytes[1] === 216 ? 'jpeg' : bytes.readUInt8(0) === 137 ? 'png' :
    bytes.toString('ascii', 0, 3) === 'GIF' ? 'gif' : bytes.toString('ascii', 8, 12) === 'WEBP' ? 'webp' : null;
  if (!type) return null;
  for (const [width, quality] of cover ? [[420, 79], [350, 65], [260, 52]] : [[1200, 80], [900, 68], [600, 56]]) {
    const result = await jpeg(bytes, type, width, quality);
    if (!result) break;
    const url = asURL(result, 'jpeg');
    if (url.length <= limit) return url;
  }
  if (bytes.length > limit * 0.75) return null;
  const url = asURL(bytes, type);
  return url.length <= limit ? url : null;
}

const noteFile = /(?:^|[_/.-])(?:footnote|endnote|fn)(?:[-_ ]+[^/]*|\d*)\.x?html?$/i;
const noteType = n => /\b(?:footnote|endnote|rearnote)\b/i.test([n.attrs['epub:type'], n.attrs.role, n.attrs.class].join(' '));
const noteGroup = n => /\b(?:footnotes|endnotes|rearnotes)\b/i.test(n.attrs['epub:type'] || n.attrs.role);
const partTitle = /^(?:part|book|section)\s+(?:[ivxlcdm]+|\d+|one|two|three|four|five|six|seven|eight|nine|ten)\b/i;
const boilerplate = /^(?:front cover|cover|copyright|half[ -]?title(?: page)?|title ?page|(?:table of )?contents|about the publisher|other books by\b.*|also by\b.*|next reads?)$/i;
const skipFile = /(?:^|[_/.-])(?:cover|cvi|cop|copyright|half[-_]?title|title[-_]?page|tp|toc|contents|next-reads|also_by|about_the_publisher)(?:_r\d+)?\.x?html?$/i;
const imageRef = n => n.attrs.src || n.attrs['xlink:href'] || n.attrs.href;

function documentInfo(path, doc, rows) {
  const body = first(doc, 'body') || doc;
  const anchors = new Map(), parents = new Map(), hidden = new Set();
  function index(n, parent) {
    parents.set(n, parent);
    if (noteType(n) && n.tag !== 'a' && n.tag !== 'sup') hidden.add(n);
    const key = n.attrs.id || n.attrs.name || n.attrs['xml:id'];
    if (key) anchors.set(key, n);
    for (const child of n.children) if (child.tag) index(child, n);
  }
  index(body);
  const heading = [...elements(body)].find(n => /^h[1-4]$/.test(n.tag) && plain(n));
  const title = rows[0]?.label || (/_map(?:_|\.)/i.test(path) && 'Maps') || plain(heading) || plain(first(doc, 'title')) || posix.basename(path).split('.')[0];
  const standalone = noteFile.test(path) || noteType(body) || /^footnote\s*\d*$/i.test(title);
  const notes = standalone || /^(?:notes|endnotes|footnotes)\b/i.test(title) || noteGroup(body) ||
    /(?:^|[_/.-])(?:notes|endnotes|footnotes|nts)(?:_r\d+)?\.x?html?$/i.test(path);
  return { path, body, rows, title, anchors, parents, hidden, standalone, notes };
}

function resolveNotes(doc, docs) {
  const links = new Map();
  for (const a of elements(doc.body, 'a')) {
    const { file, id } = target(doc.path, a.attrs.href);
    const dest = docs.get(file);
    if (!dest || !a.attrs.href || !id && !dest.standalone) continue;
    let node = dest.anchors.get(id) || (dest.standalone && dest.body);
    if (!node) continue;
    let container, marked;
    for (let n = node; n; n = dest.parents.get(n)) {
      if (!container && /^(p|li|aside|dt|dd)$/.test(n.tag)) container = n;
      if (dest.hidden.has(n)) { marked = n; break; }
      if (noteGroup(n) && container) { marked = container; break; }
    }
    const ref = /noteref/i.test(a.attrs['epub:type'] || a.attrs.role);
    if (!dest.notes && !marked && !ref && !noteGroup(dest.body) && !/^(?:fn|(?:foot|end)?note)[-_]?\d+/i.test(id)) continue;
    node = marked || container || node;
    if (node === doc.body || node === a) continue;
    const label = plain(a).replace(/^\[|\]$/g, '') || '*';
    const backlink = first(node, 'a');
    const prefix = plain(backlink);
    let text = plain(node);
    if (prefix && text.startsWith(prefix) && /^[\s\d.*†‡↩←↑()[\]-]+$/u.test(prefix)) text = squash(text.slice(prefix.length));
    if (!text || text === label) continue;
    dest.hidden.add(node);
    links.set(a, { node, label, text });
  }
  return links;
}

function noteMarkup(note, ids, footnotes) {
  if (!ids.has(note.node)) ids.set(note.node, 'fn-' + (ids.size + 1));
  const key = ids.get(note.node);
  footnotes[key] = { label: note.label, text: note.text };
  return '<sup class="fn"><a href="#' + key + '" class="jump" data-jump="' + key + '">' + escape(note.label) + '</a></sup>';
}

async function render(doc, images, initialPart, ids) {
  const footnotes = {}, urls = new Map();
  let budget = 1100000;
  const pictures = [...elements(doc.body)].filter(n => /^(img|image)$/.test(n.tag));
  for (const n of pictures) {
    const { file } = target(doc.path, imageRef(n));
    if (!n.attrs.alt && (n.attrs.role === 'presentation' || images.decorative.has(file))) continue;
    const src = await images.get(file, Math.min(260000, Math.max(20000, Math.floor(1100000 / pictures.length))));
    if (src && src.length <= budget) {
      budget -= src.length;
      urls.set(n, '<img src="' + src + '" alt="' + escape(n.attrs.alt || '') + '" loading="lazy">');
    }
  }
  function replace(n) {
    if (doc.hidden.has(n)) return '';
    if (n.tag === 'svg') return urls.get(first(n, 'image')) || '';
    if (/^(image|img)$/.test(n.tag)) return urls.get(n) || '';
    const link = doc.links.get(n) || (n.tag === 'sup' && doc.links.get(first(n, 'a')));
    if (link) return noteMarkup(link, ids, footnotes);
    if (n.tag === 'a' && !/^(https?:|mailto:)/i.test(n.attrs.href)) return n.children.map(c => markup(c, replace)).join('');
    if (n.attrs.id && doc.rows.length > 1) n.attrs['data-anchor'] = n.attrs.id;
  }
  const parts = cleanBlocks(markup(doc.body, replace)).filter(p => p.text.trim() || /<img src=|<hr>/.test(p.html));
  const groups = [];
  let current = { title: doc.title, part: initialPart, blocks: [] };
  const breaks = new Map(doc.rows.slice(1).filter(r => r.id && !r.divider && r.parent === doc.rows[0].parent).map(r => [r.id, r]));
  for (const p of parts) {
    const row = breaks.get(p.html.match(/data-anchor="([^"]+)"/)?.[1]);
    if (row && current.blocks.length) {
      groups.push(current);
      current = { title: row.label, part: row.parent || initialPart, blocks: [] };
    }
    if (!current.blocks.length && /^h/.test(p.tag) && squash(p.text).toLowerCase() === current.title.toLowerCase()) continue;
    current.blocks.push(p.html);
  }
  if (current.blocks.length) groups.push(current);
  return groups.map(g => {
    const refs = new Set([...g.blocks.join('').matchAll(/data-jump="([^"]+)"/g)].map(m => m[1]));
    return { ...g, footnotes: Object.fromEntries(Object.entries(footnotes).filter(([key]) => refs.has(key))) };
  });
}

export async function parseEpub(bytes, options = {}) {
  const read = openZip(bytes);
  function xml(path) {
    const data = read(path);
    if (!data) throw new IntakeError('Missing EPUB document. Check the source file.');
    const encoding = data[0] === 255 ? 'utf-16le' : data[0] === 254 ? 'utf-16be' : 'utf-8';
    return parseMarkup(new TextDecoder(encoding).decode(data), true);
  }
  const opf = first(xml('META-INF/container.xml'), 'rootfile')?.attrs['full-path'];
  const pkg = xml(opf), metadata = first(pkg, 'metadata');
  const fields = name => [...elements(metadata, name)].map(plain);
  const files = [...elements(first(pkg, 'manifest'), 'item')].map(({ attrs }) =>
    ({ ...attrs, path: target(opf, attrs.href).file }));
  const entries = new Map(files.map(item => [item.id, item]));
  const spine = first(pkg, 'spine');
  const order = [...elements(spine, 'itemref')].map(ref => entries.get(ref.attrs.idref)).filter(Boolean);
  const nav = files.find(f => has(f.properties, 'nav'));
  const ncx = entries.get(spine?.attrs.toc) || files.find(f => f['media-type'] === 'application/x-dtbncx+xml');
  let rows = nav ? contents(xml(nav.path), nav.path, false) : [];
  if (!rows.length && ncx) rows = contents(xml(ncx.path), ncx.path, true);
  const docs = new Map();
  for (const f of files) {
    if (f === nav || !/html/i.test(f['media-type']) && !/\.x?html?$/i.test(f.path)) continue;
    const doc = documentInfo(f.path, xml(f.path), rows.filter(r => r.file === f.path));
    docs.set(f.path, doc);
  }
  const coverId = [...elements(metadata, 'meta')].find(n => n.attrs.name === 'cover')?.attrs.content;
  const coverFile = files.find(f => has(f.properties, 'cover-image')) || entries.get(coverId) ||
    files.find(f => /cover/i.test(f.path) && f['media-type']?.startsWith('image/'));
  const page = docs.get(coverFile?.path) || docs.get(order[0]?.path);
  const image = first(page?.body, 'img') || first(page?.body, 'image');
  const coverPath = coverFile?.['media-type']?.startsWith('image/') ? coverFile.path :
    image && (coverFile || !plain(page.body) || /cover/i.test(page.title)) && target(page.path, imageRef(image)).file;
  const cover = coverPath ? await optimizeImage(read(coverPath), true) : null;
  const cache = new Map(), frequency = new Map();
  for (const doc of docs.values()) {
    const paths = new Set([...elements(doc.body, 'img')].map(n => target(doc.path, imageRef(n)).file));
    for (const path of paths) frequency.set(path, (frequency.get(path) || 0) + 1);
  }
  function get(file, limit) {
    if (!file) return null;
    if (!cache.has(file)) cache.set(file, optimizeImage(read(file), false, limit));
    return cache.get(file);
  }
  // Repeated unlabelled ornaments (rules, chapter flourishes) add little to
  // the page and otherwise occupy a separate image in every synced chapter.
  const decorative = new Set([...frequency].filter(([, n]) => n >= 5).map(([path]) => path));
  const images = { get, decorative };
  for (const doc of docs.values()) doc.links = doc.notes ? new Map() : resolveNotes(doc, docs);
  const chapters = [];
  // Allocate IDs across the introduction and chapter before generating
  // href, data-jump and dictionary keys, including repeated citations.
  const noteIDs = new Map();
  let part = '', introduction = [], introNotes = {};
  for (const item of order) {
    const doc = docs.get(item.path);
    if (!doc || doc.standalone || skipFile.test(doc.path) || boilerplate.test(doc.title)) continue;
    const { body, title, rows } = doc;
    const text = plain(body);
    if (!text && image && page === doc && coverPath && cover) continue;
    if (!text && [...elements(body, 'img')].some(n => /advertisement/i.test(n.attrs.alt))) continue;
    const types = [body.attrs['epub:type'], first(body, 'section')?.attrs['epub:type']].join(' ');
    if (/\b(?:cover|copyright-page|halftitlepage|titlepage|toc)\b/.test(types)) continue;
    if (wordCount(text) < (rows[0]?.divider ? 150 : 80) && (rows[0]?.divider || partTitle.test(title) || partTitle.test(text) ||
        /\bpart\b/.test(types) || /(?:^|[_/.-])(?:part|section|p)[-_]?\d+/i.test(doc.path))) {
      part = rows[0]?.label || (wordCount(text) <= 15 ? text : title) || title;
      // Keep substantive introductory paragraphs on the first page of
      // the next chapter, without a separate short entry in the TOC.
      if (wordCount(text) > 15) {
        const groups = await render(doc, images, part, noteIDs);
        for (const group of groups) {
          introduction.push(...group.blocks);
          Object.assign(introNotes, group.footnotes);
        }
      }
      continue;
    }
    if (doc.notes && doc.hidden.size) {
      // A notes section with no prose beyond resolved citations is redundant.
      const remaining = plain(parseMarkup(markup(body, n => doc.hidden.has(n) || /^h\d$/.test(n.tag) ? '' : null)));
      if (!remaining) continue;
    }
    const matter = /\bbackmatter\b/.test(types) ? 'back' : /\bfrontmatter\b/.test(types) ? 'front' : matterFor(title);
    if ((matter !== 'body' && !rows[0]?.parent) || /^conclusion/i.test(title)) part = '';
    const groups = await render(doc, images, part || rows[0]?.parent || '', noteIDs);
    if (groups.length) noteIDs.clear();
    for (const group of groups) {
      const category = matter === 'body' ? matterFor(group.part || '') : matter;
      if (introduction.length) {
        group.blocks.unshift(...introduction);
        group.footnotes = { ...introNotes, ...group.footnotes };
        introduction = [];
        introNotes = {};
      }
      if (!text && group.blocks.some(b => b.includes('<img')) && !chapters.length) {
        group.blocks.unshift('<h2>' + escape(title) + '</h2>');
      }
      chapters.push({ ...group, matter: category });
    }
  }
  return buildBook({
    title: fields('title')[0] || options.fallback, subtitle: fields('title')[1], byline: fields('creator').join(', '),
    lang: fields('language')[0], dir: spine?.attrs['page-progression-direction'], publisher: fields('publisher')[0],
    published: fields('date')[0], description: plain(parseMarkup(fields('description')[0] || '')),
    subjects: fields('subject').join(' '), cover, ...options, sourceFormat: 'epub',
  }, chapters);
}
