// The same allowlist for DOM rebuilding and server-side article intake.
const ATTRIBUTES = {
  __proto__: null,
  p: ['class'],
  h1: ['data-promoted'],
  h2: ['data-promoted'],
  h3: ['data-promoted'],
  h4: ['data-promoted'],
  h5: ['data-promoted'],
  h6: ['data-promoted'],
  ul: [],
  ol: ['start'],
  li: [],
  blockquote: [],
  pre: [],
  code: [],
  hr: [],
  br: [],
  figure: ['class'],
  figcaption: [],
  img: ['src', 'srcset', 'sizes', 'alt', 'width', 'height', 'loading', 'decoding', 'class', 'data-full'],
  video: ['src', 'poster', 'controls', 'preload', 'playsinline', 'width', 'height'],
  div: ['class'],
  table: [],
  caption: [],
  tbody: [],
  tr: [],
  td: ['colspan', 'rowspan'],
  th: ['colspan', 'rowspan'],
  a: ['href', 'target', 'rel', 'class', 'data-jump'],
  span: ['class'],
  em: [],
  strong: [],
  s: [],
  sup: ['class'],
  sub: [],
  mark: [],
  small: [],
  q: [],
  abbr: [],
};
// Footnote targets can sit on almost anything.
const EVERYWHERE = ['data-anchor'];
const CLASSES = new Set(['anchor', 'jump', 'fn', 'inline-img', 'fig', 'embed', 'gallery', 'embed-link', 'embed-label', 'table-wrap', 'dd']);
// Gone with everything inside them; any other element gives way to its content.
export const DROP = new Set(
  'script style template noscript iframe frame frameset object embed svg math link meta base form input button select textarea canvas dialog audio source track'.split(' '),
);
const WEB = /^https?:\/\//i;
const IMAGE_DATA = /^data:image\/(png|jpe?g|gif|webp|avif|svg\+xml)[;,]/i;

function checked(name, value) {
  switch (name) {
    case 'href':
      return value.startsWith('#') || /^(https?|mailto):/i.test(value) ? value : null;
    case 'src':
    case 'poster':
    case 'data-full':
      return WEB.test(value) || IMAGE_DATA.test(value) ? value : null;
    case 'srcset':
      return value.split(/,\s+(?=\S)/).every(part => WEB.test(part.trim())) ? value : null;
    case 'class': {
      const kept = value.split(/\s+/).filter(token => CLASSES.has(token));
      return kept.length ? kept.join(' ') : null;
    }
    case 'target':
      return value === '_blank' ? value : null;
    case 'width':
    case 'height':
    case 'start':
    case 'colspan':
    case 'rowspan':
      return /^\d{1,5}$/.test(value) ? value : null;
    default:
      return value;
  }
}

export const allowedTag = tag => Boolean(ATTRIBUTES[tag]);

export function cleanAttribute(tag, name, value) {
  if (!ATTRIBUTES[tag]?.includes(name) && !EVERYWHERE.includes(name)) return null;
  return checked(name, value);
}
