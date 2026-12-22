// Checks the page someone opens a Spine link in, as someone who has never seen
// Spine: on a phone and a computer, in WebKit and Chromium. The link is one the
// iPhone app makes, from its sample essay, so this also checks that notes made
// on the phone fit the page.
//
//   node share/build.mjs --test && node test/share-page.mjs
import assert from 'node:assert/strict';
import { mkdir } from 'node:fs/promises';
import { chromium, devices, webkit } from 'playwright';
import { sampleShare, startShareServer } from './share-server.mjs';
import { createCode, pairingToken } from '../src/shared/sync-transport.js';

const { from, ...share } = await sampleShare('Ada');
const server = await startShareServer();
const token = await pairingToken(await createCode(server.origin, server.key));
const post = async body => {
  const response = await fetch(`${server.origin}/api/share`, { method: 'POST', headers: { authorization: `Bearer ${token}` }, body: JSON.stringify(body) });
  assert.equal(response.status, 201);
  return (await response.json()).url;
};
const named = await post({ ...share, from });
const unnamed = await post(share);
const bare = await post({ ...share, notes: null, bridges: null, by: null });
await mkdir('test/out', { recursive: true });

const results = [];
const check = async (name, fn) => {
  try {
    await fn();
    results.push(`✓ ${name}`);
  } catch (error) {
    results.push(`✗ ${name}: ${error.message.split('\n').slice(0, 6).join(' / ')}`);
  }
};
const DEVICES = {
  phone: { ...devices['iPhone 15'] },
  ipad: { ...devices['iPad (gen 11)'] },
  computer: { viewport: { width: 1280, height: 860 } },
};

async function visit(browser, kind, url, options = {}) {
  const context = await browser.newContext({ ...DEVICES[kind], ...options });
  const page = await context.newPage();
  page.failures = [];
  page.on('pageerror', error => page.failures.push(error.message));
  page.on('console', message => message.type() === 'error' && !/Failed to load|Cannot load image|Cancelled load/.test(message.text()) && page.failures.push(message.text()));
  await page.goto(url);
  await page.waitForFunction(
    () => ['ready', 'plain'].includes(document.getElementById('spine-reader-host')?.shadowRoot?.querySelector('.spine')?.dataset.ai),
    null,
    { timeout: 20000 },
  );
  return page;
}
// What reaches past the sides of the screen.
const cutOff = (page, selector) => page.locator(selector).evaluateAll(all => all
  .filter(element => element.getBoundingClientRect().left < 0 || element.getBoundingClientRect().right > innerWidth)
  .map(element => element.className || element.tagName));
const lens = page => page.locator('.spine').getAttribute('data-lens');
const press = (page, kind, locator) => (kind === 'computer' ? locator.click() : locator.tap());

