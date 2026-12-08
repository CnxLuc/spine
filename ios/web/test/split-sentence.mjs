// Checks that changing lens keeps the words at the top of the screen where
// they were when the sentence there is split by a link, emphasis or a
// footnote mark, which make one sentence several fragments on the page. From
// each line of such sentences, between Read, Skim and Supercut, the first
// letter of the line at the top stays within 8 points. Also Dario Amodei's
// essay (dario.mjs) at the default size, where testers saw the text jump:
// Read to Skim 20% into its fourth chapter, and Supercut to Read and to Skim
// 70% into its fifth. In WebKit at iPhone size (top.mjs).
//
//   node ios/web/build.mjs --dev && node ios/web/test/split-sentence.mjs
import { webkit } from 'playwright';
import { dario } from './dario.mjs';
import { changeLens, insets, readerPage } from './top.mjs';

const filler = n =>
  Array.from({ length: n }, (_, i) => `The keepers wrote down the weather at dawn and again at dusk, day ${i + 1} of the season. Nobody read the entries but the inspector.`).join(' ');
const html = `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>The keeper's lamp</title>
<meta property="og:site_name" content="Harbour Notes"></head><body><main><article>
<h1>The keeper's lamp</h1>
<p>${filler(4)}</p>
<h2>The oil</h2>
<p>${filler(2)} The keeper wrote that the lamp burned <a href="https://harbour.example/oil">colza oil until the winter of 1904</a>, then paraffin from a merchant in the town, and that the change doubled the distance the beam carried on a clear night, though the board sent a man to measure it twice before they believed a word of it.</p>
<p>${filler(2)} She kept the figures in a ledger of her own, <em>apart from the log the board inspected every spring</em>, and in it she set down each night how far out the light could still be seen from the deck of her brother's boat, in fair weather and in foul, for eleven years.</p>
<p>${filler(2)} The board's engineer came out along the wall with his instruments in the worst week of the year<sup><a href="#fn1" id="r1">1</a></sup> and spent three nights in the lamp room measuring what she had already measured, then wrote in his report that her figures were good.</p>
<p>${filler(8)}</p>
<h2>Notes</h2>
<ol><li id="fn1">The week of the great gale of 1911, in the board's own minutes.</li></ol>
</article></main></body></html>`;

const browser = await webkit.launch();
const page = await readerPage(browser);
const command = (name, args) => page.evaluate(({ name, args }) => window.spine.command(name, args), { name, args });
const content = await command('extract', { html, url: 'https://harbour.example/keepers-lamp' });
await command('open', { content, settings: { lens: 'read', autoRead: false }, access: {}, insets });
// The three split sentences are key, and the rest of their paragraphs fold.
const split = await page.evaluate(() => {
  const { article } = window.spine.reader;
  return article.sentences.filter(sentence => sentence.frags.length > 1).map(sentence => ({ id: sentence.id, n: sentence.n, text: sentence.text.slice(0, 40), frags: sentence.frags.length }));
});
const fingerprint = await page.evaluate(() => window.spine.reader.article.fingerprint);
const notes = { v: 1, fingerprint, notes: { keySentences: split.map(sentence => sentence.id), collapseFolds: [], sections: {} }, asked: [], bridges: {} };

const failures = [];
let count = 0;
const judge = (name, { before, same, clamped }) => {
  count++;
  let problem = null;
  if (!before) problem = 'nothing to read at the top before the change';
  else if (same === null) problem = `the words at the top, “${before.text}”, don’t show after the change`;
  else if (!clamped && Math.abs(same - before.y) > 8) problem = `the words at the top, “${before.text}”, moved from y ${before.y} to ${same}`;
  const line = `${name}: “${before?.text ?? ''}” at y ${before?.y} → ${same}`;
  if (problem) failures.push(`${name}: ${problem}`);
  console.log(`${problem ? '✗' : '✓'} ${line}${problem ? `: ${problem}` : ''}`);
};

const CHANGES = [['read', 'skim'], ['skim', 'read'], ['read', 'supercut'], ['supercut', 'read'], ['skim', 'supercut'], ['supercut', 'skim']];
for (const sentence of split) {
  for (const [from, to] of CHANGES) {
    await command('open', { content, notes, settings: { lens: from, autoRead: false }, access: {}, insets });
    await page.waitForTimeout(300);
    // Each line of the sentence after its first, at the top of the screen.
    const lines = await page.evaluate(n => {
      const tops = [...document.querySelectorAll(`.s[data-s="${n}"]`)].flatMap(frag => [...frag.getClientRects()].map(rect => Math.round(rect.top + scrollY)));
      return [...new Set(tops)].sort((a, b) => a - b).slice(1);
    }, sentence.n);
    for (const top of lines) {
      await page.evaluate(({ top, insets }) => window.scrollTo(0, top - insets.top - 24 - 2), { top, insets });
      await page.waitForTimeout(250);
      const result = await changeLens(page, to);
      judge(`s${sentence.n} (${sentence.frags} fragments, “${sentence.text}…”), ${from} → ${to}, line at ${top}`, result);
      await command('lens', { lens: from });
      await page.waitForTimeout(250);
    }
  }
}

// Dario's essay, from where testers saw the text jump.
const long = await dario(page);
for (const [section, depth, from, to] of [[4, 0.2, 'read', 'skim'], [5, 0.7, 'supercut', 'read'], [5, 0.7, 'supercut', 'skim']]) {
  await command('open', { ...long, settings: { lens: 'read', size: 19, autoRead: false }, access: {}, insets });
  await page.waitForTimeout(400);
  await command('lens', { lens: from });
  await page.waitForTimeout(1100);
  await page.evaluate(
    ({ section, depth, insets }) => {
      const box = window.spine.reader.article.sections.find(s => s.index === section).el.getBoundingClientRect();
      window.scrollTo(0, Math.max(0, box.top + scrollY + box.height * depth - insets.top - 24));
    },
    { section, depth, insets },
  );
  await page.waitForTimeout(400);
  judge(`Dario’s essay, ${from} → ${to} ${depth * 100}% into section ${section}`, await changeLens(page, to));
}

await browser.close();
console.log(`\n${count - failures.length} of ${count} changes of lens kept the words at the top in place`);
if (failures.length) process.exit(1);
