// Spine's settings page. The key, model and API address live in local storage,
// which only this extension can read; reading preferences sync with the browser.
import { DEFAULTS, describeReadingSpeed, giveConsent, hasConsent, loadReadingSpeed, loadSettings, resetReadingSpeed, withdrawConsent } from '../content/settings.js';
import { DEFAULT_MODEL, MODELS } from '../shared/prompts.js';
import { money } from '../shared/pricing.js';
import { sanitizeProfile } from '../shared/reading-speed.js';
import { CHATGPT_LOGO } from '../shared/brands.js';
import { WINDOWS_COMMAND } from '../shared/commands.js';
import { encodeHandoff } from '../shared/handoff.js';
import { syncControls, showSyncTime } from '../shared/sync-controls.js';
import { computeBookRatio } from '../../share/lib/book-schema.js';
import { Reader } from '../content/reader.js';
import { cleanBlock } from '../content/clean.js';
import { loadFonts } from '../content/fonts.js';
import { SHARE_SERVER } from '../shares.js';

const $ = id => document.getElementById(id);
const inPane = new URLSearchParams(location.search).has('pane');
if (inPane) {
  document.body.classList.add('pane');
  $('all-settings').hidden = false;
  $('all-settings').onclick = () => chrome.runtime.openOptionsPage();
}

// Spine for iPhone: a ChatGPT sign-in made here for the phone, copied as one
// line to paste there. The phone's tokens stay in this page until copied.
let phoneSession = null;
const phoneStatus = (text, tone = '') => {
  $('phone-status').className = `result ${tone}`.trim();
  $('phone-status').textContent = text;
};
const phoneKey = async () => (await chrome.storage.local.get('shareKey')).shareKey?.trim() ?? '';
$('phone-sign-in').insertAdjacentHTML('afterbegin', CHATGPT_LOGO);
$('phone-sign-in').addEventListener('click', async () => {
  if (!(await phoneKey())) {
    phoneStatus('Add your share key under Advanced first. Spine for iPhone uses it to fetch articles.', 'fail');
    return;
  }
  phoneSession = null;
  $('phone-copy').hidden = true;
  phoneStatus('Finish signing in in the window that opened.');
  const reply = await chrome.runtime.sendMessage({ type: 'spine:phone-sign-in' });
  if (!reply?.started) phoneStatus(reply?.message ?? 'Spine couldn’t open the ChatGPT sign-in.', 'fail');
});
chrome.runtime.onMessage.addListener(message => {
  if (inPane || message?.type !== 'spine:phone-connected') return;
  if (!message.ok) {
    phoneStatus(message.message, 'fail');
    return;
  }
  phoneSession = message.session;
  phoneStatus(`Signed in for your iPhone${phoneSession.email ? ` as ${phoneSession.email}` : ''}. Now copy it.`, 'ok');
  $('phone-copy').hidden = false;
});
$('phone-copy').addEventListener('click', async () => {
  if (!phoneSession) return;
  const { shareServer = '' } = await chrome.storage.local.get('shareServer');
  const text = encodeHandoff({ server: shareServer.trim() || SHARE_SERVER, key: await phoneKey(), chatgpt: phoneSession });
  try {
    await navigator.clipboard.writeText(text);
    phoneStatus('Copied. On your iPhone, open Spine and select Paste from your Mac.', 'ok');
  } catch {
    phoneStatus('Spine couldn’t copy it. Select Copy for your iPhone again.', 'fail');
  }
});

const local = inPane ? {} : await chrome.storage.local.get(['apiKey', 'model', 'baseURL', 'engine', 'shareKey', 'shareServer']);
const synced = { ...DEFAULTS, ...(await chrome.storage.sync.get(Object.keys(DEFAULTS))) };

