// What a reader sees at the top of the screen, letter by letter, for the
// checks that change lens and look whether it stayed there: lens-place.mjs
// and split-sentence.mjs. In WebKit at iPhone size, with the app's chrome.
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const web = resolve(here, '../../Spine/Web');
// The app's chrome: the top buttons over the page, the lens bar under it.
export const insets = { top: 110, bottom: 104 };

// A page with the reader, its bridge to the app stood in for, and the
// measures below.
export async function readerPage(browser) {
  const page = await browser.newPage({ viewport: { width: 402, height: 874 } });
  await page.addInitScript(() => {
    window.__posts = [];
    window.webkit = { messageHandlers: { spine: { postMessage: m => window.__posts.push(m) }, spineReply: { postMessage: async () => null } } };
  });
  await page.route('**/*', route => (route.request().url().startsWith('file:') ? route.continue() : route.abort()));
  await page.goto(pathToFileURL(join(web, 'reader.html')).href);
  await page.waitForFunction(() => window.__posts.some(post => post.type === 'ready'), null, { timeout: 10000 });
  await page.evaluate(measure, insets);
  return page;
}

// Finds the words at the top of the reading area, letter by letter, and where
// they are later. Runs in the page.
function measure(insets) {
  const line = insets.top + 24;
  const bottomLine = innerHeight - insets.bottom;
  // The part of a line box that shows: clipped by scrolling boxes and, in the
  // outline, by a folded section's note, which hides the lines under it.
  const clip = (element, rect) => {
    let top = rect.top;
    let bottom = rect.bottom;
    for (let box = element; box && box !== document.body; box = box.parentElement) {
      const style = getComputedStyle(box);
      if (style.display === 'none' || style.visibility === 'hidden') return null;
      if (box !== element && style.overflowY !== 'visible') {
        const edges = box.getBoundingClientRect();
        top = Math.max(top, edges.top);
        bottom = Math.min(bottom, edges.bottom);
      }
    }
    const note = element.closest('.sec-fold')?.querySelector(':scope > .callout');
    if (note && !element.closest('.callout') && getComputedStyle(note).display !== 'none' && element.closest('.sec.foldable:not(.open)')) {
      bottom = Math.min(bottom, note.getBoundingClientRect().top);
    }
    return bottom - top > 2 ? { top, bottom } : null;
  };
  const owner = node => node.parentElement?.closest('.s, .pill, .sec-title, .callout, h2, h3, h4, li, p, blockquote, figcaption, pre');
  const describe = element => {
    const kind = element.classList.contains('s') ? 'sentence' : element.classList.contains('pill') ? 'pill' : element.closest('.callout') ? 'note' : element.closest('.sec-title, h2, h3, h4') ? 'heading' : 'text';
    let n = null;
    if (kind === 'sentence') n = Number(element.dataset.s);
    else if (kind === 'pill') n = Number(document.querySelector(`.s[data-run="${element.dataset.run}"]`)?.dataset.s ?? NaN);
    return { kind, n: Number.isFinite(n) ? n : null, sec: Number(element.closest('.sec')?.dataset.sec) };
  };
  const letterBox = (node, offset) => {
    const range = document.createRange();
    range.setStart(node, offset);
    range.setEnd(node, Math.min(offset + 1, node.length));
    const rect = range.getClientRects()[0];
    return rect ? clip(node.parentElement, rect) : null;
  };
  // The first letter at the top of the reading area: what was there before a
  // change, and what is there after it.
  window.__top = () => {
    const body = window.spine.reader.article.root.querySelector('.doc-body');
    const column = body.getBoundingClientRect();
    const xs = [column.left + 4, column.left + Math.min(40, column.width / 3), column.left + column.width / 2];
    for (let y = line; y < bottomLine; y += 4) {
      for (const x of xs) {
        const caret = document.caretRangeFromPoint(x, y);
        const node = caret?.startContainer;
        const offset = node?.nodeType === 3 && body.contains(node) && node.length ? Math.min(caret.startOffset, node.length - 1) : -1;
        const box = offset > -1 && letterBox(node, offset);
        const element = box && owner(node);
        if (element && !element.matches('.pill') && box.bottom > line && box.top <= bottomLine && box.top <= y + 2 && box.bottom >= y - 2) {
          return { mark: { node, offset }, ...describe(element), y: Math.round(box.top), text: node.textContent.slice(offset, offset + 30).replace(/\s+/g, ' ') };
        }
        // The caret mostly skips a pill's words, which a finger can't select,
        // and its dots are drawn above their line: the pill itself, by where
        // the words on its line there sit, inside its padding.
        const pill = document.elementFromPoint(x, y)?.closest('.pill');
        const pillLine = pill && body.contains(pill) && [...pill.getClientRects()].find(rect => rect.top <= y + 2 && rect.bottom >= y - 2);
        if (pillLine) return { mark: null, ...describe(pill), y: Math.round(pillLine.top + parseFloat(getComputedStyle(pill).paddingTop)), text: pill.textContent.trim().slice(0, 30) };
      }
    }
    return null;
  };
  // Where a letter shows now, if this lens shows it.
  window.__where = mark => {
    if (!mark?.node.isConnected) return null;
    const box = letterBox(mark.node, mark.offset);
    return box ? Math.round(box.top) : null;
  };
  // Where a sentence's first line shows now, for a pill that opened into it.
  window.__sentence = n => {
    const element = [...document.querySelectorAll(`.doc-body .s[data-s="${n}"]`)].find(span => span.getClientRects().length);
    const rect = element?.getClientRects()[0];
    const box = rect && clip(element, rect);
    return box ? Math.round(box.top) : null;
  };
}

// One change of lens, from wherever the page is, already in the lens it
// changes from: what was at the top before, and where it is after. Folding,
// the notes finding their places and the reader holding the place all happen
// within a second.
export const changeLens = (page, to) =>
  page.evaluate(
    async ({ to, insets }) => {
      const wait = ms => new Promise(done => setTimeout(done, ms));
      const found = window.__top();
      const before = found && { ...found, mark: undefined };
      window.spine.command('lens', { lens: to });
      await wait(1100);
      let same = found ? window.__where(found.mark) : null;
      if (same === null && found?.kind === 'pill' && (to === 'read' || to === 'skim')) same = window.__sentence(found.n);
      const after = window.__top();
      const max = document.scrollingElement.scrollHeight - innerHeight;
      const clamped = scrollY >= max - 1 || scrollY <= 0;
      return { before, after: after && { ...after, mark: undefined }, same, clamped, bottomLine: innerHeight - insets.bottom };
    },
    { to, insets },
  );
