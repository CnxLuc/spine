// A short page that shows what Spine does, for the first screen of the app:
// the real reader, with notes written for it, stepping through the lenses.
// It's short enough to see whole, so in Skim its spine stands out at a glance.

// Read on their own, the key sentences still tell the story. Each stretch
// between them has at least 10 words, the fewest that Supercut folds.
const PARAGRAPHS = [
  'At dusk the keeper climbed. Salt had eaten the rail, and a gale came in cold off the water. One small flame held back the whole dark sea.',
  'Ships slid past, too far out to wave, and never learned her name. She lit it anyway.',
];

const KEYS = ['s1', 's3', 's5'];
// Short enough that each pill keeps to one line on every phone.
const BRIDGES = ['A gale.', 'No ship knew her.'];
// One line on most phones: a longer one makes Outline taller than Read.
const NOTE = 'She lights a lamp for strangers.';

export function startDemo(reader, { settings = {}, width } = {}) {
  reader.root.classList.add('demo');
  const html = PARAGRAPHS.map(text => `<p>${text}</p>`).join('');
  reader.open({
    content: {
      meta: { title: 'The keeper’s light', siteName: 'Spine', host: 'spine', url: 'https://cnxluc.github.io/spine/', lang: 'en', favicon: '' },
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
