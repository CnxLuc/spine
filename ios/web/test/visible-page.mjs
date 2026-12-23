// Checks what the reader tells the chat is on the screen: the first and last
// sentences that show, in all three layouts and every lens, before the reader
// has moved and after. A second measure, made without the reader, looks for
// words under a fine grid of points on the screen, and both have to agree.
//
//   node ios/web/build.mjs && node ios/web/test/visible-page.mjs
import assert from 'node:assert/strict';
import { webkit } from 'playwright';
import { readerPage } from './top.mjs';

const book = {
  bookID: 'islands', bookTitle: 'The Islands', bookByline: 'Dana Reed', bookMode: 'fiction',
  chapterId: 'ch-002', chapterIndex: 1, chapterCount: 3, chapterTitle: 'The Sound',
  prevChapter: { id: 'ch-001', title: 'The harbour', words: 1800 },
  nextChapter: { id: 'ch-003', title: 'The far shore', words: 4000 },
};
const meta = { title: 'The Islands', url: 'https://example.org/islands', lang: 'en' };
const chapter = html => ({ meta, html });
const range = (count, make) => Array.from({ length: count }, (_, i) => make(i + 1)).join('');
// Sentences a line long never run over a page; the others often do.
const short = chapter(range(120, i => `<p>Boat ${i} came in.</p>`));
const long = chapter(range(70, i =>
  `<p>On day ${i} the boat came in with the <em>evening tide</em>, late again. Across the sound${' the lights came on'.repeat(i % 5)}. The keeper went <a href="https://example.org/${i}">down to the water</a> and waited there until it was dark.</p>`));
const sections = chapter(range(6, s => `<h2>Part ${s}</h2>` + range(6, i =>
  `<p>Part ${s} opened on day ${i} with rain over the sound. The keeper wrote it down in the log. Nobody came to read it. The lamp burned until the morning.</p>`)));
const list = chapter(`<p>Before the list there was rain.</p><ul>${range(9, i => `<li>Item ${i} is a coil of rope. It hangs by door ${i}.</li>`)}</ul><p>After the list there was sun.</p>`);

const canvases = {
  scroll: { size: [402, 874], layout: { mode: 'scroll', top: 107, bottom: 108, canvas: 'compact' } },
  rail: { size: [466, 678], layout: { mode: 'scroll', top: 20, bottom: 76, right: 84, canvas: 'outer' } },
  paged: { size: [402, 874], layout: { mode: 'paged', top: 107, bottom: 108, canvas: 'compact' } },
  spread: { size: [951, 669], layout: { mode: 'spread', top: 54, bottom: 76, hingeX: 475.5, hingeGap: 60, canvas: 'inner-book' } },
};

// Runs in the page: the sentences under any point of the reading area.
function underPoints() {
  const { insets, article } = window.spine.reader;
  const found = new Set();
  const steps = (from, to, by) => [...Array.from({ length: Math.ceil((to - from) / by) }, (_, i) => from + i * by), to];
  for (const y of steps(insets.top + 2.5, innerHeight - insets.bottom - 2.5, 4)) {
    for (const x of steps(insets.left + 2.5, innerWidth - insets.right - 2.5, 7)) {
      for (const element of document.elementsFromPoint(x, y)) {
        if (element.matches('.s') && article.root.contains(element)) found.add(Number(element.dataset.s));
      }
    }
  }
  const sorted = [...found].sort((a, b) => a - b);
  return { firstSentence: sorted[0] ?? null, lastSentence: sorted.at(-1) ?? null };
}

let checks = 0;
async function canvas(browser, name, run) {
  const page = await readerPage(browser);
  const { size: [width, height], layout } = canvases[name];
  await page.setViewportSize({ width, height });
  const command = (name, args) => page.evaluate(([name, args]) => window.spine.command(name, args), [name, args]);
  const reader = {
    page, command,
    open: (content, lens = 'read', changes = {}) =>
      command('open', { articleID: 'islands', content, book, layout, settings: { lens, autoRead: false }, ...changes }),
    frames: () => page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))),
    // Asks, and checks that asking changed nothing and that the points agree.
    async visible(label, { points = true } = {}) {
      const { before, after, shown, seen } = await page.evaluate(measure => {
        const { reader } = window.spine;
        const state = () => JSON.stringify([reader.placed, reader.moves, reader.spread, reader.liveAnchor?.n, reader.liveAnchor?.ratio, reader.quietUntil,
          reader.positionTimer, scrollY, reader.scroller.scrollLeft, window.__posts.length]);
        const before = state();
        const shown = window.spine.command('visiblePage');
        return { before, after: state(), shown, seen: (0, eval)(`(${measure})`)() };
      }, underPoints.toString());
      label = `${name}, ${label}`;
      assert.equal(after, before, `${label}: asking moved something`);
      const { firstSentence, lastSentence } = shown;
      if (points) assert.deepEqual({ firstSentence, lastSentence }, seen, `${label}: not what is on the screen`);
      assert.equal(shown.layout, layout.mode);
      assert.equal(shown.chapterId, book.chapterId);
      if (layout.mode === 'scroll') assert.equal(shown.folio, null);
      checks++;
      console.log(`✓ ${label}: ${firstSentence}–${lastSentence} of ${shown.sentences.length}${shown.folio ? `, p. ${shown.folio.leftPage}–${shown.folio.rightPage} / ${shown.folio.totalPages}` : ''}`);
      return shown;
    },
  };
  await run(reader);
  await page.close();
}

