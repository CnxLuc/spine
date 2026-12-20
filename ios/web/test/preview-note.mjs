// Checks a piece the site keeps for subscribers, from its page to its end in
// the reader: the extractor flags it as a preview, the reader says at the end
// that Spine has only the part the site shows everyone and how to bring the
// rest, and the top bar never calls it finished. A whole piece shows no such
// note and is finished at its end. In WebKit at iPhone size; screenshots of
// the end go to test/out/ios.
//
//   node ios/web/build.mjs --dev && node ios/web/test/preview-note.mjs
import assert from 'node:assert/strict';
import { webkit } from 'playwright';
import { mkdir } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const web = resolve(here, '../../Spine/Web');
const out = resolve(here, '../../../test/out/ios');
await mkdir(out, { recursive: true });

const paragraphs = [
  'The lighthouse at the end of the harbour wall was built in 1868, and for most of its life a keeper lived in the cottage at its foot, climbing the stairs four times a night to wind the clockwork that turned the lens.',
  'Keepers kept a log of every ship that passed, every change in the weather and every visitor who came out along the wall. The logs survive in the county archive, bound in green cloth, one volume for each year.',
  'Reading them in order, you notice how little changed from one decade to the next. The same fishing boats went out at the same hours, the same storms came in from the west each autumn, and the same complaints about the oil appear again and again.',
  'Then, in the spring of 1921, the handwriting changes. The new keeper wrote less about the ships and more about the light itself: how far it carried on a clear night, how the fog swallowed it, how the beam looked from the hill above the town.',
  'She had been a schoolteacher before the war, and she treated the log as a lesson plan. Each entry begins with a question, and most end with an answer she found by walking out along the coast with a lamp and a notebook.',
  'Her measurements were good enough that the harbour board used them, years later, when they argued for a brighter lens. The letter that won the argument quotes her log three times and never mentions her name.',
  'The new lens arrived in 1934. It was electric, it needed no winding, and within a year the board decided the light no longer needed a keeper at all. The cottage was let to a fisherman and his family.',
  'The logs stop there, but the story does not. The fisherman’s daughter kept her own notebook, and in it she copied out the old keeper’s questions, one a week, and tried to answer them herself.',
  'That notebook is the reason this piece exists. It turned up last year in a box of papers given to the museum, and it reads like a conversation between two people who never met, across thirteen years and one harbour wall.',
];
const page = ({ paywall = false, declared = null } = {}) => `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>The keeper's questions</title>
<meta property="og:site_name" content="Harbour Notes">
${declared ? `<script type="application/ld+json">{"@type":"NewsArticle","headline":"The keeper's questions","wordCount":${declared}}</script>` : ''}
</head><body><main><article>
<h1>The keeper's questions</h1>
${paragraphs.map(text => `<p>${text}</p>`).join('\n')}
${
  paywall
    ? `<div class="paywall"><p><strong>Subscribe to Harbour Notes Plus for full access.</strong></p>
<p>Already a subscriber? Sign in to keep reading this piece and every other piece in the archive.</p>
<h3>Frequently asked questions</h3><p>How do I subscribe? Choose a plan on the subscribe page and pay by card. Your subscription renews each year until you cancel it.</p></div>`
    : ''
}
</article></main></body></html>`;

const browser = await webkit.launch();
const tab = await browser.newPage({ viewport: { width: 402, height: 874 }, deviceScaleFactor: 2 });
await tab.addInitScript(() => {
  window.__posts = [];
  window.webkit = { messageHandlers: { spine: { postMessage: m => window.__posts.push(m) }, spineReply: { postMessage: async () => null } } };
});
await tab.route('**/*', route => (route.request().url().startsWith('file:') ? route.continue() : route.abort()));
await tab.goto(pathToFileURL(join(web, 'reader.html')).href);
await tab.waitForFunction(() => window.__posts.some(post => post.type === 'ready'), null, { timeout: 10000 });

