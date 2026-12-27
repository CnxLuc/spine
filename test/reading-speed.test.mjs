import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  DEFAULT_WPM, docHash, emptyProfile, estimateReadingSpeed, hasProfileData, LENS_WEIGHTS, MAX_SAMPLES, MAX_WPM, MIN_WPM,
  mergeProfiles, minutesLeft, readingMinutes, ReadingPaceTracker, recordSample, resetProfile, sanitizeProfile,
  sanitizeSample, scaleMinutes,
} from '../src/shared/reading-speed.js';
import { persistReadingSpeed } from '../src/shared/reading-speed-storage.js';

const START = 1_735_300_000_000;
const sample = (extra = {}) => ({ id: 'one', at: START, words: 200, seconds: 50, lens: 'read', weight: 1, ...extra });
// n samples at one pace, a minute apart, oldest first.
const reading = (wpm, n, { prefix = 's', from = START, words = 200, ...extra } = {}) => Array.from({ length: n }, (_, i) =>
  sample({ id: prefix + i, at: from + i * 60_000, words, seconds: 60 * words / wpm, ...extra }));
const estimate = (samples, options) => estimateReadingSpeed({ v: 1, resetAt: 0, samples }, options);
const near = (actual, expected, tolerance) =>
  assert.ok(Math.abs(actual - expected) <= tolerance, `${actual} is not within ${tolerance} of ${expected}`);

test('a new reader starts at the average pace, without claiming to know theirs', () => {
  for (const profile of [undefined, null, {}, 'junk', emptyProfile()]) {
    assert.deepEqual(estimateReadingSpeed(profile), {
      wpm: DEFAULT_WPM, roundedWpm: 238, accountWpm: DEFAULT_WPM, roundedAccountWpm: 238,
      sampleCount: 0, totalWords: 0, totalSeconds: 0, personalized: false, confidence: 0,
    });
  }
  assert.equal(estimate(reading(300, 1, { words: 800 })).personalized, false);
  assert.equal(estimate(reading(300, 2, { words: 100 })).personalized, false);
  assert.equal(estimate(reading(300, 2)).personalized, true);
});

test('the estimate moves smoothly toward a fast or a slow reader’s pace', () => {
  for (const pace of [360, 140]) {
    let gap = Math.abs(pace - DEFAULT_WPM);
    let confidence = 0;
    for (const n of [1, 2, 4, 8, 16, 32, 64]) {
      const result = estimate(reading(pace, n));
      const left = Math.abs(pace - result.wpm);
      assert.ok(left < gap, `${n} samples at ${pace}`);
      assert.ok(result.confidence > confidence && result.confidence < 1);
      gap = left;
      confidence = result.confidence;
    }
    near(estimate(reading(pace, 64)).wpm, pace, 20);
  }
  // One sample is worked out by hand: 600 words at 238 plus 200 at 400.
  near(estimate(reading(400, 1)).wpm, 60 * 800 / (36000 / 238 + 30), 1e-9);
});

test('pace is words over time, not an average of each sample’s words per minute', () => {
  // 400 words at 100 and 400 at 400 take five minutes: 160 a minute, not 250.
  const result = estimate([sample({ id: 'slow', words: 400, seconds: 240 }), sample({ id: 'fast', words: 400, seconds: 60 })]);
  assert.equal(result.totalWords, 800);
  assert.equal(result.totalSeconds, 300);
  assert.ok(result.wpm < DEFAULT_WPM);
});

test('samples outside believable limits are refused', () => {
  const pass = extra => assert.ok(sanitizeSample(sample(extra)), JSON.stringify(extra));
  const fail = extra => assert.equal(sanitizeSample(sample(extra)), null, JSON.stringify(extra));
  pass({ words: 40, seconds: 10 });
  pass({ words: 900, seconds: 240 });
  pass({ words: 60, seconds: 5 });
  pass({ words: 280, seconds: 240 });
  pass({ words: 750, seconds: 60 });
  fail({ words: 39, seconds: 10 });
  fail({ words: 901, seconds: 240 });
  fail({ words: 50, seconds: 4.9 });
  fail({ words: 400, seconds: 241 });
  fail({ words: 270, seconds: 240 });
  fail({ words: 751, seconds: 60 });
  for (const bad of [NaN, Infinity, '200', null, undefined]) {
    fail({ words: bad });
    fail({ seconds: bad });
    fail({ at: bad });
  }
  for (const id of ['', 7, null, 'x'.repeat(65)]) fail({ id });
  for (const lens of ['outline', 'toString', null]) fail({ lens });
  fail({ at: 0 });
  fail({ weight: NaN });
  for (const raw of [null, undefined, 3, 'text']) assert.equal(sanitizeSample(raw), null);
});

