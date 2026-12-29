// The reader on the phone: the extension's reading engine (sections, numbered
// sentences, folds, section notes, lists) laid out in a web view, with touch in
// place of hover and keys. The app draws the chrome around it (the lens bar,
// the top buttons, the sheets) and this tells it what it needs to know.
//
// The page itself scrolls, so scrolling feels like any other iPhone app.
import { screenDetails, visibleSentences } from '../../src/shared/sync-transport.js';
import { cleanBlock } from '../../src/content/clean.js';
import { Highlighter } from '../../src/content/highlights.js';
import { buildArticle } from '../../src/content/article.js';
import { extractArticle, inspectBarrier } from '../../src/content/extract.js';
import { applyBridges, applyRuns, clearRuns, computeRuns, setBridge, supercutWords } from '../../src/content/supercut.js';
import { Outline, applyChapters } from '../../src/content/outline.js';
import { Cards, Regroup } from '../../src/content/lists.js';
import { minutes, squash } from '../../src/content/text.js';
import { DEFAULT_WPM, ReadingPaceTracker } from '../../src/shared/reading-speed.js';
import * as exporter from '../../src/content/exporter.js';
import { Analysis } from './analysis.js';
import { BookTurn } from './book-turn.js';
import * as native from './native.js';

export const LENSES = ['read', 'skim', 'supercut', 'outline'];
const STOPPED = ['no-key', 'consent', 'confirm', 'error', 'short', 'paused'];
const REST_MS = 150;
// On a phone you scroll a little all the time while you read. Skimming starts
// once one movement carries you past most of a screen, as a fling does.
const SKIM_AFTER = 0.6;
// How far down the page counts as the end, as ArticleRecord.read(to:) has it.
const END = 0.985;
// How long after the page changes size its scrolling is still its own.
const RELAID_MS = 300;
// Opening settles in this long: saved notes, a late resize, the first pictures.
// Laid out again within it, a spread hasn't been partly read yet.
const LANDED_MS = 1000;
// Changing text the page already shows the same would only cost the page curl
// its clones: the pace moves a little after every few pages.
const setText = (element, text) => {
  if (element && element.textContent !== text) element.textContent = text;
};
const sameSet = (a, b) => a.size === b.size && [...a].every(value => b.has(value));
const reduceMotion = matchMedia('(prefers-reduced-motion: reduce)');
// Where the reader takes the page itself, from the contents, a link or a
// footnote, it goes at once, never smoothly. The iPhone's web view kept a
// smooth scroll's target, and when the next lens made the page shorter, it
// scrolled there again: to the end of Outline or Supercut, and the piece
// counted as read (ChapterThenLensJourney). Playwright's WebKit never did.
const scrollToY = top => window.scrollTo({ top: Math.max(0, top), behavior: 'instant' });

export const DEFAULTS = {
  theme: 'paper',
  font: 'newsreader',
  size: 19,
  width: 'medium',
  leading: 'normal',
  lens: 'skim',
  emphasis: true,
  bridges: true,
  regroup: true,
  cards: false,
  autoRead: true,
  minWords: 500,
};

// What a tap can land on that does something of its own. Every section's text
// sits in its fold, so a fold counts only while the outline keeps it shut.
const INTERACTIVE = [
  'a, button, input, select, textarea, [role="button"], .pill, .regroup, .carousel, figure img, sup.fn',
  '.spine[data-lens="outline"] .sec.foldable:not(.open) .sec-fold',
  '.spine[data-lens="outline"] .back-matter .sec-title',
].join(', ');

// The outline, with a section opening smoothly instead of at once, and folding
// again from its heading.
class TouchOutline extends Outline {
  open(section) {
    this.layer.scheduleScreenChanged('outline');
    this.layer.outlineMoved = true;
    if (this.layer.isSpread()) {
      super.open(section);
      this.hide();
      native.post('haptic', { style: 'soft' });
      this.layer.onSpreadContentChanged(section.headingEl ?? section.el);
      return;
    }
    const body = section.body;
    const from = body.getBoundingClientRect().height;
    super.open(section);
    this.hide();
    if (reduceMotion.matches) return;
    const to = body.scrollHeight;
    if (to - from < 40) return;
    body.style.maxHeight = `${from}px`;
    body.style.overflow = 'hidden';
    body.getBoundingClientRect();
    body.style.transition = 'max-height 0.5s cubic-bezier(0.2, 0.8, 0.2, 1)';
    body.style.maxHeight = `${to}px`;
    let finished = false;
    const done = () => {
      if (finished) return;
      finished = true;
      for (const name of ['max-height', 'overflow', 'transition']) body.style.removeProperty(name);
    };
    body.addEventListener('transitionend', done, { once: true });
    setTimeout(done, 700);
    native.post('haptic', { style: 'soft' });
  }

  // A finger needs to know what the note opens: the section, and how long it is.
  set(index, summary) {
    super.set(index, summary);
    this.hide();
    if (summary) this.showLength(index);
  }

  showLength(index) {
    const section = this.article.sections[index];
    const pill = section?.callout.querySelector('.callout-pill');
    if (!pill) return;
    const length = section.words ? ` · ${minutes(section.words, this.layer.wpm)} min` : '';
    setText(pill, `Read the section${length}`);
    pill.classList.add('callout-read');
  }

  fold(section) {
    this.layer.scheduleScreenChanged('outline');
    this.layer.outlineMoved = true;
    section.el.classList.remove('open');
    section.callout.setAttribute('aria-expanded', 'false');
    this.hide();
    this.place();
    native.post('haptic', { style: 'soft' });
    if (this.layer.isSpread()) this.layer.onSpreadContentChanged(section.headingEl ?? section.el);
  }

  foldAll() {
    super.foldAll();
    this.layer.scheduleScreenChanged('outline');
    this.hide();
  }

  place() {
    super.place();
    if (!this.active() || !this.layer.isSpread()) return;
    cancelAnimationFrame(this.spreadPlaceFrame);
    this.spreadPlaceFrame = requestAnimationFrame(() =>
      requestAnimationFrame(() => this.layer.onOutlinePlaced()),
    );
  }

  // VoiceOver reads only what shows. In the outline a folded section shows its
  // heading and note, so the text under the note is hidden from VoiceOver until
  // the section opens. Notes and references are left alone: the outline folds
  // them out of sight whole, and a footnote opens them without it.
  hide() {
    for (const section of this.article.sections) {
      const folded = this.active() && !section.back && section.el.matches('.foldable:not(.open)');
      if (folded) section.body.setAttribute('aria-hidden', 'true');
      else section.body.removeAttribute('aria-hidden');
    }
  }
}

const validWpm = wpm => (Number.isFinite(wpm) && wpm > 0 ? wpm : DEFAULT_WPM);
const layoutMode = next => (['spread', 'paged'].includes(next?.mode) ? next.mode : 'scroll');

export class MobileReader {
  constructor() {
    this.root = document.body;
    this.scroller = document.querySelector('.scroller');
    this.settings = { ...DEFAULTS };
    this.access = { ready: false, consent: false };
    this.safe = { top: 0, bottom: 0, left: 0, right: 0 };
    this.insets = this.safe;
    this.layout = { mode: 'scroll', hingeX: 0, hingeGap: 0, canvas: 'compact' };
    this.lens = 'read';
    this.restY = 0;
    this.quietUntil = 0;
    this.lastWidth = innerWidth;
    this.isReflowing = false;
    this.pendingReflowPlace = null;
    this.spreadRail = null;
    this.spreadSignature = '';
    this.spreadWidth = 0;
    this.spreadGap = 60;
    this.spreadPad = 30;
    this.spreadCol = 415.5;
    this.measure = 627;
    this.internalScrollTarget = null;
    this.internalScrollUntil = 0;
    this.wpm = DEFAULT_WPM;
    this.readingSpeedEnabled = true;
    // False while one of the app's sheets covers the page.
    this.readingActive = true;
    this.paceTracker = new ReadingPaceTracker({ onSample: sample => native.post('readingSample', sample), enabled: true });
    this.reset();
    this.bookTurn = new BookTurn(this);
    // main.js publishes the bridge after construction, before the ready event.
    queueMicrotask(() => {
      const bridge = window.spine;
      if (bridge?.reader !== this) return;
      const command = bridge.command;
      bridge.command = (name, args) => {
        if (name === 'jumpSentence') return this.jumpSentence(args ?? {}) ?? null;
        if (name === 'updateBookContext') return this.updateBookContext(args ?? {}) ?? null;
        if (name === 'synced' && this.book) {
          const id = this.book.chapterId;
          if (args?.chapterId && args.chapterId !== id) return null;
          args = { ...args, highlights: this.chapterMarks(args?.highlights ?? []) };
          if (args.position?.chapter && args.position.chapter !== id) args.position = null;
        }
        return command(name, args);
      };
    });
    this.root.style.setProperty('--canvas-w', `${this.usableWidth()}px`);
    window.addEventListener('scroll', () => this.onScroll(), { passive: true });
    this.scroller.addEventListener('scroll', () => this.onSpreadScroll(), { passive: true });
    // Her own touch or wheel ends at once the reader's hold on the page after
    // a change of lens or of the page's size: what she scrolls then is hers.
    const hers = () => {
      this.settling?.disconnect();
      this.settlingAnchor = null;
      this.turningTo = null;
      this.turningUntil = 0;
      this.quietUntil = this.relaidAt = 0;
    };
    document.addEventListener('touchstart', hers, { passive: true });
    window.addEventListener('wheel', hers, { passive: true });
    // A tap that comes as a click alone, as from a keyboard, Switch Control or
    // VoiceOver, and a key: opening a pill then ended with its words above the
    // screen, the page put back where the hold had it (reader review of b8ce9fe).
    document.addEventListener('click', hers, true);
    document.addEventListener('keydown', hers, true);
    document.addEventListener('keydown', event => this.onKeyDown(event));
    document.addEventListener('keyup', event => {
      if (event.key === 'Alt') this.setXray(false);
    });
    window.addEventListener('blur', () => this.setXray(false));
    document.addEventListener('visibilitychange', () => this.syncPacePaused());
    window.addEventListener('blur', () => this.syncPacePaused());
    window.addEventListener('focus', () => this.syncPacePaused());
    document.addEventListener('click', event => this.onClick(event));
    // The choice above a list opens the app's own sheet, before the list's
    // dropdown hears the tap.
    document.addEventListener('click', event => this.onRegroupTap(event), true);
    window.addEventListener('resize', () => this.onResize());
    // When the page changes size, it scrolls itself: to its new end, or to
    // keep what shows in place. However late that comes after a change of
    // lens, it isn't the person scrolling.
    this.relaidAt = 0;
    new ResizeObserver(() => this.relaid()).observe(this.scroller);
  }

  relaid() {
    this.relaidAt = performance.now();
    this.height = document.scrollingElement.scrollHeight;
  }

  // Outline asks its layer for these.
  get shadow() {
    return document;
  }

  reset() {
    this.article = null;
    this.book = null;
    this.keys = new Set();
    this.runKeys = null;
    this.runFolds = null;
    this.runs = [];
    this.bridges = {};
    this.lists = null;
    this.notes = null;
    this.chaptered = false;
    this.savedNotes = null;
    this.ai = { state: 'idle' };
    this.xray = false;
    this.wantedLens = null;
    this.pastTitle = false;
    this.meter = '';
    this.dockSignature = '';
    this.scrolling = false;
    this.placed = false;
    this.readToEnd = false;
    this.finished = false;
    this.section = null;
    this.leaving = false;
    // How often she has moved the page herself: by hand, or to where she
    // asked to go. Read again puts back the line it held only if she hasn't.
    this.moves = 0;
    this.spread = 0;
    this.spreads = 1;
    this.totalPages = 1;
    this.spreadSignature = '';
    this.liveAnchor = null;
    this.settlingAnchor = null;
    this.preOutlineAnchor = null;
    this.outlineMoved = false;
    this.lastHapticSpread = -1;
    this.turningTo = null;
    this.turningUntil = 0;
    this.paceTracker.stop();
    // The sentence and the spread the pace was last read from.
    this.paceAnchorN = null;
    this.lastTrackedSpread = null;
    this.spreadLandedAt = 0;
    this.paceLayout = '';
    cancelAnimationFrame(this.appearanceFrame);
    this.appearanceFrame = 0;
    clearTimeout(this.spreadSettleTimer);
    clearTimeout(this.nudgeTimer);
    clearTimeout(this.turnFallbackTimer);
  }

  /* Opening and closing an article */

  // A chapter turned to opens under the page that is turning.
  open(options) {
    return this.bookTurn.across(options.book, () => this.load(options));
  }

  load({ content, articleID, highlights = [], notes = null, position = null, settings = {}, access = {}, insets, layout, book = null, sharedBy, readingSpeed = null }) {
    this.close();
    this.reset();
    if (readingSpeed) {
      this.wpm = validWpm(readingSpeed.wpm);
      this.readingSpeedEnabled = readingSpeed.enabled !== false;
    }
    this.book = book;
    this.explicitBookLens = book && LENSES.includes(settings.lens);
    Object.assign(this.settings, settings);
    this.access = { ready: false, consent: false, ...access };
    if (insets) this.setInsets(insets);
    if (layout) this.applyLayoutConfig(layout);
    else this.root.style.setProperty('--canvas-w', `${this.usableWidth()}px`);
    this.savedNotes = notes;
    this.applyAppearance();

    const template = document.createElement('template');
    this.articleID = articleID;
    const meta = { ...content.meta };
    if (book) {
      Object.assign(meta, { isBook: true, chapterId: book.chapterId, title: book.chapterTitle || meta.title,
        byline: book.bookByline || meta.byline, siteName: book.bookTitle, favicon: 'data:,' });
    }
    if (content.synced || book) template.content.append(...cleanBlock(content.html ?? content.blocks.join('')));
    else template.innerHTML = content.html;
    const article = buildArticle({ meta, blocks: [...template.content.children], words: content.words });
    this.article = article;
    this.spreadRail = null;
    this.scroller.replaceChildren(article.root);
    this.titleEl = article.root.querySelector('.doc-title');
    if (book) {
      article.bookContext = book.bookContext;
      article.root.classList.add('book-chapter');
      const head = article.root.querySelector('.doc-head');
      head.classList.add('chapter-opener');
      head.replaceChildren();
      if (book.part) head.append(chapterLine('part', book.part));
      head.append(chapterLine('number', `Chapter ${book.chapterIndex + 1} of ${book.chapterCount}`),
        this.titleEl, chapterLine('time', ''));
      this.renderChapterNav();
      highlights = this.chapterMarks(highlights);
    } else {
      if (sharedBy) article.root.querySelector('.doc-head').prepend(senderLine(sharedBy));
      if (article.meta.preview) article.root.querySelector('.doc-foot')?.prepend(previewNote(article.meta));
    }
    this.showReadTimes();
    this.watchImages(article);

    this.highlighter = new Highlighter(this, highlights, (items, delta) => {
      // Swift replaces the whole list, which could undo a sync that lands while
      // the article opens. Quotes filled in here are saved with the next edit.
      if (delta.action === 'quote') return;
      native.post('highlights', { articleID, ...this.chapterTag(), items });
    }, {
      onAsk: passage => {
        native.post('haptic', { style: 'light' });
        native.post('askSelection', { articleID, ...passage });
      },
    });
    this.outline = new TouchOutline(article, this);
    const lens = book?.bookMode === 'fiction' && !settings.lens ? 'read' : this.settings.lens;
    this.setLens(lens, { anchor: false, remember: false });
    if (this.isSpread()) {
      this.setScrollerLeftInstant(0);
      this.updateSpreadMetrics();
      this.bookTurn.observeArticle(article.root);
      this.bookTurn.markDirty();
    } else {
      this.removeSpreadRail();
      this.bookTurn.clear();
      this.emitSpread();
    }
    this.updateDock();
    this.postSections();
    this.quiet();
    window.scrollTo(0, 0);
    this.restY = 0;
    this.lastWidth = innerWidth;
    // Everyone starts at the top: the reader hasn't placed the page there.
    this.placed = false;
    this.liveAnchor = { atTop: true, n: null, ratio: 0 };
    if (!book?.startAtEnd) this.restorePosition(position);
    this.paceTracker.setEnabled(this.readingSpeedEnabled);
    this.paceTracker.start({
      docKey: readingSpeed?.docKey || content?.meta?.url || articleID,
      lens: this.lens,
      mode: this.layout.mode,
      hasKeys: this.keys.size > 0,
      touch: true,
    });
    this.syncPacePaused();
    this.forgetPace();
    // At once, not in the next animation frame, which WebKit can hold back
    // from a web view it doesn't yet treat as visible. The page doesn't slide
    // in either way: restyling keeps transitions off for two frames.
    this.root.classList.add('shown');

    this.analysis = new Analysis(this);
    if (this.settings.autoRead || notes?.notes) this.analysis.start();
    else this.setAI('paused');
    if (book?.startAtEnd) this.placeAtChapterEnd();
    this.scheduleScreenChanged('open');
    return { words: article.words, minutes: minutes(article.words, this.wpm), sections: article.sections.length };
  }

