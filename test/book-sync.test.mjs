import { sampleMap as map } from './book-map-fixture.mjs';
import { callTool } from '../share/lib/intake.js';
import { saveHighlights } from '../src/content/settings.js';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { startShareServer } from './share-server.mjs';
import { connect, createCode } from '../src/shared/sync-transport.js';
import { syncLibrary } from '../src/shared/library-sync.js';
import { browserSync } from '../src/browser-sync.js';
import {
  bookURL, computeBookRatio, isBookEntry, isValidBlobID, normalizeMark,
  validateBookChapter, validateBookManifest, validateBookMap,
} from '../share/lib/book-schema.js';

const url = bookURL('The Bay', 'Ada', 'epub');
const article = 'https://example.org/article';
const snapshot = { meta: { url: article, title: 'A short article' }, blocks: ['<p>Private text</p>'], words: 2 };
const one = 'ch-001', two = 'ch-002';
const noteKey = id => 'bookChapterNotes:' + url + ':' + id;
const mapKey = 'bookMap:' + url;
const baseKey = 'libraryBase:' + url;
const progressKey = 'bookProgress:' + url;
const modeKey = 'bookMode:' + url;
const markKey = 'highlights:' + url;
const notes = savedAt => ({ v: 1, fingerprint: 'text', savedAt, notes: { summary: 'Version ' + savedAt } });
function book(bookUrl = url) {
  const meta = { url: bookUrl, title: 'The Bay', byline: 'Ada', sourceFormat: 'epub', bookMode: 'nonfiction',
    cover: 'data:image/jpeg;base64,QUJD', words: 40, chapterCount: 2 };
  const toc = [one, two].map((id, index) => ({ id, index, title: 'Part ' + index, words: index ? 30 : 10, fingerprint: 'fp-' + id }));
  const chapters = toc.map(({ id, title, words, index }) => ({
    v: 1, bookUrl, chapterId: id, index, title, words, blocks: ['<p>Private chapter ' + id + '</p>'],
    footnotes: { fn: { label: '1', text: 'Footnote ' + id } },
  }));
  return { manifest: { v: 1, kind: 'book', meta, chapters: toc }, chapters };
}

async function setup(t) {
  const server = await startShareServer();
  t.after(() => server.close());
  const code = await createCode(server.origin, server.key);
  const remote = await connect(server.origin, code);
  const has = name => [...server.files.keys()].some(path => path.endsWith('/' + name));
  function device(web = false) {
    const data = { syncEnabled: true, librarySync: { server: server.origin, code } };
    const local = {
      getKeys: () => Object.keys(data),
      get: keys => structuredClone(Object.fromEntries([keys].flat().filter(k => k in data).map(k => [k, data[k]]))),
      set: values => Object.assign(data, structuredClone(values)),
      remove: keys => { for (const key of [keys].flat()) delete data[key]; },
    };
    const saved = new Map();
    const library = web ? {
      list: () => [...saved.values()], get: key => saved.get(key),
      put: item => saved.set(item.id, structuredClone(item)), remove: key => saved.delete(key),
    } : null;
    const client = browserSync(local, library);
    t.after(() => client.disconnect());
    const sync = async () => {
      await client.sync();
      assert.equal(data.syncStatus.error, undefined);
    };
    return { data, saved, client, sync, local };
  }
  return { remote, files: server.files, has, device, store: server.syncStore };
}

