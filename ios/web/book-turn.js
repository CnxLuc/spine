// Physical book page-turn stage for Spine's two-page Book Spread mode on
// iPhone Duo and iPad. Replaces flat horizontal scrolling across the hinge
// with a 3D paper leaf pivoting directly around the center spine, supporting
// 1:1 finger-tracked dragging, velocity-preserving flicks, boundary cover-peek
// resistance, edge taps, keyboard shortcuts, and discrete trackpad/wheel turns.
import * as native from './native.js';

const reduceMotion = matchMedia('(prefers-reduced-motion: reduce)');

// Minimum horizontal finger travel before committing to a page turn so taps,
// long-press text selection, and vertical gestures are never disrupted.
const DRAG_SLOP_PX = 8;
// Velocity threshold (px/ms) in the turn direction for a crisp thumb flick.
const FLICK_VELOCITY = 0.32;
// Progress threshold when releasing gently without a flick.
const COMMIT_PROGRESS = 0.34;
// Programmatic page turn duration (edge tap, keyboard, trackpad wheel).
const TURN_DURATION_MS = 340;
// Discrete wheel/trackpad accumulation threshold and inertia cooldown.
const WHEEL_THRESHOLD = 42;
const WHEEL_COOLDOWN_MS = 420;
const WHEEL_RESET_MS = 160;

const clamp = (value, min, max) => Math.max(min, Math.min(max, value));

// C1-continuous paper swing: brisk lift off the page, lively sweep across the
// center spine at t = 0.42, and an air-cushioned landing onto the facing side.
function bookEase(t) {
  const u = clamp(t, 0, 1);
  if (u < 0.42) return 0.5 * Math.pow(u / 0.42, 1.55);
  return 1 - 0.5 * Math.pow((1 - u) / 0.58, 2.14);
}

// Monotonic cubic Hermite curve from p0 (with release velocity v0 in progress/ms)
// to targetP with zero landing velocity, preserving finger momentum on release.
function hermite(u, p0, p1, m0) {
  const u2 = u * u;
  const u3 = u2 * u;
  return (2 * u3 - 3 * u2 + 1) * p0 + (u3 - 2 * u2 + u) * m0 + (-2 * u3 + 3 * u2) * p1;
}

