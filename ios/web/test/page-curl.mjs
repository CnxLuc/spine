// Checks the page curl in WebKit, on both canvases that turn pages: two facing
// pages on an unfolded iPhone Duo (951×669) and one page on an iPhone (402×874).
//
//   1. The fold, at every progress, grip and tilt, forward and back: the paper
//      lifted and the page beneath tile the screen, the leaf never leaves the
//      binding, and its reverse is never upside down or mirrored where a facing
//      page reads.
//   2. A turn starts and lands pixel for pixel on the live page, also with a bar
//      down either side of the spread, where the leaf still bends from the fold.
//   3. The finger: a corner peels from that corner, the middle comes straight
//      across, the page's edge stays under the fingertip, up and down swings it.
//   4. The release: it keeps the finger's speed and settles without passing the
//      page. A turn nobody holds takes 460 to 520 ms.
//   5. Nothing sticks: quick turns, a flick over a turning page, a change of
//      size, theme or lens mid-turn, the ends of an article and of a chapter,
//      and Reduce Motion.
//   6. The screen's edges: on its side, a phone keeps the page clear of the
//      status bar or the Dynamic Island. A finger that starts there turns the
//      page all the same, from its first move.
//
// The turns it photographs in every theme, at 18, 38, 58 and 80%, go to
// test/out/page-curl.
//
//   node ios/web/build.mjs --dev && node ios/web/test/page-curl.mjs
import { webkit } from 'playwright';
import { mkdir, readFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const web = resolve(here, '../../Spine/Web');
const sample = resolve(here, '../../Spine/Sample');
const out = process.env.CURL_SHOTS ?? resolve(here, '../../../test/out/page-curl');
await mkdir(out, { recursive: true });
const content = JSON.parse(await readFile(join(sample, 'self-reliance-article.json'), 'utf8'));
const notes = JSON.parse(await readFile(join(sample, 'self-reliance-notes.json'), 'utf8'));
const settings = { lens: 'read', theme: 'paper', size: 19, autoRead: false };

const canvases = [
  {
    name: 'spread',
    width: 951,
    height: 669,
    leaf: 475.5,
    layout: { top: 54, bottom: 76, left: 0, right: 0, mode: 'spread', hingeX: 475.5, hingeGap: 60, canvas: 'inner-book' },
    resized: { width: 1133, height: 744, layout: { top: 68, bottom: 94, left: 0, right: 0, mode: 'spread', hingeX: 566.5, hingeGap: 96, canvas: 'inner-book' } },
  },
  {
    name: 'paged',
    width: 402,
    height: 874,
    leaf: 402,
    layout: { top: 107, bottom: 108, left: 0, right: 0, mode: 'paged', hingeX: 0, hingeGap: 0, canvas: 'compact' },
    resized: { width: 874, height: 402, layout: { top: 54, bottom: 76, left: 62, right: 62, mode: 'paged', hingeX: 0, hingeGap: 0, canvas: 'compact' } },
  },
];

const failures = [];
let passed = 0;
function check(ok, label, detail) {
  const line = `${label}${detail === undefined ? '' : ` — ${typeof detail === 'string' ? detail : JSON.stringify(detail)}`}`;
  if (ok) passed++;
  else failures.push(line);
  console.log(`${ok ? '✓' : '✗'} ${line}`);
}

const browser = await webkit.launch();

async function reader(canvas, { reducedMotion = 'no-preference', article = { content, notes } } = {}) {
  const context = await browser.newContext({ viewport: { width: canvas.width, height: canvas.height }, deviceScaleFactor: 2, reducedMotion });
  const page = await context.newPage();
  const errors = [];
  page.on('pageerror', error => errors.push(error.message));
  await page.addInitScript(() => {
    window.__posts = [];
    window.webkit = { messageHandlers: { spine: { postMessage: m => window.__posts.push(m) }, spineReply: { postMessage: async () => null } } };
    // A finger, as the app's web view reports one: on whatever is under it when
    // it comes down, until it lifts.
    let target = null;
    window.finger = (type, x, y) => {
      if (type === 'touchstart') target = document.elementFromPoint(x, y);
      const point = { identifier: 1, target, clientX: x, clientY: y, pageX: x, pageY: y, screenX: x, screenY: y };
      const up = type === 'touchend' || type === 'touchcancel';
      const event = new Event(type, { bubbles: true, cancelable: true });
      Object.defineProperty(event, 'touches', { value: up ? [] : [point] });
      Object.defineProperty(event, 'targetTouches', { value: up ? [] : [point] });
      Object.defineProperty(event, 'changedTouches', { value: [point] });
      target.dispatchEvent(event);
    };
    window.frames = count => new Promise(done => {
      const next = left => (left ? requestAnimationFrame(() => next(left - 1)) : done());
      next(count);
    });
    window.wait = ms => new Promise(done => setTimeout(done, ms));
  });
  await page.route('**/*', route => (/^(file|data):/.test(route.request().url()) ? route.continue() : route.abort()));
  await page.goto(pathToFileURL(join(web, 'reader.html')).href);
  await page.waitForFunction(() => window.__posts.some(p => p.type === 'ready'), null, { timeout: 15000 });
  await page.evaluate(args => window.spine.command('open', args), { ...article, settings, access: {}, layout: canvas.layout });
  await ready(page);
  return { page, errors };
}

// The next page is laid out and painted, as it is by the time anyone turns it.
const ready = page =>
  page.waitForFunction(() => {
    const turn = window.spine.reader.bookTurn;
    return turn.stylesReady && turn.hasClones && !turn.dirty && !turn.active;
  }, null, { timeout: 15000 });
// Down, or stuck: the checks after it say which.
const landed = page =>
  page.waitForFunction(() => !window.spine.reader.bookTurn.active, null, { timeout: 4000 }).catch(() => {});

const goTo = (page, spread) =>
  page.evaluate(async spread => {
    window.spine.reader.goToSpread(spread, { smooth: false, user: false });
    window.__posts.length = 0;
    await window.frames(2);
  }, spread);

const resting = page =>
  page.evaluate(() => {
    const { reader } = window.spine;
    const { bookTurn } = reader;
    return {
      spread: reader.spread,
      idle:
        !bookTurn.active &&
        !bookTurn.stage.classList.contains('active') &&
        !bookTurn.stage.classList.contains('fading') &&
        // The app fades the binding under a turning page, so it has to hear of the landing.
        window.__posts.filter(p => p.type === 'turning').at(-1)?.active !== true,
      hidden: +getComputedStyle(bookTurn.stage).opacity < 0.01,
      place: reader.scroller.scrollLeft - reader.spread * reader.spreadWidth,
      top: reader.scroller.scrollTop,
    };
  });
const settled = (at, spread) => at.spread === spread && at.idle && at.hidden && Math.abs(at.place) <= 1 && at.top === 0;

// How two screenshots differ: how many pixels, and by how much at the most.
const compare = (page, a, b) =>
  page.evaluate(
    async sources => {
      const [one, two] = await Promise.all(
        sources.map(async source => {
          const image = new Image();
          image.src = `data:image/png;base64,${source}`;
          await image.decode();
          const canvas = document.createElement('canvas');
          canvas.width = image.width;
          canvas.height = image.height;
          const context = canvas.getContext('2d');
          context.drawImage(image, 0, 0);
          return context.getImageData(0, 0, image.width, image.height).data;
        }),
      );
      let pixels = 0;
      let most = 0;
      for (let i = 0; i < one.length; i += 4) {
        const by = Math.max(Math.abs(one[i] - two[i]), Math.abs(one[i + 1] - two[i + 1]), Math.abs(one[i + 2] - two[i + 2]));
        if (by > 8) pixels++;
        most = Math.max(most, by);
      }
      return { pixels, most };
    },
    [a.toString('base64'), b.toString('base64')],
  );

/* 1. The fold, everywhere */

async function geometry({ name }, page) {
  const worst = await page.evaluate(() => {
    const turn = window.spine.reader.bookTurn;
    const points = clip => [...clip.matchAll(/(-?[\d.]+)px (-?[\d.]+)px/g)].map(m => ({ x: +m[1], y: +m[2] }));
    const area = polygon => Math.abs(polygon.reduce((sum, a, i) => {
      const b = polygon[(i + 1) % polygon.length];
      return sum + a.x * b.y - b.x * a.y;
    }, 0)) / 2;
    // How far a point is outside a convex shape, whichever way it winds.
    const outside = (polygon, point) => {
      if (area(polygon) < 0.01) return Infinity;
      const middle = { x: 0, y: 0 };
      for (const p of polygon) { middle.x += p.x / polygon.length; middle.y += p.y / polygon.length; }
      let most = -Infinity;
      polygon.forEach((a, i) => {
        const b = polygon[(i + 1) % polygon.length];
        const length = Math.hypot(b.x - a.x, b.y - a.y);
        if (length < 1e-3) return;
        const side = p => ((b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)) / length;
        most = Math.max(most, -side(point) * Math.sign(side(middle)));
      });
      return most;
    };
    const worst = { frames: 0, gap: 0, tear: 0, paper: 0, mirrored: 0, upsideDown: 0, broken: 0 };
    for (const direction of [1, -1]) {
      turn.begin({ from: 3, to: 3 + direction, direction });
      const { leaf } = turn;
      for (const grip of [0, 0.03, 0.25, 0.5, 0.8, 0.97, 1]) {
        for (const tilt of [-2, -0.5, -0.17, 0, 0.17, 0.5, 2]) {
          turn.grip = grip * leaf.height;
          turn.tilt = tilt;
          for (let i = 0; i <= 50; i++) {
            turn.render(i / 50);
            const { frame } = turn;
            const strings = [turn.page, turn.cast, turn.drop, turn.flap].map(el => el.style.clipPath).concat(turn.flapSheet.style.transform, turn.curl.style.transform);
            if (strings.some(value => !value || /NaN|Infinity|e[+-]?\d/.test(value))) worst.broken++;
            const regions = [turn.drop, turn.cast, turn.flap].map(el => points(el.style.clipPath));
            const [, revealed, flap] = regions.map(area);
            const sliver = 1.6 * Math.hypot(1, frame.slope) * leaf.height + 2;
            // Every point is on one of them. The fold is where a gap would be.
            for (const v of [0.002, 0.25, 0.5, 0.75, 0.998]) {
              const y = v * leaf.height;
              const fold = leaf.spine + leaf.side * (frame.middle - (y - leaf.height / 2) * frame.slope);
              for (const x of [-3, -1.5, -0.5, 0, 0.5, 1.5, 3].map(by => fold + by).concat(leaf.stageWidth * 0.01, leaf.stageWidth * 0.3, leaf.stageWidth * 0.7, leaf.stageWidth * 0.99)) {
                if (x <= 0 || x >= leaf.stageWidth) continue;
                worst.gap = Math.max(worst.gap, Math.min(...regions.map(region => outside(region, { x, y }))));
              }
            }
            // The paper past the fold is the paper that lifted, no more or less.
            worst.paper = Math.max(worst.paper, flap - revealed, revealed - flap - sliver);
            // The fold crosses the page's height on its own side of the spine.
            worst.tear = Math.max(worst.tear, Math.abs(frame.slope) * (leaf.height / 2) - frame.middle);
            const [a, b, c, d] = turn.flapSheet.style.transform.match(/matrix\(([^)]+)\)/)[1].split(',').map(Number);
            const turned = a * d - b * c;
            if (leaf.verso ? Math.abs(turned - 1) > 1e-3 : Math.abs(turned + 1) > 1e-3) worst.mirrored++;
            // The top of the reverse stays the top, past the steep first lift.
            if (d < 0) worst.upsideDown++;
            worst.frames++;
          }
        }
      }
      turn.hideStage();
    }
    return worst;
  });
  check(
    worst.broken === 0 && worst.gap < 0.01 && worst.paper < 1 && worst.tear < 0.01 && worst.mirrored === 0 && worst.upsideDown === 0,
    `${name}: the lifted paper and the page beneath tile the screen, bound at the spine, at every progress, grip and tilt`,
    Object.fromEntries(Object.entries(worst).map(([key, value]) => [key, +value.toFixed(3)])),
  );
  const made = await page.evaluate(() => {
    const { bookTurn } = window.spine.reader;
    const css = [...bookTurn.shadow.querySelectorAll('style')].map(el => el.textContent).join('') + bookTurn.stage.outerHTML.replace(/>[^<]+</g, '><');
    return {
      threeD: /perspective|rotate[XY3]|preserve-3d|backface/.test(css),
      pictures: bookTurn.shadow.querySelectorAll('canvas').length,
      words: bookTurn.flapSheet.textContent.length > 1000,
      lightDocs: document.querySelectorAll('.doc').length,
    };
  });
  check(!made.threeD && made.pictures === 0 && made.words && made.lightDocs === 1, `${name}: the curl is live text folded in two dimensions, with no rigid leaf and no picture of the page`, made);
}