test('stored samples are rounded, never hold an address and read back unchanged', () => {
  const clean = sanitizeSample(sample({ words: 185.4, seconds: 42.34, weight: 3, doc: 'https://example.org/private', extra: 1 }));
  assert.deepEqual(clean, { id: 'one', at: START, words: 185, seconds: 42.3, lens: 'read', weight: 1 });
  assert.equal(sanitizeSample(sample({ weight: 0 })).weight, 0.1);
  assert.equal(sanitizeSample(sample({ weight: 0.856 })).weight, 0.86);
  assert.equal(sanitizeSample(sample({ weight: undefined, lens: 'supercut' })).weight, LENS_WEIGHTS.supercut);
  assert.equal(sanitizeSample(sample({ doc: 'a1b2c3d4' })).doc, 'a1b2c3d4');
  // 63 words in 5.04s is exactly 750 a minute, but over it once rounded.
  assert.equal(sanitizeSample(sample({ words: 63, seconds: 5.04 })), null);
  for (let seconds = 5; seconds < 40; seconds += 0.037) {
    const once = sanitizeSample(sample({ words: 63, seconds }));
    if (once) assert.deepEqual(sanitizeSample(once), once);
  }
});

test('document hashes are short and stable', () => {
  assert.match(docHash('https://example.org/a'), /^[0-9a-f]{8}$/);
  assert.equal(docHash('a'), 'e40c292c');
  assert.notEqual(docHash('https://example.org/a'), docHash('https://example.org/b'));
  for (const empty of ['', null, undefined]) assert.equal(docHash(empty), null);
});

test('recording adds IDs and times, ignores bad samples and leaves its input alone', () => {
  const before = emptyProfile();
  const after = recordSample(before, { words: 200, seconds: 50, lens: 'read' });
  assert.deepEqual(before, emptyProfile());
  assert.equal(after.samples.length, 1);
  assert.ok(after.samples[0].id);
  near(after.samples[0].at, Date.now(), 5000);
  assert.deepEqual(recordSample(after, { words: 5, seconds: 50 }), after);
  assert.deepEqual(recordSample(after, null), after);
  assert.deepEqual(recordSample(after, after.samples[0]), after);
  const reset = resetProfile(START + 0.7);
  assert.deepEqual(reset, { v: 1, resetAt: START, samples: [] });
  assert.deepEqual(recordSample(reset, sample({ at: START - 1 })), reset);
  assert.equal(recordSample(reset, sample()).samples.length, 1);
});

test('a profile keeps its newest samples and only counts as data once it has some or was reset', () => {
  let profile = emptyProfile();
  for (const s of reading(240, MAX_SAMPLES + 20)) profile = recordSample(profile, s);
  assert.equal(profile.samples.length, MAX_SAMPLES);
  assert.equal(profile.samples[0].id, 's99');
  assert.equal(profile.samples.at(-1).id, 's20');
  const tied = sanitizeProfile({ samples: ['a', 'c', 'b'].map(id => sample({ id })) });
  assert.deepEqual(tied.samples.map(s => s.id), ['c', 'b', 'a']);
  for (const nothing of [null, {}, emptyProfile(), { samples: [sample({ words: 1 })] }]) assert.equal(hasProfileData(nothing), false);
  assert.equal(hasProfileData(profile), true);
  assert.equal(hasProfileData(resetProfile(5)), true);
});