test('canonical URLs, strict book boundaries, bounded mark text and word-weighted progress', () => {
  assert.match(url, /^https:\/\/read-with-spine\.vercel\.app\/books\/the-bay-[a-f0-9]{16}$/);
  assert.equal(bookURL(' THE   Bay ', ' ADA ', 'epub'), url);
  assert.notEqual(bookURL('The Bay', 'Ada', 'pdf'), url);
  const { manifest, chapters } = book();
  assert.ok(isBookEntry(manifest));
  assert.ok(!isValidBlobID('A'.repeat(32)));
  assert.throws(() => validateBookManifest(manifest, url));
  for (const ch of manifest.chapters) ch.body = String(ch.index).repeat(32);
  assert.equal(validateBookManifest(manifest, url), manifest);
  assert.throws(() => validateBookManifest(manifest, article));
  for (const patch of [{ id: two }, { index: 1 }, { title: '' }, { words: -1 }, { body: 'index' }]) {
    const bad = structuredClone(manifest);
    Object.assign(bad.chapters[0], patch);
    assert.throws(() => validateBookManifest(bad, url));
  }
  assert.throws(() => validateBookChapter(chapters[0], url, two));
  assert.throws(() => validateBookChapter({ ...chapters[0], blocks: [1] }, url, one));
  assert.throws(() => validateBookChapter({ ...chapters[0], footnotes: [] }, url, one));
  assert.throws(() => validateBookMap({ ...map(1), chapters: [] }));
  assert.equal(computeBookRatio(manifest.chapters, 1, 0.5), 0.625);
  assert.equal(computeBookRatio(manifest.chapters, 1, 2), 1);
  assert.equal(computeBookRatio([], 0, 0.8), 0);
  const mark = normalizeMark({ color: 'mint', parts: [], note: '  ' + 'x'.repeat(5000), quote: 'y'.repeat(1200), chapter: one, at: 5 });
  assert.equal(mark.note, 'x'.repeat(4000));
  assert.equal(mark.quote.length, 1000);
});

test('extension uploads separate encrypted chapters and a web device gets the complete book', async t => {
  const { device, remote, files } = await setup(t);
  const a = device(), b = device(true);
  const source = book();
  await a.client.captureBook(source);
  assert.equal(a.data.syncStatus.error, undefined);
  const { value, version } = await remote.read();
  assert.equal(value.v, 2);
  const item = value.items[url];
  assert.equal(item.kind, 'book');
  assert.equal(files.size, 4);
  assert.doesNotMatch(JSON.stringify([...files]), /Private chapter|The Bay|Footnote/);
  const manifest = (await remote.read(item.manifest)).value;
  assert.deepEqual(manifest.meta, source.manifest.meta);
  assert.equal(new Set(manifest.chapters.map(c => c.body)).size, 2);
  await b.sync();
  assert.deepEqual(b.saved.get(url).manifest, manifest);
  assert.equal(b.data['book:' + url].cover, source.manifest.meta.cover);
  assert.deepEqual(b.data['bookManifest:' + url], manifest);
  for (const { id, index, body } of manifest.chapters) {
    assert.ok(isValidBlobID(body));
    assert.deepEqual(b.data['bookChapter:' + url + ':' + id], source.chapters[index]);
  }
  await b.sync();
  await a.sync();
  assert.equal((await remote.read()).version, version);
});

test('newer maps and chapter notes win independently and retire only after commit', async t => {
  const { device, has, remote } = await setup(t);
  const a = device(), b = device(true);
  a.data[noteKey(one)] = notes(10);
  await a.client.captureBook({ ...book(), bookMap: map(10) });
  await b.sync();
  assert.deepEqual(b.data[mapKey], map(10));
  assert.deepEqual(b.data[noteKey(one)], notes(10));
  const old = a.data[baseKey];
  const removed = [];
  const watched = { ...remote, async remove(name) {
    const item = (await remote.read()).value.items[url];
    assert.notEqual(item.bookMap.blob, old.bookMap.blob);
    assert.notEqual(item.chapterNotes[one].blob, old.chapterNotes[one].blob);
    removed.push(name);
    return remote.remove(name);
  } };
  await syncLibrary(watched, {
    scan: () => [{ url, kind: 'book', base: old, added: old.added, highlights: [], bookMapMeta: { at: 30 },
      chapterNotesMeta: { [one]: { fingerprint: 'text', at: 30 } } }],
    readBookMap: () => map(30), readChapterNotes: () => notes(30), apply: () => true,
  });
  assert.deepEqual(removed.sort(), [old.bookMap.blob, old.chapterNotes[one].blob].sort());
  assert.ok(removed.every(name => !has(name)));
  b.data[mapKey] = map(20);
  b.data[noteKey(one)] = notes(20);
  b.data[noteKey(two)] = notes(40);
  await b.sync();
  await a.sync();
  for (const { data } of [a, b]) {
    assert.deepEqual(data[mapKey], map(30));
    assert.deepEqual(data[noteKey(one)], notes(30));
    assert.deepEqual(data[noteKey(two)], notes(40));
  }
});