// The key, with a short pause before saving while you type.
const key = $('apiKey');
key.value = local.apiKey ?? '';
let keyTimer;
key.addEventListener('input', () => {
  clearTimeout(keyTimer);
  keyTimer = setTimeout(() => chrome.storage.local.set({ apiKey: key.value.trim() }), 300);
  $('test-result').textContent = '';
});
$('reveal').addEventListener('click', () => {
  const hidden = key.type === 'password';
  key.type = hidden ? 'text' : 'password';
  $('reveal').textContent = hidden ? 'Hide' : 'Show';
});

const models = $('models');
for (const model of MODELS) {
  const label = document.createElement('label');
  label.className = 'model';
  const input = document.createElement('input');
  input.type = 'radio';
  input.name = 'model';
  input.value = model.id;
  input.checked = (local.model ?? DEFAULT_MODEL) === model.id;
  input.addEventListener('change', () => chrome.storage.local.set({ model: model.id }));
  const text = document.createElement('span');
  const name = document.createElement('b');
  name.textContent = model.name;
  const note = document.createElement('small');
  note.textContent = model.note;
  note.dataset.api = model.note;
  note.dataset.plan = model.planNote;
  text.append(name, note);
  label.append(input, text);
  models.append(label);
}

const base = $('baseURL');
base.value = local.baseURL ?? '';
base.addEventListener('change', () => chrome.storage.local.set({ baseURL: base.value.trim() }));

// Share links: a key for the share server, and the server, when it isn't Spine's.
const shareKey = $('shareKey');
const shareServer = $('shareServer');
shareKey.value = local.shareKey ?? '';
shareServer.value = local.shareServer ?? '';
shareServer.placeholder = SHARE_SERVER;
// Spine for iPhone needs the share server, so it shows only with a share key.
$('iphone').hidden = !shareKey.value.trim();
shareKey.addEventListener('input', () => {
  chrome.storage.local.set({ shareKey: shareKey.value.trim() });
  $('share-result').textContent = '';
  $('iphone').hidden = !shareKey.value.trim();
});
shareServer.addEventListener('change', () => chrome.storage.local.set({ shareServer: shareServer.value.trim() }));
$('share-test').addEventListener('click', async () => {
  const result = $('share-result');
  result.className = 'result';
  result.textContent = 'Asking the share server…';
  const reply = await chrome.runtime.sendMessage({ type: 'spine:share-test', key: shareKey.value, server: shareServer.value });
  result.className = `result ${reply?.ok ? 'ok' : 'fail'}`;
  result.textContent = reply?.ok ? 'Works. The share menu can make links now.' : reply?.message ?? 'That didn’t work.';
});

// Who reads: ChatGPT, signed in here, or Claude Code or Codex on this computer,
// on the reader's own plan; or an Anthropic API key. Unless the reader picks,
// Spine uses Claude Code, ChatGPT, then Codex, whichever is ready.
const setup = $('local-setup');
// kind is null while no one can read yet and the reader hasn't chosen.
function showEngine(kind) {
  for (const input of document.querySelectorAll('input[name="engine"]')) input.checked = input.value === kind;
  $('api-settings').hidden = kind !== 'api';
  // On a plan, models differ in how much of its limits they use, not in price.
  for (const note of document.querySelectorAll('.model small')) note.textContent = note.dataset[kind === 'api' ? 'api' : 'plan'];
  $('models-field').hidden = !kind || kind === 'codex' || kind === 'chatgpt';
  $('codex-model').hidden = kind !== 'codex';
  $('auto-hint').textContent =
    kind === 'api' ? 'Turn this off to choose which articles to spend API credits on.' : 'Turn this off to choose which articles are read.';
}
const platform = navigator.userAgentData?.platform ?? navigator.platform ?? '';
$('terminal-hint').hidden = !/^mac/i.test(platform);
$('windows-hint').hidden = !/^win/i.test(platform);
// Windows connects through PowerShell.
if (/^win/i.test(platform)) {
  $('local-command').textContent = WINDOWS_COMMAND;
  for (const shell of document.querySelectorAll('#local-setup .shell')) shell.textContent = 'PowerShell';
  for (const enter of document.querySelectorAll('#local-setup .enter')) enter.textContent = 'Enter';
}

