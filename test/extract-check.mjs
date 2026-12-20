// Checks the extractor on small pages shaped like real ones: Ars Technica's
// text split in two around an ad, pieces a site keeps for subscribers (cut
// short by a line that offers the rest, or well short of the words the page
// declares), whole pieces that must not count as previews, free pieces that
// ask subscribers to sign in, a box laid over
// the piece that asks you to sign in, the authors' names above the text, and
// a description written in Markdown. In WebKit, with src/content/extract.js
// bundled as Spine for iPhone bundles it.
//
//   node test/extract-check.mjs
import assert from 'node:assert/strict';
import * as esbuild from 'esbuild';
import { webkit } from 'playwright';

const { outputFiles } = await esbuild.build({
  entryPoints: ['src/content/extract.js'],
  bundle: true,
  write: false,
  format: 'iife',
  globalName: 'spineExtract',
  logLevel: 'warning',
});
const browser = await webkit.launch();
const tab = await browser.newPage();
await tab.route('**/*', route => route.abort());
await tab.setContent('<!doctype html><title>extract</title>');
await tab.addScriptTag({ content: outputFiles[0].text });

// The page parsed from its HTML, as the app reads it, at its own address.
const extract = (html, url) =>
  tab.evaluate(
    ({ html, url }) => {
      const doc = new DOMParser().parseFromString(html, 'text/html');
      const base = doc.createElement('base');
      base.href = url;
      doc.head.prepend(base);
      const found = window.spineExtract.extractArticle(doc, { url });
      if (!found) return null;
      return {
        preview: found.meta.preview,
        dek: found.meta.dek ?? '',
        excerpt: found.meta.excerpt,
        words: found.words,
        texts: found.blocks.map(block => block.textContent.replace(/\s+/g, ' ').trim()).filter(Boolean),
      };
    },
    { html, url },
  );

const TOPICS = ['harbour', 'keeper', 'lantern', 'archive', 'storm', 'ledger', 'coast', 'signal', 'tide', 'beacon'];
const paragraphs = (label, count) =>
  Array.from(
    { length: count },
    (_, i) =>
      `<p>${label}, paragraph ${i + 1}: the ${TOPICS[i % TOPICS.length]} comes up again here, with names, dates and numbers, so that the piece reads as a piece and each paragraph stays its own, and this one ends with its number, ${i + 1}.</p>`,
  ).join('\n');
const SUJETS = ['port', 'gardien', 'phare', 'archive', 'tempête', 'registre', 'côte', 'signal', 'marée', 'balise'];
const paragraphes = count =>
  Array.from(
    { length: count },
    (_, i) =>
      `<p class="article__paragraph">Paragraphe ${i + 1} : le ${SUJETS[i % SUJETS.length]} revient ici, avec des noms, des dates et des chiffres, pour que l’article se lise comme un article, et ce paragraphe finit par son numéro, ${i + 1}.</p>`,
  ).join('\n');
const head = ({ title, site, lang = 'en', extra = '' }) =>
  `<!doctype html><html lang="${lang}"><head><meta charset="utf-8"><title>${title}</title><meta property="og:title" content="${title}"><meta property="og:site_name" content="${site}">${extra}</head>`;

const results = [];
const check = async (name, fn) => {
  try {
    await fn();
    results.push(`✓ ${name}`);
  } catch (error) {
    results.push(`✗ ${name}: ${error.message.split('\n')[0]}`);
  }
};

// Ars Technica: the text comes in two blocks, each beside a rail for ads, with
// an ad between them and the author's note after the second.
const rail = '<div class="dusk:bg-gray-100 hidden min-w-[300px] justify-self-end"><div class="ad-wrapper is-sticky is-rail"></div></div>';
const ars = await extract(
  `${head({ title: 'Here’s what we know about a test in orbit', site: 'Ars Technica', extra: '<meta name="description" content="The test unfolded several hundred miles above Earth.">' })}
<body><div id="app"><main id="main"><article class="double-column h-entry">
<header><h1>Here’s what we know about a test in orbit</h1><p class="dek">The test unfolded several hundred miles above Earth.</p><p class="byline">Stephen Clark</p></header>
<div class="my-2.5 mx-auto"><div class="relative lg:col-span-2"><div class="post-content post-content-double">${paragraphs('First part', 8)}</div></div>${rail}</div>
<div class="ad-wrapper with-label is-fullwidth"><div class="ad">Advertisement</div></div>
<div class="mt-2.5 mx-auto"><div class="relative lg:col-span-2"><div class="post-content post-content-double">${paragraphs('Second part', 10)}</div>
<div class="-mx-2.5 sm:mx-0"></div>
<div class="author-mini-bio"><a href="/author/stephen-clark/">Stephen Clark</a> Space reporter <a href="https://x.com/stephenclark1">@stephenclark1</a></div>
<div class="story-tools"><a href="#comments">Comments</a></div></div>${rail}</div>
</article></main></div></body></html>`,
  'https://arstechnica.com/space/2026/12/a-test-in-orbit/',
);
await check('Ars Technica: both blocks of text, in order, from the first paragraph', () => {
  assert.match(ars.texts[0], /^First part, paragraph 1:/);
  assert.equal(ars.texts.filter(text => /^(First|Second) part, paragraph/.test(text)).length, 18);
  assert.match(ars.texts.at(-1), /^Second part, paragraph 10:/);
  assert.equal(ars.preview, false);
});

// Stratechery: a line offers the rest to subscribers, then the offer itself.
const strat = await extract(
  `${head({ title: 'AWS re:Invent, Structural Security, Ergo', site: 'Stratechery by Ben Thompson' })}
<body><main><article class="post"><h1>AWS re:Invent, Structural Security, Ergo</h1>
<div class="entry-content">${paragraphs('Free part', 4)}
<div class="wp-block-passport-logged-out-view"><p class="has-text-align-center"><strong>Subscribe to Stratechery Plus for full access.</strong></p>
<div class="wp-block-passport-restricted-content"><p>Stratechery Plus includes the Stratechery Update, interviews with founders and executives, and podcasts you can listen to in your own player.</p>
<h3>Frequently asked questions</h3><p>How do I subscribe? Choose a plan on the subscribe page and pay by card, and your subscription renews each year until you cancel it from your account.</p>
<p>Can I give a subscription as a gift? Yes, to send a gift visit the gifts page, choose a plan and say who it is for.</p></div></div>
</div></article></main></body></html>`,
  'https://stratechery.com/2026/aws-reinvent-structural-security/',
);
await check('Stratechery: a preview, ending before the line that offers the rest', () => {
  assert.equal(strat.preview, true);
  assert.match(strat.texts.at(-1), /^Free part, paragraph 4:/);
  assert.ok(!strat.texts.some(text => /subscri|gift/i.test(text)), strat.texts.find(text => /subscri|gift/i.test(text)));
});

// Stratechery as its paid pages are: a one-line teaser, the line, then an
// offer far longer than the teaser: the price, what a subscription brings,
// and the answers to a dozen questions. With and without a declared count.
const plans = ['Daily Brief', 'Interviews', 'Weekly Podcast', 'Tech Talk', 'Asia Talk', 'Sports Talk', 'Long Reads']
  .map(
    name =>
      `<div class="wp-block-columns"><div class="wp-block-column"><figure class="wp-block-image"><a href="https://stratechery.com/${name.toLowerCase().replace(' ', '-')}/"><img src="https://stratechery.com/img/${name.length}.png" width="80" height="80" alt=""></a></figure></div><div class="wp-block-column"><p><strong>${name}</strong><br>What the ${name} brings each week, delivered by email, as a podcast in your own player, or on this site.</p></div></div>`,
  )
  .join('\n');
