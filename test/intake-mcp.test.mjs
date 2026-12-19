import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdir, mkdtemp, stat, readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { runInNewContext } from 'node:vm';
import { build } from 'esbuild';
import { startShareServer } from './share-server.mjs';
import { connect, createCode } from '../src/shared/sync-transport.js';
import { mcpRequest } from '../share/api/mcp.js';

const url = 'https://example.org/harbour';
const article = { url, title: 'Arrival', markdown: '## Heading\nA lamp in the harbour.', byline: 'Ada' };
const request = (method, params, id = 1) => ({ jsonrpc: '2.0', method, id, params });
const call = (name, args = {}) => request('tools/call', { name: 'spine_' + name, arguments: args });

function noSecrets(text, code) {
  assert.ok(!/spine1\.|authorization:|bearer /i.test(text) && !code.split('.').slice(1).some(key => text.includes(key)), 'private output leaked');
}

async function setup(t) {
  const server = await startShareServer();
  t.after(() => server.close());
  const code = await createCode(server.origin, server.key);
  async function send(data, { method = 'POST', auth = code, store = server.syncStore } = {}) {
    const req = new Request('https://example.org/api/mcp', {
      method, headers: auth ? { authorization: 'Bearer ' + auth, 'content-type': 'application/json' } : {},
      body: method === 'POST' ? typeof data === 'string' ? data : JSON.stringify(data) : undefined,
    });
    const result = await mcpRequest(req, { key: server.key, store });
    const text = await result.text();
    noSecrets(text, code);
    assert.equal(result.headers.get('cache-control'), 'private, no-store');
    return { status: result.status, headers: result.headers, data: text && JSON.parse(text) };
  }
  return { ...server, code, send, remote: await connect(server.origin, code) };
}

test('HTTP authenticates every RPC, rejects bad signatures, supports CORS, versions and notifications', async t => {
  const { send, code, key, files } = await setup(t);
  const preflight = await send(null, { method: 'OPTIONS', auth: null });
  assert.equal(preflight.status, 204);
  assert.match(preflight.headers.get('access-control-allow-headers'), /authorization/);
  assert.equal((await send(null, { method: 'GET' })).status, 405);
  for (const auth of [null, 'bad', key, code.slice(0, -1) + (code.endsWith('x') ? 'y' : 'x')]) {
    const result = await send(call('add', article), { auth });
    assert.equal(result.status, 401);
    assert.ok(result.headers.has('www-authenticate'));
  }
  assert.equal((await send('{')).status, 400);
  assert.equal((await send({})).data.error.code, -32600);
  assert.equal((await send(request('unknown'))).data.error.code, -32601);
  assert.equal((await send(call('unknown'))).data.error.code, -32602);
  assert.deepEqual((await send(request('ping'))).data.result, {});
  for (const protocolVersion of ['2024-11-05', '2025-03-26']) {
    const init = (await send(request('initialize', { protocolVersion }))).data.result;
    assert.equal(init.protocolVersion, protocolVersion);
    assert.match(init.instructions, /##/);
  }
  assert.equal((await send({ jsonrpc: '2.0', method: 'notifications/initialized' })).status, 202);
  assert.equal((await send({ ...call('add', article), id: undefined })).status, 202);
  assert.deepEqual((await send(request('tools/list'))).data.result.tools.map(t => t.name), ['spine_add', 'spine_list', 'spine_get', 'spine_remove']);
  assert.equal(files.size, 0);
  const vercel = JSON.parse(await readFile('share/vercel.json'));
  assert.equal(vercel.functions['api/mcp.js'].maxDuration, 30);
  assert.equal(new RegExp('^' + vercel.rewrites[0].source.replace(':id', '') + '$').test('/api/mcp'), false);
});

test('HTTP store and paired HTTP sync interoperate, isolate libraries and only persist ciphertext', async t => {
  const { send, remote, files, origin, key } = await setup(t);
  const tool = async (name, args) => (await send(call(name, args))).data.result;
  assert.equal((await tool('add', article)).structuredContent.status, 'created');
  assert.ok((await tool('add', article)).isError);
  assert.match((await tool('list')).content[0].text, /Arrival/);
  assert.equal((await tool('list', { format: 'json' })).structuredContent.count, 1);
  assert.equal((await tool('get', { url, max_chars: 4 })).structuredContent.text, 'Head');
  const { value } = await remote.read();
  const snapshot = (await remote.read(value.items[url].body)).value;
  assert.deepEqual(snapshot.blocks, ['<h2>Heading</h2>', '<p>A lamp in the harbour.</p>']);
  assert.equal((await tool('add', { ...article, overwrite: true })).structuredContent.status, 'updated');
  assert.equal(files.size, 2);
  assert.ok(!/Arrival|harbour|example\.org/.test(JSON.stringify([...files])));
  const second = await createCode(origin, key);
  assert.equal((await send(call('list', { format: 'json' }), { auth: second })).data.result.structuredContent.total, 0);
  assert.equal((await tool('remove', { url })).structuredContent.status, 'removed');
  assert.ok((await remote.read()).value.items[url].removed);
  assert.equal(files.size, 1);
  assert.ok((await tool('get', { url })).isError);
  assert.ok((await tool('add', { title: 'No body' })).isError);
});

test('HTTP keeps exceptions private and retries a store precondition failure', async t => {
  const { send, code, syncStore } = await setup(t);
  const store = { read() { throw new Error('Authorization: Bearer ' + code); } };
  assert.ok((await send(call('list'), { store })).data.result.isError);
  let attempts = 0;
  const conflict = { ...syncStore, write(path, ...rest) {
    if (path.endsWith('/index') && ++attempts < 3) return false;
    return syncStore.write(path, ...rest);
  } };
  assert.equal((await send(call('add', article), { store: conflict })).data.result.structuredContent.status, 'created');
  assert.equal(attempts, 3);
});

function run(script, args, stdin, env, code) {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [script, ...args], { env: { PATH: process.env.PATH, ...env } });
    let out = '', err = '';
    child.stdout.on('data', data => { out += data; });
    child.stderr.on('data', data => { err += data; });
    child.on('error', reject);
    child.on('close', status => {
      try { noSecrets(out + err, code); } catch (error) { reject(error); return; }
      resolve({ status, out, err });
    });
    child.stdin.end(stdin);
  });
}

