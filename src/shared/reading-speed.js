// How fast this reader reads. Short timed stretches of real reading become
// samples, and the estimate starts from the average adult pace and moves toward
// the reader's own as evidence builds. Nothing here touches the page, storage
// or the network, so the extension, the web app and the iPhone share it.

// Mean silent reading speed for adult nonfiction (Brysbaert, 2019).
export const DEFAULT_WPM = 238;
export const MIN_WPM = 70;
export const MAX_WPM = 750;

export const MIN_SAMPLE_WORDS = 40;
export const MAX_SAMPLE_WORDS = 900;
export const MIN_SAMPLE_SECONDS = 5;
export const MAX_SAMPLE_SECONDS = 240;

// How many words at the starting pace the first samples have to outweigh: the
// average reader's pace for the account, the account's pace for one document.
export const PRIOR_WORDS = 600;
export const DOC_PRIOR_WORDS = 800;

export const MAX_SAMPLES = 80;
export const RECENCY_DECAY = 0.97;
export const PERSONAL_MIN_WORDS = 250;
export const PERSONAL_MIN_SAMPLES = 2;

// Outliers are measured in robust standard deviations from the median, on a log
// scale so that twice as fast is as far away as half as fast. The deviation has
// a floor, or a very steady reader would reject normal variation. At the floor,
// up to 1.43 times either way counts in full and twice either way not at all.
export const MAD_MIN_SAMPLES = 6;
export const MAD_SCALE = 1.4826;
export const MAD_MIN_LOG_SCALE = 0.18;
export const HUBER_K = 2.0;
export const HUBER_REJECT = 3.8;

export const LENS_WEIGHTS = { read: 1.0, supercut: 0.85, skim: 0.5 };

const BREAK_MS = 30_000;
const DOC_HASH = /^[0-9a-f]{8}$/;

const clamp = (value, min, max) => Math.min(max, Math.max(min, value));
const within = (value, min, max) => Number.isFinite(value) && value >= min && value <= max;
const sum = (items, value) => items.reduce((total, item, index) => total + value(item, index), 0);
const wpmOf = (words, seconds) => 60 * words / seconds;
const paceOf = ({ words, seconds }) => seconds / words;
const validWpm = wpm => Number.isFinite(wpm) && wpm > 0 ? clamp(wpm, MIN_WPM, MAX_WPM) : DEFAULT_WPM;

// randomUUID is missing outside secure contexts, getRandomValues isn't.
const newID = () => Array.from(crypto.getRandomValues(new Uint8Array(8)), byte => byte.toString(16).padStart(2, '0')).join('');

function median(values) {
  const sorted = values.toSorted((a, b) => a - b);
  const middle = sorted.length >> 1;
  return sorted.length % 2 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2;
}

// FNV-1a. Enough to tell one document's samples from another's without
// keeping its address.
export function docHash(url) {
  if (!url || typeof url !== 'string') return null;
  let hash = 0x811c9dc5;
  for (let i = 0; i < url.length; i++) {
    hash ^= url.charCodeAt(i);
    hash = Math.imul(hash, 0x01000193);
  }
  return (hash >>> 0).toString(16).padStart(8, '0');
}

export const emptyProfile = (resetAt = 0) => ({ v: 1, resetAt, samples: [] });

export function sanitizeSample(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const { id, at, lens = 'read', doc } = raw;
  if (typeof id !== 'string' || !id || id.length > 64) return null;
  if (!Number.isFinite(at) || at <= 0) return null;
  if (!Object.hasOwn(LENS_WEIGHTS, lens)) return null;
  if (!within(raw.words, MIN_SAMPLE_WORDS, MAX_SAMPLE_WORDS)) return null;
  if (!within(raw.seconds, MIN_SAMPLE_SECONDS, MAX_SAMPLE_SECONDS)) return null;
  const weight = raw.weight ?? LENS_WEIGHTS[lens];
  if (!Number.isFinite(weight)) return null;
  const words = Math.round(raw.words);
  const seconds = Math.round(raw.seconds * 10) / 10;
  // Check the rounded pace, or a sample at the limit could pass on one device
  // and be dropped by the next one that reads it back.
  if (!within(wpmOf(words, seconds), MIN_WPM, MAX_WPM)) return null;
  return {
    id, at, words, seconds, lens,
    weight: Math.round(clamp(weight, 0.1, 1) * 100) / 100,
    ...(DOC_HASH.test(doc) && { doc }),
  };
}