const SHADOW_CSS = `
:host {
  position: fixed !important;
  inset: 0 !important;
  width: 100vw !important;
  height: 100vh !important;
  margin: 0 !important;
  padding: 0 !important;
  pointer-events: none !important;
  z-index: 20 !important;
  visibility: hidden !important;
  opacity: 0 !important;
  overflow: hidden !important;
  contain: layout style !important;
}
:host(.active) {
  visibility: visible !important;
  opacity: 1 !important;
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
  --book-shadow-rgb: 31 30 29;
  --book-sheen-rgb: 255 255 255;
  --book-edge: rgb(31 30 29 / 0.14);
  --book-under-max: 0.22;
  --book-leaf-shade-max: 0.11;
  --book-leaf-sheen-max: 0;
  --book-spine-max: 0.11;
  --book-fold-a: rgb(31 30 29 / 0.085);
  --book-fold-line: rgb(31 30 29 / 0.12);
}
.spine.book-root[data-theme='white'] {
  --book-shadow-rgb: 27 27 26;
  --book-edge: rgb(27 27 26 / 0.13);
  --book-under-max: 0.19;
  --book-leaf-shade-max: 0.095;
}
.spine.book-root[data-theme='sepia'] {
  --book-shadow-rgb: 58 45 32;
  --book-edge: rgb(58 45 32 / 0.18);
  --book-under-max: 0.25;
  --book-leaf-shade-max: 0.125;
  --book-spine-max: 0.13;
  --book-fold-a: rgb(58 45 32 / 0.1);
  --book-fold-line: rgb(58 45 32 / 0.14);
}
.spine.book-root[data-theme='dusk'] {
  --book-shadow-rgb: 0 0 0;
  --book-sheen-rgb: 239 237 229;
  --book-edge: rgb(239 237 229 / 0.15);
  --book-under-max: 0.42;
  --book-leaf-shade-max: 0.18;
  --book-leaf-sheen-max: 0.04;
  --book-spine-max: 0.26;
  --book-fold-a: rgb(0 0 0 / 0.28);
  --book-fold-line: rgb(239 237 229 / 0.08);
}
.spine.book-root[data-theme='night'] {
  --book-shadow-rgb: 0 0 0;
  --book-sheen-rgb: 219 217 210;
  --book-edge: rgb(219 217 210 / 0.18);
  --book-under-max: 0.28;
  --book-leaf-shade-max: 0;
  --book-leaf-sheen-max: 0.065;
  --book-spine-max: 0.18;
  --book-fold-a: rgb(0 0 0 / 0);
  --book-fold-line: rgb(219 217 210 / 0.12);
}
.book-stage {
  position: fixed;
  top: 0;
  bottom: 0;
  left: var(--left-inset, 0px);
  width: var(--spread-w, 100vw);
  overflow: hidden;
  pointer-events: none;
}
.book-perspective {
  position: absolute;
  inset: 0;
  z-index: 4;
  perspective: 2150px;
  -webkit-perspective: 2150px;
  perspective-origin: 50% 50%;
  -webkit-perspective-origin: 50% 50%;
  pointer-events: none;
}
.book-stage .doc,
.book-stage .doc * {
  animation: none !important;
  transition: none !important;
}
.book-static-shadow {
  position: absolute;
  top: 0;
  bottom: 0;
  z-index: 1;
  pointer-events: none;
  opacity: 0;
}
.book-static-shadow-fill {
  position: absolute;
  inset: 0;
}
.book-under {
  position: absolute;
  top: 0;
  bottom: 0;
  z-index: 2;
  overflow: hidden;
  background: var(--bg);
}
.book-under.boundary {
  background: color-mix(in srgb, var(--bg) 93%, var(--ink));
}
.spine.book-root[data-theme='dusk'] .book-under.boundary,
.spine.book-root[data-theme='night'] .book-under.boundary {
  background: color-mix(in srgb, var(--bg) 94%, var(--ink));
}
.book-under-shadow {
  position: absolute;
  inset: 0;
  z-index: 3;
  pointer-events: none;
  opacity: 0;
}
.book-leaf {
  position: absolute;
  top: 0;
  bottom: 0;
  z-index: 4;
  overflow: hidden;
  background: var(--bg);
  will-change: transform;
  transform: translateZ(0);
}
.book-sheet {
  position: absolute;
  top: 0;
  left: 0;
  width: var(--spread-w, 100vw);
  height: 100%;
  will-change: transform;
}
.book-leaf-shade,
.book-leaf-spine,
.book-leaf-edge {
  position: absolute;
  top: 0;
  bottom: 0;
  pointer-events: none;
}
.book-leaf-shade {
  inset: 0;
  z-index: 2;
  opacity: 0;
}
.book-leaf-spine {
  width: 34px;
  z-index: 3;
  opacity: 0;
}
.book-leaf-edge {
  width: 1px;
  z-index: 4;
  background: var(--book-edge);
  opacity: 0;
}
.book-center-fold {
  position: absolute;
  top: 0;
  bottom: 0;
  left: 50%;
  width: 28px;
  margin-left: -14px;
  z-index: 5;
  pointer-events: none;
  opacity: 0;
  background:
    linear-gradient(
      to right,
      transparent 0%,
      color-mix(in srgb, var(--book-fold-a) 30%, transparent) 36%,
      var(--book-fold-a) 50%,
      color-mix(in srgb, var(--book-fold-a) 30%, transparent) 64%,
      transparent 100%
    );
}
.book-center-fold::after {
  content: '';
  position: absolute;
  top: 0;
  bottom: 0;
  left: 50%;
  width: 1px;
  margin-left: -0.5px;
  background: var(--book-fold-line);
}
`;

