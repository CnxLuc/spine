import { createHash, randomUUID } from 'node:crypto';
import { squash, syncURL, wordCount } from './article-text.js';
import { cleanBlocks, IntakeError, readableText, redact } from './intake-blocks.js';
import { checkIndexVersion, indexForWrite } from './encrypted-library.js';
import { manifestFingerprint, validateBookMap } from './book-schema.js';
import { buildBook, chapterBody } from './book-convert.js';
import { screenTool } from './screen-mcp.js';
import { markdownBlocks } from './intake-markdown.js';

const string = { type: 'string' };
const flag = { type: 'boolean', default: false };
const url = { type: 'string', description: 'Original HTTP(S) source URL, without tracking parameters.' };
const schema = (properties, required = []) => ({ type: 'object', properties, required, additionalProperties: false });
const include_images = { type: 'boolean', default: true };
const sentence = { type: 'integer', minimum: 1 };
const chapter = { oneOf: [string, sentence], description: 'Chapter ID or one-based chapter number.' };
const passage = { url, chapter, sentence_start: sentence, sentence_end: sentence };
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
    description: 'Newest saved articles and books, optionally filtered by title, URL, site or author.',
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
    description: 'Remove the article or book and its highlights on all paired devices. Requires an explicit removal request.',
    inputSchema: schema({ url }, ['url']),
  },
  {
    name: 'spine_add_book',
    description: 'Save a book with ordered chapters. Use either markdown or blocks per chapter. Overwrite preserves reading state unless resetReadingState is true.',
    inputSchema: schema({
      title: string, url, byline: string, subtitle: string, publisher: string, published: string, cover: string,
      lang: string, dir: { type: 'string', enum: ['ltr', 'rtl'] }, description: string,
      bookMode: { type: 'string', enum: ['nonfiction', 'fiction'] },
      sourceFormat: { type: 'string', enum: ['epub', 'pdf', 'markdown', 'web'] },
      chapters: { type: 'array', minItems: 1, items: schema({
        title: string, part: string, matter: { type: 'string', enum: ['front', 'body', 'back'] },
        markdown: string, blocks: { type: 'array', items: string, minItems: 1 },
        footnotes: { type: 'object', additionalProperties: schema({ label: string, text: string }, ['label', 'text']) },
      }, ['title']) },
      bookMap: { type: 'object' }, overwrite: flag, resetReadingState: flag,
    }, ['title', 'chapters']),
  },
  {
    name: 'spine_get_book',
    description: 'Read a book TOC, progress, marks and map summary. Supply chapter ID or one-based chapter number for paginated text.',
    inputSchema: schema({
      url, chapter: { oneOf: [string, { type: 'integer', minimum: 1 }] }, include_map: flag,
      offset: { type: 'integer', minimum: 0 }, max_chars: { type: 'integer', minimum: 1, maximum: 100000 },
    }, ['url']),
  },
  {
    name: 'spine_screen',
    description: 'See what the reader currently has open in Spine: the piece, visible text and images/charts on screen right now, plus full text for short pieces or Spine’s summaries/map for long pieces and books. Fast single call for voice or chat.',
    inputSchema: schema({ include_images, detail: { type: 'string', enum: ['auto', 'full', 'map'], default: 'auto' } }),
  },
  {
    name: 'spine_get_section',
    description: 'Open the full text (and any charts/images) of a specific section, sentence range, or chapter in the open piece or a given URL.',
    inputSchema: schema({ ...passage, include_images, section: {
      oneOf: [{ type: 'integer', minimum: 0 }, string], description: 'Zero-based section index from the map, or heading.',
    } }),
  },
  {
    name: 'spine_highlight',
    description: 'Highlight an exact passage and/or attach a margin note in Spine so it shows up just like one made by hand. Defaults to the currently open piece and chapter.',
    inputSchema: schema({ ...passage, quote: string, note: string, highlight_id: string,
      color: { type: 'string', enum: ['yellow', 'mint', 'blue', 'pink'], default: 'yellow' } }),
  },
  {
    name: 'spine_remove_highlight',
    description: 'Remove a highlight and its note by highlight_id so it disappears across paired devices.',
    inputSchema: schema({ url, highlight_id: string }, ['highlight_id']),
  },
];

