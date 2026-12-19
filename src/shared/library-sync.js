// Each reader keeps the last index entry it applied. Comparing with that
// entry distinguishes offline edits from data this device has never seen.
import { fingerprint } from '../content/text.js';
import { syncURL } from '../../share/lib/article-text.js';
import {
  isBookEntry, isValidBlobID, normalizeMark, validateBookChapter, validateBookManifest, validateBookMap,
} from '../../share/lib/book-schema.js';
export { syncURL };

// Swift dictionaries may come back in a different key order.
function same(a, b) {
  if (a === b) return true;
  if (!a || !b || typeof a !== 'object' || typeof b !== 'object') return false;
  const keys = Object.keys(a);
  return keys.length === Object.keys(b).length && keys.every(key => Object.hasOwn(b, key) && same(a[key], b[key]));
}
const id = () => crypto.randomUUID().replaceAll('-', '');
const partsKey = parts => parts.map(({ n, frag, start, end, hash }) => [n, frag, start, end, hash]);
const markID = item => item.id || 'legacy-' + fingerprint((item.chapter ?? '') + JSON.stringify(partsKey(item.parts)));
const alive = item => item && !item.removed;
const latest = (a, b) => !a || b?.at > a.at ? b : a;
const visible = marks => Object.entries(marks ?? {}).filter(([, m]) => alive(m)).map(([id, m]) => ({ ...normalizeMark(m), id }));
const contentID = entry => isBookEntry(entry) ? entry.manifest : entry?.body;
const unreadable = () => Object.assign(new Error('Missing local content.'), { status: 413 });

function mergeMarks(row, remote) {
  const known = row.base?.marks ?? {};
  const marks = { ...remote };
  const present = new Set();
  for (const raw of row.highlights ?? []) {
    const mark = normalizeMark(raw);
    const key = markID(raw);
    const previous = known[key];
    present.add(key);
    if (alive(previous) && ['color', 'note', 'chapter', 'quote'].every(field => previous[field] === mark[field])
        && same(previous.parts, mark.parts) && !mark.removed) continue;
    mark.at ??= row.marksAt || row.added;
    if (previous && mark.at === previous.at && row.marksAt > mark.at) mark.at = row.marksAt;
    marks[key] = latest(marks[key], mark);
  }
  for (const [key, mark] of Object.entries(known)) {
    if (!mark.removed && !present.has(key)) {
      marks[key] = latest(marks[key], { removed: true, at: row.marksAt || Date.now() });
    }
  }
  return marks;
}

// Scope uploads to a single scan. A 409 can change which blobs win, but
// must never make a retry upload the same immutable chapters all over again.
function blobsFor(remote) {
  const uploads = new Map();
  const manifests = new Map();
  const uploaded = new Set();
  const chapterUploads = new Set();
  async function upload(url, slot, read) {
    const key = JSON.stringify([url, slot]);
    if (uploads.has(key)) return uploads.get(key);
    const value = await read();
    if (!value) throw unreadable();
    const name = id();
    await remote.write(name, value);
    uploads.set(key, name);
    uploaded.add(name);
    if (slot.startsWith('chapter:')) chapterUploads.add(url);
    if (slot === 'manifest') manifests.set(name, value);
    return name;
  }
  async function manifest(name, url) {
    if (!isValidBlobID(name)) throw new Error('Invalid book manifest ID.');
    if (!manifests.has(name)) manifests.set(name, (await remote.read(name)).value);
    return validateBookManifest(manifests.get(name), url);
  }
  return { upload, uploaded, manifest, chapterUploads };
}

// An absent pointer that was present in our base was cleared by another
// device. Its old cached analysis must not be published again.
function newer(meta, current, base) {
  return meta && Number.isFinite(meta.at) && meta.at > (current?.at ?? base?.at ?? -1);
}