test('distracted and skimmed stretches at twice the usual pace leave a steady reader’s estimate alone', () => {
  const steady = reading(240, 30);
  const { wpm } = estimate(steady);
  near(wpm, 240, 1);
  const later = { prefix: 'odd', from: START + 1e9 };
  for (const odd of [75, 100, 120, 480, 600, 740]) {
    near(estimate([...steady, ...reading(odd, 5, later)]).wpm, wpm, 0.1);
  }
  near(estimate([...steady, ...reading(120, 5, later), ...reading(480, 5, { ...later, prefix: 'fast' })]).wpm, wpm, 0.1);
  // Ordinary variation still counts, and counts the same in both directions.
  const fast = estimate([...steady, ...reading(240 * 1.4, 5, later)]);
  const slow = estimate([...steady, ...reading(240 / 1.4, 5, later)]);
  assert.ok(fast.wpm > wpm + 5 && slow.wpm < wpm - 5);
  assert.equal(fast.confidence, slow.confidence);
  // With too few samples to know what's usual, nothing is refused.
  assert.ok(estimate([...reading(240, 4), ...reading(75, 1, later)]).wpm < 220);
});

test('recent reading counts for more, so a real change of pace shows', () => {
  const before = reading(200, 40);
  const after = reading(350, 40, { prefix: 'new', from: START + 1e9 });
  const old = estimate(before).wpm;
  const half = estimate([...before, ...after.slice(0, 20)]).wpm;
  const full = estimate([...before, ...after]).wpm;
  assert.ok(old < half && half < full);
  // The same samples the other way round mean the reader has slowed down.
  const reversed = [...before, ...after].map((s, i) => ({ ...s, at: START + (80 - i) * 60_000 }));
  assert.ok(full - estimate(reversed).wpm > 50);
});

test('a dense document slows its own estimate without dragging the account down', () => {
  const doc = docHash('https://example.org/dense');
  const usual = reading(240, 30, { doc: docHash('https://example.org/easy') });
  const dense = reading(160, 6, { prefix: 'dense', from: START + 1e9, doc });
  const result = estimate([...usual, ...dense], { doc });
  assert.ok(result.wpm < result.accountWpm - 25);
  assert.ok(result.accountWpm > 210);
  const other = estimate([...usual, ...dense], { doc: docHash('https://example.org/new') });
  assert.equal(other.wpm, other.accountWpm);
  assert.equal(other.accountWpm, result.accountWpm);
  // Starts at the account's pace and leans further with each sample.
  const one = estimate([...usual, ...dense.slice(0, 1)], { doc });
  assert.ok(one.wpm < one.accountWpm && one.accountWpm - one.wpm < result.accountWpm - result.wpm);
});

test('a paper read at half the usual pace adapts step by step, and the account doesn’t', () => {
  const doc = docHash('https://example.org/dense');
  const usual = reading(240, 30, { doc: docHash('https://example.org/easy') });
  const dense = reading(120, 20, { prefix: 'dense', from: START + 1e9, doc });
  let last = 240;
  for (let n = 1; n <= dense.length; n++) {
    const { wpm, accountWpm } = estimate([...usual, ...dense.slice(0, n)], { doc });
    near(accountWpm, 240, 1);
    assert.ok(wpm < last && last - wpm < 45, `${n} samples: ${last} to ${wpm}`);
    last = wpm;
  }
  near(last, 120, 15);
});

test('a document’s own outliers are judged against that document', () => {
  const doc = docHash('https://example.org/dense');
  const usual = reading(240, 30);
  const dense = reading(120, 10, { prefix: 'dense', from: START + 1e9, doc });
  const { wpm } = estimate([...usual, ...dense], { doc });
  const later = { prefix: 'odd', from: START + 2e9, doc };
  // The usual pace for the account is a skimmed stretch here. Refusing it only
  // makes the good samples a little older. Counting it would add over 10.
  near(estimate([...usual, ...dense, ...reading(240, 2, later)], { doc }).wpm, wpm, 2);
  // Past 2.5 times the account's pace either way isn't reading this document.
  const few = estimate([...usual, ...dense.slice(0, 3)], { doc }).wpm;
  near(estimate([...usual, ...dense.slice(0, 3), ...reading(80, 1, later)], { doc }).wpm, few, 1);
});

