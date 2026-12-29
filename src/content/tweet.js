// Turning an X post or self-thread into clean reading blocks, without losing
// line breaks, bullet lists, inline styles, media or quoted posts.
//
// X sets a post's body in a single pre-wrap container using raw newline
// characters, outside which sit its photos, videos and quoted post. Readability
// collapses those newlines into one paragraph and pulls in X's chrome
// ("Post", "Conversation", unread counts in document.title). This module reads
// the focal post and any contiguous self-thread directly from X's markup.
import { squash, wordCount } from './text.js';

const X_HOST = /(^|\.)(x|twitter)\.com$/i;
const STATUS_PATH = /^\/([^/]+)\/status(?:es)?\/(\d+)/i;
const GENERIC_ALT = /^(image|photo|picture|embedded video|video|media|gif|alt)$/i;
const DISCOVER_BOUNDARY = /^(discover more|more posts|who to follow|relevant people|more replies)$/i;
const UNORDERED_ITEM = /^(\s*)(?:([-*•▪▸►‣⁃◦→])|(—|–)|(=>))\s+(?=\S)/;
const ORDERED_ITEM = /^(\s*)(\d{1,2})[.)]\s+(?=\S)/;
const MEDIA_SELF_LINK = /^(?:https?:\/\/)?(?:pic\.(?:twitter|x)\.com\/\S+|(?:twitter|x)\.com\/[^/]+\/status\/\d+\/(?:photo|video)\/\d+)/i;
const GREETING_ONLY = /^(hi|hey|hello|thread|a thread|mega ?thread|update|announcement|psa|tldr|tl;dr|gm|gn|fyi|quick thread|short thread)$/i;

const make = (tag, attrs = {}) => {
  const element = document.createElement(tag);
  for (const [name, value] of Object.entries(attrs)) {
    if (value !== undefined && value !== null && value !== false) element.setAttribute(name, value);
  }
  return element;
};

function absolute(url, base) {
  if (!url) return null;
  try {
    return new URL(url.trim(), base).href;
  } catch {
    return null;
  }
}

function safeHref(raw, base) {
  if (!raw || /^\s*javascript:/i.test(raw)) return null;
  const href = absolute(raw, base);
  if (!href) return null;
  try {
    const parsed = new URL(href);
    return /^(https?|mailto):$/i.test(parsed.protocol) ? parsed.href : null;
  } catch {
    return null;
  }
}

