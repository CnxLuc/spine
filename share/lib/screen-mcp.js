import { randomBytes } from 'node:crypto';
import { lookup } from 'node:dns';
import http from 'node:http';
import https from 'node:https';
import { squash, syncURL } from './article-text.js';
import { isValidBlobID } from './book-schema.js';
import { indexForWrite } from './encrypted-library.js';
import { inside } from './fetch.js';
import { IntakeError, redact } from './intake-blocks.js';
import { anchorPassage, parseArticleModel } from './reading-model.js';

const imageType = /^image\/(?:png|jpe?g|webp|gif)$/i;
const maxBytes = 2 * 1024 * 1024;

function inlineImage(value, limit) {
  const { data, mimeType } = value ?? {};
  if (typeof data !== 'string' || !imageType.test(mimeType) || data.length > limit ||
      data.length % 4 === 1 || (data.endsWith('=') && data.length % 4 !== 0) || !/^[a-z\d+/]+={0,2}$/i.test(data)) return null;
  return { data, mimeType: mimeType.toLowerCase().replace('image/jpg', 'image/jpeg') };
}

// Check DNS at connect time, including each redirect. A second lookup after
// validation could return an entirely different, private address.
function publicLookup(host, options, done) {
  lookup(host, { ...options, all: true }, (error, addresses) => {
    if (error) return done(error);
    if (!addresses.length || addresses.some(a => inside(a.address))) return done(new Error('Private address.'));
    if (options.all) return done(null, addresses);
    done(null, addresses[0].address, addresses[0].family);
  });
}

async function publicImage(source, signal) {
  try {
    let url = new URL(source);
    for (let hop = 0; hop <= 3; hop++) {
      if (!syncURL(url) || inside(url.hostname)) return null;
      const client = url.protocol === 'https:' ? https : http;
      const response = await new Promise((resolve, reject) => {
        client.get(url, { signal, agent: false, lookup: publicLookup, headers: { accept: 'image/*' } }, resolve)
          .on('error', reject);
      });
      const { statusCode, headers } = response;
      if ([301, 302, 303, 307, 308].includes(statusCode) && headers.location) {
        response.destroy();
        url = new URL(headers.location, url);
        continue;
      }
      const mimeType = headers['content-type']?.split(';')[0].trim().toLowerCase();
      if (statusCode !== 200 || !imageType.test(mimeType) || Number(headers['content-length']) > maxBytes) {
        response.destroy();
        return null;
      }
      const chunks = [];
      let bytes = 0;
      for await (const chunk of response) {
        bytes += chunk.length;
        if (bytes > maxBytes) return null;
        chunks.push(chunk);
      }
      if (bytes) return { mimeType: mimeType.replace('image/jpg', 'image/jpeg'), data: Buffer.concat(chunks).toString('base64') };
    }
  } catch { /* An unavailable image should never prevent reading the text. */ }
  return null;
}

const catalog = ({ index, caption, alt, heading, nearSentence }) => ({ index, caption, alt, heading, nearSentence });

// Keep image bytes out of both JSON copies. A screen contains up to three
// images. For a whole section, bound parallel work and the total response.
async function attach(images, enabled) {
  const _mcpImages = [];
  const metadata = images.map(image => ({ ...catalog(image), attached: false }));
  if (enabled !== false) {
    const signal = AbortSignal.timeout(4000);
    let remaining = 4 * 1024 * 1024;
    for (let i = 0; i < images.length && !signal.aborted && remaining > 0; i += 3) {
      const batch = await Promise.all(images.slice(i, i + 3).map(image =>
        inlineImage(image.dataUrlParsed, remaining) ?? inlineImage(image.snapshot, 250 * 1024) ??
        (image.src && !image.isDataUrl ? publicImage(image.src, signal) : null)));
      for (const [j, image] of batch.entries()) {
        if (!image || image.data.length > remaining) continue;
        remaining -= image.data.length;
        metadata[i + j].attached = true;
        _mcpImages.push(image);
      }
    }
  }
  return { metadata, _mcpImages };
}