const questions = Array.from(
  { length: 8 },
  (_, i) =>
    `<p>Question ${i + 1}: can I change how my subscription reaches me?</p><p>Answer ${i + 1}: yes, open your account page, choose the subscriptions tab and pick email, podcast or the web, and the change applies from the next issue on.</p>`,
).join('\n');
const paidPage = extra =>
  `${head({ title: 'Encryption and AI, a primer', site: 'Stratechery by Ben Thompson', extra })}
<body><main><article class="post"><h1>Encryption and AI, a primer</h1>
<div class="entry-content"><p>A primer on what we know and do not know about recent breakthroughs, and why one agency’s privileged position is changing.</p>
<div class="wp-block-group passport-marketing-page"><hr class="wp-block-separator"><h1 class="wp-block-heading"><img src="https://stratechery.com/img/plus.png" width="300" height="60" alt=""></h1>
<div class="wp-block-passport-restricted-content"><div class="wp-block-passport-logged-out-view"><p class="has-text-align-center"><strong>Subscribe to Stratechery Plus for full access.</strong></p>
<div class="wp-block-group"><p>Already subscribed?&nbsp;</p><div class="wp-block-passport-login-link"><a href="https://stratechery.com/login">Log in</a></div></div></div></div>
<div class="wp-block-group"><p class="has-text-align-center"><strong>$15</strong> / month <em>or</em> <strong>$150</strong> / year</p><div class="wp-block-buttons"><a class="wp-block-button__link" href="https://stratechery.com/plan/1">Subscribe to Stratechery Plus</a></div></div>
<p>With Stratechery Plus you get the subscriber-only daily brief and interviews, and every podcast the site makes, in one subscription.</p>
${plans}
<p>Daily briefs are also available by text message, by feed, or on this site; the schedule page says when each one goes out.</p>
<h2>Frequently asked questions</h2>
${questions}
</div></div></article></main></body></html>`;
const paid = [
  ['no count', await extract(paidPage(''), 'https://stratechery.com/2026/encryption-and-ai-a-primer/')],
  ['a declared count', await extract(paidPage('<script type="application/ld+json">{"@context":"https://schema.org","@type":"Article","wordCount":4210}</script>'), 'https://stratechery.com/2026/encryption-and-ai-a-primer/')],
];
for (const [name, found] of paid) {
  await check(`Stratechery’s paid page, ${name}: a preview of its teaser, without the longer offer after the line`, () => {
    assert.ok(found, 'no article');
    assert.equal(found.preview, true);
    assert.deepEqual(found.texts, ['A primer on what we know and do not know about recent breakthroughs, and why one agency’s privileged position is changing.']);
  });
}

// Substack: no line, but the page says how many words the whole piece has.
const substack = `${head({ title: 'Humanity was hitting a wall', site: 'Noahpinion' })}
<body><script>window._preloads = JSON.parse("{\\"post\\":{\\"id\\":1,\\"title\\":\\"Humanity was hitting a wall\\",\\"wordcount\\":WORDS}}")</script>
<main><article class="post"><h1>Humanity was hitting a wall</h1><div class="body markup">${paragraphs('Opening', 8)}</div></article></main></body></html>`;
const noah = await extract(substack.replace('WORDS', '2482'), 'https://www.noahpinion.blog/p/humanity-was-hitting-a-wall');
await check('Substack: a preview, well short of the words the page declares', () => {
  assert.equal(noah.preview, true);
  assert.equal(noah.texts.length, 8);
});
const noahWhole = await extract(substack.replace('WORDS', '330'), 'https://www.noahpinion.blog/p/humanity-was-hitting-a-wall');
await check('Substack: the whole piece, near the words the page declares, is no preview', () => {
  assert.equal(noahWhole.preview, false);
});

// A subscriber's page: marked as not free to read, but all of it is there.
const subscriber = await extract(
  `${head({ title: 'A whole piece for subscribers', site: 'The Paper', extra: '<script type="application/ld+json">{"@context":"https://schema.org","@type":"NewsArticle","headline":"A whole piece for subscribers","isAccessibleForFree":false,"wordCount":420,"hasPart":{"@type":"WebPageElement","isAccessibleForFree":false,"cssSelector":".paywalled"}}</script>' })}
<body><main><article><h1>A whole piece for subscribers</h1><div class="paywalled">${paragraphs('Subscriber', 10)}</div></article></main></body></html>`,
  'https://paper.example/2026/a-whole-piece',
);
await check('A subscriber’s page, marked not free but whole, is no preview', () => {
  assert.equal(subscriber.preview, false);
  assert.equal(subscriber.texts.length, 10);
});

// A forum: a count for the post and one for each comment says nothing.
const forum = await extract(
  `${head({ title: 'A cat-belling problem', site: 'LessWrong' })}
<body><script>window.__APOLLO_STATE__ = {"Post:1":{"wordCount":2397},"Comment:1":{"wordCount":120},"Comment:2":{"wordCount":64}}</script>
<main><div id="postContent">${paragraphs('Post', 8)}</div></main></body></html>`,
  'https://www.lesswrong.com/posts/1/a-cat-belling-problem',
);
await check('A forum page with a count for each comment is no preview', () => {
  assert.equal(forum.preview, false);
});

// A piece that quotes a paywall's words in its own sentence reads on.
const quoting = await extract(
  `${head({ title: 'What paywalls say', site: 'Media Notes' })}
<body><main><article><h1>What paywalls say</h1>${paragraphs('Before', 4)}
<p>Most of the sites we looked at ask readers to subscribe to continue reading after a few paragraphs, and most readers, given that choice, close the tab and look for the story elsewhere, which is what the numbers in this piece show.</p>
${paragraphs('After', 4)}</article></main></body></html>`,
  'https://media.example/what-paywalls-say',
);
await check('A piece that quotes a paywall’s words reads on to its end', () => {
  assert.equal(quoting.preview, false);
  assert.match(quoting.texts.at(-1), /^After, paragraph 4:/);
});

// Le Monde, as its page reads once its scripts have run: a box over the piece
// asks you to sign in, the authors come first, and a line says how much is left.
const lemonde = await extract(
  `${head({ title: 'Comment les futurs data centers risquent d’accaparer l’eau', site: 'Le Monde.fr', lang: 'fr' })}
<body><main><section class="article__wrapper">
<h1 class="article__title">Comment les futurs data centers risquent d’accaparer l’eau</h1>
<div class="modal modal--gift" id="modal-gift" role="dialog"><div class="modal__content"><p class="modal__title">Cet article vous est offert</p>
<p>Pour lire gratuitement cet article réservé aux abonnés, connectez-vous</p><a class="button" href="https://secure.lemonde.fr/sfuser/connexion">Se connecter</a>
<p>Vous n’êtes pas inscrit sur Le Monde ? <a href="https://secure.lemonde.fr/sfuser/register">Inscrivez-vous gratuitement</a></p></div></div>
<article class="article__content">
<p class="meta__authors">Par <a href="/signataires/lea-prati/">Léa Prati</a>, <a href="/signataires/elsa-delmas/">Elsa Delmas</a> et <a href="/signataires/lea-girardot/">Léa Girardot</a></p>
<p class="article__status">Article réservé aux abonnés</p>
${paragraphes(5)}
<p class="article__paragraph">Il vous reste 91.83% de cet article à lire. La suite est réservée aux abonnés.</p>
<p>Déjà abonné ? <a href="https://secure.lemonde.fr/sfuser/connexion">Se connecter</a></p>
</article></section></main></body></html>`,
  'https://www.lemonde.fr/les-decodeurs/article/2026/12/03/data-centers_6817826_4355771.html',
);
await check('Le Monde: a preview, from its first paragraph to the line that says how much is left', () => {
  assert.equal(lemonde.preview, true);
  assert.match(lemonde.texts[0], /^Paragraphe 1 :/);
  assert.match(lemonde.texts.at(-1), /^Paragraphe 5 :/);
});
await check('Le Monde: without the box that asks you to sign in, or the authors as the line under the title', () => {
  assert.ok(!lemonde.texts.some(text => /offert|connectez|abonnés|Léa Prati/.test(text)), lemonde.texts.find(text => /offert|connectez|abonnés|Léa Prati/.test(text)));
  assert.doesNotMatch(lemonde.dek, /offert|connectez|Par|, et/);
});

