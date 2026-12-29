import assert from 'node:assert/strict';
import { createHash, randomBytes } from 'node:crypto';
import { createServer } from 'node:http';
import test from 'node:test';
import { startShareServer } from './share-server.mjs';
import { sampleMap } from './book-map-fixture.mjs';
import { connect, createCode, pairingToken } from '../src/shared/sync-transport.js';
import { blobSyncStore, libraryFiles } from '../share/lib/sync.js';
import { encryptedLibrary } from '../share/lib/encrypted-library.js';

const url = 'https://example.org/annual';
const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
const chart = '<figure><img src="data:image/png;base64,' + png + '" alt="Growth"><figcaption>Annual sales</figcaption></figure>';
const open = { url, open: true, firstSentence: 1, lastSentence: 2, updatedAt: Date.now() };
const expectedImage = { type: 'image', data: png, mimeType: 'image/png' };

async function setup(t) {
  const server = await startShareServer();
  t.after(() => server.close());
  const { origin, key } = server;
  const code = await createCode(origin, key);
  const remote = await connect(origin, code);
  const token = await pairingToken(code);
  const sync = (query = '', headers = {}) => fetch(origin + '/api/sync' + query, { headers: { authorization: 'Bearer ' + token, ...headers } });
  async function call(name, args = {}, bearer = code, error = false) {
    const response = await fetch(origin + '/api/mcp', {
      method: 'POST', headers: { authorization: 'Bearer ' + bearer, 'content-type': 'application/json' },
      body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name: 'spine_' + name, arguments: args } }),
    });
    assert.equal(response.status, 200);
    const { result } = await response.json();
    assert.equal(!!result.isError, error, result.content[0].text.slice(0, 200));
    if (error) return result.content[0].text;
    assert.deepEqual(JSON.parse(result.content[0].text), result.structuredContent);
    assert.doesNotMatch(result.content[0].text, /_mcpImages|base64,|iVBORw0K/);
    return { ...result.structuredContent, attachments: result.content.slice(1) };
  }
  async function notes(value, chapter) {
    const blob = randomBytes(16).toString('hex');
    await remote.write(blob, { notes: value });
    const { value: index, version } = await remote.read();
    const item = index.items[url];
    if (chapter) item.chapterNotes = { [chapter]: { blob } };
    else item.notes = { blob };
    await remote.write('index', { ...index, v: 2 }, version);
  }
  return { ...server, code, remote, call, sync, notes };
}

async function oauth(origin, pairing) {
  const metadata = await (await fetch(origin + '/.well-known/oauth-protected-resource')).json();
  assert.equal(metadata.resource, origin + '/api/mcp');
  const config = await (await fetch(origin + '/.well-known/oauth-authorization-server')).json();
  const redirect_uri = 'https://example.org/callback';
  const response = await fetch(config.registration_endpoint, {
    method: 'POST', headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ client_name: 'Reader', redirect_uris: [redirect_uri] }),
  });
  const { client_id } = await response.json();
  const code_verifier = randomBytes(32).toString('base64url');
  const auth = new URL(config.authorization_endpoint);
  for (const [name, value] of Object.entries({ client_id, redirect_uri, response_type: 'code',
    code_challenge_method: 'S256', code_challenge: createHash('sha256').update(code_verifier).digest('base64url') })) {
    auth.searchParams.set(name, value);
  }
  const html = await (await fetch(auth)).text();
  assert.match(html, /visible text and images/);
  const req = html.match(/name="req" value="([^"]+)"/)[1];
  const approval = await fetch(config.authorization_endpoint, {
    method: 'POST', redirect: 'manual', body: new URLSearchParams({ req, code: pairing }),
  });
  const code = new URL(approval.headers.get('location')).searchParams.get('code');
  const token = await fetch(config.token_endpoint, {
    method: 'POST', body: new URLSearchParams({ client_id, redirect_uri, code, code_verifier, grant_type: 'authorization_code' }),
  });
  assert.equal(token.status, 200);
  return (await token.json()).access_token;
}

