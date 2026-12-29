import assert from 'node:assert/strict';
import { createHash, createHmac, randomBytes } from 'node:crypto';
import test from 'node:test';
import { mcpRequest } from '../share/api/mcp.js';
import { oauthRequest } from '../share/lib/oauth.js';

const KEY = 'test-share-key-with-at-least-32-chars';

function makePairingCode(key = KEY) {
  const raw = randomBytes(32);
  const id = createHash('sha256').update(raw).digest('base64url');
  const sig = createHmac('sha256', key).update('spine-sync-v1/' + id).digest('base64url');
  return 'spine1.' + raw.toString('base64url') + '.' + sig;
}

function memoryStore() {
  const files = new Map();
  let seq = 1;
  return {
    async read(path) { return files.get(path) ?? null; },
    async write(path, data, version) {
      const current = files.get(path);
      if (version === null ? Boolean(current) : current?.version !== version) return false;
      files.set(path, { data, version: '"v' + seq++ + '"' });
      return true;
    },
    async remove(path) { files.delete(path); },
  };
}

test('MCP OAuth 2.0 discovery, DCR, PKCE authorize/token exchange, and authenticated MCP call', async () => {
  const store = memoryStore();
  const pairingCode = makePairingCode();
  const origin = 'https://read-with-spine.vercel.app';

  // 1. Unauthenticated /api/mcp advertises resource_metadata
  const unauth = await mcpRequest(new Request(origin + '/api/mcp', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'ping' }),
  }), { key: KEY, store });
  assert.equal(unauth.status, 401);
  assert.match(unauth.headers.get('www-authenticate') ?? '', /resource_metadata="https:\/\/read-with-spine\.vercel\.app\/\.well-known\/oauth-protected-resource"/);

  // An assistant with only the address finds the steps.
  assert.match((await unauth.json()).error.message, /https:\/\/read-with-spine\.vercel\.app\/llms\.txt/);

  // 2. Protected resource & authorization server metadata
  const prm = await (await oauthRequest(new Request(origin + '/api/oauth?step=protected-resource'), { key: KEY })).json();
  assert.equal(prm.resource, origin + '/api/mcp');
  assert.deepEqual(prm.authorization_servers, [origin]);

  const asm = await (await oauthRequest(new Request(origin + '/api/oauth?step=authorization-server'), { key: KEY })).json();
  assert.equal(asm.issuer, origin);
  assert.equal(asm.registration_endpoint, origin + '/api/oauth?step=register');
  assert.deepEqual(asm.code_challenge_methods_supported, ['S256']);

  // 3. Dynamic Client Registration
  const redirectUri = 'https://client.example.com/oauth/callback';
  const regRes = await oauthRequest(new Request(origin + '/api/oauth?step=register', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ client_name: 'Grok Bot', redirect_uris: [redirectUri] }),
  }), { key: KEY });
  assert.equal(regRes.status, 201);
  const reg = await regRes.json();
  assert.match(reg.client_id, /^spine_client1\./);

  // Reject unsafe redirect_uri
  const badReg = await oauthRequest(new Request(origin + '/api/oauth?step=register', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ client_name: 'Bad', redirect_uris: ['javascript:alert(1)'] }),
  }), { key: KEY });
  assert.equal(badReg.status, 400);

  // 4. GET authorize renders locked-down HTML form
  const verifier = randomBytes(32).toString('base64url');
  const challenge = createHash('sha256').update(verifier).digest('base64url');
  const state = 'xyz-state-123';
  const authUrl = new URL(origin + '/api/oauth');
  authUrl.searchParams.set('step', 'authorize');
  authUrl.searchParams.set('response_type', 'code');
  authUrl.searchParams.set('client_id', reg.client_id);
  authUrl.searchParams.set('redirect_uri', redirectUri);
  authUrl.searchParams.set('code_challenge', challenge);
  authUrl.searchParams.set('code_challenge_method', 'S256');
  authUrl.searchParams.set('state', state);

  const formRes = await oauthRequest(new Request(authUrl), { key: KEY });
  assert.equal(formRes.status, 200);
  const html = await formRes.text();
  assert.match(html, /Connect Grok Bot to Spine/);
  const reqToken = html.match(/name="req" value="([^"]+)"/)?.[1];
  assert.ok(reqToken);

  // Invalid pairing code stays on authorize page with 400 and does not echo secret
  const wrongSubmit = await oauthRequest(new Request(origin + '/api/oauth?step=authorize', {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ req: reqToken, code: 'spine1.wrong.value' }),
  }), { key: KEY });
  assert.equal(wrongSubmit.status, 400);
  const wrongHtml = await wrongSubmit.text();
  assert.doesNotMatch(wrongHtml, /spine1\.wrong/);

  // 5. Valid pairing code redirects with short-lived authorization code
  const okSubmit = await oauthRequest(new Request(origin + '/api/oauth?step=authorize', {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ req: reqToken, code: pairingCode }),
  }), { key: KEY });
  assert.equal(okSubmit.status, 302);
  const loc = new URL(okSubmit.headers.get('location'));
  assert.equal(loc.origin + loc.pathname, redirectUri);
  assert.equal(loc.searchParams.get('state'), state);
  const authCode = loc.searchParams.get('code');
  assert.match(authCode, /^spine_ac1\./);

  // 6. Token exchange rejects wrong PKCE verifier
  const badTok = await oauthRequest(new Request(origin + '/api/oauth?step=token', {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'authorization_code',
      code: authCode,
      redirect_uri: redirectUri,
      client_id: reg.client_id,
      code_verifier: randomBytes(32).toString('base64url'),
    }),
  }), { key: KEY });
  assert.equal(badTok.status, 400);

  // 7. Token exchange succeeds with matching PKCE verifier
  const tokRes = await oauthRequest(new Request(origin + '/api/oauth?step=token', {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'authorization_code',
      code: authCode,
      redirect_uri: redirectUri,
      client_id: reg.client_id,
      code_verifier: verifier,
    }),
  }), { key: KEY });
  assert.equal(tokRes.status, 200);
  const tok = await tokRes.json();
  assert.equal(tok.token_type, 'Bearer');
  assert.match(tok.access_token, /^spine_oauth1\./);
  assert.notEqual(tok.access_token, pairingCode);

  // 8. Sealed OAuth access token authenticates /api/mcp and writes/reads encrypted library
  const addRes = await mcpRequest(new Request(origin + '/api/mcp', {
    method: 'POST',
    headers: { 'content-type': 'application/json', authorization: 'Bearer ' + tok.access_token },
    body: JSON.stringify({
      jsonrpc: '2.0',
      id: 2,
      method: 'tools/call',
      params: {
        name: 'spine_add',
        arguments: {
          title: 'OAuth Smoke Article',
          url: 'https://example.org/oauth-smoke',
          markdown: '## Opening\n\nSaved cleanly via MCP OAuth.',
        },
      },
    }),
  }), { key: KEY, store });
  assert.equal(addRes.status, 200);
  const added = await addRes.json();
  assert.equal(added.result.structuredContent.status, 'created');

  // Direct spine1 pairing code still reads the exact same library
  const listRes = await mcpRequest(new Request(origin + '/api/mcp', {
    method: 'POST',
    headers: { 'content-type': 'application/json', authorization: 'Bearer ' + pairingCode },
    body: JSON.stringify({
      jsonrpc: '2.0',
      id: 3,
      method: 'tools/call',
      params: { name: 'spine_list', arguments: { format: 'json' } },
    }),
  }), { key: KEY, store });
  assert.equal(listRes.status, 200);
  const listed = await listRes.json();
  assert.equal(listed.result.structuredContent.total, 1);
  assert.equal(listed.result.structuredContent.items[0].title, 'OAuth Smoke Article');
});

