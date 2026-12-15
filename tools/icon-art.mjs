// Spine's mark: a cloth-bound book stamped in blue ink on paper, its cover a
// night scene. The full stamp lives in icon-stamp.svg, traced from the
// original print. It is used from 48px up. At toolbar size the scene cannot
// survive, so `small` is the same book redrawn on the pixel grid: cover,
// window, moon, and the page block under it.
import { readFileSync } from 'node:fs';

export const ink = '#0d1370';
export const paper = '#e9e3d6';

const file = readFileSync(new URL('./icon-stamp.svg', import.meta.url), 'utf8');
const [x, y, w, h] = file.match(/viewBox="([^"]+)"/)[1].split(' ').map(Number);
const d = file.match(/ d="([^"]+)"/)[1];

// The stamp, `tall` units high, centred on (cx, cy).
export const stamp = ({ cx, cy, tall, fill = ink }) => {
  const k = tall / h;
  return `<path transform="translate(${cx - (w * k) / 2} ${cy - tall / 2}) scale(${k}) translate(${-x} ${-y})" fill="${fill}" fill-rule="evenodd" d="${d}"/>`;
};

// 48px and up: the stamp on a paper tile, on a 128-unit grid. rx 0 gives the
// full-bleed square that iOS and the web app round for themselves.
export const big = ({ bg = paper, fg = ink, rx = 30, tall = 96 } = {}) => `
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128">
  <rect width="128" height="128" rx="${rx}" fill="${bg}"/>
  ${stamp({ cx: 64, cy: 64, tall, fill: fg })}
</svg>`;

// 16 and 32px: drawn in toolbar pixels, one unit to a pixel at 16. No tile;
// a paper edge one pixel wide keeps the book whole on a dark toolbar. The
// window holds the moon alone: with a star and a waterline it became a face.
const book = 'M3 1H13.500a.5.5 0 0 1 .5.5V12H2V2a1 1 0 0 1 1-1zM3 11H13V15H3a2 2 0 0 1 0-4z';
export const small = ({ bg = paper, fg = ink } = {}) => `
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16">
  <path d="${book}" fill="${bg}" stroke="${bg}" stroke-width="2" stroke-linejoin="round"/>
  <path d="${book}" fill="${fg}"/>
  <path d="M5 3h7v7H5zM3 13h9v1H3z" fill="${bg}"/>
  <path d="M9.435 4.300a2.100 2.100 0 1 0 1.365 3.255a1.995 1.995 0 0 1-1.365-3.255z" fill="${fg}"/>
</svg>`;