export class BookTurn {
  constructor(reader) {
    this.reader = reader;
    this.host = null;
    this.shadow = null;
    this.bookRoot = null;
    this.stage = null;
    this.perspectiveBox = null;
    this.staticShadow = null;
    this.staticShadowFill = null;
    this.under = null;
    this.underSheet = null;
    this.underShadow = null;
    this.leaf = null;
    this.leafSheet = null;
    this.leafShade = null;
    this.leafSpine = null;
    this.leafEdge = null;
    this.centerFold = null;

    this.stylesReady = false;
    this.dirty = true;
    this.hasClones = false;
    this.prewarmTimer = 0;
    this.observer = null;
    this.observedEl = null;

    // Active turn state: 'idle' | 'dragging' | 'animating'
    this.state = 'idle';
    this.from = 0;
    this.to = 0;
    this.direction = 1;
    this.boundary = false;
    this.progress = 0;
    this.targetProgress = 0;
    this.committedEarly = false;
    this.animFrame = 0;
    this.suppressClickUntil = 0;

    // Touch gesture tracking
    this.touch = null;
    // Wheel/trackpad tracking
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

  shouldSuppressClick() {
    return performance.now() < this.suppressClickUntil;
  }

  canAnimate() {
    return Boolean(this.stylesReady && this.reader.isSpread() && this.reader.article && this.reader.spreadWidth > 0);
  }

  ensureHost() {
    if (this.host) return;
    const host = document.createElement('div');
    host.className = 'book-turn-host';
    host.setAttribute('aria-hidden', 'true');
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

    const bookRoot = document.createElement('div');
    bookRoot.className = 'spine book-root';

    const stage = document.createElement('div');
    stage.className = 'book-stage';

    const perspectiveBox = document.createElement('div');
    perspectiveBox.className = 'book-perspective';

    const staticShadow = document.createElement('div');
    staticShadow.className = 'book-static-shadow';
    const staticShadowFill = document.createElement('div');
    staticShadowFill.className = 'book-static-shadow-fill';
    staticShadow.append(staticShadowFill);

    const under = document.createElement('div');
    under.className = 'book-under';
    const underSheet = document.createElement('div');
    underSheet.className = 'book-sheet';
    const underShadow = document.createElement('div');
    underShadow.className = 'book-under-shadow';
    under.append(underSheet, underShadow);

    const leaf = document.createElement('div');
    leaf.className = 'book-leaf';
    const leafSheet = document.createElement('div');
    leafSheet.className = 'book-sheet';
    const leafShade = document.createElement('div');
    leafShade.className = 'book-leaf-shade';
    const leafSpine = document.createElement('div');
    leafSpine.className = 'book-leaf-spine';
    const leafEdge = document.createElement('div');
    leafEdge.className = 'book-leaf-edge';
    leaf.append(leafSheet, leafShade, leafSpine, leafEdge);

    const fold = document.createElement('div');
    fold.className = 'book-center-fold';

    perspectiveBox.append(leaf);
    stage.append(staticShadow, under, perspectiveBox, fold);
    bookRoot.append(stage);
    shadow.append(link, style, bookRoot);
    document.body.append(host);

    this.host = host;
    this.shadow = shadow;
    this.bookRoot = bookRoot;
    this.stage = stage;
    this.perspectiveBox = perspectiveBox;
    this.staticShadow = staticShadow;
    this.staticShadowFill = staticShadowFill;
    this.under = under;
    this.underSheet = underSheet;
    this.underShadow = underShadow;
    this.leaf = leaf;
    this.leafSheet = leafSheet;
    this.leafShade = leafShade;
    this.leafSpine = leafSpine;
    this.leafEdge = leafEdge;
    this.centerFold = fold;
  }

  bindEvents() {
    const scroller = this.reader.scroller;
    scroller.addEventListener('touchstart', event => this.onTouchStart(event), { passive: true });
    scroller.addEventListener('touchmove', event => this.onTouchMove(event), { passive: false });
    scroller.addEventListener('touchend', event => this.onTouchEnd(event), { passive: true });
    scroller.addEventListener('touchcancel', () => this.onTouchCancel(), { passive: true });
    scroller.addEventListener('wheel', event => this.onWheel(event), { passive: false });
    document.addEventListener('selectionchange', () => {
      if (this.touch && !this.touch.committed && hasActiveSelection()) {
        this.touch.rejected = true;
      }
    });
  }

  /* Mirror lifecycle & pre-warming */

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
    // Debounce pre-warming so bursts (streaming keys, appearance drags, resize)
    // coalesce into a single idle clone, keeping subsequent turns sub-millisecond.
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
    const underClone = sanitizeClone(doc.cloneNode(true));
    const leafClone = sanitizeClone(doc.cloneNode(true));
    this.underSheet.replaceChildren(underClone);
    this.leafSheet.replaceChildren(leafClone);
    this.hasClones = true;
    this.dirty = false;
    return true;
  }