// A sentence with links in it at the top is the piece itself.
const linked = await extract(
  `${head({ title: 'Two companies in court', site: 'Court Notes' })}
<body><main><article><h1>Two companies in court</h1><p><a href="/apple">Apple</a> sued <a href="/google">Google</a>.</p>${paragraphs('Story', 6)}</article></main></body></html>`,
  'https://court.example/two-companies',
);
await check('A short sentence of links at the top stays in the piece', () => {
  assert.equal(linked.texts[0], 'Apple sued Google.');
});

// The Ethereum blog writes its description in Markdown.
const markdown = await extract(
  `${head({ title: 'Devcon 8 recap', site: 'Ethereum Foundation Blog', extra: '<meta name="description" content="*Thousands of builders* met in Mumbai for **four days**, and 5 * 3 talks ran at once.">' })}
<body><main><article><h1>Devcon 8 recap</h1>${paragraphs('Recap', 6)}</article></main></body></html>`,
  'https://blog.ethereum.org/en/2026/11/25/devcon-recap',
);
await check('A description in Markdown loses its stars, and only those', () => {
  assert.equal(markdown.excerpt, 'Thousands of builders met in Mumbai for four days, and 5 * 3 talks ran at once.');
});

// Free pieces with a short block that mentions what a subscription buys, or
// quotes a site's line in a quotation or a caption, read on to their end.
const mentions = [
  ['Streaming keeps getting pricier', '<p>Disney+ subscribers now pay $15.99 a month for full access to the catalogue.</p>'],
  ['OpenAI ships a new model', '<p>ChatGPT Plus subscribers pay $20 a month for full access to the new model.</p>'],
  ['Game Pass changes again', '<p>Ultimate is now the only subscription tier that pays for full access to day-one releases.</p>'],
  ['Netflix raises prices', '<p>Subscriptions now cost $8 a month for full access.</p>'],
  ['Why readers bounce', '<p>Most of the prompts we tested were short. The one that did worst read, in full:</p><blockquote><p>Subscribe to continue reading.</p></blockquote>'],
  ['The paywall, explained', '<figure><img src="https://media.example/prompt.png" width="800" height="400" alt=""><figcaption>Sign in to continue reading.</figcaption></figure>'],
];
const mentioning = [];
for (const [title, middle] of mentions) {
  const found = await extract(
    `${head({ title, site: 'The Verge' })}<body><main><article><h1>${title}</h1>${paragraphs('Before', 5)}${middle}${paragraphs('After', 6)}</article></main></body></html>`,
    'https://www.theverge.com/2026/12/8/prices',
  );
  mentioning.push(found);
  await check(`${title}: a short block that mentions a subscription doesn’t end the piece`, () => {
    assert.ok(found, 'no article');
    assert.equal(found.preview, false);
    assert.equal(found.texts.filter(text => /^After, paragraph/.test(text)).length, 6);
    assert.match(found.texts.at(-1), /^After, paragraph 6:/);
  });
}

// A paid post its author has opened to everyone says so at the top.
const unlocked = await extract(
  `${head({ title: 'Why the grid is the bottleneck', site: 'Grid Notes' })}
<body><main><article class="post"><h1>Why the grid is the bottleneck</h1><div class="body markup"><p><em>This post is for paid subscribers, but I’ve unlocked it for everyone this week.</em></p>${paragraphs('Story', 10)}</div></article></main></body></html>`,
  'https://gridnotes.substack.com/p/why-the-grid-is-the-bottleneck',
);
await check('A paid post opened to everyone reads whole, and is no preview', () => {
  assert.ok(unlocked, 'no article');
  assert.equal(unlocked.preview, false);
  assert.equal(unlocked.texts.filter(text => /^Story, paragraph/.test(text)).length, 10);
});

// A free piece with a long paragraph built to make the paywall rule backtrack:
// on every paragraph, 24 repeats took most of a second in WebKit, and each
// repeat more doubled it. The rule only reads short blocks, so it doesn't.
for (const repeats of [26, 4]) {
  const html = `${head({ title: 'A free piece', site: 'News' })}<body><main><article><h1>A free piece</h1>${paragraphs('Before', 4)}<p>${'Subscribe to x for full access '.repeat(repeats)}z</p>${paragraphs('After', 6)}</article></main></body></html>`;
  const start = performance.now();
  const found = await extract(html, 'https://news.example/a-free-piece');
  const ms = Math.round(performance.now() - start);
  await check(`A paragraph of “Subscribe to x for full access” ${repeats} times reads in under half a second, and the piece reads whole (${ms} ms)`, () => {
    assert.ok(ms < 500, `${ms} ms`);
    assert.equal(found.preview, false);
    assert.match(found.texts.at(-1), /^After, paragraph 6:/);
  });
}

// A line short in words and long in characters: trimming the dashes around
// what might be a stop line took seconds on a long run of them inside the
// line, 2 at 64,000 in WebKit (extractor review of 5e31af1).
const dashes = await (async () => {
  const html = `${head({ title: 'A free piece', site: 'News' })}<body><main><article><h1>A free piece</h1>${paragraphs('Before', 4)}<p>Part two ${'—'.repeat(64000)} begins</p>${paragraphs('After', 6)}</article></main></body></html>`;
  const start = performance.now();
  const found = await extract(html, 'https://news.example/a-free-piece');
  return { found, ms: Math.round(performance.now() - start) };
})();
await check(`A line with 64,000 dashes in it reads in under half a second, and the piece reads whole (${dashes.ms} ms)`, () => {
  assert.ok(dashes.ms < 500, `${dashes.ms} ms`);
  assert.equal(dashes.found.preview, false);
  assert.match(dashes.found.texts.at(-1), /^After, paragraph 6:/);
});
// The same for two trims at the end of a block: a contents line's dotted
// leader, and a long run of spaces inside code, each over a second at 64,000
// (extractor review of 4c60ed3).
const long = [];
for (const [name, block] of [
  ['a contents line with 64,000 dots in its leader', `<p>Contents${'.'.repeat(64000)}5</p>`],
  ['code with 64,000 spaces inside it', `<pre><code>let a = 1;${' '.repeat(64000)}let b = 2;</code></pre>`],
]) {
  const html = `${head({ title: 'A free piece', site: 'News' })}<body><main><article><h1>A free piece</h1>${paragraphs('Before', 4)}${block}${paragraphs('After', 6)}</article></main></body></html>`;
  const start = performance.now();
  const found = await extract(html, 'https://news.example/a-free-piece');
  const ms = Math.round(performance.now() - start);
  long.push(found);
  await check(`A piece with ${name} reads in under half a second, and reads whole (${ms} ms)`, () => {
    assert.ok(ms < 500, `${ms} ms`);
    assert.equal(found.preview, false);
    assert.match(found.texts.at(-1), /^After, paragraph 6:/);
  });
}

