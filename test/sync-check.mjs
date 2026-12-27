// node build.mjs --test && node share/build.mjs --test && node ios/web/build.mjs
// node test/sync-check.mjs. All network requests use the in-memory test server.
import assert from 'node:assert/strict';
import { pathToFileURL } from 'node:url';
import { devices, webkit } from 'playwright';
import { launch, setStorage, toggle } from './browser.mjs';
import { startShareServer } from './share-server.mjs';
import { encodeHandoff } from '../src/shared/handoff.js';
import { connect } from '../src/shared/sync-transport.js';

const server = await startShareServer();
const { context, worker, id } = await launch();
const browser = await webkit.launch();
const url = 'https://harbour.example/lamp';
const html = '<title>The keeper’s lamp</title><main><article><h1>The keeper’s lamp</h1>' +
  Array.from({ length: 45 }, (_, i) => `<p>On day ${i + 1} the keeper walked down the path to the lighthouse. Nobody on the island could remember a storm as fierce as the one that had ripped the door from its hinges.</p>`).join('') + '</article></main>';
const until = async fn => {
  for (let i = 0; i < 70; i++) {
    if (await fn()) return;
    await new Promise(resolve => setTimeout(resolve, 150));
  }
  throw new Error('Timed out waiting for ' + fn);
};
try {
  await setStorage(worker, 'local', { shareKey: server.key, shareServer: server.origin });
  await setStorage(worker, 'sync', { lens: 'read', autoRead: false });
  const settings = await context.newPage();
  settings.setDefaultTimeout(6500);
  settings.on('pageerror', e => console.error(e.message));
  await settings.goto('chrome-extension://' + id + '/options.html');
  await settings.getByText('Start a new library', { exact: true }).click();
  await settings.getByText('Copy pairing code', { exact: true }).waitFor();
  const code = await worker.evaluate(async () => (await chrome.storage.local.get('librarySync')).librarySync.code);
  assert.equal(await worker.evaluate(async () => (await chrome.alarms.get('library')).periodInMinutes), 15);
  const remote = await connect(server.origin, code);
  const page = await context.newPage();
  page.setDefaultTimeout(5000);
  await page.route('**/*', route => route.request().isNavigationRequest()
    ? route.fulfill({ body: html, contentType: 'text/html; charset=utf-8' }) : route.abort());
  await page.goto(url + '?utm_source=test');
  await toggle(worker, page);
  await page.locator('.s').first().waitFor();
  await page.locator('.open-settings').waitFor();
  assert.equal(await page.locator('.open-settings').innerText(), 'Settings');
  await page.waitForFunction(() => document.getElementById('spine-reader-host').shadowRoot.querySelector('.spine').getAnimations().every(a => a.playState !== 'running'));
  await page.screenshot({ path: 'test/out/settings-reader.png', scale: 'css', clip: { x: 0, y: 0, width: 1440, height: 220 } });
  await page.locator('.open-settings').click();
  await until(() => worker.evaluate(async () => (await chrome.runtime.getContexts({ contextTypes: ['SIDE_PANEL'] })).some(c => c.documentUrl.endsWith('options.html?pane'))));
  await page.bringToFront();
  await page.locator('.s').first().evaluate(el => getSelection().setBaseAndExtent(el.firstChild, 3, el.firstChild, 8));
  await page.keyboard.press('h');
  await page.locator('mark[data-highlight]').waitFor();
  await page.locator('.scroller').evaluate(el => el.scrollTop = el.scrollHeight * 0.5);
  await until(async () => {
    const item = (await remote.read()).value.items[url];
    return item?.position?.ratio > 0.4 && Object.keys(item.marks).length === 1;
  });
  assert.equal(server.shares.size, 0);
  const pane = await context.newPage();
  await pane.setViewportSize({ width: 340, height: 805 });
  await pane.goto('chrome-extension://' + id + '/' + (await worker.evaluate(() => chrome.runtime.getManifest().side_panel.default_path)));
  await pane.getByText('Copy pairing code', { exact: true }).waitFor();
  assert.ok(await pane.locator('#all-settings').isVisible());
  assert.ok(await pane.locator('#claude').isHidden());
  assert.ok(await pane.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  await pane.screenshot({ path: 'test/out/settings-pane.png', scale: 'css' });
  await pane.locator('#lens [data-value="skim"]').click();
  await until(async () => (await settings.locator('#lens [data-value="skim"]').getAttribute('aria-checked')) === 'true');
  await settings.locator('#lens [data-value="read"]').click();
  await until(async () => (await pane.locator('#lens [data-value="read"]').getAttribute('aria-checked')) === 'true');
  await pane.close();
  await settings.evaluate(() => window.scrollTo(0,0));
  await settings.screenshot({ path: 'test/out/settings-full.png', scale: 'css' });
  await settings.locator('#library').screenshot({ path: 'test/out/sync-desktop.png', scale: 'css' });
  console.log('✓ Opening an article in the extension automatically saves its text, highlights and progress');

  const phone = await browser.newPage({ ...devices['iPhone 14'] });
  phone.setDefaultTimeout(6000);
  phone.on('pageerror', e => console.error(e.message));
  await phone.route('**/*', r => r.request().url().startsWith(server.origin) ? r.continue() : r.abort());
  await phone.goto(server.origin + '/app/');
  await phone.evaluate(() => chrome.storage.sync.set({ autoRead: false, lens: 'read' }));
  await phone.fill('.paste-box', encodeHandoff({ server: server.origin, key: server.key, chatgpt: {
    hostId: 'test', clientId: 'test', accessToken: 'test', refreshToken: 'test', expiresAt: Date.now() + 100000,
  } }));
  await phone.locator('[aria-label="Settings"]').tap();
  await phone.locator('.sync-controls input').waitFor();
  await phone.screenshot({ path: 'test/out/settings-unpaired.png', scale: 'css' });
  await phone.locator('.sync-controls input').fill(code);
  await phone.getByText('Pair this device', { exact: true }).tap();
  await phone.locator('.sync-controls').getByText('Sync now').waitFor();
  await phone.screenshot({ path: 'test/out/sync-phone.png', scale: 'css' });
  await phone.getByText('Done', { exact: true }).tap();
  assert.match(await phone.locator('.row-open').innerText(), /% read/);
  await phone.locator('.row-open').tap();
  await phone.waitForFunction(() => __spineTest?.scroller.scrollTop > 1000);
  assert.equal(await phone.locator('mark[data-highlight]').textContent(), 'day 1');
  await phone.locator('.scroller').evaluate(el => el.scrollTop = 0);
  await phone.locator('.open-settings').tap();
  await phone.locator('dialog.settings .sync-time').waitFor();
  await phone.waitForFunction(() => getComputedStyle(document.getElementById('spine-reader-host').shadowRoot.querySelector('.spine')).opacity === '1');
  await phone.screenshot({ path: 'test/out/settings-in-reader.png', scale: 'css' });
  await phone.locator('dialog.settings .done').tap();
  await phone.locator('dialog.settings').waitFor({ state: 'detached' });
  assert.ok(await phone.locator('.scroller').isVisible());
  await phone.locator('mark[data-highlight]').tap();
  await phone.locator('.highlight-bar [data-color="pink"]').tap();
  await until(async () => Object.values((await remote.read()).value.items[url].marks)[0].color === 'pink');
  // Neither device presses Sync now. The open library page checks each minute.
  await page.locator('mark[data-color="pink"]').waitFor({ timeout: 85000 });
  await until(() => worker.evaluate(async url => (await chrome.storage.local.get('pos:' + url))['pos:' + url]?.ratio < 0.03, url));
  await settings.locator('#synced-articles button').first().click();
  await settings.locator('mark[data-color="pink"]').waitFor();
  await settings.keyboard.press('Escape');
  console.log('✓ Web app resumes at the saved sentence, then returns a recolour to the extension');

  const fresh = await browser.newPage({ ...devices['iPhone 14'] });
  fresh.setDefaultTimeout(6500);
  await fresh.route('**/*', r => r.request().url().startsWith(server.origin) ? r.continue() : r.abort());
  await fresh.goto(server.origin + '/app/');
  await fresh.getByText('Pair a library without ChatGPT').waitFor();
  await fresh.screenshot({ path: 'test/out/sync-welcome.png', scale: 'css' });
  await fresh.getByText('Pair a library without ChatGPT').tap();
  await fresh.locator('.sync-controls input').fill(code);
  await fresh.getByText('Pair this device', { exact: true }).tap();
  await fresh.locator('.row-open').tap();
  await fresh.locator('mark[data-color="pink"]').waitFor();
  await fresh.close();
  console.log('✓ A new phone pairs and reads the saved copy without a ChatGPT sign-in');

  // Use the native bundle from its file URL, with only the Swift file store stood in for.
  const native = await browser.newPage({ ...devices['iPhone 14'] });
  await native.route('https://read-with-spine.vercel.app/api/sync*', async route => {
    const req = route.request();
    const path = new URL(req.url());
    await route.fulfill({ response: await route.fetch({ url: server.origin + path.pathname + path.search }) });
  });
  await native.addInitScript(() => {
    window.webkit = { messageHandlers: { library: { postMessage: async change => {
      if (change.type === 'scan') return window.rows ?? [];
      if (change.type === 'apply') window.applied = change;
      if (change.type === 'readReadingSpeed') return window.speed ?? null;
      if (change.type === 'applyReadingSpeed') window.speed = change.profile;
      return true;
    } } } };
  });
  native.on('pageerror', e => console.error(e.message));
  await native.goto(pathToFileURL('ios/Spine/Web/sync.html').href);
  const result = await native.evaluate(async code => {
    await window.syncLibrary(code);
    const { snapshot, item, highlights, url } = window.applied;
    window.rows = [{ url, base: item, added: item.added, highlights: [], marksAt: Date.now(), preview: false,
      position: { at: Date.now() + 10, n: 12, ratio: 0.31 } }];
    await window.syncLibrary(code);
    return [snapshot.meta.title, highlights[0].color];
  }, code);
  assert.deepEqual(result, ['The keeper’s lamp', 'pink']);
  const final = (await remote.read()).value.items[url];
  assert.equal(final.position.n, 12);
  assert.ok(Object.values(final.marks)[0].removed);
  console.log('✓ iPhone sync bundle downloads the article and sends position and highlight deletion back');

  // Each device reads a little, and all three end up with one pace.
  const sample = id => ({ id, at: Date.now() - 1000, words: 200, seconds: 30, lens: 'read', weight: 1 });
  const ids = profile => (profile?.samples ?? []).map(s => s.id).sort();
  const everyone = ['app-sample', 'desk-sample', 'phone-sample'];
  const paces = {
    server: async () => (await remote.read()).value.readingSpeed,
    extension: () => worker.evaluate(async () => (await chrome.storage.local.get('readingSpeed')).readingSpeed),
    'web app': () => phone.evaluate(async () => (await window.__spineApp.local.get('readingSpeed')).readingSpeed),
    iPhone: () => native.evaluate(() => window.speed),
  };
  // As an edit on each does: the sync that follows brings the others' news too.
  const syncAll = async () => {
    await native.evaluate(code => window.syncLibrary(code), code);
    for (const browser of [settings, phone]) await browser.evaluate(() => { chrome.runtime.sendMessage({ type: 'spine:sync-edit' }); });
  };
  await settings.evaluate(sample => chrome.runtime.sendMessage({ type: 'spine:save-reading-sample', sample }), sample('desk-sample'));
  await until(async () => ids(await paces.server()).includes('desk-sample'));
  await phone.evaluate(sample => window.__spineTest.onReadingSample(sample), sample('phone-sample'));
  await until(async () => ids(await paces.server()).includes('phone-sample'));
  await native.evaluate(sample => { window.speed = { v: 1, resetAt: 0, samples: [sample] }; }, sample('app-sample'));
  await syncAll();
  for (const [name, pace] of Object.entries(paces)) {
    await until(async () => ids(await pace()).length === everyone.length);
    assert.deepEqual(ids(await pace()), everyone, name);
  }
  assert.ok(![...server.files.values()].some(file => file.data.includes('sample')), 'The server can read a pace');
  // Starting over on one starts over on all, though the others still had samples.
  await settings.evaluate(() => chrome.runtime.sendMessage({ type: 'spine:reset-reading-speed' }));
  await until(async () => (await paces.server()).resetAt > 0);
  await syncAll();
  for (const [name, pace] of Object.entries(paces)) {
    await until(async () => (await pace()).resetAt > 0);
    assert.deepEqual(ids(await pace()), [], name);
  }
  console.log('✓ The extension, the web app and the iPhone share one encrypted reading speed, and one reset');

  const second = 'https://harbour.example/sea';
  await phone.route('**/api/fetch?*', route => route.fulfill({
    json: { url: second, html: html.replaceAll('The keeper’s lamp', 'Day at sea') },
  }));
  await phone.evaluate(url => window.__spineApp.addArticle(url, () => {}), second);
  await until(async () => (await remote.read()).value.items[second]?.body);
  await settings.locator('#synced-articles').getByText('Day at sea').waitFor({ timeout: 85000 });
  settings.once('dialog', dialog => dialog.accept());
  await settings.locator('#synced-articles > div').filter({ hasText: 'Day at sea' }).getByText('Remove').click();
  await until(async () => (await remote.read()).value.items[second]?.removed);
  // Pick up an entirely new browser article while the phone reader is already open.
  const third = 'https://harbour.example/tide';
  await page.goto(third);
  await toggle(worker, page);
  await page.locator('.s').first().waitFor();
  await page.locator('.s').first().evaluate(el => getSelection().setBaseAndExtent(el.firstChild, 3, el.firstChild, 8));
  await page.keyboard.press('h');
  await page.locator('.scroller').evaluate(el => el.scrollTop = el.scrollHeight * 0.45);
  await phone.waitForFunction(async ([second, third]) => {
    const { library, local } = window.__spineApp;
    const marks = 'highlights:' + third, place = 'pos:' + third;
    const data = await local.get([marks, place]);
    return !(await library.get(second)) && !!(await library.get(third)) && data[marks]?.length === 1 && data[place]?.ratio > 0.4;
  }, [second, third], { timeout: 85000, polling: 500 });
  console.log('✓ A new browser article, highlight and position arrive on an open phone without a manual refresh');
  assert.equal(server.shares.size, 0);
  console.log('✓ An article added on the phone reaches the extension and its removal travels back');

  // The pairing code is enough to share: no key here from now on.
  await setStorage(worker, 'local', { shareKey: '' });
  await page.goto('https://harbour.example/gull');
  await toggle(worker, page);
  await page.locator('.s').first().waitFor();
  const shareMenu = async () => {
    await page.mouse.move(700, 12);
    await page.waitForTimeout(300);
    await page.locator('button[data-panel="share"]').click();
    return page.locator('.panel[data-for="share"]');
  };
  let menu = await shareMenu();
  await menu.locator('.share-from input').fill('Ada');
  await menu.locator('button', { hasText: 'Share a link' }).click();
  await until(() => server.shares.size === 1);
  const [[linkID, stored]] = server.shares;
  assert.ok(JSON.parse(stored).owner, 'the link belongs to this library');
  const link = `${server.origin}/${linkID}`;
  const visitor = await browser.newPage({ ...devices['iPhone 14'] });
  await visitor.goto(link);
  assert.equal(await visitor.locator('.sender').innerText(), 'Ada shared this with you');
  assert.match(await visitor.locator('.doc-title').innerText(), /keeper’s lamp/);
  await until(async () => /^Link copied|^The link is ready/.test(await page.locator('.toast').innerText()));
  menu = await shareMenu();
  assert.equal(await menu.locator('.share-from input').inputValue(), 'Ada');
  await menu.locator('button', { hasText: 'Stop sharing' }).click();
  await until(() => server.shares.size === 0);
  assert.equal((await fetch(link)).status, 404);
  console.log('✓ A paired browser shares a link with its pairing code, says who it’s from and takes it back');
} finally {
  await Promise.all([browser.close(), context.close(), server.close()]);
}
