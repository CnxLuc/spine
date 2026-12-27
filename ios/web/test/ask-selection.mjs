// Checks Ask on the bar over selected words: what it tells the app, for fresh
// words and for a highlight, in an article and in a book; that a long
// selection ends with a sentence and says it was shortened; that the bar keeps
// to one row of full-size targets, or two at 320 points where a highlight on a
// link needs them; and that the app can bring the reader back to the sentence,
// in every lens.
//
//   node ios/web/build.mjs && node ios/web/test/ask-selection.mjs [folder for screenshots]
import assert from 'node:assert/strict';
import { join } from 'node:path';
import { webkit } from 'playwright';
import { insets, readerPage } from './top.mjs';

const shots = process.argv[2];
const paragraphs = Array.from({ length: 30 }, (_, i) =>
  `<p>On day ${i + 1} the boat came in with the <em>evening tide</em>. The keeper went <a href="https://example.org/${i}">down to the water</a> and waited there.</p>`).join('');
const content = { meta: { title: 'The keeper', url: 'https://example.org/keeper', lang: 'en' }, html: `<h2>Tides</h2>${paragraphs}` };
const book = {
  bookID: 'keeper', bookTitle: 'The Islands', bookByline: 'Dana Reed', bookMode: 'nonfiction',
  chapterId: 'ch-002', chapterIndex: 1, chapterCount: 3, chapterTitle: 'The Sound',
};
const bar = '.highlight-bar';