/* 2. Lifting off and landing */

async function landing({ name }, page) {
  for (const direction of [1, -1]) {
    const from = 3;
    const to = from + direction;
    const shot = async (progress, spread) => {
      await page.evaluate(async ({ progress, spread, from, to, direction }) => {
        const { reader } = window.spine;
        const { bookTurn } = reader;
        if (progress === null) {
          bookTurn.hideStage();
          reader.goToSpread(spread, { smooth: false, user: false });
        } else {
          bookTurn.begin({ from, to, direction });
          bookTurn.render(progress);
        }
        await window.frames(3);
      }, { progress, spread, from, to, direction });
      return page.screenshot();
    };
    const [before, lifting, down, after] = [await shot(null, from), await shot(0), await shot(1), await shot(null, to)];
    const start = await compare(page, before, lifting);
    const end = await compare(page, down, after);
    check(
      start.pixels === 0 && end.pixels === 0,
      `${name}: a turn ${direction > 0 ? 'forward' : 'back'} starts and lands pixel for pixel on the live page`,
      { start, end },
    );
  }
}

// iOS stands the bars down one side of an unfolded Duo: the binding stays on the fold.
async function besideBars(canvas) {
  if (canvas.name !== 'spread') return;
  for (const [left, right] of [[0, 84], [84, 0]]) {
    const { page } = await reader({ ...canvas, layout: { ...canvas.layout, left, right } });
    await landing({ name: `spread, bars ${left}/${right}` }, page);
    const axis = await page.evaluate(() => {
      const { bookTurn } = window.spine.reader;
      bookTurn.begin({ from: 1, to: 2, direction: 1 });
      const at = bookTurn.stage.getBoundingClientRect().left + bookTurn.leaf.spine;
      bookTurn.hideStage();
      return at;
    });
    check(Math.abs(axis - canvas.leaf) < 0.05, `spread, bars ${left}/${right}: the leaf bends from the fold`, axis);
    await page.context().close();
  }
}

