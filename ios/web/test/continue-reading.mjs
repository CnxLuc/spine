// Checks that Continue reading puts back the sentence that was at the top,
// just under the app's top buttons, in every lens, in WebKit at iPhone size,
// with the sample essay and its saved notes. A chapter's first sentence comes
// back under its heading, where the lens shows it. Where a lens hides the
// sentence, the pill that holds it (Supercut) or its chapter's heading
// (Outline) goes there instead. In Outline it opened most of a screen above,
// under the chapter before: the folds settled after the page was placed
// (ComfortJourney, 3428bfe). Then the round trip the app makes: a chapter
// from the contents, the place the reader saves on leaving, and back.
//
//   node ios/web/build.mjs --dev && node ios/web/test/continue-reading.mjs
import { webkit } from 'playwright';
import { readFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const web = resolve(here, '../../Spine/Web');
const sample = resolve(here, '../../Spine/Sample');
const content = JSON.parse(await readFile(join(sample, 'self-reliance-article.json'), 'utf8'));
const notes = JSON.parse(await readFile(join(sample, 'self-reliance-notes.json'), 'utf8'));
// The app's chrome: the top buttons over the page, the lens bar under it.
const insets = { top: 110, bottom: 104 };
// Where the reader puts it: 40 points under the top buttons.
const line = insets.top + 40;

const browser = await webkit.launch();

async function reader() {
  const page = await browser.newPage({ viewport: { width: 402, height: 874 } });
  await page.addInitScript(() => {
    window.__posts = [];
    window.webkit = { messageHandlers: { spine: { postMessage: m => window.__posts.push(m) }, spineReply: { postMessage: async () => null } } };
  });
  await page.route('**/*', route => (route.request().url().startsWith('file:') ? route.continue() : route.abort()));
  await page.goto(pathToFileURL(join(web, 'reader.html')).href);
  await page.waitForFunction(() => window.__posts.some(post => post.type === 'ready'), null, { timeout: 10000 });
  return page;
}

// Where the sentence, or what stands for it in this lens, is now, and where
// it should be: 40 points under the top buttons, or a heading 16 under them.
function place(n) {
  const { reader } = window.spine;
  const sentence = reader.article.byId.get(`s${n}`);
  const first = sentence.frags[0];
  const section = reader.article.sections.find(s => s.el === first.closest('.sec'));
  const shown = [...reader.article.root.querySelectorAll(`.s[data-s="${n}"]`)].find(element => reader.shows(element));
  let target = shown;
  let what = 'the sentence';
  let want = reader.insets.top + 40;
  if (section.headingEl && section.el.querySelector('.s') === first && reader.shows(section.headingEl)) {
    target = section.headingEl;
    what = 'its chapter’s heading, over it';
    want = reader.insets.top + 16;
  } else if (!target && reader.lens === 'outline') {
    target = [section.headingEl, section.callout].find(element => element && reader.shows(element));
    what = target === section.headingEl ? 'its chapter’s heading' : 'its chapter’s note';
  } else if (!target) {
    const run = sentence.frags[0].dataset.run ?? sentence.block.el.dataset.run;
    target = run && [...reader.article.root.querySelectorAll(`.pill[data-run="${run}"]`)].find(element => reader.shows(element));
    what = 'the pill that holds it';
  }
  if (!target) return { what: 'nothing', top: null, want };
  const inset = target.matches('.pill') ? parseFloat(getComputedStyle(target).paddingTop) : 0;
  const top = (target.getClientRects()[0] ?? target.getBoundingClientRect()).top + inset;
  return { what, top: Math.round(top), want, words: target.textContent.trim().slice(0, 36) };
}

// Where a chapter starts on the screen: its heading, where the lens shows
// it, or else its first words.
function chapterTop(title) {
  const { reader } = window.spine;
  const section = reader.article.sections.find(s => s.heading.replace(/\s+/g, ' ').trim() === title);
  if (section.headingEl && reader.shows(section.headingEl)) return { what: 'its heading', top: Math.round(section.headingEl.getBoundingClientRect().top) };
  const words = [...section.body.querySelectorAll('.s, .pill')].find(element => reader.shows(element));
  return { what: 'its first words', top: words ? Math.round(words.getClientRects()[0].top) : null };
}

async function size(size) {
  const page = await reader();
  // The sentences to come back to: the first of three chapters, and one
  // halfway through each, which Outline folds under the note.
  const saved = await page.evaluate(
    ({ content, notes, insets, size }) => {
      window.spine.command('open', { content, notes, settings: { lens: 'read', size }, access: { ready: false, consent: false }, insets });
      const { article } = window.spine.reader;
      const picks = [];
      for (const chapter of notes.notes.chapters.filter((_, index) => [1, 4, 6].includes(index))) {
        const first = article.byId.get(chapter.start);
        const section = article.sections[first.sec];
        const middle = section.sentences[Math.floor(section.sentences.length / 2)];
        picks.push({ n: first.n, where: `the start of “${chapter.title}”` }, { n: middle.n, where: `halfway through “${chapter.title}”` });
      }
      return picks;
    },
    { content, notes, insets, size },
  );
  const results = [];
  for (const lens of ['read', 'skim', 'supercut', 'outline']) {
    for (const { n, where } of saved) {
      await page.evaluate(
        ({ content, notes, insets, lens, size, n }) =>
          window.spine.command('open', {
            content,
            notes,
            settings: { lens, size },
            access: { ready: false, consent: false },
            insets,
            position: { n, ratio: 0.5 },
          }),
        { content, notes, insets, lens, size, n },
      );
      // At once, and once the folds, fonts and notes have settled.
      await page.waitForTimeout(150);
      const early = await page.evaluate(place, n);
      await page.waitForTimeout(1350);
      const late = await page.evaluate(place, n);
      const near = at => at.top !== null && Math.abs(at.top - at.want) <= 12;
      const ok = near(early) && near(late);
      results.push({ ok, text: `${ok ? '✓' : '✗'} size ${size} ${lens.padEnd(8)} ${where}: ${late.what} at y ${late.top} (wanted ${late.want}, at once ${early.top}), “${late.words}”` });
    }
  }
  await page.close();
  return results;
}

// Start over from the toast, or a chapter from the contents, in the first
// second: the app's buttons don't touch the page, so nothing ended the hold
// on the sentence, and the next change of size put the page back there.
async function early() {
  const page = await reader();
  const results = [];
  for (const [action, wanted] of [
    ['top', 'the top'],
    ['jump', 'the chapter chosen'],
  ]) {
    const landed = await page.evaluate(
      async ({ content, notes, insets, action }) => {
        const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
        const open = position =>
          window.spine.command('open', { content, notes, settings: { lens: 'outline', size: 21 }, access: { ready: false, consent: false }, insets, position });
        open(null);
        const { reader } = window.spine;
        const named = title => reader.article.sections.find(s => s.heading.replace(/\s+/g, ' ').trim() === title);
        const chapter = named('Who is the Trustee?');
        const n = Number(named('Insist on yourself; never imitate').body.querySelector('.s').dataset.s);
        open({ n, ratio: 0.8 });
        await pause(150);
        if (action === 'top') window.spine.command('top');
        else window.spine.command('jump', { index: chapter.index });
        await pause(150);
        // A late change of size, as a picture loading or a fold settling.
        const late = document.createElement('div');
        late.style.height = '300px';
        reader.article.root.append(late);
        await pause(400);
        const heading = named('Who is the Trustee?').headingEl;
        return { y: Math.round(scrollY), heading: Math.round(heading.getBoundingClientRect().top) };
      },
      { content, notes, insets, action },
    );
    const ok = action === 'top' ? landed.y === 0 : landed.heading >= insets.top - 2 && landed.heading <= insets.top + 140;
    results.push({
      ok,
      text: `${ok ? '✓' : '✗'} ${action === 'top' ? 'Start over' : 'A chapter from the contents'} in the first second stays at ${wanted}: page at y ${landed.y}, “Who is the Trustee?” at y ${landed.heading}`,
    });
  }
  await page.close();
  return results;
}

// The round trip: a chapter from the contents, then leaving, as the app's
// Back button does, and Continue reading. The chapter comes back where the
// jump put it: after it, the reader saved no sentence, as a heading was at the
// top, and came back by the share of the page.
async function roundTrip(size) {
  const page = await reader();
  const results = [];
  for (const lens of ['read', 'skim', 'supercut', 'outline']) {
    for (const title of ['Whoso would be a man', 'We must go alone', 'Insist on yourself; never imitate']) {
      const saved = await page.evaluate(
        async ({ content, notes, insets, lens, size, title }) => {
          const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
          window.spine.command('open', { content, notes, settings: { lens, size }, access: { ready: false, consent: false }, insets });
          await pause(300);
          const { reader } = window.spine;
          const section = reader.article.sections.find(s => s.heading.replace(/\s+/g, ' ').trim() === title);
          window.spine.command('jump', { index: section.index });
          await pause(600);
          window.__posts.length = 0;
          reader.savePositionNow();
          const position = window.__posts.find(post => post.type === 'position');
          return position && { n: position.n, ratio: position.ratio };
        },
        { content, notes, insets, lens, size, title },
      );
      const before = await page.evaluate(chapterTop, title);
      await page.evaluate(
        ({ content, notes, insets, lens, size, saved }) =>
          window.spine.command('open', { content, notes, settings: { lens, size }, access: { ready: false, consent: false }, insets, position: saved }),
        { content, notes, insets, lens, size, saved },
      );
      await page.waitForTimeout(1500);
      const after = await page.evaluate(chapterTop, title);
      const ok =
        Boolean(saved?.n) &&
        after.top !== null &&
        before.top !== null &&
        after.top >= insets.top - 2 &&
        after.top <= insets.top + 60 &&
        Math.abs(after.top - before.top) <= 30;
      results.push({
        ok,
        text: `${ok ? '✓' : '✗'} size ${size} ${lens.padEnd(8)} “${title}” from the contents, then Continue reading: ${after.what} at y ${after.top}, after the jump ${before.top} (saved sentence ${saved?.n ?? 'none'})`,
      });
    }
  }
  await page.close();
  return results;
}

const all = (await Promise.all([...[19, 21, 40].map(size), early(), ...[19, 21, 40].map(roundTrip)])).flat();
await browser.close();
for (const { text } of all) console.log(text);
const failures = all.filter(result => !result.ok);
if (failures.length) {
  console.log(`\n${failures.length} of ${all.length} checks failed: an opening misses where she left off by more than 12 points, or a move in the first second didn't stay`);
  process.exit(1);
}
console.log(`\nAll ${all.length} checks passed: every opening put her back where she left off`);
