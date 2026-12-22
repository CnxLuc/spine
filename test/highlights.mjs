// After node build.mjs --test and node ios/web/build.mjs, exercise the
// extension in Chromium and the app's bundled reader in WebKit, offline.
import assert from 'node:assert/strict';
import { webkit } from 'playwright';
import { launch, setStorage, toggle } from './browser.mjs';
import { readerPage, insets } from '../ios/web/test/top.mjs';

const url = 'https://harbour.example/lamp';
const html = `<p>The keeper wrote that the lamp burned <em>colza oil</em> until the winter of 1904. She marked the change in the log.</p>
<p>Every night she measured the distance the beam carried on a clear night, to check <a href="https://harbour.example/ledger">the figures</a> in the ledger.</p>` +
  Array.from({ length: 12 }, (_, i) => `<p>On day ${i + 1} the board sent an engineer to the island. The keeper recorded the weather at dawn and dusk, just as she had done every day since the winter of 1904.</p>`).join('');
const mark = 'mark[data-highlight]';
const bar = '.highlight-bar';
const color = value => bar + ' [data-color="' + value + '"]';

async function select(page, first, last) {
  await page.locator('.doc-body').evaluate((body, [first, last]) => {
    const nodes = [...body.querySelectorAll('.s')];
    const start = nodes.find(span => span.textContent.includes(first));
    const end = nodes.find(span => span.textContent.includes(last));
    const range = document.createRange();
    range.setStart(start.firstChild, start.textContent.indexOf(first));
    range.setEnd(end.firstChild, end.textContent.indexOf(last) + last.length);
    const selection = document.getSelection();
    selection.removeAllRanges();
    selection.addRange(range);
  }, [first, last]);
  await page.locator(bar).waitFor();
}

async function exercise(page, reopen) {
  page.setDefaultTimeout(4000);
  const marks = page.locator(mark);
  const expected = ['lamp burned ', 'colza oil', ' until the winter'];
  await select(page, 'lamp', 'winter');
  await page.locator(color('mint')).click();
  assert.deepEqual(await marks.allTextContents(), expected);
  await marks.nth(1).click();
  await page.waitForTimeout(160);
  await page.screenshot({ path: `test/out/highlight-${page.viewportSize().width}.png`, scale: 'css' });
  await page.locator(color('blue')).click();
  assert.equal(await page.locator(mark + '[data-color="blue"]').count(), 3);
  await select(page, 'Every night', 'measured');
  await page.keyboard.press('h');
  assert.equal(await marks.last().textContent(), 'Every night she measured');
  await reopen();
  await marks.first().waitFor();
  assert.deepEqual(await marks.allTextContents(), [...expected, 'Every night she measured']);
  assert.equal(await marks.first().getAttribute('data-color'), 'blue');
  await marks.first().click();
  await page.locator(bar + ' button', { hasText: 'Remove' }).click();
  assert.deepEqual(await marks.allTextContents(), ['Every night she measured']);
  await select(page, 'winter', 'change');
  await page.keyboard.press('Escape');
  assert.ok(await page.locator(bar).isHidden());
  assert.ok(await page.locator('.doc').isVisible());
  await reopen();
  assert.deepEqual(await marks.allTextContents(), ['Every night she measured']);
}