test('local stdio handles JSON lines, structured tools, redaction, errors and legacy initialize', async t => {
  const { code, origin } = await setup(t);
  const messages = [request('initialize', { protocolVersion: '2024-11-05' }), { jsonrpc: '2.0', method: 'notifications/initialized' },
    request('tools/list'), request('ping'), call('add', article), call('list'), call('get', { url }), call('add', article),
    call('remove', { url }), request('bogus'), request('ping', {}, code)];
  const result = await run('mcp/spine-mcp.mjs', [], messages.map(m => JSON.stringify(m)).join('\n') + '\n{\n',
    { SPINE_SYNC_CODE: code, SPINE_SYNC_SERVER: origin }, code);
  assert.equal(result.status, 0);
  assert.equal(result.err, '');
  const lines = result.out.trim().split('\n').map(line => JSON.parse(line));
  assert.equal(lines.length, 11);
  assert.equal(lines[0].result.protocolVersion, '2024-11-05');
  assert.equal(lines[1].result.tools.length, 4);
  assert.deepEqual(lines[2].result, {});
  assert.equal(lines[3].result.structuredContent.status, 'created');
  assert.match(lines[4].result.content[0].text, /Arrival/);
  assert.equal(lines[5].result.structuredContent.words, 5);
  assert.ok(lines[6].result.isError);
  assert.equal(lines[7].result.structuredContent.status, 'removed');
  assert.equal(lines[8].error.code, -32601);
  assert.equal(lines[10].error.code, -32700);
});

test('CLI setup via stdin keeps credentials private, saves with 0600 and runs all four commands', async t => {
  const { code, origin } = await setup(t);
  const HOME = await mkdtemp(join(tmpdir(), 'spine-intake-'));
  const cli = (args, input = '') => run('tools/spine-intake.mjs', args, input, { HOME, SPINE_SYNC_SERVER: origin }, code);
  assert.equal((await cli(['setup', '--code-stdin'], code + '\n')).status, 0);
  assert.equal((await stat(join(HOME, '.config/spine/sync.json'))).mode & 0o777, 0o600);
  assert.equal((await cli(['setup', '--code-stdin'], code + '!')).status, 1);
  const add = await cli(['add', '--title', article.title, '--site', 'Source', '--url', url], article.markdown);
  assert.equal(JSON.parse(add.out).siteName, 'Source');
  assert.equal(JSON.parse((await cli(['list', '--limit', '1', '--json'])).out).total, 1);
  assert.equal(JSON.parse((await cli(['get', url, '--offset', '1', '--max-chars', '4'])).out).text, 'eadi');
  assert.equal(JSON.parse((await cli(['remove', url])).out).status, 'removed');
});

