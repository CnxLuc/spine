// Taking the reading with you: the supercut, the outline, or the whole article
// as Markdown, to copy or to send to Obsidian as a new note.
import { squash } from './text.js';

const escape = text => text.replace(/([\\`*_[\]])/g, '\\$1');

// Inline content as Markdown, skipping Spine's own pills and footnote markers.
function inline(node, { skipHidden = false } = {}) {
  let out = '';
  for (const child of node.childNodes) {
    if (child.nodeType === Node.TEXT_NODE) {
      out += escape(child.data.replace(/\s+/g, ' '));
      continue;
    }
    if (child.nodeType !== Node.ELEMENT_NODE) continue;
    if (child.matches('.pill, sup.fn, .anchor, .carousel-icon')) continue;
    if (skipHidden && child.matches('.h, .hb')) continue;
    const content = inline(child, { skipHidden });
    switch (child.nodeName) {
      case 'STRONG':
        out += content.trim() ? `**${content.trim()}**` : content;
        break;
      case 'EM':
        out += content.trim() ? `*${content.trim()}*` : content;
        break;
      case 'CODE':
        out += `\`${child.textContent}\``;
        break;
      case 'A':
        out += child.getAttribute('href')?.startsWith('#') ? content : `[${content.trim()}](${child.href})`;
        break;
      case 'BR':
        out += '  \n';
        break;
      case 'IMG':
        out += child.src ? `![${escape(child.alt || '')}](${child.dataset.full || child.src})` : '';
        break;
      case 'UL':
      case 'OL':
        break;
      default:
        out += content;
    }
  }
  return out;
}

function list(element, depth = 0) {
  const items = [...element.children].filter(child => child.nodeName === 'LI');
  return items
    .map((item, index) => {
      const marker = element.nodeName === 'OL' ? `${(Number(element.getAttribute('start')) || 1) + index}.` : '-';
      const nested = [...item.children]
        .filter(child => child.nodeName === 'UL' || child.nodeName === 'OL')
        .map(child => list(child, depth + 1))
        .join('\n');
      const line = `${'  '.repeat(depth)}${marker} ${inline(item).trim()}`;
      return nested ? `${line}\n${nested}` : line;
    })
    .join('\n');
}

// The whole article, from the reader's own blocks.
export function articleMarkdown(article) {
  const out = [];
  for (const section of article.sections) {
    if (section.headingEl && !section.synthetic) out.push(`## ${squash(section.heading)}`);
    for (const element of section.body.children) out.push(block(element));
  }
  return out.filter(Boolean).join('\n\n');
}

function block(element) {
  switch (element.nodeName) {
    case 'P':
      return inline(element).trim();
    case 'H3':
      return `### ${squash(element.textContent)}`;
    case 'H4':
      return `#### ${squash(element.textContent)}`;
    case 'UL':
    case 'OL':
      return list(element);
    case 'BLOCKQUOTE':
      return [...element.children]
        .map(child => block(child))
        .filter(Boolean)
        .join('\n\n')
        .split('\n')
        .map(line => `> ${line}`)
        .join('\n');
    case 'PRE':
      return `\`\`\`\n${element.textContent}\n\`\`\``;
    case 'FIGURE': {
      const images = [...element.querySelectorAll('img')]
        .map(img => `![${escape(img.alt || '')}](${img.dataset.full || img.src})`)
        .join('\n');
      const caption = element.querySelector('figcaption');
      return [images, caption ? `*${squash(caption.textContent)}*` : ''].filter(Boolean).join('\n');
    }
    case 'HR':
      return '---';
    case 'DIV':
      if (element.classList.contains('table-wrap')) {
        const rows = [...element.querySelectorAll('tr')].map(
          row => `| ${[...row.children].map(cell => squash(cell.textContent).replace(/\|/g, '\\|')).join(' | ')} |`,
        );
        if (rows.length > 1) rows.splice(1, 0, `|${' --- |'.repeat(rows[0].split(' | ').length)}`);
        return rows.join('\n');
      }
      if (element.classList.contains('regroup') || element.classList.contains('regrouped') || element.classList.contains('carousel')) {
        return '';
      }
      return inline(element).trim();
    default:
      return '';
  }
}

