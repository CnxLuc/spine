import { squash, syncURL } from './article-text.js';

const object = value => value !== null && typeof value === 'object' && !Array.isArray(value);
const text = value => typeof value === 'string' && value.trim() !== '';
const chapterID = value => text(value) && !/[:\s]/.test(value) && !Object.hasOwn(Object.prototype, value);

export const isValidBlobID = id => typeof id === 'string' && /^[0-9a-f]{32}$/.test(id);
export const isBookEntry = entry => entry?.kind === 'book';

// Intake builds URLs synchronously in Node. Browser callers can await the
// same helper using Web Crypto, without bundling node:crypto in the readers.
export function bookURL(title, byline, sourceFormat) {
  const normalize = value => squash(value).normalize('NFKC').toLowerCase();
  const name = normalize(title);
  const slug = name.replace(/[^a-z0-9]+/g, '-').slice(0, 64).replace(/^-|-$/g, '') || 'book';
  const input = JSON.stringify([name, normalize(byline), sourceFormat]);
  const prefix = 'https://read-with-spine.vercel.app/books/' + slug + '-';
  const nodeCrypto = globalThis.process?.getBuiltinModule?.('node:crypto');
  if (nodeCrypto) return prefix + nodeCrypto.createHash('sha256').update(input).digest('hex').slice(0, 16);
  return crypto.subtle.digest('SHA-256', new TextEncoder().encode(input)).then(bytes =>
    prefix + Array.from(new Uint8Array(bytes, 0, 8), b => b.toString(16).padStart(2, '0')).join(''));
}

// Only ordered chapter identities and text determine whether a synthesis
// can travel to a new manifest. Blob IDs change even on identical reimports.
export async function manifestFingerprint(manifest) {
  if (!manifest.chapters.every(ch => text(ch.fingerprint))) return undefined;
  const input = JSON.stringify(manifest.chapters.map(ch => [ch.id, ch.fingerprint]));
  const hash = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(input));
  return Array.from(new Uint8Array(hash, 0, 8), b => b.toString(16).padStart(2, '0')).join('');
}

export function validateBookManifest(manifest, expectedUrl) {
  if (!isBookEntry(manifest) || manifest.v !== 1 || !expectedUrl || syncURL(expectedUrl) !== expectedUrl ||
      manifest.meta?.url !== expectedUrl || !Array.isArray(manifest.chapters) || !manifest.chapters.length) {
    throw new Error('Invalid book manifest.');
  }
  const ids = new Set();
  for (const [index, chapter] of manifest.chapters.entries()) {
    if (!chapterID(chapter?.id) || ids.has(chapter.id) || chapter.index !== index || !text(chapter.title) ||
        !Number.isSafeInteger(chapter.words) || chapter.words < 0 || !isValidBlobID(chapter.body)) {
      throw new Error('Invalid book manifest chapter.');
    }
    ids.add(chapter.id);
  }
  return manifest;
}

export function validateBookChapter(chapter, expectedUrl, expectedChapterId) {
  if (chapter?.v !== 1 || !expectedUrl || chapter.bookUrl !== expectedUrl ||
      !chapterID(expectedChapterId) || chapter.chapterId !== expectedChapterId ||
      !Array.isArray(chapter.blocks) || !chapter.blocks.length || !chapter.blocks.every(b => typeof b === 'string') ||
      (chapter.footnotes !== undefined && (!object(chapter.footnotes) ||
        !Object.values(chapter.footnotes).every(note => object(note) && typeof note.label === 'string' && typeof note.text === 'string')))) {
    throw new Error('Invalid book chapter.');
  }
  return chapter;
}

const string = value => typeof value === 'string';
const list = (value, valid) => Array.isArray(value) && value.every(valid);
const strings = value => list(value, string);
const readingPath = path => object(path) && Number.isSafeInteger(path.minutes) && string(path.note) &&
  (path.chapters === undefined || strings(path.chapters));
const section = (value, heading) => object(value) && string(value[heading]) && string(value.summary) && strings(value.chapters);

function validDigest([id, digest]) {
  return chapterID(id) && object(digest) && digest.chapterId === id &&
    ['summary', 'role', 'recommendedLens', 'recommendedWhy'].every(key => string(digest[key])) &&
    strings(digest.keyClaims) &&
    list(digest.keyTerms, entry => object(entry) && string(entry.term) && string(entry.definition)) &&
    list(digest.callbacks, entry => object(entry) && chapterID(entry.chapterId) && string(entry.note));
}

export function validateBookMap(bookMap) {
  const synthesis = bookMap?.synthesis;
  if (bookMap?.v !== 1 || !text(bookMap.model) || !Number.isFinite(bookMap.createdAt) ||
      !object(synthesis) || !['nonfiction', 'fiction'].includes(synthesis.bookMode) ||
      !text(synthesis.thesis) || !text(synthesis.arc) ||
      !readingPath(synthesis.readingPaths?.fastPath) || !readingPath(synthesis.readingPaths?.deepPath) ||
      !list(synthesis.coreConcepts, value => section(value, 'name')) || !strings(synthesis.tensionsAndLimits) ||
      !list(synthesis.parts, value => section(value, 'title')) ||
      !object(bookMap.chapters) || !Object.entries(bookMap.chapters).every(validDigest)) {
    throw new Error('Invalid book map.');
  }
  return bookMap;
}

export function normalizeMark(mark) {
  if (mark.removed) return { removed: true, at: mark.at };
  const result = { color: mark.color, parts: mark.parts, at: mark.at };
  if (mark.removed === false) result.removed = false;
  if (typeof mark.note === 'string' && mark.note.trim()) result.note = mark.note.trim().slice(0, 4000);
  if (chapterID(mark.chapter)) result.chapter = mark.chapter;
  if (typeof mark.quote === 'string' && mark.quote) result.quote = mark.quote.slice(0, 1000);
  return result;
}

export function computeBookRatio(chapters, chapterIndex, chapterRatio) {
  let total = 0, read = 0;
  const ratio = Math.max(0, Math.min(1, Number(chapterRatio) || 0));
  for (const [index, chapter] of chapters.entries()) {
    const words = Math.max(0, Number(chapter.words) || 0);
    total += words;
    if (index < chapterIndex) read += words;
    else if (index === chapterIndex) read += words * ratio;
  }
  return total ? read / total : 0;
}
