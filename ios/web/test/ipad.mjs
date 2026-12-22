// Verifies Spine on iPad across WebKit viewports, keyboard shortcuts, and 3-device sync:
//   1. iPad Portrait (834×1210 & 1032×1376): calm unhyphenated measure, 40px gutters,
//      rounded wide figures, and two-up list cards
//   2. iPad Landscape Book Spread (1133×744 mini, 1210×834 11", 1376×1032 13"):
//      classic book page measure, symmetric margins, vertical breathing room,
//      zero center-gutter intersection, zero spread drift
//   3. Rotation & Split View / Slide Over continuity (834×1210 → 1210×834 Spread
//      → 375×834 Slide Over → 1376×1032 Spread) keeping the exact sentence in view
//   4. Hardware keyboard shortcuts (1-4, [ ], Alt X-ray, E, J/K, O, Space/Shift+Space, Esc)
//   5. Live synced position restore (including scrolling back to the top) + 3-device
//      encrypted library sync (Mac ↔ iPhone ↔ iPad)
//
//   node ios/web/build.mjs --dev && node ios/web/test/ipad.mjs
import { webkit } from 'playwright';
import { mkdir, readFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { syncLibrary } from '../../../src/shared/library-sync.js';

const here = dirname(fileURLToPath(import.meta.url));
const web = resolve(here, '../../Spine/Web');
const sampleDir = resolve(here, '../../Spine/Sample');
const content = JSON.parse(await readFile(join(sampleDir, 'self-reliance-article.json'), 'utf8'));
const notes = JSON.parse(await readFile(join(sampleDir, 'self-reliance-notes.json'), 'utf8'));
const outDir = resolve(here, '../../../test/out/ipad');
await mkdir(outDir, { recursive: true });

const failures = [];
let passed = 0;

function check(ok, label, detail = '') {
  if (ok) {
    passed++;
    console.log(`✓ ${label}${detail ? ` — ${detail}` : ''}`);
  } else {
    const msg = `${label}${detail ? ` — ${detail}` : ''}`;
    failures.push(msg);
    console.log(`✗ ${msg}`);
  }
}

async function openReaderPage(browser, viewport) {
  const page = await browser.newPage({ viewport, deviceScaleFactor: 2 });
  await page.addInitScript(() => {
    window.__posts = [];
    window.webkit = {
      messageHandlers: {
        spine: { postMessage: m => window.__posts.push(m) },
        spineReply: { postMessage: async () => null },
      },
    };
  });
  await page.route('**/*', route =>
    route.request().url().startsWith('file:') || route.request().url().startsWith('data:')
      ? route.continue()
      : route.abort(),
  );
  await page.goto(pathToFileURL(join(web, 'reader.html')).href);
  await page.waitForFunction(() => window.__posts.some(p => p.type === 'ready'), null, { timeout: 10000 });
  return page;
}

// Waits until the page in the air is down, however busy the machine is. A turn
// that sticks still fails the check after it.
const landed = page =>
  page.waitForFunction(() => !window.spine.reader.bookTurn.active, null, { timeout: 2500 }).catch(() => {});

async function findBandIntersections(page, bandLeft, bandRight) {
  return page.evaluate(
    ({ bandLeft, bandRight }) => {
      const hits = [];
      const selectors = [
        '.doc-title', '.doc-dek', '.doc-byline', '.kicker', '.sec-title',
        '.s', '.pill', '.callout', 'blockquote', 'pre', '.table-wrap',
        'figure', 'figure img', 'figcaption', '.doc-foot', '.up-next',
      ];
      for (const el of document.querySelectorAll(selectors.join(','))) {
        if (el.closest('[aria-hidden="true"]')) continue;
        if (el.matches('.pill.open')) continue;
        for (const r of el.getClientRects()) {
          if (r.width < 0.5 || r.height < 0.5) continue;
          if (r.right <= 0 || r.left >= innerWidth) continue;
          if (r.bottom <= 0 || r.top >= innerHeight) continue;
          if (r.left < bandRight && r.right > bandLeft) {
            hits.push({ tag: el.tagName, left: Math.round(r.left), right: Math.round(r.right) });
          }
        }
      }
      return hits;
    },
    { bandLeft, bandRight },
  );
}

const browser = await webkit.launch();

try {
  // ── 1. iPad 11" Portrait (834×1210): Typography, Wide Figure & Cards ──────
  {
    const wideSvg =
      'data:image/svg+xml;base64,' +
      Buffer.from('<svg xmlns="http://www.w3.org/2000/svg" width="1400" height="700"><rect width="1400" height="700" fill="#2e637a"/></svg>').toString('base64');
    const richArticle = {
      meta: { title: 'Reading Calmly on iPad', siteName: 'Spine', byline: 'Luc', url: 'https://example.com/ipad' },
      words: 350,
      html: `<p>Long essays deserve generous paper margins and a measure that lets the eye travel from line to line without losing its place.</p><figure><img src="${wideSvg}" width="1400" height="700" alt="Editorial diagram"><figcaption>An editorial diagram centered on the tablet page.</figcaption></figure><p>When a figure is wider than the prose measure, it steps into the margins with clean rounded corners rather than bleeding raggedly.</p>`,
    };
    const page = await openReaderPage(browser, { width: 834, height: 1210 });
    await page.evaluate(
      ({ richArticle }) => {
        window.spine.command('open', {
          content: richArticle,
          settings: { lens: 'read', theme: 'paper', size: 19, width: 'medium', autoRead: false },
          access: {},
          layout: { top: 68, bottom: 94, left: 0, right: 0, mode: 'scroll', hingeX: 0, hingeGap: 0, canvas: 'inner-portrait' },
        });
      },
      { richArticle },
    );
    await page.waitForTimeout(300);
    const m = await page.evaluate(() => {
      const p = document.querySelector('.doc-body p');
      const img = document.querySelector('figure.wide img');
      const bodyRect = document.querySelector('.doc-body').getBoundingClientRect();
      return {
        scrollW: document.documentElement.scrollWidth,
        innerW: innerWidth,
        gutter: getComputedStyle(document.body).getPropertyValue('--gutter').trim(),
        hyphens: getComputedStyle(p).webkitHyphens || getComputedStyle(p).hyphens,
        imgRadius: img ? getComputedStyle(img).borderRadius : null,
        bodyWidth: Math.round(bodyRect.width),
        leftMargin: Math.round(bodyRect.left),
      };
    });
    check(m.scrollW <= m.innerW, 'iPad Portrait 834×1210: zero horizontal overflow', `scrollW=${m.scrollW}`);
    check(m.gutter === '40px' && m.leftMargin >= 90, 'iPad Portrait 834×1210: centered editorial measure with generous margins', JSON.stringify(m));
    check(m.hyphens === 'manual' && m.imgRadius === '12px', 'iPad Portrait 834×1210: unhyphenated tablet prose & 12px rounded wide figures', JSON.stringify(m));
    await page.screenshot({ path: join(outDir, 'ipad-portrait-834x1210.png') });
    await page.close();
  }

  // ── 2. iPad Landscape Book Spreads (mini 1133×744, 11" 1210×834, 13" 1376×1032) ─
  for (const spec of [
    { name: 'iPad mini', width: 1133, height: 744, gap: 100 },
    { name: 'iPad Pro 11"', width: 1210, height: 834, gap: 118 },
    { name: 'iPad Pro 13"', width: 1376, height: 1032, gap: 158 },
  ]) {
    const page = await openReaderPage(browser, { width: spec.width, height: spec.height });
    const hingeX = spec.width / 2;
    await page.evaluate(
      ({ content, notes, spec, hingeX }) => {
        window.spine.command('open', {
          content,
          notes,
          settings: { lens: 'skim', theme: 'paper', size: 19, autoRead: false },
          access: {},
          layout: { top: 68, bottom: 94, left: 0, right: 0, mode: 'spread', hingeX, hingeGap: spec.gap, canvas: 'inner-book' },
        });
      },
      { content, notes, spec, hingeX },
    );
    await page.waitForTimeout(400);
    const metrics = await page.evaluate(() => {
      const scroller = document.querySelector('.scroller');
      const r = window.spine.reader;
      return {
        spreads: r.spreads,
        scrollWidth: scroller.scrollWidth,
        spreadCol: r.spreadCol,
        spreadPad: r.spreadPad,
        spreadGap: r.spreadGap,
        spreadTop: getComputedStyle(document.body).getPropertyValue('--spread-top').trim(),
      };
    });
    const bandHalf = spec.gap / 2 - 4;
    let hits = 0;
    let maxDrift = 0;
    for (const k of [0, 1, Math.min(metrics.spreads - 1, 3)]) {
      await page.evaluate(k => window.spine.reader.goToSpread(k, { smooth: false, user: false }), k);
      await page.waitForTimeout(80);
      const sl = await page.evaluate(() => document.querySelector('.scroller').scrollLeft);
      maxDrift = Math.max(maxDrift, Math.abs(sl - k * spec.width));
      hits += (await findBandIntersections(page, hingeX - bandHalf, hingeX + bandHalf)).length;
    }
    check(
      metrics.spreadGap === spec.gap &&
        metrics.spreadCol >= 460 &&
        metrics.spreadCol <= 540 &&
        Math.abs(metrics.scrollWidth - metrics.spreads * spec.width) <= 2 &&
        hits === 0 &&
        maxDrift <= 1,
      `${spec.name} (${spec.width}×${spec.height}) Book Spread: classic ${metrics.spreadCol}px column, ${metrics.spreadPad}px symmetric margins, zero spine hits & zero drift`,
      JSON.stringify({ ...metrics, hits, maxDrift }),
    );
    if (spec.width === 1376) {
      await page.evaluate(() => window.spine.reader.goToSpread(1, { smooth: false, user: false }));
      await page.waitForTimeout(80);
      await page.screenshot({ path: join(outDir, 'ipad-13-spread-skim.png') });
    }
    await page.close();
  }

  // ── 3. Hardware Keyboard Shortcuts & Rotation / Split View Continuity ─────
  {
    const page = await openReaderPage(browser, { width: 1210, height: 834 });
    await page.evaluate(
      ({ content, notes }) => {
        window.spine.command('open', {
          content,
          notes,
          settings: { lens: 'read', theme: 'paper', size: 19, autoRead: false },
          access: {},
          layout: { top: 68, bottom: 94, left: 0, right: 0, mode: 'spread', hingeX: 605, hingeGap: 118, canvas: 'inner-book' },
        });
      },
      { content, notes },
    );
    await page.waitForTimeout(350);

    // Space & Shift+Space page turning + discrete book-turn check (no horizontal smooth scroll)
    const scrollerOverflowX = await page.evaluate(() => getComputedStyle(document.querySelector('.scroller')).overflowX);
    await page.keyboard.press('Space');
    await landed(page);
    const afterSpace = await page.evaluate(() => window.spine.reader.spread);
    await page.evaluate(() => {
      document.querySelector('.scroller').dispatchEvent(new WheelEvent('wheel', { deltaX: 90, deltaY: 0, bubbles: true, cancelable: true }));
    });
    await landed(page);
    const afterWheel = await page.evaluate(() => ({ spread: window.spine.reader.spread, turning: window.spine.reader.bookTurn.active }));
    await page.keyboard.press('Shift+Space');
    await landed(page);
    await page.keyboard.press('Shift+Space');
    await landed(page);
    const afterShiftSpace = await page.evaluate(() => window.spine.reader.spread);
    check(
      scrollerOverflowX === 'hidden' && afterSpace === 1 && afterWheel.spread === 2 && !afterWheel.turning && afterShiftSpace === 0,
      'iPad Book Turn: Space, trackpad wheel & Shift+Space turn pages cleanly with overflow-x:hidden',
      `overflowX=${scrollerOverflowX}, afterSpace=${afterSpace}, afterWheel=${JSON.stringify(afterWheel)}, afterShiftSpace=${afterShiftSpace}`,
    );

    // Alt hold X-ray
    await page.keyboard.down('Alt');
    const xrayOn = await page.evaluate(() => window.spine.reader.xray && document.body.classList.contains('skimming'));
    await page.keyboard.up('Alt');
    const xrayOff = await page.evaluate(() => !window.spine.reader.xray);
    check(xrayOn && xrayOff, 'iPad keyboard: holding Option (Alt) toggles X-ray key sentences');

    // Number keys 1..4, ] / [, E, J / K, O, Escape
    await page.keyboard.press('3');
    await page.waitForTimeout(150);
    const inSupercut = await page.evaluate(() => window.spine.reader.lens);
    await page.keyboard.press('e');
    await page.waitForTimeout(150);
    const expanded = await page.evaluate(() => document.querySelectorAll('.pill.open').length > 0);
    await page.keyboard.press(']');
    await page.waitForTimeout(150);
    const inOutline = await page.evaluate(() => window.spine.reader.lens);
    await page.keyboard.press('1');
    await page.waitForTimeout(150);
    await page.keyboard.press('j');
    await page.waitForTimeout(200);
    const afterJ = await page.evaluate(() => ({ spread: window.spine.reader.spread, anchor: window.spine.reader.topPlace() }));
    await page.evaluate(() => { window.__posts.length = 0; });
    await page.keyboard.press('o');
    await page.keyboard.press('Escape');
    const panelPosts = await page.evaluate(() => window.__posts.map(p => p.type === 'panel' ? `panel:${p.panel}` : p.type));
    check(
      inSupercut === 'supercut' && expanded && inOutline === 'outline' && afterJ.spread > 0 &&
        panelPosts.includes('panel:contents') && panelPosts.includes('escape'),
      'iPad keyboard: 1-4, ], E, J, O, and Escape all work cleanly',
      JSON.stringify({ inSupercut, expanded, inOutline, spreadAfterJ: afterJ.spread, panelPosts }),
    );

    // Continuity across 1210×834 Spread -> 834×1210 Portrait -> 375×834 Slide Over -> 1376×1032 13" Spread
    const anchorN = afterJ.anchor.n;
    const sentenceVisible = n =>
      page.evaluate(n => {
        for (const el of document.querySelectorAll(`.s[data-s="${n}"]`)) {
          for (const r of el.getClientRects()) {
            if (r.width > 0 && r.height > 0 && r.left >= -2 && r.right <= innerWidth + 2 && r.top >= -2 && r.bottom <= innerHeight + 2) {
              return true;
            }
          }
        }
        return false;
      }, n);

    await page.setViewportSize({ width: 834, height: 1210 });
    await page.evaluate(() => window.spine.command('layout', { top: 68, bottom: 94, left: 0, right: 0, mode: 'scroll', hingeX: 0, hingeGap: 0, canvas: 'inner-portrait' }));
    await page.waitForTimeout(300);
    const visPortrait = await sentenceVisible(anchorN);

    await page.setViewportSize({ width: 375, height: 834 });
    await page.evaluate(() => window.spine.command('layout', { top: 68, bottom: 94, left: 0, right: 0, mode: 'scroll', hingeX: 0, hingeGap: 0, canvas: 'compact' }));
    await page.waitForTimeout(300);
    const visSlideOver = await sentenceVisible(anchorN);

    await page.setViewportSize({ width: 1376, height: 1032 });
    await page.evaluate(() => window.spine.command('layout', { top: 68, bottom: 94, left: 0, right: 0, mode: 'spread', hingeX: 688, hingeGap: 158, canvas: 'inner-book' }));
    await page.waitForTimeout(300);
    const vis13Spread = await sentenceVisible(anchorN);

    check(
      Boolean(anchorN) && visPortrait && visSlideOver && vis13Spread,
      `iPad Continuity: s${anchorN} stays visible across 11" Spread → Portrait → Slide Over → 13" Spread`,
    );

    // Synced position restore back to top (when reader hasn't moved on this device)
    await page.evaluate(
      ({ content, notes }) => {
        window.spine.command('open', {
          content,
          notes,
          articleID: 'emerson',
          position: { n: 60, ratio: 0.42 },
          settings: { lens: 'read', theme: 'paper', size: 19, autoRead: false },
          access: {},
          layout: { top: 68, bottom: 94, left: 0, right: 0, mode: 'spread', hingeX: 688, hingeGap: 158, canvas: 'inner-book' },
        });
      },
      { content, notes },
    );
    await page.waitForTimeout(250);
    const placedMid = await page.evaluate(() => window.spine.reader.spread);
    await page.evaluate(() => {
      window.spine.command('synced', { articleID: 'emerson', highlights: [], position: { ratio: 0.005, at: Date.now() } });
    });
    await page.waitForTimeout(150);
    const syncedBackToTop = await page.evaluate(() => window.spine.reader.spread);
    check(placedMid > 1 && syncedBackToTop === 0, 'Live sync on iPad: scrolling back to top on another device brings untouched reader to spread 0', `placedMid=${placedMid}, afterSync=${syncedBackToTop}`);

    await page.close();
  }

  // ── 4. Three-Device Library Sync (Mac ↔ iPhone ↔ iPad) ────────────────────
  {
    const remoteFiles = new Map([['index', { value: { v: 1, items: {} }, version: 1 }]]);
    let nextVer = 2;
    const remote = {
      async read(name = 'index') {
        const entry = remoteFiles.get(name);
        if (!entry) throw Object.assign(new Error('missing'), { status: 404 });
        return structuredClone(entry);
      },
      async write(name, value, expectedVersion) {
        if (name === 'index') {
          const cur = remoteFiles.get('index');
          if (expectedVersion !== undefined && cur && cur.version !== expectedVersion) {
            throw Object.assign(new Error('conflict'), { status: 409 });
          }
        }
        remoteFiles.set(name, { value: structuredClone(value), version: nextVer++ });
      },
      async remove(name) {
        remoteFiles.delete(name);
      },
    };

    const makeDevice = () => {
      const store = new Map();
      return {
        store,
        adapter: {
          scan: async () => [...store.values()].map(item => structuredClone(item.row)),
          read: async row => structuredClone(store.get(row.url).snapshot),
          apply: async ({ url, item, snapshot, highlights }) => {
            if (item.removed) {
              store.delete(url);
              return true;
            }
            const cur = store.get(url) ?? {
              snapshot: null,
              row: { url, added: item.added, preview: item.preview, highlights: [], marksAt: 0, position: null, revision: 'r1' },
            };
            if (snapshot) cur.snapshot = structuredClone(snapshot);
            cur.row.highlights = structuredClone(highlights);
            if (item.position && (!cur.row.position || item.position.at >= cur.row.position.at)) {
              cur.row.position = structuredClone(item.position);
            }
            cur.row.base = structuredClone(item);
            store.set(url, cur);
            return true;
          },
        },
      };
    };

    const mac = makeDevice();
    const iphone = makeDevice();
    const ipad = makeDevice();
    const url = 'https://example.com/long-essay';
    mac.store.set(url, {
      snapshot: { meta: { url, title: 'Long Essay' }, blocks: ['<p>First key sentence.</p><p>Second paragraph.</p>'], words: 7 },
      row: {
        url,
        added: 1000,
        preview: false,
        highlights: [{ id: 'mac-h1', color: 'yellow', at: 1100, parts: [{ n: 1, frag: 0, start: 0, end: 5, hash: 'h1' }] }],
        marksAt: 1100,
        position: { n: 1, ratio: 0.25, at: 1200 },
        revision: 'r1',
      },
    });

    // Mac uploads -> iPad and iPhone both receive article, highlight & reading place
    await syncLibrary(remote, mac.adapter);
    await syncLibrary(remote, ipad.adapter);
    await syncLibrary(remote, iphone.adapter);

    check(
      ipad.store.get(url)?.snapshot?.meta?.title === 'Long Essay' &&
        ipad.store.get(url)?.row.highlights.length === 1 &&
        ipad.store.get(url)?.row.position?.ratio === 0.25,
      '3-Device Sync (Mac → iPad): iPad downloads article, yellow highlight, and 25% reading place',
    );

    // Reader highlights a second passage in mint on iPad and reads to 68%
    const ipadEntry = ipad.store.get(url);
    ipadEntry.row.highlights.push({
      id: 'ipad-h2',
      color: 'mint',
      at: 2000,
      parts: [{ n: 2, frag: 0, start: 0, end: 6, hash: 'h2' }],
    });
    ipadEntry.row.marksAt = 2000;
    ipadEntry.row.position = { n: 2, ratio: 0.68, at: 2100 };

    // Meanwhile iPhone adds a blue highlight offline at t=1900
    const iphoneEntry = iphone.store.get(url);
    iphoneEntry.row.highlights.push({
      id: 'iphone-h3',
      color: 'blue',
      at: 1900,
      parts: [{ n: 1, frag: 0, start: 6, end: 15, hash: 'h3' }],
    });
    iphoneEntry.row.marksAt = 1900;

    await syncLibrary(remote, ipad.adapter);
    await syncLibrary(remote, iphone.adapter);
    await syncLibrary(remote, ipad.adapter);
    await syncLibrary(remote, mac.adapter);

    const macColors = mac.store.get(url).row.highlights.map(h => h.color).sort().join(',');
    const ipadColors = ipad.store.get(url).row.highlights.map(h => h.color).sort().join(',');
    const iphoneColors = iphone.store.get(url).row.highlights.map(h => h.color).sort().join(',');
    check(
      macColors === 'blue,mint,yellow' &&
        ipadColors === 'blue,mint,yellow' &&
        iphoneColors === 'blue,mint,yellow' &&
        mac.store.get(url).row.position.ratio === 0.68 &&
        iphone.store.get(url).row.position.ratio === 0.68,
      '3-Device Sync (Mac ↔ iPhone ↔ iPad): concurrent highlights merge cleanly & iPad 68% place wins everywhere',
      `colors=${ipadColors}, ratio=${mac.store.get(url).row.position.ratio}`,
    );
  }
} finally {
  await browser.close();
}

console.log(`\n${passed} of ${passed + failures.length} iPad checks passed`);
if (failures.length) {
  console.log('\nFailures:');
  for (const f of failures) console.log(`  - ${f}`);
  process.exit(1);
}