  close() {
    if (!this.article) return;
    this.paceTracker.stop();
    clearTimeout(this.flashTimer);
    this.bookTurn.cancel({ snap: true });
    this.savePositionNow();
    this.highlighter.stop();
    this.highlighter = null;
    this.analysis?.cancel();
    this.outline?.stop();
    this.regroup?.stop();
    this.cards?.stop();
    this.settling?.disconnect();
    this.settlingAnchor = null;
    this.regroup = null;
    this.cards = null;
    cancelAnimationFrame(this.appearanceFrame);
    this.appearanceFrame = 0;
    this.turningTo = null;
    this.turningUntil = 0;
    clearTimeout(this.restTimer);
    clearTimeout(this.sectionsTimer);
    clearTimeout(this.screenTimer);
    clearTimeout(this.positionTimer);
    clearTimeout(this.spreadSettleTimer);
    clearTimeout(this.reflowEndTimer);
    clearTimeout(this.nudgeTimer);
    clearTimeout(this.turnFallbackTimer);
    if (this.isReflowing) {
      this.isReflowing = false;
      this.pendingReflowPlace = null;
      native.post('reflow', { active: false });
    }
    this.root.classList.remove('has-keys', 'fades', 'skimming', 'emphasis', 'live', 'shown');
    this.bookTurn.clear();
    this.scroller.scrollLeft = 0;
    this.scroller.replaceChildren();
    this.spreadRail = null;
    this.article = null;
    this.book = null;
  }

  // Images: wide ones run the full width of the phone; broken ones go away.
  watchImages(article) {
    const reflow = () => {
      if (this.article !== article) return;
      if (this.isSpread()) this.updateSpreadMetrics();
      if (this.book?.startAtEnd && !this.moves && this.placed) this.placeAtChapterEnd();
      this.scheduleScreenChanged('open');
    };
    for (const img of article.root.querySelectorAll('figure img')) {
      const settle = () => {
        img.dataset.loaded = '';
        this.updateWideImage(article, img);
        reflow();
      };
      if (img.complete && img.naturalWidth) settle();
      else img.addEventListener('load', settle, { once: true });
      img.addEventListener(
        'error',
        () => {
          const figure = img.closest('figure');
          if (figure?.querySelectorAll('img').length <= 1) figure.hidden = true;
          else img.hidden = true;
          reflow();
        },
        { once: true },
      );
    }
  }

  updateWideImage(article, img) {
    const figure = img.closest('figure');
    if (!figure || figure.classList.contains('gallery') || figure.classList.contains('embed')) return;
    if (this.isSpread()) {
      figure.classList.remove('wide');
      return;
    }
    const measure = article.root.querySelector('.doc-body')?.clientWidth ?? 360;
    const declared = Number(img.getAttribute('width')) || Infinity;
    const wide =
      img.naturalWidth >= measure * 1.25 &&
      declared >= measure &&
      img.naturalHeight >= 160 &&
      img.naturalWidth / img.naturalHeight >= 1.2;
    figure.classList.toggle('wide', wide);
  }

  updateWideImages(article = this.article) {
    if (!article) return;
    for (const img of article.root.querySelectorAll('figure img')) {
      if (img.complete && img.naturalWidth) this.updateWideImage(article, img);
    }
  }

  /* Layout, Duo Book Spread & Reflow Continuity */

  // Whether the article is laid out in pages that turn. A spread is what shows
  // at once: two facing pages in a wide book ('spread'), one on a phone ('paged').
  isSpread() {
    return this.layout.mode !== 'scroll';
  }

  get pagesPerSpread() {
    return this.layout.mode === 'spread' ? 2 : 1;
  }

  get pageWidth() {
    return this.spreadWidth / this.pagesPerSpread;
  }

  usableWidth() {
    return Math.max(1, Math.round(innerWidth - (this.insets.left || 0) - (this.insets.right || 0)));
  }

  setInsets({ top = 0, bottom = 0, left = 0, right = 0 }) {
    this.applyInsets({ top, bottom, left, right });
    this.root.style.setProperty('--canvas-w', `${this.usableWidth()}px`);
    if (this.isSpread() && this.article) this.updateSpreadMetrics();
  }

  // Facing pages meet on the hinge. A bar down one side of the screen would
  // push the middle of the room it leaves off the fold, so both pages take the
  // width of the narrower side. `safe` keeps the insets as the app gave them.
  facingInsets({ left, right, ...rest }, { mode, hingeX }) {
    if (mode !== 'spread' || !(hingeX > 0)) return { ...rest, left, right };
    const width = Math.floor(2 * Math.min(hingeX - left, innerWidth - right - hingeX));
    // Mid-rotation, the hinge is still the last screen's.
    if (width < 600) return { ...rest, left, right };
    return { ...rest, left: hingeX - width / 2, right: innerWidth - hingeX - width / 2 };
  }

  applyInsets(safe, layout = this.layout) {
    this.safe = safe;
    this.insets = this.facingInsets(safe, layout);
    for (const side of ['top', 'bottom', 'left', 'right']) this.root.style.setProperty(`--${side}-inset`, `${this.insets[side]}px`);
  }

  applyLayoutConfig(next = {}) {
    const top = next.top ?? this.safe.top;
    const bottom = next.bottom ?? this.safe.bottom;
    const left = next.left ?? this.safe.left;
    const right = next.right ?? this.safe.right;
    const mode = layoutMode(next);
    const hingeX = Number.isFinite(next.hingeX) ? next.hingeX : 0;
    const hingeGap = Number.isFinite(next.hingeGap) ? next.hingeGap : 0;
    const canvas = next.canvas || 'compact';

    this.layout = { mode, hingeX, hingeGap, canvas };
    this.applyInsets({ top, bottom, left, right });
    this.root.style.setProperty('--canvas-w', `${this.usableWidth()}px`);
    this.root.dataset.layout = mode;
    if (mode === 'scroll') delete this.root.dataset.pages;
    else this.root.dataset.pages = String(this.pagesPerSpread);
    this.root.dataset.canvas = canvas;
  }

  setLayout(next = {}) {
    const prevMode = this.layout.mode;
    const prevCanvas = this.layout.canvas;
    const prevUsableW = this.usableWidth();
    const prevHingeGap = this.layout.hingeGap;
    const prevTop = this.insets.top;
    const prevBottom = this.insets.bottom;

    const nextMode = layoutMode(next);
    const nextInsets = this.facingInsets(
      { left: next.left ?? this.safe.left, right: next.right ?? this.safe.right },
      { mode: nextMode, hingeX: next.hingeX },
    );
    const nextUsableW = Math.max(1, Math.round(innerWidth - nextInsets.left - nextInsets.right));
    const nextCanvas = next.canvas || 'compact';
    const nextHingeGap = Number.isFinite(next.hingeGap) ? next.hingeGap : 0;
    const nextTop = next.top ?? this.safe.top;
    const nextBottom = next.bottom ?? this.safe.bottom;

    const modeChanged = nextMode !== prevMode;
    const widthChanged = Math.abs(nextUsableW - prevUsableW) > 16;
    const spreadDimsChanged =
      nextMode !== 'scroll' &&
      (nextUsableW !== prevUsableW || nextHingeGap !== prevHingeGap || nextTop !== prevTop || nextBottom !== prevBottom);
    const geometryChanged = modeChanged || widthChanged || nextCanvas !== prevCanvas || spreadDimsChanged;

    if (this.bookTurn.active) this.bookTurn.cancel({ snap: true });

    // Capture the exact reading anchor BEFORE changing layout DOM/CSS.
    const place = this.article && geometryChanged ? this.placeForReflow() : null;
    const needsReflowSignal = Boolean(this.article && (modeChanged || widthChanged));
    if (needsReflowSignal) {
      this.pendingReflowPlace = place;
      this.beginReflow();
    }

    let scheduledReflowEnd = false;
    try {
      this.applyLayoutConfig(next);
      this.lastWidth = innerWidth;

      if (!this.article) {
        this.emitSpread();
        return;
      }

      if (modeChanged) {
        this.settling?.disconnect();
        this.settlingAnchor = null;
        cancelAnimationFrame(this.appearanceFrame);
        this.appearanceFrame = 0;
        this.turningTo = null;
        this.turningUntil = 0;
        this.paceTracker.setMode(nextMode);
        this.forgetPace({ skipSpread: true });
        if (nextMode !== 'scroll') {
          window.scrollTo({ top: 0, left: 0, behavior: 'instant' });
        } else {
          this.scroller.scrollLeft = 0;
          this.removeSpreadRail();
        }
      }

      this.updateWideImages(this.article);
      if (nextMode !== 'scroll') {
        this.updateSpreadMetrics();
        this.bookTurn.observeArticle(this.article.root);
        this.bookTurn.markDirty();
      } else {
        this.bookTurn.clear();
        this.emitSpread();
      }
      this.outline?.place();

      if (place && geometryChanged) {
        const end = needsReflowSignal || this.isReflowing;
        this.restoreAfterReflow(place, { endReflow: end });
        scheduledReflowEnd = end;
      } else {
        this.onFrame();
        if (this.isReflowing) {
          this.endReflowSoon();
          scheduledReflowEnd = true;
        }
      }
    } finally {
      if ((needsReflowSignal || this.isReflowing) && !scheduledReflowEnd) {
        this.endReflowSoon();
      }
    }
  }

  onResize() {
    const newWidth = innerWidth;
    const widthChanged = Math.abs(newWidth - this.lastWidth) > 16;
    this.lastWidth = newWidth;
    this.applyInsets(this.safe);
    this.root.style.setProperty('--canvas-w', `${this.usableWidth()}px`);
    if (!this.article) return;
    if (this.bookTurn.active) this.bookTurn.cancel({ snap: true });
    this.forgetPace({ skipSpread: true });

    if (widthChanged) {
      const place = this.placeForReflow();
      this.pendingReflowPlace = place;
      this.beginReflow();
      let scheduledReflowEnd = false;
      try {
        this.updateWideImages(this.article);
        if (this.isSpread()) this.updateSpreadMetrics();
        this.outline?.place();
        this.restoreAfterReflow(place, { endReflow: true });
        scheduledReflowEnd = true;
      } finally {
        if (!scheduledReflowEnd) this.endReflowSoon();
      }
      return;
    }

    if (this.isSpread()) {
      const place = this.placeForReflow();
      this.updateSpreadMetrics();
      this.outline?.place();
      this.restoreAfterReflow(place, { endReflow: false });
      return;
    }

    this.outline?.place();
    this.onFrame();
  }

  beginReflow() {
    clearTimeout(this.reflowEndTimer);
    this.quiet(500);
    if (!this.isReflowing) {
      this.isReflowing = true;
      native.post('reflow', { active: true });
    }
  }

  endReflowSoon(ms = 140) {
    clearTimeout(this.reflowEndTimer);
    this.reflowEndTimer = setTimeout(() => {
      if (!this.isReflowing) return;
      this.isReflowing = false;
      this.pendingReflowPlace = null;
      this.onFrame();
      this.updateSection();
      native.post('reflow', { active: false });
    }, ms);
  }

  placeForReflow() {
    if (this.pendingReflowPlace) return this.pendingReflowPlace;
    if (this.placed && this.liveAnchor) return this.liveAnchor;
    return this.liveAnchor ?? this.capturePlace();
  }

  capturePlace() {
    if (!this.article) return { atTop: true, n: null, ratio: 0 };
    if (this.isSpread()) {
      if (this.spread === 0) return { atTop: true, n: null, ratio: 0 };
    } else if (scrollY < 10) return { atTop: true, n: null, ratio: 0 };
    return { atTop: false, ...this.topPlace(), ratio: this.pageRatio() };
  }

  // How far through the article the page is, from 0 to 1.
  pageRatio() {
    const [at, max] = this.isSpread()
      ? [this.spread, this.spreads - 1]
      : [scrollY, document.scrollingElement.scrollHeight - innerHeight];
    return max > 0 ? Math.min(1, Math.max(0, at / max)) : 0;
  }

  recordLiveAnchor() {
    if (!this.article || this.isReflowing || this.placed) return;
    this.liveAnchor = this.capturePlace();
  }

  restoreAfterReflow(place, { endReflow = false } = {}) {
    if (!this.article || !place) {
      if (endReflow) this.endReflowSoon();
      return;
    }
    this.placed = true;
    this.liveAnchor = place;
    this.forgetPace({ skipSpread: true });
    const apply = () => {
      if (!this.article) return;
      if (this.isSpread()) {
        this.updateSpreadMetrics();
        const target = this.spreadForPlace(place);
        this.goToSpread(target, { smooth: false, user: false });
        this.updateSection();
      } else {
        this.restoreScrollForPlace(place);
        this.onFrame();
        this.updateSection();
      }
      if (endReflow) this.endReflowSoon();
    };
    apply();
    requestAnimationFrame(() => {
      if (!this.article) return;
      if (this.placed) apply();
    });
  }

  updateSpreadMetrics() {
    if (!this.isSpread()) return;
    const pages = this.pagesPerSpread;
    const usableW = pages === 2 ? Math.max(600, this.usableWidth()) : this.usableWidth();
    const gap = pages === 2 ? this.facingGap(usableW) : this.singleGap(usableW);
    const pad = gap / 2;
    const colW = usableW / pages - gap;
    const extraV = usableW >= 600 && innerHeight >= 740 ? Math.round(Math.min(56, (innerHeight - 700) * 0.16)) : 0;
    const spreadTop = this.insets.top + 12 + extraV;
    const spreadBottom = this.insets.bottom + 16 + extraV;
    const spreadH = Math.max(240, Math.floor(innerHeight - spreadTop - spreadBottom));

    this.spreadWidth = usableW;
    this.spreadGap = gap;
    this.spreadPad = pad;
    this.spreadCol = colW;

    this.root.style.setProperty('--spread-w', `${usableW}px`);
    this.root.style.setProperty('--spread-half', `${usableW / 2}px`);
    this.root.style.setProperty('--spread-h', `${spreadH}px`);
    this.root.style.setProperty('--spread-gap', `${gap}px`);
    this.root.style.setProperty('--spread-pad', `${pad}px`);
    this.root.style.setProperty('--spread-col', `${colW}px`);
    this.root.style.setProperty('--spread-top', `${spreadTop}px`);
    this.root.style.setProperty('--spread-bottom', `${spreadBottom}px`);
    this.bookTurn?.syncHostAttrs();

    if (!this.article) {
      this.totalPages = 1;
      this.spreads = 1;
      this.spread = 0;
      this.emitSpread();
      return;
    }

    if (this.spreadRail) this.spreadRail.style.display = 'none';
    const doc = this.article.root;
    const docLeft = doc.getBoundingClientRect().left;
    const half = usableW / pages;
    let maxCol = 0;

    const probes = [
      ...doc.querySelectorAll('.doc-foot > *'),
      doc.querySelector('.doc-foot'),
      ...doc.querySelectorAll('.doc-body > .sec'),
      doc.querySelector('.doc-head'),
    ].filter(Boolean);

    for (const el of probes) {
      for (const rect of el.getClientRects()) {
        if (rect.width <= 0 && rect.height <= 0) continue;
        const colL = Math.floor(Math.max(0, rect.left - docLeft + 1) / half);
        const colR = Math.floor(Math.max(0, rect.right - docLeft - 1) / half);
        if (colL > maxCol) maxCol = colL;
        if (colR > maxCol) maxCol = colR;
      }
    }

    if (doc.scrollWidth > usableW + 4) {
      const scrollCols = Math.ceil((doc.scrollWidth - pad - 2) / half);
      if (scrollCols - 1 > maxCol) maxCol = scrollCols - 1;
    }

    this.totalPages = Math.max(1, maxCol + 1);
    this.spreads = Math.max(1, Math.ceil(this.totalPages / pages));
    this.syncSpreadRail(this.spreads);
    this.spread = Math.max(0, Math.min(this.spreads - 1, Math.round(this.scroller.scrollLeft / usableW)));
    this.emitSpread();
    this.bookTurn?.markDirty();
    // Other words on the page than the ones she started reading.
    const laidOut = [usableW, spreadH, colW, this.totalPages].join();
    if (laidOut !== this.paceLayout) {
      this.paceLayout = laidOut;
      this.forgetPace({ skipSpread: true });
    }
  }

