// The reader's preferences, kept in the browser's synced storage so they follow
// the reader between machines. The API key and saved notes live in local
// storage instead, and only the background worker reads the key.

import { highlightURL, persistHighlights } from '../shared/highlight-storage.js';
import { DEFAULT_WPM, emptyProfile, estimateReadingSpeed, recordSample, resetProfile, sanitizeProfile } from '../shared/reading-speed.js';
import { persistReadingSpeed } from '../shared/reading-speed-storage.js';

// A shared page has no extension behind it, so there everything stays in the
// browser's storage for that page's site.
const PAGE = 'spine:';
const pageStorage = {
  async get(keys) {
    const names =
      keys == null
        ? Object.keys(localStorage).flatMap(name => (name.startsWith(PAGE) ? [name.slice(PAGE.length)] : []))
        : [keys].flat();
    const found = {};
    for (const name of names) {
      const value = localStorage.getItem(PAGE + name);
      if (value !== null) found[name] = JSON.parse(value);
    }
    return found;
  },
  async set(values) {
    for (const [name, value] of Object.entries(values)) localStorage.setItem(PAGE + name, JSON.stringify(value));
  },
  async remove(keys) {
    for (const name of [keys].flat()) localStorage.removeItem(PAGE + name);
  },
};
const storage = area => globalThis.chrome?.storage?.[area] ?? pageStorage;
// Content scripts on different sites cannot share a Web Lock, so in the
// extension the worker makes the edits that need one. The web app's own storage
// (the only one with updateHighlights) and a shared page's are edited in place.
const throughWorker = local => Boolean(globalThis.chrome?.runtime?.id) && local !== pageStorage && !local.updateHighlights;

export const DEFAULTS = {
  theme: 'auto', // auto, paper, white, sepia, dusk, night
  font: 'newsreader', // newsreader, charter, sans
  size: 20,
  width: 'medium', // narrow, medium, wide
  leading: 'normal', // compact, normal, airy
  lens: 'skim', // read, skim, supercut, outline
  emphasis: true, // key sentences turn the accent color while scrolling
  bridges: true, // a short line in the author's voice inside folded text
  regroup: true, // offer other ways to group lists
  cards: false, // chunky lists as cards you slide through
  rail: true, // the outline beside the text on wide screens
  learnReadingSpeed: true, // reading times follow the reader's own pace
  autoRead: true, // ask Claude for notes as soon as Spine opens
  minWords: 500, // don't ask for notes on articles shorter than this
  askAbove: 1, // ask first when an article would cost more than this many dollars; null never asks
  shareFrom: '', // the name people see on links you send; empty leaves it out
  obsidianVault: '',
  obsidianFolder: 'Clippings',
};

export async function loadSettings() {
  try {
    const stored = await storage('sync').get(Object.keys(DEFAULTS));
    return { ...DEFAULTS, ...stored };
  } catch {
    return { ...DEFAULTS };
  }
}

export async function saveSettings(changes) {
  try {
    await storage('sync').set(changes);
  } catch {
    // Storage can be unavailable; the choice still holds for this visit.
  }
}

// Whether the reader has agreed to Spine sending article text to Claude. Asked
// once, before the first article goes anywhere; version it if what Spine sends
// ever changes, so the reader is asked again.
const CONSENT_VERSION = 1;
export async function hasConsent() {
  try {
    const { consent } = await storage('local').get('consent');
    return consent?.version === CONSENT_VERSION;
  } catch {
    return false;
  }
}
export async function giveConsent() {
  await storage('local').set({ consent: { version: CONSENT_VERSION, at: Date.now() } });
}
export async function withdrawConsent() {
  await storage('local').remove('consent');
}

// Saved notes, keyed by the article's address. Old entries are dropped so the
// store stays small.
const NOTES_PREFIX = 'notes:';
const POSITION_PREFIX = 'pos:';
const KEEP = 400;

export async function loadNotes(url) {
  try {
    const key = NOTES_PREFIX + url;
    return (await storage('local').get(key))[key] ?? null;
  } catch {
    return null;
  }
}

