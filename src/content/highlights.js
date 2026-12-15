// The reader already splits each sentence at links and emphasis. Keep offsets
// inside those fragments so reflow, wrapping and folds cannot move a highlight.
// Only the offsets and checksums are saved, never a copy of the article.
import { icon } from './icons.js';
import { fingerprint } from './text.js';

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
    bar.append(remove);
    reader.root.append(bar);

    // Preserve the selection without cancelling the click WebKit sends
    // after a tap (cancelling pointerdown suppresses that click).
    bar.addEventListener('mousedown', event => event.preventDefault());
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
        if (this.editing !== null) return;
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
      if (this.editing !== null) this.hide();
      else refresh();
    };
    for (const target of [reader.scroller, window]) target.addEventListener('scroll', reposition, { signal, passive: true });
    window.addEventListener('resize', reposition, { signal });
    this.draw();
  }

  show(rect, index = null, link = null) {
    const { bar, reader } = this;
    const touch = reader.insets || matchMedia('(pointer: coarse)').matches;
    const top = (reader.insets?.top ?? 64) + 10;
    const bottom = innerHeight - (reader.insets?.bottom ?? 94) - 10;
    if (rect.bottom < 0 || rect.top > innerHeight) return this.hide();
    this.editing = index;
    this.link = link;
    bar.querySelector('.highlight-link').hidden = !link;
    bar.lastElementChild.hidden = index === null;
    bar.firstElementChild.textContent = index === null ? 'Highlight' : '';
    for (const button of bar.querySelectorAll('[data-color]')) {
      button.setAttribute('aria-pressed', String(button.dataset.color === this.items[index]?.color));
    }
    bar.hidden = false;
    const width = bar.offsetWidth;
    const height = bar.offsetHeight;
    // On touch screens leave the area beside the handles to the system menu.
    const x = touch ? innerWidth / 2 : rect.left + rect.width / 2;
    const above = rect.top - height - 10;
    let y = above >= top ? above : rect.bottom + 10;
    if (touch && index === null) y = rect.top + rect.bottom > top + bottom ? top : bottom - height;
    bar.style.left = Math.max(8, Math.min(innerWidth - width - 8, x - width / 2)) + 'px';
    bar.style.top = Math.max(top, Math.min(bottom - height, y)) + 'px';
  }

  hide() {
    cancelAnimationFrame(this.frame);
    this.editing = null;
    this.range = null;
    this.link = null;
    this.bar.hidden = true;
  }

  dismiss() {
    if (this.bar.hidden) return false;
    this.hide();
    if (selectionRange(this.article.body)) document.getSelection().removeAllRanges();
    return true;
  }

  apply(color = 'yellow') {
    const index = this.editing;
    if (index === null) {
      const range = this.range ?? selectionRange(this.article.body);
      if (!range) return false;
      const parts = selectedParts(this.article, range);
      if (!parts.length) return false;
      const id = Array.from(crypto.getRandomValues(new Uint8Array(16)), byte => byte.toString(16).padStart(2, '0')).join('');
      this.items.push({ id, at: Date.now(), color, parts });
    } else if (color) Object.assign(this.items[index], { color, at: Date.now() });
    else this.items.splice(index, 1);
    this.hide();
    document.getSelection().removeAllRanges();
    this.draw();
    this.save(this.items);
    return true;
  }

  replace(items) {
    if (JSON.stringify(this.items) === JSON.stringify(items)) return;
    this.dismiss();
    this.items = items;
    this.draw();
  }

  draw() {
    const grouped = new Map();
    this.items.forEach(({ color, parts }, index) => {
      for (const part of parts) {
        const sentence = this.article.byId.get('s' + part.n);
        const span = sentence?.frags[part.frag];
        if (!span || checksum(sentence, span) !== part.hash) continue;
        if (!grouped.has(span)) grouped.set(span, []);
        grouped.get(span).push({ ...part, color, index });
      }
    });
    // Leave untouched words alone. The phone can be holding a particular
    // letter in one of them in place during a change of font or lens.
    for (const span of this.painted.keys()) if (!grouped.has(span)) paint(span, []);
    for (const [span, strokes] of grouped) {
      const old = this.painted.get(span);
      if (old?.length === strokes.length && strokes.every((s, i) =>
        s.index === old[i].index && s.color === old[i].color && s.start === old[i].start && s.end === old[i].end)) continue;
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