test('OAuth screen reads an encrypted short piece and attaches original image bytes only as an MCP image', async t => {
  const { origin, remote, call, code, files, sync } = await setup(t);
  const access = await oauth(origin, code);
  await call('add', { title: 'Sales', url, blocks: ['<p>Sales rose.</p>', chart, '<p>Margins fell.</p>'] });
  const missing = await call('screen');
  assert.equal(missing.status, 'none');
  assert.equal(missing.recent[0].title, 'Sales');
  await remote.write('presence', { ...open, visibleText: 'Sales rose.', visibleImages: [
    { index: 0, src: 'inline:0', snapshot: { data: 'YWJj', mimeType: 'image/jpeg' } },
  ] });
  const screen = await call('screen', {}, access);
  assert.equal(screen.status, 'open');
  assert.equal(screen.wholePiece.mode, 'full');
  assert.match(screen.wholePiece.fullText, /Margins fell/);
  assert.equal(screen.onScreen.visibleText, 'Sales rose.');
  assert.equal(screen.onScreen.visibleImages[0].attached, true);
  assert.deepEqual(screen.attachments, [expectedImage]);
  assert.doesNotMatch(JSON.stringify([...files]), /Sales rose|example\.org/);
  const first = await sync('?file=presence');
  assert.equal((await sync('?file=presence&ifNoneMatch=' + first.headers.get('etag'))).status, 304);
  await remote.write('presence', { ...open, updatedAt: Date.now() - 31 * 60000 });
  const stale = await call('screen', { detail: 'map', include_images: false });
  assert.equal(stale.status, 'recent');
  assert.equal(stale.wholePiece.mode, 'map');
  assert.deepEqual(stale.attachments, []);
  assert.equal(stale.onScreen.visibleImages[0].attached, false);
  // A piece the reader has closed keeps its last screen, until sharing is turned off.
  await remote.write('presence', { ...open, open: false, visibleText: 'Sales rose.' });
  const closed = await call('screen');
  assert.equal(closed.status, 'recent');
  assert.equal(closed.onScreen.visibleText, 'Sales rose.');
  await remote.write('presence', { open: false, updatedAt: Date.now() });
  assert.equal((await call('screen')).status, 'none');
  await assert.rejects(remote.remove('presence'), { status: 405 });
  await assert.rejects(remote.write('presence', { data: randomBytes(420000).toString('base64') }), { status: 413 });
});

test('long article map, section, chart, nearby highlight, version changes, editing and tombstone', async t => {
  const { call, remote, sync, notes, syncStore } = await setup(t);
  const blocks = ['<h2>Earlier</h2>', '<p>Growth reached ten percent.</p>', '<p>' + 'sales '.repeat(4100) + 'ended.</p>',
    '<h2>Results</h2>', '<p>Growth reached <em>ten</em> percent.</p>', chart, '<p>Sales rose.</p>'];
  await call('add', { title: 'Results', url, blocks });
  await notes({ sections: { 0: 'Background.', 1: 'Results summary.' }, keySentences: ['s1', 's3'] });
  await remote.write('presence', { ...open, firstSentence: 3, lastSentence: 4, visibleImages: [] });
  const screen = await call('screen');
  assert.equal(screen.wholePiece.mode, 'map');
  assert.equal(screen.wholePiece.sections[1].summary, 'Results summary.');
  assert.equal(screen.wholePiece.keySentenceCount, 2);
  assert.equal(screen.wholePiece.images[0].nearSentence, 3);
  assert.equal(screen.onScreen.visibleText, 'Growth reached ten percent. Sales rose.');
  assert.deepEqual(screen.attachments, [expectedImage]);
  const section = await call('get_section', { section: 1 });
  assert.equal(section.heading, 'Results');
  assert.equal(section.summary, 'Results summary.');
  assert.match(section.text, /Sales rose/);
  assert.deepEqual(section.attachments, [expectedImage]);
  assert.equal((await call('get_section', { sentence_start: 4 })).text, 'Sales rose.');
  assert.equal((await call('screen', { detail: 'full' })).wholePiece.mode, 'full');
  const initial = await sync();
  const version = initial.headers.get('etag');
  assert.equal(version, (await initial.json()).version);
  const conditional = () => sync('', { 'if-none-match': 'W/' + version });
  assert.equal((await conditional()).status, 304);
  const write = syncStore.write;
  let attempts = 0;
  syncStore.write = (path, ...args) => ++attempts < 4 ? false : write(path, ...args);
  const mark = await call('highlight', { quote: 'Growth reached ten percent', note: 'Check margins.' });
  syncStore.write = write;
  assert.equal(attempts, 4);
  assert.match(mark.id, /^[a-f0-9]{32}$/);
  assert.equal(mark.status, 'created');
  assert.equal(mark.firstSentence, 3);
  assert.equal(mark.partsCount, 3);
  assert.equal((await conditional()).status, 200);
  const readMark = async () => (await remote.read()).value.items[url].marks[mark.id];
  const original = await readMark();
  const shown = (await call('screen')).marks[0];
  assert.equal(shown.note, 'Check margins.');
  assert.equal(shown.id, mark.id);
  const updated = await call('highlight', { highlight_id: mark.id, color: 'blue', note: 'Second look.' });
  assert.equal(updated.status, 'updated');
  assert.equal(updated.quote, mark.quote);
  assert.equal(updated.color, 'blue');
  const edited = await readMark();
  assert.deepEqual(edited.parts, original.parts);
  assert.ok(edited.at > original.at);
  await call('remove_highlight', { highlight_id: mark.id });
  assert.deepEqual((await call('screen')).marks, []);
  const tombstone = await readMark();
  assert.ok(tombstone.at > edited.at);
  assert.deepEqual(tombstone, { removed: true, at: tombstone.at });
});

