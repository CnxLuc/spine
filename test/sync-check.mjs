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
  const remote = await connect(server.origin, code);
  const page = await context.newPage();
  page.setDefaultTimeout(5000);
  await page.route('**/*', route => route.request().isNavigationRequest()
    ? route.fulfill({ body: html, contentType: 'text/html; charset=utf-8' }) : route.abort());
  await page.goto(url + '?utm_source=test');
  await toggle(worker, page);
  await page.locator('.s').first().waitFor();
  await page.locator('.s').first().evaluate(el => getSelection().setBaseAndExtent(el.firstChild, 3, el.firstChild, 8));
  await page.keyboard.press('h');
  await page.locator('mark[data-highlight]').waitFor();
  await page.locator('.scroller').evaluate(el => el.scrollTop = el.scrollHeight * 0.5);
  await until(async () => {
    const item = (await remote.read()).value.items[url];
    return item?.position?.ratio > 0.4 && Object.keys(item.marks).length === 1;
  });
  assert.equal(server.shares.size, 0);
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
  await phone.locator('mark[data-highlight]').tap();
  await phone.locator('.highlight-bar [data-color="pink"]').tap();
  await until(async () => Object.values((await remote.read()).value.items[url].marks)[0].color === 'pink');
  await settings.getByText('Sync now', { exact: true }).click();
  await page.locator('mark[data-color="pink"]').waitFor();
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

  const second = 'https://harbour.example/sea';
  await phone.route('**/api/fetch?*', route => route.fulfill({
    json: { url: second, html: html.replaceAll('The keeper’s lamp', 'Day at sea') },
  }));
  await phone.evaluate(url => window.__spineApp.addArticle(url, () => {}), second);
  await until(async () => (await remote.read()).value.items[second]?.body);
  await settings.getByText('Sync now', { exact: true }).click();
  await settings.locator('#synced-articles').getByText('Day at sea').waitFor();
  settings.once('dialog', dialog => dialog.accept());
  await settings.locator('#synced-articles > div').filter({ hasText: 'Day at sea' }).getByText('Remove').click();
  await until(async () => (await remote.read()).value.items[second]?.removed);
  await phone.evaluate(() => window.dispatchEvent(new Event('online')));
  await until(async () => phone.evaluate(async url => !(await window.__spineApp.library.get(url)), second));
  assert.equal(server.shares.size, 0);
  console.log('✓ An article added on the phone reaches the extension and its removal travels back');
} finally {
  await Promise.all([browser.close(), context.close(), server.close()]);
}
