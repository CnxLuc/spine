// Looks at the phone's reader in WebKit, at iPhone size, without the app: it
// fetches a page, finds the article as the app would, opens it with saved
// notes if there are any, and takes screenshots of each lens. The app's bridge
// is a stand-in that records what the reader posts.
//
//   node ios/web/test/look.mjs <url> [name] [--notes=file.json] [--dark] [--lens=supercut] [--scroll=0.2]
//
// Build the reader first: node ios/web/build.mjs --dev
import { webkit } from 'playwright';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const web = resolve(here, '../../Spine/Web');
const out = resolve(here, '../../../test/out/ios');
await mkdir(out, { recursive: true });

const args = process.argv.slice(2);
const url = args.find(arg => /^https?:/.test(arg));
const name = args.find(arg => !arg.startsWith('-') && arg !== url) ?? 'look';
const flag = (key, fallback) => args.find(arg => arg.startsWith(`--${key}=`))?.split('=')[1] ?? fallback;
const dark = args.includes('--dark');
const IPHONE = 'Mozilla/5.0 (iPhone; CPU iPhone OS 26_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.5 Mobile/15E148 Safari/604.1';

const html = await (await fetch(url, { headers: { 'User-Agent': IPHONE, Accept: 'text/html' } })).text();
const notesFile = flag('notes', null);
const saved = notesFile ? JSON.parse(await readFile(notesFile, 'utf8')) : null;

const browser = await webkit.launch();
const context = await browser.newContext({
  viewport: { width: 402, height: 874 },
  deviceScaleFactor: 3,
  isMobile: true,
  hasTouch: true,
  colorScheme: dark ? 'dark' : 'light',
});
await context.addInitScript(() => {
  window.__posts = [];
  window.webkit = {
    messageHandlers: {
      spine: {
        postMessage(message) {
          window.__posts.push(message);
          // Bridges and lists come back empty; notes come from the saved file.
          if (message.type === 'ask') {
            const reply = message.kind === 'bridges' ? { bridges: [] } : message.kind === 'lists' ? { groupings: [], carousels: [] } : null;
            setTimeout(() => {
              if (reply) window.spineNative.deliver(message.id, { type: 'done', text: JSON.stringify(reply), model: 'test' });
              else window.spineNative.deliver(message.id, { type: 'error', code: 'test', message: 'No stand-in notes for this request.' });
            }, 50);
          }
        },
      },
      spineReply: { postMessage: async () => null },
    },
  };
});
const page = await context.newPage();
const errors = [];
page.on('console', message => {
  if (['error', 'warning'].includes(message.type())) errors.push(`${message.type()}: ${message.text()}`);
});
page.on('pageerror', error => errors.push(`pageerror: ${error.message}`));
await page.goto(pathToFileURL(join(web, 'reader.html')).href);
await page.waitForFunction(() => window.__posts.some(post => post.type === 'ready'), null, { timeout: 10000 });

const started = Date.now();
const content = await page.evaluate(({ html, url }) => window.spine.command('extract', { html, url }), { html, url });
console.log('extracted in', Date.now() - started, 'ms:', content ? `${content.words} words, “${content.meta.title}”` : 'no article');
if (!content) {
  await browser.close();
  process.exit(1);
}
await writeFile(join(out, `${name}-content.json`), JSON.stringify(content));

const lens = flag('lens', 'skim');
const opened = await page.evaluate(
  ({ content, saved, dark, lens }) =>
    window.spine.command('open', {
      content,
      notes: saved,
      settings: { theme: dark ? 'dusk' : 'paper', lens },
      access: { ready: true, consent: true },
      insets: { top: 108, bottom: 104 },
    }),
  { content, saved, dark, lens },
);
console.log('opened', opened);
await page.waitForTimeout(900);
const fingerprint = await page.evaluate(() => window.spine.reader.article.fingerprint);
console.log('fingerprint', fingerprint, saved ? `saved ${saved.fingerprint}` : '');
await page.screenshot({ path: join(out, `${name}-top.png`) });

const scroll = Number(flag('scroll', 0));
for (const view of ['read', 'skim', 'supercut', 'outline']) {
  await page.evaluate(view => window.spine.command('lens', { lens: view }), view);
  await page.evaluate(ratio => window.scrollTo(0, (document.scrollingElement.scrollHeight - innerHeight) * ratio), scroll || 0.12);
  await page.waitForTimeout(view === 'skim' ? 100 : 400);
  await page.screenshot({ path: join(out, `${name}-${view}.png`) });
}
const posts = await page.evaluate(() => window.__posts.map(post => post.type));
const counts = posts.reduce((all, type) => ({ ...all, [type]: (all[type] ?? 0) + 1 }), {});
console.log('posts', JSON.stringify(counts));
const last = await page.evaluate(() => {
  const lenses = window.__posts.filter(post => post.type === 'lenses').at(-1);
  const ai = window.__posts.filter(post => post.type === 'ai').at(-1);
  return { lenses, ai };
});
console.log(JSON.stringify(last));
if (errors.length) console.log(errors.join('\n'));
await browser.close();
