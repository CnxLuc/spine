// Offline contract tests against the actual bundled WKWebView reader.
import assert from 'node:assert/strict';
import { webkit } from 'playwright';
import { readerPage } from './top.mjs';

const book = {
  bookID: 'islands', bookTitle: 'The Islands', bookByline: 'Dana Reed', bookMode: 'fiction',
  chapterId: 'ch-002', chapterIndex: 1, chapterCount: 3, chapterTitle: 'The Sound',
  part: 'Part I · The crossing',
  footnotes: { 'fn-1': { label: '1', text: 'From the lighthouse log, dated 18 March 1904. The oil was delivered by boat.' } },
  prevChapter: { id: 'ch-001', title: 'The harbour', words: 1800 },
  nextChapter: { id: 'ch-003', title: 'The far shore', words: 4000 },
};
const nextChapter = { ...book.nextChapter, role: 'narrative', summary: 'At dusk the boat reaches the island.' };
const first = 'The light came on at dusk.';
const content = {
  meta: { title: 'The Islands', url: 'https://example.org/islands', favicon: 'https://example.org/icon.png', lang: 'en' },
  html: `<p>${first}<sup class="fn"><a href="#fn-1" class="jump" data-jump="fn-1">1</a></sup></p>` +
    Array.from({ length: 80 }, (_, i) =>
      `<p>On day ${i + 1} the boat came in with the tide. Across the sound, the last of the lights came on and the keeper went down to the water.</p>`,
    ).join(''),
};
const browser = await webkit.launch();
try {
  for (const [width, height, canvas] of [[951, 669, 'inner-book'], [466, 678, 'outer'], [669, 951, 'inner-portrait'], [455, 669, 'split-pane']]) {
    const page = await readerPage(browser);
    page.setDefaultTimeout(5000);
    await page.setViewportSize({ width, height });
    const spread = canvas === 'inner-book';
    const layout = { mode: spread ? 'spread' : 'scroll', top: canvas === 'outer' ? 20 : 54, bottom: 76,
      left: 0, right: canvas === 'outer' ? 84 : 0, hingeX: spread ? 475.5 : 0, hingeGap: spread ? 60 : 0, canvas };
    const command = (name, args) => page.evaluate(([name, args]) => window.spine.command(name, args), [name, args]);
    const open = changes => command('open', { articleID: 'islands', content, book, layout, ...changes });
    const last = type => page.evaluate(type => window.__posts.findLast(m => m.type === type), type);
    const doc = page.locator('.scroller > .doc');
    await open();
    assert.equal(await doc.locator('.doc-title').textContent(), book.chapterTitle);
    assert.equal(await doc.locator('.chapter-part').textContent(), book.part);
    assert.equal(await doc.locator('.chapter-number').textContent(), 'Chapter 2 of 3');
    assert.equal(await doc.locator('.favicon, .source, .credit, .up-next').count(), 0);
    assert.equal(await page.evaluate(() => window.spine.reader.lens), 'read');
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
    if (process.env.DUO_SHOTS) await page.screenshot({ path: `${process.env.DUO_SHOTS}/book-${canvas}.png` });
    await doc.locator('sup.fn').click();
    assert.deepEqual(await last('footnote'), { type: 'footnote', anchor: 'fn-1', canJump: false, ...book.footnotes['fn-1'] });
    const bookContext = { bookTitle: book.bookTitle, bookThesis: 'Changes at sea' };
    await command('updateBookContext', { bookContext, nextChapter, bookMode: 'fiction' });
    assert.deepEqual(await page.evaluate(() => window.spine.reader.article.bookContext), bookContext);
    for (const value of [nextChapter.title, 'Full', 'Supercut', 'Continue to Chapter 3']) {
      assert.ok((await doc.locator('.chapter-next').textContent()).includes(value));
    }
    for (const value of [nextChapter.role, nextChapter.summary]) {
      assert.ok(!(await doc.locator('.chapter-next').textContent()).includes(value));
    }
    await command('updateBookContext', { bookMode: 'nonfiction' });
    assert.ok((await doc.locator('.chapter-next').textContent()).includes(nextChapter.summary));
    await command('updateBookContext', { bookMode: 'fiction' });
    assert.ok(!(await doc.locator('.chapter-next').textContent()).includes(nextChapter.summary));
    await doc.locator('.s').first().evaluate(span => {
      const range = document.createRange();
      range.selectNodeContents(span);
      getSelection().removeAllRanges();
      getSelection().addRange(range);
    });
    const bar = page.locator('.highlight-bar');
    await bar.locator('.highlight-note').click();
    await bar.locator('textarea').fill('  The crossing  ');
    await bar.locator('textarea').press('Enter');
    const marks = await last('highlights');
    assert.equal(marks.chapterId, book.chapterId);
    assert.equal(marks.items[0].chapter, book.chapterId);
    assert.equal(marks.items[0].note, 'The crossing');
    assert.equal(marks.items[0].quote, first);
    await doc.locator('mark.annotated').first().click();
    await bar.locator('.highlight-note').click();
    assert.equal(await bar.locator('textarea').inputValue(), 'The crossing');
    await bar.locator('textarea').fill('Discard');
    await bar.locator('textarea').press('Escape');
    assert.equal((await last('highlights')).items[0].note, 'The crossing');
    assert.ok(await bar.isHidden());
    if (spread) {
      await page.keyboard.press('ArrowLeft');
      assert.deepEqual(await last('chapterBoundary'), { type: 'chapterBoundary', direction: 'prev', trigger: 'turn' });
      const hits = await page.evaluate(() => {
        const reader = window.spine.reader;
        const hits = [];
        for (let i = 0; i < reader.spreads; i++) {
          reader.goToSpread(i);
          const inspect = (rects, label) => {
            for (const r of rects) if (r.height && r.width && r.left < 495 && r.right > 455) hits.push([i, label, r.left, r.right]);
          };
          for (const el of reader.article.root.querySelectorAll('*')) {
            inspect(el.getClientRects(), el.className);
            for (const node of el.childNodes) {
              if (node.nodeType !== 3 || !node.data.trim()) continue;
              const range = document.createRange();
              range.selectNodeContents(node);
              inspect(range.getClientRects(), node.data.slice(0, 20));
            }
          }
        }
        return hits;
      });
      assert.deepEqual(hits.slice(0, 5), []);
      await page.keyboard.press('Space');
      assert.deepEqual(await last('chapterBoundary'), { type: 'chapterBoundary', direction: 'next', trigger: 'turn' });
    } else await page.evaluate(() => window.scrollTo(0, document.body.scrollHeight));
    if (process.env.DUO_SHOTS) await page.screenshot({ path: `${process.env.DUO_SHOTS}/end-${canvas}.png` });
    await doc.locator('.chapter-next').click();
    assert.deepEqual(await last('chapterBoundary'), { type: 'chapterBoundary', direction: 'next', trigger: 'card' });
    await open({ book: { ...book, startAtEnd: true }, position: { n: 2, ratio: 0.2 } });
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    assert.ok(await page.evaluate(() => {
      const r = window.spine.reader;
      return r.isSpread() ? r.spreads > 2 && r.spread === r.spreads - 1 && r.scroller.scrollLeft === r.spread * innerWidth
        : Math.abs(scrollY + innerHeight - document.scrollingElement.scrollHeight) < 2;
    }));
    await command('jumpSentence', { n: 72, highlight: true });
    const box = await doc.locator('.jump-flash[data-s="72"]').first().evaluate(el => el.getClientRects()[0].toJSON());
    assert.ok(box.left >= 0 && box.right <= width - layout.right && box.top >= layout.top - 1 && box.bottom <= height - layout.bottom, JSON.stringify(box));
    await command('save');
    assert.equal((await last('position')).chapterId, book.chapterId);
    await command('lens', { lens: 'skim' });
    assert.equal((await last('setting')).chapterId, book.chapterId);
    if (spread) {
      await open({ book: { ...book, startAtEnd: true } });
      const boundaryCount = () => page.evaluate(() => window.__posts.filter(m => m.type === 'chapterBoundary').length);
      const before = await boundaryCount();
      await page.evaluate(() => {
        for (const [name, x] of [['touchstart', 810], ['touchmove', 470], ['touchend', 470]]) {
          const point = { identifier: 1, clientX: x, clientY: 285 };
          const e = new Event(name, { bubbles: true, cancelable: true });
          Object.assign(e, { touches: name === 'touchend' ? [] : [point], changedTouches: [point] });
          window.spine.reader.scroller.dispatchEvent(e);
        }
      });
      assert.equal(await boundaryCount(), before + 1);
      assert.equal((await last('chapterBoundary')).direction, 'next');
      // A closed cover still peeks without asking Swift for a missing chapter.
      for (const end of [false, true]) {
        await open({ book: { ...book, nextChapter: null, prevChapter: null, startAtEnd: end } });
        await command('turnPage', { delta: end ? 1 : -1 });
        assert.equal(await boundaryCount(), before + 1);
      }

      for (const autoRead of [true, false]) {
        await open({ access: { ready: true, consent: true, bookMapConsent: !autoRead }, settings: { autoRead } });
        assert.equal((await last('ai')).state, 'paused');
        assert.equal(await last('ask'), undefined);
      }

      // Let the bridge answer all three kinds of requests without a live account.
      await page.evaluate(() => {
        const handler = window.webkit.messageHandlers.spine;
        const post = handler.postMessage;
        handler.postMessage = event => {
          post(event);
          if (event.type !== 'ask') return;
          const reply = event.kind === 'notes' ? { keySentences: ['s1', 's54', 's120'], collapseFolds: [] } : {};
          const text = JSON.stringify(reply);
          queueMicrotask(() => {
            window.spineNative.deliver(event.id, { type: 'delta', text });
            window.spineNative.deliver(event.id, { type: 'done', model: 'test' });
          });
        };
      });
      await open({ content: { ...content, html: content.html + '<ul><li>One</li><li>Two</li><li>Three</li></ul>' },
        book: { ...book, bookContext }, access: { ready: true, consent: true, bookMapConsent: true }, settings: { autoRead: true, lens: 'supercut' } });
      await page.waitForFunction(() => window.spine.reader.ai.state === 'ready');
      assert.equal((await last('notes')).chapterId, book.chapterId);
      assert.ok(await page.evaluate(() => window.__posts.filter(m => m.type === 'notes').every(m => m.notes.savedAt > 0)));
      assert.deepEqual(await page.evaluate(() => [...new Set(window.__posts.filter(m => m.type === 'ask').map(m => m.kind))].sort()),
        ['bridges', 'lists', 'notes']);
      assert.equal(await page.evaluate(() => window.spine.reader.lens), 'supercut');
      await command('jumpSentence', { n: 72, highlight: true });
      assert.ok(await doc.locator('.jump-flash[data-s="72"]').first().evaluate(el => {
        const r = el.getClientRects()[0];
        return r && r.left > 0 && r.right <= innerWidth;
      }));
    }
    await open({ content: { ...content, html: '<p>One sentence.</p>' } });
    assert.equal((await last('ai')).state, 'short');
    await open({ book: null });
    await command('lens', { lens: 'read' });
    assert.ok(!('chapterId' in await last('setting')));
    assert.deepEqual(await page.evaluate(() => window.__posts.filter(m => m.type === 'log')), []);
    await page.close();
    console.log(`✓ ${canvas} ${width}×${height}`);
  }
} finally {
  await browser.close();
}
