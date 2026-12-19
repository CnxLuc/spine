// All three readers speak the same protocol. Each keeps the last index entry
// it applied alongside its local article. Comparing against that entry tells
// an offline deletion apart from a highlight this device has never seen.
import { fingerprint } from '../content/text.js';
import { syncURL } from '../../share/lib/article-text.js';
export { syncURL };

// Swift dictionaries may come back in a different key order.
function same(a, b) {
  if (a === b) return true;
  if (!a || !b || typeof a !== 'object' || typeof b !== 'object') return false;
  const keys = Object.keys(a);
  return keys.length === Object.keys(b).length && keys.every(key => same(a[key], b[key]));
}
const id = () => crypto.randomUUID().replaceAll('-', '');
const partsKey = parts => parts.map(({ n, frag, start, end, hash }) => [n, frag, start, end, hash]);
const markID = item => item.id || 'legacy-' + fingerprint(JSON.stringify(partsKey(item.parts)));
const alive = item => item && !item.removed;
const latest = (a, b) => !a || b?.at > a.at ? b : a;
const visible = marks => Object.entries(marks).filter(([, m]) => alive(m)).map(([id, m]) => ({ ...m, id }));

function mergeMarks(row, remote) {
  const known = row.base?.marks ?? {};
  const marks = { ...remote };
  const present = new Set();
  for (const mark of row.highlights) {
    const key = markID(mark);
    present.add(key);
    if (known[key]?.color === mark.color && !known[key].removed) continue;
    marks[key] = latest(marks[key], { color: mark.color, parts: mark.parts, at: mark.at ?? row.added });
  }
  for (const [key, mark] of Object.entries(known)) {
    if (!mark.removed && !present.has(key)) {
      marks[key] = latest(marks[key], { removed: true, at: row.marksAt || Date.now() });
    }
  }
  return marks;
}

function merge(row, other, upload) {
  if (row.removed) {
    if (other && (other.removed || other.added) >= row.removed) return other;
    return { removed: row.removed };
  }
  if (other?.removed && (row.added <= other.removed || row.base?.body)) return other;
  const current = alive(other) ? other : null;
  // Missed both a deletion and a re-add while offline. The old copy's
  // progress and offline highlights belong to a different save.
  if (current && row.base?.body && current.body !== row.base.body && current.added > row.base.added) return current;
  // A short preview must never replace a subscriber's complete copy.
  const replace = !current || (current.preview && !row.preview);
  const item = {
    added: current?.added ?? row.added,
    body: replace ? upload() : current.body,
    preview: replace ? row.preview : current.preview,
    marks: mergeMarks(row, current?.marks ?? {}),
    position: latest(current?.position, row.position) ?? null,
  };
  return item;
}

// scan gives metadata only. Body reads and writes happen once per new piece.
// A changed revision means the reader edited the piece during the request.
// Keep that edit on disk and reconcile it on the next pass.
export async function syncLibrary(remote, local, initial = null) {
  const uploads = new Map();
  const rows = new Map();
  for (const row of await local.scan()) {
    const url = syncURL(row.url);
    if (url && (!rows.has(url) || !row.removed)) rows.set(url, row);
  }
  for (let attempt = 0; attempt < 4; attempt++) {
    const { value, version } = attempt === 0 && initial ? initial : await remote.read();
    if (value.v !== 1 || !value.items || Array.isArray(value.items)) throw new Error('Update Spine before syncing this library.');
    const next = { ...value.items };
    const retired = [];
    const failed = new Set();
    for (const [url, row] of rows) {
      const before = value.items[url];
      if (!before && row.base?.body) throw new Error('The library index is missing. Your local copy is safe.');
      const item = merge(row, before, () => uploads.get(url) || id());
      if (item.body && item.body !== before?.body && !uploads.has(url)) {
        const snapshot = await local.read(row);
        if (!Array.isArray(snapshot?.blocks) || !snapshot.blocks.length) {
          failed.add(url);
          continue;
        }
        try {
          await remote.write(item.body, { ...snapshot, meta: { ...snapshot.meta, url } });
          uploads.set(url, item.body);
        } catch (error) {
          if (error.status !== 413) throw error;
          failed.add(url);
          continue;
        }
      }
      if (before?.body && before.body !== item.body) retired.push(before.body);
      next[url] = item;
    }
    if (!same(next, value.items)) {
      try {
        await remote.write('index', { v: 1, items: next }, version);
      } catch (error) {
        if (error.status === 409) continue;
        throw error;
      }
    }
    // An interrupted or concurrent write can leave a body without a reference.
    // Only retire a previous body after the index change has been accepted.
    for (const [url, name] of uploads) if (next[url]?.body !== name) retired.push(name);
    for (const name of retired) await remote.remove(name).catch(() => {});
    let changed = false;
    for (const [url, item] of Object.entries(next)) {
      const row = rows.get(url);
      if (failed.has(url) || (!row && item.removed)) continue;
      if (syncURL(url) !== url || (alive(item) && !/^[0-9a-f]{32}$/.test(item.body))) throw new Error('Invalid library entry.');
      if (row && same(row.base, item)) continue;
      let snapshot = null;
      if (alive(item) && item.body !== row?.base?.body && item.body !== uploads.get(url)) {
        snapshot = (await remote.read(item.body)).value;
        if (snapshot.meta?.url !== url || !Array.isArray(snapshot.blocks) || !snapshot.blocks.every(b => typeof b === 'string')) {
          throw new Error('Invalid saved article.');
        }
      }
      const highlights = alive(item) ? visible(item.marks) : [];
      const applied = await local.apply({ url, item, snapshot, highlights, expected: row?.revision ?? null, localURL: row?.url ?? url });
      changed ||= applied;
    }
    if (failed.size) throw Object.assign(new Error("Some articles were too large or couldn’t be read. Other changes synced."), { status: 413 });
    return changed;
  }
  throw new Error('Another device is still syncing. Spine will try again.');
}
