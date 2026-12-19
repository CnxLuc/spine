// The same two passes run in a reader or at intake. ask accepts the reader's
// (kind, payload, onText, signal) and returns { json, model } or parsed JSON.
import { cleanBlocks } from '../../share/lib/intake-blocks.js';
import { checkBookDigests, checkBookMap, checkBookRecap } from '../content/notes.js';
import { splitSentences, squash, wordCount } from '../content/text.js';
import { recapExcerpt, sampleChapter } from './prompts.js';

async function request(ask, signal, kind, payload) {
  signal?.throwIfAborted();
  const reply = await ask(kind, payload, null, signal);
  signal?.throwIfAborted();
  const value = reply?.json ?? reply?.text ?? reply;
  return { json: typeof value === 'string' ? JSON.parse(value) : value, model: reply?.model };
}

function chapterText(chapter) {
  if (typeof chapter.text === 'string') return chapter.text;
  return (chapter.blocks ?? []).flatMap(html => cleanBlocks(html))
    .map(({ tag, text }) => (/^h[1-6]$/.test(tag) ? '## ' : '') + text.trim())
    .filter(Boolean).join('\n\n');
}

function targetsFor(toc, chapters) {
  const byId = Array.isArray(chapters)
    ? new Map(chapters.map(ch => [ch.chapterId ?? ch.id, ch]))
    : chapters instanceof Map ? chapters : new Map(Object.entries(chapters));
  const targets = [];
  for (const { id, title, matter, words } of toc) {
    const chapter = byId.get(id);
    if (matter === 'back' && /^(?:copyright|index|bibliography|references|works cited)\s*$/i.test(title.trim())) continue;
    const text = chapter ? chapterText(chapter) : '';
    const length = words || chapter?.words || wordCount(text);
    if (!chapter && matter === 'back' && !words) throw new Error(`Missing chapter text for ${title || id}.`);
    if (matter === 'back' && length < 150 && !/^(?:appendix|afterword|epilogue)\b/i.test(title)) continue;
    if (!text.trim()) throw new Error(`Missing chapter text for ${title || id}.`);
    targets.push({ chapterId: id, title, words: length, text: sampleChapter(text) });
  }
  if (!targets.length) throw new Error('No chapters to map.');
  return targets;
}

function* batches(targets, fiction) {
  let batch = [];
  let words = 0;
  for (const chapter of targets) {
    // A fiction digest may become the basis of a spoiler-bounded recap.
    if (batch.length && (fiction || batch.length === 3 || batch[0].words > 5000
      || chapter.words > 5000 || words + chapter.words > 12000)) {
      yield batch;
      batch = [];
      words = 0;
    }
    batch.push(chapter);
    words += chapter.words;
  }
  if (batch.length) yield batch;
}

function shorten(text, words) {
  const clean = squash(text);
  if (wordCount(clean) <= words && clean.length <= 10 * words) return clean;
  const prefix = clean.split(' ', words).join(' ');
  if (prefix.length > 10 * words) return prefix.slice(0, 10 * words).replace(/\s+\S*$/, '') + '…';
  return prefix + '…';
}

function firstSentence(text, lang) {
  return splitSentences(text, lang)[0]?.text ?? text;
}

export async function runBookMap({ manifest, chapters, ask, onProgress, signal }) {
  signal?.throwIfAborted();
  const { title, byline, subtitle, published, lang, words, bookMode } = manifest.meta;
  const meta = { title, byline, subtitle, published, lang, words, bookMode };
  const toc = manifest.chapters.map(({ id, index, title, part, matter, words }) =>
    ({ id, index, title, part, matter, words }));
  const targets = targetsFor(toc, chapters);
  const ids = targets.map(ch => ch.chapterId);
  const fiction = bookMode === 'fiction';
  const digests = [];
  const priorSummaries = [];
  let model = '';
  const progress = (stage, partialMap) => onProgress?.({
    stage, completedChapters: digests.length, totalChapters: targets.length,
    partialMap: partialMap ?? { chapters: Object.fromEntries(digests.map(d => [d.chapterId, d])) },
  });

  async function digest(batch) {
    const contents = fiction ? toc.slice(0, toc.findIndex(c => c.id === batch[0].chapterId) + 1) : toc;
    const reply = await request(ask, signal, 'book-digest', {
      meta, toc: contents, priorSummaries: [...priorSummaries], chapters: batch,
    });
    model = reply.model || model;
    return checkBookDigests(reply.json, ids);
  }

  progress('digest');
  for (const batch of batches(targets, fiction)) {
    const checked = await digest(batch);
    for (const chapter of batch) {
      signal?.throwIfAborted();
      const matches = d => d.chapterId === chapter.chapterId;
      // Repair only the missing target. Never let an extra ID from a reply
      // pre-fill a later chapter or overwrite one already checked.
      const item = checked.find(matches) ?? (await digest([chapter])).find(matches);
      if (!item) throw new Error(`No usable digest for ${chapter.title || chapter.chapterId}.`);
      digests.push(item);
      priorSummaries.push({
        chapterId: item.chapterId,
        summary: shorten(firstSentence(item.summary, lang), 55),
        keyTerms: item.keyTerms.slice(0, 5),
      });
      progress('digest');
    }
  }
  progress('synthesis');
  const reply = await request(ask, signal, 'book-map', { meta, toc, digests });
  const synthesis = checkBookMap(reply.json, ids);
  if (!synthesis) throw new Error('The book map came back incomplete.');
  const bookMap = {
    v: 1, model: reply.model || model, createdAt: Date.now(), synthesis,
    chapters: Object.fromEntries(digests.map(d => [d.chapterId, d])),
  };
  progress('done', bookMap);
  return bookMap;
}

