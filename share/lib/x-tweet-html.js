// Turns an FxTwitter API tweet response into minimal X-compatible HTML so
// Spine's tweet extractor (src/content/tweet.js) formats direct X links on the
// web app and iOS identically to live pages from Chrome or Safari.

const X_HOST = /(^|\.)(x|twitter)\.com$/i;
const STATUS_PATH = /^\/([^/]+)\/status(?:es)?\/(\d+)/i;

const escapeHtml = text =>
  String(text ?? '')
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');

const safeWebUrl = raw => {
  if (!raw) return null;
  try {
    const parsed = new URL(String(raw).trim());
    return /^https?:$/i.test(parsed.protocol) ? parsed.href : null;
  } catch {
    return null;
  }
};

export function parseXStatus(url) {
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
    author,
    id,
    canonical: author.toLowerCase() === 'i' ? `https://x.com/i/status/${id}` : `https://x.com/${author}/status/${id}`,
  };
}

function renderStyledSlice(chars, start, end, boldRanges, italicRanges) {
  if (end <= start) return '';
  const cuts = new Set([start, end]);
  for (const [a, b] of [...boldRanges, ...italicRanges]) {
    if (a > start && a < end) cuts.add(a);
    if (b > start && b < end) cuts.add(b);
  }
  const points = [...cuts].sort((a, b) => a - b);
  let out = '';
  for (let i = 0; i < points.length - 1; i++) {
    const a = points[i];
    const b = points[i + 1];
    const chunk = escapeHtml(chars.slice(a, b).join(''));
    if (!chunk) continue;
    const isBold = boldRanges.some(([s, e]) => s <= a && b <= e);
    const isItalic = italicRanges.some(([s, e]) => s <= a && b <= e);
    let wrapped = chunk;
    if (isItalic) wrapped = `<em>${wrapped}</em>`;
    if (isBold) wrapped = `<strong>${wrapped}</strong>`;
    out += wrapped;
  }
  return out;
}

