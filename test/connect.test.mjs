// The command that connects Spine to Claude Code, run against a stand-in home
// folder, with fake Claude Code and Codex and a fake Anthropic installer.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync, spawn, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { PING, describe } from '../src/local.js';
import { installer } from '../tools/installer.mjs';

const ID = 'hbaekihlobpbmhciebgibgeljinadcib';
const STORE = 'abcdefghijklmnopabcdefghijklmnop';
const script = join(mkdtempSync(join(tmpdir(), 'spine-connect-')), 'connect.sh');
writeFileSync(script, await installer([ID, STORE]), { mode: 0o755 });

const mac = process.platform === 'darwin';
// A home folder with Chrome and Arc in it, and the tools in their own folder.
function home({ claude = true, codex = false } = {}) {
  const root = mkdtempSync(join(tmpdir(), 'spine-home-'));
  const data = mac ? join(root, 'Library/Application Support') : join(root, '.config');
  for (const browser of mac ? ['Google/Chrome', 'Arc/User Data'] : ['google-chrome', 'chromium']) mkdirSync(join(data, browser), { recursive: true });
  const bin = join(root, 'tools');
  mkdirSync(bin);
  if (claude) execFileSync('cp', [resolve('test/fixtures/fake-claude'), join(bin, 'claude')]);
  if (codex) execFileSync('cp', [resolve('test/fixtures/fake-codex'), join(bin, 'codex')]);
  const folder = mac ? join(data, 'com.spine.local') : join(root, '.local/share/com.spine.local');
  const old = mac ? join(data, 'Spine') : join(root, '.local/share/spine');
  return { root, data, bin, folder, old, manifest: browser => join(data, browser, 'NativeMessagingHosts/com.spine.local.json') };
}
// An env value of undefined leaves that variable out.
function connect(place, args = [], env = {}) {
  const run = spawnSync('/bin/bash', [script, ...args], {
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'pipe'],
    env: Object.fromEntries(
      Object.entries({
        HOME: place.root,
        PATH: `${place.bin}:/usr/bin:/bin`,
        // Where the installer looks besides the PATH: only the stand-in home,
        // never a real Claude Code or Codex in /opt/homebrew/bin or /usr/local/bin.
        SPINE_SEARCH: join(place.root, '.local/bin'),
        SPINE_CLAUDE_INSTALLER: `file://${resolve('test/fixtures/fake-claude-installer.sh')}`,
        FAKE_CLAUDE_SOURCE: resolve('test/fixtures/fake-claude'),
        // No terminal to ask questions in, wherever the tests run.
        SPINE_TTY: '0',
        ...env,
      }).filter(([, value]) => value !== undefined),
    ),
  });
  return { ...run, said: run.stdout + run.stderr };
}
const wrapper = place => readFileSync(join(place.folder, 'spine-host'), 'utf8');
// Asks the installed connector what it finds, the way the browser does.
function ping(place, env = {}) {
  const manifest = JSON.parse(readFileSync(place.manifest(mac ? 'Google/Chrome' : 'google-chrome'), 'utf8'));
  return new Promise(done => {
    const child = spawn(manifest.path, [`chrome-extension://${ID}/`], { env: { HOME: place.root, PATH: '/usr/bin:/bin', SPINE_SEARCH: '', ...env } });
    let buffer = Buffer.alloc(0);
    child.stdout.on('data', chunk => (buffer = Buffer.concat([buffer, chunk])));
    child.on('exit', () => done(describe(JSON.parse(buffer.subarray(4, 4 + buffer.readUInt32LE(0))))));
    const body = Buffer.from(JSON.stringify(PING));
    const header = Buffer.alloc(4);
    header.writeUInt32LE(body.length);
    child.stdin.end(Buffer.concat([header, body]));
  });
}

test('with Claude Code signed in, it connects every browser, for both copies of Spine', async () => {
  const place = home({ claude: true, codex: true });
  const run = connect(place);
  assert.equal(run.status, 0, run.said);
  assert.match(run.said, /Spine is connected to Claude Code 9\.9\.9 and Codex 9\.9\.9 in (Chrome and Arc|Chrome and Chromium)\./);
  assert.match(run.said, /Go back to Spine: it starts reading by itself/);
  for (const browser of mac ? ['Google/Chrome', 'Arc/User Data'] : ['google-chrome', 'chromium']) {
    const manifest = JSON.parse(readFileSync(place.manifest(browser), 'utf8'));
    assert.deepEqual(manifest.allowed_origins, [`chrome-extension://${ID}/`, `chrome-extension://${STORE}/`]);
    assert.equal(manifest.path, join(place.folder, 'spine-host'));
  }
  // The browser's short PATH finds nothing, but the connector remembers where the tools are.
  const found = await ping(place);
  assert.equal(found.claude.path, join(place.bin, 'claude'));
  assert.equal(found.claude.signedIn, true);
  assert.equal(found.codex.signedIn, true);
});