// Newest first. Two copies of one ID should be identical, but if they aren't,
// every device has to pick the same one whichever order they arrive in.
const descending = (a, b) => a === b ? 0 : a < b ? 1 : -1;
const newestFirst = (a, b) => b.at - a.at || descending(a.id, b.id) || descending(JSON.stringify(a), JSON.stringify(b));

export function sanitizeProfile(raw) {
  const resetAt = Number.isFinite(raw?.resetAt) ? Math.max(0, Math.floor(raw.resetAt)) : 0;
  const samples = new Map();
  const valid = (Array.isArray(raw?.samples) ? raw.samples : []).map(sanitizeSample)
    .filter(sample => sample && sample.at >= resetAt).sort(newestFirst);
  for (const sample of valid) if (!samples.has(sample.id)) samples.set(sample.id, sample);
  return { v: 1, resetAt, samples: [...samples.values()].slice(0, MAX_SAMPLES) };
}

// A reset with no samples yet is still data. Other devices need to hear of it.
export function hasProfileData(profile) {
  const { samples, resetAt } = sanitizeProfile(profile);
  return samples.length > 0 || resetAt > 0;
}

// The latest reset wins and samples are a set, so devices can merge in any
// order, any number of times, and end up with the same profile.
export function mergeProfiles(a, b) {
  const [one, two] = [sanitizeProfile(a), sanitizeProfile(b)];
  return sanitizeProfile({
    resetAt: Math.max(one.resetAt, two.resetAt),
    samples: [...one.samples, ...two.samples],
  });
}

export function recordSample(profile, rawSample) {
  const current = sanitizeProfile(profile);
  const sample = sanitizeSample({ ...rawSample, id: rawSample?.id ?? newID(), at: rawSample?.at ?? Date.now() });
  return sample ? mergeProfiles(current, { samples: [sample] }) : current;
}

export const resetProfile = (now = Date.now()) => emptyProfile(Math.max(0, Math.floor(now)));

function robustFactors(paces) {
  if (paces.length < MAD_MIN_SAMPLES) return paces.map(() => 1);
  const logs = paces.map(Math.log);
  const center = median(logs);
  const mad = median(logs.map(log => Math.abs(log - center))) * MAD_SCALE;
  const scale = Math.max(mad, MAD_MIN_LOG_SCALE);
  return logs.map(log => {
    const z = Math.abs(log - center) / scale;
    return z <= HUBER_K ? 1 : z <= HUBER_REJECT ? HUBER_K / z : 0;
  });
}

// Samples come newest first. Each counts a little less than the one before it,
// and outliers count less again or not at all.
function weigh(samples) {
  const factors = robustFactors(samples.map(paceOf));
  return samples.map((sample, rank) => ({ ...sample, weight: sample.weight * RECENCY_DECAY ** rank * factors[rank] }));
}

// Total words over total time, with a starting pace mixed in as if the reader
// had already read priorWords at it. Averaging each sample's words per minute
// instead would favour the fast stretches.
function blend(samples, priorWords, priorWpm) {
  const words = sum(samples, sample => sample.weight * sample.words);
  const seconds = sum(samples, sample => sample.weight * sample.seconds);
  const wpm = wpmOf(priorWords + words, 60 * priorWords / priorWpm + seconds);
  return { words, wpm: clamp(wpm, MIN_WPM, MAX_WPM) };
}

