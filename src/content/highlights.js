// The reader already splits each sentence at links and emphasis. Keep offsets
// inside those fragments so reflow, wrapping and folds cannot move a highlight.
// A short quotation lets other views show a highlight without the article.
import { markID } from '../shared/highlight-storage.js';
import { icon } from './icons.js';
import { fingerprint, splitSentences, squash } from './text.js';

const colors = ['yellow', 'mint', 'blue', 'pink'];
// Lucide's trash-2, for a bar with no room for the word.
const trash = '<svg class="icon" viewBox="0 0 24 24" aria-hidden="true" focusable="false"><path d="M3 6h18"/><path d="M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6"/><path d="M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2"/><path d="M10 11v6"/><path d="M14 11v6"/></svg>';
// What a saved highlight keeps of its words, and what a question may take along.
const quoteLimit = 1000;
const askLimit = 6000;
const checksum = (sentence, span) => fingerprint(sentence.text + '\n' + span.textContent);

function selectionRange(body) {
  const tree = body.getRootNode();
  const selection = tree.getSelection?.() ?? document.getSelection();
  if (!selection?.rangeCount) return null;
  let range = selection.getRangeAt(0);
  // Safari reports a collapsed selection at the host even when words are
  // selected inside. Only trust collapsed on the range inside the reader.
  if (tree.host && !body.contains(range.commonAncestorContainer) && selection.getComposedRanges) {
    const [inside] = selection.getComposedRanges({ shadowRoots: [tree] });
    if (!inside || !body.contains(inside.startContainer) || !body.contains(inside.endContainer)) return null;
    range = document.createRange();
    range.setStart(inside.startContainer, inside.startOffset);
    range.setEnd(inside.endContainer, inside.endOffset);
  }
  return body.contains(range.commonAncestorContainer) && !range.collapsed ? range : null;
}

function selectedParts(article, range) {
  const node = range.commonAncestorContainer;
  const parent = node.nodeType === Node.TEXT_NODE ? node.parentElement : node;
  const single = parent.closest('.s');
  const parts = [];
  for (const span of single ? [single] : parent.querySelectorAll('.s')) {
    if (!range.intersectsNode(span) || !span.getClientRects().length) continue;
    if (span.closest('.spine[data-lens="outline"] .foldable:not(.open) .sec-body')) continue;
    const n = Number(span.dataset.s);
    const sentence = article.byId.get('s' + n);
    const frag = Number(span.dataset.frag ?? 0);
    // A regrouped list can change the author's words in its visible copy.
    if (sentence?.frags[frag]?.textContent !== span.textContent) continue;
    const prefix = document.createRange();
    prefix.selectNodeContents(span);
    const offset = (node, at, fallback) => {
      if (!span.contains(node)) return fallback;
      prefix.setEnd(node, at);
      return prefix.toString().length;
    };
    const start = offset(range.startContainer, range.startOffset, 0);
    const end = offset(range.endContainer, range.endOffset, span.textContent.length);
    if (span.textContent.slice(start, end).trim()) {
      parts.push({ n, frag, start, end, hash: checksum(sentence, span) });
    }
  }
  return parts;
}

// The words each part covers, as { n, text, block }, with the space before a
// part in its text. Nothing if any of them no longer fits the article. The
// selection itself also holds folded text and footnote numbers, and runs
// paragraphs together.
function wordsOf(article, parts) {
  const words = [];
  let last;
  for (const { n, frag, start, end, hash } of parts) {
    const sentence = article.byId.get('s' + n);
    const span = sentence?.frags[frag];
    if (!span || checksum(sentence, span) !== hash) return [];
    let space = '';
    if (sentence.block === words.at(-1)?.block) {
      const gap = document.createRange();
      gap.setStartAfter(last);
      gap.setEndBefore(span);
      const between = gap.cloneContents();
      for (const skip of between.querySelectorAll('sup.fn, .pill, .anchor, .s, ul, ol, figure, pre, table')) skip.remove();
      if (/\s/.test(between.textContent) || between.querySelector('br')) space = ' ';
    }
    words.push({ n, text: space + span.textContent.slice(start, end), block: sentence.block });
    last = span;
  }
  return words;
}