test('without Claude Code, it installs it with Anthropic’s installer and signs in', async () => {
  const place = home({ claude: false });
  const run = connect(place, ['--yes'], { FAKE_CLAUDE_LOGGED_OUT: '1' });
  assert.equal(run.status, 0, run.said);
  assert.match(run.said, /Installing Claude Code, with Anthropic's installer/);
  assert.match(run.said, /Signing in to Claude/);
  assert.match(run.said, /Spine is connected to Claude Code 9\.9\.9/);
  assert.ok(existsSync(join(place.root, '.local/bin/claude')));
  assert.ok(existsSync(join(place.root, '.fake-claude-signed-in')), 'it ran claude auth login');
  const found = await ping(place, { FAKE_CLAUDE_LOGGED_OUT: '1' });
  assert.equal(found.claude.path, join(place.root, '.local/bin/claude'));
  assert.equal(found.claude.signedIn, true);
});

test('with no one to ask, it installs nothing but the connector, and says what’s missing', async () => {
  const place = home({ claude: false });
  const run = connect(place);
  assert.equal(run.status, 0, run.said);
  assert.match(run.said, /To install it, run: curl -fsSL https:\/\/claude\.ai\/install\.sh \| bash/);
  assert.match(run.said, /connector is installed in Chrome and (Arc|Chromium), but Claude Code isn't ready yet/);
  assert.ok(!existsSync(join(place.root, '.local/bin/claude')));
  assert.doesNotMatch(wrapper(place), /_BIN=/, 'it found a tool outside the stand-in home');
  assert.equal((await ping(place)).claude, null);
});

test('without SPINE_SEARCH, it looks where the installers put the tools', async () => {
  const place = home({ claude: false });
  // Off the PATH, in the first of the usual places, so a real Claude Code or
  // Codex further down the list is never chosen.
  const local = join(place.root, '.local/bin');
  mkdirSync(local, { recursive: true });
  execFileSync('cp', [resolve('test/fixtures/fake-claude'), join(local, 'claude')]);
  execFileSync('cp', [resolve('test/fixtures/fake-codex'), join(local, 'codex')]);
  const run = connect(place, [], { SPINE_SEARCH: undefined });
  assert.equal(run.status, 0, run.said);
  assert.match(run.said, /Spine is connected to Claude Code 9\.9\.9 and Codex 9\.9\.9/);
  assert.match(wrapper(place), new RegExp(`CLAUDE_BIN=${join(local, 'claude')}\\n`));
  assert.match(wrapper(place), new RegExp(`CODEX_BIN=${join(local, 'codex')}\\n`));
});

test('it replaces the Python connector from Spine 1.2, and leaves another app’s Spine folder alone', async () => {
  const place = home();
  // Spine 1.2's connector shared its folder with Esoteric Software's Spine,
  // an animation editor that keeps its backups there.
  mkdirSync(join(place.old, 'work'), { recursive: true });
  mkdirSync(join(place.old, 'backups'), { recursive: true });
  writeFileSync(join(place.old, 'spine_host.py'), '# old');
  writeFileSync(join(place.old, 'spine-host'), '#!/bin/sh');
  writeFileSync(join(place.old, 'backups', 'hero.json'), '{}');
  assert.equal(connect(place).status, 0);
  assert.ok(!existsSync(join(place.old, 'spine_host.py')));
  assert.ok(!existsSync(join(place.old, 'spine-host')));
  assert.ok(!existsSync(join(place.old, 'work')));
  assert.ok(existsSync(join(place.old, 'backups', 'hero.json')), 'the other app’s backup stays');
  assert.ok(existsSync(join(place.folder, 'spine-host.sh')));
  const gone = connect(place, ['--uninstall']);
  assert.match(gone.said, /Removed Spine's connection/);
  assert.ok(!existsSync(place.folder));
  assert.ok(!existsSync(place.manifest(mac ? 'Google/Chrome' : 'google-chrome')));
  assert.ok(existsSync(join(place.old, 'backups', 'hero.json')), 'and stays after uninstalling');
});

test('updating replaces the connector’s files rather than rewriting them, so a running one isn’t disturbed', async () => {
  const place = home();
  assert.equal(connect(place).status, 0);
  const before = statSync(join(place.folder, 'spine-host.sh')).ino;
  assert.equal(connect(place).status, 0);
  assert.notEqual(statSync(join(place.folder, 'spine-host.sh')).ino, before);
  assert.deepEqual(readdirSync(place.folder).filter(name => name.endsWith('.new')), []);
});

test('with no browser it knows, it says so', () => {
  const place = home();
  execFileSync('rm', ['-rf', place.data]);
  mkdirSync(place.data, { recursive: true });
  const run = connect(place);
  assert.notEqual(run.status, 0);
  assert.match(run.said, /no supported browser found/);
});
