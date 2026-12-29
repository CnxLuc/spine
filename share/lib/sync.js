// A share key can issue access to a private library, and so can the app on any
// iPhone or iPad (device.js), which can start one of its own. Paired devices get
// a signed, library-specific credential, never the share key. The credential
// contains a digest of a random secret. Only the opt-in MCP endpoint receives the secret.
import { counted } from './daily.js';
import { knownDevice } from './device.js';
import { authorized, isID, sign, signed, signedID } from './key.js';

const USE = 'spine-sync-v1';
// Libraries one device may start in a day. Nobody needs more than one or two.
const DAILY = 10;

const headers = {
  'cache-control': 'private, no-store',
  'access-control-allow-origin': '*',
  'access-control-allow-methods': 'GET, POST, PUT, DELETE, OPTIONS',
  'access-control-allow-headers': 'authorization, content-type, if-none-match',
  'access-control-expose-headers': 'etag',
  'access-control-max-age': '86400',
};
const json = (body, status = 200) => Response.json(body, { status, headers });
const fileID = /^[0-9a-f]{32}$/;
const mutable = name => name === 'index' || name === 'presence';
const limitFor = name => name === 'presence' ? 512 * 1024 : 4 * 1024 * 1024;
const strong = version => version.replace(/^W\//, '');

// The library a request is paired with, or null. A paired device can also make
// share links, and this is how the share server knows which links are its own.
export const pairedLibrary = (request, key) => signedID(USE, request, key);

// The encryptedLibrary transport for a single authenticated MCP request.
// Never accept storage paths or conditional body overwrites from a client.
export function libraryFiles(id, signature, key, store) {
  if (!signed(USE, id, signature, key)) throw new Error('Invalid pairing code.');
  const path = name => {
    if (!mutable(name) && !fileID.test(name)) throw new Error('Invalid library file.');
    return 'sync/v1/' + id + '/' + name;
  };
  return {
    read: name => store.read(path(name)),
    async write(name, payload) {
      if (Buffer.byteLength(JSON.stringify(payload)) > limitFor(name)) throw Object.assign(new Error('Too large.'), { status: 413 });
      if (!mutable(name) && payload.version !== null) throw new Error('Invalid body write.');
      if (!await store.write(path(name), payload.data, payload.version, { overwrite: name === 'presence' })) {
        throw Object.assign(new Error('Conflict.'), { status: 409 });
      }
    },
    async remove(name) {
      if (mutable(name)) throw new Error('Cannot delete ' + name + '.');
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
        version: strong(result.blob.etag),
        data: await new Response(result.stream).text(),
      };
    },
    async write(path, data, version, { overwrite = false } = {}) {
      try {
        await put(path, data, {
          access: 'private', addRandomSuffix: false, allowOverwrite: overwrite || version !== null,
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

export async function syncRequest(request, { key, setupKey, store, counts = store }) {
  if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers });
  const query = new URL(request.url).searchParams;
  if (request.method === 'POST') {
    if (!key || key.length < 16) return json({}, 503);
    const owner = authorized(request, key);
    const device = owner || authorized(request, setupKey) ? null : knownDevice(request, key);
    if (!owner && !device && !authorized(request, setupKey)) return json({}, 401);
    const id = query.get('create');
    if (!isID(id)) return json({}, 400);
    // The setup key and a device can provision a new library, never reissue
    // access to one that already has data. Only the server key signs credentials.
    if (!owner) {
      try {
        if (device && !(await counted(`library/${device}`, DAILY, counts))) {
          return json({ error: 'You’ve turned on sync too many times today. Try again tomorrow.' }, 429);
        }
        if (await store.read('sync/v1/' + id + '/index')) return json({}, 409);
      } catch {
        return json({}, 503);
      }
    }
    return json({ signature: sign(USE, id, key) });
  }
  const library = pairedLibrary(request, key);
  if (!library) return json({}, 401);
  const name = query.get('file') ?? 'index';
  if (!mutable(name) && !fileID.test(name)) return json({}, 400);
  const path = 'sync/v1/' + library + '/' + name;
  try {
    if (request.method === 'GET') {
      const found = await store.read(path);
      if (!found) return json({ missing: true }, 404);
      const etagHeaders = { ...headers, etag: found.version };
      const match = request.headers.get('if-none-match') || query.get('ifNoneMatch');
      if (mutable(name) && match && strong(match) === strong(found.version)) {
        return new Response(null, { status: 304, headers: etagHeaders });
      }
      return Response.json(found, { headers: etagHeaders });
    }
    if (request.method === 'DELETE' && !mutable(name)) {
      await store.remove(path);
      return json({ ok: true });
    }
    if (request.method !== 'PUT') return json({}, 405);
    const limit = limitFor(name);
    if (Number(request.headers.get('content-length')) > limit) return json({}, 413);
    const text = await request.text();
    if (Buffer.byteLength(text) > limit) return json({}, 413);
    const { data, version } = JSON.parse(text);
    if (typeof data !== 'string' || !/^[A-Za-z0-9_-]{38,}$/.test(data)) return json({}, 400);
    if (version !== null && (!mutable(name) || typeof version !== 'string' || !/^[\w".-]{1,160}$/.test(version))) return json({}, 400);
    const written = await store.write(path, data, version, { overwrite: name === 'presence' });
    return written ? json({ ok: true }) : json({}, 409);
  } catch (error) {
    return json({}, error instanceof SyntaxError ? 400 : 503);
  }
}
