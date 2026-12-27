// Reading speed where it meets the rest of Spine: the settings the reader and
// the pages share, the extension's worker, and the reader itself in a browser,
// timed with a clock the test turns.
import { after, before, beforeEach, describe, test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync } from 'node:fs';
import { build } from 'esbuild';
import { chromium } from 'playwright';
import { DEFAULT_WPM, docHash, emptyProfile, estimateReadingSpeed, readingMinutes, recordSample } from '../src/shared/reading-speed.js';
import {
  DEFAULTS, describeReadingSpeed, loadReadingSpeed, resetReadingSpeed, saveReadingSample,
} from '../src/content/settings.js';

const sample = (id, extra = {}) => ({ id, at: Date.now(), words: 200, seconds: 30, lens: 'read', weight: 1, ...extra });
const fast = Array.from({ length: 12 }, (_, i) => sample(`fast-${i}`, { at: 1000 + i, words: 400, seconds: 60 }))
  .reduce(recordSample, emptyProfile());

function memory(data = {}) {
  return {
    data,
    async get(keys) {
      const names = keys == null ? Object.keys(data) : [keys].flat();
      return structuredClone(Object.fromEntries(names.filter(name => name in data).map(name => [name, data[name]])));
    },
    async set(values) { Object.assign(data, structuredClone(values)); },
    async remove(keys) { for (const key of [keys].flat()) delete data[key]; },
  };
}
const untouchable = new Proxy({}, { get() { throw new Error('touched shared storage'); } });

beforeEach(() => {
  delete globalThis.chrome;
  delete globalThis.localStorage;
});

/* Settings */

test('learning is on unless the reader turns it off', () => assert.equal(DEFAULTS.learnReadingSpeed, true));

test('a content script sends samples and resets to the worker and never writes them itself', async () => {
  const sent = [];
  const local = memory({ readingSpeed: fast });
  local.set = () => assert.fail('wrote from the page');
  globalThis.chrome = {
    storage: { local },
    runtime: { id: 'spine', async sendMessage(message) { sent.push(message); return { ok: true, profile: fast }; } },
  };
  assert.deepEqual(await loadReadingSpeed(), fast);
  const one = sample('one');
  assert.deepEqual(await saveReadingSample(one), fast);
  assert.deepEqual(await resetReadingSpeed(), fast);
  assert.deepEqual(sent, [{ type: 'spine:save-reading-sample', sample: one }, { type: 'spine:reset-reading-speed' }]);

  // Refused, or an extension that reloaded under an open tab: reading goes on.
  chrome.runtime.sendMessage = async () => ({ ok: false });
  assert.equal(await saveReadingSample(one), null);
  chrome.runtime.sendMessage = () => { throw new Error('Extension context invalidated.'); };
  assert.equal(await saveReadingSample(one), null);
});

test('the web app saves samples itself, one at a time, and asks for a sync', async () => {
  const sent = [];
  const local = memory();
  local.updateHighlights = () => {};
  const { get } = local;
  local.get = async keys => {
    const found = await get(keys);
    await new Promise(done => setTimeout(done, 5));
    return found;
  };
  globalThis.chrome = {
    storage: { local },
    runtime: { id: 'spine-for-iphone', async sendMessage(message) { sent.push(message.type); } },
  };
  await Promise.all(Array.from({ length: 8 }, (_, i) => saveReadingSample(sample(`s${i}`))));
  assert.equal(local.data.readingSpeed.samples.length, 8, 'simultaneous samples overwrote each other');
  assert.deepEqual(new Set(sent), new Set(['spine:sync-edit']));
  const profile = await resetReadingSpeed();
  assert.deepEqual(profile.samples, []);
  assert.ok(profile.resetAt > 0, 'other devices need to hear of the reset');
  assert.deepEqual(local.data.readingSpeed, profile);
  assert.equal(sent.length, 9);
});

