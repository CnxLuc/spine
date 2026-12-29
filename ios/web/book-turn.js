// The page curl in Spine's paged layouts: two facing pages on an unfolded
// iPhone Duo or an iPad ('spread'), and one page on a phone ('paged').
//
// A turning page is paper folded over a line L that sweeps to the spine. What
// lies past L has lifted: its place shows the page beneath, and its own back
// shows on the near side of L, put there by a rigid reflection across L. Three
// regions tile the stage: `kept` (not lifted yet), `revealed` (the page
// beneath) and `flap` (the lifted paper's back). The live article is one of the
// pages, clones in a shadow root are the others, so words stay words and
// nothing is ever a picture of text.
//
// Everything that moves in a frame is a transform, an opacity or a clip-path on
// its own layer, so a turn never lays out or repaints the article.
import * as native from './native.js';

const reduceMotion = matchMedia('(prefers-reduced-motion: reduce)');

// Finger travel before a touch is a page turn: taps, long presses and vertical
// moves stay what they were.
const DRAG_SLOP_PX = 7;
// Finger speed (px/ms) that turns the page however far it has come.
const FLICK_VELOCITY = 0.28;
// How far ahead a gentler release is carried by its own speed.
const COAST_MS = 110;
// A turn nobody holds: an edge tap, a key, the trackpad.
const TURN_MS = 490;
// The same, when it cut the turn before it short.
const CHAINED_TURN_MS = 400;
const PEEK_MS = 460;
// Rates (1/ms) of the critically damped springs a released page settles on.
const COMMIT_RATE = 0.0185;
const RETURN_RATE = 0.021;
// After the page of a chapter has turned, how long its blank reverse waits for
// the app to open the next chapter.
const CHAPTER_WAIT_MS = 1200;
const CHAPTER_FADE_MS = 160;
// Trackpad and wheel: travel for one turn, and how long its inertia is ignored.
const WHEEL_THRESHOLD = 42;
const WHEEL_COOLDOWN_MS = 420;
const WHEEL_RESET_MS = 160;

// Where the thumb of a turn nobody holds would be: low on the page's edge.
const THUMB_HEIGHT = 0.8;
const THUMB_TILT = 0.17;
// The steepest the fold leans from upright, as a slope.
const MAX_TILT = 0.72;
// The revealed page and the kept page reach this far under the flap, so no
// hairline of what is beneath shows along the fold.
const TUCK_PX = 1.5;
// How wide the strips of light are painted before they're stretched.
const STRIP_PX = 240;

const clamp = (value, min, max) => Math.max(min, Math.min(max, value));
const smoothstep = (from, to, value) => {
  const u = clamp((value - from) / (to - from), 0, 1);
  return u * u * (3 - 2 * u);
};
// Like clamp(value, -limit, limit), without the corner.
const softLimit = (value, limit) => (limit <= 0 ? 0 : limit * Math.tanh(value / limit));

/* Geometry. `u` runs across the turning leaf from the spine (0) to its free
   edge (width), `v` down it. `lift` is how far the leaf has turned: 0 flat where
   it lies, 1 flat on the other side of the spine. */

// The fold: L crosses height v at u = middle - (v - height / 2) * slope, so a
// positive slope lifts the bottom corner first. The paper at height `grip` on
// the free edge lands `lift` of the way across exactly, whatever the slope.
//
// The slope gives way before the fold would cross the spine inside the page:
// the paper at the binding never lifts, so the leaf can't tear off it. And it
// eases in from nothing for a page held by the middle of its edge, whose far
// corner would otherwise leap up at the first touch.
export function foldAt({ lift, tilt = 0, grip, width, height }) {
  const span = 2 * width * lift;
  const left = Math.max(0, 2 * width * (1 - lift));
  const lead = tilt >= 0 ? height - grip : grip;
  // Held right at a corner the limit would snap shut in the last few pixels and
  // whip the far corner round; `reach` closes it over the end of the turn.
  const reach = Math.max(lead, height * 0.25);
  const hinge = left / (reach + Math.sqrt(reach * reach + span * left));
  const ease = (2.4 * span) / (lead + 1);
  const limit = 1 / Math.pow(Math.pow(hinge, -4) + Math.pow(ease, -4) + Math.pow(MAX_TILT, -4), 0.25);
  const slope = softLimit(tilt, Number.isFinite(limit) ? limit : 0);
  const atGrip = width - (span / 2) * (1 + slope * slope);
  return { slope, middle: atGrip + (grip - height / 2) * slope };
}

// The part of a convex polygon where sign * (normal · point - offset) >= 0.
export function cut(polygon, normal, offset, sign) {
  const out = [];
  const side = point => sign * (normal.x * point.x + normal.y * point.y - offset);
  for (let i = 0; i < polygon.length; i++) {
    const a = polygon[i];
    const b = polygon[(i + 1) % polygon.length];
    const da = side(a);
    const db = side(b);
    if (da >= 0) out.push(a);
    if (da >= 0 !== db >= 0) {
      const t = da / (da - db);
      out.push({ x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t });
    }
  }
  return out;
}

const rect = (left, top, right, bottom) => [
  { x: left, y: top },
  { x: right, y: top },
  { x: right, y: bottom },
  { x: left, y: bottom },
];

// Reflection across the line normal · point = offset, as a CSS matrix.
const reflection = (normal, offset) => [
  1 - 2 * normal.x * normal.x,
  -2 * normal.x * normal.y,
  -2 * normal.x * normal.y,
  1 - 2 * normal.y * normal.y,
  2 * offset * normal.x,
  2 * offset * normal.y,
];

export const apply = (m, point) => ({ x: m[0] * point.x + m[2] * point.y + m[4], y: m[1] * point.x + m[3] * point.y + m[5] });