const { context, worker } = await launch({ width: 1080, height: 800 });
try {
  await setStorage(worker, 'sync', { lens: 'read', autoRead: false });
  const page = await context.newPage();
  await page.route('**/*', r => r.request().isNavigationRequest()
    ? r.fulfill({ contentType: 'text/html; charset=utf-8', body: `<title>The keeper’s lamp</title><main><article><h1>The keeper’s lamp</h1>${html}</article></main>` })
    : r.abort());
  const open = async () => {
    await page.goto(url);
    await toggle(worker, page);
    await page.locator(bar).waitFor({ state: 'attached' });
  };
  await open();
  await exercise(page, open);
  // Drag a mouse across the first two words, then overlap the stroke.
  const { x, y, end } = await page.locator('.s').first().evaluate(span => {
    const range = document.createRange();
    range.setStart(span.firstChild, 0);
    range.setEnd(span.firstChild, 'The keeper'.length);
    const box = range.getBoundingClientRect();
    return { x: box.left + 1, y: box.top + box.height / 2, end: box.right - 1 };
  });
  await page.mouse.move(x, y);
  await page.mouse.down();
  await page.mouse.move(end, y, { steps: 8 });
  await page.mouse.up();
  await page.locator(color('yellow')).click();
  assert.equal(await page.locator(mark).first().textContent(), 'The keeper');
  await page.locator(mark).first().evaluate(el => {
    getSelection().setBaseAndExtent(el.firstChild, 4, el.nextSibling, 6);
  });
  await page.locator(color('pink')).click();
  await page.locator(mark + '[data-color="pink"]').first().click();
  await page.locator(bar + ' button', { hasText: 'Remove' }).click();
  assert.equal(await page.locator(mark).first().textContent(), 'The keeper');
  await page.keyboard.press('2');
  assert.equal(await page.locator(mark).count(), 2);
  console.log('✓ Chromium extension, local persistence, selection, shortcuts and lenses');
} finally {
  await context.close();
}

const browser = await webkit.launch();
try {
  const page = await readerPage(browser);
  const open = async (body = html) => page.evaluate(({ html, url, insets }) => {
    const highlights = window.__posts.findLast(m => m.type === 'highlights')?.items ?? [];
    window.spine.command('open', {
      content: { meta: { title: 'The keeper’s lamp', url, siteName: 'Harbour Notes' }, html },
      articleID: 'keeper', highlights: structuredClone(highlights), insets, settings: { lens: 'read', autoRead: false },
    });
  }, { html: body, url, insets });
  await open();
  await exercise(page, open);
  const messages = await page.evaluate(() => window.__posts.filter(m => m.type === 'highlights'));
  assert.equal(messages.length, 4);
  assert.ok(messages.every(message => message.articleID === 'keeper'));
  assert.equal(messages.at(-1).items[0].quote, 'Every night she measured');
  // Reopening an older quote-less highlight fills its quote in memory without
  // posting, keeps it across a quote-less sync update, and saves it on edit.
  const bare = await page.evaluate(() => {
    const { quote, ...rest } = window.__posts.findLast(m => m.type === 'highlights').items[0];
    return rest;
  });
  await page.evaluate(({ html, url, insets, bare }) => {
    window.spine.command('open', {
      content: { meta: { title: 'The keeper’s lamp', url, siteName: 'Harbour Notes' }, html },
      articleID: 'keeper', highlights: [structuredClone(bare)], insets, settings: { lens: 'read', autoRead: false },
    });
    window.spine.command('synced', { articleID: 'keeper', highlights: [structuredClone(bare)] });
  }, { html, url, insets, bare });
  assert.equal(await page.evaluate(() => window.__posts.filter(m => m.type === 'highlights').length), 4);
  await page.locator(mark).first().click();
  await page.locator(color('mint')).click();
  const afterBackfill = await page.evaluate(() => window.__posts.filter(m => m.type === 'highlights'));
  assert.equal(afterBackfill.length, 5);
  assert.equal(afterBackfill.at(-1).items[0].color, 'mint');
  assert.equal(afterBackfill.at(-1).items[0].quote, 'Every night she measured');
  await open(html.replace('Every night', 'Each morning'));
  assert.equal(await page.locator(mark).count(), 0);
  await select(page, 'change', 'the figures');
  await page.locator(color('pink')).click();
  assert.equal(await page.locator('p:has(mark[data-highlight])').count(), 2);
  await page.locator('a mark[data-highlight]').click();
  await page.locator('.highlight-link').click();
  assert.equal(await page.evaluate(() => window.__posts.findLast(m => m.type === 'link').href), 'https://harbour.example/ledger');
  assert.deepEqual(await page.evaluate(() => window.__posts.filter(m => m.type === 'log')), []);
  console.log('✓ WebKit phone reader, save and restore through the bridge, changed text');
} finally {
  await browser.close();
}
