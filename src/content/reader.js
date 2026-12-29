// The reader: finds the article on the page, lays it out in the layer, and runs
// the reading ideas on it. It owns the lens (how much of the text you see), the
// notes Claude or ChatGPT writes, and everything you can change while reading.
// On a shared page, the article and its notes come with the link instead
// (src/share/reader.js).
import { extractArticle } from './extract.js';
import { buildArticle } from './article.js';
import { screenDetails } from '../shared/sync-transport.js';
import { highlightURL } from '../shared/highlight-storage.js';
import { Highlighter } from './highlights.js';
import { Layer } from './layer.js';
import {
  applyBridges,
  applyRuns,
  clearRuns,
  computeRuns,
  expandOnHover,
  supercutWords,
  toggleAll,
} from './supercut.js';
import { Outline, Rail, applyChapters } from './outline.js';
import { Cards, Regroup } from './lists.js';
import { Analysis } from './ai.js';
import { MANAGE_USAGE, Onboard } from './onboard.js';
import {
  DEFAULTS,
  giveConsent,
  loadHighlights,
  loadPosition,
  loadReadingSpeed,
  loadSettings,
  saveHighlights,
  saveReadingSample,
  saveSettings,
  savePosition,
} from './settings.js';
import { DEFAULT_WPM, ReadingPaceTracker, docHash, emptyProfile, estimateReadingSpeed, mergeProfiles, recordSample, sanitizeProfile } from '../shared/reading-speed.js';
import { canonicalUrl, minutes, squash } from './text.js';
import { icon } from './icons.js';
import * as exporter from './exporter.js';
import { money } from '../shared/pricing.js';

const LENSES = [
  { id: 'read', label: 'Read', about: 'Everything, as written' },
  { id: 'skim', label: 'Skim', about: 'Scroll, and the key sentences stay while the rest fades' },
  { id: 'supercut', label: 'Supercut', about: 'Only the key sentences; the rest folds into pills' },
  { id: 'outline', label: 'Outline', about: 'Each section folds under a short note' },
];
const THEMES = [
  { id: 'auto', label: 'Auto', bg: 'linear-gradient(135deg, #f0eee6 50%, #1f1e1d 50%)', ink: '#5e5d59' },
  { id: 'paper', label: 'Paper', bg: '#f0eee6', ink: '#1f1e1d' },
  { id: 'white', label: 'White', bg: '#ffffff', ink: '#1b1b1a' },
  { id: 'sepia', label: 'Sepia', bg: '#f4ead6', ink: '#3a2d20' },
  { id: 'dusk', label: 'Dusk', bg: '#1f1e1d', ink: '#efede5' },
  { id: 'night', label: 'Night', bg: '#000000', ink: '#dbd9d2' },
];
// On a computer, scrolling in Skim for longer than this is skimming: the text
// has been faded for most of what went by. Shorter, it's a nudge between lines.
const SKIM_SCROLL_MS = 1500;
// The states in which no one is reading and there may be no notes.
const STOPPED = ['no-key', 'consent', 'confirm', 'error', 'short', 'paused', 'plain'];
// The plan a way of reading runs on.
const planOf = engine => (engine === 'codex' || engine === 'chatgpt' ? 'ChatGPT' : 'Claude');
// A model's id as people say it: claude-opus-5-5 is Claude Opus 5.5.
const modelName = id => {
  const named = String(id ?? '');
  if (!/^claude-/.test(named)) return named.replace(/^codex$/, 'Codex');
  return named
    .replace(/^claude-/, 'Claude ')
    .replace(/-(\d)-(\d)$/, ' $1.$2')
    .replace(/-/g, ' ')
    .replace(/\b(opus|sonnet|haiku)\b/i, word => word[0].toUpperCase() + word.slice(1));
};
const sameSet = (a, b) => a.size === b.size && [...a].every(value => b.has(value));
export const el = (tag, className, text) => {
  const element = document.createElement(tag);
  if (className) element.className = className;
  if (text !== undefined) element.textContent = text;
  return element;
};
// A block as HTML for a share link. Text that sits in neighbouring text nodes
// stays apart, with an empty comment between, because the reader wraps
// sentences node by node and a shared page should wrap them the same way.
export function snapshotOf(block) {
  const copy = block.cloneNode(true);
  const walker = document.createTreeWalker(copy, NodeFilter.SHOW_TEXT);
  const joined = [];
  while (walker.nextNode()) if (walker.currentNode.nextSibling?.nodeType === Node.TEXT_NODE) joined.push(walker.currentNode);
  for (const node of joined) node.after(document.createComment(''));
  return copy.outerHTML;
}

export class Reader {
  // shared: what a share link carries, for a reader on a shared page.
  // onClose: what happens after closing, for a reader that is the whole app.
  constructor({ shared = null, onClose = null, onSettings = null, onPresence = null } = {}) {
    this.onPresence = onPresence;
    this.shared = shared;
    this.onClose = onClose;
    this.layer = new Layer();
    this.root = this.layer.root;
    this.root.classList.toggle('shared', Boolean(shared));
    this.settings = null;
    this.article = null;
    this.lens = 'read';
    this.keys = new Set();
    this.runKeys = null;
    this.runFolds = null;
    this.runs = [];
    this.bridges = {};
    this.lists = null;
    this.ai = { state: 'idle' };
    this.xray = false;
    // Whether ⌥ was held since the pace was last read, and when this scroll began.
    this.paceXray = false;
    this.paceScrollStartedAt = null;
    this.readingSpeed = emptyProfile();
    this.paceTracker = new ReadingPaceTracker({ enabled: false, onSample: sample => this.onReadingSample(sample) });
    // A phone or tablet has no ⌥ to hold, so there Skim keeps the fade on.
    this.touch = matchMedia('(hover: none) and (pointer: coarse)');
    this.touch.addEventListener('change', () => this.updateSkim());
    this.systemDark = matchMedia('(prefers-color-scheme: dark)');
    this.systemDark.addEventListener('change', () => this.applyAppearance());

    const layer = this.layer;
    // Every scroll Spine makes itself goes through here, and none of them is reading.
    const scrollTo = layer.scrollTo.bind(layer);
    layer.scrollTo = (...args) => {
      this.paceJumped();
      scrollTo(...args);
    };
    layer.scroller.addEventListener('click', event => this.lightParagraph(event));
    layer.on('close', () => this.close());
    const settingsButton = this.root.querySelector('.open-settings');
    if (shared) settingsButton.remove();
    else settingsButton.addEventListener('click', async event => {
      if (!event.isTrusted) return;
      layer.closePanels();
      this.highlighter?.dismiss();
      if (onSettings) return onSettings();
      try {
        const reply = await chrome.runtime.sendMessage({ type: 'spine:open-settings' });
        if (reply?.ok) return;
      } catch { /* The extension may have reloaded since the tab opened. */ }
      this.toast('Right-click the Spine toolbar icon and choose Spine settings.');
    });
    layer.on('key', event => this.onKey(event));
    layer.on('keyup', event => {
      if (event.key === 'Alt') this.setXray(false);
    });
    layer.on('blur', () => this.setXray(false));
    layer.on('scroll', scrolling => {
      if (scrolling) {
        this.paceScrollStartedAt = performance.now();
        if (this.layer.isOpen) clearTimeout(this.presenceTimer);
      }
      this.updateSkim();
    });
    layer.on('rest', () => {
      this.savePositionSoon();
      this.trackPace();
      if (this.layer.isOpen) this.schedulePresence();
    });
    layer.on('frame', (top, height, read) => this.onFrame(top, height, read));
    layer.on('panel', (name, panel) => this.fillPanel(name, panel));
    this.syncUpdated = (changes, area) => {
      if (area === 'sync' && this.settings) {
        for (const name of ['lens', 'autoRead', 'minWords']) {
          if (changes[name]?.newValue != null) this.settings[name] = changes[name].newValue;
        }
        if (changes.learnReadingSpeed) this.setLearning(changes.learnReadingSpeed.newValue ?? DEFAULTS.learnReadingSpeed);
      }
      if (area === 'local' && changes.readingSpeed && !this.shared) {
        this.readingSpeed = sanitizeProfile(changes.readingSpeed.newValue);
        this.refreshReadingTimes();
      }
      if (area !== 'local' || !this.article || this.shared) return;
      const key = this.article.key;
      const marks = changes['highlights:' + highlightURL(key)];
      if (marks && this.highlighter) this.highlighter.replace(marks.newValue ?? []);
      if (changes['pos:' + key] && this.layer.isOpen && !this.moved && !this.layer.scrolling) void this.restorePosition();
    };
    if (!shared && !globalThis.chrome?.extension?.inIncognitoContext) globalThis.chrome?.storage?.onChanged?.addListener(this.syncUpdated);
    this.onLeave = () => {
      this.savePositionNow();
      clearTimeout(this.presenceTimer);
      if (this.layer.isOpen) void this.sendPresence(false);
    };
    window.addEventListener('pagehide', this.onLeave);
    this.buildDock();
    this.onboard = new Onboard(this);
  }

