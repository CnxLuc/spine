import assert from 'node:assert/strict';
import { existsSync } from 'node:fs';
import { readFile } from 'node:fs/promises';
import test from 'node:test';
import { build } from 'esbuild';
import { chromium } from 'playwright';
import { anchorPassage, fingerprint, parseArticleModel } from '../share/lib/reading-model.js';
import { IntakeError } from '../share/lib/intake-blocks.js';

const snapshot = {
  meta: { title: 'At sea', lang: 'en', url: 'https://example.org/sea' },
  blocks: [
    '<figure><img alt="Port" src="https://example.org/port"><figcaption>At &amp; near port</figcaption></figure>',
    '<p>  <strong>Check <em>the log</em></strong>: Dr. Ada M. Wells said &ldquo;Go! Wait.&rdquo; Then she sailed.</p>',
    '<p>1. Our <em>first</em> <a href="#map">map</a><sup class="fn">22</sup> shows<!----> the\n  &eacute;tang&nbsp;&amp; a bay &#x1F6A2;.</p>',
    '<figure><svg aria-label="Route"></svg><figcaption><p>Hidden sentence.</p></figcaption></figure>',
    '<h2>Log &amp; tides</h2><blockquote><p>Good <span class="pill">ignore me</span>news! The wind&mdash;it’s back.</p></blockquote>',
    '<ul><li>First leg.<ul><li>Inner leg.</li></ul></li><li>Second leg.<span class="anchor">Skip.</span></li></ul>',
    '<table><tr><td><p>Row.</p></td></tr></table><img src="data:image/png;base64,YWJj">',
    '<p><strong>Short.</strong> Alone.</p><p>第一句。第二句。第三句。</p>',
    '<h2>Références</h2><p>Endnote here.</p>',
  ],
};

test('every server fragment and full or partial selection agrees with Chromium buildArticle and Highlighter', async t => {
  const browser = await chromium.launch(existsSync(chromium.executablePath()) ? { channel: 'chromium' } : { channel: 'chrome' });
  t.after(() => browser.close());
  const page = await browser.newPage();
  await page.route('**/*', route => route.abort());
  const bundle = await build({ bundle: true, write: false, globalName: 'spine', stdin: {
    contents: "export { buildArticle } from './src/content/article.js'; export { Highlighter } from './src/content/highlights.js';",
    resolveDir: process.cwd(),
  } });
  await page.addScriptTag({ content: bundle.outputFiles[0].text });
  const actual = await page.evaluate(({ meta, blocks }) => {
    const template = document.createElement('template');
    template.innerHTML = blocks.join('');
    const article = spine.buildArticle({ meta, blocks: [...template.content.children], words: 1 });
    document.body.append(article.root);
    const highlighter = new spine.Highlighter({ root: document.body, article, scroller: window }, [], () => {});
    function select(first, start, last, end) {
      getSelection().setBaseAndExtent(first.firstChild, start, last.firstChild, end);
      if (!highlighter.apply()) throw new Error('Reader refused selection');
      const mark = highlighter.items.at(-1);
      highlighter.replace([]);
      return mark.parts;
    }
    return {
      sections: article.sections.map(({ heading, words, back }) => ({ heading, words, back })),
      sentences: article.sentences.map(({ n, sec, text, lead, frags }) => ({
        n, sec, text, lead, fragments: frags.map(span => span.textContent),
        parts: select(frags[0], 0, frags.at(-1), frags.at(-1).textContent.length),
      })),
      partial: select([...article.root.querySelectorAll('.s')].find(s => s.textContent === 'first'), 2,
        [...article.root.querySelectorAll('.s')].find(s => s.textContent.includes('étang')), 9),
    };
  }, snapshot);
  const model = parseArticleModel(snapshot);
  assert.deepEqual(model.sections.map(({ heading, words, back }) => ({ heading, words, back })), actual.sections);
  assert.deepEqual(model.sentences.map(({ n, sec, text, lead, frags }) => ({
    n, sec, text, lead, fragments: frags.map(f => f.text), parts: anchorPassage(model, { sentenceStart: n }).parts,
  })), actual.sentences);
  assert.deepEqual(anchorPassage(model, { quote: 'rst map shows the ét' }).parts, actual.partial);
  assert.deepEqual(model.images.map(({ index, nearSentence }) => [index, nearSentence]), [[0, 1], [1, 4], [2, 9]]);
  assert.equal(model.images[0].caption, 'At & near port');
  assert.deepEqual(model.images[2].dataUrlParsed, { mimeType: 'image/png', data: 'YWJj' });
});

test('quote search maps repeated, normalized and cross-paragraph words to exact UTF-16 offsets', () => {
  const model = parseArticleModel(['<p>Here’s “a test”—yes!</p><p>Once more.</p><p>Here’s “a    test”—yes!</p>']);
  const found = anchorPassage(model, { quote: 'Here\'s "a test"-yes', nearSentence: 3 });
  assert.equal(found.firstSentence, 3);
  assert.equal(found.parts[0].end, 'Here’s “a    test”—yes'.length);
  assert.equal(found.quote, 'Here’s “a test”—yes');
  assert.equal(anchorPassage(model, { quote: '...once more...' }).firstSentence, 2);
  assert.deepEqual(anchorPassage(model, { quote: 'yes! Once more.' }).parts.map(p => p.n), [1, 2]);
  assert.equal(anchorPassage(model, { sentenceStart: 2, sentenceEnd: 3 }).lastSentence, 3);
  for (const args of [{ quote: 'never here' }, { sentenceStart: 50 }, {}, { quote: ' ' }]) {
    assert.throws(() => anchorPassage(model, args), IntakeError);
  }
});

test('the whole bundled essay still matches the reader fingerprint saved with its notes', async () => {
  const sample = async name => JSON.parse(await readFile('ios/Spine/Sample/self-reliance-' + name + '.json', 'utf8'));
  const [snapshot, saved] = await Promise.all([sample('article'), sample('notes')]);
  const { sections, sentences } = parseArticleModel(snapshot);
  const text = sections.map(s => sentences.filter(sentence => sentence.sec === s.index).map(sentence => sentence.text));
  assert.equal(fingerprint(JSON.stringify(text)), saved.fingerprint);
});
