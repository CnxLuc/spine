// Stateless MCP OAuth 2.0 (RFC 9728, RFC 8414, RFC 7591, PKCE S256) for Spine.
// Tokens and short-lived auth codes are AES-256-GCM sealed with keys derived
// from SHARE_KEY; nothing is persisted in storage and no plaintext is logged.
import { createCipheriv, createDecipheriv, createHash, createHmac, randomBytes, timingSafeEqual } from 'node:crypto';
import { escape } from './intake-blocks.js';

const valid43 = /^[A-Za-z0-9_-]{43}$/;
const validChallenge = /^[A-Za-z0-9_-]{43,128}$/;
const validVerifier = /^[A-Za-z0-9._~-]{43,128}$/;
const customScheme = /^[a-z][a-z0-9+.-]{1,31}:\/\//i;
const forbiddenSchemes = /^(javascript|data|vbscript|file|blob):/i;

// How to connect, for people. Assistants read the same steps at /llms.txt.
const GUIDE = 'https://cnxluc.github.io/spine/assistant.html';

const cors = {
  'cache-control': 'private, no-store',
  'pragma': 'no-cache',
  'access-control-allow-origin': '*',
  'access-control-allow-methods': 'GET, POST, OPTIONS',
  'access-control-allow-headers': 'authorization, content-type, mcp-protocol-version',
};

const json = (body, status = 200) => Response.json(body, { status, headers: cors });

const signDigest = (id, key) => createHmac('sha256', key).update('spine-sync-v1/' + id).digest('base64url');
const deriveKey = (key, purpose) => createHash('sha256').update(purpose + '/' + key).digest();

function equal(a, b) {
  const ba = Buffer.from(String(a ?? ''));
  const bb = Buffer.from(String(b ?? ''));
  return ba.length === bb.length && timingSafeEqual(ba, bb);
}

function seal(key, purpose, payload) {
  const iv = randomBytes(12);
  const cipher = createCipheriv('aes-256-gcm', deriveKey(key, purpose), iv);
  cipher.setAAD(Buffer.from(purpose));
  const enc = Buffer.concat([cipher.update(JSON.stringify(payload), 'utf8'), cipher.final()]);
  return Buffer.concat([iv, cipher.getAuthTag(), enc]).toString('base64url');
}

function unseal(key, purpose, token) {
  try {
    const buf = Buffer.from(token, 'base64url');
    if (buf.length < 29) return null;
    const decipher = createDecipheriv('aes-256-gcm', deriveKey(key, purpose), buf.subarray(0, 12));
    decipher.setAAD(Buffer.from(purpose));
    decipher.setAuthTag(buf.subarray(12, 28));
    const text = Buffer.concat([decipher.update(buf.subarray(28)), decipher.final()]).toString('utf8');
    return JSON.parse(text);
  } catch {
    return null;
  }
}

export function validPairingCode(code, key) {
  if (!key || key.length < 16 || typeof code !== 'string') return false;
  const match = /^spine1\.([\w-]{43})\.([\w-]{43})$/.exec(code.trim());
  if (!match || !valid43.test(match[1]) || !valid43.test(match[2])) return false;
  const raw = Buffer.from(match[1], 'base64url');
  if (raw.length !== 32 || raw.toString('base64url') !== match[1]) return false;
  const id = createHash('sha256').update(raw).digest('base64url');
  return equal(signDigest(id, key), match[2]);
}

export function resolvePairingCode(bearer, key) {
  if (!bearer || !key || key.length < 16) return '';
  if (bearer.startsWith('spine1.')) return bearer;
  if (bearer.startsWith('spine_oauth1.')) {
    const data = unseal(key, 'spine-oauth-token-v1', bearer.slice('spine_oauth1.'.length));
    if (data?.v === 1 && typeof data.code === 'string' && validPairingCode(data.code, key)) return data.code;
  }
  return '';
}

function allowedRedirect(uri) {
  if (typeof uri !== 'string' || uri.length > 2048 || forbiddenSchemes.test(uri)) return false;
  let parsed;
  try { parsed = new URL(uri); } catch { return false; }
  if (parsed.hash) return false;
  if (parsed.protocol === 'https:') return Boolean(parsed.hostname);
  if (parsed.protocol === 'http:') return ['localhost', '127.0.0.1', '[::1]'].includes(parsed.hostname);
  return customScheme.test(uri);
}