// One frame of a turn, in the stage's own pixels.
//
// `side` is where the leaf lies before it turns: 1 right of the spine, -1 left.
// `verso` puts the back's content on the paper: a facing page is printed on the
// reverse, so it is mirrored across the spine first and the two reflections make
// a plain rotation, right-reading at every angle and exactly in place once the
// leaf is down. Without it the back is the leaf's own page seen through.
export function curlFrame({ lift, tilt, grip, width, height, spine, side, stageWidth, verso }) {
  const { slope, middle } = foldAt({ lift, tilt, grip, width, height });
  const scale = Math.hypot(1, slope);
  const normal = { x: side / scale, y: slope / scale };
  const offset = normal.x * (spine + side * middle) + normal.y * (height / 2);

  const stage = rect(0, 0, stageWidth, height);
  const leaf = side > 0 ? rect(spine, 0, spine + width, height) : rect(spine - width, 0, spine, height);
  // How deep the lifted paper is, from the fold to its furthest corner.
  const depth = Math.max(0, ...leaf.map(point => normal.x * point.x + normal.y * point.y - offset));
  const tuck = Math.min(TUCK_PX, depth / 2);

  const mirror = reflection(normal, offset);
  const flap = cut(leaf, normal, offset, 1).map(point => apply(mirror, point));
  const back = verso ? [-mirror[0], -mirror[1], mirror[2], mirror[3], mirror[4] + 2 * spine * mirror[0], mirror[5] + 2 * spine * mirror[1]] : mirror;
  return {
    slope,
    middle,
    normal,
    offset,
    depth,
    mirror,
    back,
    flap,
    revealed: cut(leaf, normal, offset - tuck, 1),
    kept: cut(stage, normal, offset - tuck, -1),
  };
}

/* Motion */

// A thumb's turn: the page lifts softly, sweeps without hurry and settles on
// air. The cubic Bézier (0.34, 0.03) (0.2, 1).
export function turnEase(t) {
  if (t <= 0) return 0;
  if (t >= 1) return 1;
  const at = (a, b, s) => ((1 - 3 * b + 3 * a) * s + (3 * b - 6 * a)) * s * s + 3 * a * s;
  let low = 0;
  let high = 1;
  for (let i = 0; i < 22; i++) {
    const s = (low + high) / 2;
    if (at(0.34, 0.2, s) < t) low = s;
    else high = s;
  }
  return at(0.03, 1, (low + high) / 2);
}

// A critically damped spring from `from`, moving at `velocity` per ms, to `to`.
// It keeps the release speed exactly, and is stiffened just enough that a hard
// flick arrives without passing the target.
export function settle({ from, to, velocity, rate }) {
  const gap = from - to;
  const towards = -velocity * Math.sign(gap);
  const stiff = gap && towards > 0 ? Math.max(rate, (towards / Math.abs(gap)) * 1.0001) : rate;
  const drift = velocity + stiff * gap;
  return t => to + (gap + drift * t) * Math.exp(-stiff * t);
}

const px = value => (Math.abs(value) < 0.0005 ? '0' : String(+value.toFixed(3)));
const NOWHERE = 'polygon(0px 0px, 0px 0px, 0px 0px)';
const polygon = points => (points.length < 3 ? NOWHERE : `polygon(${points.map(p => `${px(p.x)}px ${px(p.y)}px`).join(', ')})`);
const matrix = m => `matrix(${m.map((v, i) => (i < 4 ? +v.toFixed(6) : +v.toFixed(3))).join(', ')})`;

