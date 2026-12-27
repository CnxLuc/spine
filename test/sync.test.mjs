import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { createServer } from 'node:http';
import { startShareServer } from './share-server.mjs';
import { blobSyncStore, syncRequest } from '../share/lib/sync.js';
import { connect, createCode } from '../src/shared/sync-transport.js';
import { syncLibrary } from '../src/shared/library-sync.js';
import { browserSync } from '../src/browser-sync.js';
import { mergeProfiles, recordSample, resetProfile } from '../src/shared/reading-speed.js';

const url = 'https://example.org/private';
const snapshot = { meta: { title: 'Private library', url }, blocks: ['<p>Private text</p>'], words: 2 };
const article = { url, added: 100, preview: false, highlights: [], position: { at: 111, ratio: 0.4, n: 7 } };

async function setup(t) {
  const server = await startShareServer();
  t.after(() => server.close());
  const code = await createCode(server.origin, server.key);
  const remote = await connect(server.origin, code);
  return { ...server, code, remote };
}
function device(row) {
  return {
    row: structuredClone(row),
    async scan() { return this.row ? [structuredClone(this.row)] : []; },
    async read() { return snapshot; },
    async apply(change) {
      this.change = change;
      const { item, highlights } = change;
      this.row = item.removed ? null : { ...article, position: item.position, base: item, highlights, added: item.added };
      return true;
    },
  };
}
function localStore(storage) {
  return {
    async get(keys) {
      return structuredClone(Object.fromEntries(Object.entries(storage).filter(([k]) => !keys || [keys].flat().includes(k))));
    },
    async set(values) { Object.assign(storage, structuredClone(values)); },
    async remove(keys) { for (const k of keys) delete storage[k]; },
  };
}
// A device that also keeps a reading speed, like the extension.
function reader(row, profile) {
  return Object.assign(device(row), {
    profile,
    async readReadingSpeed() { return structuredClone(this.profile); },
    async applyReadingSpeed(profile) { this.profile = structuredClone(profile); return true; },
  });
}
const sample = (id, at) => ({ id, at, words: 200, seconds: 50, lens: 'read' });
const ids = profile => profile.samples.map(s => s.id);

test('a sync setup key can provision a fresh library but cannot read data or reissue access', async t => {
  const setupKey = 'a-separate-test-setup-key';
  const server = await startShareServer({ setupKey });
  t.after(() => server.close());
  const remote = await connect(server.origin, await createCode(server.origin, setupKey));
  await syncLibrary(remote, device(article));
  const headers = { authorization: 'Bearer ' + setupKey };
  const id = [...server.files.keys()][0].split('/')[2];
  const endpoint = server.origin + '/api/sync';
  assert.equal((await fetch(endpoint, { headers })).status, 401);
  assert.equal((await fetch(endpoint + '?create=' + id, { method: 'POST', headers })).status, 409);
  assert.equal((await fetch(server.origin + '/api/fetch', { headers })).status, 401);
  assert.equal((await remote.read()).value.items[url].position.n, 7);
});

test('sync authenticates, separates libraries, encrypts content and rejects stale writes', async t => {
  const { origin, code, files, remote, key, shares } = await setup(t);
  await assert.rejects(createCode(origin, 'invalid-key'), { status: 401 });
  await assert.rejects((await connect(origin, code.slice(0, -2) + (code.endsWith('xx') ? 'yy' : 'xx'))).read(), { status: 401 });
  await syncLibrary(remote, device(article));
  assert.equal(shares.size, 0);
  assert.equal(files.size, 2);
  assert.doesNotMatch(JSON.stringify([...files]), /Private|example\.org/);
  assert.equal((await (await connect(origin, await createCode(origin, key))).read()).version, null);
  await assert.rejects(remote.write('index', {}, null), { status: 409 });
  const [file, index] = [...files.values()];
  file.data = index.data;
  await assert.rejects(syncLibrary(remote, device()), { name: 'OperationError' });
});

test('offline edits merge by highlight and the latest position wins, including backwards', async t => {
  const { remote, files } = await setup(t);
  const a = device(article);
  const b = device();
  await syncLibrary(remote, a);
  await syncLibrary(remote, b);
  assert.deepEqual(b.change.snapshot, snapshot);
  a.row.highlights.push({ id: 'a', color: 'mint', parts: [], at: 200 });
  b.row.highlights.push({ id: 'b', color: 'pink', parts: [], at: 205 });
  b.row.position = { ratio: 0.15, at: 230, n: 3, letter: 7 };
  await Promise.all([syncLibrary(remote, a), syncLibrary(remote, b)]);
  await syncLibrary(remote, a);
  await syncLibrary(remote, b);
  assert.equal(files.size, 2);
  assert.equal(a.row.highlights.length, 2);
  assert.equal(a.row.position.letter, 7);
  a.row.highlights = a.row.highlights.filter(m => m.id !== 'b');
  a.row.marksAt = 330;
  b.row.highlights = b.row.highlights.map(m => m.id === 'a' ? { ...m, color: 'blue', at: 320 } : m);
  await syncLibrary(remote, a);
  await syncLibrary(remote, b);
  assert.deepEqual(b.row.highlights.map(m => m.color), ['blue']);
  const before = (await remote.read()).version;
  await syncLibrary(remote, b);
  assert.equal((await remote.read()).version, before);
  a.row = { url, removed: 350 };
  await syncLibrary(remote, a);
  await syncLibrary(remote, b);
  assert.equal(b.row, null);
  assert.equal(files.size, 1);
  b.row = { ...article, added: 410 };
  await syncLibrary(remote, b);
  await syncLibrary(remote, a);
  assert.equal(a.row.added, 410);
});