// The lines real sites stop at, each a paragraph or heading of its own, and
// the offer after them.
const signIn = '<p>Déjà abonné ? <a href="https://secure.lemonde.fr/sfuser/connexion">Se connecter</a></p>';
const stops = [
  ['Noahpinion', 'h2', 'This post is for paid subscribers', '<p>Already a paid subscriber? <a href="https://substack.com/sign-in">Sign in</a></p>'],
  ['Noahpinion', 'h2', 'Keep reading with a 7-day free trial', '<p>Subscribe to Noahpinion to keep reading this post and get 7 days of free access to the full post archives.</p>'],
  ['A city paper', 'p', 'Sign in or subscribe to continue reading.', '<p>Already a subscriber? Sign in</p><p>Get unlimited access from $1 a week.</p>'],
  ['A city paper', 'p', 'Already a subscriber? Sign in to continue reading.', '<p>Get unlimited access from $1 a week.</p>'],
  ['Le Monde.fr', 'p', 'Il vous reste 76% de cet article à lire.', signIn],
  ['Le Monde.fr', 'p', 'La suite est réservée aux abonnés.', signIn],
];
const stopped = [];
for (const [site, tag, line, offer] of stops) {
  const french = site === 'Le Monde.fr';
  const found = await extract(
    `${head({ title: 'A piece for subscribers', site, lang: french ? 'fr' : 'en' })}<body><main><article><h1>A piece for subscribers</h1><div class="body markup">${french ? paragraphes(5) : paragraphs('Free part', 4)}<${tag}>${line}</${tag}>${offer}</div></article></main></body></html>`,
    french ? 'https://www.lemonde.fr/economie/article/2026/12/08/piece_6817900_3234.html' : 'https://www.noahpinion.blog/p/a-piece-for-subscribers',
  );
  stopped.push(found);
  await check(`${site}: a preview that ends before “${line}”`, () => {
    assert.equal(found.preview, true);
    assert.match(found.texts.at(-1), french ? /^Paragraphe 5 :/ : /^Free part, paragraph 4:/);
  });
}

// A stop line with “Already a subscriber? Sign in” in the same paragraph or
// heading, before or after it, still ends the piece: only the bare line ends
// nothing (code review of 71b21cf).
const together = [
  ['p', 'Subscribe to continue reading. Already a subscriber? <a href="https://city.example/login">Sign in</a>.'],
  ['h2', 'This post is for paid subscribers. Already a subscriber? Log in'],
  ['p', 'Already a subscriber? Sign in<br>Subscribe to continue reading.'],
  ['h2', 'Keep reading with a 7-day free trial. Already a subscriber? Sign in'],
  // Other ways sites word and lay it out (extractor review of 6c65860): run
  // on with no space where the page joins its tags, after a bar, with an
  // arrow, as a sign-in that runs on into the call, and with the sign-in
  // a button.
  ['p', '<span>Subscribe to continue reading.</span><span>Already a subscriber?</span><a href="https://city.example/login">Sign in</a>'],
  ['p', 'Subscribe to continue reading | Already a subscriber? <a href="https://city.example/login">Log in →</a>'],
  ['p', 'Already a subscriber? <a href="https://city.example/login">Sign in</a> or subscribe to continue reading.'],
  ['h2', 'This post is for paid subscribers. Already a paid subscriber? <button type="button">Sign in</button>'],
];
for (const [tag, line] of together) {
  const found = await extract(
    `${head({ title: 'A piece for subscribers', site: 'The City Paper' })}<body><main><article><h1>A piece for subscribers</h1>${paragraphs('Free part', 4)}<${tag}>${line}</${tag}><p>Get unlimited access from $1 a week, then $4 a week.</p><p>Cancel anytime from your account page.</p></article></main></body></html>`,
    'https://city.example/2026/12/a-piece-for-subscribers',
  );
  stopped.push(found);
  await check(`A preview that ends before a stop line with the nudge in one ${tag}: “${line.replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ').trim()}”`, () => {
    assert.equal(found.preview, true);
    assert.match(found.texts.at(-1), /^Free part, paragraph 4:/);
  });
}

// Free pieces with such a line and more of the piece after it. “Already a
// subscriber? Sign in” alone only asks subscribers to sign in, and free pieces
// carry it under the byline, under a date or in the middle: it ends nothing,
// and the piece reads whole without it. A heading that is word for word a
// site's stop line, or a site's offer, in the middle ends the piece there, as
// on a paid page: what follows a paid piece's line can be as long as a free
// piece's second half, so nothing tells the two apart.
const nudge = '<p>Already a subscriber? <a href="https://city.example/login">Sign in</a></p>';
const renumber = (html, by) => html.replace(/paragraph (\d+)/g, (_, n) => `paragraph ${Number(n) + by}`);
const nudges = [
  ['“Already a subscriber? Sign in” under the byline', `<p class="byline">By A. Writer</p>${nudge}${paragraphs('Story', 9)}`, 9, false],
  ['“Already a subscriber? Sign in” under a date line', `<p>8 December 2026</p>${nudge}${paragraphs('Story', 9)}`, 9, false],
  ['“Already a subscriber? Sign in” after paragraph 3', `${paragraphs('Story', 3)}${nudge}${renumber(paragraphs('Story', 6), 3)}`, 9, false],
  ['“Already a subscriber? Sign in” in bold after paragraph 3', `${paragraphs('Story', 3)}<p><b>Already a subscriber? <a href="https://city.example/login">Sign in</a></b></p>${renumber(paragraphs('Story', 6), 3)}`, 9, false],
  ['“Already a subscriber? Sign in” in bold under a date line', `<p>8 December 2026</p><p><strong>Already a subscriber? Sign in</strong></p>${paragraphs('Story', 9)}`, 9, false],
  ['“Already a subscriber? Sign in” as a heading after paragraph 3', `${paragraphs('Story', 3)}<h3>Already a subscriber? Sign in</h3>${renumber(paragraphs('Story', 6), 3)}`, 9, false],
  ['“Already a subscriber? Sign in:” after paragraph 3', `${paragraphs('Story', 3)}<p>Already a subscriber? <a href="https://city.example/login">Sign in</a>:</p>${renumber(paragraphs('Story', 6), 3)}`, 9, false],
  ['“Already a paid subscriber? Sign in →” after paragraph 3', `${paragraphs('Story', 3)}<p>Already a paid subscriber? <a href="https://city.example/login">Sign in →</a></p>${renumber(paragraphs('Story', 6), 3)}`, 9, false],
  ['“Already a subscriber? Login” under the byline', `<p class="byline">By A. Writer</p><p>Already a subscriber? <a href="https://city.example/login">Login</a></p>${paragraphs('Story', 9)}`, 9, false],
  ['“Already a subscriber? Log in here.” after paragraph 3', `${paragraphs('Story', 3)}<p>Already a subscriber? <a href="https://city.example/login">Log in here</a>.</p>${renumber(paragraphs('Story', 6), 3)}`, 9, false],
  ['“Already a subscriber?Sign-in”, with no space, after paragraph 3', `${paragraphs('Story', 3)}<p><span>Already a subscriber?</span><a href="https://city.example/login">Sign-in</a></p>${renumber(paragraphs('Story', 6), 3)}`, 9, false],
  ['“Already a subscriber?” and a sign-in button after paragraph 3', `${paragraphs('Story', 3)}<p>Already a subscriber? <button type="button">Sign in</button></p>${renumber(paragraphs('Story', 6), 3)}`, 9, false],
  ['“Already a subscriber?” and a sign-in button in their own spans after paragraph 3', `${paragraphs('Story', 3)}<div><span>Already a subscriber?</span> <button type="button">Sign in</button></div>${renumber(paragraphs('Story', 6), 3)}`, 9, false],
  ['“Already a subscriber?” and “Sign in” as two lines after paragraph 3', `${paragraphs('Story', 3)}<p>Already a subscriber?</p><p><a href="https://city.example/login">Sign in</a></p>${renumber(paragraphs('Story', 6), 3)}`, 9, false],
  ['a heading “Sign up to keep reading” in the middle', `${paragraphs('Story', 4)}<h2>Sign up to keep reading</h2>${paragraphs('Story', 6).replace(/paragraph (\d+)/g, (_, n) => `paragraph ${Number(n) + 4}`)}`, 4, true],
  ['an offer “Subscribe now for full access” in the middle', `${paragraphs('Story', 4)}<h3>Subscribe now for full access</h3><p>Grid Weekly Pro has the data behind every chart.</p>${paragraphs('Story', 6).replace(/paragraph (\d+)/g, (_, n) => `paragraph ${Number(n) + 4}`)}`, 4, true],
];
const nudged = [];
for (const [name, body, count, cut] of nudges) {
  const found = await extract(
    `${head({ title: 'The keeper’s log', site: 'The City Paper' })}<body><main><article><h1>The keeper’s log</h1>${body}</article></main></body></html>`,
    'https://city.example/2026/12/keepers-log',
  );
  nudged.push(found);
  await check(`A free piece with ${name} ${cut ? 'ends before it, as a preview' : 'reads whole, and is no preview'}`, () => {
    assert.ok(found, 'no article');
    assert.equal(found.preview, cut);
    assert.equal(found.texts.filter(text => /^Story, paragraph/.test(text)).length, count);
    assert.match(found.texts.at(-1), new RegExp(`^Story, paragraph ${count}:`));
    assert.ok(!found.texts.some(text => /subscriber/.test(text)), found.texts.find(text => /subscriber/.test(text)));
    assert.ok(!found.texts.some(text => /^(sign|log)[ -]?in\b/i.test(text)), found.texts.find(text => /^(sign|log)[ -]?in\b/i.test(text)));
  });
}

