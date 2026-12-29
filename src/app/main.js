// Spine on the web and as an installed app. Books and articles live on
// this device. Encrypted library pairing is separate from ChatGPT sign-in.
import { hooks, tell } from './install.js';
import { Reader, snapshotOf } from '../content/reader.js';
import { icon } from '../content/icons.js';
import { cleanBlock } from '../content/clean.js';
import { extractArticle } from '../content/extract.js';
import { loadFonts } from '../content/fonts.js';
import {
  describeReadingSpeed, giveConsent, hasConsent, loadNotes, loadPosition, loadHighlights, loadReadingSpeed, loadSettings,
  resetReadingSpeed, saveSettings,
} from '../content/settings.js';
import { canonicalUrl, minutes, squash } from '../content/text.js';
import * as chatgpt from '../chatgpt.js';
import { decodeHandoff } from '../shared/handoff.js';
import { SHARE_SERVER } from '../shares.js';
import { browserSync } from '../browser-sync.js';
import { syncControls, showSyncTime } from '../shared/sync-controls.js';
import { highlightURL } from '../shared/highlight-storage.js';
import { DEFAULT_WPM, docHash, emptyProfile, estimateReadingSpeed, scaleMinutes } from '../shared/reading-speed.js';
import { area, library, watchHighlights } from './storage.js';
import { importBookFile } from './epub-browser.js';
import { articleMarkdown, bookObsidianNote, header, openInObsidian, outlineMarkdown, supercutMarkdown } from '../content/exporter.js';
import { buildBookContext, runBookMap, runBookRecap } from '../shared/book-analysis.js';
import { INPUTS, SCHEMAS, SYSTEMS } from '../shared/prompts.js';
import { computeBookRatio, manifestFingerprint } from '../../share/lib/book-schema.js';
import { cleanBlocks } from '../../share/lib/intake-blocks.js';
import STYLES from './app.css';

const local = area('local');
const app = document.getElementById('app');
document.head.append(Object.assign(document.createElement('style'), { textContent: STYLES }));

const el = (tag, className, text) => {
  const element = document.createElement(tag);
  if (className) element.className = className;
  if (text !== undefined) element.textContent = text;
  return element;
};
const button = (className, text, action) => {
  const b = el('button', className, text);
  b.type = 'button';
  b.addEventListener('click', action);
  return b;
};
const wait = ms => new Promise(done => setTimeout(done, ms));
// Safari and the home-screen app keep separate data, so connecting belongs in
// the app.
const installed = () => navigator.standalone === true || matchMedia('(display-mode: standalone)').matches;