// Where Claude Code or Codex stands, in a line.
function describe(element, tool, name) {
  if (!tool) {
    element.className = 'engine-status';
    element.textContent = name === 'Claude Code' ? 'Claude Code isn’t on this computer yet. The command below installs it.' : 'Codex isn’t installed on this computer.';
  } else if (tool.signedIn) {
    element.className = 'engine-status ok';
    element.textContent =
      tool.plan === 'API'
        ? `Connected: ${tool.version}, signed in with an API key, so reading uses your API credits.`
        : `Connected: ${tool.version}, signed in to your ${tool.plan} plan.`;
  } else {
    element.className = 'engine-status warn';
    element.textContent =
      name === 'Claude Code'
        ? 'Claude Code is here but not signed in. Run the command below to sign in.'
        : 'Codex is here but not signed in. Run codex login in Terminal, then check again.';
  }
}
const UNREACHABLE = {
  timeout: 'Didn’t answer. Check again in a moment.',
  forbidden: 'Connected for another copy of Spine. Run the command below to connect this one.',
};
async function checkLocal(fresh = false) {
  for (const id of ['claude-status', 'codex-status']) {
    $(id).className = 'engine-status';
    $(id).textContent = 'Checking…';
  }
  const state = await chrome.runtime.sendMessage({ type: 'spine:engine', fresh });
  const here = state.local ?? {};
  if (here.available && !here.outdated) {
    describe($('claude-status'), here.claude, 'Claude Code');
    describe($('codex-status'), here.codex, 'Codex');
    setup.hidden = Boolean(here.claude?.signedIn || (here.codex?.signedIn && state.kind === 'codex'));
  } else {
    const text = here.outdated ? 'Spine’s connection needs updating. Run the command below.' : UNREACHABLE[here.reason] ?? 'Not connected yet.';
    for (const id of ['claude-status', 'codex-status']) $(id).textContent = text;
    setup.hidden = false;
  }
  showChatGPT(state.chatgpt ?? {});
  showEngine(state.choice === 'auto' && !state.ready ? null : state.kind);
  return state;
}

// ChatGPT: the account, its models, and where to manage its usage.
$('chatgpt-sign-in').insertAdjacentHTML('afterbegin', CHATGPT_LOGO);
async function showChatGPT(account) {
  const status = $('chatgpt-status');
  status.className = `engine-status${account.signedIn ? ' ok' : ''}`;
  status.textContent = account.signedIn
    ? `Signed in${account.email ? ` as ${account.email}` : ''}. Using your ChatGPT plan.`
    : 'Not signed in yet.';
  $('chatgpt-sign-in').hidden = account.signedIn;
  $('chatgpt-account').hidden = !account.signedIn;
  if (!account.signedIn) return;
  const models = await chrome.runtime.sendMessage({ type: 'spine:chatgpt-models' });
  const select = $('chatgpt-model');
  select.replaceChildren(...(models ?? []).map(model => new Option(model.name, model.slug)));
  if (models?.some(model => model.slug === account.model)) select.value = account.model;
}
$('chatgpt-model').addEventListener('change', event => chrome.storage.local.set({ chatgptModel: event.target.value }));
$('chatgpt-sign-in').addEventListener('click', async () => {
  const status = $('chatgpt-status');
  status.className = 'engine-status';
  status.textContent = 'Finish signing in in the window that opened.';
  const reply = await chrome.runtime.sendMessage({ type: 'spine:sign-in' });
  if (!reply?.started) status.textContent = reply?.message ?? 'Spine couldn’t open the ChatGPT sign-in.';
});
chrome.runtime.onMessage.addListener(message => {
  if (message?.type !== 'spine:connected' || message.engine !== 'chatgpt') return;
  if (message.ok) checkLocal();
  else {
    $('chatgpt-status').className = 'engine-status warn';
    $('chatgpt-status').textContent = message.message;
  }
});
$('chatgpt-sign-out').addEventListener('click', async () => {
  await chrome.runtime.sendMessage({ type: 'spine:sign-out' });
  const { engine } = await chrome.storage.local.get('engine');
  if (engine === 'chatgpt') await chrome.storage.local.set({ engine: 'auto' });
  checkLocal();
});
for (const input of document.querySelectorAll('input[name="engine"]')) {
  input.addEventListener('change', () => {
    chrome.storage.local.set({ engine: input.value });
    showEngine(input.value);
  });
}
$('check-again').addEventListener('click', () => checkLocal(true));
$('copy-command').addEventListener('click', async () => {
  await navigator.clipboard.writeText($('local-command').textContent);
  $('copy-command').textContent = 'Copied';
  setTimeout(() => ($('copy-command').textContent = 'Copy'), 1500);
});
showEngine(['api', 'codex', 'chatgpt', 'claude-code'].includes(local.engine) ? local.engine : null);
if (!inPane) checkLocal();