const browser = await webkit.launch();
try {
  const page = await readerPage(browser);
  const command = (name, args) => page.evaluate(([name, args]) => window.spine.command(name, args), [name, args]);
  const open = (changes = {}) =>
    command('open', { articleID: 'keeper', content, insets, settings: { lens: 'read', autoRead: false }, ...changes });
  const posts = type => page.evaluate(type => window.__posts.filter(post => post.type === type), type);
  const select = (first, last) => page.evaluate(([first, last]) => {
    const spans = [...document.querySelectorAll('.doc-body .s')];
    const start = spans.find(span => span.textContent.includes(first));
    const end = spans.find(span => span.textContent.includes(last) && start.compareDocumentPosition(span) !== Node.DOCUMENT_POSITION_PRECEDING);
    getSelection().setBaseAndExtent(start.firstChild, start.textContent.indexOf(first), end.firstChild, end.textContent.indexOf(last) + last.length);
  }, [first, last]);
  const rows = async (label, width, count = 1) => {
    // Its entrance scales it: measure it at rest.
    await page.waitForTimeout(200);
    const seen = await page.evaluate(bar => {
      const box = element => { const { left, right, top, bottom, width, height } = element.getBoundingClientRect(); return { left, right, top, bottom, width, height }; };
      const root = document.querySelector(bar);
      return { bar: box(root), buttons: [...root.querySelectorAll(':scope > button:not([hidden])')].map(b => ({ name: b.getAttribute('aria-label') || b.title || b.textContent, color: Boolean(b.dataset.color), ...box(b) })) };
    }, bar);
    assert.ok(seen.bar.left >= 8 && seen.bar.right <= width - 8, `${label}: the bar runs off a ${width}-point screen`);
    const tops = [...new Set(seen.buttons.map(b => Math.round(b.top)))];
    assert.equal(tops.length, count, `${label}: the bar has ${tops.length} rows at ${width}`);
    if (count === 2) {
      assert.ok(seen.buttons.every(b => b.color === (Math.round(b.top) === tops[0])), `${label}: the colours share a row with the actions`);
      const edges = tops.map(top => seen.buttons.filter(b => Math.round(b.top) === top)).map(row => [row[0].left, row.at(-1).right]);
      assert.ok(Math.abs(edges[0][0] - edges[1][0]) < 1 && Math.abs(edges[0][1] - edges[1][1]) < 1, `${label}: the rows aren’t the same width`);
    }
    for (const [i, button] of seen.buttons.entries()) {
      assert.ok(button.height >= 44, `${label}: ${button.name} is ${button.height} tall`);
      assert.ok(button.width >= (button.color ? 30 : 44), `${label}: ${button.name} is ${button.width} wide at ${width}`);
      assert.ok(button.left >= seen.bar.left && button.right <= seen.bar.right && button.bottom <= seen.bar.bottom
        && (!i || button.top > seen.buttons[i - 1].top + 1 || button.left >= seen.buttons[i - 1].right - 0.5), `${label}: ${button.name} overlaps`);
    }
    return seen.buttons;
  };

  for (const width of [320, 375, 402]) {
    await page.setViewportSize({ width, height: 812 });
    await open();
    await select('the boat', 'The keeper');
    await page.locator(bar).waitFor();
    const buttons = await rows('Selected words', width);
    assert.equal(buttons.length, 6, 'Four colours, Ask and Note');
    if (width >= 375) assert.ok(buttons.every(button => button.width >= 44), 'A fresh selection has room for whole targets');
    assert.equal(await page.locator(bar + ' [data-color="yellow"]').textContent(), '', 'The first colour still says Highlight');
    if (shots) await page.screenshot({ path: join(shots, `ask-${width}.png`) });
  }

  // Fresh words, across two sentences.
  await page.locator(bar + ' .highlight-ask').click();
  let [asked] = await posts('askSelection');
  assert.deepEqual(asked, {
    type: 'askSelection', articleID: 'keeper', quote: 'the boat came in with the evening tide. The keeper',
    truncated: false,
    firstSentence: 1, lastSentence: 2, chapterId: null, highlightId: null, note: null,
  });
  assert.ok(await page.locator(bar).isHidden(), 'The bar stayed');
  assert.ok(await page.evaluate(() => getSelection().isCollapsed), 'The words stayed selected');
  assert.equal((await posts('highlights')).length, 0, 'Asking made a highlight');
  assert.ok((await posts('haptic')).length > 0);

  // A highlight on a link, with a note: the fullest the bar gets.
  await select('evening tide', 'down to the water');
  await page.locator(bar + ' .highlight-note').click();
  await page.locator('.margin-note textarea').fill('Again?');
  await page.locator('.margin-note [type="submit"]').click();
  for (const width of [320, 375, 402]) {
    await page.setViewportSize({ width, height: 812 });
    await page.locator('a mark[data-highlight]').first().click();
    const buttons = await rows('A highlight on a link', width, width === 320 ? 2 : 1);
    assert.deepEqual(buttons.slice(4).map(button => button.name), ['Open link', 'Ask about this passage', 'Edit note', 'Remove highlight']);
    if (shots) await page.screenshot({ path: join(shots, `ask-mark-${width}.png`) });
    if (width < 402) await page.evaluate(() => window.spine.reader.highlighter.dismiss());
  }
  await page.locator(bar + ' .highlight-ask').click();
  asked = (await posts('askSelection')).at(-1);
  const mark = (await posts('highlights')).at(-1).items[0];
  assert.deepEqual(asked, {
    type: 'askSelection', articleID: 'keeper', quote: mark.quote, truncated: false, firstSentence: 1, lastSentence: 2,
    chapterId: null, highlightId: mark.id, note: 'Again?',
  });

  // Colours still mark, and Remove still removes.
  await page.locator('mark[data-highlight]').first().click();
  await page.locator(bar + ' button', { hasText: 'Remove' }).click();
  assert.equal(await page.locator('mark[data-highlight]').count(), 0);

  // More than a question can take along ends with a whole sentence.
  const line = i => `Night ${i} was as still as the one before it, and the keeper wrote as much in the log.`;
  const ask = async (html, first, last) => {
    await open({ content: { ...content, html } });
    await select(first, last);
    await page.locator(bar + ' .highlight-ask').click();
    return (await posts('askSelection')).at(-1);
  };
  const many = Array.from({ length: 120 }, (_, i) => line(i + 1));
  const long = `<p>${many.slice(0, 40).join(' ')}</p><p>${many.slice(40).join(' ')}</p>`;
  let cut = await ask(long, 'still as', 'Night 120 was');
  const whole = `${many.slice(0, 40).join(' ')}\n\n${many.slice(40).join(' ')}`.slice('Night 1 was as '.length);
  assert.equal(cut.truncated, true);
  assert.ok(cut.quote.length <= 6000 && cut.quote.length > 6000 - line(100).length - 2, `Kept ${cut.quote.length} characters`);
  assert.ok(whole.startsWith(cut.quote), 'The kept words aren’t the start of those selected');
  assert.ok(cut.quote.endsWith(line(cut.lastSentence)), `It says it ends with sentence ${cut.lastSentence}: …${cut.quote.slice(-90)}`);
  assert.equal(cut.firstSentence, 1);
  // Past a saved highlight's 1,000 characters, but not past a question's 6,000.
  cut = await ask(long, 'Night 1 was', 'Night 41 was as still');
  assert.deepEqual([cut.truncated, cut.lastSentence], [false, 41]);
  assert.equal(cut.quote, `${many.slice(0, 40).join(' ')}\n\nNight 41 was as still`);
  // A highlight keeps 1,000 characters, and is asked about whole.
  await select('Night 1 was', 'Night 20 was as still');
  await page.locator(bar + ' [data-color="mint"]').click();
  assert.ok((await posts('highlights')).at(-1).items[0].quote.length <= 1000, 'A saved highlight grew');
  await page.locator('mark[data-highlight]').first().click();
  await page.locator(bar + ' .highlight-ask').click();
  cut = (await posts('askSelection')).at(-1);
  assert.deepEqual([cut.truncated, cut.lastSentence], [false, 20]);
  assert.equal(cut.quote, `${many.slice(0, 19).join(' ')} Night 20 was as still`);
  // One endless sentence is cut after a word, though a short one comes first.
  const words = Array.from({ length: 1500 }, (_, i) => `wave${i}`);
  cut = await ask(`<p>It began. Then ${words.join(' ')}.</p>`, 'It began', 'wave1499');
  assert.deepEqual([cut.truncated, cut.firstSentence, cut.lastSentence], [true, 1, 2]);
  assert.ok(cut.quote.length <= 6000 && cut.quote.length > 5985, `Kept ${cut.quote.length} characters`);
  assert.ok(words.includes(cut.quote.split(' ').at(-1)), `Cut inside a word: ${cut.quote.slice(-20)}`);
  // Words the article doesn't number: a list as it was regrouped.
  await open({ content: { ...content, html: long } });
  await page.evaluate(() => {
    for (const span of document.querySelectorAll('.doc-body .s')) {
      const copy = span.cloneNode(true);
      copy.append('\u200b');
      span.replaceWith(copy);
    }
  });
  await select('Night 1 was', 'Night 120 was');
  await page.locator(bar + ' .highlight-ask').click();
  cut = (await posts('askSelection')).at(-1);
  assert.deepEqual([cut.truncated, cut.firstSentence, cut.lastSentence], [true, null, null]);
  assert.ok(cut.quote.length <= 6000 && /in the log\.\u200b?$/.test(cut.quote), `Unnumbered words end “${cut.quote.slice(-30)}”`);

  // Back to the sentence, in every lens.
  for (const lens of ['read', 'skim', 'supercut', 'outline']) {
    await open({ settings: { lens, autoRead: false } });
    await command('jumpSentence', { n: 41, highlight: true });
    const place = await page.evaluate(() => {
      const span = document.querySelector('.s.jump-flash');
      return { n: Number(span?.dataset.s), top: span?.getBoundingClientRect().top };
    });
    assert.equal(place.n, 41, `${lens}: the sentence didn’t flash`);
    assert.ok(place.top >= insets.top && place.top < 812 - insets.bottom, `${lens}: sentence 41 is at ${place.top}`);
  }
  await page.waitForTimeout(1700);
  assert.equal(await page.locator('.jump-flash').count(), 0, 'The flash stayed');

  // In a book, the chapter goes with the words.
  await page.evaluate(() => { window.__posts.length = 0; });
  await open({ book });
  await select('the boat', 'evening tide');
  await page.locator(bar + ' .highlight-ask').click();
  [asked] = await posts('askSelection');
  assert.equal(asked.chapterId, 'ch-002');
  assert.equal(asked.quote, 'the boat came in with the evening tide');

  if (shots) {
    for (const theme of ['paper', 'white', 'sepia', 'dusk', 'night']) {
      await open({ settings: { lens: 'read', autoRead: false, theme } });
      await select('the boat', 'The keeper');
      await page.waitForTimeout(500);
      await page.screenshot({ path: join(shots, `ask-${theme}.png`), clip: { x: 0, y: 560, width: 402, height: 252 } });
    }
  }
  console.log('✓ Ask takes the words, their place and their note to the app, on a bar that fits 320, 375 and 402 points');
} finally {
  await browser.close();
}
