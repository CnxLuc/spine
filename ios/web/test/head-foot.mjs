// Checks that the small lines above and below a piece, its kicker, byline and
// foot, grow with the reading size as its text does, keep their sizes at the
// default size, 19, and still fit the column, long site names and authors
// too. When the byline wraps, no line starts with a "·". The Up next card
// after the foot keeps its size, and so does the gap above it. In WebKit at
// iPhone size, with the sample essay, up to iOS's largest text sizes.
//
//   node ios/web/build.mjs --dev && node ios/web/test/head-foot.mjs
import { webkit } from 'playwright';
import { readFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const web = resolve(here, '../../Spine/Web');
const sample = JSON.parse(await readFile(resolve(here, '../../Spine/Sample/self-reliance-article.json'), 'utf8'));
// The site's icon beside the kicker, here as a one-pixel image the page has.
const icon = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';
const pieces = [
  { ...sample, meta: { ...sample.meta, favicon: icon } },
  // A site known only by its address, and a long author's name.
  { ...sample, meta: { ...sample.meta, favicon: icon, siteName: 'adityatelange.github.io', byline: 'Bartholomew Featherstonehaugh-Cholmondeley' } },
];
const sizes = [19, 23, 30, 40, 53, 59];
// Each line's size, in points, at the default reading size.
const DEFAULT = { kicker: 11.5, icon: 16, byline: 13.5, end: 20, foot: 13 };
// The gap above the Up next card, in points, at every reading size.
const UP_NEXT_GAP = 31.2;

const browser = await webkit.launch();
const page = await browser.newPage({ viewport: { width: 402, height: 874 } });
await page.addInitScript(() => {
  window.__posts = [];
  window.webkit = { messageHandlers: { spine: { postMessage: m => window.__posts.push(m) }, spineReply: { postMessage: async () => null } } };
});
await page.route('**/*', route => (route.request().url().startsWith('file:') ? route.continue() : route.abort()));
await page.goto(pathToFileURL(join(web, 'reader.html')).href);
await page.waitForFunction(() => window.__posts.some(post => post.type === 'ready'), null, { timeout: 10000 });

const failures = [];
for (const [p, content] of pieces.entries()) {
  for (const size of sizes) {
    const found = await page.evaluate(
      async ({ content, size }) => {
        window.spine.command('open', { content, settings: { size, lens: 'read', autoRead: false }, access: {}, insets: { top: 110, bottom: 104 } });
        window.spine.command('upNext', { title: 'Machines of Loving Grace', source: 'darioamodei.com', minutes: 52 });
        await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)));
        const column = document.querySelector('.doc-body').getBoundingClientRect();
        const font = selector => parseFloat(getComputedStyle(document.querySelector(selector)).fontSize);
        // How far a line, or anything in it, reaches past the column.
        const past = selector => {
          const line = document.querySelector(selector);
          return Math.round(Math.max(...[line, ...line.querySelectorAll('*')].map(element => element.getBoundingClientRect().right)) - column.right);
        };
        return {
          sizes: {
            kicker: font('.kicker'),
            icon: document.querySelector('.kicker .favicon')?.getBoundingClientRect().width ?? null,
            byline: font('.doc-byline'),
            end: font('.doc-foot .end-mark'),
            foot: font('.doc-foot .source'),
          },
          past: Object.fromEntries(['.kicker', '.doc-byline', '.doc-foot .source', '.doc-foot .credit'].map(selector => [selector, past(selector)])),
          upNextGap: (card => card.getBoundingClientRect().top - card.previousElementSibling.getBoundingClientRect().bottom)(document.querySelector('.up-next')),
          // Each byline part a "·" follows, if that "·" starts a line: as an
          // element of its own, below the line the part ends on, or shown
          // after the part's words, on a line of its own that makes the part
          // a line taller.
          dotFirst: [...document.querySelectorAll('.doc-byline > :not(.sep)')]
            .filter(part => part.nextElementSibling?.matches('.sep'))
            .filter(part => {
              const range = document.createRange();
              range.selectNodeContents(part);
              const words = [...range.getClientRects()];
              const sep = part.nextElementSibling;
              if (sep.getClientRects().length) return sep.getBoundingClientRect().top >= words.at(-1).bottom - 1;
              const lines = new Set(words.map(rect => Math.round(rect.top))).size;
              return Math.round(part.getBoundingClientRect().height / parseFloat(getComputedStyle(part).lineHeight)) > lines;
            })
            .map(part => part.textContent),
        };
      },
      { content, size },
    );
    const problems = [];
    if (p === 0) {
      for (const [part, base] of Object.entries(DEFAULT)) {
        const got = found.sizes[part];
        const want = (base * size) / 19;
        if (got === null || Math.abs(got - want) > 0.5) problems.push(`${part} ${got?.toFixed(1)}px, not ${want.toFixed(1)}`);
      }
    }
    for (const [selector, px] of Object.entries(found.past)) if (px > 1) problems.push(`${selector} runs ${px}px past the column`);
    if (Math.abs(found.upNextGap - UP_NEXT_GAP) > 0.5) problems.push(`the gap above Up next is ${found.upNextGap.toFixed(1)}px, not ${UP_NEXT_GAP}`);
    for (const part of found.dotFirst) problems.push(`the “·” after “${part}” starts a line`);
    const line = `size ${String(size).padStart(2)}, ${content.meta.siteName}: ${Object.entries(found.sizes)
      .map(([part, px]) => `${part} ${px === null ? '-' : px.toFixed(1)}`)
      .join(', ')}, gap above Up next ${found.upNextGap.toFixed(1)}`;
    if (problems.length) failures.push(`${line}: ${problems.join('; ')}`);
    console.log(`${problems.length ? '✗' : '✓'} ${line}${problems.length ? `: ${problems.join('; ')}` : ''}`);
  }
}
await browser.close();
if (failures.length) {
  console.log(`\n${failures.length} sizes get the lines above or below the piece wrong`);
  process.exit(1);
}
