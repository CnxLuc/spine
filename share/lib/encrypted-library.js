// The /api/sync client authenticates with a digest and a server-issued
// signature. Binding each ciphertext to its name prevents file substitution.
import { IntakeError } from './intake-blocks.js';

export const UPDATE_REQUIRED = 'Update Spine before syncing this library.';
export function checkIndexVersion(index) {
  if (index?.v !== 1 && index?.v !== 2) throw new IntakeError(UPDATE_REQUIRED);
}

// A v1 writer reconstructs articles from a fixed list of fields. Upgrade
// before exposing any data it would discard, and never downgrade on deletion.
// A quote alone doesn't need this. A v1 writer keeps it unless it recolours
// that highlight, and current readers can put it back from the text.
export function indexForWrite(index, items = index.items) {
  const needsV2 = item => item.kind === 'book' || item.notes || item.bookMap || item.chapterNotes ||
    item.chapterProgress || item.bookMode || Object.values(item.marks ?? {}).some(mark =>
      mark.note != null || mark.chapter != null);
  const speed = index.readingSpeed;
  const hasSpeed = speed?.samples?.length > 0 || speed?.resetAt > 0;
  return { ...index, items, v: index.v === 2 || hasSpeed || Object.values(items).some(needsV2) ? 2 : 1 };
}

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
      let response;
      try { response = await files.read(name); }
      catch (error) {
        // Older HTTP transports only translate a missing index into null.
        if (name !== 'presence' || error.status !== 404) throw error;
      }
      if (!response && name === 'presence') return { version: null, value: null };
      if (!response && name !== 'index') throw new Error('Missing article.');
      if (!response) return { version: null, value: { v: 1, items: {} } };
      const bytes = decode(response.data);
      const opened = await crypto.subtle.decrypt(params(name, bytes.slice(0, 12)), key, bytes.slice(12));
      const json = await zip(opened, new DecompressionStream('gzip'));
      const value = JSON.parse(new TextDecoder().decode(json));
      if (name === 'index') checkIndexVersion(value);
      return { version: response.version, value };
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
