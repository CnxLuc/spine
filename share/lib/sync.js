// A share key can issue access to a private library. Paired devices get a
// signed, library-specific credential, never the share key. The credential
// contains a digest of a random secret. Only the opt-in MCP endpoint receives the secret.
import { createHmac, timingSafeEqual } from 'node:crypto';
import { authorized } from './key.js';

const headers = {
  'cache-control': 'private, no-store',
  'access-control-allow-origin': '*',
  'access-control-allow-methods': 'GET, POST, PUT, DELETE, OPTIONS',
  'access-control-allow-headers': 'authorization, content-type',
  'access-control-max-age': '86400',
};
const json = (body, status = 200) => Response.json(body, { status, headers });
const sign = (id, key) => createHmac('sha256', key).update('spine-sync-v1/' + id).digest('base64url');
const validID = /^[A-Za-z0-9_-]{43}$/;
const fileID = /^[0-9a-f]{32}$/;
const limit = 4 * 1024 * 1024;

function signed(id, signature, key) {
  return key?.length >= 16 && validID.test(id) && validID.test(signature) &&
    timingSafeEqual(Buffer.from(sign(id, key)), Buffer.from(signature));
}

// The library a request is paired with, or null. A paired device can also make
// share links, and this is how the share server knows which links are its own.
export function pairedLibrary(request, key) {
  const auth = /^Bearer ([\w-]{43})\.([\w-]{43})$/.exec(request.headers.get('authorization') ?? '');
  return auth && signed(auth[1], auth[2], key) ? auth[1] : null;
}

// The encryptedLibrary transport for a single authenticated MCP request.
// Never accept storage paths or conditional body overwrites from a client.
export function libraryFiles(id, signature, key, store) {
  if (!signed(id, signature, key)) throw new Error('Invalid pairing code.');
  const path = name => {
    if (name !== 'index' && !fileID.test(name)) throw new Error('Invalid library file.');
    return 'sync/v1/' + id + '/' + name;
  };
  return {
    read: name => store.read(path(name)),
    async write(name, payload) {
      if (JSON.stringify(payload).length > limit) throw Object.assign(new Error('Too large.'), { status: 413 });
      if (name !== 'index' && payload.version !== null) throw new Error('Invalid body write.');
      if (!await store.write(path(name), payload.data, payload.version)) {
        throw Object.assign(new Error('Conflict.'), { status: 409 });
      }
    },
    async remove(name) {
      if (name === 'index') throw new Error('Cannot delete index.');
      await store.remove(path(name));
    },
  };
}

export function blobSyncStore({ get, put, del, BlobPreconditionFailedError }) {
  return {
    async read(path) {
      // Encrypted base64url blobs do not benefit from CDN compression, which
      // weakens the ETag to W/"..." and breaks strong If-Match checks.
      const result = await get(path, {
        access: 'private', useCache: false, headers: { 'accept-encoding': 'identity' },
      });
      if (!result || result.statusCode !== 200) return null;
      return {
        version: result.blob.etag.replace(/^W\//, ''),
        data: await new Response(result.stream).text(),
      };
    },
    async write(path, data, version) {
      try {
        await put(path, data, {
          access: 'private', addRandomSuffix: false, allowOverwrite: version !== null,
          ...(version === null ? {} : { ifMatch: version }),
        });
        return true;
      } catch (error) {
        if (error instanceof BlobPreconditionFailedError || (version === null && /already exists/i.test(error.message))) return false;
        throw error;
      }
    },
    remove: path => del(path),
  };
}

export async function syncRequest(request, { key, setupKey, store }) {
  if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers });
  const query = new URL(request.url).searchParams;
  if (request.method === 'POST') {
    if (!key || key.length < 16) return json({}, 503);
    const owner = authorized(request, key);
    if (!owner && !authorized(request, setupKey)) return json({}, 401);
    const id = query.get('create');
    if (!validID.test(id)) return json({}, 400);
    // The setup key can provision a new library, never reissue access to
    // one that already has data. Only the server key signs credentials.
    if (!owner) {
      try {
        if (await store.read('sync/v1/' + id + '/index')) return json({}, 409);
      } catch {
        return json({}, 503);
      }
    }
    return json({ signature: sign(id, key) });
  }
  const library = pairedLibrary(request, key);
  if (!library) return json({}, 401);
  const name = query.get('file') ?? 'index';
  if (name !== 'index' && !fileID.test(name)) return json({}, 400);
  const path = 'sync/v1/' + library + '/' + name;
  try {
    if (request.method === 'GET') {
      const found = await store.read(path);
      if (!found) return json({ missing: true }, 404);
      return json(found);
    }
    if (request.method === 'DELETE' && name !== 'index') {
      await store.remove(path);
      return json({ ok: true });
    }
    if (request.method !== 'PUT') return json({}, 405);
    if (Number(request.headers.get('content-length')) > limit) return json({}, 413);
    const text = await request.text();
    if (text.length > limit) return json({}, 413);
    const { data, version } = JSON.parse(text);
    if (typeof data !== 'string' || !/^[A-Za-z0-9_-]{38,}$/.test(data)) return json({}, 400);
    if (version !== null && (name !== 'index' || typeof version !== 'string' || !/^[\w".-]{1,160}$/.test(version))) return json({}, 400);
    const written = await store.write(path, data, version);
    return written ? json({ ok: true }) : json({}, 409);
  } catch (error) {
    return json({}, error instanceof SyntaxError ? 400 : 503);
  }
}