// The supercut: the key sentences in order, with each folded run shown as its
// bridge in brackets, or an ellipsis.
export function supercutMarkdown(article, runs, bridges, bridgesOn) {
  const runBySentence = new Map();
  for (const run of runs) for (const sentence of run.hidden) runBySentence.set(sentence.id, run);
  const out = [];
  for (const section of article.sections) {
    if (section.headingEl) out.push(`## ${squash(section.heading)}`);
    let paragraph = [];
    const flush = (prefix = '') => {
      const text = paragraph.join(' ').replace(/\s+/g, ' ').trim();
      if (text) out.push(prefix + text);
      paragraph = [];
    };
    for (const block of section.blocks) {
      const prefix = block.kind === 'li' ? '- ' : block.kind === 'quote' ? '> ' : '';
      let lastRun = null;
      for (const sentence of block.sentences) {
        const run = runBySentence.get(sentence.id);
        if (!run) {
          paragraph.push(sentence.lead ? `**${escape(sentence.text)}**` : escape(sentence.text));
          lastRun = null;
          continue;
        }
        if (run === lastRun) continue;
        lastRun = run;
        // A run that continues from an earlier paragraph was already noted.
        if (run.hidden[0] !== sentence) continue;
        const bridge = bridgesOn && bridges[run.key];
        paragraph.push(bridge ? `*[${escape(bridge)}]*` : '…');
      }
      flush(prefix);
    }
  }
  return out.join('\n\n');
}

export function outlineMarkdown(article, summaries) {
  const out = [];
  for (const section of article.sections) {
    const summary = summaries.get(section.index);
    if (!summary && !section.headingEl) continue;
    out.push(`## ${squash(section.heading)}`);
    if (summary) out.push(summary);
  }
  return out.join('\n\n');
}

export function header(meta) {
  const lines = [`# ${meta.title}`, ''];
  const by = [meta.byline, meta.siteName, meta.published].filter(Boolean).join(' · ');
  if (by) lines.push(`*${by}*`);
  lines.push(`Source: ${meta.url}`);
  return lines.join('\n');
}