// Reproduce the guard and fixed-field merge from 23ecd0d. The old reader
// publishes the article before applying the rest of the index, including books.
async function legacySync(remote) {
  const { value, version } = await remote.read();
  if (value.v !== 1 || !value.items || Array.isArray(value.items)) throw new Error('Update Spine before syncing this library.');
  const { added, body, preview, marks } = value.items[article];
  const next = { ...value.items, [article]: { added, body, preview, marks, position: { at: 20, n: 1 } } };
  await remote.write('index', { v: 1, items: next }, version);
  for (const item of Object.values(next)) if (!item.body) throw new Error('Missing article.');
}

test('the legacy reader can still edit pure articles but stops before writing a mixed library', async t => {
  const { remote, device } = await setup(t);
  const a = device();
  await a.client.capture(snapshot);
  await legacySync(remote);
  assert.equal((await remote.read()).value.items[article].position.n, 1);
  await a.client.captureBook(book());
  const before = await remote.read();
  await assert.rejects(legacySync(remote), /Update Spine before syncing this library/);
  assert.deepEqual(await remote.read(), before);
});

test('article AI notes round-trip through notes:<url>, survive legacy clients and retire on replacement and deletion', async t => {
  const { device, remote, has, files } = await setup(t);
  const a = device(), b = device(true);
  const key = 'notes:' + article;
  a.data[key] = notes(10);
  await a.client.capture(snapshot);
  await b.sync();
  assert.deepEqual(b.data[key], notes(10));
  const before = await remote.read();
  const old = before.value.items[article];
  assert.equal(before.value.v, 2);
  await assert.rejects(legacySync(remote), /Update Spine before syncing this library/);
  assert.deepEqual(await remote.read(), before);
  b.data[key] = notes(40);
  await b.sync();
  a.data[key] = notes(30);
  await a.sync();
  assert.deepEqual(a.data[key], notes(40));
  assert.ok(!has(old.notes.blob));
  a.data[key] = notes(10);
  await a.sync();
  assert.deepEqual(a.data[key], notes(40));
  await syncLibrary(remote, { scan: () => [{ url: article, removed: old.added + 1 }], apply: () => true });
  await b.sync();
  assert.ok(!b.data[key]);
  assert.equal(files.size, 1);
});

test('offline chapter highlights and later note-only edits merge without losing the quote or colour', async t => {
  const { device } = await setup(t);
  const a = device(), b = device();
  await a.client.captureBook(book());
  await b.sync();
  const mark = { parts: [{ n: 4, frag: 0, start: 1, end: 5, hash: 'abcd' }], color: 'mint', quote: 'Text', at: 100 };
  a.data[markKey] = [{ ...mark, chapter: one, note: '  First  ' }];
  b.data[markKey] = [{ ...mark, chapter: two, note: 'Second' }];
  await Promise.all([a.sync(), b.sync()]);
  await a.sync();
  await b.sync();
  assert.equal(a.data[markKey].length, 2);
  const first = data => data[markKey].find(m => m.chapter === one);
  assert.equal(first(a.data).note, 'First');
  first(a.data).note = 'Revised offline';
  a.data['marksAt:' + url] = 200;
  Object.assign(b.data[markKey].find(m => m.chapter === two), { color: 'pink', at: 180 });
  await b.sync();
  await a.sync();
  await b.sync();
  assert.deepEqual(a.data[markKey], b.data[markKey]);
  assert.deepEqual(first(b.data), { ...mark, id: first(a.data).id, chapter: one, note: 'Revised offline', at: 200 });
  assert.equal(b.data[markKey].find(m => m.chapter === two).color, 'pink');
});