const SHADOW_CSS = `
:host {
  position: fixed !important;
  inset: 0 !important;
  width: 100vw !important;
  height: 100vh !important;
  margin: 0 !important;
  padding: 0 !important;
  pointer-events: none !important;
  -webkit-user-select: none !important;
  user-select: none !important;
  z-index: 20 !important;
  overflow: hidden !important;
  contain: layout style !important;
}
.spine.book-root {
  position: fixed !important;
  inset: 0 !important;
  width: 100% !important;
  height: 100% !important;
  margin: 0 !important;
  padding: 0 !important;
  background: transparent !important;
  overflow: hidden !important;
  opacity: 1 !important;
  transition: none !important;
  --gutter: 22px;

  /* The paper's own light, by theme: ink-coloured shadows, a sheen along the
     roll, a tint on the reverse, and how much ink shows through it. */
  --curl-shadow: 44 38 28;
  --curl-sheen: 255 255 255;
  --curl-tint: rgb(112 96 62 / 0.075);
  --curl-edge: rgb(44 38 28 / 0.16);
  --curl-bleed: 0.16;
  --curl-sheen-a: 0.5;
  --curl-shade-a: 0.32;
  --curl-cast-a: 0.36;
  --curl-drop-a: 0.28;
  --curl-rim-a: 0;
}
.spine.book-root[data-theme='white'] {
  --curl-shadow: 27 27 30;
  --curl-tint: rgb(60 60 70 / 0.055);
  --curl-edge: rgb(27 27 30 / 0.15);
  --curl-sheen-a: 0.6;
  --curl-shade-a: 0.27;
  --curl-cast-a: 0.32;
  --curl-drop-a: 0.24;
}
.spine.book-root[data-theme='sepia'] {
  --curl-shadow: 72 48 22;
  --curl-sheen: 255 250 238;
  --curl-tint: rgb(134 92 40 / 0.085);
  --curl-edge: rgb(72 48 22 / 0.2);
  --curl-bleed: 0.17;
  --curl-shade-a: 0.35;
  --curl-cast-a: 0.4;
  --curl-drop-a: 0.3;
}
.spine.book-root[data-theme='dusk'] {
  --curl-shadow: 0 0 0;
  --curl-sheen: 239 237 229;
  --curl-tint: rgb(239 237 229 / 0.045);
  --curl-edge: rgb(239 237 229 / 0.17);
  --curl-bleed: 0.15;
  --curl-sheen-a: 0.13;
  --curl-shade-a: 0.46;
  --curl-cast-a: 0.66;
  --curl-drop-a: 0.52;
}
/* Black paper takes no shadow: the page is drawn by its reverse, its sheen and
   a line of light where it folds. Without that the words on the roll ran into
   the words beneath. */
.spine.book-root[data-theme='night'] {
  --curl-shadow: 0 0 0;
  --curl-sheen: 219 217 210;
  --curl-tint: rgb(219 217 210 / 0.075);
  --curl-edge: rgb(219 217 210 / 0.24);
  --curl-bleed: 0.18;
  --curl-sheen-a: 0.17;
  --curl-shade-a: 0.5;
  --curl-cast-a: 0.8;
  --curl-drop-a: 0.7;
  --curl-rim-a: 0.3;
}
.book-stage {
  position: fixed;
  top: 0;
  bottom: 0;
  left: var(--left-inset, 0px);
  width: var(--spread-w, 100vw);
  overflow: hidden;
  pointer-events: none;
  opacity: 0.001;
}
/* Unseen, the stage stays painted, so a page moves with the first touch. It
   never goes to opacity 0 or visibility hidden: words inherit both, and WebKit
   lays a long essay out again to change them, a quarter of a second under the
   finger. */
.book-stage.active {
  opacity: 1;
}
.book-stage.fading {
  opacity: 0.001;
  transition: opacity ${CHAPTER_FADE_MS}ms ease-out;
}
.book-stage .doc,
.book-stage .doc * {
  animation: none !important;
  transition: none !important;
}
.book-page,
.book-blank,
.book-cast,
.book-drop,
.book-flap {
  position: absolute;
  inset: 0;
  overflow: hidden;
  will-change: transform, clip-path;
}
.book-page { z-index: 1; background: var(--bg); }
.book-blank { z-index: 1; background: var(--bg); }
.book-blank.boundary { background: color-mix(in srgb, var(--bg) 93%, var(--ink)); }
.book-cast { z-index: 2; }
.book-drop { z-index: 3; }
.book-flap { z-index: 4; background: var(--bg); }
.book-sheet {
  position: absolute;
  top: 0;
  left: 0;
  width: var(--spread-w, 100vw);
  height: 100%;
  transform-origin: 0 0;
  will-change: transform;
}
/* On the article, not on its sheet: WebKit drops the opacity of a layer that
   is both mirrored and moving. */
.spine.book-root[data-pages='1'] .book-flap .doc {
  opacity: var(--curl-bleed);
}
/* Two strips of light laid along the fold, painted once at this width and only
   ever moved, turned and stretched. */
.book-curl,
.book-cast-strip {
  position: absolute;
  top: 0;
  left: 0;
  width: ${STRIP_PX}px;
  height: 100%;
  transform-origin: 0 0;
  will-change: transform, opacity;
}
/* From the roll's edge inwards: the paper turns from edge-on, where its ink
   closes up, through the light, to the shallow dip where it lies back over the
   page. The first gradient is the light along the fold itself, the second the
   light on the roll, the third the closing ink. */
.book-curl {
  background:
    linear-gradient(to right,
      rgb(var(--curl-sheen) / var(--curl-rim-a)) 0%,
      rgb(var(--curl-sheen) / var(--curl-rim-a)) 1.4%,
      rgb(var(--curl-sheen) / calc(var(--curl-rim-a) * 0.3)) 2.4%,
      rgb(var(--curl-sheen) / 0) 6%),
    linear-gradient(to right,
      rgb(var(--curl-shadow) / var(--curl-shade-a)) 0%,
      rgb(var(--curl-shadow) / calc(var(--curl-shade-a) * 0.66)) 3%,
      rgb(var(--curl-shadow) / calc(var(--curl-shade-a) * 0.36)) 8%,
      rgb(var(--curl-shadow) / calc(var(--curl-shade-a) * 0.13)) 14%,
      rgb(var(--curl-sheen) / calc(var(--curl-sheen-a) * 0.22)) 20%,
      rgb(var(--curl-sheen) / calc(var(--curl-sheen-a) * 0.78)) 27%,
      rgb(var(--curl-sheen) / var(--curl-sheen-a)) 32%,
      rgb(var(--curl-sheen) / calc(var(--curl-sheen-a) * 0.8)) 38%,
      rgb(var(--curl-sheen) / calc(var(--curl-sheen-a) * 0.36)) 47%,
      rgb(var(--curl-sheen) / 0) 57%,
      rgb(var(--curl-shadow) / calc(var(--curl-shade-a) * 0.1)) 66%,
      rgb(var(--curl-shadow) / calc(var(--curl-shade-a) * 0.15)) 76%,
      rgb(var(--curl-shadow) / calc(var(--curl-shade-a) * 0.07)) 89%,
      rgb(var(--curl-shadow) / 0) 100%),
    linear-gradient(to right,
      color-mix(in srgb, var(--bg) 94%, transparent) 0%,
      color-mix(in srgb, var(--bg) 78%, transparent) 4%,
      color-mix(in srgb, var(--bg) 44%, transparent) 10%,
      color-mix(in srgb, var(--bg) 14%, transparent) 17%,
      color-mix(in srgb, var(--bg) 0%, transparent) 24%);
}
/* The roll's shadow on the page beneath, feathered like a real penumbra. */
.book-cast-strip {
  background: linear-gradient(to right,
    rgb(var(--curl-shadow) / var(--curl-cast-a)) 0%,
    rgb(var(--curl-shadow) / calc(var(--curl-cast-a) * 0.74)) 8%,
    rgb(var(--curl-shadow) / calc(var(--curl-cast-a) * 0.5)) 18%,
    rgb(var(--curl-shadow) / calc(var(--curl-cast-a) * 0.3)) 31%,
    rgb(var(--curl-shadow) / calc(var(--curl-cast-a) * 0.15)) 47%,
    rgb(var(--curl-shadow) / calc(var(--curl-cast-a) * 0.06)) 66%,
    rgb(var(--curl-shadow) / calc(var(--curl-cast-a) * 0.015)) 85%,
    rgb(var(--curl-shadow) / 0) 100%);
}
.book-drop-sheet,
.book-edge {
  position: absolute;
  top: 0;
  left: 0;
  height: 100%;
  transform-origin: 0 0;
  will-change: transform, opacity;
}
.book-drop-sheet {
  box-shadow:
    0 0 34px 3px rgb(var(--curl-shadow) / var(--curl-drop-a)),
    0 0 7px rgb(var(--curl-shadow) / calc(var(--curl-drop-a) * 0.6));
}
.book-edge {
  box-shadow: inset 0 0 0 0.75px var(--curl-edge);
}
.book-tint {
  position: absolute;
  inset: 0;
  background: var(--curl-tint);
  will-change: opacity;
}
`;

