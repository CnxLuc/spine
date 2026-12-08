// Checks that changing lens keeps the reader's place, in every direction
// between Read, Skim, Supercut and Outline, from inside each chapter of the
// sample essay, in WebKit at iPhone size. The sentence at the top of the
// screen stays at the same height when the new lens shows it. When it
// doesn't, as when Outline folds it away or another lens hides Outline's
// headings and notes, the same chapter comes to the top. Measured once the
// page has settled after the change.
//
//   node ios/web/build.mjs --dev && node ios/web/test/lens-place.mjs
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
const LENSES = ['read', 'skim', 'supercut', 'outline'];
// How far into each chapter the reader is, as a share of its height.
const DEPTHS = [0.2, 0.5, 0.8, 0.35, 0.65, 0.1, 0.45, 0.9];
// The default reading size, and two sizes larger, as the iPhone journeys read.
const SIZES = [19, 23];

const browser = await webkit.launch();
const page = await browser.newPage({ viewport: { width: 402, height: 874 }, reducedMotion: 'reduce' });
await page.addInitScript(() => {
  window.__posts = [];
  window.webkit = { messageHandlers: { spine: { postMessage: m => window.__posts.push(m) }, spineReply: { postMessage: async () => null } } };
});
await page.route('**/*', route => (route.request().url().startsWith('file:') ? route.continue() : route.abort()));
await page.goto(pathToFileURL(join(web, 'reader.html')).href);
await page.waitForFunction(() => window.__posts.some(post => post.type === 'ready'), null, { timeout: 10000 });

// One change of lens, from somewhere inside a chapter. Returns what was at
// the top of the screen before and after, as the page shows it.
const change = (from, to, chapter, depth) =>
  page.evaluate(
    async ({ from, to, chapter, depth, insets }) => {
      const { reader } = window.spine;
      const frames = n => new Promise(done => (function next(k) { k ? requestAnimationFrame(() => next(k - 1)) : done(); })(n));
      const wait = ms => new Promise(done => setTimeout(done, ms));
      const line = insets.top + 24;
      // Seen: laid out, and in Outline not folded away under a section's
      // note. A folded section is laid out whole, but only the lines above
      // its note show.
      const seen = el => {
        if (!el.getClientRects().length) return false;
        const fold = document.body.dataset.lens === 'outline' && el.closest('.sec.foldable:not(.open) > .sec-fold');
        if (!fold || el.closest('.callout')) return true;
        return el.getBoundingClientRect().top < fold.querySelector('.callout').getBoundingClientRect().top;
      };
      const sectionOf = el => Number(el.closest('.sec')?.dataset.sec);
      const firstHidden = pill => document.querySelector(`.s[data-run="${pill.dataset.run}"]`)?.dataset.s;
      // Where an element stops showing: a section's opening lines stop at its note.
      const bottom = el => {
        const fold = document.body.dataset.lens === 'outline' && !el.closest('.callout') && el.closest('.sec.foldable:not(.open) > .sec-fold');
        const box = el.getBoundingClientRect().bottom;
        return fold ? Math.min(box, fold.querySelector('.callout').getBoundingClientRect().top) : box;
      };
      // The first thing in reading order that reaches below the top line:
      // a sentence, a pill, a heading or a section's note.
      const top = () => {
        const candidates = [...reader.article.root.querySelectorAll('.doc-body .s, .doc-body .pill, .doc-body h2, .doc-body .callout')].filter(seen);
        const el = candidates.find(candidate => bottom(candidate) > line);
        if (!el) return null;
        const kind = el.classList.contains('s') ? 'sentence' : el.classList.contains('pill') ? 'pill' : el.classList.contains('callout') ? 'note' : 'heading';
        const n = kind === 'sentence' ? el.dataset.s : kind === 'pill' ? firstHidden(el) : null;
        return { kind, n: n ? Number(n) : null, section: sectionOf(el), y: Math.round(el.getBoundingClientRect().top), text: el.textContent.trim().slice(0, 40) };
      };
      const max = () => document.scrollingElement.scrollHeight - innerHeight;

      window.spine.command('lens', { lens: from });
      await frames(2);
      await wait(200);
      const section = reader.article.sections[chapter];
      const box = section.el.getBoundingClientRect();
      window.scrollTo(0, Math.max(0, box.top + scrollY + box.height * depth - line));
      await frames(2);
      await wait(50);
      const before = top();

      window.spine.command('lens', { lens: to });
      await frames(3);
      await wait(150);
      const after = top();
      let same = null;
      if (before?.n) {
        const span = [...document.querySelectorAll(`.s[data-s="${before.n}"]`)].find(seen);
        if (span) same = Math.round(span.getBoundingClientRect().top);
      }
      // The page can't always scroll far enough: near the end of a short lens.
      const clamped = scrollY >= max() - 1 || scrollY <= 0;
      const chapterEl = reader.article.sections.find(s => Number(s.el.dataset.sec) === before?.section)?.el;
      const chapterBox = chapterEl?.getBoundingClientRect();
      const onScreen = Boolean(chapterBox && chapterBox.top < innerHeight - insets.bottom && chapterBox.bottom > insets.top);
      return { before, after, same, clamped, onScreen, heading: section.heading };
    },
    { from, to, chapter, depth, insets },
  );

const failures = [];
let count = 0;
const open = async size => {
  await page.evaluate(
    ({ content, notes, insets, size }) =>
      window.spine.command('open', { content, notes, settings: { lens: 'read', size }, access: { ready: false, consent: false }, insets }),
    { content, notes, insets, size },
  );
  await page.waitForTimeout(300);
};
for (const size of SIZES) {
  await open(size);
  const chapters = await page.evaluate(() => window.spine.reader.article.sections.filter(s => !s.back).length);
  for (let chapter = 0; chapter < chapters; chapter++) {
    for (const from of LENSES) {
      for (const to of LENSES) {
        if (from === to) continue;
        // The first time a piece shows its outline, the notes find their
        // places a frame after the change: open it afresh to see that.
        if (to === 'outline') await open(size);
        const depth = DEPTHS[chapter % DEPTHS.length];
        const { before, after, same, clamped, onScreen, heading } = await change(from, to, chapter, depth);
        count++;
        const problems = [];
        if (!before) problems.push('nothing at the top before');
        else {
          // The same sentence, at the same height, when the new lens shows it.
          // A pill's box starts a few pixels above the words it holds.
          if (same !== null && !clamped && Math.abs(same - before.y) > 6) problems.push(`sentence ${before.n} moved from y ${before.y} to ${same}`);
          // Otherwise, or as well, the same chapter at the top.
          const kept = after?.section === before.section || (clamped && onScreen);
          if (!kept) problems.push(`the top is now in section ${after?.section} (“${after?.text}”)`);
        }
        const line = `${size}px ${from} → ${to} in “${heading}” at ${Math.round(depth * 100)}%: ${before?.kind} ${before?.n ?? ''} at y ${before?.y} → ${after?.kind} ${after?.n ?? ''} at y ${after?.y}${same !== null ? `, the sentence at y ${same}` : ''}`;
        if (problems.length) {
          failures.push(`${line}: ${problems.join('; ')}`);
          console.log(`✗ ${line}: ${problems.join('; ')}`);
        } else console.log(`✓ ${line}`);
      }
    }
  }
}
await browser.close();
console.log(`\n${count - failures.length} of ${count} changes of lens kept the reader's place`);
if (failures.length) process.exit(1);