// `doc` is a docHash. With it, wpm leans toward this reader's pace in that
// document, while accountWpm stays their pace across everything.
export function estimateReadingSpeed(profile, { doc = null } = {}) {
  const { samples } = sanitizeProfile(profile);
  const account = blend(weigh(samples), PRIOR_WORDS, DEFAULT_WPM);
  let { wpm } = account;
  if (doc) {
    // Judge the document's samples against each other. A dense paper read at
    // half the usual pace is an outlier for the account, but not for itself.
    const usual = 60 / account.wpm;
    const own = samples.filter(sample => sample.doc === doc && within(paceOf(sample), 0.4 * usual, 2.5 * usual));
    if (own.length) wpm = blend(weigh(own), DOC_PRIOR_WORDS, account.wpm).wpm;
  }

  const totalWords = sum(samples, sample => sample.words);
  return {
    wpm,
    roundedWpm: Math.round(wpm),
    accountWpm: account.wpm,
    roundedAccountWpm: Math.round(account.wpm),
    sampleCount: samples.length,
    totalWords,
    totalSeconds: sum(samples, sample => sample.seconds),
    personalized: samples.length >= PERSONAL_MIN_SAMPLES && totalWords >= PERSONAL_MIN_WORDS,
    confidence: Math.min(1, account.words / (account.words + PRIOR_WORDS)),
  };
}

export const readingMinutes = (words, wpm = DEFAULT_WPM) => Math.max(1, Math.round(words / validWpm(wpm)));

// For a time someone else worked out at the average pace, like a book's paths.
export const scaleMinutes = (baseMinutes, wpm = DEFAULT_WPM) =>
  Math.max(1, Math.round(baseMinutes * (DEFAULT_WPM / validWpm(wpm))));

export const minutesLeft = (words, progress, wpm = DEFAULT_WPM) =>
  readingMinutes(Math.max(0, words * (1 - (Number.isFinite(progress) ? clamp(progress, 0, 1) : 0))), wpm);

// Turns scrolling and page turns into samples. It only believes steady forward
// movement by the reader: anything else (a jump, a fling, a lens change, a
// break) throws the open stretch away and starts again from where they are.
//
// Call onScroll once a scroll settles, with all the words it moved past. Split
// into steps of over 150 words, one gesture looks like a fling after its first
// step, which leaves too few words against the time spent reading them.
export class ReadingPaceTracker {
  constructor({ onSample = () => {}, now = () => Date.now(), enabled = true } = {}) {
    Object.assign(this, { onSample, now, enabled });
    this.paused = false;
    this.pausedAt = 0;
    this.stop();
  }

  setEnabled(enabled) {
    if (this.enabled === !!enabled) return;
    this.enabled = !!enabled;
    this.anchor();
  }

  // Paused describes the page (hidden, or covered by a panel), so it outlives
  // the document. Opening another one doesn't resume the clock.
  start({ docKey, lens = 'read', mode = 'scroll', anchor = null, hasKeys = false, touch = false }) {
    Object.assign(this, { started: true, doc: docHash(docKey), lens, mode, hasKeys, touch });
    this.anchor(anchor);
  }

  stop() {
    Object.assign(this, { started: false, doc: null, lens: 'read', mode: 'scroll', hasKeys: false, touch: false });
    this.anchor();
  }

  setLens(lens, { hasKeys = this.hasKeys, anchor = null } = {}) {
    Object.assign(this, { lens, hasKeys });
    this.anchor(anchor);
  }

  setMode(mode, { anchor = null } = {}) {
    this.mode = mode;
    this.anchor(anchor);
  }

  setHasKeys(hasKeys, { anchor = null } = {}) {
    if (this.hasKeys === !!hasKeys) return;
    this.hasKeys = !!hasKeys;
    if (this.lens === 'skim') this.anchor(anchor);
  }

  setPaused(paused) {
    if (this.paused === !!paused) return;
    this.paused = !!paused;
    if (this.paused) {
      this.pausedAt = this.now();
      return;
    }
    const gapMs = this.now() - this.pausedAt;
    if (gapMs >= BREAK_MS) {
      // The rest of an open spread is no longer a whole spread's reading, so
      // its next turn can't be timed either.
      this.segment = null;
      this.spreadStartAt = null;
      return;
    }
    if (this.segment) {
      this.segment.pausedMs += gapMs;
      this.segment.stepPausedMs += gapMs;
    }
    this.spreadPausedMs += gapMs;
  }

