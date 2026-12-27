import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { existsSync } from 'node:fs';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { squash, syncURL } from './article-text.js';
import { buildBook, isLongPdf } from './book-convert.js';
import { escape, IntakeError } from './intake-blocks.js';
import { attributes, decode } from './web-book.js';
import { optimizeImage } from './epub-parser.js';

export { isLongPdf, PDF_BOOK_MIN_PAGES, PDF_BOOK_MIN_WORDS } from './book-convert.js';

const execute = promisify(execFile);
const poppler = (name, args, encoding = 'utf8') => execute(
  existsSync('/opt/homebrew/bin/' + name) ? '/opt/homebrew/bin/' + name : name,
  args, { timeout: 90000, maxBuffer: 96000000, encoding });

// Text travels as runs of { text, href }, so a link keeps the extent Poppler
// gave it while lines are cut, joined and dehyphenated. That extent can be too
// wide: Poppler wraps the whole piece of a line a link touches, not only its
// words, and its XML has no link rectangle to cut it by.
const plain = runs => runs.map(r => r.text).join('');
const rich = runs => runs.filter(r => r.text).map(({ text, href }) =>
  href ? '<a href="' + escape(href) + '">' + escape(text) + '</a>' : escape(text)).join('');
function append(runs, text, href = null) {
  const last = runs.at(-1);
  if (last?.href === href) last.text += text;
  else runs.push({ text, href });
}
function webLink(href) {
  const url = URL.parse(href ?? '');
  return url && /^https?:$/.test(url.protocol) && !url.username && !url.password ? url.href : null;
}
function skip(runs, count) {
  return runs.flatMap(r => {
    const text = r.text.slice(count);
    count = Math.max(0, count - r.text.length);
    return text ? [{ ...r, text }] : [];
  });
}
function runsOf(html) {
  const runs = [];
  let href = null;
  for (const [raw, end, attrs] of html.matchAll(/<(\/?)a\b([^>]*)>|<[^>]*>|[^<]+/gi)) {
    if (end != null) href = end ? null : webLink(attributes(attrs).href);
    else if (raw[0] !== '<') {
      const text = decode(raw).normalize('NFKC').replace(/\s+/g, ' ');
      append(runs, !runs.length || plain(runs).endsWith(' ') ? text.trimStart() : text, href);
    }
  }
  while (runs.length) {
    runs.at(-1).text = runs.at(-1).text.trimEnd();
    if (runs.at(-1).text) break;
    runs.pop();
  }
  return runs.filter(r => r.text);
}
const visible = html => squash(decode(html.replace(/<[^>]*>/g, '')).normalize('NFKC'));
const numbered = /^(?:chapter\s+(?:[ivxlcdm]+|\d+)\b|\d{1,2}\.\s+[A-Z])/i;
const capitals = text => /[A-Z]{3}/.test(text) && text === text.toUpperCase();
const pageNumber = /^(?:page\s*)?[-–—]?\s*\d{1,5}(?:\s*(?:of|\/)\s*\d+)?\s*[-–—]?$/i;

function xmlPages(xml) {
  const fonts = new Map();
  for (const [, raw] of xml.matchAll(/<fontspec\b([^>]*)>/gi)) {
    const a = attributes(raw);
    fonts.set(a.id, { size: Number(a.size), bold: /bold|heavy|black|medi/i.test(a.family) });
  }
  const pages = [];
  for (const [, raw, body] of xml.matchAll(/<page\b([^>]*)>([\s\S]*?)<\/page>/gi)) {
    const page = attributes(raw);
    const fragments = [];
    for (const [, raw, html] of body.matchAll(/<text\b([^>]*)>([\s\S]*?)<\/text>/gi)) {
      const a = attributes(raw);
      const font = fonts.get(a.font);
      const runs = runsOf(html);
      const text = plain(runs);
      if (!text) continue;
      fragments.push({ top: +a.top, left: +a.left, right: +a.left + (+a.width || 0), text, runs,
        size: font?.size || +a.height || 12, bold: font?.bold || /^\s*<b>.*<\/b>\s*$/.test(html) });
    }
    pages.push({ number: +page.number || pages.length + 1, height: +page.height || 1000, fragments });
  }
  const outline = [];
  for (const [, raw, label] of xml.matchAll(/<item\b([^>]*)>([^<]*)/gi)) {
    const page = +attributes(raw).page;
    if (page && visible(label)) outline.push({ page, title: visible(label) });
  }
  return { pages, outline };
}

