#!/usr/bin/env node
// Spine for iPhone in App Store Connect, from the command line. It needs only
// Node: it signs its own token for Apple's REST API with node:crypto.
//
//   node ios/tools/asc.mjs ids
//     Registers the bundle IDs com.cnxluc.spine and com.cnxluc.spine.share,
//     with the App Groups capability, unless they exist already.
//   node ios/tools/asc.mjs app
//     Finds Spine's app record.
//   node ios/tools/asc.mjs device [--udid <UDID> --name <name>]
//     Registers an iPhone or iPad, which Xcode needs before it can sign Spine.
//     With no --udid it registers the one device paired with this Mac.
//   node ios/tools/asc.mjs clean-certs
//     Revokes temporary "Created via API" development certificates left behind
//     by earlier CI archive runs, leaving personal and distribution ones alone.
//   node ios/tools/asc.mjs testflight --build <build number> [--external] [--submit]
//     Waits for the build to finish processing, fills in TestFlight's test
//     information, What to Test and the Beta App Review details, and makes
//     sure the groups Spine team (internal, every build) and Friends
//     (external, a public link for 100 testers) exist. With --external, it
//     gives the build to Friends; with --submit, it sends it to Beta App
//     Review. Then it prints the review state and the public link.
//   node ios/tools/asc.mjs invite --email <email> [--first-name <name>] [--last-name <name>] [--group <name>]
//     Adds an external tester to Friends (or --group) and sends a TestFlight
//     email invitation if one hasn't already been accepted.
//
//   --dry-run   prints the requests instead of sending them, as if App Store
//               Connect had the app record and the build but nothing else
//
// The App Store Connect API key, from Users and Access, then Integrations:
//   ASC_KEY_ID, ASC_ISSUER_ID, and the .p8 file as ASC_KEY_PATH, or its text as ASC_KEY
// The contact for Beta App Review, whose email is also TestFlight's feedback email:
//   BETA_CONTACT_FIRST_NAME, BETA_CONTACT_LAST_NAME, BETA_CONTACT_EMAIL, BETA_CONTACT_PHONE
// SPINE_ID=com.example.spine uses other identifiers, as in ios/project.yml.
//
// The beta description, What to Test and the review notes are the sections of
// the same names in ios/TESTFLIGHT.md.
import { createPrivateKey, sign } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';

const here = dirname(fileURLToPath(import.meta.url));
const env = process.env;
const API = (env.ASC_API_URL || 'https://api.appstoreconnect.apple.com').replace(/\/+$/, '');
const SPINE_ID = env.SPINE_ID || 'com.cnxluc.spine';
const PRIVACY_POLICY = 'https://cnxluc.github.io/spine/privacy.html';
const TEAM_GROUP = 'Spine team';
const FRIENDS_GROUP = 'Friends';
const FRIENDS_LIMIT = 100;
const TEXT_LIMIT = 4000;
// How often to look at a processing build and for how long, and the first
// wait before trying a busy App Store Connect again.
const POLL_SECONDS = Number(env.ASC_POLL_SECONDS ?? 30);
const WAIT_MINUTES = Number(env.ASC_WAIT_MINUTES ?? 60);
const RETRY_SECONDS = Number(env.ASC_RETRY_SECONDS ?? 5);
const CONTACT = ['BETA_CONTACT_FIRST_NAME', 'BETA_CONTACT_LAST_NAME', 'BETA_CONTACT_EMAIL', 'BETA_CONTACT_PHONE'];

const USAGE = `Usage:
  node ios/tools/asc.mjs ids
  node ios/tools/asc.mjs app
  node ios/tools/asc.mjs device [--udid <UDID> --name <name>]
  node ios/tools/asc.mjs clean-certs
  node ios/tools/asc.mjs testflight --build <build number> [--external] [--submit]
  node ios/tools/asc.mjs invite --email <email> [--first-name <name>] [--last-name <name>] [--group <name>]
Add --dry-run to print the requests without sending them.`;

/** A problem the person can fix, said without a stack trace. */
class Stop extends Error {}

class Refused extends Error {
  constructor(method, path, status, body) {
    const detail = (body?.errors ?? []).map((error) => error.detail || error.title).filter(Boolean).join(' ') || `HTTP ${status}`;
    super(`App Store Connect refused ${method} ${path}: ${detail}`);
    Object.assign(this, { status, detail });
  }
}