// A site's card: the question, and a sign-in the cleaner takes away, as a
// button in a box of its own, a link set as a button, or a form. A rule that
// kept the question alone, as a writer's own, kept these too, as a stray line
// or a chapter of its own (extractor review of 4c60ed3). In a paid piece the
// card comes just before the stop line, and the preview ends before both.
const cards = [
  ['the question, then a sign-in button in a box of its own', '<div class="signin-card"><p>Already a subscriber?</p><div class="actions"><button type="button">Sign in</button></div></div>'],
  ['the question as a heading, then a log-in button', '<div class="signin-card"><h3>Already a subscriber?</h3><p><button type="button">Log in</button></p></div>'],
  ['the question, then a link set as a button in a box of its own', '<div class="signin-card"><p>Already a subscriber?</p><div class="actions"><a class="btn" href="https://city.example/login">Sign in</a></div></div>'],
  ['the question, then a sign-in form', '<div class="signin-card"><p>Already a subscriber?</p><form action="https://city.example/login"><input type="email" placeholder="Email"><input type="submit" value="Sign in"></form></div>'],
  ['the question, then “Sign in to your account”', '<div class="signin-card"><p>Already a subscriber?</p><p><button type="button">Sign in to your account</button></p></div>'],
];
const carded = [];
for (const [name, card] of cards) {
  for (const paid of [false, true]) {
    const body = paid
      ? `${paragraphs('Story', 4)}${card}<h2>Subscribe to continue reading</h2><p>Offer: $1 a week for a year.</p>${renumber(paragraphs('Story', 3), 4)}`
      : `${paragraphs('Story', 3)}${card}${renumber(paragraphs('Story', 6), 3)}`;
    const found = await extract(
      `${head({ title: 'The keeper’s log', site: 'The City Paper' })}<body><main><article><h1>The keeper’s log</h1>${body}</article></main></body></html>`,
      'https://city.example/2026/12/keepers-log',
    );
    carded.push(found);
    const count = paid ? 4 : 9;
    await check(`A ${paid ? 'paid' : 'free'} piece with a card, ${name}, ${paid ? 'ends before the card, as a preview' : 'loses the card and reads whole'}`, () => {
      assert.ok(found, 'no article');
      assert.equal(found.preview, paid);
      assert.equal(found.texts.filter(text => /^Story, paragraph/.test(text)).length, count);
      assert.match(found.texts.at(-1), new RegExp(`^Story, paragraph ${count}:`));
      assert.ok(!found.texts.some(text => /subscriber|^(sign|log)[ -]?in\b/i.test(text)), found.texts.find(text => /subscriber|^(sign|log)[ -]?in\b/i.test(text)));
    });
  }
}

