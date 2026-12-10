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
// Leaving where the reader put the page, without moving it, saves nothing,
// and the app keeps the place she had: a piece left in Read and opened in
// Outline saved its chapter's first sentence, and the next Read came back
// screens above. Inside a long sentence, the line she left at comes back,
// not the sentence's first line, screens above at large sizes. A sentence a
// Supercut pill holds starts where the pill does. A picture still to come
// under a heading leaves her sentence on the screen. Opening or folding
// every section keeps her place, and doesn't finish the piece (reader review
// of 5e31af1). A place saved with no sentence comes back by its share of the
// page on the last screens too, which the library offers to continue.
//
// Her stop is saved when Supercut's notes fold the page just after it. The
// line comes back in right-to-left pieces, and at size 14 after a point's
// move, by its first letter as well as its sentence. An emoji at a chapter's
// start leaves its heading at the top, and a picture 3 seconds late leaves
// her line on the screen. Open all tells VoiceOver the pills are open
// (reader review of 4c60ed3).
//
// Read again in Supercut keeps her line and her place, whether the new notes
// fold the page, Stop puts the old ones back or the read fails, with WebKit's
// own anchoring and without, as on iOS 26. Nothing she saved is posted over
// after a tap on Up next. A late picture puts her line back where Continue
// reading puts it, not anywhere above the lens bar (reader review of
// 4c6cf85). Read again keeps them in Outline too, with the read ending in the
// first second or after it, and Stop or a failed read puts back the very
// screen she had. Her place saves as ever until the tap on Up next (reader
// review of f9700cb).
//
// Once she reads on after Read again, perhaps changing lens or size, Stop or
// a failed read leaves her on the line she reads, not the one she pressed
// Read again on, and a failed read keeps her lens. The chapters of a first
// read go in without moving her line, and a note on a chapter below her
// takes back none of a flick (second reader review of f9700cb).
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
// An emoji as WordPress and X give one: a small picture in the words.
const emojiPicture = '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="40"><circle cx="20" cy="20" r="18" fill="#3a7bd5"/></svg>';

const browser = await webkit.launch();

