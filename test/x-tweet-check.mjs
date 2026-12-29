// End-to-end check for X tweets and self-threads:
// 1. Nate's real long-form note tweet with tight & loose bullets, X chrome
//    headings ("Post", "Conversation"), unread notification count in <title>,
//    and replies (including a later reply by the same author after others).
// 2. Background AI title upgrade via the fake OpenAI server, streaming into
//    .doc-title, .bar-title and .rail .title.
// 3. Multi-tweet self-thread with images (gallery + alt captions + upgraded
//    resolution), profile avatars excluded, Twemoji -> Unicode, quoted tweet,
//    and X Premium bold/italic preserved across both live Chrome and iOS
//    Safari Share (Preprocess.js) in WebKit.
// 4. FxTwitter JSON -> fxTweetToHtml -> extractArticle round-trip in WebKit.
//
//   node build.mjs --test && node test/x-tweet-check.mjs
import assert from 'node:assert/strict';
import * as esbuild from 'esbuild';
import { readFile } from 'node:fs/promises';
import { webkit } from 'playwright';
import { inReader, launch, shot, toggle } from './browser.mjs';
import { startFakeOpenAI } from './fixtures/fake-openai.mjs';
import { fxTweetToHtml } from '../share/lib/x-tweet-html.js';

const PIXEL = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
  'base64',
);

const NATE_URL = 'https://x.com/natebirdman/status/2135440435384643662?s=20';
const NATE_TEXT = `How to move way faster with lots of agents from someone with 200k contributions in 2026 and who shipped real and big projects (btw one more coming). 

This is the most alpha I’ll likely ever put in one tweet:

- Flat. Leads + workers (max 10)
- Leads write hourly report loop
- During hour leads optimize their team actively
- As part of report they identify what’s slowing their team down the most and how they will improve it
- Every two hours Lead thinks meta - are we doing the right work, should we scale up or down, should we shift, are we missing anything big. 
- Neon is the best lead by 2-3x. Opus will always enter “delegation mode”. Tell neon “stay active and help hands on” and you’ll get 20 solid pieces of work each hour. Neon optimizes “the system” so well.

- Task system is a must with a “quiet work” rule. No cross messages unless blocked unless coordination explicitly improves velocity. No ACK. It also enables seamless handoff to other models. Agents update tasks with only relevant info for next agent. 

- You need always at least one team for CI/CD and one for “the system” as in making sure shit isn’t breaking and cleaning and fixing

- MAKE A “LOOPER” AGENT/SKILL AND USE NEON FOR IT - ok this has been the most insane unlock lately. All the skill says basically is “you never stop, you scan what’s going on, you identify what’s slowing down agents, and you optimize it, and make it so it’s impossible for agents to fall into the slow path again”. I check this agent throughout the day and the amount of “I landed a fix where agent Y was spending 30 minutes and now it takes 1 minute” is basically constant. NEVER STOP LOOPING. Consider two or more. 

- Idc what anyone says you need an inbox type thing where they can share media and you can quick reply. I use Team Machines all day and save hours just by how fast I can see results online, and tap “Approve” or one of my other shortcuts or whatever options they add. Leads only share for me is cleaner besides agents doing visual work. 

- One standing astra agent can review like 25 neon agents all going at once. It’ll find quality stuff. Just tell it to not be pedantic. 

- “Fix forward” rule. Agents fucking love wasting hours reverting and rebuilding over minor stuff. This depends on your taste and ability to ship small bugs. But it saves immense time down right. 

- DRY is my most repeated thing. You gotta tell them to keep it DRY constantly in your context and just all the time. 

- Daily sweep. I refined this agent over many months. It scans out with many medium or small agents. Give it metrics. Give it things to clean. Basically it’s your 24-hour psychic anchor. Takes time to dial it in. I don’t need it now as much but damn i leaned on it heavily for 6 months. 

… so much more I could write like 4 more of these. Lmk if it’s useful.`;

