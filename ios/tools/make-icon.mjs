// Draws Spine's iPhone icon, the extension's mark at full bleed: lines of text
// on ink, one bright like a key sentence coming forward, one in the accent.
// iOS rounds the corners itself. Writes the light, dark and tinted versions
// into the app's asset catalog.
//
//   node ios/tools/make-icon.mjs
import { chromium } from 'playwright';
import { writeFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const out = resolve(here, '../Spine/Assets.xcassets/AppIcon.appiconset');

const mark = ({ top, bottom, dim, bright, accent }) => `
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="${top}"/>
      <stop offset="1" stop-color="${bottom}"/>
    </linearGradient>
  </defs>
  <rect width="128" height="128" fill="url(#bg)"/>
  <g stroke-linecap="round" stroke-width="10.5" transform="translate(0 -1)">
    <line x1="32" y1="39" x2="84" y2="39" stroke="${dim}"/>
    <line x1="32" y1="59" x2="97" y2="59" stroke="${bright}"/>
    <line x1="32" y1="79" x2="89" y2="79" stroke="${dim}"/>
    <line x1="32" y1="99" x2="72" y2="99" stroke="${accent}"/>
  </g>
</svg>`;

const versions = {
  'icon.png': { top: '#2a2927', bottom: '#1a1918', dim: 'rgb(240 238 230 / 0.28)', bright: '#f0eee6', accent: '#add6e8' },
  'icon-dark.png': { top: '#1d1c1b', bottom: '#0d0d0c', dim: 'rgb(240 238 230 / 0.24)', bright: '#efede5', accent: '#9fcbe0' },
  'icon-tinted.png': { top: '#000000', bottom: '#000000', dim: 'rgb(255 255 255 / 0.32)', bright: '#ffffff', accent: 'rgb(255 255 255 / 0.72)' },
};

const browser = await chromium.launch();
const page = await browser.newPage({ viewport: { width: 1024, height: 1024 } });
for (const [file, colors] of Object.entries(versions)) {
  await page.setContent(`<style>html,body{margin:0}svg{display:block;width:1024px;height:1024px}</style>${mark(colors)}`);
  await page.screenshot({ path: join(out, file) });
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