// So a writer's own “Already a subscriber?” goes as well, as a heading or a
// reader's question, and the words under it stay.
const own = [
  ['a heading “Already a subscriber?” over its own part', `${paragraphs('Story', 3)}<h2>New here?</h2>${renumber(paragraphs('Story', 2), 3)}<h2>Already a subscriber?</h2>${renumber(paragraphs('Story', 4), 5)}`, ['New here?']],
  ['a reader’s question “Already a subscriber?” in bold, then its answer', `${paragraphs('Story', 3)}<p><strong>Already a subscriber?</strong></p><p>Yes, and the print edition still arrives on Saturdays, with the crossword.</p>${renumber(paragraphs('Story', 6), 3)}`, ['Yes, and the print edition still arrives on Saturdays, with the crossword.']],
];
const owned = [];
for (const [name, body, kept] of own) {
  const found = await extract(
    `${head({ title: 'The keeper’s log', site: 'The City Paper' })}<body><main><article><h1>The keeper’s log</h1>${body}</article></main></body></html>`,
    'https://city.example/2026/12/keepers-log',
  );
  owned.push(found);
  await check(`A free piece with ${name} loses only the question, reads whole, and is no preview`, () => {
    assert.ok(found, 'no article');
    assert.equal(found.preview, false);
    assert.equal(found.texts.filter(text => /^Story, paragraph/.test(text)).length, 9);
    for (const text of kept) assert.ok(found.texts.includes(text), `lost “${text}”`);
    assert.ok(!found.texts.some(text => /subscriber/.test(text)), found.texts.find(text => /subscriber/.test(text)));
  });
}
// A “Sign in” heading under the site's line is the writer's own, as the
// heading of a help piece's part. It went too, and its part ran on under the
// one before: under the whole line (extractor review of 4c6cf85), and under
// the question whose button the cleaner takes away (extractor review of
// 0d01d4d). So does one written as a bold line, which has no link, where the
// site's bold sign-in has one (second extractor review of 0d01d4d).
const helped = [];
for (const [shape, line] of [
  ['“Already a subscriber? Sign in”', '<p>Already a subscriber? <a href="https://city.example/login">Sign in</a></p>'],
  ['“Already a subscriber?” and a sign-in button', '<p>Already a subscriber? <button type="button">Sign in</button></p>'],
  ['“Already a subscriber?” and a “Sign in here” button in their own spans', '<div><span>Already a subscriber?</span> <button type="button">Sign in here</button></div>'],
]) {
  for (const [name, heading] of [
    ['a part headed “Sign in”', '<h2>Sign in</h2>'],
    ['a part headed “Log in”', '<h3>Log in</h3>'],
    ['a part headed “Sign in” in bold', '<p><strong>Sign in</strong></p>'],
    ['a part headed “Log in” in bold', '<p><b>Log in</b></p>'],
  ]) {
    const found = await extract(
      `${head({ title: 'Getting started', site: 'The City Paper' })}<body><main><article><h1>Getting started</h1>${paragraphs('Story', 3)}${line}${heading}${renumber(paragraphs('Story', 6), 3)}</article></main></body></html>`,
      'https://city.example/help/getting-started',
    );
    helped.push(found);
    const title = heading.replace(/<[^>]+>/g, '');
    await check(`A help piece with the site’s ${shape} over ${name} loses the site’s line and keeps the heading`, () => {
      assert.ok(found, 'no article');
      assert.equal(found.preview, false);
      assert.equal(found.texts.filter(text => /^Story, paragraph/.test(text)).length, 9);
      assert.ok(found.texts.includes(title), `lost the heading “${title}”`);
      assert.ok(!found.texts.some(text => /subscriber/.test(text)), found.texts.find(text => /subscriber/.test(text)));
    });
  }
}
// A sign-in link on its own line under the site's whole line is the site's
// too, plain or in bold: both lines go, and no chapter “Log in” is left. It
// stayed, as a stray line or a chapter (extractor review of 0d01d4d). The
// story starts above the lines, where a link alone at the top goes anyway
// (second extractor review of 0d01d4d).
const signed = [];
for (const [name, below] of [
  ['a “Log in” link', '<p><a href="https://city.example/login">Log in</a></p>'],
  ['a “Log in” link in bold', '<p><strong><a href="https://city.example/login">Log in</a></strong></p>'],
]) {
  for (const paid of [false, true]) {
    const story = paid ? `${renumber(paragraphs('Story', 3), 3)}<p>Subscribe to continue reading.</p>` : renumber(paragraphs('Story', 6), 3);
    const found = await extract(
      `${head({ title: 'The keeper’s log', site: 'The City Paper' })}<body><main><article><h1>The keeper’s log</h1>${paragraphs('Story', 3)}<p>Already a subscriber? <a href="https://city.example/login">Sign in</a></p>${below}${story}</article></main></body></html>`,
      'https://city.example/2026/12/keepers-log',
    );
    signed.push(found);
    await check(`A ${paid ? 'paid' : 'free'} piece with the site’s “Already a subscriber? Sign in” over ${name} loses both lines`, () => {
      assert.ok(found, 'no article');
      assert.equal(found.preview, paid);
      assert.equal(found.texts.filter(text => /^Story, paragraph/.test(text)).length, paid ? 6 : 9);
      assert.ok(!found.texts.some(text => /subscriber|log in/i.test(text)), found.texts.find(text => /subscriber|log in/i.test(text)));
    });
  }
}
// The site's bold sign-in, written as a link the reader can't follow or a
// link round its block, still goes: the link was gone before the rule
// looked, and a “Log in” chapter took the story's paragraphs under it
// (extractor review of the second fixes to 0d01d4d). The writer's own
// headings are bold lines here, as on many blogs.
const dropped = [];
for (const [name, below] of [
  ['a javascript: link', '<p><strong><a href="javascript:void(0)">Log in</a></strong></p>'],
  ['an empty link', '<p><strong><a href="">Log in</a></strong></p>'],
  ['a link with no address', '<p><strong><a class="login" role="button">Log in</a></strong></p>'],
  ['a link round its block', '<a href="https://city.example/login"><div><strong>Log in</strong></div></a>'],
]) {
  for (const line of ['<p>Already a subscriber?</p>', '<p>Already a subscriber? <a href="https://city.example/login">Sign in</a></p>']) {
    const found = await extract(
      `${head({ title: 'The keeper’s log', site: 'The City Paper' })}<body><main><article><h1>The keeper’s log</h1><p><strong>The first winter</strong></p>${paragraphs('Story', 3)}${line}${below}<p><strong>The second winter</strong></p>${renumber(paragraphs('Story', 6), 3)}</article></main></body></html>`,
      'https://city.example/2026/12/keepers-log',
    );
    dropped.push(found);
    await check(`A free piece with the site’s ${line.includes('Sign in') ? 'whole line' : 'question alone'} over a bold “Log in” as ${name} loses both lines and keeps its own headings`, () => {
      assert.ok(found, 'no article');
      assert.equal(found.preview, false);
      assert.equal(found.texts.filter(text => /^Story, paragraph/.test(text)).length, 9);
      assert.ok(!found.texts.some(text => /subscriber|log in/i.test(text)), found.texts.find(text => /subscriber|log in/i.test(text)));
      assert.ok(found.texts.includes('The second winter'), 'lost the heading “The second winter”');
    });
  }
}
// A bold line in a quotation stays, as a bold line: taken for a heading, it
// went, and a pull quote in bold went whole (extractor review of the second
// fixes to 0d01d4d).
const pulled = await extract(
  `${head({ title: 'The keeper’s log', site: 'The City Paper' })}<body><main><article><h1>The keeper’s log</h1>${paragraphs('Story', 3)}<blockquote><p><strong>“We never saw the light again”</strong></p></blockquote>${renumber(paragraphs('Story', 3), 3)}<blockquote><p><strong>The harbour board’s motto, 1868</strong></p><p>Keep the light, whatever the weather.</p></blockquote>${renumber(paragraphs('Story', 3), 6)}</article></main></body></html>`,
  'https://city.example/2026/12/keepers-log',
);
await check('A quotation keeps a bold line in it, alone or over a plain one', () => {
  assert.ok(pulled, 'no article');
  assert.equal(pulled.texts.filter(text => /^Story, paragraph/.test(text)).length, 9);
  assert.ok(pulled.texts.some(text => text.includes('We never saw the light again')), 'lost the pull quote');
  assert.ok(pulled.texts.some(text => text.includes('The harbour board’s motto, 1868')), 'lost the motto');
  assert.ok(pulled.texts.some(text => text.includes('Keep the light')), 'lost the line under the motto');
});
// The site's sign-in may be no link at all, but a div a script answers. On a
// line of its own under the question, it goes all the same: asked for a
// link, it stayed (second extractor review of 0d01d4d).
const scripted = [];
for (const paid of [false, true]) {
  const story = paid ? `${renumber(paragraphs('Story', 3), 3)}<p>Subscribe to continue reading.</p>` : renumber(paragraphs('Story', 6), 3);
  const found = await extract(
    `${head({ title: 'The keeper’s log', site: 'The City Paper' })}<body><main><article><h1>The keeper’s log</h1>${paragraphs('Story', 3)}<div class="card"><div role="heading" aria-level="3">Already a subscriber?</div><div role="button" tabindex="0">Sign in</div></div>${story}</article></main></body></html>`,
    'https://city.example/2026/12/keepers-log',
  );
  scripted.push(found);
  await check(`A ${paid ? 'paid' : 'free'} piece with the site’s “Already a subscriber?” over a “Sign in” a script answers loses both lines`, () => {
    assert.ok(found, 'no article');
    assert.equal(found.preview, paid);
    assert.equal(found.texts.filter(text => /^Story, paragraph/.test(text)).length, paid ? 6 : 9);
    assert.ok(!found.texts.some(text => /subscriber|sign in/i.test(text)), found.texts.find(text => /subscriber|sign in/i.test(text)));
  });
}
// With no question above it, a sign-in on a line of its own is the
// writer's: a help piece's step, a link plain or in bold. Nothing checked
// that only the line under the question goes (second extractor review of
// 0d01d4d).
const linkedSteps = await extract(
  `${head({ title: 'Getting started', site: 'The City Paper' })}<body><main><article><h1>Getting started</h1>${paragraphs('Story', 3)}<p><a href="https://city.example/login">Sign in</a></p>${renumber(paragraphs('Story', 3), 3)}<p><strong><a href="https://city.example/login">Log in</a></strong></p>${renumber(paragraphs('Story', 3), 6)}</article></main></body></html>`,
  'https://city.example/help/getting-started',
);
await check('A help piece with a “Sign in” link and a bold “Log in” link on lines of their own, and no question above them, keeps both', () => {
  assert.ok(linkedSteps, 'no article');
  assert.equal(linkedSteps.preview, false);
  assert.equal(linkedSteps.texts.filter(text => /^Story, paragraph/.test(text)).length, 9);
  assert.ok(linkedSteps.texts.includes('Sign in'), 'lost “Sign in”');
  assert.ok(linkedSteps.texts.includes('Log in'), 'lost “Log in”');
});
const button = await extract(
  `${head({ title: 'The keeper’s log', site: 'The City Paper' })}<body><main><article><h1>The keeper’s log</h1>${paragraphs('Story', 3)}<p>Comments are open to every reader. <button type="button">Sign in</button></p>${renumber(paragraphs('Story', 6), 3)}</article></main></body></html>`,
  'https://city.example/2026/12/keepers-log',
);
await check('A sign-in button after no question leaves no words behind', () => {
  assert.ok(button.texts.includes('Comments are open to every reader.'), JSON.stringify(button.texts.slice(2, 5)));
  assert.ok(!button.texts.some(text => /sign in/i.test(text)), button.texts.find(text => /sign in/i.test(text)));
});

