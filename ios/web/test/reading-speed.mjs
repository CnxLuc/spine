// Checks the reader's own pace: every time the page and the app's bars show
// follows it, at opening and as it changes, and only steady reading is timed,
// not a fling, a jump, a covered page or a turn back.
//
//   node ios/web/build.mjs && node ios/web/test/reading-speed.mjs
import assert from 'node:assert/strict';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import * as esbuild from 'esbuild';
import { webkit } from 'playwright';
import { docHash, readingMinutes, sanitizeSample } from '../../../src/shared/reading-speed.js';
import { readerPage } from './top.mjs';

const url = 'https://example.org/lighthouse';
const meta = { title: 'The Lighthouse', url, siteName: 'Example', byline: 'Dana Reed', lang: 'en' };
const range = (count, make) => Array.from({ length: count }, (_, i) => make(i + 1)).join('');
const piece = html => ({ meta, html });
// Six words to a sentence, a line each: none runs over a page.
const short = piece(range(300, i => `<p>Boat ${i} came in at dusk.</p>`));
const sections = piece(range(6, s => `<h2>Part ${s}</h2>` + range(16, i =>
  `<p>Part ${s} opened on day ${i} with rain over the sound and the harbour. The keeper wrote it down in the log before he slept. Nobody came to read it for the whole of that long winter. The lamp burned until the morning and was put out by hand.</p>`)));
const book = {
  bookID: 'islands', bookTitle: 'The Islands', bookByline: 'Dana Reed', bookMode: 'nonfiction',
  chapterId: 'ch-002', chapterIndex: 1, chapterCount: 3, chapterTitle: 'The Sound',
  prevChapter: { id: 'ch-001', title: 'The harbour', words: 1800 },
  nextChapter: { id: 'ch-003', title: 'The far shore', words: 7200 },
};
const canvases = {
  scroll: { size: [402, 874], layout: { mode: 'scroll', top: 107, bottom: 108, canvas: 'compact' } },
  paged: { size: [402, 874], layout: { mode: 'paged', top: 107, bottom: 108, canvas: 'compact' } },
  spread: { size: [951, 669], layout: { mode: 'spread', top: 54, bottom: 76, hingeX: 475.5, hingeGap: 60, canvas: 'inner-book' } },
};

let checks = 0;
const passed = label => {
  checks++;
  console.log(`✓ ${label}`);
};

async function canvas(browser, name, run) {
  const page = await readerPage(browser);
  const { size: [width, height], layout } = canvases[name];
  await page.setViewportSize({ width, height });
  // Reading takes time these checks don't have: the tracker's clock skips ahead.
  await page.evaluate(() => {
    window.__skipped = 0;
    window.spine.reader.paceTracker.now = () => Date.now() + window.__skipped;
  });
  const command = (command, args) => page.evaluate(([command, args]) => window.spine.command(command, args), [command, args]);
  await run({
    name, page, command,
    async open(content, { lens = 'read', wpm = 238, enabled = true, ...changes } = {}) {
      const opened = await command('open', {
        articleID: 'lighthouse', content, layout, settings: { lens, autoRead: false }, readingSpeed: { wpm, enabled, docKey: url }, ...changes,
      });
      // The page settles before anyone scrolls it.
      await page.waitForTimeout(500);
      return opened;
    },
    last: type => page.evaluate(type => window.__posts.findLast(post => post.type === type), type),
    text: selector => page.locator(`.scroller ${selector}`).first().textContent(),
    wait: seconds => page.evaluate(seconds => { window.__skipped += seconds * 1000; }, seconds),
    // What the app hears of her pace while something happens.
    async samples(act) {
      const from = await page.evaluate(() => window.__posts.length);
      await act();
      return page.evaluate(from => window.__posts.slice(from).filter(post => post.type === 'readingSample'), from);
    },
    async scroll(by) {
      const before = await page.evaluate(() => scrollY);
      await page.mouse.move(200, 400);
      await page.mouse.wheel(0, by);
      await page.waitForFunction(before => scrollY !== before && !window.spine.reader.scrolling, before);
      await page.waitForTimeout(400);
    },
    async turn(delta) {
      await command('turnPage', { delta });
      await page.waitForFunction(() => !window.spine.reader.bookTurn.active);
    },
  });
  await page.close();
}