  // The gutter between facing pages, over the fold.
  facingGap(width) {
    const most = Math.max(80, Math.floor(width * 0.28));
    const gap = Math.max(56, Math.min(most, Math.round(this.layout.hingeGap || 60)));
    return gap % 2 === 0 ? gap : gap + 1;
  }

  // One page keeps the scrolling column's margins, and its measure where the
  // screen is wider than that.
  singleGap(width) {
    const gutter = parseFloat(getComputedStyle(this.root).getPropertyValue('--gutter')) || 22;
    return 2 * Math.max(gutter, Math.floor((width - this.measure) / 2));
  }

  syncSpreadRail(count) {
    if (!this.spreadRail) {
      this.spreadRail = document.createElement('div');
      this.spreadRail.className = 'spread-snap-rail';
      this.spreadRail.setAttribute('aria-hidden', 'true');
    }
    if (this.spreadRail.parentElement !== this.scroller) this.scroller.append(this.spreadRail);
    this.spreadRail.style.display = 'flex';
    while (this.spreadRail.children.length < count) {
      const stop = document.createElement('i');
      stop.className = 'spread-snap';
      this.spreadRail.append(stop);
    }
    while (this.spreadRail.children.length > count) this.spreadRail.lastElementChild.remove();
  }

  removeSpreadRail() {
    this.spreadRail?.remove();
    this.spreadRail = null;
  }

  // The numbers of the pages that show, the same one twice for a single page.
  folio() {
    return {
      spread: this.spread,
      spreads: this.spreads,
      leftPage: Math.min(this.totalPages, this.spread * this.pagesPerSpread + 1),
      rightPage: Math.min(this.totalPages, (this.spread + 1) * this.pagesPerSpread),
      totalPages: this.totalPages,
    };
  }

  emitSpread(force = false) {
    const active = this.isSpread() && Boolean(this.article);
    const payload = active
      ? { active: true, ...this.folio() }
      : {
          active: false,
          spread: 0,
          spreads: 1,
          leftPage: 1,
          rightPage: 1,
          totalPages: 1,
        };
    const sig = JSON.stringify(payload);
    if (!force && sig === this.spreadSignature) return;
    this.spreadSignature = sig;
    native.post('spread', payload);
  }

  firstVisibleRect(element) {
    if (!element) return null;
    for (const rect of element.getClientRects()) {
      if (rect.width > 0 || rect.height > 0) return rect;
    }
    const box = element.getBoundingClientRect();
    return box.width > 0 || box.height > 0 ? box : null;
  }

  colOfRect(rect) {
    if (!rect || !this.article || !this.spreadWidth) return 0;
    const docLeft = this.article.root.getBoundingClientRect().left;
    const relX = Math.max(0, rect.left - docLeft + 1);
    return Math.max(0, Math.floor(relX / this.pageWidth));
  }

  spreadOfRect(rect) {
    return Math.max(0, Math.min(this.spreads - 1, Math.floor(this.colOfRect(rect) / this.pagesPerSpread)));
  }

  setScrollerLeftInstant(left) {
    const target = Math.max(0, left);
    this.internalScrollTarget = target;
    this.internalScrollUntil = performance.now() + 140;
    this.scroller.scrollTo({ left: target, top: 0, behavior: 'instant' });
  }

  commitSpreadState(clamped, { user = false, haptic = false, deferAnchor = false } = {}) {
    const changed = clamped !== this.spread;
    if (user) {
      this.placed = false;
      this.moves++;
      this.outlineMoved = true;
    } else {
      this.quiet();
    }
    this.spread = clamped;
    this.emitSpread();
    this.onFrame({ recordAnchor: !deferAnchor });
    if (user && haptic && changed) {
      this.lastHapticSpread = clamped;
      native.post('haptic', { style: 'soft' });
    }
    this.paceSpread(user);
    if (changed && !deferAnchor) this.scheduleScreenChanged('spread');
    return changed;
  }

  finalizeSpreadTurn() {
    if (!this.isSpread() || !this.article) return;
    this.scheduleScreenChanged('spread');
    this.updateSection();
    this.recordLiveAnchor();
    this.savePositionSoon();
  }

  snapToSpread(clamped, { user = false, haptic = false } = {}) {
    cancelAnimationFrame(this.appearanceFrame);
    this.appearanceFrame = 0;
    this.settling?.disconnect();
    this.settlingAnchor = null;
    clearTimeout(this.turnFallbackTimer);
    this.turningTo = null;
    this.turningUntil = 0;

    const targetLeft = clamped * this.spreadWidth;
    this.setScrollerLeftInstant(targetLeft);
    const changed = this.commitSpreadState(clamped, { user, haptic, deferAnchor: false });
    if (user) {
      this.updateSection();
      this.recordLiveAnchor();
      this.savePositionSoon();
    }
    return changed;
  }

  goToSpread(index, { smooth = false, user = false, haptic = false } = {}) {
    if (!this.isSpread() || !this.article) return false;
    const clamped = Math.max(0, Math.min(this.spreads - 1, Math.round(index)));
    if (smooth && clamped !== this.spread && this.bookTurn.canAnimate()) {
      cancelAnimationFrame(this.appearanceFrame);
      this.appearanceFrame = 0;
      this.settling?.disconnect();
      this.settlingAnchor = null;
      clearTimeout(this.turnFallbackTimer);
      this.turningTo = null;
      this.turningUntil = 0;
      return this.bookTurn.animateTo(clamped, { user, haptic });
    }
    this.bookTurn.cancel({ snap: false });
    // Turning a page asks for a smooth turn. The rest are jumps, as from the
    // contents, and one that lands on the next page didn't read this one.
    if (!smooth) this.lastTrackedSpread = null;
    return this.snapToSpread(clamped, { user, haptic });
  }

  turnPage(delta) {
    if (!this.isSpread() || !this.article) return;
    const step = delta < 0 ? -1 : delta > 0 ? 1 : 0;
    // A second tap while the next chapter opens mustn't ask for the one after.
    if (!step || this.bookTurn.awaitingChapter) return;
    if (this.bookTurn.active) this.bookTurn.finishNow();
    const next = this.spread + step;
    if (next < 0 || next >= this.spreads) {
      if (this.chapterBoundary(step, 'turn')) {
        this.bookTurn.animateChapter(step);
        return;
      }
      this.bookTurn.peekBoundary(step);
      native.post('haptic', { style: 'light' });
      return;
    }
    this.goToSpread(next, { smooth: true, user: true, haptic: true });
  }

  nudgeBoundary(step) {
    if (!this.article || reduceMotion.matches) return;
    const cls = step < 0 ? 'nudge-left' : 'nudge-right';
    this.article.root.classList.remove('nudge-left', 'nudge-right');
    void this.article.root.offsetWidth;
    this.article.root.classList.add(cls);
    clearTimeout(this.nudgeTimer);
    this.nudgeTimer = setTimeout(() => this.article?.root.classList.remove('nudge-left', 'nudge-right'), 160);
  }

  onSpreadScroll() {
    if (!this.isSpread() || !this.article || !this.spreadWidth) return;
    if (this.bookTurn.active) return;
    if (
      this.internalScrollTarget !== null &&
      performance.now() < this.internalScrollUntil &&
      Math.abs(this.scroller.scrollLeft - this.internalScrollTarget) <= 2
    ) {
      return;
    }
    const quiet = performance.now() < Math.max(this.quietUntil, this.relaidAt + RELAID_MS);
    if (!quiet) {
      this.placed = false;
      this.moves++;
      this.outlineMoved = true;
      this.settling?.disconnect();
      this.settlingAnchor = null;
    }
    const liveSpread = Math.max(0, Math.min(this.spreads - 1, Math.round(this.scroller.scrollLeft / this.spreadWidth)));
    if (liveSpread !== this.spread) {
      this.spread = liveSpread;
      this.emitSpread();
      if (!quiet && this.lastHapticSpread !== liveSpread) {
        this.lastHapticSpread = liveSpread;
        native.post('haptic', { style: 'soft' });
      }
    }
    clearTimeout(this.screenTimer);
    clearTimeout(this.spreadSettleTimer);
    this.spreadSettleTimer = setTimeout(() => {
      if (!this.isSpread() || !this.article || !this.spreadWidth || this.bookTurn.active) return;
      const targetLeft = this.spread * this.spreadWidth;
      if (Math.abs(this.scroller.scrollLeft - targetLeft) > 2) {
        this.setScrollerLeftInstant(targetLeft);
      }
      if (this.spread !== this.lastTrackedSpread) this.paceSpread(!quiet && !this.placed);
      this.scheduleScreenChanged('spread');
      this.updateSection();
      this.recordLiveAnchor();
      this.savePositionSoon();
    }, REST_MS);
    if (!this.frame) {
      this.frame = requestAnimationFrame(() => {
        this.frame = 0;
        this.onFrame();
      });
    }
  }

  onSpreadContentChanged(targetEl) {
    if (!this.isSpread() || !this.article) return;
    this.updateSpreadMetrics();
    const rect = this.firstVisibleRect(targetEl);
    if (rect) this.goToSpread(this.spreadOfRect(rect), { smooth: false, user: false });
    this.onFrame();
    this.updateSection();
  }

  onOutlinePlaced() {
    if (!this.isSpread() || !this.article) return;
    this.updateSpreadMetrics();
    if (this.settlingAnchor && this.article.root.contains(this.settlingAnchor.element)) {
      this.restoreAnchor(this.settlingAnchor);
    }
    this.onFrame();
  }

  onKeyDown(event) {
    if (!this.article) return;
    if (event.key === 'Alt') {
      if (!event.repeat) this.setXray(true);
      return;
    }
    if (event.metaKey || event.ctrlKey || event.altKey) return;
    if (event.target instanceof Element && event.target.closest('input, textarea, select, [contenteditable]')) return;
    const key = event.key;
    if (key === 'h' && this.highlighter.apply()) {
      event.preventDefault();
      return;
    }
    if (key === 'Escape') {
      if (this.highlighter.dismiss()) event.preventDefault();
      else native.post('escape');
      return;
    }
    const lensIndex = ['1', '2', '3', '4'].indexOf(key);
    if (lensIndex > -1) {
      event.preventDefault();
      const target = LENSES[lensIndex];
      if (this.isLensUnavailable(target)) native.post('panel', { panel: 'notes' });
      else this.setLens(target);
      return;
    }
    if (key === '[' || key === ']') {
      event.preventDefault();
      this.stepLens(key === ']' ? 1 : -1);
      return;
    }
    if (key === 'e') {
      if (['supercut', 'outline'].includes(this.lens)) {
        event.preventDefault();
        this.toggleAll();
      }
      return;
    }
    if (key === 'j' || key === 'k') {
      event.preventDefault();
      this.stepSection(key === 'j' ? 1 : -1);
      return;
    }
    if (key === 'o') {
      event.preventDefault();
      native.post('panel', { panel: 'contents' });
      return;
    }
    if (!this.isSpread()) return;
    if (key === 'ArrowRight' || key === 'PageDown') {
      event.preventDefault();
      this.turnPage(1);
    } else if (key === 'ArrowLeft' || key === 'PageUp') {
      event.preventDefault();
      this.turnPage(-1);
    } else if (key === ' ') {
      event.preventDefault();
      this.turnPage(event.shiftKey ? -1 : 1);
    }
  }

  isLensUnavailable(lens) {
    if (lens === 'read') return false;
    const ready = this.lensMinutes(lens) !== null;
    const outlineEmpty = lens === 'outline' && this.ai.state === 'ready' && !ready;
    return !ready && (STOPPED.includes(this.ai.state) || outlineEmpty);
  }

  stepLens(delta) {
    const available = LENSES.filter(lens => !this.isLensUnavailable(lens));
    const at = available.indexOf(this.lens);
    const next = available[Math.max(0, Math.min(available.length - 1, (at < 0 ? 0 : at) + delta))];
    if (next && next !== this.lens) this.setLens(next);
  }

  stepSection(delta) {
    const entries = this.contents();
    if (!entries.length) return;
    const currentIdx = entries.findIndex(entry => entry.current);
    if (delta > 0) {
      const next = entries[currentIdx + 1];
      if (next) this.jump(next.index);
    } else if (currentIdx > 0) {
      this.jump(entries[currentIdx - 1].index);
    } else {
      this.scrollToTop();
    }
  }

  scrollToRatio(ratio) {
    const clamped = Math.min(1, Math.max(0, Number(ratio) || 0));
    if (this.isSpread() && this.article) {
      const target = Math.round(clamped * Math.max(0, this.spreads - 1));
      this.goToSpread(target, { smooth: false, user: true });
      return;
    }
    this.forgetPace();
    window.scrollTo(0, (document.scrollingElement.scrollHeight - innerHeight) * clamped);
  }

  spreadForPlace(place) {
    if (!this.article || !place) return 0;
    if (place.atTop) return 0;
    const n = Number(place.n);
    const sentence = n ? this.article.byId.get(`s${n}`) : null;
    if (sentence) {
      if (place.letter > 0) {
        const letter = this.letterAt(sentence, place.letter);
        const box = letter && this.letterBox(letter);
        if (box) return this.spreadOfRect(box);
      }
      const shownFrag = sentence.frags.find(frag => this.shows(frag));
      const fragRect = shownFrag && this.firstVisibleRect(shownFrag);
      if (fragRect) return this.spreadOfRect(fragRect);
      const section = this.article.sections.find(s => s.index === sentence.sec);
      if (this.lens !== 'outline') {
        const run = sentence.frags[0]?.dataset.run ?? sentence.block.el.dataset.run;
        if (run) {
          const pill = [...this.article.root.querySelectorAll(`.pill[data-run="${run}"]`)].find(
            el => this.shows(el) && !el.matches('.pill.open'),
          );
          const pillRect = pill && this.firstVisibleRect(pill);
          if (pillRect) return this.spreadOfRect(pillRect);
        }
        for (let k = n - 1; k >= (section?.sentences[0]?.n ?? n); k--) {
          const prev = [...this.article.root.querySelectorAll(`.s[data-s="${k}"]`)].find(el => this.shows(el));
          const prevRect = prev && this.firstVisibleRect(prev);
          if (prevRect) return this.spreadOfRect(prevRect);
        }
      }
      if (section) {
        const secTarget =
          (this.lens === 'outline' && [section.headingEl, section.callout].find(el => this.shows(el))) ||
          [...section.body.querySelectorAll('.s, .pill')].find(el => this.shows(el)) ||
          section.el;
        const secRect = secTarget && this.firstVisibleRect(secTarget);
        if (secRect) return this.spreadOfRect(secRect);
      }
    }
    const ratio = Number.isFinite(place.ratio) ? place.ratio : 0;
    return Math.max(0, Math.min(this.spreads - 1, Math.round(ratio * (this.spreads - 1))));
  }