const NATE_HTML = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>(39) Nate on X: "How to move way faster with lots of agents from someone with 200k contributions in 2026 and who shipped real and big projects (btw one more coming). This is the most alpha I’ll likely ever put in one tweet: - Flat. Leads + workers (max 10) - Leads write hourly report loop -" / X</title>
<meta property="og:site_name" content="X (formerly Twitter)">
<meta property="og:description" content="How to move way faster with lots of agents from someone with 200k contributions in 2026">
<style>[data-testid="tweetText"] { white-space: pre-wrap; }</style>
</head>
<body>
<div id="react-root"><main role="main"><div data-testid="primaryColumn">
  <div><h2 dir="ltr" aria-level="2" role="heading"><span>Post</span></h2></div>
  <section>
    <h1 role="heading" aria-level="1">Conversation</h1>
    <div aria-label="Timeline: Conversation">
      <div data-testid="cellInnerDiv">
        <article data-testid="tweet">
          <div data-testid="Tweet-User-Avatar"><img src="https://pbs.twimg.com/profile_images/2063503932304019456/KiYdvG___200x200.jpg" alt=""></div>
          <div data-testid="User-Name">
            <a href="/natebirdman"><span>Nate</span></a>
            <a href="/natebirdman"><span>@natebirdman</span></a>
          </div>
          <div data-testid="tweetText" dir="auto" lang="en"><span>${NATE_TEXT}</span></div>
          <a href="/natebirdman/status/2135440435384643662"><time datetime="2026-12-22T18:20:49.000Z">6:20 PM · Dec 22, 2026</time></a>
        </article>
      </div>
      <div data-testid="cellInnerDiv">
        <article data-testid="tweet">
          <div data-testid="User-Name"><a href="/nvs"><span>Nikhil</span></a><a href="/nvs"><span>@nvs</span></a></div>
          <div data-testid="tweetText" dir="auto" lang="en"><span>Great breakdown thanks!</span></div>
          <a href="/nvs/status/2135817775658791312"><time datetime="2026-12-23T19:00:00.000Z">2h</time></a>
        </article>
      </div>
      <div data-testid="cellInnerDiv">
        <article data-testid="tweet">
          <div data-testid="User-Name"><a href="/natebirdman"><span>Nate</span></a><a href="/natebirdman"><span>@natebirdman</span></a></div>
          <div data-testid="tweetText" dir="auto" lang="en"><span>This later reply to someone else must not be pulled into the main post.</span></div>
          <a href="/natebirdman/status/2135617785585905991"><time datetime="2026-12-23T06:00:00.000Z">15h</time></a>
        </article>
      </div>
    </div>
  </section>
</div></main></div>
</body>
</html>`;

const THREAD_URL = 'https://x.com/ada/status/5001';
const THREAD_HTML = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>(4) Ada on X: "Thread on build speed" / X</title>
<style>
  [data-testid="tweetText"] { white-space: pre-wrap; font-weight: 400; font-style: normal; }
  .x-bold { font-weight: 700; }
  .x-italic { font-style: italic; }
</style>
</head>
<body>
<main><div aria-label="Timeline: Conversation">
  <div data-testid="cellInnerDiv">
    <article data-testid="tweet">
      <div data-testid="Tweet-User-Avatar"><img src="https://pbs.twimg.com/profile_images/99/avatar_400x400.jpg" alt="Ada"></div>
      <div data-testid="User-Name"><a href="/ada"><span>Ada Lovelace</span></a><a href="/ada"><span>@ada</span></a></div>
      <a href="/ada/status/5001"><time datetime="2026-12-20T10:00:00.000Z">Dec 20</time></a>
      <div data-testid="tweetText" lang="en"><span>How we cut CI times by 10x

<span class="x-bold">Key result</span>: our <span class="x-italic">incremental</span> cache hit rate jumped to 94% <img src="https://abs-0.twimg.com/emoji/v2/svg/1f680.svg" alt="🚀">

Read the details at <a href="https://example.com/ci"><span aria-hidden="true">https://</span><span>example.com/ci</span></a></span></div>
      <div data-testid="tweetPhoto"><img src="https://pbs.twimg.com/media/chartA?format=jpg&amp;name=small" alt="Build latency before and after"></div>
      <div data-testid="tweetPhoto"><img src="https://pbs.twimg.com/media/chartB?format=jpg&amp;name=medium" alt="Image"></div>
    </article>
  </div>
  <div data-testid="cellInnerDiv">
    <article data-testid="tweet">
      <div data-testid="User-Name"><a href="/ada"><span>Ada Lovelace</span></a><a href="/ada"><span>@ada</span></a></div>
      <a href="/ada/status/5002"><time datetime="2026-12-20T10:01:00.000Z">Dec 20</time></a>
      <div data-testid="tweetText" lang="en"><span>Second tweet in the thread with a quoted benchmark below:</span></div>
      <div role="link" tabindex="0">
        <div data-testid="User-Name"><a href="/bench"><span>Bench Bot</span></a><a href="/bench"><span>@bench</span></a></div>
        <a href="/bench/status/4000"><time datetime="2026-12-19T12:00:00.000Z">Dec 19</time></a>
        <div data-testid="tweetText" lang="en"><span>Baseline cold build took 18 minutes across 12 workers.</span></div>
        <div data-testid="tweetPhoto"><img src="https://pbs.twimg.com/media/quotedChart?format=png&amp;name=small" alt="Baseline histogram"></div>
      </div>
    </article>
  </div>
  <div data-testid="cellInnerDiv">
    <article data-testid="tweet">
      <div data-testid="User-Name"><a href="/stranger"><span>Stranger</span></a><a href="/stranger"><span>@stranger</span></a></div>
      <a href="/stranger/status/5003"><time datetime="2026-12-20T10:05:00.000Z">Dec 20</time></a>
      <div data-testid="tweetText" lang="en"><span>Random reply that must stay out.</span></div>
    </article>
  </div>
</div></main>
</body>
</html>`;

