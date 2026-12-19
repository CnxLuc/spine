export function sampleMap(createdAt, thesis = 'Version ' + createdAt) {
  return {
    v: 1, createdAt, model: 'model',
    synthesis: {
      bookMode: 'nonfiction', thesis, arc: 'Two journeys.',
      readingPaths: {
        fastPath: { minutes: 3, note: 'Start here.', chapters: ['ch-001'] },
        deepPath: { minutes: 10, note: 'Read both chapters.' },
      },
      coreConcepts: [{ name: 'Light', summary: 'A signal.', chapters: ['ch-001'] }],
      tensionsAndLimits: ['Fog obscures the signal.'],
      parts: [{ title: 'Opening', summary: 'The first crossing.', chapters: ['ch-001'] }],
    },
    chapters: { 'ch-001': {
      chapterId: 'ch-001', summary: 'An opening', role: 'framework', recommendedLens: 'read',
      recommendedWhy: 'Sets up the journey.', keyClaims: ['Light carries information.'],
      keyTerms: [{ term: 'Lamp', definition: 'A portable light.' }], callbacks: [],
    } },
  };
}
