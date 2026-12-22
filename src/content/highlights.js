// The reader already splits each sentence at links and emphasis. Keep offsets
// inside those fragments so reflow, wrapping and folds cannot move a highlight.
// A short quotation lets other views show a highlight without the article.
import { markID } from '../shared/highlight-storage.js';
import { icon } from './icons.js';
import { fingerprint, squash } from './text.js';

const colors = ['yellow', 'mint', 'blue', 'pink'];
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

// The words the parts cover, or nothing if any of them no longer fits the
// article. The selection itself also holds folded text and footnote numbers,
// and runs paragraphs together.
function quoteOf(article, parts) {
  const paragraphs = [];
  let block, last;
  for (const { n, frag, start, end, hash } of parts) {
    const sentence = article.byId.get('s' + n);
    const span = sentence?.frags[frag];
    if (!span || checksum(sentence, span) !== hash) return '';
    if (sentence.block !== block) paragraphs.push('');
    else {
      const gap = document.createRange();
      gap.setStartAfter(last);
      gap.setEndBefore(span);
      const between = gap.cloneContents();
      for (const skip of between.querySelectorAll('sup.fn, .pill, .anchor, .s, ul, ol, figure, pre, table')) skip.remove();
      if (/\s/.test(between.textContent) || between.querySelector('br')) paragraphs.push(paragraphs.pop() + ' ');
    }
    paragraphs.push(paragraphs.pop() + span.textContent.slice(start, end));
    block = sentence.block;
    last = span;
  }
  // Don't leave half an emoji at the cut. Swift can't read one back from JSON.
  return paragraphs.map(squash).filter(Boolean).join('\n\n').slice(0, 1000).replace(/[\uD800-\uDBFF]$/, '').trimEnd();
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
  constructor(reader, saved, save) {
    this.reader = reader;
    this.article = reader.article;
    this.items = saved;
    this.save = save;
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
    remove.textContent = 'Remove';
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
    bar.querySelector('.highlight-note span').textContent = this.items[index]?.note ? 'Edit note' : 'Note';
    bar.firstElementChild.textContent = index === null ? 'Highlight' : '';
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
