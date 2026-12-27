import { squash } from '../../share/lib/article-text.js';
import { digest, encode, encryptedLibrary } from '../../share/lib/encrypted-library.js';

async function ask(server, token, query = '', method = 'GET', body, knownVersion) {
  const headers = { authorization: 'Bearer ' + token };
  if (knownVersion) headers['If-None-Match'] = knownVersion;
  const response = await fetch(server + '/api/sync' + query, {
    method, headers, signal: AbortSignal.timeout(20000),
    cache: 'no-store', redirect: 'error', credentials: 'omit',
    body: body ? JSON.stringify(body) : undefined,
  });
  if (response.status === 304 && knownVersion) return { version: knownVersion };
  const reply = await response.json().catch(() => null);
  if (response.ok && knownVersion !== undefined) {
    const version = reply?.version ?? response.headers.get('etag');
    if (version) return { version };
  }
  if (response.ok && reply) return reply;
  if (response.status === 404 && reply?.missing && method === 'GET' && (!query || query === '?file=presence')) return null;
  const message = response.status === 401 ? 'Check the pairing code or server key.'
    : response.status === 413 ? 'An article or library is too large to sync.'
    : 'Sync couldn’t reach your library. Spine will try again.';
  throw Object.assign(new Error(message), { status: response.status });
}

export async function createCode(server, shareKey) {
  if (!shareKey) throw new Error('Add the share key under Advanced first.');
  const secret = crypto.getRandomValues(new Uint8Array(32));
  const { signature } = await ask(server, shareKey, '?create=' + await digest(secret), 'POST');
  return 'spine1.' + encode(secret) + '.' + signature;
}

// What a paired device shows the server: its library's id and the server's
// signature, worked out from the pairing code. The code's secret stays here.
export async function pairingToken(code) {
  let token;
  await encryptedLibrary(code, (id, signature) => {
    token = id + '.' + signature;
  });
  return token;
}

export async function connect(server, code) {
  const remote = await encryptedLibrary(code, (id, signature) => {
    const token = id + '.' + signature;
    const query = name => name === 'index' ? '' : '?file=' + name;
    return {
      read: name => ask(server, token, query(name)),
      write: (name, payload) => ask(server, token, query(name), 'PUT', payload),
      remove: name => ask(server, token, query(name), 'DELETE'),
    };
  });
  return {
    ...remote,
    async read(name) {
      const result = await remote.read(name);
      return name === 'presence' && result?.value == null ? null : result;
    },
  };
}

export async function checkVersion(server, code, knownVersion = null) {
  const token = await pairingToken(code);
  const reply = await ask(server, token, '', 'GET', undefined, knownVersion);
  if (!reply) return { changed: knownVersion != null, version: null };
  if (!reply.version) throw new Error('Missing library version.');
  return { changed: !knownVersion || reply.version !== knownVersion, version: reply.version };
}

export async function publishPresence(server, code, payload) {
  const remote = await connect(server, code);
  return remote.write('presence', payload, null);
}

// Text laid out under a folded section's note: the outline shows the note.
const FOLDED = '[aria-hidden="true"], .spine[data-lens="outline"] .sec.foldable:not(.open) .sec-body';

// The sentences with a line in a box, by number, and how much of each is in
// it, from 0 to 1.
export function visibleSentences(article, box) {
  // Closer than this to an edge, no part of a letter shows.
  const edge = 2;
  const meets = (rect, box) =>
    rect.right > box.left + edge && rect.left < box.right - edge && rect.bottom > box.top + edge && rect.top < box.bottom - edge;
  const width = boxes => boxes.reduce((sum, rect) => sum + rect.width, 0);
  const whole = new Map();
  const inside = new Map();
  const add = (map, n, value) => map.set(n, (map.get(n) ?? 0) + value);
  // Not the sentences' own spans alone: a list shown as cards or in other
  // groups is a copy, with the author's hidden. Supercut's folds take no
  // room, so they have no boxes to find.
  for (const span of article.root.querySelectorAll('.s[data-s]')) {
    const lines = [...span.getClientRects()].filter(rect => rect.width > 0.5 && rect.height > 0.5);
    if (!lines.length) continue;
    const n = Number(span.dataset.s);
    add(whole, n, width(lines));
    const boxes = lines.filter(rect => meets(rect, box));
    if (!boxes.length || span.closest(FOLDED)) continue;
    const track = span.closest('.carousel-track')?.getBoundingClientRect();
    if (track && !boxes.some(rect => meets(rect, track))) continue;
    add(inside, n, width(boxes));
  }
  return new Map([...inside].map(([n, part]) => [n, part / whole.get(n)]));
}