$('test').addEventListener('click', async () => {
  const result = $('test-result');
  result.className = 'result';
  result.textContent = 'Asking Claude…';
  const model = document.querySelector('input[name="model"]:checked')?.value ?? DEFAULT_MODEL;
  const reply = await chrome.runtime.sendMessage({
    type: 'spine:test-key',
    apiKey: key.value,
    baseURL: base.value,
    model,
  });
  result.className = `result ${reply?.ok ? 'ok' : 'fail'}`;
  result.textContent = reply?.ok ? `Works. ${reply.model} is ready to read.` : reply?.message ?? 'That didn’t work.';
});

// Reading preferences.
const lens = $('lens');
const markLens = value => {
  for (const button of lens.children) button.setAttribute('aria-checked', String(button.dataset.value === value));
};
markLens(synced.lens);
lens.addEventListener('click', event => {
  const value = event.target.closest('button')?.dataset.value;
  if (!value) return;
  markLens(value);
  chrome.storage.sync.set({ lens: value });
});

// Ask first above this many dollars, or never.
const askAbove = $('askAbove');
askAbove.value = synced.askAbove === null ? 'never' : String(synced.askAbove);
if (!askAbove.value) askAbove.value = '1';
askAbove.addEventListener('change', () =>
  chrome.storage.sync.set({ askAbove: askAbove.value === 'never' ? null : Number(askAbove.value) }),
);

const consent = $('consent');
consent.checked = await hasConsent();
consent.addEventListener('change', () => (consent.checked ? giveConsent() : withdrawConsent()));

const autoRead = $('autoRead');
autoRead.checked = synced.autoRead;
autoRead.addEventListener('change', () => chrome.storage.sync.set({ autoRead: autoRead.checked }));

const minWords = $('minWords');
minWords.value = synced.minWords;
minWords.addEventListener('change', () => {
  const value = Math.max(0, Math.round(Number(minWords.value) || 0));
  minWords.value = value;
  chrome.storage.sync.set({ minWords: value });
});

// The pace reading times use, and a way to start it over.
const learn = $('learnReadingSpeed');
let readingSpeed = await loadReadingSpeed();
function drawReadingSpeed() {
  const { text, canReset } = describeReadingSpeed(readingSpeed, learn.checked);
  $('reading-speed-status').textContent = text;
  $('reset-reading-speed').hidden = !canReset;
}
learn.checked = synced.learnReadingSpeed;
drawReadingSpeed();
learn.addEventListener('change', () => {
  chrome.storage.sync.set({ learnReadingSpeed: learn.checked });
  drawReadingSpeed();
});
$('reset-reading-speed').addEventListener('click', async () => {
  const profile = await resetReadingSpeed();
  if (!profile) return void ($('reading-speed-status').textContent = 'Spine couldn’t reset it. Try again.');
  readingSpeed = profile;
  drawReadingSpeed();
});

