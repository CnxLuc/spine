// Draws Spine's iPhone icon, the extension's mark at full bleed: a book
// stamped in blue ink on paper. In the dark the print turns over, paper on
// night blue, and the scene on the cover becomes a night sky. iOS rounds the
// corners itself. Writes the light, dark and tinted versions into the app's
// asset catalog, and the same mark at the sizes the app shows it inside
// itself (SpineMark in EmptyLibrary.swift).
//
//   node ios/tools/make-icon.mjs
import { chromium } from 'playwright';
import { mkdir, writeFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { big, ink, paper } from '../../tools/icon-art.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const assets = resolve(here, '../Spine/Assets.xcassets');
const out = join(assets, 'AppIcon.appiconset');

const versions = {
  'icon.png': { bg: paper, fg: ink },
  'icon-dark.png': { bg: '#0b0d2b', fg: paper },
  'icon-tinted.png': { bg: '#000000', fg: '#ffffff' },
};

const browser = await chromium.launch();
const page = await browser.newPage({ viewport: { width: 1024, height: 1024 } });
for (const [file, colors] of Object.entries(versions)) {
  await page.setContent(`<style>html,body{margin:0}svg{display:block;width:1024px;height:1024px}</style>${big({ rx: 0, tall: 90, ...colors })}`);
  await page.screenshot({ path: join(out, file) });
}

// Inside the app the mark is never wider than 96 points. Light and dark are
// separate pictures because the app picks by its own reading theme, which
// need not be the phone's.
const marks = { SpineMark: versions['icon.png'], SpineMarkDark: versions['icon-dark.png'] };
for (const [name, colors] of Object.entries(marks)) {
  const dir = join(assets, `${name}.imageset`);
  await mkdir(dir, { recursive: true });
  const images = [];
  for (const scale of [1, 2, 3]) {
    const px = 96 * scale, filename = `mark${scale > 1 ? `@${scale}x` : ''}.png`;
    await page.setViewportSize({ width: px, height: px });
    await page.setContent(`<style>html,body{margin:0}svg{display:block;width:${px}px;height:${px}px}</style>${big({ rx: 0, tall: 90, ...colors })}`);
    await page.screenshot({ path: join(dir, filename) });
    images.push({ filename, idiom: 'universal', scale: `${scale}x` });
  }
  await writeFile(join(dir, 'Contents.json'), JSON.stringify({ images, info: { author: 'xcode', version: 1 } }, null, 2));
}
await browser.close();

const image = (filename, appearance) => ({
  ...(appearance && { appearances: [{ appearance: 'luminosity', value: appearance }] }),
  filename,
  idiom: 'universal',
  platform: 'ios',
  size: '1024x1024',
});
await writeFile(
  join(out, 'Contents.json'),
  JSON.stringify({ images: [image('icon.png'), image('icon-dark.png', 'dark'), image('icon-tinted.png', 'tinted')], info: { author: 'xcode', version: 1 } }, null, 2),
);
console.log('icon written to', out);