// The page as the library finds it, opened in the reader and read to its end.
const readToTheEnd = (html, size) =>
  tab.evaluate(
    async ({ html, size }) => {
      const content = window.spine.command('extract', { html, url: 'https://harbour.example/keepers-questions' });
      window.spine.command('open', { content, settings: { size, lens: 'read', autoRead: false }, access: {}, insets: { top: 110, bottom: 104 } });
      const frame = () => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)));
      await frame();
      window.scrollTo(0, document.scrollingElement.scrollHeight);
      await frame();
      await new Promise(done => setTimeout(done, 300));
      const meter = window.__posts.filter(post => post.type === 'meter').at(-1);
      const note = document.querySelector('.preview-note');
      const column = document.querySelector('.doc-body').getBoundingClientRect();
      const box = note?.getBoundingClientRect();
      return {
        preview: content.meta.preview,
        words: content.words,
        last: [...document.querySelectorAll('.doc-body .tb')].at(-1)?.textContent.slice(0, 60),
        fraction: meter?.fraction,
        finished: meter?.finished,
        note: note?.textContent ?? null,
        // The note sits before the end mark, inside the column.
        beforeEnd: note ? note.nextElementSibling?.classList.contains('end-mark') : null,
        inside: box ? box.left >= column.left - 1 && box.right <= column.right + 1 : null,
      };
    },
    { html, size },
  );

const results = [];
const check = async (name, fn) => {
  try {
    await fn();
    results.push(`✓ ${name}`);
  } catch (error) {
    results.push(`✗ ${name}: ${error.message.split('\n')[0]}`);
  }
};

const cut = await readToTheEnd(page({ paywall: true }), 19);
await tab.screenshot({ path: join(out, 'preview-note-19.png') });
console.log('cut short by the site:', JSON.stringify(cut));
await check('a piece cut short by the site is a preview, without the offer', () => {
  assert.equal(cut.preview, true);
  assert.doesNotMatch(cut.last, /subscribe|sign in|subscription/i);
});
await check('its end says Spine has only the part the site shows everyone, and offers in-app sign-in', async () => {
  assert.match(cut.note, /Spine has only the part of this piece that Harbour Notes shows everyone/);
  assert.match(cut.note, /Sign in once in Spine to read articles from Harbour Notes in full/);
  assert.equal(cut.beforeEnd, true);
  assert.equal(cut.inside, true);
  const posted = await tab.evaluate(() => {
    const before = window.__posts.length;
    const button = document.querySelector('.preview-note-action');
    button?.click();
    return { label: button?.textContent ?? '', posts: window.__posts.slice(before) };
  });
  assert.equal(posted.label, 'Sign in to read the rest');
  assert.ok(posted.posts.some(post => post.type === 'signIn'), 'tapping sign in did not message the app');
});
await check('the top bar never calls a preview finished', () => {
  assert.ok(cut.fraction > 0.985, `read only to ${cut.fraction}`);
  assert.equal(cut.finished, false);
});

const short = await readToTheEnd(page({ declared: 2400 }), 19);
console.log('well short of its declared words:', JSON.stringify(short));
await check('a piece well short of the words its page declares is a preview', () => {
  assert.equal(short.preview, true);
  assert.match(short.note, /shows everyone/);
  assert.equal(short.finished, false);
});

const large = await readToTheEnd(page({ paywall: true }), 53);
await tab.screenshot({ path: join(out, 'preview-note-53.png') });
console.log('at the largest text size:', JSON.stringify(large));
await check('at the largest text size the note still fits the column', () => {
  assert.equal(large.inside, true);
});

for (const declared of [null, 380]) {
  const whole = await readToTheEnd(page({ declared }), 19);
  console.log(`whole, declaring ${declared ?? 'nothing'}:`, JSON.stringify(whole));
  await check(`a whole piece${declared ? ' that declares its own length' : ''} has no note and is finished at its end`, () => {
    assert.equal(whole.preview, false);
    assert.equal(whole.note, null);
    assert.equal(whole.finished, true);
  });
}

await browser.close();
console.log(results.join('\n'));
if (results.some(line => line.startsWith('✗'))) process.exit(1);
