import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync } from 'node:fs';
import { build } from 'esbuild';
import { chromium } from 'playwright';
import { startShareServer } from './share-server.mjs';
import { connect, createCode } from '../src/shared/sync-transport.js';
import { syncLibrary } from '../src/shared/library-sync.js';
import { persistHighlights } from '../src/shared/highlight-storage.js';
import { callTool } from '../share/lib/intake.js';

const url = 'https://harbour.example/lamp';
const parts = [{ n: 1, frag: 0, start: 0, end: 8, hash: 'abcd' }];
const old = { id: 'old', color: 'mint', at: 100, parts };
const quote = 'The lamp';

test('a new highlight stores the text its parts cover and an old one gets it only while every part matches', async t => {
  const browser = await chromium.launch(existsSync(chromium.executablePath()) ? { channel: 'chromium' } : { channel: 'chrome' });
  t.after(() => browser.close());
  const page = await browser.newPage();
  await page.route('**/*', route => route.abort());
  const bundle = await build({ bundle: true, write: false, globalName: 'spine', stdin: {
    contents: "export { buildArticle } from './src/content/article.js'; export { Highlighter } from './src/content/highlights.js';",
    resolveDir: process.cwd(),
  } });
  await page.addScriptTag({ content: bundle.outputFiles[0].text });
  const result = await page.evaluate(() => {
    const html = `<p>The lamp burned <em>colza</em> <strong>oil</strong> all\n winter.<sup class="fn">1</sup> She kept<br>the log.</p>
      <h3>Later</h3><p>A second paragraph. It has a hidden sentence. It ends here.</p><p>${'a'.repeat(998)} 🙂 tail.</p>`;
    let saves = [];
    function open(items = [], body = html, chapterId) {
      const template = document.createElement('template');
      template.innerHTML = body;
      const article = spine.buildArticle({ meta: { title: 'The lamp', url: 'https://harbour.example/lamp', lang: 'en', chapterId },
        blocks: [...template.content.children], words: 30 });
      document.body.replaceChildren(article.root);
      const reader = { article, root: document.body, scroller: window, insets: { top: 0, right: 0, bottom: 0, left: 0 } };
      saves = [];
      return new spine.Highlighter(reader, items, (items, delta) => saves.push(structuredClone({ items, delta })));
    }
    function select(first, last) {
      const spans = [...document.querySelectorAll('.s')];
      const start = spans.find(s => s.textContent.includes(first));
      const end = spans.findLast(s => s.textContent.includes(last));
      getSelection().setBaseAndExtent(start.firstChild, start.textContent.indexOf(first), end.firstChild, end.textContent.indexOf(last) + last.length);
    }
    const one = open();
    const hidden = [...document.querySelectorAll('.s')].find(s => s.textContent.includes('hidden'));
    hidden.style.display = 'none';
    select('lamp', 'ends');
    one.apply('mint');
    const item = one.items[0];
    one.editing = 0;
    one.apply('blue', 'A note');
    const edited = one.items[0];
    select('aaa', 'tail');
    one.apply('pink');
    const long = one.items[1].quote;
    const chapter = open([], html, 'ch-1');
    select('She kept', 'second');
    chapter.apply('mint');

    const { quote, ...bare } = item;
    open([bare]);
    const filled = saves;
    open(filled[0].items);
    const again = saves.length;
    const changed = open([bare], html.replace('ends here', 'stops here'));
    return { item, edited, long, chapter: chapter.items[0], filled, again, bare, changed: changed.items, changedSaves: saves.length };
  });
  const expected = 'lamp burned colza oil all winter. She kept the log.\n\nA second paragraph. It ends';
  assert.equal(result.item.quote, expected);
  assert.equal(result.item.chapter, undefined);
  assert.equal(result.edited.quote, expected);
  assert.equal(result.edited.note, 'A note');
  assert.equal(result.long, 'a'.repeat(998));
  assert.equal(result.chapter.chapter, 'ch-1');
  assert.equal(result.chapter.quote, 'She kept the log.\n\nA second');
  assert.deepEqual(result.filled, [{ items: [result.item], delta: { action: 'quote', quotes: { [result.item.id]: expected } } }]);
  assert.equal(result.again, 0);
  assert.deepEqual(result.changed, [result.bare]);
  assert.equal(result.changedSaves, 0);
});