/* 3. The finger */

async function fingers(canvas, page) {
  const { name, width, height, leaf } = canvas;
  await goTo(page, 3);
  // From the page's right edge to well across it, and what the curl did.
  const drag = (y, dy = 0) =>
    page.evaluate(
      async ({ width, y, dy }) => {
        const turn = window.spine.reader.bookTurn;
        const from = width - 16;
        const to = width * 0.42;
        window.finger('touchstart', from, y);
        const trace = [];
        for (let i = 1; i <= 12; i++) {
          const x = from + ((to - from) * i) / 12;
          const at = y + (dy * i) / 12;
          window.finger('touchmove', x, at);
          if (!turn.active) continue;
          // Where the point of the page's edge she took hold of is now.
          const { mirror } = turn.frame;
          const edge = { x: turn.leaf.spine + turn.leaf.width, y: turn.grip };
          trace.push({
            x,
            slope: turn.frame.slope,
            progress: turn.progress,
            edge: mirror[0] * edge.x + mirror[2] * edge.y + mirror[4],
          });
          await window.frames(1);
        }
        const at = window.spine.reader.scroller.scrollLeft - window.spine.reader.spread * window.spine.reader.spreadWidth;
        window.finger('touchcancel', to, y + dy);
        return { trace, moved: at };
      },
      { width, y, dy },
    );
  const bottom = await drag(height * 0.95);
  await landed(page);
  const top = await drag(height * 0.05);
  await landed(page);
  const middle = await drag(height * 0.5);
  await landed(page);
  const up = await drag(height * 0.5, -height * 0.2);
  await landed(page);
  const slope = run => +run.trace.at(-1).slope.toFixed(3);
  check(
    slope(bottom) > 0.12 && slope(top) < -0.12 && Math.abs(slope(middle)) < 0.02 && slope(up) > 0.12,
    `${name}: the bottom corner peels up, the top corner peels down, the middle comes straight across, and moving up swings the fold`,
    { bottom: slope(bottom), top: slope(top), middle: slope(middle), up: slope(up) },
  );
  // Past the first stretch of the drag, the edge is under the fingertip.
  const off = Math.max(...[bottom, top, middle].flatMap(run => run.trace.slice(-4)).map(at => Math.abs(at.edge - at.x)));
  const rising = [bottom, top, middle, up].every(run => run.trace.every((at, i) => i === 0 || at.progress >= run.trace[i - 1].progress));
  check(off <= 8 && rising && middle.moved === 0, `${name}: the page's edge stays under the fingertip, and nothing scrolls`, { furthest: `${off.toFixed(1)}px`, moved: middle.moved });
  check(settled(await resting(page), 3), `${name}: a drag the system takes away lays the page back`, await resting(page));

  // The page is laid out and painted before she touches it, a long essay too.
  // Showing the clones once laid all their words out again, for 275 ms.
  const latency = await page.evaluate(
    async ({ width, y }) => {
      const { bookTurn } = window.spine.reader;
      const lift = [];
      const drop = [];
      for (let i = 0; i < 5; i++) {
        window.finger('touchstart', width - 20, y);
        let from = performance.now();
        window.finger('touchmove', width - 40, y);
        bookTurn.flapSheet.getBoundingClientRect();
        lift.push(performance.now() - from);
        await window.frames(2);
        window.finger('touchcancel', width - 40, y);
        while (bookTurn.active) await window.frames(1);
        from = performance.now();
        bookTurn.flapSheet.getBoundingClientRect();
        drop.push(performance.now() - from);
        await window.frames(3);
      }
      return { words: bookTurn.flapSheet.textContent.split(/\s+/).length, lift: Math.round(Math.min(...lift)), drop: Math.round(Math.min(...drop)) };
    },
    { width, y: height * 0.7 },
  );
  check(latency.words > 9000 && latency.lift <= 8 && latency.drop <= 8, `${name}: the first move curls the page at once, and laying it down is as quick`, latency);

  // Back: one page has its edge off the screen, so the roll follows the finger.
  const back = await page.evaluate(
    async ({ width, y }) => {
      const turn = window.spine.reader.bookTurn;
      window.finger('touchstart', 14, y);
      let at;
      for (let i = 1; i <= 12; i++) {
        const x = 14 + (width * 0.6 * i) / 12;
        window.finger('touchmove', x, y);
        if (!turn.active) continue;
        const { leaf, frame } = turn;
        const edge = { x: leaf.spine + leaf.side * leaf.width, y: turn.grip };
        const free = frame.mirror[0] * edge.x + frame.mirror[2] * edge.y + frame.mirror[4];
        at = { x, direction: turn.direction, reversed: leaf.reversed, fold: leaf.spine + leaf.side * frame.middle, free };
        await window.frames(1);
      }
      window.finger('touchcancel', width * 0.6, y);
      return at;
    },
    { width, y: height * 0.5 },
  );
  await landed(page);
  const held = back.reversed ? back.fold : back.free;
  check(back.direction === -1 && back.reversed === (name === 'paged') && Math.abs(held - back.x) <= 24, `${name}: going back, the page follows the finger the other way`, {
    finger: Math.round(back.x), page: Math.round(held), leaf,
  });
}

