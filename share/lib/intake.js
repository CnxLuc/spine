import { createHash, randomUUID } from 'node:crypto';
import { squash, syncURL, wordCount } from './article-text.js';
import { cleanBlocks, IntakeError, readableText, redact } from './intake-blocks.js';
import { markdownBlocks } from './intake-markdown.js';

const string = { type: 'string' };
const flag = { type: 'boolean', default: false };
const url = { type: 'string', description: 'Original HTTP(S) source URL, without tracking parameters.' };
const schema = (properties, required = []) => ({ type: 'object', properties, required, additionalProperties: false });
export const tools = [
  {
    name: 'spine_add',
    description: 'Save a complete article. Supply markdown or clean HTML blocks. Reuse the returned URL for revisions. Overwrite preserves highlights and progress unless resetReadingState is true.',
    inputSchema: schema({
      title: string, url, byline: string, siteName: string, published: string, favicon: string,
      markdown: string, blocks: { type: 'array', items: string, minItems: 1 },
      overwrite: flag, resetReadingState: flag,
    }, ['title']),
  },
  {
    name: 'spine_list',
    description: 'Newest saved articles, optionally filtered by title, URL, site or author.',
    inputSchema: schema({
      query: string, limit: { type: 'integer', minimum: 1, maximum: 100, default: 20 },
      format: { type: 'string', enum: ['compact', 'json'], default: 'compact' },
    }),
  },
  {
    name: 'spine_get',
    description: 'Get metadata, marks, position and readable text. Continue at next_offset until null.',
    inputSchema: schema({
      url, offset: { type: 'integer', minimum: 0, default: 0 },
      max_chars: { type: 'integer', minimum: 1, maximum: 100000, default: 12000 },
    }, ['url']),
  },
  {
    name: 'spine_remove',
    description: 'Remove the article and its highlights on all paired devices. Requires an explicit removal request.',
    inputSchema: schema({ url }, ['url']),
  },
];

function validate(name, args) {
  const spec = tools.find(tool => tool.name === name)?.inputSchema;
  if (!spec || !args || typeof args !== 'object' || Array.isArray(args)) throw new IntakeError('Invalid tool or arguments.');
  for (const key of spec.required) if (!Object.hasOwn(args, key)) throw new IntakeError('Missing ' + key + '.');
  for (const [key, value] of Object.entries(args)) {
    if (!Object.hasOwn(spec.properties, key)) throw new IntakeError('Unexpected argument. Check tools/list.');
    const field = spec.properties[key];
    const valid = field.type === 'array' ? Array.isArray(value) && value.length && value.every(v => typeof v === 'string')
      : field.type === 'integer' ? Number.isSafeInteger(value) && value >= field.minimum && value <= (field.maximum ?? Infinity)
      : typeof value === field.type && (!field.enum || field.enum.includes(value));
    if (!valid) throw new IntakeError('Invalid ' + key + '. Check tools/list.');
  }
  if (args.url !== undefined && !syncURL(args.url)) throw new IntakeError('Supply an HTTP(S) URL without credentials.');
}

function generatedURL(title, byline) {
  const slug = title.toLowerCase().replace(/[^a-z0-9]+/g, '-').slice(0, 64).replace(/^-|-$/g, '') || 'article';
  const id = createHash('sha256').update(JSON.stringify([title, byline])).digest('hex').slice(0, 16);
  return 'https://read-with-spine.vercel.app/intake/' + slug + '-' + id;
}

export function snapshotOf(args) {
  validate('spine_add', args);
  const title = squash(args.title);
  const byline = squash(args.byline).replace(/^by\s+/i, '');
  if (!title) throw new IntakeError('Supply a title.');
  if ((args.markdown === undefined) === (args.blocks === undefined)) throw new IntakeError('Supply either markdown or blocks.');
  if (args.resetReadingState && !args.overwrite) throw new IntakeError('Reset requires overwrite: true.');
  if (/spine1\.[\w-]{43}\.[\w-]{43}/i.test(JSON.stringify(args))) throw new IntakeError('Remove pairing credentials before saving.');
  const url = syncURL(args.url) || generatedURL(title, byline);
  const page = new URL(url);
  const host = page.hostname.replace(/^www\./, '');
  const input = args.blocks ?? markdownBlocks(args.markdown);
  const parts = input.flatMap(block => cleanBlocks(block, title)).filter(p => p.html !== '<p></p>');
  if (!parts.some(p => p.text.trim() || /<(img|video) [^>]*\bsrc=/.test(p.html))) throw new IntakeError('Supply readable article content.');
  const words = parts.reduce((sum, p) => sum + (/^(p|ul|ol|blockquote)$/.test(p.tag) ? wordCount(p.text) : 0), 0);
  const blocks = parts.map(p => p.html);
  const image = blocks.join('').match(/<img [^>]*?\bsrc="(https?:\/\/[^"]+)"/i)?.[1]?.replaceAll('&amp;', '&') ?? null;
  const published = squash(args.published);
  const date = new Date(published);
  const meta = {
    url, host, title, byline, siteName: squash(args.siteName) || (args.url ? host : 'Spine'),
    published: Number.isNaN(date.getTime()) ? published : date.toLocaleDateString('en', { dateStyle: 'long', timeZone: 'UTC' }),
    lang: 'en', dir: 'ltr', excerpt: '', summary: '', preview: false, image,
    favicon: syncURL(args.favicon) || page.origin + '/favicon.ico',
  };
  return { meta, blocks, words };
}

