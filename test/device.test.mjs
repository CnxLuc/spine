// How the share server tells Spine's app from anything else that asks to make
// links: Apple's own sample, and attestations made here, by an Apple of our
// own, to try each way of passing for Spine. Needs the build that pages name:
// node share/build.mjs
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash, generateKeyPairSync, randomBytes, sign } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { checkAttestation } from '../share/lib/device.js';
import { sampleShare, startShareServer } from './share-server.mjs';
import { connect, createCode, pairingToken } from '../src/shared/sync-transport.js';

const sha256 = data => createHash('sha256').update(data).digest();
const appId = 'ABCDE12345.com.example.spine';
const newID = () => randomBytes(32).toString('base64url');
// What the app has Apple vouch for (ShareDevice.swift).
const asked = id => sha256(`spine-share-v1/${id}`);

// X.509 and CBOR, just enough to be Apple.
const DAY = 24 * 60 * 60 * 1000;
const der = (tag, ...parts) => {
  const body = Buffer.concat(parts.map(part => Buffer.from(part)));
  const size = body.length < 128 ? [body.length] : [0x82, body.length >> 8, body.length & 255];
  return Buffer.concat([Buffer.from([tag, ...size]), body]);
};
const oid = hex => der(6, Buffer.from(hex, 'hex'));
const named = name => der(0x30, der(0x31, der(0x30, oid('550403'), der(0x0c, name))));
const time = at => der(0x17, `${new Date(at).toISOString().replace(/\D/g, '').slice(2, 14)}Z`);
const ECDSA = der(0x30, oid('2a8648ce3d040302'));
const CA = der(0x30, oid('551d13'), der(1, [255]), der(4, der(0x30, der(1, [255]))));
const nonce = bytes => der(0x30, oid('2a864886f763640802'), der(4, der(0x30, der(0xa1, der(4, bytes)))));

function certificate({ name, publicKey, issuer, until = Date.now() + DAY, extensions = [CA] }) {
  const body = der(0x30,
    der(0xa0, der(2, [2])), der(2, [1, ...randomBytes(8)]), ECDSA, named(issuer.name),
    der(0x30, time(until - 3 * DAY), time(until)), named(name),
    publicKey.export({ type: 'spki', format: 'der' }), der(0xa3, der(0x30, ...extensions)));
  return der(0x30, body, ECDSA, der(3, [0], sign('sha256', body, issuer.privateKey)));
}
const keys = name => ({ name, ...generateKeyPairSync('ec', { namedCurve: 'P-256' }) });

const cbor = value => {
  const head = (type, size) => Buffer.from(size < 24 ? [(type << 5) | size] : size < 256 ? [(type << 5) | 24, size] : [(type << 5) | 25, size >> 8, size & 255]);
  if (Buffer.isBuffer(value)) return Buffer.concat([head(2, value.length), value]);
  if (typeof value === 'string') return Buffer.concat([head(3, Buffer.byteLength(value)), Buffer.from(value)]);
  if (Array.isArray(value)) return Buffer.concat([head(4, value.length), ...value.map(cbor)]);
  return Buffer.concat([head(5, Object.keys(value).length), ...Object.entries(value).flat().map(cbor)]);
};

const rootKeys = keys('Root');
const root = certificate({ name: 'Root', publicKey: rootKeys.publicKey, issuer: rootKeys });
const middleKeys = keys('Middle');
const middle = certificate({ name: 'Middle', publicKey: middleKeys.publicKey, issuer: rootKeys });

// What App Attest gives the app, about hash. The rest is for getting it wrong.
function attest(hash, { fmt = 'apple-appattest', app = appId, kind = 'appattest\0\0\0\0\0\0\0', uses = 0, until, issuer = middleKeys, chain = [middle], credential, change = data => data } = {}) {
  const { publicKey } = keys('Device');
  const id = credential ?? sha256(publicKey.export({ type: 'spki', format: 'der' }).subarray(-65));
  const count = Buffer.alloc(4);
  count.writeUInt32BE(uses);
  const authData = Buffer.concat([sha256(app), Buffer.from([0x40]), count, Buffer.from(kind), Buffer.from([0, 32]), id, randomBytes(77)]);
  const leaf = certificate({ name: 'Device', publicKey, issuer, until, extensions: [nonce(sha256(Buffer.concat([authData, hash])))] });
  return cbor({ fmt, attStmt: { x5c: [leaf, ...chain], receipt: randomBytes(300) }, authData: change(authData) });
}

