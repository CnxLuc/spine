import { test } from 'node:test';
import assert from 'node:assert/strict';
import { BOOK_REQUESTS, INPUTS, SYSTEMS, SCHEMAS, notesInput } from '../src/shared/prompts.js';
import { buildBookContext, runBookMap, runBookRecap } from '../src/shared/book-analysis.js';
import { checkBookDigests, checkBookMap, checkBookRecap } from '../src/content/notes.js';
import { bookObsidianNote } from '../src/content/exporter.js';
import { runRequest } from '../src/local.js';

const titles = ['Preface', 'Short debt', 'Rollovers', 'The run', 'Appendix A', 'Index'];
const chapters = titles.map((title, index) => ({
  chapterId: 'c' + index, index, title, words: [80, 3900, 4000, 5001, 700, 24][index],
  matter: index === 0 ? 'front' : index > 3 ? 'back' : 'body',
  blocks: [`<h2>${title}</h2>`, `<p>Evidence &amp; inference ${index}.</p>`],
}));
const manifest = {
  meta: {
    title: 'Cash: "Now"', byline: 'Anne Smith', url: 'https://example.org/book', lang: 'en',
    bookMode: 'nonfiction', words: 13705, cover: 'not-for-the-model',
  },
  chapters: chapters.map(({ chapterId, blocks, ...rest }) => ({ id: chapterId, ...rest, body: 'private-blob-id' })),
};
const digest = chapterId => ({
  chapterId, summary: `Banks borrow short in ${chapterId}. A run cuts off refinancing.`,
  role: 'framework', recommendedLens: 'read', recommendedWhy: 'The timing diagram fixes the order of payments.',
  keyClaims: ['Refinancing can fail while assets exceed liabilities.'],
  keyTerms: [{ term: 'Run', definition: 'Creditors refuse to renew.' }],
  callbacks: [{ chapterId: 'c0', note: 'Changes the time horizon.' }],
});
const synthesis = {
  bookMode: 'nonfiction', thesis: 'Solvency cannot guarantee liquidity.', arc: 'Debt comes due.\n\nDepositors leave.',
  readingPaths: {
    fastPath: { minutes: 24, note: 'Read the timing diagram.', chapters: ['c1'] },
    deepPath: { minutes: 60, note: 'Reconstruct the payments.' },
  },
  coreConcepts: [{ name: 'Liquidity', summary: 'Payment on time.', chapters: ['c1', 'c2'] }],
  tensionsAndLimits: ['The cases exclude insured banks.'],
  parts: [{ title: 'Part I', summary: 'Debt comes due.', chapters: ['c0', 'c1', 'c2', 'c3', 'c4'] }],
};
const bookMap = { synthesis, chapters: Object.fromEntries(chapters.map(ch => [ch.chapterId, digest(ch.chapterId)])) };
const recap = {
  headline: 'Friday’s payment', recap: 'The bank needs cash by Friday.', lastThread: 'The lender wants collateral.',
  entities: [{ name: 'Ada', note: 'The lender.' }],
};
const ask = (kind, payload) => ({
  json: kind === 'book-map' ? synthesis : { digests: payload.chapters.map(ch => digest(ch.chapterId)) },
  model: 'test-model',
});

test('every book request has strict nested schemas and a matching local connector request', () => {
  function strict(schema) {
    if (schema.type === 'object') {
      assert.equal(schema.additionalProperties, false);
      assert.deepEqual(schema.required, Object.keys(schema.properties));
      Object.values(schema.properties).forEach(strict);
    } else if (schema.type === 'array') strict(schema.items);
    else assert.ok(['integer', 'string'].includes(schema.type));
  }
  for (const [kind, maxTokens, effort] of [['book-digest', 16000, 'medium'], ['book-map', 24000, 'high'], ['book-recap', 4000, 'low']]) {
    strict(SCHEMAS[kind]);
    assert.equal(typeof INPUTS[kind], 'function');
    assert.deepEqual(BOOK_REQUESTS[kind], { maxTokens, effort });
    for (const engine of ['codex', 'claude-code']) {
      const message = runRequest({ engine, effort, schema: SCHEMAS[kind], system: SYSTEMS[kind], user: 'é' });
      const fields = message.split('.').slice(1).map(s => Buffer.from(s, 'base64url').toString());
      assert.equal(fields[2], effort);
      assert.ok((fields[3] + fields[5]).includes(SYSTEMS[kind]));
      assert.deepEqual(JSON.parse(fields[4]), SCHEMAS[kind]);
      assert.ok(fields[5].endsWith('é'));
    }
  }
});