  async toggle() {
    if (this.layer.isOpen) this.close();
    else await this.open();
  }

  async open() {
    // After this, storage changes keep both up to date.
    if (!this.settings) {
      const [settings] = await Promise.all([loadSettings(), this.loadPace()]);
      this.settings ??= settings;
    }
    this.applyAppearance();
    this.layer.reveal();
    const href = location.href;
    if (!this.article || this.href !== href) {
      this.teardown();
      this.href = href;
      const extracted = extractArticle(document);
      if (!extracted) {
        this.showEmpty();
        this.layer.show();
        return;
      }
      await this.begin(extracted);
      return;
    }
    this.layer.show();
    this.startPace();
    this.moved = false;
    this.lastTop = this.layer.scroller.scrollTop;
    this.captureForSync();
    this.refreshShare();
    await this.restorePosition();
    this.schedulePresence();
  }

  screenContext() {
    if (!this.article) return null;
    const { meta, key } = this.article;
    const { scroller } = this.layer;
    const max = scroller.scrollHeight - scroller.clientHeight;
    return {
      device: this.onClose ? 'web' : 'browser',
      articleID: this.book?.id ?? key,
      url: meta.url,
      kind: this.book ? 'book' : 'article',
      title: this.book ? this.book.manifest.meta.title : meta.title,
      byline: meta.byline || '',
      siteName: meta.siteName || '',
      chapterId: this.book?.chapter.chapterId ?? null,
      chapterIndex: this.book?.index ?? this.book?.ch?.index ?? null,
      chapterTitle: this.book?.chapter.title ?? null,
      lens: this.lens,
      layout: 'scroll',
      folio: null,
      ratio: max > 0 ? Math.min(1, Math.max(0, scroller.scrollTop / max)) : 0,
      ...screenDetails(this.article, this.lens, scroller.getBoundingClientRect()),
    };
  }

  schedulePresence(open = true) {
    clearTimeout(this.presenceTimer);
    if (!this.article || this.shared || globalThis.chrome?.extension?.inIncognitoContext) return;
    this.presenceTimer = setTimeout(() => {
      if (open === this.layer.isOpen) void this.sendPresence(open);
    }, 600);
  }

  async sendPresence(open) {
    if (!this.article || this.shared || globalThis.chrome?.extension?.inIncognitoContext) return;
    try {
      const context = open ? this.screenContext() : {
        device: this.onClose ? 'web' : 'browser',
        url: this.article.meta.url,
        kind: this.book ? 'book' : 'article',
        chapterId: this.book?.chapter.chapterId ?? null,
      };
      const payload = { ...context, open, updatedAt: Date.now() };
      if (this.onPresence) await this.onPresence(payload);
      else await chrome.runtime.sendMessage({ type: 'spine:presence', payload });
    } catch { /* A sleeping or reloaded worker must not interrupt reading. */ }
  }

  async captureForSync() {
    if (this.shared || this.onClose || !this.snapshot || globalThis.chrome?.extension?.inIncognitoContext) return;
    const snapshot = this.snapshot;
    try {
      if ((await chrome.storage.local.get('syncEnabled')).syncEnabled) {
        await chrome.runtime.sendMessage({ type: 'spine:sync-open', snapshot });
      }
    } catch { /* The worker retries queued changes on its next wake. */ }
  }

  // An article found somewhere other than this page, such as a page Spine's
  // iPhone app fetched: laid out and read the same way.
  async openFound(extracted) {
    this.settings ??= await loadSettings();
    await this.loadPace();
    this.applyAppearance();
    this.layer.reveal();
    this.teardown();
    this.href = extracted.meta.url;
    await this.begin(extracted);
  }

  async begin(extracted) {
    this.mount(extracted);
    this.layer.show();
    this.schedulePresence();
    this.syncPause();
    this.refreshShare();
    await this.restorePosition();
    this.analysis = new Analysis(this);
    if (this.settings.autoRead) this.analysis.start();
    else this.setAI('paused');
  }

  close() {
    // A shared page is the reader; there's no page under it to go back to.
    if (this.shared) return;
    this.highlighter?.dismiss();
    this.savePositionNow();
    this.stopPace();
    this.setXray(false);
    this.layer.hide();
    this.schedulePresence(false);
    this.onClose?.();
  }

  // Leaves the page entirely, for a newer version of Spine to take over.
  destroy() {
    clearTimeout(this.presenceTimer);
    window.removeEventListener('pagehide', this.onLeave);
    globalThis.chrome?.storage?.onChanged?.removeListener(this.syncUpdated);
    this.stopPace();
    this.highlighter?.stop();
    try {
      this.analysis?.cancel();
    } catch {}
    this.layer.destroy();
  }

  teardown() {
    clearTimeout(this.presenceTimer);
    this.stopPace();
    this.highlighter?.stop();
    this.highlighter = null;
    this.analysis?.cancel();
    this.hover?.stop();
    this.outline?.stop();
    this.regroup?.stop();
    this.cards?.stop();
    this.layer.scroller.replaceChildren();
    this.layer.rail.replaceChildren();
    this.article = null;
    this.keys = new Set();
    this.runKeys = null;
    this.runFolds = null;
    this.runs = [];
    this.bridges = {};
    this.lists = null;
    this.notes = null;
    this.snapshot = null;
    this.shareState = null;
    this.root.classList.remove('has-keys', 'fades', 'skimming', 'emphasis', 'live');
  }

  showEmpty() {
    const empty = el('div', 'empty');
    const card = el('div', 'empty-card');
    card.append(
      el('h2', null, 'No article here'),
      el('p', null, 'Spine looks for a piece of writing on the page, like an essay, a post or a story, and couldn’t find one. You can still try to read the whole page.'),
    );
    const actions = el('div', 'actions');
    const force = el('button', 'button primary', 'Read the page anyway');
    force.addEventListener('click', () => {
      const extracted = extractArticle(document, { force: true });
      if (!extracted?.blocks.length) {
        this.layer.toast('There isn’t enough text on this page to read.');
        return;
      }
      this.teardown();
      this.mount(extracted);
      this.analysis = new Analysis(this);
      if (this.settings.autoRead) this.analysis.start({ force: true });
    });
    const close = el('button', 'button', 'Close');
    close.addEventListener('click', () => this.close());
    actions.append(force, close);
    card.append(actions);
    empty.append(card);
    this.layer.scroller.replaceChildren(empty);
    this.root.querySelector('.bar-name').textContent = location.hostname.replace(/^www\./, '');
    this.dockVisible(false);
  }

  // key: where this article's place is kept; its address unless it's shared.
  mount(extracted, key = null) {
    // The article as found, before the reader lays it out: what a share link
    // carries, so a shared page can build the same article and fit the notes.
    this.snapshot = this.shared
      ? null
      : { meta: structuredClone(extracted.meta), blocks: extracted.blocks.map(snapshotOf), words: extracted.words };
    key ??= canonicalUrl(extracted.meta.url || location.href);
    const article = buildArticle({ ...extracted, wpm: this.readingWpm(key) });
    article.key = key;
    this.article = article;
    this.moved = false;
    this.lastTop = 0;
    this.captureForSync();
    const layer = this.layer;
    layer.scroller.replaceChildren(article.root);
    layer.scroller.scrollTop = 0;
    const site = this.root.querySelector('.bar-site');
    const favicon = site.querySelector('img');
    favicon.style.display = '';
    favicon.src = article.meta.favicon;
    favicon.onerror = () => (favicon.style.display = 'none');
    site.querySelector('.bar-name').textContent = article.meta.siteName;
    site.querySelector('.bar-title').textContent = article.meta.title;
    this.titleEl = article.root.querySelector('.doc-title');
    this.dockVisible(true);

    // Images: wide ones break out of the column a little; broken ones go away.
    const measure = () => this.article?.root.querySelector('.doc-body')?.clientWidth ?? 640;
    for (const img of article.root.querySelectorAll('figure img')) {
      const settle = () => {
        img.dataset.loaded = '';
        const figure = img.closest('figure');
        if (!figure || figure.classList.contains('gallery') || figure.classList.contains('embed')) return;
        // Only big pictures break out of the column: not ones the page sets small,
        // and not strips like a title set as an image.
        const declared = Number(img.getAttribute('width')) || Infinity;
        const wide =
          img.naturalWidth >= measure() * 1.25 &&
          declared >= measure() &&
          img.naturalHeight >= 240 &&
          img.naturalWidth / img.naturalHeight >= 1.2;
        figure.classList.toggle('wide', wide);
      };
      if (img.complete && img.naturalWidth) settle();
      else img.addEventListener('load', settle, { once: true });
      img.addEventListener('error', () => {
        const figure = img.closest('figure');
        if (figure?.querySelectorAll('img').length <= 1) figure.hidden = true;
        else img.hidden = true;
      }, { once: true });
    }

    loadHighlights(article.key).then(items => {
      if (this.article !== article) return;
      this.highlighter = new Highlighter(this, items, (updated, delta) => {
        saveHighlights(article.key, updated, delta).catch(() => this.toast('Couldn’t save highlights on this device.'));
      });
    }).catch(() => {
      if (this.article === article) this.toast('Couldn’t load highlights on this device.');
    });
    this.outline = new Outline(article, this);
    this.rail = new Rail(article, this, this.outline);
    // Watched across the whole layer, so a run closes when the pointer leaves the text.
    this.hover = expandOnHover(this.root, () => this.lens === 'supercut');
    this.setLens(this.settings.lens, { anchor: false, remember: false });
    this.updateDock();
    this.startPace();
  }

