// One owner for sync per browser profile (the worker) or installed web app.
// The normal reader still saves locally first, including while offline.
import { syncLibrary, syncURL } from './shared/library-sync.js';
import { withHighlightLock } from './shared/highlight-storage.js';
import { mergeProfiles } from './shared/reading-speed.js';
import { persistReadingSpeed } from './shared/reading-speed-storage.js';
import { UPDATE_REQUIRED } from '../share/lib/encrypted-library.js';
import { connect, createCode, publishPresence as pushPresence } from './shared/sync-transport.js';
import { SHARE_SERVER } from './shares.js';
import { isBookEntry, validateBookChapter, validateBookMap } from '../share/lib/book-schema.js';

const savedKey = url => 'shelf:' + url;
const bodyKey = url => 'piece:' + url;
const baseKey = url => 'libraryBase:' + url;
const clocksKey = url => 'libraryClocks:' + url;
const removedKey = url => 'removed:' + url;

const bookKey = url => 'book:' + url;
const manifestKey = url => 'bookManifest:' + url;
const chapterKey = (url, id) => 'bookChapter:' + url + ':' + id;
const chapterNotesKey = (url, id) => 'bookChapterNotes:' + url + ':' + id;
const timestamp = data => data?.savedAt ?? data?.at ?? data?.createdAt;
// A blob's creation time can predate publication. Use the committed clock
// from base only while the same local version still exists on disk.
function committedAt(data, saved, ref) {
  const at = timestamp(data) ?? null;
  return ref && saved === at ? ref.at : at;
}
const notesMeta = (data, saved, ref) => data && {
  fingerprint: data.fingerprint, at: committedAt(data, saved, ref),
  ...(data.chapterFingerprint && { chapterFingerprint: data.chapterFingerprint }),
};

function bookInfo(manifest, addedAt) {
  const { url, title, byline, siteName, cover, words, chapterCount } = manifest.meta;
  return { kind: 'book', id: url, url, title, byline, site: siteName, cover, words, chapterCount, addedAt };
}

