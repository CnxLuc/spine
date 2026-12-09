// Checks that a change of lens holds on to the words the person sees on the
// line at the top of the screen, from the places where a probe of 4,608
// changes found it held on to something else. A pill reaches over the lines
// around it with its tap area: it counts only where its words are. In the
// outline, a folded section's note covers the lines under it and has room
// around its words: a line counts only when most of it shows above the note,
// and the note only where its words are.
//
// Each change starts from a rest in the lens it changes from. The very words
// at the top stay within 8 points; when the new lens hides them, the
// section's heading or note in the outline, or its first words elsewhere,
// come to where they were. In WebKit at iPhone size (top.mjs), with the
// sample essay and Dario Amodei's essay (dario.mjs).
//
//   node ios/web/build.mjs --dev && node ios/web/test/top-line.mjs
import { webkit } from 'playwright';
import { readFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { dario } from './dario.mjs';
import { changeLens, insets, readerPage } from './top.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const sample = resolve(here, '../../Spine/Sample');

// The piece, reading size, section, how far into it, the lens the change
// starts from, and the lenses it changes to.
const PLACES = [
  // A pill whose words sit under the top bar while its tap area reaches the
  // line at the top.
  ['dario', 19, 3, 0.5, 'supercut', ['read', 'skim', 'outline']],
  ['dario', 30, 5, 0.15, 'supercut', ['read', 'skim']],
  ['dario', 53, 5, 0.15, 'supercut', ['read', 'skim']],
  ['sample', 30, 4, 0.15, 'supercut', ['read', 'skim']],
  ['sample', 59, 4, 0.15, 'supercut', ['read', 'skim']],
  // A line the outline's note covers all but a point of, at the top.
  ['dario', 59, 4, 0.5, 'outline', ['read', 'skim', 'supercut']],
  // The room under a note's words, at the top, with the next section's
  // heading below it.
  ['dario', 19, 0, 0.85, 'outline', ['read', 'skim', 'supercut']],
  // A note's last line, which starts with its "Read the section" pill, at the
  // top: the note, not the next section's heading below it.
  ['dario', 19, 1, 0.85, 'outline', ['read', 'skim', 'supercut']],
  ['sample', 30, 4, 0.85, 'outline', ['read', 'skim', 'supercut']],
];

const browser = await webkit.launch();
const page = await readerPage(browser);
const pieces = {
  sample: {
    content: JSON.parse(await readFile(join(sample, 'self-reliance-article.json'), 'utf8')),
    notes: JSON.parse(await readFile(join(sample, 'self-reliance-notes.json'), 'utf8')),
  },
  dario: await dario(page),
};

const results = [];
for (const [piece, size, sec, depth, from, tos] of PLACES) {
  for (const to of tos) {
    // Opened afresh, in the lens the change starts from, and scrolled to the place.
    await page.evaluate(
      async ({ content, notes, insets, size, from, sec, depth }) => {
        const wait = ms => new Promise(done => setTimeout(done, ms));
        window.spine.command('open', { content, notes, settings: { lens: 'read', size, autoRead: false }, access: {}, insets });
        await wait(400);
        if (from !== 'read') window.spine.command('lens', { lens: from });
        await wait(1100);
        const section = window.spine.reader.article.sections.find(s => s.index === sec);
        const box = section.el.getBoundingClientRect();
        window.scrollTo(0, Math.max(0, box.top + scrollY + box.height * depth - insets.top - 24));
        await wait(300);
      },
      { ...pieces[piece], insets, size, from, sec, depth },
    );
    const { before, same, clamped } = await changeLens(page, to);
    // What stands for words the new lens hides: the section's heading or
    // note in the outline, its first words elsewhere, a pill by its words.
    const standIn = await page.evaluate(
      ({ sec, to }) => {
        const section = window.spine.reader.article.sections.find(s => s.index === sec);
        const candidates = to === 'outline' ? [section.headingEl, section.callout] : [...section.body.querySelectorAll('.s, .pill')];
        const element = candidates.find(candidate => candidate?.getClientRects().length);
        if (!element) return null;
        const pad = element.matches('.pill') ? parseFloat(getComputedStyle(element).paddingTop) : 0;
        return Math.round(element.getClientRects()[0].top + pad);
      },
      { sec, to },
    );
    const want = same !== null ? before?.y : Math.max(before?.y ?? 0, insets.top + 16);
    const got = same ?? standIn;
    const text = `${piece} ${size}px ${from} → ${to}, section ${sec} at ${Math.round(depth * 100)}%: ${before?.kind ?? '-'} at y ${before?.y} “${before?.text ?? ''}”`;
    if (!before) results.push(`✗ ${text}: nothing at the top before the change`);
    else if (got === null) results.push(`✗ ${text}: nothing stands for it after the change`);
    else if (!clamped && Math.abs(got - want) > 8) results.push(`✗ ${text}: ${same !== null ? 'the same words' : 'what stands for them'} at y ${got}, not ${want}`);
    else results.push(`✓ ${text}: ${same !== null ? 'the same words' : 'what stands for them'} at y ${got}`);
  }
}
await browser.close();
console.log(results.join('\n'));
const failed = results.filter(line => line.startsWith('✗')).length;
console.log(`\n${results.length - failed} of ${results.length} changes of lens held on to the words at the top`);
if (failed) process.exit(1);