// A program on the person's own computer, such as Claude Code or Codex, listens
// on whichever port is free, so there the port may differ (RFC 8252, 7.3).
// Everything else must match exactly.
function registeredRedirect(client, uri) {
  if (client.redirect_uris.includes(uri)) return true;
  if (!allowedRedirect(uri)) return false;
  const asked = new URL(uri);
  if (asked.protocol !== 'http:' || asked.username || asked.password) return false;
  asked.port = '';
  return client.redirect_uris.some(known => {
    const url = new URL(known);
    url.port = '';
    return url.href === asked.href;
  });
}

function isPrivateHost(hostname) {
  const host = hostname.replace(/^\[|\]$/g, '').toLowerCase();
  return host === 'localhost' || host.endsWith('.local') || host.endsWith('.internal') ||
    /^(127\.|10\.|192\.168\.|169\.254\.|0\.|172\.(1[6-9]|2\d|3[01])\.|::1$|fc|fd|fe80)/i.test(host);
}

async function resolveClient(clientId, key) {
  if (typeof clientId !== 'string' || !clientId) return null;
  if (clientId.startsWith('spine_client1.')) {
    const data = unseal(key, 'spine-oauth-client-v1', clientId.slice('spine_client1.'.length));
    if (data?.v === 1 && Array.isArray(data.redirect_uris)) return data;
    return null;
  }
  // MCP 2025-11-25 Client ID Metadata Document support (HTTPS URL client_id).
  if (clientId.startsWith('https://')) {
    let parsed;
    try { parsed = new URL(clientId); } catch { return null; }
    if (parsed.protocol !== 'https:' || isPrivateHost(parsed.hostname) || parsed.username || parsed.password) return null;
    try {
      const res = await fetch(clientId, {
        headers: { accept: 'application/json' },
        signal: AbortSignal.timeout(5000),
        redirect: 'error',
      });
      if (!res.ok) return null;
      const text = await res.text();
      if (text.length > 65536) return null;
      const doc = JSON.parse(text);
      if (doc?.client_id !== clientId || !Array.isArray(doc.redirect_uris)) return null;
      return {
        v: 1,
        name: typeof doc.client_name === 'string' ? doc.client_name.slice(0, 120) : parsed.hostname,
        redirect_uris: doc.redirect_uris.filter(allowedRedirect).slice(0, 10),
      };
    } catch {
      return null;
    }
  }
  return null;
}

function requestOrigin(request, configuredOrigin) {
  if (configuredOrigin && /^https?:\/\//i.test(configuredOrigin)) {
    return new URL(configuredOrigin).origin;
  }
  const url = new URL(request.url);
  const proto = request.headers.get('x-forwarded-proto')?.split(',')[0]?.trim();
  const host = request.headers.get('x-forwarded-host')?.split(',')[0]?.trim();
  if (proto && host && /^https?$/i.test(proto) && /^[a-z0-9.-]+(?::\d+)?$/i.test(host)) {
    return proto.toLowerCase() + '://' + host;
  }
  return url.origin;
}

function authorizePage({ clientName, reqToken, error = '' }) {
  const errHtml = error ? `<p class="err" role="alert">${escape(error)}</p>` : '';
  return new Response(`<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="robots" content="noindex,nofollow">
<title>Connect ${escape(clientName)} to Spine</title>
<style>
  body { font-family: -apple-system, BlinkMacSystemFont, system-ui, sans-serif; background: #faf9f6; color: #1d1d1f; margin: 0; padding: 40px 20px; display: flex; justify-content: center; }
  main { width: 100%; max-width: 440px; background: #fff; border: 1px solid #e6e4de; border-radius: 14px; padding: 28px; box-shadow: 0 2px 10px rgba(0,0,0,.04); }
  h1 { font-size: 20px; margin: 0 0 8px; }
  p { font-size: 14px; line-height: 1.5; color: #555; margin: 0 0 18px; }
  label { display: block; font-size: 13px; font-weight: 600; margin-bottom: 6px; }
  input[type=password] { width: 100%; box-sizing: border-box; padding: 10px 12px; font-size: 14px; border: 1px solid #ccc8be; border-radius: 8px; margin-bottom: 16px; }
  button { width: 100%; padding: 11px 16px; font-size: 14px; font-weight: 600; border: 0; border-radius: 8px; background: #1d4ed8; color: #fff; cursor: pointer; }
  button:hover { background: #1e40af; }
  .err { color: #b91c1c; background: #fef2f2; border: 1px solid #fecaca; border-radius: 8px; padding: 10px 12px; }
</style>
</head>
<body>
<main>
  <h1>Connect ${escape(clientName)} to Spine</h1>
  <p>Paste your Spine pairing code to allow <strong>${escape(clientName)}</strong> to access your synced library, see what you’re reading (including visible text and images), and read, save or remove articles, books, highlights and notes.</p>
  <p>To get the code on your iPhone or iPad, open Spine, then Settings &rarr; Assistant (MCP) &rarr; Copy pairing code. In the browser extension, it’s in Settings &rarr; Library sync. <a href="${GUIDE}" target="_blank" rel="noopener noreferrer">See the full guide</a></p>
  ${errHtml}
  <form method="POST" action="/api/oauth?step=authorize">
    <input type="hidden" name="req" value="${escape(reqToken)}">
    <label for="code">Library pairing code</label>
    <input id="code" name="code" type="password" autocomplete="off" spellcheck="false" required placeholder="spine1.…">
    <button type="submit">Authorize Spine access</button>
  </form>
</main>
</body>
</html>`, {
    status: error ? 400 : 200,
    headers: {
      'content-type': 'text/html; charset=utf-8',
      'cache-control': 'private, no-store',
      'referrer-policy': 'no-referrer',
      'x-frame-options': 'DENY',
      'content-security-policy': "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'",
    },
  });
}

