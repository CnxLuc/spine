import { encryptedLibrary } from '../lib/encrypted-library.js';
import { blobSyncStore, libraryFiles } from '../lib/sync.js';
import { pageTools } from '../lib/intake.js';
import { failure, rpc, serialize } from '../lib/mcp.js';
import { resolvePairingCode } from '../lib/oauth.js';

const headers = {
  'cache-control': 'private, no-store',
  'content-type': 'application/json',
  'access-control-allow-origin': '*',
  'access-control-allow-methods': 'POST, OPTIONS',
  'access-control-allow-headers': 'authorization, content-type, mcp-session-id, mcp-protocol-version',
};
const response = (data, status, extra) => new Response(data ? serialize(data) : null, { status, headers: { ...headers, ...extra } });

export async function mcpRequest(request, { key, store }) {
  if (request.method === 'OPTIONS') return response(null, 204);
  if (request.method !== 'POST') return response(failure(null, -32600, 'Method not allowed.'), 405, { allow: 'POST, OPTIONS' });
  const bearer = request.headers.get('authorization')?.match(/^Bearer (\S+)$/i)?.[1] ?? '';
  const code = resolvePairingCode(bearer, key);
  let remote;
  try {
    remote = await encryptedLibrary(code, (id, signature) => libraryFiles(id, signature, key, store));
  } catch {
    const resourceMetadata = new URL('/.well-known/oauth-protected-resource', request.url).href;
    return response(failure(null, -32001, 'Unauthorized.'), 401, {
      'www-authenticate': `Bearer realm="spine-mcp", resource_metadata="${resourceMetadata}"`,
    });
  }
  const limit = 4 * 1024 * 1024;
  if (Number(request.headers.get('content-length')) > limit) return response(failure(null, -32600, 'Too large.'), 413);
  try {
    const text = await request.text();
    if (Buffer.byteLength(text) > limit) return response(failure(null, -32600, 'Too large.'), 413);
    const result = pageTools(await rpc(text, () => remote), text);
    if (!result) return response(null, 202);
    return response(result, [-32700, -32600].includes(result.error?.code) ? 400 : 200);
  } catch {
    return response(failure(null, -32603, 'Request failed.'), 500);
  }
}

export default {
  async fetch(request) {
    const store = blobSyncStore(await import('@vercel/blob'));
    return mcpRequest(request, { key: process.env.SHARE_KEY, store });
  },
};