function visible(model, presence) {
  const { firstSentence, lastSentence, visibleImages } = presence;
  if (!visibleImages?.length) {
    return firstSentence && lastSentence ? model.images.filter(image =>
      image.nearSentence >= firstSentence && image.nearSentence <= lastSentence).slice(0, 3) : [];
  }
  return visibleImages.slice(0, 3).map(value => {
    const shown = typeof value === 'number' ? { index: value } : value;
    const indexed = model.images[shown.index];
    const stored = indexed?.src === shown.src ? indexed : model.images.find(image => shown.src && image.src === shown.src) ?? indexed;
    return {
      ...catalog(shown), ...stored, snapshot: shown.snapshot,
      src: stored?.src || shown.src, nearSentence: shown.nearSentence ?? stored?.nearSentence,
      alt: stored?.alt || shown.alt, caption: stored?.caption || shown.caption,
    };
  });
}

const chapterOf = presence => presence?.chapterId ?? presence?.chapter;
const sectionInfo = ({ text, ...rest }) => rest;
const readExtra = async (remote, ref) => isValidBlobID(ref?.blob) ? (await remote.read(ref.blob)).value : null;

async function load(remote, reads, url, item, chapter, withNotes = true) {
  let snapshot, meta, row, chapters, map, saved;
  if (item.kind === 'book') {
    const [manifest, bookMap] = await Promise.all([
      reads.readManifest(remote, url, item), withNotes && readExtra(remote, item.bookMap),
    ]);
    ({ meta, chapters } = manifest);
    map = bookMap;
    chapter ??= item.position?.chapter ?? chapters[0].id;
    row = chapters.find(c => c.id === chapter) ?? chapters[Number(chapter) - 1];
    if (!row) throw new IntakeError('Unknown chapter. Use a chapter ID or number from the TOC.');
    [snapshot, saved] = await Promise.all([
      reads.readChapter(remote, url, row), withNotes && readExtra(remote, item.chapterNotes?.[row.id]),
    ]);
  } else {
    if (chapter != null) throw new IntakeError('Choose a section for an article. Only books have chapters.');
    [snapshot, saved] = await Promise.all([
      reads.readArticle(remote, url, item), withNotes && readExtra(remote, item.notes),
    ]);
    meta = snapshot.meta;
  }
  const notes = saved?.notes;
  const model = parseArticleModel({ ...snapshot, meta }, { chapters: notes?.chapters });
  for (const section of model.sections) {
    const summary = notes?.sections?.[section.index];
    section.summary ??= summary?.summary ?? summary ?? null;
  }
  const piece = {
    url, title: meta.title, byline: meta.byline, siteName: meta.siteName,
    kind: row ? 'book' : 'article', words: row ? meta.words : model.words,
    chapter: row?.id ?? null, chapterTitle: row?.title ?? null,
  };
  return { model, piece, chapters, map, notes };
}

function wholePiece({ model, chapters, map, notes }, detail) {
  if (!chapters && detail !== 'map' && (model.words <= 4000 || detail === 'full') && model.fullText.length <= 100000) {
    return { mode: 'full', fullText: model.fullText };
  }
  const images = model.images.map(catalog);
  const sections = model.sections.map(sectionInfo);
  if (!chapters) return { mode: 'map', sections, images, keySentenceCount: notes?.keySentences?.length ?? 0 };
  return {
    mode: 'map', bookMap: map?.synthesis ?? null, images, currentChapterSections: sections,
    chapters: chapters.map(({ id, index, title, part, words }) => {
      const digest = map?.chapters?.[id];
      return { id, index, title, part, words, summary: digest?.summary ?? null, role: digest?.role ?? null };
    }),
  };
}

const prose = (model, start, end) => model.sentences.slice(Math.max(0, start - 1), end).map(s => s.text).join(' ');