test('AI chapters on an unheaded essay preserve original numbering and images', async t => {
  const { call, remote, notes } = await setup(t);
  await call('add', { title: 'Essay', url, blocks: ['<p>' + 'sales '.repeat(4100) + 'ended.</p>', '<p>Next year.</p>', chart] });
  await notes({ chapters: [
    { start: 's1', title: 'Before', summary: 'Earlier years.' }, { start: 's2', title: 'After', summary: 'Later years.' },
  ] });
  await remote.write('presence', open);
  const { wholePiece } = await call('screen');
  assert.equal(wholePiece.sections[1].firstSentence, 2);
  assert.equal(wholePiece.sections[1].summary, 'Later years.');
  const section = await call('get_section', { section: 'After' });
  assert.match(section.text, /Next year/);
  assert.deepEqual(section.attachments, [expectedImage]);
});

test('book map and TOC, chapter notes and chapter-scoped highlights', async t => {
  const { call, remote, notes } = await setup(t);
  await call('add_book', { url, title: 'Crossings', bookMap: sampleMap(1, 'The signal.'), chapters: [
    { title: 'One', markdown: 'A lamp.' }, { title: 'Two', markdown: '## Tide\n\nAnother crossing.' },
  ] });
  await notes({ sections: { 0: 'The tide changes.' } }, 'ch-002');
  await remote.write('presence', { ...open, chapterId: 'ch-002', lastSentence: 1 });
  const screen = await call('screen');
  assert.equal(screen.wholePiece.bookMap.thesis, 'The signal.');
  assert.equal(screen.wholePiece.chapters[0].role, 'framework');
  assert.equal(screen.wholePiece.currentChapterSections[0].summary, 'The tide changes.');
  assert.equal(screen.onScreen.visibleText, 'Another crossing.');
  assert.equal((await call('get_section', { chapter: 1 })).text, 'A lamp.');
  const mark = await call('highlight', { sentence_start: 1 });
  assert.equal(mark.chapter, 'ch-002');
  assert.equal((await remote.read()).value.items[url].marks[mark.id].chapter, 'ch-002');
  await remote.write('presence', { ...open, chapterId: 'ch-001' });
  assert.deepEqual((await call('screen')).marks, []);
});

test('libraries are isolated, private addresses are never contacted, and notes cannot store credentials', async t => {
  const { remote, call, code, key, origin } = await setup(t);
  const other = await createCode(origin, key);
  let contacted = false;
  const privateServer = createServer((req, res) => {
    contacted = true;
    res.writeHead(200, { 'content-type': 'image/png' });
    res.end(Buffer.from(png, 'base64'));
  });
  await new Promise(resolve => privateServer.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => privateServer.close(resolve)));
  const src = 'http://127.0.0.1:' + privateServer.address().port + '/image';
  await call('add', { title: 'Test', url, blocks: ['<p>Keep this private.</p>', '<img src="' + src + '">'] });
  await remote.write('presence', { ...open, visibleImages: [{ index: 0, src }] });
  const screen = await call('screen');
  assert.deepEqual(screen.attachments, []);
  assert.equal(screen.onScreen.visibleImages[0].attached, false);
  const snapshot = { data: png, mimeType: 'image/png' };
  await remote.write('presence', { ...open, visibleImages: [{ index: 0, src, snapshot }] });
  assert.deepEqual((await call('screen')).attachments, [expectedImage]);
  assert.equal(contacted, false);
  assert.deepEqual((await call('screen', {}, other)).recent, []);
  assert.match(await call('highlight', { url, sentence_start: 1 }, other, true), /No saved piece/);
  assert.match(await call('highlight', { sentence_start: 1, note: code }, code, true), /pairing credentials/);
  const mark = await call('highlight', { sentence_start: 1, note: 'Check Bearer abcdefghijklmnopqrst' });
  const index = (await remote.read()).value;
  assert.equal(index.v, 2);
  assert.equal(index.items[url].marks[mark.id].note, 'Check [redacted]');
  assert.equal(Object.keys(index.items[url].marks).length, 1);
});

test('presence is authenticated by filename, capped, replaceable, and cannot be deleted through libraryFiles', async t => {
  const { code, key, syncStore, files } = await setup(t);
  let transport;
  const library = await encryptedLibrary(code, (id, signature) => transport = libraryFiles(id, signature, key, syncStore));
  assert.deepEqual(await library.read('presence'), { version: null, value: null });
  await library.write('presence', open);
  await library.write('presence', { open: false });
  assert.deepEqual((await library.read('presence')).value, { open: false });
  await assert.rejects(transport.write('presence', { data: 'a'.repeat(512 * 1024), version: null }), { status: 413 });
  await assert.rejects(library.remove('presence'), /Cannot delete/);
  const [path] = files.keys();
  files.set(path.replace('presence', 'index'), files.get(path));
  await assert.rejects(library.read(), { name: 'OperationError' });
  const puts = [];
  const blobs = blobSyncStore({ put: async (path, data, options) => puts.push(options) });
  await blobs.write(path, 'data', null, { overwrite: true });
  assert.equal(puts[0].allowOverwrite, true);
  assert.equal('ifMatch' in puts[0], false);
});
