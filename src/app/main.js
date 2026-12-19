// Spine for iPhone: a web app you add to your home screen. It keeps a library
// of the articles you add by link, opens each one in Spine's reader, and reads
// them on your ChatGPT plan, with a sign-in that Spine on your computer makes
// for it. Pairing syncs the library separately from the ChatGPT sign-in.
import { hooks, tell } from './install.js';
import { Reader, snapshotOf } from '../content/reader.js';
import { icon } from '../content/icons.js';
import { cleanBlock } from '../content/clean.js';
import { extractArticle } from '../content/extract.js';
import { loadFonts } from '../content/fonts.js';
import { giveConsent, loadNotes, loadPosition, loadHighlights, loadSettings, saveSettings } from '../content/settings.js';
import { canonicalUrl, minutes, squash, wordCount } from '../content/text.js';
import * as chatgpt from '../chatgpt.js';
import { decodeHandoff } from '../shared/handoff.js';
import { SHARE_SERVER } from '../shares.js';
import { browserSync } from '../browser-sync.js';
import { syncControls, showSyncTime } from '../shared/sync-controls.js';
import { area, library } from './storage.js';
import { markdownBlocks } from '../../share/lib/intake-markdown.js';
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

const fonts = loadFonts(file => new URL(`/reader/${file}`, location.origin).href);
let reader = null;
let connectAfterClose = null;
let filter = 'All';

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
    ...(installed() ? [] : ['In Safari, select Share, then Add to Home Screen. Open Spine from your home screen and continue there.']),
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
  if (!again && !fromLibrary) view.append(bookPicker());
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
  if (!installed()) {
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
  const [articles, books] = await Promise.all([library.list(), library.books()]);
  const items = filter === 'Books' ? books : filter === 'Articles' ? articles : [...articles, ...books];
  if (!items.length) {
    const empty = el('div', 'empty');
    empty.append(el('p', 'empty-title', filter === 'All' ? 'Nothing to read yet' : `No ${filter.toLowerCase()} yet`),
      el('p', null, filter === 'Articles' ? 'Select Add to save an article by link.' : 'Drop a Markdown book here or choose Import book.'));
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
  const facts = [`${minutes(article.words)} min`];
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
  picker.accept = '.md,.markdown,text/markdown';
  picker.hidden = true;
  picker.onchange = () => {
    if (picker.files[0]) importBook(picker.files[0]);
    picker.value = '';
  };
  const choose = button('book-picker', 'Import book', () => picker.click());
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

async function digest(value) {
  const bytes = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(JSON.stringify(value)));
  return Array.from(new Uint8Array(bytes, 0, 8), b => b.toString(16).padStart(2, '0')).join('');
}

// Use Spine's Markdown parser so headings inside quotations and code fences
// stay in the prose. A single leading H1 names the book, repeated H1s name chapters.
async function markdownBook(file) {
  if (!/\.(md|markdown)$/i.test(file?.name ?? '')) {
    throw new Error('Choose a Markdown book (.md or .markdown).');
  }
  const blocks = markdownBlocks(await file.text());
  const h1 = blocks.filter(block => block.startsWith('<h1>')).length;
  const split = h1 > 1 ? '<h1>' : '<h2>';
  const heading = block => squash(cleanBlocks(block)[0]?.text);
  const title = (h1 === 1 && blocks[0]?.startsWith('<h1>') && heading(blocks.shift())) || file.name.replace(/\.[^.]+$/, '');
  const name = squash(title).normalize('NFKC').toLowerCase();
  const slug = name.replace(/[^a-z0-9]+/g, '-').slice(0, 64).replace(/^-|-$/g, '') || 'book';
  const url = 'https://read-with-spine.vercel.app/books/' + slug + '-' + await digest([name, '', 'markdown']);
  const chapters = [];
  let chapterTitle = title;
  let group = [];
  let words = 0;
  const flush = () => {
    if (!group.length) return;
    const index = chapters.length;
    const id = 'ch-' + String(index + 1).padStart(3, '0');
    chapters.push({ v: 1, bookUrl: url, chapterId: id, index, title: chapterTitle, matter: 'body', words, blocks: group, footnotes: {} });
    group = [];
    words = 0;
  };
  for (const block of blocks) {
    if (block.startsWith(split)) {
      flush();
      chapterTitle = heading(block) || title;
      continue;
    }
    for (const part of cleanBlocks(block)) {
      const count = wordCount(part.text);
      if (words && words + count > 10000) flush();
      group.push(part.html);
      words += count;
    }
  }
  flush();
  if (!chapters.length) throw new Error('This book has no readable chapters.');
  const encoder = new TextEncoder();
  if (chapters.some(ch => encoder.encode(JSON.stringify(ch)).length > 1500000)) {
    throw new Error('A chapter is too large. Split it with a heading or reduce its images.');
  }
  const toc = await Promise.all(chapters.map(async ({ index, chapterId: id, title, matter, words, blocks }) =>
    ({ index, id, title, matter, words, fingerprint: await digest([blocks, {}]) })));
  const meta = { url, title, byline: '', siteName: 'Book', lang: 'en', sourceFormat: 'markdown', bookMode: 'nonfiction',
    words: toc.reduce((sum, ch) => sum + ch.words, 0), chapterCount: toc.length };
  return { manifest: { v: 1, kind: 'book', meta, chapters: toc }, chapters };
}

async function importBook(file) {
  try {
    const book = await markdownBook(file);
    const { manifest, chapters } = book;
    const { url, title, words, chapterCount } = manifest.meta;
    if ((await local.get('book:' + url))['book:' + url]) throw new Error('A book with this title is already in your library.');
    if (sync.captureBook) await sync.captureBook(book);
    else {
      // Also work offline in a build with the article-only sync adapter.
      const info = { id: url, url, kind: 'book', title, words, chapterCount, addedAt: Date.now(), manifestDirty: true };
      const updates = { ['book:' + url]: info, ['bookManifest:' + url]: manifest };
      for (const ch of chapters) updates['bookChapter:' + url + ':' + ch.chapterId] = ch;
      await local.set(updates);
    }
    filter = 'Books';
    await showLibrary();
  } catch (error) {
    sheet('settings', (body, close) => body.append(el('h2', null, 'Import book'), el('p', 'fact', error.message), button('action', 'Done', close)));
  }
}

/* Sheets */

function sheet(className, build) {
  const dialog = el('dialog', `sheet ${className}`);
  const close = () => dialog.close();
  dialog.addEventListener('close', () => dialog.remove());
  // A tap on the dimmed page closes the sheet.
  dialog.addEventListener('click', event => {
    if (event.target === dialog) close();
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
      if (article.kind === 'book' && !sync.captureBook) {
        const keys = (await local.getKeys()).filter(key => key.startsWith('book') &&
          (key.endsWith(':' + article.id) || key.includes(':' + article.id + ':')));
        await local.remove(keys);
      }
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
  const [account, preferences] = await Promise.all([chatgpt.status(), loadSettings()]);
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
    body.append(el('h3', null, 'ChatGPT'));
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
          await chatgpt.signOut();
          close();
          if (inReader) reader.close();
          else render();
        }),
      );
    }
  });
  if (inReader) {
    reader.layer.modalOpen = true;
    dialog.addEventListener('close', () => {
      reader.layer.modalOpen = false;
      if (reader.layer.isOpen) reader.layer.focus();
    }, { once: true });
  }
}

