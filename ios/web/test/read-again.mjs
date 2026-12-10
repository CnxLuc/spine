// Checks that asking ChatGPT to read again keeps the notes on the page until
// a new read can start: signed out, or without the reader's agreement, the
// sample keeps its lenses; once signed in and agreed, the new read starts
// from the text alone, and if OpenAI turns it down before any notes arrive,
// the old notes come back. In WebKit at iPhone size, with the sample essay
// and its saved notes. Requests to ChatGPT are recorded, and answered only
// with that refusal.
//
//   node ios/web/build.mjs --dev && node ios/web/test/read-again.mjs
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

// What the app last heard, and what the page shows.
const state = () =>
  page.evaluate(() => {
    const last = type => window.__posts.filter(post => post.type === type).at(-1);
    const { reader } = window.spine;
    return {
      ai: last('ai')?.state,
      cached: last('ai')?.cached,
      lens: reader.lens,
      lenses: Object.fromEntries(Object.entries(last('lenses').lenses).map(([lens, info]) => [lens, info.unavailable ? 'unavailable' : info.minutes])),
      keys: reader.keys.size,
      summaries: reader.outline.summaries.size,
      saved: Boolean(reader.savedNotes),
      asks: window.__posts.filter(post => post.type === 'ask').map(post => post.kind),
    };
  });
const command = (name, args) => page.evaluate(({ name, args }) => window.spine.command(name, args), { name, args });

await command('open', { content, notes, settings: { lens: 'skim' }, access: { ready: false, consent: false }, insets: { top: 110, bottom: 104 } });
await page.waitForTimeout(300);
const opened = await state();

const results = [];
const check = async (name, fn) => {
  try {
    await fn();
    results.push(`✓ ${name}`);
  } catch (error) {
    results.push(`✗ ${name}: ${error.message.split('\n')[0]}`);
  }
};

await check('signed out, the sample opens with its notes', () => {
  assert.equal(opened.ai, 'ready');
  assert.equal(opened.lens, 'skim');
  assert.ok(opened.keys > 0 && opened.summaries > 0, JSON.stringify(opened));
  for (const lens of ['skim', 'supercut', 'outline']) assert.equal(typeof opened.lenses[lens], 'number', `${lens}: ${opened.lenses[lens]}`);
});

// Signed out, she asks ChatGPT to read again.
await command('read', { force: true });
await page.waitForTimeout(300);
const signedOut = await state();
await check('signed out, asking to read again asks her to sign in', () => assert.equal(signedOut.ai, 'no-key'));
await check('signed out, the lenses keep their notes and times', () => {
  assert.equal(signedOut.lens, 'skim');
  assert.equal(signedOut.keys, opened.keys);
  assert.equal(signedOut.summaries, opened.summaries);
  assert.ok(signedOut.saved, 'the saved notes were dropped');
  assert.deepEqual(signedOut.lenses, opened.lenses);
  assert.deepEqual(signedOut.asks, []);
});

// Signed in, but she has turned off sending articles to ChatGPT.
await command('access', { ready: true, consent: false });
await command('read', { force: true });
await page.waitForTimeout(300);
const unagreed = await state();
await check('without her agreement, asking to read again asks for it', () => assert.equal(unagreed.ai, 'consent'));
await check('without her agreement, the lenses keep their notes and times', () => {
  assert.equal(unagreed.keys, opened.keys);
  assert.ok(unagreed.saved, 'the saved notes were dropped');
  assert.deepEqual(unagreed.lenses, opened.lenses);
  assert.deepEqual(unagreed.asks, []);
});

// She agrees: the read she asked for starts, from the text alone.
await command('access', { ready: true, consent: true });
await page.waitForTimeout(300);
const agreed = await state();
await check('once she agrees, ChatGPT reads it again from the start', () => {
  assert.equal(agreed.ai, 'reading');
  assert.equal(agreed.keys, 0);
  assert.ok(!agreed.saved, 'the old notes are still kept for this read');
  assert.ok(agreed.asks.includes('notes'), `asked for ${agreed.asks}`);
});

// OpenAI turns her plan down before ChatGPT has sent anything back.
await page.evaluate(() => {
  const ask = window.__posts.filter(post => post.type === 'ask').at(-1);
  window.spineNative.deliver(ask.id, { type: 'error', code: 'chatgpt-plan', message: 'ChatGPT Free can’t be used in other apps.' });
});
await page.waitForTimeout(300);
const refused = await state();
await check('when that read fails before any new notes arrive, the notes it cleared come back', () => {
  assert.equal(refused.ai, 'error');
  assert.equal(refused.lens, 'skim');
  assert.equal(refused.keys, opened.keys);
  assert.equal(refused.summaries, opened.summaries);
  assert.ok(refused.saved, 'the saved notes were dropped');
  assert.deepEqual(refused.lenses, opened.lenses);
});

// She presses Try again on the error: the read she asked for starts again.
await command('read', { force: false });
await page.waitForTimeout(300);
const retried = await state();
await check('trying again after that failed read, ChatGPT reads it again from the start', () => {
  assert.equal(retried.ai, 'reading');
  assert.equal(retried.keys, 0);
  assert.ok(!retried.saved, 'the old notes are still kept for this read');
  assert.ok(retried.asks.slice(refused.asks.length).includes('notes'), `asked for ${retried.asks}`);
});

// Opened again, signed in and agreed, she asks ChatGPT to read again and
// presses Stop before it sends anything back.
await command('open', { content, notes, settings: { lens: 'skim' }, access: { ready: true, consent: true }, insets: { top: 110, bottom: 104 } });
await page.waitForTimeout(300);
await command('read', { force: true });
await page.waitForTimeout(300);
const reading = await state();
await command('stop');
await page.waitForTimeout(300);
const stopped = await state();
await check('stopping a new read before any notes arrive leaves the notes it cleared', () => {
  assert.equal(reading.ai, 'reading');
  assert.equal(reading.keys, 0);
  assert.equal(stopped.lens, 'skim');
  assert.equal(stopped.keys, opened.keys);
  assert.equal(stopped.summaries, opened.summaries);
  assert.ok(stopped.saved, 'the saved notes were dropped');
  assert.deepEqual(stopped.lenses, opened.lenses);
});
await check('after Stop, those notes are ready as they were, not waiting to be read', () => {
  assert.equal(stopped.ai, 'ready');
  assert.equal(stopped.cached, true);
});

await browser.close();
for (const line of results) console.log(line);
if (results.some(line => line.startsWith('✗'))) process.exit(1);