function layoutPages(text) {
  return text.split('\f').filter(s => s.trim()).map((page, i) => {
    const lines = page.split('\n');
    return { number: i + 1, height: lines.length * 15, fragments: lines.flatMap((line, j) => {
      if (!line.trim()) return [];
      return [{ text: squash(line), runs: [{ text: squash(line), href: null }], top: j * 15, left: line.search(/\S/) * 6, right: line.length * 6, size: 12 }];
    }) };
  });
}

// Poppler emits fragments for changes of font inside a single visual line.
// Preserve separated cells for tables and keep their boundaries out of prose.
function linesOf(page) {
  const lines = [];
  // Poppler emits a column's lines together. Sorting the page by y would
  // interleave columns in reports and splice unrelated sentences together.
  for (const f of page.fragments) {
    const prev = lines.at(-1);
    if (prev && Math.abs(prev.top - f.top) <= Math.min(prev.size, f.size) * 0.36) prev.cells.push(f);
    else lines.push({ top: f.top, size: f.size, cells: [f] });
  }
  return lines.map(({ top, cells }) => {
    cells.sort((a, b) => a.left - b.left);
    const main = cells.reduce((a, b) => a.text.length >= b.text.length ? a : b);
    const columns = [];
    for (const [i, cell] of cells.entries()) {
      const gap = cell.left - cells[i - 1]?.right;
      const column = columns.at(-1);
      if (!i || gap > main.size * 1.35) columns.push({ left: cell.left, right: cell.right, runs: cell.runs.map(r => ({ ...r })) });
      else {
        joinRuns(column.runs, cell.runs);
        column.right = cell.right;
      }
    }
    const runs = [];
    for (const column of columns) {
      column.text = plain(column.runs);
      joinRuns(runs, column.runs);
    }
    return { ...main, top, left: cells[0].left, right: cells.at(-1).right, columns, runs, text: plain(runs),
      page: page.number, margin: top < page.height * 0.12 ? 'top' : top > page.height * 0.88 ? 'bottom' : '' };
  });
}

function mode(lines, key) {
  const counts = new Map();
  for (const l of lines) counts.set(l[key], (counts.get(l[key]) || 0) + l.text.length);
  return [...counts].sort((a, b) => b[1] - a[1])[0]?.[0];
}

function cleanedLines(pages) {
  const lines = pages.flatMap(linesOf);
  const repeats = new Map();
  const key = l => l.margin + ':' + l.text.replace(/\d+/g, '#').toLowerCase();
  for (const l of lines) {
    if (!l.margin) continue;
    if (!repeats.has(key(l))) repeats.set(key(l), new Set());
    repeats.get(key(l)).add(l.page);
  }
  // A large heading on a run of neighbouring pages is one long section. On
  // nearly every page, it's the document's title.
  const size = mode(lines, 'size');
  const section = l => {
    const on = [...repeats.get(key(l))];
    return l.size >= size * 1.32 && on.at(-1) - on[0] === on.length - 1 && on.length < pages.length * 0.8;
  };
  return lines.filter(l => !l.margin || (!pageNumber.test(l.text) &&
    (numbered.test(l.text) || section(l) || repeats.get(key(l)).size < Math.max(2, Math.ceil(pages.length * 0.35)))));
}

