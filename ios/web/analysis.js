// Reading an article with ChatGPT on the reader's plan, as the extension does
// (src/content/ai.js): three requests, applied as they stream.
//
// 1. notes: key sentences light up as they're chosen; once the key sentences
//    and the folds are settled, the supercut is ready and the bridges are
//    asked for; section notes appear one by one.
// 2. lists: other groupings and cards, alongside the notes.
// 3. bridges: up to three requests at once, as soon as the folds are known.
//
// The app sends each request to OpenAI with its own copy of the instructions,
// so the reader only supplies the article. Notes are saved with a fingerprint
// of the article's sentences, so opening it again is instant and free.
import { partialParse } from '@anthropic-ai/sdk/_vendor/partial-json-parser/parser.mjs';
import { checkBridges, checkLists, checkNotes, shapeOf } from '../../src/content/notes.js';
import { describe } from '../../src/content/article.js';
import { bridgeRequests } from '../../src/content/supercut.js';
import { INPUTS } from '../../src/shared/prompts.js';
import { ICONS } from '../../src/shared/lucide-icons.js';
import * as native from './native.js';

// The same version as the extension's, so notes keep one shape everywhere.
const VERSION = 1;
const CLOSED_TITLE = /"title"\s*:\s*"(?:[^"\\]|\\.)*"/;
const CLOSED_KEYS = /"keySentences"\s*:\s*\[[^\]]*\]/;
const CLOSED_FOLDS = /"collapseFolds"\s*:\s*\[[^\]]*\]/;

const userFor = (kind, payload) =>
  kind === 'lists' ? INPUTS.lists(payload, Object.keys(ICONS)) : INPUTS[kind](payload);

function safeParse(text) {
  try {
    return partialParse(text);
  } catch {
    return null;
  }
}

export class Analysis {
  constructor(reader) {
    this.reader = reader;
    this.article = reader.article;
    this.shape = shapeOf(this.article);
    this.controller = new AbortController();
    this.saved = null;
  }

  cancel() {
    this.controller.abort();
  }

  get cancelled() {
    return this.controller.signal.aborted;
  }

  // force reads the article again from scratch; approved means the reader
  // asked for this read, so Spine doesn't check with them again.
  async start({ force = false, approved = false } = {}) {
    this.approved = approved;
    const reader = this.reader;
    const article = this.article;
    const saved = force ? null : reader.savedNotes;
    const fresh = saved?.v === VERSION && saved.fingerprint === article.fingerprint ? saved : null;
    this.saved = fresh ?? { v: VERSION, fingerprint: article.fingerprint };
    const access = reader.access;

    if (fresh?.notes) {
      reader.applyNotes(fresh.notes, { settled: true });
      if (fresh.lists) reader.applyLists(fresh.lists);
      if (fresh.bridges) reader.applyBridges(fresh.bridges);
      const asked = new Set(fresh.asked ?? []);
      const missingLists = !fresh.lists && article.lists.length;
      const missingBridges = reader.runs.some(run => !asked.has(run.key));
      if (!missingLists && !missingBridges) {
        reader.setAI('ready', { model: fresh.model, at: fresh.createdAt, cached: true });
        return;
      }
    }

    // Saved notes still read well without the parts that are missing; they
    // wait for ChatGPT until the reader is signed in and has agreed.
    const paused = !approved && (!reader.settings.autoRead || (reader.book && !access.bookMapConsent));
    if (fresh?.notes && (paused || !access.ready || !access.consent)) {
      reader.setAI('ready', { model: fresh.model, at: fresh.createdAt, cached: true });
      return;
    }
    if (reader.book && !fresh?.notes && !force && !approved && article.words < 500) {
      reader.setAI('short');
      return;
    }
    if (paused) {
      reader.setAI('paused');
      return;
    }
    if (!access.ready) {
      reader.setAI('no-key', { force });
      return;
    }
    if (!access.consent) {
      reader.setAI('consent', { force });
      return;
    }
    if (!fresh?.notes && !force && !approved && article.words < reader.settings.minWords) {
      reader.setAI('short');
      return;
    }

    try {
      const jobs = [];
      if (!fresh?.notes) {
        reader.setAI('reading', { progress: 0 });
        jobs.push(this.notes());
      } else if (reader.runs.some(run => !new Set(fresh.asked ?? []).has(run.key))) {
        this.notesDone = true;
        jobs.push(this.bridges());
      }
      if (!fresh?.lists && article.lists.length) jobs.push(this.lists());
      await Promise.all(jobs);
      if (this.cancelled) return;
      this.saved.savedAt = Date.now();
      this.saved.createdAt = this.saved.savedAt;
      this.saved.billing = 'plan';
      this.saved.engine = 'chatgpt';
      this.saved.cost = 0;
      reader.saveNotes(this.saved);
      reader.setAI('ready', { model: this.saved.model, at: this.saved.createdAt });
    } catch (error) {
      if (error.code === 'aborted' || this.cancelled) return;
      console.warn('Spine', error);
      reader.setAI('error', { message: error.message, code: error.code, force });
    }
  }