function renderRichText(tweet) {
  const raw = tweet?.raw_text;
  const text = typeof raw?.text === 'string' ? raw.text : typeof tweet?.text === 'string' ? tweet.text : '';
  if (!text) return '';
  const chars = Array.from(text);
  const range = Array.isArray(raw?.display_text_range) ? raw.display_text_range : null;
  const maxEnd = range && Number.isInteger(range[1]) && range[1] > 0 ? Math.min(range[1], chars.length) : chars.length;
  const facets = Array.isArray(raw?.facets) ? raw.facets : [];

  const boldRanges = [];
  const italicRanges = [];
  const entities = [];

  for (const facet of facets) {
    if (!facet || !Array.isArray(facet.indices) || facet.indices.length < 2) continue;
    const [start, end] = facet.indices;
    if (!Number.isInteger(start) || !Number.isInteger(end) || start < 0 || end <= start || start >= maxEnd) continue;
    const clampedEnd = Math.min(end, maxEnd);
    const type = String(facet.type ?? '').toLowerCase();
    if (type === 'bold') {
      boldRanges.push([start, clampedEnd]);
    } else if (type === 'italic') {
      italicRanges.push([start, clampedEnd]);
    } else if (type === 'media') {
      entities.push({ start, end: clampedEnd, drop: true });
    } else if (type === 'url') {
      const href = safeWebUrl(facet.replacement || facet.original);
      const label = String(facet.display || facet.replacement || chars.slice(start, clampedEnd).join('')).trim();
      if (href && label) entities.push({ start, end: clampedEnd, href, label });
    } else if (type === 'mention') {
      const handle = chars.slice(start, clampedEnd).join('').replace(/^@/, '');
      if (handle) entities.push({ start, end: clampedEnd, href: `https://x.com/${encodeURIComponent(handle)}`, label: `@${handle}` });
    } else if (type === 'hashtag') {
      const tag = chars.slice(start, clampedEnd).join('').replace(/^#/, '');
      if (tag) entities.push({ start, end: clampedEnd, href: `https://x.com/hashtag/${encodeURIComponent(tag)}`, label: `#${tag}` });
    }
  }

  entities.sort((a, b) => a.start - b.start || b.end - a.end);
  const nonOverlapping = [];
  let cursor = 0;
  for (const entity of entities) {
    if (entity.start < cursor) continue;
    nonOverlapping.push(entity);
    cursor = entity.end;
  }

  let html = '';
  let pos = 0;
  for (const entity of nonOverlapping) {
    if (entity.start > pos) {
      html += renderStyledSlice(chars, pos, entity.start, boldRanges, italicRanges);
    }
    if (!entity.drop) {
      const isBold = boldRanges.some(([s, e]) => s <= entity.start && entity.end <= e);
      const isItalic = italicRanges.some(([s, e]) => s <= entity.start && entity.end <= e);
      let label = escapeHtml(entity.label);
      if (isItalic) label = `<em>${label}</em>`;
      if (isBold) label = `<strong>${label}</strong>`;
      html += `<a href="${escapeHtml(entity.href)}">${label}</a>`;
    }
    pos = entity.end;
  }
  if (pos < maxEnd) {
    html += renderStyledSlice(chars, pos, maxEnd, boldRanges, italicRanges);
  }
  return html;
}

function isoDate(tweet) {
  if (Number.isFinite(tweet?.created_timestamp) && tweet.created_timestamp > 0) {
    return new Date(tweet.created_timestamp * 1000).toISOString();
  }
  if (tweet?.created_at) {
    const date = new Date(tweet.created_at);
    if (!Number.isNaN(date.getTime())) return date.toISOString();
  }
  return '';
}

function renderMedia(tweet) {
  const parts = [];
  const photos = Array.isArray(tweet?.media?.photos) ? tweet.media.photos : [];
  for (const photo of photos) {
    const src = safeWebUrl(photo?.url);
    if (!src) continue;
    const alt = escapeHtml(photo.altText ?? photo.alt_text ?? '');
    const width = Number.isInteger(photo.width) && photo.width > 0 ? ` width="${photo.width}"` : '';
    const height = Number.isInteger(photo.height) && photo.height > 0 ? ` height="${photo.height}"` : '';
    parts.push(`<div data-testid="tweetPhoto"><img src="${escapeHtml(src)}" alt="${alt}"${width}${height}></div>`);
  }
  const videos = Array.isArray(tweet?.media?.videos) ? tweet.media.videos : [];
  for (const video of videos) {
    const poster = safeWebUrl(video?.thumbnail_url || video?.poster);
    if (poster) {
      parts.push(`<div data-testid="videoPlayer"><video poster="${escapeHtml(poster)}"></video></div>`);
    }
  }
  return parts.join('\n');
}

function renderTweetBody(tweet, { isQuote = false } = {}) {
  const authorName = String(tweet?.author?.name ?? '').trim();
  const screenName = String(tweet?.author?.screen_name ?? '').trim();
  const handle = screenName ? `@${screenName}` : '';
  const id = String(tweet?.id ?? '').trim();
  const profileUrl = screenName ? `https://x.com/${encodeURIComponent(screenName)}` : 'https://x.com';
  const statusUrl = screenName && id ? `https://x.com/${encodeURIComponent(screenName)}/status/${id}` : safeWebUrl(tweet?.url) || '';
  const datetime = isoDate(tweet);
  const lang = escapeHtml(String(tweet?.lang || 'en').replace('_', '-'));
  const richText = renderRichText(tweet);
  const mediaHtml = renderMedia(tweet);

  let quoteHtml = '';
  const quote = !isQuote ? tweet?.quote : null;
  if (quote && quote.type !== 'tombstone' && (quote.text || quote.raw_text?.text || quote.media?.photos?.length)) {
    quoteHtml = `<div data-testid="quoteTweet">${renderTweetBody(quote, { isQuote: true })}</div>`;
  }

  return [
    `<div data-testid="User-Name">`,
    authorName ? `<a href="${escapeHtml(profileUrl)}"><span>${escapeHtml(authorName)}</span></a>` : '',
    handle ? `<a href="${escapeHtml(profileUrl)}"><span>${escapeHtml(handle)}</span></a>` : '',
    `</div>`,
    statusUrl && datetime
      ? `<a href="${escapeHtml(statusUrl)}"><time datetime="${escapeHtml(datetime)}"></time></a>`
      : statusUrl
        ? `<a href="${escapeHtml(statusUrl)}"></a>`
        : '',
    richText ? `<div data-testid="tweetText" lang="${lang}"><span>${richText}</span></div>` : '',
    mediaHtml,
    quoteHtml,
  ]
    .filter(Boolean)
    .join('\n');
}

function renderArticleBlocks(blocks) {
  const out = [];
  let listTag = null;
  const closeList = () => {
    if (listTag) {
      out.push(`</${listTag}>`);
      listTag = null;
    }
  };
  for (const block of blocks) {
    const text = escapeHtml(block?.text ?? '');
    const type = String(block?.type ?? 'unstyled');
    if (type === 'unordered-list-item' || type === 'ordered-list-item') {
      const wanted = type === 'ordered-list-item' ? 'ol' : 'ul';
      if (listTag !== wanted) {
        closeList();
        listTag = wanted;
        out.push(`<${listTag}>`);
      }
      if (text.trim()) out.push(`<li>${text}</li>`);
      continue;
    }
    closeList();
    if (!text.trim()) continue;
    if (type === 'header-one' || type === 'header-two') out.push(`<h2>${text}</h2>`);
    else if (type === 'header-three') out.push(`<h3>${text}</h3>`);
    else if (type === 'blockquote') out.push(`<blockquote><p>${text}</p></blockquote>`);
    else if (type === 'code-block') out.push(`<pre><code>${text}</code></pre>`);
    else out.push(`<p>${text}</p>`);
  }
  closeList();
  return out.join('\n');
}

// Converts an FxTwitter JSON payload into HTML ready for extractArticle().
// Returns { url, html } or null when the payload cannot be rendered completely.
export function fxTweetToHtml(payload, fallbackUrl) {
  const tweet = payload?.tweet;
  if (!tweet || typeof tweet !== 'object') return null;
  const screenName = String(tweet.author?.screen_name ?? '').trim();
  const id = String(tweet.id ?? '').trim();
  const canonical = screenName && id ? `https://x.com/${screenName}/status/${id}` : safeWebUrl(tweet.url) || fallbackUrl;
  const lang = escapeHtml(String(tweet.lang || 'en').replace('_', '-'));
  const authorName = String(tweet.author?.name ?? screenName ?? 'X').trim();

  if (tweet.article) {
    const blocks = tweet.article.content?.blocks;
    if (!Array.isArray(blocks) || !blocks.length) return null;
    const title = String(tweet.article.title ?? '').trim();
    const cover = safeWebUrl(tweet.article.cover_media?.media_info?.original_img_url || tweet.article.cover_media?.url);
    const datetime = isoDate(tweet);
    const body = renderArticleBlocks(blocks);
    if (!body.trim()) return null;
    const html = `<!doctype html>
<html lang="${lang}">
<head>
<meta charset="utf-8">
<link rel="canonical" href="${escapeHtml(canonical)}">
<meta property="og:site_name" content="X">
<title>${escapeHtml(title || `${authorName} on X`)}</title>
</head>
<body>
<main><article data-testid="tweet">
<div data-testid="User-Name"><a href="https://x.com/${escapeHtml(screenName)}">${escapeHtml(authorName)}</a></div>
${datetime ? `<time datetime="${escapeHtml(datetime)}"></time>` : ''}
<article data-testid="twitterArticleReadView">
${cover ? `<div data-testid="tweetPhoto"><img src="${escapeHtml(cover)}" alt=""></div>` : ''}
${title ? `<div data-testid="twitter-article-title">${escapeHtml(title)}</div>` : ''}
<div data-testid="twitterArticleRichTextView">${body}</div>
</article>
</article></main>
</body>
</html>`;
    return { url: canonical, html };
  }

  const content = renderTweetBody(tweet);
  if (!tweet.text && !tweet.raw_text?.text && !tweet.media?.photos?.length) return null;

  const html = `<!doctype html>
<html lang="${lang}">
<head>
<meta charset="utf-8">
<link rel="canonical" href="${escapeHtml(canonical)}">
<meta property="og:site_name" content="X">
<title>${escapeHtml(`${authorName} on X`)}</title>
</head>
<body>
<main><div aria-label="Timeline: Conversation">
<article data-testid="tweet">
${content}
</article>
</div></main>
</body>
</html>`;
  return { url: canonical, html };
}