const say = (line = '') => console.log(line);
const state = (value) => (value ? value.toLowerCase().replaceAll('_', ' ') : 'unknown');
const relation = (type, id) => ({ data: { type, id } });

// The API key's token: ES256, at most 20 minutes, made fresh for each request.
function token({ keyId, issuerId, key }) {
  const now = Math.floor(Date.now() / 1000);
  const part = (value) => Buffer.from(JSON.stringify(value)).toString('base64url');
  const signed = `${part({ alg: 'ES256', kid: keyId, typ: 'JWT' })}.${part({ iss: issuerId, iat: now, exp: now + 15 * 60, aud: 'appstoreconnect-v1' })}`;
  return `${signed}.${sign('sha256', Buffer.from(signed), { key, dsaEncoding: 'ieee-p1363' }).toString('base64url')}`;
}

function credentials(dryRun) {
  const missing = ['ASC_KEY_ID', 'ASC_ISSUER_ID'].filter((name) => !env[name]);
  if (!env.ASC_KEY && !env.ASC_KEY_PATH) missing.push('ASC_KEY_PATH or ASC_KEY');
  if (missing.length) {
    if (dryRun) return null;
    throw new Stop(`Set ${missing.join(', ')}: the App Store Connect API key, from Users and Access, then Integrations.`);
  }
  let text;
  try {
    // A key pasted into one line keeps its line breaks as \n.
    text = env.ASC_KEY ? env.ASC_KEY.replaceAll('\\n', '\n') : readFileSync(env.ASC_KEY_PATH, 'utf8');
    return { keyId: env.ASC_KEY_ID, issuerId: env.ASC_ISSUER_ID, key: createPrivateKey(text) };
  } catch (error) {
    if (text === undefined) throw new Stop(`Can't read the API key at ${env.ASC_KEY_PATH}: ${error.message}`);
    throw new Stop('The API key is not the .p8 file App Store Connect gave out: it should start with -----BEGIN PRIVATE KEY-----.');
  }
}

/** What a dry run pretends App Store Connect answered: the app and the build exist, nothing else does. */
function imagine(method, path, body) {
  const { pathname, searchParams } = new URL(path, API);
  if (method === 'GET') {
    if (pathname === '/v1/apps') {
      return { data: [{ type: 'apps', id: '<app>', attributes: { name: 'Spine', bundleId: SPINE_ID, sku: 'spine-ios', primaryLocale: 'en-GB' } }] };
    }
    if (pathname === '/v1/builds') {
      return { data: [{ type: 'builds', id: '<build>', attributes: { version: searchParams.get('filter[version]'), processingState: 'VALID' } }] };
    }
    if (pathname.endsWith('/betaAppReviewDetail')) return { data: { type: 'betaAppReviewDetails', id: '<review details>', attributes: {} } };
    if (pathname.endsWith('/buildBetaDetail')) return { data: { type: 'buildBetaDetails', id: '<build>', attributes: {} } };
    return { data: [] };
  }
  if (!body?.data || Array.isArray(body.data)) return null;
  const { type, attributes = {} } = body.data;
  const made = { id: `<${attributes.name ?? type}>`, ...body.data };
  if (type === 'betaGroups' && attributes.publicLinkEnabled) made.attributes = { ...attributes, publicLink: '<public link>' };
  return { data: made };
}

