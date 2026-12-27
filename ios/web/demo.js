// A short essay excerpt that shows what Spine does on the first welcome screen:
// the real reader, with notes written for it, stepping through all four lenses.
// Every lens fits in the card height so switching is immediate and smooth.

// Read on their own, the three key sentences still carry the full argument.
// Each supporting stretch between them has at least 10 words, so Supercut
// folds both into short one-line pills.
const PARAGRAPHS = [
  'Long essays often hide three ideas in endless wind-up. Writers add background, quote old studies, and circle the point twice first. You want the argument first, then the detail.',
  'Normal apps give you one choice: read everything now, or quit. Spine surfaces key sentences at your own depth.',
];

const KEYS = ['s1', 's3', 's5'];
// Short enough that each pill keeps to one line on every phone.
const BRIDGES = ['Extra context.', 'All or nothing.'];
// Short enough that Outline stays well within Read's height.
const NOTE = 'Long essays hide a few ideas. Pick how deep you want to go.';

export function startDemo(reader, { settings = {}, width } = {}) {
  reader.root.classList.add('demo');
  const html = PARAGRAPHS.map(text => `<p>${text}</p>`).join('');
  reader.open({
    content: {
      meta: { title: 'Why tabs pile up', siteName: 'Spine', host: 'spine', url: 'https://cnxluc.github.io/spine/', lang: 'en', favicon: '' },
      html,
      words: PARAGRAPHS.join(' ').split(' ').length,
    },
    // The accent colour is half of what Skim shows, whatever the reader chose.
    settings: { ...settings, lens: 'read', autoRead: false, bridges: true, emphasis: true },
    access: { ready: false, consent: false },
    insets: { top: 0, bottom: 0 },
  });
  reader.applyNotes({ keySentences: KEYS, collapseFolds: [], sections: { 0: NOTE }, chapters: [] }, { settled: true });
  const bridges = {};
  reader.runs.forEach((run, index) => {
    if (BRIDGES[index]) bridges[run.key] = BRIDGES[index];
  });
  reader.applyBridges(bridges);
  return demoHeight(reader, { width });
}

// How tall the page is at a width, for the app to give it just that much room.
// The app sets the width as it asks, so wait for the page to have it. Read is
// the tallest lens, which ios/web/test/demo.mjs checks.
export async function demoHeight(reader, { width } = {}) {
  for (let frame = 0; width && Math.abs(innerWidth - width) > 1 && frame < 30; frame += 1) {
    await new Promise(resolve => setTimeout(resolve, 16));
  }
  const lens = reader.lens;
  if (lens !== 'read') reader.setLens('read', { anchor: false, remember: false });
  const height = Math.ceil(reader.article.root.offsetHeight);
  if (lens !== 'read') demoLens(reader, lens);
  return height;
}

export function demoLens(reader, lens) {
  reader.setLens(lens, { anchor: false, remember: false });
  if (lens === 'outline') reader.outline.place();
  window.scrollTo(0, 0);
}