test('a program on this computer may listen on any port, and nothing else may differ', async () => {
  const origin = 'https://read-with-spine.vercel.app';
  const register = async uris => (await (await oauthRequest(new Request(origin + '/api/oauth?step=register', {
    method: 'POST', headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ client_name: 'Claude Code', redirect_uris: uris }),
  }), { key: KEY })).json()).client_id;
  const local = await register(['http://localhost/callback', 'http://127.0.0.1/callback/abc']);
  const remote = await register(['https://client.example.com/callback']);
  const status = async (client, redirect) => (await oauthRequest(new Request(origin + '/api/oauth?' + new URLSearchParams({
    step: 'authorize', response_type: 'code', client_id: client, redirect_uri: redirect,
    code_challenge: 'a'.repeat(43), code_challenge_method: 'S256',
  })), { key: KEY })).status;
  for (const uri of ['http://localhost/callback', 'http://localhost:61628/callback', 'http://127.0.0.1:5000/callback/abc']) {
    assert.equal(await status(local, uri), 200, uri);
  }
  for (const uri of ['http://localhost:61628/other', 'http://127.0.0.1:5000/callback', 'http://localhost:1/callback?x=1', 'https://localhost:1/callback',
    'http://me@localhost:1/callback', 'http://localhost.example.com:1/callback', 'http://example.com/callback', 'not a url']) {
    assert.equal(await status(local, uri), 400, uri);
  }
  assert.equal(await status(remote, 'https://client.example.com/callback'), 200);
  assert.equal(await status(remote, 'https://client.example.com:8443/callback'), 400);
});