/* 4. Turns, held and not */

async function turns({ name, width, height }, page) {
  await goTo(page, 3);
  for (const delta of [1, -1]) {
    const turn = await page.evaluate(async delta => {
      const { reader } = window.spine;
      const { bookTurn } = reader;
      await window.wait(120);
      const trace = [];
      const render = bookTurn.render;
      bookTurn.render = function (progress) {
        render.call(this, progress);
        trace.push({ t: performance.now(), p: this.progress, slope: this.frame.slope, middle: this.frame.middle });
      };
      window.__posts.length = 0;
      const start = performance.now();
      window.spine.command('turnPage', { delta });
      const answered = window.__posts.some(p => p.type === 'spread') && window.__posts.some(p => p.type === 'turning' && p.active);
      while (bookTurn.active) await window.frames(1);
      const took = performance.now() - start;
      delete bookTurn.render;
      return {
        took: Math.round(took),
        answered,
        rising: trace.every((at, i) => i === 0 || at.p >= trace[i - 1].p),
        lean: Math.max(...trace.map(at => at.slope)),
        ends: trace.at(-1).p,
        frames: trace.length,
      };
    }, delta);
    // A busy machine drops frames, and a turn waits for them rather than skip.
    check(
      turn.took >= 440 && turn.took <= 900 && turn.rising && turn.ends === 1 && turn.lean > 0.1 && turn.answered,
      `${name}: a tapped turn ${delta > 0 ? 'forward' : 'back'} is a thumb's: about half a second, always onwards, leaning`,
      turn,
    );
    check(settled(await resting(page), delta > 0 ? 4 : 3), `${name}: and it lands on the page it was going to`, await resting(page));
  }

  // Let go at speed, the page goes on at that speed and doesn't pass its place.
  await goTo(page, 3);
  const flick = await page.evaluate(
    async ({ width, y }) => {
      const { bookTurn } = window.spine.reader;
      const trace = [];
      const render = bookTurn.render;
      let x = width - 20;
      window.finger('touchstart', x, y);
      let last = performance.now();
      const speed = 0.7;
      const samples = [];
      for (let i = 0; i < 9; i++) {
        await window.frames(1);
        const now = performance.now();
        x -= speed * (now - last);
        last = now;
        window.finger('touchmove', x, y);
        samples.push({ t: now, p: bookTurn.progress });
      }
      const held = (samples.at(-1).p - samples.at(-5).p) / (samples.at(-1).t - samples.at(-5).t);
      // The very speed the page leaves the finger with, before the spring adds its own.
      let released = 0;
      const { run } = bookTurn;
      bookTurn.run = function (step) {
        released = (step(0.1).progress - step(0).progress) / 0.1;
        delete bookTurn.run;
        return run.call(this, step);
      };
      const at = bookTurn.progress;
      bookTurn.render = function (progress) {
        render.call(this, progress);
        trace.push(this.progress);
      };
      window.finger('touchend', x, y);
      while (bookTurn.active) await window.frames(1);
      delete bookTurn.render;
      return {
        held: +(held * 1000).toFixed(2),
        released: +(released * 1000).toFixed(2),
        onwards: trace.every((p, i) => p >= (i === 0 ? at : trace[i - 1])),
        ends: trace.at(-1),
      };
    },
    { width, y: height * 0.8 },
  );
  check(
    Math.abs(flick.released / flick.held - 1) < 0.35 && flick.onwards && flick.ends === 1,
    `${name}: a flicked page goes on at the finger's speed and never springs past its place`,
    flick,
  );
  check(settled(await resting(page), 4), `${name}: and turns`, await resting(page));

  // A short, slow pull that stops is a look, not a turn.
  const look = await page.evaluate(
    async ({ width, y }) => {
      window.__posts.length = 0;
      window.finger('touchstart', width - 20, y);
      for (let i = 1; i <= 5; i++) {
        window.finger('touchmove', width - 20 - i * 8, y);
        await window.wait(16);
      }
      await window.wait(110);
      const { progress } = window.spine.reader.bookTurn;
      window.finger('touchend', width - 60, y);
      return progress;
    },
    { width, y: height * 0.8 },
  );
  await landed(page);
  check(look > 0 && settled(await resting(page), 4), `${name}: a small pull let go falls back`, { progress: +look.toFixed(3), ...(await resting(page)) });
}