  restoreScrollForPlace(place) {
    if (!this.article || !place) return;
    if (place.atTop) {
      this.quiet(240);
      scrollToY(0);
      return;
    }
    const n = Number(place.n);
    const sentence = n ? this.article.byId.get(`s${n}`) : null;
    const first = sentence?.frags[0];
    const letter = first && place.letter > 0 ? this.letterAt(sentence, place.letter) : null;
    const section = first && this.article.sections.find(s => s.el === first.closest('.sec'));
    const heading =
      !letter &&
      section?.headingEl &&
      section.el.querySelector('.s') === first &&
      this.shows(section.headingEl) &&
      this.roomUnder(section);
    const element = heading ? section.headingEl : first;
    if (element) {
      const line = this.insets.top + 16;
      const anchor = {
        sentence: String(n),
        element,
        section: section?.el ?? null,
        offset: line,
        line,
        letter: letter && { ...letter, top: line },
      };
      this.restoreAnchor(anchor);
      this.settle(anchor);
    } else if (Number.isFinite(place.ratio)) {
      this.settling?.disconnect();
      this.quiet(240);
      scrollToY(place.ratio * (document.scrollingElement.scrollHeight - innerHeight));
    }
  }

  /* Appearance */

  applyAppearance() {
    const { theme, font, size, width, leading } = this.settings;
    this.root.classList.add('restyling');
    this.root.dataset.theme = theme;
    this.root.dataset.font = font;
    this.root.dataset.width = width;
    this.root.dataset.leading = leading;
    this.root.style.setProperty('--size', `${size}px`);
    const em = { narrow: 29, medium: 33, wide: 38 }[width] ?? 33;
    const scale = { charter: 0.94, sans: 0.9 }[font] ?? 1;
    this.measure = Math.round(em * size * scale);
    this.root.style.setProperty('--measure-px', `${this.measure}px`);
    this.bookTurn?.syncHostAttrs();
    requestAnimationFrame(() => requestAnimationFrame(() => this.root.classList.remove('restyling')));
    this.outline?.place();
  }

  setAppearance(changes) {
    // Her change, from the app's sheet: no hold puts the page back after it.
    if (this.bookTurn?.active) this.bookTurn.cancel({ snap: true });
    this.settling?.disconnect();
    this.settlingAnchor = null;
    cancelAnimationFrame(this.appearanceFrame);
    this.appearanceFrame = 0;
    this.keepPlace();
    this.forgetPace({ skipSpread: true });
    const anchor = this.article ? this.captureAnchor() : null;
    const movesAtStart = this.moves;
    Object.assign(this.settings, changes);
    this.applyAppearance();
    if (this.isSpread() && this.article) {
      this.updateSpreadMetrics();
      this.appearanceFrame = requestAnimationFrame(() => {
        this.appearanceFrame = 0;
        if (!this.article || !this.isSpread()) return;
        this.updateSpreadMetrics();
        if (anchor && this.moves === movesAtStart) this.restoreAnchor(anchor);
        this.onFrame();
      });
    } else if (anchor) {
      this.appearanceFrame = requestAnimationFrame(() => {
        this.appearanceFrame = 0;
        if (this.article && this.moves === movesAtStart) this.restoreAnchor(anchor);
      });
    }
  }

  setIdeas(changes) {
    if (this.bookTurn?.active) this.bookTurn.cancel({ snap: true });
    const before = { ...this.settings };
    const anchor = this.isSpread() && this.article ? this.captureAnchor() : null;
    Object.assign(this.settings, changes);
    if (before.emphasis !== this.settings.emphasis) this.updateSkim();
    let relaid = false;
    if (before.bridges !== this.settings.bridges) {
      applyBridges(this.runs, this.bridges, { on: this.settings.bridges });
      this.dispatchMarks();
      this.updateDock();
      relaid = true;
    }
    if (before.regroup !== this.settings.regroup || before.cards !== this.settings.cards) {
      this.startLists();
      relaid = true;
    }
    if (relaid && this.isSpread() && this.article) {
      this.updateSpreadMetrics();
      if (anchor) this.restoreAnchor(anchor);
      this.onFrame();
    }
  }

  /* Lenses */

  setLens(lens, { anchor = true, remember = true } = {}) {
    if (this.bookTurn?.active) this.bookTurn.cancel({ snap: true });
    this.highlighter?.dismiss();
    if (!LENSES.includes(lens)) lens = 'skim';
    const prevLens = this.lens;
    if (remember) this.wantedLens = null;
    if (anchor) this.keepPlace();
    const reusePreOutline =
      anchor &&
      this.article &&
      this.isSpread() &&
      prevLens === 'outline' &&
      lens !== 'outline' &&
      !this.outlineMoved &&
      this.preOutlineAnchor &&
      this.article.root.contains(this.preOutlineAnchor.section ?? this.preOutlineAnchor.element);
    const keep = anchor && this.article ? (reusePreOutline ? this.preOutlineAnchor : this.captureAnchor()) : null;
    if (this.isSpread() && lens === 'outline' && prevLens !== 'outline') {
      this.preOutlineAnchor = keep;
      this.outlineMoved = false;
    } else if (lens !== 'outline') {
      this.preOutlineAnchor = null;
      this.outlineMoved = false;
    }
    this.closeRuns();
    this.lens = lens;
    this.root.dataset.lens = lens;
    for (const block of this.article?.root.querySelectorAll('.tb.lit') ?? []) block.classList.remove('lit');
    if (lens === 'outline') this.outline?.foldAll();
    else this.outline?.hide();
    this.updateSkim();
    if (this.isSpread() && this.article) this.updateSpreadMetrics();
    // The page moves with the change, not by the person's hand, even where
    // there is nothing to hold in place.
    if (anchor && this.article) this.quiet();
    if (keep) {
      this.restoreAnchor(keep);
      this.settle(keep);
    }
    if (remember) {
      this.settings.lens = lens;
      if (this.book) this.explicitBookLens = true;
      native.post('setting', { name: 'lens', value: lens, ...this.chapterTag() });
    }
    this.paceTracker.setLens(lens, { hasKeys: this.keys.size > 0 });
    this.forgetPace({ skipSpread: true });
    this.updateDock();
    if (lens !== prevLens) this.scheduleScreenChanged('lens');
  }

  // Skimming: the fades and the accent color. A phone has no ⌥ to hold, so
  // Skim keeps them on until you leave it; the outline has them while you fling.
  updateSkim() {
    const hasKeys = this.keys.size > 0;
    const lensFades = this.lens === 'skim' || this.lens === 'outline';
    const stays = this.lens === 'skim';
    const fades = hasKeys && (lensFades || this.xray);
    const wasFading = this.root.classList.contains('fades');
    this.root.classList.toggle('has-keys', hasKeys);
    this.root.classList.toggle('fades', fades);
    // WebKit leaves a fade that was waiting to come back stuck halfway when
    // the fades stop altogether, as when you leave Skim; finish it by hand.
    if (wasFading && !fades) {
      for (const animation of document.getAnimations()) {
        if (animation.transitionProperty === 'color') animation.cancel();
      }
    }
    this.root.classList.toggle('skimming', Boolean(fades && ((lensFades && (this.scrolling || stays)) || this.xray)));
    this.root.classList.toggle('emphasis', Boolean(this.settings.emphasis && (lensFades || this.xray)));
    this.bookTurn?.syncHostAttrs();
    this.paceTracker.setHasKeys(hasKeys);
  }

  // Holding the Skim button shows the key sentences without scrolling.
  setXray(on) {
    const next = Boolean(on) && this.keys.size > 0 && this.lens !== 'supercut';
    if (this.xray === next) return;
    this.xray = next;
    this.updateSkim();
  }

  // Whether this lens shows an element, by its first line or the one given.
  // The outline lays a folded section out whole under its note, but only the
  // lines above the note show: a line shows when most of it is above the note.
  shows(element, line = element?.getClientRects()[0]) {
    if (!line) return false;
    const fold = this.lens === 'outline' && element.closest('.sec.foldable:not(.open) > .sec-fold');
    if (!fold || element.closest('.callout')) return true;
    return (line.top + line.bottom) / 2 < fold.querySelector(':scope > .callout').getBoundingClientRect().top;
  }

  // Whether an element starts above the line a change of lens holds: then
  // what folds or goes in there moves her line.
  above(element) {
    const box = this.firstVisibleRect(element);
    if (!box) return false;
    if (this.isSpread()) return box.left < this.insets.left + this.spreadPad - 4;
    return box.top < this.insets.top + 24;
  }

  // The sentence at the top of the screen, so changing how much shows never
  // loses your place. In the outline it can also be a section's heading, its
  // note, or the opening lines above the note, which let taps through.
  captureAnchor(from = this.insets.top + 24, step = 18) {
    if (!this.article) return null;
    const regions = this.isSpread()
      ? (() => {
          const colW = this.spreadCol;
          const maxY = Math.max(from + step, innerHeight - this.insets.bottom - 18);
          return Array.from({ length: this.pagesPerSpread }, (_, page) => {
            const pageLeft = this.insets.left + page * this.pageWidth + this.spreadPad;
            return {
              pageLeft,
              pageRight: pageLeft + colW,
              xs: [pageLeft + Math.min(40, colW / 3), pageLeft + colW / 2],
              fromY: Math.max(from, this.insets.top + 14),
              maxY,
            };
          });
        })()
      : (() => {
          const docBox = this.article.root.querySelector('.doc-body')?.getBoundingClientRect();
          if (!docBox) return [];
          // Near the start of a line, or else in the middle of the column: at large
          // sizes a list indents its text past the first.
          return [
            {
              pageLeft: -Infinity,
              pageRight: Infinity,
              xs: [docBox.left + Math.min(40, docBox.width / 3), docBox.left + docBox.width / 2],
              fromY: from,
              maxY: innerHeight * 0.6,
            },
          ];
        })();

    for (const region of regions) {
      for (let y = region.fromY; y < region.maxY; y += step) {
        for (const x of region.xs) {
          // A pill's tap area reaches over the lines around it: through it, the
          // line there, and the pill only on its own line of words.
          const hit = document.elementsFromPoint(x, y).find(element => !element.matches('.pill') || this.onWords(element, y));
          let target =
            hit?.closest?.('.s, .pill, .callout, figure, h2, h3, h4, .tb, pre') ??
            hit?.closest?.('.spine[data-lens="outline"] .sec.foldable:not(.open) > .sec-fold') ??
            // Notes and references have no sentences: the note itself.
            hit?.closest?.('.back-matter li, .back-matter p');
          if (!target || !this.article.root.contains(target)) continue;
          // An element's line at the top of the screen, of the lines it shows.
          const lineOf = element =>
            [...element.getClientRects()].find(
              rect =>
                rect.bottom > y &&
                (!this.isSpread() || (rect.right > region.pageLeft - 2 && rect.left < region.pageRight + 2)) &&
                this.shows(element, rect),
            );
          // Between two lines of a paragraph, or on a section's opening lines in
          // the outline: the sentence or pill on that line.
          if (target.matches('.tb, .sec-fold')) {
            target = [...target.querySelectorAll('.s, .pill')].find(lineOf);
            if (!target) continue;
          }
          // A pill stands for the first sentence it holds.
          const run = target.matches('.pill') ? this.runs.find(entry => entry.id === target.dataset.run) : null;
          const sentence = target.closest('.s')?.dataset.s ?? run?.hidden[0]?.n;
          // Its line at the top of the screen, and the first letter on it. A
          // note's last line starts with its "Read the section" pill, which the
          // caret doesn't enter from the note's edge: there, the letter the scan
          // is on.
          const line = lineOf(target) ?? target.getBoundingClientRect();
          const at = Math.min(Math.max(y, line.top + 2), line.bottom - 2);
          // The line starts at its right edge in a right-to-left piece. At its
          // left, its end, the caret found the space it wraps at, and no letter
          // was kept (reader review of 4c60ed3).
          const start = getComputedStyle(target).direction === 'rtl' ? line.right - 1 : line.left + 1;
          const letter = this.firstLetter(target, start, at) ?? (target.matches('.callout') ? this.firstLetter(target, x, at) : null);
          // A note counts by its words, not the space around them.
          if (target.matches('.callout') && !letter) continue;
          const offset = target.getBoundingClientRect().top;
          return {
            sentence,
            element: target,
            section: target.closest('.sec'),
            offset,
            line: letter?.top ?? line.top + this.inset(target),
            letter,
            pageLeft: region.pageLeft,
            pageRight: region.pageRight,
          };
        }
      }
    }
    return null;
  }

  // The anchor's first letter on the line at the top of the screen: another
  // lens can wrap a sentence's lines differently, and a sentence split by a
  // link or emphasis has several fragments. A pill stands for its sentences.
  firstLetter(target, x, y) {
    if (!target.matches('.s, .callout, h2, h3, h4, li, p')) return null;
    const caret = document.caretRangeFromPoint(x, y);
    const node = caret?.startContainer;
    if (node?.nodeType !== Node.TEXT_NODE || !node.length || !target.contains(node)) return null;
    // A letter, not the space a line wraps at.
    let at = Math.min(caret.startOffset, node.length - 1);
    while (at < node.length - 1 && /\s/.test(node.data[at])) at++;
    const letter = { node, at };
    const box = this.letterBox(letter);
    // On that line, not one the caret found nearby.
    return box && box.top <= y + 2 && box.bottom >= y - 2 ? { ...letter, top: box.top } : null;
  }

  // Where a letter is now, if this lens shows it.
  letterBox({ node, at }) {
    const parent = node.isConnected ? node.parentElement : null;
    if (!this.shows(parent)) return null;
    const range = document.createRange();
    range.setStart(node, at);
    range.setEnd(node, at + 1);
    const box = range.getClientRects()[0];
    // The outline shows a folded section's lines only above its note.
    return box && this.shows(parent, box) ? box : null;
  }

  // How far below its edge a pill's line of words sits: its padding, 13
  // points deep at the largest size.
  inset(element) {
    return element.matches('.pill') ? parseFloat(getComputedStyle(element).paddingTop) : 0;
  }

  // Whether a pill's words are at this height.
  onWords(pill, y) {
    return [...pill.getClientRects()].some(rect => y >= rect.top + this.inset(pill) && y <= rect.bottom);
  }

  // Puts the anchor back where it was: the letter that began its line at the
  // top, or the same sentence if this lens shows it, or else the nearest
  // thing it shows in the same section, never one from another chapter.
  restoreAnchor(anchor) {
    const letter = anchor.letter && this.letterBox(anchor.letter);
    if (letter) {
      if (this.isSpread()) return this.goToSpread(this.spreadOfRect(letter), { smooth: false, user: false });
      return this.scrollBy(letter.top - anchor.letter.top);
    }
    // An open pill is a point the screen reader keeps, not words on the page:
    // opening every pill kept it where it was, a line above its words.
    const shown = element => this.shows(element) && !element.matches('.pill.open');
    const n = Number(anchor.sentence);
    const sentence = n ? this.article.byId.get(`s${n}`) : null;
    const section = this.article.sections.find(s => s.el === anchor.section);
    // The very fragment that was at the top, first: a sentence split by a
    // link, emphasis or a footnote mark has several. Anything else that
    // stands for it goes where its line at the top was.
    let target = shown(anchor.element) ? anchor.element : null;
    let offset = target ? anchor.offset : anchor.line;
    target ??= n && [...this.article.root.querySelectorAll(`.s[data-s="${n}"]`)].find(shown);
    if (!target && sentence && this.lens !== 'outline') {
      // The pill that holds it, or the sentence before it.
      const run = sentence.frags[0]?.dataset.run ?? sentence.block.el.dataset.run;
      if (run) target = [...this.article.root.querySelectorAll(`.pill[data-run="${run}"]`)].find(shown) ?? null;
      for (let k = n - 1; !target && k >= (section?.sentences[0]?.n ?? n); k--) {
        target = [...this.article.root.querySelectorAll(`.s[data-s="${k}"]`)].find(shown) ?? null;
      }
    }
    if (!target && section) {
      // The section's heading or note in the outline, its first words elsewhere.
      const words = [...section.body.querySelectorAll('.s, .pill')].find(shown);
      target = (this.lens === 'outline' && [section.headingEl, section.callout].find(shown)) || words || section.el;
      offset = Math.max(anchor.line, this.insets.top + 16);
    }
    if (!target) return;
    if (this.isSpread()) {
      const rect = this.firstVisibleRect(target);
      if (rect) this.goToSpread(this.spreadOfRect(rect), { smooth: false, user: false });
      return;
    }
    // A pill that stands for the words puts its line of words where theirs was.
    this.scrollBy(target.getBoundingClientRect().top + (target === anchor.element ? 0 : this.inset(target)) - offset);
  }