async function screen(loaded, item, presence, args) {
  const { piece, model } = loaded;
  const { firstSentence = null, lastSentence = firstSentence, updatedAt } = presence;
  const { metadata, _mcpImages } = await attach(visible(model, presence), args.include_images);
  const near = firstSentence ?? metadata[0]?.nearSentence;
  const marks = Object.entries(item.marks).flatMap(([id, mark]) =>
    mark.removed || (mark.chapter ?? null) !== piece.chapter ? [] : [{
      id, color: mark.color, quote: mark.quote ?? null, note: mark.note ?? null,
      firstSentence: mark.parts?.[0]?.n ?? null, at: mark.at,
    }]);
  return {
    status: presence.open && Date.now() - updatedAt < 30 * 60_000 ? 'open' : 'recent',
    updatedAt, ...piece, device: presence.device, lens: presence.lens, position: item.position, marks,
    onScreen: {
      firstSentence, lastSentence, sectionIndex: presence.sectionIndex, sectionHeading: presence.sectionHeading,
      visibleText: presence.visibleText || (firstSentence ? prose(model, firstSentence, lastSentence) : ''),
      surroundingText: near ? prose(model, near - 10, (lastSentence ?? near) + 10) : '',
      visibleImages: metadata,
    },
    wholePiece: wholePiece(loaded, args.detail), _mcpImages,
  };
}

async function getSection({ model, piece, map }, args, presence) {
  const { sentence_start: start, sentence_end: end = start, section } = args;
  let selected, text, images, firstSentence, lastSentence;
  if (start != null || end != null) {
    if (!start || end < start || end > model.sentences.length) throw new IntakeError('Choose a valid sentence range from the map.');
    firstSentence = start;
    lastSentence = end;
    selected = model.sections[model.sentences[start - 1].sec];
    text = prose(model, start, end);
    images = model.images.filter(image => image.nearSentence >= start && image.nearSentence <= end);
  } else if (section != null) {
    const heading = typeof section === 'string' && squash(section).toLowerCase();
    selected = (heading
      ? model.sections.find(s => s.heading.toLowerCase() === heading) ??
        model.sections.find(s => s.heading.toLowerCase().includes(heading))
      : null) ?? model.sections[Number(section)];
    if (!selected) throw new IntakeError('Unknown section. Use its heading or zero-based index from the map.');
    ({ text, firstSentence, lastSentence } = selected);
    images = model.images.filter(image => image.sec === selected.index);
  } else {
    text = model.fullText;
    firstSentence = model.sentences[0]?.n ?? null;
    lastSentence = model.sentences.at(-1)?.n ?? null;
    images = model.images;
  }
  const snapshots = presence ? visible(model, presence) : [];
  const { metadata, _mcpImages } = await attach(images.map(image =>
    snapshots.find(s => s.index === image.index) ?? image), args.include_images);
  return {
    ...piece, heading: selected?.heading ?? piece.chapterTitle ?? piece.title,
    summary: selected ? selected.summary : map?.chapters?.[piece.chapter]?.summary ?? null,
    firstSentence, lastSentence, text, images: metadata, _mcpImages,
  };
}

async function recent(remote, reads, items) {
  const latest = item => Math.max(item.position?.at ?? 0, item.added);
  const rows = Object.entries(items).filter(([, item]) => !item.removed)
    .sort(([, a], [, b]) => latest(b) - latest(a)).slice(0, 5);
  return { status: 'none', recent: await Promise.all(rows.map(async ([url, item]) => {
    const read = item.kind === 'book' ? reads.readManifest : reads.readArticle;
    const { meta } = await read(remote, url, item);
    return { url, title: meta.title, byline: meta.byline, kind: item.kind ?? 'article', position: item.position };
  })) };
}

function savedItem(index, url) {
  const item = index.value.items[url];
  if (!item || item.removed) throw new IntakeError('No saved piece at this URL. Use spine_list to find it.');
  return item;
}

function cleanNote(note) {
  return redact(note).replace(/\b(?:sk-|gh[pousr]_|xox[baprs]-)[\w-]{12,}/gi, '[redacted]')
    .replace(/\b(?:api[_ -]?key|password|access[_ -]?token|secret)\s*[:=]\s*\S+/gi, '[redacted]')
    .trim().slice(0, 4000).replace(/[\uD800-\uDBFF]$/, '');
}