test('profiles merge the same way in any order and any number of times', () => {
  const profile = (resetAt, samples) => sanitizeProfile({ resetAt, samples });
  const a = profile(0, reading(240, 60, { prefix: 'a' }));
  const b = profile(START + 5 * 60_000, reading(300, 50, { prefix: 'b', from: START + 30 }));
  const c = profile(START, [...reading(180, 40, { prefix: 'c' }), ...reading(240, 20, { prefix: 'a' })]);
  const all = [a, b, c, emptyProfile(), resetProfile(START + 9 * 60_000)];
  for (const x of all) {
    assert.deepEqual(mergeProfiles(x, x), x);
    assert.deepEqual(mergeProfiles(x, null), x);
    for (const y of all) {
      const merged = mergeProfiles(x, y);
      assert.deepEqual(merged, mergeProfiles(y, x));
      assert.deepEqual(mergeProfiles(merged, y), merged);
      assert.ok(merged.samples.length <= MAX_SAMPLES);
      assert.equal(new Set(merged.samples.map(s => s.id)).size, merged.samples.length);
      for (const z of all) assert.deepEqual(mergeProfiles(merged, z), mergeProfiles(x, mergeProfiles(y, z)));
    }
  }
  assert.equal(mergeProfiles(a, b).samples.length, MAX_SAMPLES);
});

test('a conflicting copy of one sample resolves the same way on both devices', () => {
  const one = { samples: [sample({ words: 200 })] };
  const two = { samples: [sample({ words: 210 })] };
  assert.deepEqual(mergeProfiles(one, two), mergeProfiles(two, one));
  assert.equal(mergeProfiles(one, two).samples.length, 1);
});

test('the latest reset clears older samples from every device', () => {
  const phone = sanitizeProfile({ samples: reading(240, 5) });
  const merged = mergeProfiles(phone, resetProfile(START + 3 * 60_000));
  assert.equal(merged.resetAt, START + 3 * 60_000);
  assert.deepEqual(merged.samples.map(s => s.id), ['s4', 's3']);
  assert.deepEqual(mergeProfiles(merged, phone), merged);
});

test('reading times follow the reader’s pace and survive nonsense', () => {
  assert.equal(readingMinutes(2380), 10);
  assert.equal(readingMinutes(2380, 119), 20);
  assert.equal(readingMinutes(1), 1);
  for (const wpm of [0, -5, NaN, Infinity, null]) assert.equal(readingMinutes(2380, wpm), 10);
  assert.equal(readingMinutes(7000, 1), 7000 / MIN_WPM);
  assert.equal(readingMinutes(7500, 9999), 7500 / MAX_WPM);
  assert.equal(scaleMinutes(30), 30);
  assert.equal(scaleMinutes(30, 476), 15);
  assert.equal(scaleMinutes(1, 700), 1);
  assert.equal(minutesLeft(2380, 0.5), 5);
  assert.equal(minutesLeft(2380, 0.5, 119), 10);
  assert.equal(minutesLeft(2380, -1), 10);
  assert.equal(minutesLeft(2380, NaN), 10);
  assert.equal(minutesLeft(2380, 2), 1);
});

// Storage slow enough for unprotected writes to overlap.
function slowStore(data = {}) {
  const tick = () => new Promise(done => setTimeout(done, Math.random() * 3));
  return {
    data,
    async get(key) { const value = structuredClone(data[key]); await tick(); return { [key]: value }; },
    async set(values) { await tick(); Object.assign(data, structuredClone(values)); },
  };
}

test('samples, sync and resets saved at the same moment never lose one another', async () => {
  const local = slowStore();
  const samples = reading(240, 20);
  const synced = { samples: reading(300, 10, { prefix: 'phone' }) };
  const saved = await Promise.all([
    ...samples.slice(0, 10).map(s => persistReadingSpeed(local, latest => recordSample(latest, s))),
    persistReadingSpeed(local, latest => mergeProfiles(latest, synced)),
    ...samples.slice(10).map(s => persistReadingSpeed(local, latest => recordSample(latest, s))),
  ]);
  assert.equal(local.data.readingSpeed.samples.length, 30);
  assert.equal(saved[0].samples.length, 1);
  assert.deepEqual(saved.at(-1), local.data.readingSpeed);
  // One failed write doesn't hold up the next or damage what's stored.
  const failed = persistReadingSpeed(local, () => { throw new Error('Broken'); });
  const next = persistReadingSpeed(local, latest => recordSample(latest, sample({ id: 'next' })));
  await assert.rejects(failed, /Broken/);
  assert.equal((await next).samples.length, 31);
  await persistReadingSpeed(local, () => resetProfile(START + 1e9));
  assert.deepEqual(local.data.readingSpeed, resetProfile(START + 1e9));
});

