import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync } from 'node:fs';
import { build } from 'esbuild';
import { chromium } from 'playwright';
import { startShareServer } from './share-server.mjs';
import { connect, createCode } from '../src/shared/sync-transport.js';
import { syncLibrary, syncURL } from '../src/shared/library-sync.js';
import { browserSync } from '../src/browser-sync.js';
import { callTool, snapshotOf } from '../share/lib/intake.js';
import { readableText } from '../share/lib/intake-blocks.js';

const url = 'https://example.org/a?b=2&c=3';
const input = {
  title: 'The lamp', byline: 'By Ada', siteName: 'Harbour', published: '2026-12-18',
  url: 'https://example.org/a?c=3&utm_source=test&b=2#top',
  markdown: `# The lamp

First sentence. Then **strong** and *soft*, ~~gone~~ with [links](https://example.org/a_(b)).

## Signals
### Details
#### Minutes
> Two nights. A third.

- One.
- Two.
- Three.

4. Next
5. More

![A & B](https://example.org/lamp.png?a=1&b=2)
---
A | B
:---|---:
1|2

~~~js
if (a < b) alert("test")
~~~
Try \`code\`. [Mail](mailto:a@example.org) or [jump](#sign).`,
};
const hostile = [
  '<section><p class="dd junk" data-anchor="a" onclick="bad()">Safe <strong>words</strong>.' +
    '<script>attack()</script><iframe>frame</iframe><svg><script>bad()</script></svg>' +
    '<a target="_self" href="jav&#x61;script:bad()">Link</a><span class="fn bad">here</span></p></section>',
  '<figure class="fig"><img src="https://example.org/a" onerror="bad()" width="100000" height="8" ' +
    'srcset="https://example.org/a 1x, file:///a 2x" alt="a &quot; b"><figcaption>Light</figcaption></figure>',
  '<blockquote><p>Read <a href="mailto:a@example.org">this</a> <a href="#foot">footnote</a></p></blockquote>',
  '<ol start="2"><li data-anchor="foot">One</li></ol>',
];

test('Markdown produces native metadata, clean blocks and stable, canonical keys', () => {
  const { meta, blocks, words } = snapshotOf(input);
  assert.equal(meta.url, url);
  assert.equal(syncURL(meta.url), url);
  assert.deepEqual(meta, { title: 'The lamp', url, byline: 'Ada', siteName: 'Harbour', published: 'December 18, 2026',
    host: 'example.org', favicon: 'https://example.org/favicon.ico', lang: 'en', dir: 'ltr', preview: false,
    excerpt: '', summary: '', image: 'https://example.org/lamp.png?a=1&b=2' });
  const html = blocks.join('');
  assert.doesNotMatch(html, /<h1|The lamp/);
  for (const tag of ['h2', 'h3', 'h4', 'blockquote', 'ul', 'li', 'hr', 'em', 'strong', 's', 'pre', 'tbody', 'th', 'td']) {
    assert.ok(html.includes('<' + tag + '>'), tag);
  }
  for (const value of ['<ol start="4">', '<div class="table-wrap"><table>', '<figure class="fig"><img',
    '<figcaption>A &amp; B</figcaption>', '<code>code</code>', 'if (a &lt; b)', 'href="mailto:a@example.org"',
    'data-jump="sign"', 'href="https://example.org/a_(b)"']) assert.ok(html.includes(value), value);
  assert.equal(words, 23);
  const note = { title: 'A note', markdown: 'One.' };
  const key = snapshotOf(note).meta.url;
  assert.match(key, /^https:\/\/read-with-spine\.vercel\.app\/intake\/a-note-[a-f0-9]+$/);
  assert.equal(snapshotOf({ ...note, markdown: 'Two.' }).meta.url, key);
  assert.equal(snapshotOf({ ...note, markdown: '日本語' }).words, 3);
});

