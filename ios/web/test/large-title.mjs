// Checks the title of a piece, and the line under it, fit the phone's column
// at every reading size, up to the largest iOS text size: no word broken
// across lines (a break after a hyphen is fine), nothing wider than the
// column, and the line under the title no larger than the title. In WebKit
// at iPhone size, with the sample essay and titles from real pieces;
// screenshots of the sample go to test/out/ios.
//
//   node ios/web/build.mjs --dev && node ios/web/test/large-title.mjs
import { webkit } from 'playwright';
import { mkdir, readFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const web = resolve(here, '../../Spine/Web');
const out = resolve(here, '../../../test/out/ios');
await mkdir(out, { recursive: true });
const sample = JSON.parse(await readFile(resolve(here, '../../Spine/Sample/self-reliance-article.json'), 'utf8'));
const titles = [
  sample.meta.title,
  'Comment les futurs data centers en France risquent d’accaparer l’eau et l’électricité',
  'Here’s what we know about China’s recent test of a space weapon',
  'AWS re:Invent, Structural Security, Ergo',
  'Devcon 8 India Recap: Four Days in Mumbai, and What’s Next',
  'A cat-belling problem for FDT',
];
// 19 is the default; 30 the old largest; 53 and 59 iOS's largest text sizes.
const sizes = [19, 30, 40, 53, 59];

const browser = await webkit.launch();
const page = await browser.newPage({ viewport: { width: 402, height: 874 }, deviceScaleFactor: 2 });
await page.addInitScript(() => {
  window.__posts = [];
  window.webkit = { messageHandlers: { spine: { postMessage: m => window.__posts.push(m) }, spineReply: { postMessage: async () => null } } };
});
await page.route('**/*', route => (route.request().url().startsWith('file:') ? route.continue() : route.abort()));
await page.goto(pathToFileURL(join(web, 'reader.html')).href);
await page.waitForFunction(() => window.__posts.some(post => post.type === 'ready'), null, { timeout: 10000 });

const failures = [];
for (const [t, title] of titles.entries()) {
  for (const size of sizes) {
    const content = { ...sample, meta: { ...sample.meta, title } };
    const found = await page.evaluate(
      async ({ content, size }) => {
        window.spine.command('open', { content, settings: { size, autoRead: false }, access: {}, insets: { top: 110, bottom: 104 } });
        await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)));
        const column = document.querySelector('.doc-body').getBoundingClientRect();
        // Words split across lines, and how far past the column it reaches.
        const fit = element => {
          const text = element.firstChild;
          const broken = [];
          for (const match of text.data.matchAll(/[^\s‐-]+[‐-]?/g)) {
            const range = document.createRange();
            range.setStart(text, match.index);
            range.setEnd(text, match.index + match[0].length);
            const lines = new Set([...range.getClientRects()].map(rect => Math.round(rect.top)));
            if (lines.size > 1) broken.push(match[0]);
          }
          const box = element.getBoundingClientRect();
          return {
            font: parseFloat(getComputedStyle(element).fontSize),
            wider: Math.round(Math.max(box.right, element.scrollWidth + box.left) - column.right),
            broken,
          };
        };
        return { title: fit(document.querySelector('.doc-title')), dek: fit(document.querySelector('.doc-dek')) };
      },
      { content, size },
    );
    const problems = [];
    for (const part of ['title', 'dek']) {
      if (found[part].broken.length) problems.push(`${part} broken at ${found[part].broken.join(', ')}`);
      if (found[part].wider > 1) problems.push(`${part} ${found[part].wider}px wider than the column`);
    }
    // The line under the title reads as less than the title.
    if (found.dek.font > found.title.font) problems.push(`the line under the title is larger than the title`);
    if (problems.length) failures.push(`size ${size}, “${title}”: ${problems.join('; ')}`);
    console.log(
      `${problems.length ? '✗' : '✓'} size ${String(size).padStart(2)} title ${Math.round(found.title.font)}px, under it ${Math.round(found.dek.font)}px  “${title.slice(0, 36)}”${problems.length ? `: ${problems.join('; ')}` : ''}`,
    );
    if (t === 0) await page.screenshot({ path: join(out, `large-title-${size}.png`) });
  }
}
await browser.close();
if (failures.length) {
  console.log(`\n${failures.length} titles don't fit`);
  process.exit(1);
}