test('Apple’s sample passes, for its own app, question and date only', async () => {
  // https://developer.apple.com/documentation/devicecheck/attestation-object-validation-guide
  const sample = Buffer.from(await readFile(new URL('fixtures/app-attest-sample.txt', import.meta.url), 'utf8'), 'base64');
  const hash = Buffer.from('example_server_challenge');
  const theirs = { appId: '1234567890.com.example.myapp', now: Date.parse('2026-04-21') };
  checkAttestation(sample, hash, theirs);
  for (const [why, data, about, options] of [
    [/another app/, sample, hash, { ...theirs, appId }],
    [/made for something else/, sample, sha256('something else'), theirs],
    [/expired/, sample, hash, { ...theirs, now: Date.parse('2026-04-24') }],
    [/not certified by Apple/, sample, hash, { ...theirs, root }],
    [/cut short/, sample.subarray(0, 4000), hash, theirs],
  ]) assert.throws(() => checkAttestation(data, about, options), why);
});

test('nothing but a genuine copy of the app passes', () => {
  const hash = asked(newID());
  const check = attestation => checkAttestation(attestation, hash, { appId, root });
  check(attest(hash));
  // Put on a device by Xcode, which takes the same team's signature.
  check(attest(hash, { kind: 'appattestdevelop' }));
  const impostor = keys('Middle');
  for (const [why, options] of [
    [/another app/, { app: 'ZYXWV98765.com.example.spine' }],
    [/another kind of key/, { kind: 'a security key!!' }],
    [/a key used before/, { uses: 1 }],
    [/another key/, { credential: randomBytes(32) }],
    [/expired/, { until: Date.now() - 1000 }],
    [/made for something else/, { change: data => Buffer.concat([data, Buffer.from([0])]) }],
    // Signed by a middle that isn't Apple's, with Apple's in the chain or its own.
    [/not certified by Apple/, { issuer: impostor }],
    [/not certified by Apple/, { issuer: impostor, chain: [certificate({ name: 'Middle', publicKey: impostor.publicKey, issuer: impostor })] }],
    // Apple's word on one device doesn't let it vouch for another.
    [/not certified by Apple/, { issuer: impostor, chain: [certificate({ name: 'Middle', publicKey: impostor.publicKey, issuer: rootKeys, extensions: [] })] }],
    [/not an attestation/, { fmt: 'packed' }],
    [/not an attestation/, { chain: [] }],
    [/not an attestation/, { chain: [middle, root] }],
  ]) assert.throws(() => check(attest(hash, options)), why);
  for (const junk of [Buffer.alloc(0), Buffer.from('{}'), cbor({}), cbor('apple-appattest'), cbor({ fmt: 'none', attStmt: {}, authData: Buffer.alloc(0) }),
    // More entries than there are bytes, and lists within lists.
    Buffer.from('9affffffff', 'hex'), Buffer.alloc(24000, 0x81), Buffer.from('5bffffffffffffffff', 'hex')]) assert.throws(() => check(junk));
});

async function setup(t, app = { appId, root }) {
  const server = await startShareServer({ app });
  t.after(() => server.close());
  const ask = async (path, { method = 'GET', credential, body } = {}) => {
    const response = await fetch(server.origin + path, {
      method,
      headers: credential ? { authorization: `Bearer ${credential}` } : {},
      body: body && JSON.stringify(body),
    });
    return { status: response.status, ...(await response.json()) };
  };
  const register = (id, attestation) => ask('/api/device', { method: 'POST', body: { id, attestation: attestation.toString('base64') } });
  const device = async (id = newID()) => {
    const { status, signature } = await register(id, attest(asked(id)));
    assert.equal(status, 200);
    return `${id}.${signature}`;
  };
  return { ...server, ask, register, device };
}

test('anyone with the app shares, with no key and no pairing, and only they can take it back', async t => {
  const { ask, device, origin, shares, key } = await setup(t);
  const [mine, theirs] = [await device(), await device()];
  const share = await sampleShare('Ada');
  const made = await ask('/api/share', { method: 'POST', credential: mine, body: share });
  assert.equal(made.status, 201);
  const page = await (await fetch(made.url)).text();
  assert.match(page, /"from":"Ada"/);
  assert.ok(!page.includes(mine.split('.')[0]), 'the page says which device made it');
  assert.equal(JSON.parse(shares.get(made.id)).owner, `device/${mine.split('.')[0]}`);

  const at = `/api/share?id=${made.id}`;
  const library = await pairingToken(await createCode(origin, key));
  for (const credential of [theirs, library]) {
    for (const method of ['GET', 'PUT', 'DELETE']) {
      const { status, error } = await ask(at, { method, credential, body: method === 'PUT' ? share : undefined });
      assert.equal(status, 403);
      assert.match(error, /made somewhere else/);
    }
  }
  assert.equal((await ask(at, { method: 'PUT', credential: mine, body: share })).url, made.url);
  assert.equal((await ask(at, { method: 'DELETE', credential: mine })).status, 200);
  assert.equal((await fetch(made.url)).status, 404);
});

test('a device signed for again keeps its id, and so its links', async t => {
  const { ask, device } = await setup(t);
  const id = newID();
  const { id: link } = await ask('/api/share', { method: 'POST', credential: await device(id), body: await sampleShare('Ada') });
  assert.equal((await ask(`/api/share?id=${link}`, { method: 'DELETE', credential: await device(id) })).status, 200);
});