  scrollBy(top) {
    if (Math.abs(top) < 1) return;
    this.quiet();
    window.scrollBy({ top, behavior: 'instant' });
  }

  // Folding, fonts and pictures can move the page once a lens has changed;
  // the anchor goes back each time, until the person scrolls. Folds and fonts
  // take less than a second. A picture just above the anchor can take longer
  // on a slow network, and then pushed her line under the lens bar: the hold
  // waits for it, up to 8 seconds (reader review of 4c60ed3). An emoji in the
  // words counts too: until it comes, WebKit can wrap its line differently.
  settle(anchor) {
    this.settling?.disconnect();
    this.settlingAnchor = anchor;
    if (this.isSpread()) {
      let active = true;
      const handle = {
        disconnect: () => {
          active = false;
          if (this.settlingAnchor === anchor) this.settlingAnchor = null;
        },
      };
      this.settling = handle;
      const reapply = () => {
        if (!active || !this.article || !this.isSpread()) return;
        this.updateSpreadMetrics();
        if (this.article.root.contains(anchor.element)) this.restoreAnchor(anchor);
      };
      requestAnimationFrame(() => requestAnimationFrame(reapply));
      const above = [...this.article.root.querySelectorAll('img')].filter(
        img =>
          !img.complete &&
          anchor.element.compareDocumentPosition(img) & (Node.DOCUMENT_POSITION_PRECEDING | Node.DOCUMENT_POSITION_CONTAINED_BY),
      );
      const wait = ms => new Promise(done => setTimeout(done, ms));
      const come = img =>
        new Promise(done => {
          img.addEventListener('load', () => {
            reapply();
            done();
          }, { once: true });
          img.addEventListener('error', () => {
            reapply();
            done();
          }, { once: true });
        });
      Promise.all([wait(1000), Promise.race([Promise.all(above.map(come)), wait(8000)])]).then(() => setTimeout(() => handle.disconnect(), 100));
      return;
    }
    const observer = (this.settling = new ResizeObserver(() => this.article?.root.contains(anchor.element) && this.restoreAnchor(anchor)));
    observer.observe(this.article.root);
    const above = [...this.article.root.querySelectorAll('img')].filter(
      img =>
        !img.complete &&
        anchor.element.compareDocumentPosition(img) & (Node.DOCUMENT_POSITION_PRECEDING | Node.DOCUMENT_POSITION_CONTAINED_BY) &&
        img.getBoundingClientRect().bottom > -innerHeight,
    );
    const wait = ms => new Promise(done => setTimeout(done, ms));
    const come = img =>
      new Promise(done => {
        img.addEventListener('load', done, { once: true });
        img.addEventListener('error', done, { once: true });
      });
    // A moment after the last picture, for the page to take its size.
    Promise.all([wait(1000), Promise.race([Promise.all(above.map(come)), wait(8000)])]).then(() => setTimeout(() => observer.disconnect(), 100));
  }

  // Scrolling the reader does itself doesn't count as skimming, or as reading
  // to the end: the page stays placed by the reader until the person scrolls.
  quiet(ms = 160) {
    this.quietUntil = performance.now() + ms;
    this.placed = true;
  }

  /* Notes */

  dispatchMarks() {
    cancelAnimationFrame(this.marksFrame);
    this.marksFrame = requestAnimationFrame(() => {
      this.article?.root.dispatchEvent(new CustomEvent('spine:marks'));
      if (this.cards) this.countCards();
    });
  }

  streamKeys(ids) {
    if (!this.article) return;
    this.root.classList.add('live');
    const fresh = [];
    for (const id of ids) {
      if (this.keys.has(id)) continue;
      const sentence = this.article.byId.get(id);
      if (!sentence) continue;
      this.keys.add(id);
      for (const frag of sentence.frags) {
        frag.classList.add('k', 'fresh');
        fresh.push(frag);
      }
    }
    setTimeout(() => fresh.forEach(frag => frag.classList.remove('fresh')), 1700);
    this.resumeLens();
    this.updateSkim();
    if (fresh.length) this.keysChanged();
    this.dispatchMarks();
    this.updateDock();
  }

  setKeys(keys) {
    const before = this.keys;
    this.keys = new Set(keys);
    for (const sentence of this.article.sentences) {
      const key = this.keys.has(sentence.id);
      for (const frag of sentence.frags) frag.classList.toggle('k', key);
    }
    this.resumeLens();
    this.updateSkim();
    if (!sameSet(before, this.keys)) this.keysChanged();
  }

  // Skim now fades other sentences than the ones she was reading.
  keysChanged() {
    if (this.lens === 'skim') this.forgetPace({ skipSpread: true });
  }

  resumeLens() {
    if (!this.wantedLens || !this.keys.size || this.lens !== 'read') return;
    const lens = this.wantedLens;
    this.wantedLens = null;
    this.setLens(lens, { remember: false });
  }

  applyTitle(title) {
    if (!title || !this.article || this.book || !this.article.meta.untitled) return;
    if (this.article.meta.title === title) return;
    this.article.meta.title = title;
    setText(this.titleEl, title);
    if (this.isSpread()) this.updateSpreadMetrics();
    native.post('articleTitle', { articleID: this.articleID, title });
  }

  applyNotes(notes, { settled = false, partial = false } = {}) {
    if (!this.article) return;
    if (notes.title) this.applyTitle(notes.title);
    const keys = new Set(notes.keySentences ?? []);
    if (keys.size || !partial) this.setKeys(keys);
    if (settled && notes.collapseFolds) {
      const folds = new Set(notes.collapseFolds);
      if (!this.runKeys || !sameSet(keys, this.runKeys) || !sameSet(folds, this.runFolds)) {
        // Her place first: holding her line, the page moves quietly, and the
        // save her stop had coming posted nothing (reader review of 4c60ed3).
        if (this.lens === 'supercut') this.keepPlace();
        const anchor = this.lens === 'supercut' ? this.captureAnchor() : null;
        clearRuns(this.runs, this.article.root);
        this.runs = computeRuns(this.article, keys, folds);
        applyRuns(this.runs);
        applyBridges(this.runs, this.bridges, { on: this.settings.bridges });
        this.runKeys = keys;
        this.runFolds = folds;
        if (this.lens === 'supercut') this.forgetPace({ skipSpread: true });
        if (this.isSpread()) this.updateSpreadMetrics();
        if (anchor) this.restoreAnchor(anchor);
      }
    }
    if (!partial) {
      this.notes = notes;
      if (notes.chapters?.length && !this.chaptered) {
        // Outline shows the chapters ChatGPT suggests, and their headings
        // went in above her line with nothing holding it: the notes' holds
        // that came next kept the line they had pushed up to her, a chapter
        // back at a chapter's start (second reader review of f9700cb).
        const hold = this.lens === 'outline' && this.above(this.article.byId.get(notes.chapters[0].start)?.frags[0]);
        if (hold) this.keepPlace();
        const anchor = hold ? this.captureAnchor() : null;
        this.chaptered = applyChapters(this.article, notes.chapters);
        if (this.isSpread()) this.updateSpreadMetrics();
        if (anchor) {
          this.quiet();
          this.restoreAnchor(anchor);
        }
        if (this.chaptered) notes.chapters.forEach((chapter, index) => this.applySection(index, chapter.summary));
      }
      for (const [index, summary] of Object.entries(notes.sections ?? {})) this.applySection(Number(index), summary);
      this.postSections();
    }
    if (this.isSpread()) this.updateSpreadMetrics();
    this.dispatchMarks();
    this.updateDock();
  }

  // A note folds its section at once in Outline, and her line holds as a
  // change of lens holds it. Read again had opened every chapter with her
  // line held, and Stop or the new notes folded them back with nothing
  // holding it: she landed at the end of the page, and her next scroll
  // finished the piece (reader review of f9700cb). Only a new note on a
  // section that starts above her line moves it. Held for one below, or for
  // the notes above that each new one applies again, a flick lost what it
  // moved as each note came (second reader review of f9700cb). A note below
  // her line is no move of hers either: her place is saved before it folds,
  // and the page stays placed until she scrolls, with no quiet window that
  // would swallow a flick. The fold drew the page's end onto her screen,
  // and the piece was marked Finished while she read (reader review of the
  // second fixes to f9700cb).
  applySection(index, summary) {
    const fresh = Boolean(summary) && this.outline.summaries.get(index) !== summary;
    const hold = this.lens === 'outline' && fresh && this.above(this.article?.sections[index]?.el);
    const below = this.lens === 'outline' && fresh && !hold;
    if (hold || below) this.keepPlace();
    const anchor = hold ? this.captureAnchor() : null;
    this.outline.set(index, summary);
    if (this.lens === 'outline') this.outline.place();
    if (this.isSpread()) this.updateSpreadMetrics();
    if (hold) this.quiet();
    else if (below) this.placed = true;
    if (anchor) {
      this.restoreAnchor(anchor);
      this.settle(anchor);
    }
    this.updateDock();
    this.postSectionsSoon();
  }

  applyBridges(bridges, { fresh = false } = {}) {
    this.bridges = { ...this.bridges, ...bridges };
    if (fresh) {
      // Only the bridges that just arrived fade in.
      for (const run of this.runs) {
        if (run.pill && bridges[run.key]) setBridge(run.pill, this.settings.bridges ? bridges[run.key] : null, true);
      }
    } else applyBridges(this.runs, this.bridges, { on: this.settings.bridges });
    if (this.isSpread()) this.updateSpreadMetrics();
    this.dispatchMarks();
    this.updateDock();
  }

  applyLists(lists) {
    this.lists = lists;
    this.startLists();
  }

  startLists() {
    this.regroup?.stop();
    this.cards?.stop();
    this.regroup = null;
    this.cards = null;
    if (!this.lists || !this.article) return;
    if (this.settings.regroup && Object.keys(this.lists.groupings).length) {
      this.regroup = new Regroup(this.article, this.lists.groupings);
      // The button steps aside on a phone (display: contents), so its words
      // carry its role for VoiceOver.
      for (const { control } of this.regroup.found) {
        const words = control.line.querySelector('.regroup-trigger > span');
        words?.setAttribute('role', 'button');
        words?.setAttribute('aria-label', `${squash(control.line.textContent)} Choose another grouping`);
      }
    }
    if (this.settings.cards && Object.keys(this.lists.carousels).length) {
      this.cards = new Cards(this.article, this.lists.carousels);
      this.countCards();
    }
  }

  // Above each row of cards, what they hold and "2 of 6", kept in step as
  // you swipe. Rows are made again when marks change, so this runs again then.
  countCards() {
    for (const row of this.article.root.querySelectorAll('.carousel')) {
      if (row.querySelector('.carousel-head')) continue;
      const track = row.querySelector('.carousel-track');
      const cards = [...track.children];
      if (cards.length < 2) continue;
      const head = document.createElement('div');
      head.className = 'carousel-head';
      head.setAttribute('aria-hidden', 'true');
      const label = document.createElement('span');
      label.className = 'carousel-label';
      label.textContent = row.getAttribute('aria-label') ?? '';
      const count = document.createElement('span');
      count.className = 'carousel-count';
      head.append(label, count);
      const update = () => {
        const left = track.getBoundingClientRect().left;
        const pad = this.isSpread() ? 0 : parseFloat(getComputedStyle(this.root).getPropertyValue('--gutter')) || 22;
        let at = 0;
        let best = Infinity;
        cards.forEach((card, index) => {
          const distance = Math.abs(card.getBoundingClientRect().left - left - pad);
          if (distance < best) {
            best = distance;
            at = index;
          }
        });
        count.textContent = `${at + 1} of ${cards.length}`;
      };
      track.addEventListener('scroll', update, { passive: true });
      row.prepend(head);
      update();
    }
  }

  saveNotes(saved) {
    this.savedNotes = saved;
    native.post('notes', {
      notes: saved,
      ...this.chapterTag(),
      title: this.article?.meta?.untitled ? (saved.notes?.title ?? null) : null,
      supercut: this.lensMinutes('supercut'),
      outline: this.lensMinutes('outline'),
      // The app works the minutes out again from these when her pace changes.
      supercutWords: this.lensWords('supercut'),
      outlineWords: this.lensWords('outline'),
    });
  }

  setAI(state, detail = {}) {
    this.ai = { state, ...detail };
    this.root.dataset.ai = state;
    if (state === 'ready' || state === 'error') this.root.classList.remove('live');
    // Without notes, the lenses that need them show the text as written; the
    // chosen lens comes back as soon as notes arrive. A failed read that
    // puts back the notes it cleared stays in its lens, as Stop does: in
    // Outline, the lens went with nothing holding her line, and the notes it
    // put back held the line it had moved to (both reader reviews of
    // f9700cb).
    if (!this.explicitBookLens && STOPPED.includes(state) && !this.keys.size && this.lens !== 'read' && !(state === 'error' && this.restores(this.analysis))) {
      this.wantedLens = this.lens;
      this.setLens('read', { remember: false, anchor: false });
    }
    native.post('ai', {
      state,
      progress: detail.progress ?? null,
      phase: detail.phase ?? null,
      message: detail.message ?? null,
      code: detail.code ?? null,
      model: detail.model ?? null,
      at: detail.at ?? null,
      cached: Boolean(detail.cached),
      supercut: this.lensMinutes('supercut'),
      words: this.article?.words ?? 0,
    });
    if (state === 'ready' && !detail.cached) native.post('haptic', { style: 'success' });
    this.updateDock();
  }

  // Reading again, from the reader's own choice. The notes on the page stay
  // until a new read can start: signed in, with the reader's agreement. If
  // that read fails or is stopped before any new notes arrive, as when OpenAI
  // turns the plan down, the notes it cleared come back.
  read(force = true, approved = true) {
    if (!this.article) return;
    // Trying again after a read failed tries that read again: afresh, if
    // that's what the reader asked for.
    if (this.ai.state === 'error' && this.ai.force) force = true;
    this.analysis?.cancel();
    const shown = this.notes && this.keys.size ? { notes: this.notes, saved: this.savedNotes, bridges: this.bridges, summaries: new Map(this.outline.summaries) } : null;
    let line = null;
    if (force && this.access.ready && this.access.consent) {
      // Her line stays at the top as the folds open, held as a change of lens
      // holds it. Nothing held it: on an iPhone that doesn't keep what shows
      // in place, the page grew under her and showed a quarter of the piece
      // further back, and when the new notes folded it, or Stop put the old
      // ones back, that place was saved as hers (reader review of 4c6cf85).
      const folded = this.lens === 'supercut' || this.lens === 'outline';
      if (folded) this.keepPlace();
      const anchor = folded ? this.captureAnchor() : null;
      line = anchor;
      clearRuns(this.runs, this.article.root);
      this.runs = [];
      this.runKeys = null;
      this.bridges = {};
      this.setKeys([]);
      this.outline.summaries.clear();
      for (const section of this.article.sections) section.el.classList.remove('foldable', 'open');
      this.outline.hide();
      this.savedNotes = null;
      if (this.isSpread()) this.updateSpreadMetrics();
      if (folded) this.quiet();
      if (anchor) {
        this.restoreAnchor(anchor);
        this.settle(anchor);
      }
    }
    const analysis = (this.analysis = new Analysis(this));
    analysis.cleared = shown && { ...shown, line, moves: this.moves };
    analysis.start({ force, approved }).then(() => {
      if (this.analysis === analysis && this.ai.state === 'error') this.putBack(analysis);
    });
  }