for (const name of ['obsidianVault', 'obsidianFolder']) {
  const input = $(name);
  input.value = synced[name];
  input.addEventListener('change', () => chrome.storage.sync.set({ [name]: input.value.trim() }));
}

// Saved notes.
async function noteKeys() {
  const store = chrome.storage.local;
  const keys = store.getKeys ? await store.getKeys() : Object.keys(await store.get(null));
  return keys.filter(name => name.startsWith('notes:'));
}
async function count() {
  const notes = Object.entries(await chrome.storage.local.get(await noteKeys()));
  const bytes = new Blob([JSON.stringify(Object.fromEntries(notes))]).size;
  // What reading them cost, on API credits; reads on a Claude plan cost nothing extra.
  const spent = notes.reduce((sum, [, saved]) => sum + (saved.billing === 'api' ? saved.cost ?? 0 : 0), 0);
  $('saved-count').textContent = notes.length
    ? `${notes.length} ${notes.length === 1 ? 'article' : 'articles'} read, ${(bytes / 1024).toFixed(0)} KB.${spent ? ` About ${money(spent)} of API credits so far.` : ''}`
    : 'No articles read yet.';
}
if (!inPane) count();
$('clear').addEventListener('click', async () => {
  await chrome.storage.local.remove(await noteKeys());
  count();
});

$('shortcuts').addEventListener('click', event => {
  event.preventDefault();
  chrome.tabs.create({ url: 'chrome://extensions/shortcuts' });
});

if (location.hash === '#claude') key.focus();

// Keep the saved copy usable offline. Books share one highlight list, while
// each chapter has its own sentence notes, lens and reading progress.
class ShelfReader extends Reader {
  async openBook(url, requested) {
    if (this.opening) return;
    this.opening = true;
    try {
      if (this.layer.isOpen) await this.savePositionNow();
      const local = chrome.storage.local;
      const data = await local.get(['bookManifest:', 'bookProgress:', 'pos:', 'bookMode:'].map(prefix => prefix + url));
      const manifest = data['bookManifest:' + url];
      const position = data['pos:' + url];
      const ch = manifest?.chapters.find(c => c.id === (requested ?? position?.chapter)) ?? manifest?.chapters[0];
      if (!ch) throw new Error('This book hasn’t downloaded yet.');
      const key = 'bookChapter:' + url + ':' + ch.id;
      const notesKey = 'bookChapterNotes:' + url + ':' + ch.id;
      const saved = await local.get([key, notesKey]);
      const chapter = saved[key];
      if (!chapter) throw new Error('This chapter hasn’t downloaded yet.');
      const mode = data['bookMode:' + url]?.value ?? manifest.meta.bookMode;
      this.settings = await loadSettings();
      this.settings.lens = data['bookProgress:' + url]?.[ch.id]?.lens ?? (mode === 'fiction' ? 'read' : this.settings.lens);
      // Opening an offline copy should never trigger a paid reread.
      this.settings.autoRead = false;
      const meta = { ...manifest.meta, url, title: ch.title, siteName: manifest.meta.title, favicon: 'data:,', isBook: true, chapterId: ch.id };
      await this.openFound({ meta, words: ch.words, blocks: chapter.blocks.flatMap(cleanBlock),
        book: { url, manifest, ch, chapter } });
      const cached = saved[notesKey];
      if (cached?.v === 1 && cached.notes && cached.fingerprint === this.article.fingerprint) {
        this.applyNotes(cached.notes, { settled: true });
        if (cached.lists) this.applyLists(cached.lists);
        if (cached.bridges) this.applyBridges(cached.bridges);
        this.setAI('ready', { cached: true, model: cached.model, at: cached.createdAt });
      }
      if (position?.chapter !== ch.id) await this.savePositionNow(true);
    } catch (error) {
      if (this.layer.isOpen) this.toast(error.message);
      else alert(error.message);
    } finally { this.opening = false; }
  }

