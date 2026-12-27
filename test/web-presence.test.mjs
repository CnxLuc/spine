import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';
import { build } from 'esbuild';
import { chromium, webkit } from 'playwright';
import { browserSync } from '../src/browser-sync.js';
import { checkVersion, connect, createCode, publishPresence } from '../src/shared/sync-transport.js';
import { syncRequest } from '../share/lib/sync.js';

const meta = { title: 'Annual report', url: 'https://example.org/report', siteName: 'Reports', lang: 'en', favicon: 'data:,' };
const caption = 'Revenue Growth 2020–2026';

async function articleHTML(page) {
  const chart = await page.evaluate(() => {
    const canvas = document.createElement('canvas');
    canvas.width = 320;
    canvas.height = 180;
    const ctx = canvas.getContext('2d');
    for (let i = 0; i < 7; i++) ctx.fillRect(10 + i * 44, 160 - i * 22, 30, 20 + i * 22);
    return canvas.toDataURL();
  });
  const paragraphs = Array.from({ length: 40 }, (_, i) => `<p>Paragraph ${i} describes the changes in the business over several years.</p>`).join('');
  return `<h2>Background</h2>${paragraphs}<h2>Revenue</h2>${paragraphs}
    <p>Revenue rose every year.</p>
    <figure><img src="${chart}" alt="Seven bars"><figcaption>  Revenue Growth   2020–2026 </figcaption></figure>
    <p>The final bar shows the latest results.</p>${paragraphs}<h2>Outlook</h2>${paragraphs}`;
}

const launchChrome = () => chromium.launch({ channel: existsSync(chromium.executablePath()) ? 'chromium' : 'chrome' });

test('iOS reports visible sentences and a clipped chart after opening and scrolling', async t => {
  const readerPage = new URL('../ios/Spine/Web/reader.html', import.meta.url);
  if (!existsSync(readerPage)) execFileSync(process.execPath, ['ios/web/build.mjs']);
  const browser = existsSync(webkit.executablePath()) ? await webkit.launch() : await launchChrome();
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 390, height: 844 }, reducedMotion: 'reduce' });
  await page.addInitScript(() => {
    window.events = [];
    window.webkit = { messageHandlers: { spine: { postMessage: message => events.push(message) } } };
  });
  await page.goto(readerPage.href);
  const waitFor = reason => page.waitForFunction(reason =>
    events.some(event => event.type === 'screenChanged' && event.reason === reason), reason, { timeout: 5000 });
  const context = () => page.evaluate(() => spine.command('screenContext'));
  assert.equal(await context(), null);
  await page.evaluate(args => spine.command('open', args), {
    articleID: 'report', content: { meta, html: await articleHTML(page) },
    settings: { autoRead: false, lens: 'read' }, insets: { top: 50, bottom: 70 },
  });
  await waitFor('open');
  assert.deepEqual((await context()).visibleImages, []);
  await page.locator('figure img').evaluate(img => img.scrollIntoView({ block: 'center', behavior: 'instant' }));
  await waitFor('scroll');
  const screen = await context();
  assert.equal(screen.articleID, 'report');
  assert.equal(screen.sectionIndex, 1);
  assert.equal(screen.sectionHeading, 'Revenue');
  assert.ok(screen.ratio > 0 && screen.ratio < 1);
  const [chart] = screen.visibleImages;
  assert.equal(chart.caption, caption);
  assert.equal(chart.alt, 'Seven bars');
  assert.equal(chart.heading, 'Revenue');
  assert.equal(chart.isDataUrl, true);
  assert.equal(chart.src, 'inline:0');
  assert.equal(chart.nearSentence, 81);
  assert.ok(chart.visibleFraction > 0.5 && chart.visibleFraction <= 1);
  assert.deepEqual([chart.width, chart.height], [320, 180]);
  const { x, y, width, height } = chart.rect;
  assert.ok(x >= 0 && y >= 50 && width > 0 && height > 0 && x + width <= 390 && y + height <= 774);
  const visible = await page.evaluate(() => [...document.querySelectorAll('.s')].filter(span =>
    [...span.getClientRects()].some(r => r.bottom > 52 && r.top < 772)).map(span => [Number(span.dataset.s), span.textContent]));
  assert.equal(screen.firstSentence, visible[0][0]);
  assert.equal(screen.lastSentence, visible.at(-1)[0]);
  assert.equal(screen.visibleText, visible.map(([, text]) => text).join(' '));
  const chat = await page.evaluate(() => spine.command('visiblePage'));
  assert.equal(chat.lastSentence, screen.lastSentence);
  assert.ok(chat.sentences.length > screen.lastSentence);
  await page.evaluate(() => scrollBy(0, document.querySelector('figure img').getBoundingClientRect().top));
  const clipped = (await context()).visibleImages[0];
  assert.equal(clipped.rect.y, 50);
  assert.ok(clipped.visibleFraction < 1 && clipped.visibleFraction > 0.5);
  await page.evaluate(() => {
    const reader = spine.reader;
    reader.outline.set(1, 'Growth continued.');
    spine.command('lens', { lens: 'outline' });
    reader.article.sections[1].note.scrollIntoView({ block: 'center', behavior: 'instant' });
  });
  const folded = await context();
  assert.match(folded.visibleText, /Growth continued\./);
  assert.doesNotMatch(folded.visibleText, /Revenue rose every year/);
  assert.deepEqual(folded.visibleImages, []);
  await page.evaluate(args => {
    events.length = 0;
    spine.command('open', args);
  }, {
    articleID: 'book', content: { meta, html: await articleHTML(page) },
    layout: { mode: 'paged' }, settings: { autoRead: false, lens: 'read' },
    book: { bookTitle: 'Accounts', chapterTitle: 'Revenue', chapterId: 'ch2', chapterIndex: 1, chapterCount: 3 },
  });
  await waitFor('open');
  const chapter = await context();
  assert.equal(chapter.kind, 'book');
  assert.equal(chapter.title, 'Accounts');
  assert.equal(chapter.chapterId, 'ch2');
  assert.equal(chapter.folio.spread, 0);
  await page.evaluate(() => spine.command('turnPage', { delta: 1 }));
  await waitFor('spread');
  const turned = await context();
  assert.equal(turned.folio.spread, 1);
  assert.ok(turned.firstSentence > chapter.firstSentence);
  await page.evaluate(() => spine.command('close'));
  assert.equal(await context(), null);
});