export class BookTurn {
  constructor(reader) {
    this.reader = reader;
    this.host = null;
    this.shadow = null;
    this.bookRoot = null;
    this.stage = null;

    this.stylesReady = false;
    this.dirty = true;
    this.hasClones = false;
    this.prewarmTimer = 0;
    this.observer = null;
    this.observedEl = null;

    // The turn in hand: 'idle' | 'dragging' | 'animating'.
    this.state = 'idle';
    this.from = 0;
    this.to = 0;
    this.direction = 1;
    // Nothing to turn to in this article; `chapter` when the book goes on.
    this.boundary = false;
    this.chapter = false;
    this.progress = 0;
    this.targetProgress = 0;
    this.grip = 0;
    this.tilt = 0;
    this.leaf = null;
    this.frame = null;
    this.animFrame = 0;
    this.suppressClickUntil = 0;

    // A chapter's last page has turned and the app is opening the next one.
    this.chapterTimer = 0;
    this.chapterShown = false;
    this.swapping = false;

    this.touch = null;
    this.wheelAccum = 0;
    this.wheelLastAt = 0;
    this.wheelLockUntil = 0;
    this.wheelLastDir = 0;

    this.ensureHost();
    this.bindEvents();
  }

  get active() {
    return this.state !== 'idle';
  }

  // The page has turned past this chapter, and the next hasn't opened yet.
  get awaitingChapter() {
    return this.active && this.chapter && this.targetProgress === 1 && !this.chapterShown;
  }

  shouldSuppressClick() {
    return performance.now() < this.suppressClickUntil;
  }

  canAnimate() {
    return Boolean(this.stylesReady && this.reader.isSpread() && this.reader.article && this.reader.spreadWidth > 0);
  }

  ensureHost() {
    if (this.host) return;
    const box = (className, ...children) => {
      const el = document.createElement('div');
      el.className = className;
      el.append(...children);
      return el;
    };
    const host = box('book-turn-host');
    host.setAttribute('aria-hidden', 'true');
    host.inert = true;
    host.hidden = true;
    const shadow = host.attachShadow({ mode: 'open' });

    const link = document.createElement('link');
    link.rel = 'stylesheet';
    link.href = 'reader.css';
    link.addEventListener('load', () => {
      this.stylesReady = true;
    });
    link.addEventListener('error', () => {
      this.stylesReady = false;
    });
    const style = document.createElement('style');
    style.textContent = SHADOW_CSS;

    this.pageSheet = box('book-sheet');
    this.page = box('book-page', this.pageSheet);
    this.blank = box('book-blank');
    this.castStrip = box('book-cast-strip');
    this.cast = box('book-cast', this.castStrip);
    this.dropSheet = box('book-drop-sheet');
    this.drop = box('book-drop', this.dropSheet);
    this.flapSheet = box('book-sheet');
    this.tintLayer = box('book-tint');
    this.curl = box('book-curl');
    this.edge = box('book-edge');
    this.flap = box('book-flap', this.flapSheet, this.tintLayer, this.curl, this.edge);
    this.stage = box('book-stage', this.page, this.blank, this.cast, this.drop, this.flap);
    this.bookRoot = box('spine book-root', this.stage);
    shadow.append(link, style, this.bookRoot);
    document.body.append(host);
    this.host = host;
    this.shadow = shadow;
  }

  // On the whole document, not the scroller: that stops short of the status bar
  // and the Dynamic Island when they are at the side, and a swipe from there
  // turned nothing.
  bindEvents() {
    document.addEventListener('touchstart', event => this.onTouchStart(event), { passive: true });
    document.addEventListener('touchmove', event => this.onTouchMove(event), { passive: false });
    document.addEventListener('touchend', event => this.onTouchEnd(event), { passive: true });
    document.addEventListener('touchcancel', () => this.onTouchCancel(), { passive: true });
    document.addEventListener('wheel', event => this.onWheel(event), { passive: false });
    document.addEventListener('selectionchange', () => {
      if (this.touch && !this.touch.committed && hasActiveSelection()) {
        this.touch.rejected = true;
      }
    });
  }

  /* The clones, kept ready between turns */

  observeArticle(articleRoot) {
    if (this.observedEl === articleRoot) return;
    this.disconnectObserver();
    if (!articleRoot || !this.reader.isSpread()) return;
    this.observedEl = articleRoot;
    this.observer = new MutationObserver(() => this.markDirty());
    this.observer.observe(articleRoot, {
      childList: true,
      subtree: true,
      attributes: true,
      characterData: true,
      attributeFilter: ['class', 'style', 'hidden', 'data-run', 'aria-expanded', 'data-color'],
    });
  }

  disconnectObserver() {
    this.observer?.disconnect();
    this.observer = null;
    this.observedEl = null;
  }

  syncHostAttrs() {
    if (!this.bookRoot) return;
    const body = this.reader.root;
    this.bookRoot.className = `${body.className} book-root`.trim();
    for (const key of Object.keys(this.bookRoot.dataset)) {
      if (!(key in body.dataset)) delete this.bookRoot.dataset[key];
    }
    for (const [key, value] of Object.entries(body.dataset)) {
      this.bookRoot.dataset[key] = value;
    }
    this.bookRoot.style.cssText = body.style.cssText;
  }

  markDirty({ immediate = false } = {}) {
    this.dirty = true;
    this.syncHostAttrs();
    clearTimeout(this.prewarmTimer);
    if (!this.reader.isSpread() || !this.reader.article) return;
    this.observeArticle(this.reader.article.root);
    if (this.active) return;
    if (immediate) {
      this.rebuildClones();
      return;
    }
    // Bursts of changes (keys streaming in, the appearance sheet, a resize)
    // make one clone, when they pause.
    const delay = this.reader.root.classList.contains('live') ? 320 : 140;
    this.prewarmTimer = setTimeout(() => {
      this.prewarmTimer = 0;
      if (this.dirty && !this.active && this.reader.isSpread() && this.reader.article) {
        this.rebuildClones();
      }
    }, delay);
  }

  rebuildClones() {
    clearTimeout(this.prewarmTimer);
    this.prewarmTimer = 0;
    if (!this.reader.isSpread() || !this.reader.article) return false;
    this.syncHostAttrs();
    const doc = this.reader.article.root;
    this.host.hidden = false;
    this.pageSheet.replaceChildren(sanitizeClone(doc.cloneNode(true)));
    this.flapSheet.replaceChildren(sanitizeClone(doc.cloneNode(true)));
    this.hasClones = true;
    this.dirty = false;
    this.prime();
    return true;
  }

