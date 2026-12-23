// A stand-in for OpenAI's Sign in with ChatGPT and Responses API, for trying
// the iPhone app's reading without an OpenAI account. Sign-in approves itself
// and sends the browser straight back to the app's loopback address. Replies
// stream at about the pace ChatGPT's do. For an article it has notes for
// (--notes=file.json, saved by Spine), it replays them; otherwise it makes up
// plain ones: every third sentence key, and a note for each section.
//
//   node ios/web/test/stand-in.mjs [--port=8765] [--notes=file.json ...] [--fast] [--limit] [--ineligible] [--expires=60]
//
// --limit answers every read with ChatGPT's usage limit; --ineligible says the
// person's plan can't be used in other apps, as ChatGPT Free does.
//
// Then launch the app with:
//   -SpineOpenAIIssuer http://127.0.0.1:8765 -SpineOpenAIAPI http://127.0.0.1:8765/v1
import { createServer } from 'node:http';
import { createHash } from 'node:crypto';
import { readFile } from 'node:fs/promises';

const args = process.argv.slice(2);
const flag = (key, fallback) => args.find(arg => arg.startsWith(`--${key}=`))?.split('=')[1] ?? fallback;
const port = Number(flag('port', 8765));
const fast = args.includes('--fast');
const limit = args.includes('--limit');
const ineligible = args.includes('--ineligible');
// Seconds an access token lasts, to try renewals.
const expires = Number(flag('expires', 3600));
const CLIENT = 'oaiapp_standin';
const SCOPE = 'chatgpt.tokens.use.direct email offline_access openid profile resource.invoke';
const issuer = `http://127.0.0.1:${port}`;

// Notes saved by Spine, by fingerprint, to replay.
const saved = [];
for (const file of args.filter(arg => arg.startsWith('--notes=')).map(arg => arg.slice(8))) {
  saved.push(JSON.parse(await readFile(file, 'utf8')));
}

const base64url = value => Buffer.from(value).toString('base64url');
const squash = text => String(text ?? '').replace(/\s+/g, ' ').trim();
// The same fingerprint Spine keys its bridges with (src/content/text.js).
function fingerprint(text) {
  let hash = 0x811c9dc5;
  for (let i = 0; i < text.length; i++) {
    hash ^= text.charCodeAt(i);
    hash = Math.imul(hash, 0x01000193);
  }
  return (hash >>> 0).toString(16).padStart(8, '0');
}

const codes = new Map();
const log = (...parts) => console.log(new Date().toISOString().slice(11, 19), ...parts);

function body(request) {
  return new Promise(resolve => {
    let data = '';
    request.on('data', chunk => (data += chunk));
    request.on('end', () => resolve(data));
  });
}