test('browser and web app report the scroller, debounce close, and skip shared or private reading', async t => {
  const browser = await launchChrome();
  t.after(() => browser.close());
  const page = await browser.newPage({ viewport: { width: 1000, height: 800 } });
  await page.route('**/*', route => route.fulfill({ contentType: 'text/html', body: '<!doctype html><body></body>' }));
  await page.goto(meta.url);
  const bundle = await build({
    entryPoints: ['src/content/reader.js'], bundle: true, write: false, globalName: 'spine',
    loader: { '.css': 'text' }, define: { SPINE_TEST: 'false' },
  });
  await page.addScriptTag({ content: bundle.outputFiles[0].text });
  await page.evaluate(async ({ meta, html }) => {
    localStorage.setItem('spine:autoRead', 'false');
    window.sent = [];
    window.chrome = { runtime: { async sendMessage({ type, payload }) {
      if (type === 'spine:presence') sent.push(payload);
    } }, extension: {} };
    window.openReader = async options => {
      const template = document.createElement('template');
      template.innerHTML = html;
      window.reader = new spine.Reader(options);
      await reader.openFound({ meta, blocks: [...template.content.children] });
    };
    await openReader();
  }, { meta, html: await articleHTML(page) });
  const message = async index => {
    await page.waitForFunction(index => sent.length > index, index, { timeout: 5000 });
    return page.evaluate(index => sent[index], index);
  };
  const opened = await message(0);
  assert.equal(opened.open, true);
  assert.equal(opened.device, 'browser');
  assert.ok(opened.updatedAt > 0);
  await page.evaluate(() => reader.article.body.querySelector('figure img').scrollIntoView({ block: 'center', behavior: 'instant' }));
  const scrolled = await message(1);
  assert.equal(scrolled.visibleImages[0].caption, caption);
  assert.equal('rect' in scrolled.visibleImages[0], false);
  assert.match(scrolled.visibleText, /Revenue rose every year/);
  assert.equal(scrolled.sectionHeading, 'Revenue');
  await page.evaluate(() => reader.setLens('read'));
  assert.equal((await message(2)).lens, 'read');
  await page.evaluate(() => {
    reader.setLens('skim');
    reader.close();
  });
  const closed = await message(3);
  assert.equal(closed.open, false);
  assert.equal('visibleText' in closed, false);
  await page.evaluate(async () => {
    reader.destroy();
    await openReader({ onClose() {}, onPresence: payload => sent.push(payload) });
  });
  assert.equal((await message(4)).device, 'web');
  await page.evaluate(async () => {
    chrome.extension.inIncognitoContext = true;
    await reader.sendPresence(true);
    chrome.extension.inIncognitoContext = false;
    reader.shared = {};
    await reader.sendPresence(true);
  });
  assert.equal(await page.evaluate(() => sent.length), 5);
});