/* 5. Nothing sticks */

async function rough(canvas, page) {
  const { name, width, height, layout, resized } = canvas;
  await goTo(page, 1);
  await page.evaluate(async () => {
    for (let i = 0; i < 5; i++) {
      window.spine.command('turnPage', { delta: 1 });
      await window.wait(70);
    }
  });
  await landed(page);
  check(settled(await resting(page), 6), `${name}: five quick turns are five pages`, await resting(page));

  await page.evaluate(async () => {
    for (const delta of [1, -1, -1, 1, -1]) {
      window.spine.command('turnPage', { delta });
      await window.wait(110);
    }
  });
  await landed(page);
  check(settled(await resting(page), 5), `${name}: and so are turns that change their mind`, await resting(page));

  // A flick that catches the page before it is down.
  await page.evaluate(
    async ({ width, y }) => {
      window.spine.command('turnPage', { delta: 1 });
      await window.wait(160);
      let x = width - 30;
      window.finger('touchstart', x, y);
      for (let i = 0; i < 4; i++) {
        await window.frames(1);
        x -= 22;
        window.finger('touchmove', x, y);
      }
      window.finger('touchend', x, y);
    },
    { width, y: height * 0.6 },
  );
  await landed(page);
  check(settled(await resting(page), 7), `${name}: a flick over a turning page turns the one after`, await resting(page));

  // The first and the last page: a corner lifts, ever less, and falls back.
  for (const [end, from, step] of [['first', width * 0.2, 1], ['last', width * 0.8, -1]]) {
    const spread = await page.evaluate(end => (end === 'first' ? 0 : window.spine.reader.spreads - 1), end);
    await goTo(page, spread);
    const pull = await page.evaluate(
      async ({ from, step, y, width }) => {
        const { bookTurn } = window.spine.reader;
        const at = [];
        window.finger('touchstart', from, y);
        for (const far of [0.02, 0.28, 0.56]) {
          window.finger('touchmove', from + step * width * far, y);
          at.push(+bookTurn.progress.toFixed(3));
          await window.frames(2);
        }
        const boundary = bookTurn.boundary && bookTurn.blank.style.clipPath === (bookTurn.leaf.reversed ? bookTurn.drop : bookTurn.cast).style.clipPath;
        window.finger('touchend', from + step * width * 0.56, y);
        return { at, boundary };
      },
      { from, step, y: height * 0.88, width },
    );
    await landed(page);
    const light = await page.evaluate(() => window.__posts.filter(p => p.type === 'haptic').map(p => p.style).join());
    const [, half, all] = pull.at;
    check(
      pull.boundary && half > 0.03 && all > half && all - half < half && all <= 0.115 && light === 'light' && settled(await resting(page), spread),
      `${name}: past the ${end} page a corner lifts, resists, taps lightly and falls back`,
      { ...pull, haptic: light },
    );
    const peek = await page.evaluate(async delta => {
      const { bookTurn } = window.spine.reader;
      window.spine.command('turnPage', { delta });
      let most = 0;
      while (bookTurn.active) {
        most = Math.max(most, bookTurn.progress);
        await window.frames(1);
      }
      return +most.toFixed(3);
    }, -step);
    check(peek > 0.04 && peek < 0.1 && settled(await resting(page), spread), `${name}: and a tap there lifts it too`, { most: peek });
  }

  // The page itself changes with a leaf in the air.
  for (const [what, change] of [
    ['a new theme', () => window.spine.command('appearance', { theme: 'sepia', size: 19 })],
    ['larger words', () => window.spine.command('appearance', { theme: 'paper', size: 23 })],
    ['another lens', () => window.spine.command('lens', { lens: 'skim' })],
  ]) {
    await goTo(page, 2);
    await page.evaluate(async change => {
      window.spine.command('turnPage', { delta: 1 });
      await window.wait(150);
      new Function(`return (${change})()`)();
    }, String(change));
    await landed(page);
    const at = await resting(page);
    check(at.spread > 0 && settled(at, at.spread), `${name}: ${what} mid-turn leaves nothing in the air`, at);
  }
  await page.evaluate(() => {
    window.spine.command('lens', { lens: 'read' });
    window.spine.command('appearance', { theme: 'paper', size: 19 });
  });
  for (const [what, held] of [['turning', false], ['under a finger', true]]) {
    await goTo(page, 3);
    await page.evaluate(
      async ({ held, width, y }) => {
        if (held) {
          window.finger('touchstart', width - 20, y);
          window.finger('touchmove', width * 0.6, y);
        } else window.spine.command('turnPage', { delta: 1 });
        await window.wait(120);
      },
      { held, width, y: height * 0.7 },
    );
    await page.setViewportSize({ width: resized.width, height: resized.height });
    await page.evaluate(layout => window.spine.command('layout', layout), resized.layout);
    await landed(page);
    await page.waitForTimeout(250);
    const turned = await resting(page);
    await page.setViewportSize({ width, height });
    await page.evaluate(layout => window.spine.command('layout', layout), layout);
    await page.waitForTimeout(250);
    const returned = await resting(page);
    check(
      settled(turned, turned.spread) && settled(returned, returned.spread) && turned.spread > 0 && returned.spread > 0,
      `${name}: rotating with a page ${what} leaves nothing in the air`,
      { turned, returned },
    );
  }

  // Scrolling and turning pages keep the same place.
  const kept = await page.evaluate(async layout => {
    const { reader } = window.spine;
    reader.goToSpread(6, { smooth: false, user: true });
    await window.wait(250);
    const n = reader.topPlace().n;
    const sees = () =>
      [...reader.article.root.querySelectorAll(`.s[data-s="${n}"]`)].some(el =>
        [...el.getClientRects()].some(r => r.width && r.left >= -1 && r.right <= innerWidth + 1 && r.bottom > 0 && r.top < innerHeight));
    const before = sees();
    window.spine.command('layout', { ...layout, mode: 'scroll', hingeX: 0, hingeGap: 0 });
    await window.wait(250);
    const scrolling = sees();
    const clones = reader.bookTurn.hasClones;
    window.spine.command('layout', layout);
    await window.wait(250);
    return { n, before, scrolling, after: sees(), clones };
  }, layout);
  check(kept.before && kept.scrolling && kept.after && !kept.clones, `${name}: Page to Scroll and back keeps the sentence, and Scroll keeps no clones`, kept);

  // In Skim the middle of the page lights a faded paragraph. On a phone its
  // words fill the edges too, where a tap still turns the page.
  if (name === 'paged') {
    await page.evaluate(() => window.spine.command('lens', { lens: 'skim' }));
    await ready(page);
    const faded = await page.evaluate(() => {
      const { reader } = window.spine;
      for (let i = 1; i < reader.spreads - 1; i++) {
        reader.goToSpread(i, { smooth: false, user: false });
        for (const { el, sentences } of reader.article.blocks) {
          if (el.classList.contains('lit') || !sentences.some(s => !s.lead && !reader.keys.has(s.id))) continue;
          for (const r of el.getClientRects()) {
            if (r.left > 0 && r.right < innerWidth && r.width > 300 && r.height > 60 && r.top > 120 && r.bottom < innerHeight - 130) return { y: r.top + r.height / 2, i };
          }
        }
      }
      return null;
    });
    const lit = () => page.evaluate(() => document.querySelectorAll('.scroller .tb.lit').length);
    const before = await lit();
    await page.mouse.click(width - 40, faded.y);
    await landed(page);
    const right = await resting(page);
    await page.waitForTimeout(400);
    await page.mouse.click(40, faded.y);
    await landed(page);
    const left = await resting(page);
    const edges = await lit();
    await page.waitForTimeout(400);
    await page.mouse.click(width / 2, faded.y);
    const middle = await lit();
    check(settled(right, faded.i + 1) && settled(left, faded.i) && edges === before && middle === before + 1, `${name}: in Skim the edges turn the page and the middle lights a paragraph`, { right: right.spread, left: left.spread, before, edges, middle });
    await page.evaluate(() => window.spine.command('lens', { lens: 'read' }));
    await ready(page);
  }

  // Every page of the article holds its words whole.
  const cutOff = await page.evaluate(async () => {
    const { reader } = window.spine;
    let hits = 0;
    for (let i = 0; i < reader.spreads; i++) {
      reader.goToSpread(i, { smooth: false, user: false });
      for (const el of reader.article.root.querySelectorAll('.s, .sec-title, .doc-title')) {
        for (const r of el.getClientRects()) {
          if (!r.width || r.right <= 0 || r.left >= innerWidth) continue;
          if (r.left < 8 || r.right > innerWidth - 8 || r.bottom > innerHeight - 8 || r.top < 8) hits++;
        }
      }
    }
    return { pages: reader.spreads, hits };
  });
  check(cutOff.pages > 5 && cutOff.hits === 0, `${name}: no page cuts a line`, cutOff);
}