const results = [];
const check = (name, fn) => {
  try {
    fn();
    results.push(`✓ ${name}`);
  } catch (error) {
    results.push(`✗ ${name}: ${error.message.split('\n')[0]}`);
  }
};

// 1. Live Chrome extension on Nate's tweet + background AI title upgrade.
const fakeOpenAI = await startFakeOpenAI();
const { context, worker } = await launch();
await context.route('**/*', route => {
  const url = route.request().url();
  if (url === NATE_URL || url === 'https://x.com/natebirdman/status/2135440435384643662') {
    return route.fulfill({ contentType: 'text/html; charset=utf-8', body: NATE_HTML });
  }
  if (url.startsWith(fakeOpenAI.url)) return route.continue();
  if (url.startsWith('https://pbs.twimg.com/') || url.startsWith('https://abs.twimg.com/')) {
    return route.fulfill({ contentType: 'image/png', body: PIXEL });
  }
  return route.abort();
});

// First open without AI configured to verify 0ms deterministic extraction.
const page = await context.newPage();
await page.goto(NATE_URL);
await toggle(worker, page);
await page.waitForTimeout(800);

const instant = await inReader(page, (host, shadow) => ({
  site: shadow.querySelector('.kicker-site')?.textContent,
  title: shadow.querySelector('.doc-title')?.textContent,
  byline: shadow.querySelector('.doc-byline .author')?.textContent,
  date: shadow.querySelector('.doc-byline .date')?.textContent,
  dek: shadow.querySelector('.doc-dek')?.textContent ?? '',
  headings: [...shadow.querySelectorAll('.doc h2, .doc h3, .doc h4')].map(h => h.textContent.trim()),
  paragraphs: [...shadow.querySelectorAll('.sec-body > p')].map(p => p.textContent.replace(/\s+/g, ' ').trim()),
  listCounts: [...shadow.querySelectorAll('.sec-body > ul')].map(ul => ul.querySelectorAll(':scope > li').length),
  firstLi: shadow.querySelector('.sec-body > ul li')?.textContent.replace(/\s+/g, ' ').trim(),
  lastLi: [...shadow.querySelectorAll('.sec-body > ul li')].at(-1)?.textContent.replace(/\s+/g, ' ').trim(),
  figures: shadow.querySelectorAll('.doc figure').length,
  bodyText: shadow.querySelector('.doc-body')?.textContent ?? '',
}));

// Now point ChatGPT at the fake OpenAI server, sign in via adopt, and verify
// the background notes pass streams and upgrades the title seamlessly.
await worker.evaluate(async issuer => {
  await chrome.storage.local.set({
    engine: 'chatgpt',
    chatgptTest: { issuer, api: `${issuer}/v1` },
    consent: { version: 1, at: Date.now() },
  });
  await new Promise((resolve, reject) => {
    const open = indexedDB.open('spine', 1);
    open.onupgradeneeded = () => open.result.createObjectStore('secrets');
    open.onsuccess = () => {
      const tx = open.result.transaction('secrets', 'readwrite');
      tx.objectStore('secrets').put({
        hostId: 'urn:uuid:test',
        clientId: 'oaiapp_test',
        email: 'reader@example.com',
        accessToken: 'at-1',
        refreshToken: 'rt-1',
        expiresAt: Date.now() + 3600_000,
      }, 'chatgpt');
      tx.oncomplete = resolve;
      tx.onerror = () => reject(tx.error);
    };
    open.onerror = () => reject(open.error);
  });
}, fakeOpenAI.url);