async function attachment(meta, upload, map = false) {
  const blob = await upload();
  return map ? { blob, v: 1, at: meta.at } : { blob, fingerprint: meta.fingerprint, at: meta.at };
}

// A local import has no trusted server IDs. Reuse chapters only from the
// committed manifest for this URL, and only when their content still matches.
async function mergeManifest(url, row, current, local, blobs) {
  if (current && (row.base?.manifest !== current.manifest || row.manifestDirty === false || row.manifest === current.manifest)) {
    return current.manifest;
  }
  const source = await local.readBookManifest?.(row) ?? row.manifest;
  if (!source?.chapters) {
    if (current) return current.manifest;
    throw unreadable();
  }
  const previous = current && await blobs.manifest(current.manifest, url);
  const old = new Map(previous?.chapters.map(ch => [ch.id, ch]));
  const chapters = [];
  for (const chapter of source.chapters) {
    const prior = old.get(chapter.id);
    const unchanged = prior && ['index', 'title', 'words', 'part', 'matter'].every(field => chapter[field] === prior[field])
      && (chapter.fingerprint ? chapter.fingerprint === prior.fingerprint : chapter.body === prior.body);
    const body = unchanged ? prior.body : await blobs.upload(url, 'chapter:' + chapter.id, async () => {
      const value = await local.readBookChapter?.(row, chapter.id);
      if (!value) throw unreadable();
      return validateBookChapter(value, url, chapter.id);
    });
    chapters.push({ ...chapter, body });
  }
  const manifest = validateBookManifest({ ...source, chapters }, url);
  if (same(previous, manifest)) return current.manifest;
  return blobs.upload(url, 'manifest', () => manifest);
}

async function mergeBook(url, row, current, item, local, blobs) {
  item.kind = 'book';
  item.manifest = await mergeManifest(url, row, current, local, blobs);
  item.chapterProgress = { ...current?.chapterProgress };
  for (const [key, progress] of Object.entries(row.chapterProgress ?? {})) {
    item.chapterProgress[key] = latest(item.chapterProgress[key], progress);
  }
  if (row.bookMode) item.bookMode = latest(current?.bookMode, row.bookMode);
  if (local.readBookMap && newer(row.bookMapMeta, current?.bookMap, row.base?.bookMap)) {
    item.bookMap = await attachment(row.bookMapMeta, () =>
      blobs.upload(url, 'map', async () => validateBookMap(await local.readBookMap(row))), true);
  }
  item.chapterNotes = { ...current?.chapterNotes };
  if (local.readChapterNotes) {
    for (const [key, meta] of Object.entries(row.chapterNotesMeta ?? {})) {
      if (!newer(meta, item.chapterNotes[key], row.base?.chapterNotes?.[key])) continue;
      item.chapterNotes[key] = await attachment(meta, () =>
        blobs.upload(url, 'notes:' + key, () => local.readChapterNotes(row, key)));
    }
  }
  if (item.manifest !== row.base?.manifest || item.manifest !== current?.manifest) {
    const { chapters } = await blobs.manifest(item.manifest, url);
    const active = new Map(chapters.map(ch => [ch.id, ch.body]));
    for (const key of Object.keys(item.chapterNotes)) if (!active.has(key)) delete item.chapterNotes[key];
    for (const key of Object.keys(item.chapterProgress)) if (!active.has(key)) delete item.chapterProgress[key];
    if (current && item.manifest !== current.manifest) {
      // Keep analysis of unchanged chapters. A changed chapter or ordering
      // invalidates the synthesis unless this import supplied a newer one.
      const old = await blobs.manifest(current.manifest, url);
      if (old.chapters.length !== chapters.length || old.chapters.some((ch, i) => ch.body !== chapters[i].body)) {
        if (item.bookMap === current.bookMap) delete item.bookMap;
        for (const ch of old.chapters) {
          if (active.get(ch.id) !== ch.body && item.chapterNotes[ch.id] === current.chapterNotes?.[ch.id]) {
            delete item.chapterNotes[ch.id];
          }
        }
      }
    }
  }
}