test('rejects unsafe or ambiguous inputs and never copies executable markup', () => {
  for (const patch of [{ title: ' ' }, { markdown: ' ' }, { blocks: ['<p>Extra</p>'] }, { markdown: '# The lamp' },
    { url: 'javascript:bad' }, { url: 'https://user:pw@test.org/' }, { overwrite: 'false' }, { resetReadingState: true }]) {
    assert.throws(() => snapshotOf({ ...input, ...patch }));
  }
  const { blocks } = snapshotOf({ title: 'Title', blocks: ['<h1>Title</h1>', ...hostile] });
  assert.doesNotMatch(blocks.join(''), /bad|junk|onclick|onerror|script|iframe|svg|srcset|width|target|<h1/i);
  assert.match(blocks[0], /^<p class="dd" data-anchor="a">/);
  const markdown = '[no](javascript:alert(1)) ![unsafe](file:///x) <img onerror="bad()"> and <script>bad()</script> <https://example.org/a>';
  const result = snapshotOf({ ...input, markdown }).blocks.join('');
  assert.doesNotMatch(result, /script|onerror|bad\(\)|<img|javascript:|file:/);
  assert.match(result, /href="https:\/\/example.org\/a"/);
  assert.equal(readableText(['<p>A &amp; B.</p><p>Then<br>another.</p>']), 'A & B.\n\nThen\nanother.');
});

test('real cleanBlock agrees on hostile blocks and buildArticle wraps sentences for each section, list and quote', async t => {
  const browser = await chromium.launch(existsSync(chromium.executablePath()) ? { channel: 'chromium' } : { channel: 'chrome' });
  t.after(() => browser.close());
  const page = await browser.newPage();
  await page.route('**/*', route => route.abort());
  const bundle = await build({ stdin: {
    contents: "export { cleanBlock } from './src/content/clean.js'; export { buildArticle } from './src/content/article.js'; export { wordCount } from './src/content/text.js';",
    resolveDir: process.cwd(),
  }, bundle: true, write: false, globalName: 'spine' });
  await page.addScriptTag({ content: bundle.outputFiles[0].text });
  const saved = snapshotOf(input);
  const clean = snapshotOf({ title: 'Check', blocks: hostile }).blocks;
  const result = await page.evaluate(({ saved, clean, hostile }) => {
    const render = blocks => blocks.flatMap(spine.cleanBlock).map(e => e.outerHTML);
    const blocks = saved.blocks.flatMap(spine.cleanBlock);
    const prose = blocks.filter(b => b.matches('p,ul,ol,blockquote')).reduce((n, b) => n + spine.wordCount(b.textContent), 0);
    const article = spine.buildArticle({ ...saved, blocks });
    return {
      prose, expected: render(hostile), actual: render(clean),
      joined: render([saved.blocks.join('')]), separate: render(saved.blocks),
      headings: article.sections.map(s => s.heading), lists: article.lists.length,
      sentences: article.sentences.map(s => [s.block.kind, s.text, s.frags.length]),
      wrapped: article.root.querySelectorAll('.s[data-s]').length,
    };
  }, { saved, clean, hostile });
  assert.equal(result.prose, saved.words);
  assert.deepEqual(result.actual, result.expected);
  assert.deepEqual(result.joined, result.separate);
  assert.deepEqual(result.headings, ['Opening', 'Signals']);
  assert.equal(result.lists, 1);
  assert.ok(result.sentences.some(([kind, text]) => kind === 'quote' && text === 'Two nights.'));
  assert.ok(result.sentences.some(([kind, text]) => kind === 'li' && text === 'Three.'));
  assert.ok(result.wrapped > result.sentences.length);
});

async function setup(t) {
  const server = await startShareServer();
  t.after(() => server.close());
  const code = await createCode(server.origin, server.key);
  const remote = await connect(server.origin, code);
  return { ...server, code, remote, call: (name, args) => callTool(remote, 'spine_' + name, args) };
}
const mark = { at: 100, color: 'mint', parts: [] };
const position = { ratio: 0.5, n: 2, at: 101 };