test('chapter lenses merge separately while the latest book mode and exact position win', async t => {
  const { device } = await setup(t);
  const a = device(), b = device();
  await a.client.captureBook(book());
  await b.sync();
  const at = a.data[modeKey].at + 100;
  const first = { ratio: 1, finished: true, lens: 'read', at };
  const second = { ratio: 0.5, finished: false, lens: 'supercut', at };
  const position = { chapter: two, chapterIndex: 1, n: 8, letter: 4, ratio: 0.5, bookRatio: 0.625, at };
  a.data[progressKey] = { [one]: first };
  b.data[progressKey] = { [two]: second, [one]: { ...first, at: at - 1, lens: 'outline' } };
  a.data[modeKey] = { value: 'fiction', at };
  b.data[modeKey] = { value: 'nonfiction', at: at - 1 };
  b.data['pos:' + url] = position;
  a.data['pos:' + url] = { ...position, n: 2, at: at - 1 };
  await a.sync();
  await b.sync();
  await a.sync();
  for (const { data } of [a, b]) {
    assert.deepEqual(data[modeKey], { value: 'fiction', at });
    assert.deepEqual(data[progressKey], { [one]: first, [two]: second });
    assert.deepEqual(data['pos:' + url], position);
  }
});

test('replacement reuses unchanged chapters, and deleting the book leaves the article intact', async t => {
  const { device, files, has, remote } = await setup(t);
  const a = device(), b = device(true);
  await a.client.capture(snapshot);
  a.data[noteKey(one)] = notes(10);
  a.data[noteKey(two)] = notes(20);
  await a.client.captureBook({ ...book(), bookMap: map(10) });
  await b.sync();
  const old = a.data[baseKey];
  const [before, keep] = a.data['bookManifest:' + url].chapters;
  const revised = book();
  revised.manifest.chapters[0].fingerprint = 'updated';
  revised.chapters[0].blocks = ['<p>Updated</p>'];
  await a.client.captureBook(revised.manifest, revised.chapters);
  await b.sync();
  assert.deepEqual(b.data['bookChapter:' + url + ':' + one], revised.chapters[0]);
  assert.equal(b.data['bookManifest:' + url].chapters[1].body, keep.body);
  assert.ok(has(keep.body) && !has(old.manifest) && !has(before.body));
  assert.ok(!has(old.bookMap.blob) && !has(old.chapterNotes[one].blob));
  for (const { data } of [a, b]) {
    assert.equal(data[mapKey], undefined);
    assert.equal(data[noteKey(one)], undefined);
    assert.deepEqual(data[noteKey(two)], notes(20));
  }
  assert.equal(files.size, 6);
  b.data[mapKey] = map(30);
  b.data[noteKey(one)] = notes(30);
  await b.sync();
  assert.equal(files.size, 8);
  await b.client.remove(url);
  await b.sync();
  await a.sync();
  assert.equal(files.size, 2);
  assert.ok(!b.saved.has(url));
  assert.deepEqual(a.data['piece:' + article], snapshot);
  for (const { data } of [a, b]) assert.ok(!Object.keys(data).some(key => key.includes(url)));
  assert.ok((await remote.read()).value.items[url].removed);
});

function imports(...sources) {
  const books = new Map(sources.map(source => [source.manifest.meta.url, source]));
  const rows = [...books].map(([url, { manifest }]) => ({ url, manifest, kind: 'book', added: 100, highlights: [] }));
  const applied = new Map();
  return {
    rows, applied, scan: () => rows, read: () => snapshot,
    readBookChapter: (row, id) => books.get(row.url).chapters.find(c => c.chapterId === id),
    apply: change => { applied.set(change.url, change); return true; },
  };
}