// What goes between two pieces of a sentence: a space, nothing, or null when
// the hyphen ending the first piece belongs to the line break alone.
function seam(before, after) {
  if (!before) return '';
  if (before.endsWith('\u00ad')) return null;
  const hyphen = before.match(/([\p{L}]+)-$/u);
  if (hyphen && /^\p{Ll}/u.test(after)) {
    const compound = /^(well|self|long|short|non|full|real|high|low|cross|pre|post|multi|co|state|up|two|three|first|second|third|risk|year)$/i;
    return compound.test(hyphen[1]) || /-\w+-$/.test(before) ? '' : null;
  }
  return /^[,.:;!?%)\]](?!\w)/.test(after) || /[(\[/“‘]$/.test(before) ? '' : ' ';
}

function joinRuns(runs, added) {
  const last = runs.at(-1);
  const between = seam(plain(runs), plain(added));
  if (between === null) last.text = last.text.slice(0, -1);
  else if (between) append(runs, between, last.href === added[0].href ? last.href : null);
  for (const { text, href } of added) append(runs, text, href);
}

// Wide gaps also open in prose, around a redaction, an inline picture or a
// justified line. Rows make a table only when their cells line up or hold
// figures, and never when a cell carries on the sentence before the gap.
const midSentence = /^(?:[,.;:!?)\]](?!\d)|[–—]\s*\p{L})/u;
const figure = /^[(+$€£~<>–-]*\d[\d,.\s]*(?:%|x|bps|[kmbt]n?)?\)?$/i;
function tableRows(lines, size) {
  const rows = new Set();
  const candidate = l => l && !l.level && l.columns.length > 1 && !l.columns.some(c => midSentence.test(c.text));
  const figures = l => l.columns.slice(1).some(c => figure.test(c.text));
  const near = (a, b) => Math.abs(a - b) <= size * 0.6;
  const nil = c => /^(?:[–—-]|n\/a)$/i.test(c.text) || figure.test(c.text);
  const aligned = (a, b) => near(a.left, b.left) || near((a.left + a.right) / 2, (b.left + b.right) / 2) ||
    nil(a) && nil(b) && (figure.test(a.text) || figure.test(b.text)) && near(a.right, b.right);
  for (const [i, a] of lines.entries()) {
    if (!candidate(a)) continue;
    if (a.columns.length > 2 && figures(a)) rows.add(a);
    const b = lines[i + 1];
    if (!candidate(b)) continue;
    const shared = a.columns.slice(1).filter(c => b.columns.slice(1).some(d => aligned(c, d))).length;
    const even = a.columns.length === b.columns.length;
    if (shared >= Math.min(a.columns.length, b.columns.length) - 1 || even && figures(a) && figures(b)) rows.add(a).add(b);
  }
  // A heading row may be centred over columns it doesn't line up with.
  for (const [i, l] of lines.entries()) {
    if (candidate(l) && [lines[i - 1], lines[i + 1]].some(n => rows.has(n) && n.columns.length === l.columns.length)) rows.add(l);
  }
  return rows;
}