async function reader({ pictureDelay = 0 } = {}) {
  const page = await browser.newPage({ viewport: { width: 402, height: 874 } });
  await page.addInitScript(() => {
    window.__posts = [];
    window.webkit = { messageHandlers: { spine: { postMessage: m => window.__posts.push(m) }, spineReply: { postMessage: async () => null } } };
  });
  await page.route('**/*', async route => {
    const url = route.request().url();
    if (url.startsWith('file:')) return route.continue();
    if (url.startsWith('https://harbour.example/photo')) {
      if (pictureDelay) await new Promise(resolve => setTimeout(resolve, pictureDelay));
      return route.fulfill({ status: 200, contentType: 'image/svg+xml', body: picture }).catch(() => {});
    }
    if (url.startsWith('https://harbour.example/emoji')) return route.fulfill({ status: 200, contentType: 'image/svg+xml', body: emojiPicture }).catch(() => {});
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

// What the reader saves now, as the app's Back button has it save. Where the
// reader put the page and she hasn't moved it since, nothing: the app keeps
// the place it has.
function save() {
  window.__posts.length = 0;
  window.spine.reader.savePositionNow();
  const position = window.__posts.find(post => post.type === 'position');
  return position ? { n: position.n, ratio: position.ratio, ...(position.letter ? { letter: position.letter } : {}) } : null;
}

// The same place: the sentence, and the line inside it by its first letter.
// Comparing sentences alone passed a place that came back a line lower in
// the same sentence (reader review of 4c60ed3).
const same = (a, b) => Boolean(a?.n) && a.n === b?.n && (a.letter ?? 0) === (b.letter ?? 0);
// A place, as the lines below name it.
const spot = place => (place?.n ? `s${place.n}${place.letter ? ` letter ${place.letter}` : ''}` : 'none');

// What leaving saves once she has moved the page a point.
async function moved() {
  window.scrollBy(0, scrollY >= 1 ? -1 : 1);
  await new Promise(resolve => setTimeout(resolve, 100));
  window.__posts.length = 0;
  window.spine.reader.savePositionNow();
  const position = window.__posts.find(post => post.type === 'position');
  return position ? { n: position.n, ratio: position.ratio, ...(position.letter ? { letter: position.letter } : {}) } : null;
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
// within a line of where she left it. Leaving again without moving it saves
// nothing; after a point's move, the same sentence, or the same line under
// the sentence it starts with, which then holds. A place past the end of a
// piece read to it starts at the top.
async function leaveAndReturn(size, style = {}) {
  const page = await reader();
  const results = [];
  const font = style.font ? ` ${style.font} ${style.leading}` : '';
  for (const lens of ['read', 'skim', 'supercut']) {
    for (const share of [0.12, 0.37, 0.61, 0.86, 0.95, 0.972, 0.978]) {
      const r = await page.evaluate(
        async ({ content, notes, insets, lens, size, style, share, save, moved }) => {
          const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
          const open = position =>
            window.spine.command('open', { content, notes, settings: { lens, size, ...style }, access: { ready: false, consent: false }, insets, position });
          const saving = new Function(`return (${save})`)();
          const nudging = new Function(`return (${moved})`)();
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
          const kept = saving();
          const again = await nudging();
          // A line whose letters end just above the line the reader saves
          // from counts the next one as the top: what comes back is the same
          // line, under another of its sentences. From there, it holds.
          let third = null;
          if (again?.n && again.n !== saved?.n) {
            open(again);
            await pause(1500);
            third = { back: Math.round(scrollY), again: await nudging() };
          }
          return { n: Number(start.dataset.s), left: Math.round(left), back: Math.round(back), saved, kept, again, toast, third };
        },
        { content, notes, insets, lens, size, style, share, save: save.toString(), moved: moved.toString() },
      );
      if (r.n === null) {
        results.push({ ok: false, text: `✗ size ${size}${font} ${lens.padEnd(8)} ${share * 100}% down: no sentence starts on the screen to leave at` });
        continue;
      }
      const past = r.saved && r.saved.ratio > 0.985;
      const ok = past
        ? r.back === 0 && !r.toast
        : Boolean(r.saved?.n) &&
          r.toast &&
          r.kept === null &&
          Math.abs(r.back - r.left) <= 40 &&
          (same(r.again, r.saved) || (r.third && Math.abs(r.third.back - r.back) <= 2 && same(r.third.again, r.again)));
      results.push({
        ok,
        text: `${ok ? '✓' : '✗'} size ${size}${font} ${lens.padEnd(8)} left at s${r.n}, ${((r.saved?.ratio ?? 0) * 100).toFixed(1)}% down: saved s${r.saved?.n ?? 'none'}, ${past ? 'past the end, ' : ''}came back at y ${r.back} (left at ${r.left})${r.toast ? '' : ', with no toast'}, leaving again saves ${r.kept ? `s${r.kept.n}` : 'nothing'}, or after a point's move s${r.again?.n ?? 'none'}${r.third ? `, which comes back at y ${r.third.back} and saves s${r.third.again?.n ?? 'none'}` : ''}`,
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
// (reader review of b8ce9fe). Leaving again saves nothing, and after a
// point's move, the same sentence.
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
      const scrolled = await page.evaluate(() => Math.round(scrollY));
      const kept = await page.evaluate(save);
      const again = await page.evaluate(moved);
      // Near the top of the page, she starts at the top.
      const start = saved && saved.ratio < 0.03;
      const ok = start
        ? scrolled === 0
        : Boolean(saved?.n) &&
          after.top !== null &&
          before.top !== null &&
          after.top >= insets.top - 2 &&
          after.top <= insets.top + 60 &&
          Math.abs(after.top - before.top) <= 30 &&
          kept === null &&
          again?.n === saved.n;
      results.push({
        ok,
        text: `${ok ? '✓' : '✗'} size ${size} ${lens.padEnd(8)} “${title}” from the contents, then Continue reading: ${start ? `near the top, the page at y ${scrolled}` : `${after.what} at y ${after.top}, after the jump ${before.top}`} (saved sentence ${saved?.n ?? 'none'}, leaving again ${kept ? kept.n : 'nothing'}, after a point's move ${again?.n ?? 'none'})`,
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
function piece({ headings, pictures = false, sized = true, subheading = false, emoji = null }) {
  let body = '';
  const wave = s => `<img class="emoji" alt="🌊" src="https://harbour.example/emoji-${s}.svg"> `;
  headings.forEach((heading, s) => {
    if (s > 0) body += `<h2>${emoji === 'heading' ? wave(s) : ''}${heading}</h2>\n`;
    if (s > 0 && pictures) {
      body += `<figure><img src="https://harbour.example/photo-${s}.png"${sized ? ' width="900" height="1600"' : ''} alt="The lamp room in 192${s}"><figcaption>The lamp room in 192${s}.</figcaption></figure>\n`;
    }
    for (let p = 0; p < 6; p++) body += `${paragraph(`${s}.${p}`, 4).replace('<p>', s > 0 && p === 0 && emoji === 'words' ? `<p>${wave(s)}` : '<p>')}\n`;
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
      async ({ content, insets, c, save, moved }) => {
        const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
        const open = position =>
          window.spine.command('open', { content, settings: { lens: c.lens, size: c.size, autoRead: false }, access: {}, insets, position });
        const saving = new Function(`return (${save})`)();
        const nudging = new Function(`return (${moved})`)();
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
        const back = scrollY;
        const kept = saving();
        const again = await nudging();
        return { left: Math.round(left), back: Math.round(back), saved, kept, again, top: Math.round(box.top), bottom: Math.round(box.bottom), floor: innerHeight - insets.bottom };
      },
      { content: found, insets, c, save: save.toString(), moved: moved.toString() },
    );
    const shows = r.top >= insets.top - 2 && r.bottom <= r.floor;
    const ok =
      c.at === 'first'
        ? shows && r.saved?.n != null && r.kept === null && r.again?.n === r.saved.n
        : r.saved?.n == null && r.kept === null && Math.abs(r.back - r.left) <= 4;
    results.push({
      ok,
      text:
        c.at === 'first'
          ? `${ok ? '✓' : '✗'} size ${c.size} ${c.lens.padEnd(8)} ${c.what}: the sentence she left at the top comes back at y ${r.top}-${r.bottom}${shows ? '' : `, past the lens bar at ${r.floor}`} (saved s${r.saved?.n ?? 'none'}, leaving again ${r.kept ? `s${r.kept.n}` : 'nothing'}, after a point's move s${r.again?.n ?? 'none'})`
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
  // A new text size or lens before the reader has put the page back, in the
  // same frame as Continue reading: leaving after it keeps the place she had,
  // not the top of the page the reader opened at.
  for (const change of ['appearance', 'lens']) {
    const r = await page.evaluate(
      async ({ content, notes, insets, change }) => {
        const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
        window.__posts.length = 0;
        window.spine.command('open', { content, notes, settings: { lens: 'read', size: 19 }, access: { ready: false, consent: false }, insets, position: { n: 300, ratio: 0.6 } });
        if (change === 'appearance') window.spine.command('appearance', { size: 21 });
        else window.spine.command('lens', { lens: 'skim' });
        await pause(1500);
        window.spine.reader.savePositionNow();
        return window.__posts.filter(post => post.type === 'position').map(post => ({ n: post.n, ratio: post.ratio }));
      },
      { content, notes, insets, change },
    );
    const ok = r.length === 0;
    results.push({
      ok,
      text: `${ok ? '✓' : '✗'} A new ${change === 'appearance' ? 'text size' : 'lens'} in the same frame as Continue reading at s300, then leaving: ${r.length ? `saved ${r.map(p => `s${p.n} at ${(p.ratio * 100).toFixed(1)}%`).join(', ')}` : 'nothing saved, so the place she had stays'}`,
    });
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

// Inside a long sentence: the line she left at the top comes back there, not
// the sentence's first line, screens above at large sizes (reader review of
// 5e31af1). Her line goes back 16 points under the buttons, as a sentence's
// first does, from 4 under.
async function inside(size) {
  const page = await reader();
  const results = [];
  for (const lens of ['read', 'skim']) {
    for (const [n, share] of [
      [311, 0.5],
      [311, 0.8],
      [340, 0.6],
      [194, 0.6],
    ]) {
      const r = await page.evaluate(
        async ({ content, notes, insets, lens, size, n, share, save, moved }) => {
          const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
          const open = position =>
            window.spine.command('open', { content, notes, settings: { lens, size }, access: { ready: false, consent: false }, insets, position });
          const saving = new Function(`return (${save})`)();
          const nudging = new Function(`return (${moved})`)();
          const { reader } = window.spine;
          open(null);
          await pause(300);
          // The sentence's lines down the page, and the one she leaves at the top.
          const rects = reader.article.byId
            .get(`s${n}`)
            .frags.flatMap(fragment => [...fragment.getClientRects()])
            .sort((a, b) => a.top - b.top);
          const lines = [];
          for (const rect of rects) if (!lines.length || rect.top >= lines.at(-1).bottom - 2) lines.push({ top: rect.top + scrollY, bottom: rect.bottom + scrollY });
          const k = Math.min(lines.length - 2, Math.max(1, Math.floor(lines.length * share)));
          window.scrollTo(0, lines[k].top - (insets.top + 4));
          await pause(500);
          const left = scrollY;
          const saved = saving();
          open(saved);
          await pause(1500);
          const back = scrollY;
          const kept = saving();
          const again = await nudging();
          return { k, count: lines.length, left: Math.round(left), back: Math.round(back), saved, kept, again };
        },
        { content, notes, insets, lens, size, n, share, save: save.toString(), moved: moved.toString() },
      );
      const ok =
        r.saved?.n === n &&
        r.saved.letter > 0 &&
        Math.abs(r.back - (r.left - 12)) <= 3 &&
        r.kept === null &&
        r.again?.n === n &&
        r.again.letter === r.saved.letter;
      results.push({
        ok,
        text: `${ok ? '✓' : '✗'} size ${size} ${lens.padEnd(8)} line ${r.k + 1} of ${r.count} of s${n} at the top: saved s${r.saved?.n ?? 'none'}${r.saved?.letter ? `, ${r.saved.letter} letters in` : ''}, came back at y ${r.back} (left at ${r.left}, ${r.left - 12 - r.back} points above), leaving again saves ${r.kept ? `s${r.kept.n}` : 'nothing'}, after a point's move s${r.again?.n ?? 'none'}${r.again?.letter ? `, ${r.again.letter} letters in` : ''}`,
      });
    }
  }
  await page.close();
  return results;
}

// Supercut: a pill on the line where the key sentence before it ends, which
// starts on a line above. Leaving with that line at the top saved the key
// sentence, and Continue reading came back to its first line, lines above,
// up to a screen at large sizes (reader review of 5e31af1). The sentence the
// pill holds starts where the pill does: the line comes back.
async function pills(size) {
  const page = await reader();
  const results = await page.evaluate(
    async ({ content, notes, insets, size, save, moved }) => {
      const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
      const open = position =>
        window.spine.command('open', { content, notes, settings: { lens: 'supercut', size }, access: { ready: false, consent: false }, insets, position });
      const saving = new Function(`return (${save})`)();
      const nudging = new Function(`return (${moved})`)();
      const { reader } = window.spine;
      open(null);
      await pause(600);
      const max = document.scrollingElement.scrollHeight - innerHeight;
      // Each such pill, with the line it shares, in the page's coordinates.
      const found = [];
      for (const pill of reader.article.root.querySelectorAll('.pill')) {
        const run = reader.runs.find(entry => entry.id === pill.dataset.run);
        const words = pill.getClientRects()[0];
        const key = run && reader.article.byId.get(`s${run.hidden[0].n - 1}`);
        const tail = key?.frags.at(-1)?.getClientRects();
        const start = key?.frags[0]?.getClientRects()[0];
        if (!words || !tail?.length || !start || !reader.shows(key.frags.at(-1))) continue;
        const pad = parseFloat(getComputedStyle(pill).paddingTop);
        const line = tail[tail.length - 1];
        const shared = line.bottom > words.top + pad && line.top < words.bottom - pad;
        if (!shared || start.top >= line.top - 2) continue;
        found.push({ n: run.hidden[0].n, key: key.n, top: line.top + scrollY });
      }
      // Four of them, down the page.
      const chosen = [0.15, 0.4, 0.65, 0.85].map(share => found.find(entry => entry.top > share * max)).filter(Boolean);
      const out = [];
      for (const { n, key, top } of chosen) {
        open(null);
        await pause(300);
        window.scrollTo(0, top - (insets.top + 4));
        await pause(500);
        const left = scrollY;
        const saved = saving();
        open(saved);
        await pause(1500);
        const back = scrollY;
        const kept = saving();
        const again = await nudging();
        out.push({ n, key, left: Math.round(left), back: Math.round(back), saved, kept, again });
      }
      return { found: found.length, out };
    },
    { content, notes, insets, size, save: save.toString(), moved: moved.toString() },
  );
  await page.close();
  if (results.out.length < 4) return [{ ok: false, text: `✗ size ${size} supercut found ${results.found} pills on the line where a key sentence ends, not four down the page` }];
  return results.out.map(r => {
    const ok = r.saved?.n === r.n && Math.abs(r.back - (r.left - 12)) <= 4 && r.kept === null && r.again?.n === r.n;
    return {
      ok,
      text: `${ok ? '✓' : '✗'} size ${size} supercut the pill for s${r.n} on the line where key s${r.key} ends: saved s${r.saved?.n ?? 'none'}, came back at y ${r.back} (left at ${r.left}, ${r.left - 12 - r.back} points above), leaving again saves ${r.kept ? `s${r.kept.n}` : 'nothing'}, after a point's move s${r.again?.n ?? 'none'}`,
    };
  });
}

// A picture whose page gives no size, under a chapter's heading, comes after
// Continue reading put the heading at the top, in a new web view as the app
// opens one each time: it pushed the sentence she left at the top under the
// lens bar (reader review of 5e31af1). The reader held the page for a second,
// and a picture later than that, on a slow network, still did (reader review
// of 4c60ed3).
async function latePicture() {
  const results = [];
  for (const [sized, delay] of [
    [true, 300],
    [false, 0],
    [false, 300],
    [false, 1500],
    [false, 3000],
  ]) {
    for (const size of [19, 30]) {
      const html = piece({ headings: short, pictures: true, sized });
      const first = await reader();
      const found = await first.evaluate(args => window.spine.command('extract', args), { html, url: 'https://harbour.example/keepers-questions' });
      const left = await first.evaluate(
        async ({ content, insets, size, save }) => {
          const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
          const { reader } = window.spine;
          window.spine.command('open', { content, settings: { lens: 'read', size, autoRead: false }, access: {}, insets, position: null });
          await pause(300);
          const { n } = reader.article.sections[2].sentences[0];
          const line = () => reader.article.byId.get(`s${n}`).frags[0].getClientRects()[0];
          // Down the page as she reads, so the pictures above come.
          for (let y = 0; y < scrollY + line().top; y += 300) {
            window.scrollTo(0, y);
            await pause(50);
          }
          await pause(500);
          window.scrollTo(0, scrollY + line().top - (insets.top + 4));
          await pause(800);
          return { n, saved: new Function(`return (${save})`)()() };
        },
        { content: found, insets, size, save: save.toString() },
      );
      await first.close();
      const second = await reader({ pictureDelay: delay });
      const back = await second.evaluate(
        async ({ content, insets, size, saved, n, delay }) => {
          const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
          const { reader } = window.spine;
          window.spine.command('open', { content, settings: { lens: 'read', size, autoRead: false }, access: {}, insets, position: saved });
          await pause(delay + 1500);
          const box = reader.article.byId.get(`s${n}`).frags[0].getClientRects()[0];
          const picture = reader.article.sections[2].el.querySelector('img').getBoundingClientRect().height;
          return { top: Math.round(box.top), bottom: Math.round(box.bottom), floor: innerHeight - insets.bottom, picture: Math.round(picture) };
        },
        { content: found, insets, size, saved: left.saved, n: left.n, delay },
      );
      await second.close();
      // Where Continue reading puts the line: anywhere above the lens bar
      // passed a line a picture's height down, under 630 points tall (reader
      // review of 4c6cf85).
      const want = insets.top + 16;
      const ok = left.saved?.n === left.n && back.picture > 0 && Math.abs(back.top - want) <= 3;
      results.push({
        ok,
        text: `${ok ? '✓' : '✗'} size ${size} read     a picture under the heading ${sized ? 'with' : 'without'} its size in the page, coming ${delay} ms late in a new web view: the sentence she left at the top comes back at y ${back.top}-${back.bottom}${Math.abs(back.top - want) <= 3 ? '' : `, not at ${want}`}${back.bottom <= back.floor ? '' : `, past the lens bar at ${back.floor}`} (saved s${left.saved?.n ?? 'none'}, picture ${back.picture} points tall)`,
      });
    }
  }
  return results;
}

// Every section opened, then folded again, from the notes sheet, in the
// first second after Continue reading and after it. The line at the top
// stays there. In Outline the page shrank as the folds opened and took her
// to another chapter, and folding them all took her to the end and finished
// the piece (reader review of 5e31af1).
async function toggles() {
  const page = await reader();
  const results = [];
  for (const lens of ['outline', 'supercut']) {
    for (const n of [150, 200, 330]) {
      for (const when of [300, 1600]) {
        const r = await page.evaluate(
          async ({ content, notes, insets, lens, n, when }) => {
            const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
            const { reader } = window.spine;
            window.spine.command('open', { content, notes, settings: { lens, size: 19 }, access: { ready: false, consent: false }, insets, position: { n, ratio: 0.5 } });
            await pause(when);
            // The first letter on the line at the top, and where it is now. A
            // pill at the top has no letter: opened, the words it holds start
            // on its line; folded again, the pill does.
            const anchor = reader.captureAnchor();
            const where = () => {
              if (anchor?.letter) {
                const box = reader.letterBox(anchor.letter);
                return box ? Math.round(box.top) : null;
              }
              const n = Number(anchor?.sentence);
              const shown = [...reader.article.root.querySelectorAll(`.s[data-s="${n}"]`)].find(element => reader.shows(element));
              if (shown) return Math.round(shown.getClientRects()[0].top);
              const pill = reader.runs.find(run => run.hidden.some(sentence => sentence.n === n))?.pill;
              const box = pill?.getClientRects()[0];
              return box ? Math.round(box.top + parseFloat(getComputedStyle(pill).paddingTop)) : null;
            };
            const before = anchor?.letter ? where() : anchor ? Math.round(anchor.line) : null;
            window.__posts.length = 0;
            // What VoiceOver says of the pills: open said collapsed (reader
            // review of 4c60ed3).
            const says = () => [...new Set([...reader.article.root.querySelectorAll('.pill')].map(pill => pill.getAttribute('aria-expanded')))].join();
            const opening = window.spine.command('toggleAll');
            await pause(1200);
            const opened = where();
            const saysOpen = says();
            const folding = window.spine.command('toggleAll');
            await pause(1200);
            const folded = where();
            const saysFolded = says();
            const posts = window.__posts;
            window.__posts = [];
            const kept = (() => {
              reader.savePositionNow();
              return window.__posts.find(post => post.type === 'position') ?? null;
            })();
            return {
              what: anchor ? (anchor.sentence ? `s${anchor.sentence}` : anchor.element.localName) : 'nothing',
              before,
              opened,
              folded,
              opening,
              folding,
              saysOpen,
              saysFolded,
              end: posts.some(post => post.type === 'position' && post.ratio > 0.985),
              finished: posts.some(post => post.type === 'meter' && post.finished),
              saved: posts.some(post => post.type === 'position'),
              kept: Boolean(kept),
            };
          },
          { content, notes, insets, lens, n, when },
        );
        const near = y => y !== null && r.before !== null && Math.abs(y - r.before) <= 4;
        const voiced = lens !== 'supercut' || (r.saysOpen === 'true' && r.saysFolded === 'false');
        const ok = r.opening === true && r.folding === false && near(r.opened) && near(r.folded) && !r.end && !r.finished && !r.saved && !r.kept && voiced;
        results.push({
          ok,
          text: `${ok ? '✓' : '✗'} ${lens.padEnd(8)} all opened then folded ${when < 1000 ? 'in the first second' : 'after it'}, Continue reading at s${n}: ${r.what} at the top at y ${r.before}, then ${r.opened} opened and ${r.folded} folded${r.end ? ', the end saved' : ''}${r.finished ? ', the piece finished' : ''}${r.saved || r.kept ? ', a place saved she didn’t choose' : ''}${voiced ? '' : `, the pills said expanded ${r.saysOpen} opened and ${r.saysFolded} folded`}`,
        });
      }
    }
  }
  await page.close();
  return results;
}

// A piece left in Read, opened in Outline: Outline puts its chapter's heading
// at the top. Leaving from there without moving the page keeps the place she
// had, and Read comes back to it: Spine saved the chapter's first sentence,
// screens above (reader review of 5e31af1). And within one visit: she reads
// to a place in Read, turns to Outline and leaves, and Read comes back there.
async function lensOnly() {
  const page = await reader();
  const results = [];
  for (const n of [150, 250, 330]) {
    const r = await page.evaluate(
      async ({ content, notes, insets, n, save }) => {
        const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
        const open = (lens, position) =>
          window.spine.command('open', { content, notes, settings: { lens, size: 19 }, access: { ready: false, consent: false }, insets, position });
        const saving = new Function(`return (${save})`)();
        const { reader } = window.spine;
        const at = () => Math.round(reader.article.byId.get(`s${n}`).frags[0].getClientRects()[0].top);
        // Continue reading in Outline, then leaving.
        open('outline', { n, ratio: 0.5 });
        await pause(1500);
        const outline = saving();
        // Within a visit: her own scroll to the sentence in Read, Outline, leaving.
        open('read', null);
        await pause(300);
        window.scrollTo(0, scrollY + at() - (insets.top + 4));
        await pause(300);
        window.__posts.length = 0;
        window.spine.command('lens', { lens: 'outline' });
        await pause(1500);
        const posts = window.__posts.filter(post => post.type === 'position');
        const turned = posts.at(-1) ?? null;
        const left = saving();
        open('read', left ?? turned);
        await pause(1500);
        return { outline, turned: turned && { n: turned.n }, left, back: at() };
      },
      { content, notes, insets, n, save: save.toString() },
    );
    const ok = r.outline === null && r.turned?.n === n && r.left === null && r.back >= insets.top - 2 && r.back <= insets.top + 30;
    results.push({
      ok,
      text: `${ok ? '✓' : '✗'} s${n}: left in Outline after Continue reading, saves ${r.outline ? `s${r.outline.n}` : 'nothing'}; read to in Read, turned to Outline and left, saves s${r.turned?.n ?? 'none'} on turning and ${r.left ? `s${r.left.n}` : 'nothing'} on leaving, and Read comes back with it at y ${r.back}`,
    });
  }
  await page.close();
  return results;
}

// A place saved with no sentence, as under a picture at the top: the same
// share of the page comes back, on the last screens too, where the library
// offers to continue it. Past 97% Spine started her at the top. Near the
// top, or past the end of a piece read to it, she starts at the top.
async function share() {
  const page = await reader();
  const results = [];
  for (const ratio of [0.02, 0.5, 0.975, 0.984, 0.99]) {
    const r = await page.evaluate(
      async ({ content, notes, insets, ratio, save }) => {
        const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
        window.spine.command('open', { content, notes, settings: { lens: 'read', size: 19 }, access: { ready: false, consent: false }, insets, position: { n: null, ratio } });
        await pause(1500);
        const toast = window.__posts.some(post => post.type === 'toast');
        const max = document.scrollingElement.scrollHeight - innerHeight;
        return { y: Math.round(scrollY), want: Math.round(ratio * max), toast, kept: new Function(`return (${save})`)()() };
      },
      { content, notes, insets, ratio, save: save.toString() },
    );
    const start = ratio < 0.03 || ratio > 0.985;
    const ok = start ? r.y === 0 && !r.toast : Math.abs(r.y - r.want) <= 2 && r.toast && r.kept === null;
    results.push({
      ok,
      text: `${ok ? '✓' : '✗'} no sentence, ${(ratio * 100).toFixed(1)}% down: comes back at y ${r.y} (${start ? 'the top' : `y ${r.want}`} expected)${r.toast ? '' : ', with no toast'}, leaving again saves ${r.kept ? `s${r.kept.n ?? 'none'}` : 'nothing'}`,
    });
  }
  await page.close();
  return results;
}

// Right-to-left pieces, in Hebrew and in Arabic, declared so as their sites
// declare them: inside a long sentence, the line she left comes back too.
// The reader looked for the line's first letter at its left edge, which is
// its end in right-to-left text, kept no letter, and Continue reading came
// back to the sentence's first line, lines or screens above (reader review
// of 4c60ed3). The paragraphs run three times, with headings between, so the
// page is long enough to read down.
const hebrew = [
  `שומרת המגדלור בחוף הצפוני כתבה ביומנה כל ערב, במשך יותר משלושים שנה, את שמות הספינות שחלפו מול האור, את כיוון הרוח ואת גובה הגלים, ולעתים גם הערות קצרות על האנשים שפגשה בנמל, על המחירים בשוק ועל החדשות שהגיעו מהעיר הגדולה באיחור של שבוע או שבועיים. היומנים נשמרו בארגז עץ במרתף. איש לא קרא אותם עד שנכדתה מצאה אותם, לגמרי במקרה, כשפינתה את הבית אחרי מותה של אמה.`,
  `מה שמפתיע ביומנים הוא לא הסערות הגדולות, שעליהן כתבו גם העיתונים של אותה תקופה, אלא דווקא הימים השקטים, שבהם השומרת מתארת בפירוט רב את צבע הים בשעות הבוקר, את הציפורים שנחו על המעקה של המרפסת, את הריח של הנפט שבער במנורה ואת הבדידות שהלכה והעמיקה ככל שעברו השנים והספינות הגדולות הפסיקו לעצור בנמל הקטן. היא כותבת על כך בלי רחמים עצמיים. היא פשוט רושמת את מה שראתה.`,
  `בשנת 1952 הגיע לחוף מהנדס צעיר מטעם <a href="https://example.org/harbour-board">רשות הנמלים</a>, שנשלח כדי לבדוק אם אפשר להחליף את המנורה הישנה במערכת חשמלית אוטומטית שלא תצטרך שומר כלל, והיומן מתעד את השיחות הארוכות שלהם במטבח, את הוויכוחים על הטווח שבו אפשר לראות את האור בערפל ואת ההבטחה שלו לחזור באביב עם התוכניות הסופיות ועם התשובה של הוועדה. הוא לא חזר. במקומו הגיע מכתב קצר.`,
  `המכתב, שנכתב בשפה רשמית ויבשה, הודיע לה שהמגדלור יועבר להפעלה אוטומטית בתוך שנתיים, שהיא תקבל פיצוי בהתאם לתקנות ושהרשות מודה לה על שנות שירותה הארוכות, ובשולי העמוד, בכתב ידה הקטן והמסודר, היא הוסיפה שאלה אחת בלבד, שאיש מעולם לא ענה עליה: מי ירשום מעכשיו את שמות הספינות? השאלה הזו מלווה את הנכדה עד היום.`,
];
const arabic = [
  `كتبت حارسة المنارة على الساحل الشمالي في دفترها كل مساء، طوال أكثر من ثلاثين عامًا، أسماء السفن التي مرت أمام الضوء، واتجاه الريح وارتفاع الأمواج، وأحيانًا ملاحظات قصيرة عن الناس الذين قابلتهم في الميناء، وعن الأسعار في السوق، وعن الأخبار التي كانت تصل من المدينة الكبيرة متأخرة أسبوعًا أو أسبوعين. حُفظت الدفاتر في صندوق خشبي في القبو. لم يقرأها أحد حتى وجدتها حفيدتها مصادفة.`,
  `ما يدهش في الدفاتر ليس العواصف الكبيرة، التي كتبت عنها صحف ذلك الزمن أيضًا، بل الأيام الهادئة، التي تصف فيها الحارسة بتفصيل كبير لون البحر في ساعات الصباح، والطيور التي استراحت على حاجز الشرفة، ورائحة الكيروسين الذي كان يحترق في المصباح، والوحدة التي كانت تتعمق كلما مرت السنون وتوقفت السفن الكبيرة عن الرسو في الميناء الصغير. تكتب عن ذلك بلا شفقة على نفسها. إنها تسجل ما رأته فقط.`,
  `في عام 1952 وصل إلى الساحل مهندس شاب من <a href="https://example.org/harbour-board">هيئة الموانئ</a>، أُرسل ليفحص إن كان من الممكن استبدال المصباح القديم بنظام كهربائي آلي لا يحتاج إلى حارس على الإطلاق، ويوثق الدفتر أحاديثهما الطويلة في المطبخ، وجدالهما حول المدى الذي يمكن أن يُرى فيه الضوء في الضباب، ووعده بأن يعود في الربيع بالمخططات النهائية وبجواب اللجنة. لم يعد. وصلت بدلًا منه رسالة قصيرة.`,
  `أبلغتها الرسالة، المكتوبة بلغة رسمية جافة، أن المنارة ستتحول إلى التشغيل الآلي خلال عامين، وأنها ستتلقى تعويضًا وفق الأنظمة، وأن الهيئة تشكرها على سنوات خدمتها الطويلة، وفي هامش الصفحة، بخط يدها الصغير المرتب، أضافت سؤالًا واحدًا فقط لم يجب عنه أحد قط: من سيكتب أسماء السفن من الآن فصاعدًا؟ هذا السؤال يرافق الحفيدة حتى اليوم.`,
];
function rightToLeftPiece(lang, title, paragraphs, headings) {
  let body = '';
  for (let round = 0; round < 3; round++) {
    if (round > 0) body += `<h2>${headings[round - 1]}</h2>\n`;
    for (const p of paragraphs) body += `<p>${p}</p>\n`;
  }
  return `<!doctype html><html lang="${lang}" dir="rtl"><head><meta charset="utf-8"><title>${title}</title><meta property="og:site_name" content="${title}"></head><body><main><article><h1>${title}</h1>${body}</article></main></body></html>`;
}
async function rightToLeft(size) {
  const page = await reader();
  const results = [];
  for (const [language, html] of [
    ['Hebrew', rightToLeftPiece('he', 'היומנים של שומרת המגדלור', hebrew, ['המכתב', 'הקוראים'])],
    ['Arabic', rightToLeftPiece('ar', 'دفاتر حارسة المنارة', arabic, ['الرسالة', 'القراء'])],
  ]) {
    const found = await page.evaluate(args => window.spine.command('extract', args), { html, url: 'https://harbour.example/keepers-logs' });
    const rows = await page.evaluate(
      async ({ content, insets, size, save, moved }) => {
        const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
        const open = position => window.spine.command('open', { content, settings: { lens: 'read', size, autoRead: false }, access: {}, insets, position });
        const saving = new Function(`return (${save})`)();
        const nudging = new Function(`return (${moved})`)();
        const { reader } = window.spine;
        open(null);
        await pause(600);
        // A sentence's lines down the page, in the page's coordinates.
        const linesOf = n => {
          const rects = reader.article.byId
            .get(`s${n}`)
            .frags.flatMap(fragment => [...fragment.getClientRects()])
            .sort((a, b) => a.top - b.top);
          const lines = [];
          for (const rect of rects) if (!lines.length || rect.top >= lines.at(-1).bottom - 2) lines.push({ top: rect.top + scrollY, bottom: rect.bottom + scrollY });
          return lines;
        };
        // Three sentences of four lines or more, down the middle of the page.
        const max = document.scrollingElement.scrollHeight - innerHeight;
        const long = reader.article.sentences.filter(sentence => {
          const lines = linesOf(sentence.n);
          return lines.length >= 4 && lines[0].top > 0.2 * max && lines[0].top < 0.7 * max;
        });
        const chosen = [...new Set([0, Math.floor(long.length / 2), long.length - 1])].map(i => long[i]).filter(Boolean);
        const out = [];
        for (const { n } of chosen) {
          open(null);
          await pause(300);
          const lines = linesOf(n);
          const k = Math.floor(lines.length / 2);
          window.scrollTo(0, lines[k].top - (insets.top + 4));
          await pause(500);
          const left = scrollY;
          const saved = saving();
          open(saved);
          await pause(1500);
          const back = scrollY;
          const kept = saving();
          const again = await nudging();
          out.push({ n, k, count: lines.length, left: Math.round(left), back: Math.round(back), saved, kept, again });
        }
        return out;
      },
      { content: found, insets, size, save: save.toString(), moved: moved.toString() },
    );
    if (!rows.length) results.push({ ok: false, text: `✗ size ${size} ${language}: no sentence of four lines or more down the middle of the page` });
    for (const r of rows) {
      const ok =
        r.saved?.n === r.n &&
        r.saved.letter > 0 &&
        Math.abs(r.back - (r.left - 12)) <= 3 &&
        r.kept === null &&
        r.again?.n === r.n &&
        r.again.letter === r.saved.letter;
      results.push({
        ok,
        text: `${ok ? '✓' : '✗'} size ${size} read     ${language}, right to left, line ${r.k + 1} of ${r.count} of s${r.n} at the top: saved s${r.saved?.n ?? 'none'}${r.saved?.letter ? `, ${r.saved.letter} letters in` : ', no letter'}, came back at y ${r.back} (left at ${r.left}, ${r.left - 12 - r.back} points above), leaving again saves ${r.kept ? `s${r.kept.n}` : 'nothing'}, after a point's move s${r.again?.n ?? 'none'}${r.again?.letter ? `, ${r.again.letter} letters in` : ''}`,
      });
    }
  }
  await page.close();
  return results;
}

// Supercut on a new piece: the full text shows while ChatGPT's notes stream
// in, and the key sentences fold the rest away once they settle. Folding in
// just after she stopped scrolling held her line in place, and the save her
// stop had coming posted nothing: Continue reading opened at an earlier stop,
// or at the top (reader review of 4c60ed3). The reply streams in three parts,
// the second closing the folds 300 ms after her stop.
async function liveNotes() {
  const reply = JSON.stringify({ keySentences: notes.notes.keySentences, collapseFolds: notes.notes.collapseFolds, sections: [], chapters: notes.notes.chapters });
  const cut = Math.floor(reply.indexOf('],"collapseFolds"') * 0.6);
  const folds = reply.indexOf(']', reply.indexOf('"collapseFolds"')) + 16;
  const parts = [reply.slice(0, cut), reply.slice(cut, folds), reply.slice(folds)];
  const results = [];
  for (const share of [0.3, 0.5, 0.7]) {
    const page = await reader();
    const r = await page.evaluate(
      async ({ content, insets, share, parts, reply }) => {
        const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
        const { reader } = window.spine;
        window.spine.command('open', { content, notes: null, settings: { lens: 'supercut', size: 19 }, access: { ready: true, consent: true }, insets, position: null });
        await pause(800);
        const ask = window.__posts.find(post => post.type === 'ask' && post.kind === 'notes');
        if (!ask) return { error: 'the reader asked for no notes' };
        window.spineNative.deliver(ask.id, { type: 'delta', text: parts[0] });
        await pause(600);
        // She scrolls down the full text, by her own hand, and stops.
        const to = (document.scrollingElement.scrollHeight - innerHeight) * share;
        for (let k = 1; k <= 8; k++) {
          window.dispatchEvent(new WheelEvent('wheel', { deltaY: 100 }));
          window.scrollTo(0, Math.round((to * k) / 8));
          await pause(40);
        }
        const stopped = reader.topPlace();
        await pause(300);
        window.spineNative.deliver(ask.id, { type: 'delta', text: parts[1] });
        await pause(1500);
        const folded = reader.runs.length;
        window.spineNative.deliver(ask.id, { type: 'delta', text: parts[2] });
        window.spineNative.deliver(ask.id, { type: 'done', text: reply, model: 'check' });
        await pause(500);
        // She leaves, as the app's Back button has her.
        window.spine.command('save');
        window.spine.command('close');
        const saved = window.__posts.filter(post => post.type === 'position').at(-1);
        return { stopped, folded, saved: saved ? { n: saved.n, ratio: saved.ratio, ...(saved.letter ? { letter: saved.letter } : {}) } : null };
      },
      { content, insets, share, parts, reply },
    );
    await page.close();
    const ok = !r.error && r.folded > 0 && same(r.saved, r.stopped);
    results.push({
      ok,
      text: `${ok ? '✓' : '✗'} size 19 supercut notes that fold the page 300 ms after she stopped ${Math.round(share * 100)}% down: she stopped at ${spot(r.stopped)}, leaving saved ${r.saved ? spot(r.saved) : 'nothing'}${r.folded ? '' : ', and nothing folded'}${r.error ? `: ${r.error}` : ''}`,
    });
  }
  return results;
}

// A small picture at a chapter's start, as WordPress and X give emoji: in its
// heading, or before its first words. It is a line high before it comes, but
// counted as a picture still to come, and kept the heading away after a jump
// from the contents: Continue reading put it under the top buttons (reader
// review of 4c60ed3).
async function emojiStart() {
  const results = [];
  for (const where of ['heading', 'words']) {
    for (const size of [19, 30]) {
      const found = await (async () => {
        const page = await reader();
        const content = await page.evaluate(args => window.spine.command('extract', args), { html: piece({ headings: short, emoji: where }), url: 'https://harbour.example/keepers-questions' });
        const left = await page.evaluate(
          async ({ content, insets, size }) => {
            const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
            const { reader } = window.spine;
            window.spine.command('open', { content, settings: { lens: 'read', size, autoRead: false }, access: {}, insets, position: null });
            await pause(300);
            window.spine.command('jump', { index: 2 });
            await pause(1500);
            const heading = Math.round(reader.article.sections[2].headingEl.getBoundingClientRect().top);
            window.__posts.length = 0;
            window.spine.command('save');
            window.spine.command('close');
            const post = window.__posts.filter(entry => entry.type === 'position').at(-1);
            return { heading, saved: post ? { n: post.n, ratio: post.ratio, ...(post.letter ? { letter: post.letter } : {}) } : null };
          },
          { content, insets, size },
        );
        await page.close();
        return { content, left };
      })();
      const page = await reader();
      const back = await page.evaluate(
        async ({ content, insets, size, saved }) => {
          const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
          const { reader } = window.spine;
          window.spine.command('open', { content, settings: { lens: 'read', size, autoRead: false }, access: {}, insets, position: saved });
          await pause(1500);
          const section = reader.article.sections[2];
          const words = section.sentences[0].frags[0].getClientRects()[0];
          return {
            heading: Math.round(section.headingEl.getBoundingClientRect().top),
            words: Math.round(words.top),
            bottom: Math.round(words.bottom),
            floor: innerHeight - insets.bottom,
            emoji: section.el.querySelectorAll('img.inline-img').length,
          };
        },
        { content: found.content, insets, size, saved: found.left.saved },
      );
      await page.close();
      const ok = back.emoji > 0 && Boolean(found.left.saved?.n) && Math.abs(back.heading - found.left.heading) <= 12 && back.bottom <= back.floor;
      results.push({
        ok,
        text: `${ok ? '✓' : '✗'} size ${size} read     an emoji ${where === 'heading' ? 'in the heading' : 'before the first words'} of “${short[2]}”, from the contents, then Continue reading in a new web view: its heading at y ${back.heading}, after the jump ${found.left.heading}, its first words at y ${back.words}${back.emoji ? '' : ', and no emoji in it'} (saved s${found.left.saved?.n ?? 'none'})`,
      });
    }
  }
  return results;
}

// Read again from the notes sheet, in Supercut and Outline: the page opens
// its folds for the new read, and the new notes fold it again, or Stop or a
// failed read puts the old ones back. Nothing held her line as the folds
// opened: in a web view that doesn't keep what shows in place, as on iOS
// 26, she was a quarter of the piece back, and the fold saved that place as
// hers (reader review of 4c6cf85). In Outline, holding it as the chapters
// opened left Stop or the notes a second later to fold them back with
// nothing holding it, and she landed at the end of the page (reader review
// of f9700cb). So each read ends inside the first second and after it, with
// WebKit's own anchoring and without. A second read of a piece ChatGPT gave
// chapters asks for notes on them as sections, and they come back that way.
async function readAgain(ending, lens) {
  const sections = notes.notes.chapters.map(chapter => ({ heading: chapter.title, summary: chapter.summary }));
  const reply = JSON.stringify({ keySentences: notes.notes.keySentences, collapseFolds: notes.notes.collapseFolds, sections, chapters: [] });
  const folds = reply.indexOf(']', reply.indexOf('"collapseFolds"')) + 1;
  const results = [];
  for (const when of [300, 2500]) {
    for (const anchoring of [false, true]) {
      for (const share of [0.3, 0.5, 0.7]) {
        const page = await reader();
        if (!anchoring) await page.addStyleTag({ content: 'html, body, * { overflow-anchor: none !important; }' });
        const r = await page.evaluate(
          async ({ content, notes, insets, share, ending, reply, folds, lens, when }) => {
            const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
            const { reader } = window.spine;
            const place = post => post && { n: post.n, ratio: post.ratio, ...(post.letter ? { letter: post.letter } : {}) };
            window.spine.command('open', { content, notes, settings: { lens, size: 19 }, access: { ready: true, consent: true }, insets, position: null });
            await pause(800);
            // She scrolls down by her own hand, stops, and her stop is saved.
            const to = (document.scrollingElement.scrollHeight - innerHeight) * share;
            for (let k = 1; k <= 8; k++) {
              window.dispatchEvent(new WheelEvent('wheel', { deltaY: 100 }));
              window.scrollTo(0, Math.round((to * k) / 8));
              await pause(40);
            }
            await pause(1200);
            const stopped = reader.topPlace();
            const stoppedAt = scrollY;
            window.spine.command('read', { force: true });
            await pause(when);
            const opened = reader.topPlace();
            const ask = window.__posts.find(post => post.type === 'ask' && post.kind === 'notes');
            if (!ask) return { error: 'the reader asked for no notes' };
            if (ending === 'notes') {
              window.spineNative.deliver(ask.id, { type: 'delta', text: reply.slice(0, folds) });
              await pause(600);
              window.spineNative.deliver(ask.id, { type: 'delta', text: reply.slice(folds) });
              window.spineNative.deliver(ask.id, { type: 'done', text: reply, model: 'check' });
            } else if (ending === 'stop') window.spine.command('stop');
            else window.spineNative.deliver(ask.id, { type: 'error', code: 'chatgpt-plan', message: 'ChatGPT Free can’t be used in other apps.' });
            await pause(1500);
            const after = reader.topPlace();
            const moved = Math.round(Math.abs(scrollY - stoppedAt));
            const folded = lens === 'outline' ? reader.article.root.querySelectorAll('.sec.foldable:not(.open)').length : reader.runs.length;
            const finished = window.__posts.some(post => post.type === 'meter' && post.finished);
            // She leaves, as the app's Back button has her. The app keeps the
            // last place posted.
            window.spine.command('save');
            window.spine.command('close');
            return { stopped, opened, after, moved, folded, finished, kept: place(window.__posts.filter(post => post.type === 'position').at(-1)) };
          },
          { content, notes, insets, share, ending, reply, folds, lens, when },
        );
        await page.close();
        // The same notes back, the very screen she had: the start of her
        // chapter over the note she was reading came back as her place.
        const screen = ending === 'notes' || r.moved <= 2;
        const ok = !r.error && r.folded > 0 && !r.finished && screen && same(r.kept, r.stopped) && same(r.opened, r.stopped) && same(r.after, r.stopped);
        const done = { notes: 'the new notes folded it', stop: 'Stop put the notes back', error: 'a failed read put the notes back' }[ending];
        results.push({
          ok,
          text: `${ok ? '✓' : '✗'} size 19 ${lens.padEnd(8)} Read again ${Math.round(share * 100)}% down, ${anchoring ? 'with' : 'without'} WebKit's anchoring, and ${done} ${when < 1000 ? 'in the first second' : 'after it'}: she stopped at ${spot(r.stopped)}, the page showed ${spot(r.opened)} and came back to ${spot(r.after)}, the app keeps ${spot(r.kept)}${screen ? '' : `, ${r.moved} points from the screen she had`}${r.folded ? '' : ', and nothing folded'}${r.finished ? ', and the piece was finished' : ''}${r.error ? `: ${r.error}` : ''}`,
        });
      }
    }
  }
  return results;
}

// Where a place's line is on the screen, or what stands for it in this lens:
// the pill that holds it in Supercut, its chapter's heading or note in
// Outline.
function lineTop(place) {
  const { reader } = window.spine;
  const sentence = reader.article.byId.get(`s${place.n}`);
  const letter = place.letter ? reader.letterAt(sentence, place.letter) : null;
  if (letter) {
    const range = document.createRange();
    range.setStart(letter.node, letter.at);
    range.setEnd(letter.node, letter.at + 1);
    const box = [...range.getClientRects()].find(rect => rect.height);
    if (box && reader.shows(letter.node.parentElement, box)) return { what: 'her line', top: Math.round(box.top) };
  }
  const shown = [...reader.article.root.querySelectorAll(`.s[data-s="${place.n}"]`)].find(element => reader.shows(element));
  if (shown) return { what: 'her sentence', top: Math.round(shown.getClientRects()[0].top) };
  const first = sentence.frags[0];
  if (reader.lens === 'outline') {
    const section = reader.article.sections.find(s => s.el === first.closest('.sec'));
    const stand = [section?.headingEl, section?.callout].find(element => element && reader.shows(element));
    return stand ? { what: 'her chapter', top: Math.round(stand.getClientRects()[0].top) } : { what: 'nothing', top: null };
  }
  const run = first.dataset.run ?? sentence.block.el.dataset.run;
  const pill = run && [...reader.article.root.querySelectorAll(`.pill[data-run="${run}"]`)].find(element => reader.shows(element));
  return pill ? { what: 'her pill', top: Math.round(pill.getClientRects()[0].top + parseFloat(getComputedStyle(pill).paddingTop)) } : { what: 'nothing', top: null };
}

// Read again, then she reads on six screens by her own hand while ChatGPT
// reads, perhaps changes lens or size, and Stop or a failed read ends it. Once
// a change of lens or size had let the reader place the page again, she went
// back six screens, to the line she had pressed Read again on. And a failed
// read in Outline after her own scroll moved her line as the lens went to
// Read and back, and saved the line it moved to (second reader review of
// f9700cb). A chapter picked in the contents, or the top, is where she asked
// to go, and only the reader's count of her moves keeps it: no check saw
// that count go (reader review of the second fixes to f9700cb).
async function readOn(lens, action, ending, anchoring) {
  const page = await reader();
  if (!anchoring) await page.addStyleTag({ content: 'html, body, * { overflow-anchor: none !important; }' });
  const r = await page.evaluate(
    async ({ content, notes, insets, lens, action, ending, lineTop }) => {
      const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
      const { reader } = window.spine;
      const where = eval(`(${lineTop})`);
      const place = post => post && { n: post.n, ratio: post.ratio, ...(post.letter ? { letter: post.letter } : {}) };
      const hand = async by => {
        const from = scrollY;
        for (let k = 1; k <= 12; k++) {
          window.dispatchEvent(new WheelEvent('wheel', { deltaY: 100 }));
          window.scrollTo(0, Math.round(from + (by * k) / 12));
          await pause(40);
        }
        await pause(1200);
      };
      window.spine.command('open', { content, notes, settings: { lens, size: 19 }, access: { ready: true, consent: true }, insets, position: null });
      await pause(800);
      await hand((document.scrollingElement.scrollHeight - innerHeight) * 0.3);
      const pressed = reader.topPlace();
      window.spine.command('read', { force: true });
      await pause(500);
      const ask = window.__posts.find(post => post.type === 'ask' && post.kind === 'notes');
      if (!ask) return { error: 'the reader asked for no notes' };
      // A jump or the top comes straight after Read again: scrolled by her
      // hand first, she has moved already, whatever the jump counts.
      const asked = action === 'jump' || action === 'top';
      if (!asked) await hand(innerHeight * 6);
      let mine = reader.topPlace();
      if (action === 'read') window.spine.command('lens', { lens: 'read' });
      else if (action === 'size') window.spine.command('appearance', { size: 21 });
      else if (action === 'jump') {
        // A chapter three on from hers in the contents, or three back.
        const { sections } = reader.article;
        const own = sections.findIndex(s => s.el === reader.article.byId.get(`s${mine.n}`).frags[0].closest('.sec'));
        window.spine.command('jump', { index: own + 3 < sections.length ? own + 3 : Math.max(0, own - 3) });
      } else if (action === 'top') window.spine.command('top');
      await pause(1200);
      // Where she asked to go is her place now.
      if (asked) mine = reader.topPlace();
      const before = where(mine);
      // Every lens the page goes to as the read ends: none, as Stop has it.
      const lenses = [];
      const setLens = reader.setLens.bind(reader);
      reader.setLens = (lens, options) => {
        lenses.push(lens);
        return setLens(lens, options);
      };
      if (ending === 'stop') window.spine.command('stop');
      else window.spineNative.deliver(ask.id, { type: 'error', code: 'network', message: 'ChatGPT couldn’t be reached.' });
      await pause(1500);
      reader.setLens = setLens;
      const after = where(mine);
      const finished = window.__posts.some(post => post.type === 'meter' && post.finished);
      const shows = reader.lens;
      // She leaves, as the app's Back button has her.
      window.spine.command('save');
      window.spine.command('close');
      return { pressed, mine, before, after, shows, lenses, finished, kept: place(window.__posts.filter(post => post.type === 'position').at(-1)) };
    },
    { content, notes, insets, lens, action, ending, lineTop: lineTop.toString() },
  );
  await page.close();
  const moved = r.after?.top === null || r.before?.top === null ? null : Math.abs(r.after.top - r.before.top);
  const want = action === 'read' ? 'read' : lens;
  const ok = !r.error && moved !== null && moved <= 40 && same(r.kept, r.mine) && r.shows === want && !r.lenses.length && !r.finished;
  const did = { none: '', read: ', went to Read', size: ', made the text bigger', jump: ' by picking a chapter in the contents', top: ' by going to the top' }[action];
  const done = { stop: 'Stop put the notes back', error: 'a failed read put the notes back' }[ending];
  return {
    ok,
    text: `${ok ? '✓' : '✗'} size 19 ${lens.padEnd(8)} Read again at ${spot(r.pressed)}, then she ${action === 'jump' || action === 'top' ? 'went' : 'read on'} to ${spot(r.mine)}${did}, ${anchoring ? 'with' : 'without'} WebKit's anchoring, and ${done}: ${r.after ? `${r.after.what} at ${r.after.top}, from ${r.before?.top}` : 'nothing'} in ${r.shows}${r.lenses?.length ? `, by way of ${r.lenses.join(' then ')}` : ''}, the app keeps ${spot(r.kept)}${r.finished ? ', and the piece was finished' : ''}${r.error ? `: ${r.error}` : ''}`,
  };
}

// The first read of a piece without headings of its own, in Outline: she
// reads the full text as the notes come, and the chapters ChatGPT suggests go
// in when they end. Their headings pushed her line down with nothing holding
// it, and the notes' holds kept the line pushed up to her: two sentences into
// a chapter, she landed on the chapter before (second reader review of
// f9700cb).
async function firstChapters(n, anchoring) {
  const page = await reader();
  if (!anchoring) await page.addStyleTag({ content: 'html, body, * { overflow-anchor: none !important; }' });
  const reply = JSON.stringify({ keySentences: notes.notes.keySentences, collapseFolds: notes.notes.collapseFolds, sections: [], chapters: notes.notes.chapters });
  const folds = reply.indexOf(']', reply.indexOf('"collapseFolds"')) + 1;
  const r = await page.evaluate(
    async ({ content, insets, n, reply, folds }) => {
      const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
      const { reader } = window.spine;
      window.spine.command('open', { content, notes: null, settings: { lens: 'outline', size: 19 }, access: { ready: true, consent: true }, insets, position: null });
      await pause(800);
      const ask = window.__posts.find(post => post.type === 'ask' && post.kind === 'notes');
      if (!ask) return { error: 'the reader asked for no notes' };
      window.spineNative.deliver(ask.id, { type: 'delta', text: reply.slice(0, folds) });
      await pause(600);
      // She scrolls by her own hand until sentence n's first line is just
      // under the top buttons, and stops.
      const frag = reader.article.byId.get(`s${n}`).frags[0];
      const to = Math.round(frag.getClientRects()[0].top + scrollY - (insets.top + 16));
      const from = scrollY;
      for (let k = 1; k <= 8; k++) {
        window.dispatchEvent(new WheelEvent('wheel', { deltaY: 100 }));
        window.scrollTo(0, Math.round(from + ((to - from) * k) / 8));
        await pause(40);
      }
      await pause(1200);
      const stopped = reader.topPlace();
      window.spineNative.deliver(ask.id, { type: 'delta', text: reply.slice(folds) });
      window.spineNative.deliver(ask.id, { type: 'done', text: reply, model: 'check' });
      await pause(1600);
      const top = reader.captureAnchor(insets.top + 14, 9);
      const sections = reader.article.sections;
      const shown = sections.findIndex(s => s.el === top?.section);
      const own = sections.findIndex(s => s.el === reader.article.byId.get(`s${stopped.n}`).frags[0].closest('.sec'));
      const finished = window.__posts.some(post => post.type === 'meter' && post.finished);
      window.spine.command('save');
      window.spine.command('close');
      const kept = window.__posts.filter(post => post.type === 'position').at(-1);
      return { stopped, shown, own, chapters: reader.chaptered, finished, kept: kept && { n: kept.n, ratio: kept.ratio, ...(kept.letter ? { letter: kept.letter } : {}) } };
    },
    { content, insets, n, reply, folds },
  );
  await page.close();
  const ok = !r.error && r.chapters && r.shown === r.own && same(r.kept, r.stopped) && !r.finished;
  return {
    ok,
    text: `${ok ? '✓' : '✗'} size 19 outline  first read, ${anchoring ? 'with' : 'without'} WebKit's anchoring, the chapters going in as she reads ${spot(r.stopped)} in chapter ${r.own}: the top shows chapter ${r.shown}, the app keeps ${spot(r.kept)}${r.chapters ? '' : ', and no chapters went in'}${r.finished ? ', and the piece was finished' : ''}${r.error ? `: ${r.error}` : ''}`,
  };
}

// Read again in Outline, and she flicks the page as the notes on the chapters
// below her line come. Each note held her line, and the next frames of her
// coast counted as the reader's: the hold took back what she had moved, 37
// points over three notes, where nothing above her had changed (second
// reader review of f9700cb).
async function flickBelow(anchoring) {
  const page = await reader();
  if (!anchoring) await page.addStyleTag({ content: 'html, body, * { overflow-anchor: none !important; }' });
  const sections = notes.notes.chapters.map(chapter => ({ heading: chapter.title, summary: chapter.summary }));
  const head = `{"keySentences":${JSON.stringify(notes.notes.keySentences)},"collapseFolds":${JSON.stringify(notes.notes.collapseFolds)},"sections":[`;
  // Her chapter, the fifth, comes last.
  const order = [0, 1, 2, 3, 5, 6, 7, 4];
  const prefixes = order.map((_, j) => head + order.slice(0, j + 1).map(i => JSON.stringify(sections[i])).join(','));
  const r = await page.evaluate(
    async ({ content, notes, insets, head, prefixes }) => {
      const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
      const { reader } = window.spine;
      window.spine.command('open', { content, notes, settings: { lens: 'outline', size: 19 }, access: { ready: true, consent: true }, insets, position: null });
      await pause(800);
      window.spine.command('read', { force: true });
      await pause(1500);
      const ask = window.__posts.filter(post => post.type === 'ask' && post.kind === 'notes').at(-1);
      if (!ask) return { error: 'the reader asked for no notes' };
      // She goes to the middle of the fifth chapter by her own hand.
      window.dispatchEvent(new WheelEvent('wheel', { deltaY: 100 }));
      window.scrollTo(0, scrollY + reader.article.byId.get('s310').frags[0].getClientRects()[0].top - (insets.top + 30));
      await pause(1200);
      let sent = '';
      const send = text => {
        window.spineNative.deliver(ask.id, { type: 'delta', text: text.slice(sent.length) });
        sent = text;
      };
      // The notes on the chapters above her come as she reads.
      send(head);
      await pause(600);
      for (let j = 0; j < 4; j++) {
        send(prefixes[j]);
        await pause(400);
      }
      await pause(1500);
      // Then she flicks: a touch, and the page coasts on after it, a little
      // every few milliseconds, as each note on a chapter below her comes.
      const letter = reader.captureAnchor()?.letter;
      if (!letter) return { error: 'no line at the top' };
      const y = () => {
        const range = document.createRange();
        range.setStart(letter.node, letter.at);
        range.setEnd(letter.node, letter.at + 1);
        return range.getClientRects()[0]?.top ?? null;
      };
      // What the reader scrolls by itself meanwhile, to hold a line.
      const held = [];
      const scrollBy = reader.scrollBy.bind(reader);
      reader.scrollBy = top => {
        if (Math.abs(top) >= 1) held.push(Math.round(top));
        return scrollBy(top);
      };
      const y0 = y();
      let moved = 0;
      let back = 0;
      const look = () => {
        const now = y();
        if (now !== null) back = Math.max(back, Math.round(now - (y0 - moved)));
      };
      for (let j = 4; j < 7; j++) {
        document.dispatchEvent(new Event('touchstart'));
        for (let k = 0; k < 52; k++) {
          const before = scrollY;
          window.scrollBy({ top: k < 4 ? 25 : 3, behavior: 'instant' });
          moved += scrollY - before;
          if (k === 4) send(prefixes[j]);
          await pause(k < 4 ? 16 : 4);
          look();
        }
        await pause(500);
        look();
      }
      reader.scrollBy = scrollBy;
      const finished = window.__posts.some(post => post.type === 'meter' && post.finished);
      return { moved: Math.round(moved), back, held, finished };
    },
    { content, notes, insets, head, prefixes },
  );
  await page.close();
  const ok = !r.error && r.moved > 600 && r.back <= 3 && !r.held.length && !r.finished;
  return {
    ok,
    text: `${ok ? '✓' : '✗'} size 19 outline  Read again, and she flicks ${r.moved ?? 0} points as the notes on three chapters below her come, ${anchoring ? 'with' : 'without'} WebKit's anchoring: the page took back ${r.back ?? '?'} points of it${r.held?.length ? `, the reader scrolling ${r.held.join(', ')} by itself` : ''}${r.finished ? ', and the piece was finished' : ''}${r.error ? `: ${r.error}` : ''}`,
  };
}

// Read again in Outline, the notes coming one chapter at a time, as she reads
// on into the second-to-last chapter after its note folded it. The last
// chapter's note, below her line, folded the page's end onto her screen, and
// the piece was marked Finished while she read (reader review of the second
// fixes to f9700cb).
async function belowFinish(size, down) {
  const page = await reader();
  await page.addStyleTag({ content: 'html, body, * { overflow-anchor: none !important; }' });
  const sections = notes.notes.chapters.map(chapter => ({ heading: chapter.title, summary: chapter.summary }));
  const reply = JSON.stringify({ keySentences: notes.notes.keySentences, collapseFolds: notes.notes.collapseFolds, sections, chapters: [] });
  const head = `{"keySentences":${JSON.stringify(notes.notes.keySentences)},"collapseFolds":${JSON.stringify(notes.notes.collapseFolds)},"sections":[`;
  const prefixes = sections.map((_, j) => head + sections.slice(0, j + 1).map(section => JSON.stringify(section)).join(','));
  const r = await page.evaluate(
    async ({ content, notes, insets, size, down, reply, head, prefixes }) => {
      const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
      const { reader } = window.spine;
      const hand = async by => {
        const from = scrollY;
        for (let k = 1; k <= 12; k++) {
          window.dispatchEvent(new WheelEvent('wheel', { deltaY: 100 }));
          window.scrollTo(0, Math.round(from + (by * k) / 12));
          await pause(40);
        }
        await pause(1200);
      };
      window.spine.command('open', { content, notes, settings: { lens: 'outline', size }, access: { ready: true, consent: true }, insets, position: null });
      await pause(800);
      window.spine.command('read', { force: true });
      await pause(1500);
      const ask = window.__posts.filter(post => post.type === 'ask' && post.kind === 'notes').at(-1);
      if (!ask) return { error: 'the reader asked for no notes' };
      // She goes to the heading of the second-to-last chapter by her own hand.
      const { sections } = reader.article;
      const heading = sections.at(-2).headingEl;
      await hand(heading.getBoundingClientRect().top - (insets.top + 16));
      let sent = '';
      const send = text => {
        window.spineNative.deliver(ask.id, { type: 'delta', text: text.slice(sent.length) });
        sent = text;
      };
      send(head);
      await pause(400);
      for (const prefix of prefixes.slice(0, -1)) {
        send(prefix);
        await pause(400);
      }
      await pause(1200);
      // She reads on a little, then the last chapter's note comes.
      await hand(down);
      send(prefixes.at(-1));
      window.spineNative.deliver(ask.id, { type: 'done', text: reply, model: 'check' });
      await pause(1500);
      const finished = window.__posts.some(post => post.type === 'meter' && post.finished);
      window.spine.command('save');
      window.spine.command('close');
      const kept = window.__posts.filter(post => post.type === 'position').at(-1);
      return { finished, kept: kept && { n: kept.n, ratio: kept.ratio } };
    },
    { content, notes, insets, size, down, reply, head, prefixes },
  );
  await page.close();
  const ok = !r.error && !r.finished && Boolean(r.kept) && r.kept.ratio < 0.985;
  return {
    ok,
    text: `${ok ? '✓' : '✗'} size ${size} outline  Read again, the notes coming a chapter at a time as she reads ${down} points into the second-to-last chapter: ${r.finished ? 'the piece was finished, ' : ''}the app keeps ${spot(r.kept)}${r.kept ? ` at ${(r.kept.ratio * 100).toFixed(1)}%` : ''}${r.error ? `: ${r.error}` : ''}`,
  };
}

// Up next sits past the end, and a tap on it reads the piece to its end, as
// the app saves it. Her place, posted after the tap as the reader closed,
// undid that whenever she had scrolled to the card herself, short of the end
// on a short piece (app review of 4c6cf85).
async function upNext() {
  const results = [];
  const page = await reader();
  const found = await page.evaluate(args => window.spine.command('extract', args), { html: piece({ headings: short }), url: 'https://harbour.example/keepers-questions' });
  for (const size of [19, 40]) {
    const r = await page.evaluate(
      async ({ content, insets, size }) => {
        const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
        const { reader } = window.spine;
        window.spine.command('open', { content, settings: { lens: 'read', size, autoRead: false }, access: {}, insets, position: null });
        window.spine.command('upNext', { title: 'The lamp room', source: 'Harbour Notes · 6 min' });
        await pause(300);
        const card = reader.article.root.querySelector('.up-next');
        // She scrolls down by her own hand until the whole card shows.
        const to = scrollY + card.getBoundingClientRect().bottom - (innerHeight - insets.bottom) + 8;
        for (let k = 1; k <= 8; k++) {
          window.dispatchEvent(new WheelEvent('wheel', { deltaY: 100 }));
          window.scrollTo(0, Math.round((to * k) / 8));
          await pause(40);
        }
        await pause(1200);
        const share = scrollY / (document.scrollingElement.scrollHeight - innerHeight);
        // Until the tap, her place saves as ever: in the same page, after the
        // tap on the last piece too.
        window.__posts.length = 0;
        reader.savePositionNow();
        const before = window.__posts.filter(post => post.type === 'position').length;
        window.__posts.length = 0;
        card.click();
        window.spine.command('save');
        window.spine.command('close');
        return { share, before, posts: window.__posts.map(post => post.type).filter(type => type === 'next' || type === 'position') };
      },
      { content: found, insets, size },
    );
    const ok = r.before === 1 && r.posts.join() === 'next';
    results.push({
      ok,
      text: `${ok ? '✓' : '✗'} size ${size} read     Up next, tapped once she scrolled to it herself ${(r.share * 100).toFixed(1)}% down: ${r.before ? 'her place saves before the tap, and ' : 'her place doesn’t save before the tap, and '}the reader posts ${r.posts.join(', then ') || 'nothing'}`,
    });
  }
  await page.close();
  return results;
}

const all = (
  await Promise.all([
    ...[19, 21, 40].map(size),
    ...[19, 40].map(size => leaveAndReturn(size)),
    leaveAndReturn(14, { font: 'sans', leading: 'compact' }),
    ...[19, 21, 40].map(roundTrip),
    pieces(),
    early(),
    ...[19, 40].map(inside),
    ...[19, 40].map(pills),
    latePicture(),
    toggles(),
    lensOnly(),
    share(),
    ...[19, 40].map(rightToLeft),
    liveNotes(),
    emojiStart(),
    ...['notes', 'stop', 'error'].flatMap(ending => ['supercut', 'outline'].map(lens => readAgain(ending, lens))),
    ...['supercut', 'outline'].flatMap(lens => ['none', 'read', 'size'].flatMap(action => ['stop', 'error'].map(ending => readOn(lens, action, ending, false)))),
    ...['supercut', 'outline'].flatMap(lens => ['stop', 'error'].map(ending => readOn(lens, 'read', ending, true))),
    ...['supercut', 'outline'].flatMap(lens => ['jump', 'top'].flatMap(action => ['stop', 'error'].flatMap(ending => [false, true].map(anchoring => readOn(lens, action, ending, anchoring))))),
    ...[14, 16].flatMap(size => [250, 350].map(down => belowFinish(size, down))),
    ...[207, 293, 343].flatMap(n => [false, true].map(anchoring => firstChapters(n, anchoring))),
    ...[false, true].map(flickBelow),
    upNext(),
  ])
).flat();
await browser.close();
for (const { text } of all) console.log(text);
const failures = all.filter(result => !result.ok);
if (failures.length) {
  console.log(`\n${failures.length} of ${all.length} checks failed: an opening misses where she left off, leaving again moves the place, or a move in the first second didn't stay`);
  process.exit(1);
}
console.log(`\nAll ${all.length} checks passed: every opening put her back where she left off`);