function connect({ dryRun }) {
  const keys = credentials(dryRun);
  async function request(method, path, body) {
    if (dryRun) {
      say(`${method} ${path}`);
      if (body) say(JSON.stringify(body, null, 2).replace(/^/gm, '    '));
      return imagine(method, path, body);
    }
    for (let attempt = 1; ; attempt += 1) {
      // Busy (429) can always be asked again. A failure past that might have
      // made something already, so only a GET is asked again.
      const again = (status) => attempt < 4 && (status === 429 || method === 'GET');
      let response;
      try {
        response = await fetch(API + path, {
          method,
          headers: { authorization: `Bearer ${token(keys)}`, ...(body ? { 'content-type': 'application/json' } : {}) },
          body: body ? JSON.stringify(body) : undefined,
          signal: AbortSignal.timeout(60_000),
        });
      } catch (error) {
        if (again(0)) { await sleep(attempt * RETRY_SECONDS * 1000); continue; }
        throw new Stop(`Couldn't reach App Store Connect for ${method} ${path}: ${error.cause?.message ?? error.message}`);
      }
      if ((response.status === 429 || response.status >= 500) && again(response.status)) {
        await sleep(attempt * RETRY_SECONDS * 1000);
        continue;
      }
      const text = await response.text();
      let json = null;
      try { json = text ? JSON.parse(text) : null; } catch { /* an error page, not JSON */ }
      if (!response.ok) throw new Refused(method, path, response.status, json);
      return json;
    }
  }
  // Every item of a list, across pages.
  async function all(path) {
    const items = [];
    for (let next = path; next; ) {
      const page = await request('GET', next);
      items.push(...(page?.data ?? []));
      const link = page?.links?.next && new URL(page.links.next);
      next = link ? link.pathname + link.search : null;
    }
    return items;
  }
  return { request, all };
}

// What Apple's reviewers and the testers read, from ios/TESTFLIGHT.md.
function texts() {
  const file = join(here, '..', 'TESTFLIGHT.md');
  const lines = readFileSync(file, 'utf8').split('\n');
  const section = (title) => {
    const start = lines.findIndex((line) => line.trim() === `### ${title}`);
    if (start < 0) throw new Stop(`${file} has no "### ${title}" section.`);
    const end = lines.findIndex((line, index) => index > start && line.startsWith('#'));
    const text = lines.slice(start + 1, end < 0 ? undefined : end).join('\n').trim();
    if (!text) throw new Stop(`The "${title}" section of ${file} is empty.`);
    if (text.length > TEXT_LIMIT) throw new Stop(`The "${title}" section of ${file} has ${text.length} characters; App Store Connect takes ${TEXT_LIMIT}.`);
    return text;
  };
  return { description: section('Beta App Description'), whatToTest: section('What to Test'), notes: section('Review Notes') };
}

function contact(dryRun) {
  const missing = CONTACT.filter((name) => !env[name]);
  if (missing.length && !dryRun) {
    throw new Stop(`Set ${missing.join(', ')}: the person Apple's reviewers can contact about Spine.`);
  }
  const value = (name) => env[name] || `<${name}>`;
  return {
    contactFirstName: value('BETA_CONTACT_FIRST_NAME'),
    contactLastName: value('BETA_CONTACT_LAST_NAME'),
    contactEmail: value('BETA_CONTACT_EMAIL'),
    contactPhone: value('BETA_CONTACT_PHONE'),
  };
}

async function ids(api) {
  let prefix;
  const groups = { APP_GROUPS: 'App Groups' };
  for (const [identifier, name, needs] of [
    // Associated Domains lets the app open Spine links.
    [SPINE_ID, 'Spine', { ...groups, ASSOCIATED_DOMAINS: 'Associated Domains' }],
    [`${SPINE_ID}.share`, 'Spine Share', groups],
  ]) {
    // The filter also finds longer identifiers, so compare whole ones.
    let bundle = (await api.all(`/v1/bundleIds?filter[identifier]=${encodeURIComponent(identifier)}&limit=200`))
      .find((item) => item.attributes?.identifier === identifier);
    if (bundle) {
      say(`${identifier} is registered.`);
    } else {
      try {
        bundle = (await api.request('POST', '/v1/bundleIds', {
          data: { type: 'bundleIds', attributes: { name, identifier, platform: 'IOS' } },
        })).data;
      } catch (error) {
        if (error.status !== 409) throw error;
        throw new Stop(`Apple won't register ${identifier} for this team: ${error.detail} Another team may hold it. Choose another SPINE_ID in ios/project.yml and run this again with SPINE_ID set to it.`);
      }
      say(`Registered ${identifier}.`);
    }
    prefix ??= bundle.attributes?.seedId;
    const capabilities = await api.all(`/v1/bundleIds/${bundle.id}/bundleIdCapabilities`);
    for (const [capabilityType, label] of Object.entries(needs)) {
      if (capabilities.some((item) => item.attributes?.capabilityType === capabilityType)) {
        say(`  ${label} is on.`);
        continue;
      }
      await api.request('POST', '/v1/bundleIdCapabilities', {
        data: {
          type: 'bundleIdCapabilities',
          attributes: { capabilityType },
          relationships: { bundleId: relation('bundleIds', bundle.id) },
        },
      });
      say(`  Turned on ${label}.`);
    }
  }
  if (prefix) say(`Their App ID prefix, usually the team ID, is ${prefix}.`);
  say(`The API can't register the App Group group.${SPINE_ID}, nor attach it to these bundle IDs. In Certificates, Identifiers & Profiles, register it under Identifiers, App Groups. Then open each bundle ID, choose Configure next to App Groups, and select it.`);
}