// The words as one text, a blank line between paragraphs.
function join(words) {
  const paragraphs = [];
  words.forEach(({ text, block }, i) => {
    if (i && block === words[i - 1].block) paragraphs.push(paragraphs.pop() + text);
    else paragraphs.push(text);
  });
  return paragraphs.map(squash).filter(Boolean).join('\n\n');
}

// Don't leave half an emoji at the cut. Swift can't read one back from JSON.
const cut = (text, limit) => text.slice(0, limit).replace(/[\uD800-\uDBFF]$/, '').trimEnd();

// Cut after a whole word, or anywhere in a script that doesn't space them.
function cutAtWord(text, limit) {
  const kept = cut(text, limit);
  if (/\s/.test(text[kept.length] ?? ' ')) return kept;
  const word = kept.search(/\s\S*$/);
  return word > limit / 2 ? kept.slice(0, word).trimEnd() : kept;
}

const quoteOf = (article, parts) => cut(join(wordsOf(article, parts)), quoteLimit);

// The words to ask about, and the last sentence they reach. Too many end with
// the last sentence that fits; one too long by itself is cut after a word.
function passageOf(article, parts) {
  const words = wordsOf(article, parts);
  const whole = join(words);
  if (whole.length <= askLimit) return { quote: whole, last: words.at(-1)?.n, truncated: false };
  // How many words end each sentence, but for the last.
  const ends = words.flatMap(({ n }, i) => i && n !== words[i - 1].n ? [i] : []);
  let fit = 0;
  for (let low = 0, high = ends.length - 1; low <= high;) {
    const middle = (low + high) >> 1;
    if (join(words.slice(0, ends[middle])).length <= askLimit) {
      fit = ends[middle];
      low = middle + 1;
    } else high = middle - 1;
  }
  const quote = join(words.slice(0, fit));
  const { n } = words[fit];
  // Little fits before a sentence that is too long by itself.
  if (quote.length < askLimit / 2 && join(words.slice(fit).filter(word => word.n === n)).length > askLimit) {
    return { quote: cutAtWord(whole, askLimit), last: n, truncated: true };
  }
  return { quote, last: words[fit - 1].n, truncated: true };
}

// The same for words the article doesn't number, such as a list regrouped
// another way.
function looseText(text, lang) {
  if (text.length <= askLimit) return { quote: text, truncated: false };
  const fits = splitSentences(text, lang).findLast(sentence => sentence.end <= askLimit);
  return { quote: fits ? text.slice(0, fits.end) : cutAtWord(text, askLimit), truncated: true };
}

// Draw only inside the reader's own text spans. Overlapping strokes keep
// their own identity: removing the top one reveals the earlier one.
function paint(span, strokes) {
  const text = span.textContent;
  const cuts = new Set([0, text.length]);
  for (const { start, end } of strokes) {
    cuts.add(start);
    cuts.add(end);
  }
  const nodes = [];
  let from = 0;
  for (const to of [...cuts].sort((a, b) => a - b)) {
    if (!to) continue;
    const stroke = strokes.findLast(part => part.start <= from && part.end >= to);
    const words = text.slice(from, to);
    if (stroke) {
      const mark = document.createElement('mark');
      mark.dataset.highlight = stroke.index;
      mark.dataset.color = stroke.color;
      if (stroke.annotated) mark.classList.add('annotated');
      mark.textContent = words;
      nodes.push(mark);
    } else nodes.push(words);
    from = to;
  }
  span.replaceChildren(...nodes);
}

