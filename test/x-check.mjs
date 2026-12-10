// Checks Spine reads an X article as X shows it: its own title and author, its
// cover, its headings, and links that stay in their sentences. The article is
// test/fixtures/x-article.html, served at an x.com address. Then it checks the
// iPhone's way in, in WebKit: the share extension marks the divs X shows
// inline, and the extractor reads those marks from the page's HTML.
//
//   node build.mjs --test && node test/x-check.mjs
import assert from 'node:assert/strict';
import * as esbuild from 'esbuild';
import { readFile } from 'node:fs/promises';
import { webkit } from 'playwright';
import { inReader, launch, shot, toggle } from './browser.mjs';

const URL = 'https://x.com/joexample/status/1';
// A 1×1 PNG, so the article's images load.
const PIXEL = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=', 'base64');

const { context, worker } = await launch();
const html = await readFile('test/fixtures/x-article.html');
await context.route('**/*', route => {
  const url = route.request().url();
  if (url === URL) return route.fulfill({ contentType: 'text/html', body: html });
  if (url.startsWith('https://pbs.twimg.com/')) return route.fulfill({ contentType: 'image/png', body: PIXEL });
  return route.abort();
});
const page = await context.newPage();
await page.goto(URL);
await toggle(worker, page);
await page.waitForTimeout(1500);
const read = await inReader(page, (host, shadow) => {
  const paragraph = [...shadow.querySelectorAll('.doc p')].find(p => p.textContent.includes('in March we did a'));
  return {
    title: shadow.querySelector('.doc-title')?.textContent,
    byline: shadow.querySelector('.doc-byline .author')?.textContent,
    headings: [...shadow.querySelectorAll('.sec-title')].map(h => h.textContent.trim()),
    figures: shadow.querySelectorAll('.doc figure img').length,
    link: paragraph?.querySelector('a')?.textContent,
    paragraph: paragraph?.textContent.replace(/\s+/g, ' '),
    links: [...shadow.querySelectorAll('.doc a[href^="https://example.com/"]')].map(a => a.textContent),
  };
});
await shot(page, 'x-article');
await context.close();

// Spine for iPhone gets the page's HTML, where every div is a block, and
// extracts it from a parsed copy, which has no styles to ask.
const { outputFiles } = await esbuild.build({
  entryPoints: ['src/content/extract.js'],
  bundle: true,
  write: false,
  format: 'iife',
  globalName: 'spineExtract',
  logLevel: 'warning',
});
const browser = await webkit.launch();
const phone = await browser.newPage({ viewport: { width: 402, height: 874 } });
await phone.route('**/*', route => (route.request().url() === URL ? route.fulfill({ contentType: 'text/html', body: html }) : route.abort()));
await phone.goto(URL);
await phone.addScriptTag({ content: outputFiles[0].text });
const preprocess = await readFile('ios/ShareExtension/Preprocess.js', 'utf8');
const onPhone = await phone.evaluate(
  ({ preprocess, url }) => {
    const { extractArticle } = window.spineExtract;
    const blocks = doc => extractArticle(doc, { url }).blocks;
    // Safari runs the share extension's script in the page.
    const untouched = document.documentElement.outerHTML;
    new Function(`${preprocess}\nwindow.spinePreprocess = ExtensionPreprocessingJS;`)();
    let sent = null;
    window.spinePreprocess.run({ completionFunction: result => (sent = result) });
    const kept = document.documentElement.outerHTML === untouched;
    const copy = new DOMParser().parseFromString(sent.html, 'text/html');
    const marked = [...copy.querySelectorAll('div[data-spine-inline]')].map(div => div.className);
    const parsed = blocks(copy);
    const paragraph = parsed.find(block => block.nodeName === 'P' && block.textContent.includes('in March we did a'));
    // The live page asks its styles, as the extension does, and marks change
    // nothing there, even on divs it shows as blocks.
    const before = blocks(document).map(block => block.outerHTML).join('');
    for (const div of document.getElementsByTagName('div')) div.setAttribute('data-spine-inline', '');
    const after = blocks(document).map(block => block.outerHTML).join('');
    return {
      marked,
      kept,
      link: paragraph?.querySelector('a')?.textContent,
      paragraph: paragraph?.textContent.replace(/\s+/g, ' '),
      links: parsed.flatMap(block => [...block.querySelectorAll('a[href^="https://example.com/"]')].map(a => a.textContent)),
      same: before === after,
    };
  },
  { preprocess, url: URL },
);
await browser.close();

const results = [];
const check = (name, fn) => {
  try {
    fn();
    results.push(`✓ ${name}`);
  } catch (error) {
    results.push(`✗ ${name}: ${error.message.split('\n')[0]}`);
  }
};
check('the title is the article’s, not the tab’s', () => assert.equal(read.title, 'Two ways to read a market'));
check('the author is the post’s', () => assert.equal(read.byline, 'Jo Example'));
check('the headings are the article’s, without X’s', () => assert.deepEqual(read.headings, ['Market one: a strategic good', 'Market two: an open one']));
check('the cover comes first, once, with the image in the text', () => assert.equal(read.figures, 2));
check('a link stays in its sentence', () => {
  assert.equal(read.link, 'pilot trade with a broker');
  assert.match(read.paragraph, /we did a pilot trade with a broker\. After that, very little\./);
});
check('every link is kept', () => assert.deepEqual(read.links, ['pilot trade with a broker', 'the public indices']));
check('sharing from Safari marks the divs X shows inline, and leaves the page as it was', () => {
  assert.deepEqual(onPhone.marked, ['r-inline', 'r-inline']);
  assert.ok(onPhone.kept);
});
check('on the iPhone, a link stays in its sentence', () => {
  assert.equal(onPhone.link, 'pilot trade with a broker');
  assert.match(onPhone.paragraph, /we did a pilot trade with a broker\. After that, very little\./);
});
check('on the iPhone, every link is kept', () => assert.deepEqual(onPhone.links, ['pilot trade with a broker', 'the public indices']));
check('on a live page, the marks change nothing', () => assert.ok(onPhone.same));
for (const line of results) console.log(line);
if (results.some(line => line.startsWith('✗'))) process.exit(1);