  ensureFresh() {
    this.syncHostAttrs();
    if (this.dirty || !this.hasClones) {
      return this.rebuildClones();
    }
    return true;
  }

  clear() {
    this.cancel({ snap: false });
    clearTimeout(this.prewarmTimer);
    this.prewarmTimer = 0;
    this.disconnectObserver();
    this.underSheet?.replaceChildren();
    this.leafSheet?.replaceChildren();
    this.hasClones = false;
    this.dirty = true;
    this.touch = null;
    this.wheelAccum = 0;
  }

  /* Turning pages */

  // Starts a programmatic page turn (edge tap, keyboard, trackpad wheel, or bridge).
  animateTo(target, { user = true, haptic = false } = {}) {
    const reader = this.reader;
    if (!reader.isSpread() || !reader.article) return false;
    // Finish any in-flight turn immediately so rapid taps/flicks chain cleanly.
    if (this.active) this.finishNow();

    const from = reader.spread;
    const clamped = clamp(Math.round(target), 0, Math.max(0, reader.spreads - 1));
    if (clamped === from) return false;

    const dir = clamped > from ? 1 : -1;
    if (reduceMotion.matches || !this.canAnimate()) {
      return reader.snapToSpread(clamped, { user, haptic });
    }

    if (!this.ensureFresh()) {
      return reader.snapToSpread(clamped, { user, haptic });
    }

    // Align live scroller strictly to `from` before overlaying the stage.
    reader.setScrollerLeftInstant(from * reader.spreadWidth);

    this.from = from;
    this.to = clamped;
    this.direction = dir;
    this.boundary = false;
    this.progress = 0;
    this.targetProgress = 1;
    this.committedEarly = true;
    this.state = 'animating';

    // Commit logical state immediately so folio/title/haptics are monotonic and instant.
    reader.commitSpreadState(clamped, { user, haptic, deferAnchor: true });

    this.prepareStage();
    this.render(0);
    this.host.classList.add('active');

    const startTime = performance.now();
    const tick = now => {
      if (this.state !== 'animating') return;
      const t = clamp((now - startTime) / TURN_DURATION_MS, 0, 1);
      const p = bookEase(t);
      this.progress = p;
      this.render(p);
      if (t >= 1) {
        this.completeTurn();
      } else {
        this.animFrame = requestAnimationFrame(tick);
      }
    };
    this.animFrame = requestAnimationFrame(tick);
    return true;
  }

  // Subtle physical cover-peek when trying to turn past page 1 or the last page.
  peekBoundary(dir) {
    const reader = this.reader;
    if (!reader.isSpread() || !reader.article) return;
    if (this.active) this.finishNow();
    if (reduceMotion.matches || !this.canAnimate() || !this.ensureFresh()) {
      reader.nudgeBoundary(dir);
      return;
    }

    const from = reader.spread;
    reader.setScrollerLeftInstant(from * reader.spreadWidth);

    this.from = from;
    this.to = from;
    this.direction = dir > 0 ? 1 : -1;
    this.boundary = true;
    this.progress = 0;
    this.targetProgress = 0;
    this.committedEarly = false;
    this.state = 'animating';

    this.prepareStage();
    this.render(0);
    this.host.classList.add('active');

    const startTime = performance.now();
    const duration = 260;
    const peak = 0.085;
    const tick = now => {
      if (this.state !== 'animating') return;
      const t = clamp((now - startTime) / duration, 0, 1);
      const p = peak * Math.sin(Math.PI * t) * Math.pow(1 - t * 0.35, 0.7);
      this.progress = p;
      this.render(p);
      if (t >= 1) {
        this.hideStage();
      } else {
        this.animFrame = requestAnimationFrame(tick);
      }
    };
    this.animFrame = requestAnimationFrame(tick);
  }

  // Finishes any in-flight turn synchronously on its intended side (`to` if
  // committing, `from` if cancelling/peeking) before another action runs.
  finishNow() {
    if (!this.active) return;
    cancelAnimationFrame(this.animFrame);
    this.animFrame = 0;
    if (this.targetProgress === 1 && !this.boundary) {
      this.completeTurn();
    } else {
      this.hideStage();
    }
  }