  ensureFresh() {
    this.syncHostAttrs();
    if (this.dirty || !this.hasClones) {
      return this.rebuildClones();
    }
    return true;
  }

  // Lays the next page's turn out, half way and unseen, so WebKit has its
  // pages painted before a finger comes down.
  prime() {
    if (this.active || !this.hasClones || reduceMotion.matches || !this.canAnimate()) return;
    const from = this.reader.spread;
    const last = from >= this.reader.spreads - 1;
    this.plan({ from, to: last ? from : from + 1, direction: 1, boundary: last });
    this.grip = this.leaf.height * THUMB_HEIGHT;
    this.tilt = 0;
    this.render(0.5);
    this.progress = 0;
  }

  clear() {
    // The chapter in the clones is still turning over the one being opened.
    if (this.swapping) {
      this.disconnectObserver();
      this.dirty = true;
      return;
    }
    this.cancel({ snap: false });
    clearTimeout(this.prewarmTimer);
    this.prewarmTimer = 0;
    this.disconnectObserver();
    this.pageSheet?.replaceChildren();
    this.flapSheet?.replaceChildren();
    if (this.host) this.host.hidden = true;
    this.hasClones = false;
    this.dirty = true;
    this.touch = null;
    this.wheelAccum = 0;
  }

  /* Turning pages */

  // A turn nobody holds: an edge tap, a key, the trackpad or the app.
  animateTo(target, { user = true, haptic = false } = {}) {
    const reader = this.reader;
    if (!reader.isSpread() || !reader.article) return false;
    // A turn still in the air lands at once, so quick taps each turn a page.
    const chained = this.active;
    if (chained) this.finishNow();

    const from = reader.spread;
    const to = clamp(Math.round(target), 0, Math.max(0, reader.spreads - 1));
    if (to === from) return false;
    if (reduceMotion.matches || !this.canAnimate() || !this.ensureFresh()) {
      return this.snapTo(to, { user, haptic });
    }

    this.begin({ from, to, direction: to > from ? 1 : -1 });
    // The folio, the title and the haptic answer the tap, not the landing.
    reader.commitSpreadState(to, { user, haptic, deferAnchor: true });
    this.sweep(chained ? CHAINED_TURN_MS : TURN_MS);
    return true;
  }

  // The page past a chapter's end. The app opens the next chapter meanwhile,
  // and `across` puts it under this page while it turns.
  animateChapter(direction) {
    if (reduceMotion.matches || !this.canAnimate()) return;
    if (this.active) this.finishNow();
    if (!this.ensureFresh()) return;
    this.begin({ from: this.reader.spread, direction, boundary: true, chapter: true });
    this.sweep(TURN_MS);
  }

  // A corner lifts and falls back: there is no page that way.
  peekBoundary(dir) {
    const reader = this.reader;
    if (!reader.isSpread() || !reader.article) return;
    if (this.active) this.finishNow();
    if (reduceMotion.matches || !this.canAnimate() || !this.ensureFresh()) {
      reader.nudgeBoundary(dir);
      return;
    }
    this.begin({ from: reader.spread, direction: dir > 0 ? 1 : -1, boundary: true });
    this.grip = this.leaf.height * 0.9;
    this.tilt = 0.6;
    this.run(t => {
      const u = clamp(t / PEEK_MS, 0, 1);
      // Up in a third of the time, down in the rest, both ends at rest.
      return { progress: 0.085 * 6.75 * u * (1 - u) * (1 - u), done: u >= 1 };
    });
  }

  begin({ from, to = from, direction, boundary = false, chapter = false }) {
    const reader = this.reader;
    reader.setScrollerLeftInstant(from * reader.spreadWidth);
    this.targetProgress = 0;
    this.state = 'animating';
    this.plan({ from, to, direction, boundary, chapter });
    this.grip = this.leaf.height * THUMB_HEIGHT;
    this.tilt = THUMB_TILT;
    this.render(0);
    this.stage.classList.remove('fading');
    this.stage.classList.add('active');
    native.post('turning', { active: true });
  }

  sweep(duration) {
    this.targetProgress = 1;
    this.run(t => ({ progress: turnEase(t / duration), done: t >= duration }));
  }

  // Steps the turn once a frame until `step` says it's done. A frame that comes
  // late, as the first can, holds the page back rather than skipping ahead.
  run(step) {
    cancelAnimationFrame(this.animFrame);
    this.state = 'animating';
    let elapsed = 0;
    let last = performance.now();
    const tick = now => {
      if (this.state !== 'animating') return;
      elapsed += clamp(now - last, 0, 50);
      last = Math.max(last, now);
      const { progress, tilt, done } = step(elapsed);
      if (tilt !== undefined) this.tilt = tilt;
      if (done) {
        this.render(this.targetProgress);
        this.land();
        return;
      }
      this.render(progress);
      this.animFrame = requestAnimationFrame(tick);
    };
    this.animFrame = requestAnimationFrame(tick);
  }

  land() {
    this.animFrame = 0;
    if (this.targetProgress !== 1) this.hideStage();
    else if (this.chapter) this.landChapter();
    else this.completeTurn();
  }

  // Lands whatever is in the air, on the side it was going to.
  finishNow() {
    if (!this.active) return;
    this.touch = null;
    if (this.targetProgress === 1 && !this.boundary) this.completeTurn();
    else this.hideStage();
  }

  // Drops a turn when the page itself changes: layout, lens, size, closing.
  cancel({ snap = true } = {}) {
    if (this.swapping) return;
    const landing = this.active && this.targetProgress === 1 && !this.boundary;
    const to = this.to;
    this.touch = null;
    this.hideStage();
    if (snap && landing && this.reader.isSpread() && this.reader.article) {
      this.reader.setScrollerLeftInstant(to * this.reader.spreadWidth);
      this.reader.finalizeSpreadTurn();
    }
  }

  completeTurn() {
    const reader = this.reader;
    const live = reader.isSpread() && reader.article;
    if (live) reader.setScrollerLeftInstant(this.to * reader.spreadWidth);
    this.hideStage();
    if (live) reader.finalizeSpreadTurn();
    if (this.dirty) this.markDirty();
  }