async function merge(url, row, other, local, blobs) {
  if (row.removed) {
    if (other && (other.removed || other.added) >= row.removed) return other;
    return { removed: row.removed };
  }
  const baseID = contentID(row.base);
  if (!other && baseID) throw new Error('The library index is missing. Your local copy is safe.');
  if (other?.removed && (row.added <= other.removed || baseID)) return other;
  const current = alive(other) ? other : null;
  // A deletion and re-add while offline start a different save.
  if (current && (isBookEntry(current) !== isBookEntry(row) ||
      (baseID && contentID(current) !== baseID && current.added > row.base.added))) return current;
  const item = {
    ...current,
    added: current?.added ?? row.added,
    marks: mergeMarks(row, current?.marks ?? {}),
    position: latest(current?.position, row.position) ?? null,
  };
  if (isBookEntry(row)) {
    await mergeBook(url, row, current, item, local, blobs);
  } else {
    // A short preview must never replace a subscriber's complete copy.
    if (!current || (current.preview && !row.preview)) {
      item.body = await blobs.upload(url, 'body', async () => {
        const snapshot = await local.read(row);
        if (!Array.isArray(snapshot?.blocks) || !snapshot.blocks.length) throw unreadable();
        return { ...snapshot, meta: { ...snapshot.meta, url } };
      });
      item.preview = !!row.preview;
    }
    if (local.readNotes && newer(row.notesMeta, current?.notes, row.base?.notes)) {
      item.notes = await attachment(row.notesMeta, () =>
        blobs.upload(url, 'notes', () => local.readNotes(row)));
    }
  }
  return item;
}

function references(item) {
  return [contentID(item), item?.notes?.blob, item?.bookMap?.blob,
    ...Object.values(item?.chapterNotes ?? {}).map(note => note.blob)].filter(isValidBlobID);
}

async function retire(remote, candidates, next, blobs) {
  // Failed or superseded uploads can be discarded too, but exclude every
  // winning pointer, including children reused by a replacement manifest.
  for (const name of blobs.uploaded) candidates.add(name);
  if (!candidates.size) return;
  for (const item of Object.values(next)) {
    for (const name of references(item)) candidates.delete(name);
  }
  // Chapter blobs are bound to bookUrl. Unrelated books never need a read.
  for (const url of blobs.chapterUploads) {
    const item = next[url];
    if (!isBookEntry(item)) continue;
    const manifest = await blobs.manifest(item.manifest, url);
    for (const chapter of manifest.chapters) candidates.delete(chapter.body);
  }
  for (const name of candidates) {
    try { await remote.remove(name); } catch { /* The index is already durable. */ }
  }
}

// A local cache can be restored from an older backup even if the index
// itself has not changed since this device last synced.
const behind = (ref, meta) => ref?.at > meta?.at;
function staleAnalysis(item, row) {
  return behind(item.notes, row.notesMeta) || behind(item.bookMap, row.bookMapMeta) ||
    Object.entries(row.chapterNotesMeta ?? {}).some(([id, meta]) => behind(item.chapterNotes?.[id], meta));
}