test('409 retries reuse staged chapters and discard only the losing copy of a simultaneous import', async t => {
  const { device, remote, files, has } = await setup(t);
  const other = url + '-other';
  const local = imports(book(), book(other));
  const winner = book();
  winner.chapters[1].blocks = ['<p>The winning edition.</p>'];
  let attempts = 0;
  const uploads = [], removed = [];
  const racing = {
    ...remote,
    async write(name, value, version) {
      if (name !== 'index') uploads.push(name);
      else if (++attempts === 1) {
        await device().client.captureBook(winner);
        assert.equal(removed.length, 0);
      }
      return remote.write(name, value, version);
    },
    async remove(name) {
      assert.equal(attempts, 2);
      removed.push(name);
      return remote.remove(name);
    },
  };
  await syncLibrary(racing, local);
  assert.equal(attempts, 2);
  assert.equal(uploads.length, 6);
  assert.deepEqual(removed.sort(), uploads.slice(0, 3).sort());
  assert.equal(files.size, 7);
  assert.deepEqual(local.applied.get(url).chapters[two], winner.chapters[1]);
  for (const item of Object.values((await remote.read()).value.items)) {
    const manifest = (await remote.read(item.manifest)).value;
    assert.ok(manifest.chapters.every(ch => has(ch.body)));
  }
});

test('an uncertain index write never retires either generation of blobs', async t => {
  const { remote, has, device } = await setup(t);
  const a = device();
  await a.client.captureBook({ ...book(), bookMap: map(1) });
  const base = a.data[baseKey];
  const uncertain = { ...remote, async write(name, ...args) {
    await remote.write(name, ...args);
    if (name === 'index') throw new Error('Network interrupted');
  } };
  await assert.rejects(syncLibrary(uncertain, {
    scan: () => [{ kind: 'book', url, base, added: base.added, highlights: [], bookMapMeta: { at: 2 } }],
    readBookMap: () => map(2),
  }), /interrupted/);
  const current = (await remote.read()).value.items[url];
  assert.notEqual(base.bookMap.blob, current.bookMap.blob);
  assert.ok(has(base.bookMap.blob) && has(current.bookMap.blob));
});

test('the 4 MB server cap isolates one oversized chapter and cleans its partial upload', async t => {
  const { remote, files } = await setup(t);
  const oversized = book(url + '-big');
  // Incompressible data must exceed the cap even after gzip and encryption.
  oversized.chapters[1].blocks = [randomBytes(3200000).toString('base64')];
  const local = imports(oversized, book());
  local.rows.push({ url: article, added: 100, highlights: [], preview: false });
  await assert.rejects(syncLibrary(remote, local), { status: 413, urls: [url + '-big'] });
  assert.deepEqual([...local.applied.keys()], [url, article]);
  assert.deepEqual(Object.keys((await remote.read()).value.items), [url, article]);
  assert.equal(files.size, 5);
});

test('an oversized replacement attachment preserves all old pointers and lets unrelated edits through', async t => {
  const { remote, files, device } = await setup(t);
  const a = device();
  a.data[noteKey(one)] = notes(1);
  await a.client.captureBook({ ...book(), bookMap: map(1) });
  const base = a.data[baseKey];
  const rejecting = { ...remote, write(name, value, version) {
    if (value.savedAt === 2) throw Object.assign(new Error('Too large'), { status: 413 });
    return remote.write(name, value, version);
  } };
  const local = imports(book());
  Object.assign(local.rows[0], { base, bookMapMeta: { at: 2 }, chapterNotesMeta: { [one]: { at: 2, fingerprint: 'text' } } });
  local.readBookMap = () => map(2);
  local.readChapterNotes = () => notes(2);
  local.rows.push({ url: article, added: 200, highlights: [] });
  await assert.rejects(syncLibrary(rejecting, local), { status: 413, urls: [url] });
  assert.deepEqual((await remote.read()).value.items[url], base);
  assert.ok(local.applied.has(article));
  assert.equal(files.size, 7);
});