test('a private tab neither reads nor changes what Spine remembers', async () => {
  globalThis.chrome = {
    extension: { inIncognitoContext: true },
    storage: { local: untouchable },
    runtime: { id: 'spine', sendMessage: () => assert.fail('told the worker') },
  };
  assert.deepEqual(await loadReadingSpeed(), emptyProfile());
  assert.equal(await saveReadingSample(sample('one')), null);
  assert.equal(await resetReadingSpeed(), null);
});

test('storage that is broken or holds nonsense reads as an empty profile', async () => {
  globalThis.chrome = { storage: { local: memory({ readingSpeed: 'fast' }) } };
  assert.deepEqual(await loadReadingSpeed(), emptyProfile());
  globalThis.chrome = { storage: { local: { get: () => Promise.reject(new Error('gone')) } } };
  assert.deepEqual(await loadReadingSpeed(), emptyProfile());
});

test('the settings line says what Spine knows', () => {
  assert.deepEqual(describeReadingSpeed(emptyProfile(), true), { text: 'Learning as you read (starting at 238 words/min).', canReset: false });
  assert.deepEqual(describeReadingSpeed(fast, false), { text: 'Using the standard 238 words/min.', canReset: true });
  const { roundedAccountWpm } = estimateReadingSpeed(fast);
  assert.deepEqual(describeReadingSpeed(fast, true), { text: `About ${roundedAccountWpm} words/min, learned from 12 min of reading.`, canReset: true });
});

/* The worker */

test('the worker saves samples, resets, and refuses private tabs', async () => {
  const listeners = [];
  const event = { addListener() {} };
  const local = memory();
  const stub = {
    storage: { local, onChanged: event },
    runtime: {
      onMessage: { addListener: fn => listeners.push(fn) }, onConnect: event, onStartup: event, onInstalled: event,
      getURL: path => 'chrome-extension://spine/' + path, sendMessage: async () => {},
    },
  };
  // Everything else the worker sets up on waking is accepted and ignored.
  const anything = new Proxy(function () {}, { get: (_, name) => name === 'then' ? undefined : anything, apply: () => anything });
  globalThis.chrome = new Proxy(stub, { get: (target, name) => target[name] ?? anything });
  const worker = await build({
    entryPoints: ['src/background.js'], bundle: true, write: false, format: 'esm', platform: 'node', define: { SPINE_TEST: 'false' },
  });
  await import('data:text/javascript;base64,' + Buffer.from(worker.outputFiles[0].contents).toString('base64'));
  const ask = (message, sender) => new Promise(reply => { for (const listener of listeners) listener(message, sender, reply); });
  const tab = { tab: { id: 1, incognito: false }, url: 'https://piece.example/' };
  const secret = { tab: { id: 2, incognito: true }, url: 'https://piece.example/' };

  const replies = await Promise.all(['a', 'b', 'c'].map(id => ask({ type: 'spine:save-reading-sample', sample: sample(id) }, tab)));
  assert.ok(replies.every(reply => reply.ok));
  assert.deepEqual(local.data.readingSpeed.samples.map(s => s.id).sort(), ['a', 'b', 'c']);
  assert.deepEqual(await ask({ type: 'spine:save-reading-sample', sample: sample('d') }, secret), { ok: false });
  assert.deepEqual(await ask({ type: 'spine:reset-reading-speed' }, secret), { ok: false });
  assert.equal(local.data.readingSpeed.samples.length, 3);
  assert.equal((await ask({ type: 'spine:save-reading-sample', sample: { words: 1e9 } }, tab)).profile.samples.length, 3);

  const reset = await ask({ type: 'spine:reset-reading-speed' }, { url: 'chrome-extension://spine/options.html' });
  assert.deepEqual(reset, { ok: true, profile: local.data.readingSpeed });
  assert.deepEqual(reset.profile.samples, []);
});

/* The reader */

