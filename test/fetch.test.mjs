// The share server fetches an article's page for Spine for iPhone: only for
// the owner's key, only web pages on the public internet, at every redirect,
// and it says where the page ended up.
import assert from 'node:assert/strict';
import { lookup } from 'node:dns/promises';
import { createServer } from 'node:http';
import test from 'node:test';
import { allowed, fetchPage } from '../share/lib/fetch.js';

const key = 'a-key-long-enough-for-tests';
const ask = (url, { local = false, given = key } = {}) =>
  fetchPage(new Request(`https://spine.test/api/fetch?url=${encodeURIComponent(url)}`, { headers: { authorization: `Bearer ${given}` } }), {
    key,
    local,
  });

// A site on this computer, which the tests' local mode lets the server fetch.
// Each page is { status, headers, body }; any other address is a 404.
async function site(pages) {
  const server = createServer((request, response) => {
    const page = pages[request.url];
    if (!page) {
      response.writeHead(404);
      return response.end();
    }
    response.writeHead(page.status ?? 200, page.headers ?? { 'content-type': 'text/html; charset=utf-8' });
    response.end(page.body ?? '');
  });
  await new Promise(done => server.listen(0, '127.0.0.1', done));
  return { origin: `http://127.0.0.1:${server.address().port}`, close: () => server.close() };
}

test('only the owner’s key may ask', async () => {
  const response = await ask('https://example.com/', { given: 'someone-elses-key-entirely' });
  assert.equal(response.status, 401);
});

test('only web pages on the internet', async () => {
  for (const url of ['file:///etc/passwd', 'not a link', 'http://127.0.0.1:8080/', 'http://localhost/', 'http://192.168.1.1/', 'http://10.0.0.8/', 'http://[::1]/', 'http://printer.local/']) {
    const response = await ask(url);
    assert.equal(response.status, 400, `${url} was let through`);
  }
});

test('addresses inside a network are refused however they’re written', async () => {
  for (const url of [
    'http://localhost./',
    'http://[::ffff:169.254.169.254]/',
    'http://[::ffff:10.0.0.1]/',
    'http://[64:ff9b::a9fe:a9fe]/',
    'http://198.18.0.1/',
    'http://100.100.100.200/',
    'http://[::a9fe:a9fe]/',
    'http://[2002:a9fe:a9fe::1]/',
    'http://[fd12::1]/',
    'http://0.0.0.0/',
    'http://2130706433/',
  ]) {
    const response = await ask(url);
    assert.equal(response.status, 400, `${url} was let through`);
  }
});

test('a name that DNS points inside a network is refused', async t => {
  // localtest.me answers 127.0.0.1 for itself and every name under it.
  if (!(await lookup('localtest.me').catch(() => null))) return t.skip('no DNS here');
  for (const url of ['http://localtest.me/', 'https://spine.localtest.me/']) {
    const response = await ask(url);
    assert.equal(response.status, 400, `${url} was let through`);
  }
});

test('addresses on the internet are allowed, and local mode adds only this computer', async () => {
  for (const host of ['93.184.216.34', '1.1.1.1', '[2606:4700:4700::1111]', '[::ffff:93.184.216.34]']) {
    assert.equal(await allowed(host), true, `${host} was refused`);
  }
  assert.equal(await allowed('127.0.0.1', { local: true }), true);
  assert.equal(await allowed('[::1]', { local: true }), true);
  assert.equal(await allowed('10.0.0.1', { local: true }), false);
});

test('a page comes back with where it ended up, and anything else says why not', async () => {
  const { origin, close } = await site({
    '/moved': { status: 302, headers: { location: '/essay' } },
    '/essay': { headers: { 'content-type': 'text/html; charset=iso-8859-1' }, body: Buffer.from('<html><body><p>Café society</p></body></html>', 'latin1') },
    '/picture': { headers: { 'content-type': 'image/png' }, body: 'png' },
  });
  try {
    const found = await ask(`${origin}/moved`, { local: true });
    assert.equal(found.status, 200);
    const page = await found.json();
    assert.equal(page.url, `${origin}/essay`);
    assert.match(page.html, /Café society/);
    assert.equal((await ask(`${origin}/picture`, { local: true })).status, 415);
    const gone = await ask(`${origin}/nothing`, { local: true });
    assert.equal(gone.status, 502);
    assert.match((await gone.json()).error, /no page at that address/);
  } finally {
    close();
  }
});

test('redirects are followed one at a time, at most 5, and each one is checked first', async () => {
  const pages = { '/hop/0': { body: '<p>Arrived</p>' } };
  for (let hop = 1; hop <= 6; hop++) pages[`/hop/${hop}`] = { status: 302, headers: { location: `/hop/${hop - 1}` } };
  pages['/to-metadata'] = { status: 302, headers: { location: 'http://169.254.169.254/latest/meta-data/' } };
  pages['/to-mapped'] = { status: 301, headers: { location: 'http://[::ffff:10.0.0.1]/admin' } };
  pages['/to-file'] = { status: 307, headers: { location: 'file:///etc/passwd' } };
  const { origin, close } = await site(pages);
  try {
    const five = await ask(`${origin}/hop/5`, { local: true });
    assert.equal(five.status, 200);
    assert.equal((await five.json()).url, `${origin}/hop/0`);
    const six = await ask(`${origin}/hop/6`, { local: true });
    assert.equal(six.status, 502);
    assert.match((await six.json()).error, /redirects too many times/);
    for (const path of ['/to-metadata', '/to-mapped', '/to-file']) {
      assert.equal((await ask(`${origin}${path}`, { local: true })).status, 400, `${path} was followed`);
    }
  } finally {
    close();
  }
});

test('only HTML or XML comes back, and nothing over 4 MB', async () => {
  const { origin, close } = await site({
    '/untyped': { headers: {}, body: '<p>No type</p>' },
    '/xhtml': { headers: { 'content-type': 'application/xhtml+xml' }, body: '<html><body><p>Strict</p></body></html>' },
    '/huge': { body: `<p>${'a'.repeat(4 * 1024 * 1024)}</p>` },
    // Under 4 MB as a page, but every quote doubles in the server's answer.
    '/quoted': { body: `<p>${'"'.repeat(2.5 * 1024 * 1024)}</p>` },
  });
  try {
    assert.equal((await ask(`${origin}/untyped`, { local: true })).status, 415);
    assert.equal((await ask(`${origin}/xhtml`, { local: true })).status, 200);
    for (const path of ['/huge', '/quoted']) {
      const response = await ask(`${origin}${path}`, { local: true });
      assert.equal(response.status, 413, `${path} came back`);
      assert.match((await response.json()).error, /too big/);
    }
  } finally {
    close();
  }
});