test('simultaneous edits from stale chapter tabs never tombstone unseen marks or notes', async t => {
  const { device, remote } = await setup(t);
  const a = device(true);
  await a.client.captureBook(book());
  const previous = globalThis.chrome;
  globalThis.chrome = { storage: { local: a.local } };
  t.after(() => { globalThis.chrome = previous; });
  const first = { id: 'first', color: 'mint', chapter: one, note: 'One', at: 1, parts: [] };
  const second = { ...first, id: 'second', chapter: two, note: 'Two' };
  const add = item => saveHighlights(url + '#spine-chapter=' + item.chapter, [item], { action: 'upsert', item });
  const check = async () => {
    await a.sync();
    const { marks } = (await remote.read()).value.items[url];
    assert.deepEqual(Object.keys(marks).sort(), ['first', 'second']);
    assert.ok(Object.values(marks).every(mark => !mark.removed));
    return marks;
  };
  await Promise.all([add(first), add(second)]);
  assert.equal((await check()).first.note, 'One');
  await Promise.all([add({ ...first, note: 'Updated', at: 2 }), add({ ...second, color: 'blue', at: 3 })]);
  const marks = await check();
  assert.equal(marks.first.note, 'Updated');
  assert.equal(marks.second.color, 'blue');
  await saveHighlights(url + '#spine-chapter=' + one, [{ ...first, at: 4 }, second]);
  assert.equal((await check()).second.color, 'blue');
  await saveHighlights(url + '#spine-chapter=' + two, [], { action: 'remove', id: second.id });
  await a.sync();
  const final = (await remote.read()).value.items[url].marks;
  assert.equal(final.second.removed, true);
  assert.equal(final.first.note, 'One');
});

test('same-article tabs upsert and remove just the selected ID', async t => {
  const { device } = await setup(t);
  const { local, data } = device();
  const previous = globalThis.chrome;
  globalThis.chrome = { storage: { local } };
  t.after(() => { globalThis.chrome = previous; });
  const items = ['a', 'b', 'c'].map(id => ({ id, parts: [], color: 'mint' }));
  await Promise.all(items.map(item => saveHighlights(article, [item], { action: 'upsert', item })));
  await saveHighlights(article, [], { action: 'remove', id: 'b' });
  assert.deepEqual(data['highlights:' + article], [items[0], items[2]]);
});

const intakeBook = { url, title: 'The Bay', chapters: [{ title: 'Part 1', markdown: 'Old text.' }] };

test('a clean replacement blocks offline progress and unpublished analysis across repeated syncs', async t => {
  const { device, remote } = await setup(t);
  const offline = device(true);
  await callTool(remote, 'spine_add_book', intakeBook);
  await offline.sync();
  offline.data[progressKey] = { [one]: { finished: true, ratio: 1, at: 100 } };
  offline.data['pos:' + url] = { chapter: one, ratio: 1, at: 100 };
  offline.data[noteKey(one)] = notes(100);
  offline.data[mapKey] = map(100);
  await callTool(remote, 'spine_add_book', { ...intakeBook, overwrite: true, resetReadingState: true });
  const reset = await remote.read();
  assert.ok(reset.value.items[url].resetAt > 100);
  await offline.sync();
  await offline.sync();
  assert.deepEqual(await remote.read(), reset);
  assert.deepEqual(offline.data[progressKey], {});
  assert.equal(offline.data['pos:' + url].ratio, 0);
  assert.equal(offline.data[mapKey], undefined);
  assert.equal(offline.data[noteKey(one)], undefined);
  // A restored local cache may have the new base alongside older data.
  offline.data[progressKey] = { [one]: { finished: true, ratio: 1, at: 100 } };
  offline.data[noteKey(one)] = notes(100);
  offline.data[mapKey] = map(100);
  await offline.sync();
  assert.deepEqual(await remote.read(), reset);
  assert.deepEqual(offline.data[progressKey], {});
  assert.equal(offline.data[mapKey], undefined);
  assert.equal(offline.data[noteKey(one)], undefined);
  const at = reset.value.items[url].resetAt + 1;
  offline.data[progressKey] = { [one]: { ratio: 0.2, at } };
  offline.data[noteKey(one)] = notes(at);
  await offline.sync();
  const updated = (await remote.read()).value.items[url];
  assert.equal(updated.chapterProgress[one].ratio, 0.2);
  assert.equal(updated.chapterNotes[one].at, at);
});

