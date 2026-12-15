// Draws Spine's icon at each size the browser asks for, from the mark in
// icon-art.mjs: a blue-stamped book on paper, redrawn on the pixel grid for
// the toolbar. Also writes the copies the docs site and the web app serve.
//
//   node tools/make-icons.mjs
import { chromium } from 'playwright';
import { copyFile } from 'node:fs/promises';
import { big, small } from './icon-art.mjs';

const browser = await chromium.launch();
const page = await browser.newPage();
const draw = async (svg, size, path, art = size) => {
  await page.setViewportSize({ width: size, height: size });
  await page.setContent(
    `<style>html,body{margin:0;background:transparent}body{display:grid;place-items:center;width:${size}px;height:${size}px}svg{display:block;width:${art}px;height:${art}px}</style>${svg}`,
  );
  await page.screenshot({ path, omitBackground: true });
};

// The toolbar sizes fill their square; 48 and 128 keep a transparent margin,
// as the Chrome Web Store asks (a 96px picture inside 128).
for (const size of [16, 32, 48, 128]) {
  await draw(size <= 32 ? small() : big(), size, `static/icons/icon-${size}.png`, size >= 48 ? Math.round(size * 0.75) : size);
}
await draw(big(), 512, 'store/assets/icon-512.png');
await copyFile('static/icons/icon-128.png', 'docs/assets/icon-128.png');

// The web app's icons run to the edge; the phone rounds the corners itself.
const full = big({ rx: 0, tall: 90 });
await draw(full, 180, 'share/app/apple-touch-icon.png');
await draw(full, 192, 'share/app/icon-192.png');
await draw(full, 512, 'share/app/icon-512.png');

await browser.close();
console.log('icons written');
