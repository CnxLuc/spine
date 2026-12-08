// Dario Amodei's essay “Machines of Loving Grace”, for the checks that need a
// long piece: 13,335 words in eight sections, with bulleted chapters and a
// long list of footnotes at the end. It is fetched from his site the first
// time and kept in test/out/ios, so later runs read it offline. Its notes are
// made up the way ChatGPT shapes them: about a third of the sentences key, a
// few of those folded anyway, and a note for every section.
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
export const DARIO = 'https://darioamodei.com/essay/machines-of-loving-grace';
const kept = resolve(here, '../../../test/out/ios/machines-of-loving-grace.html');

// The page's HTML, from test/out/ios or from the site.
async function html() {
  const saved = await readFile(kept, 'utf8').catch(() => null);
  if (saved) return saved;
  const response = await fetch(DARIO, {
    headers: { 'user-agent': 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1' },
  });
  if (!response.ok) throw new Error(`Couldn’t fetch Dario Amodei’s essay from ${DARIO}: HTTP ${response.status}`);
  const text = await response.text();
  await mkdir(dirname(kept), { recursive: true });
  await writeFile(kept, text);
  return text;
}

// The piece as the app saves it, and its notes, found with the reader in a
// page that has loaded reader.html.
export async function dario(page) {
  const content = await page.evaluate(({ html, url }) => window.spine.command('extract', { html, url }), { html: await html(), url: DARIO });
  if (!content) throw new Error('The reader found no article in Dario Amodei’s essay');
  const info = await page.evaluate(content => {
    window.spine.command('open', { content, settings: { lens: 'read', autoRead: false }, access: {} });
    const article = window.spine.reader.article;
    const found = {
      fingerprint: article.fingerprint,
      sentences: article.sentences.map(sentence => ({ id: sentence.id, lead: Boolean(sentence.lead) })),
      sections: article.sections.map(section => ({ index: section.index, heading: section.heading, back: Boolean(section.back) })),
    };
    window.spine.command('close');
    return found;
  }, content);
  const keys = info.sentences.filter((sentence, index) => index % 3 === 0 || sentence.lead).map(sentence => sentence.id);
  const sections = {};
  for (const section of info.sections) {
    if (!section.back) sections[section.index] = `In this part, the author sets out what “${section.heading || 'the opening'}” means for the argument, and why it matters to the reader.`;
  }
  const notes = {
    v: 1,
    fingerprint: info.fingerprint,
    model: 'gpt-5',
    createdAt: Date.UTC(2026, 11, 1),
    notes: { keySentences: keys, collapseFolds: keys.filter((_, index) => index % 17 === 5), sections, chapters: [] },
    asked: [],
    bridges: {},
  };
  return { content, notes };
}
