// Share links made with a pairing code: a phone or browser that syncs a library
// can share from it, and can change or delete only what it shared. Needs the
// build that pages name: node share/build.mjs
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { appLinks } from '../share/lib/app-links.js';
import { startShareServer } from './share-server.mjs';
import { createCode, pairingToken } from '../src/shared/sync-transport.js';

const article = {
  v: 1,
  fingerprint: '00000000',
  article: { meta: { title: 'Arrival', url: 'https://example.org/harbour' }, blocks: ['<p>A lamp in the harbour.</p>'], words: 5 },
  notes: null,
};

async function setup(t) {
  const server = await startShareServer();
  t.after(() => server.close());
  const token = async () => pairingToken(await createCode(server.origin, server.key));
  const ask = async (method, credential, { id, body } = {}) => {
    const response = await fetch(`${server.origin}/api/share${id ? `?id=${id}` : ''}`, {
      method,
      headers: credential ? { authorization: `Bearer ${credential}` } : {},
      body: body && JSON.stringify(body),
    });
    return { status: response.status, ...(await response.json()) };
  };
  return { ...server, ask, mine: await token(), theirs: await token() };
}

test('a paired device makes, updates and deletes its own links', async t => {
  const { ask, mine, origin, shares } = await setup(t);
  assert.equal((await ask('GET', mine)).ok, true);
  const made = await ask('POST', mine, { body: article });
  assert.equal(made.status, 201);
  assert.equal(made.url, `${origin}/${made.id}`);
  assert.match(await (await fetch(made.url)).text(), /<title>Arrival<\/title>/);
  assert.equal((await ask('GET', mine, { id: made.id })).status, 200);

  const { created } = JSON.parse(shares.get(made.id));
  const renamed = structuredClone(article);
  renamed.article.meta.title = 'Departure';
  assert.equal((await ask('PUT', mine, { id: made.id, body: renamed })).url, made.url);
  assert.equal(JSON.parse(shares.get(made.id)).created, created);
  assert.match(await (await fetch(made.url)).text(), /<title>Departure<\/title>/);

  assert.equal((await ask('DELETE', mine, { id: made.id })).ok, true);
  assert.equal((await fetch(made.url)).status, 404);
});

test('nobody else can touch a link, except with the server’s key', async t => {
  const { ask, mine, theirs, key, shares } = await setup(t);
  const { id } = await ask('POST', mine, { body: article });
  const before = shares.get(id);
  for (const [who, status] of [[theirs, 403], [null, 401], ['not-a-credential', 401], [mine.slice(0, -4) + 'AAAA', 401]]) {
    for (const method of ['GET', 'PUT', 'DELETE']) {
      assert.equal((await ask(method, who, { id, body: method === 'PUT' ? article : undefined })).status, status, `${method} as ${who}`);
    }
  }
  assert.equal(shares.get(id), before);
  assert.equal((await ask('POST', null, { body: article })).status, 401);

  // Changed with the key, it's still the library's own.
  assert.equal((await ask('PUT', key, { id, body: article })).status, 200);
  assert.equal((await ask('GET', mine, { id })).status, 200);
  // One made with the key belongs to no library.
  const owned = await ask('POST', key, { body: article });
  assert.equal((await ask('DELETE', mine, { id: owned.id })).status, 403);
  assert.equal((await ask('DELETE', mine, { id: 'NotThere' })).status, 404);
  assert.equal((await ask('DELETE', key, { id })).status, 200);
});

test('the page never says which library a link came from', async t => {
  const { ask, mine, theirs, shares } = await setup(t);
  const library = mine.split('.')[0];
  const made = await ask('POST', mine, { body: { ...article, owner: theirs.split('.')[0], id: 'AAAAAAAA' } });
  assert.equal(JSON.parse(shares.get(made.id)).owner, library, 'a device can’t claim another library');
  assert.ok(!JSON.stringify(made).includes(library));
  const html = await (await fetch(made.url)).text();
  assert.ok(!html.includes(library) && !html.includes('owner'));
});

test('a link carries the sender’s name on one short line, or none', async t => {
  const { ask, mine, shares } = await setup(t);
  const from = async name => JSON.parse(shares.get((await ask('POST', mine, { body: { ...article, from: name } })).id)).from;
  assert.equal(await from(' Luc \n\u202e de  L '), 'Luc de L');
  assert.equal(await from('👩‍🚀 می‌نا'), '👩‍🚀 می‌نا', 'joined emoji and Persian names stay whole');
  assert.equal(await from('x'.repeat(60)), 'x'.repeat(40));
  for (const none of ['', '  ', undefined, null, 7, { a: 1 }]) assert.equal(await from(none), undefined);
});

test('iPhones and iPads open links in the app the server names, or in the browser', async () => {
  const response = appLinks('ABCDE12345.com.example.spine');
  assert.match(response.headers.get('content-type'), /^application\/json/);
  assert.deepEqual((await response.json()).applinks.details, [
    { appIDs: ['ABCDE12345.com.example.spine'], components: [{ '/': '/????????', comment: 'A shared article' }] },
  ]);
  for (const none of [undefined, '', 'com.example.spine']) assert.equal(appLinks(none).status, 404);
});