const moves = page => page.evaluate(() => window.spine.reader.moves);
// The same page once the reader holds it, as after a change of lens or size:
// then it saves no place at all until she moves.
async function held({ page, visible }, shown) {
  await page.evaluate(() => window.spine.reader.quiet());
  assert.equal(await page.evaluate(() => window.spine.reader.placed), true);
  assert.deepEqual(await visible('held in place'), shown);
  assert.equal(await moves(page), 0);
}

async function scrolling(reader) {
  const { page, command, open, frames, visible } = reader;
  assert.equal(await command('visiblePage'), null, 'Nothing is open yet');
  for (const content of [short, long]) {
    await open(content);
    // Just opened: she hasn't moved, so no place of hers is known yet.
    assert.equal(await moves(page), 0);
    const opened = await visible('just opened');
    await held(reader, opened);
    const total = opened.sentences.length;
    assert.equal(opened.firstSentence, 1);
    assert.ok(opened.lastSentence > 1 && opened.lastSentence < total / 2);
    assert.equal(opened.chapterRatio, 0);
    assert.equal(opened.lens, 'read');
    assert.deepEqual(opened.sentences, await page.evaluate(() => {
      const { sentences } = window.spine.reader.article;
      if (!sentences.every((s, i) => s.n === i + 1)) throw new Error('Not in order');
      return sentences.map(s => s.text);
    }));
    for (const ratio of [0.31, 0.5, 0.73]) {
      await command('scrollRatio', { ratio });
      await frames();
      const middle = await visible(`${ratio * 100}% down`);
      assert.ok(middle.firstSentence > opened.lastSentence && middle.lastSentence < total && middle.firstSentence < middle.lastSentence);
      assert.ok(Math.abs(middle.chapterRatio - ratio) < 0.01);
    }
    await command('scrollRatio', { ratio: 1 });
    await frames();
    const end = await visible('at the end');
    assert.ok(end.firstSentence > 1);
    assert.equal(end.lastSentence, total);
    assert.equal(end.chapterRatio, 1);
  }
  // Back where she left off, before she moves: the page the reader put there.
  await open(long, 'read', { position: { chapter: book.chapterId, n: 90, ratio: 0.4 } });
  await frames();
  await frames();
  assert.deepEqual(await page.evaluate(() => [window.spine.reader.placed, window.spine.reader.moves]), [true, 0]);
  const back = await visible('continued');
  // Her line goes back a little under the top bar, with the end of the one
  // before still showing above it.
  assert.ok(back.firstSentence > 86 && back.firstSentence <= 90 && back.lastSentence > 90);
  assert.ok(back.chapterRatio > 0.3);
  // Bars that leave no room to read between them: the whole screen counts.
  await command('insets', { top: 500, bottom: 400 });
  assert.ok((await visible('between bars that meet', { points: false })).lastSentence > 90);
}

async function turning(reader) {
  const { page, open, visible } = reader;
  const pages = await page.evaluate(() => innerWidth) > 600 ? 2 : 1;
  const at = spread => page.evaluate(async spread => {
    window.spine.reader.goToSpread(spread, { smooth: false, user: true });
    await new Promise(done => requestAnimationFrame(done));
  }, spread);
  for (const content of [short, long]) {
    await open(content);
    assert.equal(await moves(page), 0);
    let before = null;
    for (let spread = 0; ; spread++) {
      if (spread) await at(spread);
      const shown = await visible(`spread ${spread}`);
      const { spreads, totalPages } = shown.folio;
      assert.ok(spreads > 3);
      assert.deepEqual(shown.folio, {
        spread, spreads, totalPages,
        leftPage: spread * pages + 1, rightPage: Math.min(totalPages, (spread + 1) * pages),
      });
      const { active, ...posted } = await page.evaluate(() => { const { type, ...folio } = window.__posts.findLast(m => m.type === 'spread'); return folio; });
      assert.deepEqual(shown.folio, posted, 'The folio is not the one in the bar');
      assert.equal(shown.chapterRatio, spread / (spreads - 1));
      if (!spread) {
        assert.equal(shown.firstSentence, 1);
        await held(reader, shown);
      }
      // The next sentence, or for a long one the rest of the same.
      if (before && shown.firstSentence) {
        assert.ok(content === short ? shown.firstSentence === before.lastSentence + 1
          : [0, 1].includes(shown.firstSentence - before.lastSentence), `${before.lastSentence} then ${shown.firstSentence}`);
      }
      if (shown.lastSentence) before = shown;
      if (spread === spreads - 1) break;
    }
    assert.equal(before.lastSentence, before.sentences.length);
  }
  // Facing pages: words on both, and none from the pages after.
  await open(short);
  const facing = await visible('back at the start');
  const columns = await page.evaluate(last => [1, last].map(n =>
    Math.floor(document.querySelector(`.scroller .s[data-s="${n}"]`).getBoundingClientRect().left / window.spine.reader.pageWidth)), facing.lastSentence);
  assert.deepEqual(columns, [0, pages - 1]);
  // While a page is in the air the folio is the next one's, and so are the words.
  await page.waitForFunction(() => { const turn = window.spine.reader.bookTurn; return turn.stylesReady && turn.hasClones && !turn.dirty && !turn.active; });
  const [air, turned] = await page.evaluate(async () => {
    const { reader, command } = window.spine;
    command('turnPage', { delta: 1 });
    if (!reader.bookTurn.active) throw new Error('The page did not turn');
    const air = command('visiblePage');
    while (reader.bookTurn.active) await new Promise(done => requestAnimationFrame(done));
    return [air, command('visiblePage')];
  });
  assert.equal(air.folio.spread, 1);
  assert.deepEqual(air, turned);
  assert.equal(air.firstSentence, facing.lastSentence + 1);
  // A chapter of one line, with the way to the next chapter after it.
  await open(chapter('<p>It rained.</p>'));
  const only = await visible('one line');
  assert.deepEqual([only.firstSentence, only.lastSentence, only.chapterRatio], [1, 1, 0]);
  await open(chapter('<h3>The Islands</h3>'));
  const title = await visible('a title page');
  assert.deepEqual([title.firstSentence, title.lastSentence, title.sentences], [null, null, []]);
}