export function obsidianNote(article, { outline, supercut }) {
  const meta = article.meta;
  const quote = value => `"${String(value ?? '').replace(/"/g, '\\"')}"`;
  const today = new Date().toISOString().slice(0, 10);
  const front = [
    '---',
    `title: ${quote(meta.title)}`,
    meta.byline ? `author: ${quote(meta.byline)}` : null,
    `source: ${quote(meta.url)}`,
    `site: ${quote(meta.siteName)}`,
    meta.published ? `published: ${quote(meta.published)}` : null,
    `clipped: ${today}`,
    `words: ${article.words}`,
    'tags: [clippings, spine]',
    '---',
  ].filter(Boolean);
  const parts = [front.join('\n'), header(meta)];
  if (outline) parts.push('## Outline', outline.replace(/^## /gm, '### '));
  if (supercut) parts.push('## Supercut', supercut.replace(/^## /gm, '### '));
  if (!outline && !supercut) parts.push(articleMarkdown(article));
  return parts.join('\n\n');
}

export function openInObsidian(markdown, title, { vault, folder }) {
  const name = squash(title)
    .replace(/[\\/:*?"<>|#^[\]]/g, '')
    .slice(0, 120)
    .trim() || 'Spine clipping';
  const file = folder ? `${folder.replace(/\/+$/, '')}/${name}` : name;
  const params = new URLSearchParams();
  if (vault) params.set('vault', vault);
  params.set('file', file);
  params.set('content', markdown);
  const url = `obsidian://new?${params.toString().replace(/\+/g, '%20')}`;
  const link = document.createElement('a');
  link.href = url;
  link.rel = 'noopener';
  document.body.append(link);
  link.click();
  link.remove();
}

// A book note can be exported while only some chapters have sentence notes.
// Keep the reader's own words distinct from both the source and the map.
export function bookObsidianNote({ manifest, bookMap, chapterNotesById = {}, highlights = [] }) {
  const { meta, chapters } = manifest;
  const yaml = value => JSON.stringify(String(value ?? ''));
  const md = value => escape(squash(value)).replaceAll('<', '&lt;');
  const heading = ch => md(ch.title || `Chapter ${ch.index + 1}`);
  const titles = new Map(chapters.map(ch => [ch.id, heading(ch)]));
  const out = [
    [
      '---',
      `title: ${yaml(meta.title)}`,
      `author: ${yaml(meta.byline)}`,
      'type: book',
      `source: ${yaml(meta.url)}`,
      `words: ${Number(meta.words) || chapters.reduce((n, ch) => n + (Number(ch.words) || 0), 0)}`,
      `chapters: ${chapters.length}`,
      'tags: [books, spine]',
      '---',
    ].join('\n'),
    `# ${md(meta.title)}`,
  ];
  if (meta.byline) out.push(`*${md(meta.byline)}*`);
  const bullets = values => values.map(value => '- ' + value).join('\n');
  const synthesis = bookMap?.synthesis;
  if (synthesis) {
    out.push('## The Book Spine', md(synthesis.thesis), '### Structural arc');
    for (const paragraph of synthesis.arc.split(/\n\s*\n/)) out.push(md(paragraph));
    if (synthesis.parts?.length) {
      out.push(bullets(synthesis.parts.map(part => `**${md(part.title)}** — ${md(part.summary)}`)));
    }
    if (synthesis.coreConcepts?.length) {
      out.push('### Core concepts', bullets(synthesis.coreConcepts.map(concept => {
        const refs = concept.chapters.map(id => titles.get(id)).filter(Boolean);
        const where = refs.length ? ` *(${refs.join(' → ')})*` : '';
        return `**${md(concept.name)}** — ${md(concept.summary)}${where}`;
      })));
    }
    if (synthesis.tensionsAndLimits?.length) {
      out.push('### Tensions and limits', bullets(synthesis.tensionsAndLimits.map(md)));
    }
    if (synthesis.readingPaths) {
      const { fastPath, deepPath } = synthesis.readingPaths;
      out.push('### Reading paths', bullets([['Fast', fastPath], ['Deep', deepPath]]
        .map(([name, path]) => `**${name} · ${path.minutes} min** — ${md(path.note)}`)));
    }
  }

  out.push('## Chapter Map');
  for (const ch of chapters) {
    const digest = bookMap?.chapters?.[ch.id];
    const saved = chapterNotesById instanceof Map ? chapterNotesById.get(ch.id) : chapterNotesById[ch.id];
    const notes = saved?.notes ?? saved;
    if (!digest && !notes && ch.matter === 'back') continue;
    out.push('### ' + heading(ch));
    if (digest) {
      out.push(`*${md(digest.role).replaceAll('-', ' ')} · ${md(digest.recommendedLens)}* — ${md(digest.recommendedWhy)}`,
        md(digest.summary));
      if (digest.keyClaims?.length) out.push(bullets(digest.keyClaims.map(md)));
    }
    const sections = Object.values(notes?.sections ?? {}).map(item => md(item?.summary ?? item)).filter(Boolean);
    for (const part of notes?.chapters ?? []) sections.push(`**${md(part.title)}** — ${md(part.summary)}`);
    if (sections.length) out.push('#### Section notes', bullets(sections));
  }

  const grouped = new Map();
  for (const mark of Object.values(highlights)) {
    if (!mark || mark.removed || !titles.has(mark.chapter) || !(mark.note?.trim() || mark.quote?.trim())) continue;
    if (!grouped.has(mark.chapter)) grouped.set(mark.chapter, []);
    grouped.get(mark.chapter).push(mark);
  }
  const quoted = value => value.trim().split(/\r?\n/).map(line => '> ' + escape(line).replaceAll('<', '&lt;')).join('\n');
  if (grouped.size) out.push('## Highlights & Margin Notes');
  for (const ch of chapters) {
    const marks = grouped.get(ch.id);
    if (!marks) continue;
    out.push('### ' + heading(ch));
    const position = mark => mark.parts?.[0]?.n ?? Infinity;
    for (const mark of marks.sort((a, b) => position(a) - position(b))) {
      const lines = [`> **${md(mark.color || 'Highlight')}**`];
      if (mark.quote?.trim()) lines.push('>', quoted(mark.quote));
      if (mark.note?.trim()) lines.push('>', '> **Margin note**', quoted(mark.note));
      out.push(lines.join('\n'));
    }
  }
  return out.join('\n\n');
}