export async function saveNotes(url, notes) {
  try {
    await storage('local').set({ [NOTES_PREFIX + url]: { ...notes, savedAt: Date.now() } });
    const local = storage('local');
    const all = local.getKeys ? await local.get((await local.getKeys()).filter(k => k.startsWith(NOTES_PREFIX))) : await local.get(null);
    const saved = Object.entries(all)
      .filter(([key]) => key.startsWith(NOTES_PREFIX))
      .sort(([, a], [, b]) => (b.savedAt ?? 0) - (a.savedAt ?? 0));
    const stale = saved.slice(KEEP).map(([key]) => key);
    if (stale.length) await storage('local').remove(stale);
  } catch (error) {
    console.warn('Spine couldn’t save notes', error);
  }
}

// Incognito tabs share extension storage. Keep their highlights and progress
// in the tab so they can't update an existing article on another device.
const privateEdits = new Map();
const incognito = () => globalThis.chrome?.extension?.inIncognitoContext;

// Personal highlights belong to the article, independent of the notes cache.
export async function loadHighlights(url) {
  const key = 'highlights:' + highlightURL(url);
  if (incognito()) return privateEdits.get(key) ?? [];
  return (await storage('local').get(key))[key] ?? [];
}

export async function saveHighlights(url, items, delta) {
  const key = 'highlights:' + highlightURL(url);
  if (incognito()) return void privateEdits.set(key, items);
  const local = storage('local');
  let changed = true;
  if (!throughWorker(local)) changed = await persistHighlights(local, url, items, delta);
  else {
    const result = await chrome.runtime.sendMessage({ type: 'spine:save-highlights', url, delta, items: delta ? undefined : items });
    if (!result?.ok) throw new Error('Could not save highlights.');
    changed = result.changed !== false;
  }
  if (changed) requestSync(url);
}

function requestSync(url = '') {
  if (!url.startsWith('share:')) globalThis.chrome?.runtime?.sendMessage({ type: 'spine:sync-edit' }).catch(() => {});
}

export async function loadPosition(url) {
  try {
    const key = POSITION_PREFIX + url;
    if (incognito()) return privateEdits.get(key) ?? null;
    return (await storage('local').get(key))[key] ?? null;
  } catch {
    return null;
  }
}

export async function savePosition(url, position) {
  try {
    if (incognito()) return void privateEdits.set(POSITION_PREFIX + url, position);
    await storage('local').set({ [POSITION_PREFIX + url]: { ...position, at: Date.now() } });
    requestSync(url);
  } catch {
    // Not worth interrupting reading for.
  }
}

// How fast this reader reads, learned from short stretches of reading. A private
// tab starts from nothing and leaves nothing behind.
export async function loadReadingSpeed() {
  if (incognito()) return emptyProfile();
  try {
    return sanitizeProfile((await storage('local').get('readingSpeed')).readingSpeed);
  } catch {
    return emptyProfile();
  }
}

// Both answer with the profile as stored, or null when nothing was saved.
export const saveReadingSample = sample =>
  editReadingSpeed({ type: 'spine:save-reading-sample', sample }, latest => recordSample(latest, sample));
export const resetReadingSpeed = () => editReadingSpeed({ type: 'spine:reset-reading-speed' }, () => resetProfile());

async function editReadingSpeed(message, update) {
  if (incognito()) return null;
  try {
    const local = storage('local');
    if (throughWorker(local)) {
      const result = await chrome.runtime.sendMessage(message);
      return result?.ok ? result.profile : null;
    }
    const profile = await persistReadingSpeed(local, update);
    requestSync();
    return profile;
  } catch {
    // Not worth interrupting reading for.
    return null;
  }
}

// The learned pace in a line, for the settings page and the web app's settings.
export function describeReadingSpeed(profile, learning) {
  const { personalized, roundedAccountWpm, totalSeconds, sampleCount } = estimateReadingSpeed(profile);
  const text = !learning
    ? `Using the standard ${DEFAULT_WPM} words/min.`
    : !personalized
      ? `Learning as you read (starting at ${DEFAULT_WPM} words/min).`
      : `About ${roundedAccountWpm} words/min, learned from ${Math.max(1, Math.round(totalSeconds / 60))} min of reading.`;
  return { text, canReset: sampleCount > 0 };
}