// The iPhone or iPad paired with this Mac, from Xcode's devicectl: its UDID and name.
function pairedIPhone() {
  const folder = mkdtempSync(join(tmpdir(), 'spine-devices-'));
  try {
    const file = join(folder, 'devices.json');
    execFileSync('xcrun', ['devicectl', 'list', 'devices', '--json-output', file], { stdio: 'ignore' });
    const devices = JSON.parse(readFileSync(file, 'utf8')).result.devices
      .filter((item) => ['iPhone', 'iPad'].includes(item.hardwareProperties?.deviceType) && item.hardwareProperties?.udid);
    if (devices.length !== 1) {
      throw new Stop(devices.length
        ? `Several iPhones or iPads are paired with this Mac (${devices.map((item) => item.deviceProperties?.name).join(', ')}). Choose one with --udid and --name.`
        : 'No iPhone or iPad is paired with this Mac. Give its UDID with --udid and a name with --name.');
    }
    const kind = devices[0].hardwareProperties?.deviceType || 'iPhone';
    return { udid: devices[0].hardwareProperties.udid, name: devices[0].deviceProperties?.name || kind };
  } catch (error) {
    if (error instanceof Stop) throw error;
    throw new Stop('This Mac could not list its devices with xcrun devicectl. Give the UDID with --udid and a name with --name.');
  } finally {
    rmSync(folder, { recursive: true, force: true });
  }
}

async function device(api, options) {
  const phone = options.udid ? { udid: options.udid, name: options.name || 'iPhone' } : pairedIPhone();
  const name = options.name || phone.name;
  const known = (await api.all(`/v1/devices?filter[udid]=${encodeURIComponent(phone.udid)}&limit=200`))
    .find((item) => item.attributes?.udid === phone.udid);
  if (known) return say(`${known.attributes.name} is registered.`);
  await api.request('POST', '/v1/devices', { data: { type: 'devices', attributes: { name, udid: phone.udid, platform: 'IOS' } } });
  say(`Registered ${name}.`);
}

// Ephemeral CI archive runs mint a throwaway "Created via API" development
// certificate before -exportArchive re-signs with the distribution certificate.
// Revoking only those keeps the team under Apple's development-certificate cap
// without ever touching personal Mac development or distribution certificates.
async function cleanCerts(api) {
  const items = await api.all('/v1/certificates?filter[certificateType]=DEVELOPMENT,IOS_DEVELOPMENT&limit=200');
  const temporary = items.filter((item) => {
    const type = item.attributes?.certificateType ?? '';
    const label = `${item.attributes?.name ?? ''} ${item.attributes?.displayName ?? ''}`;
    return ['DEVELOPMENT', 'IOS_DEVELOPMENT'].includes(type) && /Created via API/i.test(label);
  });
  if (!temporary.length) return say('No temporary API development certificates to revoke.');
  for (const cert of temporary) {
    await api.request('DELETE', `/v1/certificates/${cert.id}`);
    say(`Revoked temporary certificate ${cert.attributes?.displayName || cert.attributes?.name || cert.id}.`);
  }
}

async function findApp(api) {
  const app = (await api.all(`/v1/apps?filter[bundleId]=${encodeURIComponent(SPINE_ID)}&limit=200`))
    .find((item) => item.attributes?.bundleId === SPINE_ID);
  if (!app) {
    throw new Stop(`App Store Connect has no app record for ${SPINE_ID}, and the API can't make one. In App Store Connect, open Apps, then choose + and New App, as ios/TESTFLIGHT.md describes.`);
  }
  return app;
}