test('browsers with Web Locks share one lock across tabs', async t => {
  const names = [];
  const locks = { request: (name, work) => { names.push(name); return work(); } };
  const original = Object.getOwnPropertyDescriptor(globalThis, 'navigator');
  Object.defineProperty(globalThis, 'navigator', { value: { locks }, configurable: true });
  t.after(() => original ? Object.defineProperty(globalThis, 'navigator', original) : delete globalThis.navigator);
  await persistReadingSpeed(slowStore(), latest => recordSample(latest, sample()));
  assert.deepEqual(names, ['spine:reading-speed']);
});

const docKey = 'https://example.org/article';
function track(options = {}, enabled = true) {
  const clock = { at: START };
  const samples = [];
  const tracker = new ReadingPaceTracker({ now: () => clock.at, onSample: s => samples.push(s), enabled });
  tracker.start({ docKey, anchor: { sentenceN: 0 }, ...options });
  const wait = seconds => { clock.at += seconds * 1000; };
  const scroll = (seconds, sentenceN, deltaWords, extra) => {
    wait(seconds);
    return tracker.onScroll({ sentenceN, deltaWords, ...extra });
  };
  const turn = (seconds, prevSpread, extra) => {
    wait(seconds);
    return tracker.onSpreadChange({ prevSpread, nextSpread: prevSpread + 1, prevSpreadWords: 200, ...extra });
  };
  return { tracker, samples, wait, scroll, turn };
}

test('scrolling adds up small steps into one sample, then starts the next', () => {
  const { samples, scroll } = track();
  assert.equal(scroll(4, 1, 15), null);
  assert.equal(scroll(4, 2, 15), null);
  const first = scroll(4, 3, 18);
  assert.deepEqual(first, { id: first.id, at: START + 12_000, words: 48, seconds: 12, lens: 'read', weight: 1, doc: docHash(docKey) });
  const second = scroll(50, 12, 200);
  assert.equal(second.words, 200);
  assert.equal(second.seconds, 50);
  assert.notEqual(first.id, second.id);
  assert.deepEqual(samples, [first, second]);
  // Enough words, but not yet enough time.
  assert.equal(scroll(3, 14, 45), null);
  assert.equal(scroll(9, 15, 5).words, 50);
});

test('without an anchor the first scroll only marks the place', () => {
  const { scroll } = track({ anchor: null });
  assert.equal(scroll(60, 9, 200), null);
  assert.equal(scroll(50, 18, 200).seconds, 50);
});

test('scrolling back starts again, but a small nudge back doesn’t', () => {
  const { scroll } = track();
  scroll(5, 10, 30);
  assert.equal(scroll(5, 7, 0), null);
  assert.equal(scroll(5, 11, 20).words, 50);
  scroll(5, 20, 30);
  assert.equal(scroll(5, 16, 0), null);
  const fresh = scroll(30, 25, 100);
  assert.equal(fresh.words, 100);
  assert.equal(fresh.seconds, 30);
});

test('flings, jumps and scrolls the reader didn’t make are not reading', () => {
  const { tracker, samples, scroll } = track();
  assert.equal(scroll(2, 40, 400), null);
  assert.equal(scroll(100, 90, 901), null);
  assert.equal(scroll(40, 99, 150, { isUser: false }), null);
  assert.equal(scroll(1, Number.NaN, 150), null);
  tracker.onJump({ sentenceN: 200, spread: 4 });
  assert.equal(samples.length, 0);
  const after = scroll(25, 205, 100);
  assert.equal(after.words, 100);
  assert.equal(after.seconds, 25);
  // Too slow or too fast to believe, even without a fling.
  assert.equal(scroll(44, 207, 45), null);
  assert.equal(scroll(6, 215, 100), null);
  assert.equal(samples.length, 1);
});

