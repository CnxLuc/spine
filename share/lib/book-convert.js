import { createHash } from 'node:crypto';
import { squash, syncURL, wordCount } from './article-text.js';
import { cleanBlocks, escape, IntakeError } from './intake-blocks.js';
import { markdownBlocks } from './intake-markdown.js';

// A PDF is an article unless it is this long. Match BookImporter.swift.
export const PDF_BOOK_MIN_PAGES = 50;
export const PDF_BOOK_MIN_WORDS = 15000;
export const isLongPdf = ({ pageCount = 0, words = 0 }) => pageCount >= PDF_BOOK_MIN_PAGES || words >= PDF_BOOK_MIN_WORDS;

const hash = data => createHash('sha256').update(JSON.stringify(data)).digest('hex').slice(0, 16);
const normalized = s => squash(s).normalize('NFKC').toLowerCase();
export function bookURL(title, byline, sourceFormat) {
  const slug = normalized(title).replace(/[^a-z0-9]+/g, '-').slice(0, 64).replace(/^-|-$/g, '') || 'book';
  return 'https://read-with-spine.vercel.app/books/' + slug + '-' + hash([normalized(title), normalized(byline), sourceFormat]);
}

export function matterFor(title) {
  if (/^(?:preface|foreword|introduction|prologue|dedication|epigraphs?|author.s note|maps?)\b/i.test(title)) return 'front';
  if (/^(?:appendix|appendices|epilogue|afterword|acknowledg[e]?ments|(?:end)?notes|references|bibliography|index|about the author)\b/i.test(title)) return 'back';
  return 'body';
}

function detectMode(chapters, subjects = '', sourceFormat) {
  if (/\bnon[- ]?fiction\b/i.test(subjects)) return 'nonfiction';
  if (/\b(fiction|novels?|fantasy|thriller|romance)\b/i.test(subjects)) return 'fiction';
  let paragraphs = 0, dialogue = 0, evidence = 0;
  // PDFs are mostly letters, papers and reports, full of “quoted terms”. Only a
  // quoted sentence counts as speech there.
  const speech = sourceFormat === 'pdf' ? /[“"][^”"<>]+[.,!?…—][”"]/ : /[“"][^”"<>]{2,}[”"]/;
  for (const chapter of chapters) {
    evidence += Object.keys(chapter.footnotes).length;
    for (const block of chapter.blocks) {
      if (/^<p\b/.test(block)) {
        paragraphs++;
        if (speech.test(block.replace(/<[^>]*>/g, '').replaceAll('&quot;', '"'))) dialogue++;
      }
      if (/<(?:table|h[234])\b|\[\d+\]|\(\w+,? (?:19|20)\d\d\)/.test(block)) evidence++;
    }
  }
  return dialogue >= 3 && dialogue > paragraphs * 0.12 + evidence ? 'fiction' : 'nonfiction';
}

function cleaned(source) {
  if ((source.blocks == null) === (source.markdown == null)) throw new IntakeError('Supply chapter markdown or blocks.');
  const parts = (source.blocks ?? markdownBlocks(source.markdown)).flatMap(b => cleanBlocks(b, source.title))
    .filter(p => p.text.trim() || /<(?:img|video) [^>]*\bsrc=|<hr>/.test(p.html));
  if (!parts.some(p => p.tag !== 'hr')) throw new IntakeError('Supply readable content for every chapter.');
  return parts.flatMap(part => {
    // A text export may contain one enormous paragraph. Split only plain
    // paragraphs here, since cutting through markup would corrupt links.
    if (part.tag !== 'p' || part.text.length < 30000 || !/^<p>[^<]*<\/p>$/.test(part.html)) return [part];
    const result = [];
    let text = part.text.trim();
    while (text.length > 30000) {
      let end = text.lastIndexOf(' ', 30000);
      if (end < 15000) end = 30000;
      if (/[\uD800-\uDBFF]/.test(text[end - 1])) end--;
      const chunk = text.slice(0, end);
      result.push({ tag: 'p', html: '<p>' + escape(chunk) + '</p>', text: chunk });
      text = text.slice(end).trimStart();
    }
    if (text) result.push({ tag: 'p', html: '<p>' + escape(text) + '</p>', text });
    return result;
  });
}