test('presence takes one encrypted PUT and index checks handle missing, changed and unchanged versions', async t => {
  const origin = 'https://sync.example.org';
  const key = 'test-library-owner-key';
  const files = new Map();
  let revision = 0;
  const store = {
    read: path => files.get(path),
    write(path, data, version, { overwrite } = {}) {
      if (!overwrite && (files.get(path)?.version ?? null) !== version) return false;
      files.set(path, { data, version: String(++revision) });
      return true;
    },
  };
  const requests = [];
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    const response = await syncRequest(new Request(url, options), { key, store });
    requests.push({ url, options, status: response.status });
    return response;
  });
  const code = await createCode(origin, key);
  const remote = await connect(origin, code);
  assert.equal(await remote.read('presence'), null);
  assert.deepEqual(await checkVersion(origin, code), { changed: false, version: null });
  assert.deepEqual(await checkVersion(origin, code, 'old'), { changed: true, version: null });
  const payload = { open: true, visibleText: 'Private reading', updatedAt: Date.now() };
  requests.length = 0;
  await publishPresence(origin, code, payload);
  assert.equal(requests.length, 1);
  const [{ url, options }] = requests;
  assert.equal(url, origin + '/api/sync?file=presence');
  assert.equal(options.method, 'PUT');
  assert.equal(JSON.parse(options.body).version, null);
  assert.ok(!options.body.includes(payload.visibleText));
  assert.deepEqual((await remote.read('presence')).value, payload);
  await remote.write('index', { v: 1, items: {} });
  const { version } = await remote.read();
  assert.deepEqual(await checkVersion(origin, code), { changed: true, version });
  assert.deepEqual(await checkVersion(origin, code, version), { changed: false, version });
  assert.equal(new Headers(requests.at(-1).options.headers).get('if-none-match'), version);
  assert.equal(requests.at(-1).status, 304);

  const bundle = await build({ entryPoints: ['ios/web/sync.js'], write: false, bundle: true });
  const window = { webkit: { messageHandlers: { library: { postMessage({ type }) {
    if (type === 'scan') return [{ url: meta.url, revision: '1', added: 100, highlights: [] }];
    if (type === 'read') return { meta, html: '<p>Annual report.</p>', words: 2 };
    if (type === 'apply') return true;
    return null;
  } } } } };
  runInNewContext(bundle.outputFiles[0].text, {
    window, URL, TextEncoder, TextDecoder, crypto, Blob, Response, btoa, atob, CompressionStream, DecompressionStream,
    AbortSignal, fetch: globalThis.fetch,
  });
  await window.syncLibrary(code);
  assert.notEqual(window.lastSyncedIndexVersion, version);
  assert.equal(window.lastSyncedIndexVersion, (await remote.read()).version);
  assert.equal((await window.checkIndexChanged(code)).changed, false);
  assert.equal(requests.at(-1).status, 304);
  assert.equal(await window.publishPresence(code, payload), true);
  assert.equal(requests.at(-1).options.method, 'PUT');

  const local = { librarySync: { server: origin, code } };
  const sync = browserSync({
    get: async () => local,
    remove: async keys => { for (const key of keys) delete local[key]; },
  });
  requests.length = 0;
  await Promise.all([sync.publishPresence(payload), sync.publishPresence({ open: false })]);
  assert.equal(requests.length, 1);
  assert.deepEqual((await remote.read('presence')).value, { open: false });
  await sync.disconnect();
  await sync.publishPresence(payload);
  assert.equal(requests.length, 2);
});