test('changed text with the same chapter IDs rejects offline synthesis and chapter notes even without a reset', async t => {
  const { device, remote } = await setup(t);
  const offline = device();
  await callTool(remote, 'spine_add_book', intakeBook);
  await offline.sync();
  offline.data[noteKey(one)] = notes(100);
  offline.data[mapKey] = map(100);
  await callTool(remote, 'spine_add_book', { ...intakeBook, overwrite: true, chapters: [{ title: 'Part 1', markdown: 'New text.' }] });
  await offline.sync();
  await offline.sync();
  const item = (await remote.read()).value.items[url];
  assert.equal(item.bookMap, undefined);
  assert.deepEqual(item.chapterNotes, {});
  assert.equal(offline.data[mapKey], undefined);
  assert.equal(offline.data[noteKey(one)], undefined);
});

test('committed clocks stop repeat downloads and eviction restores all three analysis caches', async t => {
  const { device, remote, store } = await setup(t);
  const a = device(), b = device(true);
  a.data['notes:' + article] = notes(3);
  await a.client.capture(snapshot);
  await callTool(remote, 'spine_add_book', { ...intakeBook, bookMap: map(4) });
  await a.sync();
  a.data[noteKey(one)] = notes(5);
  await a.sync();
  const { value, version } = await remote.read();
  const item = value.items[url];
  assert.ok(item.bookMap.at > 4);
  assert.ok(item.bookMap.manifestFingerprint);
  assert.equal(item.chapterNotes[one].chapterFingerprint, a.data['bookManifest:' + url].chapters[0].fingerprint);
  item.chapterNotes[one].at = 25;
  value.items[article].notes.at = 23;
  await remote.write('index', value, version);
  const blobs = [item.bookMap.blob, item.chapterNotes[one].blob, value.items[article].notes.blob];
  const reads = [];
  const read = store.read;
  store.read = path => {
    const name = path.split('/').at(-1);
    if (blobs.includes(name)) reads.push(name);
    return read(path);
  };
  await b.sync();
  assert.deepEqual(reads.sort(), [...blobs].sort());
  reads.length = 0;
  for (let i = 0; i < 3; i++) await b.sync();
  assert.deepEqual(reads, []);
  delete b.data[mapKey];
  delete b.data[noteKey(one)];
  delete b.data['notes:' + article];
  assert.deepEqual(b.data[baseKey], item);
  await b.sync();
  assert.deepEqual(reads.sort(), [...blobs].sort());
  assert.deepEqual(b.data[mapKey], map(4));
  assert.deepEqual(b.data[noteKey(one)], notes(5));
  assert.deepEqual(b.data['notes:' + article], notes(3));
});

test('a losing offline replacement does not leak its resetAt onto the winning remote edition', async t => {
  const { device, remote } = await setup(t);
  const phone = device();
  const v1 = book();
  await phone.client.captureBook(v1.manifest, v1.chapters);
  // CLI replaces the book remotely with a new edition and a fresh Book Map.
  await callTool(remote, 'spine_add_book', {
    ...intakeBook, overwrite: true,
    chapters: [{ title: 'Opening', markdown: 'CLI winning edition.' }],
    bookMap: map(5000),
  });
  const cliBefore = (await remote.read()).value.items[url];
  assert.ok(cliBefore.bookMap);
  // Meanwhile the already-paired phone replaced its local copy offline with a later local resetAt.
  const phoneEdit = book();
  phoneEdit.manifest.chapters[0].fingerprint = 'fp-phone-edit';
  phoneEdit.chapters[0].blocks = ['<p>Phone draft text.</p>'];
  phone.data['bookManifest:' + url] = phoneEdit.manifest;
  phone.data['bookChapter:' + url + ':' + one] = phoneEdit.chapters[0];
  phone.data['bookChapter:' + url + ':' + two] = phoneEdit.chapters[1];
  phone.data['bookManifestDirty:' + url] = true;
  phone.data['bookResetAt:' + url] = cliBefore.bookMap.at + 60_000;
  await phone.sync();
  const after = (await remote.read()).value.items[url];
  assert.equal(after.manifest, cliBefore.manifest);
  assert.equal(after.bookMap?.blob, cliBefore.bookMap.blob);
  assert.equal(after.resetAt, cliBefore.resetAt);
});