async function showApp(api) {
  const { id, attributes: app } = await findApp(api);
  say(`${app.name} (${id}): bundle ID ${app.bundleId}, SKU ${app.sku}, primary language ${app.primaryLocale}.`);
}

async function waitForBuild(api, app, version) {
  const deadline = Date.now() + WAIT_MINUTES * 60_000;
  let last;
  // Every processing state, so a build that is still processing, or failed, shows too.
  const states = 'PROCESSING,FAILED,INVALID,VALID';
  for (;;) {
    const [build] = (await api.request('GET', `/v1/builds?filter[app]=${app.id}&filter[version]=${encodeURIComponent(version)}&filter[processingState]=${states}&sort=-uploadedDate&limit=1`)).data;
    const now = build?.attributes?.processingState ?? 'MISSING';
    if (now === 'VALID') {
      say(`Build ${version} is ready.`);
      return build;
    }
    if (now === 'FAILED' || now === 'INVALID') {
      throw new Stop(`App Store Connect couldn't process build ${version} (${state(now)}). Apple sends the reason by email.`);
    }
    if (Date.now() > deadline) throw new Stop(`Build ${version} still isn't ready after ${WAIT_MINUTES} minutes. Run this again later.`);
    if (now !== last) say(now === 'MISSING' ? `Waiting for build ${version} to reach App Store Connect…` : `Build ${version} is processing…`);
    last = now;
    await sleep(POLL_SECONDS * 1000);
  }
}

async function testInformation(api, app, locale, description, feedbackEmail) {
  const attributes = { description, feedbackEmail, privacyPolicyUrl: PRIVACY_POLICY };
  const existing = (await api.all(`/v1/apps/${app.id}/betaAppLocalizations?limit=200`))
    .find((item) => item.attributes?.locale === locale);
  if (existing) {
    await api.request('PATCH', `/v1/betaAppLocalizations/${existing.id}`, { data: { type: 'betaAppLocalizations', id: existing.id, attributes } });
  } else {
    await api.request('POST', '/v1/betaAppLocalizations', {
      data: { type: 'betaAppLocalizations', attributes: { ...attributes, locale }, relationships: { app: relation('apps', app.id) } },
    });
  }
  say(`Test information (${locale}): beta description, feedback email and privacy policy set.`);
}

async function reviewDetails(api, app, person, notes) {
  const detail = (await api.request('GET', `/v1/apps/${app.id}/betaAppReviewDetail`)).data;
  await api.request('PATCH', `/v1/betaAppReviewDetails/${detail.id}`, {
    data: { type: 'betaAppReviewDetails', id: detail.id, attributes: { ...person, demoAccountRequired: false, notes } },
  });
  say('Beta App Review: contact, no sign-in needed and the review notes set.');
}

async function whatToTest(api, build, locale, whatsNew) {
  const existing = (await api.all(`/v1/builds/${build.id}/betaBuildLocalizations?limit=200`))
    .find((item) => item.attributes?.locale === locale);
  if (existing) {
    await api.request('PATCH', `/v1/betaBuildLocalizations/${existing.id}`, { data: { type: 'betaBuildLocalizations', id: existing.id, attributes: { whatsNew } } });
  } else {
    await api.request('POST', '/v1/betaBuildLocalizations', {
      data: { type: 'betaBuildLocalizations', attributes: { whatsNew, locale }, relationships: { build: relation('builds', build.id) } },
    });
  }
  say('What to Test set.');
}

async function groups(api, app) {
  const existing = await api.all(`/v1/apps/${app.id}/betaGroups?limit=200`);
  const named = (name) => existing.find((group) => group.attributes?.name === name);
  const create = async (attributes) => (await api.request('POST', '/v1/betaGroups', {
    data: { type: 'betaGroups', attributes, relationships: { app: relation('apps', app.id) } },
  })).data;

  const team = named(TEAM_GROUP);
  if (!team) {
    await create({ name: TEAM_GROUP, isInternalGroup: true, hasAccessToAllBuilds: true });
    say(`Made the internal group ${TEAM_GROUP}, which gets every build.`);
  } else if (team.attributes.hasAccessToAllBuilds === false) {
    say(`${TEAM_GROUP} doesn't get every build, and the API can't change that. Turn it on in the group's settings in TestFlight.`);
  }
  let friends = named(FRIENDS_GROUP);
  if (friends?.attributes?.isInternalGroup) {
    throw new Stop(`The group ${FRIENDS_GROUP} is internal, so it can't have a public link. Rename it in TestFlight, then run this again.`);
  }
  if (!friends) {
    friends = await create({ name: FRIENDS_GROUP, isInternalGroup: false, feedbackEnabled: true });
    say(`Made the external group ${FRIENDS_GROUP}.`);
  }
  return friends;
}