// Close the first tab and open a fresh one on the same tweet with ChatGPT ready so autoRead runs.
await page.close();
const aiPage = await context.newPage();
await aiPage.goto(NATE_URL);
await toggle(worker, aiPage);
let aiState = '';
for (let tries = 0; tries < 60; tries++) {
  aiState = await inReader(aiPage, (host, shadow) => shadow?.querySelector('.spine')?.dataset.ai ?? '');
  if (aiState === 'ready' || aiState === 'error' || aiState === 'short') break;
  await aiPage.waitForTimeout(200);
}
assert.equal(aiState, 'ready', `unexpected AI state: ${aiState}`);
const afterAI = await inReader(aiPage, (host, shadow) => ({
  title: shadow.querySelector('.doc-title')?.textContent,
  barTitle: shadow.querySelector('.bar-title')?.textContent,
  railTitle: shadow.querySelector('.rail .title')?.textContent,
  keys: shadow.querySelectorAll('.s.k').length,
}));
const savedNotes = await worker.evaluate(async () => {
  const all = await chrome.storage.local.get(null);
  return Object.entries(all).find(([k]) => k.startsWith('notes:'))?.[1] ?? null;
});
await shot(aiPage, 'x-tweet-nate');
await context.close();
await fakeOpenAI.close();

// 2. WebKit check for multi-tweet self-thread, Safari Share Preprocess.js,
//    quoted tweet, gallery, Twemoji, bold/italic, and FxTwitter round-trip.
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
await phone.route('**/*', route => {
  const url = route.request().url();
  if (url === THREAD_URL) return route.fulfill({ contentType: 'text/html; charset=utf-8', body: THREAD_HTML });
  if (url.startsWith('https://pbs.twimg.com/') || url.startsWith('https://abs-0.twimg.com/')) {
    return route.fulfill({ contentType: 'image/png', body: PIXEL });
  }
  return route.abort();
});
await phone.goto(THREAD_URL);
await phone.addScriptTag({ content: outputFiles[0].text });
const preprocess = await readFile('ios/ShareExtension/Preprocess.js', 'utf8');

const fxHtml = fxTweetToHtml({
  code: 200,
  tweet: {
    id: '2135440435384643662',
    lang: 'en',
    created_timestamp: 1797963649,
    author: { name: 'Nate', screen_name: 'natebirdman' },
    text: NATE_TEXT,
    media: { photos: [{ url: 'https://pbs.twimg.com/media/abc?format=jpg&name=small', altText: 'Swarm topology' }] },
  },
}, 'https://x.com/natebirdman/status/2135440435384643662');

const onWebKit = await phone.evaluate(({ preprocess, threadUrl, fx }) => {
  const { extractArticle } = window.spineExtract;
  const untouched = document.documentElement.outerHTML;
  new Function(`${preprocess}\nwindow.spinePreprocess = ExtensionPreprocessingJS;`)();
  let sent = null;
  window.spinePreprocess.run({ completionFunction: result => (sent = result) });
  const pageUntouched = document.documentElement.outerHTML === untouched;

  const parsedDoc = new DOMParser().parseFromString(sent.html, 'text/html');
  const thread = extractArticle(parsedDoc, { url: threadUrl });

  const fxDoc = new DOMParser().parseFromString(fx.html, 'text/html');
  const fromFx = extractArticle(fxDoc, { url: fx.url });

  const container = document.createElement('div');
  for (const b of thread.blocks) container.append(b.cloneNode(true));
  const fxBox = document.createElement('div');
  for (const b of fromFx.blocks) fxBox.append(b.cloneNode(true));

  return {
    pageUntouched,
    title: thread.meta.title,
    untitled: thread.meta.untitled,
    byline: thread.meta.byline,
    html: container.innerHTML,
    text: container.textContent,
    strongs: [...container.querySelectorAll('strong')].map(el => el.textContent),
    ems: [...container.querySelectorAll('em')].map(el => el.textContent),
    galleryCount: container.querySelectorAll('figure.gallery > img').length,
    gallerySrcs: [...container.querySelectorAll('figure.gallery > img')].map(img => ({ src: img.src, full: img.dataset.full, alt: img.alt })),
    galleryCaption: container.querySelector('figure.gallery figcaption')?.textContent ?? '',
    quoteText: container.querySelector('blockquote')?.textContent.replace(/\s+/g, ' ').trim() ?? '',
    quoteImg: container.querySelector('blockquote figure img')?.getAttribute('src') ?? '',
    links: [...container.querySelectorAll('a')].map(a => ({ text: a.textContent, href: a.href })),
    fxTitle: fromFx.meta.title,
    fxByline: fromFx.meta.byline,
    fxUntitled: fromFx.meta.untitled,
    fxListItems: fxBox.querySelectorAll('ul > li').length,
    fxCaption: fxBox.querySelector('figure figcaption')?.textContent ?? '',
  };
}, { preprocess, threadUrl: THREAD_URL, fx: fxHtml });
await browser.close();

