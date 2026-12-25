// Tests ios/tools/ci-evidence.sh against a repository on this machine.
//
//   node --test ios/tools/ci-evidence.test.mjs
//
// Each test publishes evidence the way ios.yml does: one commit, force-pushed
// over the last. A stand-in `git` lets a test act just before the files are
// downloaded, and a stand-in `sleep` shortens the 30 seconds between looks.
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { after, test } from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';

const tool = join(dirname(fileURLToPath(import.meta.url)), 'ci-evidence.sh');
const root = mkdtempSync(join(tmpdir(), 'spine-evidence-'));
after(() => rmSync(root, { recursive: true, force: true }));
const realGit = execFileSync('/bin/sh', ['-c', 'command -v git'], { encoding: 'utf8' }).trim();
const git = (...args) => execFileSync(realGit, ['-c', 'user.name=t', '-c', 'user.email=t@example.com', ...args], { encoding: 'utf8' }).trim();

let count = 0;
function setUp() {
  const home = join(root, String(++count));
  const [remote, checkout, bin, out] = ['remote.git', 'checkout', 'bin', 'out'].map((name) => join(home, name));
  mkdirSync(bin, { recursive: true });
  git('init', '-q', '--bare', remote);
  git('--git-dir', remote, 'config', 'uploadpack.allowFilter', 'true');
  git('init', '-q', checkout);
  git('-C', checkout, 'commit', '-q', '--allow-empty', '-m', 'work');
  git('-C', checkout, 'remote', 'add', 'origin', pathToFileURL(remote).href);
  const sha = git('-C', checkout, 'rev-parse', 'HEAD');
  const shim = (name, text) => { writeFileSync(join(bin, name), `#!/bin/sh\n${text}\n`); chmodSync(join(bin, name), 0o755); };
  shim('sleep', 'exec /bin/sleep 0.1');
  // `before-files` runs once, just before the first download that isn't limited to commits.
  shim('git', `
case " $* " in
  *" --filter="*) ;;
  *" fetch "*) if [ -f "${home}/before-files" ]; then mv "${home}/before-files" "${home}/ran"; . "${home}/ran"; fi ;;
  *" archive "*) if [ -f "${home}/break-archive" ]; then echo "fatal: broken" >&2; exit 128; fi ;;
esac
exec "${realGit}" "$@"`);

  /** Makes one run's evidence and returns the command that publishes it over the last. */
  const evidence = (commit, files) => {
    const folder = join(home, `run-${Math.random().toString(36).slice(2)}`);
    mkdirSync(folder);
    for (const [name, text] of Object.entries(files)) writeFileSync(join(folder, name), text);
    git('init', '-q', folder);
    git('-C', folder, 'add', '-A');
    git('-C', folder, 'commit', '-q', '-m', `CI evidence for work at ${commit}`);
    return `"${realGit}" -C "${folder}" push -q -f "${remote}" HEAD:refs/heads/ci-evidence/work`;
  };
  return {
    sha, out, evidence,
    publish: (commit, files) => execFileSync('/bin/sh', ['-c', evidence(commit, files)]),
    beforeFiles: (command) => writeFileSync(join(home, 'before-files'), command),
    raced: () => existsSync(join(home, 'ran')),
    breakArchive: () => writeFileSync(join(home, 'break-archive'), ''),
    read: (name) => (existsSync(join(out, name)) ? readFileSync(join(out, name), 'utf8') : null),
    run: (seconds = 2) => spawnSync('zsh', ['-f', tool, 'work', out, String(seconds)], {
      cwd: checkout, encoding: 'utf8', env: { ...process.env, PATH: `${bin}:${process.env.PATH}` },
    }),
  };
}
const status = (commit, run = 1) => `commit ${commit}\nrun ${run}\nbranch work\noutcome success\n`;
const other = 'b'.repeat(40);
const ours = 'THIS_COMMIT';

test('extracts the evidence of the checked-out commit', () => {
  const t = setUp();
  t.publish(t.sha, { STATUS: status(t.sha), 'home.jpg': 'ours' });
  const { status: code, stdout } = t.run();
  assert.equal(code, 0);
  assert.match(stdout, new RegExp(`EVIDENCE READY[^]*commit ${t.sha}[^]*outcome success`));
  assert.equal(t.read('home.jpg'), 'ours');
});

test('waits when the newest evidence is for another commit', () => {
  const t = setUp();
  t.publish(other, { STATUS: status(other), 'home.jpg': 'theirs' });
  const { status: code, stdout } = t.run();
  assert.equal(code, 2);
  assert.match(stdout, /WAITING/);
  assert.equal(t.read('home.jpg'), null);
});

test("never hands over another run's screenshots when the branch moves mid-look", () => {
  const t = setUp();
  t.publish(t.sha, { STATUS: status(t.sha), 'home.jpg': 'ours' });
  t.beforeFiles(t.evidence(other, { STATUS: status(other), 'home.jpg': 'theirs' }));
  const { status: code, stdout } = t.run();
  assert.ok(t.raced());
  assert.equal(code, 2);
  assert.match(stdout, /WAITING/);
  assert.equal(t.read('home.jpg'), null);
});

test('looks again when a second run of the same commit replaces the first mid-look', () => {
  const t = setUp();
  t.publish(t.sha, { STATUS: status(t.sha, 1), 'home.jpg': 'first run' });
  t.beforeFiles(t.evidence(t.sha, { STATUS: status(t.sha, 2), 'home.jpg': 'second run' }));
  const { status: code, stdout } = t.run(10);
  assert.ok(t.raced());
  assert.equal(code, 0);
  assert.match(stdout, /run 2/);
  assert.equal(t.read('home.jpg'), 'second run');
});

test('fails when the evidence has no STATUS', () => {
  const t = setUp();
  t.publish(t.sha, { 'home.jpg': 'ours' });
  const { status: code, stdout, stderr } = t.run();
  assert.equal(code, 1);
  assert.doesNotMatch(stdout, /EVIDENCE READY/);
  assert.match(stderr, /STATUS/);
});

test('fails when STATUS does not name exactly this commit', () => {
  for (const wrong of [status(other), status(`${ours}0`), `outcome success, not commit ${ours}\n`]) {
    const t = setUp();
    t.publish(t.sha, { STATUS: wrong.replaceAll(ours, t.sha), 'home.jpg': 'ours' });
    const { status: code, stdout } = t.run();
    assert.equal(code, 1, wrong);
    assert.doesNotMatch(stdout, /EVIDENCE READY/);
  }
});
test('fails when the files cannot be extracted', () => {
  const t = setUp();
  t.publish(t.sha, { STATUS: status(t.sha), 'home.jpg': 'ours' });
  t.breakArchive();
  const { status: code, stdout, stderr } = t.run();
  assert.equal(code, 1);
  assert.doesNotMatch(stdout, /EVIDENCE READY/);
  assert.match(stderr, /extract/);
});