async function giveTo(api, group, build, version) {
  const linked = await api.all(`/v1/betaGroups/${group.id}/relationships/builds?limit=200`);
  if (linked.some((item) => item.id === build.id)) {
    say(`${FRIENDS_GROUP} already has build ${version}.`);
    return;
  }
  await api.request('POST', `/v1/betaGroups/${group.id}/relationships/builds`, { data: [{ type: 'builds', id: build.id }] });
  say(`Gave build ${version} to ${FRIENDS_GROUP}.`);
}

async function review(api, build, version, submit) {
  const [existing] = await api.all(`/v1/betaAppReviewSubmissions?filter[build]=${build.id}&limit=200`);
  if (existing || !submit) return existing ?? null;
  const submission = (await api.request('POST', '/v1/betaAppReviewSubmissions', {
    data: { type: 'betaAppReviewSubmissions', relationships: { build: relation('builds', build.id) } },
  })).data;
  say(`Sent build ${version} to Beta App Review.`);
  return submission;
}

// Friends' public link, for up to 100 testers. Apple may refuse it until a
// build in the group has passed Beta App Review; running this again then fixes it.
async function publicLink(api, group) {
  const now = group.attributes ?? {};
  if (now.publicLinkEnabled && now.publicLinkLimitEnabled && now.publicLinkLimit === FRIENDS_LIMIT && now.publicLink) return now.publicLink;
  try {
    const updated = await api.request('PATCH', `/v1/betaGroups/${group.id}`, {
      data: { type: 'betaGroups', id: group.id, attributes: { publicLinkEnabled: true, publicLinkLimitEnabled: true, publicLinkLimit: FRIENDS_LIMIT } },
    });
    return updated?.data?.attributes?.publicLink ?? null;
  } catch (error) {
    if (!(error instanceof Refused) || error.status >= 500) throw error;
    say(`App Store Connect won't turn on the public link for ${FRIENDS_GROUP} yet: ${error.detail}`);
    say('Run this command again once Beta App Review approves the build.');
    return null;
  }
}

async function testflight(api, options, dryRun) {
  const version = options.build;
  if (!version) throw new Stop('Say which build: --build <build number>, the CFBundleVersion it was uploaded with.');
  if (!/^\d+(\.\d+){0,2}$/.test(version)) throw new Stop(`${version} isn't a build number: up to three whole numbers separated by dots.`);
  // Everything that can be checked here is, before anything changes.
  const person = contact(dryRun);
  const text = texts();

  const app = await findApp(api);
  const locale = app.attributes.primaryLocale || 'en-GB';
  const build = await waitForBuild(api, app, version);
  await testInformation(api, app, locale, text.description, person.contactEmail);
  await reviewDetails(api, app, person, text.notes);
  await whatToTest(api, build, locale, text.whatToTest);
  const friends = await groups(api, app);
  if (options.external) await giveTo(api, friends, build, version);
  const submission = await review(api, build, version, options.submit);
  const link = options.external ? await publicLink(api, friends) : null;

  const detail = (await api.request('GET', `/v1/builds/${build.id}/buildBetaDetail`))?.data?.attributes ?? {};
  say();
  say(`Build ${version}: ${state(detail.internalBuildState)} for ${TEAM_GROUP}, ${state(detail.externalBuildState)} for external testers.`);
  say(`Beta App Review: ${submission ? state(submission.attributes?.betaReviewState) : 'not submitted'}.`);
  if (options.external) say(link ? `Public link for ${FRIENDS_GROUP}, up to ${FRIENDS_LIMIT} testers: ${link}` : `${FRIENDS_GROUP} has no public link yet.`);
}

