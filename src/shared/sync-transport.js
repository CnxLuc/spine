import { digest, encode, encryptedLibrary } from '../../share/lib/encrypted-library.js';

async function ask(server, token, query = '', method = 'GET', body) {
  const response = await fetch(server + '/api/sync' + query, {
    method, headers: { authorization: 'Bearer ' + token }, signal: AbortSignal.timeout(20000),
    cache: 'no-store', redirect: 'error', credentials: 'omit',
    body: body ? JSON.stringify(body) : undefined,
  });
  const reply = await response.json().catch(() => null);
  if (response.ok && reply) return reply;
  if (response.status === 404 && reply?.missing && method === 'GET' && !query) return null;
  const message = response.status === 401 ? 'Check the pairing code or server key.'
    : response.status === 413 ? 'An article or library is too large to sync.'
    : 'Sync couldn’t reach your library. Spine will try again.';
  throw Object.assign(new Error(message), { status: response.status });
}

export async function createCode(server, shareKey) {
  if (!shareKey) throw new Error('Add the share key under Advanced first.');
  const secret = crypto.getRandomValues(new Uint8Array(32));
  const { signature } = await ask(server, shareKey, '?create=' + await digest(secret), 'POST');
  return 'spine1.' + encode(secret) + '.' + signature;
}

// What a paired device shows the server: its library's id and the server's
// signature, worked out from the pairing code. The code's secret stays here.
export async function pairingToken(code) {
  let token;
  await encryptedLibrary(code, (id, signature) => {
    token = id + '.' + signature;
  });
  return token;
}

export function connect(server, code) {
  return encryptedLibrary(code, (id, signature) => {
    const token = id + '.' + signature;
    const query = name => name === 'index' ? '' : '?file=' + name;
    return {
      read: name => ask(server, token, query(name)),
      write: (name, payload) => ask(server, token, query(name), 'PUT', payload),
      remove: name => ask(server, token, query(name), 'DELETE'),
    };
  });
}
