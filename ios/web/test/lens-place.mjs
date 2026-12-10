// Checks that changing lens keeps the reader's place: the very words at the
// top of the screen stay there, within 8 points, in every direction between
// Read, Skim, Supercut and Outline. When the new lens hides those words, as
// Supercut folds some into a pill and Outline folds a section under its note,
// what stands for them comes to the top instead: the pill, with its words
// where theirs were, the words before them, or the section's heading and note,
// never a later passage or another chapter. A pill opening into its words puts
// them where its own were. Where the page can't scroll far enough, near the
// end of a short lens, the words stay on the screen.
//
// From inside each chapter, and from the notes at the end, of the sample
// essay and of Dario Amodei's “Machines of Loving Grace” (dario.mjs), a long
// piece with bulleted chapters and footnotes, at reading sizes from the
// default, 19, to the largest, 59. In WebKit at iPhone size, measured once the
// page has settled after the change (top.mjs).
//
//   node ios/web/build.mjs --dev && node ios/web/test/lens-place.mjs
//   SIZES=19,59 PIECES=dario node ios/web/test/lens-place.mjs    part of it
import { webkit } from 'playwright';
import { readFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { dario } from './dario.mjs';
import { changeLens, insets, readerPage } from './top.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const sample = resolve(here, '../../Spine/Sample');
// The default reading size, and the sizes up to iOS's largest, where a list's
// indent and the closing lines grow past what a phone shows at once.
const SIZES = (process.env.SIZES ?? '19,30,45,49,53,59').split(',').map(Number);
const PIECES = (process.env.PIECES ?? 'sample,dario').split(',');
// How far into each chapter the reader is, as a share of its height.
const DEPTHS = [0.2, 0.5, 0.8, 0.35, 0.65, 0.1, 0.45, 0.9];
// All twelve changes, each from the lens the one before changed to.
const CHANGES = [
  ['read', 'skim'], ['skim', 'read'], ['read', 'supercut'], ['supercut', 'read'], ['read', 'outline'], ['outline', 'skim'],
  ['skim', 'supercut'], ['supercut', 'skim'], ['skim', 'outline'], ['outline', 'supercut'], ['supercut', 'outline'], ['outline', 'read'],
];
const JOBS = Number(process.env.JOBS ?? 4);

const browser = await webkit.launch();

// The person scrolls somewhere inside a section, and rests, in the lens the
// change starts from. Then the change, and whether the section's still on
// the screen, for a page that ends before it can put the words back.
async function change(page, { to, sec, depth }) {
  await page.evaluate(
    async ({ sec, depth, insets }) => {
      const section = window.spine.reader.article.sections.find(s => s.index === sec);
      const box = section.el.getBoundingClientRect();
      window.scrollTo(0, Math.max(0, box.top + scrollY + box.height * depth - insets.top - 24));
      await new Promise(done => setTimeout(done, 300));
    },
    { sec, depth, insets },
  );
  const result = await changeLens(page, to);
  result.onScreen = await page.evaluate(
    ({ sec, insets }) => {
      const edges = window.spine.reader.article.sections.find(s => s.index === sec).el.getBoundingClientRect();
      return edges.top < innerHeight - insets.bottom && edges.bottom > insets.top;
    },
    { sec, insets },
  );
  return result;
}

// What a change did wrong, if anything.
function judge(from, to, { before, after, same, clamped, onScreen, bottomLine }) {
  if (!before) return ['nothing to read at the top before the change'];
  if (!after) return ['nothing to read at the top after the change'];
  const problems = [];
  if (same !== null) {
    // The same words, at the same height, or lower when the page ends first.
    if (!clamped && Math.abs(same - before.y) > 8) problems.push(`the words at the top moved from y ${before.y} to ${same}`);
    if (clamped && (same < before.y - 8 || same > bottomLine)) problems.push(`the words at the top moved from y ${before.y} to ${same}, off the screen`);
  } else {
    // Hidden by the new lens: what stands for them, from the same section.
    if (after.sec !== before.sec && !(clamped && onScreen)) problems.push(`the top is now in section ${after.sec}, not ${before.sec}`);
    // Words folded into a pill: the pill's words where theirs were.
    if (from !== 'outline' && before.kind === 'sentence' && after.kind === 'pill' && !clamped && Math.abs(after.y - before.y) > 8) {
      problems.push(`the pill at the top is at y ${after.y}, not ${before.y}`);
    }
    if (from !== 'outline' && to !== 'outline' && after.n !== null && before.n !== null) {
      if (after.n - before.n > 3) problems.push(`the top is now ${after.n - before.n} sentences ahead`);
      if (before.n - after.n > 25) problems.push(`the top is now ${before.n - after.n} sentences back`);
    }
  }
  return problems;
}

const pieces = {};
const failures = [];
let count = 0;
const started = Date.now();

const open = (page, piece, size) =>
  page.evaluate(
    async ({ content, notes, insets, size }) => {
      window.spine.command('open', { content, notes, settings: { lens: 'read', size, autoRead: false }, access: {}, insets });
      await new Promise(done => setTimeout(done, 400));
    },
    { ...pieces[piece], insets, size },
  );

async function run(page, piece, size) {
  await open(page, piece, size);
  const places = await page.evaluate(() =>
    window.spine.reader.article.sections
      .filter((section, index, all) => !section.back || section === all.find(s => s.back))
      .map(section => ({ sec: section.index, heading: section.heading, back: Boolean(section.back) })),
  );
  const lines = [];
  for (const [index, place] of places.entries()) {
    const depth = place.back ? 0.3 : DEPTHS[index % DEPTHS.length];
    // Afresh from each place: the first time a piece shows its outline, the
    // notes find their places a frame after the change.
    await open(page, piece, size);
    for (const [from, to] of CHANGES) {
      const result = await change(page, { to, sec: place.sec, depth });
      const { before, after, same } = result;
      const problems = judge(from, to, result);
      count++;
      const text = `${piece} ${size}px ${from} → ${to} in “${place.heading}” at ${Math.round(depth * 100)}%: ${before?.kind ?? '-'} ${before?.n ?? ''} at y ${before?.y} “${before?.text ?? ''}” → ${after?.kind ?? '-'} ${after?.n ?? ''} at y ${after?.y}${same !== null ? `, the same words at y ${same}` : ''}${result.clamped ? ' (the page ends)' : ''}`;
      if (problems.length) {
        failures.push(`${text}: ${problems.join('; ')}`);
        lines.push(`✗ ${text}: ${problems.join('; ')}`);
      } else lines.push(`✓ ${text}`);
    }
  }
  console.log(lines.join('\n'));
}

const first = await readerPage(browser);
for (const piece of PIECES) {
  if (piece === 'sample') {
    pieces.sample = {
      content: JSON.parse(await readFile(join(sample, 'self-reliance-article.json'), 'utf8')),
      notes: JSON.parse(await readFile(join(sample, 'self-reliance-notes.json'), 'utf8')),
    };
  } else if (piece === 'dario') pieces.dario = await dario(first);
}
const jobs = PIECES.flatMap(piece => SIZES.map(size => [piece, size]));
const workers = [first, ...(await Promise.all(Array.from({ length: Math.min(JOBS, jobs.length) - 1 }, () => readerPage(browser))))];
await Promise.all(
  workers.map(async page => {
    for (let job = jobs.shift(); job; job = jobs.shift()) await run(page, ...job);
  }),
);
await browser.close();
console.log(`\n${count - failures.length} of ${count} changes of lens kept the reader's place (${Math.round((Date.now() - started) / 1000)} s)`);
if (failures.length) process.exit(1);