const summary = ({ meta: { url, title, byline, siteName }, words }) => ({ url, title, byline, siteName, words });
const alive = item => item && !item.removed;
const missing = () => new IntakeError('No saved article at this URL.');
async function index(remote) {
  const { value, version } = await remote.read();
  const items = value?.items;
  if (value?.v !== 1 || !items || typeof items !== 'object' || Array.isArray(items) ||
      (version === null && Object.keys(items).length) || (version !== null && !version)) {
    throw new IntakeError('Invalid library index. No changes made.');
  }
  for (const [url, item] of Object.entries(items)) {
    const valid = item?.removed
      ? Number.isFinite(item.removed) && item.removed > 0
      : Number.isFinite(item?.added) && typeof item.body === 'string' && /^[a-f0-9]{32}$/.test(item.body)
        && item.marks && typeof item.marks === 'object' && !Array.isArray(item.marks);
    if (syncURL(url) !== url || !valid) {
      throw new IntakeError('Invalid library entry. No changes made.');
    }
  }
  return { value, version };
}

async function readArticle(remote, url, item) {
  if (!alive(item)) throw missing();
  const { value } = await remote.read(item.body);
  if (value?.meta?.url !== url || !Array.isArray(value.blocks) || !value.blocks.every(b => typeof b === 'string')) {
    throw new IntakeError('Invalid saved article.');
  }
  return value;
}

async function list(remote, { query = '', limit = 20, format = 'compact' }) {
  const { value } = await index(remote);
  const rows = Object.entries(value.items).filter(([, item]) => alive(item)).sort((a, b) => b[1].added - a[1].added);
  const needle = query.trim().toLowerCase();
  const items = [];
  let i = 0;
  // Only the bodies contain titles. Stop fetching once the page is full.
  while (i < rows.length && items.length < limit) {
    const batch = rows.slice(i, i + Math.min(6, limit - items.length));
    const summaries = await Promise.all(batch.map(async ([url, item]) => ({
      ...summary(await readArticle(remote, url, item)), added: item.added, preview: item.preview,
    })));
    for (const article of summaries) {
      const { title, byline, url, siteName } = article;
      if ([title, byline, url, siteName].some(s => String(s ?? '').toLowerCase().includes(needle))) items.push(article);
    }
    i += batch.length;
  }
  const page = { total: rows.length, count: items.length, truncated: i < rows.length, items };
  if (format === 'json') return page;
  return ['Spine (total=' + page.total + ', count=' + page.count + ', truncated=' + page.truncated + ')',
    ...items.map(a => [a.title, a.byline, a.siteName, a.words + ' words', a.url].filter(Boolean).map(squash).join(' | '))].join('\n');
}

async function get(remote, { url, offset = 0, max_chars = 12000 }) {
  const { value } = await index(remote);
  const item = value.items[url];
  const snapshot = await readArticle(remote, url, item);
  const text = redact(readableText(snapshot.blocks));
  const end = offset + max_chars;
  return {
    meta: snapshot.meta, words: snapshot.words, blockCount: snapshot.blocks.length, added: item.added,
    marks: item.marks, position: item.position, offset, total_chars: text.length, next_offset: end < text.length ? end : null,
    text: text.slice(offset, end),
  };
}

async function mutate(remote, url, snapshot, args) {
  let body;
  for (let attempt = 0; attempt < 4; attempt++) {
    const { value, version } = await index(remote);
    const previous = value.items[url];
    const current = alive(previous) ? previous : null;
    const now = Date.now();
    if (!snapshot) {
      if (!current) throw missing();
      value.items[url] = { removed: Math.max(now, current.added + 1) };
    } else {
      if (current && !args.overwrite) {
        // Lost a simultaneous create. Only discard our own unpublished
        // upload after a definite 409, never after an ambiguous timeout.
        if (body && body !== current.body) await remote.remove(body).catch(() => {});
        throw new IntakeError('Already saved. Pass overwrite: true to replace this article.');
      }
      if (!body) {
        body = randomUUID().replaceAll('-', '');
        await remote.write(body, snapshot);
      }
      // Null means no known position. A dated zero defeats stale positions
      // even on older clients that never learned about explicit resets.
      const reset = current && args.resetReadingState;
      value.items[url] = {
        added: current?.added ?? Math.max(now, (previous?.removed ?? 0) + 1),
        body, preview: false, marks: reset ? {} : current?.marks ?? {},
        position: reset ? { ratio: 0, at: Math.max(now, (current.position?.at ?? 0) + 1) } : current?.position ?? null,
      };
    }
    try {
      await remote.write('index', value, version);
    } catch (error) {
      if (error.status === 409) continue;
      throw error;
    }
    if (current && !Object.values(value.items).some(item => item.body === current.body)) {
      await remote.remove(current.body).catch(() => {});
    }
    const syncedAt = new Date().toISOString();
    if (!snapshot) return { status: 'removed', url, syncedAt };
    const html = snapshot.blocks.join('');
    return {
      ...summary(snapshot), blockCount: snapshot.blocks.length,
      headingCount: html.match(/<h[1-6]\b/g)?.length ?? 0, imageCount: html.match(/<img\b/g)?.length ?? 0,
      status: current ? 'updated' : 'created', syncedAt,
    };
  }
  if (body) await remote.remove(body).catch(() => {});
  throw new IntakeError('Library changed during four attempts. Try again.');
}

export async function callTool(remote, name, args = {}) {
  if (name === 'spine_add') {
    const snapshot = snapshotOf(args);
    return mutate(remote, snapshot.meta.url, snapshot, args);
  }
  validate(name, args);
  if (name === 'spine_list') return list(remote, args);
  const url = syncURL(args.url);
  if (name === 'spine_get') return get(remote, { ...args, url });
  if (name === 'spine_remove') return mutate(remote, url, null, args);
  throw new IntakeError('Unknown tool.');
}
