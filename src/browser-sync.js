// One owner for sync per browser profile (the worker) or installed web app.
// The normal reader still saves locally first, including while offline.
import { syncLibrary, syncURL } from './shared/library-sync.js';
import { connect, createCode } from './shared/sync-transport.js';
import { SHARE_SERVER } from './shares.js';

const savedKey = url => 'shelf:' + url;
const bodyKey = url => 'piece:' + url;
const baseKey = url => 'libraryBase:' + url;
const removedKey = url => 'removed:' + url;

export function browserSync(local, library = null, changed = () => {}) {
  let running;
  let timer;
  let generation = 0;
  const server = async () => {
    if (library) return location.origin;
    const { shareServer } = await local.get('shareServer');
    return (shareServer?.trim() || SHARE_SERVER).replace(/\/+$/, '');
  };
  const get = async key => (await local.get(key))[key];
  const fields = url => [baseKey(url), 'pos:' + url, 'highlights:' + url, 'marksAt:' + url, removedKey(url)];
  function entry(url, article, data) {
    const removed = data[removedKey(url)];
    const position = data['pos:' + url] ?? null;
    const marksAt = data['marksAt:' + url] || 0;
    if (!article && !removed) return null;
    const revision = [article?.addedAt, position?.at, marksAt, removed].join('/');
    if (!article) return { url, removed, revision };
    return {
      url, revision, position, marksAt, added: article.addedAt,
      preview: Boolean(article.snapshot?.meta.preview ?? article.preview),
      base: data[baseKey(url)], highlights: data['highlights:' + url] ?? [],
    };
  }
  const adapter = {
    async scan() {
      const keys = local.getKeys ? await local.getKeys() : Object.keys(await local.get(null));
      const shelf = keys.filter(k => k.startsWith('shelf:'));
      const articles = library ? await library.list() : Object.values(await local.get(shelf));
      const byURL = new Map(articles.map(a => [a.id, a]));
      for (const key of keys) if (key.startsWith('removed:') && !byURL.has(key.slice(8))) byURL.set(key.slice(8), null);
      const data = await local.get([...byURL.keys()].flatMap(fields));
      return [...byURL].map(([url, a]) => entry(url, a, data)).filter(Boolean);
    },
    async read({ url }) {
      return library ? (await library.get(url))?.snapshot : get(bodyKey(url));
    },
    async apply({ url, item, snapshot, highlights, expected }) {
      const article = library ? await library.get(url) : await get(savedKey(url));
      const data = await local.get(fields(url));
      if ((entry(url, article, data)?.revision ?? null) !== expected) return false;
      if (item.removed) {
        if (library) await library.remove(url);
        await local.remove([...fields(url), savedKey(url), bodyKey(url)]);
        return true;
      }
      const updates = { [baseKey(url)]: item, ['highlights:' + url]: highlights };
      if (item.position || snapshot) updates['pos:' + url] = item.position ?? null;
      if (snapshot) {
        const { meta, words } = snapshot;
        const info = { id: url, url, title: meta.title, site: meta.siteName, favicon: meta.favicon, words, addedAt: item.added, preview: !!meta.preview };
        if (library) await library.put({ ...info, snapshot });
        else Object.assign(updates, { [savedKey(url)]: info, [bodyKey(url)]: snapshot });
      }
      await local.set(updates);
      if (data[removedKey(url)]) await local.remove(removedKey(url));
      return true;
    },
  };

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
      if (epoch === generation) await local.set({ syncStatus: { error: error.status ? error.message : 'Sync paused. Spine will try again automatically.' } });
    }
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
    await local.remove(keys.filter(key => key.startsWith('libraryBase:') || key.startsWith('removed:')));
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
  async function remove(url) {
    if (await get('syncEnabled')) await local.set({ [removedKey(url)]: Date.now() });
    if (library) await library.remove(url);
    await local.remove([savedKey(url), bodyKey(url), baseKey(url), 'pos:' + url, 'highlights:' + url, 'marksAt:' + url]);
    schedule();
  }
  return { sync, schedule, pair, disconnect, capture, remove };
}