test('article input is unchanged and book context uses earlier arguments and definitions only', () => {
  const article = { title: 'Debt', lang: 'en', words: 2, sections: [
    { heading: 'Opening', items: [{ sentences: [{ id: 's1', text: 'Debt matures.' }] }] },
  ] };
  const plain = 'Title: Debt\nLanguage: en\nLength: about 2 words in 1 sentences, so a supercut of about 0 to 0 sentences\n\n## Opening\n\ns1: Debt matures.\n';
  assert.equal(notesInput(article), plain);
  const context = buildBookContext({ manifest, bookMap, chapterIndex: 2 });
  const input = notesInput({ ...article, bookContext: context });
  assert.ok(input.startsWith('Book context:\n') && input.endsWith(plain));
  assert.match(input, /Chapter 3 of 6: Rollovers/);
  assert.match(input, /Thesis: Solvency/);
  assert.match(input, /Run: Creditors refuse/);
  assert.match(input, /short in c1/);
  assert.doesNotMatch(input, /short in c[2-5]|The run/);
  const fiction = buildBookContext({ manifest, bookMap: { ...bookMap, synthesis: { ...synthesis, bookMode: 'fiction' } }, chapterIndex: 1 });
  assert.equal(fiction.bookThesis, '');
  assert.deepEqual(buildBookContext({ manifest, chapterIndex: 0 }).priorSummaries, []);
});