// The same nudge after a free piece's last paragraph: the piece keeps every
// paragraph and is no preview, and the line goes.
const ending = await extract(
  `${head({ title: 'The keeper’s log', site: 'The City Paper' })}<body><main><article><h1>The keeper’s log</h1>${paragraphs('Story', 9)}<p>Enjoyed this? Our journalism is funded by readers like you.</p>${nudge}</article></main></body></html>`,
  'https://city.example/2026/12/keepers-log',
);
await check('A free piece with “Already a subscriber? Sign in” after its last paragraph keeps it all, and is no preview', () => {
  assert.equal(ending.texts.filter(text => /^Story, paragraph/.test(text)).length, 9);
  assert.ok(!ending.texts.some(text => /subscriber/.test(text)), ending.texts.find(text => /subscriber/.test(text)));
  assert.equal(ending.preview, false);
});

// A paid piece that asks subscribers to sign in under its byline, then stops
// where the free part ends.
const asksThenStops = await extract(
  `${head({ title: 'A piece for subscribers', site: 'The City Paper' })}<body><main><article><h1>A piece for subscribers</h1><p class="byline">By A. Writer</p>${nudge}${paragraphs('Free part', 4)}<p>Subscribe to continue reading.</p><p>Get unlimited access from $1 a week.</p></article></main></body></html>`,
  'https://city.example/2026/12/a-piece-for-subscribers',
);
await check('A paid piece that asks subscribers to sign in under its byline is a preview that ends before “Subscribe to continue reading.”', () => {
  assert.equal(asksThenStops.preview, true);
  assert.match(asksThenStops.texts.at(-1), /^Free part, paragraph 4:/);
});

// A tutorial built with Hugo: its declared count is every word of the post,
// code included.
const snippet = Array.from(
  { length: 3 },
  (_, i) =>
    `def handler_${i}(event, context):\n    items = load_items(event["bucket"], event["key"])\n    for item in items:\n        if item.ready and not item.archived:\n            publish(item, topic="updates", retries=3, timeout=30)\n    return {"status": 200, "count": len(items)}`,
).join('\n');
const steps = Array.from(
  { length: 14 },
  (_, i) =>
    `<p>Step ${i + 1} explains what the next snippet does and why the loop keeps its state between calls, so that the reader can follow along and try it on their own machine with a fresh project, and this paragraph ends with its number, ${i + 1}.</p>${i % 2 ? `<pre><code>${snippet}</code></pre>` : ''}`,
).join('\n');
const hugoWords = steps.replace(/<[^>]+>/g, ' ').split(/\s+/).filter(Boolean).length;
const hugo = await extract(
  `${head({ title: 'Writing a small event handler | Dev Notes', site: 'Dev Notes', extra: `<script type="application/ld+json">{"@context": "https://schema.org", "@type": "BlogPosting", "headline": "Writing a small event handler", "wordCount": "${hugoWords}"}</script>` })}
<body><main><article class="post-single"><header class="post-header"><h1 class="post-title">Writing a small event handler</h1></header><div class="post-content">${steps}</div></article></main></body></html>`,
  'https://devnotes.example/posts/a-small-event-handler/',
);
await check('A whole tutorial whose declared count includes its code is no preview', () => {
  assert.equal(hugo.preview, false);
  assert.equal(hugo.texts.filter(text => /^Step \d+ explains/.test(text)).length, 14);
  assert.equal(hugo.texts.filter(text => /^def handler_0/.test(text)).length, 7);
});

// No description: the first paragraph is the summary, code names and all.
const dunder = await extract(
  `<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Packages, explained</title><meta property="og:site_name" content="Py Notes"></head>
<body><main><article><h1>Packages, explained</h1><p>How Python’s __init__.py files decide what a package exports, and why the order matters.</p>${paragraphs('Section', 8)}</article></main></body></html>`,
  'https://pynotes.example/packages-explained',
);
await check('A summary keeps the underscores in __init__.py', () => {
  assert.equal(dunder.excerpt, 'How Python’s __init__.py files decide what a package exports, and why the order matters.');
  assert.equal(dunder.texts[0], 'How Python’s __init__.py files decide what a package exports, and why the order matters.');
  assert.equal(dunder.dek, '');
});

// The web app parses the fetched page itself, with no base element, so the
// page's own address is the app's. Its relative links and pictures went to
// Spine's server, and the pictures vanished (extractor review of the second
// fixes to 0d01d4d). So this page is the app's, at its address and with its
// policy, which blocks a base element.
const app = await browser.newPage();
await app.route('**/*', route =>
  route.request().url() === 'https://share.example/app/'
    ? route.fulfill({ contentType: 'text/html', headers: { 'Content-Security-Policy': "base-uri 'none'" }, body: '<!doctype html><title>Spine</title>' })
    : route.abort(),
);
await app.goto('https://share.example/app/');
await app.addScriptTag({ content: outputFiles[0].text });
const addresses = await app.evaluate(
  ({ html, url }) => {
    const doc = new DOMParser().parseFromString(html, 'text/html');
    const found = window.spineExtract.extractArticle(doc, { url });
    if (!found) return null;
    const all = (selector, name) => found.blocks.flatMap(block => [...block.querySelectorAll(selector)].map(element => element.getAttribute(name)));
    return { links: all('a[href]', 'href'), images: [...all('img[src]', 'src'), ...all('img[srcset]', 'srcset')] };
  },
  {
    html: `${head({ title: 'The keeper’s log', site: 'The City Paper' })}<body><main><article><h1>The keeper’s log</h1>${paragraphs('Story', 3)}<p>See <a href="/2026/11/the-first-keeper">the first keeper</a>, <a href="notes/lamp-oil">the lamp oil</a>, <a href="../archive">the archive</a> and <a href="#ledger">the ledger</a>.</p><figure><img src="/images/harbour-wall.jpg" srcset="/images/harbour-wall-2x.jpg 2x" width="1200" height="800" alt="The harbour wall"><figcaption>The harbour wall.</figcaption></figure>${renumber(paragraphs('Story', 3), 3)}<h2 id="ledger">The ledger</h2>${renumber(paragraphs('Story', 3), 6)}</article></main></body></html>`,
    url: 'https://city.example/2026/12/keepers-log',
  },
);
await check('A page parsed with no base element keeps its links and pictures on its own site', () => {
  assert.ok(addresses, 'no article');
  assert.deepEqual(addresses.links, ['https://city.example/2026/11/the-first-keeper', 'https://city.example/2026/12/notes/lamp-oil', 'https://city.example/2026/archive', '#ledger']);
  assert.ok(addresses.images.length >= 2, `pictures: ${addresses.images.join(' | ')}`);
  assert.ok(addresses.images.every(src => src.startsWith('https://city.example/images/')), addresses.images.join(' | '));
});