test('create, conflict, overwrite, delete and resurrection respect the v1 index and retire only committed bodies', async t => {
  const { remote, files, call } = await setup(t);
  const created = await call('add', input);
  assert.equal(created.status, 'created');
  assert.equal(created.imageCount, 1);
  assert.equal(created.headingCount, 3);
  const { value, version } = await remote.read();
  const item = value.items[url];
  assert.deepEqual(item, { body: item.body, added: item.added, marks: {}, position: null, preview: false });
  assert.deepEqual((await remote.read(item.body)).value, snapshotOf(input));
  await assert.rejects(call('add', input), /overwrite: true/);
  assert.equal(files.size, 2);
  item.marks = { one: mark };
  item.position = position;
  item.added = Date.now() + 60000;
  await remote.write('index', value, version);
  const updated = await call('add', { ...input, overwrite: true, markdown: 'Revised text.' });
  assert.equal(updated.status, 'updated');
  const next = (await remote.read()).value.items[url];
  assert.notEqual(item.body, next.body);
  assert.deepEqual(next, { ...item, body: next.body });
  assert.equal(files.size, 2);
  assert.equal((await call('get', { url })).text, 'Revised text.');
  await call('remove', { url: input.url });
  const removed = item.added + 1;
  assert.deepEqual((await remote.read()).value.items[url], { removed });
  assert.equal(files.size, 1);
  await assert.rejects(call('get', { url }), /No saved/);
  assert.equal((await call('add', input)).status, 'created');
  const fresh = (await remote.read()).value.items[url];
  assert.deepEqual(fresh, { body: fresh.body, added: removed + 1, preview: false, position: null, marks: {} });
  await syncLibrary(remote, {
    scan: () => [{ url, removed, revision: 'deleted' }],
    apply: async change => { assert.equal(change.item.added, fresh.added); assert.deepEqual(change.snapshot, snapshotOf(input)); return true; },
  });
});

for (const web of [false, true]) test((web ? 'web' : 'extension') + ' downloads full-to-full replacements and never replays old progress', async t => {
  const { origin, code, call } = await setup(t);
  const data = { librarySync: { server: origin, code } };
  const local = {
    get: async keys => structuredClone(Object.fromEntries(Object.entries(data).filter(([k]) => !keys || [keys].flat().includes(k)))),
    set: async values => Object.assign(data, structuredClone(values)),
    remove: async keys => { for (const k of [keys].flat()) delete data[k]; },
  };
  const articles = new Map();
  const library = web ? { list: () => [...articles.values()], get: key => articles.get(key), put: a => articles.set(a.id, a) } : null;
  const client = browserSync(local, library);
  const snapshot = () => web ? articles.get(url).snapshot : data['piece:' + url];
  await call('add', input);
  await client.sync();
  assert.deepEqual(snapshot(), snapshotOf(input));
  data['pos:' + url] = position;
  data['highlights:' + url] = [{ ...mark, id: 'one' }];
  await client.sync();
  const old = data['libraryBase:' + url].body;
  await call('add', { ...input, markdown: 'Full replacement.', overwrite: true });
  await client.sync();
  assert.notEqual(data['libraryBase:' + url].body, old);
  assert.deepEqual(snapshot().blocks, ['<p>Full replacement.</p>']);
  assert.deepEqual(data['pos:' + url], position);
  assert.equal(data['highlights:' + url].length, 1);
  await call('add', { ...input, overwrite: true, resetReadingState: true });
  await client.sync();
  assert.equal(data['pos:' + url].ratio, 0);
  assert.deepEqual(data['highlights:' + url], []);
  await call('remove', { url });
  await call('add', input);
  data['pos:' + url] = position;
  data['highlights:' + url] = [{ ...mark, id: 'stale' }];
  await client.sync();
  await client.sync();
  assert.equal(data['pos:' + url], null);
  assert.deepEqual((await call('get', { url })).marks, {});
  assert.equal(data.syncStatus.error, undefined);
});

test('409 retries reuse a single upload, merge concurrent highlights and limit stale writes to four', async t => {
  const { remote, call, files } = await setup(t);
  await call('add', input);
  const old = (await remote.read()).value.items[url].body;
  let attempts = 0, uploads = 0;
  const racing = {
    ...remote,
    async write(name, data, version) {
      if (name !== 'index') uploads++;
      else if (++attempts === 1) {
        const latest = await remote.read();
        latest.value.items[url].marks.other = mark;
        await remote.write('index', latest.value, latest.version);
      }
      return remote.write(name, data, version);
    },
    async remove(name) {
      assert.equal(name, old);
      assert.notEqual((await remote.read()).value.items[url].body, old);
      return remote.remove(name);
    },
  };
  await callTool(racing, 'spine_add', { ...input, overwrite: true });
  assert.equal(attempts, 2);
  assert.equal(uploads, 1);
  assert.equal(files.size, 2);
  assert.deepEqual((await call('get', { url })).marks.other, mark);
  attempts = 0;
  racing.write = async () => { attempts++; throw Object.assign(new Error(), { status: 409 }); };
  await assert.rejects(callTool(racing, 'spine_remove', { url }), /four attempts/);
  assert.equal(attempts, 4);
  assert.equal(files.size, 2);
});