  hideStage() {
    cancelAnimationFrame(this.animFrame);
    clearTimeout(this.chapterTimer);
    this.animFrame = 0;
    this.chapterTimer = 0;
    const wasActive = this.active;
    this.state = 'idle';
    this.boundary = false;
    this.chapter = false;
    this.chapterShown = false;
    this.progress = 0;
    this.targetProgress = 0;
    this.stage.classList.remove('active', 'fading');
    if (!wasActive) return;
    native.post('turning', { active: false });
    // Paint the page after this one once the frame that ends the turn is out.
    if (!this.dirty) requestAnimationFrame(() => this.prime());
  }

  snapTo(to, options) {
    const changed = this.reader.snapToSpread(to, options);
    if (changed && reduceMotion.matches) {
      this.reader.scroller.animate([{ opacity: 0.2 }, { opacity: 1 }], { duration: 180, easing: 'ease-out' });
    }
    return changed;
  }

  /* From one chapter to the next */

  // Opens an article through `load`. When it is the chapter this page is
  // turning to, the turn goes on over the swap: the clones hold the old pages
  // and the live article, now the new chapter, is what the page uncovers.
  across(book, load) {
    const turning = this.awaitingChapter && this.reader.book;
    const same = turning && book?.bookID === turning.bookID && book.chapterIndex === turning.chapterIndex + this.direction;
    if (!same) return load();
    this.swapping = true;
    try {
      return load();
    } finally {
      this.swapping = false;
      if (this.reader.isSpread() && this.reader.spreadWidth === this.leaf.stageWidth && innerHeight === this.leaf.height) {
        this.chapterShown = true;
        this.regions.blank = null;
        this.blank.style.clipPath = NOWHERE;
        if (this.progress >= 1) this.landChapter();
      } else {
        this.hideStage();
        this.markDirty();
      }
    }
  }

  landChapter() {
    clearTimeout(this.chapterTimer);
    this.chapterTimer = setTimeout(
      () => {
        if (!this.active) return;
        this.stage.classList.add('fading');
        this.chapterTimer = setTimeout(() => {
          this.hideStage();
          this.markDirty();
        }, CHAPTER_FADE_MS);
      },
      this.chapterShown ? 0 : CHAPTER_WAIT_MS,
    );
  }

  /* The stage */

  // What each region shows. The live article is always the page being read; the
  // clones are the page that comes and the back of the one that goes.
  plan({ from, to, direction, boundary = false, chapter = false }) {
    this.from = from;
    this.to = to;
    this.direction = direction;
    this.boundary = boundary;
    this.chapter = chapter;
    this.chapterShown = false;
    this.prepareStage();
  }

  prepareStage() {
    const { from, to, direction, boundary, chapter } = this;
    const facing = this.reader.pagesPerSpread === 2;
    const stageWidth = this.reader.spreadWidth;
    const width = facing ? stageWidth / 2 : stageWidth;
    // One page has its spine at the left of the screen: going back lays the
    // page before down from there, which is its own turn run backwards.
    const reversed = !facing && direction < 0;
    this.leaf = {
      width,
      height: innerHeight,
      stageWidth,
      spine: facing ? width : 0,
      side: facing ? direction : 1,
      verso: facing,
      reversed,
    };

    const near = reversed ? 'kept' : 'revealed';
    const far = reversed ? 'revealed' : 'kept';
    // A chapter's end holds the page being read itself, as a clone, because the
    // live article under it becomes the next chapter.
    const page = boundary ? (chapter ? from : null) : to;
    const back = facing || reversed ? (boundary ? null : to) : from;
    this.regions = { page: page === null ? null : chapter ? far : near, blank: boundary ? near : null, back };

    this.stage.style.width = `${stageWidth}px`;
    this.stage.style.left = `${this.reader.insets.left || 0}px`;
    // What this turn doesn't show is cut to nothing, or put a screen away.
    if (page === null) this.page.style.clipPath = NOWHERE;
    else this.pageSheet.style.transform = `translate3d(${px(-page * stageWidth)}px, 0, 0)`;
    if (!boundary) this.blank.style.clipPath = NOWHERE;
    this.blank.classList.toggle('boundary', boundary && !chapter);
    if (back === null) this.flapSheet.style.transform = 'translate(0px, -200vh)';
    for (const strip of [this.curl, this.castStrip]) strip.style.height = `${this.stripHeight()}px`;
    for (const sheet of [this.dropSheet, this.edge]) sheet.style.width = `${width}px`;
  }

  stripHeight() {
    return Math.ceil(2 * Math.hypot(this.leaf.width, this.leaf.height));
  }

  render(rawProgress) {
    const p = clamp(rawProgress, 0, 1);
    this.progress = p;
    const { leaf, regions } = this;
    const lift = leaf.reversed ? 1 - p : p;
    const frame = curlFrame({ ...leaf, lift, tilt: this.tilt, grip: this.grip });
    this.frame = frame;

    if (regions.page) this.page.style.clipPath = polygon(frame[regions.page]);
    if (regions.blank) this.blank.style.clipPath = polygon(frame[regions.blank]);
    this.cast.style.clipPath = polygon(frame.revealed);
    this.drop.style.clipPath = polygon(frame.kept);
    this.flap.style.clipPath = polygon(frame.flap);
    if (regions.back !== null) {
      this.flapSheet.style.transform = `${matrix(frame.back)} translate(${px(-regions.back * leaf.stageWidth)}px, 0px)`;
    }
    const outline = `${matrix(frame.mirror)} translate(${px(leaf.side > 0 ? leaf.spine : leaf.spine - leaf.width)}px, 0px)`;
    this.dropSheet.style.transform = outline;
    this.edge.style.transform = outline;

    // The roll is fullest in mid-air, and never wider than the paper lifted.
    const air = Math.sin(Math.PI * lift);
    const left = 1 - lift;
    const roll = Math.min(frame.depth * 0.9, clamp(leaf.width * 0.36, 120, 220) * (0.4 + 0.6 * air));
    const reach = Math.min(frame.depth * 1.1, leaf.width * (0.1 + 0.26 * air));
    this.layStrip(this.curl, frame, -1, roll);
    this.layStrip(this.castStrip, frame, 1, reach);

    // Facing pages meet: the light goes out of the paper as it lies down.
    const lying = leaf.verso ? smoothstep(0, 0.2, left) : smoothstep(0, 0.03, left);
    this.curl.style.opacity = px(smoothstep(0, 0.05, lift) * lying);
    this.castStrip.style.opacity = px(smoothstep(0, 0.05, lift) * smoothstep(0, 0.14, left));
    this.dropSheet.style.opacity = px(smoothstep(0, 0.07, lift) * smoothstep(0, 0.16, left));
    this.edge.style.opacity = px(smoothstep(0, 0.02, lift) * lying);
    this.tintLayer.style.opacity = px(leaf.verso ? lying : 1);
  }

