#!/usr/bin/env node
import { parseArgs } from 'node:util';
import { readFile } from 'node:fs/promises';
import { text } from 'node:stream/consumers';
import { localLibrary, setup } from './spine-config.mjs';
import { callTool } from '../share/lib/intake.js';
import { IntakeError } from '../share/lib/intake-blocks.js';
import { message, redact, serialize } from '../share/lib/mcp.js';

const usage = `spine-intake setup --from-aside | --code-stdin
spine-intake import PATH|URL... [--title TITLE] [--byline NAME] [--url URL] [--published DATE] [--site SITE] [--article | --book] [--map] [--engine ENGINE] [--overwrite] [--dry-run]
spine-intake add --title TITLE [--url URL] [--byline NAME] [--site SITE] [--published DATE] [--favicon URL] [--file PATH] [--overwrite] [--reset-reading-state]
spine-intake list [--limit N] [--query TEXT] [--json]
spine-intake get URL [--max-chars N] [--offset N]
spine-intake remove URL
A PDF imports as an article, or as a book from 50 pages or 15,000 words. --article or --book settles it.`;
const string = { type: 'string' }, flag = { type: 'boolean' };
const commands = {
  setup: { 'from-aside': flag, 'code-stdin': flag },
  add: { title: string, url: string, byline: string, site: string, published: string, favicon: string, file: string,
    overwrite: flag, 'reset-reading-state': flag },
  list: { limit: string, query: string, json: flag },
  get: { 'max-chars': string, offset: string },
  remove: {},
};

async function main([command, ...args]) {
  if (!command || command === '--help') return usage;
  if (command === 'import') {
    const { bookCommand } = await import('./spine-book.mjs');
    return bookCommand([command, ...args], { as: 'auto' });
  }
  let parsed;
  try {
    if (!Object.hasOwn(commands, command)) throw new Error();
    parsed = parseArgs({ args, options: commands[command], allowPositionals: true });
    if (parsed.positionals.length !== (['get', 'remove'].includes(command) ? 1 : 0)) throw new Error();
  } catch { throw new IntakeError(usage); }
  const { values, positionals } = parsed;
  if (command === 'setup') {
    if (!!values['from-aside'] === !!values['code-stdin']) throw new IntakeError(usage);
    if (values['code-stdin'] && process.stdin.isTTY) throw new IntakeError('Pipe the pairing code from a private source.');
    await setup(values['code-stdin'] ? await text(process.stdin) : undefined);
    return 'Saved private sync configuration. Use list to verify.';
  }
  const input = {};
  if (positionals.length) input.url = positionals[0];
  const names = { 'max-chars': 'max_chars', 'reset-reading-state': 'resetReadingState', site: 'siteName' };
  for (const [key, value] of Object.entries(values)) {
    if (key === 'json') input.format = 'json';
    else if (key !== 'file') input[names[key] || key] = ['max-chars', 'offset', 'limit'].includes(key) ? Number(value) : value;
  }
  if (command === 'add') {
    if (!input.title) throw new IntakeError(usage);
    input.markdown = values.file && values.file !== '-' ? await readFile(values.file, 'utf8') : await text(process.stdin);
  }
  return callTool(await localLibrary(), 'spine_' + command, input);
}

try {
  const data = await main(process.argv.slice(2));
  console.log(typeof data === 'string' ? redact(data) : serialize(data));
} catch (error) {
  console.error(message(error));
  process.exitCode = 1;
}
