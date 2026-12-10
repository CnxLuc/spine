// Checks that changing lens never marks a piece finished, while reading to
// the end still does. The app marks a piece finished once the reader saves a
// position past 98.5% of the page (ArticleRecord.read(to:)), and the top bar
// says "Finished" when the meter says so. In WebKit at iPhone size.
//
// The piece here ends with a long list of notes, which Outline folds to its
// heading: from that heading in Read, changing to Outline leaves the reader
// nowhere to put the page but its very end. There, a picture that fails to
// load long after the change shrinks the page, and the browser pins it to its
// new end: that isn't the person scrolling either. The sample essay is
// checked too, from the chapter where the first testers met "Finished", and,
// with Dario Amodei's essay (dario.mjs), from bulleted chapters at the
// largest reading sizes, where a list indents its text far in, and from the
// footnotes at the end, which have no sentences. From near the end of Dario's
// essay, no change of lens, in any of the 12 directions, finishes it. And a
// piece read to its end keeps saying Finished after a change of lens made
// there, however far from the end the new lens leaves the page, until the
// person scrolls back herself: the sample essay, in all 12 directions. Going
// back to the top from the contents, she sees what's left again.
//
//   node ios/web/build.mjs --dev && node ios/web/test/lens-finish.mjs
import assert from 'node:assert/strict';
import { webkit } from 'playwright';
import { readFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { dario } from './dario.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const web = resolve(here, '../../Spine/Web');
const sample = resolve(here, '../../Spine/Sample');
const essay = JSON.parse(await readFile(join(sample, 'self-reliance-article.json'), 'utf8'));
const essayNotes = JSON.parse(await readFile(join(sample, 'self-reliance-notes.json'), 'utf8'));
const insets = { top: 110, bottom: 104 };
const END = 0.985;

const sections = [
  ['The light', [
    'The lighthouse at the end of the harbour wall was built in 1868. For most of its life a keeper lived in the cottage at its foot. Four times a night the keeper climbed the stairs to wind the clockwork that turned the lens.',
    'The lens itself came from a workshop in Paris, packed in straw and carried out along the wall on a cart. It weighed more than the cart. Two horses and eleven men brought it to the foot of the tower.',
    'On a clear night the beam carried nineteen miles. Fishermen out past the point said they could read by it. The keepers said nobody ever tried.',
  ]],
  ['The logs', [
    'Keepers kept a log of every ship that passed, every change in the weather and every visitor who came out along the wall. The logs survive in the county archive. They are bound in green cloth, one volume for each year.',
    'Reading them in order, you notice how little changed from one decade to the next. The same boats went out at the same hours. The same storms came in from the west each autumn.',
    'Then, in the spring of 1921, the handwriting changes. The new keeper wrote less about the ships and more about the light itself. She wanted to know how far it carried, and why the fog swallowed it.',
  ]],
  ['The notebook', [
    'She had been a schoolteacher before the war, and she treated the log as a lesson plan. Each entry begins with a question. Most end with an answer she found by walking the coast with a lamp and a notebook.',
    'Her measurements were good enough that the harbour board used them when they argued for a brighter lens. The letter that won the argument quotes her log three times. It never mentions her name.',
    'The fisherman’s daughter who later lived in the cottage kept her own notebook. In it she copied the old keeper’s questions, one a week, and tried to answer them herself.',
  ]],
];
const notes = Array.from({ length: 14 }, (_, i) => `County archive, harbour board papers, box ${i + 3}, folder ${i + 11}: letters and accounts for the year ${1921 + i}.`);
const piece = extra => `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>The keeper's questions</title>
<meta property="og:site_name" content="Harbour Notes"></head><body><main><article>
<h1>The keeper's questions</h1>
${sections.map(([heading, paragraphs]) => `<h2>${heading}</h2>\n${paragraphs.map(text => `<p>${text}</p>`).join('\n')}`).join('\n')}
${extra}
<h2>Notes</h2>
<ol>${notes.map(text => `<li>${text}</li>`).join('')}</ol>
</article></main></body></html>`;
const html = piece('');
// The same piece with a picture before the notes, in a section with no note,
// so the outline shows it whole.
const picture = 'https://harbour.example/lamp-room.jpg';
const pictured = piece(`<h2>The lamp room</h2>\n<figure><img src="${picture}" width="1200" height="900" alt="The lamp room"><figcaption>The lamp room in 1921.</figcaption></figure>`);

const browser = await webkit.launch();
const page = await browser.newPage({ viewport: { width: 402, height: 874 } });
await page.addInitScript(() => {
  window.__posts = [];
  window.webkit = { messageHandlers: { spine: { postMessage: m => window.__posts.push(m) }, spineReply: { postMessage: async () => null } } };
});
// The picture fails to load only when the check says so.
let failPicture;
const pictureFails = new Promise(done => (failPicture = done));
await page.route('**/*', async route => {
  const url = route.request().url();
  if (url.startsWith('file:')) return route.continue();
  if (url === picture) await pictureFails;
  return route.abort();
});
await page.goto(pathToFileURL(join(web, 'reader.html')).href);
await page.waitForFunction(() => window.__posts.some(post => post.type === 'ready'), null, { timeout: 10000 });

const results = [];
const check = async (name, fn) => {
  try {
    await fn();
    results.push(`✓ ${name}`);
  } catch (error) {
    results.push(`✗ ${name}: ${error.message.split('\n')[0]}`);
  }
};
const command = (name, args) => page.evaluate(({ name, args }) => window.spine.command(name, args), { name, args });
// Long enough for a scroll to rest and its position to be saved.
const rest = () => page.waitForTimeout(1300);
// What the app heard since the last look: whether the top bar said
// "Finished", and the furthest position saved.
const heard = () =>
  page.evaluate(() => {
    const posts = window.__posts.splice(0);
    const max = document.scrollingElement.scrollHeight - innerHeight;
    return {
      at: max > 0 ? scrollY / max : 0,
      finished: posts.some(post => post.type === 'meter' && post.finished),
      unfinished: posts.some(post => post.type === 'meter' && !post.finished),
      lastMeter: posts.filter(post => post.type === 'meter').at(-1)?.finished ?? null,
      furthest: Math.max(-1, ...posts.filter(post => post.type === 'position').map(post => post.ratio)),
    };
  });
// The person scrolls, as a finger would: down to a place, or to the end.
const scrollTo = y => page.evaluate(y => window.scrollTo(0, y === 'end' ? document.scrollingElement.scrollHeight : y), y);

// The piece with notes for each section, saved as Spine saves them.
const content = await command('extract', { html, url: 'https://harbour.example/keepers-questions' });
await command('open', { content, settings: { lens: 'read', autoRead: false }, access: {}, insets });
const fingerprint = await page.evaluate(() => window.spine.reader.article.fingerprint);
const saved = {
  v: 1,
  fingerprint,
  notes: {
    keySentences: ['s1', 's4', 's7', 's10', 's13', 's16', 's19', 's22', 's25'],
    collapseFolds: [],
    sections: {
      0: 'The tower’s lens came from Paris, and its beam carried nineteen miles.',
      1: 'The logs barely change for decades, until a new keeper starts asking about the light.',
      2: 'Her questions outlived her name, copied out by the girl who came after.',
    },
  },
  asked: [],
  bridges: {},
};
const open = lens => command('open', { content, notes: saved, settings: { lens }, access: {}, insets });

await open('read');
await page.waitForTimeout(400);
// She reads down to the notes at the end, their heading at the top of the screen.
await page.evaluate(insets => {
  const heading = [...document.querySelectorAll('.sec-title')].find(h => h.textContent.trim() === 'Notes');
  const box = heading.getBoundingClientRect();
  window.scrollTo(0, scrollY + box.top + box.height / 2 - (insets.top + 24));
}, insets);
await rest();
const reading = await heard();
await command('lens', { lens: 'outline' });
await rest();
const switched = await heard();
await command('save');
const closing = await heard();
console.log('reading:', JSON.stringify(reading));
console.log('after the change to Outline:', JSON.stringify(switched));
console.log('saved on the way out:', JSON.stringify(closing));

await check('reading down to the notes, she is not yet at the end', () => {
  assert.ok(reading.at < END, `already at ${reading.at}`);
  assert.equal(reading.finished, false);
});
await check('changing to Outline leaves the page at its end, where the reader put it', () => assert.ok(switched.at > END, `at ${switched.at}`));
await check('the top bar doesn’t say Finished after the change of lens', () => assert.equal(switched.finished, false));
await check('no position past the end is saved after the change of lens', () => assert.ok(switched.furthest <= END, `saved ${switched.furthest}`));
await check('no position past the end is saved when she leaves the piece there', () => assert.ok(closing.furthest <= END, `saved ${closing.furthest}`));

// From there, she scrolls up a little and reads on to the end herself.
await scrollTo(Math.max(0, (await page.evaluate(() => scrollY)) - 300));
await page.waitForTimeout(300);
await scrollTo('end');
await rest();
const readOn = await heard();
console.log('reading on to the end in Outline:', JSON.stringify(readOn));
await check('reading on to the end of the outline herself finishes the piece', () => {
  assert.equal(readOn.lastMeter, true);
  assert.ok(readOn.furthest > END, `saved ${readOn.furthest}`);
});
await command('close');
await heard();

await open('read');
await page.waitForTimeout(400);
await heard();
await scrollTo('end');
await rest();
const readToEnd = await heard();
console.log('reading to the end in Read:', JSON.stringify(readToEnd));
await check('reading to the end in Read finishes the piece', () => {
  assert.equal(readToEnd.lastMeter, true);
  assert.ok(readToEnd.furthest > END, `saved ${readToEnd.furthest}`);
});
// Finished, she changes to Supercut there: the piece is still finished.
await command('lens', { lens: 'supercut' });
await rest();
const finishedThenSupercut = await heard();
console.log('read to the end, then Supercut there:', JSON.stringify(finishedThenSupercut));
await check('read to the end, then changed to Supercut there, the top bar still says Finished', () => {
  assert.ok(finishedThenSupercut.at > END, `at ${finishedThenSupercut.at}`);
  assert.equal(finishedThenSupercut.unfinished, false);
});
await command('close');
await heard();

// The sample essay, in Skim partway into “Who is the Trustee?”, then Outline.
await command('open', { content: essay, notes: essayNotes, settings: { lens: 'skim' }, access: {}, insets });
await page.waitForTimeout(400);
await page.evaluate(insets => {
  const { reader } = window.spine;
  const section = reader.article.sections.find(s => s.heading === 'Who is the Trustee?');
  const box = section.el.getBoundingClientRect();
  window.scrollTo(0, scrollY + box.top + box.height * 0.35 - insets.top);
}, insets);
await rest();
await heard();
await command('lens', { lens: 'outline' });
await rest();
const trustee = await heard();
await command('save');
const trusteeOut = await heard();
console.log('the sample, Skim to Outline in “Who is the Trustee?”:', JSON.stringify(trustee), JSON.stringify(trusteeOut));
await check('the sample, changed from Skim to Outline in its fourth chapter, isn’t finished', () => {
  assert.equal(trustee.finished, false);
  assert.ok(Math.max(trustee.furthest, trusteeOut.furthest) <= END, `saved ${Math.max(trustee.furthest, trusteeOut.furthest)}`);
});
await command('close');
await heard();

// The piece with a picture before its notes. From the notes' heading in Read,
// Outline leaves the page at its end. Well after the change, the picture
// fails to load and goes, and the page, shorter, keeps to its new end.
const picturedContent = await command('extract', { html: pictured, url: 'https://harbour.example/keepers-questions' });
await command('open', { content: picturedContent, settings: { lens: 'read', autoRead: false }, access: {}, insets });
const picturedNotes = { ...saved, fingerprint: await page.evaluate(() => window.spine.reader.article.fingerprint) };
await command('open', { content: picturedContent, notes: picturedNotes, settings: { lens: 'read' }, access: {}, insets });
await page.waitForTimeout(400);
await page.evaluate(insets => {
  const heading = [...document.querySelectorAll('.sec-title')].find(h => h.textContent.trim() === 'Notes');
  const box = heading.getBoundingClientRect();
  window.scrollTo(0, scrollY + box.top + box.height / 2 - (insets.top + 24));
}, insets);
await rest();
await heard();
await command('lens', { lens: 'outline' });
await page.waitForTimeout(1500);
const beforeFailing = await page.evaluate(() => ({ height: document.scrollingElement.scrollHeight, figure: !document.querySelector('figure').hidden }));
failPicture();
await page.waitForFunction(() => document.querySelector('figure').hidden);
await rest();
const late = await heard();
await command('save');
const lateOut = await heard();
const afterFailing = await page.evaluate(() => document.scrollingElement.scrollHeight);
console.log('a picture fails to load 1.5 s after the change to Outline:', JSON.stringify({ ...late, height: [beforeFailing.height, afterFailing] }), JSON.stringify(lateOut));
await check('a picture that fails to load after the change to Outline shortens the page, at its end', () => {
  assert.ok(beforeFailing.figure && afterFailing < beforeFailing.height, `${beforeFailing.height} → ${afterFailing}`);
  assert.ok(late.at > END, `at ${late.at}`);
});
await check('the page keeping to its new end, without the person, finishes nothing', () => {
  assert.equal(late.finished, false);
  assert.ok(Math.max(late.furthest, lateOut.furthest) <= END, `saved ${Math.max(late.furthest, lateOut.furthest)}`);
});
await command('close');
await heard();

// Changes of lens from a long piece, at a reading size, from a place in it:
// a share of the way into a section, or into the notes at the end. Whether
// the app heard Finished or a position past the end before she leaves.
const fromPlace = async ({ content, notes, size, section, notesAt, depth, from = 'read', to }) => {
  await command('open', { content, notes, settings: { lens: from, size, autoRead: false }, access: {}, insets });
  await page.waitForTimeout(500);
  await page.evaluate(
    ({ section, notesAt, depth, insets }) => {
      const { reader } = window.spine;
      const where = notesAt ? reader.article.sections.find(s => s.back) : reader.article.sections.find(s => s.index === section);
      const box = where.el.getBoundingClientRect();
      window.scrollTo(0, box.top + scrollY + box.height * (notesAt ?? depth) - insets.top - (notesAt ? 0 : 24));
    },
    { section, notesAt, depth, insets },
  );
  await rest();
  const was = await heard();
  await command('lens', { lens: to });
  await page.waitForTimeout(2000);
  await command('save');
  const now = await heard();
  await command('close');
  await heard();
  return { from: was.at, at: now.at, finished: now.finished, furthest: now.furthest };
};
const long = await dario(page);
const finishes = [];
// Bulleted chapters at the largest reading sizes: Dario's “Basic assumptions
// and framework” and “1. Biology and health”, and the sample's lists.
for (const size of [49, 53, 59]) {
  for (const [section, depth] of [[1, 0.2], [2, 0.7]]) {
    finishes.push([`Dario’s essay at size ${size}, Read to Outline ${depth * 100}% into section ${section}`, await fromPlace({ ...long, size, section, depth, to: 'outline' })]);
  }
}
for (const [section, depth] of [[5, 0.2], [6, 0.5]]) {
  finishes.push([`the sample at size 59, Read to Outline ${depth * 100}% into chapter ${section}`, await fromPlace({ content: essay, notes: essayNotes, size: 59, section, depth, to: 'outline' })]);
}
// The footnotes at the end of Dario's essay, which have no sentences.
for (const to of ['supercut', 'outline']) {
  for (const notesAt of [0.3, 0.6]) {
    finishes.push([`Dario’s essay at size 19, Read to ${to} ${notesAt * 100}% into the footnotes`, await fromPlace({ ...long, size: 19, notesAt, to })]);
  }
}
// Every change of lens, from near the end of Dario's essay at the default
// size: into the footnotes, or, in the outline, which folds them to their
// heading and ends within a screen of the last chapter, into the chapter
// before it.
const LENSES = ['read', 'skim', 'supercut', 'outline'];
const directions = LENSES.flatMap(from => LENSES.filter(to => to !== from).map(to => [from, to]));
// The last section with a note of its own: the footnotes have none.
const lastChapter = Math.max(...Object.keys(long.notes.notes.sections).map(Number));
for (const [from, to] of directions) {
  const place = from === 'outline' ? { section: lastChapter - 1, depth: 0.5 } : { notesAt: 0.6 };
  finishes.push([`Dario’s essay at size 19, ${from} to ${to} ${from === 'outline' ? 'halfway into the chapter before the last' : '60% into the footnotes'}`, await fromPlace({ ...long, size: 19, ...place, from, to })]);
}
for (const [name, result] of finishes) {
  console.log(`${name}:`, JSON.stringify(result));
  await check(`${name} finishes nothing`, () => {
    assert.ok(result.from < END, `she was already at the end, ${result.from}`);
    assert.equal(result.finished, false);
    assert.ok(result.furthest <= END, `saved ${result.furthest}`);
  });
}

// Every change of lens, from the end of the sample essay at the default
// size, read to there in the lens it changes from. However far from the end
// the new lens leaves the page, the top bar keeps saying Finished, until she
// scrolls back herself.
for (const [from, to] of directions) {
  await command('open', { content: essay, notes: essayNotes, settings: { lens: from, size: 19, autoRead: false }, access: {}, insets });
  await page.waitForTimeout(400);
  await heard();
  await scrollTo('end');
  await rest();
  const readToEnd = await heard();
  await command('lens', { lens: to });
  await rest();
  const changed = await heard();
  await scrollTo(await page.evaluate(() => Math.round(0.5 * (document.scrollingElement.scrollHeight - innerHeight))));
  await rest();
  const back = await heard();
  await command('close');
  await heard();
  console.log(`the sample, read to the end in ${from}, then ${to} there, then back:`, JSON.stringify(readToEnd), JSON.stringify(changed), JSON.stringify(back));
  await check(`the sample, read to the end in ${from}, still says Finished after the change to ${to} there, until she scrolls back`, () => {
    assert.equal(readToEnd.lastMeter, true, 'reading to the end didn’t finish it');
    assert.equal(changed.unfinished, false, `the top bar stopped saying Finished, at ${changed.at.toFixed(4)}`);
    assert.equal(back.lastMeter, false, `the top bar still says Finished, back at ${back.at.toFixed(4)}`);
  });
}

// Read to the end, she goes back to the top from the contents, at once with
// Reduce Motion on: the top bar says what's left again.
await page.emulateMedia({ reducedMotion: 'reduce' });
await command('open', { content: essay, notes: essayNotes, settings: { lens: 'read', size: 19, autoRead: false }, access: {}, insets });
await page.waitForTimeout(400);
await heard();
await scrollTo('end');
await rest();
const finishedThere = await heard();
await command('top');
await rest();
const startedOver = await heard();
await command('close');
await heard();
await page.emulateMedia({ reducedMotion: null });
console.log('the sample, read to the end, then back to the top:', JSON.stringify(finishedThere), JSON.stringify(startedOver));
await check('the sample, read to the end, then back to the top from the contents, no longer says Finished', () => {
  assert.equal(finishedThere.lastMeter, true, 'reading to the end didn’t finish it');
  assert.ok(startedOver.at < 0.01, `at ${startedOver.at.toFixed(4)}`);
  assert.equal(startedOver.lastMeter, false);
});

await browser.close();
console.log(results.join('\n'));
if (results.some(line => line.startsWith('✗'))) process.exit(1);
