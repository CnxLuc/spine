#!/usr/bin/env node
import { createInterface } from 'node:readline';
import { localLibrary } from '../tools/spine-config.mjs';
import { failure, rpc, serialize } from '../share/lib/mcp.js';

import { callTool, pageTools, tools } from '../share/lib/intake.js';
import { bookArguments, convertToBook } from '../share/lib/book-convert.js';
import { IntakeError } from '../share/lib/intake-blocks.js';

const string = { type: 'string' };
tools.push({
  name: 'spine_import_url',
  description: 'Download a public PDF link, convert it to a book and sync it. Keeps the link as the book’s URL. For web articles use spine_add.',
  inputSchema: { type: 'object', additionalProperties: false, required: ['url'],
    properties: { url: string, title: string, byline: string, overwrite: { type: 'boolean' } } },
}, {
  name: 'spine_import_file',
  description: 'Convert and sync a local DRM-free EPUB, PDF, Markdown file or directory, or text file.',
  inputSchema: { type: 'object', additionalProperties: false, required: ['path'],
    properties: { path: string, title: string, byline: string, overwrite: { type: 'boolean' } } },
});

async function connect() {
  const remote = await localLibrary();
  return { ...remote, async importURL({ url, overwrite = false, ...meta }) {
    const book = await convertToBook(url, { ...meta, pdfOnly: true });
    return callTool(remote, 'spine_add_book', { ...bookArguments(book), overwrite });
  }, async importFile({ path, overwrite = false, ...meta }) {
    if (!path.trim() || /^\w+:/.test(path)) throw new IntakeError('Supply a local file path. Use spine_import_url for a PDF link.');
    const book = await convertToBook(path, meta);
    return callTool(remote, 'spine_add_book', { ...bookArguments(book), overwrite });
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