  // Lays a strip of light along the fold, `length` deep on one side of it. It
  // starts a little past the fold, where the regions' own edges cut it off.
  layStrip(strip, { normal, middle }, sign, length) {
    const { leaf } = this;
    const x = normal.x * sign;
    const y = normal.y * sign;
    const half = this.stripHeight() / 2;
    const scale = (length + TUCK_PX) / STRIP_PX;
    const left = leaf.spine + leaf.side * middle - x * TUCK_PX;
    const top = leaf.height / 2 - y * TUCK_PX;
    strip.style.transform = matrix([x * scale, y * scale, -y, x, left + y * half, top - x * half]);
  }

  /* Touch */

  onTouchStart(event) {
    const reader = this.reader;
    if (!reader.isSpread() || !reader.article) return;
    if (event.touches.length !== 1) {
      if (this.touch?.committed) this.onTouchCancel();
      this.touch = null;
      return;
    }
    // A new touch's tap is its own, however soon after a drag.
    this.suppressClickUntil = 0;
    this.touch = null;
    if (hasActiveSelection()) return;
    const target = event.target;
    if (target instanceof Element && target.closest('.highlight-bar, input, select, textarea')) return;

    const t = event.touches[0];
    this.touch = {
      id: t.identifier,
      startX: t.clientX,
      startY: t.clientY,
      target,
      committed: false,
      rejected: false,
      dir: 0,
      samples: [{ x: t.clientX, t: performance.now(), p: 0, tilt: 0 }],
    };
  }

  onTouchMove(event) {
    const g = this.touch;
    if (!g || g.rejected) return;
    if (!this.reader.isSpread() || !this.reader.article || event.touches.length !== 1) {
      this.onTouchCancel();
      return;
    }
    const t = findTouch(event.touches, g.id);
    if (!t) return;

    if (!g.committed) {
      const dx = t.clientX - g.startX;
      const dy = t.clientY - g.startY;
      if (hasActiveSelection()) {
        g.rejected = true;
        return;
      }
      if (Math.hypot(dx, dy) < DRAG_SLOP_PX) return;
      if (Math.abs(dy) > Math.abs(dx) * 0.9 || canInnerHorizontalScroll(g.target, this.reader.scroller, dx)) {
        g.rejected = true;
        return;
      }
      this.grab(g, t, dx < 0 ? 1 : -1);
    }

    event.preventDefault();
    const now = performance.now();
    const { progress, tilt } = this.follow(g, t.clientX, t.clientY);
    g.samples.push({ x: t.clientX, t: now, p: progress, tilt });
    while (g.samples.length > 2 && now - g.samples[0].t > 90) g.samples.shift();

    this.progress = progress;
    this.tilt = tilt;
    if (g.drawn) this.render(progress);
  }

  // The touch becomes a turn, from where the finger is now, so the page starts
  // to move from rest.
  grab(g, t, dir) {
    const reader = this.reader;
    if (this.active) this.finishNow();
    this.touch = g;
    const from = reader.spread;
    const next = from + dir;
    const boundary = next < 0 || next >= reader.spreads;
    const chapter = boundary && Boolean(dir > 0 ? reader.book?.nextChapter : reader.book?.prevChapter);
    g.committed = true;
    g.dir = dir;
    g.boundary = boundary;
    g.chapter = chapter;
    g.startX = t.clientX;
    g.startY = t.clientY;
    g.drawn = !reduceMotion.matches && this.canAnimate() && this.ensureFresh();
    reader.highlighter?.hide();

    const turn = { from, to: boundary ? from : next, direction: dir, boundary, chapter };
    if (g.drawn) this.begin(turn);
    else this.plan(turn);
    this.state = 'dragging';
    this.grip = clamp(t.clientY, 0, this.leaf.height);
  }

  // Where the page is for a finger at (x, y).
  //
  // Forward, the page's edge comes to the fingertip within the first stretch
  // of the drag and stays under it. Back on one page, where that edge is off
  // the screen, it is the roll itself that the finger brings in.
  //
  // A finger that starts beside the page, over the status bar or the Dynamic
  // Island, is ahead of what it holds. The page sets off with it all the same,
  // slower, and the finger catches it up.
  follow(g, x, y) {
    const { width, stageWidth, spine, side, reversed } = this.leaf;
    const across = clientX => side * (clientX - (this.reader.insets.left || 0) - spine);
    const start = across(g.startX);
    const at = across(x);
    const travel = Math.max(0, (g.startX - x) * g.dir);

    if (g.boundary && !g.chapter) {
      // Elastic: ever less page for the same pull.
      return { progress: 0.115 * (1 - Math.exp(-travel / (stageWidth * 0.3))), tilt: this.lean(g, y, 0.1) };
    }
    // How far what the finger holds is from it still. Below zero the stretch has
    // to be longer than the gap, or the page would first move the wrong way.
    const left = (gap, most) => gap * Math.exp(-travel / (gap < 0 ? Math.max(36, -gap * 1.6) : clamp(gap * 0.6, 36, most)));
    let progress;
    if (reversed) progress = (at - left(start, 180)) / width;
    else progress = (width - at - left(width - start, 320)) / (2 * width);
    progress = travel > 0 ? clamp(progress, 0, 1) : 0;
    return { progress, tilt: this.lean(g, y, reversed ? 1 - progress : progress) };
  }