function valid(sample, { lens = 'read' } = {}) {
  const { type, ...rest } = sample;
  assert.deepEqual(sanitizeSample(rest), rest, 'The app would drop or change this sample');
  assert.equal(rest.lens, lens);
  assert.equal(rest.doc, docHash(url));
  return rest;
}

// One key sentence in four, unless a page of them alone has to be worth timing.
const takeNotes = (page, inFour = 1) => page.evaluate(inFour => {
  const { reader } = window.spine;
  const keys = reader.article.sentences.filter(s => (s.n + 2) % 4 < inFour).map(s => s.id);
  reader.applyNotes({ keySentences: keys, collapseFolds: [] }, { settled: true });
  for (const { index } of reader.article.sections) reader.applySection(index, `What part ${index + 1} says, in a line.`);
  reader.saveNotes({ notes: {} });
}, inFour);

async function times({ page, command, open, last, text, scroll }) {
  let opened = await open(sections, { wpm: 360 });
  const { words } = opened;
  await takeNotes(page);
  await scroll(1500);
  // Each time shown, against the words it stands for, worked out here.
  const shows = async wpm => {
    const count = await page.evaluate(() => {
      const { article, keys, runs } = window.spine.reader;
      const sum = sentences => sentences.reduce((sum, s) => sum + s.words, 0);
      return {
        read: sum(article.sentences),
        skim: sum(article.sentences.filter(s => keys.has(s.id))),
        supercut: sum(article.sentences) - sum(runs.flatMap(run => run.hidden)),
        sections: article.sections.map(section => sum(section.sentences)),
      };
    });
    assert.equal(count.read, words);
    const { lenses } = await last('lenses');
    for (const lens of ['read', 'skim', 'supercut']) assert.equal(lenses[lens].minutes, readingMinutes(count[lens], wpm), lens);
    assert.equal(await text('.read-time'), `${readingMinutes(words, wpm)} min read`);
    assert.deepEqual((await last('sections')).sections.map(s => s.minutes), count.sections.map(n => readingMinutes(n, wpm)));
    assert.equal(await text('.callout-pill'), `Read the section · ${readingMinutes(count.sections[0], wpm)} min`);
    const { left, fraction } = await last('meter');
    assert.ok(fraction > 0.05 && fraction < 0.9);
    assert.equal(left, Math.round(readingMinutes(words, wpm) * (1 - fraction)));
    return lenses;
  };
  assert.equal(opened.minutes, readingMinutes(words, 360));
  const fast = await shows(360);
  assert.ok(fast.read.minutes < readingMinutes(words));
  passed(`Opened at 360 wpm: ${words} words in ${fast.read.minutes} min, not ${readingMinutes(words)}`);

  // The word counts the app keeps, so it can work the minutes out itself.
  const notes = await last('notes');
  assert.ok(Number.isInteger(notes.supercutWords) && Number.isInteger(notes.outlineWords));
  assert.equal(notes.supercut, readingMinutes(notes.supercutWords, 360));
  assert.equal(notes.outline, readingMinutes(notes.outlineWords, 360));
  passed(`The notes carry their word counts: ${notes.supercutWords} and ${notes.outlineWords}`);

  const at = await page.evaluate(() => scrollY);
  await command('readingSpeed', { wpm: 160, enabled: true });
  const slow = await shows(160);
  assert.ok(slow.read.minutes > fast.read.minutes && slow.supercut.minutes > fast.supercut.minutes);
  assert.equal(await page.evaluate(() => scrollY), at, 'The page moved');
  passed(`Slowed to 160 wpm where it stood: ${slow.read.minutes} min`);
  await command('readingSpeed', { wpm: null, enabled: true });
  await shows(238);
  passed('No pace of hers yet: the average');

  await command('upNext', { title: 'The next piece', source: 'Example', minutes: 7 });
  await command('readingSpeed', { wpm: 160, enabled: true });
  assert.equal(await text('.up-next-meta'), 'Example · 7 min');
  opened = await open(sections);
  await page.evaluate(() => window.spine.reader.saveNotes({ notes: {} }));
  const none = await last('notes');
  assert.deepEqual([none.supercut, none.outline, none.supercutWords, none.outlineWords], [null, null, null, null]);
  passed('Without notes there is nothing to count');

  await open(sections, { book, wpm: 360 });
  const chapter = async wpm => {
    assert.equal(await text('.chapter-opener .chapter-time'), `${readingMinutes(words, wpm)} min read`);
    assert.equal(await text('.chapter-next .chapter-time'), `Full ${readingMinutes(7200, wpm)} min · Supercut ~${readingMinutes(7200 * 0.34, wpm)} min`);
  };
  await chapter(360);
  await command('readingSpeed', { wpm: 160, enabled: true });
  await chapter(160);
  passed('A chapter and the one after it');
}