test('list hydrates only the page, searches older metadata with bounded concurrency and get paginates', async t => {
  const { call, remote } = await setup(t);
  for (let i = 0; i < 10; i++) await call('add', { title: 'Note ' + i, markdown: 'The harbour.', byline: 'Person ' + i });
  let reads = 0, active = 0, peak = 0;
  const counted = { read: async name => {
    if (!name) return remote.read();
    reads++;
    peak = Math.max(peak, ++active);
    try { return await remote.read(name); } finally { active--; }
  } };
  const page = await callTool(counted, 'spine_list', { limit: 2, format: 'json' });
  assert.equal(page.total, 10);
  assert.equal(page.count, 2);
  assert.equal(reads, 2);
  const match = await callTool(counted, 'spine_list', { query: 'PERSON 0', format: 'json' });
  assert.equal(match.items[0].title, 'Note 0');
  assert.equal(match.count, 1);
  assert.ok(peak <= 6);
  assert.match(await call('list', { query: 'Note 1' }), /Person 1/);
  await assert.rejects(call('list', { limit: 101 }));
  const key = match.items[0].url;
  const part = await call('get', { url: key, max_chars: 4 });
  assert.equal(part.text, 'The ');
  const end = await call('get', { url: key, offset: part.next_offset });
  assert.equal(end.text, 'harbour.');
  assert.equal(end.next_offset, null);
});

test('a simultaneous create leaves only the winning body and never removes a possibly committed write', async t => {
  const { remote, call, files } = await setup(t);
  const { value, version } = await remote.read();
  let first = true;
  const stale = {
    ...remote,
    async read(name) {
      if (!name && first) {
        first = false;
        return { value, version };
      }
      return remote.read(name);
    },
  };
  await call('add', input);
  await assert.rejects(callTool(stale, 'spine_add', { ...input, markdown: 'Late.' }), /overwrite: true/);
  assert.equal(files.size, 2);
  assert.match((await call('get', { url })).text, /First sentence/);
  const uncertain = {
    ...remote,
    async write(name, ...args) {
      await remote.write(name, ...args);
      if (name === 'index') throw new Error('Connection interrupted.');
    },
  };
  await assert.rejects(callTool(uncertain, 'spine_add', { ...input, overwrite: true, markdown: 'Committed.' }), /interrupted/);
  assert.equal((await call('get', { url })).text, 'Committed.');
});

test('intake and sync upgrade extended marks and never downgrade or write an unknown index', async t => {
  const { remote, call } = await setup(t);
  await call('add', input);
  const initial = await remote.read();
  assert.equal(initial.value.v, 1);
  for (const [field, v] of [['note', 2], ['chapter', 2], ['quote', 1]]) {
    const value = structuredClone(initial.value);
    value.items[url].marks.one = { ...mark, [field]: 'extra' };
    const writes = [];
    // An unrelated new mark makes even a v1 index worth writing.
    await syncLibrary({ write: (key, data) => writes.push(data) },
      { scan: () => [{ url, base: value.items[url], highlights: [{ id: 'one', ...value.items[url].marks.one }, { ...mark, id: 'two' }] }], apply: () => true },
      { value, version: initial.version });
    assert.equal(writes[0].v, v);
    assert.equal(writes[0].items[url].marks.one[field], 'extra');
  }
  initial.value.items[url].marks.one = { ...mark, note: 'Keep me' };
  await remote.write('index', initial.value, initial.version);
  await call('add', { ...input, overwrite: true });
  assert.equal((await remote.read()).value.v, 2);
  await call('remove', { url });
  assert.equal((await remote.read()).value.v, 2);
  for (const v of [0, 3, '2', null]) {
    const unsupported = { read: () => ({ value: { v, items: {} }, version: 'unknown' }), write: () => assert.fail() };
    const error = { message: 'Update Spine before syncing this library.' };
    await assert.rejects(callTool(unsupported, 'spine_add', input), error);
    await assert.rejects(syncLibrary(unsupported, { scan: () => [] }), error);
  }
});