export function browserSync(local, library = null, changed = () => {}) {
  let running;
  let timer;
  let generation = 0;
  let presence = Promise.resolve();
  let latestPresence = 0;
  const server = async () => {
    if (library) return location.origin;
    const { shareServer } = await local.get('shareServer');
    return (shareServer?.trim() || SHARE_SERVER).replace(/\/+$/, '');
  };
  const get = async key => (await local.get(key))[key];
  const fields = url => [
    baseKey(url), clocksKey(url), 'pos:' + url, 'highlights:' + url, 'marksAt:' + url, removedKey(url), 'notes:' + url,
    bookKey(url), manifestKey(url), 'bookProgress:' + url, 'bookMode:' + url, 'bookMap:' + url,
  ];
  const chapterKeys = (url, manifest) => (manifest?.chapters ?? []).flatMap(({ id }) =>
    [chapterKey(url, id), chapterNotesKey(url, id)]);

  // Keep chapter bodies out of scans and revision checks.
  async function metadata(urls) {
    const data = await local.get(urls.flatMap(fields));
    const notes = urls.flatMap(url => (data[manifestKey(url)]?.chapters ?? []).map(({ id }) => chapterNotesKey(url, id)));
    if (notes.length) Object.assign(data, await local.get(notes));
    return data;
  }

  function entry(url, saved, data) {
    const removed = data[removedKey(url)];
    const article = data[bookKey(url)] ?? saved;
    if (!article) return removed ? { url, removed, revision: String(removed) } : null;
    const base = data[baseKey(url)];
    const clocks = data[clocksKey(url)] ?? {};
    const position = data['pos:' + url] ?? null;
    const marksAt = data['marksAt:' + url] || 0;
    const added = article.addedAt ?? article.added ?? base?.added;
    const row = { url, position, marksAt, added, base, highlights: data['highlights:' + url] ?? [] };
    // Quote backfills update highlights without bumping marksAt.
    const revision = [added, position?.at, marksAt, removed, row.highlights, base?.marks, base?.manifest, base?.resetAt];
    if (data[bookKey(url)] || isBookEntry(article)) {
      const manifest = data[manifestKey(url)] ?? article.manifest;
      const map = data['bookMap:' + url];
      const chapterNotesMeta = {};
      for (const { id } of manifest?.chapters ?? []) {
        const note = data[chapterNotesKey(url, id)];
        if (note) chapterNotesMeta[id] = notesMeta(note, clocks.chapterNotes?.[id], base?.chapterNotes?.[id]);
      }
      Object.assign(row, {
        kind: 'book', manifest, resetAt: base?.resetAt, manifestDirty: article.manifestDirty,
        chapterProgress: data['bookProgress:' + url] ?? {},
        bookMode: data['bookMode:' + url],
        bookMapMeta: map && { v: map.v, at: committedAt(map, clocks.bookMap, base?.bookMap),
          manifestFingerprint: map.manifestFingerprint }, chapterNotesMeta,
      });
      revision.push(article.modifiedAt, row.chapterProgress, row.bookMode, row.bookMapMeta, chapterNotesMeta);
    } else {
      row.preview = Boolean(article.snapshot?.meta.preview ?? article.preview);
      row.notesMeta = notesMeta(data['notes:' + url], clocks.notes, base?.notes);
      revision.push(row.preview, row.notesMeta);
    }
    row.revision = JSON.stringify(revision);
    return row;
  }

  async function erase(url, manifest, keepRemoval = false) {
    if (library) await library.remove(url);
    const keys = [...fields(url), savedKey(url), bodyKey(url), ...chapterKeys(url, manifest)];
    await local.remove(keepRemoval ? keys.filter(key => key !== removedKey(url)) : keys);
  }

  const adapter = {
    async scan() {
      const keys = local.getKeys ? await local.getKeys() : Object.keys(await local.get(null));
      const shelf = keys.filter(k => k.startsWith('shelf:'));
      const articles = library ? await library.list() : Object.values(await local.get(shelf));
      const byURL = new Map(articles.map(a => [a.id, a]));
      for (const key of keys) {
        if (key.startsWith('book:') || key.startsWith('removed:')) {
          const url = key.slice(key.indexOf(':') + 1);
          if (!byURL.has(url)) byURL.set(url, null);
        }
      }
      const data = await metadata([...byURL.keys()]);
      return [...byURL].map(([url, a]) => entry(url, a, data)).filter(Boolean);
    },
    async read({ url }) {
      return library ? (await library.get(url))?.snapshot : get(bodyKey(url));
    },
    readNotes: ({ url }) => get('notes:' + url),
    readBookManifest: row => row.manifest,
    readBookChapter: ({ url }, id) => get(chapterKey(url, id)),
    readBookMap: ({ url }) => get('bookMap:' + url),
    readChapterNotes: ({ url }, id) => get(chapterNotesKey(url, id)),
    readReadingSpeed: () => get('readingSpeed'),
    // The reader may have recorded a sample while the request was in flight.
    async applyReadingSpeed(profile) {
      await persistReadingSpeed(local, latest => mergeProfiles(latest, profile));
      return true;
    },
    apply: change => withHighlightLock(change.url, () => apply(change)),
  };

  async function apply({ url, item, snapshot, highlights, expected, notes, manifest, chapters, bookMap, chapterNotes }) {
    const article = library ? await library.get(url) : await get(savedKey(url));
    const data = await metadata([url]);
    if ((entry(url, article, data)?.revision ?? null) !== expected) {
      schedule();
      return false;
    }
    const previous = data[manifestKey(url)];
    if (item.removed) {
      await erase(url, previous);
      return true;
    }
    const updates = { [baseKey(url)]: item, ['highlights:' + url]: highlights, ['pos:' + url]: item.position ?? null };
    const clocks = {};
    updates[clocksKey(url)] = clocks;
    const stale = new Set([removedKey(url)]);
    if (isBookEntry(item)) {
      if (manifest) {
        const info = { ...bookInfo(manifest, item.added), manifestDirty: false };
        updates[bookKey(url)] = info;
        updates[manifestKey(url)] = manifest;
        for (const [id, chapter] of Object.entries(chapters)) updates[chapterKey(url, id)] = chapter;
        const active = new Set(chapterKeys(url, manifest));
        for (const key of chapterKeys(url, previous)) if (!active.has(key)) stale.add(key);
        if (library) await library.put({ ...info, manifest });
        stale.add(savedKey(url)).add(bodyKey(url)).add('notes:' + url);
      }
      updates['bookProgress:' + url] = item.chapterProgress ?? {};
      if (item.bookMode) updates['bookMode:' + url] = item.bookMode;
      else stale.add('bookMode:' + url);
      if (bookMap) updates['bookMap:' + url] = bookMap;
      if (!item.bookMap) stale.add('bookMap:' + url);
      else clocks.bookMap = timestamp(bookMap ?? data['bookMap:' + url]) ?? null;
      clocks.chapterNotes = {};
      for (const id of Object.keys(item.chapterNotes ?? {})) {
        clocks.chapterNotes[id] = timestamp(chapterNotes?.[id] ?? data[chapterNotesKey(url, id)]) ?? null;
      }
      for (const [id, note] of Object.entries(chapterNotes ?? {})) updates[chapterNotesKey(url, id)] = note;
      for (const { id } of previous?.chapters ?? []) {
        if (!item.chapterNotes?.[id]) stale.add(chapterNotesKey(url, id));
      }
    } else {
      if (notes) updates['notes:' + url] = notes;
      if (item.notes) clocks.notes = timestamp(notes ?? data['notes:' + url]) ?? null;
      if (!item.notes && data[baseKey(url)]?.notes) stale.add('notes:' + url);
      const effectiveNotes = notes ?? data['notes:' + url];
      const aiTitle = effectiveNotes?.notes?.title;
      if (snapshot) {
        const { meta, words } = snapshot;
        const resolvedTitle = meta.untitled && aiTitle ? aiTitle : meta.title;
        const nextSnapshot = resolvedTitle !== meta.title ? { ...snapshot, meta: { ...meta, title: resolvedTitle } } : snapshot;
        const info = { id: url, url, title: resolvedTitle, site: meta.siteName, favicon: meta.favicon, words, addedAt: item.added, preview: !!meta.preview };
        if (library) await library.put({ ...info, snapshot: nextSnapshot });
        else Object.assign(updates, { [savedKey(url)]: info, [bodyKey(url)]: nextSnapshot });
        if (previous) {
          stale.add(bookKey(url)).add(manifestKey(url)).add('bookMode:' + url).add('bookMap:' + url).add('bookProgress:' + url);
          for (const key of chapterKeys(url, previous)) stale.add(key);
        }
      } else if (aiTitle && article) {
        const storedSnapshot = library ? article.snapshot : await get(bodyKey(url));
        if (storedSnapshot?.meta?.untitled && article.title !== aiTitle) {
          const nextSnapshot = { ...storedSnapshot, meta: { ...storedSnapshot.meta, title: aiTitle } };
          if (library) await library.put({ ...article, title: aiTitle, snapshot: nextSnapshot });
          else Object.assign(updates, { [savedKey(url)]: { ...article, title: aiTitle }, [bodyKey(url)]: nextSnapshot });
        }
      }
    }
    await local.set(updates);
    await local.remove([...stale]);
    return true;
  }

  async function run() {
    const epoch = generation;
    const config = await get('librarySync');
    if (!config) return;
    const current = () => {
      if (epoch !== generation) throw new Error('Sync disconnected.');
    };
    try {
      const remote = await connect(config.server, config.code);
      const guard = obj => Object.fromEntries(Object.entries(obj).map(([key, fn]) => [key, (...args) => {
        current();
        return fn(...args);
      }]));
      const applied = await syncLibrary(guard(remote), guard(adapter));
      current();
      await local.set({ syncStatus: { at: Date.now() } });
      if (applied) changed();
    } catch (error) {
      if (epoch === generation && error.changed) changed();
      if (epoch === generation) await local.set({ syncStatus: { error: error.status || error.message === UPDATE_REQUIRED ? error.message : 'Sync paused. Spine will try again automatically.' } });
    }
  }

  // The reader debounces movement. Serialize writes here so a slow upload
  // can't overwrite a newer page or a close. Skip superseded queued pages.
  function publishPresence(payload) {
    const epoch = generation;
    const id = ++latestPresence;
    presence = presence.then(async () => {
      if (epoch !== generation || id !== latestPresence) return;
      const config = await get('librarySync');
      if (config && epoch === generation && id === latestPresence) {
        await pushPresence(config.server, config.code, payload);
      }
    }).catch(() => { /* Presence is best effort, independent of library sync. */ });
    return presence;
  }

  function schedule() {
    clearTimeout(timer);
    timer = setTimeout(() => void sync(), 1200);
  }
  function sync() {
    if (running) {
      schedule();
      return running;
    }
    running = run().finally(() => { running = null; });
    return running;
  }
  async function pair(input) {
    if (await get('librarySync')) throw new Error('Disconnect this device before pairing again.');
    const origin = await server();
    const endpoint = new URL(origin);
    if (endpoint.protocol !== 'https:' && !['localhost', '127.0.0.1'].includes(endpoint.hostname)) {
      throw new Error('Use an HTTPS server for library sync.');
    }
    const code = input?.trim() || await createCode(origin, (await get('shareKey'))?.trim());
    const remote = await connect(origin, code);
    await remote.read();
    generation++;
    await local.set({ librarySync: { server: origin, code }, syncEnabled: true });
    await sync();
  }
  async function disconnect() {
    generation++;
    clearTimeout(timer);
    await local.remove(['librarySync', 'syncEnabled', 'syncStatus']);
    const keys = local.getKeys ? await local.getKeys() : Object.keys(await local.get(null));
    await local.remove(keys.filter(key => key.startsWith('libraryBase:') || key.startsWith('libraryClocks:') || key.startsWith('removed:')));
  }
  async function capture(snapshot) {
    const url = syncURL(snapshot?.meta?.url);
    if (!url || !await get('syncEnabled')) return;
    const saved = await get(savedKey(url));
    if (!saved || (saved.preview && !snapshot.meta.preview)) {
      const { title, siteName, preview } = snapshot.meta;
      await local.set({
        [savedKey(url)]: { id: url, url, title, site: siteName, preview: !!preview, addedAt: saved?.addedAt ?? Date.now() },
        [bodyKey(url)]: snapshot,
      });
    }
    return sync();
  }
  // Accept the converter's { manifest, chapters } or separate arguments.
  async function captureBook(book, chapters = book.chapters) {
    const manifest = book.manifest ?? book;
    const url = syncURL(manifest.meta?.url);
    if (!url || (!library && !await get('syncEnabled'))) return;
    const previous = await get(manifestKey(url));
    const saved = await get(bookKey(url));
    const now = Date.now();
    const info = { ...bookInfo(manifest, saved?.addedAt ?? now), modifiedAt: now, manifestDirty: true };
    const updates = { [bookKey(url)]: info, [manifestKey(url)]: manifest };
    for (const { id, index } of manifest.chapters) {
      const chapter = Array.isArray(chapters) ? chapters[index] : chapters[id];
      updates[chapterKey(url, id)] = validateBookChapter(chapter, url, id);
    }
    if (book.bookMap) updates['bookMap:' + url] = validateBookMap(book.bookMap);
    if (!previous && manifest.meta.bookMode) updates['bookMode:' + url] = { value: manifest.meta.bookMode, at: now };
    if (library) await library.put({ ...info, manifest });
    await local.set(updates);
    const active = new Set(chapterKeys(url, manifest));
    const stale = chapterKeys(url, previous).filter(key => !active.has(key));
    if (previous) {
      const old = new Map(previous.chapters.map(ch => [ch.id, ch.fingerprint]));
      let changed = previous.chapters.length !== manifest.chapters.length;
      for (const [i, ch] of manifest.chapters.entries()) {
        if (previous.chapters[i]?.id !== ch.id) changed = true;
        if (!ch.fingerprint || old.get(ch.id) !== ch.fingerprint) {
          changed = true;
          stale.push(chapterNotesKey(url, ch.id));
        }
      }
      if (changed && !book.bookMap) stale.push('bookMap:' + url);
    }
    await local.remove([removedKey(url), ...stale]);
    return sync();
  }
  async function remove(url) {
    const paired = await get('syncEnabled');
    if (paired) await local.set({ [removedKey(url)]: Date.now() });
    await erase(url, await get(manifestKey(url)), paired);
    schedule();
  }
  async function updateTitle(rawUrl, title) {
    const url = syncURL(rawUrl);
    if (!url || !title || !await get('syncEnabled')) return;
    const saved = await get(savedKey(url));
    const snapshot = await get(bodyKey(url));
    if (!saved || !snapshot?.meta?.untitled || saved.title === title) return;
    await local.set({
      [savedKey(url)]: { ...saved, title },
      [bodyKey(url)]: { ...snapshot, meta: { ...snapshot.meta, title } },
    });
    schedule();
  }
  return { sync, schedule, pair, disconnect, capture, captureBook, remove, publishPresence, updateTitle };
}
