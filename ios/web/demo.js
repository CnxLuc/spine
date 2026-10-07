// A short page that shows what Spine does, for the first screen of the app:
// the real reader, with notes written for it, stepping through the lenses.

const PARAGRAPHS = [
  'A long essay asks for an evening. Most of us give it a few minutes, then drift. The trouble is rarely the ideas; it is finding them. Every piece has a spine, a handful of sentences that carry the argument. Everything else supports them: examples, asides, the scaffolding of a careful mind.',
  'Spine finds those sentences and lets you choose how much to see. You can read everything, as written. You can skim, and watch the spine stay while the rest fades. You can read only the spine, with the rest folded into small pills you open when you want them. Or you can see the whole piece at a glance, one short note for each section.',
];

const KEYS = ['s1', 's4', 's6', 's10'];
const BRIDGES = ['Most of us drift, and the ideas get lost.', 'Read every word, skim it, or keep only the spine.'];
const NOTE =
  'Every essay has a spine of key sentences. Spine finds them, so you can read all of it, skim it, keep only the spine, or see the piece as one short note.';

export function startDemo(reader, settings = {}) {
  reader.root.classList.add('demo');
  const html = PARAGRAPHS.map(text => `<p>${text}</p>`).join('');
  reader.open({
    content: {
      meta: { title: 'On reading long things', siteName: 'Spine', host: 'spine', url: 'https://cnxluc.github.io/spine/', lang: 'en', favicon: '' },
      html,
      words: 115,
    },
    settings: { ...settings, lens: 'read', autoRead: false, bridges: true },
    access: { ready: false, consent: false },
    insets: { top: 0, bottom: 0 },
  });
  reader.applyNotes({ keySentences: KEYS, collapseFolds: [], sections: { 0: NOTE }, chapters: [] }, { settled: true });
  const bridges = {};
  reader.runs.forEach((run, index) => {
    if (BRIDGES[index]) bridges[run.key] = BRIDGES[index];
  });
  reader.applyBridges(bridges);
  return { runs: reader.runs.length, keys: reader.keys.size };
}

export function demoLens(reader, lens) {
  reader.setLens(lens, { anchor: false, remember: false });
  // Skim shows as it does mid-scroll: the spine stays, the rest fades.
  reader.scrolling = lens === 'skim';
  reader.updateSkim();
  if (lens === 'outline') reader.outline.place();
  window.scrollTo(0, 0);
}