  mount(extracted) {
    this.root.querySelector('.bar-left .chapter-map')?.remove();
    this.book = extracted.book;
    this.root.classList.toggle('reading-book', Boolean(this.book));
    if (!this.book) return super.mount(extracted);
    const { url, manifest, ch, chapter } = this.book;
    super.mount(extracted, url);
    const choose = document.createElement('select');
    choose.setAttribute('aria-label', 'Choose chapter');
    choose.className = 'chapter-map';
    choose.style.cssText = 'max-width:min(28vw,16em);background:var(--surface);border:none';
    for (const c of manifest.chapters) choose.append(new Option((c.index + 1) + '. ' + c.title, c.id));
    choose.value = ch.id;
    choose.onchange = () => this.openBook(url, choose.value);
    this.root.querySelector('.bar-left').prepend(choose);
    const nav = document.createElement('nav');
    nav.className = 'chapter-nav';
    for (const [step, label] of [[1, 'Next'], [-1, 'Previous']]) {
      const target = manifest.chapters[ch.index + step];
      if (!target) continue;
      const link = document.createElement('button');
      link.textContent = label + ' · ' + target.title;
      link.onclick = () => this.openBook(url, target.id);
      nav.append(link);
    }
    this.article.root.querySelector('.doc-foot').replaceChildren(nav);
    this.article.root.addEventListener('click', event => {
      const link = event.target.closest('a[data-jump]');
      if (!link || this.layer.find(link.dataset.jump)) return;
      const note = chapter.footnotes?.[link.dataset.jump];
      if (!note?.text) return;
      event.preventDefault();
      event.stopPropagation();
      alert(note.label + ' · ' + note.text);
    });
  }

  async restorePosition() {
    const book = this.book;
    if (book) {
      const key = 'pos:' + book.url;
      const place = (await chrome.storage.local.get(key))[key];
      if (this.book !== book || place?.chapter !== book.ch.id) return;
    }
    await super.restorePosition();
  }

  setLens(lens, options = {}) {
    if (!this.book || options.remember === false) return super.setLens(lens, options);
    super.setLens(lens, { ...options, remember: false });
    this.settings.lens = lens;
    void this.savePositionNow(true);
  }

  async savePositionNow(force = false) {
    if (!this.book) return super.savePositionNow();
    if (!this.layer.isOpen || !this.article) return;
    const { url, manifest, ch } = this.book;
    const { scrollTop, scrollHeight, clientHeight } = this.scroller;
    if (!force && Math.abs(scrollTop - this.lastTop) < 1) return;
    this.moved = true;
    this.lastTop = scrollTop;
    const ratio = Math.max(0, Math.min(1, scrollTop / Math.max(1, scrollHeight - clientHeight)));
    const bookRatio = computeBookRatio(manifest.chapters, ch.index, ratio);
    const at = Date.now(), lens = this.settings.lens;
    const position = { chapter: ch.id, chapterIndex: ch.index, n: this.topSentence(), letter: 0, ratio, bookRatio, at };
    const progress = 'bookProgress:' + url;
    try {
      const data = await chrome.storage.local.get([progress, 'book:' + url]);
      if (!data['book:' + url]) return;
      await chrome.storage.local.set({
        ['pos:' + url]: position,
        [progress]: { ...data[progress], [ch.id]: { ratio, finished: ratio > 0.985, at, lens } },
      });
      await chrome.runtime.sendMessage({ type: 'spine:sync-edit' });
    } catch { this.toast('Couldn’t save your place on this device.'); }
  }
}

let savedReader;
async function libraryAction(action, code, url) {
  const result = await chrome.runtime.sendMessage({ type: 'spine:library', action, code, url });
  if (result.error) throw new Error(result.error);
}