test('the idle cutoff allows for how much text is on screen', () => {
  // 80 words or fewer at the slowest pace takes 69 seconds, 200 takes 171.
  assert.equal(track().scroll(70, 5, 90, { viewportWords: 50 }), null);
  assert.equal(track().scroll(68, 5, 90, { viewportWords: 50 }).seconds, 68);
  assert.equal(track().scroll(170, 9, 200).seconds, 170);
  assert.equal(track().scroll(172, 9, 210), null);
  assert.equal(track().scroll(239, 9, 400, { viewportWords: 5000 }).seconds, 239);
  assert.equal(track().scroll(241, 9, 400, { viewportWords: 5000 }), null);
  // Fidgeting on the spot can't stretch one sample past the limit.
  const { scroll } = track();
  scroll(150, 0, 0);
  assert.equal(scroll(100, 9, 400), null);
  assert.equal(scroll(50, 18, 200).seconds, 50);
});

test('a short pause isn’t counted, a long one starts again', () => {
  const short = track();
  short.wait(20);
  short.tracker.setPaused(true);
  short.wait(29);
  assert.equal(short.tracker.onScroll({ sentenceN: 5, deltaWords: 100 }), null);
  short.tracker.setPaused(true);
  short.tracker.setPaused(false);
  assert.equal(short.scroll(20, 9, 160).seconds, 40);

  // The idle cutoff leaves the pause out as well.
  const idle = track();
  idle.tracker.setPaused(true);
  idle.wait(29);
  idle.tracker.setPaused(false);
  assert.equal(idle.scroll(60, 9, 200, { viewportWords: 50 }).seconds, 60);

  const long = track();
  long.wait(20);
  long.tracker.setPaused(true);
  long.wait(30);
  long.tracker.setPaused(false);
  assert.equal(long.scroll(20, 9, 160), null);
  assert.equal(long.scroll(40, 18, 160).seconds, 40);
});

test('opening a document behind a panel doesn’t count the wait before it closes', () => {
  const { tracker, wait, scroll } = track();
  tracker.setPaused(true);
  wait(20);
  tracker.start({ docKey, anchor: { sentenceN: 0 } });
  wait(20);
  tracker.setPaused(false);
  assert.equal(scroll(40, 9, 160).seconds, 40);
});

test('a spread laid out again partway through isn’t timed, and the next one is', () => {
  const { tracker, samples, wait, turn } = track({ mode: 'spread', anchor: null });
  assert.equal(turn(50, 0).seconds, 50);
  // Half read, laid out again, and the rest read slowly enough to believe.
  wait(25);
  tracker.onJump({ spread: 1 }, { skipSpread: true });
  assert.equal(turn(40, 1), null);
  assert.equal(turn(48, 2).seconds, 48);
  // Under a sheet, as the text size changes: the short pause brings nothing back.
  wait(25);
  tracker.setPaused(true);
  tracker.onJump({ spread: 3 }, { skipSpread: true });
  wait(5);
  tracker.setPaused(false);
  assert.equal(turn(40, 3), null);
  // A jump to another spread starts from there, even after a new layout.
  tracker.onJump({ spread: 4 }, { skipSpread: true });
  tracker.onJump({ spread: 9 });
  assert.equal(turn(50, 9).seconds, 50);
  assert.equal(samples.length, 3);
});

test('a lens or layout change never mixes two kinds of reading', () => {
  const { tracker, wait, scroll } = track();
  scroll(20, 2, 30);
  tracker.setLens('supercut', { anchor: { sentenceN: 2 } });
  const cut = scroll(30, 9, 100);
  assert.equal(cut.words, 100);
  assert.equal(cut.seconds, 30);
  assert.equal(cut.lens, 'supercut');
  assert.equal(cut.weight, 0.85);
  scroll(20, 11, 30);
  tracker.setLens('outline', { anchor: { sentenceN: 11 } });
  assert.equal(scroll(30, 20, 100), null);
  tracker.setLens('read');
  assert.equal(scroll(30, 30, 100), null);
  scroll(20, 32, 30);
  tracker.setMode('spread', { anchor: { sentenceN: 32, spread: 2 } });
  assert.equal(scroll(30, 40, 100), null);
  tracker.setMode('scroll', { anchor: { sentenceN: 40 } });
  wait(5);
  assert.equal(scroll(25, 45, 100).seconds, 30);
});

