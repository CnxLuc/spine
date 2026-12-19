import { squash, syncURL } from './article-text.js';
import { buildBook } from './book-convert.js';
import { escape, IntakeError } from './intake-blocks.js';
import { markdownBlocks } from './intake-markdown.js';
import { DROP } from './clean-policy.js';

export function markdownToBook(markdown, meta = {}) {
  // The Markdown parser already handles fenced code, quoted headings and tables.
  const blocks = markdownBlocks(markdown);
  const h1 = blocks.filter(b => b.startsWith('<h1>')).length;
  const level = h1 > 1 ? '<h1>' : '<h2>';
  const heading = b => plain(parseMarkup(b));
  const title = h1 === 1 && blocks[0]?.startsWith('<h1>') ? heading(blocks.shift()) : null;
  const chapters = [];
  let current = { title: title || meta.title || 'Introduction', blocks: [] };
  for (const block of blocks) {
    if (block.startsWith(level)) {
      if (current.blocks.length) chapters.push(current);
      current = { title: heading(block), blocks: [] };
    } else current.blocks.push(block);
  }
  if (current.blocks.length) chapters.push(current);
  return buildBook({ ...meta, title: meta.title || title || meta.fallback || chapters[0]?.title, sourceFormat: 'markdown' }, chapters);
}

// Small non-executing tree for XHTML, EPUB metadata and HTML extraction. No
// external entities, network loads, or script execution. cleanBlocks is always
// the final boundary before any markup reaches a chapter.
const entities = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ', ndash: '–', mdash: '—',
  hellip: '…', lsquo: '‘', rsquo: '’', ldquo: '“', rdquo: '”', copy: '©', shy: '', bull: '•' };
export function decode(text) {
  return text.replace(/&(#x[\da-f]+|#\d+|\w+);/gi, (all, name) => {
    if (name[0] !== '#') return Object.hasOwn(entities, name) ? entities[name] : all;
    const n = Number(name.slice(1).replace(/^x/i, '0x'));
    return n > 0 && n <= 0x10ffff ? String.fromCodePoint(n) : '�';
  });
}
export function attributes(raw) {
  const attrs = Object.create(null);
  for (const [, key, a, b, c] of raw.matchAll(/([^\s"'<>/=]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>\x60]+))/g)) {
    attrs[key.toLowerCase()] = decode(a ?? b ?? c);
  }
  return attrs;
}
export function parseMarkup(html, xml = false) {
  const root = { tag: '', attrs: {}, children: [] };
  const stack = [root];
  const tokens = /<!--[\s\S]*?-->|<!\[CDATA\[([\s\S]*?)\]\]>|<[!?][^>]*>|<(\/?)([a-z][\w:.-]*)\b((?:[^"'<>]|"[^"]*"|'[^']*')*)>|[^<]+|</gi;
  for (const [raw, data, end, name, attrs] of html.matchAll(tokens)) {
    if (!name) {
      if (data != null || !/^<[!?]/.test(raw)) stack.at(-1).children.push(data ?? decode(raw));
      continue;
    }
    const tag = name.toLowerCase().split(':').at(-1);
    if (end) {
      const i = stack.findLastIndex(node => node.tag === tag);
      if (i > 0) stack.length = i;
      continue;
    }
    if (!xml && tag === 'p' && stack.at(-1).tag === 'p') stack.pop();
    const node = { tag, attrs: attributes(attrs), children: [] };
    stack.at(-1).children.push(node);
    if (!/\/\s*$/.test(attrs) && (xml || !/^(img|hr|br|meta|input|link|base|source|area|wbr|col|embed)$/.test(tag))) stack.push(node);
    if (stack.length > 150) throw new IntakeError('Document nesting is too deep.');
  }
  return root;
}
export function* elements(node, tag) {
  for (const child of node?.children ?? []) {
    if (typeof child === 'string') continue;
    if (!tag || child.tag === tag) yield child;
    yield* elements(child, tag);
  }
}
export const first = (node, tag) => elements(node, tag).next().value;
function textOf(node) {
  if (typeof node === 'string') return node;
  if (!node || ['script', 'style'].includes(node.tag)) return '';
  return node.children.map(textOf).join('') + (/^(p|li|div|br|h\d|tr|td|section)$/.test(node.tag) ? ' ' : '');
}
export const plain = node => squash(textOf(node));

export function markup(node, replace) {
  if (typeof node === 'string') return escape(node);
  const override = replace(node);
  if (override != null) return override;
  const { tag, attrs } = node;
  if (DROP.has(tag) || /display:\s*none/i.test(attrs.style) || attrs['aria-hidden'] === 'true') return '';
  const content = node.children.map(c => markup(c, replace)).join('');
  if (!tag || /^(html|body|main|article|section|header|div|span)$/.test(tag) && !attrs['data-anchor']) {
    return content.trim() && !/<(?:p|ol|ul|table|blockquote|figure|h\d|pre|div)\b/.test(content) && /^(div|section|body|article|main)$/.test(tag)
      ? '<p>' + content + '</p>' : content;
  }
  const name = ({ b: 'strong', i: 'em' })[tag] || tag;
  const attr = Object.entries(attrs).map(([k, v]) => ' ' + k + '="' + escape(v) + '"').join('');
  return '<' + name + attr + '>' + (/^(img|br|hr)$/.test(name) ? '' : content + '</' + name + '>');
}

export async function urlsToBook(urls, meta = {}, { fetchPage = url => fetch(url, { signal: AbortSignal.timeout(30000) }) } = {}) {
  if (!urls.length || !urls.every(u => syncURL(u))) throw new IntakeError('Supply HTTP(S) links without credentials.');
  const chapters = [];
  for (const url of urls) {
    const page = await fetchPage(url);
    if (page?.ok === false) throw new IntakeError('A book page could not be fetched.');
    const html = typeof page === 'string' ? page : page.html ?? await page.text();
    const doc = parseMarkup(html);
    const body = first(doc, 'article') || first(doc, 'main') || first(doc, 'body') || doc;
    const title = plain(first(body, 'h1')) || page.title || plain(first(doc, 'title')) || 'Chapter ' + (chapters.length + 1);
    const block = markup(body, ({ tag, attrs }) => {
      if (/^(head|nav|footer|aside|form|button|script|style|noscript)$/.test(tag) ||
          /\b(subscribe|comments|social-share|post-footer|paywall)\b/i.test(attrs.class)) return '';
      const key = tag === 'img' ? 'src' : tag === 'a' ? 'href' : null;
      if (key && attrs[key] && !attrs[key].startsWith('#')) {
        const target = URL.parse(attrs[key], page.url || url);
        if (target) attrs[key] = target.href;
      }
    });
    chapters.push({ title, blocks: [block] });
  }
  return buildBook({ ...meta, title: meta.title || chapters[0].title, url: meta.url || urls[0], sourceFormat: 'web' }, chapters);
}
