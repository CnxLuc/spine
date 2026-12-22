// Tests ios/tools/asc.mjs against a fake App Store Connect on this machine.
//
//   node --test ios/tools/asc.test.mjs
//
// With ASC_SPEC set to Apple's OpenAPI spec (openapi.oas.json, from
// https://developer.apple.com/sample-code/app-store-connect/app-store-connect-openapi-specification.zip),
// the last test also checks every request the tool sent against it.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { generateKeyPairSync, verify } from 'node:crypto';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { after, test } from 'node:test';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const tool = join(here, 'asc.mjs');
// A throwaway key, made for these tests, in a folder of its own that goes when they end.
const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
const pem = privateKey.export({ type: 'pkcs8', format: 'pem' });
const KEY_ID = 'KEY1234567';
const ISSUER = '69a6de7e-0000-47e3-e053-5b8c7c11a4d1';
const keyFolder = mkdtempSync(join(tmpdir(), 'spine-asc-'));
const keyFile = join(keyFolder, `AuthKey_${KEY_ID}.p8`);
writeFileSync(keyFile, pem);
after(() => rmSync(keyFolder, { recursive: true, force: true }));
const CONTACT = {
  BETA_CONTACT_FIRST_NAME: 'Ada',
  BETA_CONTACT_LAST_NAME: 'Tester',
  BETA_CONTACT_EMAIL: 'ada@example.com',
  BETA_CONTACT_PHONE: '+44 20 7946 0000',
};
const BUILD = '20261203.729';
const LINK = 'https://testflight.apple.com/join/AbCd1234';
// Every request any fake received, for the check against Apple's spec.
const sent = [];

// A section of ios/TESTFLIGHT.md, read here independently of the tool.
function section(title) {
  const text = readFileSync(join(here, '..', 'TESTFLIGHT.md'), 'utf8');
  const match = text.match(new RegExp(`^### ${title}\\n([\\s\\S]*?)(?=^#|$(?![\\s\\S]))`, 'm'));
  assert.ok(match, `TESTFLIGHT.md has a ${title} section`);
  return match[1].trim();
}