async function scrolling({ page, command, open, wait, samples, scroll }) {
  // One screenful of reading: a scroll, and the time it took to read.
  const read = (by = 500, seconds = 20) => samples(async () => {
    await wait(seconds);
    await scroll(by);
  });
  const top = () => page.evaluate(() => window.spine.reader.topPlace().n);
  await open(sections);
  assert.deepEqual(await read(), [], 'The first scroll only says where she is');
  const from = await top();
  const [first, ...more] = await read();
  assert.equal(more.length, 0);
  const sample = valid(first);
  const passedWords = await page.evaluate(([from, to]) =>
    window.spine.reader.article.sentences.filter(s => s.n > from && s.n <= to).reduce((sum, s) => sum + s.words, 0), [from, await top()]);
  assert.equal(sample.words, passedWords);
  assert.ok(sample.seconds >= 20 && sample.seconds < 23);
  passed(`Scrolling: ${sample.words} words in ${sample.seconds} s`);

  assert.deepEqual(await read(5000, 0.5), [], 'A fling counted');
  assert.equal((await read()).length, 1);
  passed('A fling is not reading');

  assert.deepEqual(await samples(async () => {
    await wait(20);
    await command('jump', { index: 3 });
    await page.waitForTimeout(1000);
  }), []);
  assert.deepEqual(await read(), [], 'A jump counted');
  assert.equal((await read()).length, 1);
  assert.deepEqual(await samples(async () => {
    await wait(20);
    await command('scrollRatio', { ratio: 0.1 });
    await page.waitForTimeout(400);
  }), []);
  passed('A jump is not reading');

  await read();
  assert.deepEqual(await samples(async () => {
    await command('active', { active: false });
    await wait(20);
    await command('active', { active: true });
    await scroll(500);
  }), [], 'Time under a sheet counted');
  await read(-300, 1);
  await read();
  assert.deepEqual(await samples(async () => {
    await command('active', { active: false });
    await wait(20);
    await scroll(500);
  }), [], 'A covered page counted');
  await command('active', { active: true });
  assert.deepEqual(await read(), []);
  assert.equal((await read()).length, 1);
  passed('A covered page is not being read');

  await command('readingSpeed', { wpm: 238, enabled: false });
  await read();
  assert.deepEqual(await read(), []);
  await command('readingSpeed', { wpm: 238, enabled: true });
  await read();
  assert.equal((await read()).length, 1);
  passed('Nothing is timed while it is off');

  // Skim's key sentences stand out, one in four. Supercut leaves out only what
  // it folds, so more of each paragraph shows.
  for (const [lens, seconds] of [['skim', 15], ['supercut', 40]]) {
    await open(sections, { lens });
    await takeNotes(page);
    await command('lens', { lens });
    await page.waitForTimeout(1300);
    await read(300);
    const from = await top();
    const [sample] = await read(900, seconds);
    const { words } = valid(sample, { lens });
    const [kept, all] = await page.evaluate(([lens, from, to]) => {
      const passed = window.spine.reader.article.sentences.filter(s => s.n > from && s.n <= to);
      const kept = passed.filter(s => (lens === 'skim' ? s.n % 4 === 2 : s.frags[0].getClientRects().length > 0));
      return [kept, passed].map(sentences => sentences.reduce((sum, s) => sum + s.words, 0));
    }, [lens, from, await top()]);
    assert.equal(words, kept);
    assert.ok(kept < all, 'Nothing was left out');
    passed(`${lens}: the ${words} words it keeps of ${all}`);
  }
  await command('lens', { lens: 'outline' });
  await page.waitForTimeout(1300);
  await read(200);
  assert.deepEqual(await read(200), []);
  await command('close');
  assert.equal(await page.evaluate(() => window.spine.reader.paceTracker.started), false);
  passed('Outline is not timed, nor a closed piece');
}