async function chapters(canvas) {
  const { name, width, height, layout } = canvas;
  const chapter = index => ({
    articleID: 'islands',
    content: {
      meta: { title: 'The Islands', url: 'https://example.org/islands', lang: 'en' },
      html: Array.from({ length: 34 }, (_, i) => `<p>Chapter ${index + 1}, day ${i + 1}: the boat came in with the tide, and the keeper went down to the water to count what it had brought.</p>`).join(''),
    },
    book: {
      bookID: 'islands', bookTitle: 'The Islands', bookMode: 'fiction', footnotes: {},
      chapterId: `ch-${index}`, chapterIndex: index, chapterCount: 3, chapterTitle: `Chapter title ${index + 1}`,
      ...(index > 0 && { prevChapter: { id: `ch-${index - 1}`, title: 'Before', words: 900 } }),
      ...(index < 2 && { nextChapter: { id: `ch-${index + 1}`, title: 'After', words: 900 } }),
    },
    settings,
    access: {},
    layout,
  });
  const { page, errors } = await reader(canvas, { article: chapter(0) });
  const crossing = (delta, how, next) =>
    page.evaluate(
      async ({ delta, how, next, width, y }) => {
        const { reader } = window.spine;
        const { bookTurn } = reader;
        reader.goToSpread(delta > 0 ? reader.spreads - 1 : 0, { smooth: false, user: false });
        await window.wait(200);
        window.__posts.length = 0;
        if (how === 'tap') window.spine.command('turnPage', { delta });
        else {
          let x = delta > 0 ? width - 20 : 20;
          window.finger('touchstart', x, y);
          for (let i = 0; i < 6; i++) {
            await window.frames(1);
            x -= delta * width * 0.08;
            window.finger('touchmove', x, y);
          }
          window.finger('touchend', x, y);
        }
        const asked = window.__posts.filter(p => p.type === 'chapterBoundary').map(p => p.direction).join();
        await window.wait(90);
        const before = bookTurn.progress;
        // The app answers with the chapter, a little later.
        const book = next && { ...next, book: { ...next.book, ...(delta < 0 && { startAtEnd: true }) } };
        if (book) window.spine.command('open', book);
        const during = { active: bookTurn.active, progress: bookTurn.progress, kept: bookTurn.pageSheet.textContent.length > 100 };
        let back = 0;
        let last = during.progress;
        const from = performance.now();
        while (bookTurn.active && performance.now() - from < 4000) {
          back = Math.max(back, last - bookTurn.progress);
          last = bookTurn.progress;
          await window.frames(1);
        }
        await window.wait(60);
        return {
          asked,
          before: +before.toFixed(3),
          during: { ...during, progress: +during.progress.toFixed(3) },
          back,
          chapter: reader.book.chapterIndex,
          spread: reader.spread,
          spreads: reader.spreads,
          idle: !bookTurn.active && +getComputedStyle(bookTurn.stage).opacity < 0.01,
          took: Math.round(performance.now() - from),
        };
      },
      { delta, how, next, width, y: height * 0.7 },
    );

  for (const [how, delta, index] of [['tap', 1, 1], ['flick', 1, 2], ['tap', -1, 1], ['flick', -1, 0]]) {
    const over = await crossing(delta, how, chapter(index));
    check(
      over.asked === (delta > 0 ? 'next' : 'prev') && over.during.active && over.during.kept && over.during.progress >= over.before && over.back < 0.02 && over.chapter === index &&
        over.spread === (delta > 0 ? 0 : over.spreads - 1) && over.idle,
      `${name}: a ${how} past a chapter's ${delta > 0 ? 'last' : 'first'} page turns on into the ${delta > 0 ? 'next' : 'one before'}`,
      over,
    );
  }
  // The app never answers: the page comes back by itself.
  const alone = await crossing(1, 'tap', null);
  check(alone.asked === 'next' && alone.idle && alone.chapter === 0 && alone.took < 3500, `${name}: a chapter that never opens gives the page back`, alone);
  check(errors.length === 0, `${name}: no errors between chapters`, errors);
  await page.context().close();
}