  // Whether a read that failed or was stopped puts back the notes it cleared:
  // none of its own have arrived.
  restores(analysis) {
    return Boolean(analysis?.cleared) && !this.keys.size && !this.outline.summaries.size;
  }

  // Puts back the notes a read cleared, and with them the line she had at the
  // top, if she hasn't moved the page since. The folds held only the line the
  // page showed without them: in Outline she came back to the start of her
  // chapter, not the line of its note she was reading (reader review of
  // f9700cb). Read on, then a change of lens or size, and she went back to
  // where she had pressed Read again (second reader review of f9700cb).
  putBack(analysis) {
    if (!this.restores(analysis)) return false;
    const shown = analysis.cleared;
    const line = shown.moves === this.moves ? shown.line : null;
    this.savedNotes = shown.saved;
    this.bridges = shown.bridges;
    this.applyNotes(shown.notes, { settled: true });
    for (const [index, summary] of shown.summaries) this.applySection(index, summary);
    if (line) {
      this.restoreAnchor(line);
      // A pill the read took away holds nothing: the line that shows now.
      this.settle(this.article.root.contains(line.element) ? line : (this.captureAnchor() ?? line));
    }
    return true;
  }

  // Stopped before any new notes arrive, the piece keeps the notes it had,
  // ready as they were.
  stop() {
    this.analysis?.cancel();
    if (this.putBack(this.analysis)) this.setAI('ready', { model: this.savedNotes?.model, at: this.savedNotes?.createdAt, cached: true });
    else this.setAI('paused');
  }

  // The app signed in, or the reader agreed: read now if it was waiting for
  // that, afresh if that's what the reader asked for.
  setAccess(access) {
    Object.assign(this.access, access);
    if (!this.article) return;
    const approved = Boolean(this.analysis?.approved);
    if (this.book && !approved && (!this.access.bookMapConsent || !this.access.autoRead)) return;
    if (['no-key', 'consent'].includes(this.ai.state) && this.access.ready && this.access.consent) {
      this.read(Boolean(this.ai.force), approved);
    }
  }

  toast(message, options = {}) {
    native.post('toast', { message, ...options });
  }

  /* What the app's chrome shows */

  // How many words a lens asks her to read, once its notes are in.
  lensWords(lens) {
    const article = this.article;
    if (!article) return null;
    if (lens === 'read') return article.words;
    if (lens === 'skim') {
      if (!this.keys.size) return null;
      return article.sentences.reduce(
        (sum, sentence) => sum + (this.keys.has(sentence.id) || sentence.lead ? sentence.words : 0),
        0,
      );
    }
    if (lens === 'supercut') {
      if (!this.runKeys) return null;
      return supercutWords(article, this.runs, this.bridges, this.settings.bridges);
    }
    if (lens === 'outline') {
      if (!this.outline?.summaries.size) return null;
      return this.outline.words();
    }
    return null;
  }

  lensMinutes(lens) {
    const words = this.lensWords(lens);
    return words === null ? null : minutes(words, this.wpm);
  }

  updateDock() {
    if (!this.article) return;
    const state = this.ai.state;
    const working = state === 'reading' || state === 'bridging';
    const stopped = STOPPED.includes(state);
    const lenses = {};
    for (const lens of LENSES) {
      const time = this.lensMinutes(lens);
      const ready = time !== null;
      const outlineEmpty = lens === 'outline' && state === 'ready' && !ready;
      lenses[lens] = {
        minutes: time,
        waiting: !ready && working,
        unavailable: lens !== 'read' && !ready && (stopped || outlineEmpty),
        empty: outlineEmpty,
      };
    }
    const signature = JSON.stringify([this.lens, lenses]);
    if (signature !== this.dockSignature) {
      this.dockSignature = signature;
      native.post('lenses', { lens: this.lens, lenses });
    }
    this.updateMeter();
  }

  updateMeter() {
    if (!this.article) return;
    let fraction;
    if (this.isSpread()) {
      if (this.spreads > 1) fraction = Math.min(1, Math.max(0, this.spread / (this.spreads - 1)));
      else fraction = !this.placed && !this.article.meta.preview ? 1 : 0;
    } else {
      const scroller = document.scrollingElement;
      const max = scroller.scrollHeight - innerHeight;
      fraction = max > 0 ? Math.min(1, Math.max(0, scrollY / max)) : 0;
    }
    const total = this.lensMinutes(this.lens) ?? this.lensMinutes('read');
    const left = Math.max(0, Math.round(total * (1 - fraction)));
    // The end of a preview isn't the end of the piece, and an end the person
    // didn't scroll to, as after a change of lens, isn't read. Once she has
    // read to it, the end stays finished in every lens. A piece that says
    // Finished keeps saying it wherever the reader itself puts the page, as a
    // change of lens at the end does, until she scrolls.
    const end =
      (this.isSpread() ? (this.spreads > 1 ? this.spread >= this.spreads - 1 : !this.placed) : fraction > END) &&
      !this.article.meta.preview;
    if (end && !this.placed) this.readToEnd = true;
    const finished = end ? this.readToEnd : this.placed && this.finished;
    this.finished = finished;
    const meter = `${Math.round(fraction * 100)}|${left}|${finished}`;
    if (meter === this.meter) return;
    this.meter = meter;
    native.post('meter', { fraction, left, finished });
  }

  // The sections, for the contents sheet.
  contents() {
    if (!this.article) return [];
    let current = null;
    const entries = [];
    if (this.isSpread()) {
      const docLeft = this.article.root.getBoundingClientRect().left;
      const half = Math.max(1, this.pageWidth);
      const currentEdge = this.spread * this.pagesPerSpread + 0.6;
      const markCol = this.spread >= this.spreads - 1 ? this.totalPages : currentEdge;
      for (const section of this.article.sections) {
        if (!section.headingEl) continue;
        const rects = [...section.el.getClientRects()].filter(r => r.width > 0 || r.height > 0);
        const firstRect = rects[0] ?? this.firstVisibleRect(section.headingEl);
        const lastRect = rects.at(-1) ?? firstRect;
        const startCol = firstRect ? Math.max(0, Math.floor(Math.max(0, firstRect.left - docLeft + 1) / half)) : 0;
        const endCol = lastRect ? Math.max(startCol, Math.floor(Math.max(0, lastRect.right - docLeft - 1) / half)) : startCol;
        const span = Math.max(1, endCol - startCol + 1);
        const done = Math.min(1, Math.max(0, (markCol - startCol) / span));
        if (startCol <= currentEdge) current = section.index;
        entries.push({
          index: section.index,
          heading: squash(section.heading),
          synthetic: Boolean(section.synthetic),
          back: Boolean(section.back),
          summary: this.outline?.summaries.get(section.index) ?? null,
          minutes: section.words ? minutes(section.words, this.wpm) : null,
          done,
        });
      }
      return entries.map(entry => ({ ...entry, current: entry.index === current }));
    }
    const mark = scrollY + innerHeight * 0.3;
    for (const section of this.article.sections) {
      if (!section.headingEl) continue;
      const top = section.el.getBoundingClientRect().top + scrollY;
      const height = Math.max(1, section.el.offsetHeight);
      const done = Math.min(1, Math.max(0, (mark - top) / height));
      if (top <= mark) current = section.index;
      entries.push({
        index: section.index,
        heading: squash(section.heading),
        synthetic: Boolean(section.synthetic),
        back: Boolean(section.back),
        summary: this.outline?.summaries.get(section.index) ?? null,
        minutes: section.words ? minutes(section.words, this.wpm) : null,
        done,
      });
    }
    return entries.map(entry => ({ ...entry, current: entry.index === current }));
  }

  postSections() {
    clearTimeout(this.sectionsTimer);
    if (this.article) native.post('sections', { sections: this.contents() });
  }

  postSectionsSoon() {
    clearTimeout(this.sectionsTimer);
    this.sectionsTimer = setTimeout(() => this.postSections(), 400);
  }

  updateSection() {
    const current = this.contents().find(entry => entry.current)?.index ?? null;
    if (current === this.section) return;
    this.section = current;
    native.post('section', { index: current });
  }

  jump(index) {
    const section = this.article?.sections.find(s => s.index === index);
    // Its heading, unless the lens hides it, as every lens but Outline hides
    // the chapters ChatGPT suggests: then the section's first words.
    const heading = section?.headingEl;
    const target = heading?.getClientRects().length ? heading : section?.el;
    if (!target) return;
    if (this.isSpread()) {
      const firstWords = [...(section.body?.querySelectorAll('.s, .pill') ?? [])].find(el => this.shows(el));
      const rect = this.firstVisibleRect(heading?.getClientRects().length ? heading : (firstWords ?? section.el));
      if (!rect) return;
      this.quiet(900);
      this.placed = false;
      this.goToSpread(this.spreadOfRect(rect), { smooth: false, user: true });
      return;
    }
    const top = target.getBoundingClientRect().top + scrollY - this.insets.top - 16;
    this.quiet(900);
    // The person chose where to go: a short last chapter is the end, read.
    this.placed = false;
    this.moveTo(top);
  }

  scrollToTop() {
    if (this.isSpread()) {
      this.quiet(900);
      this.placed = false;
      this.goToSpread(0, { smooth: false, user: true });
      return;
    }
    this.quiet(900);
    // The person chose to start over: the top bar says what's left again.
    this.placed = false;
    this.moveTo(0);
  }

  // Where the reader takes the page at the person's request, any hold on
  // where it was ends: a late change of size put it back there. The app's
  // own buttons, as the toast's Start over, never touch the page to end it.
  moveTo(top) {
    this.settling?.disconnect();
    this.settlingAnchor = null;
    this.moves++;
    this.forgetPace();
    scrollToY(top);
  }

  /* Reading speed */

  // The app sends her pace with each article, and again whenever it changes.
  // The times on the page change where they stand; the page doesn't move. An
  // article's Up next card keeps the minutes the app worked out for it.
  setReadingSpeed({ wpm, enabled } = {}) {
    this.wpm = validWpm(wpm);
    if (typeof enabled === 'boolean') this.readingSpeedEnabled = enabled;
    this.paceTracker.setEnabled(this.readingSpeedEnabled);
    if (!this.article) return;
    this.showReadTimes();
    for (const index of this.outline.summaries.keys()) this.outline.showLength(index);
    this.dockSignature = '';
    this.meter = '';
    this.updateDock();
    this.postSections();
  }

  showReadTimes() {
    const { root, words } = this.article;
    const time = `${minutes(words, this.wpm)} min read`;
    setText(root.querySelector('.doc-byline .read-time'), time);
    setText(root.querySelector('.chapter-opener .chapter-time'), time);
    const next = this.book?.nextChapter;
    if (next?.words) setText(root.querySelector('.chapter-next .chapter-time'), this.nextChapterTime(next));
  }

  setReadingActive(active) {
    this.readingActive = Boolean(active);
    this.syncPacePaused();
  }

  syncPacePaused() {
    this.paceTracker.setPaused(!this.readingActive || document.hidden);
  }

  // The page moved, or changed what it shows, without her reading: her pace is
  // timed afresh from here. With skipSpread, from the next spread: she had read
  // some of this one before it was laid out again.
  forgetPace({ skipSpread = false } = {}) {
    this.paceAnchorN = null;
    this.lastTrackedSpread = this.spread;
    const now = this.paceTracker.now();
    if (!skipSpread) this.spreadLandedAt = now;
    this.paceTracker.onJump({ spread: this.spread }, { skipSpread: skipSpread && now - this.spreadLandedAt > LANDED_MS });
  }

  // Once a scroll of hers comes to rest: the words it moved past the top.
  paceScroll() {
    if (this.isSpread()) return;
    if (!this.paceTracker.tracking) {
      this.paceAnchorN = null;
      return;
    }
    const { n } = this.topPlace();
    if (!Number.isFinite(n)) return;
    const from = this.paceAnchorN;
    this.paceAnchorN = n;
    if (from === null) {
      this.paceTracker.onJump({ sentenceN: n });
      return;
    }
    const reads = this.sentenceFilter();
    const deltaWords = this.article.sentences.slice(from, Math.max(from, n)).reduce((sum, sentence) => sum + (reads(sentence) ? sentence.words : 0), 0);
    const viewportWords = this.wordsIn(this.readingBox()) || 200;
    this.paceTracker.onScroll({ sentenceN: n, deltaWords, viewportWords, isUser: true, skimming: false });
  }

  // Once the page shows another spread: by her turning to it, or not.
  paceSpread(user) {
    const prev = this.lastTrackedSpread;
    if (!user || prev === null || !this.paceTracker.tracking) {
      // The reader only moves the page itself to keep her place in a new layout.
      this.forgetPace({ skipSpread: !user });
      return;
    }
    const nextSpread = this.spread;
    if (nextSpread === prev) return;
    this.lastTrackedSpread = nextSpread;
    this.spreadLandedAt = this.paceTracker.now();
    const prevSpreadWords = nextSpread === prev + 1 ? this.wordsOnSpread(prev) : 0;
    this.paceTracker.onSpreadChange({ prevSpread: prev, nextSpread, prevSpreadWords, isUser: true });
  }

  wordsOnSpread(spread) {
    return this.wordsIn(this.readingBox(spread));
  }

  // The words to read in a box. A sentence that runs over the page counts on
  // each by how much of it is there, or both pages would count it whole.
  wordsIn(box) {
    const reads = this.sentenceFilter();
    let words = 0;
    for (const [n, share] of this.sentencesIn(box)) {
      const sentence = this.article.sentences[n - 1];
      if (sentence && reads(sentence)) words += sentence.words * share;
    }
    return Math.round(words);
  }

  // Which sentences this lens gives her to read: not the ones Skim fades,
  // unless she tapped their paragraph, nor the ones Supercut keeps folded. By
  // the folds, not by what has a box: a list shown as cards is a copy, and the
  // author's own has none.
  sentenceFilter() {
    if (this.lens === 'skim' && this.keys.size) {
      return sentence => this.keys.has(sentence.id) || sentence.lead || sentence.block.el.classList.contains('lit');
    }
    if (this.lens === 'supercut') {
      const folded = new Set(this.runs.filter(run => !run.pill?.classList.contains('open')).flatMap(run => run.hidden));
      return sentence => !folded.has(sentence);
    }
    return () => true;
  }

  /* Scrolling */

  onScroll() {
    if (this.isSpread()) return;
    // A page laid out again before the observer hears of it.
    if (document.scrollingElement.scrollHeight !== this.height) this.relaid();
    const quiet = performance.now() < Math.max(this.quietUntil, this.relaidAt + RELAID_MS);
    if (quiet) this.restY = scrollY;
    else {
      this.placed = false;
      this.moves++;
      this.settling?.disconnect();
    }
    if (!this.scrolling && !quiet && Math.abs(scrollY - this.restY) > innerHeight * SKIM_AFTER) {
      this.scrolling = true;
      this.updateSkim();
    }
    clearTimeout(this.screenTimer);
    clearTimeout(this.restTimer);
    this.restTimer = setTimeout(() => {
      this.restY = scrollY;
      if (this.scrolling) {
        this.scrolling = false;
        this.updateSkim();
      }
      this.recordLiveAnchor();
      this.savePositionSoon();
      this.updateSection();
      if (!quiet && !this.placed) this.paceScroll();
      this.scheduleScreenChanged('scroll');
    }, REST_MS);
    if (!this.frame) {
      this.frame = requestAnimationFrame(() => {
        this.frame = 0;
        this.onFrame();
      });
    }
  }

  onFrame({ recordAnchor = true } = {}) {
    if (!this.article) return;
    if (this.isSpread()) {
      const past = this.spread > 0;
      if (past !== this.pastTitle) {
        this.pastTitle = past;
        native.post('title', { past });
      }
    } else if (this.titleEl) {
      const past = this.titleEl.getBoundingClientRect().bottom < this.insets.top + 4;
      if (past !== this.pastTitle) {
        this.pastTitle = past;
        native.post('title', { past });
      }
    }
    this.updateMeter();
    if (recordAnchor && this.turningTo === null && !this.bookTurn?.active) this.recordLiveAnchor();
  }