test('filling in a quote leaves the clock, edits and removed highlights alone', async () => {
  const data = { ['highlights:' + url]: [{ ...old, color: 'pink', at: 200 }, { ...old, id: 'has', quote: 'Kept' }], ['marksAt:' + url]: 200 };
  const local = { get: async () => structuredClone(data), set: async values => Object.assign(data, values) };
  await persistHighlights(local, url, [], { action: 'quote', quotes: { old: quote, has: 'Other', removed: 'Gone' } });
  assert.deepEqual(data, {
    ['highlights:' + url]: [{ ...old, color: 'pink', at: 200, quote }, { ...old, id: 'has', quote: 'Kept' }],
    ['marksAt:' + url]: 200,
  });
});

test('quotes sync without a new version, survive edits and overwrite, and never win over an edit or a removal', async t => {
  const server = await startShareServer();
  t.after(() => server.close());
  const remote = await connect(server.origin, await createCode(server.origin, server.key));
  await callTool(remote, 'spine_add', { url, title: 'The lamp', markdown: 'The lamp burned.' });
  const index = async () => (await remote.read()).value;
  const marks = async () => (await callTool(remote, 'spine_get', { url })).marks;
  const { added } = (await index()).items[url];
  const device = () => ({
    row: { url, added, preview: false, highlights: [], position: null },
    scan() { return [structuredClone(this.row)]; },
    apply({ item, highlights }) {
      Object.assign(this.row, { base: item, highlights });
      return true;
    },
  });
  const a = device(), b = device();
  const fill = d => { d.row.highlights[0].quote = quote; };
  const edit = (d, change) => Object.assign(d.row.highlights[0], change);
  a.row.highlights.push({ ...old });
  await syncLibrary(remote, a);
  await syncLibrary(remote, b);

  // A recolours at 300 while B, which hasn't seen it, fills in the quote.
  edit(a, { color: 'blue', at: 300 });
  await syncLibrary(remote, a);
  fill(b);
  b.row.marksAt = 900;
  await syncLibrary(remote, b);
  const { id, ...mark } = old;
  assert.deepEqual((await marks()).old, { ...mark, color: 'blue', at: 300, quote });
  assert.equal((await index()).v, 1);

  // A's copy still has no quote, and its next edit doesn't lose it.
  edit(a, { color: 'pink', at: 400 });
  await syncLibrary(remote, a);
  assert.deepEqual((await marks()).old, { ...mark, color: 'pink', at: 400, quote });
  assert.equal(a.row.highlights[0].quote, quote);

  // An older client drops the quote when it recolours. The next sync restores it.
  const { value, version } = await remote.read();
  value.items[url].marks.old = { ...mark, color: 'mint', at: 500 };
  await remote.write('index', value, version);
  await syncLibrary(remote, a);
  assert.deepEqual((await marks()).old, { ...mark, color: 'mint', at: 500, quote });
  await syncLibrary(remote, b);
  const settled = (await remote.read()).version;
  await syncLibrary(remote, a);
  await syncLibrary(remote, b);
  assert.equal((await remote.read()).version, settled);

  await callTool(remote, 'spine_add', { url, title: 'The lamp', markdown: 'New text.', overwrite: true });
  assert.equal((await marks()).old.quote, quote);

  delete b.row.highlights[0].quote;
  delete b.row.base.marks.old.quote;
  a.row.highlights = [];
  a.row.marksAt = 600;
  await syncLibrary(remote, a);
  fill(b);
  await syncLibrary(remote, b);
  assert.deepEqual((await marks()).old, { removed: true, at: 600 });
  assert.deepEqual(b.row.highlights, []);
});
