// Checks that an opened piece shows in its place without waiting for an
// animation frame, which WebKit can hold back from a web view it doesn't yet
// treat as visible, and that opening looks as it did: the page appears in
// place, with no slide. In WebKit at iPhone size.
//
//   node ios/web/build.mjs --dev && node ios/web/test/open-shows.mjs
import assert from 'node:assert/strict';
import { webkit } from 'playwright';
import { readFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const web = resolve(here, '../../Spine/Web');
const sample = resolve(here, '../../Spine/Sample');
const content = JSON.parse(await readFile(join(sample, 'self-reliance-article.json'), 'utf8'));
const insets = { top: 110, bottom: 104 };

const browser = await webkit.launch();
const reader = async ({ holdFrames }) => {
  const page = await browser.newPage({ viewport: { width: 402, height: 874 } });
  await page.addInitScript(() => {
    window.__posts = [];
    window.webkit = { messageHandlers: { spine: { postMessage: m => window.__posts.push(m) }, spineReply: { postMessage: async () => null } } };
  });
  await page.route('**/*', route => (route.request().url().startsWith('file:') ? route.continue() : route.abort()));
  await page.goto(pathToFileURL(join(web, 'reader.html')).href);
  await page.waitForFunction(() => window.__posts.some(post => post.type === 'ready'), null, { timeout: 10000 });
  // WebKit holding frames back: the page's callbacks wait, and never run here.
  if (holdFrames) await page.evaluate(() => (window.requestAnimationFrame = () => 0));
  return page;
};

const results = [];
const check = async (name, fn) => {
  try {
    await fn();
    results.push(`✓ ${name}`);
  } catch (error) {
    results.push(`✗ ${name}: ${error.message.split('\n')[0]}`);
  }
};

// Frames held: what the page is like as soon as the app's open returns.
const held = await reader({ holdFrames: true });
const opened = await held.evaluate(({ content, insets }) => {
  window.spine.command('open', { content, settings: { lens: 'read' }, access: {}, insets });
  const title = document.querySelector('.doc-title');
  return {
    shown: document.body.classList.contains('shown'),
    opacity: getComputedStyle(document.body).opacity,
    transform: getComputedStyle(document.querySelector('.doc')).transform,
    title: Math.round(title.getBoundingClientRect().top),
  };
}, { content, insets });
await held.waitForTimeout(400);
const later = await held.evaluate(() => ({
  shown: document.body.classList.contains('shown'),
  transform: getComputedStyle(document.querySelector('.doc')).transform,
  title: Math.round(document.querySelector('.doc-title').getBoundingClientRect().top),
}));
console.log('frames held, as open returns:', JSON.stringify(opened));
console.log('frames held, 400 ms later:', JSON.stringify(later));

// Frames running: the page in each of its first frames after opening.
const running = await reader({ holdFrames: false });
const frames = await running.evaluate(async ({ content, insets }) => {
  window.spine.command('open', { content, settings: { lens: 'read' }, access: {}, insets });
  const doc = document.querySelector('.doc');
  const seen = [];
  for (let k = 0; k < 8; k++) {
    await new Promise(done => requestAnimationFrame(done));
    const sliding = doc.getAnimations().some(animation => animation.transitionProperty === 'transform');
    seen.push({ shown: document.body.classList.contains('shown'), transform: getComputedStyle(doc).transform, sliding });
  }
  return seen;
}, { content, insets });
console.log('frames running, first 8 frames:', JSON.stringify(frames));

await check('with frames held, the page is shown as soon as it opens', () => assert.equal(opened.shown, true));
await check('with frames held, the article sits in its place, not 10 px low', () => {
  assert.equal(opened.transform, 'none');
  assert.equal(later.transform, 'none');
});
await check('with frames held, the page is opaque and its title laid out', () => {
  assert.equal(opened.opacity, '1');
  assert.ok(opened.title > insets.top, `title at ${opened.title}`);
});
await check('with frames running, every frame shows the page in its place, with no slide', () => {
  for (const [k, frame] of frames.entries()) {
    assert.equal(frame.shown, true, `frame ${k + 1} not shown`);
    assert.equal(frame.transform, 'none', `frame ${k + 1} at ${frame.transform}`);
    assert.equal(frame.sliding, false, `frame ${k + 1} sliding`);
  }
});

await browser.close();
console.log(results.join('\n'));
if (results.some(line => line.startsWith('✗'))) process.exit(1);
