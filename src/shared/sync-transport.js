// Only the digest and a server-issued signature travel in the Authorization
// header. Binding each ciphertext to its name prevents file substitution.
const utf8 = new TextEncoder();
function encode(bytes) {
  let binary = '';
  for (let at = 0; at < bytes.length; at += 8192) binary += String.fromCharCode(...bytes.subarray(at, at + 8192));
  return btoa(binary).replaceAll('+', '-').replaceAll('/', '_').replace(/=+$/, '');
}
const decode = text => Uint8Array.from(atob(text.replaceAll('-', '+').replaceAll('_', '/')), c => c.charCodeAt(0));
const digest = async bytes => encode(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)));
const zip = async (bytes, stream) => new Uint8Array(await new Response(new Blob([bytes]).stream().pipeThrough(stream)).arrayBuffer());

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

export async function connect(server, code) {
  const match = /^spine1\.([\w-]{43})\.([\w-]{43})$/.exec(code.trim());
  if (!match) throw new Error('Paste the entire pairing code from Spine’s settings.');
  const raw = decode(match[1]);
  const token = await digest(raw) + '.' + match[2];
  const key = await crypto.subtle.importKey('raw', raw, 'AES-GCM', false, ['encrypt', 'decrypt']);
  const params = (name, iv) => ({ name: 'AES-GCM', iv, additionalData: utf8.encode('spine1/' + name) });
  return {
    async read(name = 'index') {
      const response = await ask(server, token, name === 'index' ? '' : '?file=' + name);
      if (!response) return { version: null, value: { v: 1, items: {} } };
      const bytes = decode(response.data);
      const opened = await crypto.subtle.decrypt(params(name, bytes.slice(0, 12)), key, bytes.slice(12));
      const json = await zip(opened, new DecompressionStream('gzip'));
      return { version: response.version, value: JSON.parse(new TextDecoder().decode(json)) };
    },
    async write(name, value, version = null) {
      const iv = crypto.getRandomValues(new Uint8Array(12));
      const bytes = await zip(utf8.encode(JSON.stringify(value)), new CompressionStream('gzip'));
      const sealed = await crypto.subtle.encrypt(params(name, iv), key, bytes);
      const result = new Uint8Array(12 + sealed.byteLength);
      result.set(iv);
      result.set(new Uint8Array(sealed), 12);
      return ask(server, token, name === 'index' ? '' : '?file=' + name, 'PUT', { version, data: encode(result) });
    },
    remove: name => ask(server, token, '?file=' + name, 'DELETE'),
  };
}
