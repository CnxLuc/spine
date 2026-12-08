// Checks that choosing a chapter in the contents lands on its first words in
// every lens, in WebKit at iPhone size, with the sample essay and its saved
// notes. The sample's chapters are ones ChatGPT suggested, whose headings show
// only in Outline.
//
//   node ios/web/build.mjs --dev && node ios/web/test/contents-jump.mjs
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

const browser = await webkit.launch();
// With reduced motion, the reader jumps at once instead of scrolling smoothly.
const page = await browser.newPage({ viewport: { width: 402, height: 874 }, reducedMotion: 'reduce' });
await page.addInitScript(() => {
  window.__posts = [];
  window.webkit = { messageHandlers: { spine: { postMessage: m => window.__posts.push(m) }, spineReply: { postMessage: async () => null } } };
});
await page.route('**/*', route => (route.request().url().startsWith('file:') ? route.continue() : route.abort()));
await page.goto(pathToFileURL(join(web, 'reader.html')).href);
await page.waitForFunction(() => window.__posts.some(post => post.type === 'ready'), null, { timeout: 10000 });
await page.evaluate(
  ({ content, notes, insets }) =>
    window.spine.command('open', { content, notes, settings: { lens: 'skim' }, access: { ready: false, consent: false }, insets }),
  { content, notes, insets },
);
await page.waitForTimeout(500);

const failures = [];
for (const lens of ['read', 'skim', 'supercut', 'outline']) {
  await page.evaluate(lens => window.spine.command('lens', { lens }), lens);
  for (const chapter of notes.notes.chapters) {
    // Partway into the piece first, as a reader would be.
    await page.evaluate(() => window.scrollTo(0, (document.scrollingElement.scrollHeight - innerHeight) * 0.3));
    await page.waitForTimeout(50);
    const landed = await page.evaluate(
      ({ chapter, insets }) => {
        const { reader } = window.spine;
        const entry = reader.contents().find(item => item.heading === chapter.title);
        if (!entry) return { missing: true };
        reader.jump(entry.index);
        const section = reader.article.sections.find(s => s.index === entry.index);
        const first = [...section.body.querySelectorAll('.s, .pill')].find(element => element.getClientRects().length);
        const heading = section.headingEl.getClientRects().length ? section.headingEl.getBoundingClientRect().top : null;
        return { first: first?.getBoundingClientRect().top, heading, words: first?.textContent.slice(0, 30) };
      },
      { chapter, insets },
    );
    // The chapter's first words (or, in Outline, its heading) sit just under
    // the app's top buttons.
    const y = landed.heading ?? landed.first;
    const ok = !landed.missing && y >= insets.top - 2 && y <= insets.top + 140;
    if (!ok) failures.push(`${lens}, “${chapter.title}”: ${JSON.stringify(landed)}`);
    console.log(`${ok ? '✓' : '✗'} ${lens.padEnd(8)} ${chapter.title.padEnd(34)} lands at y ${Math.round(y)}: “${landed.words}”`);
  }
}
await browser.close();
if (failures.length) {
  console.log(`\n${failures.length} jumps missed their chapter`);
  process.exit(1);
}