/** A small App Store Connect, in memory: the part of it Spine's tool uses. */
async function fakeAppStoreConnect(t, options = {}) {
  const db = {
    bundleIds: [], capabilities: [], certificates: [], devices: [], apps: [], builds: [], betaAppLocalizations: [], betaAppReviewDetails: [],
    betaBuildLocalizations: [], betaGroups: [], groupBuilds: {}, betaTesters: [], groupTesters: {}, invitations: [], submissions: [],
  };
  // arrives: looks at the build list before the build shows up; processes: looks while it processes.
  // busy: requests answered 429 once; refuse: [request prefix, detail] answered 409.
  const fake = { db, requests: [], tokens: [], unauthorized: 0, buildPolls: 0, arrives: 0, processes: 0, busy: new Set(), refuse: [], taken: [], ...options };
  let next = 1;
  const id = (prefix) => `${prefix}${next++}`;
  fake.addApp = (bundleId = 'com.cnxluc.spine') => {
    const app = { type: 'apps', id: id('A'), attributes: { name: 'Spine', bundleId, sku: 'spine-ios', primaryLocale: 'en-GB' } };
    db.apps.push(app);
    db.betaAppReviewDetails.push({ type: 'betaAppReviewDetails', id: id('R'), attributes: {}, app: app.id });
    return app;
  };
  fake.addBuild = (app, version, attributes = {}) => {
    const build = { type: 'builds', id: id('B'), attributes: { version, processingState: 'VALID', ...attributes }, app: app.id };
    db.builds.push(build);
    return build;
  };
  fake.addGroup = (appId, attributes) => {
    const group = { type: 'betaGroups', id: id('G'), attributes: { publicLinkEnabled: false, ...attributes }, app: appId };
    db.betaGroups.push(group);
    db.groupBuilds[group.id] = [];
    db.groupTesters[group.id] = [];
    return group;
  };
  fake.count = (method) => fake.requests.filter((request) => request.method === method).length;

  const refusal = (status, detail) => ({ status, body: { errors: [{ status: String(status), code: 'ENTITY_ERROR', title: 'The request was refused.', detail }] } });
  // What Apple shows of a record: without the links this fake keeps for itself.
  const show = ({ app, build, bundleId, ...item }) => item;
  const created = (item) => ({ status: 201, body: { data: show(item) } });
  const updated = (item, attributes) => {
    Object.assign(item.attributes, attributes);
    return { status: 200, body: { data: show(item) } };
  };

  function authorised(header) {
    const [, jwt] = /^Bearer (.+)$/.exec(header ?? '') ?? [];
    if (!jwt) return false;
    const [head, payload, signature] = jwt.split('.');
    const decode = (part) => JSON.parse(Buffer.from(part, 'base64url'));
    const token = { header: decode(head), claims: decode(payload) };
    fake.tokens.push(token);
    const { header: h, claims: c } = token;
    return h.alg === 'ES256' && h.kid === KEY_ID && c.iss === ISSUER && c.aud === 'appstoreconnect-v1'
      && c.exp > Date.now() / 1000 && c.exp - c.iat <= 20 * 60
      && verify('sha256', Buffer.from(`${head}.${payload}`), { key: publicKey, dsaEncoding: 'ieee-p1363' }, Buffer.from(signature, 'base64url'));
  }

  // A page of a list, 2 items long, with a link to the next page as Apple writes it.
  function page(url, items) {
    const limit = Number(url.searchParams.get('limit') ?? 50);
    if (limit > 200) return refusal(400, 'The limit is above 200.');
    const start = Number(url.searchParams.get('cursor') ?? 0);
    const size = Math.min(limit, 2);
    const body = { data: items.slice(start, start + size).map(show), links: { self: url.href } };
    if (start + size < items.length) {
      const link = new URL(url.pathname + url.search, 'https://api.appstoreconnect.apple.com');
      link.searchParams.set('cursor', String(start + size));
      body.links.next = link.href;
    }
    return { status: 200, body };
  }
  const one = (items, key, value) => items.find((item) => item[key] === value);

  const routes = [
    ['GET', /^\/v1\/bundleIds$/, (url) => page(url, db.bundleIds.filter((b) => b.attributes.identifier.includes(url.searchParams.get('filter[identifier]'))))],
    ['POST', /^\/v1\/bundleIds$/, (url, body) => {
      const { identifier } = body.data.attributes;
      if (fake.taken.includes(identifier) || db.bundleIds.some((b) => b.attributes.identifier === identifier)) {
        return refusal(409, `An App ID with Identifier '${identifier}' is not available. Please enter a different string.`);
      }
      const bundle = { type: 'bundleIds', id: id('I'), attributes: { ...body.data.attributes, seedId: 'TEAM123456' } };
      db.bundleIds.push(bundle);
      return created(bundle);
    }],
    ['GET', /^\/v1\/bundleIds\/([^/]+)\/bundleIdCapabilities$/, (url, body, [bundleId]) => (url.searchParams.has('limit')
      // Apple refuses a limit on this list, as it did on 10 December 2026.
      ? refusal(400, "The parameter 'limit' can not be used with this request.")
      : page(url, db.capabilities.filter((c) => c.bundleId === bundleId)))],
    ['POST', /^\/v1\/bundleIdCapabilities$/, (url, body) => {
      const capability = { type: 'bundleIdCapabilities', id: id('C'), attributes: body.data.attributes, bundleId: body.data.relationships.bundleId.data.id };
      db.capabilities.push(capability);
      return created(capability);
    }],
    ['GET', /^\/v1\/certificates$/, (url) => {
      const types = (url.searchParams.get('filter[certificateType]') ?? '').split(',').filter(Boolean);
      return page(url, db.certificates.filter((c) => !types.length || types.includes(c.attributes.certificateType)));
    }],
    ['DELETE', /^\/v1\/certificates\/([^/]+)$/, (url, body, [key]) => {
      const index = db.certificates.findIndex((c) => c.id === key);
      if (index < 0) return refusal(404, 'No such certificate.');
      db.certificates.splice(index, 1);
      return { status: 204 };
    }],
    ['GET', /^\/v1\/devices$/, (url) => page(url, db.devices.filter((d) => d.attributes.udid === url.searchParams.get('filter[udid]')))],
    ['POST', /^\/v1\/devices$/, (url, body) => {
      const item = { type: 'devices', id: id('D'), attributes: { ...body.data.attributes, status: 'ENABLED' } };
      db.devices.push(item);
      return created(item);
    }],
    ['GET', /^\/v1\/apps$/, (url) => page(url, db.apps.filter((a) => a.attributes.bundleId === url.searchParams.get('filter[bundleId]')))],
    ['GET', /^\/v1\/builds$/, (url) => {
      fake.buildPolls += 1;
      if (fake.buildPolls <= fake.arrives) return page(url, []);
      const processing = fake.buildPolls <= fake.arrives + fake.processes;
      // Only valid builds, unless asked for others.
      const states = (url.searchParams.get('filter[processingState]') ?? 'VALID').split(',');
      const builds = db.builds
        .filter((b) => b.app === url.searchParams.get('filter[app]') && b.attributes.version === url.searchParams.get('filter[version]'))
        .map((b) => (processing ? { ...b, attributes: { ...b.attributes, processingState: 'PROCESSING' } } : b))
        .filter((b) => states.includes(b.attributes.processingState));
      return page(url, builds);
    }],
    ['GET', /^\/v1\/apps\/([^/]+)\/betaAppLocalizations$/, (url, body, [app]) => page(url, db.betaAppLocalizations.filter((l) => l.app === app))],
    ['POST', /^\/v1\/betaAppLocalizations$/, (url, body) => {
      const app = body.data.relationships.app.data.id;
      if (db.betaAppLocalizations.some((l) => l.app === app && l.attributes.locale === body.data.attributes.locale)) return refusal(409, 'This localization exists.');
      const localization = { type: 'betaAppLocalizations', id: id('L'), attributes: body.data.attributes, app };
      db.betaAppLocalizations.push(localization);
      return created(localization);
    }],
    ['PATCH', /^\/v1\/betaAppLocalizations\/([^/]+)$/, (url, body, [key]) => updated(one(db.betaAppLocalizations, 'id', key), body.data.attributes)],
    ['GET', /^\/v1\/apps\/([^/]+)\/betaAppReviewDetail$/, (url, body, [app]) => ({ status: 200, body: { data: show(one(db.betaAppReviewDetails, 'app', app)) } })],
    ['PATCH', /^\/v1\/betaAppReviewDetails\/([^/]+)$/, (url, body, [key]) => updated(one(db.betaAppReviewDetails, 'id', key), body.data.attributes)],
    ['GET', /^\/v1\/builds\/([^/]+)\/betaBuildLocalizations$/, (url, body, [build]) => page(url, db.betaBuildLocalizations.filter((l) => l.build === build))],
    ['POST', /^\/v1\/betaBuildLocalizations$/, (url, body) => {
      const build = body.data.relationships.build.data.id;
      if (db.betaBuildLocalizations.some((l) => l.build === build && l.attributes.locale === body.data.attributes.locale)) return refusal(409, 'This localization exists.');
      const localization = { type: 'betaBuildLocalizations', id: id('W'), attributes: body.data.attributes, build };
      db.betaBuildLocalizations.push(localization);
      return created(localization);
    }],
    ['PATCH', /^\/v1\/betaBuildLocalizations\/([^/]+)$/, (url, body, [key]) => updated(one(db.betaBuildLocalizations, 'id', key), body.data.attributes)],
    ['GET', /^\/v1\/apps\/([^/]+)\/betaGroups$/, (url, body, [app]) => page(url, db.betaGroups.filter((g) => g.app === app))],
    ['POST', /^\/v1\/betaGroups$/, (url, body) => {
      const app = body.data.relationships.app.data.id;
      if (db.betaGroups.some((g) => g.app === app && g.attributes.name === body.data.attributes.name)) return refusal(409, 'A group with this name exists.');
      return created(fake.addGroup(app, body.data.attributes));
    }],
    ['PATCH', /^\/v1\/betaGroups\/([^/]+)$/, (url, body, [key]) => {
      const group = one(db.betaGroups, 'id', key);
      const reply = updated(group, body.data.attributes);
      if (group.attributes.publicLinkEnabled) group.attributes.publicLink = LINK;
      return reply;
    }],
    ['GET', /^\/v1\/betaGroups\/([^/]+)\/relationships\/builds$/, (url, body, [key]) => page(url, db.groupBuilds[key].map((build) => ({ type: 'builds', id: build })))],
    ['POST', /^\/v1\/betaGroups\/([^/]+)\/relationships\/builds$/, (url, body, [key]) => {
      db.groupBuilds[key].push(...body.data.map((item) => item.id));
      return { status: 204 };
    }],
    ['GET', /^\/v1\/betaTesters$/, (url) => {
      const email = (url.searchParams.get('filter[email]') ?? '').toLowerCase();
      return page(url, db.betaTesters.filter((t) => !email || (t.attributes.email ?? '').toLowerCase() === email));
    }],
    ['POST', /^\/v1\/betaTesters$/, (url, body) => {
      const tester = { type: 'betaTesters', id: id('T'), attributes: body.data.attributes };
      db.betaTesters.push(tester);
      for (const group of body.data.relationships?.betaGroups?.data ?? []) {
        (db.groupTesters[group.id] ??= []).push(tester.id);
      }
      return created(tester);
    }],
    ['GET', /^\/v1\/betaGroups\/([^/]+)\/relationships\/betaTesters$/, (url, body, [key]) => page(url, (db.groupTesters[key] ?? []).map((tester) => ({ type: 'betaTesters', id: tester })))],
    ['POST', /^\/v1\/betaGroups\/([^/]+)\/relationships\/betaTesters$/, (url, body, [key]) => {
      (db.groupTesters[key] ??= []).push(...body.data.map((item) => item.id));
      return { status: 204 };
    }],
    ['POST', /^\/v1\/betaTesterInvitations$/, (url, body) => {
      const invite = { type: 'betaTesterInvitations', id: id('V'), attributes: {}, app: body.data.relationships.app.data.id, tester: body.data.relationships.betaTester.data.id };
      db.invitations.push(invite);
      return created(invite);
    }],
    ['GET', /^\/v1\/betaAppReviewSubmissions$/, (url) => {
      if (!url.searchParams.has('filter[build]')) return refusal(400, 'filter[build] is required.');
      return page(url, db.submissions.filter((s) => s.build === url.searchParams.get('filter[build]')));
    }],
    ['POST', /^\/v1\/betaAppReviewSubmissions$/, (url, body) => {
      const build = body.data.relationships.build.data.id;
      const app = one(db.builds, 'id', build).app;
      // As Apple does: no review without test information and a contact.
      if (!one(db.betaAppReviewDetails, 'app', app).attributes.contactEmail || !one(db.betaAppLocalizations, 'app', app)) {
        return refusal(409, 'Beta App Review needs test information first.');
      }
      if (one(db.submissions, 'build', build)) return refusal(409, 'This build was submitted already.');
      const submission = { type: 'betaAppReviewSubmissions', id: id('S'), attributes: { betaReviewState: 'WAITING_FOR_REVIEW' }, build };
      db.submissions.push(submission);
      return created(submission);
    }],
    ['GET', /^\/v1\/builds\/([^/]+)\/buildBetaDetail$/, (url, body, [build]) => {
      const externalBuildState = one(db.submissions, 'build', build) ? 'WAITING_FOR_BETA_REVIEW' : 'READY_FOR_BETA_SUBMISSION';
      return { status: 200, body: { data: { type: 'buildBetaDetails', id: build, attributes: { internalBuildState: 'IN_BETA_TESTING', externalBuildState } } } };
    }],
  ];

  const server = createServer(async (request, response) => {
    let text = '';
    for await (const chunk of request) text += chunk;
    const url = new URL(request.url, `http://${request.headers.host}`);
    const body = text ? JSON.parse(text) : undefined;
    const record = { method: request.method, path: url.pathname + url.search, body };
    fake.requests.push(record);
    sent.push(record);
    const reply = ({ status, body: json }) => {
      response.writeHead(status, json ? { 'content-type': 'application/json' } : {});
      response.end(json ? JSON.stringify(json) : undefined);
    };
    if (!authorised(request.headers.authorization)) {
      fake.unauthorized += 1;
      return reply(refusal(401, 'The token is not valid.'));
    }
    const asked = `${request.method} ${url.pathname}`;
    if (fake.busy.delete(asked)) return reply(refusal(429, 'Too many requests.'));
    const refused = fake.refuse.find(([prefix]) => asked.startsWith(prefix));
    if (refused) return reply(refusal(409, refused[1]));
    for (const [method, pattern, handle] of routes) {
      const match = request.method === method && pattern.exec(url.pathname);
      if (match) return reply(handle(url, body, match.slice(1)));
    }
    reply(refusal(404, `There is no ${asked}.`));
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  fake.url = `http://127.0.0.1:${server.address().port}`;
  // Closed when the test ends, even when it fails, so the run never hangs.
  t.after(() => {
    server.closeAllConnections();
    return new Promise((resolve) => server.close(resolve));
  });
  return fake;
}

/** Runs the tool with only the environment given here, and the fake's address. */
function run(args, fake, env = {}) {
  const all = {
    PATH: process.env.PATH,
    ASC_API_URL: fake.url,
    ASC_KEY_ID: KEY_ID,
    ASC_ISSUER_ID: ISSUER,
    ASC_KEY_PATH: keyFile,
    // Quick, and a build that never comes fails a test in seconds rather than hanging it.
    ASC_POLL_SECONDS: '0.01',
    ASC_WAIT_MINUTES: '0.05',
    ASC_RETRY_SECONDS: '0',
    ...CONTACT,
    ...env,
  };
  for (const [name, value] of Object.entries(all)) if (value === undefined) delete all[name];
  return new Promise((resolve) => {
    const child = spawn(process.execPath, [tool, ...args], { env: all });
    let stdout = '';
    let stderr = '';
    child.stdout.on('data', (chunk) => { stdout += chunk; });
    child.stderr.on('data', (chunk) => { stderr += chunk; });
    child.on('close', (code) => resolve({ code, stdout, stderr }));
  });
}

test('ids registers both bundle IDs with what they need, and a second run changes nothing', async (t) => {
  const fake = await fakeAppStoreConnect(t);
  // Only the share extension's is registered, and a search for the app's finds it too.
  fake.db.bundleIds.push({ type: 'bundleIds', id: 'I0', attributes: { name: 'Spine Share', identifier: 'com.cnxluc.spine.share', platform: 'IOS', seedId: 'TEAM123456' } });
  const first = await run(['ids'], fake);
  assert.equal(first.code, 0, first.stderr);
  assert.match(first.stdout, /^Registered com\.cnxluc\.spine\.$/m);
  assert.match(first.stdout, /^com\.cnxluc\.spine\.share is registered\.$/m);
  assert.match(first.stdout, /App ID prefix, usually the team ID, is TEAM123456/);
  assert.match(first.stdout, /can't register the App Group group\.com\.cnxluc\.spine/);
  assert.deepEqual(fake.db.bundleIds.map((b) => [b.attributes.identifier, b.attributes.platform]).sort(), [['com.cnxluc.spine', 'IOS'], ['com.cnxluc.spine.share', 'IOS']]);
  for (const bundle of fake.db.bundleIds) {
    assert.deepEqual(fake.db.capabilities.filter((c) => c.bundleId === bundle.id).map((c) => c.attributes.capabilityType),
      bundle.attributes.identifier.endsWith('.share') ? ['APP_GROUPS'] : ['APP_GROUPS', 'ASSOCIATED_DOMAINS']);
  }
  const posts = fake.count('POST');
  const second = await run(['ids'], fake);
  assert.equal(second.code, 0, second.stderr);
  assert.equal(fake.count('POST'), posts, 'the second run sends no POST');
  assert.match(second.stdout, /App Groups is on/);
  assert.match(second.stdout, /Associated Domains is on/);
  assert.equal(fake.unauthorized, 0);
});

test('ids explains an identifier another team holds', async (t) => {
  const fake = await fakeAppStoreConnect(t, { taken: ['com.cnxluc.spine'] });
  const result = await run(['ids'], fake);
  assert.equal(result.code, 1);
  assert.match(result.stderr, /Apple won't register com\.cnxluc\.spine for this team: An App ID with Identifier 'com\.cnxluc\.spine' is not available/);
  assert.match(result.stderr, /Choose another SPINE_ID in ios\/project\.yml/);
});

test('device registers an iPhone once', async (t) => {
  const fake = await fakeAppStoreConnect(t);
  const udid = '00008150-001A2B3C4D5E6F70';
  const first = await run(['device', '--udid', udid, '--name', "Luc's iPhone"], fake);
  assert.equal(first.code, 0, first.stderr);
  assert.match(first.stdout, /Registered Luc's iPhone/);
  assert.deepEqual(fake.db.devices.map((d) => d.attributes), [{ name: "Luc's iPhone", udid, platform: 'IOS', status: 'ENABLED' }]);
  const again = await run(['device', '--udid', udid], fake);
  assert.equal(again.code, 0, again.stderr);
  assert.match(again.stdout, /Luc's iPhone is registered/);
  assert.equal(fake.db.devices.length, 1);
});

test('clean-certs revokes only temporary Created via API development certificates', async (t) => {
  const fake = await fakeAppStoreConnect(t);
  fake.db.certificates.push(
    { type: 'certificates', id: 'CERT_MAC', attributes: { name: 'Apple Development: luc.de.leyritz@gmail.com (26Z9845QVS)', displayName: 'luc.de.leyritz@gmail.com', certificateType: 'DEVELOPMENT' } },
    { type: 'certificates', id: 'CERT_API_1', attributes: { name: 'Apple Development: Created via API (C2Q54BZHAT)', displayName: 'Created via API (C2Q54BZHAT)', certificateType: 'DEVELOPMENT' } },
    { type: 'certificates', id: 'CERT_API_2', attributes: { name: 'iOS Development: Created via API', displayName: 'Created via API', certificateType: 'IOS_DEVELOPMENT' } },
    { type: 'certificates', id: 'CERT_DIST', attributes: { name: 'Apple Distribution: Created via API', displayName: 'Created via API', certificateType: 'DISTRIBUTION' } },
  );
  const first = await run(['clean-certs'], fake);
  assert.equal(first.code, 0, first.stderr);
  assert.match(first.stdout, /Revoked temporary certificate Created via API \(C2Q54BZHAT\)\./);
  assert.match(first.stdout, /Revoked temporary certificate Created via API\./);
  assert.deepEqual(fake.db.certificates.map((c) => c.id), ['CERT_MAC', 'CERT_DIST']);
  const second = await run(['clean-certs'], fake);
  assert.equal(second.code, 0, second.stderr);
  assert.match(second.stdout, /No temporary API development certificates to revoke\./);
});

test('app finds the record, or says it must be made on the website', async (t) => {
  const fake = await fakeAppStoreConnect(t);
  const missing = await run(['app'], fake);
  assert.equal(missing.code, 1);
  assert.match(missing.stderr, /no app record for com\.cnxluc\.spine, and the API can't make one/);
  const app = fake.addApp();
  const found = await run(['app'], fake);
  assert.equal(found.code, 0, found.stderr);
  assert.equal(found.stdout.trim(), `Spine (${app.id}): bundle ID com.cnxluc.spine, SKU spine-ios, primary language en-GB.`);
});

test('testflight waits for the build, sets up TestFlight, gives the build to Friends and submits it', async (t) => {
  const fake = await fakeAppStoreConnect(t, { arrives: 1, processes: 2 });
  const app = fake.addApp();
  // Other groups, so that finding Spine's own takes more than one page.
  fake.addGroup(app.id, { name: 'Old testers', isInternalGroup: false });
  fake.addGroup(app.id, { name: 'Family', isInternalGroup: false });
  const build = fake.addBuild(app, BUILD);
  const result = await run(['testflight', '--build', BUILD, '--external', '--submit'], fake);
  assert.equal(result.code, 0, result.stderr);
  assert.equal(fake.buildPolls, 4, 'looked until the build arrived and finished processing');
  assert.match(result.stdout, /^Waiting for build 20261203\.729 to reach App Store Connect…\nBuild 20261203\.729 is processing…\nBuild 20261203\.729 is ready\.$/m);

  assert.deepEqual(fake.db.betaAppLocalizations.map((l) => l.attributes), [{
    description: section('Beta App Description'),
    feedbackEmail: 'ada@example.com',
    privacyPolicyUrl: 'https://cnxluc.github.io/spine/privacy.html',
    locale: 'en-GB',
  }]);
  assert.deepEqual(fake.db.betaAppReviewDetails[0].attributes, {
    contactFirstName: 'Ada', contactLastName: 'Tester', contactEmail: 'ada@example.com', contactPhone: '+44 20 7946 0000',
    demoAccountRequired: false, notes: section('Review Notes'),
  });
  assert.deepEqual(fake.db.betaBuildLocalizations.map((l) => [l.build, l.attributes]), [[build.id, { whatsNew: section('What to Test'), locale: 'en-GB' }]]);

  const team = fake.db.betaGroups.find((g) => g.attributes.name === 'Spine team');
  assert.equal(team.attributes.isInternalGroup, true);
  assert.equal(team.attributes.hasAccessToAllBuilds, true);
  const friends = fake.db.betaGroups.find((g) => g.attributes.name === 'Friends');
  assert.equal(friends.attributes.isInternalGroup, false);
  assert.equal(friends.attributes.publicLinkEnabled, true);
  assert.equal(friends.attributes.publicLinkLimitEnabled, true);
  assert.equal(friends.attributes.publicLinkLimit, 100);
  assert.deepEqual(fake.db.groupBuilds[friends.id], [build.id]);
  assert.deepEqual(fake.db.submissions.map((s) => s.build), [build.id]);

  assert.match(result.stdout, /Build 20261203\.729: in beta testing for Spine team, waiting for beta review for external testers\./);
  assert.match(result.stdout, /Beta App Review: waiting for review\./);
  assert.match(result.stdout, new RegExp(`Public link for Friends, up to 100 testers: ${LINK}`));
  assert.equal(fake.unauthorized, 0);

  // Again, with everything in place: nothing new is made.
  const posts = fake.count('POST');
  const again = await run(['testflight', '--build', BUILD, '--external', '--submit'], fake);
  assert.equal(again.code, 0, again.stderr);
  assert.equal(fake.count('POST'), posts, 'the second run sends no POST');
  assert.equal(fake.db.betaGroups.length, 4);
  assert.equal(fake.db.betaAppLocalizations.length, 1);
  assert.match(again.stdout, /Friends already has build 20261203\.729\./);
  assert.match(again.stdout, new RegExp(`Public link for Friends, up to 100 testers: ${LINK}`));
});

test('testflight without --external or --submit leaves the build to Spine team', async (t) => {
  const fake = await fakeAppStoreConnect(t);
  const app = fake.addApp();
  fake.addBuild(app, BUILD);
  const result = await run(['testflight', '--build', BUILD], fake);
  assert.equal(result.code, 0, result.stderr);
  const friends = fake.db.betaGroups.find((g) => g.attributes.name === 'Friends');
  assert.deepEqual(fake.db.groupBuilds[friends.id], []);
  assert.equal(friends.attributes.publicLinkEnabled, false);
  assert.equal(fake.db.submissions.length, 0);
  assert.match(result.stdout, /Beta App Review: not submitted\./);
});

test('testflight says when Apple will not turn on the public link yet', async (t) => {
  const fake = await fakeAppStoreConnect(t, { refuse: [['PATCH /v1/betaGroups/', 'You can enable a public link once a build in this group is approved.']] });
  const app = fake.addApp();
  fake.addBuild(app, BUILD);
  const result = await run(['testflight', '--build', BUILD, '--external', '--submit'], fake);
  assert.equal(result.code, 0, result.stderr);
  assert.match(result.stdout, /won't turn on the public link for Friends yet: You can enable a public link once a build in this group is approved\./);
  assert.match(result.stdout, /Run this command again once Beta App Review approves the build\./);
  assert.match(result.stdout, /Friends has no public link yet\./);
});

test('testflight passes on what App Store Connect says when it refuses', async (t) => {
  const fake = await fakeAppStoreConnect(t, { refuse: [['POST /v1/betaAppReviewSubmissions', 'Beta App Review is not taking builds today.']] });
  const app = fake.addApp();
  fake.addBuild(app, BUILD);
  const result = await run(['testflight', '--build', BUILD, '--external', '--submit'], fake);
  assert.equal(result.code, 1);
  assert.equal(result.stderr.trim(), 'App Store Connect refused POST /v1/betaAppReviewSubmissions: Beta App Review is not taking builds today.');
});

test('testflight stops when App Store Connect cannot process the build', async (t) => {
  const fake = await fakeAppStoreConnect(t);
  const app = fake.addApp();
  fake.addBuild(app, BUILD, { processingState: 'INVALID' });
  const result = await run(['testflight', '--build', BUILD], fake);
  assert.equal(result.code, 1);
  assert.match(result.stderr, /couldn't process build 20261203\.729 \(invalid\)/);
  assert.equal(fake.count('PATCH') + fake.count('POST'), 0);
});

test('testflight gives up on a build that never arrives', async (t) => {
  const fake = await fakeAppStoreConnect(t);
  fake.addApp();
  const result = await run(['testflight', '--build', BUILD], fake, { ASC_WAIT_MINUTES: '0' });
  assert.equal(result.code, 1);
  assert.match(result.stderr, /Build 20261203\.729 still isn't ready after 0 minutes/);
});

test('nothing is sent without the key, the contact or a build number', async (t) => {
  const fake = await fakeAppStoreConnect(t);
  fake.addApp();
  const noKey = await run(['testflight', '--build', BUILD], fake, { ASC_KEY_ID: undefined, ASC_KEY_PATH: undefined });
  assert.equal(noKey.code, 1);
  assert.match(noKey.stderr, /^Set ASC_KEY_ID, ASC_KEY_PATH or ASC_KEY: the App Store Connect API key/);
  const badKey = await run(['app'], fake, { ASC_KEY_PATH: undefined, ASC_KEY: 'not a key' });
  assert.equal(badKey.code, 1);
  assert.match(badKey.stderr, /not the \.p8 file/);
  const noContact = await run(['testflight', '--build', BUILD], fake, { BETA_CONTACT_PHONE: undefined, BETA_CONTACT_LAST_NAME: '' });
  assert.equal(noContact.code, 1);
  assert.match(noContact.stderr, /^Set BETA_CONTACT_LAST_NAME, BETA_CONTACT_PHONE: the person Apple's reviewers can contact/);
  const noBuild = await run(['testflight'], fake);
  assert.equal(noBuild.code, 1);
  assert.match(noBuild.stderr, /--build <build number>/);
  const badBuild = await run(['testflight', '--build', '1.0 (7)'], fake);
  assert.equal(badBuild.code, 1);
  assert.match(badBuild.stderr, /isn't a build number/);
  const unknown = await run(['upload'], fake);
  assert.equal(unknown.code, 1);
  assert.match(unknown.stderr, /There's no command upload/);
  assert.equal(fake.requests.length, 0);
});

test('a key pasted into one line works', async (t) => {
  const fake = await fakeAppStoreConnect(t);
  fake.addApp();
  const result = await run(['app'], fake, { ASC_KEY_PATH: undefined, ASC_KEY: pem.trim().replaceAll('\n', '\\n') });
  assert.equal(result.code, 0, result.stderr);
  assert.equal(fake.unauthorized, 0);
});

test('its tokens are the kind Apple asks for', async (t) => {
  const fake = await fakeAppStoreConnect(t);
  fake.addApp();
  await run(['app'], fake);
  const [{ header, claims }] = fake.tokens;
  assert.deepEqual(header, { alg: 'ES256', kid: KEY_ID, typ: 'JWT' });
  assert.equal(claims.iss, ISSUER);
  assert.equal(claims.aud, 'appstoreconnect-v1');
  assert.ok(claims.exp - claims.iat <= 20 * 60, 'lives 20 minutes at most');
  assert.ok(Math.abs(claims.iat - Date.now() / 1000) < 60, 'made just now');
  assert.equal(fake.unauthorized, 0, 'the fake checked its ES256 signature');
});

test('a busy App Store Connect is asked again', async (t) => {
  const fake = await fakeAppStoreConnect(t, { busy: new Set(['GET /v1/apps']) });
  fake.addApp();
  const result = await run(['app'], fake);
  assert.equal(result.code, 0, result.stderr);
  assert.equal(fake.requests.filter((r) => r.path.startsWith('/v1/apps?')).length, 2);
});

test('a dry run prints the requests and sends none, even without a key or contact', async (t) => {
  const fake = await fakeAppStoreConnect(t);
  const nothing = Object.fromEntries(['ASC_KEY_ID', 'ASC_ISSUER_ID', 'ASC_KEY_PATH', ...Object.keys(CONTACT)].map((name) => [name, undefined]));
  const result = await run(['testflight', '--build', BUILD, '--external', '--submit', '--dry-run'], fake, nothing);
  assert.equal(result.code, 0, result.stderr);
  assert.equal(fake.requests.length, 0);
  assert.match(result.stdout, /^Dry run: printing the requests, sending none\./);
  assert.match(result.stdout, /^GET \/v1\/apps\?filter\[bundleId\]=com\.cnxluc\.spine&limit=200$/m);
  assert.match(result.stdout, /^PATCH \/v1\/betaAppReviewDetails\/<review details>$/m);
  assert.match(result.stdout, /"contactPhone": "<BETA_CONTACT_PHONE>"/);
  assert.match(result.stdout, /^POST \/v1\/betaGroups\/<Friends>\/relationships\/builds$/m);
  assert.match(result.stdout, /"publicLinkLimit": 100/);
  assert.match(result.stdout, /^POST \/v1\/betaAppReviewSubmissions$/m);
  assert.match(result.stdout, /Public link for Friends, up to 100 testers: <public link>/);
});

test('invite adds a new friend to Friends and sends a TestFlight email invitation', async (t) => {
  const fake = await fakeAppStoreConnect(t);
  const app = fake.addApp();
  const friends = fake.addGroup(app.id, { name: 'Friends', isInternalGroup: false, publicLinkEnabled: true, publicLink: LINK });

  const first = await run(['invite', '--email', 'bylandf@gmail.com', '--first-name', 'Flo'], fake);
  assert.equal(first.code, 0, first.stderr);
  assert.match(first.stdout, /Added bylandf@gmail\.com to Friends\./);
  assert.match(first.stdout, /Sent a TestFlight invitation email to bylandf@gmail\.com\./);
  assert.match(first.stdout, new RegExp(`Public link for Friends: ${LINK}`));
  assert.equal(fake.db.betaTesters.length, 1);
  assert.deepEqual(fake.db.betaTesters[0].attributes, { email: 'bylandf@gmail.com', firstName: 'Flo' });
  assert.deepEqual(fake.db.groupTesters[friends.id], [fake.db.betaTesters[0].id]);
  assert.equal(fake.db.invitations.length, 1);

  // Running again doesn't duplicate the tester or group membership.
  const again = await run(['invite', '--email', 'bylandf@gmail.com', '--first-name', 'Flo'], fake);
  assert.equal(again.code, 0, again.stderr);
  assert.match(again.stdout, /bylandf@gmail\.com is already in Friends\./);
  assert.equal(fake.db.betaTesters.length, 1);
  assert.equal(fake.db.groupTesters[friends.id].length, 1);
});

test('invite adds an existing tester to Friends and handles an already-accepted invitation calmly', async (t) => {
  const fake = await fakeAppStoreConnect(t, { refuse: [['POST /v1/betaTesterInvitations', 'This tester has already accepted an invitation.']] });
  const app = fake.addApp();
  const friends = fake.addGroup(app.id, { name: 'Friends', isInternalGroup: false });
  fake.db.betaTesters.push({ type: 'betaTesters', id: 'T99', attributes: { email: 'bylandf@gmail.com', firstName: 'Flo' } });

  const result = await run(['invite', '--email', 'bylandf@gmail.com'], fake);
  assert.equal(result.code, 0, result.stderr);
  assert.match(result.stdout, /Added bylandf@gmail\.com to Friends\./);
  assert.match(result.stdout, /App Store Connect did not send a new email to bylandf@gmail\.com: This tester has already accepted an invitation\./);
  assert.deepEqual(fake.db.groupTesters[friends.id], ['T99']);

  const bad = await run(['invite', '--email', 'not-an-email'], fake);
  assert.equal(bad.code, 1);
  assert.match(bad.stderr, /--email <address>/);
});

test('every request matches Apple\'s OpenAPI spec', { skip: !process.env.ASC_SPEC && 'set ASC_SPEC to openapi.oas.json to run it' }, () => {
  const spec = JSON.parse(readFileSync(process.env.ASC_SPEC, 'utf8'));
  const resolve = (schema) => (schema?.$ref ? resolve(schema.$ref.split('/').slice(1).reduce((node, key) => node[key], spec)) : schema);
  const problems = [];
  function check(schema, value, where) {
    schema = resolve(schema);
    if (schema.oneOf) {
      const before = problems.length;
      const fits = schema.oneOf.some((option) => {
        check(option, value, where);
        const fit = problems.length === before;
        problems.length = before;
        return fit;
      });
      if (!fits) problems.push(`${where} fits none of its shapes`);
    } else if (schema.enum) {
      if (!schema.enum.includes(value)) problems.push(`${where} is ${JSON.stringify(value)}, not one of ${schema.enum.join(', ')}`);
    } else if (schema.type === 'array') {
      if (!Array.isArray(value)) problems.push(`${where} is not a list`);
      else value.forEach((item, index) => check(schema.items, item, `${where}[${index}]`));
    } else if (schema.type === 'object' || schema.properties) {
      for (const name of schema.required ?? []) if (!(name in value)) problems.push(`${where} lacks ${name}`);
      for (const [name, item] of Object.entries(value)) {
        if (schema.properties?.[name]) check(schema.properties[name], item, `${where}.${name}`);
        else problems.push(`${where}.${name} is not in the spec`);
      }
    } else if (schema.type && typeof value !== (schema.type === 'integer' ? 'number' : schema.type)) {
      problems.push(`${where} is not a ${schema.type}`);
    }
  }
  const templates = Object.keys(spec.paths);
  const operations = new Set();
  for (const { method, path, body } of sent) {
    const url = new URL(path, 'https://api.appstoreconnect.apple.com');
    const parts = url.pathname.split('/');
    const template = templates.find((candidate) => {
      const pieces = candidate.split('/');
      return pieces.length === parts.length && pieces.every((piece, index) => piece.startsWith('{') || piece === parts[index]);
    });
    const where = `${method} ${path}`;
    const operation = template && spec.paths[template][method.toLowerCase()];
    if (!operation) {
      problems.push(`${where} is not in the spec`);
      continue;
    }
    operations.add(operation.operationId);
    const parameters = (operation.parameters ?? []).map(resolve);
    for (const [name, value] of url.searchParams) {
      if (name === 'cursor') continue; // from Apple's own link to the next page
      const parameter = parameters.find((p) => p.in === 'query' && p.name === name);
      if (!parameter) {
        problems.push(`${where}: there's no query parameter ${name}`);
        continue;
      }
      const allowed = parameter.schema?.items?.enum ?? parameter.schema?.enum;
      if (allowed && !value.split(',').every((item) => allowed.includes(item))) problems.push(`${where}: ${name} can't be ${value}`);
      if (parameter.schema?.maximum !== undefined && Number(value) > parameter.schema.maximum) problems.push(`${where}: ${name} is above ${parameter.schema.maximum}`);
    }
    for (const parameter of parameters) {
      if (parameter.in === 'query' && parameter.required && !url.searchParams.has(parameter.name)) problems.push(`${where} lacks ${parameter.name}`);
    }
    const schema = operation.requestBody?.content?.['application/json']?.schema;
    if (body && !schema) problems.push(`${where} sends a body the operation doesn't take`);
    if (body && schema) check(schema, body, `${where} body`);
  }
  // The fields the tool reads in Apple's answers.
  const read = {
    App: ['name', 'bundleId', 'sku', 'primaryLocale'],
    BundleId: ['identifier', 'seedId'],
    BundleIdCapability: ['capabilityType'],
    Certificate: ['name', 'displayName', 'certificateType'],
    Build: ['version', 'processingState'],
    BetaAppLocalization: ['locale'],
    BetaBuildLocalization: ['locale'],
    BetaGroup: ['name', 'isInternalGroup', 'hasAccessToAllBuilds', 'publicLinkEnabled', 'publicLinkLimitEnabled', 'publicLinkLimit', 'publicLink'],
    BetaAppReviewSubmission: ['betaReviewState'],
    BuildBetaDetail: ['internalBuildState', 'externalBuildState'],
    BetaTester: ['email', 'firstName', 'lastName'],
  };
  for (const [name, fields] of Object.entries(read)) {
    const attributes = resolve(spec.components.schemas[name]).properties.attributes.properties;
    for (const field of fields) if (!attributes[field]) problems.push(`${name} has no attribute ${field}`);
  }
  assert.deepEqual(problems, []);
  console.log(`Checked ${sent.length} requests, ${operations.size} operations: ${[...operations].sort().join(', ')}`);
  assert.equal(operations.size, 31, 'every operation the tool uses was exercised');
});