let libraryRevision = 0;
async function drawLibrary() {
  if (inPane) return;
  const revision = ++libraryRevision;
  const local = chrome.storage.local;
  const keys = local.getKeys ? await local.getKeys() : Object.keys(await local.get(null));
  const shelf = Object.values(await local.get(keys.filter(k => k.startsWith('shelf:') || k.startsWith('book:'))));
  const positions = await local.get(shelf.filter(a => a.kind === 'book').map(a => 'pos:' + a.url));
  if (revision !== libraryRevision) return;
  const list = $('synced-articles');
  list.replaceChildren();
  for (const article of shelf.sort((a, b) => b.addedAt - a.addedAt)) {
    const book = article.kind === 'book';
    const row = document.createElement('div');
    const open = document.createElement('button');
    const remove = document.createElement('button');
    open.textContent = article.title || article.url;
    if (book) {
      const place = positions['pos:' + article.url];
      const percent = Math.round(Math.max(0, Math.min(1, place?.bookRatio ?? 0)) * 100);
      const badge = document.createElement('small');
      badge.style.cssText = 'display:block;color:var(--ink-2);font-weight:400;margin-top:3px';
      badge.textContent = `Book · ${article.chapterCount} ${article.chapterCount === 1 ? 'chapter' : 'chapters'} · ${percent}% read`;
      open.append(badge);
    }
    open.onclick = async () => {
      await loadFonts(file => chrome.runtime.getURL(file));
      savedReader ??= new ShelfReader({
        onClose: () => void drawLibrary(),
        onSettings() {
          savedReader.close();
          window.scrollTo(0, 0);
        },
      });
      if (book) return savedReader.openBook(article.url);
      const key = 'piece:' + article.url;
      const saved = (await local.get(key))[key];
      if (!saved) return;
      savedReader.settings = await loadSettings();
      await savedReader.openFound({ meta: saved.meta, blocks: saved.blocks.flatMap(cleanBlock), words: saved.words });
    };
    remove.textContent = 'Remove';
    remove.onclick = async () => {
      if (!confirm(`Remove this ${book ? 'book' : 'article'} and its highlights from your library on all paired devices?`)) return;
      remove.disabled = true;
      try { await libraryAction('remove', null, article.url); }
      catch (error) { remove.disabled = false; alert(error.message); }
    };
    row.append(open, remove);
    list.append(row);
  }
}
const drawSync = () => syncControls($('sync-controls'), libraryAction, { create: true });
chrome.storage.onChanged.addListener((changes, area) => {
  if (area === 'sync') {
    if (changes.lens) markLens(changes.lens.newValue ?? DEFAULTS.lens);
    if (changes.autoRead) autoRead.checked = changes.autoRead.newValue ?? DEFAULTS.autoRead;
    if (changes.minWords) minWords.value = changes.minWords.newValue ?? DEFAULTS.minWords;
    if (changes.learnReadingSpeed) {
      learn.checked = changes.learnReadingSpeed.newValue ?? DEFAULTS.learnReadingSpeed;
      drawReadingSpeed();
    }
  }
  if (area !== 'local') return;
  if (changes.readingSpeed) {
    readingSpeed = sanitizeProfile(changes.readingSpeed.newValue);
    drawReadingSpeed();
  }
  if (changes.librarySync) void drawSync();
  else if (changes.syncStatus) {
    const status = $('sync-controls').querySelector('.sync-time');
    if (status) showSyncTime(status, changes.syncStatus.newValue);
  }
  if (Object.keys(changes).some(key => /^(shelf|book|bookManifest|pos):/.test(key))) void drawLibrary();
});
await Promise.all([drawSync(), drawLibrary()]);
// Show other devices' changes on opening the library and each minute while it
// is in view, as the web app does. The background alarm is much slower.
const refresh = async () => {
  if (document.hidden || !(await chrome.storage.local.get('syncEnabled')).syncEnabled) return;
  await libraryAction('sync').catch(() => {});
};
if (!inPane) {
  document.addEventListener('visibilitychange', refresh);
  setInterval(refresh, 60000);
  void refresh();
}
