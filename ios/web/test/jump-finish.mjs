// Checks that choosing a chapter in the contents is the person's own move.
// Jumping to a short last chapter lands on the end of the page: the top bar
// says "Finished" and the reader saves a position past the end, so the app
// marks the piece finished (ArticleRecord.read(to:)), with and without
// reduced motion. Only the page moving by itself, as after a change of lens,
// finishes nothing (lens-finish.mjs). In WebKit at iPhone size.
//
//   node ios/web/build.mjs --dev && node ios/web/test/jump-finish.mjs
import assert from 'node:assert/strict';
import { webkit } from 'playwright';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const web = resolve(here, '../../Spine/Web');
const insets = { top: 110, bottom: 104 };
const END = 0.985;

const paragraph = i =>
  `<p>Entry ${i}: the keepers kept a log of every ship that passed, every change in the weather and every visitor who came out along the wall. The logs survive in the county archive, bound in red cloth, and a reader can still follow a whole winter in them, storm by storm and ship by ship, as the keepers saw it.</p>`;
const html = `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>The keeper's log</title>
<meta property="og:site_name" content="Harbour Notes"></head><body><main><article>
<h1>The keeper's log</h1>
${[1, 2, 3].map(paragraph).join('\n')}
<h2>Part one</h2>
${[4, 5, 6, 7, 8, 9].map(paragraph).join('\n')}
<h2>Part two</h2>
${[10, 11, 12, 13, 14, 15].map(paragraph).join('\n')}
<h2>Coda</h2>
<p>The light still turns. Nobody keeps a log of it now.</p>
</article></main></body></html>`;

const browser = await webkit.launch();
const results = [];
const check = (name, fn) => {
  try {
    fn();
    results.push(`✓ ${name}`);
  } catch (error) {
    results.push(`✗ ${name}: ${error.message.split('\n')[0]}`);
  }
};

for (const motion of ['no-preference', 'reduce']) {
  const page = await browser.newPage({ viewport: { width: 402, height: 874 }, reducedMotion: motion });
  await page.addInitScript(() => {
    window.__posts = [];
    window.webkit = { messageHandlers: { spine: { postMessage: m => window.__posts.push(m) }, spineReply: { postMessage: async () => null } } };
  });
  await page.route('**/*', route => (route.request().url().startsWith('file:') ? route.continue() : route.abort()));
  await page.goto(pathToFileURL(join(web, 'reader.html')).href);
  await page.waitForFunction(() => window.__posts.some(post => post.type === 'ready'), null, { timeout: 10000 });
  const command = (name, args) => page.evaluate(({ name, args }) => window.spine.command(name, args), { name, args });
  const content = await command('extract', { html, url: 'https://harbour.example/keepers-log' });
  await command('open', { content, settings: { lens: 'read', autoRead: false }, access: {}, insets });
  await page.waitForTimeout(700);

  // From the top, she chooses the last chapter in the contents, reads it
  // where it lands for a while, then leaves.
  const landed = await page.evaluate(async () => {
    const wait = ms => new Promise(done => setTimeout(done, ms));
    const { reader } = window.spine;
    const coda = reader.contents().find(entry => entry.heading === 'Coda');
    window.__posts.splice(0);
    window.spine.command('jump', { index: coda.index });
    await wait(2500);
    const max = document.scrollingElement.scrollHeight - innerHeight;
    const at = max > 0 ? scrollY / max : 0;
    const words = [...reader.article.root.querySelectorAll('.doc-body p')].at(-1).getBoundingClientRect();
    window.spine.command('close');
    const posts = window.__posts.splice(0);
    return {
      at,
      shows: words.bottom <= innerHeight,
      finished: posts.filter(post => post.type === 'meter').at(-1)?.finished ?? null,
      positions: posts.filter(post => post.type === 'position').map(post => post.ratio),
    };
  });
  console.log(`${motion} motion, jump to the coda:`, JSON.stringify(landed));
  check(`with ${motion === 'reduce' ? 'reduced' : 'full'} motion, jumping to the short last chapter lands on the end of the page`, () => {
    assert.ok(landed.at > END, `at ${landed.at}`);
    assert.ok(landed.shows, 'its last words are below the screen');
  });
  check(`with ${motion === 'reduce' ? 'reduced' : 'full'} motion, the top bar then says Finished`, () => assert.equal(landed.finished, true));
  check(`with ${motion === 'reduce' ? 'reduced' : 'full'} motion, a position past the end is saved, so the app marks it finished`, () =>
    assert.ok(Math.max(-1, ...landed.positions) > END, `saved ${JSON.stringify(landed.positions)}`),
  );
  await page.close();
}

await browser.close();
console.log(results.join('\n'));
if (results.some(line => line.startsWith('✗'))) process.exit(1);