  // Aborts any active turn/drag without advancing (used by layout/lens/close).
  cancel({ snap = true } = {}) {
    cancelAnimationFrame(this.animFrame);
    this.animFrame = 0;
    const wasCommitting = this.active && this.targetProgress === 1 && !this.boundary;
    const dest = this.to;
    this.touch = null;
    this.hideStage();
    if (snap && wasCommitting && this.reader.isSpread() && this.reader.article) {
      this.reader.setScrollerLeftInstant(dest * this.reader.spreadWidth);
      this.reader.finalizeSpreadTurn();
    }
  }

  completeTurn() {
    cancelAnimationFrame(this.animFrame);
    this.animFrame = 0;
    const reader = this.reader;
    const dest = this.to;
    if (reader.isSpread() && reader.article) {
      reader.setScrollerLeftInstant(dest * reader.spreadWidth);
    }
    this.hideStage();
    if (reader.isSpread() && reader.article) {
      reader.finalizeSpreadTurn();
    }
    if (this.dirty) this.markDirty();
  }

  hideStage() {
    cancelAnimationFrame(this.animFrame);
    this.animFrame = 0;
    this.state = 'idle';
    this.boundary = false;
    this.committedEarly = false;
    this.progress = 0;
    this.targetProgress = 0;
    this.host?.classList.remove('active');
    if (this.underShadow) this.underShadow.style.opacity = '0';
    if (this.staticShadow) this.staticShadow.style.opacity = '0';
    if (this.centerFold) this.centerFold.style.opacity = '0';
  }

  /* Interactive 3D Stage Geometry & Theme-Aware Paper Lighting */

  prepareStage() {
    const W = this.reader.spreadWidth;
    const H = W / 2;
    const dir = this.direction;
    const persp = `${Math.round(W * 2.15)}px`;

    this.stage.style.width = `${W}px`;
    this.stage.style.left = `${this.reader.insets.left || 0}px`;
    this.perspectiveBox.style.perspective = persp;
    this.perspectiveBox.style.webkitPerspective = persp;

    // Underneath revealed half sits on the side the turning leaf lifts from.
    const underOnRight = dir > 0;
    this.under.style.left = underOnRight ? `${H}px` : '0px';
    this.under.style.width = `${H}px`;
    this.under.classList.toggle('boundary', this.boundary);

    if (this.boundary) {
      this.underSheet.style.visibility = 'hidden';
    } else {
      this.underSheet.style.visibility = 'visible';
      const underOffset = this.to * W + (underOnRight ? H : 0);
      this.underSheet.style.transform = `translate3d(${-underOffset}px, 0, 0)`;
    }

    // Cast shadow container over the stationary live half (opposite side of spine).
    this.staticShadow.style.left = underOnRight ? '0px' : `${H}px`;
    this.staticShadow.style.width = `${H}px`;

    this.leaf.style.width = `${H}px`;
  }