export class Highlighter {
  // With onAsk, the bar also offers to ask about the words. The phone's app has
  // a chat to take them to; the extension and the web app don't pass it.
  constructor(reader, saved, save, { onAsk } = {}) {
    this.reader = reader;
    this.article = reader.article;
    this.items = saved;
    this.save = save;
    this.onAsk = onAsk;
    this.painted = new Map();
    this.editing = null;
    this.events = new AbortController();
    const { signal } = this.events;
    const bar = document.createElement('div');
    this.bar = bar;
    bar.className = 'highlight-bar';
    bar.hidden = true;
    bar.setAttribute('role', 'group');
    bar.setAttribute('aria-label', 'Highlight text');
    for (const color of colors) {
      const button = document.createElement('button');
      button.type = 'button';
      button.dataset.color = color;
      button.title = 'Highlight in ' + color;
      button.setAttribute('aria-label', button.title);
      button.addEventListener('click', () => this.apply(color));
      bar.append(button);
    }
    if (onAsk) {
      bar.classList.add('asks');
      const line = document.createElement('span');
      line.className = 'highlight-sep';
      line.setAttribute('aria-hidden', 'true');
      bar.append(line);
    }
    const open = document.createElement('button');
    open.type = 'button';
    open.className = 'highlight-link';
    open.title = 'Open link';
    open.setAttribute('aria-label', open.title);
    open.innerHTML = icon('external-link');
    open.addEventListener('click', () => {
      const link = this.link;
      this.hide();
      link?.click();
    });
    bar.append(open);
    const remove = document.createElement('button');
    remove.type = 'button';
    remove.className = 'highlight-remove';
    if (onAsk) {
      remove.innerHTML = trash + '<span>Remove</span>';
      remove.setAttribute('aria-label', 'Remove highlight');
    } else remove.textContent = 'Remove';
    remove.hidden = true;
    remove.addEventListener('click', () => this.apply(null));
    const note = document.createElement('button');
    note.type = 'button';
    note.className = 'highlight-note';
    note.innerHTML = icon('message-circle') + '<span>Note</span>';
    const editor = document.createElement('form');
    editor.className = 'margin-note';
    editor.hidden = true;
    editor.innerHTML = `<textarea aria-label="Margin note" placeholder="Add a margin note…" rows="3" maxlength="4000"></textarea>
      <button type="button">Cancel</button><button type="submit">Save</button>`;
    this.editor = editor;
    const input = editor.querySelector('textarea');
    const commit = () => this.apply(this.items[this.editing]?.color ?? 'yellow', input.value.trim().slice(0, 4000));
    note.addEventListener('click', () => {
      // Focusing the editor clears WebKit's selection. Keep the cloned range.
      input.value = this.items[this.editing]?.note ?? '';
      editor.hidden = false;
      this.place();
      input.focus({ preventScroll: true });
    });
    editor.addEventListener('submit', event => {
      event.preventDefault();
      commit();
    });
    editor.querySelector('button').addEventListener('click', () => this.dismiss());
    editor.addEventListener('keydown', event => {
      event.stopPropagation();
      if (event.isComposing) return;
      if (event.key === 'Escape' || (event.key === 'Enter' && !event.shiftKey && event.target === input)) {
        event.preventDefault();
        if (event.key === 'Escape') this.dismiss();
        else commit();
      }
    });
    if (onAsk) {
      const ask = document.createElement('button');
      ask.type = 'button';
      ask.className = 'highlight-ask';
      ask.innerHTML = icon('sparkles') + '<span>Ask</span>';
      ask.setAttribute('aria-label', 'Ask about this passage');
      ask.addEventListener('click', () => this.ask());
      bar.append(ask);
    }
    bar.append(note, remove, editor);
    this.removeButton = remove;
    reader.root.append(bar);

    // Preserve the selection without cancelling the click WebKit sends
    // after a tap (cancelling pointerdown suppresses that click).
    bar.addEventListener('mousedown', event => {
      if (!editor.contains(event.target)) event.preventDefault();
    });
    bar.addEventListener('click', event => event.stopPropagation());
    reader.root.addEventListener('pointerdown', event => {
      if (!bar.contains(event.target)) this.hide();
    }, { signal });
    this.article.body.addEventListener('click', event => {
      const mark = event.target.closest('mark[data-highlight]');
      if (!mark || selectionRange(this.article.body) || event.metaKey || event.ctrlKey) return;
      event.preventDefault();
      event.stopPropagation();
      this.show(mark.getBoundingClientRect(), Number(mark.dataset.highlight), mark.closest('a[href]'));
    }, { signal });
    const refresh = () => {
      cancelAnimationFrame(this.frame);
      this.frame = requestAnimationFrame(() => {
        if (this.editing !== null || !editor.hidden) return;
        const range = selectionRange(this.article.body);
        if (!range || !range.toString().trim()) return this.hide();
        const node = range.commonAncestorContainer;
        const parent = node.nodeType === Node.TEXT_NODE ? node.parentElement : node;
        if (!parent.closest('.s') && !parent.querySelector('.s')) return this.hide();
        this.range = range.cloneRange();
        this.show(range.getBoundingClientRect());
      });
    };
    document.addEventListener('selectionchange', refresh, { signal });
    const reposition = () => {
      if (bar.hidden) return;
      if (!editor.hidden) this.place();
      else if (this.editing !== null) this.hide();
      else refresh();
    };
    for (const target of [reader.scroller, window]) target.addEventListener('scroll', reposition, { signal, passive: true });
    window.addEventListener('resize', reposition, { signal });
    window.visualViewport?.addEventListener('resize', reposition, { signal });
    this.draw();
    this.fillQuotes();
  }