// Split at block boundaries, keeping footnote targets local to the referring text.
function* chunks(parts) {
  let group = [], bytes = 0, words = 0;
  let remaining = parts.reduce((n, p) => n + wordCount(p.text), 0);
  for (const p of parts) {
    const size = Buffer.byteLength(JSON.stringify(p.html));
    const count = wordCount(p.text);
    const halfway = words + remaining > 10000 && words >= remaining;
    const section = remaining >= 2000 && /^h[12]$/.test(p.tag);
    const split = words >= 6000 && (words + count > 10000 || halfway || section);
    if (group.length && (bytes + size > 1350000 || split)) {
      yield group;
      group = [];
      bytes = words = 0;
    }
    group.push(p);
    bytes += size + 1;
    words += count;
    remaining -= count;
  }
  if (group.length) yield group;
}

export function buildBook(input, sources, { split = true } = {}) {
  const title = squash(input.title), byline = squash(input.byline).replace(/^by\s+/i, '');
  const sourceFormat = input.sourceFormat ?? 'markdown';
  if (!title || !sources.length) throw new IntakeError('A book needs a title and readable chapters.');
  if (!['epub', 'pdf', 'markdown', 'web'].includes(sourceFormat)) throw new IntakeError('Invalid book format.');
  const url = input.url == null ? bookURL(title, byline, sourceFormat) : syncURL(input.url);
  if (!url) throw new IntakeError('Supply an HTTP(S) URL without credentials.');
  const cover = input.cover || null;
  if (cover && (cover.length > 120000 || !/^data:image\/(?:jpeg|png|webp|gif);base64,[a-z\d+/]+=*$/i.test(cover))) {
    throw new IntakeError('Supply a small base64 cover image.');
  }
  const chapters = [];
  for (const source of sources) {
    if (!squash(source.title)) throw new IntakeError('Supply a chapter title.');
    const parts = cleaned(source);
    const groups = split ? [...chunks(parts)] : [parts];
    for (const [number, group] of groups.entries()) {
      const index = chapters.length, id = 'ch-' + String(index + 1).padStart(3, '0');
      const blocks = group.map(p => p.html);
      const refs = new Set(blocks.flatMap(b => [...b.matchAll(/(?:data-jump="|href="#)([^"]+)"/g)].map(m => m[1])));
      const footnotes = Object.fromEntries(Object.entries(source.footnotes ?? {}).filter(([key]) => groups.length === 1 || refs.has(key)));
      const chapter = {
        v: 1, bookUrl: url, chapterId: id, id, index,
        title: squash(source.title) + (number ? ' (' + (number + 1) + ')' : ''),
        part: squash(source.part) || null, matter: source.matter || matterFor(source.title),
        words: group.reduce((n, p) => n + wordCount(p.text), 0), blocks, footnotes,
        fingerprint: hash([blocks, footnotes]),
      };
      if (Buffer.byteLength(JSON.stringify(chapter)) > 1500000) throw new IntakeError('Chapter too large. Split the chapter or reduce its images.');
      chapters.push(chapter);
    }
  }
  const bookMode = input.bookMode ?? detectMode(chapters, input.subjects, sourceFormat);
  if (!['fiction', 'nonfiction'].includes(bookMode)) throw new IntakeError('Invalid book mode.');
  const meta = {
    url, title, byline, subtitle: squash(input.subtitle), siteName: 'Book', publisher: squash(input.publisher),
    published: squash(input.published), lang: squash(input.lang) || 'en', dir: input.dir === 'rtl' ? 'rtl' : 'ltr',
    sourceFormat, bookMode, cover, description: squash(input.description),
    words: chapters.reduce((n, c) => n + c.words, 0), chapterCount: chapters.length,
  };
  const toc = chapters.map(({ id, index, title, part, matter, words, fingerprint }) => ({ id, index, title, part, matter, words, fingerprint }));
  return { manifest: { v: 1, kind: 'book', meta, chapters: toc }, chapters };
}

// Local conversion also exposes TOC fields. Only the canonical chapter body
// is encrypted, so inspection and sync must measure the same representation.
export function chapterBody({ id, fingerprint, ...body }) {
  return body;
}

export function bookArguments({ manifest, chapters }) {
  const { siteName, words, chapterCount, cover, ...meta } = manifest.meta;
  return { ...meta, ...(cover && { cover }), chapters: chapters.map(({ title, part, matter, blocks, footnotes }) =>
    ({ title, ...(part && { part }), matter, blocks, footnotes })) };
}

export function articleArguments({ title, url, byline, siteName, published, blocks }) {
  return { title, ...(url && { url }), byline, siteName, published, blocks };
}

// The intake tool that saves what convertImport returned, and its arguments.
export function importCall({ kind, article, book }) {
  return kind === 'article' ? ['spine_add', articleArguments(article)] : ['spine_add_book', bookArguments(book)];
}

export const convertToBook = async (input, options) => (await convertImport(input, { ...options, as: 'book' })).book;

// { kind: 'article', article } for a PDF that isn't long, { kind: 'book', book }
// for everything else. options.as, 'article' or 'book', settles it for a PDF.
// Only local callers invoke conversion. HTTP intake accepts structured data only.
export async function convertImport(input, options = {}) {
  const asBook = async make => {
    if (options.as === 'article') throw new IntakeError('Only a PDF can be imported as an article. Save other text with spine_add.');
    return { kind: 'book', book: await make() };
  };
  const { readFile, stat, readdir } = await import('node:fs/promises');
  const { basename, extname, join, resolve } = await import('node:path');
  const { markdownToBook, urlsToBook } = await import('./web-book.js');
  if (Array.isArray(input) || typeof input === 'string' && /^https?:\/\//i.test(input)) {
    const urls = [input].flat();
    if (urls.length !== 1) return asBook(() => urlsToBook(urls, options, options));
    const { loadPage, nameFromURL } = await import('./remote-page.js');
    const page = await loadPage(urls[0], options);
    if (page.pdf) {
      const { convertPdf } = await import('./pdf-converter.js');
      // A redirect may sign the address it leads to, or change it. The link as
      // given stays the same on every device and at every import.
      return convertPdf(page.pdf, { url: urls[0], fallback: nameFromURL(page.url), ...options });
    }
    if (options.pdfOnly) throw new IntakeError('That link isn’t a PDF. Save web pages with spine_add.');
    return asBook(() => urlsToBook(urls, options, { fetchPage: () => page }));
  }
  const buffer = Buffer.isBuffer(input);
  const path = buffer ? null : resolve(input);
  const ext = buffer ? input.subarray(0, 5).toString('latin1') === '%PDF-' ? '.pdf' : '.epub' : extname(path).toLowerCase();
  const fallback = buffer ? 'Book' : basename(path, extname(path));
  const file = buffer ? null : await stat(path);
  if (file?.isDirectory()) {
    const names = (await readdir(path, { withFileTypes: true })).filter(f => f.isFile() && /\.md$/i.test(f.name))
      .map(f => f.name).sort((a, b) => a.localeCompare(b, 'en', { numeric: true }));
    const chapters = [];
    for (const name of names) {
      const markdown = await readFile(join(path, name), 'utf8');
      if (!markdown.trim()) continue;
      const heading = markdown.match(/^\s*#{1,2}\s+([^\n]+)/);
      chapters.push({ title: heading?.[1] || basename(name, extname(name)), markdown: markdown.slice(heading?.[0].length || 0) });
    }
    return asBook(() => buildBook({ title: basename(path), ...options, sourceFormat: 'markdown' }, chapters));
  }
  if (!buffer && !file.isFile()) throw new IntakeError('Supply a regular book file.');
  if (ext === '.epub') {
    const { parseEpub } = await import('./epub-parser.js');
    return asBook(async () => parseEpub(buffer ? input : await readFile(path), { fallback, ...options }));
  }
  if (ext === '.pdf') {
    const { convertPdf } = await import('./pdf-converter.js');
    return convertPdf(buffer ? input : path, { fallback, ...options });
  }
  if (['.md', '.markdown', '.txt'].includes(ext)) {
    return asBook(async () => markdownToBook(await readFile(path, 'utf8'), { fallback, ...options }));
  }
  throw new IntakeError('Choose an EPUB, PDF, Markdown file or folder, text file, or HTTP(S) links.');
}
