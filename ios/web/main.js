// The reader's entry in the app's web view. The app drives it through
// window.spine.command(name, args) and hears back through the bridge.
import { MobileReader, extract } from './reader.js';
import { demoHeight, demoLens, startDemo } from './demo.js';
import * as native from './native.js';

// The app learns about problems in the reader, so they show in its logs.
for (const level of ['warn', 'error']) {
  const original = console[level].bind(console);
  console[level] = (...args) => {
    original(...args);
    native.post('log', { level, message: args.map(arg => (arg instanceof Error ? `${arg.message}\n${arg.stack}` : String(arg))).join(' ') });
  };
}
window.addEventListener('error', event => native.post('log', { level: 'error', message: `${event.message} at ${event.filename}:${event.lineno}` }));
window.addEventListener('unhandledrejection', event => native.post('log', { level: 'error', message: `Unhandled: ${event.reason?.message ?? event.reason}` }));

// iOS only shows pressed states once a page listens for touches.
document.addEventListener('touchstart', () => {}, { passive: true });

const reader = new MobileReader();

const commands = {
  open: args => reader.open(args),
  close: () => reader.close(),
  synced: ({ articleID, highlights, position }) => {
    if (!reader.article || reader.articleID !== articleID) return;
    reader.highlighter.replace(highlights);
    if (!reader.moves && position) reader.restorePosition(position);
  },
  extract: args => extract(args),
  appearance: args => reader.setAppearance(args),
  ideas: args => reader.setIdeas(args),
  readingSpeed: args => reader.setReadingSpeed(args),
  // Whether the page is in front of her, with no sheet of the app's over it.
  active: ({ active }) => reader.setReadingActive(Boolean(active)),
  lens: ({ lens }) => reader.setLens(lens),
  xray: ({ on }) => reader.setXray(on),
  read: ({ force }) => reader.read(Boolean(force)),
  stop: () => reader.stop(),
  access: args => reader.setAccess(args),
  insets: args => {
    reader.setInsets(args);
    reader.outline?.place();
  },
  layout: args => reader.setLayout(args),
  turnPage: ({ delta }) => reader.turnPage(delta),
  contents: () => reader.contents(),
  jump: ({ index }) => reader.jump(index),
  top: () => reader.scrollToTop(),
  anchor: ({ anchor, number }) => reader.showAnchor(anchor, number),
  toggleAll: () => reader.toggleAll(),
  export: ({ kind }) => reader.exportText(kind),
  capabilities: () => reader.capabilities(),
  save: () => reader.savePositionNow(),
  visiblePage: () => reader.visiblePage(),
  screenContext: () => reader.screenContext(),
  regroupPick: ({ list, index }) => reader.pickGrouping(list, index),
  upNext: next => reader.setUpNext(next),
  // For screenshots: somewhere down the page, as a share of its height.
  scrollRatio: ({ ratio }) => reader.scrollToRatio(ratio),
  demo: args => startDemo(reader, args),
  demoHeight: args => demoHeight(reader, args),
  demoLens: ({ lens }) => demoLens(reader, lens),
};

window.spine = {
  command(name, args = {}) {
    const run = commands[name];
    if (!run) throw new Error(`Spine has no command called ${name}`);
    return run(args ?? {}) ?? null;
  },
  reader,
};

// Ready once the type is in, so the first article never flashes another font.
Promise.all(
  ['400 20px "Spine Newsreader"', '600 20px "Spine Newsreader"', 'italic 400 20px "Spine Newsreader"'].map(font =>
    document.fonts.load(font).catch(() => null),
  ),
).finally(() => native.post('ready'));