async function journey(engine, browser, kind) {
  const on = `on a ${kind} (${engine})`;
  const page = await visit(browser, kind, named);
  const guide = page.locator('.guide');
  await check(`${on}, the page says who sent it, with their notes in place`, async () => {
    assert.equal(await page.locator('.sender').innerText(), 'Ada shared this with you');
    assert.equal(await page.locator('.spine').getAttribute('data-ai'), 'ready');
    assert.equal(await page.locator('.lens .unavailable').count(), 0, 'every lens works');
    assert.ok((await page.locator('.s.k').count()) > 100, 'key sentences are marked');
    assert.deepEqual(await cutOff(page, '.sender, .sender *, .guide, .guide *'), []);
    await page.screenshot({ path: `test/out/share-page-${engine}-${kind}.png` });
  });
  await check(`${on}, a newcomer can start with the short version`, async () => {
    const start = guide.locator('.button.primary');
    assert.match(await start.innerText(), /^Start with the 3 min version$/);
    // Clear of the bar with the lenses, on the first screen.
    const [button, dock] = [await start.boundingBox(), await page.locator('.lens').boundingBox()];
    assert.ok(button.y + button.height < dock.y, 'the button is on the first screen');
    await press(page, kind, start);
    assert.equal(await lens(page), 'outline');
    assert.equal(await guide.count(), 0);
  });
  await check(`${on}, the end offers Spine for this device`, async () => {
    const links = await page.locator('.invite a').evaluateAll(all => all.map(a => [a.textContent, a.href]));
    const expected = kind === 'computer'
      ? [['Get Spine', 'https://cnxluc.github.io/spine/']]
      : [['Get Spine', 'https://testflight.apple.com/join/XtqdvDAX'], ['Open in the app', `spine://open?url=${encodeURIComponent(named)}`]];
    assert.deepEqual(links, expected);
    await page.locator('.invite').scrollIntoViewIfNeeded();
    assert.deepEqual(await cutOff(page, '.invite, .invite *'), []);
    await page.screenshot({ path: `test/out/share-page-${engine}-${kind}-end.png` });
  });
  await check(`${on}, the share menu fits a reader who only has the link`, async () => {
    await page.locator('.scroller').evaluate(element => element.scrollTo(0, 0));
    await press(page, kind, page.locator('button[data-panel="share"]'));
    const items = (await page.locator('.panel[data-for="share"] button span').allInnerTexts()).map(text => text.split('\n')[0]);
    assert.ok(!items.includes('Save to Obsidian') && items.includes('Open the original'), items.join(', '));
    assert.equal(items.includes('Open in the Spine app'), kind !== 'computer');
    assert.match(items[0], /^(Share|Copy) this link$/);
  });
  await check(`${on}, the guide shows once, and the page has no errors`, async () => {
    // Another link, in the same browser.
    await page.goto(unnamed);
    await page.waitForFunction(() => document.getElementById('spine-reader-host')?.shadowRoot?.querySelector('.spine')?.dataset.ai === 'ready');
    assert.equal(await page.locator('.sender').innerText(), 'Shared with you');
    assert.equal(await guide.count(), 0);
    assert.deepEqual(page.failures, []);
  });
  await page.context().close();
}

async function extras(engine, browser) {
  await check(`scrolling past the guide counts as seeing it (${engine})`, async () => {
    const page = await visit(browser, 'phone', named);
    await page.locator('.scroller').evaluate(element => element.scrollTo(0, 2500));
    await page.waitForFunction(() => localStorage.getItem('spine:met'));
    assert.equal(await page.locator('.guide').count(), 1, 'it stays put, so the text doesn’t jump');
    await page.context().close();
  });
  await check(`a piece shared without notes reads as written, with no guide (${engine})`, async () => {
    const page = await visit(browser, 'phone', bare);
    assert.equal(await page.locator('.spine').getAttribute('data-ai'), 'plain');
    assert.equal(await page.locator('.guide').count(), 0);
    assert.equal(await page.locator('.invite').count(), 1);
    await page.context().close();
  });
  await check(`a name can’t carry markup (${engine})`, async () => {
    const page = await visit(browser, 'phone', await post({ ...share, from: '<img src=x onerror=alert(1)>' }));
    assert.equal(await page.locator('.sender').innerText(), '<img src=x onerror=alert(1)> shared this with you');
    assert.equal(await page.locator('.sender img').count(), 1);
    await page.context().close();
  });
}

const engines = await Promise.all([webkit, chromium].map(async type => [type.name(), await type.launch()]));
// WebKit is every browser on an iPhone or iPad; computers have both.
await Promise.all(engines.flatMap(([engine, browser]) => [
  ...(engine === 'webkit' ? ['phone', 'ipad', 'computer'] : ['computer']).map(kind => journey(engine, browser, kind)),
  extras(engine, browser),
]));
await Promise.all(engines.map(([, browser]) => browser.close()));
await server.close();
console.log(results.sort().join('\n'));
process.exit(results.some(line => line.startsWith('✗')) ? 1 : 0);
