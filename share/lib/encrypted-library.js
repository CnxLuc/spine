// The /api/sync client authenticates with a digest and a server-issued
// signature. Binding each ciphertext to its name prevents file substitution.
const utf8 = new TextEncoder();
export function encode(bytes) {
  let binary = '';
  for (let at = 0; at < bytes.length; at += 8192) binary += String.fromCharCode(...bytes.subarray(at, at + 8192));
  return btoa(binary).replaceAll('+', '-').replaceAll('/', '_').replace(/=+$/, '');
}
const decode = text => Uint8Array.from(atob(text.replaceAll('-', '+').replaceAll('_', '/')), c => c.charCodeAt(0));
export const digest = async bytes => encode(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)));
const zip = async (bytes, stream) => new Uint8Array(await new Response(new Blob([bytes]).stream().pipeThrough(stream)).arrayBuffer());

export async function encryptedLibrary(code, transport) {
  const match = /^spine1\.([\w-]{43})\.([\w-]{43})$/.exec(code.trim());
  if (!match) throw new Error('Paste the entire pairing code from Spine’s settings.');
  const raw = decode(match[1]);
  if (encode(raw) !== match[1]) throw new Error('Invalid pairing code.');
  const files = transport(await digest(raw), match[2]);
  const key = await crypto.subtle.importKey('raw', raw, 'AES-GCM', false, ['encrypt', 'decrypt']);
  const params = (name, iv) => ({ name: 'AES-GCM', iv, additionalData: utf8.encode('spine1/' + name) });
  return {
    async read(name = 'index') {
      const response = await files.read(name);
      if (!response && name !== 'index') throw new Error('Missing article.');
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
      return files.write(name, { version, data: encode(result) });
    },
    remove: name => files.remove(name),
  };
}
