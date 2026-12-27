// Downloads a public page or PDF for a book import on this computer. The link
// may come from an agent, so every hop is checked where the connection opens:
// a redirect or a DNS answer can't lead it into the private network.
import dns from 'node:dns';
import http from 'node:http';
import https from 'node:https';
import { pipeline } from 'node:stream';
import { createBrotliDecompress, createGunzip, createInflate } from 'node:zlib';
import { syncURL } from './article-text.js';
import { inside as privateHost } from './fetch.js';
import { IntakeError } from './intake-blocks.js';

const LARGEST = 50 * 1024 * 1024;
const PATIENCE = 60_000;
const HOPS = 5;

const refused = () => new IntakeError('Spine can’t open addresses inside a private network.');

export { privateHost };

function publicLookup(host, options, done) {
  dns.lookup(host, { ...options, all: true }, (error, found) => {
    if (error) return done(error);
    if (found.some(a => privateHost(a.address))) return done(refused());
    if (options.all) return done(null, found);
    done(null, found[0].address, found[0].family);
  });
}

function open(url, signal, local) {
  if (!local && privateHost(url.hostname)) throw refused();
  return new Promise((resolve, reject) => {
    const { get } = url.protocol === 'https:' ? https : http;
    get(url, {
      signal, agent: false, ...(!local && { lookup: publicLookup }),
      headers: { accept: 'application/pdf,text/html;q=0.9,*/*;q=0.8', 'accept-encoding': 'identity', 'user-agent': 'Mozilla/5.0 (compatible)' },
    }, resolve).on('error', reject);
  });
}

async function bytesOf(response, largest) {
  const tooBig = () => new IntakeError('That file is too big. Imports stop at ' + Math.round(LARGEST / 1048576) + ' MB.');
  if (Number(response.headers['content-length']) > largest) {
    response.destroy();
    throw tooBig();
  }
  const decoder = { gzip: createGunzip, br: createBrotliDecompress, deflate: createInflate }[response.headers['content-encoding']];
  const body = decoder ? pipeline(response, decoder(), () => {}) : response;
  const chunks = [];
  let size = 0;
  // Leaving the loop destroys the stream, and with it the connection.
  for await (const chunk of body) {
    size += chunk.length;
    if (size > largest) throw tooBig();
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}

async function download(source, { local, largest = LARGEST, timeout = PATIENCE }) {
  const signal = AbortSignal.timeout(timeout);
  try {
    let url = new URL(source);
    for (let hop = 0; hop <= HOPS; hop++) {
      const response = await open(url, signal, local);
      const { statusCode: status, headers } = response;
      if ([301, 302, 303, 307, 308].includes(status) && headers.location) {
        response.destroy();
        url = URL.parse(headers.location, url);
        if (!syncURL(url)) throw new IntakeError('That link leads somewhere Spine can’t open.');
        continue;
      }
      if (status < 200 || status > 299) {
        response.destroy();
        throw new IntakeError('That site answered with an error (' + status + ').');
      }
      return { url: url.href, type: headers['content-type'] ?? '', bytes: await bytesOf(response, largest) };
    }
    throw new IntakeError('That link redirects too many times.');
  } catch (error) {
    if (error instanceof IntakeError) throw error;
    throw new IntakeError(signal.aborted ? 'That site took too long to answer.' : 'That site didn’t answer.');
  }
}

// What a caller's own fetchPage gives back: text, bytes, { html } or a Response.
async function supplied(page, url) {
  if (page?.ok === false) throw new IntakeError('A book page could not be fetched.');
  if (typeof page === 'string') return { url, html: page };
  if (page instanceof Uint8Array) return { url, type: '', bytes: Buffer.from(page) };
  if (page.html != null || !page.arrayBuffer) return page;
  return { url: page.url || url, type: page.headers?.get('content-type') ?? '', bytes: Buffer.from(await page.arrayBuffer()) };
}

const pdfBytes = bytes => bytes.subarray(0, 1024).toString('latin1').trimStart().startsWith('%PDF-');

// Gives { url, pdf } for a PDF and { url, html } for anything else.
export async function loadPage(source, options = {}) {
  if (!syncURL(source)) throw new IntakeError('Supply HTTP(S) links without credentials.');
  const page = options.fetchPage ? await supplied(await options.fetchPage(source), source) : await download(source, options);
  const { url, type, bytes } = page;
  if (!bytes) return page;
  if (bytes.length > (options.largest ?? LARGEST)) throw new IntakeError('That file is too big.');
  if (pdfBytes(bytes) || /\bapplication\/(?:x-)?pdf\b/i.test(type) ||
      /\boctet-stream\b/i.test(type) && /\.pdf$/i.test(new URL(url).pathname)) return { url, pdf: bytes };
  return { url, html: new TextDecoder().decode(bytes) };
}

export function nameFromURL(url) {
  const { pathname, hostname } = new URL(url);
  let name = pathname.split('/').filter(Boolean).at(-1) ?? '';
  try { name = decodeURIComponent(name); } catch { /* Keep the raw name. */ }
  return name.replace(/\.pdf$/i, '').replace(/[-_+\s]+/g, ' ').trim() || hostname;
}