test('a full copy replaces a preview, a stale preview cannot overwrite it', async t => {
  const { remote } = await setup(t);
  const a = device({ ...article, preview: true });
  await syncLibrary(remote, a);
  const previous = a.row.base.body;
  await syncLibrary(remote, device(article));
  await syncLibrary(remote, a);
  assert.notEqual(a.row.base.body, previous);
  assert.equal(a.row.base.preview, false);
  assert.deepEqual(a.change.snapshot, snapshot);
});

test('a device can go offline, restart and send edits without losing another device’s changes', async t => {
  const { origin, code, remote } = await setup(t);
  const storage = { shareServer: origin };
  const local = localStore(storage);
  const browser = browserSync(local);
  await browser.capture(snapshot);
  assert.ok(!storage['shelf:' + url]);
  await browser.pair(code);
  storage.librarySync.server = 'http://127.0.0.1:1';
  await browser.capture(snapshot);
  assert.ok(storage.syncStatus.error);
  storage['highlights:' + url] = [{ id: 'offline', at: 122, color: 'pink', parts: [] }];
  await syncLibrary(remote, device({ ...article, highlights: [{ id: 'phone', at: 133, color: 'mint', parts: [] }] }));
  storage.librarySync.server = origin;
  const restarted = browserSync(local);
  await restarted.sync();
  assert.deepEqual(storage['highlights:' + url].map(m => m.color), ['mint', 'pink']);
  assert.equal(storage['pos:' + url].ratio, 0.4);
  assert.equal(Object.keys((await remote.read()).value.items[url].marks).length, 2);
  await restarted.disconnect();
  assert.equal(storage.librarySync, undefined);
  assert.ok(storage['piece:' + url]);
  await restarted.sync();
  assert.equal(storage.syncStatus, undefined);
});

test('an oversized article does not stop another piece syncing', async t => {
  const { remote } = await setup(t);
  const big = url + '/big';
  const local = device(article);
  local.scan = async () => [{ ...article, url: big }, article];
  const rejecting = { ...remote, write: async (key, value, version) => {
    if (value.meta?.url === big) throw Object.assign(new Error('too big'), { status: 413 });
    return remote.write(key, value, version);
  } };
  await assert.rejects(syncLibrary(rejecting, local), { status: 413 });
  assert.deepEqual(Object.keys((await remote.read()).value.items), [url]);
});

test('blob sync store handles CDN-weakened ETags and keeps strong ifMatch checks', async t => {
  class PreconditionFailedError extends Error {}
  async function startBlobSync({ alwaysWeak = false } = {}) {
    const blobs = new Map();
    const getOptions = [];
    const store = blobSyncStore({
      BlobPreconditionFailedError: PreconditionFailedError,
      async get(path, options) {
        getOptions.push(options);
        const found = blobs.get(path);
        if (!found) return null;
        const weak = alwaysWeak || options?.headers?.['accept-encoding'] !== 'identity';
        return {
          statusCode: 200,
          blob: { etag: weak ? 'W/' + found.etag : found.etag },
          stream: new Response(found.data).body,
        };
      },
      async put(path, data, options) {
        if (!options.allowOverwrite && blobs.has(path)) {
          throw new Error('Vercel Blob: This blob already exists');
        }
        if (options.ifMatch !== undefined) {
          if (options.ifMatch.startsWith('W/') || blobs.get(path)?.etag !== options.ifMatch) {
            throw new PreconditionFailedError('Precondition failed: ETag mismatch.');
          }
        }
        const etag = '"' + createHash('md5').update(data).digest('hex') + '"';
        blobs.set(path, { data, etag });
        return { etag };
      },
      async del(path) { blobs.delete(path); },
    });
    const key = 'a-test-key-long-enough';
    const server = createServer(async (incoming, outgoing) => {
      const chunks = [];
      for await (const chunk of incoming) chunks.push(chunk);
      const headers = Object.fromEntries(
        ['authorization', 'content-type', 'content-length'].flatMap(name => (incoming.headers[name] ? [[name, incoming.headers[name]]] : [])),
      );
      const request = new Request(new URL(incoming.url, `http://${incoming.headers.host}`), {
        method: incoming.method,
        headers,
        body: ['GET', 'HEAD'].includes(incoming.method) ? undefined : Buffer.concat(chunks),
      });
      const response = await syncRequest(request, { key, store });
      outgoing.writeHead(response.status, Object.fromEntries(response.headers));
      outgoing.end(Buffer.from(await response.arrayBuffer()));
    });
    await new Promise(done => server.listen(0, '127.0.0.1', done));
    t.after(() => new Promise(done => server.close(done)));
    const origin = `http://127.0.0.1:${server.address().port}`;
    const code = await createCode(origin, key);
    return { remote: await connect(origin, code), getOptions };
  }

  for (const alwaysWeak of [false, true]) {
    const { remote, getOptions } = await startBlobSync({ alwaysWeak });
    const a = device(article);
    await syncLibrary(remote, a);
    const firstVersion = (await remote.read()).version;
    a.row.position = { ratio: 0.65, at: 222, n: 14 };
    await syncLibrary(remote, a);
    assert.ok(firstVersion && !firstVersion.startsWith('W/'));
    assert.equal((await remote.read()).value.items[url].position.n, 14);
    assert.ok(getOptions.every(o => o?.headers?.['accept-encoding'] === 'identity'));
    await assert.rejects(remote.write('index', { v: 1, items: {} }, firstVersion), { status: 409 });
    await assert.rejects(remote.write('index', { v: 1, items: {} }, null), { status: 409 });
  }
});