async function still(canvas) {
  const { name, width, height } = canvas;
  const { page } = await reader(canvas, { reducedMotion: 'reduce' });
  await goTo(page, 2);
  const seen = await page.evaluate(
    async ({ width, y }) => {
      const { reader } = window.spine;
      const { bookTurn } = reader;
      const spreads = [];
      let shown = false;
      const look = () => {
        shown ||= bookTurn.stage.classList.contains('active');
      };
      window.spine.command('turnPage', { delta: 1 });
      look();
      spreads.push(reader.spread);
      window.finger('touchstart', width - 20, y);
      for (let i = 1; i <= 6; i++) {
        window.finger('touchmove', width - 20 - i * width * 0.1, y);
        look();
        await window.frames(1);
      }
      window.finger('touchend', width * 0.4 - 20, y);
      look();
      spreads.push(reader.spread);
      window.spine.command('turnPage', { delta: -1 });
      look();
      spreads.push(reader.spread);
      return { spreads, shown, active: bookTurn.active };
    },
    { width, y: height * 0.7 },
  );
  check(seen.spreads.join() === '3,4,3' && !seen.shown && !seen.active, `${name}: with Reduce Motion pages change at once and nothing curls`, seen);
  await page.context().close();
}

/* 6. The screen's edges */

// The page stops short of the status bar and the Dynamic Island, on whichever
// side they are. The band beside it belongs to the page all the same.
const edged = [
  { name: 'Duo, status bar on the right', width: 951, height: 669, layout: { top: 12, bottom: 76, left: 0, right: 84, mode: 'spread', hingeX: 475.5, hingeGap: 60, canvas: 'inner-book' } },
  { name: 'Duo, status bar on the left', width: 951, height: 669, layout: { top: 12, bottom: 76, left: 84, right: 0, mode: 'spread', hingeX: 475.5, hingeGap: 60, canvas: 'inner-book' } },
  { name: 'Duo closed, on its side', width: 678, height: 466, layout: { top: 12, bottom: 76, left: 0, right: 84, mode: 'paged', hingeX: 0, hingeGap: 0, canvas: 'outer' } },
  { name: 'iPhone on its side', width: 874, height: 402, layout: { top: 12, bottom: 76, left: 62, right: 62, mode: 'paged', hingeX: 0, hingeGap: 0, canvas: 'outer' } },
];