async function invite(api, options) {
  const email = (options.email ?? '').trim();
  if (!email || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
    throw new Stop('Say who to invite: --email <address>.');
  }
  const firstName = (options['first-name'] ?? '').trim();
  const lastName = (options['last-name'] ?? '').trim();
  const groupName = (options.group ?? '').trim() || FRIENDS_GROUP;

  const app = await findApp(api);
  const existingGroups = await api.all(`/v1/apps/${app.id}/betaGroups?limit=200`);
  let group = existingGroups.find((item) => item.attributes?.name === groupName);
  if (group?.attributes?.isInternalGroup) {
    throw new Stop(`The group ${groupName} is internal; invite external friends to ${FRIENDS_GROUP} instead.`);
  }
  if (!group) {
    if (groupName !== FRIENDS_GROUP) throw new Stop(`There is no TestFlight group named ${groupName}.`);
    group = (await api.request('POST', '/v1/betaGroups', {
      data: { type: 'betaGroups', attributes: { name: FRIENDS_GROUP, isInternalGroup: false, feedbackEnabled: true }, relationships: { app: relation('apps', app.id) } },
    })).data;
    say(`Made the external group ${FRIENDS_GROUP}.`);
  }

  let tester = (await api.all(`/v1/betaTesters?filter[email]=${encodeURIComponent(email)}&limit=200`))
    .find((item) => (item.attributes?.email ?? '').toLowerCase() === email.toLowerCase());
  if (!tester) {
    const attributes = {
      email,
      ...(firstName ? { firstName } : {}),
      ...(lastName ? { lastName } : {}),
    };
    tester = (await api.request('POST', '/v1/betaTesters', {
      data: {
        type: 'betaTesters',
        attributes,
        relationships: { betaGroups: { data: [{ type: 'betaGroups', id: group.id }] } },
      },
    })).data;
    say(`Added ${email} to ${groupName}.`);
  } else {
    const members = await api.all(`/v1/betaGroups/${group.id}/relationships/betaTesters?limit=200`);
    if (members.some((item) => item.id === tester.id)) {
      say(`${email} is already in ${groupName}.`);
    } else {
      await api.request('POST', `/v1/betaGroups/${group.id}/relationships/betaTesters`, {
        data: [{ type: 'betaTesters', id: tester.id }],
      });
      say(`Added ${email} to ${groupName}.`);
    }
  }

  try {
    await api.request('POST', '/v1/betaTesterInvitations', {
      data: {
        type: 'betaTesterInvitations',
        relationships: {
          app: relation('apps', app.id),
          betaTester: relation('betaTesters', tester.id),
        },
      },
    });
    say(`Sent a TestFlight invitation email to ${email}.`);
  } catch (error) {
    if (!(error instanceof Refused) || error.status >= 500) throw error;
    say(`App Store Connect did not send a new email to ${email}: ${error.detail}`);
  }
  if (group.attributes?.publicLink) {
    say(`Public link for ${groupName}: ${group.attributes.publicLink}`);
  }
}

async function main() {
  const { values: options, positionals } = parseArgs({
    allowPositionals: true,
    options: {
      build: { type: 'string' },
      external: { type: 'boolean' },
      submit: { type: 'boolean' },
      udid: { type: 'string' },
      name: { type: 'string' },
      email: { type: 'string' },
      'first-name': { type: 'string' },
      'last-name': { type: 'string' },
      group: { type: 'string' },
      'dry-run': { type: 'boolean' },
      help: { type: 'boolean', short: 'h' },
    },
  });
  const [command, extra] = positionals;
  if (options.help || !command) return say(USAGE);
  const commands = { ids, app: showApp, device, 'clean-certs': cleanCerts, testflight, invite };
  if (!commands[command] || extra) throw new Stop(`There's no command ${positionals.join(' ')}.\n${USAGE}`);
  const dryRun = Boolean(options['dry-run']);
  if (dryRun) say('Dry run: printing the requests, sending none.');
  await commands[command](connect({ dryRun }), options, dryRun);
}

try {
  await main();
} catch (error) {
  const expected = error instanceof Stop || error instanceof Refused || error.code?.startsWith?.('ERR_PARSE_ARGS');
  console.error(expected ? error.message : error);
  process.exitCode = 1;
}