  // The reader landed somewhere without reading their way there. With
  // skipSpread, the page was laid out again under them instead: they had read
  // part of this spread already, so the turn that leaves it isn't timed.
  onJump(anchor = null, { skipSpread = false } = {}) {
    this.anchor(anchor);
    if (skipSpread) this.spreadStartAt = null;
  }

  // Forget the open stretch. Without a known sentence, the next scroll sets it.
  anchor(anchor = null) {
    const now = this.now();
    this.segment = null;
    if (Number.isFinite(anchor?.sentenceN)) this.open(anchor.sentenceN);
    this.spreadStartAt = now;
    this.spreadPausedMs = 0;
    if (this.paused) this.pausedAt = now;
  }

  open(sentenceN) {
    const now = this.now();
    this.segment = { startN: sentenceN, lastN: sentenceN, startAt: now, lastAt: now, pausedMs: 0, stepPausedMs: 0, words: 0 };
    return null;
  }

  get tracking() {
    return this.enabled && this.started && !this.paused && this.lens !== 'outline';
  }

  // Skim is plain reading without key sentences to fade the rest, and on a
  // computer, where the text only fades while it scrolls (see onScroll).
  emit(words, seconds) {
    const lens = this.lens === 'skim' && (!this.hasKeys || !this.touch) ? 'read' : this.lens;
    const sample = sanitizeSample({
      id: newID(), at: this.now(), words, seconds, lens, weight: LENS_WEIGHTS[lens], doc: this.doc,
    });
    if (sample) this.onSample(sample);
    return sample;
  }

  onScroll({ sentenceN, deltaWords, viewportWords = 200, isUser = true, skimming = false }) {
    if (!this.tracking || this.mode !== 'scroll' || !isUser || !Number.isFinite(sentenceN)) return null;
    // Gliding over faded text shows how fast they skim, not how fast they read.
    if (!this.touch && this.lens === 'skim' && this.hasKeys && skimming) return this.open(sentenceN);
    const { segment } = this;
    if (!segment) return this.open(sentenceN);

    const now = this.now();
    const stepMs = now - segment.lastAt - segment.stepPausedMs;
    // Allow long enough for a slow reader to finish what's on screen.
    const maxGapMs = clamp(Math.max(80, viewportWords) / MIN_WPM * 60_000, 45_000, 240_000);
    if (stepMs > maxGapMs || sentenceN < segment.lastN - 3) return this.open(sentenceN);
    segment.lastAt = now;
    segment.stepPausedMs = 0;
    if (sentenceN <= segment.lastN || !(deltaWords > 0)) return null;
    const fling = stepMs > 0 && deltaWords > 150 && wpmOf(deltaWords, stepMs / 1000) > MAX_WPM * 1.5;
    if (deltaWords > MAX_SAMPLE_WORDS || fling) return this.open(sentenceN);

    segment.words += deltaWords;
    segment.lastN = sentenceN;
    const activeSec = (now - segment.startAt - segment.pausedMs) / 1000;
    if (activeSec > MAX_SAMPLE_SECONDS) return this.open(sentenceN);
    if (segment.words < MIN_SAMPLE_WORDS || activeSec < MIN_SAMPLE_SECONDS) return null;
    this.open(sentenceN);
    return this.emit(segment.words, activeSec);
  }

  onSpreadChange({ prevSpread, nextSpread, prevSpreadWords, isUser = true }) {
    if (!this.tracking || this.mode === 'scroll') return null;
    const { spreadStartAt, spreadPausedMs } = this;
    this.spreadStartAt = this.now();
    this.spreadPausedMs = 0;
    if (!isUser || nextSpread !== prevSpread + 1 || spreadStartAt === null) return null;
    return this.emit(prevSpreadWords, (this.spreadStartAt - spreadStartAt - spreadPausedMs) / 1000);
  }
}