const ended = /[.!?:;…]["”'’)\]]*$/;
// A dash opens a list item or carries on a sentence. In lower case it's the
// sentence, unless other dashes stand in the same column.
const dashed = /^[–-]\s+\S/;
function bulletOf(l, prev, marker = null, following = []) {
  const match = l.text.match(/^(?:([•●▪◦‣])|([–-])|(\d{1,3})[.)])\s+(.+)/);
  if (!match) return null;
  const [, glyph, dash, , text] = match;
  if (dash && !/^[\p{Lu}\p{N}"“'‘([]/u.test(text)) {
    const under = left => Math.abs(l.left - left) < l.size * 0.5;
    const opens = (!prev || prev.level || ended.test(prev.text)) && following.some(n => dashed.test(n.text) && under(n.left));
    if (!opens && !(marker != null && under(marker))) return null;
  }
  return { kind: glyph || dash ? 'ul' : 'ol', runs: skip(l.runs, l.text.length - text.length) };
}

function paragraphBlocks(lines, size, left) {
  const blocks = [];
  const rows = tableRows(lines, size);
  let previous, paragraph = null, type = 'p', list = '', marker = null, table = '';
  function flush() {
    if (paragraph) blocks.push('<' + type + '>' + rich(paragraph) + '</' + type + '>');
    paragraph = null;
  }
  function closeList() {
    if (list) blocks.push('<' + list + '>' + items.map(runs => '<li>' + rich(runs) + '</li>').join('') + '</' + list + '>');
    list = '';
    marker = null;
    items.length = 0;
  }
  const items = [];
  for (const [i, l] of lines.entries()) {
    const prev = previous;
    previous = l;
    const gap = prev && l.page === prev.page ? l.top - prev.top : 0;
    const bullet = bulletOf(l, prev, list === 'ul' ? marker : null, lines.slice(i + 1, i + 7));
    if (!bullet && rows.has(l)) {
      flush();
      closeList();
      table += '<tr>' + l.columns.map(cell => '<td>' + rich(cell.runs) + '</td>').join('') + '</tr>';
      continue;
    }
    if (table) blocks.push('<div class="table-wrap"><table><tbody>' + table + '</tbody></table></div>');
    table = '';
    if (l.level) {
      flush();
      closeList();
      const tag = 'h' + Math.min(4, l.level + 1);
      blocks.push('<' + tag + '>' + rich(l.runs) + '</' + tag + '>');
    } else if (bullet) {
      flush();
      if (bullet.kind !== list) closeList();
      list = bullet.kind;
      marker = l.left;
      items.push(bullet.runs);
    } else if (list && gap >= 0 && gap <= size * 1.8 && (l.left > left + size || !/[.!?]$/.test(prev.text))) {
      joinRuns(items.at(-1), l.runs);
    } else {
      closeList();
      // Punctuation, lower case after an unfinished line, or a dash that opened
      // no list, is the same sentence however far a picture or redaction
      // pushed it.
      if (paragraph && gap >= 0 && gap <= size * 5 && (/^[,.;:!?)\]](?![\w.])/.test(l.text) ||
          !ended.test(prev.text) && /^[\p{Ll}–—]/u.test(l.text) ||
          /[:;]$/.test(prev.text) && /^[–—-]\s+\p{Ll}/u.test(l.text))) {
        joinRuns(paragraph, l.runs);
        continue;
      }
      const quote = l.left > left + size * 2 && (l.size < size || /^[“"]/.test(l.text) || type === 'blockquote' && paragraph);
      const kind = quote ? 'blockquote' : 'p';
      if (paragraph && (type !== kind || gap < 0 || gap > size * 1.8 || l.left - prev.left > size * 0.8 ||
          (/[.!?:][”"]?$/.test(prev.text) && (prev.right < l.right - size * 3 || !gap)))) flush();
      type = kind;
      if (paragraph) joinRuns(paragraph, l.runs);
      else paragraph = l.runs.map(r => ({ ...r }));
    }
  }
  flush();
  closeList();
  if (table) blocks.push('<div class="table-wrap"><table><tbody>' + table + '</tbody></table></div>');
  return blocks;
}

// Metadata is often left over from the program that made the file.
function metadataTitle(raw) {
  const title = squash(raw).replace(/^microsoft (?:word|powerpoint|excel) - /i, '')
    .replace(/\.(?:pdf|docx?|pptx?|xlsx?|rtf|odt|indd|pages|tex|dvi|qxd|md|html?)$/i, '');
  const junk = /^(?:untitled|document|presentation|slides?|book|layout|title|unknown|none|null|temp|scan)[\s_-]*\d*$/i;
  return !/\p{L}{2}/u.test(title) || junk.test(title) || /^\S*[_\\/]\S*$|^\w+:[\\/]|\ufffd/.test(title) ? '' : title;
}
function metadataAuthor(raw) {
  const author = squash(raw);
  return !/\p{L}/u.test(author) || /^(?:unknown|author|user|admin(?:istrator)?|owner|anonymous|none|n\/a|(?:microsoft(?: office)?|windows) user)$/i.test(author) ? '' : author;
}

export function parsePdfInfo(text) {
  const field = name => text.match(new RegExp('^' + name + ':[ \\t]*(.*)$', 'm'))?.[1] ?? '';
  const pages = Number(field('Pages'));
  return { title: metadataTitle(field('Title')), author: metadataAuthor(field('Author')), subject: squash(field('Subject')),
    created: field('CreationDate').match(/^\d{4}-\d\d-\d\d/)?.[0] ?? '', ...(pages > 0 && { pages }) };
}

const same = (a, b) => squash(a).toLowerCase() === squash(b).toLowerCase();
const month = '(?:jan|feb|mar|apr|may|june?|july?|aug|sep|oct|nov|dec)[a-z]*\\.?';
const printedDate = new RegExp('^(?:' + month + '(?: \\d{1,2}(?:st|nd|rd|th)?)?,? \\d{4}|\\d{1,2}(?:st|nd|rd|th)? ' + month + ',? \\d{4}|\\d{4}-\\d\\d-\\d\\d)$', 'i');

// A first page with a few display lines and no sentence, before a page that
// opens on a heading, is a cover if it names the document or keeps clear of the
// body's margin. It describes the document.
function coverOf(lines, size, left, outline, known) {
  const count = lines.findIndex(l => l.page !== lines[0].page);
  const cover = lines.slice(0, count), next = lines[count];
  if (count < 1 || count > 10 || cover.some(l => l.text.length > 90 || /[.!?]$/.test(l.text) || bulletOf(l)) ||
      !cover.some(l => l.size >= size * 1.12) || !(next.size >= size * 1.12 || next.bold || numbered.test(next.text)) ||
      outline.some(o => cover.some(l => same(o.title, l.text)))) return null;
  const largest = Math.max(...cover.map(l => l.size));
  const title = cover.filter(l => l.size === largest).map(l => l.text).join(' ');
  if (!squash(known).toLowerCase().includes(title.toLowerCase()) && cover.some(l => Math.abs(l.left - left) < size)) return null;
  return { lines: cover, title,
    byline: cover.map(l => l.text.match(/^(?:written )?by (.{3,80})$/i)?.[1]).find(Boolean),
    published: cover.find(l => printedDate.test(l.text))?.text };
}

function assemble({ pages, outline, info = {} }, options) {
  const lines = cleanedLines(pages);
  if (!lines.length) throw new IntakeError('No selectable PDF text. Scanned pages need OCR first.');
  const size = mode(lines, 'size'), left = mode(lines, 'left');
  const cover = coverOf(lines, size, left, outline, options.title || info.title);
  if (cover) lines.splice(0, cover.lines.length);
  const heading = !cover && lines.slice(0, 6).find(l => l.size >= size * 1.5 && !numbered.test(l.text) && !outline.some(o => o.title === l.text));
  const title = options.title || info.title || cover?.title || heading?.text || options.fallback || outline[0]?.title || 'Document';
  if (heading && (options.title || title.toLowerCase().includes(heading.text.toLowerCase()))) lines.splice(lines.indexOf(heading), 1);
  const rest = cover?.lines.filter(l => l.text !== cover.published && !/^by | by$/i.test(l.text) && !title.toLowerCase().includes(l.text.toLowerCase()));
  const meta = {
    ...options, title, sourceFormat: 'pdf', byline: options.byline || info.author || cover?.byline, subjects: options.subjects ?? info.subject,
    published: options.published || cover?.published || info.created, subtitle: options.subtitle || rest?.map(l => l.text).join(' · '),
  };
  const cuts = new Map();
  for (const l of lines) {
    if (l.text.length > 155 || l.columns.length > 1) continue;
    if ((l.size >= size * 1.32 && l.text.length > 4 && !/^[~\d+%. -]+$/.test(l.text)) || numbered.test(l.text) && (capitals(l.text) || /^chapter\b/i.test(l.text))) l.level = 1;
    else if (l.size >= size * 1.12 && (l.bold || l.text.length < 65) && !/[.!?]$/.test(l.text)) l.level = 2;
    else if ((l.bold || capitals(l.text)) && l.text.length < 80 && !/[.!?]$/.test(l.text)) l.level = 3;
  }
  for (const bookmark of outline) {
    const matches = lines.filter(l => l.page === bookmark.page);
    const found = matches.find(l => l.text.toLowerCase() === bookmark.title.toLowerCase());
    const target = found || matches[0];
    if (target && (found || !cuts.has(target))) cuts.set(target, bookmark.title);
  }
  if (cuts.size < 2) {
    const sections = lines.filter(l => l.level === 1 && /^(?:chapter\b|§|\d+[.)]\s)/i.test(l.text));
    for (const l of lines) {
      if (l.level !== 1) continue;
      if (sections.length < 2 || sections.includes(l)) cuts.set(l, l.text);
      else l.level = 2;
    }
    if (cuts.size < 2) for (const l of lines) if (l.level === 2) cuts.set(l, l.text);
  }
  const chapters = [];
  let current = [], name = title, started = false;
  function finish() {
    if (current.length) chapters.push({ title: name, blocks: paragraphBlocks(current, size, left) });
    current = [];
  }
  for (const l of lines) {
    // Sections often repeat their heading at the top of every page.
    if (started && (cuts.has(l) ? same(cuts.get(l), name) : l.level && same(l.text, name))) {
      if (same(l.text, name)) continue;
    } else if (cuts.has(l)) {
      if (started || current.map(l => l.text).join(' ').length > 240) finish();
      started = true;
      name = cuts.get(l);
      if (name.toLowerCase() === l.text.toLowerCase()) continue;
    } else if (!cuts.size && current.length > 100 && current.at(-1).page !== l.page) {
      finish();
      name = 'Page ' + l.page;
    }
    current.push(l);
  }
  finish();
  return { meta, chapters, pageCount: info.pages ?? pages.length };
}

// One continuous piece, with a heading where each chapter began. A lone
// chapter, or one named after the document, needs none.
function articleFrom({ meta, chapters, pageCount }, words, options) {
  const blocks = chapters.flatMap(chapter => {
    const opening = chapter.blocks[0] ?? '';
    const headed = chapters.length === 1 || same(chapter.title, meta.title) ||
      /^<h2\b/.test(opening) && same(visible(opening), chapter.title);
    return headed ? chapter.blocks : ['<h2>' + escape(squash(chapter.title)) + '</h2>', ...chapter.blocks];
  });
  const subtitle = squash(meta.subtitle);
  const url = options.url == null ? null : syncURL(options.url);
  return {
    title: squash(meta.title), byline: squash(meta.byline).replace(/^by\s+/i, '') || subtitle,
    siteName: squash(options.siteName) || (url ? new URL(url).hostname.replace(/^www\./, '') : subtitle || 'PDF'),
    published: squash(meta.published), ...(url && { url }), blocks, words, pageCount,
  };
}

// Building the book checks the text and counts its words, whichever it becomes.
function classify(draft, options) {
  const { as = 'auto' } = options;
  if (!['auto', 'article', 'book'].includes(as)) throw new IntakeError('Import a PDF as auto, article or book.');
  const book = { ...buildBook(draft.meta, draft.chapters), pageCount: draft.pageCount };
  const { words } = book.manifest.meta;
  if (as === 'book' || as === 'auto' && isLongPdf({ pageCount: draft.pageCount, words })) return { kind: 'book', book };
  return { kind: 'article', article: articleFrom(draft, words, options) };
}

export function parsePdfImport(xml, options = {}, info = {}) {
  return classify(assemble({ ...xmlPages(xml), info }, options), options);
}
export const parsePdfXml = (xml, options, info) => parsePdfImport(xml, { ...options, as: 'book' }, info).book;

export const pdfToBook = async (input, options) => (await convertPdf(input, { ...options, as: 'book' })).book;
export const pdfToArticle = async (input, options) => (await convertPdf(input, { ...options, as: 'article' })).article;

// An article, or a book if it is very long. options.as settles it.
export async function convertPdf(input, options = {}) {
  if (!Buffer.isBuffer(input)) return convert(resolve(input), options);
  const dir = await mkdtemp(join(tmpdir(), 'spine-pdf-'));
  try {
    const path = join(dir, 'document.pdf');
    await writeFile(path, input, { mode: 0o600 });
    return await convert(path, options);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
}

async function convert(path, options) {
  let parsed, info;
  try {
    parsed = xmlPages((await poppler('pdftohtml', ['-xml', '-i', '-stdout', path])).stdout);
  } catch { /* Older Poppler builds may only have pdftotext. */ }
  if (!parsed?.pages.some(p => p.fragments.length)) {
    try {
      parsed = { pages: layoutPages((await poppler('pdftotext', ['-layout', path, '-'])).stdout), outline: [] };
    } catch { throw new IntakeError('Cannot read this PDF. Install Poppler and check the file is unlocked.'); }
  }
  try {
    info = parsePdfInfo((await poppler('pdfinfo', ['-isodates', path])).stdout);
  } catch { /* Metadata only fills in what the caller left out. */ }
  let cover = null;
  try {
    const result = await poppler('pdftoppm', ['-singlefile', '-scale-to', '420', '-jpeg', path], 'buffer');
    cover = await optimizeImage(result.stdout, true);
  } catch { /* A thumbnail is optional. */ }
  return classify(assemble({ ...parsed, info }, { cover, ...options }), options);
}