// Budget for the thesis, up to four earlier arguments and a small glossary.
// Prefer explicit callbacks and the latest definitions over a long preamble.
export function buildBookContext({ manifest, bookMap, chapterIndex }) {
  const { meta, chapters } = manifest;
  const current = chapters[chapterIndex];
  const mapped = bookMap?.chapters ?? {};
  const bookMode = bookMap?.synthesis?.bookMode ?? meta.bookMode;
  const callbacks = new Set((mapped[current.id]?.callbacks ?? []).map(c => c.chapterId));
  const prior = chapters.slice(0, chapterIndex).reverse().filter(ch => mapped[ch.id]?.summary);
  const selected = [...prior.filter(ch => callbacks.has(ch.id)), ...prior.filter(ch => !callbacks.has(ch.id))]
    .slice(0, 4).sort((a, b) => a.index - b.index);
  const priorSummaries = selected.map(ch => ({
    title: shorten(ch.title, 8),
    summary: shorten(firstSentence(mapped[ch.id].summary, meta.lang), 32),
  }));
  const terms = new Map();
  for (const ch of prior) {
    for (const { term, definition } of mapped[ch.id].keyTerms ?? []) {
      if (!terms.has(term)) terms.set(term, { term: shorten(term, 6), definition: shorten(definition, 17) });
      if (terms.size === 4) break;
    }
    if (terms.size === 4) break;
  }
  return {
    bookTitle: meta.title, bookByline: meta.byline ?? '', bookMode,
    bookThesis: bookMode === 'fiction' ? '' : shorten(bookMap?.synthesis?.thesis, 65),
    chapterIndex, chapterCount: chapters.length, chapterTitle: current.title,
    priorSummaries, keyTerms: [...terms.values()],
  };
}

// buildArticle leaves reference sections unnumbered. For raw HTML, stop
// before those headings and require the reader's sentence list to go further.
const references = /^(foot ?notes?|end ?notes?|notes?|references|sources|bibliography|citations|works cited|further reading|see also|external links|acknowledg(e)?ments|notes and references|notes et références|références|voir aussi|bibliographie|liens externes|articles connexes|referencias|véase también|enlaces externos|bibliografía|notas|einzelnachweise|literatur|weblinks|siehe auch|anmerkungen|bibliografia|voci correlate|collegamenti esterni)$/i;

// Prefer buildArticle's actual sentence numbers. In a CLI, plain paragraphs
// can use its splitter. Never guess across structures with special numbering
// (bold lead-ins, nested lists, back matter, footnotes, etc.).
function numberedSentences(chapter, lang, stop) {
  if (!stop) return [];
  const supplied = chapter.sentences ?? chapter.article?.sentences;
  if (supplied) return supplied.slice(0, stop).map((s, i) => {
    const n = s.n ?? (s.id ? Number(s.id.slice(1)) : i + 1);
    if (n !== i + 1 || (s.id && s.id !== 's' + n)) throw new Error('Inconsistent sentence numbers.');
    return { n, text: typeof s === 'string' ? s : s.text };
  });
  const sentences = [];
  const blocks = chapter.blocks ?? chapter.text?.split(/\n+/) ?? [];
  for (const block of blocks) {
    let text = block;
    if (chapter.blocks) {
      const parsed = cleanBlocks(block);
      const root = parsed[0];
      if (parsed.length === 1 && /^h[1-6]$/.test(root.tag) && !references.test(squash(root.text))) continue;
      if (parsed.length !== 1 || root.tag !== 'p'
        || /<(?:strong|sup|br|ul|ol|figure|table|pre)\b|class="[^"]*\banchor\b/i.test(root.html)) {
        throw new Error('Supply the reader’s numbered sentences for this chapter.');
      }
      text = root.text;
    }
    for (const part of splitSentences(text, lang)) {
      sentences.push({ n: sentences.length + 1, text: part.text });
      if (sentences.length === stop) return sentences;
    }
  }
  return sentences;
}

export async function runBookRecap({ manifest, bookMap, chapter, currentSentenceN, ask, signal }) {
  signal?.throwIfAborted();
  const chapterId = chapter.chapterId ?? chapter.id;
  const index = chapter.index;
  if (!chapterId || !Number.isSafeInteger(index) || index < 0 || manifest.chapters[index]?.id !== chapterId
    || !Number.isSafeInteger(currentSentenceN) || currentSentenceN < 0) {
    throw new Error('Invalid reading position.');
  }
  const priorSummaries = manifest.chapters.slice(0, index).map(ch => ({
    index: ch.index, summary: bookMap?.chapters?.[ch.id]?.summary,
  }));
  const payload = recapExcerpt({
    currentChapterIndex: index, currentSentenceN, priorSummaries,
    sentences: numberedSentences(chapter, manifest.meta.lang, currentSentenceN),
  });
  if (currentSentenceN && payload.sentences.at(-1)?.n !== currentSentenceN) {
    throw new Error('The stopping sentence is missing from this chapter.');
  }
  if (!payload.sentences.length && !payload.priorSummaries.length) throw new Error('Nothing to recap yet.');
  const reply = await request(ask, signal, 'book-recap', payload);
  const recap = checkBookRecap(reply.json);
  if (!recap) throw new Error('The catch-up came back incomplete.');
  return { ...recap, at: Date.now(), chapterId, sentenceN: currentSentenceN };
}