// Both readers send the same description of the page. Only the phone needs
// viewport coordinates to take a snapshot. Never send embedded image bytes.
function imagesIn(article, box, includeRect) {
  const images = [];
  let index = 0;
  for (const element of article.body.querySelectorAll('img, figure svg')) {
    if (element.closest('[hidden]') || element.parentElement.closest('svg')) continue;
    const bounds = element.getBoundingClientRect();
    if (!bounds.width || !bounds.height || getComputedStyle(element).visibility !== 'visible') continue;
    // An outline can cover an earlier chart. Its index in the saved
    // article stays the same when the section opens again.
    const imageIndex = index++;
    if (element.closest(FOLDED)) continue;
    const x = Math.max(bounds.left, box.left);
    const y = Math.max(bounds.top, box.top);
    const width = Math.min(bounds.right, box.right) - x;
    const height = Math.min(bounds.bottom, box.bottom) - y;
    if (width <= 0 || height <= 0) continue;
    const svg = element.localName === 'svg';
    const source = svg ? '' : element.currentSrc || element.src;
    const isDataUrl = /^data:/i.test(source);
    if (!svg && !isDataUrl && !/^https?:/i.test(source)) continue;
    const section = article.sections[element.closest('.sec')?.dataset.sec];
    const caption = element.closest('figure')?.querySelector('figcaption');
    images.push({
      index: imageIndex,
      src: svg ? 'svg:' + imageIndex : isDataUrl ? 'inline:' + imageIndex : source,
      isDataUrl,
      alt: element.alt || element.getAttribute('aria-label') || element.querySelector('title')?.textContent || '',
      caption: squash(caption?.textContent ?? ''),
      heading: section?.heading ?? '',
      width: Math.round(element.naturalWidth || bounds.width),
      height: Math.round(element.naturalHeight || bounds.height),
      visibleFraction: Math.min(1, width * height / (bounds.width * bounds.height)),
      ...(includeRect && { rect: { x, y, width, height } }),
      element,
    });
  }
  images.sort((a, b) => b.visibleFraction - a.visibleFraction || a.index - b.index);
  return images.slice(0, 3).map(({ element, ...image }) => {
    const before = article.sentences.findLast(s =>
      s.frags[0]?.compareDocumentPosition(element) & Node.DOCUMENT_POSITION_FOLLOWING);
    return { ...image, nearSentence: before?.n ?? article.sentences[0]?.n ?? null };
  });
}

export function screenDetails(article, lens, box, { includeRect = false, sectionIndex } = {}) {
  const shown = [...visibleSentences(article, box).keys()];
  const prose = [];
  // Walk sections in page order so an open section's prose and the folded
  // notes on either side stay in order. The faded text under a note is hidden.
  const sentences = shown.map(n => article.sentences[n - 1]);
  let at = 0;
  for (const section of article.sections) {
    while (sentences[at]?.sec === section.index) prose.push(sentences[at++].text);
    if (lens === 'outline' && section.el.matches('.foldable:not(.open)') &&
        [...section.note.getClientRects()].some(r => r.right > box.left && r.left < box.right &&
          r.bottom > box.top && r.top < box.bottom)) {
      prose.push(section.note.textContent);
    }
  }
  if (sectionIndex === undefined) {
    const mark = box.top + (box.bottom - box.top) * 0.3;
    sectionIndex = article.sections.findLast(section => section.headingEl &&
      section.el.getBoundingClientRect().top <= mark)?.index ?? null;
  }
  return {
    sectionIndex,
    sectionHeading: article.sections[sectionIndex]?.heading ?? null,
    firstSentence: shown.length ? Math.min(...shown) : null,
    lastSentence: shown.length ? Math.max(...shown) : null,
    visibleText: prose.join(' ').slice(0, 4000),
    visibleImages: imagesIn(article, box, includeRect),
  };
}