  // How the finger tilts the fold: a corner peels from that corner, the middle
  // of the edge comes straight across, and moving up or down swings it.
  lean(g, y, lift) {
    const { width, height } = this.leaf;
    const from = (2 * this.grip) / height - 1;
    const corner = 0.36 * Math.sign(from) * smoothstep(0.14, 0.82, Math.abs(from));
    return corner - (y - g.startY) / (2 * width * lift + 0.14 * width);
  }

  onTouchEnd(event) {
    const g = this.touch;
    if (!g) return;
    if (g.committed && event.changedTouches && !findTouch(event.changedTouches, g.id)) return;
    this.touch = null;
    if (!g.committed || this.state !== 'dragging') return;

    const now = performance.now();
    this.suppressClickUntil = now + 360;
    const speed = releaseSpeed(g.samples, now);
    const flick = -speed.x * g.dir;
    const coming = this.progress + speed.p * COAST_MS;
    const enough = this.leaf.verso ? 0.27 : this.leaf.reversed ? 0.32 : 0.22;
    const commit = flick > FLICK_VELOCITY || (coming >= enough && flick > -0.2);

    if (g.boundary && !(g.chapter && commit)) {
      if (!g.chapter && this.progress > 0.02) native.post('haptic', { style: 'light' });
      this.release(g, 0, speed);
      return;
    }
    if (g.chapter) {
      this.release(g, 1, speed);
      this.reader.chapterBoundary(g.dir, 'turn');
      return;
    }
    if (!g.drawn) {
      const to = this.to;
      this.hideStage();
      if (commit) this.snapTo(to, { user: true, haptic: true });
      return;
    }
    if (commit) this.reader.commitSpreadState(this.to, { user: true, haptic: true, deferAnchor: true });
    this.release(g, commit ? 1 : 0, speed);
  }

  onTouchCancel() {
    const g = this.touch;
    this.touch = null;
    if (!g?.committed || this.state !== 'dragging') return;
    this.suppressClickUntil = performance.now() + 260;
    this.release(g, 0, { x: 0, p: 0, tilt: 0 });
  }

  // Lets the page go, at the speed the finger gave it. Its place and its lean
  // settle on springs of one rate, so they come to rest together.
  release(g, target, speed) {
    if (!g.drawn) {
      this.hideStage();
      return;
    }
    this.targetProgress = target;
    const rate = target ? COMMIT_RATE : RETURN_RATE;
    const progress = settle({ from: this.progress, to: target, velocity: speed.p, rate });
    const tilt = settle({ from: this.tilt, to: target ? 0 : this.tilt, velocity: clamp(speed.tilt, -0.003, 0.003), rate });
    // A third of a pixel from rest is at rest.
    const rest = 0.35 / (2 * this.leaf.width);
    this.run(t => {
      const at = progress(t);
      return { progress: at, tilt: tilt(t), done: t > 1200 || (t > 60 && Math.abs(at - target) < rest) };
    });
  }

  /* Trackpad and mouse wheel: one gesture, one page */

  onWheel(event) {
    const reader = this.reader;
    if (!reader.isSpread() || !reader.article) return;
    if (event.ctrlKey) return;
    // The highlighter's note scrolls its own words.
    if (event.target instanceof Element && event.target.closest('.highlight-bar')) return;

    const unit = event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? 120 : 1;
    const dx = event.deltaX * unit;
    const dy = event.deltaY * unit;
    if (Math.abs(dx) < 0.5 && Math.abs(dy) < 0.5) return;

    // Code, tables and cards scroll sideways themselves.
    if (Math.abs(dx) >= Math.abs(dy) && canInnerHorizontalScroll(event.target, reader.scroller, -dx)) return;

    event.preventDefault();

    const dominant = Math.abs(dx) >= Math.abs(dy) ? dx : dy;
    const dir = dominant > 0 ? 1 : -1;
    const now = performance.now();

    if (now - this.wheelLastAt > WHEEL_RESET_MS || (this.wheelLastDir && dir !== this.wheelLastDir)) {
      this.wheelAccum = 0;
    }
    this.wheelLastAt = now;
    this.wheelLastDir = dir;

    // The rest of a trackpad swipe's inertia.
    if (now < this.wheelLockUntil) return;

    this.wheelAccum += dominant;
    if (Math.abs(this.wheelAccum) >= WHEEL_THRESHOLD) {
      const step = this.wheelAccum > 0 ? 1 : -1;
      this.wheelAccum = 0;
      this.wheelLockUntil = now + WHEEL_COOLDOWN_MS;
      reader.turnPage(step);
    }
  }
}

function sanitizeClone(doc) {
  doc.classList.remove('nudge-left', 'nudge-right');
  for (const video of doc.querySelectorAll('video')) {
    video.removeAttribute('autoplay');
    video.muted = true;
    video.pause?.();
  }
  return doc;
}

function findTouch(list, id) {
  for (let i = 0; i < list.length; i++) {
    if (list[i].identifier === id) return list[i];
  }
  return null;
}

// The finger's speed as it left, per ms, and the page's own: how fast it was
// turning and leaning on screen.
function releaseSpeed(samples, now) {
  const still = { x: 0, p: 0, tilt: 0 };
  const last = samples[samples.length - 1];
  const first = samples[0];
  // A finger that paused before it lifted has let go of a page at rest.
  if (samples.length < 2 || now - last.t > 75) return still;
  const dt = now - first.t;
  if (dt < 4) return still;
  return { x: (last.x - first.x) / dt, p: (last.p - first.p) / dt, tilt: (last.tilt - first.tilt) / dt };
}

function hasActiveSelection() {
  const selection = getSelection();
  return Boolean(selection && !selection.isCollapsed && selection.toString().length > 0);
}

function canInnerHorizontalScroll(target, scroller, dragDx) {
  let el = target instanceof Element ? target : null;
  while (el && el !== scroller) {
    if (el.matches('pre, .table-wrap, .carousel-track')) {
      const maxScroll = el.scrollWidth - el.clientWidth;
      if (maxScroll > 2) {
        // Dragging finger left (dragDx < 0) scrolls inner content right (scrollLeft increases).
        if (dragDx < 0 && el.scrollLeft < maxScroll - 1) return true;
        if (dragDx > 0 && el.scrollLeft > 1) return true;
      }
    }
    el = el.parentElement;
  }
  return false;
}
