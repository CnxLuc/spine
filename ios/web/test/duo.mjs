// Verifies Spine's WebKit reader across every iPhone Duo surface:
//   1. Outer display (466×678 with 84pt lateral rail & 382×678)
//   2. Inner upright portrait (669×951 wide editorial gutters)
//   3. Inner landscape two-page Book Spread (951×669, zero hinge intersection
//      in [455..495], zero drift across spreads, outer-18% tap turn, middle-64%
//      chrome tap, keyboard nav, turnPage command, snap-settle, chapter jump,
//      all four lenses, Skim tap-to-reveal, Supercut pills, Outline callouts,
//      appearance changes)
//   4. Companion Split pane (455×669 continuous scroll)
//   5. Full fold/unfold continuity journey keeping the exact same sentence
//      visible across 382×678 → 951×669 Book Spread → 455×669 Split → 382×678
//   6. Wide-image breakout safety across lateral rails, portraits, and spreads
//   7. The gutter and the page curl's axis dead on the fold, with the bars down
//      either side of the screen, in Display Zoom, and on iPad
//
//   node ios/web/build.mjs --dev && node ios/web/test/duo.mjs
import { webkit } from 'playwright';
import { copyFile, mkdir, readFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const web = resolve(here, '../../Spine/Web');
const sampleDir = resolve(here, '../../Spine/Sample');
const content = JSON.parse(await readFile(join(sampleDir, 'self-reliance-article.json'), 'utf8'));
const notes = JSON.parse(await readFile(join(sampleDir, 'self-reliance-notes.json'), 'utf8'));

const primaryOut =
  process.env.DUO_SHOTS ??
  resolve(here, '../../../test/out/duo');
const extraDirs = (process.env.DUO_EXTRA_SHOTS ?? '')
  .split(':')
  .map(s => s.trim())
  .filter(Boolean);

await mkdir(primaryOut, { recursive: true });
for (const dir of extraDirs) await mkdir(dir, { recursive: true });

async function saveShot(page, name) {
  const dest = join(primaryOut, name);
  await page.screenshot({ path: dest });
  for (const dir of extraDirs) {
    await copyFile(dest, join(dir, name));
  }
}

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
// that sticks still fails the check after it, which looks at where it landed.
const landed = page =>
  page.waitForFunction(() => !window.spine.reader.bookTurn.active, null, { timeout: 2500 }).catch(() => {});

// Inspects every visible text & block rect on screen and returns any rect that
// intersects the vertical band [bandLeft, bandRight].
async function findBandIntersections(page, bandLeft, bandRight) {
  return page.evaluate(
    ({ bandLeft, bandRight }) => {
      const hits = [];
      const selectors = [
        '.doc-title',
        '.doc-dek',
        '.doc-byline',
        '.kicker',
        '.sec-title',
        '.s',
        '.pill',
        '.callout',
        'blockquote',
        'pre',
        '.table-wrap',
        'figure',
        'figure img',
        'figcaption',
        '.doc-foot',
        '.up-next',
      ];
      for (const el of document.querySelectorAll(selectors.join(','))) {
        if (el.closest('[aria-hidden="true"]')) continue;
        if (el.matches('.pill.open')) continue;
        for (const r of el.getClientRects()) {
          if (r.width < 0.5 || r.height < 0.5) continue;
          // Only elements on the currently visible spread/viewport.
          if (r.right <= 0 || r.left >= innerWidth) continue;
          if (r.bottom <= 0 || r.top >= innerHeight) continue;
          if (r.left < bandRight && r.right > bandLeft) {
            hits.push({
              tag: el.tagName,
              cls: el.className,
              text: (el.textContent ?? '').trim().slice(0, 36),
              left: Math.round(r.left * 10) / 10,
              right: Math.round(r.right * 10) / 10,
              top: Math.round(r.top),
              bottom: Math.round(r.bottom),
            });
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
  // ── 1. Outer Display 466×678 with 84pt lateral rail ───────────────────────
  {
    const page = await openReaderPage(browser, { width: 466, height: 678 });
    await page.evaluate(
      ({ content, notes }) => {
        window.spine.command('open', {
          content,
          notes,
          settings: { lens: 'skim', theme: 'paper', size: 19, autoRead: false },
          access: {},
          layout: { top: 20, bottom: 72, left: 0, right: 84, mode: 'scroll', hingeX: 0, hingeGap: 0, canvas: 'outer' },
        });
      },
      { content, notes },
    );
    await page.waitForTimeout(300);
    const metrics = await page.evaluate(() => {
      const doc = document.querySelector('.doc');
      const body = document.querySelector('.doc-body');
      const rect = body.getBoundingClientRect();
      return {
        scrollW: document.documentElement.scrollWidth,
        innerW: window.innerWidth,
        gutter: getComputedStyle(document.body).getPropertyValue('--gutter').trim(),
        docLeft: Math.round(rect.left),
        docRight: Math.round(rect.right),
        hyphens: getComputedStyle(document.querySelector('.doc-body p')).webkitHyphens || getComputedStyle(document.querySelector('.doc-body p')).hyphens,
        canvas: document.body.dataset.canvas,
      };
    });
    const railHits = await findBandIntersections(page, 382, 466);
    check(metrics.scrollW <= metrics.innerW, 'Outer 466×678 (right:84): zero horizontal overflow', `scrollW=${metrics.scrollW}, innerW=${metrics.innerW}`);
    check(metrics.gutter === '18px', 'Outer 466×678 (right:84): compact 18px gutter', `gutter=${metrics.gutter}`);
    check(metrics.docRight <= 382 - 16 && railHits.length === 0, 'Outer 466×678 (right:84): prose clears [382..466] lateral rail', `doc=[${metrics.docLeft}..${metrics.docRight}], railHits=${railHits.length}`);
    await page.close();
  }

  // ── 2. Outer Display 382×678 ──────────────────────────────────────────────
  {
    const page = await openReaderPage(browser, { width: 382, height: 678 });
    await page.evaluate(
      ({ content, notes }) => {
        window.spine.command('open', {
          content,
          notes,
          settings: { lens: 'skim', theme: 'paper', size: 19, autoRead: false },
          access: {},
          layout: { top: 20, bottom: 72, left: 0, right: 0, mode: 'scroll', hingeX: 0, hingeGap: 0, canvas: 'outer' },
        });
      },
      { content, notes },
    );
    await page.waitForTimeout(300);
    const m = await page.evaluate(() => ({
      scrollW: document.documentElement.scrollWidth,
      innerW: window.innerWidth,
      gutter: getComputedStyle(document.body).getPropertyValue('--gutter').trim(),
      titleRight: Math.round(document.querySelector('.doc-title').getBoundingClientRect().right),
      bodyRight: Math.round(document.querySelector('.doc-body').getBoundingClientRect().right),
    }));
    check(m.scrollW <= m.innerW, 'Outer 382×678: zero horizontal overflow', `scrollW=${m.scrollW}, innerW=${m.innerW}`);
    check(m.gutter === '18px', 'Outer 382×678: compact 18px gutter', `gutter=${m.gutter}`);
    check(m.titleRight <= m.bodyRight + 1, 'Outer 382×678: title fits column', `titleRight=${m.titleRight}, bodyRight=${m.bodyRight}`);
    await saveShot(page, 'duo-outer-382x678.png');
    await page.close();
  }

  // ── 3. Inner Upright Portrait 669×951 ─────────────────────────────────────
  {
    const page = await openReaderPage(browser, { width: 669, height: 951 });
    await page.evaluate(
      ({ content, notes }) => {
        window.spine.command('open', {
          content,
          notes,
          settings: { lens: 'skim', theme: 'paper', size: 19, autoRead: false },
          access: {},
          layout: { top: 54, bottom: 78, left: 0, right: 0, mode: 'scroll', hingeX: 0, hingeGap: 0, canvas: 'inner-portrait' },
        });
      },
      { content, notes },
    );
    await page.waitForTimeout(300);
    const m = await page.evaluate(() => {
      const rect = document.querySelector('.doc-body').getBoundingClientRect();
      return {
        scrollW: document.documentElement.scrollWidth,
        innerW: window.innerWidth,
        gutter: getComputedStyle(document.body).getPropertyValue('--gutter').trim(),
        docWidth: Math.round(rect.width),
        left: Math.round(rect.left),
        right: Math.round(rect.right),
      };
    });
    check(m.scrollW <= m.innerW, 'Inner portrait 669×951: zero horizontal overflow', `scrollW=${m.scrollW}`);
    check(m.gutter === '40px' && m.left >= 39 && 669 - m.right >= 39, 'Inner portrait 669×951: wide 40px editorial gutters active', `gutter=${m.gutter}, left=${m.left}, rightMargin=${669 - m.right}`);
    await saveShot(page, 'duo-portrait-669x951.png');
    await page.close();
  }

  // ── 4. Inner Landscape Book Spread 951×669 ────────────────────────────────
  {
    const page = await openReaderPage(browser, { width: 951, height: 669 });
    const spreadLayout = {
      top: 54,
      bottom: 76,
      left: 0,
      right: 0,
      mode: 'spread',
      hingeX: 475.5,
      hingeGap: 60,
      canvas: 'inner-book',
    };
    await page.evaluate(
      ({ content, notes, spreadLayout }) => {
        window.spine.command('open', {
          content,
          notes,
          settings: { lens: 'read', theme: 'paper', size: 19, autoRead: false },
          access: {},
          layout: spreadLayout,
        });
      },
      { content, notes, spreadLayout },
    );
    await page.waitForTimeout(450);

    const initial = await page.evaluate(() => {
      const lastSpread = window.__posts.filter(p => p.type === 'spread').at(-1);
      const scroller = document.querySelector('.scroller');
      const doc = document.querySelector('.doc');
      const cs = getComputedStyle(doc);
      return {
        lastSpread,
        scrollLeft: scroller.scrollLeft,
        scrollWidth: scroller.scrollWidth,
        clientWidth: scroller.clientWidth,
        colCount: cs.columnCount,
        colGap: cs.columnGap,
        dataLayout: document.body.dataset.layout,
        dataCanvas: document.body.dataset.canvas,
      };
    });
    check(
      initial.lastSpread?.active === true && initial.lastSpread.spread === 0 && initial.lastSpread.spreads > 2 && initial.lastSpread.leftPage === 1 && initial.lastSpread.rightPage === 2,
      'Book Spread 951×669: active 2-column spread emitted',
      JSON.stringify(initial.lastSpread),
    );
    check(
      Math.abs(initial.scrollWidth - initial.lastSpread.spreads * 951) <= 2,
      'Book Spread 951×669: exact spreads * W scrollWidth',
      `scrollWidth=${initial.scrollWidth}, expected=${initial.lastSpread.spreads * 951}`,
    );

    // Check zero text bounding boxes intersecting the [455..495] hinge crease band on Spread 0, 1, mid, and last!
    const spreadsToAudit = [0, 1, Math.floor(initial.lastSpread.spreads / 2), initial.lastSpread.spreads - 1];
    let totalHingeHits = 0;
    let maxDrift = 0;
    for (const k of spreadsToAudit) {
      await page.evaluate(k => window.spine.reader.goToSpread(k, { smooth: false, user: false }), k);
      await page.waitForTimeout(80);
      const scrollLeft = await page.evaluate(() => document.querySelector('.scroller').scrollLeft);
      maxDrift = Math.max(maxDrift, Math.abs(scrollLeft - k * 951));
      const hits = await findBandIntersections(page, 455, 495);
      if (hits.length) {
        totalHingeHits += hits.length;
        console.log(`  hinge hits on spread ${k}:`, hits.slice(0, 3));
      }
      if (k === 1) await saveShot(page, 'duo-spread-paper-951x669.png');
    }
    check(totalHingeHits === 0, 'Book Spread 951×669: ZERO text/block rects intersect [455..495] hinge crease band', `checked spreads ${spreadsToAudit.join(', ')}, hits=${totalHingeHits}`);
    check(maxDrift <= 1, 'Book Spread 951×669: zero subpixel scrollLeft drift across spreads', `maxDrift=${maxDrift}px`);

    // Return to spread 0 and verify tap zones!
    await page.evaluate(() => {
      window.spine.command('top');
      window.__posts.length = 0;
    });
    await page.waitForTimeout(150);

    // Right outer 18% tap -> advances to spread 1
    await page.mouse.click(910, 340);
    await landed(page);
    const afterRightTap = await page.evaluate(() => ({
      spread: window.spine.reader.spread,
      scrollLeft: Math.round(document.querySelector('.scroller').scrollLeft),
      spreadPost: window.__posts.filter(p => p.type === 'spread').at(-1),
      titlePost: window.__posts.filter(p => p.type === 'title').at(-1),
      haptic: window.__posts.some(p => p.type === 'haptic' && p.style === 'soft'),
      tapPosted: window.__posts.some(p => p.type === 'tap'),
    }));
    check(
      afterRightTap.spread === 1 && Math.abs(afterRightTap.scrollLeft - 951) <= 2 && afterRightTap.titlePost?.past === true && !afterRightTap.tapPosted,
      'Book Spread: right outer 18% tap turns to spread 1 & sets title.past=true',
      JSON.stringify(afterRightTap),
    );

    // Middle 64% tap -> posts { type: 'tap', y } without turning spread
    await page.evaluate(() => {
      window.__posts.length = 0;
    });
    await page.mouse.click(475, 340);
    await page.waitForTimeout(120);
    const afterMiddleTap = await page.evaluate(() => ({
      spread: window.spine.reader.spread,
      tap: window.__posts.find(p => p.type === 'tap') ?? null,
    }));
    check(
      afterMiddleTap.spread === 1 && afterMiddleTap.tap !== null,
      'Book Spread: middle 64% tap posts { type: "tap" } without turning spread',
      JSON.stringify(afterMiddleTap),
    );

    // Left outer 18% tap -> turns back to spread 0
    await page.evaluate(() => {
      window.__posts.length = 0;
    });
    await page.mouse.click(40, 340);
    await landed(page);
    const afterLeftTap = await page.evaluate(() => ({
      spread: window.spine.reader.spread,
      scrollLeft: Math.round(document.querySelector('.scroller').scrollLeft),
      titlePost: window.__posts.filter(p => p.type === 'title').at(-1),
    }));
    check(
      afterLeftTap.spread === 0 && afterLeftTap.scrollLeft <= 2 && afterLeftTap.titlePost?.past === false,
      'Book Spread: left outer 18% tap turns back to spread 0 & sets title.past=false',
      JSON.stringify(afterLeftTap),
    );

    // turnPage bridge command (verify strictly monotonic spread/title without [1,0,1] flicker!) & keyboard arrows
    await page.evaluate(() => {
      window.__posts.length = 0;
      window.spine.command('turnPage', { delta: 1 });
    });
    await page.waitForTimeout(750);
    const cmdNextCheck = await page.evaluate(() => ({
      spread: window.spine.reader.spread,
      spreadEvents: window.__posts.filter(p => p.type === 'spread').map(p => p.spread),
      titleEvents: window.__posts.filter(p => p.type === 'title').map(p => p.past),
      anchorN: window.spine.reader.liveAnchor?.n ?? null,
      anchorAtTop: window.spine.reader.liveAnchor?.atTop ?? null,
    }));
    await page.keyboard.press('ArrowRight');
    await landed(page);
    const afterKeyRight = await page.evaluate(() => window.spine.reader.spread);
    await page.keyboard.press('ArrowLeft');
    await landed(page);
    const afterKeyLeft = await page.evaluate(() => window.spine.reader.spread);
    check(
      cmdNextCheck.spread === 1 &&
        JSON.stringify(cmdNextCheck.spreadEvents) === '[1]' &&
        JSON.stringify(cmdNextCheck.titleEvents) === '[true]' &&
        cmdNextCheck.anchorAtTop === false &&
        Boolean(cmdNextCheck.anchorN) &&
        afterKeyRight === 2 &&
        afterKeyLeft === 1,
      'Book Spread: turnPage is flicker-free ([1] monotonic, updates liveAnchor) & Arrow keys work',
      JSON.stringify({ ...cmdNextCheck, afterKeyRight, afterKeyLeft }),
    );

    // Programmatic snap-settle on partial drag stall
    await page.evaluate(() => {
      const scroller = document.querySelector('.scroller');
      scroller.scrollTo({ left: Math.round(951 * 1.38), top: 0, behavior: 'instant' });
    });
    await page.waitForTimeout(550);
    const afterSnap = await page.evaluate(() => {
      const scroller = document.querySelector('.scroller');
      return {
        scrollLeft: Math.round(scroller.scrollLeft),
        spread: window.spine.reader.spread,
        rem: Math.round(scroller.scrollLeft % 951),
      };
    });
    check(
      Math.abs(afterSnap.scrollLeft - afterSnap.spread * 951) <= 2,
      'Book Spread: partial mid-spread drag settles cleanly onto exact spread stride',
      JSON.stringify(afterSnap),
    );

    // Chapter jump in spread mode
    let chapterJumpOk = true;
    const chapterDetails = [];
    for (const ch of notes.notes.chapters) {
      const landed = await page.evaluate(title => {
        const { reader } = window.spine;
        const entry = reader.contents().find(c => c.heading === title);
        if (!entry) return { ok: false, reason: 'missing' };
        reader.jump(entry.index);
        const sec = reader.article.sections.find(s => s.index === entry.index);
        const first = [...sec.body.querySelectorAll('.s, .pill')].find(el => el.getClientRects().length);
        const rect = first?.getClientRects()[0];
        const visible = Boolean(rect && rect.left >= 0 && rect.right <= innerWidth && rect.top >= 0 && rect.bottom <= innerHeight);
        return { ok: visible, spread: reader.spread, left: rect ? Math.round(rect.left) : null };
      }, ch.title);
      if (!landed.ok) chapterJumpOk = false;
      chapterDetails.push(`${ch.title.slice(0, 14)}@s${landed.spread}`);
    }
    check(chapterJumpOk, 'Book Spread: chapter jump lands on exact visible chapter spread', chapterDetails.join(', '));

    // All 4 lenses in spread mode + Skim tap-to-reveal + Supercut pill + Outline callout + Dusk theme!
    await page.evaluate(() => window.spine.reader.goToSpread(2, { smooth: false, user: true }));
    await page.waitForTimeout(200);

    // Skim lens in spread mode
    await page.evaluate(() => window.spine.command('lens', { lens: 'skim' }));
    await page.waitForTimeout(300);
    const skimHinge = await findBandIntersections(page, 455, 495);
    await saveShot(page, 'duo-spread-skim-951x669.png');

    // Find a visible faded paragraph (has at least one non-key, non-lead sentence) on current spread and tap it!
    const skimTarget = await page.evaluate(() => {
      const { reader } = window.spine;
      for (const block of reader.article.blocks) {
        if (!block.sentences.some(s => !s.lead && !reader.keys.has(s.id))) continue;
        // Find a visible line inside the safe middle of a page column (avoiding links/footnotes)
        for (const s of block.sentences) {
          if (reader.keys.has(s.id) || s.lead) continue;
          const frag = s.frags[0];
          if (!frag || frag.closest('a, sup.fn')) continue;
          for (const r of frag.getClientRects()) {
            if (r.width > 20 && r.height > 8 && r.left > 40 && r.right < innerWidth - 40 && r.top > 80 && r.bottom < innerHeight - 100) {
              return { x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2), spread: reader.spread };
            }
          }
        }
      }
      return null;
    });
    let skimTapOk = false;
    if (skimTarget) {
      await page.evaluate(() => {
        window.__posts.length = 0;
      });
      await page.mouse.click(skimTarget.x, skimTarget.y);
      await page.waitForTimeout(150);
      const afterSkimTap = await page.evaluate(() => ({
        litCount: document.querySelectorAll('.tb.lit').length,
        spread: window.spine.reader.spread,
        tapPosted: window.__posts.some(p => p.type === 'tap'),
      }));
      skimTapOk = afterSkimTap.litCount >= 1 && afterSkimTap.spread === skimTarget.spread && !afterSkimTap.tapPosted;
    }
    check(skimHinge.length === 0 && skimTapOk, 'Book Spread (Skim lens): zero hinge hits & Skim tap-to-reveal works cleanly', `hingeHits=${skimHinge.length}, tapLit=${skimTapOk}`);

    // Supercut lens in spread mode + pill tap + toggleAll
    await page.evaluate(() => window.spine.command('lens', { lens: 'supercut' }));
    await page.waitForTimeout(300);
    const supercutHinge = await findBandIntersections(page, 455, 495);
    await saveShot(page, 'duo-spread-supercut-951x669.png');
    const supercutCheck = await page.evaluate(() => {
      const pill = [...document.querySelectorAll('.pill')].find(el => {
        const r = el.getClientRects()[0];
        return r && r.left >= 0 && r.right <= innerWidth;
      });
      const spreadsBefore = window.spine.reader.spreads;
      const opened = window.spine.command('toggleAll');
      const spreadsExpanded = window.spine.reader.spreads;
      const folded = window.spine.command('toggleAll');
      const spreadsFolded = window.spine.reader.spreads;
      return { hasPill: Boolean(pill), spreadsBefore, opened, spreadsExpanded, folded, spreadsFolded };
    });
    check(
      supercutHinge.length === 0 && supercutCheck.opened === true && supercutCheck.folded === false && supercutCheck.spreadsExpanded >= supercutCheck.spreadsBefore,
      'Book Spread (Supercut lens): zero hinge hits & toggleAll expands/folds spreads cleanly',
      JSON.stringify(supercutCheck),
    );

    // Outline lens in spread mode + callout open/fold + visible callout card check
    await page.evaluate(() => window.spine.command('lens', { lens: 'outline' }));
    await page.waitForTimeout(350);
    const outlineHinge = await findBandIntersections(page, 455, 495);
    const outlineCheck = await page.evaluate(() => {
      const { reader } = window.spine;
      const spreadsFolded = reader.spreads;
      const visibleCallouts = [...document.querySelectorAll('.sec.foldable:not(.open) .callout')].filter(el => {
        const r = el.getBoundingClientRect();
        return r.width > 120 && r.height > 40 && r.left >= 0 && r.right <= innerWidth && r.top >= 0 && r.bottom <= innerHeight;
      });
      const pairedWithHeading = visibleCallouts.every(el => {
        const heading = el.closest('.sec')?.querySelector('.sec-title');
        if (!heading) return false;
        const hr = heading.getBoundingClientRect();
        const cr = el.getBoundingClientRect();
        return Math.abs(hr.left - cr.left) < 40 && cr.top >= hr.bottom - 2;
      });
      const noShadowBleed = visibleCallouts.every(el => getComputedStyle(el).boxShadow === 'none');
      const sec = reader.article.sections.find(s => s.el.classList.contains('foldable') && !s.el.classList.contains('open'));
      if (!sec) return { ok: false };
      reader.outline.open(sec);
      const openState = sec.el.classList.contains('open');
      const spreadsOpen = reader.spreads;
      reader.outline.fold(sec);
      const closedState = !sec.el.classList.contains('open');
      return {
        ok: openState && closedState && spreadsOpen >= spreadsFolded && visibleCallouts.length >= 2 && pairedWithHeading && noShadowBleed,
        visibleCallouts: visibleCallouts.length,
        pairedWithHeading,
        noShadowBleed,
        spreadsFolded,
        spreadsOpen,
      };
    });
    check(
      outlineHinge.length === 0 && outlineCheck.ok,
      'Book Spread (Outline lens): callout cards visible on page, zero hinge hits & open/fold works',
      JSON.stringify(outlineCheck),
    );
    await saveShot(page, 'duo-spread-outline-951x669.png');

    // Dusk dark theme in Book Spread + verify goToSpread right after appearance() is NOT overridden by rAF!
    await page.evaluate(() => {
      window.spine.command('lens', { lens: 'skim' });
      window.spine.command('appearance', { theme: 'dusk', size: 19 });
      window.spine.reader.goToSpread(1, { smooth: false, user: false });
    });
    await page.waitForTimeout(350);
    const duskState = await page.evaluate(() => ({
      spread: window.spine.reader.spread,
      scrollLeft: Math.round(document.querySelector('.scroller').scrollLeft),
    }));
    const duskHinge = await findBandIntersections(page, 455, 495);
    check(
      duskHinge.length === 0 && duskState.spread === 1 && Math.abs(duskState.scrollLeft - 951) <= 2,
      'Book Spread (Dark Dusk): appearance() + goToSpread(1) stays on Spread 1 & zero hinge hits',
      JSON.stringify({ ...duskState, hingeHits: duskHinge.length }),
    );
    await saveShot(page, 'duo-spread-dusk-951x669.png');

    // Mid-article Read -> Outline -> Read from a right-page chapter in Outline (Ch 3 "Who is the Trustee?")
    await page.evaluate(() => {
      window.spine.command('appearance', { theme: 'paper', size: 19 });
      window.spine.command('lens', { lens: 'read' });
      const ch3 = window.spine.reader.contents().find(c => c.heading.includes('Trustee'));
      window.spine.reader.jump(ch3.index);
    });
    await page.waitForTimeout(200);
    const beforeOutline = await page.evaluate(() => ({
      spread: window.spine.reader.spread,
      sec: window.spine.reader.contents().find(c => c.current)?.index ?? null,
    }));
    await page.evaluate(() => window.spine.command('lens', { lens: 'outline' }));
    await page.waitForTimeout(250);
    await page.evaluate(() => window.spine.command('lens', { lens: 'read' }));
    await page.waitForTimeout(250);
    const afterOutlineReturn = await page.evaluate(() => ({
      spread: window.spine.reader.spread,
      sec: window.spine.reader.contents().find(c => c.current)?.index ?? null,
    }));
    check(
      beforeOutline.sec === afterOutlineReturn.sec && Math.abs(beforeOutline.spread - afterOutlineReturn.spread) <= 1,
      'Book Spread: Read → Outline → Read from right-page Ch 3 stays on Ch 3',
      JSON.stringify({ beforeOutline, afterOutlineReturn }),
    );

    // Re-opening same article re-emits `lenses` & `spread` (dockSignature & spreadSignature reset)
    await page.evaluate(
      ({ content, notes, spreadLayout }) => {
        window.__posts.length = 0;
        window.spine.command('open', {
          content,
          notes,
          settings: { lens: 'skim', theme: 'paper', size: 19, autoRead: false },
          access: {},
          layout: spreadLayout,
        });
      },
      { content, notes, spreadLayout },
    );
    await page.waitForTimeout(200);
    const reopenPosts = await page.evaluate(() => ({
      lenses: window.__posts.some(p => p.type === 'lenses'),
      spread: window.__posts.some(p => p.type === 'spread' && p.active === true && p.spread === 0),
    }));
    check(
      reopenPosts.lenses && reopenPosts.spread,
      'Book Spread: re-opening same article re-emits lenses and spread cleanly',
      JSON.stringify(reopenPosts),
    );

    // ── Physical Book Page-Turn Engine Checks (zero horizontal smooth scroll) ─
    const turnEngineMeta = await page.evaluate(() => {
      const scroller = document.querySelector('.scroller');
      const r = window.spine.reader;
      const bt = r.bookTurn;
      bt.ensureFresh();
      // Where the clones show the next spread's first full sentence on each
      // page, with the leaf down, and where the live article puts it.
      const onPage = (root, left, right) =>
        [...root.querySelectorAll('.s')].find(el => {
          const rect = el.getClientRects()[0];
          return rect && rect.left > left && rect.right < right && rect.top > 60 && rect.bottom < 580;
        });
      bt.begin({ from: 0, to: 1, direction: 1 });
      bt.render(1);
      const clones = { left: onPage(bt.flapSheet, 5, 470), right: onPage(bt.pageSheet, 480, 946) };
      const cloneRects = Object.fromEntries(Object.entries(clones).map(([side, el]) => [side, { n: el.dataset.s, text: el.textContent, rect: el.getClientRects()[0] }]));
      bt.hideStage();
      r.goToSpread(1, { smooth: false, user: false });
      let delta = 0;
      for (const { n, text, rect } of Object.values(cloneRects)) {
        const live = [...r.article.root.querySelectorAll(`.s[data-s="${n}"]`)].find(el => el.textContent === text).getClientRects()[0];
        delta = Math.max(delta, Math.abs(rect.left - live.left), Math.abs(rect.top - live.top));
      }
      r.goToSpread(0, { smooth: false, user: false });
      return {
        overflowX: getComputedStyle(scroller).overflowX,
        lightDocs: document.querySelectorAll('.doc').length,
        stylesReady: bt.stylesReady,
        delta: +delta.toFixed(3),
      };
    });
    check(
      turnEngineMeta.overflowX === 'hidden' &&
        turnEngineMeta.lightDocs === 1 &&
        turnEngineMeta.stylesReady &&
        turnEngineMeta.delta <= 0.5,
      'Book Turn: scroller locks overflow-x:hidden, Shadow DOM isolates clones & both pages land in place to 0px',
      JSON.stringify(turnEngineMeta),
    );

    // Interactive touch drag forward (1:1 tracking around spine -> commits to spread 1)
    const dispatchTouch = async (type, x, y, id = 1) =>
      page.evaluate(
        ({ type, x, y, id }) => {
          const scroller = document.querySelector('.scroller');
          const point = { identifier: id, target: scroller, clientX: x, clientY: y, pageX: x, pageY: y, screenX: x, screenY: y };
          const ev = new Event(type, { bubbles: true, cancelable: true });
          Object.defineProperty(ev, 'touches', { value: type === 'touchend' || type === 'touchcancel' ? [] : [point] });
          Object.defineProperty(ev, 'changedTouches', { value: [point] });
          Object.defineProperty(ev, 'targetTouches', { value: type === 'touchend' || type === 'touchcancel' ? [] : [point] });
          scroller.dispatchEvent(ev);
        },
        { type, x, y, id },
      );

    await page.evaluate(() => {
      window.spine.reader.goToSpread(0, { smooth: false, user: false });
      window.__posts.length = 0;
    });
    await page.waitForTimeout(180);
    await dispatchTouch('touchstart', 840, 340);
    await dispatchTouch('touchmove', 790, 342);
    await dispatchTouch('touchmove', 650, 344);
    // What the curl looks like now: the fold, the paper past it, and how the
    // reverse of the page is turned. A determinant of 1 is a page that reads the
    // right way round; -1 would be its mirror image.
    const curlNow = () =>
      page.evaluate(() => {
        const bt = window.spine.reader.bookTurn;
        const area = clip => {
          const points = [...clip.matchAll(/(-?[\d.]+)px (-?[\d.]+)px/g)].map(m => [+m[1], +m[2]]);
          return Math.abs(points.reduce((sum, [x, y], i) => {
            const [nx, ny] = points[(i + 1) % points.length];
            return sum + x * ny - nx * y;
          }, 0)) / 2;
        };
        const [a, b, c, d] = bt.flapSheet.style.transform.match(/matrix\(([^)]+)\)/)[1].split(',').map(Number);
        const edge = bt.frame.flap.map(p => p.x);
        return {
          active: bt.active,
          state: bt.state,
          direction: bt.direction,
          progress: +bt.progress.toFixed(3),
          slope: +bt.frame.slope.toFixed(3),
          fold: Math.round(bt.leaf.spine + bt.leaf.side * bt.frame.middle),
          flapLeft: Math.round(Math.min(...edge)),
          flap: Math.round(area(bt.flap.style.clipPath)),
          revealed: Math.round(area(bt.page.style.clipPath)),
          turned: +(a * d - b * c).toFixed(4),
          light: +bt.curl.style.opacity,
          shadow: +bt.castStrip.style.opacity,
          rotateY: /rotate/.test(bt.host.shadowRoot.innerHTML),
          scrollLeft: document.querySelector('.scroller').scrollLeft,
          hostActive: bt.stage.classList.contains('active'),
        };
      });
    const midLift = await curlNow();
    await dispatchTouch('touchmove', 520, 344);
    const midDrag = await curlNow();
    await dispatchTouch('touchend', 520, 344);
    await landed(page);
    const afterDragCommit = await page.evaluate(() => ({
      spread: window.spine.reader.spread,
      scrollLeft: Math.round(document.querySelector('.scroller').scrollLeft),
      turnActive: window.spine.reader.bookTurn.active,
      haptic: window.__posts.some(p => p.type === 'haptic' && p.style === 'soft'),
      tap: window.__posts.some(p => p.type === 'tap'),
    }));
    check(
      midLift.progress > 0.2 &&
        midLift.progress < 0.5 &&
        // The page beneath shows through exactly the paper that has lifted, but
        // for the sliver tucked under the fold.
        midLift.flap > 20000 &&
        midLift.revealed >= midLift.flap &&
        midLift.revealed - midLift.flap < 2.2 * 669 * 1.25 &&
        midLift.turned === 1 &&
        midLift.light > 0.9 &&
        midLift.shadow > 0.9 &&
        !midLift.rotateY &&
        midLift.scrollLeft === 0 &&
        midDrag.active &&
        midDrag.state === 'dragging' &&
        midDrag.direction === 1 &&
        midDrag.progress > midLift.progress &&
        midDrag.fold < midLift.fold &&
        midDrag.fold > 475 &&
        // The page's own edge is under the finger.
        Math.abs(midDrag.flapLeft - 520) <= 24 &&
        midDrag.turned === 1 &&
        midDrag.scrollLeft === 0 &&
        midDrag.hostActive &&
        afterDragCommit.spread === 1 &&
        Math.abs(afterDragCommit.scrollLeft - 951) <= 1 &&
        !afterDragCommit.turnActive &&
        afterDragCommit.haptic &&
        !afterDragCommit.tap,
      'Book Turn: a drag curls the page over a moving fold, right-reading and under the finger, without scrolling & commits',
      JSON.stringify({ midLift, midDrag, afterDragCommit }),
    );

    // Gentle short drag released early cancels cleanly back to spread 1
    await dispatchTouch('touchstart', 800, 340);
    await page.waitForTimeout(60);
    await dispatchTouch('touchmove', 740, 340);
    await page.waitForTimeout(120);
    await dispatchTouch('touchend', 740, 340);
    await landed(page);
    const afterDragCancel = await page.evaluate(() => ({
      spread: window.spine.reader.spread,
      scrollLeft: Math.round(document.querySelector('.scroller').scrollLeft),
      turnActive: window.spine.reader.bookTurn.active,
    }));
    check(
      afterDragCancel.spread === 1 && Math.abs(afterDragCancel.scrollLeft - 951) <= 1 && !afterDragCancel.turnActive,
      'Book Turn: gentle partial drag cancels smoothly back onto current spread',
      JSON.stringify(afterDragCancel),
    );

    // Brisk short flick left-to-right commits backward page turn (1 -> 0)
    await dispatchTouch('touchstart', 200, 340);
    await page.waitForTimeout(20);
    await dispatchTouch('touchmove', 275, 340);
    await dispatchTouch('touchend', 275, 340);
    await landed(page);
    const afterBackFlick = await page.evaluate(() => ({
      spread: window.spine.reader.spread,
      scrollLeft: Math.round(document.querySelector('.scroller').scrollLeft),
      turnActive: window.spine.reader.bookTurn.active,
    }));
    check(
      afterBackFlick.spread === 0 && afterBackFlick.scrollLeft <= 1 && !afterBackFlick.turnActive,
      'Book Turn: brisk backward flick commits smoothly back to spread 0',
      JSON.stringify(afterBackFlick),
    );

    // Boundary cover-peek at spread 0 (dragging left-to-right resists and springs flat)
    await page.evaluate(() => {
      window.__posts.length = 0;
    });
    await dispatchTouch('touchstart', 180, 340);
    await dispatchTouch('touchmove', 190, 340);
    await dispatchTouch('touchmove', 360, 340);
    const boundaryMid = await page.evaluate(() => {
      const bt = window.spine.reader.bookTurn;
      return {
        active: bt.active,
        boundary: bt.boundary,
        progress: +bt.progress.toFixed(3),
        // Bare paper beneath and on the reverse: there is no page there.
        blank: bt.blank.style.clipPath === bt.cast.style.clipPath && bt.blank.classList.contains('boundary'),
        page: bt.page.style.clipPath !== 'polygon(0px 0px, 0px 0px, 0px 0px)',
      };
    });
    await dispatchTouch('touchend', 360, 340);
    await landed(page);
    const boundaryEnd = await page.evaluate(() => ({
      spread: window.spine.reader.spread,
      turnActive: window.spine.reader.bookTurn.active,
      lightHaptic: window.__posts.some(p => p.type === 'haptic' && p.style === 'light'),
    }));
    check(
      boundaryMid.active &&
        boundaryMid.boundary &&
        boundaryMid.progress > 0.03 &&
        boundaryMid.progress <= 0.115 &&
        boundaryMid.blank &&
        !boundaryMid.page &&
        boundaryEnd.spread === 0 &&
        !boundaryEnd.turnActive &&
        boundaryEnd.lightHaptic,
      'Book Turn: boundary drag at spread 0 peeks endpaper with resistance & springs back',
      JSON.stringify({ boundaryMid, boundaryEnd }),
    );

    // Rapid chained page turns (second turnPage fires mid-animation and chains cleanly 0 -> 1 -> 2)
    await page.evaluate(() => window.spine.command('turnPage', { delta: 1 }));
    await page.waitForTimeout(80);
    const midFirstTurn = await page.evaluate(() => window.spine.reader.bookTurn.active);
    await page.evaluate(() => window.spine.command('turnPage', { delta: 1 }));
    await landed(page);
    const afterRapidChain = await page.evaluate(midFirstTurn => ({
      midFirstTurn,
      spread: window.spine.reader.spread,
      scrollLeft: Math.round(document.querySelector('.scroller').scrollLeft),
      turnActive: window.spine.reader.bookTurn.active,
    }), midFirstTurn);
    check(
      afterRapidChain.midFirstTurn &&
        afterRapidChain.spread === 2 &&
        Math.abs(afterRapidChain.scrollLeft - 1902) <= 2 &&
        !afterRapidChain.turnActive,
      'Book Turn: rapid consecutive turnPage calls chain cleanly without dropping or sticking',
      JSON.stringify(afterRapidChain),
    );

    // Discrete trackpad / wheel scroll turns exactly ONE page per gesture (no smooth horizontal glide!)
    await page.evaluate(() => {
      const scroller = document.querySelector('.scroller');
      scroller.dispatchEvent(new WheelEvent('wheel', { deltaX: 75, deltaY: 0, bubbles: true, cancelable: true }));
      // Trailing inertia event during cooldown must be absorbed
      scroller.dispatchEvent(new WheelEvent('wheel', { deltaX: 65, deltaY: 0, bubbles: true, cancelable: true }));
    });
    await landed(page);
    const afterWheelFwd = await page.evaluate(() => ({
      spread: window.spine.reader.spread,
      scrollLeft: Math.round(document.querySelector('.scroller').scrollLeft),
      turnActive: window.spine.reader.bookTurn.active,
    }));
    await page.evaluate(() => {
      const scroller = document.querySelector('.scroller');
      scroller.dispatchEvent(new WheelEvent('wheel', { deltaX: 0, deltaY: -80, bubbles: true, cancelable: true }));
    });
    await landed(page);
    const afterWheelBack = await page.evaluate(() => ({
      spread: window.spine.reader.spread,
      scrollLeft: Math.round(document.querySelector('.scroller').scrollLeft),
      turnActive: window.spine.reader.bookTurn.active,
    }));
    check(
      afterWheelFwd.spread === 3 &&
        Math.abs(afterWheelFwd.scrollLeft - 2853) <= 2 &&
        !afterWheelFwd.turnActive &&
        afterWheelBack.spread === 2 &&
        Math.abs(afterWheelBack.scrollLeft - 1902) <= 2 &&
        !afterWheelBack.turnActive,
      'Book Turn: horizontal & vertical wheel gestures turn exactly one discrete spread per gesture',
      JSON.stringify({ afterWheelFwd, afterWheelBack }),
    );

    // Leaving spread mode releases Shadow DOM clones cleanly
    await page.evaluate(() => {
      window.spine.command('layout', { top: 54, bottom: 76, left: 0, right: 0, mode: 'scroll', hingeX: 0, hingeGap: 0, canvas: 'inner-book' });
    });
    await page.waitForTimeout(150);
    const afterLeaveSpread = await page.evaluate(() => ({
      hasClones: window.spine.reader.bookTurn.hasClones,
      active: window.spine.reader.bookTurn.active,
    }));
    check(
      !afterLeaveSpread.hasClones && !afterLeaveSpread.active,
      'Book Turn: leaving spread mode frees mirror clones cleanly',
      JSON.stringify(afterLeaveSpread),
    );

    await page.close();
  }

  // ── 5. Companion Split Pane 455×669 ───────────────────────────────────────
  {
    const page = await openReaderPage(browser, { width: 455, height: 669 });
    await page.evaluate(
      ({ content, notes }) => {
        window.spine.command('open', {
          content,
          notes,
          settings: { lens: 'skim', theme: 'paper', size: 19, autoRead: false },
          access: {},
          layout: { top: 54, bottom: 76, left: 0, right: 0, mode: 'scroll', hingeX: 0, hingeGap: 0, canvas: 'split-pane' },
        });
      },
      { content, notes },
    );
    await page.waitForTimeout(300);
    const m = await page.evaluate(() => ({
      scrollW: document.documentElement.scrollWidth,
      innerW: window.innerWidth,
      gutter: getComputedStyle(document.body).getPropertyValue('--gutter').trim(),
      titleFont: Math.round(parseFloat(getComputedStyle(document.querySelector('.doc-title')).fontSize)),
      titleRight: Math.round(document.querySelector('.doc-title').getBoundingClientRect().right),
      bodyRight: Math.round(document.querySelector('.doc-body').getBoundingClientRect().right),
    }));
    check(m.scrollW <= m.innerW, 'Companion Split 455×669: zero horizontal overflow', `scrollW=${m.scrollW}`);
    check(m.gutter === '18px' && m.titleRight <= m.bodyRight + 1, 'Companion Split 455×669: poised 18px gutter & title fits cleanly', JSON.stringify(m));
    await saveShot(page, 'duo-split-pane-455x669.png');
    await page.close();
  }

  // ── 6. Full Fold/Unfold Continuity Journey ────────────────────────────────
  {
    const page = await openReaderPage(browser, { width: 382, height: 678 });
    await page.evaluate(
      ({ content, notes }) => {
        window.spine.command('open', {
          content,
          notes,
          settings: { lens: 'read', theme: 'paper', size: 19, autoRead: false },
          access: {},
          layout: { top: 20, bottom: 72, left: 0, right: 0, mode: 'scroll', hingeX: 0, hingeGap: 0, canvas: 'outer' },
        });
      },
      { content, notes },
    );
    await page.waitForTimeout(350);

    // Scroll to ~45% down on outer 382×678 and let it rest
    await page.evaluate(() => {
      const max = document.scrollingElement.scrollHeight - innerHeight;
      window.scrollTo({ top: Math.round(max * 0.45), behavior: 'instant' });
    });
    await page.waitForTimeout(350);

    const startPlace = await page.evaluate(() => {
      const place = window.spine.reader.topPlace();
      const el = place.n ? document.querySelector(`.s[data-s="${place.n}"]`) : null;
      return { n: place.n, text: el?.textContent?.slice(0, 48) ?? '' };
    });
    check(Boolean(startPlace.n), 'Continuity: captured anchor sentence at middle of outer 382×678', `s${startPlace.n} “${startPlace.text}”`);

    const isSentenceVisible = async n =>
      page.evaluate(n => {
        const frags = [...document.querySelectorAll(`.s[data-s="${n}"]`)];
        for (const f of frags) {
          for (const r of f.getClientRects()) {
            if (r.width > 0 && r.height > 0 && r.left >= -2 && r.right <= innerWidth + 2 && r.top >= -2 && r.bottom <= innerHeight + 2) {
              return { visible: true, left: Math.round(r.left), top: Math.round(r.top), spread: window.spine.reader.spread, mode: window.spine.reader.layout.mode };
            }
          }
        }
        return { visible: false, spread: window.spine.reader.spread, mode: window.spine.reader.layout.mode };
      }, n);

    // Transition 1: Outer 382×678 -> Unfolded 951×669 Book Spread
    await page.evaluate(() => {
      window.__posts.length = 0;
    });
    await page.setViewportSize({ width: 951, height: 669 });
    await page.evaluate(() => {
      window.spine.command('layout', { top: 54, bottom: 76, left: 0, right: 0, mode: 'spread', hingeX: 475.5, hingeGap: 60, canvas: 'inner-book' });
    });
    await page.waitForTimeout(350);
    const step1 = await isSentenceVisible(startPlace.n);
    const step1Reflow = await page.evaluate(() => window.__posts.filter(p => p.type === 'reflow').map(p => p.active));
    check(
      step1.visible && step1Reflow.includes(true) && step1Reflow.at(-1) === false,
      `Continuity 1 (382×678 → 951×669 Spread): s${startPlace.n} stays visible & reflow bracketed`,
      `pos=${JSON.stringify(step1)}, reflow=${JSON.stringify(step1Reflow)}`,
    );

    // Transition 2: 951×669 Book Spread -> 455×669 Companion Split scroll
    await page.evaluate(() => {
      window.__posts.length = 0;
    });
    await page.setViewportSize({ width: 455, height: 669 });
    await page.evaluate(() => {
      window.spine.command('layout', { top: 54, bottom: 76, left: 0, right: 0, mode: 'scroll', hingeX: 0, hingeGap: 0, canvas: 'split-pane' });
    });
    await page.waitForTimeout(350);
    const step2 = await isSentenceVisible(startPlace.n);
    const step2Reflow = await page.evaluate(() => window.__posts.filter(p => p.type === 'reflow').map(p => p.active));
    check(
      step2.visible && step2Reflow.includes(true) && step2Reflow.at(-1) === false,
      `Continuity 2 (951×669 Spread → 455×669 Split): s${startPlace.n} stays visible & reflow bracketed`,
      `pos=${JSON.stringify(step2)}, reflow=${JSON.stringify(step2Reflow)}`,
    );

    // Transition 3: 455×669 Companion Split -> Fold back to 382×678 Outer
    await page.evaluate(() => {
      window.__posts.length = 0;
    });
    await page.setViewportSize({ width: 382, height: 678 });
    await page.evaluate(() => {
      window.spine.command('layout', { top: 20, bottom: 72, left: 0, right: 0, mode: 'scroll', hingeX: 0, hingeGap: 0, canvas: 'outer' });
    });
    await page.waitForTimeout(350);
    const step3 = await isSentenceVisible(startPlace.n);
    const step3Reflow = await page.evaluate(() => window.__posts.filter(p => p.type === 'reflow').map(p => p.active));
    check(
      step3.visible && step3Reflow.includes(true) && step3Reflow.at(-1) === false,
      `Continuity 3 (455×669 Split → 382×678 Outer): s${startPlace.n} stays visible & reflow bracketed`,
      `pos=${JSON.stringify(step3)}, reflow=${JSON.stringify(step3Reflow)}`,
    );

    // Transition 4: Unfold to Book Spread, turn forward 2 spreads, fold back to 382×678
    await page.setViewportSize({ width: 951, height: 669 });
    await page.evaluate(() => {
      window.spine.command('layout', { top: 54, bottom: 76, left: 0, right: 0, mode: 'spread', hingeX: 475.5, hingeGap: 60, canvas: 'inner-book' });
    });
    await page.waitForTimeout(300);
    await page.evaluate(() => {
      const r = window.spine.reader;
      r.goToSpread(Math.min(r.spreads - 1, r.spread + 2), { smooth: false, user: true });
    });
    await page.waitForTimeout(250);
    const turnedPlace = await page.evaluate(() => window.spine.reader.topPlace());
    await page.setViewportSize({ width: 382, height: 678 });
    await page.evaluate(() => {
      window.spine.command('layout', { top: 20, bottom: 72, left: 0, right: 0, mode: 'scroll', hingeX: 0, hingeGap: 0, canvas: 'outer' });
    });
    await page.waitForTimeout(350);
    const step4 = await isSentenceVisible(turnedPlace.n);
    check(
      Boolean(turnedPlace.n) && step4.visible,
      `Continuity 4 (turn +2 spreads → fold to 382×678): new s${turnedPlace.n} stays visible`,
      JSON.stringify(step4),
    );
    await page.close();
  }

  // ── 7. Wide Figure Breakout Safety across Lateral Rail, Portrait & Spread ─
  {
    const wideSvg =
      'data:image/svg+xml;base64,' +
      Buffer.from('<svg xmlns="http://www.w3.org/2000/svg" width="1200" height="600"><rect width="1200" height="600" fill="#2e637a"/></svg>').toString('base64');
    const imgArticle = {
      meta: { title: 'Wide Figure Craft', siteName: 'Spine Test', byline: 'Test Author', url: 'https://example.com/wide' },
      words: 120,
      html: `<p>Opening paragraph before a wide landscape photograph that tests breakout geometry across every Duo surface.</p><figure><img src="${wideSvg}" width="1200" height="600" alt="Wide diagram"><figcaption>A wide editorial diagram.</figcaption></figure><p>Closing paragraph following the wide landscape photograph so multi-column flow has trailing prose.</p>`,
    };
    const page = await openReaderPage(browser, { width: 466, height: 678 });
    await page.evaluate(
      ({ imgArticle }) => {
        window.spine.command('open', {
          content: imgArticle,
          settings: { lens: 'read', theme: 'paper', size: 19, autoRead: false },
          access: {},
          layout: { top: 20, bottom: 72, left: 0, right: 84, mode: 'scroll', hingeX: 0, hingeGap: 0, canvas: 'outer' },
        });
      },
      { imgArticle },
    );
    await page.waitForTimeout(250);
    const outerFig = await page.evaluate(() => {
      const fig = document.querySelector('figure');
      const r = fig.getBoundingClientRect();
      return { wide: fig.classList.contains('wide'), left: Math.round(r.left), right: Math.round(r.right), scrollW: document.documentElement.scrollWidth, innerW: innerWidth };
    });
    check(
      outerFig.wide && outerFig.left >= 0 && outerFig.right <= 382 && outerFig.scrollW <= outerFig.innerW,
      'Wide figure on Outer 466×678 (right:84): breaks to [0..382], never enters lateral rail or overflows',
      JSON.stringify(outerFig),
    );

    // Unfold to 951×669 Book Spread: figure.wide must clear [455..495] hinge!
    await page.setViewportSize({ width: 951, height: 669 });
    await page.evaluate(() => {
      window.spine.command('layout', { top: 54, bottom: 76, left: 0, right: 0, mode: 'spread', hingeX: 475.5, hingeGap: 60, canvas: 'inner-book' });
    });
    await page.waitForTimeout(300);
    const spreadFig = await page.evaluate(() => {
      const fig = document.querySelector('figure');
      const r = fig.getBoundingClientRect();
      return { wide: fig.classList.contains('wide'), left: Math.round(r.left), right: Math.round(r.right), bottom: Math.round(r.bottom) };
    });
    const figHinge = await findBandIntersections(page, 455, 495);
    check(
      !spreadFig.wide && figHinge.length === 0,
      'Wide figure on Book Spread 951×669: constrained to single page column, zero hinge overlap',
      JSON.stringify(spreadFig),
    );
    await page.close();
  }

  // ── 8. Short 1-Spread Finish & Back-Matter Expansion in Outline + Spread ──
  {
    const shortArticle = {
      meta: { title: 'A Brief Note', siteName: 'Spine Test', byline: 'Essayist', url: 'https://example.com/brief' },
      words: 42,
      html: '<p>A concise single-paragraph note designed to fit comfortably on a single spread so we verify finishing semantics, clean footer borders, and zero extra ghost spreads.</p>',
    };
    const page = await openReaderPage(browser, { width: 951, height: 669 });
    const spreadLayout = { top: 54, bottom: 76, left: 0, right: 0, mode: 'spread', hingeX: 475.5, hingeGap: 60, canvas: 'inner-book' };
    await page.evaluate(
      ({ shortArticle, spreadLayout }) => {
        window.__posts.length = 0;
        window.spine.command('open', {
          content: shortArticle,
          settings: { lens: 'read', theme: 'paper', size: 19, autoRead: false },
          access: {},
          layout: spreadLayout,
        });
        window.spine.command('upNext', { title: 'Next Essay', source: 'example.com', minutes: 8 });
      },
      { shortArticle, spreadLayout },
    );
    await page.waitForTimeout(200);
    const shortState = await page.evaluate(() => {
      const meter = window.__posts.filter(p => p.type === 'meter').at(-1);
      const spread = window.__posts.filter(p => p.type === 'spread').at(-1);
      const upNextShadow = getComputedStyle(document.querySelector('.up-next')).boxShadow;
      return { meter, spread, upNextShadow };
    });
    check(
      shortState.spread?.spreads === 1 && shortState.meter?.finished === true && shortState.meter?.fraction === 1 && shortState.upNextShadow === 'none',
      'Short 1-spread article: finishes cleanly (finished=true, fraction=1) & card uses border (no shadow bleed)',
      JSON.stringify(shortState),
    );

    // Preview 1-spread article must NOT mark finished
    await page.evaluate(
      ({ shortArticle, spreadLayout }) => {
        window.__posts.length = 0;
        window.spine.command('open', {
          content: { ...shortArticle, meta: { ...shortArticle.meta, preview: true } },
          settings: { lens: 'read', theme: 'paper', size: 19, autoRead: false },
          access: {},
          layout: spreadLayout,
        });
      },
      { shortArticle, spreadLayout },
    );
    await page.waitForTimeout(200);
    const previewState = await page.evaluate(() => window.__posts.filter(p => p.type === 'meter').at(-1));
    check(
      previewState?.finished === false,
      'Short 1-spread preview article: stays finished=false',
      JSON.stringify(previewState),
    );

    // Back-matter expand in Outline + Book Spread updates spreads & snap-rail so turnPage enters notes!
    const notesItems = Array.from(
      { length: 28 },
      (_, i) => `<li>Footnote ${i + 1}: Extended archival commentary and citation details explaining the historical context in full prose across multiple lines.</li>`,
    ).join('');
    const bmArticle = {
      meta: { title: 'Annotated Piece', siteName: 'Spine Test', byline: 'Scholar', url: 'https://example.com/notes' },
      words: 700,
      html: `<h2>Opening</h2><p>The main argument opens clearly with a concise statement of principle. Supporting context fills out the paragraph cleanly.</p><h2>Notes</h2><ol>${notesItems}</ol>`,
    };
    const bmNotes = {
      notes: {
        keySentences: ['s1'],
        collapseFolds: [],
        sections: { 0: 'A brief summary of the opening argument.' },
      },
    };
    await page.evaluate(
      ({ bmArticle, bmNotes, spreadLayout }) => {
        window.spine.command('open', {
          content: bmArticle,
          settings: { lens: 'read', theme: 'paper', size: 19, autoRead: false },
          access: {},
          layout: spreadLayout,
        });
        window.spine.reader.applyNotes(bmNotes.notes, { settled: true });
        window.spine.command('lens', { lens: 'outline' });
      },
      { bmArticle, bmNotes, spreadLayout },
    );
    await page.waitForTimeout(300);
    const bmBefore = await page.evaluate(() => ({
      spreads: window.spine.reader.spreads,
      snaps: document.querySelectorAll('.spread-snap').length,
      open: Boolean(document.querySelector('.back-matter.open')),
    }));
    await page.click('.back-matter .sec-title');
    await page.waitForTimeout(250);
    await page.evaluate(() => window.spine.command('turnPage', { delta: 1 }));
    await page.waitForTimeout(500);
    const bmAfter = await page.evaluate(() => ({
      spreads: window.spine.reader.spreads,
      snaps: document.querySelectorAll('.spread-snap').length,
      open: Boolean(document.querySelector('.back-matter.open')),
      spread: window.spine.reader.spread,
    }));
    check(
      !bmBefore.open && bmBefore.spreads === 1 && bmAfter.open && bmAfter.spreads > 1 && bmAfter.snaps === bmAfter.spreads && bmAfter.spread === 1,
      'Outline + Book Spread: expanding .back-matter updates spreads/snap-rail and turnPage enters notes',
      JSON.stringify({ bmBefore, bmAfter }),
    );

    // Wide <pre> horizontal scroll inside Book Spread must NOT hijack into a page turn
    const codeArticle = {
      meta: { title: 'Code Block Safety', siteName: 'Spine Test', byline: 'Engineer', url: 'https://example.com/code' },
      words: 120,
      html: `<p>Intro sentence before an overflowing code sample inside a two-page book spread.</p><pre><code>const veryLongUnbrokenLineOfCode = "abcdefghijklmnopqrstuvwxyz0123456789_abcdefghijklmnopqrstuvwxyz0123456789_abcdefghijklmnopqrstuvwxyz0123456789";</code></pre><p>${'Following prose paragraph to push across multiple pages cleanly. '.repeat(60)}</p>`,
    };
    await page.evaluate(
      ({ codeArticle, spreadLayout }) => {
        window.spine.command('open', {
          content: codeArticle,
          settings: { lens: 'read', theme: 'paper', size: 19, autoRead: false },
          access: {},
          layout: spreadLayout,
        });
      },
      { codeArticle, spreadLayout },
    );
    await page.waitForTimeout(250);
    const preGuard = await page.evaluate(() => {
      const pre = document.querySelector('pre');
      const scroller = document.querySelector('.scroller');
      const overflow = pre.scrollWidth - pre.clientWidth;
      const rect = pre.getBoundingClientRect();
      const mk = (type, x, y) => {
        const pt = { identifier: 9, target: pre, clientX: x, clientY: y, pageX: x, pageY: y, screenX: x, screenY: y };
        const ev = new Event(type, { bubbles: true, cancelable: true });
        Object.defineProperty(ev, 'touches', { value: type === 'touchend' ? [] : [pt] });
        Object.defineProperty(ev, 'changedTouches', { value: [pt] });
        Object.defineProperty(ev, 'targetTouches', { value: type === 'touchend' ? [] : [pt] });
        pre.dispatchEvent(ev);
      };
      mk('touchstart', rect.left + 120, rect.top + 20);
      mk('touchmove', rect.left + 40, rect.top + 20);
      const turnedWhileInPre = window.spine.reader.bookTurn.active;
      mk('touchend', rect.left + 40, rect.top + 20);
      return { overflow, turnedWhileInPre, spread: window.spine.reader.spread, scrollerOverflowX: getComputedStyle(scroller).overflowX };
    });
    check(
      preGuard.overflow > 20 && !preGuard.turnedWhileInPre && preGuard.spread === 0 && preGuard.scrollerOverflowX === 'hidden',
      'Book Turn: horizontal drag inside overflowing <pre> scrolls code block without turning page',
      JSON.stringify(preGuard),
    );

    await page.close();
  }

  // ── 7. The spine lies on the fold, whatever stands beside the pages ───────
  {
    // The middle of the gap between the two columns of words on screen, and
    // the line a turning page bends from.
    const spineOf = (page, spread) =>
      page.evaluate(async spread => {
        const { reader } = window.spine;
        const { bookTurn } = reader;
        reader.goToSpread(spread, { smooth: false, user: false });
        await new Promise(done => setTimeout(done, 60));
        const rects = [...document.querySelectorAll('.doc-body p')]
          .flatMap(p => [...p.getClientRects()])
          .filter(r => r.width > 200 && r.right > 0 && r.left < innerWidth);
        const lefts = [...new Set(rects.map(r => r.left))].sort((a, b) => a - b);
        const box = reader.scroller.getBoundingClientRect();
        const [left, right] = lefts.filter(x => x >= box.left && x < box.right);
        const column = rects.find(r => r.left === left).width;
        bookTurn.begin({ from: spread, to: spread + 1, direction: 1 });
        const axis = bookTurn.stage.getBoundingClientRect().left + bookTurn.leaf.spine;
        bookTurn.hideStage();
        return { gutter: (left + column + right) / 2, axis, outer: [left, innerWidth - right - column] };
      }, spread);
    const screens = [
      { name: 'Duo 951×669', width: 951, height: 669, gap: 60, rails: [[0, 0], [0, 84], [84, 0], [10, 31]] },
      { name: 'Duo Display Zoom 890×626', width: 890, height: 626, gap: 60, rails: [[0, 0], [0, 84], [84, 0]] },
      { name: 'iPad mini 1133×744', width: 1133, height: 744, gap: 96, rails: [[0, 0]] },
      { name: 'iPad 11″ 1210×834', width: 1210, height: 834, gap: 118, rails: [[0, 0]] },
      { name: 'iPad 13″ 1376×1032', width: 1376, height: 1032, gap: 158, rails: [[0, 0]] },
    ];
    await Promise.all(screens.map(async ({ name, width, height, gap, rails }) => {
      const page = await openReaderPage(browser, { width, height });
      const fold = width / 2;
      const layout = (left, right) => ({ top: 54, bottom: 76, left, right, mode: 'spread', hingeX: fold, hingeGap: gap, canvas: 'inner-book' });
      await page.evaluate(
        ({ content, notes, layout }) =>
          window.spine.command('open', { content, notes, settings: { lens: 'read', theme: 'paper', size: 19, autoRead: false }, access: {}, layout }),
        { content, notes, layout: layout(...rails[0]) },
      );
      await page.waitForFunction(() => window.spine.reader.bookTurn.stylesReady && window.spine.reader.spreads > 3);
      for (const [left, right] of rails) {
        // As when the phone is turned round, or the bars come and go: live, on an open article.
        await page.evaluate(layout => window.spine.command('layout', layout), layout(left, right));
        await page.waitForTimeout(200);
        const spines = [];
        for (const spread of [0, 1, 2]) spines.push(await spineOf(page, spread));
        check(
          spines.every(s => Math.abs(s.gutter - fold) < 0.05 && Math.abs(s.axis - fold) < 0.05),
          `${name}, bars ${left}/${right}: gutter and curl axis on the fold at ${fold} on spreads 0, 1 and 2`,
          JSON.stringify(spines.map(s => [s.gutter, s.axis])),
        );
        check(spines.every(s => s.outer[0] >= left + gap / 2 - 1 && s.outer[1] >= right + gap / 2 - 1), `${name}, bars ${left}/${right}: words keep clear of the bars`, JSON.stringify(spines[0].outer));
      }
      if (width === 951) {
        // Even a small (<=16 px) live inset or hinge tweak must re-align scrollLeft to a spread boundary.
        for (const [label, start, next] of [
          ['bars 0/84 → 0/80', layout(0, 84), layout(0, 80)],
          ['hinge 475.5 → 470', layout(0, 84), { ...layout(0, 84), hingeX: 470 }],
          ['bars 0/0 → 0/8', layout(0, 0), layout(0, 8)],
        ]) {
          await page.evaluate(start => window.spine.command('layout', start), start);
          await page.waitForTimeout(200);
          await page.evaluate(() => window.spine.reader.goToSpread(10, { smooth: false, user: true }));
          await page.waitForTimeout(80);
          await page.evaluate(next => window.spine.command('layout', next), next);
          await page.waitForTimeout(200);
          const aligned = await page.evaluate(() => {
            const { scroller, spread, spreadWidth } = window.spine.reader;
            return { scrollLeft: scroller.scrollLeft, expected: spread * spreadWidth, spread, spreadWidth };
          });
          check(
            aligned.spread > 0 && Math.abs(aligned.scrollLeft - aligned.expected) <= 1,
            `${name}, live small resize (${label}): scrollLeft stays aligned on spread boundary`,
            JSON.stringify(aligned),
          );
        }
      }
      await page.close();
    }));
  }
} finally {
  await browser.close();
}

console.log(`\n${passed} of ${passed + failures.length} iPhone Duo checks passed`);
if (failures.length) {
  console.log('\nFailures:');
  for (const f of failures) console.log(`  - ${f}`);
  process.exit(1);
}