const object = value => value !== null && typeof value === 'object' && !Array.isArray(value);
function conforms(value, field) {
  if (field.oneOf) return field.oneOf.some(choice => conforms(value, choice));
  if (field.type === 'array') return Array.isArray(value) && value.length >= field.minItems && value.every(v => conforms(v, field.items));
  if (field.type === 'integer') return Number.isSafeInteger(value) && value >= field.minimum && value <= (field.maximum ?? Infinity);
  if (field.type === 'object') {
    if (!object(value) || field.required?.some(key => !Object.hasOwn(value, key))) return false;
    if (!field.properties && !field.additionalProperties) return true;
    return Object.entries(value).every(([key, v]) => {
      const spec = Object.hasOwn(field.properties ?? {}, key) ? field.properties[key] : field.additionalProperties;
      return spec && conforms(v, spec);
    });
  }
  return typeof value === field.type && (!field.enum || field.enum.includes(value));
}

function validate(name, args) {
  const spec = tools.find(tool => tool.name === name)?.inputSchema;
  if (!spec || !args || typeof args !== 'object' || Array.isArray(args)) throw new IntakeError('Invalid tool or arguments.');
  for (const key of spec.required) if (!Object.hasOwn(args, key)) throw new IntakeError('Missing ' + key + '.');
  for (const [key, value] of Object.entries(args)) {
    if (!Object.hasOwn(spec.properties, key)) throw new IntakeError('Unexpected argument. Check tools/list.');
    const field = spec.properties[key];
    const valid = conforms(value, field);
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
const blobID = id => typeof id === 'string' && /^[a-f0-9]{32}$/.test(id);
async function index(remote) {
  const { value, version } = await remote.read();
  checkIndexVersion(value);
  const items = value.items;
  if (!items || typeof items !== 'object' || Array.isArray(items) ||
      (version === null && Object.keys(items).length) || (version !== null && !version)) {
    throw new IntakeError('Invalid library index. No changes made.');
  }
  for (const [url, item] of Object.entries(items)) {
    const valid = item?.removed
      ? Number.isFinite(item.removed) && item.removed > 0
      : Number.isFinite(item?.added) && (item.kind === 'book' ? blobID(item.manifest) :
        (!item.kind || item.kind === 'article') && blobID(item.body))
        && item.marks && typeof item.marks === 'object' && !Array.isArray(item.marks);
    if (syncURL(url) !== url || !valid) {
      throw new IntakeError('Invalid library entry. No changes made.');
    }
  }
  return { value, version };
}

async function readArticle(remote, url, item) {
  if (!alive(item)) throw missing();
  if (item.kind === 'book') throw new IntakeError('Use spine_get_book for a book.');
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
    const summaries = await Promise.all(batch.map(async ([url, item]) => {
      const progress = item.position?.bookRatio ?? item.position?.ratio ?? 0;
      if (item.kind === 'book') {
        const { meta, chapters } = await readManifest(remote, url, item);
        return { ...summary({ meta, words: meta.words }), kind: 'book', added: item.added, progress,
          chapterCount: chapters.length, hasBookMap: !!item.bookMap?.blob, bookMode: item.bookMode?.value ?? meta.bookMode };
      }
      return { ...summary(await readArticle(remote, url, item)), kind: 'article', progress, added: item.added, preview: item.preview };
    }));
    for (const article of summaries) {
      const { title, byline, url, siteName } = article;
      if ([title, byline, url, siteName].some(s => String(s ?? '').toLowerCase().includes(needle))) items.push(article);
    }
    i += batch.length;
  }
  const page = { total: rows.length, count: items.length, truncated: i < rows.length, items };
  if (format === 'json') return page;
  return ['Spine (total=' + page.total + ', count=' + page.count + ', truncated=' + page.truncated + ')',
    ...items.map(a => [a.title, a.byline, a.siteName, a.words + ' words',
      a.kind === 'book' && a.chapterCount + ' chapters',
      a.kind === 'book' && (a.hasBookMap ? 'Book Map' : 'No Book Map'), a.url].filter(Boolean).map(squash).join(' | '))].join('\n');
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

async function readManifest(remote, url, item) {
  if (!alive(item) || item.kind !== 'book') throw new IntakeError('No saved book at this URL.');
  const { value } = await remote.read(item.manifest);
  if (value?.v !== 1 || value.kind !== 'book' || value.meta?.url !== url || !value.chapters?.length ||
      !Array.isArray(value.chapters) || !value.chapters.every((c, i) => c?.index === i && typeof c.id === 'string' && blobID(c.body))) {
    throw new IntakeError('Invalid saved book manifest.');
  }
  return value;
}

async function readChapter(remote, url, row) {
  const { value } = await remote.read(row.body);
  if (value?.bookUrl !== url || value.chapterId !== row.id || !Array.isArray(value.blocks) ||
      !value.blocks.every(b => typeof b === 'string')) throw new IntakeError('Invalid saved chapter.');
  return value;
}

async function getBook(remote, { url, chapter, include_map, offset = 0, max_chars = 12000 }) {
  const item = (await index(remote)).value.items[url];
  const { meta, chapters } = await readManifest(remote, url, item);
  const map = item.bookMap?.blob ? (await remote.read(item.bookMap.blob)).value : null;
  const result = {
    meta, chapters, added: item.added, bookMode: item.bookMode?.value ?? meta.bookMode,
    position: item.position, progress: item.position?.bookRatio ?? 0, chapterProgress: item.chapterProgress ?? {},
    marks: item.marks, hasBookMap: !!map, bookMap: include_map ? map : map?.synthesis ?? null,
  };
  if (chapter != null) {
    const row = chapters.find(c => c.id === chapter) ?? chapters[Number(chapter) - 1];
    if (!row) throw new IntakeError('Unknown chapter. Use a chapter ID or number from the TOC.');
    const body = await readChapter(remote, url, row);
    const text = redact(readableText(body.blocks));
    const end = offset + max_chars;
    Object.assign(result, { chapter: row, footnotes: body.footnotes, text: text.slice(offset, end),
      offset, total_chars: text.length, next_offset: end < text.length ? end : null });
  }
  return result;
}

async function batches(values, fn) {
  const results = [];
  for (let i = 0; i < values.length; i += 6) {
    const settled = await Promise.allSettled(values.slice(i, i + 6).map(fn));
    const error = settled.find(r => r.status === 'rejected');
    if (error) throw error.reason;
    results.push(...settled.map(r => r.value));
  }
  return results;
}

function references(item) {
  return [item.body, item.manifest, item.notes?.blob, item.bookMap?.blob,
    ...Object.values(item.chapterNotes ?? {}).map(n => n?.blob)].filter(blobID);
}
async function discard(remote, names) {
  await batches([...new Set(names)], name => remote.remove(name).catch(() => {}));
}
async function retire(remote, current, items, oldManifest) {
  if (!current) return;
  const unused = new Set(references(current));
  for (const row of oldManifest?.chapters ?? []) unused.add(row.body);
  for (const item of Object.values(items)) {
    for (const name of references(item)) unused.delete(name);
    if (oldManifest && item.manifest === current.manifest) for (const c of oldManifest.chapters) unused.delete(c.body);
  }
  await discard(remote, unused);
}

function validateMap(map) {
  try { validateBookMap(map); } catch {
    throw new IntakeError('Supply a complete v1 book map with model, createdAt, synthesis and chapter digests.');
  }
}

async function upload(remote, snapshot, map, uploaded) {
  async function put(data) {
    const id = randomUUID().replaceAll('-', '');
    await remote.write(id, data);
    uploaded.push(id);
    return id;
  }
  if (!snapshot.manifest) return { body: await put(snapshot), preview: false };
  const rows = await batches(snapshot.chapters, async chapter => {
    return { ...snapshot.manifest.chapters[chapter.index], body: await put(chapterBody(chapter)) };
  });
  const manifest = await put({ ...snapshot.manifest, chapters: rows });
  const bookMap = map ? { blob: await put(map), v: 1, manifestFingerprint: await manifestFingerprint(snapshot.manifest) } : null;
  return { kind: 'book', manifest, ...(bookMap && { bookMap }) };
}

async function mutate(remote, url, snapshot, args) {
  const uploaded = [];
  let refs, uncertain = false;
  const book = snapshot?.manifest;
  try {
    for (let attempt = 0; attempt < 4; attempt++) {
      const { value, version } = await index(remote);
      const previous = value.items[url];
      const current = alive(previous) ? previous : null;
      const now = Date.now();
      if (!snapshot && !current) throw missing();
      if (snapshot && current && !args.overwrite) throw new IntakeError('Already saved. Pass overwrite: true to replace this item.');
      if (snapshot && current && !!book !== (current.kind === 'book')) throw new IntakeError('A different kind of item uses this URL.');
      const old = current?.kind === 'book' ? await readManifest(remote, url, current) : null;
      if (!snapshot) {
        value.items[url] = { removed: Math.max(now, current.added + 1) };
      } else {
        refs ??= await upload(remote, snapshot, args.bookMap, uploaded);
        const reset = args.resetReadingState && Boolean(book || current);
        const zero = { ratio: 0, at: Math.max(now, (current?.position?.at ?? 0) + 1) };
        if (book) Object.assign(zero, { chapter: book.chapters[0].id, chapterIndex: 0, bookRatio: 0, n: 0, letter: 0 });
        const item = {
          added: current?.added ?? Math.max(now, (previous?.removed ?? 0) + 1), ...refs,
          marks: reset ? {} : current?.marks ?? {}, position: reset ? zero : current?.position ?? null,
        };
        if (book) {
          if (reset || previous?.removed) {
            item.resetAt = Math.max(zero.at, item.added, (current?.resetAt ?? 0) + 1);
            zero.at = item.resetAt;
          } else if (current?.resetAt) item.resetAt = current.resetAt;
          item.chapterProgress = reset ? {} : current?.chapterProgress ?? {};
          item.chapterNotes = {};
          item.bookMode = { value: book.meta.bookMode, at: Math.max(now, (current?.bookMode?.at ?? 0) + 1) };
          if (item.bookMap) item.bookMap.at = Math.max(now, item.resetAt ?? 0, (current?.bookMap?.at ?? 0) + 1);
        }
        value.items[url] = item;
      }
      try {
        // After an ambiguous timeout, any newly written blob might be live.
        uncertain = true;
        await remote.write('index', indexForWrite(value), version);
      } catch (error) {
        if (error.status !== 409) throw error;
        uncertain = false;
        continue;
      }
      await retire(remote, current, value.items, old);
      const syncedAt = new Date().toISOString();
      if (!snapshot) return { status: 'removed', url, syncedAt };
      const status = current ? 'updated' : 'created';
      if (book) return { status, syncedAt, kind: 'book', url, title: book.meta.title, words: book.meta.words,
        chapterCount: book.chapters.length, hasBookMap: !!refs.bookMap };
      const html = snapshot.blocks.join('');
      return {
        ...summary(snapshot), blockCount: snapshot.blocks.length,
        headingCount: html.match(/<h[1-6]\b/g)?.length ?? 0, imageCount: html.match(/<img\b/g)?.length ?? 0,
        status, syncedAt,
      };
    }
    throw new IntakeError('Library changed during four attempts. Try again.');
  } catch (error) {
    if (!uncertain) await discard(remote, uploaded);
    throw error;
  }
}

// A refresh replaces only the map. Abort if another device replaced the text
// during analysis. Progress and annotations may safely change under us.
export async function refreshBookMap(remote, source, analyze) {
  const url = syncURL(source);
  const item = (await index(remote)).value.items[url];
  const manifest = await readManifest(remote, url, item);
  const mode = item.bookMode?.value;
  if (mode) manifest.meta.bookMode = mode;
  const binding = await manifestFingerprint(manifest);
  const chapters = await batches(manifest.chapters, row => readChapter(remote, url, row));
  const map = await analyze({ manifest, chapters });
  validateMap(map);
  const blob = randomUUID().replaceAll('-', '');
  await remote.write(blob, map);
  for (let attempt = 0; attempt < 4; attempt++) {
    const { value, version } = await index(remote);
    const current = value.items[url];
    if (current?.manifest !== item.manifest || current.bookMap?.blob !== item.bookMap?.blob ||
        current.bookMode?.value !== mode) break;
    current.bookMap = { blob, v: 1, manifestFingerprint: binding,
      at: Math.max(Date.now(), current.resetAt ?? 0, (item.bookMap?.at ?? 0) + 1) };
    try { await remote.write('index', indexForWrite(value), version); }
    catch (error) {
      if (error.status === 409) continue;
      throw error;
    }
    await retire(remote, { bookMap: item.bookMap }, value.items);
    return { status: 'updated', url, hasBookMap: true };
  }
  await discard(remote, [blob]);
  throw new IntakeError('The book or library changed. Try mapping again.');
}

export async function callTool(remote, name, args = {}) {
  if (name === 'spine_add') {
    const snapshot = snapshotOf(args);
    return mutate(remote, snapshot.meta.url, snapshot, args);
  }
  validate(name, args);
  if (['spine_screen', 'spine_get_section', 'spine_highlight', 'spine_remove_highlight'].includes(name)) {
    return screenTool(remote, name, args, { index, readArticle, readManifest, readChapter });
  }
  if (name === 'spine_list') return list(remote, args);
  if (name === 'spine_import_file' && remote.importFile) return remote.importFile(args);
  if (name === 'spine_import_url' && remote.importURL) return remote.importURL(args);
  if (name === 'spine_add_book') {
    if (args.resetReadingState && !args.overwrite) throw new IntakeError('Reset requires overwrite: true.');
    if (/spine1\.[\w-]{43}\.[\w-]{43}/i.test(JSON.stringify(args))) throw new IntakeError('Remove pairing credentials before saving.');
    if (args.bookMap) validateMap(args.bookMap);
    const book = buildBook(args, args.chapters, { split: false });
    return mutate(remote, book.manifest.meta.url, book, args);
  }
  const url = syncURL(args.url);
  if (name === 'spine_get_book') return getBook(remote, { ...args, url });
  if (name === 'spine_get') return get(remote, { ...args, url });
  if (name === 'spine_remove') return mutate(remote, url, null, args);
  throw new IntakeError('Unknown tool.');
}