async function download(remote, blobs, url, item, row) {
  const change = { snapshot: null, highlights: alive(item) ? visible(item.marks) : [] };
  if (!alive(item)) return change;
  const base = row?.base;
  const needed = (ref, previous, meta) => ref && !blobs.uploaded.has(ref.blob) &&
    (ref.blob !== previous?.blob || behind(ref, meta));
  const read = async name => {
    if (!isValidBlobID(name)) throw new Error('Invalid library file.');
    return (await remote.read(name)).value;
  };
  if (isBookEntry(item)) {
    if (item.manifest !== base?.manifest) {
      change.manifest = await blobs.manifest(item.manifest, url);
      change.chapters = {};
      for (const { id, body } of change.manifest.chapters) {
        if (!blobs.uploaded.has(body)) change.chapters[id] = validateBookChapter(await read(body), url, id);
      }
    }
    if (needed(item.bookMap, base?.bookMap, row?.bookMapMeta)) change.bookMap = validateBookMap(await read(item.bookMap.blob));
    for (const [id, note] of Object.entries(item.chapterNotes ?? {})) {
      if (needed(note, base?.chapterNotes?.[id], row?.chapterNotesMeta?.[id])) (change.chapterNotes ??= {})[id] = await read(note.blob);
    }
  } else {
    if (item.body !== base?.body && !blobs.uploaded.has(item.body)) {
      const snapshot = await read(item.body);
      if (snapshot.meta?.url !== url || !Array.isArray(snapshot.blocks) || !snapshot.blocks.every(b => typeof b === 'string')) {
        throw new Error('Invalid saved article.');
      }
      change.snapshot = snapshot;
    }
    if (needed(item.notes, base?.notes, row?.notesMeta)) change.notes = await read(item.notes.blob);
  }
  return change;
}

// scan gives metadata only. A changed revision means the reader edited the
// piece during the request. Keep that edit on disk until the next pass.
export async function syncLibrary(remote, local, initial = null) {
  const blobs = blobsFor(remote);
  const rows = new Map();
  for (const row of await local.scan()) {
    const url = syncURL(row.url);
    if (url && (!rows.has(url) || !row.removed)) rows.set(url, row);
  }
  const failed = new Set();
  for (let attempt = 0; attempt < 4; attempt++) {
    const { value, version } = attempt === 0 && initial ? initial : await remote.read();
    if (value?.v !== 1 || !value.items || typeof value.items !== 'object' || Array.isArray(value.items)) throw new Error('Update Spine before syncing this library.');
    const next = { ...value.items };
    const retired = new Set();
    for (const [url, row] of rows) {
      if (failed.has(url)) continue;
      const before = value.items[url];
      try {
        const item = await merge(url, row, before, local, blobs);
        if (before && !same(before, item)) {
          const kept = new Set(references(item));
          if (isBookEntry(before) && before.manifest !== item.manifest) {
            const old = await blobs.manifest(before.manifest, url);
            if (isBookEntry(item)) {
              const winner = await blobs.manifest(item.manifest, url);
              for (const chapter of winner.chapters) kept.add(chapter.body);
            }
            for (const chapter of old.chapters) if (!kept.has(chapter.body)) retired.add(chapter.body);
          }
          for (const name of references(before)) if (!kept.has(name)) retired.add(name);
        }
        next[url] = item;
      } catch (error) {
        if (error.status !== 413) throw error;
        failed.add(url);
      }
    }
    if (!same(next, value.items)) {
      try {
        await remote.write('index', { ...value, items: next }, version);
      } catch (error) {
        if (error.status === 409) continue;
        throw error;
      }
    }
    await retire(remote, retired, next, blobs);
    let changed = false;
    for (const [url, item] of Object.entries(next)) {
      const row = rows.get(url);
      if (failed.has(url) || (!row && item.removed)) continue;
      if (syncURL(url) !== url || (alive(item) && !isValidBlobID(contentID(item)))) throw new Error('Invalid library entry.');
      if (row && same(row.base, item) && !staleAnalysis(item, row)) continue;
      try {
        const change = await download(remote, blobs, url, item, row);
        const applied = await local.apply({ ...change, url, item, expected: row?.revision ?? null, localURL: row?.url ?? url });
        changed ||= applied;
      } catch (error) {
        if (error.status !== 413) throw error;
        failed.add(url);
      }
    }
    if (failed.size) throw Object.assign(new Error('Some items were too large or couldn’t be read. Other changes synced.'),
      { status: 413, urls: [...failed], changed });
    return changed;
  }
  throw new Error('Another device is still syncing. Spine will try again.');
}
