// Spine for iPhone keeps everything in the phone's own database for this site:
// the library of articles, and the reader's settings, notes and places, which
// the reader keeps through the same calls the extension makes to
// chrome.storage. A database rather than localStorage, which Safari caps at a
// few megabytes.
let highlights, onHighlights;
export function watchHighlights(update) {
  onHighlights = update;
  if (typeof BroadcastChannel === 'function') {
    highlights = new BroadcastChannel('spine-highlights');
    highlights.onmessage = event => update(event.data);
    return;
  }
  window.addEventListener('storage', event => {
    if (event.key === 'spine-highlights') update();
  });
}

function notifyHighlights(keys) {
  for (const key of keys) {
    if (!key.startsWith('highlights:')) continue;
    const url = address(key).key.slice('highlights:'.length);
    onHighlights?.(url);
    if (highlights) highlights.postMessage(url);
    else {
      try { localStorage.setItem('spine-highlights', crypto.randomUUID()); }
      catch { /* Storage may be disabled. The edit is already durable. */ }
    }
  }
}

const NAME = 'spine-app';
const stores = ['kv', 'books', 'bookChapters', 'bookMaps', 'bookNotes'];

// The sync adapter and the reader share a single copy of each chapter.
// Only AI notes need a chapter-specific key. Highlights belong to the
// whole book and carry a chapter ID on each stroke.
function address(key) {
  const chapter = /^(notes|highlights|marksAt|pos):(.+)#spine-chapter=(.+)$/.exec(key);
  if (chapter) {
    const [, field, url, id] = chapter;
    key = field === 'notes' ? 'bookChapterNotes:' + url + ':' + id : field + ':' + url;
  }
  const type = key.split(':', 1)[0];
  const store = { book: 'books', bookManifest: 'books', bookChapter: 'bookChapters',
    bookMap: 'bookMaps', bookChapterNotes: 'bookNotes' }[type] ?? 'kv';
  return { store, key };
}

let opened = null;
function database() {
  opened ??= new Promise((resolve, reject) => {
    const request = indexedDB.open(NAME, 2);
    request.onupgradeneeded = () => {
      const db = request.result;
      for (const name of stores) if (!db.objectStoreNames.contains(name)) db.createObjectStore(name);
      if (!db.objectStoreNames.contains('articles')) db.createObjectStore('articles', { keyPath: 'id' });
    };
    request.onsuccess = () => {
      request.result.onversionchange = () => {
        request.result.close();
        opened = null;
      };
      resolve(request.result);
    };
    request.onerror = () => reject(request.error);
  });
  return opened;
}

const result = request =>
  new Promise((resolve, reject) => {
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
  });
const finished = transaction =>
  new Promise((resolve, reject) => {
    transaction.oncomplete = () => resolve();
    transaction.onerror = () => reject(transaction.error);
    transaction.onabort = () => reject(transaction.error);
  });

// Every request in a transaction is made at once, before any await, so Safari
// never closes the transaction under them.
async function inStore(name, mode, work) {
  const transaction = (await database()).transaction(name, mode);
  const answer = work(transaction.objectStore(name));
  await finished(transaction);
  return answer;
}

// One area of chrome.storage, as the reader uses it: get with a key, a list
// of keys, an object of defaults or nothing for everything; set; remove; clear.
export function area(name) {
  const prefix = `${name}:`;
  const range = () => IDBKeyRange.bound(prefix, `${prefix}￿`);
  async function entries(keys, mode, operation) {
    if (!keys.length) return [];
    const addresses = keys.map(address);
    const db = await database();
    const tx = db.transaction([...new Set(addresses.map(a => a.store))], mode);
    const done = finished(tx);
    const requests = addresses.map(({ store, key }, i) => result(operation(tx.objectStore(store), prefix + key, keys[i])));
    const [values] = await Promise.all([Promise.all(requests), done]);
    return values;
  }
  async function getKeys() {
    const keys = await Promise.all(stores.map(store =>
      inStore(store, 'readonly', table => result(table.getAllKeys(range())))));
    return keys.flat().map(key => key.slice(prefix.length));
  }
  return {
    getKeys,
    async updateHighlights(marks, clock, update) {
      // One transaction keeps the read and write atomic even in browsers
      // without Web Locks. Queue the writes in the final read callback.
      let changed = false;
      await inStore('kv', 'readwrite', store => {
        const items = store.get(prefix + marks);
        const time = store.get(prefix + clock);
        time.onsuccess = () => {
          const next = update(items.result, time.result);
          if (!next) return;
          changed = true;
          store.put(next[marks], prefix + marks);
          if (clock in next) store.put(next[clock], prefix + clock);
        };
      });
      if (changed) notifyHighlights([marks]);
      return changed;
    },
    async get(keys = null) {
      const defaults = keys && typeof keys === 'object' && !Array.isArray(keys) ? keys : {};
      const names = keys == null ? await getKeys() : typeof keys === 'string' ? [keys] : Array.isArray(keys) ? keys : Object.keys(keys);
      const found = { ...defaults };
      const values = await entries(names, 'readonly', (store, key) => store.get(key));
      names.forEach((key, at) => {
        if (values[at] !== undefined) found[key] = values[at];
      });
      return found;
    },
    async set(items) {
      const keys = Object.keys(items).filter(key => items[key] !== undefined);
      await entries(keys, 'readwrite', (store, key, original) => store.put(items[original], key));
      notifyHighlights(keys);
    },
    async remove(keys) {
      await entries([keys].flat(), 'readwrite', (store, key) => store.delete(key));
      notifyHighlights([keys].flat());
    },
    async clear() {
      await Promise.all(stores.map(store => inStore(store, 'readwrite', table => table.delete(range()))));
    },
  };
}

// The library: each article as Spine first found it, so it opens again
// without the network, laid out the same way and fitting its notes.
export const library = {
  async list() {
    const all = await inStore('articles', 'readonly', store => result(store.getAll()));
    return (await all).sort((a, b) => (b.addedAt ?? 0) - (a.addedAt ?? 0));
  },
  async books() {
    // Listing covers should never load chapter bodies or analysis.
    const range = IDBKeyRange.bound('local:book:', 'local:book:￿');
    return inStore('books', 'readonly', store => result(store.getAll(range)));
  },
  async saveBookPosition(id, position, lens) {
    // A sync or another tab may have updated other chapters since opening.
    await inStore('kv', 'readwrite', store => {
      const key = 'local:bookProgress:' + id;
      const request = store.get(key);
      request.onsuccess = () => {
        const { chapter, ratio, at } = position;
        const progress = request.result ?? {};
        progress[chapter] = { ratio, lens, finished: ratio > 0.985, at };
        store.put(progress, key);
        store.put(position, 'local:pos:' + id);
      };
    });
  },
  async get(id) {
    return (await inStore('articles', 'readonly', store => result(store.get(id)))) ?? null;
  },
  async put(article) {
    // browserSync writes book, manifest and chapter keys in one area.set.
    if (article.kind === 'book') return;
    await inStore('articles', 'readwrite', store => store.put(article));
  },
  async remove(id) {
    await inStore('articles', 'readwrite', store => store.delete(id));
  },
};