/* Books */

function showMap(book) {
  const { manifest, map, index } = book;
  reader.layer.modalOpen = true;
  const dialog = sheet('book-map', (body, close) => {
    body.append(el('h2', null, 'Book Map'), el('p', 'fact', manifest.meta.title));
    const synthesis = map?.synthesis;
    for (const text of [synthesis?.thesis, synthesis?.arc, synthesis?.readingPaths?.fastPath?.note]) {
      if (text) body.append(el('p', 'fact', text));
    }
    for (const chapter of manifest.chapters) {
      const digest = map?.chapters?.[chapter.id];
      const row = button('map-chapter', '', () => {
        close();
        if (index !== chapter.index) openBook(book, chapter.index);
        else reader.scrollTo(0);
      });
      if (index === chapter.index) row.setAttribute('aria-current', 'location');
      row.append(el('small', null, chapter.index + 1), el('span', null, chapter.title),
        el('small', null, minutes(chapter.words) + ' min'));
      if (digest?.summary) row.append(el('span', 'fact', digest.summary));
      body.append(row);
    }
    body.append(button('action', 'Done', close));
  });
  dialog.addEventListener('close', () => {
    reader.layer.modalOpen = false;
    reader.layer.focus();
  }, { once: true });
}

class AppReader extends Reader {
  mount(extracted) {
    this.root.querySelector('.bar-left .chapter-map')?.remove();
    this.book = extracted.book;
    this.root.classList.toggle('reading-book', Boolean(this.book));
    if (!this.book) return super.mount(extracted);
    const { id, index, manifest, map, chapter } = this.book;
    const { chapters } = manifest;
    super.mount(extracted, id + '#spine-chapter=' + chapter.chapterId);
    const root = this.article.root;
    const head = root.querySelector('.doc-head');
    head.classList.add('chapter-opener');
    head.replaceChildren();
    if (chapter.part) head.append(el('div', 'chapter-part', chapter.part));
    head.append(el('div', 'chapter-number', `Chapter ${index + 1} of ${chapters.length}`), this.titleEl,
      el('div', 'chapter-time', `${minutes(chapter.words)} min read`));
    this.root.querySelector('.bar-left').prepend(button('chapter-map', 'Book Map', () => showMap(this.book)));
    const nav = el('nav', 'chapter-nav');
    const next = chapters[index + 1];
    if (next) {
      const digest = map?.chapters?.[next.id];
      const card = button('chapter-next', '', () => openBook(this.book, index + 1, true));
      card.append(el('span', 'chapter-kicker', `Next · Chapter ${index + 2}`), el('span', 'chapter-title', next.title),
        el('span', 'chapter-time', `Full ${minutes(next.words)} min · Supercut ~${minutes(next.words * 0.34)} min`));
      if (digest?.role) card.append(el('span', 'chapter-role', digest.role));
      if (digest?.summary) card.append(el('span', 'chapter-summary', digest.summary));
      card.append(el('span', 'chapter-action', `Continue to Chapter ${index + 2} →`));
      nav.append(card);
    }
    if (index) nav.append(button('chapter-prev', '← Previous chapter', () => openBook(this.book, index - 1)));
    root.querySelector('.doc-foot').replaceChildren(nav);
    root.addEventListener('click', event => {
      const link = event.target.closest('a[data-jump]');
      if (!link || this.layer.find(link.dataset.jump)) return;
      const note = chapter.footnotes?.[link.dataset.jump];
      if (!note?.text) return;
      event.preventDefault();
      event.stopPropagation();
      this.layer.modalOpen = true;
      const dialog = sheet('footnote', (body, close) => body.append(el('h2', null, note.label),
        el('p', 'fact', note.text), button('action', 'Done', close)));
      dialog.addEventListener('close', () => { this.layer.modalOpen = false; }, { once: true });
    });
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
    if (!this.layer.isOpen || !this.article) return;
    const { id, index, manifest, chapter } = this.book;
    const { scrollTop, scrollHeight, clientHeight } = this.scroller;
    if (!force && Math.abs(scrollTop - this.lastTop) < 1) return;
    this.moved = true;
    this.lastTop = scrollTop;
    const ratio = finished ? 1 : Math.max(0, Math.min(1, scrollTop / Math.max(1, scrollHeight - clientHeight)));
    const read = manifest.chapters.slice(0, index).reduce((sum, ch) => sum + ch.words, 0) + chapter.words * ratio;
    const bookRatio = read / Math.max(1, manifest.meta.words);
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
async function openBook(book, requested, finished = false) {
  if (openingBook) return;
  openingBook = true;
  try {
    if (reader?.layer.isOpen) await reader.savePositionNow(true, finished);
    const { id } = book;
    const data = await local.get(['bookManifest:', 'bookProgress:', 'bookMap:', 'bookMode:', 'pos:'].map(key => key + id));
    const manifest = data['bookManifest:' + id];
    const position = data['pos:' + id];
    const index = requested ?? manifest.chapters.find(ch => ch.id === position?.chapter)?.index ?? 0;
    const key = manifest.chapters[index].id;
    const chapterKey = 'bookChapter:' + id + ':' + key;
    const chapter = (await local.get(chapterKey))[chapterKey];
    if (!chapter) throw new Error('This chapter hasn’t downloaded yet.');
    const progress = data['bookProgress:' + id] ?? {};
    const map = data['bookMap:' + id];
    const mode = data['bookMode:' + id]?.value ?? map?.synthesis?.bookMode ?? manifest.meta.bookMode;
    await Promise.race([fonts, wait(1200)]);
    reader ??= new AppReader({ onClose: render, onSettings: showSettings });
    reader.settings = await loadSettings();
    reader.settings.lens = progress[key]?.lens ?? (mode === 'fiction' ? 'read' : reader.settings.lens);
    if (!await connected()) reader.settings.autoRead = false;
    const cached = reader.settings.autoRead ? null : await loadNotes(id + '#spine-chapter=' + key);
    const meta = { ...manifest.meta, title: chapter.title, siteName: manifest.meta.title, isBook: true, chapterId: key, favicon: 'data:,' };
    await reader.openFound({ meta, blocks: chapter.blocks.flatMap(cleanBlock), words: chapter.words,
      book: { id, index, chapter, manifest, map } });
    if (cached?.notes && cached.v === 1 && cached.fingerprint === reader.article.fingerprint) {
      reader.applyNotes(cached.notes, { settled: true });
      if (cached.lists) reader.applyLists(cached.lists);
      if (cached.bridges) reader.applyBridges(cached.bridges);
      reader.setAI('ready', { cached: true, model: cached.model, at: cached.createdAt });
    }
    if (position?.chapter !== key) await reader.savePositionNow(true);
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
  reader ??= new AppReader({ onClose: render, onSettings: showSettings });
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
const sync = browserSync(local, library, async () => {
  const article = reader?.article;
  if (reader?.layer.isOpen && article) {
    const book = reader.book;
    if (book) {
      const key = 'bookMap:' + book.id;
      book.map = (await local.get(key))[key];
    }
    const marks = await loadHighlights(article.key);
    if (article === reader.article) reader.highlighter?.replace(marks);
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