test('an attestation is good for the id it was made for, and nothing else', async t => {
  const refused = t.mock.method(console, 'warn', () => {});
  const { ask, register, device, origin } = await setup(t);
  const id = newID();
  const attestation = attest(asked(id));
  const short = id.slice(1);
  for (const [why, asker, given] of [
    ['made for something else', newID(), attestation],
    ['not an id', short, attest(asked(short))],
    ['too big', id, Buffer.alloc(64 * 1024)],
  ]) {
    const { status, error } = await register(asker, given);
    assert.equal(status, 403);
    // The log says why, without the id, and whoever asked isn't told.
    assert.equal(refused.mock.calls.at(-1).arguments[0], `Device refused: ${why}`);
    assert.ok(!error.includes(why));
  }
  assert.equal((await ask('/api/device', { method: 'POST', body: { id } })).status, 403);
  assert.equal((await ask('/api/device')).status, 405);

  // A signature for sharing opens no library and fetches no page.
  const credential = await device(id);
  for (const path of ['/api/sync', '/api/fetch?url=https://example.org']) {
    assert.equal((await fetch(origin + path, { headers: { authorization: `Bearer ${credential}` } })).status, 401);
  }
  const forged = `${id}.${randomBytes(32).toString('base64url')}`;
  assert.equal((await ask('/api/share', { credential: forged })).status, 401);
});

test('a server without an app signs for no device', async t => {
  const { register } = await setup(t, {});
  const id = newID();
  assert.equal((await register(id, attest(asked(id)))).status, 503);
});

test('a device shares 100 times a day at most, and the owner as often as they like', async t => {
  const { ask, device, made, counts, key } = await setup(t);
  const [mine, theirs] = [await device(), await device()];
  const share = await sampleShare('Ada');
  const post = credential => ask('/api/share', { method: 'POST', credential, body: share });
  const { id } = await post(mine);
  const [[path, { version }]] = made;
  assert.equal(path, `made/device/${mine.split('.')[0]}`);
  const today = new Date().toISOString().slice(0, 10);
  made.set(path, { data: JSON.stringify({ day: today, count: 97 }), version });

  // All at once, each reading the count before any has written: every one counts.
  const { read } = counts;
  counts.read = async at => {
    const found = read(at);
    await new Promise(done => setTimeout(done, 30));
    return found;
  };
  const statuses = (await Promise.all([1, 2, 3, 4].map(() => post(mine)))).map(({ status }) => status);
  assert.deepEqual(statuses.sort(), [201, 201, 201, 429]);
  const update = await ask(`/api/share?id=${id}`, { method: 'PUT', credential: mine, body: share });
  assert.equal(update.status, 429);
  assert.match(update.error, /100 times today/);
  // Anyone else goes on, and so does deleting.
  assert.equal((await post(theirs)).status, 201);
  assert.equal((await post(key)).status, 201);
  assert.equal(made.size, 2, 'the owner’s links are counted');
  assert.equal((await ask(`/api/share?id=${id}`, { method: 'DELETE', credential: mine })).status, 200);
  // The next day starts again.
  made.set(path, { data: JSON.stringify({ day: '2026-01-01', count: 100 }), version: made.get(path).version });
  assert.equal((await post(mine)).status, 201);
  assert.deepEqual(JSON.parse(made.get(path).data), { day: today, count: 1 });
});

test('anyone with the app starts a library of their own, and opens no other', async t => {
  const { ask, device, origin, key, files, made } = await setup(t);
  const mine = await device();
  const remote = await connect(origin, await createCode(origin, mine));
  assert.equal((await remote.read()).version, null);
  await remote.write('index', { v: 1, items: {} }, null);
  const [library] = [...files.keys()].map(path => path.split('/')[2]);

  // The id of a library in use is worth nothing, to this device or another.
  for (const credential of [mine, await device()]) {
    const { status, signature } = await ask(`/api/sync?create=${library}`, { method: 'POST', credential });
    assert.equal(status, 409);
    assert.equal(signature, undefined);
    assert.equal((await ask('/api/sync', { credential })).status, 401);
  }
  const forged = `${newID()}.${randomBytes(32).toString('base64url')}`;
  await assert.rejects(createCode(origin, forged), { status: 401 });
  await assert.rejects(createCode(origin, await pairingToken(await createCode(origin, key))), { status: 401 });

  // Ten a day, counted apart from its links.
  const path = `made/library/device/${mine.split('.')[0]}`;
  const { data, version } = made.get(path);
  made.set(path, { data: JSON.stringify({ ...JSON.parse(data), count: 9 }), version });
  await createCode(origin, mine);
  const { status, error } = await ask(`/api/sync?create=${newID()}`, { method: 'POST', credential: mine });
  assert.equal(status, 429);
  assert.match(error, /too many times today/);
  assert.equal((await ask('/api/share', { method: 'POST', credential: mine, body: await sampleShare('Ada') })).status, 201);
  await createCode(origin, key);
});