  saveSoFar() {
    if (this.cancelled || !this.saved.notes) return;
    this.saved.savedAt = Date.now();
    this.reader.saveNotes({ ...this.saved, createdAt: this.saved.savedAt, billing: 'plan', engine: 'chatgpt', cost: 0 });
  }

  ask(kind, payload, onText) {
    return native.ask(kind, userFor(kind, payload), onText, this.controller.signal, this.approved);
  }

  async notes() {
    const reader = this.reader;
    const total = this.article.sentences.length;
    const expected = Math.max(4, total * 0.34);
    let settled = false;
    let titled = false;
    let bridges = null;
    let lastKeys = 0;
    let lastSections = 0;
    let frame = 0;
    const onText = text => {
      if (frame) return;
      frame = setTimeout(() => {
        frame = 0;
        if (this.cancelled) return;
        const partial = safeParse(text);
        if (!titled && this.shape.untitled && CLOSED_TITLE.test(text) && partial?.title) {
          titled = true;
          const checked = checkNotes({ title: partial.title }, this.shape);
          if (checked.title) reader.applyTitle(checked.title);
        }
        const keys = partial?.keySentences ?? [];
        if (keys.length !== lastKeys) {
          lastKeys = keys.length;
          reader.streamKeys(keys);
          reader.setAI('reading', { progress: Math.min(0.85, (keys.length / expected) * 0.85) });
        }
        if (!settled && CLOSED_KEYS.test(text) && CLOSED_FOLDS.test(text)) {
          settled = true;
          const checked = checkNotes({ keySentences: partial.keySentences, collapseFolds: partial.collapseFolds }, this.shape);
          reader.applyNotes(checked, { settled: true, partial: true });
          reader.setAI('reading', { progress: 0.88, phase: 'notes' });
          if (reader.runs.length) bridges = this.bridges();
        }
        const sections = (partial?.sections ?? []).filter(section => section.summary);
        if (sections.length !== lastSections) {
          lastSections = sections.length;
          const checked = checkNotes({ sections }, this.shape);
          for (const [index, summary] of Object.entries(checked.sections)) reader.applySection(Number(index), summary);
        }
      }, 120);
    };
    const description = describe(this.article);
    if (this.article.bookContext) description.bookContext = this.article.bookContext;
    const reply = await this.ask('notes', description, onText);
    clearTimeout(frame);
    if (this.cancelled) return;
    const notes = checkNotes(reply.json, this.shape);
    this.saved.notes = notes;
    this.saved.model = reply.model;
    reader.applyNotes(notes, { settled: true });
    this.notesDone = true;
    // A phone gets interrupted: keep the notes now, so they survive even if
    // the bridges never arrive. The bridges still missing are asked for again.
    this.saveSoFar();
    if (!bridges && reader.runs.length) bridges = this.bridges();
    if (bridges) {
      reader.setAI('bridging', { progress: this.bridgeProgress ?? 0 });
      await bridges;
    }
  }

  async bridges() {
    const asked = new Set(this.saved.asked ?? []);
    const runs = this.reader.runs.filter(run => !asked.has(run.key));
    const requests = bridgeRequests(this.article, runs);
    this.saved.bridges ??= {};
    if (!requests.length) return;
    const parts = Math.min(3, Math.ceil(requests.length / 30));
    const size = Math.ceil(requests.length / parts);
    const chunks = [];
    for (let at = 0; at < requests.length; at += size) chunks.push(requests.slice(at, at + size));
    let done = 0;
    let failed = 0;
    this.bridgeProgress = 0;
    if (this.notesDone) this.reader.setAI('bridging', { progress: 0 });
    await Promise.all(
      chunks.map(async chunk => {
        const payload = {
          title: this.article.meta.title,
          byline: this.article.meta.byline,
          lang: this.article.meta.lang,
          runs: chunk,
        };
        try {
          const reply = await this.ask('bridges', payload, null);
          if (this.cancelled) return;
          const found = checkBridges(reply.json, chunk, this.shape);
          Object.assign(this.saved.bridges, found);
          for (const request of chunk) asked.add(request.key);
          this.saved.asked = [...asked];
          this.reader.applyBridges(found, { fresh: true });
        } catch (error) {
          if (error.code === 'aborted') throw error;
          console.warn('Spine bridges', error);
          failed++;
        }
        this.bridgeProgress = ++done / chunks.length;
        if (this.notesDone && done < chunks.length) this.reader.setAI('bridging', { progress: this.bridgeProgress });
      }),
    );
    if (failed) this.reader.toast('Some bridges couldn’t be written this time. The folds still work.');
  }

  async lists() {
    const description = describe(this.article);
    const payload = {
      title: description.title,
      byline: description.byline,
      lang: description.lang,
      lists: description.lists,
    };
    try {
      const reply = await this.ask('lists', payload, null);
      if (this.cancelled) return;
      const lists = checkLists(reply.json, this.shape, new Set(Object.keys(ICONS)));
      this.saved.lists = lists;
      this.reader.applyLists(lists);
      if (this.saved.notes) this.saveSoFar();
    } catch (error) {
      if (error.code === 'aborted') throw error;
      console.warn('Spine lists', error);
    }
  }
}