async function turning({ name, page, command, open, wait, samples, scroll, turn }) {
  const after = (seconds, act) => samples(async () => {
    await wait(seconds);
    await act();
  });
  await open(short);
  const count = await page.evaluate(() => {
    const { firstSentence, lastSentence } = window.spine.command('visiblePage');
    return (lastSentence - firstSentence + 1) * 6;
  });
  const [first, ...more] = await after(count / 4, () => turn(1));
  assert.equal(more.length, 0);
  const sample = valid(first);
  assert.equal(sample.words, count);
  assert.ok(sample.seconds >= count / 4 && sample.seconds < count / 4 + 3);
  passed(`${name}: ${sample.words} words in ${sample.seconds} s`);

  assert.deepEqual(await after(25, () => turn(-1)), [], 'A turn back counted');
  assert.equal((await after(25, () => turn(1))).length, 1);
  assert.deepEqual(await after(1, () => turn(1)), [], 'A page flicked past counted');
  assert.deepEqual(await after(25, () => command('scrollRatio', { ratio: 0.5 })), [], 'A jump counted');
  // From the contents to the page after this one, which is no turn either.
  assert.deepEqual(await after(25, () => page.evaluate(() => {
    const { reader } = window.spine;
    const n = window.spine.command('visiblePage').lastSentence + 1;
    window.spine.command('jumpSentence', { n });
    if (reader.lastTrackedSpread !== reader.spread) throw new Error('Lost track of the spread');
  })), [], 'A jump to the next page counted');
  assert.equal((await after(25, () => turn(1))).length, 1);
  assert.deepEqual(await samples(async () => {
    await command('active', { active: false });
    await wait(25);
    await command('active', { active: true });
    await turn(1);
  }), [], 'Time under a sheet counted');
  assert.deepEqual(await after(20, async () => {
    await command('active', { active: false });
    await turn(1);
    await command('active', { active: true });
    await turn(1);
  }), [], 'A page turned under a sheet left its time to the next');
  passed(`${name}: only a page read and turned counts`);

  // A page laid out again partway through: she reads the rest at a pace that
  // looks real, but its words include those she had read before. Only the turn
  // after it counts.
  const { size: [width, height], layout } = canvases[name];
  const halfway = async (what, change) => {
    // Well before the end, so there are full pages to turn.
    await command('scrollRatio', { ratio: 0.2 });
    assert.deepEqual(await after(25, async () => {
      await change();
      await page.waitForTimeout(700);
      await wait(25);
      await turn(1);
    }), [], `The rest of a page counted after ${what}`);
    assert.equal((await after(25, () => turn(1))).length, 1, `The page after ${what} didn’t count`);
  };
  await halfway('a new text size', () => command('appearance', { size: 25 }));
  await halfway('new margins', () => command('layout', { ...layout, bottom: layout.bottom + 60 }));
  await halfway('a new width', () => page.setViewportSize({ width: width - 40, height }));
  await halfway('a new height', () => page.setViewportSize({ width: width - 40, height: height - 60 }));
  await page.setViewportSize({ width, height });
  await command('layout', layout);
  await page.waitForTimeout(700);
  passed(`${name}: a page laid out again partway through is left out, not the next`);

  // From pages to scrolling and back: each is timed its own way.
  // Well before the end, so there is room to scroll and turn.
  await command('scrollRatio', { ratio: 0.3 });
  assert.deepEqual(await after(25, async () => {
    await command('layout', { ...layout, mode: 'scroll' });
    await page.waitForTimeout(700);
    await scroll(400);
  }), [], 'A change of layout counted');
  assert.equal((await after(25, () => scroll(700))).length, 1);
  assert.deepEqual(await after(25, async () => {
    await command('layout', layout);
    await page.waitForTimeout(700);
    await wait(25);
    await turn(1);
  }), [], 'A change of layout counted');
  assert.equal((await after(25, () => turn(1))).length, 1);
  passed(`${name}: a change of layout starts afresh`);

  // Notes that come partway through a page change what Skim and Supercut give
  // her to read on it. In Read they change nothing.
  for (const [lens, counted] of [['read', 1], ['skim', 0], ['supercut', 0]]) {
    await open(sections, { lens });
    // Off the title page, which has too few words to count.
    await turn(1);
    const samplesOnTurn = await after(30, async () => {
      await takeNotes(page, 3);
      await page.waitForTimeout(500);
      await wait(lens === 'read' ? 0 : 30);
      await turn(1);
    });
    assert.equal(samplesOnTurn.length, counted, `${lens}: notes partway through a page`);
    assert.equal((await after(20, () => turn(1))).length, 1, `${lens}: the page after the notes`);
  }
  passed(`${name}: notes that arrive partway through a page`);

  // Saved notes, a saved place or a chapter's end lay the page out as it
  // opens. She hasn't read any of it, so the first turn counts.
  await open(sections, { lens: 'read' });
  await takeNotes(page, 3);
  const { fingerprint } = await page.evaluate(() => ({ fingerprint: window.spine.reader.article.fingerprint }));
  const keySentences = await page.evaluate(() => [...window.spine.reader.keys]);
  const saved = { v: 1, fingerprint, notes: { keySentences, collapseFolds: [], sections: {} }, bridges: {}, asked: [] };
  for (const lens of ['read', 'skim', 'supercut']) {
    await open(sections, { lens, notes: saved, position: { n: 60, ratio: 0.4 } });
    const place = await page.evaluate(() => ({ spread: window.spine.reader.spread, keys: window.spine.reader.keys.size }));
    assert.ok(place.spread > 0 && place.keys > 0, `${lens}: opened at ${JSON.stringify(place)}`);
    assert.equal((await after(20, () => turn(1))).length, 1, `${lens}: the page it opened at`);
  }
  passed(`${name}: opening at a saved place, with saved notes, is timed from there`);

  // Sentences that run over a page count once between the two.
  await open(sections);
  const [all, each] = await page.evaluate(() => {
    const { reader } = window.spine;
    return [reader.article.words, Array.from({ length: reader.spreads }, (_, spread) => reader.wordsOnSpread(spread))];
  });
  const sum = each.reduce((sum, words) => sum + words, 0);
  assert.ok(Math.abs(sum - all) <= each.length, `${sum} of ${all} words`);
  passed(`${name}: ${each.length} spreads share ${all} words`);
}