  // Layer helpers the ideas use.
  get shadow() {
    return this.layer.shadow;
  }
  get scroller() {
    return this.layer.scroller;
  }
  get railNote() {
    return this.layer.railNote;
  }
  offsetOf(element) {
    return this.layer.offsetOf(element);
  }
  scrollTo(top) {
    this.layer.scrollTo(top);
  }
  scrollToElement(element) {
    this.layer.scrollToElement(element);
  }
  toast(message, options) {
    this.layer.toast(message, options);
  }

  /* Appearance */

  applyAppearance() {
    if (!this.settings) return;
    const { theme, font, size, width, leading } = this.settings;
    const resolved = theme === 'auto' ? (this.systemDark.matches ? 'dusk' : 'paper') : theme;
    this.root.classList.add('restyling');
    this.root.dataset.theme = resolved;
    this.root.dataset.font = font;
    this.root.dataset.width = width;
    this.root.dataset.leading = leading;
    this.root.style.setProperty('--size', `${size}px`);
    const em = { narrow: 29, medium: 33, wide: 38 }[width] ?? 33;
    const scale = { charter: 0.94, sans: 0.9 }[font] ?? 1;
    this.root.style.setProperty('--measure-px', `${Math.round(em * size * scale)}px`);
    requestAnimationFrame(() => requestAnimationFrame(() => this.root.classList.remove('restyling')));
    this.outline?.place();
  }

  set(name, value) {
    this.settings[name] = value;
    saveSettings({ [name]: value });
    if (['theme', 'font', 'size', 'width', 'leading'].includes(name)) {
      const anchor = this.captureAnchor();
      this.applyAppearance();
      if (anchor) requestAnimationFrame(() => this.restoreAnchor(anchor));
    } else if (name === 'emphasis') this.updateSkim();
    else if (name === 'bridges') {
      applyBridges(this.runs, this.bridges, { on: value });
      this.dispatchMarks();
      this.updateDock();
    } else if (name === 'regroup' || name === 'cards') this.startLists();
    else if (name === 'rail') this.rail?.build();
  }

  /* Lenses */

  buildDock() {
    this.lensButtons = {};
    for (const [index, lens] of LENSES.entries()) {
      const button = el('button');
      button.type = 'button';
      button.setAttribute('role', 'radio');
      button.dataset.lens = lens.id;
      button.title = `${lens.about} (${index + 1})`;
      button.append(el('b', null, lens.label), el('small', null, ''));
      button.addEventListener('click', () => {
        if (button.classList.contains('unavailable')) {
          this.layer.togglePanel('intelligence', true);
          return;
        }
        this.setLens(lens.id);
      });
      this.layer.lensGroup.append(button);
      this.lensButtons[lens.id] = button;
    }
    new ResizeObserver(() => this.placeThumb()).observe(this.layer.lensGroup);
  }

  dockVisible(shown) {
    this.layer.dock.style.display = shown ? '' : 'none';
  }

  placeThumb() {
    const button = this.lensButtons[this.lens];
    if (!button) return;
    this.layer.lensThumb.style.width = `${button.offsetWidth}px`;
    this.layer.lensThumb.style.transform = `translateX(${button.offsetLeft}px)`;
  }

  setLens(lens, { anchor = true, remember = true } = {}) {
    this.highlighter?.dismiss();
    if (!LENSES.some(entry => entry.id === lens)) lens = 'skim';
    if (remember) this.wantedLens = null;
    const keep = anchor && this.article ? this.captureAnchor() : null;
    this.hover?.close();
    this.lens = lens;
    this.root.dataset.lens = lens;
    for (const block of this.article?.root.querySelectorAll('.tb.lit') ?? []) block.classList.remove('lit');
    if (lens === 'outline') this.outline?.foldAll();
    for (const [id, button] of Object.entries(this.lensButtons)) {
      button.setAttribute('aria-checked', String(id === lens));
    }
    this.placeThumb();
    this.paceTracker.setLens(lens, { hasKeys: this.keys.size > 0 });
    this.paceJumped();
    this.updateSkim();
    if (keep) this.restoreAnchor(keep);
    if (remember) {
      this.settings.lens = lens;
      saveSettings({ lens });
    }
    this.updateMeter();
    if (this.layer.isOpen) this.schedulePresence();
  }

  stepLens(direction) {
    const index = LENSES.findIndex(entry => entry.id === this.lens);
    const next = LENSES[Math.max(0, Math.min(LENSES.length - 1, index + direction))];
    if (next && !this.lensButtons[next.id].classList.contains('unavailable')) this.setLens(next.id);
  }

  // Skimming: the fades and the accent color, while you scroll or hold ⌥. On a
  // phone, where there's no ⌥, Skim keeps them on until you leave it.
  updateSkim() {
    const hasKeys = this.keys.size > 0;
    const lensFades = this.lens === 'skim' || this.lens === 'outline';
    const stays = this.lens === 'skim' && Boolean(this.touch?.matches);
    const fades = hasKeys && (lensFades || this.xray);
    this.root.classList.toggle('has-keys', hasKeys);
    this.root.classList.toggle('fades', fades);
    const skimming = Boolean(fades && ((lensFades && (this.layer.scrolling || stays)) || this.xray));
    this.root.classList.toggle('skimming', skimming);
    this.paceTracker.setHasKeys(hasKeys);
    this.root.classList.toggle('emphasis', Boolean(this.settings?.emphasis && (lensFades || this.xray)));
  }

  // On a phone in Skim, a tap on a faded paragraph brings it back to read in
  // full while the rest stays faded; another tap fades it again. Links,
  // pictures and buttons keep their own taps.
  lightParagraph(event) {
    if (this.lens !== 'skim' || !this.touch.matches || !this.root.classList.contains('skimming')) return;
    const target = event.target;
    if (target.closest?.('a, button, img, video, input, .pill, [role="button"]')) return;
    const block = target.closest?.('.tb');
    if (block && this.article?.root.contains(block)) block.classList.toggle('lit');
  }

  setXray(on) {
    if (this.xray === on) return;
    this.xray = on && this.keys.size > 0 && this.lens !== 'supercut';
    if (this.xray) this.paceXray = true;
    this.updateSkim();
  }

  // The sentence at the top of the screen, so changing how much shows never
  // loses your place.
  captureAnchor() {
    const scroller = this.layer.scroller;
    const box = scroller.getBoundingClientRect();
    const docBox = this.article?.root.querySelector('.doc-body')?.getBoundingClientRect();
    if (!docBox) return null;
    const x = docBox.left + Math.min(40, docBox.width / 3);
    for (let y = box.top + 110; y < box.top + box.height * 0.6; y += 18) {
      const hit = this.layer.shadow.elementFromPoint(x, y);
      const target = hit?.closest?.('.s, .pill, .callout, figure, h2, h3, h4, .tb, pre');
      if (!target || !this.article.root.contains(target)) continue;
      const sentence = target.closest('.s')?.dataset.s ?? target.querySelector?.('.s')?.dataset.s;
      return {
        sentence,
        element: target,
        offset: target.getBoundingClientRect().top - box.top,
      };
    }
    return null;
  }

  restoreAnchor(anchor) {
    const scroller = this.layer.scroller;
    let target = null;
    const visible = element => element && element.getClientRects().length > 0;
    if (anchor.sentence) {
      const n = Number(anchor.sentence);
      for (const span of this.article.root.querySelectorAll(`.s[data-s="${n}"]`)) {
        if (visible(span)) {
          target = span;
          break;
        }
      }
      if (!target) {
        // Hidden in a fold: its pill, or the nearest visible sentence before it.
        const sentence = this.article.byId.get(`s${n}`);
        const run = sentence?.frags[0]?.dataset.run;
        if (run) target = [...this.article.root.querySelectorAll(`.pill[data-run="${run}"]`)].find(visible);
        for (let k = n - 1; !target && k >= 1 && k > n - 400; k--) {
          target = [...this.article.root.querySelectorAll(`.s[data-s="${k}"]`)].find(visible) ?? null;
        }
        // Inside a folded section: its note.
        if (!target && sentence) {
          const section = this.article.sections.find(s => s.index === sentence.sec);
          target = section && (visible(section.callout) ? section.callout : section.headingEl ?? section.el);
        }
      }
    } else if (visible(anchor.element)) target = anchor.element;
    if (!target) return;
    const box = scroller.getBoundingClientRect();
    const now = target.getBoundingClientRect().top - box.top;
    this.paceJumped();
    scroller.scrollTop += now - anchor.offset;
  }

  /* Notes from Claude */

