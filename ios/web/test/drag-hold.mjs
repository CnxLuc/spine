// Checks that the person's own drag, made while the reader still holds the
// page in place after a change of lens, stays where she took it when the page
// grows late. For a second after a change, the reader puts the words at the
// top back each time the page changes size, and for a moment after the change,
// or after the page changes size, it counts scrolling as its own. Her touch or
// her wheel ends that hold at once. Without either, the hold still keeps the
// words at the top in place. In WebKit at iPhone size (top.mjs), with the
// sample essay.
//
//   node ios/web/build.mjs --dev && node ios/web/test/drag-hold.mjs
import { webkit } from 'playwright';
import { readFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { insets, readerPage } from './top.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const sample = resolve(here, '../../Spine/Sample');
const content = JSON.parse(await readFile(join(sample, 'self-reliance-article.json'), 'utf8'));
const notes = JSON.parse(await readFile(join(sample, 'self-reliance-notes.json'), 'utf8'));
// How far she drags, in points, and how soon after the change.
const DRAG = 300;
const AFTER = 120;

// The change of lens, what she does after it, and where the page grows: below
// the screen, where only the reader's hold could move the page, or above the
// words at the top, where the hold keeps them in place.
const CASES = [
  ['read', 'skim', 'touch', 'below'],
  ['read', 'outline', 'touch', 'below'],
  ['read', 'skim', 'wheel', 'below'],
  ['read', 'outline', 'wheel', 'below'],
  ['read', 'skim', null, 'above'],
];

const browser = await webkit.launch();
const page = await readerPage(browser);
await page.mouse.move(200, 500);
const results = [];
for (const [from, to, input, grows] of CASES) {
  // Opened afresh, 40% of the way down, at rest.
  await page.evaluate(
    async ({ content, notes, insets, from }) => {
      const wait = ms => new Promise(done => setTimeout(done, ms));
      window.spine.command('open', { content, notes, settings: { lens: from, size: 19, autoRead: false }, access: {}, insets });
      await wait(400);
      window.scrollTo(0, Math.round(0.4 * (document.scrollingElement.scrollHeight - innerHeight)));
      await wait(1300);
    },
    { content, notes, insets, from },
  );
  const changed = await page.evaluate(
    async ({ to, after }) => {
      window.spine.command('lens', { lens: to });
      await new Promise(done => setTimeout(done, after));
      return scrollY;
    },
    { to, after: AFTER },
  );
  // Her finger lands and drags the page up, or her wheel turns.
  if (input === 'touch') {
    await page.evaluate(drag => {
      document.elementFromPoint(200, 500).dispatchEvent(new Event('touchstart', { bubbles: true }));
      window.scrollBy(0, drag);
    }, DRAG);
  } else if (input === 'wheel') await page.mouse.wheel(0, DRAG);
  const found = await page.evaluate(
    async ({ grows, insets }) => {
      const wait = ms => new Promise(done => setTimeout(done, ms));
      await wait(200);
      const dragged = scrollY;
      const word = window.__top();
      // Late, but within the second the reader holds the page: a picture loads.
      const root = window.spine.reader.article.root;
      if (grows === 'below') root.querySelector('.doc-foot').style.paddingBottom = '600px';
      else root.querySelector('.doc-body p').style.marginTop = '200px';
      await wait(1100);
      return { dragged, after: scrollY, word: word && { y: word.y, text: word.text }, now: word && window.__where(word.mark) };
    },
    { grows, insets },
  );
  const name = `${from} → ${to}, ${input ? `her ${input} ${AFTER} ms after the change` : 'nothing from her'}, the page growing ${grows} the screen`;
  if (input) {
    const moved = found.dragged - changed;
    const back = found.dragged - found.after;
    if (moved < DRAG / 2) results.push(`✗ ${name}: her ${input} moved the page ${moved} points, not ${DRAG}`);
    else if (Math.abs(back) > 8) results.push(`✗ ${name}: the page went back ${back} of the ${moved} points she moved it, ${found.dragged} → ${found.after}`);
    else results.push(`✓ ${name}: the ${moved} points she moved the page held, at ${found.after}`);
  } else if (!found.word || found.now === null || Math.abs(found.now - found.word.y) > 8) {
    results.push(`✗ ${name}: “${found.word?.text}” went from y ${found.word?.y} to ${found.now}`);
  } else results.push(`✓ ${name}: “${found.word.text}” stayed at y ${found.now}`);
}
await browser.close();
console.log(results.join('\n'));
const failed = results.filter(line => line.startsWith('✗')).length;
console.log(`\n${results.length - failed} of ${results.length} drags and holds came out right`);
if (failed) process.exit(1);