// The sync page's side of reading speed, with the server and the engine that
// would call it stood in for.
async function sync() {
  const web = dirname(dirname(fileURLToPath(import.meta.url)));
  const { outputFiles: [{ text }] } = await esbuild.build({
    entryPoints: [join(web, 'sync.js')], bundle: true, format: 'esm', write: false,
    plugins: [{
      name: 'stand-in',
      setup(build) {
        build.onLoad({ filter: /sync-transport\.js$/ }, () => ({ contents: 'export const pairingToken = null; export const connect = async () => ({ read: async () => ({}) });' }));
        build.onLoad({ filter: /library-sync\.js$/ }, () => ({ contents: 'export const syncURL = url => url; export const syncLibrary = async (remote, local) => local;' }));
      },
    }],
  });
  let answer = () => null;
  globalThis.window = { webkit: { messageHandlers: { library: { postMessage: async message => answer(message) } } } };
  await import(`data:text/javascript;base64,${Buffer.from(text).toString('base64')}`);
  const local = await window.syncLibrary('code');
  const profile = { v: 1, resetAt: 5, samples: [] };
  const heard = [];
  answer = message => {
    heard.push(message);
    return message.type === 'readReadingSpeed' ? profile : 1;
  };
  assert.deepEqual(await local.readReadingSpeed(), profile);
  assert.equal(await local.applyReadingSpeed(profile), true);
  assert.deepEqual(heard, [{ type: 'readReadingSpeed' }, { type: 'applyReadingSpeed', profile }]);
  answer = () => { throw new Error('Unknown request'); };
  assert.equal(await local.readReadingSpeed(), null);
  assert.equal(await local.applyReadingSpeed(profile), false);
  answer = () => { throw new Error('The disk is full'); };
  await assert.rejects(local.readReadingSpeed(), /disk is full/);
  await assert.rejects(local.applyReadingSpeed(profile), /disk is full/);
  passed('Sync asks the app for her pace, and an older app can say no');
}

const browser = await webkit.launch();
try {
  await Promise.all([
    sync(),
    canvas(browser, 'scroll', times),
    canvas(browser, 'scroll', scrolling),
    canvas(browser, 'paged', turning),
    canvas(browser, 'spread', turning),
  ]);
  console.log(`\n${checks} checks of her pace`);
} finally {
  await browser.close();
}
