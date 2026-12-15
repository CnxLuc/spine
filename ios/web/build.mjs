// Builds the reader the iPhone app shows in its web view, into ios/Spine/Web:
// the extension's reading engine with the phone's own reader around it, its
// styles, the Newsreader font, and prompts.json, the instructions and reply
// shapes the app sends to ChatGPT with each request.
//
//   node ios/web/build.mjs           build once, minified
//   node ios/web/build.mjs --dev     build once, readable
//
// Xcode runs this before each build of the app.
import * as esbuild from 'esbuild';
import { cp, mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { SCHEMAS, SYSTEMS } from '../../src/shared/prompts.js';

const here = dirname(fileURLToPath(import.meta.url));
const root = resolve(here, '../..');
const out = resolve(here, '../Spine/Web');
const dev = process.argv.includes('--dev');

await rm(out, { recursive: true, force: true });
await mkdir(join(out, 'fonts'), { recursive: true });

await esbuild.build({
  entryPoints: { reader: join(here, 'main.js'), sync: join(here, 'sync.js') },
  outdir: out,
  bundle: true,
  format: 'iife',
  target: 'safari18',
  minify: !dev,
  legalComments: 'none',
  logLevel: 'warning',
  define: { SPINE_TEST: 'false' },
});

const css = [
  await readFile(join(root, 'src/content/styles.css'), 'utf8'),
  await readFile(join(here, 'mobile.css'), 'utf8'),
].join('\n');
await writeFile(join(out, 'reader.css'), css);
await cp(join(here, 'sync.html'), join(out, 'sync.html'));
await cp(join(here, 'reader.html'), join(out, 'reader.html'));
for (const file of ['Newsreader.ttf', 'Newsreader-Italic.ttf', 'OFL.txt']) {
  await cp(join(root, 'static/fonts', file), join(out, 'fonts', file));
}
await writeFile(join(out, 'prompts.json'), JSON.stringify({ systems: SYSTEMS, schemas: SCHEMAS }, null, dev ? 2 : 0));
console.log(`Reader built into ${out}`);
