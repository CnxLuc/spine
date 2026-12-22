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
export function withHighlightLock(url, work) {
  const name = 'spine-highlights:' + url;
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
      return { [marks]: latest.map(mark => {
        const quote = !mark.quote && delta.quotes[markID(mark)];
        return quote ? { ...mark, quote } : mark;
      }), [clock]: at };
    } else if (chapter) {
      updated = [...latest.filter(mark => mark.chapter !== chapter), ...items.filter(mark => mark.chapter === chapter)];
    } else updated = items;
    return { [marks]: updated, [clock]: Math.max(Date.now(), at + 1) };
  }
  return withHighlightLock(url, async () => {
    if (local.updateHighlights) return local.updateHighlights(marks, clock, update);
    const data = await local.get([marks, clock]);
    await local.set(update(data[marks], data[clock]));
  });
}
