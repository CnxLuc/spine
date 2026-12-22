// Checks the sample page on the app's first screen, in WebKit: it fits the
// height it asks the app for in every lens, Supercut's pills keep to one line
// each on a phone at the usual text sizes, and in Skim its key sentences take
// the accent colour while the rest fades to a quarter, in all five themes. A
// tap brings a faded paragraph back, and another fades it again.
//
//   node ios/web/build.mjs --dev && node ios/web/test/demo.mjs [folder for pictures]
import assert from 'node:assert/strict';
import { webkit } from 'playwright';
import { mkdir } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const web = resolve(here, '../../Spine/Web');
const out = process.argv[2] ? resolve(process.argv[2]) : null;
if (out) await mkdir(out, { recursive: true });

const browser = await webkit.launch();

async function open({ width, size = 17, theme = 'paper', settings = {} }) {
  const context = await browser.newContext({ viewport: { width, height: 200 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true });
  await context.addInitScript(() => {
    window.__posts = [];
    window.webkit = {
      messageHandlers: {
        spine: { postMessage: message => window.__posts.push(message) },
        spineReply: { postMessage: async () => null },
      },
    };
  });
  const page = await context.newPage();
  const errors = [];
  page.on('pageerror', error => errors.push(error.message));
  await page.goto(pathToFileURL(join(web, 'reader.html')).href);
  await page.waitForFunction(() => window.__posts.some(post => post.type === 'ready'));
  const height = await page.evaluate(args => window.spine.command('demo', args), {
    settings: { theme, size, font: 'newsreader', width: 'medium', leading: 'normal', ...settings },
    width,
  });
  // The app gives the page the height it asks for.
  await page.setViewportSize({ width, height });
  return { page, height, errors, close: () => context.close() };
}

const setLens = async (page, lens) => {
  await page.evaluate(lens => window.spine.command('demoLens', { lens }), lens);
  // The longest change of colour, the note's arrival and the outline's place.
  await page.waitForTimeout(700);
};

// Each sentence, whether it's key, its colour's alpha and whether it has the accent.
const sentences = page =>
  page.evaluate(() => {
    const canvas = document.createElement('canvas').getContext('2d', { willReadFrequently: true });
    const rgba = colour => {
      canvas.clearRect(0, 0, 1, 1);
      canvas.fillStyle = colour;
      canvas.fillRect(0, 0, 1, 1);
      return [...canvas.getImageData(0, 0, 1, 1).data];
    };
    const accent = rgba(getComputedStyle(document.body).getPropertyValue('--accent').trim());
    return [...document.querySelectorAll('.tb .s')].map(element => {
      const colour = rgba(getComputedStyle(element).color);
      return {
        key: element.classList.contains('k'),
        alpha: colour[3] / 255,
        accent: colour.every((channel, index) => Math.abs(channel - accent[index]) <= 2),
      };
    });
  });

const faded = list => list.filter(sentence => Math.abs(sentence.alpha - 0.25) < 0.02).length;

// Phones from the narrowest to the widest, an iPad, and the largest text.
const sizes = [[272, 17], [323, 17], [350, 17], [388, 17], [468, 17], [341, 19], [350, 19], [388, 19], [350, 24], [323, 28]];
const fits = sizes.map(async ([width, size]) => {
  const { page, height, errors, close } = await open({ width, size });
  for (const lens of ['read', 'skim', 'supercut', 'outline']) {
    await setLens(page, lens);
    const bottom = await page.evaluate(() => {
      const shown = [...document.querySelectorAll('.doc-title, .tb .s, .pill, .callout')].filter(element => element.getClientRects().length);
      const folded = document.querySelector('.spine[data-lens="outline"] .sec-fold .callout');
      return Math.max(...(folded ? [folded] : shown).map(element => element.getBoundingClientRect().bottom));
    });
    assert.ok(bottom <= height, `${lens} runs past the page at ${width} points, size ${size}: ${bottom} of ${height}`);
    if (out && width === 350 && size === 17) await page.screenshot({ path: join(out, `demo-${lens}.png`) });
  }
  await setLens(page, 'supercut');
  assert.equal(await page.locator('.pill').count(), 2, 'Supercut doesn’t fold both stretches between the key sentences');
  if (size <= 19 && width >= 323) {
    const lines = await page.locator('.pill').evaluateAll(pills => pills.map(pill => pill.getClientRects().length));
    assert.deepEqual(lines, [1, 1], `A pill breaks across lines at ${width} points, size ${size}`);
  }
  assert.equal(await page.evaluate(() => window.spine.command('demoHeight', {})), height, 'The height depends on the lens it’s asked in');
  assert.equal(await page.evaluate(() => document.body.dataset.lens), 'supercut', 'Asking for the height changed the lens');
  assert.deepEqual(errors, []);
  console.log(`✓ every lens fits in ${height} points at ${width} points wide, size ${size}`);
  await close();
});

const themes = ['paper', 'white', 'sepia', 'dusk', 'night'].map(async theme => {
  // Skim shows its accent here even for someone who turned it off.
  const { page, close } = await open({ width: 350, theme, settings: { emphasis: false } });
  assert.equal(faded(await sentences(page)), 0, `Read fades something in ${theme}`);
  await setLens(page, 'skim');
  const skimmed = await sentences(page);
  assert.deepEqual(skimmed.map(sentence => sentence.key), [true, false, true, false, true]);
  assert.equal(faded(skimmed.filter(sentence => !sentence.key)), 2, `Skim doesn’t fade the rest to a quarter in ${theme}: ${JSON.stringify(skimmed)}`);
  assert.ok(skimmed.filter(sentence => sentence.key).every(sentence => sentence.accent && sentence.alpha === 1), `Key sentences aren’t in the accent in ${theme}: ${JSON.stringify(skimmed)}`);
  const [paper, raised] = await page.evaluate(() => ['--bg', '--raised'].map(name => getComputedStyle(document.body).getPropertyValue(name).trim()));
  assert.equal(paper, raised, `The page isn’t a raised sheet in ${theme}`);
  if (out) await page.screenshot({ path: join(out, `demo-skim-${theme}.png`) });
  console.log(`✓ Skim shows the spine in ${theme}`);
  await close();
});

const tap = (async () => {
  const { page, close } = await open({ width: 350 });
  await setLens(page, 'skim');
  const second = page.locator('.tb').nth(1);
  await second.tap({ position: { x: 60, y: 14 } });
  await page.waitForTimeout(400);
  assert.equal(faded(await sentences(page)), 1, 'A tap doesn’t bring a faded paragraph back');
  assert.ok(await page.evaluate(() => window.__posts.some(post => post.type === 'haptic')), 'The tap gives nothing back');
  await second.tap({ position: { x: 60, y: 14 } });
  await page.waitForTimeout(700);
  assert.equal(faded(await sentences(page)), 2, 'Another tap doesn’t fade it again');
  console.log('✓ a tap brings a faded paragraph back, and another fades it');
  await close();
})();

await Promise.all([...fits, ...themes, tap]);
await browser.close();
