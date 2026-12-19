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

export function validateBookMap(bookMap) {
  if (bookMap?.v !== 1 || !object(bookMap.synthesis) || !object(bookMap.chapters) ||
      !Object.entries(bookMap.chapters).every(([id, digest]) => chapterID(id) && object(digest))) {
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