test('skim counts for half on a phone, and as reading where nothing stays faded', () => {
  const touch = track({ lens: 'skim', hasKeys: true, touch: true });
  const skimmed = touch.scroll(30, 9, 100, { skimming: true });
  assert.equal(skimmed.lens, 'skim');
  assert.equal(skimmed.weight, 0.5);

  const desktop = track({ lens: 'skim', hasKeys: true });
  desktop.scroll(20, 5, 30);
  assert.equal(desktop.scroll(1, 9, 100, { skimming: true }), null);
  const rested = desktop.scroll(30, 14, 100);
  assert.deepEqual([rested.seconds, rested.lens, rested.weight], [30, 'read', 1]);

  const plain = track({ lens: 'skim', touch: true });
  const read = plain.scroll(30, 9, 100);
  assert.equal(read.lens, 'read');
  assert.equal(read.weight, 1);
  plain.scroll(20, 11, 30);
  plain.tracker.setHasKeys(true, { anchor: { sentenceN: 11 } });
  const keyed = plain.scroll(30, 20, 100);
  assert.equal(keyed.words, 100);
  assert.equal(keyed.lens, 'skim');
  assert.equal(keyed.weight, 0.5);

  // Key sentences arriving in another lens don't interrupt it.
  const other = track();
  other.scroll(20, 2, 30);
  other.tracker.setHasKeys(true);
  assert.equal(other.scroll(10, 5, 30).words, 60);
});

test('only a turn to the next spread is timed', () => {
  const { tracker, samples, turn, scroll } = track({ mode: 'spread', touch: true });
  const first = turn(50, 0);
  assert.deepEqual(first, { id: first.id, at: START + 50_000, words: 200, seconds: 50, lens: 'read', weight: 1, doc: docHash(docKey) });
  assert.equal(turn(50, 1, { nextSpread: 4 }), null);
  assert.equal(turn(50, 4, { nextSpread: 3 }), null);
  assert.equal(turn(50, 3, { isUser: false }), null);
  // Each of those restarted the clock.
  assert.equal(turn(40, 4).seconds, 40);
  assert.equal(turn(3, 5), null);
  assert.equal(turn(241, 6, { prevSpreadWords: 800 }), null);
  assert.equal(turn(20, 7, { prevSpreadWords: 39 }), null);
  assert.equal(turn(240, 8, { prevSpreadWords: 901 }), null);
  assert.equal(turn(10, 9), null);
  assert.equal(scroll(50, 90, 200), null);
  assert.equal(samples.length, 2);
  tracker.setLens('outline');
  assert.equal(turn(50, 10), null);
  tracker.setLens('supercut');
  assert.equal(turn(50, 11).weight, 0.85);
  tracker.setLens('skim', { hasKeys: true });
  assert.equal(turn(50, 12).weight, 0.5);
  tracker.setMode('scroll');
  assert.equal(turn(50, 13), null);
});

test('pauses inside a spread are left out, and a long break spoils that spread only', () => {
  const { tracker, wait, turn } = track({ mode: 'spread' });
  wait(20);
  tracker.setPaused(true);
  wait(10);
  tracker.setPaused(false);
  assert.equal(turn(30, 0).seconds, 50);
  // Most of this spread was read before the break. Timing only the rest would
  // make the reader look three times as fast.
  wait(40);
  tracker.setPaused(true);
  wait(60);
  tracker.setPaused(false);
  assert.equal(turn(20, 1), null);
  assert.equal(turn(50, 2).seconds, 50);
});

test('nothing is recorded while tracking is off or stopped', () => {
  const { tracker, samples, wait, scroll } = track({}, false);
  assert.equal(scroll(50, 9, 200), null);
  tracker.setEnabled(true);
  assert.equal(scroll(50, 18, 200), null);
  assert.equal(scroll(50, 27, 200).seconds, 50);
  scroll(20, 29, 30);
  tracker.setEnabled(false);
  wait(5);
  tracker.setEnabled(true);
  assert.equal(scroll(20, 36, 100), null);
  tracker.stop();
  assert.equal(scroll(50, 45, 200), null);
  tracker.start({ docKey: null, anchor: { sentenceN: 0 } });
  assert.ok(!('doc' in scroll(50, 9, 200)));
  assert.equal(samples.length, 2);
});