  render(rawProgress) {
    const p = clamp(rawProgress, 0, 1);
    const W = this.reader.spreadWidth;
    const H = W / 2;
    const dir = this.direction;
    const firstHalf = p <= 0.5;
    const leafOnRight = (dir > 0) === firstHalf;

    // Position the turning leaf on its active side of the spine and pivot at the hinge.
    this.leaf.style.left = leafOnRight ? `${H}px` : '0px';
    this.leaf.style.transformOrigin = leafOnRight ? '0% 50%' : '100% 50%';

    const angle = firstHalf ? -dir * 180 * p : dir * 180 * (1 - p);
    this.leaf.style.transform = `rotateY(${angle.toFixed(3)}deg)`;

    // The next chapter has no DOM yet. Leave the reverse side blank instead
    // of mirroring the current chapter's opposite page during a long drag.
    this.leafSheet.style.visibility = this.boundary && !firstHalf ? 'hidden' : 'visible';
    const leafOffset = firstHalf
      ? this.from * W + (dir > 0 ? H : 0)
      : this.to * W + (dir > 0 ? 0 : H);
    this.leafSheet.style.transform = `translate3d(${-leafOffset}px, 0, 0)`;

    // Leaf paper shading, binding curvature, and crisp free outer edge.
    const lift = Math.sin(Math.PI * p); // 0 flat -> 1 vertical at spine
    const curve = Math.pow(lift, 1.15);

    this.leafShade.style.background = leafOnRight
      ? `linear-gradient(to right,
          rgb(var(--book-shadow-rgb) / calc(var(--book-leaf-shade-max) * 0.95)) 0%,
          rgb(var(--book-shadow-rgb) / calc(var(--book-leaf-shade-max) * 0.38)) 54%,
          rgb(var(--book-sheen-rgb) / calc(var(--book-leaf-sheen-max) * 1.1)) 92%,
          rgb(var(--book-sheen-rgb) / calc(var(--book-leaf-sheen-max) * 0.7)) 100%)`
      : `linear-gradient(to left,
          rgb(var(--book-shadow-rgb) / calc(var(--book-leaf-shade-max) * 0.95)) 0%,
          rgb(var(--book-shadow-rgb) / calc(var(--book-leaf-shade-max) * 0.38)) 54%,
          rgb(var(--book-sheen-rgb) / calc(var(--book-leaf-sheen-max) * 1.1)) 92%,
          rgb(var(--book-sheen-rgb) / calc(var(--book-leaf-sheen-max) * 0.7)) 100%)`;
    this.leafShade.style.opacity = String(clamp(curve, 0, 1).toFixed(3));

    this.leafSpine.style.left = leafOnRight ? '0px' : 'auto';
    this.leafSpine.style.right = leafOnRight ? 'auto' : '0px';
    this.leafSpine.style.background = leafOnRight
      ? 'linear-gradient(to right, rgb(var(--book-shadow-rgb) / var(--book-spine-max)) 0%, transparent 100%)'
      : 'linear-gradient(to left, rgb(var(--book-shadow-rgb) / var(--book-spine-max)) 0%, transparent 100%)';
    this.leafSpine.style.opacity = String(clamp(lift * 1.15, 0, 1).toFixed(3));

    this.leafEdge.style.left = leafOnRight ? 'auto' : '0px';
    this.leafEdge.style.right = leafOnRight ? '0px' : 'auto';
    this.leafEdge.style.opacity = String(clamp(lift * 2.4, 0, 1).toFixed(3));
    if (this.centerFold) this.centerFold.style.opacity = String(clamp(lift, 0, 1).toFixed(3));

    // Soft cast shadow tracking the lifted leaf's outer edge with a gentle
    // feathered penumbra falling onto the exposed page right beside the edge.
    const underOnRight = dir > 0;
    if (firstHalf) {
      const theta = Math.PI * p;
      const cosT = Math.cos(theta);
      const sinT = Math.sin(theta);
      const edgePct = clamp(cosT * 100, 0, 100);
      const penumbra = 10 + 18 * sinT;
      const endPct = clamp(edgePct + penumbra, 0, 100);
      const gradDir = underOnRight ? 'to right' : 'to left';
      this.underShadow.style.background = `linear-gradient(${gradDir},
        rgb(var(--book-shadow-rgb) / 0.48) 0%,
        rgb(var(--book-shadow-rgb) / 0.88) ${edgePct.toFixed(1)}%,
        rgb(var(--book-shadow-rgb) / 0.28) ${clamp(edgePct + penumbra * 0.36, 0, 100).toFixed(1)}%,
        transparent ${endPct.toFixed(1)}%)`;
      const alpha = (0.4 + 0.6 * cosT) * clamp(p / 0.04, 0, 1) * clamp((0.5 - p) / 0.06, 0, 1);
      this.underShadow.style.opacity = `calc(var(--book-under-max) * ${alpha.toFixed(3)})`;
      this.staticShadow.style.opacity = '0';
    } else {
      const phi = Math.PI * (1 - p);
      const cosP = Math.cos(phi);
      const sinP = Math.sin(phi);
      const edgePct = clamp(cosP * 100, 0, 100);
      const penumbra = 10 + 18 * sinP;
      const endPct = clamp(edgePct + penumbra, 0, 100);
      const gradDir = underOnRight ? 'to left' : 'to right';
      this.staticShadowFill.style.background = `linear-gradient(${gradDir},
        rgb(var(--book-shadow-rgb) / 0.48) 0%,
        rgb(var(--book-shadow-rgb) / 0.88) ${edgePct.toFixed(1)}%,
        rgb(var(--book-shadow-rgb) / 0.28) ${clamp(edgePct + penumbra * 0.36, 0, 100).toFixed(1)}%,
        transparent ${endPct.toFixed(1)}%)`;
      const alpha = (0.4 + 0.6 * cosP) * clamp((p - 0.5) / 0.06, 0, 1) * clamp((1 - p) / 0.05, 0, 1);
      this.underShadow.style.opacity = '0';
      this.staticShadow.style.opacity = `calc(var(--book-under-max) * ${alpha.toFixed(3)})`;
    }
  }