async function lenses({ page, command, open, frames, visible }) {
  const reader = run => page.evaluate(run);
  // Three sentences of each paragraph's four fold into a pill.
  await open(sections, 'supercut');
  await reader(() => {
    const { reader } = window.spine;
    const keys = reader.article.sentences.filter(s => s.n % 4 === 2).map(s => s.id);
    reader.applyNotes({ keySentences: keys, collapseFolds: [] }, { settled: true });
  });
  await frames();
  const folded = await visible('Supercut');
  assert.equal(folded.lens, 'supercut');
  assert.equal(folded.firstSentence, 2, 'A folded sentence counted as on the screen');
  assert.equal(folded.lastSentence % 4, 2, 'A folded sentence counted as on the screen');
  await reader(() => {
    const { reader } = window.spine;
    reader.toggleRun(reader.article.sentences[0].frags[0].dataset.run, true);
  });
  await frames();
  assert.equal((await visible('Supercut, a pill open')).firstSentence, 1);
  await command('lens', { lens: 'skim' });
  await frames();
  const skim = await visible('Skim');
  assert.deepEqual([skim.lens, skim.firstSentence], ['skim', 1]);
  assert.ok(skim.lastSentence < folded.lastSentence, 'Skim shows it all, so less of it fits');

  await open(sections, 'outline');
  await reader(() => {
    const { reader } = window.spine;
    for (const { index } of reader.article.sections) reader.applySection(index, `What part ${index + 1} says, in a line.`);
  });
  await frames();
  await frames();
  const outline = await visible('Outline, all folded');
  assert.deepEqual([outline.lens, outline.firstSentence, outline.lastSentence], ['outline', null, null], 'Text under a note counted as on the screen');
  await reader(() => {
    const { reader } = window.spine;
    reader.outline.open(reader.article.sections[1]);
  });
  // The section takes half a second to open.
  await page.waitForTimeout(800);
  await command('jumpSentence', { n: 25 });
  await frames();
  const opened = await visible('Outline, part 2 open');
  assert.ok(opened.firstSentence >= 25 && opened.lastSentence <= 48 && opened.firstSentence < opened.lastSentence);

  // Cards are copies of a list, one beside the other: those off to the side
  // aren't on the screen, and the list they stand for is hidden.
  await open(list, 'read', { settings: { lens: 'read', autoRead: false, cards: true } });
  await reader(() => window.spine.reader.applyLists({ groupings: {}, carousels: { [window.spine.reader.article.lists[0].index]: { label: 'Things', icons: Array(9).fill('anchor') } } }));
  await frames();
  assert.equal(await page.locator('.scroller .carousel-card').count(), 9);
  await reader(() => { for (const p of document.querySelectorAll('.scroller .doc-body > .sec p:last-child')) p.remove(); });
  const cards = await visible('cards');
  assert.equal(cards.firstSentence, 1);
  assert.ok(cards.lastSentence > 1 && cards.lastSentence < 8, `A card off to the side counted: ${cards.lastSentence}`);
}

const browser = await webkit.launch();
try {
  await Promise.all([
    canvas(browser, 'scroll', scrolling), canvas(browser, 'rail', scrolling),
    canvas(browser, 'paged', turning), canvas(browser, 'spread', turning),
    ...['scroll', 'paged', 'spread'].map(name => canvas(browser, name, lenses)),
  ]);
  console.log(`\n${checks} pages say what they show`);
} finally {
  await browser.close();
}
