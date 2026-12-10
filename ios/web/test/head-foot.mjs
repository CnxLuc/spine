// Checks that the small lines above and below a piece, its kicker, byline and
// foot, grow with the reading size as its text does, keep their sizes at the
// default size, 19, and still fit the column, long site names and authors
// too. When the byline wraps, no line starts with a "·", and each "·" sits
// apart from the words on either side of it, in a byline that runs from the
// right too. The Up next card after the foot keeps its size, and so does the
// gap above it. In WebKit at iPhone size, with the sample essay, up to iOS's
// largest text sizes.
//
//   node ios/web/build.mjs --dev && node ios/web/test/head-foot.mjs
import { webkit } from 'playwright';
import { readFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const web = resolve(here, '../../Spine/Web');
const sample = JSON.parse(await readFile(resolve(here, '../../Spine/Sample/self-reliance-article.json'), 'utf8'));
// The site's icon beside the kicker, here as a one-pixel image the page has.
const icon = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';
const pieces = [
  { ...sample, meta: { ...sample.meta, favicon: icon } },
  // A site known only by its address, and a long author's name.
  { ...sample, meta: { ...sample.meta, favicon: icon, siteName: 'adityatelange.github.io', byline: 'Bartholomew Featherstonehaugh-Cholmondeley' } },
  // A piece in Arabic, whose byline runs from the right.
  { ...sample, meta: { ...sample.meta, favicon: icon, byline: 'كاتب المقال الطويل', published: '٢٠٢٦', lang: 'ar', dir: 'rtl' } },
];
// The least space, in points, between a "·" and the words beside it.
const DOT_SPACE = 5;
const sizes = [19, 23, 30, 40, 53, 59];
// Each line's size, in points, at the default reading size.
const DEFAULT = { kicker: 11.5, icon: 16, byline: 13.5, end: 20, foot: 13 };
// The gap above the Up next card, in points, at every reading size.
const UP_NEXT_GAP = 31.2;

const browser = await webkit.launch();
const page = await browser.newPage({ viewport: { width: 402, height: 874 } });
await page.addInitScript(() => {
  window.__posts = [];
  window.webkit = { messageHandlers: { spine: { postMessage: m => window.__posts.push(m) }, spineReply: { postMessage: async () => null } } };
});
await page.route('**/*', route => (route.request().url().startsWith('file:') ? route.continue() : route.abort()));
await page.goto(pathToFileURL(join(web, 'reader.html')).href);
await page.waitForFunction(() => window.__posts.some(post => post.type === 'ready'), null, { timeout: 10000 });

// How far each "·" in the byline is drawn from the words of the part before
// it, and of the part after it when that is on the same line. With the words
// made clear, a screenshot of the byline shows only the dots.
async function dotSpaces(page) {
  const layout = await page.evaluate(() => {
    const byline = document.querySelector('.doc-byline');
    const rtl = getComputedStyle(byline).direction === 'rtl';
    // The words of a part on its last line, without the "·" after them.
    const lastLine = part => {
      const range = document.createRange();
      range.selectNodeContents(part);
      const rects = [...range.getClientRects()];
      const last = rects.filter(rect => Math.abs(rect.top - rects.at(-1).top) < 2);
      return { top: last[0].top, bottom: last[0].bottom, left: Math.min(...last.map(rect => rect.left)), right: Math.max(...last.map(rect => rect.right)) };
    };
    const box = byline.getBoundingClientRect();
    const dots = [...byline.children]
      .filter(part => part.nextElementSibling?.matches('.sep'))
      .map(part => {
        const words = lastLine(part);
        const next = part.nextElementSibling.nextElementSibling.getBoundingClientRect();
        const beside = next.top < words.bottom && next.bottom > words.top;
        const edges = part.getBoundingClientRect();
        // Where the dot can be: from the part's words to the next part, or
        // to the part's own edge when the next is on another line.
        const from = rtl ? (beside ? next.right : edges.left) : words.right;
        const to = rtl ? words.left : beside ? next.left : edges.right;
        return { part: part.textContent, rtl, from: from - box.left, to: to - box.left, top: words.top - box.top, bottom: words.bottom - box.top, words: rtl ? to : from, next: beside ? (rtl ? from : to) : null };
      });
    for (const part of byline.children) part.style.color = 'transparent';
    return { clip: { x: box.left + scrollX, y: box.top + scrollY, width: box.width, height: box.height }, left: box.left, dots };
  });
  const png = await page.screenshot({ clip: layout.clip });
  await page.evaluate(() => {
    for (const part of document.querySelector('.doc-byline').children) part.style.removeProperty('color');
  });
  return page.evaluate(
    async ({ png, layout }) => {
      const image = new Image();
      image.src = `data:image/png;base64,${png}`;
      await image.decode();
      const canvas = document.createElement('canvas');
      canvas.width = image.width;
      canvas.height = image.height;
      const context = canvas.getContext('2d');
      context.drawImage(image, 0, 0);
      const { data, width, height } = context.getImageData(0, 0, image.width, image.height);
      const scale = width / layout.clip.width;
      const pixel = (x, y) => [...data.slice((y * width + x) * 4, (y * width + x) * 4 + 3)];
      const background = pixel(0, 0);
      // A column with any of a dot's ink on the line of the part it follows.
      const inked = (x, dot) => {
        for (let y = Math.max(0, Math.floor(dot.top * scale)); y < Math.min(height, Math.ceil(dot.bottom * scale)); y++) {
          if (pixel(x, y).reduce((sum, value, k) => sum + Math.abs(value - background[k]), 0) > 30) return true;
        }
        return false;
      };
      return layout.dots.map(dot => {
        const columns = [];
        for (let x = Math.max(0, Math.floor(dot.from * scale)); x < Math.min(width, Math.ceil(dot.to * scale)); x++) if (inked(x, dot)) columns.push(x / scale);
        if (!columns.length) return { part: dot.part, missing: true };
        const [first, last] = [columns[0], columns.at(-1) + 1 / scale];
        const words = dot.words - layout.left;
        const next = dot.next === null ? null : dot.next - layout.left;
        return {
          part: dot.part,
          before: Math.round(dot.rtl ? words - last : first - words),
          after: next === null ? null : Math.round(dot.rtl ? first - next : next - last),
        };
      });
    },
    { png: png.toString('base64'), layout },
  );
}

const failures = [];
for (const [p, content] of pieces.entries()) {
  for (const size of sizes) {
    const found = await page.evaluate(
      async ({ content, size }) => {
        window.spine.command('open', { content, settings: { size, lens: 'read', autoRead: false }, access: {}, insets: { top: 110, bottom: 104 } });
        window.spine.command('upNext', { title: 'Machines of Loving Grace', source: 'darioamodei.com', minutes: 52 });
        await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)));
        const column = document.querySelector('.doc-body').getBoundingClientRect();
        const font = selector => parseFloat(getComputedStyle(document.querySelector(selector)).fontSize);
        // How far a line, or anything in it, reaches past the column.
        const past = selector => {
          const line = document.querySelector(selector);
          return Math.round(Math.max(...[line, ...line.querySelectorAll('*')].map(element => element.getBoundingClientRect().right)) - column.right);
        };
        return {
          sizes: {
            kicker: font('.kicker'),
            icon: document.querySelector('.kicker .favicon')?.getBoundingClientRect().width ?? null,
            byline: font('.doc-byline'),
            end: font('.doc-foot .end-mark'),
            foot: font('.doc-foot .source'),
          },
          past: Object.fromEntries(['.kicker', '.doc-byline', '.doc-foot .source', '.doc-foot .credit'].map(selector => [selector, past(selector)])),
          upNextGap: (card => card.getBoundingClientRect().top - card.previousElementSibling.getBoundingClientRect().bottom)(document.querySelector('.up-next')),
          // Each byline part a "·" follows, if that "·" starts a line: as an
          // element of its own, below the line the part ends on, or shown
          // after the part's words, on a line of its own that makes the part
          // a line taller.
          dotFirst: [...document.querySelectorAll('.doc-byline > :not(.sep)')]
            .filter(part => part.nextElementSibling?.matches('.sep'))
            .filter(part => {
              const range = document.createRange();
              range.selectNodeContents(part);
              const words = [...range.getClientRects()];
              const sep = part.nextElementSibling;
              if (sep.getClientRects().length) return sep.getBoundingClientRect().top >= words.at(-1).bottom - 1;
              const lines = new Set(words.map(rect => Math.round(rect.top))).size;
              return Math.round(part.getBoundingClientRect().height / parseFloat(getComputedStyle(part).lineHeight)) > lines;
            })
            .map(part => part.textContent),
        };
      },
      { content, size },
    );
    const problems = [];
    if (p === 0) {
      for (const [part, base] of Object.entries(DEFAULT)) {
        const got = found.sizes[part];
        const want = (base * size) / 19;
        if (got === null || Math.abs(got - want) > 0.5) problems.push(`${part} ${got?.toFixed(1)}px, not ${want.toFixed(1)}`);
      }
    }
    for (const [selector, px] of Object.entries(found.past)) if (px > 1) problems.push(`${selector} runs ${px}px past the column`);
    if (Math.abs(found.upNextGap - UP_NEXT_GAP) > 0.5) problems.push(`the gap above Up next is ${found.upNextGap.toFixed(1)}px, not ${UP_NEXT_GAP}`);
    for (const part of found.dotFirst) problems.push(`the “·” after “${part}” starts a line`);
    const dots = await dotSpaces(page);
    for (const dot of dots) {
      if (dot.missing) problems.push(`no “·” after “${dot.part}”`);
      else if (dot.before < DOT_SPACE) problems.push(`the “·” after “${dot.part}” is ${dot.before}px from its words`);
      else if (dot.after !== null && dot.after < DOT_SPACE) problems.push(`the “·” after “${dot.part}” is ${dot.after}px from the next part`);
    }
    const line = `size ${String(size).padStart(2)}, ${content.meta.siteName}${content.meta.dir === 'rtl' ? ', right to left' : ''}: ${Object.entries(found.sizes)
      .map(([part, px]) => `${part} ${px === null ? '-' : px.toFixed(1)}`)
      .join(', ')}, gap above Up next ${found.upNextGap.toFixed(1)}, “·” ${dots.map(dot => (dot.missing ? 'missing' : `${dot.before}|${dot.after ?? '-'}`)).join(' ')}`;
    if (problems.length) failures.push(`${line}: ${problems.join('; ')}`);
    console.log(`${problems.length ? '✗' : '✓'} ${line}${problems.length ? `: ${problems.join('; ')}` : ''}`);
  }
}
await browser.close();
if (failures.length) {
  console.log(`\n${failures.length} sizes get the lines above or below the piece wrong`);
  process.exit(1);
}
