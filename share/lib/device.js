// Anyone with Spine's app can make links: there's no account, key or pairing.
// The app makes up an id, and Apple's App Attest vouches that a genuine copy of
// Spine, on a real iPhone or iPad, asks for it. The server then signs the id,
// and the app shows both with every link it makes, updates or deletes.
//
//   POST /api/device   { id, attestation } → { signature }
//
// Nothing here says whose device it is, and the server keeps nothing. Apple has
// servers send a challenge first, against an attestation being sent again. The
// id does that here: sent again, it gets the signature the id already has.
//
// https://developer.apple.com/documentation/devicecheck/validating-apps-that-connect-to-your-server
import { createHash, X509Certificate } from 'node:crypto';
import { isID, sign, signedID } from './key.js';

const USE = 'spine-share-v1';
// An attestation is about 6 KB, and 8 in base64.
const LARGEST = 32 * 1024;
// Apple App Attestation Root CA, valid to 2045.
// https://www.apple.com/certificateauthority/private/
const APPLE = `-----BEGIN CERTIFICATE-----
MIICITCCAaegAwIBAgIQC/O+DvHN0uD7jG5yH2IXmDAKBggqhkjOPQQDAzBSMSYw
JAYDVQQDDB1BcHBsZSBBcHAgQXR0ZXN0YXRpb24gUm9vdCBDQTETMBEGA1UECgwK
QXBwbGUgSW5jLjETMBEGA1UECAwKQ2FsaWZvcm5pYTAeFw0yMDAzMTgxODMyNTNa
Fw00NTAzMTUwMDAwMDBaMFIxJjAkBgNVBAMMHUFwcGxlIEFwcCBBdHRlc3RhdGlv
biBSb290IENBMRMwEQYDVQQKDApBcHBsZSBJbmMuMRMwEQYDVQQIDApDYWxpZm9y
bmlhMHYwEAYHKoZIzj0CAQYFK4EEACIDYgAERTHhmLW07ATaFQIEVwTtT4dyctdh
NbJhFs/Ii2FdCgAHGbpphY3+d8qjuDngIN3WVhQUBHAoMeQ/cLiP1sOUtgjqK9au
Yen1mMEvRq9Sk3Jm5X8U62H+xTD3FE9TgS41o0IwQDAPBgNVHRMBAf8EBTADAQH/
MB0GA1UdDgQWBBSskRBTM72+aEH/pwyp5frq5eWKoTAOBgNVHQ8BAf8EBAMCAQYw
CgYIKoZIzj0EAwMDaAAwZQIwQgFGnByvsiVbpTKwSga0kP0e8EeDS4+sQmTvb7vn
53O5+FRXgeLhpJ06ysC5PrOyAjEAp5U4xDgEgllF7En3VcE3iexZZtKeYnpqtijV
oyFraWVIyd/dganmrduC1bmTBGwD
-----END CERTIFICATE-----`;
// How Apple's certificate for a key holds what it was asked about: the extension
// 1.2.840.113635.100.8.2, up to the 32 bytes themselves.
const ASKED = Buffer.from('06092a864886f763640802' + '0426' + '3024' + 'a122' + '0420', 'hex');
// A build from TestFlight or the App Store says the first. One that Xcode put
// on a device says the second, and only Spine's own team can sign that too.
const KINDS = ['appattest\0\0\0\0\0\0\0', 'appattestdevelop'];

const sha256 = data => createHash('sha256').update(data).digest();
const must = (holds, otherwise) => {
  if (!holds) throw new Error(otherwise);
};

// The CBOR an attestation is made of: bytes, text, lists and maps.
function decode(bytes) {
  let at = 0;
  const take = count => {
    must(at + count <= bytes.length, 'cut short');
    return bytes.subarray(at, (at += count));
  };
  const item = () => {
    const [first] = take(1);
    let size = first & 31;
    must(size <= 26, 'not an attestation');
    if (size >= 24) size = take(2 ** (size - 24)).reduce((all, byte) => all * 256 + byte, 0);
    switch (first >> 5) {
      case 2: return take(size);
      case 3: return take(size).toString();
      case 4: return Array.from({ length: size }, item);
      case 5: return Object.fromEntries(Array.from({ length: size }, () => [item(), item()]));
      default: throw new Error('not an attestation');
    }
  };
  return item();
}

// Throws unless Apple vouches that this app, unmodified, asked about hash.
export function checkAttestation(attestation, hash, { appId, root = APPLE, now = Date.now() }) {
  const { fmt, attStmt, authData } = decode(attestation);
  must(fmt === 'apple-appattest' && attStmt.x5c.length === 2 && authData.length > 87, 'not an attestation');
  // A certificate for the one key, by an issuer of Apple's, by Apple's root.
  const chain = [...attStmt.x5c, root].map(certificate => new X509Certificate(certificate));
  const [leaf] = chain;
  for (const [n, issuer] of chain.slice(1).entries()) {
    must(issuer.ca && chain[n].verify(issuer.publicKey), 'not certified by Apple');
  }
  must(chain.every(certificate => now < Date.parse(certificate.validTo)), 'expired');
  must(leaf.raw.includes(Buffer.concat([ASKED, sha256(Buffer.concat([authData, hash]))])), 'made for something else');
  // authData, by position: the app, flags, a count of uses, the kind and the key.
  must(authData.subarray(0, 32).equals(sha256(appId)), 'another app');
  must(authData.readUInt32BE(33) === 0, 'a key used before');
  must(KINDS.includes(authData.toString('latin1', 37, 53)), 'another kind of key');
  const point = leaf.publicKey.export({ type: 'spki', format: 'der' }).subarray(-65);
  must(authData.subarray(55, 87).equals(sha256(point)), 'another key');
}

const json = (body, status = 200) => Response.json(body, { status, headers: { 'cache-control': 'no-store' } });

// appId is the app's identifier after its team's, as in app-links.js.
export async function register(request, { key, appId, root }) {
  if (request.method !== 'POST') return json({ error: 'The share server doesn’t do that.' }, 405);
  if (!(key?.length >= 16) || !appId) return json({ error: 'This share server makes no links for the app.' }, 503);
  const text = await request.text();
  try {
    must(text.length <= LARGEST, 'too big');
    const { id, attestation } = JSON.parse(text);
    must(isID(id), 'not an id');
    checkAttestation(Buffer.from(attestation, 'base64'), sha256(`${USE}/${id}`), { appId, root });
    return json({ signature: sign(USE, id, key) });
  } catch (error) {
    // In Vercel's log, to tell a mistake here from a copy that isn't Spine.
    console.warn(`Device refused: ${error.message}`);
    return json({ error: 'The share server couldn’t confirm that this is Spine.' }, 403);
  }
}

// The device a request comes from, or null, under a name no library has.
export function knownDevice(request, key) {
  const id = signedID(USE, request, key);
  return id && `device/${id}`;
}