test('two devices reading offline merge their reading speed without losing or repeating samples', async t => {
  const { remote, files } = await setup(t);
  const a = reader(undefined, recordSample(null, sample('shared', 100)));
  const b = reader();
  assert.equal(await syncLibrary(remote, a), false);
  assert.equal(await syncLibrary(remote, b), true);
  assert.deepEqual(b.profile, a.profile);
  a.profile = recordSample(a.profile, sample('a', 200));
  b.profile = recordSample(b.profile, sample('b', 300));
  // Both start from the same index, so one of them has to retry its write.
  await Promise.all([syncLibrary(remote, a), syncLibrary(remote, b)]);
  await syncLibrary(remote, a);
  await syncLibrary(remote, b);
  assert.deepEqual(ids(a.profile), ['b', 'a', 'shared']);
  assert.deepEqual(b.profile, a.profile);
  const before = await remote.read();
  assert.deepEqual(before.value.readingSpeed, a.profile);
  assert.equal(await syncLibrary(remote, a), false);
  assert.equal((await remote.read()).version, before.version);
  assert.doesNotMatch(JSON.stringify([...files]), /readingSpeed/);
});

test('resetting reading speed reaches the other device and clears its older samples', async t => {
  const { remote } = await setup(t);
  const a = reader(undefined, recordSample(null, sample('old', 100)));
  const b = reader();
  await syncLibrary(remote, a);
  await syncLibrary(remote, b);
  a.profile = resetProfile(500);
  b.profile = recordSample(recordSample(b.profile, sample('unsynced', 400)), sample('later', 600));
  await syncLibrary(remote, a);
  assert.deepEqual((await remote.read()).value.readingSpeed, { v: 1, resetAt: 500, samples: [] });
  await syncLibrary(remote, b);
  await syncLibrary(remote, a);
  for (const { profile } of [a, b]) {
    assert.equal(profile.resetAt, 500);
    assert.deepEqual(ids(profile), ['later']);
  }
});

test('reading speed upgrades the index, and callers that don’t know it leave it alone', async t => {
  const { remote } = await setup(t);
  await syncLibrary(remote, reader(article));
  const plain = (await remote.read()).value;
  assert.equal(plain.v, 1);
  assert.ok(!('readingSpeed' in plain));
  const a = reader(article, recordSample(null, sample('a', 200)));
  await syncLibrary(remote, a);
  const other = device({ ...article, position: { at: 900, ratio: 0.8, n: 20 } });
  await syncLibrary(remote, other);
  const { value } = await remote.read();
  assert.equal(value.v, 2);
  assert.equal(value.items[url].position.n, 20);
  assert.deepEqual(value.readingSpeed, a.profile);
});

test('the browser syncs reading speed, keeps samples recorded mid-sync and survives disconnecting', async t => {
  const { origin, code, remote } = await setup(t);
  const storage = { shareServer: origin, readingSpeed: recordSample(null, sample('mac', 100)) };
  const local = localStore(storage);
  const browser = browserSync(local);
  await browser.pair(code);
  assert.deepEqual(ids((await remote.read()).value.readingSpeed), ['mac']);
  await syncLibrary(remote, reader(undefined, recordSample(null, sample('phone', 200))));
  // The first read is the sync's own. Record another sample right after it.
  const { get } = local;
  let raced = false;
  local.get = async keys => {
    const data = await get(keys);
    if (keys === 'readingSpeed' && !raced) {
      raced = true;
      storage.readingSpeed = mergeProfiles(storage.readingSpeed, { samples: [sample('during', 300)] });
    }
    return data;
  };
  await browser.sync();
  assert.ok(raced);
  assert.equal(storage.syncStatus.error, undefined);
  assert.deepEqual(ids(storage.readingSpeed), ['during', 'phone', 'mac']);
  await browser.sync();
  assert.deepEqual((await remote.read()).value.readingSpeed, storage.readingSpeed);
  const kept = structuredClone(storage.readingSpeed);
  await browser.disconnect();
  assert.equal(storage.librarySync, undefined);
  assert.deepEqual(storage.readingSpeed, kept);
});