const mobileSafari = () => !installed() && (/iPhone|iPad|iPod/.test(navigator.userAgent) ||
  navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
const fonts = loadFonts(file => new URL(`/reader/${file}`, location.origin).href);
let reader = null;
let connectAfterClose = null;
let filter = 'All';

// How fast the reader reads, for the times outside the text. The open reader
// keeps it current as it learns.
let readingSpeed = emptyProfile();
let learning = true;
async function refreshPace() {
  const [profile, settings] = await Promise.all([loadReadingSpeed(), loadSettings()]);
  readingSpeed = profile;
  learning = settings.learnReadingSpeed;
  if (reader) reader.readingSpeed = profile;
}
// With the address of an article or book, the pace leans toward theirs in it.
const currentWpm = (url = null) => learning ? estimateReadingSpeed(readingSpeed, { doc: docHash(url) }).wpm : DEFAULT_WPM;

async function connected() {
  const [{ signedIn }, { shareKey = '' }] = await Promise.all([chatgpt.status(), local.get('shareKey')]);
  return signedIn && Boolean(shareKey);
}

// A pairing code is enough to read and highlight a downloaded copy.
async function render() {
  if (connectAfterClose) {
    showConnect(connectAfterClose);
    connectAfterClose = null;
  } else if (await connected() || (await local.get('syncEnabled')).syncEnabled || (await library.books()).length) await showLibrary();
  else showConnect();
}

/* Connecting */

function showConnect({ again = false, fromLibrary = false } = {}) {
  const view = el('section', 'connect');
  const status = el('p', 'status');
  status.setAttribute('role', 'status');
  const steps = el('ol', 'steps');
  for (const step of [
    ...(!mobileSafari() ? [] : ['In Safari, select Share, then Add to Home Screen. Open Spine from your home screen and continue there.']),
    'On your Mac, open Spine’s settings and find Spine on your iPhone.',
    'Select Sign in for your iPhone, then Copy for your iPhone.',
    'Here, select Paste from your Mac.',
  ]) {
    steps.append(el('li', null, step));
  }
  const pasteBox = el('textarea', 'paste-box');
  pasteBox.placeholder = 'Or paste it here';
  pasteBox.rows = 3;
  pasteBox.spellcheck = false;
  pasteBox.setAttribute('autocapitalize', 'off');
  pasteBox.setAttribute('autocorrect', 'off');
  const connect = async text => {
    status.className = 'status';
    status.textContent = 'Connecting…';
    try {
      const handoff = decodeHandoff(text);
      await chatgpt.adopt(handoff.chatgpt);
      await local.set({ shareKey: handoff.key, shareServer: handoff.server, engine: 'chatgpt' });
      // Connecting ChatGPT is choosing it to read, as signing in is in the extension.
      await giveConsent();
      status.className = 'status ok';
      status.textContent = `Connected${handoff.chatgpt.email ? ` as ${handoff.chatgpt.email}` : ''}.`;
      await wait(700);
      if (reader?.article) {
        // The reader that asked can read now.
        if (reader.book) await openBook(reader.book, reader.book.index);
        else await openArticle(await library.get(reader.article.key));
        return;
      }
      showLibrary();
    } catch (error) {
      status.className = 'status fail';
      status.textContent = error.message;
    }
  };
  const paste = button('primary wide', 'Paste from your Mac', async () => {
    try {
      const text = await navigator.clipboard.readText();
      if (!text) throw new Error('empty');
      await connect(text);
    } catch {
      status.className = 'status fail';
      status.textContent = 'Spine couldn’t read the clipboard. Paste it in the box instead.';
      pasteBox.focus();
    }
  });
  pasteBox.addEventListener('input', () => {
    if (/spine-iphone:[A-Za-z0-9_-]{40,}/.test(pasteBox.value)) connect(pasteBox.value);
  });
  view.append(
    el('h1', 'connect-title', again ? 'Connect ChatGPT again' : 'Spine'),
    el(
      'p',
      'lede',
      again
        ? 'ChatGPT signed Spine out. Make a new sign-in on your Mac and paste it here.'
        : 'Read long writing with its key sentences brought forward. Spine reads each article on your ChatGPT plan, and its reading counts toward your plan’s limits.',
    ),
    steps,
    paste,
    pasteBox,
    status,
  );
  if (again || fromLibrary) view.append(button('ghost wide', 'Not now', () => showLibrary()));
  else steps.before(button('ghost wide', 'Pair a library without ChatGPT', () => {
    sheet('settings', (body, close) => {
      const controls = el('div', 'sync-controls');
      body.append(el('h2', null, 'Library sync'), controls, button('action', 'Cancel', close));
      void syncControls(controls, async (action, code) => {
        await sync[action](code);
        close();
        await showLibrary();
      });
    });
  }));
  if (!again && !fromLibrary) {
    const books = el('div', 'connect-books');
    books.append(bookPicker(), el('p', 'fact', 'Drop a DRM-free EPUB, Markdown or text file here to read it on this device.'));
    view.querySelector('h1').after(books);
  }
  app.replaceChildren(view);
}

/* The library */

async function showLibrary() {
  const view = el('section', 'library');
  const head = el('header', 'top');
  head.append(
    el('h1', 'brand', 'Spine'),
    button('icon', '', () => showSettings()),
    button('primary add', 'Add', async () => (await local.get('shareKey')).shareKey ? showAdd() : showConnect({ fromLibrary: true })),
  );
  head.querySelector('.icon').setAttribute('aria-label', 'Settings');
  head.querySelector('.icon').innerHTML = icon('settings', 'gear') + 'Settings';
  view.append(head);
  if (mobileSafari()) {
    view.append(el('p', 'hint', 'Add Spine to your home screen: select Share, then Add to Home Screen.'));
  }
  const filters = el('nav', 'filters');
  filters.setAttribute('aria-label', 'Library filter');
  for (const label of ['All', 'Articles', 'Books']) {
    const tab = button('filter', label, () => {
      filter = label;
      showLibrary();
    });
    tab.setAttribute('aria-pressed', String(filter === label));
    filters.append(tab);
  }
  filters.append(bookPicker());
  view.append(filters);
  const [articles, books] = await Promise.all([library.list(), library.books(), refreshPace()]);
  const items = filter === 'Books' ? books : filter === 'Articles' ? articles : [...articles, ...books];
  if (!items.length) {
    const empty = el('div', 'empty');
    empty.append(el('p', 'empty-title', filter === 'All' ? 'Nothing to read yet' : `No ${filter.toLowerCase()} yet`),
      el('p', null, filter === 'Articles' ? 'Select Add to save an article by link.' : 'Drop a DRM-free EPUB, Markdown or text file here, or choose Import book.'));
    view.append(empty);
  } else {
    const list = el('ul', 'list');
    items.sort((a, b) => b.addedAt - a.addedAt);
    list.append(...await Promise.all(items.map(item => item.kind === 'book' ? bookRow(item) : row(item))));
    view.append(list);
  }
  app.replaceChildren(view);
}

async function row(article) {
  const item = el('li', 'row');
  const open = button('row-open', '', () => openArticle(article));
  const site = el('span', 'row-site');
  if (article.favicon) {
    const icon = el('img');
    icon.src = article.favicon;
    icon.alt = '';
    icon.referrerPolicy = 'no-referrer';
    icon.onerror = () => icon.remove();
    site.append(icon);
  }
  site.append(el('span', null, article.site || new URL(article.url).hostname));
  const [notes, place] = await Promise.all([loadNotes(article.id), loadPosition(article.id)]);
  const facts = [`${minutes(article.words, currentWpm(article.id))} min`];
  if (notes?.notes) facts.push('Key sentences ready');
  if (place?.ratio > 0.03) facts.push(place.ratio > 0.985 ? 'Finished' : `${Math.round(place.ratio * 100)}% read`);
  open.append(site, el('span', 'row-title', article.title), el('span', 'row-facts', facts.join(' · ')));
  const more = button('row-more', '', () => showActions(article));
  more.setAttribute('aria-label', `More for ${article.title}`);
  more.innerHTML = '<svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="5" cy="12" r="1.6"/><circle cx="12" cy="12" r="1.6"/><circle cx="19" cy="12" r="1.6"/></svg>';
  item.append(open, more);
  return item;
}

async function bookRow(book) {
  const item = el('li', 'row book-row');
  const open = button('row-open', '', () => openBook(book));
  const cover = el('span', 'book-cover', book.title[0]);
  cover.setAttribute('aria-hidden', 'true');
  if (/^data:image\/(jpeg|png|webp|gif);base64,/i.test(book.cover)) {
    const image = el('img', 'book-cover');
    image.alt = '';
    image.src = book.cover;
    image.onerror = () => image.replaceWith(cover);
    open.append(image);
  } else open.append(cover);
  const place = await loadPosition(book.id);
  const ratio = Math.min(1, Math.max(0, place?.bookRatio ?? 0));
  const progress = el('span', 'book-progress');
  const fill = el('i');
  fill.style.width = ratio * 100 + '%';
  progress.append(fill);
  open.append(el('span', 'row-site', book.byline || 'Book'), el('span', 'row-title', book.title),
    el('span', 'row-facts', `Ch. ${(place?.chapterIndex ?? 0) + 1} of ${book.chapterCount} · ${Math.round(ratio * 100)}% read`), progress);
  const more = button('row-more', '•••', () => showActions(book));
  more.setAttribute('aria-label', `More for ${book.title}`);
  item.append(open, more);
  return item;
}

function bookPicker() {
  const picker = el('input');
  picker.type = 'file';
  picker.accept = '.epub,.md,.markdown,.txt,application/epub+zip,text/markdown,text/plain';
  picker.hidden = true;
  picker.onchange = () => {
    if (picker.files[0]) importBook(picker.files[0]);
    picker.value = '';
  };
  const choose = button('book-picker', 'Import book', () => picker.click());
  choose.title = 'Choose a DRM-free EPUB, Markdown or text file';
  const container = el('span', 'book-import');
  container.append(choose, picker);
  return container;
}

for (const type of ['dragover', 'dragleave', 'drop']) {
  window.addEventListener(type, event => {
    if (!event.dataTransfer?.types.includes('Files')) return;
    event.preventDefault();
    app.classList.toggle('dropping', type === 'dragover' && !reader?.layer.isOpen);
    if (type === 'drop' && !reader?.layer.isOpen && !document.querySelector('dialog[open]')) {
      importBook(event.dataTransfer.files[0]);
    }
  });
}

// A sync already in progress can finish before it sees a new local write.
// Only report success once the paired library has acknowledged this version.
async function bookStatus(id, map) {
  const key = 'libraryBase:' + id;
  const data = await local.get(['syncEnabled', 'syncStatus', key]);
  if (!data.syncEnabled) return map ? 'Book Map saved on this device.' : 'Saved here. Pair your library in Settings to sync with your iPhone.';
  const base = data[key];
  if (base?.manifest && (!map || base.bookMap?.at === map.createdAt)) {
    return map ? 'Book Map synced.' : 'Saved to your paired library.';
  }
  return 'Saved here. ' + (data.syncStatus?.error || 'Sync pending.');
}

async function importBook(file) {
  const status = el('p', 'fact', 'Reading ' + (file?.name || 'book') + '…');
  status.setAttribute('role', 'status');
  const dialog = sheet('settings', body => body.append(el('h2', null, 'Import book'), status));
  dialog.setAttribute('aria-busy', 'true');
  dialog.oncancel = event => event.preventDefault();
  try {
    const book = await importBookFile(file);
    const { url, title } = book.manifest.meta;
    const key = 'book:' + url;
    if ((await local.get(key))[key]) throw new Error('This book is already in your library.');
    status.textContent = 'Saving ' + title + '…';
    // captureBook writes the manifest, chapters and shelf entry in one
    // IndexedDB transaction, then immediately calls sync() when paired.
    await sync.captureBook(book);
    filter = 'Books';
    await showLibrary();
    const message = await bookStatus(url);
    dialog.close();
    const notice = el('div', 'imported');
    notice.append(el('span', 'fact', message), button('ghost', 'Open Book Map', async () => {
      await openBook({ id: url });
      if (reader?.book?.id === url && reader.layer.isOpen) showMap(reader.book);
    }));
    app.querySelector('.filters')?.after(notice);
  } catch (error) {
    status.textContent = error.message;
    dialog.removeAttribute('aria-busy');
    dialog.oncancel = null;
    dialog.querySelector('.sheet-body').append(button('action', 'Done', () => dialog.close()));
  }
}

/* Sheets */

function sheet(className, build) {
  const dialog = el('dialog', `sheet ${className}`);
  const close = () => dialog.close();
  dialog.addEventListener('close', () => dialog.remove());
  // A tap on the dimmed page closes the sheet.
  dialog.addEventListener('click', event => {
    if (event.target === dialog && !dialog.hasAttribute('aria-busy')) close();
  });
  const body = el('div', 'sheet-body');
  build(body, close);
  dialog.append(body);
  document.body.append(dialog);
  dialog.showModal();
  return dialog;
}

// The first web address in what was pasted, with https:// if it had none.
function linkIn(text) {
  const found = String(text).match(/https?:\/\/[^\s<>"']+/i)?.[0] ?? String(text).trim().match(/^[\w.-]+\.[a-z]{2,}(\/\S*)?$/i)?.[0];
  if (!found) return null;
  try {
    const url = new URL(/^https?:/i.test(found) ? found : `https://${found}`);
    return /^https?:$/.test(url.protocol) ? url.href : null;
  } catch {
    return null;
  }
}

function showAdd(prefill = '') {
  sheet('add', (body, close) => {
    const input = el('input', 'link');
    input.type = 'url';
    input.inputMode = 'url';
    input.placeholder = 'https://';
    input.value = prefill;
    input.setAttribute('autocapitalize', 'off');
    input.setAttribute('autocorrect', 'off');
    input.spellcheck = false;
    const status = el('p', 'status');
    status.setAttribute('role', 'status');
    const add = async text => {
      const url = linkIn(text ?? input.value);
      if (!url) {
        status.className = 'status fail';
        status.textContent = 'That isn’t a link. Copy the article’s link and try again.';
        return;
      }
      input.value = url;
      for (const control of body.querySelectorAll('button, input')) control.disabled = true;
      status.className = 'status';
      try {
        const article = await addArticle(url, step => (status.textContent = step));
        close();
        // iOS colours the status bar from what's on screen; give it the
        // library, not the sheet's dimmed page, before the reader covers it.
        await wait(300);
        await openArticle(article);
      } catch (error) {
        status.className = 'status fail';
        status.textContent = error.message;
        for (const control of body.querySelectorAll('button, input')) control.disabled = false;
      }
    };
    const form = el('form', 'add-form');
    form.addEventListener('submit', event => {
      event.preventDefault();
      add();
    });
    const actions = el('div', 'actions');
    actions.append(
      button('ghost', 'Paste link', async () => {
        try {
          const text = await navigator.clipboard.readText();
          if (linkIn(text)) await add(text);
          else {
            status.className = 'status fail';
            status.textContent = 'There’s no link on the clipboard.';
          }
        } catch {
          input.focus();
        }
      }),
      Object.assign(el('button', 'primary', 'Add'), { type: 'submit' }),
    );
    form.append(input, actions);
    body.append(el('h2', null, 'Add an article'), form, status);
  });
}

function showActions(article) {
  sheet('actions', (body, close) => {
    const original = el('a', 'action', 'Open the original');
    original.href = article.url;
    original.target = '_blank';
    original.rel = 'noopener';
    const remove = button('action danger', 'Remove from Spine', async () => {
      const paired = (await local.get('syncEnabled')).syncEnabled;
      if ((paired || article.kind === 'book') &&
          !confirm(`Remove this ${article.kind || 'article'} and its highlights${paired ? ' from all paired devices' : ''}?`)) return;
      if (article.kind === 'book') mapJobs.get(article.id)?.controller.abort();
      await sync.remove(article.id);
      close();
      showLibrary();
    });
    body.append(el('h2', 'clip', article.title));
    if (article.kind !== 'book') body.append(original);
    body.append(remove, button('action', 'Cancel', close));
  });
}

async function showSettings() {
  const [account, preferences] = await Promise.all([chatgpt.status(), loadSettings(), refreshPace()]);
  const inReader = reader?.layer.isOpen;
  const dialog = sheet('settings', (body, close) => {
    const title = el('div', 'settings-title');
    title.append(el('h2', null, 'Settings'), button('done', 'Done', close));
    const controls = el('div', 'sync-controls');
    body.append(title, el('h3', null, 'Library sync'), controls);
    void syncControls(controls, (action, code) => sync[action](code));

    const lens = el('select');
    for (const name of ['Read', 'Skim', 'Supercut', 'Outline']) {
      lens.append(new Option(name, name.toLowerCase()));
    }
    lens.value = preferences.lens;
    lens.onchange = () => saveSettings({ lens: lens.value });
    const start = el('label', 'preference', 'Open articles in');
    start.append(lens);
    body.append(el('h3', null, 'Reading'), start);
    if (account.signedIn) {
      const auto = el('input');
      auto.type = 'checkbox';
      auto.checked = preferences.autoRead;
      auto.onchange = () => saveSettings({ autoRead: auto.checked });
      const label = el('label', 'preference', 'Read with ChatGPT automatically');
      label.append(auto);
      body.append(label);
    }
    const learn = el('input');
    learn.type = 'checkbox';
    learn.id = 'learnReadingSpeed';
    learn.checked = learning;
    const learnLabel = el('label', 'preference', 'Learn my reading speed');
    learnLabel.append(learn);
    const speed = el('p', 'fact');
    speed.setAttribute('role', 'status');
    const reset = button('ghost', 'Reset reading speed', async () => {
      const profile = await resetReadingSpeed();
      if (!profile) return void (speed.textContent = 'Spine couldn’t reset it. Try again.');
      readingSpeed = profile;
      if (reader) reader.readingSpeed = profile;
      paceChanged();
    });
    const speedRow = el('div', 'speed-row');
    speedRow.append(speed, reset);
    const paceChanged = () => {
      drawSpeed();
      if (reader?.layer.isOpen) reader.refreshReadingTimes();
      else if (app.querySelector('.library')) void showLibrary();
    };
    const drawSpeed = () => {
      const { text, canReset } = describeReadingSpeed(readingSpeed, learning);
      speed.textContent = text;
      reset.hidden = !canReset;
    };
    learn.onchange = async () => {
      learning = learn.checked;
      reader?.setLearning(learning);
      await saveSettings({ learnReadingSpeed: learning });
      paceChanged();
    };
    drawSpeed();
    body.append(learnLabel, speedRow, el('h3', null, 'ChatGPT'));
    const who = el('p', 'fact', account.signedIn ? `Reading on your ChatGPT plan${account.email ? ` as ${account.email}` : ''}.` : 'ChatGPT isn’t connected.');
    const usage = el('a', 'action', 'Manage usage in ChatGPT');
    usage.href = 'https://chatgpt.com/settings/usage';
    usage.target = '_blank';
    usage.rel = 'noopener';
    body.append(
      who,
      usage,
      button('action', account.signedIn ? 'Connect again' : 'Connect ChatGPT', () => {
        close();
        connectAfterClose = { again: account.signedIn, fromLibrary: true };
        if (inReader) reader.close();
        else render();
      }),
    );
    if (account.signedIn) {
      body.append(
        button('action danger', 'Disconnect ChatGPT', async () => {
          for (const job of mapJobs.values()) job.controller.abort();
          await chatgpt.signOut();
          close();
          if (inReader) reader.close();
          else render();
        }),
      );
    }
  });
  if (inReader) {
    reader.setModal(true);
    dialog.addEventListener('close', () => {
      reader.setModal(false);
      if (reader.layer.isOpen) reader.layer.focus();
    }, { once: true });
  }
}

/* Books */

// Map runs belong to a book. Closing the drawer or turning the page leaves
// a run alive, while deleting the book or pressing Stop cancels the request.
const mapJobs = new Map();
const mapChanges = new EventTarget();

async function askBook(kind, payload, onText, signal) {
  const { chatgptModel } = await local.get('chatgptModel');
  signal.throwIfAborted();
  let reply;
  await chatgpt.read({ postMessage(message) {
    if (message.type === 'done' || message.type === 'error') reply = message;
    if (message.type === 'delta') onText?.(message.text);
  } }, signal, { request: kind, system: SYSTEMS[kind], user: INPUTS[kind](payload), schema: SCHEMAS[kind], model: chatgptModel });
  signal.throwIfAborted();
  if (reply?.type !== 'done') throw new Error(reply?.message || 'ChatGPT stopped before finishing. Try again.');
  return reply;
}

function updateContext(book) {
  if (reader.book !== book || !reader.article) return;
  const context = buildBookContext({ manifest: book.manifest, bookMap: book.map, chapterIndex: book.index });
  context.bookMode = book.mode;
  if (book.mode === 'fiction') context.bookThesis = '';
  reader.article.bookContext = context;
  const trigger = reader.root.querySelector('.chapter-map');
  if (trigger) trigger.textContent = book.map ? 'Book Map' : 'Book Map +';
  const next = reader.root.querySelector('.chapter-next');
  if (next) {
    next.querySelectorAll('.chapter-summary, .chapter-role').forEach(node => node.remove());
    const digest = book.mode === 'fiction' ? null : book.map?.chapters?.[book.manifest.chapters[book.index + 1]?.id];
    const action = next.querySelector('.chapter-action');
    if (digest?.role) action.before(el('span', 'chapter-role', digest.role));
    if (digest?.summary) action.before(el('span', 'chapter-summary', digest.summary));
  }
}

async function mapBook(book) {
  const { id, manifest, mode } = book;
  if (mapJobs.has(id)) return;
  const controller = new AbortController();
  const { signal } = controller;
  const job = { controller, status: 'Preparing chapters…' };
  mapJobs.set(id, job);
  const notify = () => mapChanges.dispatchEvent(new CustomEvent('change', { detail: { id, job } }));
  notify();
  try {
    // Read one chapter at a time. Leave embedded images out of memory
    // while ChatGPT works through the text.
    const chapters = [];
    for (const ch of manifest.chapters) {
      signal.throwIfAborted();
      const key = 'bookChapter:' + id + ':' + ch.id;
      const chapter = (await local.get(key))[key];
      if (!chapter) throw new Error('Missing chapter text for ' + ch.title + '.');
      const blocks = chapter.blocks.map(html => html.replace(/<img\b[^>]*>/gi, ''));
      if (ch.words === 0 && chapter.blocks.some(html => /<img\b/i.test(html))) {
        chapters.push({ chapterId: ch.id, text: '[Illustration only. No prose to summarize.]' });
      } else chapters.push({ chapterId: ch.id, blocks });
    }
    const map = await runBookMap({
      manifest: { ...manifest, meta: { ...manifest.meta, bookMode: mode } },
      chapters, ask: askBook, signal,
      onProgress({ stage, completedChapters, totalChapters }) {
        job.status = stage === 'digest' ? `Mapping ${Math.min(completedChapters + 1, totalChapters)} of ${totalChapters}…`
          : stage === 'synthesis' ? 'Synthesizing…' : 'Saving map…';
        notify();
      },
    });
    map.manifestFingerprint = await manifestFingerprint(manifest);
    const key = 'bookManifest:' + id;
    const current = (await local.get(key))[key];
    signal.throwIfAborted();
    if (!current || current.chapters.length !== manifest.chapters.length ||
        current.chapters.some((ch, i) => ch.id !== manifest.chapters[i].id || ch.fingerprint !== manifest.chapters[i].fingerprint)) {
      throw new Error('This book changed while mapping. Open it again to start a new map.');
    }
    await local.set({ ['bookMap:' + id]: map });
    if (reader.book?.id === id) {
      reader.book.map = map;
      updateContext(reader.book);
    }
    await sync.sync();
    job.status = await bookStatus(id, map);
  } catch (error) {
    job.status = signal.aborted ? 'Mapping stopped.' : error.message;
  } finally {
    mapJobs.delete(id);
    notify();
    if (reader.book?.id === id && reader.layer.isOpen && !reader.layer.modalOpen) reader.toast(job.status);
  }
}

function chapterLinks(container, ids, book, jump) {
  const links = el('div', 'chapter-links');
  for (const id of ids ?? []) {
    const ch = book.manifest.chapters.find(c => c.id === id);
    if (!ch) continue;
    const link = button('ghost', 'Ch. ' + (ch.index + 1), () => jump(ch));
    link.title = ch.title;
    link.setAttribute('aria-label', link.textContent + ' · ' + ch.title);
    links.append(link);
  }
  if (links.childElementCount) container.append(links);
}

function bookSpine(container, book, jump) {
  const synthesis = book.map?.synthesis;
  if (!synthesis) return;
  const section = (title, text, ids) => {
    if (!text) return;
    container.append(el('h3', null, title), el('p', 'map-prose', text));
    chapterLinks(container, ids, book, jump);
  };
  section('Thesis', synthesis.thesis);
  section('Arc', synthesis.arc);
  for (const [key, label] of [['fastPath', 'Fast'], ['deepPath', 'Deep']]) {
    const path = synthesis.readingPaths?.[key];
    if (path) section(label + ' path · ' + scaleMinutes(path.minutes, currentWpm(book.id)) + ' min', path.note, path.chapters);
  }
  for (const [title, items] of [['Core concepts', synthesis.coreConcepts], ['Parts', synthesis.parts]]) {
    if (!items?.length) continue;
    container.append(el('h3', null, title));
    for (const item of items) {
      container.append(el('strong', null, item.name || item.title), el('p', 'map-prose', item.summary));
      chapterLinks(container, item.chapters, book, jump);
    }
  }
  if (synthesis.tensionsAndLimits?.length) {
    const list = el('ul', 'map-prose');
    for (const item of synthesis.tensionsAndLimits) list.append(el('li', null, item));
    container.append(el('h3', null, 'Tensions & limits'), list);
  }
}

function bookContents(container, book, jump) {
  let part;
  const wpm = currentWpm(book.id);
  for (const chapter of book.manifest.chapters) {
    if (part !== chapter.part && chapter.part) container.append(el('h3', null, chapter.part));
    part = chapter.part;
    const digest = book.mode === 'fiction' && chapter.index >= book.index ? null : book.map?.chapters?.[chapter.id];
    const row = button('map-chapter', '', () => jump(chapter));
    if (book.index === chapter.index) row.setAttribute('aria-current', 'location');
    row.append(el('small', null, chapter.index + 1), el('span', null, chapter.title),
      el('small', null, minutes(chapter.words, wpm) + ' min'));
    if (digest?.summary) row.append(el('span', 'fact', digest.summary));
    if (digest?.recommendedLens) row.append(el('small', 'fact', digest.recommendedLens + ' · ' + digest.recommendedWhy));
    container.append(row);
  }
}

async function bookHighlights(container, book, jump) {
  const highlights = await loadHighlights(book.id);
  container.append(el('h3', null, 'Highlights & Margin Notes'));
  let count = 0;
  for (const ch of book.manifest.chapters) {
    const marks = highlights.filter(mark => !mark.removed && mark.chapter === ch.id)
      .sort((a, b) => a.parts[0]?.n - b.parts[0]?.n);
    if (!marks.length) continue;
    container.append(el('strong', null, ch.title));
    for (const mark of marks) {
      count++;
      const row = button('book-result', '', () => jump(ch, { n: mark.parts[0]?.n }));
      row.dataset.color = mark.color;
      row.append(el('span', 'map-prose', mark.quote || 'View highlight'));
      if (mark.note) row.append(el('span', 'fact', mark.note));
      container.append(row);
    }
  }
  if (!count) container.append(el('p', 'fact', 'Select a passage while reading to highlight it or write a margin note.'));
}

function bookSearch(container, book, jump) {
  const input = el('input', 'link');
  input.type = 'search';
  input.placeholder = 'Search this book';
  input.setAttribute('aria-label', 'Book search');
  const status = el('p', 'fact');
  status.setAttribute('role', 'status');
  const results = el('div', 'book-panel');
  container.append(input, status, results);
  input.focus();
  let timer, revision = 0;
  input.oninput = () => {
    clearTimeout(timer);
    const request = ++revision;
    const query = squash(input.value).toLowerCase();
    results.replaceChildren();
    status.textContent = query ? 'Searching…' : '';
    if (!query) return;
    timer = setTimeout(async () => {
      let count = 0;
      try {
        for (const ch of book.manifest.chapters) {
          const key = 'bookChapter:' + book.id + ':' + ch.id;
          const chapter = (await local.get(key))[key];
          if (!container.isConnected || revision !== request) return;
          if (!chapter) continue;
          const match = (text, block) => {
            const at = text.toLowerCase().indexOf(query);
            if (at < 0) return;
            const row = button('book-result', '', () => jump(ch, { block }));
            const excerpt = el('span', 'map-prose');
            const end = at + query.length;
            excerpt.append((at > 65 ? '…' : '') + text.slice(Math.max(0, at - 65), at),
              el('mark', null, text.slice(at, end)), text.slice(end, end + 100) + (text.length > end + 100 ? '…' : ''));
            row.append(el('small', null, `Ch. ${ch.index + 1} · ${ch.title}`), excerpt);
            results.append(row);
            count++;
          };
          match(ch.title);
          for (const [index, html] of chapter.blocks.entries()) {
            if (count >= 100) break;
            match(squash(cleanBlocks(html).map(p => p.text).join(' ')), index);
          }
          if (count >= 100) break;
        }
        status.textContent = count === 100 ? 'First 100 results. Narrow your search to see fewer.' :
          count ? count + (count === 1 ? ' result' : ' results') : 'No matches in this book.';
      } catch (error) { if (revision === request) status.textContent = error.message; }
    }, 200);
  };
}

async function exportBook(book, download) {
  const { id, manifest, map } = book;
  const prefix = 'bookChapterNotes:' + id + ':';
  const [saved, highlights] = await Promise.all([
    local.get(manifest.chapters.map(ch => prefix + ch.id)), loadHighlights(id),
  ]);
  const chapterNotesById = new Map(manifest.chapters.map(ch => [ch.id, saved[prefix + ch.id]]));
  const note = bookObsidianNote({ manifest, bookMap: map, chapterNotesById, highlights });
  if (download) {
    const link = el('a');
    link.href = URL.createObjectURL(new Blob([note], { type: 'text/markdown;charset=utf-8' }));
    link.download = manifest.meta.title.replace(/[\\/:*?"<>|]/g, '').slice(0, 120) + '.md';
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 60000);
  } else {
    const { obsidianVault: vault, obsidianFolder: folder } = reader.settings;
    openInObsidian(note, manifest.meta.title, { vault, folder });
  }
}

function showMap(book) {
  const { manifest, index, chapter } = book;
  // A modal covers the reader's hit-test point. Capture it before showModal.
  const saved = !reader.moved && reader.scroller.scrollTop === reader.lastTop && book.position?.chapter === chapter.chapterId
    ? book.position.n : null;
  const stop = saved ?? reader.topSentence() ?? 0;
  const sentences = reader.article.sentences;
  const controller = new AbortController();
  reader.setModal(true);
  const dialog = sheet('book-map settings', (body, close) => {
    const title = el('div', 'settings-title');
    title.append(el('h2', null, 'Book Map'), button('done', 'Done', close));
    const tabs = el('nav', 'filters');
    tabs.setAttribute('aria-label', 'Book tools');
    const content = el('div', 'book-panel');
    const status = el('p', 'fact', mapJobs.get(book.id)?.status || '');
    status.setAttribute('role', 'status');
    const head = el('header', 'map-head');
    head.append(title, el('div', 'fact', manifest.meta.title), tabs, status);
    body.append(head, content);
    const jump = async (ch, { n, block } = {}) => {
      close();
      if (index !== ch.index) await openBook(book, ch.index);
      if (reader.book?.id !== book.id || reader.book.index !== ch.index || !reader.layer.isOpen) return;
      const target = n ? reader.article.byId.get('s' + n)?.frags[0] : reader.book.blocks[block];
      if (!target) return reader.scrollTo(0);
      if (!target.getClientRects().length || ['outline', 'supercut'].includes(reader.lens)) {
        reader.setLens('read', { remember: false, anchor: false });
      }
      reader.layer.scrollToElement(target, { flash: true });
    };
    const recap = el('section', 'book-panel recap');
    const catchUp = button('ghost', 'Where Was I?', async () => {
      catchUp.disabled = true;
      recap.replaceChildren(el('p', 'fact', 'Catching up to your place…'));
      try {
        const result = await runBookRecap({
          manifest, bookMap: book.map, chapter: { chapterId: chapter.chapterId, index, sentences },
          currentSentenceN: stop, ask: askBook, signal: controller.signal,
        });
        recap.replaceChildren(el('strong', null, result.headline), el('p', 'map-prose', result.recap), el('p', 'fact', result.lastThread));
        for (const item of result.entities) recap.append(el('p', 'fact', item.name + ' · ' + item.note));
      } catch (error) { recap.replaceChildren(el('p', 'fact', error.message)); }
      finally { catchUp.disabled = false; }
    });
    const overview = async panel => {
      const mode = el('select');
      mode.append(new Option('Non-fiction', 'nonfiction'), new Option('Fiction', 'fiction'));
      mode.value = book.mode;
      mode.disabled = mapJobs.has(book.id);
      mode.onchange = async () => {
        try {
          await local.set({ ['bookMode:' + book.id]: { value: mode.value, at: Date.now() } });
          book.mode = mode.value;
          updateContext(book);
          void sync.sync();
          draw('Overview');
        } catch (error) { status.textContent = error.message; }
      };
      const label = el('label', 'preference', 'Reading mode');
      label.append(mode);
      panel.append(label);
      const ready = await connected() && await hasConsent();
      if (!panel.isConnected) return;
      const job = mapJobs.get(book.id);
      if (ready) {
        const actions = el('div', 'book-actions');
        actions.append(catchUp, job ? button('ghost', 'Stop mapping', () => job.controller.abort())
          : button(book.map ? 'ghost' : 'primary', book.map ? 'Remap book' : 'Create Deep Book Map', () => mapBook(book)));
        panel.append(actions, recap, el('p', 'fact', 'Catch-up uses only earlier summaries and text up to your place. Mapping sends chapters to ChatGPT and counts toward your plan.'));
      } else {
        panel.append(button('ghost', 'Connect ChatGPT', () => {
          close();
          connectAfterClose = { fromLibrary: true };
          reader.close();
        }),
          el('p', 'fact', 'Connect to create a Deep Book Map or use “Where Was I?” for a spoiler-safe catch-up.'));
      }
      if (book.mode === 'fiction' && book.map?.synthesis?.bookMode === 'nonfiction') {
        panel.append(el('p', 'fact', 'This map was made in non-fiction mode and may contain spoilers. Remap in fiction mode to read it here.'));
      } else bookSpine(panel, book, jump);
      if (!book.map) bookContents(panel, book, jump);
    };
    const panels = { Overview: overview, Chapters: panel => bookContents(panel, book, jump),
      Highlights: panel => bookHighlights(panel, book, jump), Search: panel => bookSearch(panel, book, jump) };
    let active;
    function draw(name) {
      active = name;
      for (const tab of tabs.children) tab.setAttribute('aria-pressed', String(tab.textContent === name));
      const panel = el('div', 'book-panel');
      content.replaceChildren(panel);
      body.parentElement.scrollTop = 0;
      Promise.resolve(panels[name](panel)).catch(error => { status.textContent = error.message; });
    }
    for (const name of Object.keys(panels)) tabs.append(button('filter', name, () => draw(name)));
    const exports = el('div', 'book-actions export-book');
    for (const [label, download] of [['Export Book Note to Obsidian', false], ['Download Markdown', true]]) {
      exports.append(button('ghost', label, () => exportBook(book, download).catch(error => { status.textContent = error.message; })));
    }
    body.append(exports);
    mapChanges.addEventListener('change', ({ detail }) => {
      if (detail.id !== book.id) return;
      status.textContent = detail.job.status;
      if (active === 'Overview' && (!mapJobs.has(book.id) || detail.job.status === 'Preparing chapters…')) draw(active);
    }, { signal: controller.signal });
    // sheet attaches the dialog after this builder returns.
    queueMicrotask(() => draw('Overview'));
  });
  dialog.addEventListener('close', () => {
    controller.abort();
    reader.setModal(false);
    if (reader.layer.isOpen) {
      reader.layer.focus();
      if (reader.book === book) reader.savePositionSoon();
    }
  }, { once: true });
}

class AppReader extends Reader {
  constructor() {
    super({ onClose: render, onSettings: showSettings, onPresence: payload => void sync.publishPresence(payload) });
  }

  applyTitle(title) {
    super.applyTitle(title);
    if (!title || this.book || !this.article?.meta?.untitled) return;
    const key = this.article.key;
    void library.get(key).then(saved => {
      if (!saved || saved.title === title) return;
      const updated = {
        ...saved,
        title,
        snapshot: saved.snapshot ? { ...saved.snapshot, meta: { ...saved.snapshot.meta, title } } : saved.snapshot,
      };
      return library.put(updated).then(() => sync.schedule());
    });
  }

  // A sheet over the text stops the reading clock.
  setModal(open) {
    this.layer.modalOpen = open;
    this.syncPause();
  }

  async loadPace() {
    await super.loadPace();
    readingSpeed = this.readingSpeed;
    learning = this.settings.learnReadingSpeed;
  }

  refreshReadingTimes() {
    readingSpeed = this.readingSpeed;
    super.refreshReadingTimes();
    if (this.book && this.article) this.chapterTimes();
  }

  chapterTimes() {
    const { index, manifest, chapter } = this.book;
    const { root } = this.article;
    const wpm = this.readingWpm();
    root.querySelector('.chapter-opener .chapter-time').textContent = `${minutes(chapter.words, wpm)} min read`;
    const next = manifest.chapters[index + 1];
    if (next) root.querySelector('.chapter-next .chapter-time').textContent =
      `Full ${minutes(next.words, wpm)} min · Supercut ~${minutes(next.words * 0.34, wpm)} min`;
  }

  mount(extracted) {
    this.root.querySelector('.bar-left .chapter-map')?.remove();
    this.book = extracted.book;
    this.root.classList.toggle('reading-book', Boolean(this.book));
    if (!this.book) return super.mount(extracted);
    const { id, index, manifest, map, chapter } = this.book;
    const { chapters } = manifest;
    super.mount(extracted, id + '#spine-chapter=' + chapter.chapterId);
    this.book.blocks = extracted.blocks;
    const root = this.article.root;
    const head = root.querySelector('.doc-head');
    head.classList.add('chapter-opener');
    head.replaceChildren();
    if (chapter.part) head.append(el('div', 'chapter-part', chapter.part));
    head.append(el('div', 'chapter-number', `Chapter ${index + 1} of ${chapters.length}`), this.titleEl,
      el('div', 'chapter-time'));
    this.root.querySelector('.bar-left').prepend(button('chapter-map', map ? 'Book Map' : 'Book Map +', () => showMap(this.book)));
    const nav = el('nav', 'chapter-nav');
    const next = chapters[index + 1];
    if (next) {
      const card = button('chapter-next', '', () => openBook(this.book, index + 1, true));
      card.append(el('span', 'chapter-kicker', `Next · Chapter ${index + 2}`), el('span', 'chapter-title', next.title),
        el('span', 'chapter-time'));
      card.append(el('span', 'chapter-action', `Continue to Chapter ${index + 2} →`));
      nav.append(card);
    }
    if (index) nav.append(button('chapter-prev', '← Previous chapter', () => openBook(this.book, index - 1)));
    root.querySelector('.doc-foot').replaceChildren(nav);
    this.chapterTimes();
    updateContext(this.book);
    root.addEventListener('click', event => {
      const link = event.target.closest('a[data-jump]');
      if (!link || this.layer.find(link.dataset.jump)) return;
      const note = chapter.footnotes?.[link.dataset.jump];
      if (!note?.text) return;
      event.preventDefault();
      event.stopPropagation();
      this.setModal(true);
      const dialog = sheet('footnote', (body, close) => body.append(el('h2', null, note.label),
        el('p', 'fact', note.text), button('action', 'Done', close)));
      dialog.addEventListener('close', () => this.setModal(false), { once: true });
    });
  }

  // The book URL is a sync identifier. There is no original web page to
  // open, and a whole-book export is different from copying one chapter.
  fillShare(panel) {
    if (!this.book) return super.fillShare(panel);
    const book = this.book, article = this.article;
    const menu = el('div', 'menu');
    const add = (symbol, label, action) => {
      const item = button('', '', action);
      item.innerHTML = icon(symbol);
      item.append(el('span', null, label));
      menu.append(item);
    };
    for (const [symbol, label, download] of [['gem', 'Export Book Note to Obsidian', false], ['file-text', 'Download Book Note', true]]) {
      add(symbol, label, () => {
        this.layer.closePanels();
        exportBook(book, download).catch(error => this.toast(error.message));
      });
    }
    menu.append(el('hr'));
    const copy = markdown => this.copy(header(article.meta) + '\n\n' + markdown, 'Copied');
    add('file-text', 'Copy chapter as Markdown', () => copy(articleMarkdown(article)));
    if (this.runKeys) add('scissors', 'Copy chapter supercut', () =>
      copy(supercutMarkdown(article, this.runs, this.bridges, this.settings.bridges)));
    if (this.outline.summaries.size) add('list', 'Copy chapter outline', () => copy(outlineMarkdown(article, this.outline.summaries)));
    panel.replaceChildren(menu);
  }

  setLens(lens, options = {}) {
    if (!this.book || options.remember === false) return super.setLens(lens, options);
    super.setLens(lens, { ...options, remember: false });
    this.settings.lens = lens;
    this.savePositionNow(true);
  }

  async restorePosition() {
    const book = this.book;
    if (book) {
      const place = await loadPosition(book.id);
      if (this.book !== book || book.chapter.chapterId !== place?.chapter) return;
    }
    await super.restorePosition();
  }

  async savePositionNow(force = false, finished = false) {
    if (!this.book) return super.savePositionNow();
    if (!this.layer.isOpen || !this.article || (!force && this.layer.modalOpen)) return;
    const { id, index, manifest, chapter } = this.book;
    const { scrollTop, scrollHeight, clientHeight } = this.scroller;
    if (!force && Math.abs(scrollTop - this.lastTop) < 1) return;
    this.moved = true;
    this.lastTop = scrollTop;
    const ratio = finished ? 1 : Math.max(0, Math.min(1, scrollTop / Math.max(1, scrollHeight - clientHeight)));
    const bookRatio = computeBookRatio(manifest.chapters, index, ratio);
    const at = Date.now();
    const position = { n: this.topSentence(), letter: 0, ratio, bookRatio, chapter: chapter.chapterId, chapterIndex: index, at };
    try {
      await library.saveBookPosition(id, position, this.settings.lens);
      sync.schedule();
    } catch {
      this.toast('Couldn’t save your place on this device.');
    }
  }
}

let openingBook = false;
async function openBook(book, requested, finished = false, { skipSave = false } = {}) {
  if (openingBook) return;
  openingBook = true;
  try {
    if (reader?.layer.isOpen && !skipSave) await reader.savePositionNow(true, finished);
    const { id } = book;
    const data = await local.get(['bookManifest:', 'bookProgress:', 'bookMap:', 'bookMode:', 'pos:', 'libraryBase:'].map(key => key + id));
    const manifest = data['bookManifest:' + id];
    if (!manifest) throw new Error('This book is no longer available on this device.');
    const position = data['pos:' + id];
    const index = requested ?? manifest.chapters.find(ch => ch.id === position?.chapter)?.index ?? 0;
    const key = manifest.chapters[index].id;
    const chapterKey = 'bookChapter:' + id + ':' + key;
    const chapter = (await local.get(chapterKey))[chapterKey];
    if (!chapter) throw new Error('This chapter hasn’t downloaded yet.');
    const progress = data['bookProgress:' + id] ?? {};
    const map = data['bookMap:' + id];
    const mode = data['bookMode:' + id]?.value ?? map?.synthesis?.bookMode ?? manifest.meta.bookMode;
    const base = data['libraryBase:' + id];
    const edition = { manifest: base?.manifest ?? null, resetAt: base?.resetAt ?? 0, chapterFp: manifest.chapters[index].fingerprint ?? null };
    await Promise.race([fonts, wait(1200)]);
    reader ??= new AppReader();
    reader.settings = await loadSettings();
    reader.settings.lens = progress[key]?.lens ?? (mode === 'fiction' ? 'read' : reader.settings.lens);
    if (!await connected()) reader.settings.autoRead = false;
    const cached = reader.settings.autoRead ? null : await loadNotes(id + '#spine-chapter=' + key);
    const meta = { ...manifest.meta, title: chapter.title, siteName: manifest.meta.title, isBook: true,
      chapterId: key, chapterFingerprint: manifest.chapters[index].fingerprint, favicon: 'data:,' };
    await reader.openFound({ meta, blocks: chapter.blocks.flatMap(cleanBlock), words: chapter.words,
      book: { id, index, chapter, manifest, map, mode, position, edition } });
    if (cached?.notes && cached.v === 1 && cached.fingerprint === reader.article.fingerprint) {
      reader.applyNotes(cached.notes, { settled: true });
      if (cached.lists) reader.applyLists(cached.lists);
      if (cached.bridges) reader.applyBridges(cached.bridges);
      reader.setAI('ready', { cached: true, model: cached.model, at: cached.createdAt });
    }
    if (!skipSave && position?.chapter !== key) await reader.savePositionNow(true);
    if (SPINE_TEST) globalThis.__spineTest = reader;
  } catch (error) {
    if (reader?.layer.isOpen) reader.toast(error.message);
    else sheet('settings', (body, close) => body.append(el('p', 'fact', error.message), button('action', 'Done', close)));
  } finally {
    openingBook = false;
  }
}

/* Articles */

// The page at url, fetched by Spine's server, which the phone can't do itself.
async function fetchPage(url) {
  const { shareKey = '', shareServer = '' } = await local.get(['shareKey', 'shareServer']);
  const server = (shareServer || SHARE_SERVER).replace(/\/+$/, '');
  let response;
  try {
    response = await fetch(`${server}/api/fetch?url=${encodeURIComponent(url)}`, { headers: { authorization: `Bearer ${shareKey}` } });
  } catch {
    throw new Error('Spine couldn’t reach its server. Check your connection and try again.');
  }
  const data = await response.json().catch(() => ({}));
  if (!response.ok) throw new Error(data.error ?? `Spine couldn’t fetch that page (${response.status}).`);
  return data;
}

// Fetches the page, finds the article in it, and keeps the article as Spine
// found it.
async function addArticle(url, step) {
  step('Fetching the page…');
  const page = await fetchPage(url);
  step('Finding the article…');
  const doc = new DOMParser().parseFromString(page.html, 'text/html');
  const extracted = extractArticle(doc, { url: page.url || url });
  if (!extracted || !extracted.blocks.length) throw new Error('Spine couldn’t find an article on that page.');
  const meta = structuredClone(extracted.meta);
  const id = canonicalUrl(meta.url || page.url || url);
  const before = await library.get(id);
  const article = {
    id,
    url: meta.url || page.url || url,
    title: meta.title,
    site: meta.siteName,
    favicon: meta.favicon,
    words: extracted.words,
    addedAt: before?.addedAt ?? Date.now(),
    snapshot: { meta, blocks: extracted.blocks.map(snapshotOf), words: extracted.words },
  };
  await library.put(article);
  sync.schedule();
  return article;
}

async function openArticle(article) {
  if (!article) return showLibrary();
  const canReadWithAI = await connected();
  if (!canReadWithAI && !(await local.get('syncEnabled')).syncEnabled) {
    showConnect({ again: true });
    return;
  }
  await Promise.race([fonts, wait(1200)]);
  reader ??= new AppReader();
  reader.settings = await loadSettings();
  if (!canReadWithAI) reader.settings.autoRead = false;
  if (SPINE_TEST) globalThis.__spineTest = reader;
  const { meta, blocks, words } = article.snapshot;
  await reader.openFound({ meta: structuredClone(meta), blocks: blocks.flatMap(cleanBlock), words });
}

// The reader asks to connect ChatGPT again when a sign-in stops working.
hooks.signIn = () => {
  connectAfterClose = { again: true };
  if (reader?.layer.isOpen) reader.close();
  else render();
};
hooks.options = () => showSettings();
async function refreshHighlights(url) {
  const article = reader?.article;
  if (!article || (url && highlightURL(article.key) !== url)) return;
  const marks = await loadHighlights(article.key);
  if (article === reader.article) reader.highlighter?.replace(marks);
}
watchHighlights(refreshHighlights);

const sync = browserSync(local, library, async () => {
  if (reader?.layer.isOpen) {
    await reader.loadPace();
    reader.refreshReadingTimes();
  }
  const article = reader?.article;
  if (reader?.layer.isOpen && article) {
    const book = reader.book;
    if (book) {
      const data = await local.get(['bookManifest:', 'bookMap:', 'bookMode:', 'pos:', 'libraryBase:'].map(key => key + book.id));
      const latestManifest = data['bookManifest:' + book.id];
      if (!latestManifest) {
        reader.book = null;
        reader.moved = false;
        reader.close();
        return;
      }
      const nextBase = data['libraryBase:' + book.id];
      const nextReset = nextBase?.resetAt ?? 0;
      const nextManifestBlob = nextBase?.manifest ?? null;
      const nextChapterFp = latestManifest.chapters.find(ch => ch.id === book.chapter.chapterId)?.fingerprint ?? null;
      const editionChanged = nextReset > (book.edition?.resetAt ?? 0)
        || (nextManifestBlob && book.edition?.manifest && nextManifestBlob !== book.edition.manifest)
        || nextChapterFp !== (book.edition?.chapterFp ?? null);
      if (editionChanged) {
        reader.moved = false;
        await openBook({ id: book.id }, undefined, false, { skipSave: true });
        return;
      }
      book.edition = { manifest: nextManifestBlob, resetAt: nextReset, chapterFp: nextChapterFp };
      book.map = data['bookMap:' + book.id];
      book.mode = data['bookMode:' + book.id]?.value ?? book.map?.synthesis?.bookMode ?? book.manifest.meta.bookMode;
      book.position = data['pos:' + book.id];
      updateContext(book);
    }
    await refreshHighlights(highlightURL(article.key));
    if (!reader.moved) void reader.restorePosition();
  } else if (app.querySelector('.library')) void showLibrary();
});
hooks.sync = () => sync.schedule();
const refresh = async () => {
  if (document.hidden) return;
  await sync.sync();
  const time = document.querySelector('dialog.settings .sync-time');
  if (time) showSyncTime(time, (await local.get('syncStatus')).syncStatus);
};
window.addEventListener('online', refresh);
window.addEventListener('pageshow', event => { if (event.persisted) void refresh(); });
document.addEventListener('visibilitychange', refresh);
setInterval(refresh, 60000);
refresh();
void tell;

if ('serviceWorker' in navigator && !SPINE_TEST) {
  navigator.serviceWorker.register('/app/sw.js', { scope: '/app/' }).catch(error => console.warn('Spine couldn’t work offline', error));
}
if (SPINE_TEST) {
  globalThis.__spineApp = { addArticle, openArticle, openBook, importBook, showLibrary, library, local };
  // The iPhone simulator can't reach into the page: #stand=<address> points
  // ChatGPT at a stand-in instead.
  const stand = new URLSearchParams(location.hash.slice(1)).get('stand');
  if (stand) local.set({ chatgptTest: { issuer: stand, api: `${stand}/v1` } });
}

render();
