// Checks what VoiceOver can read in the outline: a folded section's heading
// and note, but not the text folded away under the note, which the page still
// lays out out of sight. That text comes back when the section opens, when
// every section opens, and in every other lens. In WebKit at iPhone size, with
// the sample essay and its notes, reading the page's accessibility tree as
// Playwright's aria snapshot sees it.
//
//   node ios/web/build.mjs --dev && node ios/web/test/outline-voiceover.mjs
import assert from 'node:assert/strict';
import { webkit } from 'playwright';
import { readFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const web = resolve(here, '../../Spine/Web');
const sample = resolve(here, '../../Spine/Sample');
const content = JSON.parse(await readFile(join(sample, 'self-reliance-article.json'), 'utf8'));
const notes = JSON.parse(await readFile(join(sample, 'self-reliance-notes.json'), 'utf8'));

const browser = await webkit.launch();
const page = await browser.newPage({ viewport: { width: 402, height: 874 } });
await page.addInitScript(() => {
  window.__posts = [];
  window.webkit = { messageHandlers: { spine: { postMessage: m => window.__posts.push(m) }, spineReply: { postMessage: async () => null } } };
});
await page.route('**/*', route => (route.request().url().startsWith('file:') ? route.continue() : route.abort()));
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
// Long enough for a section to finish opening.
const settle = () => page.waitForTimeout(800);
const flat = text => text.replace(/[\s"'\\]+/g, ' ').trim();
// What VoiceOver can reach in the piece, as one line of text.
const heard = async () => flat(await page.locator('.doc').ariaSnapshot());
const open = async (lens, access = {}) => {
  await command('open', { content, notes, settings: { lens }, access, insets: { top: 110, bottom: 104 } });
  await settle();
};

// Each section with a note: its heading, its note, and words from its first
// and last paragraphs, taken from one run of text so no link splits them, and
// not ones its note quotes.
await open('read');
const sections = await page.evaluate(() => {
  const { reader } = window.spine;
  const words = (text, n) => text.replace(/\s+/g, ' ').trim().split(' ').slice(0, n).join(' ');
  const runs = section => {
    const note = section.note.textContent.replace(/\s+/g, ' ');
    const walker = document.createTreeWalker(section.body, NodeFilter.SHOW_TEXT);
    const found = [];
    while (walker.nextNode()) {
      const run = words(walker.currentNode.textContent, 6);
      if (run.split(' ').length === 6 && !note.includes(run)) found.push(run);
    }
    return found;
  };
  return reader.article.sections
    .filter(section => reader.outline.summaries.has(section.index))
    .map(section => ({
      index: section.index,
      heading: section.heading,
      note: words(section.note.textContent, 8),
      first: runs(section)[0],
      last: runs(section).at(-1),
    }));
});
const has = (text, words) => text.includes(flat(words));
// The sections whose last paragraph VoiceOver reads, or doesn't.
const loud = (text, list = sections) => list.filter(section => has(text, section.last)).map(section => section.heading);
const quiet = (text, list = sections) => list.filter(section => !has(text, section.last)).map(section => section.heading);
const none = (headings, what) => assert.equal(headings.length, 0, `${what}: ${headings.join('; ')}`);
console.log(`${sections.length} sections with notes`);

await command('lens', { lens: 'outline' });
await settle();
const outline = await heard();
await check(`in the outline, VoiceOver reads each of the ${sections.length} folded sections’ heading and note`, () => {
  for (const section of sections) {
    assert.ok(has(outline, section.heading), `no heading “${section.heading}”`);
    assert.ok(has(outline, section.note), `no note under “${section.heading}”`);
  }
});
await check('the end of each folded section sits under its note, out of sight', async () => {
  const seen = await page.evaluate(
    indexes =>
      indexes.filter(index => {
        const section = window.spine.reader.article.sections[index];
        const sentences = section.body.querySelectorAll('.s');
        return sentences[sentences.length - 1].getBoundingClientRect().top < section.body.getBoundingClientRect().bottom;
      }),
    sections.map(section => section.index),
  );
  assert.deepEqual(seen, []);
});
await check('VoiceOver doesn’t read the text folded under the notes', () => none(loud(outline), 'it reads the end of'));

// She taps the second section's note.
const second = sections[1];
await page.locator('.callout').filter({ hasText: second.note }).click();
await settle();
const afterTap = await heard();
await check('tapping a note gives VoiceOver its whole section', () => {
  assert.ok(has(afterTap, second.first), `no “${second.first}”`);
  assert.ok(has(afterTap, second.last), `no “${second.last}”`);
});
await check('the sections still folded stay out of VoiceOver’s way', () =>
  none(loud(afterTap, sections.filter(section => section !== second)), 'it reads the end of'),
);

// She folds it again from its heading.
await page.locator('.sec.open > .sec-title').filter({ hasText: second.heading }).click();
await settle();
await check('folding it again from its heading hides its text again', async () => none(loud(await heard()), 'it reads the end of'));

// Every section opens, then folds again.
await command('toggleAll');
await settle();
await check('opening every section gives VoiceOver all of them', async () => none(quiet(await heard()), 'it misses the end of'));
await command('toggleAll');
await settle();
await check('folding every section hides them all again', async () => none(loud(await heard()), 'it reads the end of'));

// Out of the outline, every lens shows the whole text.
for (const lens of ['read', 'skim', 'supercut']) {
  await command('lens', { lens: 'outline' });
  await settle();
  await command('lens', { lens });
  await settle();
  await check(`in ${lens}, no section's text is hidden from VoiceOver`, async () => {
    assert.equal(await page.locator('.sec-body[aria-hidden]').count(), 0);
    if (lens === 'read') none(quiet(await heard()), 'it misses the end of');
  });
}

// A piece that opens in the outline folds as its notes arrive.
await open('outline');
await check('opened in the outline, VoiceOver doesn’t read the folded text', async () => none(loud(await heard()), 'it reads the end of'));

// Signed in and agreed, she asks ChatGPT to read again from the outline: the
// old notes go, so the whole text shows while the new ones come.
await open('outline', { ready: true, consent: true });
await command('read', { force: true });
await settle();
const rereading = await page.evaluate(() => ({ ai: window.spine.reader.ai.state, notes: window.spine.reader.outline.summaries.size }));
await check('reading again from the outline, VoiceOver reads all the text the page shows', async () => {
  assert.equal(rereading.ai, 'reading');
  assert.equal(rereading.notes, 0);
  none(quiet(await heard()), 'it misses the end of');
});

await browser.close();
console.log(results.join('\n'));
if (results.some(line => line.startsWith('✗'))) process.exit(1);