  // Her place at the top, to come back to: { n, letter }. Under a heading,
  // the first sentence after it in its section: after a chapter chosen from
  // the contents, its heading is at the top, and Spine came back by the share
  // of the page instead, which Outline's folds change as they settle. Under a
  // note in Outline, which comes after its chapter's words, the chapter's
  // first. A picture or code at the top, or a subheading with no sentence
  // after it in its section, keeps the share.
  topPlace() {
    // From 14 points under the top buttons, not the 24 a change of lens reads
    // from: Continue reading puts back the very line, and a whole line just
    // under the buttons didn't count, so it came back under them. From much
    // higher, the line above the one it puts 16 points down would count. In
    // steps of 9: at size 14, a paragraph's first line a point lower fell
    // between 14 and 32, and the line under it was saved (reader review of
    // 4c60ed3).
    const anchor = this.captureAnchor(this.insets.top + 14, 9);
    if (anchor?.sentence) return this.startingOn(anchor);
    if (!anchor?.section || !anchor.element.matches('h2, h3, h4, .callout')) return { n: null };
    const spans = [...anchor.section.querySelectorAll('.s')];
    const next = spans.find(span => anchor.element.compareDocumentPosition(span) & Node.DOCUMENT_POSITION_FOLLOWING);
    return { n: Number((next ?? (anchor.element.matches('.callout') ? spans[0] : null))?.dataset.s) || null };
  }

  // Of the line at the top, the sentence that starts on it, after the end of
  // the one before, or else the one it is part of, with how far into it the
  // line starts, in letters. Coming back puts that line at the top: the
  // sentence the line began with went back to its own start, lines above, at
  // each Continue reading (reader review of b8ce9fe), and from inside a long
  // sentence, screens above at large sizes (reader review of 5e31af1). A
  // sentence a pill holds starts where the pill does: from the pill's line,
  // the key sentence before it was saved, which starts higher up (reader
  // review of 5e31af1).
  startingOn(anchor) {
    const n = Number(anchor.sentence);
    const sentence = this.article.byId.get(`s${n}`);
    const inPage = box => !this.isSpread() || (box.right > anchor.pageLeft - 2 && box.left < anchor.pageRight + 2);
    const rect = [...anchor.element.getClientRects()].find(box => box.bottom > anchor.line + 1 && inPage(box));
    if (!sentence || !rect) return { n };
    const inset = this.inset(anchor.element);
    const band = { top: rect.top + inset, bottom: rect.bottom - inset };
    const where = next => {
      const shown = next.frags[0]?.getClientRects().length ? next.frags[0] : this.runs.find(run => run.hidden[0] === next)?.pill;
      const box = shown && ([...shown.getClientRects()].find(inPage) ?? shown.getClientRects()[0]);
      if (!box || !this.shows(shown, box) || !inPage(box)) return null;
      const pad = this.inset(shown);
      return box.bottom - pad <= band.top ? 'above' : box.top + pad >= band.bottom ? 'below' : 'on';
    };
    if (where(sentence) === 'on') return { n };
    for (const next of sentence.block.sentences) {
      if (next.n <= n) continue;
      const at = where(next);
      if (at === 'on') return { n: next.n };
      if (at === 'below') break;
    }
    const letter = this.letterIn(sentence, anchor.letter);
    return letter > 0 ? { n, letter } : { n };
  }

