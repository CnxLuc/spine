// Spine's share server. It keeps shared articles and shows each one at a short
// address, in Spine's reader. Anyone with a link can read it. The owner's key
// can make links, and change or delete any. So can the app on any iPhone or
// iPad (device.js) and a browser paired with a library (sync.js), but they can
// change or delete only their own.
//
//   POST   /api/share         a new link, for the share in the body
//   PUT    /api/share?id=…    the same link, showing a new share
//   DELETE /api/share?id=…    the link, gone
//   GET    /api/share         whether a key works
//   GET    /api/share?id=…    whether a link is still there
//   GET    /<id>              the shared article, as a page
//
// store keeps the shares: get, create (never over another), put and delete.
// counts keeps how many each device and library made today: read and write.
import { randomInt } from 'node:crypto';
import { knownDevice } from './device.js';
import { authorized } from './key.js';
import { missing, page } from './page.js';
import { pairedLibrary } from './sync.js';

// Ids leave out characters that look alike, so a link copied by hand still works.
const ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789';
const ID = /^[A-Za-z0-9]{8}$/;
const LARGEST = 4 * 1024 * 1024;
const LONGEST_NAME = 40;
// Links one device or library may make or update in a day, so that one gone
// wrong, or in the wrong hands, can't fill the store.
const DAILY = 100;
const CORS = {
  'access-control-allow-origin': '*',
  'access-control-allow-methods': 'GET, POST, PUT, DELETE, OPTIONS',
  'access-control-allow-headers': 'authorization, content-type',
  'access-control-max-age': '86400',
};
// A page runs Spine's reader and nothing else: no script but its own, no
// requests but for its font, and article images from anywhere.
const PAGE_HEADERS = {
  'content-type': 'text/html; charset=utf-8',
  'content-security-policy': [
    "default-src 'none'",
    "script-src 'self'",
    "style-src 'self' 'unsafe-inline'",
    'img-src https: http: data:',
    'media-src https: http:',
    "font-src 'self' data:",
    "connect-src 'self'",
    "base-uri 'none'",
    "form-action 'none'",
    "frame-ancestors 'none'",
  ].join('; '),
  'x-robots-tag': 'noindex, nofollow, noarchive',
  'referrer-policy': 'no-referrer',
  'x-content-type-options': 'nosniff',
};

const json = (body, status = 200) => Response.json(body, { status, headers: { ...CORS, 'cache-control': 'no-store' } });
const newId = () => Array.from({ length: 8 }, () => ALPHABET[randomInt(ALPHABET.length)]).join('');

// What a share must hold for a page to show it. The page checks every block
// again as it builds the article.
function valid(share) {
  const article = share?.article;
  return (
    share?.v === 1 &&
    typeof share.fingerprint === 'string' &&
    typeof article?.meta?.title === 'string' &&
    typeof article.meta.url === 'string' &&
    Array.isArray(article.blocks) &&
    article.blocks.length > 0 &&
    article.blocks.every(block => typeof block === 'string')
  );
}

// The name of whoever shared it, if they gave one: one short line, without the
// characters that turn the text around it back to front.
function nameOf(share) {
  const name = typeof share.from === 'string' ? share.from.replace(/[\s\p{Cc}\u202a-\u202e\u2066-\u2069]+/gu, ' ').trim() : '';
  return [...name].slice(0, LONGEST_NAME).join('').trim() || undefined;
}

async function read(request) {
  if (Number(request.headers.get('content-length') ?? 0) > LARGEST) return { tooBig: true };
  const text = await request.text();
  if (text.length > LARGEST) return { tooBig: true };
  try {
    return { share: JSON.parse(text) };
  } catch {
    return {};
  }
}

// Counts one more for today, unless it's one too many. The store refuses a write
// over a count it hasn't shown, so requests sent together all count.
async function counted(maker, counts) {
  const path = `made/${maker}`;
  const day = new Date().toISOString().slice(0, 10);
  for (let tries = 0; tries < 5; tries++) {
    const saved = await counts.read(path);
    const last = saved ? JSON.parse(saved.data) : {};
    const count = last.day === day ? last.count + 1 : 1;
    if (count > DAILY) return false;
    if (await counts.write(path, JSON.stringify({ day, count }), saved?.version ?? null)) return true;
  }
  return false;
}

async function showPage(id, store, origin) {
  const share = ID.test(id) ? await store.get(id) : null;
  // Shares change and go, so pages are kept for a minute at most.
  const cache = 'public, max-age=0, s-maxage=60, stale-while-revalidate=60';
  if (!share) return new Response(missing(), { status: 404, headers: { ...PAGE_HEADERS, 'cache-control': cache } });
  return new Response(page(share, { url: `${origin}/${id}` }), { headers: { ...PAGE_HEADERS, 'cache-control': cache } });
}

export async function handle(request, { store, counts, key, origin = null }) {
  const url = new URL(request.url);
  const base = origin ?? url.origin;
  const pageId = url.searchParams.get('page') ?? url.pathname.match(/^\/([A-Za-z0-9]{8})$/)?.[1] ?? null;
  if (pageId !== null) return showPage(pageId, store, base);
  if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
  const owner = authorized(request, key);
  const maker = owner ? undefined : (pairedLibrary(request, key) ?? knownDevice(request, key));
  if (!owner && !maker) return json({ error: 'The share server didn’t accept that key.' }, 401);

  const id = url.searchParams.get('id');
  if (id === null && ['PUT', 'DELETE'].includes(request.method)) return json({ error: 'Say which link.' }, 400);
  const before = id !== null && ID.test(id) ? await store.get(id) : null;
  if (id !== null && !before) return json({ error: 'There’s no link with that id.' }, 404);
  // Said apart from a link that's gone, or whoever asks would think it deleted.
  if (before && !owner && before.owner !== maker) {
    return json({ error: 'This link was made somewhere else, so it can only be changed or deleted there.' }, 403);
  }
  switch (request.method) {
    case 'GET':
      return json({ ok: true });
    case 'POST':
    case 'PUT': {
      const { share, tooBig } = await read(request);
      if (tooBig) return json({ error: 'This article is too big to share.' }, 413);
      if (!valid(share)) return json({ error: 'That isn’t a share Spine can show.' }, 400);
      if (maker && !(await counted(maker, counts))) {
        return json({ error: `You’ve shared ${DAILY} times today, which is the most for one day. Try again tomorrow.` }, 429);
      }
      const now = Date.now();
      const from = nameOf(share);
      if (request.method === 'POST') {
        const fresh = newId();
        await store.create(fresh, { ...share, from, id: fresh, owner: maker, created: now, updated: now });
        return json({ id: fresh, url: `${base}/${fresh}` }, 201);
      }
      await store.put(id, { ...share, from, id, owner: before.owner, created: before.created ?? now, updated: now });
      return json({ id, url: `${base}/${id}` });
    }
    case 'DELETE':
      await store.delete(id);
      return json({ ok: true });
    default:
      return json({ error: 'The share server doesn’t do that.' }, 405);
  }
}