await check('Every result says whether it is a preview, as true or false', () => {
  for (const found of [ars, strat, ...paid.map(([, found]) => found), noah, noahWhole, subscriber, forum, quoting, lemonde, linked, markdown, ...mentioning, unlocked, dashes.found, ...long, ...stopped, ...nudged, ...carded, ...owned, ...helped, ...signed, ...dropped, pulled, ...scripted, linkedSteps, button, ending, asksThenStops, hugo, dunder]) {
    assert.equal(typeof found?.preview, 'boolean');
  }
});

// Financial Times: a signed-out barrier page ("Subscribe to read") is never
// extracted as an article; inspectBarrier classifies it as a paywall and
// recovers the real article headline and authors even when Cloudflare's
// passive precursor script is present.
const ftBarrierHTML = `<!doctype html><html lang="en-GB"><head><meta charset="utf-8">
<title>Subscribe to read</title>
<meta property="og:title" content="European bond yields climb after fiscal plan">
<meta property="og:description" content="Investors reassess long-dated sovereign debt.">
<meta property="og:image" content="https://images.ft.com/v3/image/raw/photo.jpg?source=next-barrier-page">
<meta name="ft:article-word-count" content="1480">
<meta name="ft:article-author" content="Martin Arnold">
<meta name="ft:article-published-date" content="2026-12-19T18:00:00Z">
<script src="https://www.ft.com/cdn-cgi/challenge-platform/scripts/precursor/main.js?ray=abc"></script>
</head><body>
<div data-component="heroOffer">
  <h1>Subscribe to unlock this article</h1>
  <p>Only £1 for 4 weeks. Then £59 per month. Complete digital access to quality FT journalism on any device. Cancel anytime during your trial.</p>
  <p>Global news and analysis, expert opinion, FT App on Android and iOS, First FT, 20+ curated newsletters, FT Videos and Podcasts, 10 monthly gift articles, Lex and FT Digital Edition.</p>
</div>
</body></html>`;
const ftBarrier = await tab.evaluate(({ html, url }) => {
  const doc = new DOMParser().parseFromString(html, 'text/html');
  return {
    article: window.spineExtract.extractArticle(doc, { url }),
    barrier: window.spineExtract.inspectBarrier(doc, { url }),
  };
}, { html: ftBarrierHTML, url: 'https://www.ft.com/content/11111111-2222-3333-4444-555555555555' });
await check('Financial Times: a signed-out barrier page is classified as a paywall with the real headline', () => {
  assert.equal(ftBarrier.article, null);
  assert.equal(ftBarrier.barrier?.kind, 'paywall');
  assert.equal(ftBarrier.barrier?.meta.title, 'European bond yields climb after fiscal plan');
  assert.equal(ftBarrier.barrier?.meta.siteName, 'Financial Times');
  assert.equal(ftBarrier.barrier?.meta.byline, 'Martin Arnold');
});

// Financial Times: a signed-in article with .n-content-body, Cloudflare's
// passive precursor script, and FT related-story / newsletter clutter extracts
// cleanly in full with preview === false.
const ftFullHTML = `<!doctype html><html lang="en-GB"><head><meta charset="utf-8">
<title>European bond yields climb after fiscal plan</title>
<meta property="og:site_name" content="Financial Times">
<meta name="ft:article-word-count" content="320">
<meta name="ft:article-author" content="Martin Arnold">
<script src="https://www.ft.com/cdn-cgi/challenge-platform/scripts/precursor/main.js?ray=def"></script>
</head><body>
<header><h1 class="o-topper__headline">European bond yields climb after fiscal plan</h1></header>
<div class="n-content-body">
  ${paragraphs('FT story', 8)}
  <aside class="n-content-related-box"><p>Recommended: Read our live markets blog every morning.</p></aside>
  <div data-component="newsletter-signup"><p>Sign up to First FT for daily briefings.</p></div>
  ${renumber(paragraphs('FT story', 4), 8)}
</div>
</body></html>`;
const ftFull = await extract(ftFullHTML, 'https://www.ft.com/content/11111111-2222-3333-4444-555555555555');
await check('Financial Times: a signed-in article extracts whole without related-box clutter', () => {
  assert.ok(ftFull, 'FT full article was not extracted');
  assert.equal(ftFull.preview, false);
  assert.ok(ftFull.words >= 250, `only ${ftFull.words} words`);
  assert.ok(!ftFull.texts.some(line => /First FT|live markets blog/i.test(line)), 'FT clutter leaked into body');
});

// Financial Times gift link: a signed-out visitor opening a friend's gift link
// sees the full article body plus gift/subscribe promo banners. Spine must
// extract the whole piece without marking it as a preview or barrier.
const ftGiftHTML = `<!doctype html><html lang="en-GB"><head><meta charset="utf-8">
<title>European bond yields climb after fiscal plan</title>
<meta property="og:site_name" content="Financial Times">
<meta name="ft:article-word-count" content="320">
<meta name="ft:article-author" content="Martin Arnold">
<script src="https://www.ft.com/cdn-cgi/challenge-platform/scripts/precursor/main.js?ray=ghi"></script>
</head><body>
<div data-component="gift-banner" class="o-banner"><p>A subscriber has gifted you this article. Subscribe to Financial Times for full access.</p></div>
<header><h1 class="o-topper__headline">European bond yields climb after fiscal plan</h1></header>
<div class="article__content">
  ${paragraphs('FT gift', 12)}
  <p>Subscribe to Financial Times for full access.</p>
</div>
</body></html>`;
const ftGift = await tab.evaluate(({ html, url }) => {
  const doc = new DOMParser().parseFromString(html, 'text/html');
  const found = window.spineExtract.extractArticle(doc, { url });
  return {
    barrier: window.spineExtract.inspectBarrier(doc, { url }),
    preview: found?.meta.preview ?? null,
    words: found?.words ?? 0,
    texts: found?.blocks.map(block => block.textContent.replace(/\s+/g, ' ').trim()).filter(Boolean) ?? [],
  };
}, { html: ftGiftHTML, url: 'https://www.ft.com/content/11111111-2222-3333-4444-555555555555?shareType=gift&accessToken=tok123' });
await check('Financial Times: a gift article extracts whole without signing in or flagging a preview', () => {
  assert.equal(ftGift.barrier, null);
  assert.equal(ftGift.preview, false);
  assert.ok(ftGift.words >= 280, `only ${ftGift.words} words`);
  assert.ok(!ftGift.texts.some(line => /gifted you this article|Subscribe to Financial Times/i.test(line)), 'gift banner leaked');
});

// Cloudflare active interstitial ("Just a moment...") is classified as a challenge.
const cfHTML = `<!doctype html><html><head><title>Just a moment...</title></head><body><div id="challenge-running"><p>Checking if the site connection is secure.</p></div></body></html>`;
const cfResult = await tab.evaluate(({ html, url }) => {
  const doc = new DOMParser().parseFromString(html, 'text/html');
  return {
    article: window.spineExtract.extractArticle(doc, { url }),
    barrier: window.spineExtract.inspectBarrier(doc, { url }),
  };
}, { html: cfHTML, url: 'https://www.ft.com/content/11111111-2222-3333-4444-555555555555' });
await check('Cloudflare interstitial is classified as a challenge barrier', () => {
  assert.equal(cfResult.article, null);
  assert.equal(cfResult.barrier?.kind, 'challenge');
});

await browser.close();
console.log(results.join('\n'));
if (results.some(line => line.startsWith('✗'))) process.exit(1);