// The headings of the sections the notes request lists, in order.
const headingsIn = input => [...input.matchAll(/^## (.+)$/gm)].map(match => match[1]);
const idsIn = input => [...input.matchAll(/\b(s\d+)(?: \[lead\])?: /g)].map(match => match[1]);

function notesFor(input) {
  const ids = idsIn(input);
  const headings = headingsIn(input);
  const match = saved.find(entry => entry.notes?.keySentences?.every(id => ids.includes(id)) && entry.notes.keySentences.length);
  if (match) {
    const notes = match.notes;
    return {
      keySentences: notes.keySentences,
      collapseFolds: notes.collapseFolds ?? [],
      sections: Object.entries(notes.sections ?? {}).map(([index, summary]) => ({ heading: headings[Number(index)] ?? '', summary })),
      chapters: notes.chapters ?? [],
    };
  }
  // Made up: every third sentence, and the first one of each section as its note.
  const sections = [];
  const blocks = input.split(/^## /m).slice(1);
  for (const block of blocks) {
    const heading = block.split('\n')[0];
    const first = block.match(/s\d+(?: \[lead\])?: (.+)/)?.[1];
    if (first) sections.push({ heading, summary: `In this part, the author argues one thing: ${first.slice(0, 160)}` });
  }
  return { keySentences: ids.filter((_, at) => at % 3 === 0), collapseFolds: [], sections, chapters: [] };
}

function listsFor(input) {
  const match = saved.find(entry => entry.lists);
  if (!match) return { groupings: [], carousels: [] };
  const lists = match.lists;
  return {
    groupings: Object.entries(lists.groupings ?? {}).map(([list, grouping]) => ({
      list: Number(list),
      sentence: grouping.sentence,
      asWritten: grouping.asWritten,
      by: grouping.by.map(principle => ({
        name: principle.name,
        about: principle.about,
        groups: principle.groups.map(([name, items]) => ({ name, items })),
        edits: (principle.edits ?? []).map(([item, from, to]) => ({ item, from, to })),
      })),
    })),
    carousels: Object.entries(lists.carousels ?? {}).map(([list, carousel]) => ({ list: Number(list), label: carousel.label, icons: carousel.icons })),
  };
}

function bridgesFor(input) {
  const known = Object.assign({}, ...saved.map(entry => entry.bridges ?? {}));
  const runs = [...input.matchAll(/^Run (\d+)\nBefore: [^\n]*\nHidden: ([^\n]*)\n/gm)];
  const bridges = [];
  for (const [, run, hidden] of runs) {
    const text = known[fingerprint(squash(hidden))];
    if (text) bridges.push({ run: Number(run), text });
    else if (!saved.length) bridges.push({ run: Number(run), text: 'And so the thread carries on.' });
  }
  return { bridges };
}

// Asked about “this page”, the page Spine says is on the screen, read back.
function pageFor({ instructions = '', input = [] }) {
  if (!/this page/i.test(input.at(-1)?.content ?? '')) return null;
  const page = instructions.match(/\n\[currently on the reader’s screen\]\n([^]*?)\n\[\/currently on the reader’s screen\]/)?.[1];
  return `On the screen: ${page ?? 'nothing'}`;
}

// Book Chat asks in plain text. Its instructions say which chapter the reader
// is in and list the ones it may cite: “Ch. 3: Title”.
function chatFor(instructions) {
  const here = Number(instructions.match(/^Position: Ch\. (\d+) of /m)?.[1] ?? 1);
  const cites = [...instructions.matchAll(/^Ch\. (\d+): /gm)].map(match => Number(match[1])).filter(number => number <= here);
  const first = cites[0] ?? here;
  const opening = `The claim is narrower than it first looks: the setting limits what people can do, but never decides it [Ch. ${first}].`;
  return here === first
    ? `${opening} Watch the verbs. The author says “allows” where a bolder writer would say “makes”.`
    : `${opening} By this chapter the limit has become a habit of mind, and that is harder to escape [Ch. ${here}].\n\nThe weak point is the evidence: it shows the pattern, not the cause.`;
}

const server = createServer(async (request, response) => {
  const url = new URL(request.url, issuer);
  const send = (status, value, type = 'application/json', headers = {}) => {
    response.writeHead(status, { 'Content-Type': type, ...headers });
    response.end(type === 'application/json' ? JSON.stringify(value) : value);
  };

  if (url.pathname === '/api/accounts/authorize') {
    const params = Object.fromEntries(url.searchParams);
    log('authorize', params.client_id, params.redirect_uri, params.agent_name_hint ?? '');
    const code = `code-${codes.size + 1}`;
    codes.set(code, params);
    const back = new URL(params.redirect_uri);
    back.searchParams.set('code', code);
    back.searchParams.set('scope', SCOPE);
    back.searchParams.set('state', params.state);
    if (params.client_id === 'dynamic_agent_client') back.searchParams.set('client_id', CLIENT);
    return send(302, '', 'text/plain', { Location: back.href });
  }

  if (url.pathname === '/api/accounts/oauth/token' && request.method === 'POST') {
    const form = Object.fromEntries(new URLSearchParams(await body(request)));
    log('token', form.grant_type, form.client_id);
    if (form.client_id !== CLIENT) return send(400, { error: 'invalid_client' });
    let nonce;
    if (form.grant_type === 'authorization_code') {
      const asked = codes.get(form.code);
      const challenge = createHash('sha256').update(form.code_verifier ?? '').digest('base64url');
      if (!asked || asked.code_challenge !== challenge || asked.redirect_uri !== form.redirect_uri) return send(400, { error: 'invalid_grant' });
      codes.delete(form.code);
      nonce = asked.nonce;
    } else if (form.grant_type !== 'refresh_token') return send(400, { error: 'unsupported_grant_type' });
    const serial = Date.now();
    const claims = { iss: issuer, aud: CLIENT, sub: 'user-1', email: 'luc@example.com', name: 'Luc', nonce, exp: Math.floor(Date.now() / 1000) + 3600 };
    return send(200, {
      access_token: `at-${serial}`,
      refresh_token: `rt-${serial}`,
      id_token: `${base64url('{"alg":"none"}')}.${base64url(JSON.stringify(claims))}.sig`,
      token_type: 'Bearer',
      expires_in: expires,
      scope: SCOPE,
    });
  }

  if (url.pathname === '/.well-known/openid-configuration') return send(200, { issuer, revocation_endpoint: `${issuer}/oauth/revoke` });
  if (url.pathname === '/oauth/revoke') {
    log('revoke');
    return send(200, '', 'text/plain');
  }

  const bearer = /^Bearer at-\d+$/.test(request.headers.authorization ?? '');
  if (url.pathname === '/v1/models') {
    log('models');
    if (!bearer) return send(401, { error: { code: 'invalid_api_key' } });
    return send(200, {
      models: [
        { slug: 'gpt-6.1', display_name: 'GPT-6.1', visibility: 'list' },
        { slug: 'gpt-6.1-mini', display_name: 'GPT-6.1 mini', visibility: 'list' },
        { slug: 'internal', display_name: 'Internal', visibility: 'hide' },
      ],
    });
  }

  if (url.pathname === '/v1/responses' && request.method === 'POST') {
    const payload = JSON.parse(await body(request));
    const name = payload.text?.format?.name;
    const chat = !name;
    const input = chat ? `${payload.instructions}${payload.input?.map(item => item.content).join('')}` : payload.input?.[0]?.content ?? '';
    log('responses', name ?? `chat, ${payload.input?.length} turn(s)`, payload.model, `${input.length} chars`, `effort ${payload.reasoning?.effort}`);
    if (!bearer) return send(401, { error: { code: 'invalid_api_key' } });
    if (ineligible) return send(403, { error: { code: 'subscription_sharing_user_not_eligible', message: 'Not eligible.' } });
    if (limit) return send(429, { error: { code: 'subscription_sharing_usage_limit_exceeded', message: 'Usage limit reached.' } });
    const unsupported = ['temperature', 'max_output_tokens', 'metadata', 'previous_response_id'].find(key => key in payload);
    if (payload.store !== false || payload.stream !== true || unsupported || payload.input?.some(item => item.role === 'system')) {
      return send(400, { error: { code: 'subscription_sharing_unsupported_capability', param: unsupported ?? 'request' } });
    }
    const text = chat ? pageFor(payload) ?? chatFor(payload.instructions ?? '')
      : JSON.stringify(name === 'notes' ? notesFor(input) : name === 'lists' ? listsFor(input) : bridgesFor(input));
    response.writeHead(200, { 'Content-Type': 'text/event-stream' });
    const event = value => response.write(`event: ${value.type}\ndata: ${JSON.stringify(value)}\n\n`);
    event({ type: 'response.created', response: { model: payload.model } });
    // Thinking first, then the reply at a steady pace.
    await new Promise(done => setTimeout(done, fast ? 100 : name === 'notes' ? 2500 : 1200));
    const step = fast ? 400 : 18;
    for (let at = 0; at < text.length; at += step) {
      if (response.destroyed) return;
      event({ type: 'response.output_text.delta', delta: text.slice(at, at + step) });
      await new Promise(done => setTimeout(done, fast ? 2 : 12));
    }
    event({ type: 'response.completed', response: { model: payload.model, usage: { input_tokens: Math.round(input.length / 4), output_tokens: Math.round(text.length / 4) } } });
    log('done', name ?? 'chat', `${text.length} chars`);
    return response.end();
  }

  send(404, { error: 'not found' });
});

server.listen(port, '127.0.0.1', () => log(`OpenAI stand-in on ${issuer}${saved.length ? `, replaying ${saved.length} saved read(s)` : ''}`));
