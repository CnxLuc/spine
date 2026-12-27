// Each reader keeps the last index entry it applied. Comparing with that
// entry distinguishes offline edits from data this device has never seen.
import { markID } from './highlight-storage.js';
import { hasProfileData, mergeProfiles, sanitizeProfile } from './reading-speed.js';
import { checkIndexVersion, indexForWrite, UPDATE_REQUIRED } from '../../share/lib/encrypted-library.js';
import { syncURL } from '../../share/lib/article-text.js';
import {
  isBookEntry, isValidBlobID, manifestFingerprint, normalizeMark, validateBookChapter, validateBookManifest, validateBookMap,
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
const alive = item => item && !item.removed;
const latest = (a, b) => !a || b?.at > a.at ? b : a;
const visible = marks => Object.entries(marks ?? {}).filter(([, m]) => alive(m)).map(([id, m]) => ({ ...normalizeMark(m), id }));
const contentID = entry => isBookEntry(entry) ? entry.manifest : entry?.body;
const unreadable = () => Object.assign(new Error('Missing local content.'), { status: 413 });

// A quote is a copy of the text the parts cover, not an edit. Whichever edit
// wins, keep the quote if either side has it for the same parts.
function withQuote(mark, ...others) {
  if (!alive(mark) || mark.quote) return mark;
  const quote = others.find(other => other?.quote && same(other.parts, mark.parts))?.quote;
  return quote ? { ...mark, quote } : mark;
}

function mergeMarks(row, remote) {
  const known = row.base?.marks ?? {};
  const marks = { ...remote };
  const present = new Set();
  for (const raw of row.highlights ?? []) {
    const mark = normalizeMark(raw);
    const key = markID(raw);
    const previous = known[key];
    present.add(key);
    if (alive(previous) && ['color', 'note', 'chapter'].every(field => previous[field] === mark[field])
        && same(previous.parts, mark.parts) && !mark.removed) {
      if (marks[key]) marks[key] = withQuote(marks[key], mark);
      continue;
    }
    mark.at ??= row.marksAt || row.added;
    if (previous && mark.at === previous.at && row.marksAt > mark.at) mark.at = row.marksAt;
    marks[key] = withQuote(latest(marks[key], mark), marks[key], mark);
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

// A reset belongs to the book, even after another replacement. Apply the
// cutoff to both copies, including a remote-only book on first pairing.
function pruneBookState(item, active, binding) {
  const stale = value => item.resetAt && !(value?.at >= item.resetAt);
  if (stale(item.position)) item.position = null;
  if (item.bookMap && (stale(item.bookMap) ||
      (active && item.bookMap.manifestFingerprint && item.bookMap.manifestFingerprint !== binding))) delete item.bookMap;
  for (const [id, note] of Object.entries(item.chapterNotes ?? {})) {
    if (stale(note) || (active && (!active.has(id) ||
        (note.chapterFingerprint && note.chapterFingerprint !== active.get(id).fingerprint)))) delete item.chapterNotes[id];
  }
  for (const [id, progress] of Object.entries(item.chapterProgress ?? {})) {
    if (stale(progress) || (active && !active.has(id))) delete item.chapterProgress[id];
  }
}

async function mergeBook(url, row, current, item, local, blobs) {
  item.kind = 'book';
  const competingManifest = Boolean(current && row.manifestDirty && row.base?.manifest !== current.manifest);
  item.manifest = await mergeManifest(url, row, current, local, blobs);
  const resetAt = Math.max(current?.resetAt ?? 0, competingManifest ? 0 : (row.resetAt ?? 0), row.base?.resetAt ?? 0);
  if (resetAt) item.resetAt = resetAt;
  item.chapterProgress = { ...current?.chapterProgress };
  item.chapterNotes = { ...current?.chapterNotes };
  for (const [key, progress] of Object.entries(row.chapterProgress ?? {})) {
    item.chapterProgress[key] = latest(item.chapterProgress[key], progress);
  }
  if (row.bookMode) item.bookMode = latest(current?.bookMode, row.bookMode);

  const fresh = (meta, ref, base) => newer(meta, ref, base) && meta.at >= resetAt;
  const uploadMap = local.readBookMap && fresh(row.bookMapMeta, current?.bookMap, row.base?.bookMap);
  const notes = Object.entries(row.chapterNotesMeta ?? {}).filter(([key, meta]) =>
    local.readChapterNotes && fresh(meta, current?.chapterNotes?.[key], row.base?.chapterNotes?.[key]));
  const replaced = current && item.manifest !== current.manifest;
  const incoming = item.manifest !== row.base?.manifest;
  const newAnalysis = !same(current?.bookMap, row.base?.bookMap) || !same(current?.chapterNotes, row.base?.chapterNotes);
  if (!incoming && !replaced && !uploadMap && !notes.length && !newAnalysis) {
    pruneBookState(item);
    return;
  }

  const manifest = await blobs.manifest(item.manifest, url);
  const active = new Map(manifest.chapters.map(ch => [ch.id, ch]));
  const binding = await manifestFingerprint(manifest);
  // Older pointers have no text binding. Compare immutable bodies when this
  // device replaces their manifest, keeping notes for unchanged chapters.
  if (replaced) {
    const old = await blobs.manifest(current.manifest, url);
    if (old.chapters.length !== manifest.chapters.length ||
        old.chapters.some((ch, i) => ch.body !== manifest.chapters[i].body)) delete item.bookMap;
    for (const ch of old.chapters) {
      if (active.get(ch.id)?.body !== ch.body) delete item.chapterNotes[ch.id];
    }
  }
  // A remote replacement can reuse chapter IDs. Compare against the local
  // text that actually produced unpublished analysis, never the new text.
  const competing = incoming && !blobs.uploaded.has(item.manifest);
  const source = competing && (uploadMap || notes.length) ? await local.readBookManifest?.(row) ?? row.manifest : manifest;
  const localChapters = new Map(source?.chapters?.map(ch => [ch.id, ch]));
  const mapMatches = !competing || (uploadMap && binding && source?.chapters && await manifestFingerprint(source) === binding);
  if (uploadMap && mapMatches && (!row.bookMapMeta.manifestFingerprint || row.bookMapMeta.manifestFingerprint === binding)) {
    item.bookMap = await attachment(row.bookMapMeta, () =>
      blobs.upload(url, 'map', async () => validateBookMap(await local.readBookMap(row))), true);
    if (binding) item.bookMap.manifestFingerprint = binding;
  }
  for (const [key, meta] of notes) {
    const chapter = active.get(key);
    if (!chapter || (competing && (!chapter.fingerprint || chapter.fingerprint !== localChapters.get(key)?.fingerprint)) ||
        (meta.chapterFingerprint && meta.chapterFingerprint !== chapter.fingerprint)) continue;
    const ref = await attachment(meta, () => blobs.upload(url, 'notes:' + key, () => local.readChapterNotes(row, key)));
    // The reader's own fingerprint hashes sentences, not chapter HTML.
    if (chapter.fingerprint) ref.chapterFingerprint = chapter.fingerprint;
    item.chapterNotes[key] = ref;
  }
  pruneBookState(item, active, binding);
}

async function merge(url, row, other, local, blobs) {
  // Treat a remote-only book and a new reset generation as fresh downloads.
  // A device still on the old edition cannot win by clock skew.
  if (!row || (isBookEntry(other) && row.base?.manifest && !row.removed &&
      other.resetAt > Math.max(row.resetAt ?? 0, row.base.resetAt ?? 0))) {
    const item = { ...other };
    await mergeBook(url, {}, other, item, local, blobs);
    return item;
  }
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
const behind = (ref, meta) => ref && (!meta || !Number.isFinite(meta.at) || ref.at > meta.at ||
  (meta.manifestFingerprint && ref.manifestFingerprint && meta.manifestFingerprint !== ref.manifestFingerprint) ||
  (meta.chapterFingerprint && ref.chapterFingerprint && meta.chapterFingerprint !== ref.chapterFingerprint));
function staleLocalState(item, row) {
  if (behind(item.notes, row.notesMeta) || behind(item.bookMap, row.bookMapMeta) ||
      Object.entries(item.chapterNotes ?? {}).some(([id, ref]) => behind(ref, row.chapterNotesMeta?.[id]))) return true;
  if (!isBookEntry(item)) return false;
  // Clear discarded local analysis and progress even if the index itself
  // didn't change (for example, a backup restored after a reset).
  return (!item.bookMap && row.bookMapMeta) ||
    Object.keys(row.chapterNotesMeta ?? {}).some(id => !item.chapterNotes?.[id]) ||
    (item.resetAt && (row.position?.at < item.resetAt ||
      Object.values(row.chapterProgress ?? {}).some(progress => progress.at < item.resetAt)));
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

const readingSpeed = raw => hasProfileData(raw) ? sanitizeProfile(raw) : null;

// scan gives metadata only. A changed revision means the reader edited the
// piece during the request. Keep that edit on disk until the next pass.
export async function syncLibrary(remote, local, initial = null) {
  const blobs = blobsFor(remote);
  const rows = new Map();
  for (const row of await local.scan()) {
    const url = syncURL(row.url);
    if (url && (!rows.has(url) || !row.removed)) rows.set(url, row);
  }
  // Reading speed is one profile for the whole library. A caller that doesn't
  // handle it leaves whatever other devices saved alone.
  const localSpeed = readingSpeed(await local.readReadingSpeed?.());
  const failed = new Set();
  for (let attempt = 0; attempt < 4; attempt++) {
    const { value, version } = attempt === 0 && initial ? initial : await remote.read();
    checkIndexVersion(value);
    if (!value.items || typeof value.items !== 'object' || Array.isArray(value.items)) throw new Error(UPDATE_REQUIRED);
    const next = { ...value.items };
    const retired = new Set();
    for (const url of new Set([...rows.keys(), ...Object.keys(value.items)])) {
      const row = rows.get(url);
      const before = value.items[url];
      if (failed.has(url) || (!row && !isBookEntry(before))) continue;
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
    const remoteSpeed = readingSpeed(value.readingSpeed);
    const speed = remoteSpeed || localSpeed ? mergeProfiles(remoteSpeed, localSpeed) : null;
    const index = indexForWrite(speed ? { ...value, readingSpeed: speed } : value, next);
    if (index.v !== value.v || !same(next, value.items) || !same(speed, remoteSpeed)) {
      try {
        await remote.write('index', index, version);
      } catch (error) {
        if (error.status === 409) continue;
        throw error;
      }
    }
    await retire(remote, retired, next, blobs);
    let changed = false;
    if (speed && local.applyReadingSpeed && !same(speed, localSpeed)) {
      changed = Boolean(await local.applyReadingSpeed(speed));
    }
    for (const [url, item] of Object.entries(next)) {
      const row = rows.get(url);
      if (failed.has(url) || (!row && item.removed)) continue;
      if (syncURL(url) !== url || (alive(item) && !isValidBlobID(contentID(item)))) throw new Error('Invalid library entry.');
      if (row && same(row.base, item) && !staleLocalState(item, row)) continue;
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