async function readParams(request) {
  const ct = (request.headers.get('content-type') || '').toLowerCase();
  const text = await request.text();
  if (text.length > 65536) return null;
  if (ct.includes('application/json')) {
    try { return JSON.parse(text); } catch { return null; }
  }
  return Object.fromEntries(new URLSearchParams(text).entries());
}

export async function oauthRequest(request, { key, origin: configuredOrigin } = {}) {
  if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: cors });
  const url = new URL(request.url);
  const step = url.searchParams.get('step') || '';
  const origin = requestOrigin(request, configuredOrigin);

  if (step === 'protected-resource') {
    if (request.method !== 'GET') return json({ error: 'invalid_request' }, 405);
    return json({
      resource: origin + '/api/mcp',
      authorization_servers: [origin],
      bearer_methods_supported: ['header'],
      scopes_supported: ['spine:library'],
      resource_name: 'Spine',
      resource_documentation: GUIDE,
    });
  }

  if (step === 'authorization-server') {
    if (request.method !== 'GET') return json({ error: 'invalid_request' }, 405);
    return json({
      issuer: origin,
      authorization_endpoint: origin + '/api/oauth?step=authorize',
      token_endpoint: origin + '/api/oauth?step=token',
      registration_endpoint: origin + '/api/oauth?step=register',
      response_types_supported: ['code'],
      grant_types_supported: ['authorization_code'],
      token_endpoint_auth_methods_supported: ['none', 'client_secret_post'],
      code_challenge_methods_supported: ['S256'],
      scopes_supported: ['spine:library'],
      client_id_metadata_document_supported: true,
      service_documentation: GUIDE,
    });
  }

  if (!key || key.length < 16) return json({ error: 'server_error' }, 503);

  if (step === 'register') {
    if (request.method !== 'POST') return json({ error: 'invalid_request' }, 405);
    const body = await readParams(request);
    if (!body || !Array.isArray(body.redirect_uris) || !body.redirect_uris.length || body.redirect_uris.length > 10) {
      return json({ error: 'invalid_client_metadata', error_description: 'Supply 1 to 10 valid redirect_uris.' }, 400);
    }
    if (!body.redirect_uris.every(allowedRedirect)) {
      return json({ error: 'invalid_redirect_uri', error_description: 'Unsupported redirect_uri.' }, 400);
    }
    const name = typeof body.client_name === 'string' && body.client_name.trim()
      ? body.client_name.trim().slice(0, 120) : 'MCP client';
    const clientId = 'spine_client1.' + seal(key, 'spine-oauth-client-v1', {
      v: 1, name, redirect_uris: body.redirect_uris,
    });
    return json({
      client_id: clientId,
      client_id_issued_at: Math.floor(Date.now() / 1000),
      client_name: name,
      redirect_uris: body.redirect_uris,
      grant_types: ['authorization_code'],
      response_types: ['code'],
      token_endpoint_auth_method: 'none',
    }, 201);
  }

  if (step === 'authorize') {
    if (request.method === 'GET') {
      const responseType = url.searchParams.get('response_type');
      const clientId = url.searchParams.get('client_id') || '';
      const redirectUri = url.searchParams.get('redirect_uri') || '';
      const codeChallenge = url.searchParams.get('code_challenge') || '';
      const method = url.searchParams.get('code_challenge_method') || '';
      const state = url.searchParams.get('state') || '';
      const resource = url.searchParams.get('resource') || '';
      if (responseType !== 'code' || method !== 'S256' || !validChallenge.test(codeChallenge)) {
        return json({ error: 'invalid_request', error_description: 'Requires response_type=code and PKCE S256.' }, 400);
      }
      const client = await resolveClient(clientId, key);
      if (!client || !registeredRedirect(client, redirectUri)) {
        return json({ error: 'invalid_client', error_description: 'Unknown client or redirect_uri.' }, 400);
      }
      const reqToken = seal(key, 'spine-oauth-req-v1', {
        v: 1, client_id: clientId, client_name: client.name, redirect_uri: redirectUri,
        code_challenge: codeChallenge, state, resource, exp: Date.now() + 10 * 60_000,
      });
      return authorizePage({ clientName: client.name, reqToken });
    }
    if (request.method === 'POST') {
      const body = await readParams(request);
      const reqToken = typeof body?.req === 'string' ? body.req : '';
      const pending = unseal(key, 'spine-oauth-req-v1', reqToken);
      if (!pending || pending.v !== 1 || pending.exp < Date.now()) {
        return json({ error: 'invalid_request', error_description: 'Authorization session expired. Restart from the client.' }, 400);
      }
      const pairingCode = typeof body?.code === 'string' ? body.code.trim() : '';
      if (!validPairingCode(pairingCode, key)) {
        return authorizePage({
          clientName: pending.client_name || 'MCP client',
          reqToken,
          error: 'Invalid pairing code. Copy the whole code from Spine again. It starts with spine1.',
        });
      }
      const authCode = 'spine_ac1.' + seal(key, 'spine-oauth-code-v1', {
        v: 1, code: pairingCode, client_id: pending.client_id, redirect_uri: pending.redirect_uri,
        code_challenge: pending.code_challenge, resource: pending.resource || '', exp: Date.now() + 2 * 60_000,
      });
      const target = new URL(pending.redirect_uri);
      target.searchParams.set('code', authCode);
      if (pending.state) target.searchParams.set('state', pending.state);
      return new Response(null, {
        status: 302,
        headers: { location: target.toString(), 'cache-control': 'private, no-store', 'referrer-policy': 'no-referrer' },
      });
    }
    return json({ error: 'invalid_request' }, 405);
  }

  if (step === 'token') {
    if (request.method !== 'POST') return json({ error: 'invalid_request' }, 405);
    const body = await readParams(request);
    if (!body || body.grant_type !== 'authorization_code') {
      return json({ error: 'unsupported_grant_type' }, 400);
    }
    const rawCode = typeof body.code === 'string' ? body.code : '';
    const verifier = typeof body.code_verifier === 'string' ? body.code_verifier : '';
    const redirectUri = typeof body.redirect_uri === 'string' ? body.redirect_uri : '';
    let clientId = typeof body.client_id === 'string' ? body.client_id : '';
    if (!clientId) {
      const basic = request.headers.get('authorization')?.match(/^Basic (\S+)$/i)?.[1];
      if (basic) {
        const decoded = Buffer.from(basic, 'base64').toString('utf8');
        const idx = decoded.indexOf(':');
        if (idx > 0) clientId = decodeURIComponent(decoded.slice(0, idx));
      }
    }
    if (!rawCode.startsWith('spine_ac1.') || !validVerifier.test(verifier)) {
      return json({ error: 'invalid_grant' }, 400);
    }
    const data = unseal(key, 'spine-oauth-code-v1', rawCode.slice('spine_ac1.'.length));
    if (!data || data.v !== 1 || data.exp < Date.now()) return json({ error: 'invalid_grant' }, 400);
    if (!clientId || clientId !== data.client_id) return json({ error: 'invalid_grant' }, 400);
    if (!redirectUri || redirectUri !== data.redirect_uri) return json({ error: 'invalid_grant' }, 400);
    const expectedChallenge = createHash('sha256').update(verifier).digest('base64url');
    if (!equal(expectedChallenge, data.code_challenge)) return json({ error: 'invalid_grant' }, 400);
    if (!validPairingCode(data.code, key)) return json({ error: 'invalid_grant' }, 400);
    const accessToken = 'spine_oauth1.' + seal(key, 'spine-oauth-token-v1', {
      v: 1, code: data.code, iat: Date.now(),
    });
    return json({
      access_token: accessToken,
      token_type: 'Bearer',
      scope: 'spine:library',
    });
  }

  return json({ error: 'not_found' }, 404);
}
