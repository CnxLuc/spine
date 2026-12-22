// Who a request comes from: the owner, whose key opens everything, or somebody
// the server has signed for.
import { createHmac, timingSafeEqual } from 'node:crypto';

// Whether a request carries the owner's key. Only the owner's phone asks the
// server to fetch pages, and only the owner can change or delete any link.
export function authorized(request, key) {
  const given = Buffer.from((request.headers.get('authorization') ?? '').replace(/^Bearer\s+/i, ''));
  const wanted = Buffer.from(key ?? '');
  return wanted.length >= 16 && given.length === wanted.length && timingSafeEqual(given, wanted);
}

// A random id of 256 bits, or a digest of one.
export const isID = id => /^[A-Za-z0-9_-]{43}$/.test(id);

// The server's signature for an id. Whoever shows both gets at what the server
// keeps under the id, without an account. use says what for: a signature for
// one use is worth nothing for another.
export const sign = (use, id, key) => createHmac('sha256', key).update(`${use}/${id}`).digest('base64url');

export function signed(use, id, signature, key) {
  return key?.length >= 16 && isID(id) && isID(signature) && timingSafeEqual(Buffer.from(sign(use, id, key)), Buffer.from(signature));
}

// The id a request shows with its signature, as Bearer <id>.<signature>, or null.
export function signedID(use, request, key) {
  const [, id, signature] = /^Bearer ([\w-]{43})\.([\w-]{43})$/.exec(request.headers.get('authorization') ?? '') ?? [];
  return id && signed(use, id, signature, key) ? id : null;
}