  dispatchMarks() {
    cancelAnimationFrame(this.marksFrame);
    this.marksFrame = requestAnimationFrame(() =>
      this.article?.root.dispatchEvent(new CustomEvent('spine:marks')),
    );
  }

  // Key sentences as they stream in: each glows once as it's chosen.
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
    this.dispatchMarks();
    this.updateDock();
  }

  setKeys(keys) {
    this.keys = new Set(keys);
    for (const sentence of this.article.sentences) {
      const key = this.keys.has(sentence.id);
      for (const frag of sentence.frags) frag.classList.toggle('k', key);
    }
    this.resumeLens();
    this.updateSkim();
  }

  // Back to the lens the reader chose, once there are notes to show it with.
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
    if (this.titleEl) this.titleEl.textContent = title;
    const barTitle = this.root.querySelector('.bar-title');
    if (barTitle) barTitle.textContent = title;
    const railTitle = this.rail?.el.querySelector('.title');
    if (railTitle) railTitle.textContent = title;
    if (this.snapshot?.meta) this.snapshot.meta.title = title;
    if (!this.shared && !this.onClose && !globalThis.chrome?.extension?.inIncognitoContext) {
      globalThis.chrome?.runtime?.sendMessage?.({ type: 'spine:sync-title', url: this.article.meta.url || this.article.key, title }).catch(() => {});
    }
  }

  applyNotes(notes, { settled = false, partial = false } = {}) {
    if (!this.article) return;
    if (notes.title) this.applyTitle(notes.title);
    const keys = new Set(notes.keySentences ?? []);
    if (keys.size || !partial) this.setKeys(keys);
    if (settled && notes.collapseFolds) {
      const folds = new Set(notes.collapseFolds);
      if (!this.runKeys || !sameSet(keys, this.runKeys) || !sameSet(folds, this.runFolds)) {
        const anchor = this.lens === 'supercut' ? this.captureAnchor() : null;
        this.hover?.close();
        clearRuns(this.runs, this.article.root);
        this.runs = computeRuns(this.article, keys, folds);
        applyRuns(this.runs);
        applyBridges(this.runs, this.bridges, { on: this.settings.bridges });
        this.runKeys = keys;
        this.runFolds = folds;
        if (anchor) this.restoreAnchor(anchor);
      }
    }
    if (!partial) {
      this.notes = notes;
      if (notes.chapters?.length && !this.chaptered) {
        this.chaptered = applyChapters(this.article, notes.chapters);
        if (this.chaptered) {
          notes.chapters.forEach((chapter, index) => this.applySection(index, chapter.summary));
          this.rail.build();
        }
      }
      for (const [index, summary] of Object.entries(notes.sections ?? {})) this.applySection(Number(index), summary);
      this.addGistTime();
    }
    this.dispatchMarks();
    this.updateDock();
  }

  applySection(index, summary) {
    this.outline.set(index, summary);
    if (this.lens === 'outline') this.outline.place();
    this.updateDock();
  }

  applyBridges(bridges, { fresh = false } = {}) {
    this.bridges = { ...this.bridges, ...bridges };
    applyBridges(this.runs, this.bridges, { on: this.settings.bridges, fresh });
    this.dispatchMarks();
    this.addGistTime();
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
    }
    if (this.settings.cards && Object.keys(this.lists.carousels).length) {
      this.cards = new Cards(this.article, this.lists.carousels);
    }
  }

  setAI(state, detail = {}) {
    this.ai = { state, ...detail };
    this.root.dataset.ai = state;
    if (state === 'ready' || state === 'error') this.root.classList.remove('live');
    // Without notes, the lenses that need them show the text as written; the
    // chosen lens comes back as soon as notes arrive.
    if (STOPPED.includes(state) && !this.keys.size && this.lens !== 'read') {
      this.wantedLens = this.lens;
      this.setLens('read', { remember: false, anchor: false });
    }
    this.renderStatus();
    this.updateDock();
    if (!this.layer.panels.intelligence.hidden) this.fillPanel('intelligence', this.layer.panels.intelligence);
  }

  async consent() {
    await giveConsent();
    this.read(Boolean(this.ai.force));
  }

  // Who reads, in words: Claude (through Claude Code or the API), ChatGPT or
  // Codex; the tool that runs it; and the plan it runs on.
  get who() {
    return { codex: 'Codex', chatgpt: 'ChatGPT' }[this.cost?.engine] ?? 'Claude';
  }
  get tool() {
    return { codex: 'Codex', chatgpt: 'ChatGPT' }[this.cost?.engine] ?? 'Claude Code';
  }
  get plan() {
    return planOf(this.cost?.engine);
  }

  // What reading this article costs, in words: on API credits, an estimate;
  // on a plan, nothing extra.
  costLine(prefix = 'about') {
    if (!this.cost) return '';
    if (this.cost.billing === 'plan') return `on your ${this.plan} plan`;
    return `${prefix} ${money(this.cost.estimate)} of your API credits`;
  }

  read(force = true) {
    this.analysis?.cancel();
    if (force) {
      // Start from the text alone.
      clearRuns(this.runs, this.article.root);
      this.runs = [];
      this.runKeys = null;
      this.bridges = {};
      this.setKeys([]);
      this.outline.summaries.clear();
      for (const section of this.article.sections) section.el.classList.remove('foldable', 'open');
    }
    this.analysis = new Analysis(this);
    this.analysis.start({ force, approved: true });
  }

  renderStatus() {
    const status = this.layer.status;
    clearTimeout(this.statusTimer);
    const { state } = this.ai;
    // Reading has started some other way: the choice is made.
    if (this.onboard.mode && this.onboard.mode !== 'welcome' && state !== 'no-key') this.onboard.hide();
    const spark = `<span class="spark">${icon('sparkles')}</span>`;
    status.classList.remove('leaving', 'ask');
    const show = () => (status.hidden = false);
    const leave = after => {
      this.statusTimer = setTimeout(() => {
        status.classList.add('leaving');
        this.statusTimer = setTimeout(() => (status.hidden = true), 300);
      }, after);
    };
    if (state === 'reading') {
      const progress = this.ai.progress ?? 0;
      status.innerHTML = `${spark}<span>${progress > 0.86 ? 'Writing section notes' : `${this.who} is reading`}</span><span class="meter"><i></i></span><span class="cost"></span>`;
      status.querySelector('.cost').textContent = this.cost?.billing === 'api' ? `~${money(this.cost.estimate)}` : '';
      status.querySelector('.meter i').style.setProperty('--p', Math.max(0.04, progress));
      show();
    } else if (state === 'bridging') {
      status.innerHTML = `${spark}<span>Writing bridges for the folds</span><span class="meter"><i></i></span>`;
      status.querySelector('.meter i').style.setProperty('--p', 0.9 + 0.1 * (this.ai.progress ?? 0));
      show();
    } else if (state === 'ready' && !this.ai.cached) {
      const cut = this.lensMinutes('supercut');
      const spent = this.ai.billing === 'api' && this.ai.cost ? ` · ${money(this.ai.cost)} of API credits` : '';
      status.innerHTML = `${spark}<span></span>`;
      status.querySelector('span:last-child').textContent = `Ready${spent}${cut ? ` · the supercut takes ${cut} min` : ''}`;
      show();
      leave(3600);
    } else if (state === 'error') {
      status.innerHTML = `${spark}<span></span>`;
      status.querySelector('span:last-child').textContent = this.ai.message;
      if (this.ai.code === 'chatgpt-signin') {
        const again = el('button', null, 'Continue with ChatGPT');
        again.addEventListener('click', () => this.onboard.chatgpt());
        status.append(again);
      } else if (this.ai.code === 'chatgpt-plan') {
        // A plan OpenAI doesn't share with apps, like ChatGPT Free.
        const other = el('button', null, 'Choose another');
        other.addEventListener('click', () => this.onboard.show('choose'));
        status.append(other);
      } else if (this.ai.code === 'local-setup') {
        // Claude Code is missing, signed out or not connected: the card shows
        // the one command that fixes it, and watches for it.
        const codex = this.cost?.engine === 'codex';
        const fix = el('button', null, codex ? 'Open settings' : 'Connect Claude');
        fix.addEventListener('click', () => (codex ? chrome.runtime.sendMessage({ type: 'spine:options' }) : this.onboard.claude()));
        status.append(fix);
      } else {
        if (this.ai.code === 'limit' && this.cost?.engine === 'chatgpt') {
          const manage = el('button', null, 'Manage usage');
          manage.addEventListener('click', () => window.open(MANAGE_USAGE, '_blank', 'noopener'));
          status.append(manage);
        }
        const retry = el('button', null, 'Try again');
        retry.addEventListener('click', () => this.read(false));
        status.append(retry);
      }
      show();
    } else if (state === 'consent') {
      status.classList.add('ask');
      status.innerHTML = `${spark}<span></span>`;
      status.querySelector('span:last-child').textContent =
        this.cost?.engine === 'chatgpt'
          ? 'Read with ChatGPT? Spine sends each article you open to ChatGPT, on your ChatGPT plan.'
          : this.cost?.billing === 'plan'
            ? `Read with ${this.who}? Spine asks ${this.tool} on this computer to read each article you open, on your ${this.plan} plan.`
            : `Read with Claude? Each article you open is sent to Anthropic and billed to your API credits. This one: about ${money(this.cost?.estimate ?? 0)}.`;
      const yes = el('button', 'yes', `Read with ${this.who}`);
      yes.addEventListener('click', () => this.consent());
      const no = el('button', null, 'Not now');
      no.addEventListener('click', () => {
        status.classList.remove('ask');
        this.setAI('paused');
      });
      status.append(yes, no);
      show();
    } else if (state === 'confirm') {
      status.classList.add('ask');
      status.innerHTML = `${spark}<span></span>`;
      status.querySelector('span:last-child').textContent = `A long one: reading it costs ${this.costLine()}.`;
      const yes = el('button', 'yes', 'Read it');
      yes.addEventListener('click', () => this.read(Boolean(this.ai.force)));
      const no = el('button', null, 'Not now');
      no.addEventListener('click', () => {
        status.classList.remove('ask');
        this.setAI('paused');
      });
      status.append(yes, no);
      show();
    } else if (state === 'no-key') {
      // The card asks who reads; once the reader has said not now, a quieter
      // line does, and goes.
      status.hidden = true;
      if (this.onboard.mode) return;
      this.onboard.wanted().then(wanted => {
        if (this.ai.state !== 'no-key' || this.onboard.mode) return;
        if (wanted) {
          this.onboard.show('choose');
          return;
        }
        status.innerHTML = `${spark}<span>Choose who reads to bring the key sentences forward</span>`;
        const choose = el('button', null, 'Choose');
        choose.addEventListener('click', () => this.onboard.show('choose'));
        status.append(choose);
        show();
        leave(9000);
      });
    } else {
      status.hidden = true;
    }
  }

  /* The dock and the meter */

  lensMinutes(lens) {
    const article = this.article;
    if (!article) return null;
    const wpm = this.readingWpm();
    if (lens === 'read') return minutes(article.words, wpm);
    if (lens === 'skim') {
      if (!this.keys.size) return null;
      const words = article.sentences.reduce(
        (sum, sentence) => sum + (this.keys.has(sentence.id) || sentence.lead ? sentence.words : 0),
        0,
      );
      return minutes(words, wpm);
    }
    if (lens === 'supercut') {
      if (!this.runKeys) return null;
      return minutes(supercutWords(article, this.runs, this.bridges, this.settings.bridges), wpm);
    }
    if (lens === 'outline') {
      if (!this.outline?.summaries.size) return null;
      return minutes(this.outline.words(), wpm);
    }
    return null;
  }

  updateDock() {
    if (!this.article) return;
    const state = this.ai.state;
    const working = state === 'reading' || state === 'bridging';
    const stopped = STOPPED.includes(state);
    for (const lens of LENSES) {
      const button = this.lensButtons[lens.id];
      const time = this.lensMinutes(lens.id);
      const small = button.querySelector('small');
      const done = state === 'ready';
      const ready = time !== null;
      button.classList.toggle('waiting', !ready && working);
      const outlineEmpty = lens.id === 'outline' && done && !ready;
      button.classList.toggle('unavailable', lens.id !== 'read' && !ready && (stopped || outlineEmpty));
      small.textContent = ready ? `${time} min` : working ? '' : '—';
      if (lens.id === 'outline' && outlineEmpty) button.title = 'This piece has no sections long enough to fold';
      else button.title = `${lens.about} (${LENSES.indexOf(lens) + 1})`;
    }
    this.placeThumb();
    this.updateMeter();
  }

  addGistTime() {
    const byline = this.article?.root.querySelector('.doc-byline');
    if (!byline) return;
    byline.querySelector('.gist-time')?.previousElementSibling?.remove();
    byline.querySelector('.gist-time')?.remove();
    const cut = this.lensMinutes('supercut');
    if (!cut) return;
    byline.append(el('span', 'sep', '·'), el('span', 'gist-time', `${cut} min supercut`));
  }

  onFrame(top, height, read) {
    if (!this.article) return;
    const bar = 56;
    if (this.titleEl) {
      const titleBottom = this.titleEl.getBoundingClientRect().bottom - this.layer.scroller.getBoundingClientRect().top;
      this.root.classList.toggle('past-title', titleBottom < bar);
    }
    this.rail?.update(top, height);
    this.updateMeter(read);
  }

  updateMeter(fraction) {
    if (!this.article) return;
    const scroller = this.layer.scroller;
    if (fraction === undefined) {
      const max = scroller.scrollHeight - scroller.clientHeight;
      fraction = max > 0 ? Math.min(1, scroller.scrollTop / max) : 0;
    }
    const total = this.lensMinutes(this.lens) ?? this.lensMinutes('read');
    const left = Math.max(0, Math.round(total * (1 - fraction)));
    this.layer.meter.textContent = fraction > 0.985 ? 'Finished' : `${Math.round(fraction * 100)}% · ${left} min left`;
  }

  /* Reading speed */

  // The words a minute reading times assume here: the reader's own pace, leaning
  // toward their pace in this piece. A book's chapters share one. A shared page
  // knows nothing about whoever opens it, or whoever sent it.
  readingWpm(key = this.article?.key) {
    if (this.shared || !this.settings?.learnReadingSpeed) return DEFAULT_WPM;
    const profile = this.readingSpeed;
    // The meter asks on every frame of a scroll.
    if (this.wpm?.profile !== profile || this.wpm.key !== key) {
      this.wpm = { profile, key, value: estimateReadingSpeed(profile, { doc: docHash(key && highlightURL(key)) }).wpm };
    }
    return this.wpm.value;
  }

  // Merged, so a sample still being saved isn't lost.
  async loadPace() {
    if (!this.shared) this.readingSpeed = mergeProfiles(this.readingSpeed, await loadReadingSpeed());
  }

  setLearning(on) {
    if (!this.settings) return;
    this.settings.learnReadingSpeed = on;
    this.paceTracker.setEnabled(!this.shared && Boolean(on));
    this.refreshReadingTimes();
  }

  refreshReadingTimes() {
    if (!this.article) return;
    const time = this.article.root.querySelector('.doc-byline .read-time');
    if (time) time.textContent = `${this.lensMinutes('read')} min read`;
    this.addGistTime();
    this.updateDock();
  }

  onReadingSample(sample) {
    this.readingSpeed = recordSample(this.readingSpeed, sample);
    this.refreshReadingTimes();
    // Another tab may have saved samples of its own.
    saveReadingSample(sample).then(profile => {
      if (!profile) return;
      this.readingSpeed = mergeProfiles(this.readingSpeed, profile);
      this.refreshReadingTimes();
    });
  }

  // Times the open article until stopPace. Nothing is timed on a shared page.
  startPace() {
    this.stopPace();
    if (this.shared || !this.article) return;
    this.paceTracker.setEnabled(Boolean(this.settings.learnReadingSpeed));
    this.paceTracker.start({
      docKey: highlightURL(this.article.key),
      lens: this.lens,
      hasKeys: this.keys.size > 0,
      touch: this.touch.matches,
    });
    this.paceEvents = new AbortController();
    const { signal } = this.paceEvents;
    const pause = () => this.syncPause();
    document.addEventListener('visibilitychange', pause, { signal });
    window.addEventListener('blur', pause, { signal });
    window.addEventListener('focus', pause, { signal });
    // Only a new width moves the text. On a phone the height changes whenever
    // the browser's bars slide away.
    let width = window.innerWidth;
    window.addEventListener('resize', () => {
      if (window.innerWidth === width) return;
      width = window.innerWidth;
      this.paceJumped();
    }, { signal });
    // Whatever opens or closes over the text does it by its hidden attribute.
    const covers = new MutationObserver(pause);
    for (const cover of [...Object.values(this.layer.panels), this.layer.lightbox, this.layer.help]) {
      covers.observe(cover, { attributes: true, attributeFilter: ['hidden'] });
    }
    signal.addEventListener('abort', () => covers.disconnect());
    pause();
    this.paceJumped();
  }

  stopPace() {
    clearTimeout(this.paceTimer);
    this.paceEvents?.abort();
    this.paceEvents = null;
    this.paceTracker.stop();
  }

  // The clock runs only while the text is in front of the reader. On a phone,
  // which shows one app at a time, being visible is enough.
  syncPause() {
    if (!this.paceEvents) return;
    const { layer } = this;
    this.paceTracker.setPaused(
      document.hidden ||
        (!this.touch.matches && !document.hasFocus()) ||
        !layer.isOpen ||
        Boolean(layer.modalOpen) ||
        layer.anyPanelOpen() ||
        !layer.lightbox.hidden ||
        !layer.help.hidden,
    );
  }

  // Spine moved the text, or laid it out again. The clock starts over from
  // wherever that lands: once the scroll settles, or soon if nothing scrolls.
  paceJumped() {
    if (!this.paceEvents) return;
    this.paceTracker.onJump();
    clearTimeout(this.paceTimer);
    this.paceTimer = setTimeout(() => {
      if (!this.layer.scrolling) this.paceLanded();
    }, 200);
  }

  paceLanded() {
    clearTimeout(this.paceTimer);
    this.paceXray = this.xray;
    this.paceTracker.onJump({ sentenceN: this.pacePlace().n });
  }

  // Once per settled scroll, as the tracker asks.
  trackPace() {
    const xray = this.paceXray;
    this.paceXray = this.xray;
    const scrolledFor = this.layer.scrolledAt - (this.paceScrollStartedAt ?? this.layer.scrolledAt);
    this.paceScrollStartedAt = null;
    const tracker = this.paceTracker;
    if (!this.paceEvents || !tracker.enabled || this.lens === 'outline') return;
    this.syncPause();
    // Holding ⌥ fades the text in any lens: that's a look at the key sentences.
    if (tracker.paused || xray) {
      this.paceLanded();
      return;
    }
    // On a computer Skim fades nothing while the page rests, so a nudge between
    // two stretches of reading is the same as in Read. A long glide isn't.
    const skimming = this.lens === 'skim' && !this.touch.matches && scrolledFor > SKIM_SCROLL_MS;
    const { n, viewportWords } = this.pacePlace();
    if (n === null) return;
    // From the furthest sentence the tracker has counted, so going back a line
    // or two never counts the same words twice.
    const from = tracker.segment?.lastN ?? n;
    const deltaWords = this.article.sentences.slice(from, n).reduce((sum, s) => sum + (this.paceCounts(s) ? s.words : 0), 0);
    tracker.touch = this.touch.matches;
    tracker.onScroll({ sentenceN: n, deltaWords, viewportWords: viewportWords || 200, isUser: true, skimming });
  }

  // The first sentence with a line below the top bar, and how many words are on
  // screen from there. Measured from the sentences themselves: topSentence asks
  // what's under one point, and between two lines that's only the paragraph.
  pacePlace() {
    const box = this.layer.scroller.getBoundingClientRect();
    const top = box.top + 110;
    let n = null;
    let viewportWords = 0;
    for (const block of this.article?.blocks ?? []) {
      const rect = block.el.getBoundingClientRect();
      if (!rect.height || rect.bottom <= top) continue;
      if (rect.top >= box.bottom) break;
      for (const sentence of block.sentences) {
        const shown = sentence.frags.some(frag => [...frag.getClientRects()].some(line => line.bottom > top && line.top < box.bottom));
        if (!shown) continue;
        n ??= sentence.n;
        if (this.paceCounts(sentence)) viewportWords += sentence.words;
      }
    }
    return { n, viewportWords };
  }

  // Whether the lens leaves a sentence to be read: in Supercut unless it's
  // folded, and on a phone in Skim unless it's faded.
  paceCounts(sentence) {
    if (this.lens === 'supercut') return !sentence.frags[0]?.closest('.h:not(.open), .hb:not(.open)');
    if (this.lens !== 'skim' || !this.keys.size || !this.touch.matches) return true;
    return this.keys.has(sentence.id) || sentence.lead || sentence.block.el.classList.contains('lit');
  }

  /* Reading position */

  topSentence() {
    const anchor = this.captureAnchor();
    return anchor?.sentence ? Number(anchor.sentence) : null;
  }

  savePositionSoon() {
    clearTimeout(this.positionTimer);
    this.positionTimer = setTimeout(() => this.savePositionNow(), 700);
  }

  savePositionNow() {
    if (!this.article || !this.layer.isOpen) return;
    const scroller = this.layer.scroller;
    const max = scroller.scrollHeight - scroller.clientHeight;
    const ratio = max > 0 ? scroller.scrollTop / max : 0;
    if (Math.abs(scroller.scrollTop - this.lastTop) < 1) return;
    this.lastTop = scroller.scrollTop;
    this.moved = true;
    savePosition(this.article.key, { n: this.topSentence(), ratio });
  }

  async restorePosition() {
    const article = this.article;
    const saved = await loadPosition(article.key);
    if (!saved || saved.ratio < 0.03 || saved.ratio > 0.985) return;
    requestAnimationFrame(() => {
      if (this.article !== article || this.moved || !this.layer.isOpen) return;
      const target = saved.n && [...this.article.root.querySelectorAll(`.s[data-s="${saved.n}"]`)].find(span => span.getClientRects().length);
      const scroller = this.layer.scroller;
      this.paceJumped();
      if (target) scroller.scrollTop = Math.max(0, this.layer.offsetOf(target) - 110);
      else scroller.scrollTop = saved.ratio * (scroller.scrollHeight - scroller.clientHeight);
      this.lastTop = scroller.scrollTop;
      this.layer.toast('Picked up where you left off', {
        label: 'Start over',
        action: () => this.layer.scrollTo(0),
        duration: 5000,
      });
    });
  }

  /* Keys */

  onKey(event) {
    const { key } = event;
    if (key === 'Alt') {
      if (!event.repeat) this.setXray(true);
      return false;
    }
    if (event.metaKey || event.ctrlKey) return false;
    const target = event.composedPath()[0];
    if (target?.matches?.('input, textarea, select, [contenteditable]')) return false;
    if (key === 'Escape') {
      if (this.highlighter?.dismiss()) return true;
      if (this.layer.closeLightbox()) return true;
      if (!this.layer.help.hidden) return this.layer.toggleHelp(false) || true;
      if (this.layer.closePanels()) return true;
      if (this.hover?.isOpen) {
        this.hover.close();
        return true;
      }
      this.close();
      return true;
    }
    if (event.altKey) return false;
    const lensIndex = ['1', '2', '3', '4'].indexOf(key);
    if (lensIndex > -1) {
      const lens = LENSES[lensIndex];
      if (this.lensButtons[lens.id].classList.contains('unavailable')) this.layer.togglePanel('intelligence', true);
      else this.setLens(lens.id);
      return true;
    }
    switch (key) {
      case 'h':
        return this.highlighter?.apply() ?? false;
      case ']':
        this.stepLens(1);
        return true;
      case '[':
        this.stepLens(-1);
        return true;
      case '=':
      case '+':
        this.set('size', Math.min(30, this.settings.size + 1));
        return true;
      case '-':
      case '_':
        this.set('size', Math.max(14, this.settings.size - 1));
        return true;
      case 't': {
        // From whatever shows now to the next theme that looks different.
        const order = ['paper', 'white', 'sepia', 'dusk', 'night'];
        this.set('theme', order[(order.indexOf(this.root.dataset.theme) + 1) % order.length]);
        this.layer.toast(`${THEMES.find(theme => theme.id === this.settings.theme).label} theme`, { duration: 1200 });
        return true;
      }
      case 'o':
        this.set('rail', !this.settings.rail);
        return true;
      case 'e':
        if (this.lens === 'supercut') {
          toggleAll(this.article.root);
          this.paceJumped();
        }
        else if (this.lens === 'outline') {
          const allOpen = this.article.sections.every(s => !this.outline.summaries.has(s.index) || s.el.classList.contains('open'));
          if (allOpen) this.outline.foldAll();
          else this.outline.openAll();
        }
        return true;
      case 'j':
      case 'k':
        this.jumpSection(key === 'j' ? 1 : -1);
        return true;
      case '?':
        this.fillHelp();
        this.layer.toggleHelp();
        return true;
      default:
        return false;
    }
  }

  jumpSection(direction) {
    if (!this.article) return;
    const top = this.layer.scroller.scrollTop + 100;
    // Headings you can see; the untitled opening isn't a stop.
    const tops = this.article.sections
      .filter(section => section.headingEl?.getClientRects().length)
      .map(section => ({ section, at: this.layer.offsetOf(section.headingEl) }))
      .sort((a, b) => a.at - b.at);
    const next =
      direction > 0 ? tops.find(entry => entry.at > top + 4) : [...tops].reverse().find(entry => entry.at < top - 8);
    if (next) this.layer.scrollTo(Math.max(0, next.at - 80));
    else if (direction < 0) this.layer.scrollTo(0);
  }

  /* Panels */

  fillPanel(name, panel) {
    if (name === 'appearance') this.fillAppearance(panel);
    else if (name === 'intelligence') this.fillIntelligence(panel);
    else if (name === 'share') this.fillShare(panel);
  }

  segmented(options, current, onPick, className = '') {
    const group = el('div', `segmented ${className}`);
    group.setAttribute('role', 'radiogroup');
    for (const option of options) {
      const button = el('button', null, option.label);
      button.type = 'button';
      button.setAttribute('role', 'radio');
      button.setAttribute('aria-checked', String(option.id === current));
      if (option.font) button.style.fontFamily = option.font;
      button.addEventListener('click', () => {
        for (const other of group.children) other.setAttribute('aria-checked', 'false');
        button.setAttribute('aria-checked', 'true');
        onPick(option.id);
      });
      group.append(button);
    }
    return group;
  }

  fillAppearance(panel) {
    panel.replaceChildren();
    const themes = el('section');
    themes.append(el('h3', null, 'Theme'));
    const grid = el('div', 'themes');
    grid.setAttribute('role', 'radiogroup');
    for (const theme of THEMES) {
      const button = el('button', theme.id === 'auto' ? 'swatch auto' : 'swatch');
      button.type = 'button';
      button.setAttribute('role', 'radio');
      button.setAttribute('aria-checked', String(theme.id === this.settings.theme));
      const chip = el('span', 'chip');
      chip.append(el('span', null, 'Aa'));
      chip.style.background = theme.bg;
      chip.style.color = theme.ink;
      button.append(chip, theme.label);
      button.addEventListener('click', () => {
        for (const other of grid.children) other.setAttribute('aria-checked', 'false');
        button.setAttribute('aria-checked', 'true');
        this.set('theme', theme.id);
      });
      grid.append(button);
    }
    themes.append(grid);

    const type = el('section');
    type.append(el('h3', null, 'Type'));
    const fontRow = el('div', 'row');
    fontRow.append(
      el('span', null, 'Font'),
      this.segmented(
        [
          { id: 'newsreader', label: 'Newsreader', font: "'Spine Newsreader', Georgia, serif" },
          { id: 'charter', label: 'Charter', font: 'Charter, Georgia, serif' },
          { id: 'sans', label: 'Sans', font: 'var(--font-ui)' },
        ],
        this.settings.font,
        id => this.set('font', id),
        'font-choice',
      ),
    );
    const sizeRow = el('div', 'row');
    const stepper = el('div', 'stepper');
    const smaller = el('button', null, 'A');
    smaller.style.fontSize = '13px';
    smaller.setAttribute('aria-label', 'Smaller text');
    const bigger = el('button', null, 'A');
    bigger.style.fontSize = '19px';
    bigger.setAttribute('aria-label', 'Larger text');
    const output = el('output', null, `${this.settings.size}px`);
    smaller.addEventListener('click', () => {
      this.set('size', Math.max(14, this.settings.size - 1));
      output.textContent = `${this.settings.size}px`;
    });
    bigger.addEventListener('click', () => {
      this.set('size', Math.min(30, this.settings.size + 1));
      output.textContent = `${this.settings.size}px`;
    });
    stepper.append(smaller, output, bigger);
    sizeRow.append(el('span', null, 'Size'), stepper);
    const widthRow = el('div', 'row');
    widthRow.append(
      el('span', null, 'Width'),
      this.segmented(
        [
          { id: 'narrow', label: 'Narrow' },
          { id: 'medium', label: 'Medium' },
          { id: 'wide', label: 'Wide' },
        ],
        this.settings.width,
        id => this.set('width', id),
      ),
    );
    const leadingRow = el('div', 'row');
    leadingRow.append(
      el('span', null, 'Spacing'),
      this.segmented(
        [
          { id: 'compact', label: 'Compact' },
          { id: 'normal', label: 'Normal' },
          { id: 'airy', label: 'Airy' },
        ],
        this.settings.leading,
        id => this.set('leading', id),
      ),
    );
    type.append(fontRow, sizeRow, widthRow, leadingRow);
    panel.append(themes, type);
  }

  switchRow(label, hint, name, { disabled = false } = {}) {
    const row = el('div', 'switch-row');
    const what = el('div', 'what', label);
    if (hint) what.append(el('small', null, hint));
    const toggle = el('button', 'switch');
    toggle.type = 'button';
    toggle.setAttribute('role', 'switch');
    toggle.setAttribute('aria-checked', String(Boolean(this.settings[name])));
    toggle.setAttribute('aria-label', label);
    if (disabled) toggle.disabled = true;
    row.append(what, toggle);
    row.addEventListener('click', () => {
      if (disabled) return;
      const value = !this.settings[name];
      toggle.setAttribute('aria-checked', String(value));
      this.set(name, value);
    });
    return row;
  }

  fillIntelligence(panel) {
    panel.replaceChildren();
    const { state } = this.ai;
    const head = el('section');
    const box = el('div', 'ai-state');
    const glyph = el('div', 'glyph');
    glyph.innerHTML = icon('sparkles');
    const text = el('p');
    const actions = el('div', 'actions');
    const button = (label, primary, action) => {
      const b = el('button', primary ? 'button primary' : 'button', label);
      b.type = 'button';
      b.addEventListener('click', action);
      actions.append(b);
      return b;
    };
    const settingsButton = () => button('Settings', false, () => chrome.runtime.sendMessage({ type: 'spine:options' }));
    const strong = value => {
      const s = el('strong', null, value);
      text.append(s);
    };
    const when = this.ai.at ? new Date(this.ai.at).toLocaleDateString(undefined, { day: 'numeric', month: 'short' }) : '';
    if (this.shared) {
      // Whoever shared the piece read it; this page only shows the notes.
      if (state === 'ready') {
        strong('The notes came with this link');
        text.append([modelName(this.ai.model), when].filter(Boolean).join(' · ') || 'Written when the piece was read');
      } else {
        strong('Shared without notes');
        text.append('Spine hadn’t read this piece when it was shared, so it shows as written.');
      }
      button('Get Spine', true, () => this.getSpine());
    } else if (state === 'consent') {
      strong(`Read this with ${this.who}?`);
      text.append(
        this.cost?.engine === 'chatgpt'
          ? 'When you open an article, Spine sends its text to ChatGPT, so it can pick the key sentences and write the notes. It runs on your ChatGPT plan and counts toward its usage limits. Spine sends nothing else. You can turn this off in settings.'
          : this.cost?.billing === 'plan'
            ? `When you open an article, Spine asks ${this.tool} on this computer to read it, so it can pick the key sentences and write the notes. It runs on your ${this.plan} plan and counts toward its usage limits. Spine sends nothing else, and never sees your sign-in. You can turn this off in settings.`
            : `When you open an article, Spine sends its text to Anthropic’s API with your key, so Claude can pick the key sentences and write the notes. Anthropic bills it to your API credits, not a Claude.ai subscription: about ${money(this.cost?.estimate ?? 0)} for this one, once. It sends nothing else. You can turn this off in settings.`,
      );
      button(`Read with ${this.who}`, true, () => this.consent());
      settingsButton();
    } else if (state === 'confirm') {
      strong('A long one');
      text.append(`Reading it costs ${this.costLine()}. Spine asks first above ${money(this.settings.askAbove ?? 0)}; change that in settings.`);
      button('Read it', true, () => this.read(Boolean(this.ai.force)));
      settingsButton();
    } else if (state === 'no-key') {
      strong('Choose who reads');
      text.append('Spine reads with ChatGPT or Claude Code, on a plan you already pay for, or with an Anthropic API key. Choose one to bring the key sentences forward, fold the rest and write a note for each section.');
      button('Choose', true, () => {
        this.layer.closePanels();
        this.onboard.show('choose');
      });
      settingsButton();
    } else if (state === 'reading' || state === 'bridging') {
      strong(state === 'reading' ? `${this.who} is reading this piece` : 'Writing bridges');
      text.append('Key sentences light up as they’re chosen. You can keep reading.');
      button('Stop', false, () => {
        this.analysis?.cancel();
        this.setAI('paused');
      });
    } else if (state === 'error') {
      strong(`${this.who} couldn’t read this piece`);
      text.append(this.ai.message ?? '');
      button('Try again', true, () => this.read(false));
      settingsButton();
    } else if (state === 'short') {
      strong('A short piece');
      text.append(`At ${this.article?.words ?? 0} words, Spine didn’t ask ${this.who} to read it. Reading it costs ${this.costLine()}.`);
      button('Read it anyway', true, () => this.read(true));
    } else if (state === 'paused') {
      strong('Not read yet');
      text.append(`Spine waits for you before asking ${this.who} to read.${this.cost ? ` Reading it costs ${this.costLine()}.` : ''}`);
      button(`Read with ${this.who}`, true, () => this.read(false));
      settingsButton();
    } else if (state === 'ready') {
      strong(this.ai.cached ? 'Notes saved from before' : 'Notes ready');
      const model = modelName(this.ai.model);
      const spent =
        this.ai.billing === 'plan'
          ? `on your ${planOf(this.ai.engine)} plan`
          : this.ai.cost
            ? `${money(this.ai.cost)} of API credits`
            : '';
      text.append([model, when, spent].filter(Boolean).join(' · ') || `Written by ${this.who}`);
      button(this.cost?.billing === 'api' ? `Read again, ~${money(this.cost.full)}` : 'Read again', false, () => this.read(true));
      settingsButton();
    } else {
      strong('Reading notes');
      text.append(`${this.who} hasn’t read this piece yet.`);
      button(`Read with ${this.who}`, true, () => this.read(false));
    }
    box.append(glyph, text);
    head.append(box, actions);
    // OpenAI asks apps to show when they use a ChatGPT plan, and where to manage it.
    if (this.cost?.engine === 'chatgpt' && state !== 'no-key') {
      const line = el('p', 'plan-line', 'Using ChatGPT plan · ');
      const manage = el('a', null, 'Manage usage');
      manage.href = MANAGE_USAGE;
      manage.target = '_blank';
      manage.rel = 'noopener';
      line.append(manage);
      head.append(line);
    }

    const ideas = el('section');
    ideas.append(el('h3', null, 'Reading ideas'));
    ideas.append(
      this.switchRow('Accent the key sentences', 'While you skim, they turn the accent color', 'emphasis'),
      this.switchRow('Bridges in folded text', 'A line in the author’s voice inside each pill', 'bridges'),
      this.switchRow('Group lists other ways', 'A dropdown above lists that could be grouped differently', 'regroup'),
      this.switchRow('Lists as cards', 'Chunky lists become cards you slide through', 'cards'),
      this.switchRow('Outline beside the text', 'On wide screens. Press O', 'rail'),
    );
    const hint = el('p', 'kbd-hint');
    if (this.touch.matches) hint.textContent = 'In Skim, the key sentences stay while the rest fades. Tap a faded paragraph to read it.';
    else hint.innerHTML = 'Hold <kbd>⌥</kbd> to see the key sentences without scrolling. Press <kbd>?</kbd> for all shortcuts.';
    ideas.append(hint);
    panel.append(head, ideas);
  }

  // Puts text on the clipboard; false when the browser won't.
  async writeClipboard(text) {
    try {
      await navigator.clipboard.writeText(text);
      return true;
    } catch {
      const area = el('textarea');
      area.value = text;
      area.style.cssText = 'position:fixed;opacity:0';
      this.layer.shadow.append(area);
      area.select();
      const copied = document.execCommand('copy');
      area.remove();
      return copied;
    }
  }

  async copy(text, message) {
    const copied = await this.writeClipboard(text);
    this.layer.closePanels();
    this.layer.toast(copied ? message : 'Your browser didn’t let Spine copy. Try again.');
  }

  /* Share links */

  // Whether sharing is set up here, and this article's link if it has one.
  async refreshShare() {
    // A book is shared as a file, not a chapter at a time.
    if (this.shared || !this.article || this.article.meta.isBook) return;
    const key = this.article.key;
    const state = await chrome.runtime.sendMessage({ type: 'spine:share-status', key }).catch(() => null);
    if (this.article?.key === key) this.shareState = state;
  }

  // What a link would show, so sharing an unchanged article again reuses it.
  shareStamp() {
    return [this.article.fingerprint, this.ai.at ?? '', Boolean(this.notes), Object.keys(this.bridges).length, Boolean(this.lists), this.settings.shareFrom].join(':');
  }

  // The article as found and the notes as they are now: everything a shared
  // page needs to show it the same way, with no one reading it again.
  sharePayload() {
    const notes = this.notes ?? null;
    return {
      v: 1,
      article: this.snapshot,
      fingerprint: this.article.fingerprint,
      notes,
      lists: notes ? this.lists : null,
      bridges: notes ? this.bridges : null,
      // The folds already asked about, so the app has none left to ask.
      asked: notes ? this.runs.map(run => run.key) : null,
      by: notes ? { model: this.ai.model ?? null, engine: this.ai.engine ?? null, at: this.ai.at ?? null } : null,
      from: this.settings.shareFrom,
    };
  }

  // Who a link says it's from, asked where links are made and kept for the next.
  nameField() {
    const field = el('label', 'share-from');
    const input = el('input');
    input.type = 'text';
    input.maxLength = 40;
    input.placeholder = 'Your name (optional)';
    input.value = this.settings.shareFrom;
    input.addEventListener('change', () => this.set('shareFrom', input.value.trim()));
    field.append(el('span', null, 'From'), input);
    return field;
  }

  async shareLink() {
    const article = this.article;
    if (!article || !this.snapshot) return;
    this.layer.closePanels();
    this.layer.toast('Making the link…', { duration: 20000 });
    const reply = await chrome.runtime
      .sendMessage({ type: 'spine:share', key: article.key, stamp: this.shareStamp(), payload: this.sharePayload() })
      .catch(error => ({ ok: false, message: error.message }));
    if (this.article !== article) return;
    if (!reply?.ok) {
      this.layer.toast(reply?.message ?? 'Spine couldn’t make the link. Try again.', { duration: 6000 });
      return;
    }
    this.shareState = { ready: true, link: reply.url };
    if (await this.writeClipboard(reply.url)) {
      this.layer.toast(reply.updated ? 'Link copied, with the latest notes' : 'Link copied', {
        label: 'Open',
        action: () => window.open(reply.url, '_blank', 'noopener'),
        duration: 6000,
      });
    } else {
      this.layer.toast('The link is ready', { label: 'Copy', action: () => this.copy(reply.url, 'Link copied'), duration: 8000 });
    }
  }

  async stopSharing() {
    const article = this.article;
    this.layer.closePanels();
    const reply = await chrome.runtime
      .sendMessage({ type: 'spine:unshare', key: article.key })
      .catch(error => ({ ok: false, message: error.message }));
    if (!reply?.ok) {
      this.layer.toast(reply?.message ?? 'Spine couldn’t delete the link. Try again.', { duration: 6000 });
      return;
    }
    if (this.article === article) this.shareState = { ready: true, link: null };
    this.layer.toast('Link deleted. It stops working within 2 minutes.', { duration: 5000 });
  }

  fillShare(panel) {
    panel.replaceChildren();
    const article = this.article;
    const menu = el('div', 'menu');
    const item = (iconName, label, hint, action, enabled = true) => {
      const button = el('button');
      button.type = 'button';
      button.innerHTML = icon(iconName);
      const text = el('span', null, label);
      if (hint) text.append(el('small', null, hint));
      button.append(text);
      if (!enabled) {
        button.disabled = true;
        button.style.opacity = '0.45';
        button.style.cursor = 'default';
      } else button.addEventListener('click', action);
      menu.append(button);
    };
    if (!article) {
      panel.append(el('p', null, 'Nothing to share yet.'));
      return;
    }
    if (this.shared) {
      this.linkItems(item);
      menu.append(el('hr'));
    } else if (this.shareState?.ready) {
      const link = this.shareState.link;
      const busy = this.ai.state === 'reading' || this.ai.state === 'bridging';
      const hint = busy ? 'Once the notes are ready' : link ? link.replace(/^https?:\/\//, '') : 'A page anyone can open, with these notes';
      item('link', link ? 'Copy the share link' : 'Share a link', hint, () => this.shareLink(), !busy);
      if (link) item('unlink', 'Stop sharing', 'The link stops working', () => this.stopSharing());
      menu.append(this.nameField(), el('hr'));
    }
    const supercut = () => exporter.supercutMarkdown(article, this.runs, this.bridges, this.settings.bridges);
    const outline = () => exporter.outlineMarkdown(article, this.outline.summaries);
    const head = exporter.header(article.meta);
    item('scissors', 'Copy the supercut', 'Key sentences and bridges, as Markdown', () =>
      this.copy(`${head}\n\n${supercut()}`, 'Supercut copied'), Boolean(this.runKeys));
    item('list', 'Copy the outline', 'Each section and its note', () =>
      this.copy(`${head}\n\n${outline()}`, 'Outline copied'), this.outline.summaries.size > 0);
    item('file-text', 'Copy as Markdown', 'The whole article, with images', () =>
      this.copy(`${head}\n\n${exporter.articleMarkdown(article)}`, 'Article copied'));
    menu.append(el('hr'));
    if (!this.shared) item('gem', 'Save to Obsidian', this.settings.obsidianVault ? `New note in ${this.settings.obsidianVault}` : 'New note in your open vault', () => {
      const note = exporter.obsidianNote(article, {
        outline: this.outline.summaries.size ? outline() : '',
        supercut: this.runKeys ? supercut() : '',
      });
      exporter.openInObsidian(note, article.meta.title, {
        vault: this.settings.obsidianVault,
        folder: this.settings.obsidianFolder,
      });
      this.layer.closePanels();
      this.layer.toast('Sent to Obsidian');
    });
    item('external-link', 'Open the original', article.meta.host, () => {
      window.open(article.meta.url, '_blank', 'noopener');
      this.layer.closePanels();
    });
    panel.append(menu);
  }

  fillHelp() {
    const keys = [
      [['1'], ['2'], ['3'], ['4']],
      [['['], [']']],
      [['⌥']],
      [['H']],
      [['E']],
      [['J'], ['K']],
      [['O']],
      [['T']],
      [['−'], ['+']],
      [['Esc']],
    ];
    const what = [
      'Read, Skim, Supercut, Outline',
      'Show more or less of the text',
      'Hold to see the key sentences without scrolling',
      'Highlight selected text in yellow',
      'Open or fold everything in Supercut and Outline',
      'Next or previous section',
      'Show or hide the outline beside the text',
      'Next theme',
      'Smaller or larger text',
      this.shared ? 'Close a panel' : 'Close a panel, or close Spine',
    ];
    const card = el('div', 'help-card');
    card.append(el('h2', null, 'Shortcuts'), el('p', null, 'Spine keeps the page’s own shortcuts out of your way while it’s open.'));
    const list = el('dl');
    keys.forEach((group, index) => {
      const dt = el('dt');
      for (const [label] of group) dt.append(el('kbd', null, label));
      list.append(dt, el('dd', null, what[index]));
    });
    card.append(list);
    this.layer.help.replaceChildren(card);
  }
}
