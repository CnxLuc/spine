import { cleanAttribute, DROP } from './clean-policy.js';
import { escape, IntakeError } from './intake-blocks.js';

// Parse inline markup before escaping. Code, link destinations and image
// attributes never pass through a second emphasis or link substitution.
const styles = { '**': 'strong', '__': 'strong', '*': 'em', _: 'em', '~~': 's' };
const inlineTokens = new RegExp([
  /\\([\\`*_~[\]()|])/.source,
  /`([^`]+)`/.source,
  /(!?)\[([^\[\]]*)\]\(((?:[^()\s]|\([^()\s]*\))+)(?:\s+"[^"]*")?\)/.source,
  /<((?:https?:\/\/|mailto:)[^\s<>]+)>/.source,
  /<(\/?)([a-z][\w:-]*)(?=[\s/>])(?:[^"'<>]|"[^"]*"|'[^']*')*>/.source,
  /\*\*|__|~~|\*|_/.source,
].join('|'), 'gi');

function inline(text, inLink = false) {
  const pieces = [];
  const open = [];
  let from = 0;
  for (const match of text.matchAll(inlineTokens)) {
    const [token, literal, code, image, label, destination, auto, closing, rawTag] = match;
    const url = auto || destination;
    pieces.push(escape(text.slice(from, match.index)));
    from = match.index + token.length;
    if (rawTag) {
      // Ignore raw HTML formatting. Keep only the names of excluded
      // elements so cleanBlocks also discards their untrusted contents.
      const tag = rawTag.toLowerCase();
      if (DROP.has(tag)) pieces.push('<' + closing + tag + '>');
    } else if (literal) pieces.push(escape(literal));
    else if (code) pieces.push('<code>' + escape(code) + '</code>');
    else if (url) {
      if (image && cleanAttribute('img', 'src', url)) {
        const src = escape(url);
        const alt = escape(label);
        pieces.push('<figure class="fig"><img src="' + src + '" alt="' + alt +
          '" loading="lazy" decoding="async" data-full="' + src + '">' +
          (alt ? '<figcaption>' + alt + '</figcaption>' : '') + '</figure>');
      } else if (!image && !inLink && cleanAttribute('a', 'href', url)) {
        const attrs = url.startsWith('#') ? 'class="jump" data-jump="' + escape(url.slice(1)) + '"'
          : 'target="_blank" rel="noopener noreferrer"';
        pieces.push('<a href="' + escape(url) + '" ' + attrs + '>' + (auto ? escape(auto) : inline(label, true)) + '</a>');
      } else pieces.push(escape(auto || label));
    } else {
      const before = text[match.index - 1] || ' ';
      const after = text[from] || ' ';
      if (token.startsWith('_') && /\w/.test(before) && /\w/.test(after)) {
        pieces.push(token);
      } else if (open.at(-1)?.token === token && /\S/.test(before)) {
        pieces[open.pop().index] = '<' + styles[token] + '>';
        pieces.push('</' + styles[token] + '>');
      } else {
        if (/\S/.test(after)) open.push({ token, index: pieces.length });
        pieces.push(token);
      }
    }
  }
  pieces.push(escape(text.slice(from)));
  return pieces.join('');
}

const heading = /^(#{1,6})\s+(.+)/;
const list = /^(?:([-*+])|(\d{1,5})[.)])\s+(.+)/;
const rule = /^(?:-{3,}|\*{3,}|_{3,})$/;
const fence = /^(`{3,}|~{3,})/;
const cells = line => line.trim().replace(/^\||\|$/g, '').split(/(?<!\\)\|/).map(cell => cell.trim());
function tableAt(lines, i) {
  return lines[i].includes('|') && lines[i + 1]?.includes('|') &&
    cells(lines[i + 1]).every(cell => /^:?-+:?$/.test(cell));
}
function tableRow(line, tag) {
  return '<tr>' + cells(line).map(cell => '<' + tag + '>' + inline(cell) + '</' + tag + '>').join('') + '</tr>';
}

export function markdownBlocks(markdown, depth = 0) {
  if (depth > 12) throw new IntakeError('Simplify deeply nested quotations.');
  const lines = markdown.replace(/\r\n?/g, '\n').split('\n');
  const blocks = [];
  let i = 0;
  while (i < lines.length) {
    const line = lines[i].trim();
    if (!line) { i++; continue; }
    const start = line.match(fence)?.[1];
    const head = line.match(heading);
    const first = line.match(list);
    if (start) {
      const code = [];
      i++;
      const end = new RegExp('^' + start[0] + '{' + start.length + ',}$');
      while (i < lines.length && !end.test(lines[i].trim())) code.push(lines[i++]);
      i++;
      blocks.push('<pre><code>' + escape(code.join('\n')) + '</code></pre>');
    } else if (head) {
      const tag = 'h' + Math.min(head[1].length, 4);
      blocks.push('<' + tag + '>' + inline(head[2].replace(/ +#+$/, '')) + '</' + tag + '>');
      i++;
    } else if (rule.test(line)) {
      blocks.push('<hr>');
      i++;
    } else if (line.startsWith('>')) {
      const quoted = [];
      while (i < lines.length && lines[i].trimStart().startsWith('>')) quoted.push(lines[i++].trimStart().replace(/^> ?/, ''));
      blocks.push('<blockquote>' + markdownBlocks(quoted.join('\n'), depth + 1).join('\n') + '</blockquote>');
    } else if (first) {
      const tag = first[2] ? 'ol' : 'ul';
      const items = [];
      while (i < lines.length) {
        const next = lines[i].trim().match(list);
        if (!next || !!first[2] !== !!next[2]) break;
        i++;
        const parts = [next[3]];
        while (i < lines.length && /^\s+\S/.test(lines[i]) && !list.test(lines[i].trim())) parts.push(lines[i++].trim());
        items.push('<li>' + inline(parts.join(' ')) + '</li>');
      }
      const attr = first[2] && first[2] !== '1' ? ' start="' + first[2] + '"' : '';
      blocks.push('<' + tag + attr + '>' + items.join('\n') + '</' + tag + '>');
    } else if (tableAt(lines, i)) {
      const rows = [tableRow(line, 'th')];
      i += 2;
      while (i < lines.length && lines[i].includes('|')) rows.push(tableRow(lines[i++], 'td'));
      blocks.push('<div class="table-wrap"><table><tbody>' + rows.join('') + '</tbody></table></div>');
    } else {
      const parts = [line];
      i++;
      while (i < lines.length) {
        const next = lines[i].trim();
        if (!next || next.startsWith('>') || heading.test(next) || fence.test(next) || list.test(next) ||
            rule.test(next) || tableAt(lines, i)) break;
        parts.push(next);
        i++;
      }
      // A full-width figure is a sibling of the surrounding paragraphs.
      for (const part of inline(parts.join(' ')).split(/(<figure .*?<\/figure>)/s)) {
        if (part.trim()) blocks.push(part.startsWith('<figure ') ? part : '<p>' + part.trim() + '</p>');
      }
    }
  }
  return blocks;
}
