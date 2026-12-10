// Fetches an article's page for Spine for iPhone, which, as a web page, can't
// fetch other sites itself. Only the owner's key may ask, and only for web
// pages on the public internet.
//
//   GET /api/fetch?url=…   { url, html }: the page, and where it ended up
import { lookup } from 'node:dns/promises';
import { BlockList } from 'node:net';
import { authorized } from './key.js';

// Vercel sends at most 4.5 MB back.
const LARGEST = 4 * 1024 * 1024;
const PATIENCE = 20_000;
const REDIRECTS = 5;
// Pages answer a phone's browser with the page a phone would see.
const AGENT =
  'Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1';
const CORS = {
  'access-control-allow-origin': '*',
  'access-control-allow-methods': 'GET, OPTIONS',
  'access-control-allow-headers': 'authorization',
  'access-control-max-age': '86400',
};
const HEADERS = { ...CORS, 'content-type': 'application/json', 'cache-control': 'no-store' };
const json = (body, status = 200) => new Response(JSON.stringify(body), { status, headers: HEADERS });
const INSIDE = 'Spine can’t open addresses inside a private network.';

// Addresses that aren't on the public internet: IANA's special-purpose ranges
// and multicast, and the IPv6 forms that carry an IPv4 address (the old
// IPv4-compatible form, NAT64, 6to4 and Teredo). BlockList checks
// IPv4-mapped addresses, like ::ffff:10.0.0.1, against the IPv4 ranges
// itself; a range for ::ffff:0:0/96 would refuse every IPv4 address.
const PRIVATE = new BlockList();
for (const range of [
  ...['0.0.0.0/8', '10.0.0.0/8', '100.64.0.0/10', '127.0.0.0/8', '169.254.0.0/16', '172.16.0.0/12', '192.0.0.0/24', '192.0.2.0/24'],
  ...['192.88.99.0/24', '192.168.0.0/16', '198.18.0.0/15', '198.51.100.0/24', '203.0.113.0/24', '224.0.0.0/3'],
  ...['::/96', '64:ff9b::/96', '64:ff9b:1::/48', '100::/64', '2001::/23', '2001:db8::/32', '2002::/16', '3fff::/20'],
  ...['5f00::/16', 'fc00::/7', 'fe80::/10', 'fec0::/10', 'ff00::/8'],
]) {
  const [address, prefix] = range.split('/');
  PRIVATE.addSubnet(address, Number(prefix), address.includes(':') ? 'ipv6' : 'ipv4');
}
// This computer, which the tests' own pages are on.
const HERE = new BlockList();
HERE.addSubnet('127.0.0.0', 8, 'ipv4');
HERE.addAddress('::1', 'ipv6');
// Names that are never on the internet, refused without asking DNS.
const LOCAL_NAME = /(^|\.)(localhost|local|internal)\.?$/i;

// Whether Spine's server may go to hostname: every address DNS gives for it is
// on the public internet. local also allows this computer, for the tests.
// Throws when DNS doesn't know the name.
export async function allowed(hostname, { local = false } = {}) {
  const host = hostname.replace(/^\[|\]$/g, '');
  if (!local && LOCAL_NAME.test(host)) return false;
  const addresses = await lookup(host, { all: true, verbatim: true });
  return addresses.every(({ address, family }) => {
    const type = family === 6 ? 'ipv6' : 'ipv4';
    return !PRIVATE.check(address, type) || (local && HERE.check(address, type));
  });
}

// The page's text in its own character set, or null past LARGEST.
async function textOf(response) {
  const reader = response.body.getReader();
  const chunks = [];
  let size = 0;
  for (;;) {
    const { value, done } = await reader.read();
    if (done) break;
    size += value.length;
    if (size > LARGEST) {
      reader.cancel().catch(() => {});
      return null;
    }
    chunks.push(value);
  }
  const bytes = Buffer.concat(chunks);
  const declared = (response.headers.get('content-type') ?? '').match(/charset=([\w-]+)/i)?.[1];
  const meta = bytes.subarray(0, 2048).toString('latin1').match(/<meta[^>]+charset=["']?([\w-]+)/i)?.[1];
  try {
    return new TextDecoder(declared || meta || 'utf-8').decode(bytes);
  } catch {
    return new TextDecoder('utf-8').decode(bytes);
  }
}

// local lets the tests fetch pages on this computer.
export async function fetchPage(request, { key, local = false }) {
  if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
  if (request.method !== 'GET') return json({ error: 'Spine’s server doesn’t do that.' }, 405);
  if (!authorized(request, key)) return json({ error: 'Spine’s server didn’t accept the key. Connect Spine again from your computer.' }, 401);
  let url;
  try {
    url = new URL(new URL(request.url).searchParams.get('url') ?? '');
  } catch {
    return json({ error: 'That isn’t a web address.' }, 400);
  }

  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), PATIENCE);
  try {
    // Redirects are followed here, one at a time, so every address is checked
    // before the server goes there.
    let response;
    for (let hop = 0; ; hop++) {
      if (!/^https?:$/.test(url.protocol)) return json({ error: 'Spine opens web pages only.' }, 400);
      if (!(await allowed(url.hostname, { local }))) return json({ error: INSIDE }, 400);
      response = await fetch(url, {
        redirect: 'manual',
        signal: controller.signal,
        headers: {
          'user-agent': AGENT,
          accept: 'text/html,application/xhtml+xml;q=0.9,*/*;q=0.8',
          'accept-language': 'en-GB,en;q=0.9',
        },
      });
      const next = response.headers.get('location');
      if (![301, 302, 303, 307, 308].includes(response.status) || !next) break;
      await response.body?.cancel();
      if (hop === REDIRECTS) return json({ error: 'That page redirects too many times.' }, 502);
      url = new URL(next, url);
    }
    if (!response.ok) {
      const why = response.status === 404 ? 'There’s no page at that address.' : response.status === 403 || response.status === 401 ? 'That site didn’t let Spine in.' : `That site answered with an error (${response.status}).`;
      return json({ error: why, status: response.status }, 502);
    }
    if (!/html|xml/i.test(response.headers.get('content-type') ?? '')) return json({ error: 'That link isn’t a web page.' }, 415);
    const html = await textOf(response);
    // The answer, quotes and all, must fit what Vercel sends.
    const answer = html === null ? null : JSON.stringify({ url: url.href, html });
    if (answer === null || Buffer.byteLength(answer) > LARGEST) return json({ error: 'That page is too big for Spine.' }, 413);
    return new Response(answer, { headers: HEADERS });
  } catch {
    // DNS didn't know the name, the site didn't answer, or it took too long.
    return json({ error: controller.signal.aborted ? 'That page took too long to answer.' : 'That page didn’t answer.' }, 502);
  } finally {
    clearTimeout(timer);
  }
}
