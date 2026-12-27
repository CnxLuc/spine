#!/usr/bin/env node
import { spawn } from 'node:child_process';
import { realpathSync } from 'node:fs';
import { mkdir, writeFile } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { gzipSync } from 'node:zlib';
import { localLibrary } from './spine-config.mjs';
import { articleArguments, chapterBody, convertImport, importCall } from '../share/lib/book-convert.js';
import { callTool, refreshBookMap, snapshotOf } from '../share/lib/intake.js';
import { IntakeError, readableText } from '../share/lib/intake-blocks.js';
import { message, serialize } from '../share/lib/mcp.js';
import { claudeReading, codexReading, runRequest } from '../src/local.js';

const usage = `spine-book inspect PATH|URL...
spine-book convert PATH|URL... --out DIR
spine-book import PATH|URL... [--title TITLE] [--byline NAME] [--url URL] [--published DATE] [--site SITE] [--article | --book] [--overwrite] [--dry-run] [--map] [--engine ENGINE]
spine-book list [--limit N] [--query TEXT]
spine-book get URL [--chapter ID] [--include-map] [--offset N] [--max-chars N]
spine-book map URL [--engine claude-code|codex|chatgpt|api]
Mapping sends text to the chosen AI provider. Default engine is codex. API uses OPENAI_API_KEY, chatgpt uses SPINE_CHATGPT_TOKEN.`;

export function inspectBook({ manifest: { meta }, chapters, pageCount }) {
  const sizes = chapters.map(c => JSON.stringify(chapterBody(c)));
  return {
    kind: 'book', ...(pageCount && { pageCount }),
    title: meta.title, byline: meta.byline, siteName: meta.siteName, url: meta.url, format: meta.sourceFormat, bookMode: meta.bookMode,
    ...(meta.subtitle && { subtitle: meta.subtitle }), ...(meta.published && { published: meta.published }),
    chapters: chapters.length, chapterTitles: chapters.map(c => c.title), words: meta.words, parts: new Set(chapters.map(c => c.part).filter(Boolean)).size,
    footnotes: chapters.reduce((n, c) => n + Object.keys(c.footnotes).length, 0),
    noteChapters: chapters.filter(c => /^(?:footnote|endnote)[ _-]*\d+$/i.test(c.title)).length,
    images: chapters.reduce((n, c) => n + (c.blocks.join('').match(/<img\b/g)?.length || 0), 0),
    coverBytes: meta.cover?.length ?? 0,
    largestChapterBytes: Math.max(...sizes.map(s => Buffer.byteLength(s))),
    largestGzipBytes: Math.max(...sizes.map(s => gzipSync(s).length)),
  };
}

// With the address a file without one will be saved at.
export function inspectArticle(article) {
  const { title, byline, siteName, published, blocks, words, pageCount } = article;
  const { url } = snapshotOf(articleArguments(article)).meta;
  return { kind: 'article', pageCount, title, byline, siteName, published, url, format: 'pdf', words,
    sections: blocks.filter(b => b.startsWith('<h2>')).map(b => readableText([b])) };
}

// Reuse Spine's tool-free local connector and its structured response decoders.
async function localAsk(request) {
  const host = fileURLToPath(new URL('../native/spine-host.sh', import.meta.url));
  const child = spawn('/bin/bash', [host], { stdio: ['pipe', 'pipe', 'ignore'], timeout: 900000 });
  const frame = Buffer.from(JSON.stringify(runRequest(request)));
  const size = Buffer.alloc(4);
  size.writeUInt32LE(frame.length);
  const decode = request.engine === 'codex' ? codexReading() : claudeReading();
  const closed = new Promise((resolve, reject) => {
    child.once('error', reject);
    child.once('close', resolve);
  });
  child.stdin.on('error', () => {});
  child.stdin.write(Buffer.concat([size, frame]));
  let buffer = Buffer.alloc(0);
  try {
    for await (const part of child.stdout) {
      buffer = Buffer.concat([buffer, part]);
      while (buffer.length >= 4 && buffer.length >= 4 + buffer.readUInt32LE(0)) {
        const end = buffer.readUInt32LE(0) + 4;
        const event = JSON.parse(buffer.toString('utf8', 4, end));
        buffer = buffer.subarray(end);
        for (const result of decode(event)) {
          if (result.type === 'done') return { json: JSON.parse(result.text), model: request.engine };
          if (result.type === 'error') throw new IntakeError('The local AI engine failed. Check installation, sign-in and quota.');
        }
      }
    }
    throw new IntakeError('The local AI connector closed before returning a map.');
  } finally {
    child.stdin.end();
    await closed;
  }
}

async function apiAsk({ engine, system, user, schema, effort, maxTokens }) {
  const token = engine === 'chatgpt' ? process.env.SPINE_CHATGPT_TOKEN : process.env.OPENAI_API_KEY;
  if (!token) throw new IntakeError(engine === 'chatgpt' ? 'Set SPINE_CHATGPT_TOKEN or use --engine codex.' : 'Set OPENAI_API_KEY.');
  const response = await fetch('https://api.openai.com/v1/responses', {
    method: 'POST', redirect: 'error', signal: AbortSignal.timeout(900000),
    headers: { authorization: 'Bearer ' + token, 'content-type': 'application/json' },
    body: JSON.stringify({ model: process.env.SPINE_BOOK_MODEL || 'gpt-5', store: false, instructions: system,
      input: user, reasoning: { effort }, max_output_tokens: maxTokens,
      text: { format: { type: 'json_schema', name: 'spine_book', strict: true, schema } } }),
  });
  if (!response.ok) throw new IntakeError('The AI provider returned HTTP ' + response.status + '. Check access and model.');
  const data = await response.json();
  const text = data.output.flatMap(o => o.content ?? []).find(c => c.type === 'output_text')?.text;
  return { json: JSON.parse(text), model: data.model };
}