test('the actual iOS sync bridge passes replacement blocks, metadata and integer words to Swift', async t => {
  const { code, send, origin } = await setup(t);
  const bundle = await build({ entryPoints: ['ios/web/sync.js'], write: false, bundle: true });
  let row, applied;
  const window = { webkit: { messageHandlers: { library: { postMessage(change) {
    if (change.type === 'scan') return row ? [row] : [];
    if (change.type === 'apply') {
      applied = change;
      row = { url, base: change.item, preview: false, added: change.item.added, highlights: change.highlights, revision: 'v1' };
      return true;
    }
    if (change.type !== 'paired') throw new Error('Unexpected bridge call');
  } } } } };
  runInNewContext(bundle.outputFiles[0].text, {
    window, URL, TextEncoder, TextDecoder, crypto, Blob, Response, btoa, atob, CompressionStream, DecompressionStream,
    AbortSignal, fetch: (url, options) => {
      const parsed = new URL(url);
      return fetch(origin + parsed.pathname + parsed.search, options);
    },
  });
  await send(call('add', article));
  await window.syncLibrary(code);
  const first = row.base.body;
  await send(call('add', { ...article, overwrite: true, markdown: '## New\nFull text.' }));
  await window.syncLibrary(code);
  assert.notEqual(first, row.base.body);
  assert.equal(applied.expected, 'v1');
  assert.equal(applied.localURL, url);
  assert.equal(applied.snapshot.blocks.join(''), '<h2>New</h2><p>Full text.</p>');
  assert.equal(applied.snapshot.words, 2);
  assert.equal(applied.snapshot.meta.preview, false);
  assert.equal(applied.snapshot.meta.byline, 'Ada');
});

test('Aside setup reads only the current setting, respects a disconnect and rejects a damaged log', async t => {
  const { origin, code } = await setup(t);
  const HOME = await mkdtemp(join(tmpdir(), 'spine-aside-'));
  const root = join(HOME, 'Library/Application Support/Aside/Default/Local Extension Settings/hbaekihlobpbmhciebgibgeljinadcib');
  await mkdir(root, { recursive: true, mode: 0o700 });
  const file = join(root, '000003.log');
  const bootstrap = () => run('tools/spine-intake.mjs', ['setup', '--from-aside'], '', { HOME }, code);
  // Standalone LevelDB WriteBatch fixtures. Include a decoy key.
  function record(key, saved) {
    const header = Buffer.alloc(12);
    header.writeUInt32LE(1, 8);
    const value = saved && Buffer.from(JSON.stringify(saved));
    const payload = Buffer.concat([header, Buffer.from([value ? 1 : 0, key.length]), Buffer.from(key),
      ...(value ? [Buffer.from([128 | (value.length & 127), value.length >> 7]), value] : [])]);
    const frame = Buffer.alloc(7);
    frame.writeUInt16LE(payload.length, 4);
    frame[6] = 1;
    let crc = 0xffffffff;
    for (const byte of [1, ...payload]) {
      crc ^= byte;
      for (let i = 0; i < 8; i++) crc = (crc >>> 1) ^ (0x82f63b78 * (crc & 1));
    }
    frame.writeUInt32LE((((~crc >>> 15) | (~crc << 17)) + 0xa282ead8) >>> 0, 0);
    return Buffer.concat([frame, payload]);
  }
  const paired = record('librarySync', { server: origin, code });
  const decoy = record('other', { server: origin, code });
  await writeFile(file, Buffer.concat([paired, decoy, record('librarySync', null)]), { mode: 0o600 });
  assert.equal((await bootstrap()).status, 1);
  await writeFile(file, Buffer.concat([paired, decoy.subarray(0, 20)]));
  assert.equal((await bootstrap()).status, 1);
  await writeFile(file, Buffer.concat([paired, decoy]));
  assert.equal((await bootstrap()).status, 0);
  const result = await run('tools/spine-intake.mjs', ['list', '--json'], '', { HOME }, code);
  assert.equal(JSON.parse(result.out).total, 0);
});

test('credential-like article content cannot be echoed in tool results, even after pagination', async t => {
  const { code, send, remote } = await setup(t);
  assert.ok((await send(call('add', { ...article, title: code }))).data.result.isError);
  const body = crypto.randomUUID().replaceAll('-', '');
  await remote.write(body, { meta: { title: 'Example', url }, words: 1, blocks: ['<p>' + code + '</p>'] });
  await remote.write('index', { v: 1, items: { [url]: { body, added: 100, preview: false, marks: {}, position: null } } });
  const result = await send(call('get', { url, offset: 7 }));
  assert.ok(result.data.result.structuredContent.text.length < 10);
});