// Pin the target while retrying. A new presence or a replaced chapter must
// never redirect an in-flight selection onto unrelated text.
async function editMark(remote, reads, index, url, presence, args, remove) {
  const initial = savedItem(index, url);
  const known = args.highlight_id != null && Object.hasOwn(initial.marks, args.highlight_id);
  if (remove && !known) throw new IntakeError('Unknown highlight. Check the ID in spine_screen.');
  const id = known ? args.highlight_id : randomBytes(16).toString('hex');
  let created;
  if (!known) {
    const chapter = args.chapter ?? chapterOf(presence);
    const { model, piece } = await load(remote, reads, url, initial, chapter, false);
    const onPage = args.chapter == null || chapterOf(presence) === piece.chapter;
    const { parts, quote } = anchorPassage(model, {
      quote: args.quote, sentenceStart: args.sentence_start, sentenceEnd: args.sentence_end,
      nearSentence: onPage ? presence?.visibleImages?.[0]?.nearSentence ?? presence?.firstSentence : null,
    });
    created = { parts, quote, color: args.color ?? 'yellow', ...(piece.chapter && { chapter: piece.chapter }) };
  }
  for (let attempt = 0; attempt < 4; attempt++) {
    if (attempt) index = await reads.index(remote);
    const item = savedItem(index, url);
    if (created && (item.body !== initial.body || item.manifest !== initial.manifest)) {
      throw new IntakeError('The text changed. Check the passage and try again.');
    }
    const existing = Object.hasOwn(item.marks, id) && item.marks[id];
    if (!created && (!existing || existing.removed)) throw new IntakeError('Unknown highlight. Check the ID in spine_screen.');
    const at = Math.max(Date.now(), (existing?.at ?? 0) + 1);
    let result;
    if (remove) {
      item.marks[id] = { removed: true, at };
      result = { status: 'removed', id, url };
    } else {
      const mark = { ...(created ?? existing), at };
      if (args.color) mark.color = args.color;
      if (args.note != null) {
        const note = cleanNote(args.note);
        if (note) mark.note = note;
        else delete mark.note;
      }
      item.marks[id] = mark;
      result = {
        status: created ? 'created' : 'updated', id, url, chapter: mark.chapter ?? null,
        color: mark.color, quote: mark.quote, note: mark.note ?? null, firstSentence: mark.parts[0]?.n,
        lastSentence: mark.parts.at(-1)?.n, partsCount: mark.parts.length,
      };
    }
    try {
      await remote.write('index', indexForWrite(index.value), index.version);
      return result;
    } catch (error) {
      if (error.status !== 409) throw error;
    }
  }
  throw new IntakeError('Library changed during four attempts. Try again.');
}

export async function screenTool(remote, name, args, reads) {
  if (/spine1\./i.test(JSON.stringify(args))) throw new IntakeError('Remove pairing credentials before continuing.');
  const [screenFile, index] = await Promise.all([remote.read('presence'), reads.index(remote)]);
  const presence = screenFile?.value;
  const activeURL = syncURL(presence?.url);
  const url = syncURL(args.url) ?? activeURL;
  if (name === 'spine_screen' && (!url || !index.value.items[url] || index.value.items[url].removed)) {
    return recent(remote, reads, index.value.items);
  }
  if (!url) throw new IntakeError('Open a piece in Spine or supply its saved URL.');
  const active = url === activeURL ? presence : null;
  if (name === 'spine_highlight' || name === 'spine_remove_highlight') {
    return editMark(remote, reads, index, url, active, args, name === 'spine_remove_highlight');
  }
  const item = savedItem(index, url);
  const loaded = await load(remote, reads, url, item, args.chapter ?? chapterOf(active));
  if (name === 'spine_screen') return screen(loaded, item, active, args);
  return getSection(loaded, args, args.chapter == null || loaded.piece.chapter === chapterOf(active) ? active : null);
}