let browser, bundle;
before(async () => {
  browser = await chromium.launch(existsSync(chromium.executablePath()) ? { channel: 'chromium' } : { channel: 'chrome' });
  const built = await build({
    bundle: true, write: false, globalName: 'spine', loader: { '.css': 'text' }, define: { SPINE_TEST: 'true' },
    stdin: {
      contents: `export { Reader } from './src/content/reader.js';
        export { SharedReader } from './src/share/reader.js';
        export { buildArticle } from './src/content/article.js';`,
      resolveDir: process.cwd(),
    },
  });
  bundle = built.outputFiles[0].text;
});
after(() => browser?.close());

const URL_ = 'https://piece.example/lamp';
const PARAGRAPHS = 60;
// 60 paragraphs of four sentences, ten words each: 2400 words, 10 minutes.
const WORDS = PARAGRAPHS * 40;

async function open(t, { readingSpeed, settings = {}, touch = false, reader = true } = {}) {
  const context = await browser.newContext({ viewport: { width: touch ? 390 : 1200, height: 800 }, ...(touch && { hasTouch: true, isMobile: true }) });
  t.after(() => context.close());
  const page = await context.newPage();
  await page.route('**/*', route => route.request().url() === URL_
    ? route.fulfill({ contentType: 'text/html', body: '<!doctype html><title>The lamp</title><body></body>' })
    : route.abort());
  await page.goto(URL_);
  await page.addScriptTag({ content: bundle });
  await page.evaluate(({ readingSpeed, settings, PARAGRAPHS, url }) => {
    globalThis.blocks = () => Array.from({ length: PARAGRAPHS }, (_, p) => {
      const block = document.createElement('p');
      block.textContent = Array.from({ length: 4 }, (_, s) => `Sentence ${s} of paragraph ${p} has exactly ten words here.`).join(' ');
      return block;
    });
    globalThis.meta = () => ({ title: 'The lamp', url, lang: 'en', siteName: 'Piece', favicon: 'data:,' });
    // The extension as a page sees it, with the messages it was sent.
    globalThis.sent = [];
    const listeners = new Set();
    const data = { local: readingSpeed ? { readingSpeed } : {}, sync: { lens: 'read', autoRead: false, ...settings } };
    const area = name => ({
      async get(keys) {
        const names = keys == null ? Object.keys(data[name]) : [keys].flat();
        return Object.fromEntries(names.filter(key => key in data[name]).map(key => [key, data[name][key]]));
      },
      async set(values) {
        Object.assign(data[name], values);
      },
      async remove() {},
    });
    globalThis.stored = data;
    globalThis.changed = (name, key, newValue) => { for (const fn of listeners) fn({ [key]: { newValue } }, name); };
    globalThis.chrome = {
      storage: { local: area('local'), sync: area('sync'), onChanged: { addListener: fn => listeners.add(fn), removeListener: fn => listeners.delete(fn) } },
      runtime: { id: 'spine', async sendMessage(message) { sent.push(message); return { ok: true }; } },
    };
    globalThis.time = Date.now();
  }, { readingSpeed, settings, PARAGRAPHS, url: URL_ });
  const tab = {
    page,
    times: () => page.evaluate(() => ({
      header: reader.article.root.querySelector('.read-time').textContent,
      dock: reader.lensButtons.read.querySelector('small').textContent,
      meter: reader.layer.meter.textContent,
    })),
    samples: () => page.evaluate(() => sent.filter(m => m.type === 'spine:save-reading-sample').map(m => m.sample)),
    // Reads for some seconds, then scrolls the way a hand does.
    async read(seconds, pixels = 400) {
      return page.evaluate(async ({ seconds, pixels }) => {
        const from = reader.pacePlace().n;
        time += seconds * 1000;
        const { scroller } = reader.layer;
        const [before, was] = [rests, scroller.scrollTop];
        scroller.scrollTop += pixels;
        const moved = scroller.scrollTop !== was;
        do await settled(); while (moved && rests === before);
        return { from, to: reader.pacePlace().n };
      }, { seconds, pixels });
    },
    // Reads for some seconds, the last of them spent on one scroll of several
    // turns of the wheel. They come at once, on the test's clock: with real time
    // between them, a busy computer could let the page rest halfway.
    async wheel(seconds, { steps, pixels, every }) {
      return page.evaluate(async ({ seconds, steps, pixels, every }) => {
        const from = reader.pacePlace().n;
        const before = rests;
        time += seconds * 1000 - (steps - 1) * every;
        const faded = [];
        for (let step = 0; step < steps; step++) {
          if (step) time += every;
          reader.layer.scroller.scrollTop += pixels;
          reader.layer.scroller.dispatchEvent(new Event('scroll'));
          faded.push(reader.root.classList.contains('skimming'));
        }
        do await settled(); while (rests === before);
        return { from, to: reader.pacePlace().n, faded: faded.every(Boolean) };
      }, { seconds, steps, pixels, every });
    },
  };
  await page.evaluate(() => {
    // Once a scroll has rested and the reader has found its place. A scroll is
    // heard of in the next frame, however late that comes, and a jump that
    // scrolls nothing lands after 200 ms.
    globalThis.settled = async () => {
      do {
        await new Promise(done => setTimeout(done, 230));
        await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)));
      } while (reader.layer.scrolling);
    };
    globalThis.rests = 0;
    globalThis.ready = async made => {
      globalThis.reader = made;
      // How long a scroll lasts is on the test's clock too.
      reader.paceTracker.now = performance.now = () => time;
      const { rest } = reader.layer.handlers;
      reader.layer.on('rest', () => { rest(); rests++; });
    };
  });
  if (reader) {
    await page.evaluate(async () => {
      ready(new spine.Reader());
      await reader.openFound({ meta: meta(), blocks: blocks(), words: 0 });
      await settled();
    });
  }
  return tab;
}

