import { fingerprint } from '../content/text.js';

export const highlightURL = key => key.replace(/#spine-chapter=.+$/, '');
export function markID(item) {
  if (item.id) return item.id;
  const parts = item.parts.map(({ n, frag, start, end, hash }) => [n, frag, start, end, hash]);
  return 'legacy-' + fingerprint((item.chapter ?? '') + JSON.stringify(parts));
}

// Serialize edits with the sync adapter's revision check and apply. The
// extension routes all edits through its worker. Web Locks span app tabs.
const pending = new Map();
export const withHighlightLock = (url, work) => withLock('spine-highlights:' + url, work);
export function withLock(name, work) {
  if (globalThis.navigator?.locks) return navigator.locks.request(name, work);
  const previous = pending.get(name) ?? Promise.resolve();
  const next = previous.catch(() => {}).then(work).finally(() => {
    if (pending.get(name) === next) pending.delete(name);
  });
  pending.set(name, next);
  return next;
}

export function persistHighlights(local, key, items, delta) {
  const url = highlightURL(key);
  const chapter = key.slice(url.length + '#spine-chapter='.length);
  const marks = 'highlights:' + url;
  const clock = 'marksAt:' + url;
  function update(latest = [], at = 0) {
    let updated;
    if (delta?.action === 'remove') {
      updated = latest.filter(mark => markID(mark) !== delta.id);
    } else if (delta?.action === 'upsert') {
      const index = latest.findIndex(mark => markID(mark) === delta.item.id);
      updated = latest.slice();
      updated[index < 0 ? updated.length : index] = delta.item;
    } else if (delta?.action === 'quote') {
      // Filling in a quote isn't an edit. Leave the clock alone, and never
      // bring back a highlight that another tab has removed.
      let changed = false;
      const quotes = delta.quotes;
      const next = latest.map(mark => {
        const id = markID(mark);
        const quote = !mark.quote && quotes && Object.hasOwn(quotes, id) && typeof quotes[id] === 'string' && quotes[id];
        if (!quote) return mark;
        changed = true;
        return { ...mark, quote };
      });
      return changed ? { [marks]: next } : null;
    } else if (chapter) {
      updated = [...latest.filter(mark => mark.chapter !== chapter), ...items.filter(mark => mark.chapter === chapter)];
    } else updated = items;
    return { [marks]: updated, [clock]: Math.max(Date.now(), at + 1) };
  }
  return withHighlightLock(url, async () => {
    if (local.updateHighlights) return local.updateHighlights(marks, clock, update);
    const data = await local.get([marks, clock]);
    const next = update(data[marks], data[clock]);
    if (next) await local.set(next);
    return Boolean(next);
  });
}
