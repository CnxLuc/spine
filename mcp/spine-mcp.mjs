#!/usr/bin/env node
import { createInterface } from 'node:readline';
import { localLibrary } from '../tools/spine-config.mjs';
import { failure, rpc, serialize } from '../share/lib/mcp.js';

import { callTool, pageTools, tools } from '../share/lib/intake.js';
import { convertImport, importCall } from '../share/lib/book-convert.js';
import { IntakeError } from '../share/lib/intake-blocks.js';

const string = { type: 'string' };
const as = { type: 'string', enum: ['auto', 'article', 'book'], default: 'auto' };
tools.push({
  name: 'spine_import_url',
  description: 'Download a public PDF link and sync it as an article, or as a book if it has at least 50 pages or 15,000 words. Set as to "article" or "book" to choose. Keeps the link as its URL. Verify an article with spine_get and a book with spine_get_book. For web articles use spine_add.',
  inputSchema: { type: 'object', additionalProperties: false, required: ['url'],
    properties: { url: string, title: string, byline: string, as, overwrite: { type: 'boolean' } } },
}, {
  name: 'spine_import_file',
  description: 'Convert and sync a local file. A PDF becomes an article, or a book if it has at least 50 pages or 15,000 words. Set as to "article" or "book" to choose. A DRM-free EPUB, Markdown file or directory, or text file always becomes a book.',
  inputSchema: { type: 'object', additionalProperties: false, required: ['path'],
    properties: { path: string, title: string, byline: string, as, overwrite: { type: 'boolean' } } },
});

async function connect() {
  const remote = await localLibrary();
  async function save(source, overwrite, options) {
    const [tool, input] = importCall(await convertImport(source, options));
    return callTool(remote, tool, { ...input, overwrite });
  }
  return { ...remote, async importURL({ url, overwrite = false, ...meta }) {
    return save(url, overwrite, { ...meta, pdfOnly: true });
  }, async importFile({ path, overwrite = false, ...meta }) {
    if (!path.trim() || /^\w+:/.test(path)) throw new IntakeError('Supply a local file path. Use spine_import_url for a PDF link.');
    return save(path, overwrite, meta);
  } };
}

for await (const line of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
  if (!line.trim()) continue;
  try {
    const result = pageTools(await rpc(line, connect), line);
    if (result) process.stdout.write(serialize(result) + '\n');
  } catch {
    process.stdout.write(serialize(failure(null, -32603, 'Request failed.')) + '\n');
  }
}