async function edges(canvas) {
  const { name, width, height } = canvas;
  const { page, errors } = await reader(canvas);
  const insets = await page.evaluate(() => ({ ...window.spine.reader.insets }));
  for (const dir of [1, -1]) {
    const inset = dir > 0 ? insets.right : insets.left;
    if (!inset) continue;
    const side = dir > 0 ? 'right' : 'left';
    // From the glass's edge, the middle of the band, and just short of the page.
    for (const depth of [3, inset / 2, inset - 4]) {
      const from = dir > 0 ? width - depth : depth;
      const label = `${name}: from ${Math.round(depth)} px in at the ${side}`;

      await goTo(page, 3);
      const drag = await page.evaluate(
        async ({ from, dir, y, across }) => {
          const { bookTurn, scroller } = window.spine.reader;
          window.finger('touchstart', from, y);
          const outside = !scroller.contains(document.elementFromPoint(from, y));
          const trace = [];
          // The first move is past the slop; the page starts from rest there.
          for (let travel = 8; travel <= across; travel += travel < 24 ? 4 : 24) {
            const x = from - dir * travel;
            window.finger('touchmove', x, y);
            const { leaf, frame, progress } = bookTurn;
            let gap = null;
            if (bookTurn.active) {
              // What the finger holds: the page's edge, or the roll coming back.
              const edge = { x: leaf.spine + leaf.side * leaf.width, y: bookTurn.grip };
              const free = frame.mirror[0] * edge.x + frame.mirror[2] * edge.y + frame.mirror[4];
              const held = leaf.reversed ? leaf.spine + leaf.side * frame.middle : free;
              gap = Math.abs(held + window.spine.reader.insets.left - x);
            }
            trace.push({ travel, progress, gap });
            await window.frames(1);
          }
          window.finger('touchend', from - dir * across, y);
          return { outside, trace };
        },
        { from, dir, y: height * 0.5, across: Math.round(width * 0.7) },
      );
      await landed(page);
      const { trace } = drag;
      const first = trace[1].progress;
      const rising = trace.every((at, i) => i < 2 || at.progress > trace[i - 1].progress);
      const last = trace.at(-1);
      check(
        drag.outside && first > 0 && rising && last.gap <= 14 && settled(await resting(page), 3 + dir),
        `${label}, the page lifts at once, comes under the finger and turns`,
        { outside: drag.outside, first: +first.toFixed(4), rising, gap: Math.round(last.gap), spread: (await resting(page)).spread },
      );

      // A short flick that hardly leaves the band.
      await goTo(page, 3);
      const flick = await page.evaluate(
        async ({ from, dir, y }) => {
          const { bookTurn } = window.spine.reader;
          window.finger('touchstart', from, y);
          let x = from;
          const at = [];
          for (let i = 0; i < 4; i++) {
            await window.wait(12);
            x -= dir * 14;
            window.finger('touchmove', x, y);
            at.push(+bookTurn.progress.toFixed(4));
          }
          window.finger('touchend', x, y);
          return at;
        },
        { from, dir, y: height * 0.6 },
      );
      await landed(page);
      check(flick[1] > 0 && flick[3] > flick[1] && settled(await resting(page), 3 + dir), `${label}, a short flick turns the page`, { flick, spread: (await resting(page)).spread });

      // A tap there, and what isn't a turn: a scroll, and a touch that never moves.
      await goTo(page, 3);
      await page.waitForTimeout(400);
      await page.mouse.click(from, height * 0.5);
      await landed(page);
      const tapped = await resting(page);
      await goTo(page, 3);
      const still = await page.evaluate(
        async ({ from, y }) => {
          const { bookTurn } = window.spine.reader;
          window.finger('touchstart', from, y);
          for (let i = 1; i <= 5; i++) window.finger('touchmove', from, y + i * 20);
          const active = bookTurn.active;
          window.finger('touchend', from, y + 100);
          return active;
        },
        { from, y: height * 0.3 },
      );
      check(settled(tapped, 3 + dir) && !still && settled(await resting(page), 3), `${label}, a tap turns the page and a finger moving down doesn't`, { tapped: tapped.spread, still });
    }

    await goTo(page, 3);
    await page.mouse.move(dir > 0 ? width - inset / 2 : inset / 2, height / 2);
    await page.mouse.wheel(dir * 60, 0);
    await page.waitForTimeout(60);
    await landed(page);
    check(settled(await resting(page), 3 + dir), `${name}: a trackpad swipe over the ${side} edge turns the page`, await resting(page));
  }
  check(errors.length === 0, `${name}: no errors at the edges`, errors);
  await page.context().close();
}

/* The photographs */

async function photographs({ name }, page) {
  for (const theme of ['paper', 'white', 'sepia', 'dusk', 'night']) {
    await page.evaluate(theme => window.spine.command('appearance', { theme, size: 19 }), theme);
    await ready(page);
    await goTo(page, 3);
    const turns = [
      ...[0.18, 0.38, 0.58, 0.8].flatMap(p => [['forward', 1, 0.8, 0.17, p], ['back', -1, 0.8, 0.17, p]]),
      ['corner-bottom', 1, 0.96, 0.5, 0.3],
      ['corner-top', 1, 0.04, -0.5, 0.3],
      ['straight', 1, 0.5, 0, 0.3],
      ['last-page', 1, 0.9, 0.6, 0.085],
      ['first-page', -1, 0.9, 0.6, 0.085],
    ];
    for (const [label, direction, grip, tilt, progress] of turns) {
      await page.evaluate(
        async ({ label, direction, grip, tilt, progress }) => {
          const { bookTurn } = window.spine.reader;
          bookTurn.begin({ from: 3, to: 3 + direction, direction, boundary: label.endsWith('-page') });
          bookTurn.grip = bookTurn.leaf.height * grip;
          bookTurn.tilt = tilt;
          bookTurn.render(progress);
          await window.frames(2);
        },
        { label, direction, grip, tilt, progress },
      );
      await page.screenshot({ path: join(out, `${name}-${theme}-${label}-${String(Math.round(progress * 100)).padStart(2, '0')}.png`) });
    }
    await page.evaluate(() => window.spine.reader.bookTurn.hideStage());
  }
}

try {
  await Promise.all(canvases.map(async canvas => {
    const { page, errors } = await reader(canvas);
    await geometry(canvas, page);
    await landing(canvas, page);
    await fingers(canvas, page);
    await turns(canvas, page);
    await photographs(canvas, page);
    await page.evaluate(() => window.spine.command('appearance', { theme: 'paper', size: 19 }));
    await ready(page);
    await rough(canvas, page);
    check(errors.length === 0, `${canvas.name}: no errors on the page`, errors);
    await page.context().close();
    await chapters(canvas);
    await still(canvas);
    await besideBars(canvas);
  }).concat(edged.map(edges)));
} finally {
  await browser.close();
}

console.log(`\n${passed} of ${passed + failures.length} page curl checks passed. Screenshots: ${out}`);
if (failures.length) {
  console.log('\nFailures:');
  for (const failure of failures) console.log(`  - ${failure}`);
  process.exit(1);
}