test('long chapters keep the opening, headings, middle and conclusion in a bounded prompt', () => {
  const lines = Array.from({ length: 501 }, (_, i) => i === 417 ? '## The reversal' : `Paragraph ${i}. ` + 'word '.repeat(90));
  const input = INPUTS['book-digest']({
    meta: manifest.meta, toc: [], chapters: [{ chapterId: 'c1', text: lines.join('\n\n') }],
  });
  assert.match(input, /Paragraph 0\.[\s\S]+Paragraph 250\.[\s\S]+## The reversal[\s\S]+Paragraph 500\./);
  assert.match(input, /\[omitted\]/);
  assert.ok(input.length < 81000);
});

test('batched map threads checked context, repairs a missing ID and reports immutable progress in order', async () => {
  const calls = [];
  const events = [];
  const result = await runBookMap({
    manifest, chapters: [...chapters].reverse(), onProgress: event => events.push(event),
    ask(kind, payload) {
      calls.push(payload);
      assert.doesNotMatch(INPUTS[kind](payload), /private-blob-id|not-for-the-model/);
      if (calls.length === 1) return { digests: [digest('c2'), digest('bogus'), digest('c0'), { ...digest('c3'), summary: 'Wrong batch.' }] };
      return ask(kind, payload);
    },
  });
  assert.deepEqual(calls.slice(0, -1).map(p => p.chapters.map(ch => ch.chapterId)), [['c0', 'c1', 'c2'], ['c1'], ['c3'], ['c4']]);
  assert.equal(calls[0].chapters[0].text, '## Preface\n\nEvidence & inference 0.');
  assert.equal(calls[0].priorSummaries.length, 0);
  assert.equal(calls[1].priorSummaries[0].summary, 'Banks borrow short in c0.');
  assert.deepEqual(calls[2].priorSummaries[2].keyTerms, digest('c2').keyTerms);
  assert.equal(calls.at(-1).toc.length, 6);
  const ids = ['c0', 'c1', 'c2', 'c3', 'c4'];
  assert.deepEqual(calls.at(-1).digests.map(d => d.chapterId), ids);
  assert.deepEqual(Object.keys(result.chapters), ids);
  assert.deepEqual(result.chapters.c0.callbacks, []);
  assert.equal(result.chapters.c3.summary, digest('c3').summary);
  assert.deepEqual(result.synthesis, synthesis);
  assert.equal(result.model, 'test-model');
  assert.equal(result.v, 1);
  assert.ok(result.createdAt > 0);
  assert.deepEqual(events.map(e => e.stage), [...Array(6).fill('digest'), 'synthesis', 'done']);
  for (const e of events) {
    assert.equal(e.totalChapters, 5);
    assert.equal(Object.keys(e.partialMap.chapters).length, e.completedChapters);
  }
  assert.deepEqual(events.at(-1).partialMap, result);
});

test('fiction digest requests cannot see the next chapter, even when short', async () => {
  const fiction = { ...manifest, meta: { ...manifest.meta, bookMode: 'fiction' } };
  await runBookMap({ manifest: fiction, chapters, ask(kind, payload) {
    if (kind === 'book-digest') {
      assert.equal(payload.chapters.length, 1);
      assert.equal(payload.toc.at(-1).id, payload.chapters[0].chapterId);
    }
    return ask(kind, payload);
  } });
});

test('missing chapters, cancelled reads and invalid synthesis never publish a complete map', async () => {
  let attempts = 0;
  await assert.rejects(runBookMap({ manifest, chapters, ask() { attempts++; return { digests: [] }; } }), /No usable digest/);
  assert.equal(attempts, 2);
  await assert.rejects(runBookMap({ manifest, chapters: chapters.slice(1), ask }), /Missing chapter/);
  await assert.rejects(runBookMap({ manifest, chapters, ask: (kind, p) => kind === 'book-map' ? {} : ask(kind, p) }), /incomplete/);
  const controller = new AbortController();
  await assert.rejects(runBookMap({ manifest, chapters, signal: controller.signal, ask(kind, payload, onText, signal) {
    assert.equal(signal, controller.signal);
    controller.abort();
    return ask(kind, payload);
  } }), { name: 'AbortError' });
});

test('validators reject invented references, forward callbacks, duplicates and malformed fields', () => {
  const ids = new Set(['c0', 'c1', 'c2']);
  const bad = { ...digest('c1'), keyClaims: [null, {}, ' Test ', 'Test'], keyTerms: 'oops',
    callbacks: [null, ...digest('c1').callbacks, { chapterId: 'c2', note: 'Future' }, { chapterId: 'other', note: 'Bad' }] };
  assert.deepEqual(checkBookDigests({ digests: [null, { ...digest('c0'), role: 'bogus' }, bad, digest('c1'), digest('other')] }, ids),
    [{ ...digest('c1'), keyClaims: ['Test'], keyTerms: [] }]);
  const result = checkBookMap({ ...synthesis, coreConcepts: [null, { ...synthesis.coreConcepts[0], chapters: ['c1', 'x', 'c1'] }] }, ids);
  assert.deepEqual(result.coreConcepts[0].chapters, ['c1']);
  assert.deepEqual(result.parts[0].chapters, [...ids]);
  assert.equal(checkBookMap({}, ids), null);
  assert.equal(checkBookRecap(null), null);
  assert.deepEqual(checkBookRecap({ ...recap, entities: [null, ...recap.entities, ...recap.entities] }), recap);
});

test('recap sends only earlier summaries and sentences through the exact pause, including across the transport', async () => {
  const chapter = {
    ...chapters[1], title: 'SECRET title', blocks: ['<p>SECRET HTML</p>'],
    sentences: [{ n: 1, text: 'Friday.' }, { n: 2, text: 'Ada wants collateral.' }, { n: 3, text: 'SECRET ending.' }],
  };
  chapter.sentences[0].block = chapter;
  const map = { ...bookMap, synthesis: { thesis: 'SECRET ending' } };
  const result = await runBookRecap({ manifest, bookMap: map, chapter, currentSentenceN: 2,
    ask(kind, payload) {
      assert.equal(kind, 'book-recap');
      const input = INPUTS[kind]({
        ...payload, chapter,
        priorSummaries: [...payload.priorSummaries, { index: 1, summary: 'SECRET current' }, { index: 2, summary: 'SECRET future' }],
        sentences: chapter.sentences,
      });
      for (const value of [JSON.stringify(payload), input]) {
        assert.match(value, /in c0/);
        assert.match(value, /Ada wants collateral/);
        assert.doesNotMatch(value, /SECRET|in c[1-5]|Rollovers|Cash:|Run|Appendix/);
      }
      return { json: recap };
    },
  });
  assert.deepEqual(result, { ...recap, at: result.at, chapterId: 'c1', sentenceN: 2 });
  assert.ok(result.at > 0);
});

test('recap works with plain chapter blocks and at chapter boundaries, and fails closed on bad positions', async () => {
  const chapter = { ...chapters[1], blocks: ['<h2>Debt</h2>', '<p>One. Two. Three.</p>', '<p>Four.</p>'] };
  const options = { manifest, bookMap, chapter };
  await runBookRecap({ ...options, currentSentenceN: 2, ask(kind, payload) {
    assert.match(INPUTS[kind](payload), /s1: One\.\ns2: Two\.$/);
    assert.doesNotMatch(JSON.stringify(payload), /Three|Four/);
    return recap;
  } });
  await runBookRecap({ ...options, currentSentenceN: 0, ask(kind, payload) {
    assert.deepEqual(payload.sentences, []);
    assert.equal(payload.priorSummaries.length, 1);
    return recap;
  } });
  for (const currentSentenceN of [-1, NaN, 1.5, 100]) {
    await assert.rejects(runBookRecap({ ...options, currentSentenceN, ask: assert.fail }), /position|missing/);
  }
  for (const blocks of [['<h2>References</h2>', '<p>Secret.</p>'], ['<p><strong>One.</strong> Secret text.</p>']]) {
    await assert.rejects(runBookRecap({ ...options, chapter: { ...chapter, blocks }, currentSentenceN: 1, ask: assert.fail }), /numbered/);
  }
  await assert.rejects(runBookRecap({ ...options, chapter: { ...chapter, index: 3 }, currentSentenceN: 1, ask: assert.fail }), /position/);
  await assert.rejects(runBookRecap({ ...options, currentSentenceN: 2, ask: () => ({}) }), /incomplete/);
});

test('Obsidian note escapes YAML, retains structural and section notes, and groups active marks in reading order', () => {
  const note = bookObsidianNote({
    manifest, bookMap, chapterNotesById: { c1: { notes: { sections: { 0: 'Payment order.' } } } },
    highlights: {
      b: { chapter: 'c2', color: 'blue', quote: 'Rollover risk.', note: 'Ask Ada.\nCheck dates.' },
      a: { chapter: 'c1', color: 'yellow', quote: 'Short debt.', parts: [{ n: 4 }] },
      c: { chapter: 'c1', color: 'red', note: 'First margin note.', parts: [{ n: 1 }] },
      d: { chapter: 'c0', removed: true, quote: 'Deleted.' },
    },
  });
  assert.ok(note.startsWith('---\ntitle: ' + JSON.stringify(manifest.meta.title) + '\nauthor: "Anne Smith"\ntype: book\n'));
  assert.ok(note.includes('source: "https://example.org/book"\nwords: 13705\nchapters: 6\ntags: [books, spine]\n---'));
  assert.match(note, /## The Book Spine[\s\S]*Solvency[\s\S]*Structural arc[\s\S]*Liquidity[\s\S]*insured banks/);
  assert.match(note, /## Chapter Map[\s\S]*framework[\s\S]*Banks borrow short[\s\S]*Refinancing can fail[\s\S]*Payment order/);
  const marks = note.split('## Highlights & Margin Notes')[1];
  assert.match(marks, /### Short debt[\s\S]*First margin note[\s\S]*yellow[\s\S]*> Short debt\.[\s\S]*### Rollovers[\s\S]*blue/);
  assert.ok(marks.includes('> Rollover risk.\n>\n> **Margin note**\n> Ask Ada.\n> Check dates.'));
  assert.doesNotMatch(note, /Deleted|undefined|\[object Object\]/);
});