  // How far into its sentence a letter is, in letters, if it is in it.
  letterIn(sentence, letter) {
    let count = 0;
    for (const fragment of letter ? sentence.frags : []) {
      const walker = document.createTreeWalker(fragment, NodeFilter.SHOW_TEXT);
      for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        if (node === letter.node) return count + letter.at;
        count += node.length;
      }
    }
    return undefined;
  }

  // The letter that far into a sentence.
  letterAt(sentence, offset) {
    let count = 0;
    for (const fragment of sentence.frags) {
      const walker = document.createTreeWalker(fragment, NodeFilter.SHOW_TEXT);
      for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        if (offset < count + node.length) return { node, at: offset - count };
        count += node.length;
      }
    }
    return null;
  }

  savePositionSoon() {
    clearTimeout(this.positionTimer);
    this.positionTimer = setTimeout(() => this.savePositionNow(), 700);
  }

  // Her place changes only when she moves the page. Where the reader put it,
  // for Continue reading, a change of lens or size, or every section opened
  // or folded, the place she had stays: a piece left in Read and opened in
  // Outline saved its chapter's first sentence a second later, with no
  // scroll from her, and the next Read came back screens above (reader
  // review of 5e31af1). Nor is an end she didn't scroll to saved: the app
  // marks a piece finished once a position passes the end.
  savePositionNow() {
    clearTimeout(this.positionTimer);
    if (!this.article || this.placed || this.leaving) return;
    native.post('position', { ...this.chapterTag(), ...this.topPlace(), ratio: this.pageRatio(), moved: this.moves > 0 });
  }

  scheduleScreenChanged(reason) {
    if (!this.article) return;
    clearTimeout(this.screenTimer);
    this.screenTimer = setTimeout(() => native.post('screenChanged', { reason }), 400);
  }

  screenContext() {
    if (!this.article) return null;
    const { meta } = this.article;
    return {
      articleID: this.articleID,
      url: meta.url,
      kind: this.book ? 'book' : 'article',
      title: this.book ? this.book.bookTitle : meta.title,
      byline: meta.byline || '',
      siteName: meta.siteName || '',
      chapterId: this.book?.chapterId ?? null,
      chapterIndex: this.book?.chapterIndex ?? null,
      chapterTitle: this.book?.chapterTitle ?? null,
      lens: this.lens,
      layout: this.layout.mode,
      folio: this.isSpread() ? this.folio() : null,
      ratio: this.pageRatio(),
      ...screenDetails(this.article, this.lens, this.readingBox(), {
        includeRect: true,
        sectionIndex: this.contents().find(entry => entry.current)?.index ?? null,
      }),
    };
  }

  // What the page shows right now, for the chat: the first and last sentences
  // with a line on the screen, the chapter's text they are numbered in, and
  // where that is. It only looks. Her place stays as it was, and a chapter
  // just opened answers before she has moved.
  visiblePage() {
    if (!this.article) return null;
    const shown = [...this.sentencesIn(this.readingBox()).keys()];
    return {
      chapterId: this.book?.chapterId ?? null,
      sentences: this.article.sentences.map(sentence => sentence.text),
      firstSentence: shown.length ? Math.min(...shown) : null,
      lastSentence: shown.length ? Math.max(...shown) : null,
      lens: this.lens,
      layout: this.layout.mode,
      folio: this.isSpread() ? this.folio() : null,
      chapterRatio: this.pageRatio(),
    };
  }

  // The part of the screen the words show in, or where a spread's words are
  // now: spreads lie side by side, so one that isn't showing has its place too.
  readingBox(spread = this.spread) {
    // While a page turns, the folio is already the next one's and the scroller
    // still the last one's, so pages are measured from the folio's.
    const left = this.isSpread() ? this.article.root.getBoundingClientRect().left + spread * this.spreadWidth : this.insets.left;
    let top = this.insets.top;
    let bottom = innerHeight - this.insets.bottom;
    if (bottom - top < 80) [top, bottom] = [0, innerHeight];
    return { left, right: left + this.usableWidth(), top, bottom };
  }

  sentencesIn(box) {
    return visibleSentences(this.article, box);
  }

  // Her place, saved before the reader moves the page away from it.
  keepPlace() {
    if (!this.placed) this.savePositionNow();
  }

  // The line that was at the top goes back just under the top bar, on the
  // line the reader saves from, held as a change of lens holds it: Outline's
  // folds settle after this frame and moved it most of a screen down, under
  // the chapter before (ComfortJourney). That is the sentence's first line,
  // or the line inside it where she left. A section's first sentence comes
  // back under its heading, where a jump from the contents puts it, if it
  // still shows there. Where this lens doesn't show the sentence, the pill
  // that holds it, or in Outline its chapter's heading. Without a sentence,
  // the same share of the page. Near the top, or past the end of a piece
  // read to it, she starts at the top. Past 97% she started at the top, so
  // Outline's last chapter, far down its short page, came back there (reader
  // review of b8ce9fe), and so did the last screens without a sentence,
  // which the library offers to continue.
  restorePosition(saved) {
    if (this.bookTurn?.active) this.bookTurn.cancel({ snap: false });
    if (!saved || saved.ratio > END) return;
    this.forgetPace();
    if (saved.ratio < 0.03) {
      if (!this.moves && (scrollY > 10 || (this.isSpread() && this.spread > 0))) {
        this.placed = true;
        this.liveAnchor = { atTop: true, n: null, ratio: 0 };
        this.quiet(400);
        if (this.isSpread()) this.goToSpread(0, { smooth: false, user: false });
        else scrollToY(0);
      }
      return;
    }
    // The reader is about to put the page back: the top isn't her place
    // meanwhile, and a change of lens or size saved it over the one she had.
    this.placed = true;
    this.liveAnchor = { atTop: false, ...saved };
    const article = this.article;
    requestAnimationFrame(() => {
      if (!article || article !== this.article || this.moves) return;
      if (this.isSpread()) {
        this.updateSpreadMetrics();
        const target = this.spreadForPlace(saved);
        this.goToSpread(target, { smooth: false, user: false });
        // Where she left off is where she starts reading.
        this.forgetPace();
        this.updateSection();
        this.quiet(400);
        this.toast('Picked up where you left off', { action: 'top', label: 'Start over' });
        return;
      }
      const sentence = saved.n ? this.article.byId.get(`s${saved.n}`) : null;
      const first = sentence?.frags[0];
      const letter = first && saved.letter > 0 ? this.letterAt(sentence, saved.letter) : null;
      const section = first && this.article.sections.find(s => s.el === first.closest('.sec'));
      const heading = !letter && section?.headingEl && section.el.querySelector('.s') === first && this.shows(section.headingEl) && this.roomUnder(section);
      const element = heading ? section.headingEl : first;
      if (element) {
        const line = this.insets.top + 16;
        const anchor = { sentence: String(saved.n), element, section: section?.el ?? null, offset: line, line, letter: letter && { ...letter, top: line } };
        this.restoreAnchor(anchor);
        this.settle(anchor);
      } else {
        // Any hold from before this frame ends here, as settling a new one
        // ends it above: one on the top of the page, before it was placed,
        // put her back there.
        this.settling?.disconnect();
        window.scrollTo(0, saved.ratio * (document.scrollingElement.scrollHeight - innerHeight));
      }
      this.quiet(400);
      this.toast('Picked up where you left off', { action: 'top', label: 'Start over' });
    });
  }

  // Whether a section's first words still show above the lens bar with its
  // heading at the top. A long heading at a large size, or a picture under
  // it, pushed them under the bar (reader review of b8ce9fe). A picture whose
  // page gives no size takes no room until it comes, and then did (reader
  // review of 5e31af1). An emoji or icon in the words only takes less room
  // once it comes: until then WebKit sets it wider, and its line can wrap
  // longer. Waiting for it kept the heading away for nothing (reader review
  // of 4c60ed3).
  roomUnder(section) {
    const words = [...section.body.querySelectorAll('.s, .pill')].find(element => this.shows(element));
    const line = words?.getClientRects()[0];
    const coming = img =>
      !img.complete &&
      !img.matches('.inline-img') &&
      !(Number(img.getAttribute('width')) > 0 && Number(img.getAttribute('height')) > 0) &&
      words.compareDocumentPosition(img) & Node.DOCUMENT_POSITION_PRECEDING;
    return (
      Boolean(line) &&
      ![...section.el.querySelectorAll('img')].some(coming) &&
      this.insets.top + 16 + line.bottom - section.headingEl.getBoundingClientRect().top <= innerHeight - this.insets.bottom
    );
  }

  /* Taps */

  closeRuns() {
    if (!this.article) return;
    for (const element of this.article.root.querySelectorAll('.h.open, .hb.open, .pill.open')) element.classList.remove('open');
    for (const pill of this.article.root.querySelectorAll('.pill')) pill.setAttribute('aria-expanded', 'false');
  }

  // A tap on a pill opens the text it holds, in place; a tap on that text
  // folds it again. Any number can be open at once.
  toggleRun(run, open) {
    const all = [...this.article.root.querySelectorAll(`[data-run="${run}"]`)];
    const pills = all.filter(element => element.classList.contains('pill'));
    const opening = open ?? !pills.some(pill => pill.classList.contains('open'));
    for (const element of all) element.classList.toggle('open', opening);
    for (const pill of pills) pill.setAttribute('aria-expanded', String(opening));
    native.post('haptic', { style: opening ? 'light' : 'soft' });
    if (this.isSpread()) {
      const focusEl = opening ? all.find(el => !el.classList.contains('pill')) : pills[0];
      this.onSpreadContentChanged(focusEl ?? all[0]);
    }
  }

  // Every pill or section opened, or folded, with her place kept at the top
  // as a change of lens keeps it. In Outline the page shrank as the folds
  // opened and took her to another chapter, and folding them all from the
  // middle took her to the end and finished the piece (reader review of
  // 5e31af1).
  toggleAll() {
    if (!this.article || !['supercut', 'outline'].includes(this.lens)) return null;
    if (this.bookTurn?.active) this.bookTurn.cancel({ snap: true });
    this.keepPlace();
    const keep = this.captureAnchor();
    let opening;
    if (this.lens === 'supercut') {
      const parts = [...this.article.root.querySelectorAll('.h, .hb')];
      opening = parts.some(part => !part.classList.contains('open'));
      for (const element of this.article.root.querySelectorAll('.h, .hb, .pill')) element.classList.toggle('open', opening);
      // VoiceOver says a pill is open: it said collapsed, and a double tap
      // folded it (reader review of 4c60ed3).
      for (const pill of this.article.root.querySelectorAll('.pill')) pill.setAttribute('aria-expanded', String(opening));
    } else {
      this.outlineMoved = true;
      const foldable = this.article.sections.filter(s => this.outline.summaries.has(s.index));
      opening = !foldable.every(s => s.el.classList.contains('open'));
      if (opening) this.outline.openAll();
      else this.outline.foldAll();
    }
    if (this.isSpread()) this.updateSpreadMetrics();
    this.quiet();
    if (keep) {
      this.restoreAnchor(keep);
      this.settle(keep);
    }
    return opening;
  }

  onClick(event) {
    if (!this.article) return;
    if (this.bookTurn.shouldSuppressClick()) return;
    const target = event.target;
    if (!(target instanceof Element)) return;

    const link = target.closest('a[href], a[data-jump]') ?? target.closest('sup.fn')?.querySelector('a[data-jump]');
    if (link) {
      event.preventDefault();
      const jump = link.dataset.jump;
      if (jump) {
        this.jumpTo(jump, link);
        return;
      }
      native.post('link', { href: link.href });
      return;
    }

    if (this.lens === 'supercut') {
      const pill = target.closest('.pill');
      if (pill) {
        event.preventDefault();
        this.toggleRun(pill.dataset.run);
        return;
      }
      const part = target.closest('.h.open, .hb.open');
      if (part) {
        this.toggleRun(part.dataset.run, false);
        return;
      }
    }

    // In the outline, a section's heading folds it or opens it, and back-matter
    // headings toggle notes/references (re-paginating in Book Spread).
    if (this.lens === 'outline') {
      const back = target.closest('.back-matter .sec-title');
      if (back) {
        this.scheduleScreenChanged('outline');
        this.outlineMoved = true;
        if (this.isSpread()) {
          native.post('haptic', { style: 'soft' });
          this.onSpreadContentChanged(back);
        }
        return;
      }
      const title = target.closest('.sec.foldable > .sec-title');
      const section = title && this.article.sections.find(s => s.headingEl === title);
      if (section) {
        if (section.el.classList.contains('open')) this.outline.fold(section);
        else this.outline.open(section);
        return;
      }
    }

    // A footnote number with no link: its note is that item in the notes at the end.
    const marker = target.closest('sup.fn');
    if (marker && !marker.querySelector('a')) {
      const number = parseInt(squash(marker.textContent).replace(/\D/g, ''), 10);
      const note = Number.isFinite(number) && this.footnoteItem(number);
      if (!note && this.book?.footnotes) {
        const anchor = marker.dataset.jump ?? Object.keys(this.book.footnotes).find(key =>
          key === `fn-${number}` || this.book.footnotes[key].label === squash(marker.textContent));
        if (anchor) return this.jumpTo(anchor, marker);
      }
      if (note) {
        native.post('footnote', {
          anchor: '',
          canJump: true,
          number,
          label: String(number),
          text: squash(note.textContent.replace(/↩︎?|↑/g, '')),
        });
        return;
      }
    }

    const img = target.closest('figure img');
    if (img) {
      const rect = img.getBoundingClientRect();
      native.post('image', {
        src: img.dataset.full || img.currentSrc || img.src,
        preview: img.currentSrc || img.src,
        alt: img.alt,
        caption: squash(img.closest('figure')?.querySelector('figcaption')?.textContent ?? ''),
        rect: { x: rect.left, y: rect.top, width: rect.width, height: rect.height },
      });
      return;
    }

    if (event.defaultPrevented || target.closest(INTERACTIVE)) return;
    if (!getSelection()?.isCollapsed) return;
    // On one page the words fill the edges too, and the edges still turn it.
    const step = this.edgeStep(event.clientX);
    if (!(step && this.pagesPerSpread === 1) && this.lightParagraph(target)) return;
    if (step) this.turnPage(step);
    else native.post('tap', { y: event.clientY });
  }

  // Which way a tap turns the page: back at its left edge, on at its right.
  edgeStep(x) {
    if (!this.isSpread() || !this.spreadWidth) return 0;
    const at = (x - this.insets.left) / this.spreadWidth;
    const edge = this.pagesPerSpread === 2 ? 0.18 : 0.24;
    return at <= edge ? -1 : at >= 1 - edge ? 1 : 0;
  }

  // In Skim, a tap on a faded paragraph brings it back to read in full while
  // the rest stays faded; another tap fades it again. A paragraph of key
  // sentences has nothing to bring back, so a tap there goes to the app.
  lightParagraph(target) {
    if (this.lens !== 'skim' || !this.root.classList.contains('skimming') || target.closest('img, video')) return false;
    const element = target.closest('.tb');
    const block = element && this.article.blocks.find(entry => entry.el === element);
    if (!block?.sentences.some(sentence => !sentence.lead && !this.keys.has(sentence.id))) return false;
    element.classList.toggle('lit');
    native.post('haptic', { style: 'soft' });
    return true;
  }

  onRegroupTap(event) {
    const trigger = event.target instanceof Element && event.target.closest('.regroup-trigger');
    if (!trigger || !this.regroup) return;
    event.preventDefault();
    event.stopPropagation();
    const found = this.regroup.found.find(entry => entry.control.line.contains(trigger));
    if (!found) return;
    const options = [...found.control.line.querySelectorAll('.regroup-option')].map(option => ({
      name: squash(option.textContent),
      about: option.title ?? '',
      checked: option.getAttribute('aria-checked') === 'true',
    }));
    native.post('haptic', { style: 'light' });
    native.post('regroup', { list: found.index, sentence: found.notes.sentence, options });
  }

  // The grouping chosen in the app's sheet.
  pickGrouping(list, index) {
    if (this.bookTurn?.active) this.bookTurn.cancel({ snap: true });
    const found = this.regroup?.found.find(entry => entry.index === list);
    const option = found?.control.line.querySelectorAll('.regroup-option')[index];
    if (!option) return;
    this.keepPlace();
    const anchor = this.captureAnchor();
    option.click();
    requestAnimationFrame(() => {
      if (this.isSpread()) this.updateSpreadMetrics();
      if (anchor) this.restoreAnchor(anchor);
    });
  }

  // A link to somewhere in the article: a footnote shows in a sheet, so you
  // keep your place; anything else scrolls there.
  jumpTo(anchor, link) {
    const escaped = CSS.escape(anchor);
    const target = this.article.root.querySelector(`[data-anchor="${escaped}"], #${escaped}`);
    if (!target) {
      const entry = this.book?.footnotes?.[anchor];
      if (entry?.text) native.post('footnote', { anchor, canJump: false, label: entry.label || squash(link.textContent), text: entry.text });
      return;
    }
    const note = target.closest('li') ?? target.closest('p');
    const inBack = target.closest('.back-matter') || link.closest('sup.fn');
    if (note && inBack && squash(note.textContent).length > 0) {
      native.post('footnote', {
        anchor,
        canJump: true,
        label: squash(link.textContent).replace(/^\[|\]$/g, ''),
        text: squash(note.textContent.replace(/↩︎?|↑/g, '')),
      });
      return;
    }
    if (this.isSpread()) {
      const rect = this.firstVisibleRect(target);
      if (rect) this.goToSpread(this.spreadOfRect(rect), { smooth: false, user: true });
    } else {
      const top = target.getBoundingClientRect().top + scrollY - this.insets.top - 24;
      this.moveTo(top);
    }
    target.animate(
      [{ backgroundColor: 'color-mix(in srgb, var(--accent) 18%, transparent)' }, { backgroundColor: 'transparent' }],
      { duration: 1600, easing: 'ease-out' },
    );
  }

  // The nth note in the notes at the end of the piece.
  footnoteItem(number) {
    for (const section of this.article.sections.filter(s => s.back)) {
      const items = [...section.body.querySelectorAll(':scope > ol > li, :scope > ul > li')];
      if (items[number - 1]) return items[number - 1];
    }
    return null;
  }

  // Scrolls to a footnote the sheet showed.
  showAnchor(anchor, number) {
    if (!anchor && number) {
      const item = this.footnoteItem(number);
      if (item) return this.showBlock(item);
      return;
    }
    const escaped = CSS.escape(anchor);
    const target = this.article?.root.querySelector(`[data-anchor="${escaped}"], #${escaped}`);
    const block = target?.closest('li, p') ?? target;
    if (block) this.showBlock(block);
  }

  showBlock(block) {
    const section = block.closest('.back-matter');
    if (section && this.lens === 'outline') section.classList.add('open');
    if (this.isSpread()) {
      this.updateSpreadMetrics();
      const rect = this.firstVisibleRect(block);
      this.placed = false;
      if (rect) this.goToSpread(this.spreadOfRect(rect), { smooth: false, user: true });
    } else {
      const top = block.getBoundingClientRect().top + scrollY - this.insets.top - 24;
      // The person chose where to go: her place, to keep.
      this.placed = false;
      this.moveTo(top);
    }
    block.animate(
      [{ backgroundColor: 'color-mix(in srgb, var(--accent) 18%, transparent)' }, { backgroundColor: 'transparent' }],
      { duration: 1600, easing: 'ease-out' },
    );
  }

  placeAtChapterEnd() {
    this.placed = true;
    if (this.isSpread()) this.goToSpread(this.spreads - 1);
    else scrollToY(document.scrollingElement.scrollHeight);
    this.recordLiveAnchor();
  }

  chapterMarks(items) {
    return items.filter(item => !item.chapter || item.chapter === this.book.chapterId);
  }

  chapterTag() {
    return this.book ? { chapterId: this.book.chapterId } : {};
  }

  chapterBoundary(step, trigger) {
    if (!(step > 0 ? this.book?.nextChapter : this.book?.prevChapter)) return false;
    this.savePositionNow();
    native.post('chapterBoundary', { direction: step > 0 ? 'next' : 'prev', trigger });
    return true;
  }

  renderChapterNav() {
    const { nextChapter: next, prevChapter, chapterIndex } = this.book;
    const foot = this.article.root.querySelector('.doc-foot');
    const end = foot.querySelector('.end-mark');
    const nav = document.createElement('nav');
    nav.className = 'chapter-nav';
    nav.setAttribute('aria-label', 'Chapter navigation');
    const action = (name, step) => {
      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'chapter-' + name;
      button.addEventListener('click', () => {
        if (!this.bookTurn.shouldSuppressClick()) this.chapterBoundary(step, 'card');
      });
      nav.append(button);
      return button;
    };
    if (next) {
      const card = action('next', 1);
      const number = chapterIndex + 2;
      card.append(chapterLine('kicker', `Next · Chapter ${number}`), chapterLine('title', next.title));
      if (next.words) {
        // Until the next chapter is analysed, use the notes engine's expected share.
        card.append(chapterLine('time', this.nextChapterTime(next)));
      }
      if (this.book?.bookMode !== 'fiction' && next.role) card.append(chapterLine('role', next.role));
      if (this.book?.bookMode !== 'fiction' && next.summary) card.append(chapterLine('summary', next.summary));
      card.append(chapterLine('action', `Continue to Chapter ${number} →`));
    }
    if (prevChapter) action('prev', -1).textContent = '← Previous chapter';
    foot.replaceChildren(end, nav);
  }

  nextChapterTime(next) {
    return `Full ${minutes(next.words, this.wpm)} min · Supercut ~${minutes(next.words * 0.34, this.wpm)} min`;
  }

  updateBookContext(changes) {
    if (!this.book || !this.article) return;
    for (const key of ['bookContext', 'nextChapter', 'bookMode']) {
      if (key in changes) this.book[key] = changes[key];
    }
    this.article.bookContext = this.book.bookContext;
    if (changes.bookMode === 'fiction' && !this.explicitBookLens) {
      this.wantedLens = null;
      if (this.lens !== 'read') this.setLens('read', { remember: false });
    }
    if ('nextChapter' in changes || 'bookMode' in changes) {
      this.renderChapterNav();
      if (this.isSpread()) this.updateSpreadMetrics();
      if (this.book.startAtEnd && !this.moves && this.placed) this.placeAtChapterEnd();
    }
    this.updateMeter();
  }

  jumpSentence({ n, highlight }) {
    const sentence = this.article?.byId.get('s' + n);
    if (!sentence?.frags.length) return;
    const first = sentence.frags[0];
    this.highlighter.dismiss();
    this.settling?.disconnect();
    this.settlingAnchor = null;
    this.bookTurn.cancel({ snap: false });
    // Reveal the actual words even inside a closed summary or Supercut pill.
    const section = this.article.sections[sentence.sec];
    if (this.lens === 'outline' && section.el.matches('.foldable:not(.open)')) {
      section.el.classList.add('open');
      section.callout.setAttribute('aria-expanded', 'true');
      this.outlineMoved = true;
    }
    const run = first.dataset.run ?? sentence.block.el.dataset.run;
    if (this.lens === 'supercut' && run && !this.shows(first)) this.toggleRun(run, true);
    if (!this.shows(first)) this.setLens('read', { anchor: false, remember: false });
    this.quiet(400);
    this.placed = false;
    if (this.isSpread()) {
      this.updateSpreadMetrics();
      this.goToSpread(this.spreadOfRect(this.firstVisibleRect(first)), { user: true });
    } else {
      this.moveTo(first.getBoundingClientRect().top + scrollY - this.insets.top - 32);
    }
    clearTimeout(this.flashTimer);
    for (const span of this.article.root.querySelectorAll('.jump-flash')) span.classList.remove('jump-flash');
    if (highlight) {
      for (const span of sentence.frags) span.classList.add('jump-flash');
      this.flashTimer = setTimeout(() => {
        for (const span of sentence.frags) span.classList.remove('jump-flash');
      }, 1600);
    }
  }

  // The next piece in the library, at the very end of this one.
  setUpNext(next) {
    if (this.book) return;
    this.article?.root.querySelector('.up-next')?.remove();
    if (!this.article || !next?.title) return;
    const card = document.createElement('button');
    card.type = 'button';
    card.className = 'up-next';
    const label = document.createElement('span');
    label.className = 'up-next-label';
    label.textContent = 'Up next';
    const title = document.createElement('span');
    title.className = 'up-next-title';
    title.textContent = next.title;
    const meta = document.createElement('span');
    meta.className = 'up-next-meta';
    meta.textContent = [next.source, next.minutes ? `${next.minutes} min` : ''].filter(Boolean).join(' · ');
    card.append(label, title, meta);
    // Up next sits past the end: the app reads the piece to its end on the
    // tap, and nothing saved after that moves her back. Her place, posted as
    // the reader closed, undid it whenever she had scrolled to the card
    // herself (app review of 4c6cf85).
    card.addEventListener('click', () => {
      clearTimeout(this.positionTimer);
      this.leaving = true;
      native.post('next');
    });
    this.article.root.querySelector('.doc-foot')?.append(card);
    if (this.isSpread()) this.updateSpreadMetrics();
  }

  /* Taking the reading with you */

  exportText(kind) {
    const article = this.article;
    if (!article) return '';
    const head = exporter.header(article.meta);
    const supercut = () => exporter.supercutMarkdown(article, this.runs, this.bridges, this.settings.bridges);
    const outline = () => exporter.outlineMarkdown(article, this.outline.summaries);
    if (kind === 'supercut') return this.runKeys ? `${head}\n\n${supercut()}` : '';
    if (kind === 'outline') return this.outline.summaries.size ? `${head}\n\n${outline()}` : '';
    if (kind === 'obsidian') {
      return exporter.obsidianNote(article, {
        outline: this.outline.summaries.size ? outline() : '',
        supercut: this.runKeys ? supercut() : '',
      });
    }
    return `${head}\n\n${exporter.articleMarkdown(article)}`;
  }

  capabilities() {
    return {
      supercut: Boolean(this.runKeys),
      outline: Boolean(this.outline?.summaries.size),
    };
  }
}

// Where a piece the site keeps for subscribers stops: Spine has only what the
// site shows everyone, and signing in once in Spine (or sharing from Safari)
// brings the rest.
function previewNote(meta) {
  const site = meta.siteName || meta.host;
  const note = document.createElement('aside');
  note.className = 'preview-note';
  const label = document.createElement('span');
  label.className = 'preview-note-label';
  label.textContent = 'Only a preview';
  const text = document.createElement('p');
  text.textContent = `Spine has only the part of this piece that ${site} shows everyone. Sign in once in Spine to read articles from ${site} in full, or share it from Safari.`;
  const button = document.createElement('button');
  button.type = 'button';
  button.className = 'preview-note-action';
  button.textContent = 'Sign in to read the rest';
  button.addEventListener('click', event => {
    event.stopPropagation();
    native.post('signIn');
  });
  note.append(label, text, button);
  return note;
}

// Finding the article in a page's HTML, for the app's library. Runs in its own
// web view, away from the reader.
export function extract({ html, url, force = false }) {
  const doc = new DOMParser().parseFromString(html, 'text/html');
  // Relative addresses resolve against the article, not this page.
  let base = doc.querySelector('base[href]');
  if (base) base.href = new URL(base.getAttribute('href'), url).href;
  else {
    base = doc.createElement('base');
    base.href = url;
    doc.head.prepend(base);
  }
  const found = extractArticle(doc, { url, force });
  if (!found) {
    const barrier = inspectBarrier(doc, { url });
    return barrier ? { barrier: true, kind: barrier.kind, meta: barrier.meta } : null;
  }
  // A site's own "not found" page isn't an article, whatever text it carries.
  if (/^(page not found|not found|404\b|error 404|page cannot be found|this page (doesn.t|does not) exist)/i.test(found.meta.title)) return null;
  const meta = found.meta;
  const rebuilt = found.blocks.map(block => block.outerHTML).join('');
  // Laid out once, as the reader will, to count the words the reader counts
  // and to find the line under the title.
  const article = buildArticle({ meta: { ...meta }, blocks: found.blocks, words: found.words });
  const dek = article.root.querySelector('.doc-dek')?.textContent ?? '';
  return {
    meta: { ...meta, summary: squash(dek) },
    html: rebuilt,
    words: article.words,
    minutes: minutes(article.words),
  };
}

// On a piece that came in a Spine link, as on the link's own page.
function senderLine(name) {
  const line = document.createElement('p');
  line.className = 'sender';
  line.textContent = `${name} shared this with you`;
  return line;
}

function chapterLine(name, text) {
  const line = document.createElement('div');
  line.className = 'chapter-' + name;
  line.textContent = text;
  return line;
}
