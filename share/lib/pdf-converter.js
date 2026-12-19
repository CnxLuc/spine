import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { existsSync } from 'node:fs';
import { resolve } from 'node:path';
import { squash } from './article-text.js';
import { buildBook } from './book-convert.js';
import { escape, IntakeError } from './intake-blocks.js';
import { attributes, decode } from './web-book.js';
import { optimizeImage } from './epub-parser.js';

const execute = promisify(execFile);
const poppler = (name, args, encoding = 'utf8') => execute(
  existsSync('/opt/homebrew/bin/' + name) ? '/opt/homebrew/bin/' + name : name,
  args, { timeout: 90000, maxBuffer: 96000000, encoding });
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
      const text = visible(html);
      if (!text) continue;
      fragments.push({ top: +a.top, left: +a.left, right: +a.left + (+a.width || 0), text,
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
      return [{ text: squash(line), top: j * 15, left: line.search(/\S/) * 6, right: line.length * 6, size: 12 }];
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
      if (!i || gap > main.size * 1.35) columns.push(cell.text);
      else columns[columns.length - 1] += (/^[,.:;!?%)\]]/.test(cell.text) || /[(\[/]$/.test(columns.at(-1)) ? '' : ' ') + cell.text;
    }
    return { ...main, top, left: cells[0].left, right: cells.at(-1).right, columns, text: columns.join(' '),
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
  return lines.filter(l => !l.margin || (!pageNumber.test(l.text) &&
    (numbered.test(l.text) || repeats.get(key(l)).size < Math.max(2, Math.ceil(pages.length * 0.35)))));
}

function joinLine(before, after) {
  if (before.endsWith('\u00ad')) return before.slice(0, -1) + after;
  const hyphen = before.match(/([\p{L}]+)-$/u);
  if (hyphen && /^\p{Ll}/u.test(after)) {
    const compound = /^(well|self|long|short|non|full|real|high|low|cross|pre|post|multi|co|state|up|two|three|first|second|third|risk|year)$/i;
    return (compound.test(hyphen[1]) || /-\w+-$/.test(before) ? before : before.slice(0, -1)) + after;
  }
  return before + ' ' + after;
}

function paragraphBlocks(lines, size, left) {
  const blocks = [];
  let previous, paragraph = '', type = 'p', list = '', table = '';
  function flush() {
    if (paragraph) blocks.push('<' + type + '>' + escape(paragraph) + '</' + type + '>');
    paragraph = '';
  }
  function closeList() {
    if (list) blocks.push('<' + list + '>' + items.join('') + '</' + list + '>');
    list = '';
    items.length = 0;
  }
  const items = [];
  for (const [i, l] of lines.entries()) {
    const prev = previous;
    previous = l;
    const gap = prev && l.page === prev.page ? l.top - prev.top : 0;
    const bullet = l.text.match(/^(?:([•●▪◦‣–-])|(\d{1,3})[.)])\s+(.+)/);
    const row = !l.level && !bullet && l.columns.length > 1 &&
      (table || lines[i + 1]?.columns.length > 1 || l.columns.length > 2);
    if (row) {
      flush();
      closeList();
      table += '<tr>' + l.columns.map(cell => '<td>' + escape(cell) + '</td>').join('') + '</tr>';
      continue;
    }
    if (table) blocks.push('<div class="table-wrap"><table><tbody>' + table + '</tbody></table></div>');
    table = '';
    if (l.level) {
      flush();
      closeList();
      const tag = 'h' + Math.min(4, l.level + 1);
      blocks.push('<' + tag + '>' + escape(l.text) + '</' + tag + '>');
    } else if (bullet) {
      flush();
      const kind = bullet[1] ? 'ul' : 'ol';
      if (kind !== list) closeList();
      list = kind;
      items.push('<li>' + escape(bullet[3]) + '</li>');
    } else if (list && gap >= 0 && gap <= size * 1.8 && (l.left > left + size || !/[.!?]$/.test(prev.text))) {
      items[items.length - 1] = joinLine(items.at(-1).slice(0, -5), escape(l.text)) + '</li>';
    } else {
      closeList();
      const quote = l.left > left + size * 2 && (l.size < size || /^[“"]/.test(l.text) || type === 'blockquote' && paragraph);
      const kind = quote ? 'blockquote' : 'p';
      if (paragraph && (type !== kind || gap < 0 || gap > size * 1.8 || l.left - prev.left > size * 0.8 ||
          (/[.!?:][”"]?$/.test(prev.text) && (prev.right < l.right - size * 3 || !gap)))) flush();
      type = kind;
      paragraph = paragraph ? joinLine(paragraph, l.text) : l.text;
    }
  }
  flush();
  closeList();
  if (table) blocks.push('<div class="table-wrap"><table><tbody>' + table + '</tbody></table></div>');
  return blocks;
}

function assemble({ pages, outline }, options) {
  const lines = cleanedLines(pages);
  if (!lines.length) throw new IntakeError('No selectable PDF text. Scanned pages need OCR first.');
  const size = mode(lines, 'size'), left = mode(lines, 'left');
  const heading = lines.slice(0, 6).find(l => l.size >= size * 1.5 && !numbered.test(l.text) && !outline.some(o => o.title === l.text));
  const title = options.title || heading?.text || options.fallback || outline[0]?.title || 'Document';
  if (heading) lines.splice(lines.indexOf(heading), 1);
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
    if (cuts.has(l)) {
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
  return buildBook({ ...options, title, sourceFormat: 'pdf' }, chapters);
}

export function parsePdfXml(xml, options = {}) {
  return assemble(xmlPages(xml), options);
}

export async function pdfToBook(file, options = {}) {
  const path = resolve(file);
  let parsed;
  try {
    parsed = xmlPages((await poppler('pdftohtml', ['-xml', '-i', '-stdout', path])).stdout);
  } catch { /* Older Poppler builds may only have pdftotext. */ }
  if (!parsed?.pages.some(p => p.fragments.length)) {
    try {
      parsed = { pages: layoutPages((await poppler('pdftotext', ['-layout', path, '-'])).stdout), outline: [] };
    } catch { throw new IntakeError('Cannot read this PDF. Install Poppler and check the file is unlocked.'); }
  }
  let cover = null;
  try {
    const result = await poppler('pdftoppm', ['-singlefile', '-scale-to', '420', '-jpeg', path], 'buffer');
    cover = await optimizeImage(result.stdout, true);
  } catch { /* A thumbnail is optional. */ }
  return assemble(parsed, { cover, ...options });
}