  // Article highlights made before Spine kept their text.
  fillQuotes() {
    if (this.article.meta.chapterId) return;
    const quotes = {};
    this.items = this.items.map(item => {
      const quote = !item.quote && !item.chapter && quoteOf(this.article, item.parts);
      if (!quote) return item;
      quotes[markID(item)] = quote;
      return { ...item, quote };
    });
    if (Object.keys(quotes).length) this.save(this.items, { action: 'quote', quotes });
  }

  show(rect, index = null, link = null) {
    const { bar } = this;
    this.rect = rect;
    if (rect.bottom < 0 || rect.top > innerHeight) return this.hide();
    this.editing = index;
    this.link = link;
    bar.querySelector('.highlight-link').hidden = !link;
    this.removeButton.hidden = index === null;
    // Beside Ask there is room only for the short names.
    const note = bar.querySelector('.highlight-note');
    const noted = this.items[index]?.note ? 'Edit note' : 'Note';
    note.querySelector('span').textContent = this.onAsk ? 'Note' : noted;
    if (this.onAsk) note.setAttribute('aria-label', noted);
    bar.firstElementChild.textContent = index === null && !this.onAsk ? 'Highlight' : '';
    for (const button of bar.querySelectorAll('[data-color]')) {
      button.setAttribute('aria-pressed', String(button.dataset.color === this.items[index]?.color));
    }
    bar.hidden = false;
    this.place();
  }

  place() {
    const { bar, reader, rect, editing: index } = this;
    const touch = reader.insets || matchMedia('(pointer: coarse)').matches;
    const viewport = window.visualViewport;
    const top = (viewport?.offsetTop ?? 0) + (reader.insets?.top ?? 64) + 10;
    const bottom = (viewport ? viewport.height + viewport.offsetTop : innerHeight) - (reader.insets?.bottom ?? 94) - 10;
    // Keep the entire palette on the selected leaf, clear of the hinge and rail.
    let left = (reader.insets?.left ?? 0) + 8;
    let right = innerWidth - (reader.insets?.right ?? 0) - 8;
    if (reader.isSpread?.() && reader.pagesPerSpread === 2) {
      const middle = (left + right) / 2;
      if (rect.left < middle) right = middle - reader.spreadPad;
      else left = middle + reader.spreadPad;
    }
    bar.style.maxWidth = right - left + 'px';
    // Colours above, what to do with them below, where one row won't fit.
    bar.classList.remove('stacked');
    if (this.onAsk && this.editor.hidden && bar.scrollWidth > bar.clientWidth) bar.classList.add('stacked');
    const width = bar.offsetWidth;
    const height = bar.offsetHeight;
    // On touch screens leave the area beside the handles to the system menu.
    const x = touch ? (left + right) / 2 : rect.left + rect.width / 2;
    const above = rect.top - height - 10;
    let y = above >= top ? above : rect.bottom + 10;
    if (touch && index === null) y = rect.top + rect.bottom > top + bottom ? top : bottom - height;
    bar.style.left = Math.max(left, Math.min(right - width, x - width / 2)) + 'px';
    bar.style.top = Math.max(top, Math.min(bottom - height, y)) + 'px';
  }

  hide() {
    cancelAnimationFrame(this.frame);
    this.editing = null;
    this.range = null;
    this.link = null;
    this.editor.querySelector('textarea').blur();
    this.bar.hidden = true;
    this.editor.hidden = true;
  }

  dismiss() {
    if (this.bar.hidden) return false;
    this.hide();
    if (selectionRange(this.article.body)) document.getSelection().removeAllRanges();
    return true;
  }