function safeImageSrc(raw, base) {
  if (!raw) return null;
  if (/^\s*data:image\/(png|jpe?g|gif|webp|avif|svg\+xml)[;,]/i.test(raw)) {
    return raw.length > 400 ? raw.trim() : null;
  }
  const src = absolute(raw, base);
  if (!src || !/^https?:/i.test(src)) return null;
  if (/\/(profile_images|profile_banners|emoji)\//i.test(src)) return null;
  return src;
}

function photoVariant(rawUrl, variant) {
  try {
    const parsed = new URL(rawUrl);
    if (!/(^|\.)pbs\.twimg\.com$/i.test(parsed.hostname) || !parsed.pathname.includes('/media/')) {
      return rawUrl;
    }
    parsed.searchParams.set('name', variant);
    if (!parsed.searchParams.has('format') && !/\.(jpe?g|png|webp|gif|avif)$/i.test(parsed.pathname)) {
      parsed.searchParams.set('format', 'jpg');
    }
    return parsed.href;
  } catch {
    return rawUrl;
  }
}

function mediaKey(rawUrl) {
  try {
    const parsed = new URL(rawUrl);
    return `${parsed.origin}${parsed.pathname}`.replace(/\.[a-z0-9]+$/i, '');
  } catch {
    return rawUrl;
  }
}

function formatDate(value, lang) {
  if (!value) return '';
  const date = new Date(value);
  if (Number.isNaN(date.getTime()) || date.getFullYear() < 1990) return '';
  try {
    return new Intl.DateTimeFormat(lang || 'en', { day: 'numeric', month: 'long', year: 'numeric' }).format(date);
  } catch {
    return date.toDateString();
  }
}

const positiveInt = value => {
  const n = parseInt(value, 10);
  return Number.isFinite(n) && n > 0 ? n : null;
};

export function parseXStatusUrl(url) {
  let parsed;
  try {
    parsed = url instanceof URL ? url : new URL(url);
  } catch {
    return null;
  }
  if (!X_HOST.test(parsed.hostname)) return null;
  const match = parsed.pathname.match(STATUS_PATH);
  if (!match) return null;
  const author = match[1];
  const id = match[2];
  return {
    author: author.toLowerCase() === 'i' ? '' : author,
    id,
    canonical: author.toLowerCase() === 'i' ? `https://x.com/i/status/${id}` : `https://x.com/${author}/status/${id}`,
  };
}

// Separates an outer tweet article from any nested quoted tweet card inside it.
function splitQuote(article) {
  const explicit = article.querySelector('[data-testid="quoteTweet"]');
  if (explicit) return explicit;
  const users = [...article.querySelectorAll('[data-testid="User-Name"]')];
  if (users.length < 2) return null;
  const primary = users[0];
  const quoted = users[1];
  let best = quoted;
  let current = quoted.parentElement;
  while (current && current !== article && !current.contains(primary)) {
    best = current;
    if (current.getAttribute('role') === 'link' || current.getAttribute('tabindex') === '0') {
      return current;
    }
    current = current.parentElement;
  }
  return best;
}

// Author name and @handle from X's User-Name block.
function readAuthor(root, quoteRoot = null) {
  const block = [...root.querySelectorAll('[data-testid="User-Name"]')].find(el => !(quoteRoot && quoteRoot.contains(el)));
  if (!block) return { name: '', handle: '' };
  let handle = '';
  let name = '';
  // Look at links and leaf text first so timestamps or verification labels stay out.
  for (const link of block.querySelectorAll('a')) {
    const text = squash(link.textContent);
    if (!text) continue;
    if (!handle && /^@[A-Za-z0-9_]{1,30}$/.test(text)) {
      handle = text;
      continue;
    }
    if (!name && !/^@/.test(text) && !/^·$/.test(text) && !link.querySelector('time')) {
      name = text;
    }
  }
  if (!handle) {
    const match = block.textContent.match(/@[A-Za-z0-9_]{1,30}/);
    if (match) handle = match[0];
  }
  if (!name) {
    const raw = squash(block.textContent.split('@')[0] ?? '').replace(/\s*·\s*$/, '');
    if (raw) name = raw;
  }
  return { name, handle };
}

function readTweetMeta(article, quoteRoot, base) {
  const own = el => !(quoteRoot && quoteRoot.contains(el));
  const timeEl = [...article.querySelectorAll('time[datetime]')].find(own) ?? [...article.querySelectorAll('time')].find(own);
  const datetime = timeEl?.getAttribute('datetime') || '';
  const timeLink = timeEl?.closest('a[href]');
  const statusLinks = [...article.querySelectorAll('a[href*="/status/"]')].filter(own);
  const permalinkEl = (timeLink && own(timeLink) && /\/status(?:es)?\/\d+/i.test(timeLink.getAttribute('href') || '') ? timeLink : null)
    ?? statusLinks.find(a => !/\/(photo|video|analytics|likes|retweets|quotes)\b/i.test(a.getAttribute('href') || ''))
    ?? statusLinks[0]
    ?? null;
  const href = permalinkEl ? absolute(permalinkEl.getAttribute('href'), base) : null;
  const parsed = href ? parseXStatusUrl(href) : null;
  const author = readAuthor(article, quoteRoot);
  return {
    id: parsed?.id || '',
    url: parsed?.canonical || href || '',
    author,
    handleLower: (author.handle.replace(/^@/, '') || parsed?.author || '').toLowerCase(),
    datetime,
  };
}

function isDiscoverBoundary(node) {
  if (!node || node.nodeType !== Node.ELEMENT_NODE) return false;
  if (node.querySelector('article[data-testid="tweet"]')) return false;
  const text = squash(node.textContent);
  if (DISCOVER_BOUNDARY.test(text)) return true;
  for (const heading of node.querySelectorAll('h1, h2, h3, [role="heading"]')) {
    if (DISCOVER_BOUNDARY.test(squash(heading.textContent))) return true;
  }
  return false;
}

// Finds the focal tweet and any contiguous self-thread by the same author.
function collectThreadTweets(doc, status, base) {
  const container =
    doc.querySelector('[aria-label="Timeline: Conversation"]') ||
    doc.querySelector('[data-testid="primaryColumn"]') ||
    doc.querySelector('main') ||
    doc.body;
  if (!container) return [];

  // Walk cellInnerDivs when present so "Discover more" dividers stop thread collection.
  const cells = [...container.querySelectorAll('[data-testid="cellInnerDiv"]')];
  const entries = [];
  if (cells.length) {
    for (const cell of cells) {
      if (isDiscoverBoundary(cell)) {
        entries.push({ boundary: true });
        continue;
      }
      const articles = [...cell.querySelectorAll('article[data-testid="tweet"]')].filter(
        el => el.parentElement?.closest('article[data-testid="tweet"]') === null,
      );
      for (const article of articles) {
        const quoteRoot = splitQuote(article);
        entries.push({ article, quoteRoot, meta: readTweetMeta(article, quoteRoot, base) });
      }
    }
  } else {
    const articles = [...container.querySelectorAll('article[data-testid="tweet"]')].filter(
      el => el.parentElement?.closest('article[data-testid="tweet"]') === null,
    );
    for (const article of articles) {
      const quoteRoot = splitQuote(article);
      entries.push({ article, quoteRoot, meta: readTweetMeta(article, quoteRoot, base) });
    }
  }

  const tweetEntries = entries.filter(e => !e.boundary);
  if (!tweetEntries.length) return [];

  // Match the status ID from the URL first; fall back to the first tweet.
  let focalPos = entries.findIndex(e => !e.boundary && status.id && e.meta.id === status.id);
  if (focalPos < 0) {
    focalPos = entries.findIndex(e => !e.boundary);
  }
  if (focalPos < 0) return [];

  const focal = entries[focalPos];
  const authorHandle = focal.meta.handleLower || status.author.toLowerCase();
  const thread = [focal];

  if (authorHandle) {
    // Walk backward for parent self-thread tweets if the reader opened mid-thread.
    for (let i = focalPos - 1; i >= 0; i--) {
      const item = entries[i];
      if (item.boundary || item.meta.handleLower !== authorHandle) break;
      thread.unshift(item);
    }
    // Walk forward for author continuations, stopping at the first other author or divider.
    for (let i = focalPos + 1; i < entries.length; i++) {
      const item = entries[i];
      if (item.boundary || item.meta.handleLower !== authorHandle) break;
      thread.push(item);
    }
  }

  // Deduplicate by status ID when available.
  const seen = new Set();
  return thread.filter(item => {
    if (!item.meta.id) return true;
    if (seen.has(item.meta.id)) return false;
    seen.add(item.meta.id);
    return true;
  });
}

function numericWeight(value) {
  if (!value) return 400;
  if (value === 'bold' || value === 'bolder') return 700;
  const n = parseInt(value, 10);
  return Number.isFinite(n) ? n : 400;
}

function isBoldElement(el, styled, baseWeight) {
  if (el.localName === 'strong' || el.localName === 'b' || el.hasAttribute('data-spine-strong')) return true;
  if (styled) {
    const weight = numericWeight(styled.getComputedStyle(el).fontWeight);
    if (weight >= 600 && weight > baseWeight) return true;
  } else {
    const inline = el.getAttribute('style') || '';
    if (/font-weight\s*:\s*(bold|bolder|[6-9]\d\d)/i.test(inline)) return true;
  }
  return false;
}

function isItalicElement(el, styled, baseStyle) {
  if (el.localName === 'em' || el.localName === 'i' || el.hasAttribute('data-spine-em')) return true;
  if (styled) {
    const style = styled.getComputedStyle(el).fontStyle;
    if (style === 'italic' && baseStyle !== 'italic') return true;
  } else {
    const inline = el.getAttribute('style') || '';
    if (/font-style\s*:\s*italic/i.test(inline)) return true;
  }
  return false;
}

// Visible text of a link inside tweetText, dropping X's visually hidden "https://"
// prefix spans while keeping emoji alt characters.
function linkLabel(anchor) {
  let out = '';
  const walk = node => {
    if (node.nodeType === Node.TEXT_NODE) {
      out += node.data;
      return;
    }
    if (node.nodeType !== Node.ELEMENT_NODE) return;
    if (node.localName === 'img') {
      out += node.getAttribute('alt') || '';
      return;
    }
    if (node.getAttribute('aria-hidden') === 'true') {
      const hidden = node.textContent || '';
      if (/^https?:\/\/$/i.test(hidden.trim())) return;
    }
    for (const child of node.childNodes) walk(child);
  };
  walk(anchor);
  return squash(out);
}

// Walks [data-testid="tweetText"] into lines of inline tokens, keeping raw
// newlines intact instead of collapsing them to spaces.
export function extractTweetLines(textEl, base, { skipUrls = new Set(), hasMedia = false } = {}) {
  const styled = textEl.ownerDocument?.defaultView ?? null;
  const baseWeight = styled ? numericWeight(styled.getComputedStyle(textEl).fontWeight) : 400;
  const baseStyle = styled ? styled.getComputedStyle(textEl).fontStyle : 'normal';
  const lines = [[]];
  const pushLine = () => lines.push([]);
  const pushToken = token => {
    if (!token.text) return;
    lines.at(-1).push(token);
  };

  const walk = (node, state) => {
    if (node.nodeType === Node.TEXT_NODE) {
      const parts = node.data.replace(/\r\n?/g, '\n').split('\n');
      for (let i = 0; i < parts.length; i++) {
        if (i > 0) pushLine();
        if (parts[i]) pushToken({ type: 'text', text: parts[i], bold: state.bold, italic: state.italic });
      }
      return;
    }
    if (node.nodeType !== Node.ELEMENT_NODE) return;
    const tag = node.localName;
    if (tag === 'script' || tag === 'style' || tag === 'svg' || tag === 'button') return;
    if (tag === 'br') {
      pushLine();
      return;
    }
    if (tag === 'img') {
      // Twemoji and inline symbol images become their Unicode character.
      const alt = node.getAttribute('alt') || '';
      const src = node.getAttribute('src') || '';
      if (alt && (src.includes('/emoji/') || /emoji/i.test(node.className) || alt.length <= 8)) {
        pushToken({ type: 'text', text: alt, bold: state.bold, italic: state.italic });
      }
      return;
    }
    if (tag === 'code') {
      const text = node.textContent?.replace(/\r\n?/g, '\n') ?? '';
      if (text) pushToken({ type: 'code', text });
      return;
    }
    if (tag === 'a') {
      const href = safeHref(node.getAttribute('href'), base);
      const label = linkLabel(node);
      if (!label) return;
      if (hasMedia && (MEDIA_SELF_LINK.test(label) || (href && MEDIA_SELF_LINK.test(href)))) return;
      if (href && skipUrls.has(href.replace(/\/+$/, ''))) return;
      const next = {
        bold: state.bold || isBoldElement(node, styled, baseWeight),
        italic: state.italic || isItalicElement(node, styled, baseStyle),
      };
      if (href) pushToken({ type: 'link', text: label, href, bold: next.bold, italic: next.italic });
      else pushToken({ type: 'text', text: label, bold: next.bold, italic: next.italic });
      return;
    }
    const next = {
      bold: state.bold || isBoldElement(node, styled, baseWeight),
      italic: state.italic || isItalicElement(node, styled, baseStyle),
    };
    const isBlockChild = node !== textEl && (tag === 'p' || (tag === 'div' && (!styled || styled.getComputedStyle(node).display !== 'inline')));
    if (isBlockChild && lines.at(-1).length) pushLine();
    for (const child of node.childNodes) walk(child, next);
    if (isBlockChild && lines.at(-1).length) pushLine();
  };

  walk(textEl, { bold: false, italic: false });
  return lines;
}

const lineText = line => line.map(token => token.text).join('');
const isBlankLine = line => lineText(line).trim() === '';

function matchListItem(line) {
  const text = lineText(line);
  const ul = text.match(UNORDERED_ITEM);
  if (ul) {
    return {
      kind: 'ul',
      length: ul[0].length,
      dash: Boolean(ul[3]),
    };
  }
  const ol = text.match(ORDERED_ITEM);
  if (ol) {
    const start = parseInt(ol[2], 10);
    if (start >= 1 && start <= 99) {
      return {
        kind: 'ol',
        length: ol[0].length,
        start,
        dash: false,
      };
    }
  }
  return null;
}

// Removes leading marker characters from a tokenized line without disturbing
// any inline bold, italic or link spans after the marker.
function stripLeadingChars(line, count) {
  let left = count;
  const out = [];
  for (const token of line) {
    if (left <= 0) {
      out.push(token);
      continue;
    }
    if (token.text.length <= left) {
      left -= token.text.length;
      continue;
    }
    out.push({ ...token, text: token.text.slice(left) });
    left = 0;
  }
  return out;
}

function trimLineEdges(line) {
  const out = line.map(token => ({ ...token }));
  while (out.length && out[0].type === 'text') {
    out[0].text = out[0].text.replace(/^\s+/, '');
    if (!out[0].text) out.shift();
    else break;
  }
  while (out.length && out.at(-1).type === 'text') {
    out.at(-1).text = out.at(-1).text.replace(/\s+$/, '');
    if (!out.at(-1).text) out.pop();
    else break;
  }
  return out;
}

// Appends tokenized inline content to parent, merging adjacent bold/italic runs.
function appendTokens(parent, rawTokens) {
  const tokens = trimLineEdges(rawTokens);
  let i = 0;
  while (i < tokens.length) {
    const token = tokens[i];
    if (token.type === 'code') {
      const code = make('code');
      code.textContent = token.text;
      parent.append(code);
      i++;
      continue;
    }
    const bold = Boolean(token.bold);
    const italic = Boolean(token.italic);
    const group = [];
    while (
      i < tokens.length &&
      tokens[i].type !== 'code' &&
      Boolean(tokens[i].bold) === bold &&
      Boolean(tokens[i].italic) === italic
    ) {
      group.push(tokens[i++]);
    }
    let container = parent;
    if (bold) {
      const strong = make('strong');
      container.append(strong);
      container = strong;
    }
    if (italic) {
      const em = make('em');
      container.append(em);
      container = em;
    }
    for (const item of group) {
      if (item.type === 'link') {
        const a = make('a', { href: item.href, target: '_blank', rel: 'noopener noreferrer' });
        a.textContent = item.text;
        container.append(a);
      } else {
        container.append(document.createTextNode(item.text));
      }
    }
  }
}

function nextNonBlank(lines, from) {
  let j = from;
  while (j < lines.length && isBlankLine(lines[j])) j++;
  return j < lines.length ? j : -1;
}

function hasSecondMatchingItem(lines, from, kind) {
  let i = from + 1;
  while (i < lines.length) {
    if (isBlankLine(lines[i])) {
      const next = nextNonBlank(lines, i);
      if (next < 0) return false;
      const m = matchListItem(lines[next]);
      return Boolean(m && m.kind === kind);
    }
    const m = matchListItem(lines[i]);
    if (m) return m.kind === kind;
    i++;
  }
  return false;
}

function promoteBoldParagraph(p) {
  const only = [...p.childNodes].filter(node => node.nodeType !== Node.TEXT_NODE || node.data.trim());
  if (only.length !== 1 || only[0].localName !== 'strong' || only[0].querySelector('a, br')) return p;
  const text = squash(p.textContent);
  if (!text || wordCount(text) > 14 || /[.:!?,;]$/.test(text)) return p;
  const heading = make('h4');
  heading.textContent = text;
  heading.dataset.promoted = '';
  return heading;
}

// Reconstructs paragraphs, tight & loose lists, code fences and bold
// subheadings from raw newline-delimited tweet lines.
export function linesToBlocks(lines, { promoteHeadings = true } = {}) {
  const blocks = [];
  let i = 0;

  while (i < lines.length) {
    if (isBlankLine(lines[i])) {
      i++;
      continue;
    }

    const plain = lineText(lines[i]).trim();

    // Fenced code block.
    const fence = plain.match(/^(`{3,}|~{3,})/);
    if (fence) {
      const marker = fence[1];
      const close = new RegExp(`^${marker[0]}{${marker.length},}$`);
      const codeLines = [];
      let j = i + 1;
      let closed = false;
      while (j < lines.length) {
        if (close.test(lineText(lines[j]).trim())) {
          closed = true;
          j++;
          break;
        }
        codeLines.push(lineText(lines[j]));
        j++;
      }
      if (closed && codeLines.some(line => line.trim())) {
        const pre = make('pre');
        const code = make('code');
        code.textContent = codeLines.join('\n').replace(/^\n+/, '').trimEnd();
        pre.append(code);
        blocks.push(pre);
        i = j;
        continue;
      }
    }

    // Bullet or numbered list (both tight and blank-line-separated loose lists).
    const first = matchListItem(lines[i]);
    const startsList =
      first &&
      (first.kind === 'ul'
        ? !first.dash || hasSecondMatchingItem(lines, i, 'ul')
        : hasSecondMatchingItem(lines, i, 'ol'));

    if (startsList) {
      const list = make(first.kind);
      if (first.kind === 'ol' && first.start !== 1) list.setAttribute('start', String(first.start));

      while (i < lines.length) {
        const match = matchListItem(lines[i]);
        if (!match || match.kind !== first.kind) break;
        const li = make('li');
        appendTokens(li, stripLeadingChars(lines[i], match.length));
        i++;

        // Immediate continuation lines directly beneath this list item.
        while (i < lines.length && !isBlankLine(lines[i])) {
          const nextPlain = lineText(lines[i]).trim();
          if (/^(`{3,}|~{3,})/.test(nextPlain) || matchListItem(lines[i])) break;
          li.append(make('br'));
          appendTokens(li, lines[i]);
          i++;
        }

        if (squash(li.textContent)) list.append(li);

        // If separated by blank lines, keep the same list when another item follows.
        if (i < lines.length && isBlankLine(lines[i])) {
          const next = nextNonBlank(lines, i);
          const peek = next >= 0 ? matchListItem(lines[next]) : null;
          if (peek && peek.kind === first.kind) {
            i = next;
            continue;
          }
          break;
        }
      }

      if (list.children.length) blocks.push(list);
      continue;
    }

    // Regular paragraph: collect consecutive non-blank lines until a blank line, list, or fence.
    const p = make('p');
    let lineCount = 0;
    while (i < lines.length && !isBlankLine(lines[i])) {
      if (lineCount > 0) {
        const nextPlain = lineText(lines[i]).trim();
        if (/^(`{3,}|~{3,})/.test(nextPlain)) break;
        const nextList = matchListItem(lines[i]);
        if (
          nextList &&
          (nextList.kind === 'ul'
            ? !nextList.dash || hasSecondMatchingItem(lines, i, 'ul')
            : hasSecondMatchingItem(lines, i, 'ol'))
        ) {
          break;
        }
        p.append(make('br'));
      }
      appendTokens(p, lines[i]);
      lineCount++;
      i++;
    }
    if (squash(p.textContent)) {
      blocks.push(promoteHeadings && lineCount === 1 ? promoteBoldParagraph(p) : p);
    }
  }

  return blocks;
}

// Extracts attached photos & videos strictly belonging to this tweet (never
// avatars, emojis, or media inside a nested quoted tweet).
function extractMedia(root, base, tweetUrl, quoteRoot = null) {
  const own = el => !(quoteRoot && quoteRoot.contains(el));
  const seen = new Set();
  const photos = [];

  for (const img of root.querySelectorAll('[data-testid="tweetPhoto"] img')) {
    if (!own(img)) continue;
    const rawSrc = img.getAttribute('src') || img.getAttribute('data-src');
    const src = safeImageSrc(rawSrc, base);
    if (!src) continue;
    const key = mediaKey(src);
    if (seen.has(key)) continue;
    seen.add(key);
    const rawAlt = squash(img.getAttribute('alt') || '');
    const meaningfulAlt = rawAlt && !GENERIC_ALT.test(rawAlt) ? rawAlt : '';
    photos.push({
      src: photoVariant(src, 'large'),
      full: photoVariant(src, 'orig'),
      alt: meaningfulAlt,
      width: positiveInt(img.getAttribute('width')),
      height: positiveInt(img.getAttribute('height')),
    });
  }

  const figures = [];
  if (photos.length === 1) {
    const photo = photos[0];
    const figure = make('figure', { class: 'fig' });
    const img = make('img', {
      src: photo.src,
      alt: photo.alt,
      width: photo.width,
      height: photo.height,
      loading: 'lazy',
      decoding: 'async',
    });
    img.dataset.full = photo.full;
    figure.append(img);
    if (photo.alt) {
      const figcaption = make('figcaption');
      figcaption.textContent = photo.alt;
      figure.append(figcaption);
    }
    figures.push(figure);
  } else if (photos.length > 1) {
    const gallery = make('figure', { class: 'fig gallery' });
    for (const photo of photos) {
      const img = make('img', {
        src: photo.src,
        alt: photo.alt,
        width: photo.width,
        height: photo.height,
        loading: 'lazy',
        decoding: 'async',
      });
      img.dataset.full = photo.full;
      gallery.append(img);
    }
    const captions = photos.map(p => p.alt).filter(Boolean);
    if (captions.length === 1) {
      const figcaption = make('figcaption');
      figcaption.textContent = captions[0];
      gallery.append(figcaption);
    }
    figures.push(gallery);
  }

  // Videos & GIFs: show poster + link back to X.
  const videoHost = [...root.querySelectorAll('[data-testid="videoPlayer"], [data-testid="videoComponent"]')].find(own);
  if (videoHost && tweetUrl) {
    const video = videoHost.querySelector('video');
    const poster =
      safeImageSrc(video?.getAttribute('poster'), base) ||
      [...videoHost.querySelectorAll('img')]
        .map(img => safeImageSrc(img.getAttribute('src'), base))
        .find(Boolean) ||
      null;
    const figure = make('figure', { class: 'fig embed' });
    const link = make('a', {
      href: tweetUrl,
      target: '_blank',
      rel: 'noopener noreferrer',
      class: 'embed-link',
    });
    if (poster) {
      link.append(make('img', { src: poster, alt: '', loading: 'lazy', decoding: 'async' }));
    }
    const label = make('span', { class: 'embed-label' });
    label.textContent = 'Watch video on X';
    link.append(label);
    figure.append(link);
    figures.push(figure);
  }

  return { figures, firstImage: photos[0]?.src ?? null };
}

function formatAuthor(author) {
  if (author.name && author.handle) {
    const combined = `${author.name} (${author.handle})`;
    return combined.length <= 40 ? combined : author.name;
  }
  return author.name || author.handle || '';
}

function extractQuoteBlock(quoteRoot, base) {
  if (!quoteRoot) return null;
  const author = readAuthor(quoteRoot);
  const meta = readTweetMeta(quoteRoot, null, base);
  const quoteUrl = meta.url || safeHref(quoteRoot.getAttribute('href'), base);
  const media = extractMedia(quoteRoot, base, quoteUrl, null);
  const textEl = quoteRoot.querySelector('[data-testid="tweetText"]');
  const textBlocks = textEl
    ? linesToBlocks(extractTweetLines(textEl, base, { hasMedia: media.figures.length > 0 }), { promoteHeadings: false })
    : [];
  if (!textBlocks.length && !media.figures.length) return null;

  const quote = make('blockquote');
  const label = formatAuthor(author);
  if (label) {
    const attr = make('p');
    const strong = make('strong');
    if (quoteUrl) {
      const a = make('a', { href: quoteUrl, target: '_blank', rel: 'noopener noreferrer' });
      a.textContent = label;
      strong.append(a);
    } else {
      strong.textContent = label;
    }
    attr.append(strong);
    quote.append(attr);
  }
  quote.append(...textBlocks, ...media.figures);
  return { block: quote, url: quoteUrl, firstImage: media.firstImage };
}

// Builds a crisp instant title from the tweet's opening, and tells Spine
// whether the background AI pass should replace it with a real headline.
export function deriveTweetTitle(blocks, authorName = '') {
  const first = blocks[0];
  if (
    blocks.length >= 2 &&
    first?.nodeName === 'P' &&
    !first.querySelector('br, img, video') &&
    !(first.children.length === 1 && first.children[0].nodeName === 'A')
  ) {
    const text = squash(first.textContent);
    const words = wordCount(text);
    // A standalone short heading line (no closing sentence punctuation) is already a title.
    if (
      text.length >= 10 &&
      text.length <= 85 &&
      words >= 2 &&
      words <= 13 &&
      !/[.!?:,;…]$/.test(text) &&
      !GREETING_ONLY.test(text)
    ) {
      return { title: text, untitled: false, dropFirst: true };
    }
  }

  // Otherwise derive a clean, bounded snippet from the first text block and mark untitled.
  const source =
    blocks.find(b => b.nodeName === 'P' || b.nodeName === 'H4')?.textContent ||
    blocks.find(b => b.nodeName === 'UL' || b.nodeName === 'OL')?.querySelector('li')?.textContent ||
    blocks.find(b => b.nodeName === 'BLOCKQUOTE')?.textContent ||
    '';

  const cleaned = squash(
    source
      .replace(/^\s*(?:🧵\s*)?(?:\d{1,2}\s*\/\s*(?:\d{1,2}\s*)?)?/, '')
      .replace(/https?:\/\/\S+/gi, ''),
  );

  if (!cleaned) {
    return {
      title: authorName ? `Post by ${authorName}` : 'Post on X',
      untitled: false,
      dropFirst: false,
    };
  }

  if (cleaned.length <= 76) {
    return {
      title: cleaned.replace(/[:\s]+$/, ''),
      untitled: true,
      dropFirst: false,
    };
  }

  const windowText = cleaned.slice(0, 78);
  // Prefer a natural boundary (sentence end, colon, dash, or parenthetical) before truncating.
  const boundaries = [
    ...windowText.matchAll(/[.!?](?=\s|$)/g),
    ...windowText.matchAll(/:(?=\s|$)/g),
    ...windowText.matchAll(/\s+[—–-]\s+/g),
    ...windowText.matchAll(/\s+\(/g),
  ]
    .map(match => ({
      index: match.index,
      include: /^[.!?]$/.test(match[0]) ? 1 : 0,
      priority: /^[.!?]$/.test(match[0]) ? 0 : /^:$/.test(match[0]) ? 1 : 2,
    }))
    .filter(item => item.index >= 24 && item.index <= 74)
    .sort((a, b) => a.priority - b.priority || b.index - a.index);

  if (boundaries.length) {
    const pick = boundaries[0];
    const cut = cleaned.slice(0, pick.index + pick.include).trim().replace(/[,;:\s—–-]+$/, '');
    if (cut.length >= 20) {
      return {
        title: pick.include ? cut : `${cut}…`,
        untitled: true,
        dropFirst: false,
      };
    }
  }

  const cut = cleaned.slice(0, 72).replace(/\s+\S*$/, '').trim().replace(/[,;:\s—–-]+$/, '');
  return {
    title: `${cut || cleaned.slice(0, 72).trim()}…`,
    untitled: true,
    dropFirst: false,
  };
}

function proseWordCount(blocks) {
  return blocks.reduce(
    (sum, block) => sum + (/^(P|UL|OL|BLOCKQUOTE|H\d)$/.test(block.nodeName) ? wordCount(block.textContent) : 0),
    0,
  );
}

// Extracts an X post or contiguous self-thread from doc, or returns null if
// this isn't an X status page with tweet markup (or if it's an X Article,
// which extract.js handles separately).
export function extractXTweet(doc, { url, base, force = false } = {}) {
  const status = parseXStatusUrl(url);
  if (!status) return null;
  if (doc.querySelector('[data-testid="twitterArticleRichTextView"]')) return null;

  const thread = collectThreadTweets(doc, status, base);
  if (!thread.length) return null;

  const primary = thread.find(item => item.meta.id === status.id) ?? thread[0];
  const blocks = [];
  let leadImage = null;

  for (const item of thread) {
    const tweetUrl = item.meta.url || status.canonical;
    const media = extractMedia(item.article, base, tweetUrl, item.quoteRoot);
    if (!leadImage && media.firstImage) leadImage = media.firstImage;

    const quote = extractQuoteBlock(item.quoteRoot, base);
    if (!leadImage && quote?.firstImage) leadImage = quote.firstImage;

    const skipUrls = new Set();
    if (quote?.url) skipUrls.add(quote.url.replace(/\/+$/, ''));

    const textEl = [...item.article.querySelectorAll('[data-testid="tweetText"]')].find(
      el => !(item.quoteRoot && item.quoteRoot.contains(el)),
    );
    if (textEl) {
      const lines = extractTweetLines(textEl, base, {
        skipUrls,
        hasMedia: media.figures.length > 0,
      });
      blocks.push(...linesToBlocks(lines));
    }

    blocks.push(...media.figures);
    if (quote) blocks.push(quote.block);
  }

  if (!blocks.length) return null;

  const author = primary.meta.author;
  const derived = deriveTweetTitle(blocks, author.name || author.handle);
  if (derived.dropFirst) blocks.shift();

  const words = proseWordCount(blocks);
  const hasMedia = blocks.some(block => block.querySelector?.('img, video'));
  if (!force && words < 15 && !(hasMedia && words >= 4)) return null;

  const primaryTextEl = [...primary.article.querySelectorAll('[data-testid="tweetText"]')].find(
    el => !(primary.quoteRoot && primary.quoteRoot.contains(el)),
  );
  const lang = (primaryTextEl?.getAttribute('lang') || doc.documentElement.lang || 'en').replace('_', '-');
  const dir = primaryTextEl?.getAttribute('dir') === 'rtl' ? 'rtl' : 'ltr';
  const handle = author.handle.replace(/^@/, '') || status.author;
  const canonical = handle && status.id ? `https://x.com/${handle}/status/${status.id}` : status.canonical;
  const iconHref =
    absolute(doc.querySelector('link[rel~="icon"], link[rel="apple-touch-icon"]')?.getAttribute('href'), base) ||
    'https://abs.twimg.com/favicons/twitter.3.ico';

  const meta = {
    url: canonical,
    host: 'x.com',
    title: derived.title,
    untitled: derived.untitled,
    byline: formatAuthor(author),
    siteName: 'X',
    excerpt: '',
    published: formatDate(primary.meta.datetime, lang),
    lang,
    dir,
    favicon: iconHref,
    image: leadImage,
    preview: false,
  };

  return { meta, blocks, words };
}
