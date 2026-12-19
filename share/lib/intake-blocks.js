import { allowedTag, cleanAttribute, DROP } from './clean-policy.js';
import { squash } from './article-text.js';

export class IntakeError extends Error {}

// Redact before slicing article text too, so an offset cannot split a code.
export function redact(text) {
  return text.replace(/spine(?:1|_oauth1|_ac1|_client1)\.[\w.-]*/gi, '[redacted]')
    .replace(/authorization[ \t]*:[^\r\n]*/gi, '[redacted]')
    .replace(/\bbearer[ \t]+[\w.+/~=-]{16,}/gi, '[redacted]');
}

export const escape = text => text.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');
const entities = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: '\u00a0' };
function decode(text) {
  return text.replace(/&(amp|lt|gt|quot|apos|nbsp|#\d{1,8}|#x[\da-fA-F]{1,6});/g, (_, key) => {
    if (key[0] !== '#') return entities[key];
    const n = Number(key.slice(1).replace(/^x/, '0x'));
    return n > 0 && n <= 0x10ffff ? String.fromCodePoint(n) : '\ufffd';
  });
}

const empty = new Set('img hr br base embed frame input link meta source track area col param wbr'.split(' '));
const breaks = new Set('br li p blockquote tr td th figcaption h1 h2 h3 h4 h5 h6 pre'.split(' '));

// Intake accepts fragments from the rebuilder, not arbitrary web pages.
// Read tags with quoted attributes as a unit. Never copy raw markup to
// output, even on a parse error. Readers run cleanBlock again on opening.
function attributes(tag, raw) {
  const kept = new Map();
  const attr = /\s+([^\s"'<>/=]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?/gy;
  for (const match of raw.matchAll(attr)) {
    const name = match[1].toLowerCase();
    const value = cleanAttribute(tag, name, decode(match[2] ?? match[3] ?? match[4] ?? ''));
    if (value !== null && !kept.has(name)) kept.set(name, value);
  }
  return [...kept].map(([name, value]) => ' ' + name + '="' + escape(value) + '"').join('');
}

export function cleanBlocks(html, title) {
  const result = [];
  const stack = [];
  const tokens = /<!--(?:[\s\S]*?-->|[\s\S]*$)|<(\/?)([a-z][\w:-]*)(?=[\s/>])((?:[^"'<>]|"[^"]*"|'[^']*')*)>|[^<]+|</giy;
  let root, dropping = 0;
  function finish() {
    if (!root) return;
    if (root.tag === 'h1' && squash(root.text).toLowerCase() === title?.toLowerCase()) return;
    if (root.tag === 'h1') root.tag = 'h2';
    root.html = root.html.replace(/<(\/?)h1\b/g, '<$1h2');
    result.push(root);
  }
  function close() {
    const tag = stack.pop();
    if (DROP.has(tag)) dropping--;
    else if (!dropping && allowedTag(tag)) {
      root.html += '</' + tag + '>';
      if (breaks.has(tag)) root.text += '\n';
      if (!--root.depth) {
        finish();
        root = null;
      }
    }
  }
  for (const [raw, end, name, attrs] of html.matchAll(tokens)) {
    if (!name) {
      if (root && !dropping) {
        // Preserve the reader's empty text-node boundary, never comment text.
        if (raw === '<!---->') root.html += raw;
        if (raw.startsWith('<!--')) continue;
        const text = decode(raw);
        root.html += escape(text);
        root.text += text;
      }
      continue;
    }
    const tag = name.toLowerCase();
    if (end) {
      const index = stack.lastIndexOf(tag);
      if (index !== -1 && (!dropping || DROP.has(tag))) while (stack.length > index) close();
      continue;
    }
    if (!empty.has(tag)) {
      if (stack.length >= 100) throw new IntakeError('Simplify deeply nested blocks.');
      stack.push(tag);
      if (DROP.has(tag)) dropping++;
    }
    if (dropping || !allowedTag(tag)) continue;
    root ??= { tag, html: '', text: '', depth: 0 };
    root.html += '<' + tag + attributes(tag, attrs) + '>';
    if (!empty.has(tag)) root.depth++;
    else if (!root.depth) {
      finish();
      root = null;
    } else if (tag === 'br') root.text += '\n';
  }
  while (stack.length) close();
  return result;
}

export function readableText(blocks) {
  return blocks.flatMap(block => cleanBlocks(block)).map(({ text }) => text.trim()).filter(Boolean).join('\n\n');
}