  /* Touch Gestures (1:1 interactive finger tracking) */

  onTouchStart(event) {
    const reader = this.reader;
    if (!reader.isSpread() || !reader.article) return;
    if (event.touches.length !== 1) {
      if (this.touch?.committed) this.onTouchCancel();
      this.touch = null;
      return;
    }
    if (hasActiveSelection()) return;
    const target = event.target;
    if (target instanceof Element && target.closest('.highlight-bar, input, select, textarea')) return;

    // Chain cleanly if a previous page turn animation is still settling.
    if (this.state === 'animating') this.finishNow();

    const t = event.touches[0];
    const now = performance.now();
    this.touch = {
      id: t.identifier,
      startX: t.clientX,
      startY: t.clientY,
      target,
      committed: false,
      rejected: false,
      dir: 0,
      boundary: false,
      samples: [{ x: t.clientX, t: now }],
    };
  }

  onTouchMove(event) {
    const g = this.touch;
    if (!g || g.rejected) return;
    if (!this.reader.isSpread() || !this.reader.article) {
      this.onTouchCancel();
      return;
    }
    if (event.touches.length !== 1) {
      this.onTouchCancel();
      return;
    }
    const t = findTouch(event.touches, g.id);
    if (!t) return;

    const dx = t.clientX - g.startX;
    const dy = t.clientY - g.startY;
    const now = performance.now();

    if (!g.committed) {
      if (hasActiveSelection()) {
        g.rejected = true;
        return;
      }
      const dist = Math.hypot(dx, dy);
      if (dist < DRAG_SLOP_PX) return;
      if (Math.abs(dy) > Math.abs(dx) * 0.9) {
        g.rejected = true;
        return;
      }
      if (canInnerHorizontalScroll(g.target, this.reader.scroller, dx)) {
        g.rejected = true;
        return;
      }

      // Commit to book page turn!
      const dir = dx < 0 ? 1 : -1;
      const from = this.reader.spread;
      const next = from + dir;
      const boundary = next < 0 || next >= this.reader.spreads;

      g.committed = true;
      g.dir = dir;
      g.boundary = boundary;
      g.chapter = boundary && Boolean(dir > 0 ? this.reader.book?.nextChapter : this.reader.book?.prevChapter);
      this.reader.highlighter?.hide();

      if (!reduceMotion.matches && this.canAnimate() && this.ensureFresh()) {
        this.reader.setScrollerLeftInstant(from * this.reader.spreadWidth);
        this.from = from;
        this.to = boundary ? from : next;
        this.direction = dir;
        this.boundary = boundary;
        this.progress = 0;
        this.targetProgress = 0;
        this.committedEarly = false;
        this.state = 'dragging';
        this.prepareStage();
        this.host.classList.add('active');
      } else {
        // Reduced motion / fallback: still track swipe without horizontal scroll.
        this.from = from;
        this.to = boundary ? from : next;
        this.direction = dir;
        this.boundary = boundary;
        this.progress = 0;
        this.state = 'dragging';
      }
    }

    event.preventDefault();

    g.samples.push({ x: t.clientX, t: now });
    while (g.samples.length > 2 && now - g.samples[0].t > 95) g.samples.shift();

    const effectiveSpan = clamp(this.reader.spreadWidth * 0.62, 240, 560);
    const travel = -dx * g.dir;
    const p = g.boundary && !g.chapter
      ? travel > 0
        ? 0.095 * (1 - Math.exp(-travel / 140))
        : 0
      : clamp(travel / effectiveSpan, 0, 1);

    this.progress = p;
    if (this.host.classList.contains('active')) {
      this.render(p);
    }
  }

