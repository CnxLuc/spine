// The browser and CLI must derive the same identity and chapter boundaries
// before assigning chapter IDs, even for a single-paragraph text export.
import { squash, wordCount } from './article-text.js';
import { cleanBlocks, escape } from './intake-blocks.js';
import { markdownBlocks } from './intake-markdown.js';

const limit = 6000;
function* paragraphs(blocks) {
  for (const html of blocks) {
    for (const block of cleanBlocks(html)) {
      const count = wordCount(block.text);
      if (count <= limit || !/^<p>[^<]*<\/p>$/.test(block.html)) {
        yield { html: block.html, count };
        continue;
      }
      // Only break inside a paragraph if it alone exceeds the limit.
      // Never cut through a link or emphasis.
      const words = squash(block.text).split(' ');
      for (let i = 0; i < words.length; i += limit) {
        const chunk = words.slice(i, i + limit).join(' ');
        yield { html: '<p>' + escape(chunk) + '</p>', count: wordCount(chunk) };
      }
    }
  }
}

export function textSections(text, fallback, override) {
  const blocks = markdownBlocks(text);
  const heading = block => squash(cleanBlocks(block)[0]?.text);
  const first = blocks[0]?.startsWith('<h1>') ? heading(blocks.shift()) : '';
  const title = squash(override) || first || squash(fallback) || 'Book';
  const level = blocks.some(block => block.startsWith('<h1>')) ? '<h1>' : '<h2>';
  const sections = [];
  let current = { title, blocks: [] };
  const headed = blocks.some(block => block.startsWith(level));
  if (headed) {
    for (const block of blocks) {
      if (block.startsWith(level)) {
        if (current.blocks.length) sections.push(current);
        current = { title: heading(block) || title, blocks: [] };
      } else current.blocks.push(block);
    }
  } else {
    let words = 0;
    for (const { html, count } of paragraphs(blocks)) {
      if (current.blocks.length && words + count > limit) {
        sections.push(current);
        current = { title: title + ' (' + (sections.length + 1) + ')', blocks: [] };
        words = 0;
      }
      current.blocks.push(html);
      words += count;
    }
  }
  if (current.blocks.length) sections.push(current);
  return { title, sections };
}