// Each test has a browser context of its own.
describe('the reader', { concurrency: 2 }, () => {

test('an article is laid out with the reader’s own reading time, or the average one', async t => {
  const { page } = await open(t, { reader: false });
  const times = await page.evaluate(() => [undefined, 119, 476].map(wpm =>
    spine.buildArticle({ meta: meta(), blocks: blocks(), words: 0, wpm }).root.querySelector('.read-time').textContent));
  assert.deepEqual(times, ['10 min read', '20 min read', '5 min read']);
});

test('every time in the reader uses the pace learned before', async t => {
  const tab = await open(t, { readingSpeed: fast });
  const wpm = estimateReadingSpeed(fast, { doc: docHash(URL_) }).wpm;
  const total = readingMinutes(WORDS, wpm);
  assert.ok(total < 10);
  assert.deepEqual(await tab.times(), { header: `${total} min read`, dock: `${total} min`, meter: `0% · ${total} min left` });
  const lenses = await tab.page.evaluate(() => {
    reader.applyNotes({ keySentences: reader.article.sentences.filter(s => s.n % 4 < 2).map(s => s.id), collapseFolds: [], sections: { 0: 'A lamp is lit.' } }, { settled: true });
    const at = () => Object.fromEntries(['read', 'skim', 'supercut', 'outline'].map(lens => [lens, reader.lensMinutes(lens)]));
    const mine = at();
    const gist = reader.article.root.querySelector('.gist-time').textContent;
    reader.setLearning(false);
    return { mine, gist, average: at(), averageGist: reader.article.root.querySelector('.gist-time').textContent };
  });
  assert.equal(lenses.mine.skim, readingMinutes(WORDS / 2, wpm));
  assert.equal(lenses.average.skim, 5);
  assert.equal(lenses.average.read, 10);
  assert.ok(lenses.mine.supercut < lenses.average.supercut);
  assert.equal(lenses.gist, `${lenses.mine.supercut} min supercut`);
  assert.equal(lenses.averageGist, `${lenses.average.supercut} min supercut`);
});

test('reading down the page records what was read and updates the times at once', async t => {
  const tab = await open(t);
  assert.equal((await tab.times()).header, '10 min read');
  // 5 words a second.
  let words = 0;
  for (let i = 0; i < 8; i++) {
    const place = await tab.page.evaluate(() => reader.pacePlace().n);
    const next = await tab.page.evaluate(() => {
      // Where a 400 pixel scroll will land, to read for as long as it takes.
      // Only looked up: a scroll there and back would be one the reader hears of.
      const top = reader.layer.scroller.getBoundingClientRect().top + 110 + 400;
      return reader.article.sentences.find(s => s.frags.some(frag => [...frag.getClientRects()].some(line => line.bottom > top))).n;
    });
    words += (next - place) * 10;
    await tab.read((next - place) * 10 / 5);
  }
  const samples = await tab.samples();
  assert.ok(samples.length >= 4, `${samples.length} samples`);
  for (const one of samples) assert.ok(Math.abs(60 * one.words / one.seconds - 300) < 5, `${one.words} words in ${one.seconds}s`);
  const counted = samples.reduce((sum, one) => sum + one.words, 0);
  assert.ok(counted <= words && counted >= words - 100, `counted ${counted} of ${words}`);
  assert.equal(samples[0].doc, docHash(URL_));
  const wpm = await tab.page.evaluate(() => reader.readingWpm());
  assert.ok(wpm > 255 && wpm < 300, String(wpm));
  assert.equal((await tab.times()).header, `${readingMinutes(WORDS, wpm)} min read`);
  assert.equal((await tab.times()).dock, `${readingMinutes(WORDS, wpm)} min`);
});

test('going back a few lines does not count the same words twice', async t => {
  const tab = await open(t);
  await tab.read(4, 300);
  const first = await tab.page.evaluate(() => reader.paceTracker.segment.lastN);
  await tab.read(1, -40);
  const { to } = await tab.read(20, 340);
  const total = (await tab.samples()).reduce((sum, one) => sum + one.words, 0);
  assert.ok(to > first);
  assert.equal(total, (to - 1) * 10);
});

test('jumps, new lenses, resizes and covered text are not reading', async t => {
  const tab = await open(t);
  const { page } = tab;
  const none = async what => assert.deepEqual(await tab.samples(), [], what);
  await page.evaluate(async () => {
    // As long as reading there would have taken.
    time += 120000;
    reader.scrollToElement(reader.article.sentences[60].frags[0]);
    await new Promise(done => setTimeout(done, 1500));
  });
  await none('a jump');
  // A second's scroll after each of these is too short to count, unless the
  // time before it was kept.
  await page.evaluate(async () => { time += 20000; reader.setLens('skim'); reader.setLens('read'); await settled(); });
  await tab.read(1);
  await none('a lens');
  await page.evaluate(() => { time += 20000; });
  await page.setViewportSize({ width: 700, height: 800 });
  await page.evaluate(() => settled());
  await tab.read(1);
  await none('a resize');
  const paused = () => page.evaluate(async () => { await new Promise(done => setTimeout(done, 20)); return reader.paceTracker.paused; });
  const covers = {
    panel: [() => reader.layer.togglePanel('appearance', true), () => reader.layer.closePanels()],
    help: [() => reader.layer.toggleHelp(true), () => reader.layer.toggleHelp(false)],
    lightbox: [() => reader.layer.openLightbox(new Image()), () => reader.layer.closeLightbox()],
    window: [
      () => { document.hasFocus = () => false; window.dispatchEvent(new Event('blur')); },
      () => { delete document.hasFocus; window.dispatchEvent(new Event('focus')); },
    ],
    tab: [
      () => { Object.defineProperty(document, 'hidden', { value: true, configurable: true }); document.dispatchEvent(new Event('visibilitychange')); },
      () => { delete document.hidden; document.dispatchEvent(new Event('visibilitychange')); },
    ],
  };
  for (const [name, [cover, uncover]] of Object.entries(covers)) {
    assert.equal(await paused(), false, `before the ${name}`);
    await page.evaluate(cover);
    assert.equal(await paused(), true, `with the ${name}`);
    await tab.read(20);
    await none(name);
    await page.evaluate(uncover);
    await page.waitForTimeout(260);
    assert.equal(await paused(), false, `after the ${name}`);
    await tab.read(1);
    await none(`after the ${name}`);
  }
  // Reading picks up from here.
  await tab.read(20);
  assert.equal((await tab.samples()).length, 1);
});

async function openSkim(t) {
  const tab = await open(t, { settings: { lens: 'skim' } });
  await tab.page.evaluate(async () => {
    reader.applyNotes({ keySentences: reader.article.sentences.filter(s => s.n % 4 === 1).map(s => s.id) }, { settled: true });
    reader.setLens('skim');
    await settled();
  });
  return tab;
}

test('on a computer, Skim learns from reading between short scrolls', async t => {
  const tab = await openSkim(t);
  const faded = () => tab.page.evaluate(() => reader.root.classList.contains('skimming'));
  assert.equal(await faded(), false, 'the text rests unfaded');
  const wpm = await tab.page.evaluate(() => reader.readingWpm());
  let read = 0;
  for (let i = 0; i < 4; i++) {
    // A few turns of the wheel, over a third of a second.
    const { from, to, faded: fadedWhile } = await tab.wheel(30, { steps: 5, pixels: 80, every: 70 });
    assert.ok(fadedWhile, 'the scroll faded nothing, so it tests nothing');
    read += (to - from) * 10;
  }
  const samples = await tab.samples();
  assert.equal(samples.length, 4);
  assert.ok(samples.every(one => one.seconds === 30 && one.lens === 'read' && one.weight === 1));
  // All of the text shows at rest, so all of it counts.
  assert.equal(samples.reduce((sum, one) => sum + one.words, 0), read);
  assert.notEqual(await tab.page.evaluate(() => reader.readingWpm()), wpm);
});

test('a long scroll in Skim on a computer is skimming, not reading', async t => {
  const tab = await openSkim(t);
  const { from, to, faded } = await tab.wheel(20, { steps: 19, pixels: 20, every: 100 });
  assert.ok(faded && to > from);
  assert.deepEqual(await tab.samples(), []);
  // Reading on from there counts again.
  await tab.read(20);
  assert.equal((await tab.samples()).length, 1);
});

test('holding ⌥ is a look at the key sentences, not reading, in any lens', async t => {
  const tab = await openSkim(t);
  const { page } = tab;
  const hold = on => page.evaluate(on => reader.setXray(on), on);
  for (const lens of ['skim', 'read']) {
    await page.evaluate(async lens => { reader.setLens(lens); await settled(); }, lens);
    const before = (await tab.samples()).length;
    const none = async what => assert.equal((await tab.samples()).length, before, `${lens}: ${what}`);
    await hold(true);
    await tab.read(20);
    await none('held through the scroll');
    await tab.read(20);
    await none('still held');
    await hold(false);
    await tab.read(20);
    await none('let go before the scroll');
    await hold(true);
    await hold(false);
    await tab.read(20);
    await none('held for a moment while the page rested');
    await tab.read(20);
    assert.equal((await tab.samples()).length, before + 1, `${lens}: reading counts again once ⌥ is up`);
  }
});

test('on a phone, Skim counts the sentences left standing', async t => {
  const tab = await open(t, { touch: true, settings: { lens: 'skim' } });
  await tab.page.evaluate(async () => {
    reader.applyNotes({ keySentences: reader.article.sentences.filter(s => s.n % 2).map(s => s.id) }, { settled: true });
    reader.setLens('skim');
    await settled();
  });
  const { from, to } = await tab.read(30, 1600);
  const [one] = await tab.samples();
  const half = Array.from({ length: to - from }, (_, i) => from + 1 + i).filter(n => n % 2).length * 10;
  assert.deepEqual([one.words, one.lens, one.weight], [half, 'skim', 0.5]);
});

test('Supercut counts only what is not folded', async t => {
  const tab = await open(t);
  await tab.page.evaluate(async () => {
    reader.applyNotes({ keySentences: reader.article.sentences.filter(s => s.n % 4 === 1).map(s => s.id), collapseFolds: [] }, { settled: true });
    reader.setLens('supercut');
    await settled();
  });
  const { from, to } = await tab.read(30);
  const [one] = await tab.samples();
  const kept = Array.from({ length: to - from }, (_, i) => from + 1 + i).filter(n => n % 4 === 1).length * 10;
  assert.deepEqual([one.words, one.lens], [kept, 'supercut']);
});

test('changes from settings, other tabs and other devices show without reopening', async t => {
  const tab = await open(t);
  const mine = `${readingMinutes(WORDS, estimateReadingSpeed(fast).wpm)} min read`;
  await tab.page.evaluate(profile => changed('local', 'readingSpeed', profile), fast);
  assert.equal((await tab.times()).header, mine);
  await tab.page.evaluate(() => changed('sync', 'learnReadingSpeed', false));
  assert.equal((await tab.times()).header, '10 min read');
  for (let i = 0; i < 3; i++) await tab.read(20);
  assert.deepEqual(await tab.samples(), [], 'learned while turned off');
  await tab.page.evaluate(() => changed('sync', 'learnReadingSpeed', undefined));
  assert.equal((await tab.times()).header, mine);
  await tab.page.evaluate(() => changed('local', 'readingSpeed', { v: 1, resetAt: Date.now(), samples: [] }));
  assert.equal((await tab.times()).header, '10 min read');
});

test('closing stops the clock and lets go of the page, and opening starts it again', async t => {
  const tab = await open(t);
  const live = () => tab.page.evaluate(() => [Boolean(reader.paceEvents), reader.paceTracker.started]);
  assert.deepEqual(await live(), [true, true]);
  const signal = await tab.page.evaluateHandle(() => reader.paceEvents.signal);
  await tab.page.evaluate(() => reader.close());
  assert.deepEqual(await live(), [false, false]);
  assert.equal(await signal.evaluate(s => s.aborted), true);
  await tab.page.evaluate(async () => { reader.href = location.href; await reader.open(); await settled(); });
  assert.deepEqual(await live(), [true, true]);
  await tab.read(20);
  assert.equal((await tab.samples()).length, 1);
  await tab.page.evaluate(() => reader.destroy());
  assert.deepEqual(await live(), [false, false]);
});

test('a link never carries the sender’s speed', async t => {
  const tab = await open(t, { readingSpeed: fast });
  const { payload, wpm } = await tab.page.evaluate(() => ({ payload: JSON.stringify(reader.sharePayload()), wpm: reader.readingWpm() }));
  assert.notEqual(wpm, DEFAULT_WPM);
  assert.doesNotMatch(payload, /readingSpeed|wpm|fast-/i);
});

test('a shared page shows average times and learns nothing about whoever opens it', async t => {
  const tab = await open(t, { readingSpeed: fast, reader: false });
  const seen = await tab.page.evaluate(async () => {
    const asked = [];
    for (const area of Object.values(chrome.storage)) {
      for (const name of ['get', 'set']) {
        const real = area[name];
        if (real) area[name] = keys => { asked.push(...(typeof keys === 'string' ? [keys] : Array.isArray(keys) ? keys : Object.keys(keys))); return real(keys); };
      }
    }
    ready(new spine.SharedReader({ id: 'abc', from: 'Ada', article: { meta: meta(), blocks: blocks().map(b => b.outerHTML), words: 0 }, by: {} }, () => 'data:,'));
    await reader.openShared();
    await settled();
    for (let i = 0; i < 4; i++) {
      time += 20000;
      reader.layer.scroller.scrollTop += 400;
      await settled();
    }
    return {
      asked, started: reader.paceTracker.started, samples: reader.readingSpeed.samples,
      minutes: reader.lensMinutes('read'), header: reader.article.root.querySelector('.read-time').textContent,
      kept: Object.keys(localStorage),
    };
  });
  assert.equal(seen.asked.includes('readingSpeed'), false);
  assert.deepEqual([seen.started, seen.samples, seen.minutes, seen.header], [false, [], 10, '10 min read']);
  assert.equal(seen.kept.some(key => /speed/i.test(key)), false);
  assert.deepEqual(await tab.samples(), []);
});

});