  onTouchEnd(event) {
    const g = this.touch;
    if (!g) return;
    if (g.committed && event.changedTouches && !findTouch(event.changedTouches, g.id)) return;
    this.touch = null;
    if (!g.committed) return;

    this.suppressClickUntil = performance.now() + 360;
    const vx = sampleVelocityX(g.samples, performance.now());
    const vTurn = -vx * g.dir; // px/ms in the turn direction

    const commit = vTurn > FLICK_VELOCITY || (this.progress >= COMMIT_PROGRESS && vTurn > -0.25);
    if (g.boundary) {
      if (g.chapter && commit) {
        this.hideStage();
        this.reader.chapterBoundary(g.dir, 'turn');
        return;
      }
      if (this.progress > 0.025) native.post('haptic', { style: 'light' });
      if (this.host.classList.contains('active')) {
        this.animateDragFinish(0, 0);
      } else {
        this.hideStage();
      }
      return;
    }

    if (!this.host.classList.contains('active')) {
      this.hideStage();
      if (commit) this.reader.snapToSpread(this.to, { user: true, haptic: true });
      return;
    }

    const effectiveSpan = clamp(this.reader.spreadWidth * 0.62, 240, 560);
    const vProgress = vTurn / effectiveSpan;

    if (commit) {
      this.targetProgress = 1;
      this.committedEarly = true;
      this.reader.commitSpreadState(this.to, { user: true, haptic: true, deferAnchor: true });
      this.animateDragFinish(1, vProgress);
    } else {
      this.targetProgress = 0;
      this.animateDragFinish(0, vProgress);
    }
  }

  onTouchCancel() {
    const g = this.touch;
    this.touch = null;
    if (!g?.committed) return;
    this.suppressClickUntil = performance.now() + 260;
    if (this.host.classList.contains('active')) {
      this.targetProgress = 0;
      this.animateDragFinish(0, 0);
    } else {
      this.hideStage();
    }
  }

  animateDragFinish(targetP, vProgress) {
    cancelAnimationFrame(this.animFrame);
    const p0 = this.progress;
    const dist = Math.abs(targetP - p0);
    if (dist < 0.004) {
      if (targetP === 1) this.completeTurn();
      else this.hideStage();
      return;
    }

    this.state = 'animating';
    this.targetProgress = targetP;

    const speedBoost = clamp(Math.abs(vProgress) * 140, 0, 95);
    const duration = clamp(150 + dist * 230 - speedBoost, 155, 340);
    // Keep Hermite slope strictly monotonic so the page never backtracks or overshoots.
    const rawSlope = vProgress * duration;
    const delta = targetP - p0;
    const m0 = delta > 0 ? clamp(rawSlope, 0, 2.5 * delta) : clamp(rawSlope, 2.5 * delta, 0);

    const startTime = performance.now();
    const tick = now => {
      if (this.state !== 'animating') return;
      const u = clamp((now - startTime) / duration, 0, 1);
      const p = clamp(hermite(u, p0, targetP, m0), 0, 1);
      this.progress = p;
      this.render(p);
      if (u >= 1) {
        if (targetP === 1) this.completeTurn();
        else this.hideStage();
      } else {
        this.animFrame = requestAnimationFrame(tick);
      }
    };
    this.animFrame = requestAnimationFrame(tick);
  }

  /* Trackpad / Mouse Wheel Discrete Page Turns */

  onWheel(event) {
    const reader = this.reader;
    if (!reader.isSpread() || !reader.article) return;
    if (event.ctrlKey) return;

    const unit = event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? 120 : 1;
    const dx = event.deltaX * unit;
    const dy = event.deltaY * unit;
    if (Math.abs(dx) < 0.5 && Math.abs(dy) < 0.5) return;

    // Respect horizontally scrollable code blocks, tables, and card carousels.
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

    if (now < this.wheelLockUntil) {
      // Absorb trailing trackpad momentum until the gesture settles.
      return;
    }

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

function sampleVelocityX(samples, now = performance.now()) {
  if (!samples || samples.length < 2) return 0;
  const last = samples[samples.length - 1];
  // If the finger paused before lifting, velocity has decayed to rest.
  if (now - last.t > 75) return 0;
  const first = samples[0];
  const dt = now - first.t;
  if (dt < 4) return 0;
  return (last.x - first.x) / dt;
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