// Assertions
check('Nate tweet: site is X and author is Nate (@natebirdman)', () => {
  assert.equal(instant.site, 'X');
  assert.equal(instant.byline, 'Nate (@natebirdman)');
  assert.ok(instant.date.includes('2026'), instant.date);
});
check('Nate tweet: instant title is clean, bounded, and free of (39) / X chrome', () => {
  assert.doesNotMatch(instant.title, /\(39\)|on X:|\/ X/);
  assert.ok(instant.title.length <= 80, `too long: ${instant.title}`);
  assert.equal(instant.dek, '');
});
check('Nate tweet: Post and Conversation chrome headings are gone', () => {
  assert.deepEqual(instant.headings, []);
});
check('Nate tweet: tight and loose bullets become one 14-item <ul> with clean paragraphs around it', () => {
  assert.deepEqual(instant.listCounts, [14]);
  assert.equal(instant.paragraphs.length, 3);
  assert.match(instant.paragraphs[0], /^How to move way faster/);
  assert.match(instant.paragraphs[1], /^This is the most alpha/);
  assert.match(instant.firstLi, /^Flat\. Leads \+ workers/);
  assert.match(instant.lastLi, /^Daily sweep\./);
  assert.match(instant.paragraphs[2], /^… so much more/);
});
check('Nate tweet: replies and later non-contiguous replies by author stay out, avatars dropped', () => {
  assert.doesNotMatch(instant.bodyText, /Great breakdown thanks/);
  assert.doesNotMatch(instant.bodyText, /must not be pulled/);
  assert.equal(instant.figures, 0);
});
check('Nate tweet: background model pass streams and upgrades title everywhere', () => {
  assert.equal(afterAI.title, 'Moving faster with agent teams');
  assert.equal(afterAI.barTitle, 'Moving faster with agent teams');
  assert.equal(afterAI.railTitle, 'Moving faster with agent teams');
  assert.equal(savedNotes?.notes?.title, 'Moving faster with agent teams');
  assert.ok(afterAI.keys > 0);
});
check('Thread on iOS WebKit: standalone heading line becomes title (untitled=false) without duplication', () => {
  assert.equal(onWebKit.pageUntouched, true);
  assert.equal(onWebKit.title, 'How we cut CI times by 10x');
  assert.equal(onWebKit.untitled, false);
  assert.equal(onWebKit.byline, 'Ada Lovelace (@ada)');
  assert.doesNotMatch(onWebKit.text, /How we cut CI times by 10x/);
});
check('Thread on iOS WebKit: bold, italic, Twemoji Unicode and expanded links survive Preprocess.js', () => {
  assert.ok(onWebKit.strongs.includes('Key result'), JSON.stringify(onWebKit.strongs));
  assert.ok(onWebKit.ems.includes('incremental'), JSON.stringify(onWebKit.ems));
  assert.match(onWebKit.text, /94% 🚀/);
  assert.ok(onWebKit.links.some(l => l.href === 'https://example.com/ci' && l.text === 'example.com/ci'));
});
check('Thread on iOS WebKit: photos become a high-res gallery with real alt caption, avatars excluded', () => {
  assert.equal(onWebKit.galleryCount, 2);
  assert.match(onWebKit.gallerySrcs[0].src, /name=large/);
  assert.match(onWebKit.gallerySrcs[0].full, /name=orig/);
  assert.equal(onWebKit.gallerySrcs[0].alt, 'Build latency before and after');
  assert.equal(onWebKit.gallerySrcs[1].alt, '');
  assert.equal(onWebKit.galleryCaption, 'Build latency before and after');
  assert.doesNotMatch(onWebKit.html, /profile_images/);
});
check('Thread on iOS WebKit: self-thread stitches, quoted tweet becomes blockquote, stranger reply excluded', () => {
  assert.match(onWebKit.text, /Second tweet in the thread/);
  assert.match(onWebKit.quoteText, /Bench Bot \(@bench\).*Baseline cold build took 18 minutes/);
  assert.match(onWebKit.quoteImg, /quotedChart.*name=large/);
  assert.doesNotMatch(onWebKit.text, /Random reply that must stay out/);
});
check('FxTwitter JSON -> HTML -> extractArticle round-trips into identical 14-item list + media', () => {
  assert.equal(onWebKit.fxByline, 'Nate (@natebirdman)');
  assert.equal(onWebKit.fxUntitled, true);
  assert.equal(onWebKit.fxListItems, 14);
  assert.equal(onWebKit.fxCaption, 'Swarm topology');
});

for (const line of results) console.log(line);
if (results.some(line => line.startsWith('✗'))) process.exit(1);