  // Takes the selected words, or the highlight tapped, to the chat. Nothing is
  // marked: a question isn't a highlight.
  ask() {
    const item = this.items[this.editing];
    const range = item ? null : this.range ?? selectionRange(this.article.body);
    if (!this.onAsk || (!item && !range)) return false;
    const parts = item ? item.parts ?? [] : selectedParts(this.article, range);
    let { quote, last, truncated } = passageOf(this.article, parts);
    // The article changed under a highlight: what it kept of its words, which
    // may have been cut a space or half an emoji short of the limit.
    if (!quote && item?.quote) ({ quote } = item), truncated = quote.length >= quoteLimit - 3;
    if (!quote && range) ({ quote, truncated } = looseText(squash(range.toString()), this.article.meta.lang));
    this.dismiss();
    if (!quote) return false;
    const numbers = parts.map(part => part.n);
    this.onAsk({
      quote,
      truncated,
      firstSentence: numbers.length ? Math.min(...numbers) : null,
      lastSentence: last ?? (numbers.length ? Math.max(...numbers) : null),
      chapterId: item?.chapter ?? this.article.meta.chapterId ?? null,
      highlightId: item ? markID(item) : null,
      note: item?.note ?? null,
    });
    return true;
  }

  apply(color = 'yellow', note) {
    const index = this.editing;
    let delta;
    if (index === null) {
      const range = this.range ?? selectionRange(this.article.body);
      if (!range) return false;
      const parts = selectedParts(this.article, range);
      if (!parts.length) return false;
      const id = Array.from(crypto.getRandomValues(new Uint8Array(16)), byte => byte.toString(16).padStart(2, '0')).join('');
      const quote = quoteOf(this.article, parts);
      const chapter = this.article.meta.chapterId;
      this.items.push({ id, at: Date.now(), color, parts, ...(chapter && { chapter }), ...(quote && { quote }), ...(note && { note }) });
      delta = { action: 'upsert', item: this.items.at(-1) };
    } else if (color) {
      const item = { ...this.items[index], id: markID(this.items[index]) };
      this.items[index] = item;
      delta = { action: 'upsert', item };
      Object.assign(item, { color, at: Math.max(Date.now(), (item.at ?? 0) + 1) });
      if (note) item.note = note;
      else if (note === '') delete item.note;
    } else {
      delta = { action: 'remove', id: markID(this.items[index]) };
      this.items.splice(index, 1);
    }
    this.hide();
    document.getSelection().removeAllRanges();
    this.draw();
    this.save(this.items, delta);
    return true;
  }

  replace(items) {
    if (JSON.stringify(this.items) === JSON.stringify(items)) return;
    // A mark in another chapter can shift the index under an open editor.
    const editing = this.items[this.editing];
    const index = editing ? items.findIndex(item => markID(item) === markID(editing)) : -1;
    if (index >= 0) this.editing = index;
    else if (editing) this.dismiss();
    this.items = items;
    this.draw();
    this.fillQuotes();
  }

  draw() {
    const grouped = new Map();
    this.items.forEach(({ color, parts, note, chapter }, index) => {
      if (chapter && chapter !== this.article.meta.chapterId) return;
      for (const part of parts) {
        const sentence = this.article.byId.get('s' + part.n);
        const span = sentence?.frags[part.frag];
        if (!span || checksum(sentence, span) !== part.hash) continue;
        if (!grouped.has(span)) grouped.set(span, []);
        grouped.get(span).push({ ...part, color, index, annotated: Boolean(note) });
      }
    });
    // Leave untouched words alone. The phone can be holding a particular
    // letter in one of them in place during a change of font or lens.
    for (const span of this.painted.keys()) if (!grouped.has(span)) paint(span, []);
    for (const [span, strokes] of grouped) {
      const old = this.painted.get(span);
      if (old?.length === strokes.length && strokes.every((s, i) =>
        s.index === old[i].index && s.annotated === old[i].annotated && s.color === old[i].color && s.start === old[i].start && s.end === old[i].end)) continue;
      paint(span, strokes);
    }
    if (this.painted.size || grouped.size) this.article.root.dispatchEvent(new CustomEvent('spine:marks'));
    this.painted = grouped;
  }

  stop() {
    this.hide();
    this.events.abort();
    this.bar.remove();
  }
}