export async function analyzeBook(book, engine = 'codex') {
  if (!['codex', 'claude-code', 'chatgpt', 'api'].includes(engine)) throw new IntakeError(usage);
  const { runBookMap } = await import('../src/shared/book-analysis.js').catch(() => {
    throw new IntakeError('This checkout needs the Spine Book Analysis module to run --map.');
  });
  const { INPUTS, SYSTEMS, SCHEMAS, BOOK_REQUESTS, DEFAULT_MODEL } = await import('../src/shared/prompts.js');
  const ask = (kind, payload) => {
    const request = {
      engine,
      model: engine === 'claude-code' ? DEFAULT_MODEL : '',
      system: SYSTEMS[kind],
      user: INPUTS[kind](payload),
      schema: SCHEMAS[kind],
      ...BOOK_REQUESTS[kind],
    };
    return engine === 'api' || engine === 'chatgpt' ? apiAsk(request) : localAsk(request);
  };
  try { return await runBookMap({ ...book, ask }); }
  catch (error) {
    if (error instanceof IntakeError) throw error;
    throw new IntakeError('The AI engine did not return a complete book map. No changes made.');
  }
}

// spine-book makes books. spine-intake passes 'auto', so a PDF that isn't long
// becomes an article.
export async function bookCommand([command, ...args], { as = 'book' } = {}) {
  if (!command || command === '--help') return usage;
  const string = { type: 'string' }, flag = { type: 'boolean' };
  const common = { title: string, byline: string, url: string, published: string, 'book-mode': string };
  const commands = {
    inspect: common, convert: { ...common, out: string },
    import: { ...common, site: string, article: flag, book: flag, overwrite: flag, map: flag, engine: string, 'dry-run': flag },
    list: { limit: string, query: string }, map: { engine: string },
    get: { chapter: string, 'include-map': flag, offset: string, 'max-chars': string },
  };
  let values, positionals;
  try {
    if (!Object.hasOwn(commands, command)) throw new Error();
    ({ values, positionals } = parseArgs({ options: commands[command], args, allowPositionals: true }));
    if (command === 'list' ? positionals.length : !positionals.length) throw new Error();
    if (['get', 'map'].includes(command) && positionals.length !== 1) throw new Error();
    if (values.article && values.book) throw new Error();
    if (positionals.length > 1 && !positionals.every(p => /^https?:\/\//i.test(p))) throw new Error();
  } catch { throw new IntakeError(usage); }
  const [source] = positionals;
  if (command === 'list') return callTool(await localLibrary(), 'spine_list',
    { limit: Number(values.limit ?? 20), query: values.query ?? '', format: 'json' });
  if (command === 'get') return callTool(await localLibrary(), 'spine_get_book', {
    url: source, ...(values.chapter && { chapter: values.chapter }), include_map: !!values['include-map'],
    offset: Number(values.offset ?? 0), max_chars: Number(values['max-chars'] ?? 12000),
  });
  if (command === 'map') return refreshBookMap(await localLibrary(), source, book => analyzeBook(book, values.engine));
  const meta = { as: values.article ? 'article' : values.book ? 'book' : command === 'import' ? as : 'book' };
  const names = { 'book-mode': 'bookMode', site: 'siteName' };
  for (const key of ['title', 'byline', 'url', 'published', 'book-mode', 'site']) if (values[key]) meta[names[key] ?? key] = values[key];
  let result;
  try { result = await convertImport(positionals.length === 1 ? source : positionals, meta); }
  catch (error) {
    if (error instanceof IntakeError) throw error;
    throw new IntakeError('Cannot convert this source. Check the path, format and read access.');
  }
  const { kind, article, book } = result;
  if (kind === 'article' && values.map) {
    console.error('Ignoring --map: this PDF is an article, which has Spine’s Read, Skim, Supercut and Outline lenses instead of a Book Map. Use --book to map it.');
  }
  if (kind === 'book' && values.site) console.error('Ignoring --site: a book is listed as “Book”, not under a site.');
  if (command === 'inspect' || values['dry-run']) return kind === 'article' ? inspectArticle(article) : inspectBook(book);
  if (command === 'convert') {
    if (!values.out) throw new IntakeError(usage);
    await mkdir(values.out, { recursive: true, mode: 0o700 });
    const save = (name, json) => writeFile(join(values.out, name + '.json'), JSON.stringify(json), { mode: 0o600, flag: 'wx' });
    for (const chapter of book.chapters) await save(chapter.id, chapter);
    await save('manifest', book.manifest);
    return { ...inspectBook(book), directory: resolve(values.out) };
  }
  const remote = await localLibrary();
  const map = values.map && book ? await analyzeBook(book, values.engine) : null;
  const [tool, input] = importCall(result);
  return callTool(remote, tool, { ...input, overwrite: !!values.overwrite, ...(map && { bookMap: map }) });
}

// ~/.local/bin/spine-book is a link to this file.
if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    const data = await bookCommand(process.argv.slice(2));
    console.log(typeof data === 'string' ? data : serialize(data));
  } catch (error) {
    console.error(error.code === 'EEXIST' ? 'Choose an empty output directory.' : message(error));
    process.exitCode = 1;
  }
}
