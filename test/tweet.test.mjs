import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import test from 'node:test';
import { fxTweetToHtml, parseXStatus } from '../share/lib/x-tweet-html.js';
import { fetchPage } from '../share/lib/fetch.js';
import { notesInput, SCHEMAS } from '../src/shared/prompts.js';

test('parseXStatus recognizes X and Twitter status URLs and ignores others', () => {
  assert.deepEqual(parseXStatus('https://x.com/natebirdman/status/2135440435384643662?s=20'), {
    author: 'natebirdman',
    id: '2135440435384643662',
    canonical: 'https://x.com/natebirdman/status/2135440435384643662',
  });
  assert.deepEqual(parseXStatus('https://mobile.twitter.com/i/statuses/9876543210'), {
    author: 'i',
    id: '9876543210',
    canonical: 'https://x.com/i/status/9876543210',
  });
  assert.equal(parseXStatus('https://x.com/natebirdman'), null);
  assert.equal(parseXStatus('https://example.com/nate/status/123'), null);
});

test('fxTweetToHtml handles Unicode facets, bold/italic, media, quotes, tombstones and articles', () => {
  const payload = {
    code: 200,
    tweet: {
      id: '2135440435384643662',
      url: 'https://x.com/natebirdman/status/2135440435384643662',
      lang: 'en',
      created_timestamp: 1797963649,
      author: { name: 'Nate', screen_name: 'natebirdman' },
      raw_text: {
        // Leading emoji is 1 Unicode code point (2 UTF-16 code units).
        text: '🚀 Bold tip: check https://t.co/abc @alice #agents https://t.co/pic',
        display_text_range: [0, 67],
        facets: [
          { type: 'bold', indices: [2, 10] },
          { type: 'italic', indices: [12, 17] },
          { type: 'url', indices: [18, 34], original: 'https://t.co/abc', replacement: 'https://teammachine.sh', display: 'teammachine.sh' },
          { type: 'mention', indices: [35, 41] },
          { type: 'hashtag', indices: [42, 49] },
          { type: 'media', indices: [50, 67] },
        ],
      },
      media: {
        photos: [
          { url: 'https://pbs.twimg.com/media/chart1?format=jpg&name=small', width: 1200, height: 800, altText: 'Latency chart' },
        ],
        videos: [
          { thumbnail_url: 'https://pbs.twimg.com/ext_tw_video_thumb/1/img/poster.jpg' },
        ],
      },
      quote: {
        id: '111',
        author: { name: 'Alice', screen_name: 'alice' },
        text: 'Quoted insight here.',
        media: { photos: [{ url: 'https://pbs.twimg.com/media/q1.jpg', alt_text: 'Diagram' }] },
      },
    },
  };
  const rendered = fxTweetToHtml(payload, 'https://x.com/i/status/2135440435384643662');
  assert.ok(rendered);
  assert.equal(rendered.url, 'https://x.com/natebirdman/status/2135440435384643662');
  assert.match(rendered.html, /🚀 <strong>Bold tip<\/strong>: <em>check<\/em> <a href="https:\/\/teammachine\.sh\/?">teammachine\.sh<\/a>/);
  assert.match(rendered.html, /<a href="https:\/\/x\.com\/alice">@alice<\/a>/);
  assert.match(rendered.html, /<a href="https:\/\/x\.com\/hashtag\/agents">#agents<\/a>/);
  assert.doesNotMatch(rendered.html, /t\.co\/pic/);
  assert.match(rendered.html, /data-testid="tweetPhoto".*Latency chart/);
  assert.match(rendered.html, /data-testid="videoPlayer".*poster\.jpg/);
  assert.match(rendered.html, /data-testid="quoteTweet".*Quoted insight here\./s);

  // Tombstone quotes are skipped.
  const tombstone = fxTweetToHtml({
    tweet: {
      id: '2',
      author: { name: 'Nate', screen_name: 'natebirdman' },
      text: 'Main tweet text',
      quote: { type: 'tombstone', reason: 'deleted' },
    },
  }, 'https://x.com/natebirdman/status/2');
  assert.ok(tombstone);
  assert.doesNotMatch(tombstone.html, /quoteTweet/);

  // X Articles without body blocks return null so callers fall back to WebKit.
  assert.equal(fxTweetToHtml({
    tweet: { id: '3', author: { name: 'Jo', screen_name: 'jo' }, article: { title: 'Essay' } },
  }, 'https://x.com/jo/status/3'), null);

  // X Articles with Draft.js blocks render twitterArticleRichTextView.
  const article = fxTweetToHtml({
    tweet: {
      id: '4',
      author: { name: 'Jo', screen_name: 'jo' },
      article: {
        title: 'Two ways',
        cover_media: { url: 'https://pbs.twimg.com/media/cover.jpg' },
        content: { blocks: [{ type: 'header-two', text: 'Part one' }, { type: 'unstyled', text: 'Opening paragraph.' }] },
      },
    },
  }, 'https://x.com/jo/status/4');
  assert.ok(article);
  assert.match(article.html, /data-testid="twitter-article-title">Two ways</);
  assert.match(article.html, /data-testid="twitterArticleRichTextView"><h2>Part one<\/h2>\n<p>Opening paragraph\.<\/p>/);
});

test('fetchPage resolves X status URLs through FxTwitter and returns clean HTML', async () => {
  const key = 'a-key-long-enough-for-tests';
  const fx = createServer((req, res) => {
    if (req.url === '/natebirdman/status/2135440435384643662') {
      res.writeHead(200, { 'content-type': 'application/json' });
      return res.end(JSON.stringify({
        code: 200,
        tweet: {
          id: '2135440435384643662',
          author: { name: 'Nate', screen_name: 'natebirdman' },
          created_timestamp: 1797963649,
          text: 'Opening paragraph.\n\n- First point\n- Second point',
        },
      }));
    }
    res.writeHead(404);
    res.end();
  });
  await new Promise(done => fx.listen(0, '127.0.0.1', done));
  const fxBase = `http://127.0.0.1:${fx.address().port}`;
  try {
    const response = await fetchPage(
      new Request(`https://spine.test/api/fetch?url=${encodeURIComponent('https://x.com/natebirdman/status/2135440435384643662?s=20')}`, {
        headers: { authorization: `Bearer ${key}` },
      }),
      { key, fxBase },
    );
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.equal(body.url, 'https://x.com/natebirdman/status/2135440435384643662');
    assert.match(body.html, /data-testid="tweetText"/);
    assert.match(body.html, /- First point/);
  } finally {
    fx.close();
  }
});

test('notes schema requires title first and notesInput marks only untitled posts', () => {
  const keys = Object.keys(SCHEMAS.notes.properties);
  assert.equal(keys[0], 'title');
  assert.ok(SCHEMAS.notes.required.includes('title'));
  assert.equal(SCHEMAS.notes.additionalProperties, false);

  const base = {
    title: 'Opening line…',
    lang: 'en',
    words: 50,
    sections: [{ heading: 'Opening', items: [{ sentences: [{ id: 's1', text: 'One.' }] }] }],
  };
  assert.doesNotMatch(notesInput(base), /Untitled: yes/);
  assert.match(notesInput({ ...base, untitled: true }), /Title: Opening line…\nUntitled: yes\n/);
});
