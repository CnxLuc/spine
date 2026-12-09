// Checks that Continue reading puts back the place she left, in every lens,
// in WebKit at iPhone size: with the sample essay and its saved notes, and
// with pieces that have long headings, pictures and code. The sentence that
// was at the top comes back 16 points under the app's top buttons, on the
// line the reader saves from, so leaving again saves the same place: each
// Continue reading went back a sentence or a line, and saved that (reader
// review of b8ce9fe). A chapter's first sentence comes back under its
// heading, where the lens shows it and the sentence still shows below it.
// Where a lens hides the sentence, the pill that holds it (Supercut) or its
// chapter's heading (Outline) goes there instead. In Outline it opened most
// of a screen above, under the chapter before: the folds settled after the
// page was placed (ComfortJourney, 3428bfe). Then the round trip the app
// makes, from every chapter: one from the contents, the place the reader
// saves on leaving, and back. And what she does in the first second, which
// the reader's hold on the page must not undo.
//
//   node ios/web/build.mjs --dev && node ios/web/test/continue-reading.mjs
import { webkit } from 'playwright';
import { readFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const web = resolve(here, '../../Spine/Web');
const sample = resolve(here, '../../Spine/Sample');
const content = JSON.parse(await readFile(join(sample, 'self-reliance-article.json'), 'utf8'));
const notes = JSON.parse(await readFile(join(sample, 'self-reliance-notes.json'), 'utf8'));
// The app's chrome: the top buttons over the page, the lens bar under it.
const insets = { top: 110, bottom: 104 };
// The sample's chapters, as ChatGPT named them.
const titles = notes.notes.chapters.map(chapter => chapter.title.replace(/\s+/g, ' ').trim());
// A tall picture, for the pieces that open their chapters with one.
const picture = '<svg xmlns="http://www.w3.org/2000/svg" width="900" height="1600"><rect width="900" height="1600" fill="#8a8f98"/></svg>';

const browser = await webkit.launch();

async function reader() {
  const page = await browser.newPage({ viewport: { width: 402, height: 874 } });
  await page.addInitScript(() => {
    window.__posts = [];
    window.webkit = { messageHandlers: { spine: { postMessage: m => window.__posts.push(m) }, spineReply: { postMessage: async () => null } } };
  });
  await page.route('**/*', route => {
    const url = route.request().url();
    if (url.startsWith('file:')) return route.continue();
    if (url.startsWith('https://harbour.example/photo')) return route.fulfill({ status: 200, contentType: 'image/svg+xml', body: picture });
    return route.abort();
  });
  await page.goto(pathToFileURL(join(web, 'reader.html')).href);
  await page.waitForFunction(() => window.__posts.some(post => post.type === 'ready'), null, { timeout: 10000 });
  return page;
}

// Where the sentence, or what stands for it in this lens, is now. It should
// be 16 points under the top buttons, or its chapter's heading should be,
// with the sentence showing under it, above the lens bar.
function place(n) {
  const { reader } = window.spine;
  const want = reader.insets.top + 16;
  const sentence = reader.article.byId.get(`s${n}`);
  const first = sentence.frags[0];
  const section = reader.article.sections.find(s => s.el === first.closest('.sec'));
  const top = element =>
    Math.round((element.getClientRects()[0] ?? element.getBoundingClientRect()).top + (element.matches('.pill') ? parseFloat(getComputedStyle(element).paddingTop) : 0));
  const shown = [...reader.article.root.querySelectorAll(`.s[data-s="${n}"]`)].find(element => reader.shows(element));
  let target = shown;
  let what = 'the sentence';
  if (!target && reader.lens === 'outline') {
    target = [section.headingEl, section.callout].find(element => element && reader.shows(element));
    what = target === section.headingEl ? 'its chapter’s heading' : 'its chapter’s note';
  } else if (!target) {
    const run = first.dataset.run ?? sentence.block.el.dataset.run;
    target = run && [...reader.article.root.querySelectorAll(`.pill[data-run="${run}"]`)].find(element => reader.shows(element));
    what = 'the pill that holds it';
  }
  const heading = section.headingEl && reader.shows(section.headingEl) && section.el.querySelector('.s') === first ? section.headingEl : null;
  if (heading && Math.abs(top(heading) - want) <= 12) {
    target = heading;
    what = 'its chapter’s heading, over it';
  }
  if (!target) return { ok: false, what: 'nothing', top: null, want };
  // The sentence itself, where the lens shows it, between the buttons and the lens bar.
  const box = shown?.getClientRects()[0];
  const visible = !box || (box.top >= reader.insets.top - 2 && box.bottom <= innerHeight - reader.insets.bottom);
  const at = top(target);
  return { ok: visible && Math.abs(at - want) <= 12, what, top: at, want, visible, words: target.textContent.trim().slice(0, 36) };
}

// Where a chapter starts on the screen: its heading, where the lens shows
// it, or else its first words.
function chapterTop(title) {
  const { reader } = window.spine;
  const section = reader.article.sections.find(s => s.heading.replace(/\s+/g, ' ').trim() === title);
  if (section.headingEl && reader.shows(section.headingEl)) return { what: 'its heading', top: Math.round(section.headingEl.getBoundingClientRect().top) };
  const words = [...section.body.querySelectorAll('.s, .pill')].find(element => reader.shows(element));
  return { what: 'its first words', top: words ? Math.round(words.getClientRects()[0].top) : null };
}

// What the reader saves now, as the app's Back button has it save.
function save() {
  window.__posts.length = 0;
  window.spine.reader.savePositionNow();
  const position = window.__posts.find(post => post.type === 'position');
  return position ? { n: position.n, ratio: position.ratio } : null;
}

// Continue reading at a saved sentence: the first and the middle of every
// chapter, which Outline folds under the note.
async function size(size) {
  const page = await reader();
  const saved = await page.evaluate(
    ({ content, notes, insets, size }) => {
      window.spine.command('open', { content, notes, settings: { lens: 'read', size }, access: { ready: false, consent: false }, insets });
      const { article } = window.spine.reader;
      return notes.notes.chapters.flatMap(chapter => {
        const first = article.byId.get(chapter.start);
        const section = article.sections[first.sec];
        const middle = section.sentences[Math.floor(section.sentences.length / 2)];
        return [
          { n: first.n, where: `the start of “${chapter.title}”` },
          { n: middle.n, where: `halfway through “${chapter.title}”` },
        ];
      });
    },
    { content, notes, insets, size },
  );
  const results = [];
  for (const lens of ['read', 'skim', 'supercut', 'outline']) {
    for (const { n, where } of saved) {
      await page.evaluate(
        ({ content, notes, insets, lens, size, n }) =>
          window.spine.command('open', { content, notes, settings: { lens, size }, access: { ready: false, consent: false }, insets, position: { n, ratio: 0.5 } }),
        { content, notes, insets, lens, size, n },
      );
      // At once, and once the folds, fonts and notes have settled.
      await page.waitForTimeout(150);
      const early = await page.evaluate(place, n);
      await page.waitForTimeout(1350);
      const late = await page.evaluate(place, n);
      const ok = early.ok && late.ok;
      results.push({
        ok,
        text: `${ok ? '✓' : '✗'} size ${size} ${lens.padEnd(8)} ${where}: ${late.what} at y ${late.top} (wanted ${late.want}, at once ${early.top})${late.visible === false ? ', the sentence under the lens bar' : ''}, “${late.words}”`,
      });
    }
  }
  await page.close();
  return results;
}

// She reads to a place, leaves, and comes back with Continue reading, in each
// lens that shows sentences, at places all down the piece, its last screens
// too: past 97% of the page Spine started her at the top again, though only
// 98.5% finishes a piece (reader review of b8ce9fe). The page comes back
// within a line of where she left it, and leaving again, without scrolling,
// saves the same sentence, or the same line under the sentence it starts
// with, which then holds. A place past the end of a piece read to it starts
// at the top.
async function leaveAndReturn(size) {
  const page = await reader();
  const results = [];
  for (const lens of ['read', 'skim', 'supercut']) {
    for (const share of [0.12, 0.37, 0.61, 0.86, 0.95, 0.972, 0.978]) {
      const r = await page.evaluate(
        async ({ content, notes, insets, lens, size, share, save }) => {
          const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
          const open = position =>
            window.spine.command('open', { content, notes, settings: { lens, size }, access: { ready: false, consent: false }, insets, position });
          const saving = new Function(`return (${save})`)();
          const { reader } = window.spine;
          const max = () => document.scrollingElement.scrollHeight - innerHeight;
          open(null);
          await pause(300);
          window.scrollTo(0, share * max());
          await pause(50);
          // The start of a sentence this lens shows, put at the top of the
          // screen as she would leave it, a few points under the buttons.
          const start = [...reader.article.root.querySelectorAll('.s')].find(element => {
            const box = element.getClientRects()[0];
            return reader.article.byId.get(`s${element.dataset.s}`).frags[0] === element && box && box.top >= insets.top && reader.shows(element, box);
          });
          if (!start) return { n: null };
          window.scrollTo(0, scrollY + start.getClientRects()[0].top - (insets.top + 4));
          await pause(500);
          const left = scrollY;
          const saved = saving();
          window.__posts.length = 0;
          open(saved);
          await pause(1500);
          const toast = window.__posts.some(post => post.type === 'toast');
          const back = scrollY;
          const again = saving();
          // A line whose letters end just above the line the reader saves
          // from counts the next one as the top: what comes back is the same
          // line, under another of its sentences. From there, it holds.
          let third = null;
          if (again?.n && again.n !== saved?.n) {
            open(again);
            await pause(1500);
            third = { back: Math.round(scrollY), again: saving() };
          }
          return { n: Number(start.dataset.s), left: Math.round(left), back: Math.round(back), saved, again, toast, third };
        },
        { content, notes, insets, lens, size, share, save: save.toString() },
      );
      if (r.n === null) {
        results.push({ ok: false, text: `✗ size ${size} ${lens.padEnd(8)} ${share * 100}% down: no sentence starts on the screen to leave at` });
        continue;
      }
      const past = r.saved && r.saved.ratio > 0.985;
      const ok = past
        ? r.back === 0 && !r.toast
        : Boolean(r.saved?.n) &&
          r.toast &&
          Math.abs(r.back - r.left) <= 40 &&
          (r.again?.n === r.saved.n || (r.third && Math.abs(r.third.back - r.back) <= 2 && r.third.again?.n === r.again.n));
      results.push({
        ok,
        text: `${ok ? '✓' : '✗'} size ${size} ${lens.padEnd(8)} left at s${r.n}, ${((r.saved?.ratio ?? 0) * 100).toFixed(1)}% down: saved s${r.saved?.n ?? 'none'}, ${past ? 'past the end, ' : ''}came back at y ${r.back} (left at ${r.left})${r.toast ? '' : ', with no toast'}, leaving again saves s${r.again?.n ?? 'none'}${r.third ? `, which comes back at y ${r.third.back} and saves s${r.third.again?.n ?? 'none'}` : ''}`,
      });
    }
  }
  await page.close();
  return results;
}

// The round trip: a chapter from the contents, then leaving, as the app's
// Back button does, and Continue reading. The chapter comes back where the
// jump put it: after it, the reader saved no sentence, as a heading was at
// the top, and came back by the share of the page, and Outline's last chapter
// starts past 97% of its short page, where Spine started her at the top
// (reader review of b8ce9fe). Leaving again saves the same sentence.
async function roundTrip(size) {
  const page = await reader();
  const results = [];
  for (const lens of ['read', 'skim', 'supercut', 'outline']) {
    for (const title of titles) {
      const saved = await page.evaluate(
        async ({ content, notes, insets, lens, size, title, save }) => {
          const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
          window.spine.command('open', { content, notes, settings: { lens, size }, access: { ready: false, consent: false }, insets });
          await pause(300);
          const { reader } = window.spine;
          const section = reader.article.sections.find(s => s.heading.replace(/\s+/g, ' ').trim() === title);
          window.spine.command('jump', { index: section.index });
          await pause(600);
          return new Function(`return (${save})`)()();
        },
        { content, notes, insets, lens, size, title, save: save.toString() },
      );
      const before = await page.evaluate(chapterTop, title);
      await page.evaluate(
        ({ content, notes, insets, lens, size, saved }) =>
          window.spine.command('open', { content, notes, settings: { lens, size }, access: { ready: false, consent: false }, insets, position: saved }),
        { content, notes, insets, lens, size, saved },
      );
      await page.waitForTimeout(1500);
      const after = await page.evaluate(chapterTop, title);
      const again = await page.evaluate(save);
      // Near the top of the page, she starts at the top.
      const start = saved && saved.ratio < 0.03;
      const scrolled = await page.evaluate(() => Math.round(scrollY));
      const ok = start
        ? scrolled === 0
        : Boolean(saved?.n) &&
          after.top !== null &&
          before.top !== null &&
          after.top >= insets.top - 2 &&
          after.top <= insets.top + 60 &&
          Math.abs(after.top - before.top) <= 30 &&
          again?.n === saved.n;
      results.push({
        ok,
        text: `${ok ? '✓' : '✗'} size ${size} ${lens.padEnd(8)} “${title}” from the contents, then Continue reading: ${start ? `near the top, the page at y ${scrolled}` : `${after.what} at y ${after.top}, after the jump ${before.top}`} (saved sentence ${saved?.n ?? 'none'}, leaving again ${again?.n ?? 'none'})`,
      });
    }
  }
  await page.close();
  return results;
}

// Pieces with their own headings, which every lens shows: long ones at large
// sizes, a tall picture under each, or a subheading with code and no more
// sentences after it in its chapter. Coming back under the heading pushed the
// sentence she left at the top under the lens bar, and a subheading at the top
// saved the chapter's first sentence, screens above (reader review of b8ce9fe).
const paragraph = (i, k) =>
  `<p>${Array.from({ length: k }, (_, j) => `Sentence ${j + 1} of paragraph ${i} goes on for a while so that it wraps across the column like real prose does in a long essay.`).join(' ')}</p>`;
function piece({ headings, pictures = false, subheading = false }) {
  let body = '';
  headings.forEach((heading, s) => {
    if (s > 0) body += `<h2>${heading}</h2>\n`;
    if (s > 0 && pictures) {
      body += `<figure><img src="https://harbour.example/photo-${s}.png" width="900" height="1600" alt="The lamp room in 192${s}"><figcaption>The lamp room in 192${s}.</figcaption></figure>\n`;
    }
    for (let p = 0; p < 6; p++) body += `${paragraph(`${s}.${p}`, 4)}\n`;
    if (subheading && s === 2) {
      body += `<h3>A worked example</h3>\n<pre><code>${Array.from({ length: 40 }, (_, i) => `line ${i} of the example program`).join('\n')}</code></pre>\n`;
    }
  });
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><title>The keeper’s questions</title><meta property="og:site_name" content="Harbour Notes"></head><body><main><article><h1>The keeper’s questions</h1>${body}</article></main></body></html>`;
}
const long = ['Opening', 'How the harbour board learned to measure the reach of a light through fog', 'The logs', 'What the schoolteacher who kept the lighthouse wrote in her notebooks every week', 'Afterwards'];
const short = ['Opening', 'The lamp room', 'The logs', 'The notebook'];

async function pieces() {
  const page = await reader();
  const results = [];
  const cases = [
    ...[19, 40, 53, 59].flatMap(size => ['read', 'skim'].map(lens => ({ html: piece({ headings: long }), size, lens, at: 'first', what: 'a long heading' }))),
    ...['read', 'skim'].map(lens => ({ html: piece({ headings: short, pictures: true }), size: 19, lens, at: 'first', what: 'a tall picture under its heading' })),
    ...['read', 'skim'].map(lens => ({ html: piece({ headings: long, subheading: true }), size: 19, lens, at: 'h3', what: 'a subheading with code after it' })),
  ];
  for (const c of cases) {
    const found = await page.evaluate(args => window.spine.command('extract', args), { html: c.html, url: 'https://harbour.example/keepers-questions' });
    const r = await page.evaluate(
      async ({ content, insets, c, save }) => {
        const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
        const open = position =>
          window.spine.command('open', { content, settings: { lens: c.lens, size: c.size, autoRead: false }, access: {}, insets, position });
        const saving = new Function(`return (${save})`)();
        const { reader } = window.spine;
        open(null);
        await pause(600);
        let mark;
        if (c.at === 'first') {
          // She reads with a chapter's first line at the top, its heading above.
          const { n } = reader.article.sections[1].sentences[0];
          const line = () => reader.article.byId.get(`s${n}`).frags[0].getClientRects()[0];
          window.scrollTo(0, scrollY + line().top - (insets.top + 4));
          mark = line;
        } else {
          const h3 = reader.article.root.querySelector('h3');
          window.scrollTo(0, scrollY + h3.getBoundingClientRect().top - (insets.top + 10));
          mark = () => reader.article.root.querySelector('h3').getBoundingClientRect();
        }
        await pause(500);
        const left = scrollY;
        const saved = saving();
        open(saved);
        await pause(1500);
        const box = mark();
        const again = saving();
        return { left: Math.round(left), back: Math.round(scrollY), saved, again, top: Math.round(box.top), bottom: Math.round(box.bottom), floor: innerHeight - insets.bottom };
      },
      { content: found, insets, c, save: save.toString() },
    );
    const shows = r.top >= insets.top - 2 && r.bottom <= r.floor;
    const ok =
      c.at === 'first'
        ? shows && r.saved?.n != null && r.again?.n === r.saved.n
        : r.saved?.n == null && Math.abs(r.back - r.left) <= 4;
    results.push({
      ok,
      text:
        c.at === 'first'
          ? `${ok ? '✓' : '✗'} size ${c.size} ${c.lens.padEnd(8)} ${c.what}: the sentence she left at the top comes back at y ${r.top}-${r.bottom}${shows ? '' : `, past the lens bar at ${r.floor}`} (saved s${r.saved?.n ?? 'none'}, leaving again s${r.again?.n ?? 'none'})`
          : `${ok ? '✓' : '✗'} size ${c.size} ${c.lens.padEnd(8)} ${c.what} at the top: saved ${r.saved?.n ? `s${r.saved.n}` : 'no sentence'}, came back at y ${r.back} (left at ${r.left})`,
    });
  }
  await page.close();
  return results;
}

// What she does in the first second after Continue reading, which the
// reader's hold on the page must not undo: Start over from the toast, or a
// chapter from the contents (the app's buttons don't touch the page, so
// nothing ended the hold, and the next change of size put the page back
// there); a pill or a note opened with a click and no touch, as a keyboard,
// Switch Control or VoiceOver sends; and a new text size from the app's sheet.
async function early() {
  const page = await reader();
  const results = [];
  for (const [action, wanted] of [
    ['top', 'the top'],
    ['jump', 'the chapter chosen'],
  ]) {
    const landed = await page.evaluate(
      async ({ content, notes, insets, action }) => {
        const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
        const open = position =>
          window.spine.command('open', { content, notes, settings: { lens: 'outline', size: 21 }, access: { ready: false, consent: false }, insets, position });
        open(null);
        const { reader } = window.spine;
        const named = title => reader.article.sections.find(s => s.heading.replace(/\s+/g, ' ').trim() === title);
        const chapter = named('Who is the Trustee?');
        const n = Number(named('Insist on yourself; never imitate').body.querySelector('.s').dataset.s);
        open({ n, ratio: 0.8 });
        await pause(150);
        if (action === 'top') window.spine.command('top');
        else window.spine.command('jump', { index: chapter.index });
        await pause(150);
        // A late change of size, as a picture loading or a fold settling.
        const late = document.createElement('div');
        late.style.height = '300px';
        reader.article.root.append(late);
        await pause(400);
        const heading = named('Who is the Trustee?').headingEl;
        return { y: Math.round(scrollY), heading: Math.round(heading.getBoundingClientRect().top) };
      },
      { content, notes, insets, action },
    );
    const ok = action === 'top' ? landed.y === 0 : landed.heading >= insets.top - 2 && landed.heading <= insets.top + 140;
    results.push({
      ok,
      text: `${ok ? '✓' : '✗'} ${action === 'top' ? 'Start over' : 'A chapter from the contents'} in the first second stays at ${wanted}: page at y ${landed.y}, “Who is the Trustee?” at y ${landed.heading}`,
    });
  }
  // A pill in Supercut, opened with a click: its words stay on the screen.
  for (const n of [150, 200, 300]) {
    const r = await page.evaluate(
      async ({ content, notes, insets, n }) => {
        const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
        const { reader } = window.spine;
        window.spine.command('open', { content, notes, settings: { lens: 'supercut', size: 19 }, access: { ready: false, consent: false }, insets, position: { n, ratio: 0.5 } });
        await pause(300);
        const pill = [...reader.article.root.querySelectorAll('.pill')].find(element => {
          const box = element.getBoundingClientRect();
          return box.top > insets.top && box.bottom < innerHeight - insets.bottom;
        });
        if (!pill) return null;
        const at = Math.round(pill.getBoundingClientRect().top);
        pill.click();
        await pause(1200);
        const opened = reader.article.root.querySelector(`.h[data-run="${pill.dataset.run}"], .hb[data-run="${pill.dataset.run}"]`)?.getClientRects()[0];
        return { at, opened: opened ? Math.round(opened.top) : null, floor: innerHeight - insets.bottom };
      },
      { content, notes, insets, n },
    );
    const ok = Boolean(r) && r.opened !== null && r.opened >= insets.top - 2 && r.opened < r.floor;
    results.push({ ok, text: `${ok ? '✓' : '✗'} A pill opened with a click in the first second, after Continue reading at s${n} in Supercut: was at y ${r?.at}, its words now at y ${r?.opened}` });
  }
  // A chapter's note in Outline, opened with a click: the chapter stays put.
  for (const n of [100, 200, 330]) {
    const r = await page.evaluate(
      async ({ content, notes, insets, n }) => {
        const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
        const { reader } = window.spine;
        window.spine.command('open', { content, notes, settings: { lens: 'outline', size: 19 }, access: { ready: false, consent: false }, insets, position: { n, ratio: 0.5 } });
        await pause(300);
        const section = reader.article.sections[reader.article.byId.get(`s${n}`).sec];
        const at = Math.round(section.headingEl.getBoundingClientRect().top);
        section.callout.click();
        await pause(1200);
        return { at, now: Math.round(section.headingEl.getBoundingClientRect().top), open: section.el.classList.contains('open') };
      },
      { content, notes, insets, n },
    );
    const ok = r.open && Math.abs(r.now - r.at) <= 12;
    results.push({ ok, text: `${ok ? '✓' : '✗'} A note opened with a click in the first second, after Continue reading at s${n} in Outline: its chapter’s heading was at y ${r.at}, now ${r.now}${r.open ? '' : ', not open'}` });
  }
  // A new text size in the first second lands where it lands after the hold.
  for (const lens of ['read', 'supercut']) {
    for (const [from, to] of [
      [19, 30],
      [19, 53],
    ]) {
      for (const n of [150, 300]) {
        const r = await page.evaluate(
          async ({ content, notes, insets, lens, n, from, to }) => {
            const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
            const { reader } = window.spine;
            const run = async delay => {
              window.spine.command('open', { content, notes, settings: { lens, size: from }, access: { ready: false, consent: false }, insets, position: { n, ratio: 0.5 } });
              await pause(delay);
              window.spine.command('appearance', { size: to });
              await pause(1500);
              const anchor = reader.captureAnchor();
              return { sentence: anchor?.sentence ?? null, line: anchor ? Math.round(anchor.line) : null };
            };
            return { during: await run(300), after: await run(1300) };
          },
          { content, notes, insets, lens, n, from, to },
        );
        const ok = r.during.sentence === r.after.sentence && Math.abs(r.during.line - r.after.line) <= 2;
        results.push({
          ok,
          text: `${ok ? '✓' : '✗'} Size ${from} to ${to} in the first second, after Continue reading at s${n} in ${lens}: s${r.during.sentence} at y ${r.during.line} at the top, as after the hold (s${r.after.sentence} at y ${r.after.line})`,
        });
      }
    }
  }
  await page.close();
  return results;
}

const all = (
  await Promise.all([...[19, 21, 40].map(size), ...[19, 40].map(leaveAndReturn), ...[19, 21, 40].map(roundTrip), pieces(), early()])
).flat();
await browser.close();
for (const { text } of all) console.log(text);
const failures = all.filter(result => !result.ok);
if (failures.length) {
  console.log(`\n${failures.length} of ${all.length} checks failed: an opening misses where she left off, leaving again moves the place, or a move in the first second didn't stay`);
  process.exit(1);
}
console.log(`\nAll ${all.length} checks passed: every opening put her back where she left off`);
