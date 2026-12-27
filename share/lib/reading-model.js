// Synced blocks are already rebuilt HTML. Mirror the reader's text rules here
// so standalone deployments can anchor marks without a browser or a DOM.
import { squash, wordCount } from './article-text.js';
import { IntakeError } from './intake-blocks.js';

const segmenters = new Map();
function segmenterFor(lang) {
  const key = lang || 'en';
  if (!segmenters.has(key)) {
    let segmenter;
    try {
      segmenter = new Intl.Segmenter(key, { granularity: 'sentence' });
    } catch {
      segmenter = new Intl.Segmenter('en', { granularity: 'sentence' });
    }
    segmenters.set(key, segmenter);
  }
  return segmenters.get(key);
}

const count = (text, pattern) => text.match(pattern)?.length ?? 0;
const unclosedQuote = text => count(text, /[“«]/g) > count(text, /[”»]/g);
// Abbreviations a sentence can't end on when the next word is capitalized:
// initials ("Iain M. Banks", "U.S."), titles, and Latin shorthands.
const ABBREVIATION = /(?:^|[\s(“"'.])(?:\p{Lu}|Mr|Mrs|Ms|Dr|Prof|St|Jr|Sr|vs|e\.g|i\.e|cf|Fig|approx)\.$/u;
// A list marker on its own, like "1." or "(b)", belongs to the sentence after it.
const MARKER = /^\(?(?:\d{1,3}|[A-Za-z]|[ivxIVX]{2,4})[.)]$/;

// Sentence ranges in a block's text: { start, end, text }, with whitespace
// trimmed from each range and runs of whitespace in text as single spaces. A
// fragment with no letters or digits joins the sentence before it, and so does
// the rest of a sentence the splitter broke too early: after an initial or a
// title, before a lowercase word, or inside a quotation.
export function splitSentences(text, lang) {
  const sentences = [];
  let carry = null;
  for (const { segment, index } of segmenterFor(lang).segment(text)) {
    const body = segment.trim();
    if (!body) continue;
    let start = index + segment.length - segment.trimStart().length;
    const end = start + body.length;
    if (MARKER.test(body)) {
      carry ??= start;
      continue;
    }
    if (carry !== null) {
      start = carry;
      carry = null;
    }
    const previous = sentences.at(-1);
    if (
      previous &&
      (!/[\p{L}\p{N}]/u.test(body) ||
        /^\p{Ll}/u.test(body) ||
        unclosedQuote(previous.text) ||
        ABBREVIATION.test(previous.text))
    ) {
      previous.end = end;
      previous.text = squash(text.slice(previous.start, end));
    } else sentences.push({ start, end, text: squash(text.slice(start, end)) });
  }
  if (carry !== null) {
    const previous = sentences.at(-1);
    if (previous) {
      previous.end = text.trimEnd().length;
      previous.text = squash(text.slice(previous.start, previous.end));
    } else {
      const end = text.trimEnd().length;
      sentences.push({ start: carry, end, text: squash(text.slice(carry, end)) });
    }
  }
  return sentences;
}

// Splits sentences so that one ends exactly at `at` (a bold lead-in's end),
// and returns the index of the first sentence after it.
export function breakAt(sentences, text, at) {
  for (let i = 0; i < sentences.length; i++) {
    const sentence = sentences[i];
    if (at <= sentence.start) return i;
    if (at >= sentence.end) continue;
    const rest = text.slice(at, sentence.end);
    const restStart = at + rest.length - rest.trimStart().length;
    if (!/[\p{L}\p{N}]/u.test(rest)) return i + 1;
    const head = { start: sentence.start, end: at, text: squash(text.slice(sentence.start, at)) };
    const tail = { start: restStart, end: sentence.end, text: squash(text.slice(restStart, sentence.end)) };
    sentences.splice(i, 1, head, tail);
    return i + 1;
  }
  return sentences.length;
}

// FNV-1a, enough to tell whether stored notes belong to this text.
export function fingerprint(text) {
  let hash = 0x811c9dc5;
  for (let i = 0; i < text.length; i++) {
    hash ^= text.charCodeAt(i);
    hash = Math.imul(hash, 0x01000193);
  }
  return (hash >>> 0).toString(16).padStart(8, '0');
}

const BACK_MATTER = new RegExp(
  `^(${[
    'foot ?notes?', 'end ?notes?', 'notes', 'references', 'sources', 'bibliography', 'citations', 'works cited',
    'further reading', 'see also', 'external links', 'acknowledg(e)?ments', 'notes and references',
    // French, Spanish, German, Italian
    'notes et références', 'références', 'voir aussi', 'bibliographie', 'liens externes', 'articles connexes',
    'referencias', 'véase también', 'enlaces externos', 'bibliografía', 'notas',
    'einzelnachweise', 'literatur', 'weblinks', 'siehe auch', 'anmerkungen',
    'note', 'bibliografia', 'voci correlate', 'collegamenti esterni',
  ].join('|')})$`,
  'i',
);

// Decode after tokenization so escaped markup stays text. Numeric references
// in the C1 range use HTML's Windows-1252 replacements.
const c1 = '€\x81‚ƒ„…†‡ˆ‰Š‹Œ\x8dŽ\x8f\x90‘’“”•–—˜™š›œ\x9džŸ';
function decode(text) {
  return text.replace(/&(#x[\da-f]+|#\d+|[a-z][a-z0-9]*);/gi, (original, name) => {
    if (name[0] !== '#') return entities.get(name) ?? original;
    const n = Number(name.slice(1).replace(/^x/i, '0x'));
    if (n >= 128 && n < 160) return c1[n - 128];
    return n > 0 && n <= 0x10ffff && !(n >= 0xd800 && n <= 0xdfff) ? String.fromCodePoint(n) : '�';
  });
}

// Each serialized block may itself contain several siblings (iOS). Keep
// adjacent text nodes separate even when the comment between them disappears.
function parseBlock(html) {
  const root = { children: [] };
  const stack = [root];
  const tokens = /<!--[\s\S]*?-->|<![^>]*>|<(\/?)([a-z][\w:-]*)(?=[\s/>])((?:[^"'<>]|"[^"]*"|'[^']*')*)>|[^<]+|</gi;
  for (const [raw, close, name, attrs] of html.replace(/\r\n?/g, '\n').matchAll(tokens)) {
    if (!name) {
      if (stack.length > 1) {
        if (raw.startsWith('<!--')) stack.at(-1).children.push({ comment: true, data: '' });
        else if (!raw.startsWith('<!')) stack.at(-1).children.push({ data: decode(raw) });
      }
      continue;
    }
    const tag = name.toLowerCase();
    if (close) {
      const i = stack.findLastIndex(node => node.tag === tag);
      if (i > 0) stack.length = i;
      continue;
    }
    if (stack.at(-1).tag === 'p' && /^(p|h[1-6]|ul|ol|figure|pre|div|table|blockquote|hr)$/.test(tag)) stack.pop();
    const node = { tag, children: [], attrs: Object.create(null) };
    for (const [, key, a, b, c] of attrs.matchAll(/([^\s"'<>/=]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>]+))/g)) {
      node.attrs[key.toLowerCase()] ??= decode(a ?? b ?? c);
    }
    stack.at(-1).children.push(node);
    if (!/^(img|br|hr|source|track|wbr|col|input|meta|link)$/.test(tag) && !/\/\s*$/.test(attrs)) stack.push(node);
    if (stack.length > 150) throw new IntakeError('Document nesting is too deep.');
  }
  return root.children;
}

const content = node => node.data ?? node.children.map(content).join('');
const skip = ({ tag, attrs }) => /^(ul|ol|figure|pre|table)$/.test(tag) ||
  (attrs.class ?? '').split(/\s+/).some(c => c === 'anchor' || c === 'pill' || tag === 'sup' && c === 'fn');

function textOf(block) {
  let text = '', line = 0;
  const nodes = [];
  function visit(node, top) {
    if (node.comment) return;
    if (node.data !== undefined) {
      nodes.push({ node, top, line, start: text.length });
      text += node.data;
    } else if (!skip(node)) {
      if (node.tag === 'br') line++;
      for (const child of node.children) visit(child, top);
    }
  }
  for (const child of block.children) visit(child, child);
  return { text, nodes };
}

function leadEnd(block, text, nodes) {
  const first = block.children.find(child => child.tag || child.comment || child.data.trim());
  if (first?.tag !== 'strong') return null;
  const last = nodes.findLast(entry => entry.top === first);
  const lead = squash(content(first));
  if (!last || lead.length > 100 || wordCount(lead) > 12) return null;
  let end = last.start + last.node.data.length;
  if (/[.:—–-]/.test(text[end] ?? '')) end++;
  return wordCount(text.slice(end)) >= 2 ? end : null;
}

function numberBlock(block, sentences, lang, top) {
  const { text, nodes } = textOf(block);
  if (!squash(text)) return;
  const parts = splitSentences(text, lang);
  const end = leadEnd(block, text, nodes);
  const leads = end ? breakAt(parts, text, end) : 0;
  let cursor = 0, previous;
  for (const [index, part] of parts.entries()) {
    const n = sentences.length + 1;
    const frags = [];
    while (cursor < nodes.length && nodes[cursor].start < part.end) {
      const { node, start, line } = nodes[cursor];
      const from = Math.max(0, part.start - start);
      const to = Math.min(node.data.length, part.end - start);
      const piece = node.data.slice(from, to);
      if (piece.trim()) {
        // A whitespace-only node is not wrapped. Remember its gap for
        // matching selections across inline tags and sentence boundaries.
        const gap = !previous ? '\n\n' : previous.line !== line || previous.end < start + from ? ' ' : '';
        frags.push({ frag: frags.length, text: piece, hash: fingerprint(part.text + '\n' + piece), gap });
        previous = { line, end: start + to };
        node.n = n;
      }
      if (start + node.data.length > part.end) break;
      cursor++;
    }
    sentences.push({ n, id: 's' + n, text: part.text, words: wordCount(part.text), lead: index < leads, top, frags });
  }
}

function plain(node) {
  if (node.data !== undefined) return node.data;
  if (/^(svg|script|style)$/.test(node.tag)) return '';
  return node.children.map(plain).join('') + (/^(p|li|br|td|th|tr|figcaption|h[1-6])$/.test(node.tag) ? ' ' : '');
}

function imageOf(node, figure, section, index, nearSentence) {
  const src = node.attrs.src ?? '';
  const match = /^data:(image\/(?:png|jpe?g|gif|webp));base64,([a-z\d+/\s]+=*)$/i.exec(src);
  const title = node.children.find(child => child.tag === 'title');
  const caption = figure?.children.find(child => child.tag === 'figcaption');
  return {
    index, src, isDataUrl: /^data:/i.test(src),
    dataUrlParsed: match ? { mimeType: match[1].toLowerCase(), data: match[2].replace(/\s/g, '') } : null,
    alt: node.attrs.alt || node.attrs['aria-label'] || (title ? squash(content(title)) : ''),
    caption: caption ? squash(content(caption)) : '',
    sec: section.index, heading: section.heading, nearSentence,
  };
}

// Optional AI chapters split an unheaded article at top-level blocks, just
// as applyChapters does in the reader. They never affect sentence numbers.
export function parseArticleModel(snapshot, { chapters = [] } = {}) {
  const blocks = (Array.isArray(snapshot) ? snapshot : snapshot.blocks ?? [snapshot.html]).flatMap(parseBlock);
  const sentences = [], sections = [], images = [];
  const headings = new Map();
  let back = false;
  function number(node, top) {
    if (!node.tag || /^(figure|figcaption|table|svg|script|style)$/.test(node.tag)) return;
    if (node.tag === 'p' || node.tag === 'li') numberBlock(node, sentences, snapshot.meta?.lang ?? snapshot.lang, top);
    for (const child of node.children) number(child, top);
  }
  for (const [top, block] of blocks.entries()) {
    if (block.tag === 'h2') {
      const heading = squash(content(block));
      headings.set(top, { heading });
      back = BACK_MATTER.test(heading);
    } else if (!back) number(block, top);
  }
  if (chapters.length && ![...headings.values()].some(h => !BACK_MATTER.test(h.heading))) {
    const starts = chapters.map(ch => sentences[Number(String(ch.start).replace(/^s/, '')) - 1]?.top);
    if (starts.every((at, i) => at != null && (!i || at > starts[i - 1]))) {
      chapters.forEach(({ title, summary }, i) => headings.set(i ? starts[i] : 0, { heading: title, summary, synthetic: true }));
    }
  }

  let section, before = null, cursor = 0;
  function scan(node, figure) {
    if (!node.tag) {
      if (node.n) before = node.n;
      return;
    }
    if (node.tag === 'figure') figure = node;
    if (node.tag === 'img' || node.tag === 'svg' && figure) {
      images.push(imageOf(node, figure, section, images.length, before ?? sentences[0]?.n ?? null));
      return;
    }
    for (const child of node.children) scan(child, figure);
  }
  for (const [top, block] of blocks.entries()) {
    const title = headings.get(top);
    if (!section || title) {
      section = {
        index: sections.length, heading: 'Opening', ...title, hasHeading: !!title,
        back: !title?.synthetic && BACK_MATTER.test(title?.heading ?? ''),
        words: 0, firstSentence: null, lastSentence: null, text: '',
      };
      sections.push(section);
    }
    scan(block);
    if (block.tag === 'h2') continue;
    const text = block.tag === 'pre' ? content(block).trim() : squash(plain(block));
    if (text) section.text += (section.text ? '\n\n' : '') + text;
    while (sentences[cursor]?.top === top) {
      const sentence = sentences[cursor++];
      sentence.sec = section.index;
      section.words += sentence.words;
      section.firstSentence ??= sentence.n;
      section.lastSentence = sentence.n;
    }
  }
  const words = sections.reduce((sum, s) => sum + s.words, 0) || snapshot.words || 0;
  const fullText = sections.flatMap(s => [s.hasHeading && s.heading, s.text]).filter(Boolean).join('\n\n');
  return { sections, sentences, images, words, fullText };
}

const fold = text => text.replace(/[“”„«»]/g, '"').replace(/[‘’‚]/g, "'").replace(/[‐‑‒–—―−]/g, '-');

// Keep offsets in the *original* UTF-16 text. Only whitespace collapse
// changes lengths. Record one adjustment per run, not a map per character.
function locate(raw, quote, spans, near) {
  const adjustments = [];
  let removed = 0;
  const text = fold(raw).replace(/\s+/g, (gap, at) => {
    if (gap.length > 1) {
      const start = at - removed;
      removed += gap.length - 1;
      adjustments.push({ start, removed });
    }
    return ' ';
  });
  // Keep case-insensitive fallback one-to-one even for letters whose
  // lowercase spelling expands into several code points.
  const lower = value => value.replace(/\p{Lu}/gu, c => c.toLowerCase().length === c.length ? c.toLowerCase() : c);
  let correction = 0, cursor = 0, best;
  const find = (needle, insensitive = false) => {
    if (!needle) return;
    const haystack = insensitive ? lower(text) : text;
    if (insensitive) needle = lower(needle);
    for (let at = haystack.indexOf(needle); at !== -1; at = haystack.indexOf(needle, at + 1)) {
      while (correction < adjustments.length && adjustments[correction].start < at) correction++;
      const start = at + (adjustments[correction - 1]?.removed ?? 0);
      while (spans[cursor].end <= start) cursor++;
      const distance = Math.abs(spans[cursor].n - near);
      if (!best || distance < best.distance) best = { start, at, distance, length: needle.length };
      if (!near || distance === 0) break;
    }
  };
  const wanted = fold(squash(quote));
  find(wanted);
  if (!best) find(wanted.replace(/^(?:["']|…|\.{3})|(?:["']|…|\.{3})$/g, '').trim(), true);
  if (!best) throw new IntakeError('Passage not found. Copy exact words from spine_get_section or use sentence_start and sentence_end.');
  const end = best.at + best.length;
  return { start: best.start, end: end + (adjustments.findLast(a => a.start < end)?.removed ?? 0) };
}

export function anchorPassage(model, { quote, sentenceStart, sentenceEnd = sentenceStart, nearSentence } = {}) {
  if (quote == null) {
    if (!Number.isInteger(sentenceStart) || !Number.isInteger(sentenceEnd) || sentenceStart < 1 ||
        sentenceEnd < sentenceStart || sentenceEnd > model.sentences.length) {
      throw new IntakeError('Supply an exact quote or valid sentence numbers from spine_get_section.');
    }
  } else if (!squash(quote)) throw new IntakeError('Supply a non-empty quote.');
  const source = quote == null ? model.sentences.slice(sentenceStart - 1, sentenceEnd) : model.sentences;
  let raw = '';
  const spans = [];
  for (const { n, frags } of source) {
    for (const { frag, hash, text, gap } of frags) {
      if (raw) raw += gap;
      const start = raw.length;
      raw += text;
      spans.push({ n, frag, hash, start, end: raw.length });
    }
  }
  const range = quote == null ? { start: 0, end: raw.length } : locate(raw, quote, spans, nearSentence ?? sentenceStart);
  const parts = [];
  for (const span of spans) {
    const from = Math.max(span.start, range.start), to = Math.min(span.end, range.end);
    if (from < to && raw.slice(from, to).trim()) {
      parts.push({ n: span.n, frag: span.frag, start: from - span.start, end: to - span.start, hash: span.hash });
    }
  }
  if (!parts.length) throw new IntakeError('This selection has no highlightable text.');
  const selected = squash(raw.slice(range.start, range.end)).slice(0, 1000).replace(/[\uD800-\uDBFF]$/, '').trimEnd();
  return { parts, quote: selected, firstSentence: parts[0].n, lastSentence: parts.at(-1).n };
}

// HTML named character references, generated from Python's html.entities.html5.
// Each row maps a code point (or pair) to its semicolon-terminated aliases.
// Storing code points keeps invisible characters out of the source.
const entities = new Map();
for (const row of `
9:Tab 10:NewLine 33:excl 34:QUOT,quot 35:num 36:dollar 37:percnt 38:AMP,amp 39:apos 40:lpar 41:rpar 42:ast,midast 43:plus
44:comma 46:period 47:sol 58:colon 59:semi 60:LT,lt 60.8402:nvlt 61:equals 61.8421:bne 62:GT,gt 62.8402:nvgt 63:quest
64:commat 91:lbrack,lsqb 92:bsol 93:rbrack,rsqb 94:Hat 95:lowbar,UnderBar 96:DiacriticalGrave,grave 102.106:fjlig
123:lbrace,lcub 124:verbar,vert,VerticalLine 125:rbrace,rcub 160:nbsp,NonBreakingSpace 161:iexcl 162:cent 163:pound
164:curren 165:yen 166:brvbar 167:sect 168:die,Dot,DoubleDot,uml 169:COPY,copy 170:ordf 171:laquo 172:not 173:shy
174:circledR,REG,reg 175:macr,strns 176:deg 177:PlusMinus,plusmn,pm 178:sup2 179:sup3 180:acute,DiacriticalAcute 181:micro
182:para 183:CenterDot,centerdot,middot 184:cedil,Cedilla 185:sup1 186:ordm 187:raquo 188:frac14 189:frac12,half 190:frac34
191:iquest 192:Agrave 193:Aacute 194:Acirc 195:Atilde 196:Auml 197:angst,Aring 198:AElig 199:Ccedil 200:Egrave 201:Eacute
202:Ecirc 203:Euml 204:Igrave 205:Iacute 206:Icirc 207:Iuml 208:ETH 209:Ntilde 210:Ograve 211:Oacute 212:Ocirc 213:Otilde
214:Ouml 215:times 216:Oslash 217:Ugrave 218:Uacute 219:Ucirc 220:Uuml 221:Yacute 222:THORN 223:szlig 224:agrave 225:aacute
226:acirc 227:atilde 228:auml 229:aring 230:aelig 231:ccedil 232:egrave 233:eacute 234:ecirc 235:euml 236:igrave 237:iacute
238:icirc 239:iuml 240:eth 241:ntilde 242:ograve 243:oacute 244:ocirc 245:otilde 246:ouml 247:div,divide 248:oslash
249:ugrave 250:uacute 251:ucirc 252:uuml 253:yacute 254:thorn 255:yuml 256:Amacr 257:amacr 258:Abreve 259:abreve 260:Aogon
261:aogon 262:Cacute 263:cacute 264:Ccirc 265:ccirc 266:Cdot 267:cdot 268:Ccaron 269:ccaron 270:Dcaron 271:dcaron 272:Dstrok
273:dstrok 274:Emacr 275:emacr 278:Edot 279:edot 280:Eogon 281:eogon 282:Ecaron 283:ecaron 284:Gcirc 285:gcirc 286:Gbreve
287:gbreve 288:Gdot 289:gdot 290:Gcedil 292:Hcirc 293:hcirc 294:Hstrok 295:hstrok 296:Itilde 297:itilde 298:Imacr 299:imacr
302:Iogon 303:iogon 304:Idot 305:imath,inodot 306:IJlig 307:ijlig 308:Jcirc 309:jcirc 310:Kcedil 311:kcedil 312:kgreen
313:Lacute 314:lacute 315:Lcedil 316:lcedil 317:Lcaron 318:lcaron 319:Lmidot 320:lmidot 321:Lstrok 322:lstrok 323:Nacute
324:nacute 325:Ncedil 326:ncedil 327:Ncaron 328:ncaron 329:napos 330:ENG 331:eng 332:Omacr 333:omacr 336:Odblac 337:odblac
338:OElig 339:oelig 340:Racute 341:racute 342:Rcedil 343:rcedil 344:Rcaron 345:rcaron 346:Sacute 347:sacute 348:Scirc
349:scirc 350:Scedil 351:scedil 352:Scaron 353:scaron 354:Tcedil 355:tcedil 356:Tcaron 357:tcaron 358:Tstrok 359:tstrok
360:Utilde 361:utilde 362:Umacr 363:umacr 364:Ubreve 365:ubreve 366:Uring 367:uring 368:Udblac 369:udblac 370:Uogon 371:uogon
372:Wcirc 373:wcirc 374:Ycirc 375:ycirc 376:Yuml 377:Zacute 378:zacute 379:Zdot 380:zdot 381:Zcaron 382:zcaron 402:fnof
437:imped 501:gacute 567:jmath 710:circ 711:caron,Hacek 728:Breve,breve 729:DiacriticalDot,dot 730:ring 731:ogon
732:DiacriticalTilde,tilde 733:dblac,DiacriticalDoubleAcute 785:DownBreve 913:Alpha 914:Beta 915:Gamma 916:Delta 917:Epsilon
918:Zeta 919:Eta 920:Theta 921:Iota 922:Kappa 923:Lambda 924:Mu 925:Nu 926:Xi 927:Omicron 928:Pi 929:Rho 931:Sigma 932:Tau
933:Upsilon 934:Phi 935:Chi 936:Psi 937:ohm,Omega 945:alpha 946:beta 947:gamma 948:delta 949:epsi,epsilon 950:zeta 951:eta
952:theta 953:iota 954:kappa 955:lambda 956:mu 957:nu 958:xi 959:omicron 960:pi 961:rho 962:sigmaf,sigmav,varsigma 963:sigma
964:tau 965:upsi,upsilon 966:phi 967:chi 968:psi 969:omega 977:thetasym,thetav,vartheta 978:Upsi,upsih
981:phiv,straightphi,varphi 982:piv,varpi 988:Gammad 989:digamma,gammad 1008:kappav,varkappa 1009:rhov,varrho
1013:epsiv,straightepsilon,varepsilon 1014:backepsilon,bepsi 1025:IOcy 1026:DJcy 1027:GJcy 1028:Jukcy 1029:DScy 1030:Iukcy
1031:YIcy 1032:Jsercy 1033:LJcy 1034:NJcy 1035:TSHcy 1036:KJcy 1038:Ubrcy 1039:DZcy 1040:Acy 1041:Bcy 1042:Vcy 1043:Gcy
1044:Dcy 1045:IEcy 1046:ZHcy 1047:Zcy 1048:Icy 1049:Jcy 1050:Kcy 1051:Lcy 1052:Mcy 1053:Ncy 1054:Ocy 1055:Pcy 1056:Rcy
1057:Scy 1058:Tcy 1059:Ucy 1060:Fcy 1061:KHcy 1062:TScy 1063:CHcy 1064:SHcy 1065:SHCHcy 1066:HARDcy 1067:Ycy 1068:SOFTcy
1069:Ecy 1070:YUcy 1071:YAcy 1072:acy 1073:bcy 1074:vcy 1075:gcy 1076:dcy 1077:iecy 1078:zhcy 1079:zcy 1080:icy 1081:jcy
1082:kcy 1083:lcy 1084:mcy 1085:ncy 1086:ocy 1087:pcy 1088:rcy 1089:scy 1090:tcy 1091:ucy 1092:fcy 1093:khcy 1094:tscy
1095:chcy 1096:shcy 1097:shchcy 1098:hardcy 1099:ycy 1100:softcy 1101:ecy 1102:yucy 1103:yacy 1105:iocy 1106:djcy 1107:gjcy
1108:jukcy 1109:dscy 1110:iukcy 1111:yicy 1112:jsercy 1113:ljcy 1114:njcy 1115:tshcy 1116:kjcy 1118:ubrcy 1119:dzcy 8194:ensp
8195:emsp 8196:emsp13 8197:emsp14 8199:numsp 8200:puncsp 8201:thinsp,ThinSpace 8202:hairsp,VeryThinSpace
8203:NegativeMediumSpace,NegativeThickSpace,NegativeThinSpace,NegativeVeryThinSpace,ZeroWidthSpace 8204:zwnj 8205:zwj
8206:lrm 8207:rlm 8208:dash,hyphen 8211:ndash 8212:mdash 8213:horbar 8214:Verbar,Vert 8216:lsquo,OpenCurlyQuote
8217:CloseCurlyQuote,rsquo,rsquor 8218:lsquor,sbquo 8220:ldquo,OpenCurlyDoubleQuote 8221:CloseCurlyDoubleQuote,rdquo,rdquor
8222:bdquo,ldquor 8224:dagger 8225:Dagger,ddagger 8226:bull,bullet 8229:nldr 8230:hellip,mldr 8240:permil 8241:pertenk
8242:prime 8243:Prime 8244:tprime 8245:backprime,bprime 8249:lsaquo 8250:rsaquo 8254:oline,OverBar 8257:caret 8259:hybull
8260:frasl 8271:bsemi 8279:qprime 8287:MediumSpace 8287.8202:ThickSpace 8288:NoBreak 8289:af,ApplyFunction
8290:InvisibleTimes,it 8291:ic,InvisibleComma 8364:euro 8411:tdot,TripleDot 8412:DotDot 8450:complexes,Copf 8453:incare
8458:gscr 8459:hamilt,HilbertSpace,Hscr 8460:Hfr,Poincareplane 8461:Hopf,quaternions 8462:planckh
8463:hbar,hslash,planck,plankv 8464:imagline,Iscr 8465:Ifr,Im,image,imagpart 8466:lagran,Laplacetrf,Lscr 8467:ell
8469:naturals,Nopf 8470:numero 8471:copysr 8472:weierp,wp 8473:Popf,primes 8474:Qopf,rationals 8475:realine,Rscr
8476:Re,real,realpart,Rfr 8477:reals,Ropf 8478:rx 8482:TRADE,trade 8484:integers,Zopf 8487:mho 8488:zeetrf,Zfr 8489:iiota
8492:bernou,Bernoullis,Bscr 8493:Cayleys,Cfr 8495:escr 8496:Escr,expectation 8497:Fouriertrf,Fscr 8499:Mellintrf,Mscr,phmmat
8500:order,orderof,oscr 8501:alefsym,aleph 8502:beth 8503:gimel 8504:daleth 8517:CapitalDifferentialD,DD
8518:dd,DifferentialD 8519:ee,ExponentialE,exponentiale 8520:ii,ImaginaryI 8531:frac13 8532:frac23 8533:frac15 8534:frac25
8535:frac35 8536:frac45 8537:frac16 8538:frac56 8539:frac18 8540:frac38 8541:frac58 8542:frac78
8592:larr,LeftArrow,leftarrow,ShortLeftArrow,slarr 8593:ShortUpArrow,uarr,UpArrow,uparrow
8594:rarr,RightArrow,rightarrow,ShortRightArrow,srarr 8595:darr,DownArrow,downarrow,ShortDownArrow
8596:harr,LeftRightArrow,leftrightarrow 8597:UpDownArrow,updownarrow,varr 8598:nwarr,nwarrow,UpperLeftArrow
8599:nearr,nearrow,UpperRightArrow 8600:LowerRightArrow,searr,searrow 8601:LowerLeftArrow,swarr,swarrow 8602:nlarr,nleftarrow
8603:nrarr,nrightarrow 8605:rarrw,rightsquigarrow 8605.824:nrarrw 8606:Larr,twoheadleftarrow 8607:Uarr
8608:Rarr,twoheadrightarrow 8609:Darr 8610:larrtl,leftarrowtail 8611:rarrtl,rightarrowtail 8612:LeftTeeArrow,mapstoleft
8613:mapstoup,UpTeeArrow 8614:map,mapsto,RightTeeArrow 8615:DownTeeArrow,mapstodown 8617:hookleftarrow,larrhk
8618:hookrightarrow,rarrhk 8619:larrlp,looparrowleft 8620:looparrowright,rarrlp 8621:harrw,leftrightsquigarrow
8622:nharr,nleftrightarrow 8624:Lsh,lsh 8625:Rsh,rsh 8626:ldsh 8627:rdsh 8629:crarr 8630:cularr,curvearrowleft
8631:curarr,curvearrowright 8634:circlearrowleft,olarr 8635:circlearrowright,orarr 8636:leftharpoonup,LeftVector,lharu
8637:DownLeftVector,leftharpoondown,lhard 8638:RightUpVector,uharr,upharpoonright 8639:LeftUpVector,uharl,upharpoonleft
8640:rharu,rightharpoonup,RightVector 8641:DownRightVector,rhard,rightharpoondown 8642:dharr,downharpoonright,RightDownVector
8643:dharl,downharpoonleft,LeftDownVector 8644:RightArrowLeftArrow,rightleftarrows,rlarr 8645:udarr,UpArrowDownArrow
8646:LeftArrowRightArrow,leftrightarrows,lrarr 8647:leftleftarrows,llarr 8648:upuparrows,uuarr 8649:rightrightarrows,rrarr
8650:ddarr,downdownarrows 8651:leftrightharpoons,lrhar,ReverseEquilibrium 8652:Equilibrium,rightleftharpoons,rlhar
8653:nlArr,nLeftarrow 8654:nhArr,nLeftrightarrow 8655:nrArr,nRightarrow 8656:DoubleLeftArrow,lArr,Leftarrow
8657:DoubleUpArrow,uArr,Uparrow 8658:DoubleRightArrow,Implies,rArr,Rightarrow 8659:dArr,DoubleDownArrow,Downarrow
8660:DoubleLeftRightArrow,hArr,iff,Leftrightarrow 8661:DoubleUpDownArrow,Updownarrow,vArr 8662:nwArr 8663:neArr 8664:seArr
8665:swArr 8666:lAarr,Lleftarrow 8667:rAarr,Rrightarrow 8669:zigrarr 8676:larrb,LeftArrowBar 8677:rarrb,RightArrowBar
8693:DownArrowUpArrow,duarr 8701:loarr 8702:roarr 8703:hoarr 8704:ForAll,forall 8705:comp,complement 8706:part,PartialD
8706.824:npart 8707:exist,Exists 8708:nexist,nexists,NotExists 8709:empty,emptyset,emptyv,varnothing 8711:Del,nabla
8712:Element,in,isin,isinv 8713:NotElement,notin,notinva 8715:ni,niv,ReverseElement,SuchThat
8716:notni,notniva,NotReverseElement 8719:prod,Product 8720:coprod,Coproduct 8721:Sum,sum 8722:minus 8723:MinusPlus,mnplus,mp
8724:dotplus,plusdo 8726:Backslash,setminus,setmn,smallsetminus,ssetmn 8727:lowast 8728:compfn,SmallCircle 8730:radic,Sqrt
8733:prop,Proportional,propto,varpropto,vprop 8734:infin 8735:angrt 8736:ang,angle 8736.8402:nang 8737:angmsd,measuredangle
8738:angsph 8739:mid,shortmid,smid,VerticalBar 8740:nmid,NotVerticalBar,nshortmid,nsmid
8741:DoubleVerticalBar,par,parallel,shortparallel,spar 8742:NotDoubleVerticalBar,npar,nparallel,nshortparallel,nspar
8743:and,wedge 8744:or,vee 8745:cap 8745.65024:caps 8746:cup 8746.65024:cups 8747:int,Integral 8748:Int 8749:iiint,tint
8750:conint,ContourIntegral,oint 8751:Conint,DoubleContourIntegral 8752:Cconint 8753:cwint
8754:ClockwiseContourIntegral,cwconint 8755:awconint,CounterClockwiseContourIntegral 8756:there4,Therefore,therefore
8757:becaus,Because,because 8758:ratio 8759:Colon,Proportion 8760:dotminus,minusd 8762:mDDot 8763:homtht
8764:sim,thicksim,thksim,Tilde 8764.8402:nvsim 8765:backsim,bsim 8765.817:race 8766:ac,mstpos 8766.819:acE 8767:acd
8768:VerticalTilde,wr,wreath 8769:NotTilde,nsim 8770:eqsim,EqualTilde,esim 8770.824:nesim,NotEqualTilde
8771:sime,simeq,TildeEqual 8772:NotTildeEqual,nsime,nsimeq 8773:cong,TildeFullEqual 8774:simne 8775:ncong,NotTildeFullEqual
8776:ap,approx,asymp,thickapprox,thkap,TildeTilde 8777:nap,napprox,NotTildeTilde 8778:ape,approxeq 8779:apid 8779.824:napid
8780:backcong,bcong 8781:asympeq,CupCap 8781.8402:nvap 8782:bump,Bumpeq,HumpDownHump 8782.824:nbump,NotHumpDownHump
8783:bumpe,bumpeq,HumpEqual 8783.824:nbumpe,NotHumpEqual 8784:doteq,DotEqual,esdot 8784.824:nedot 8785:doteqdot,eDot
8786:efDot,fallingdotseq 8787:erDot,risingdotseq 8788:Assign,colone,coloneq 8789:ecolon,eqcolon 8790:ecir,eqcirc
8791:circeq,cire 8793:wedgeq 8794:veeeq 8796:triangleq,trie 8799:equest,questeq 8800:ne,NotEqual 8801:Congruent,equiv
8801.8421:bnequiv 8802:nequiv,NotCongruent 8804:le,leq 8804.8402:nvle 8805:ge,geq,GreaterEqual 8805.8402:nvge
8806:lE,leqq,LessFullEqual 8806.824:nlE,nleqq 8807:gE,geqq,GreaterFullEqual 8807.824:ngE,ngeqq,NotGreaterFullEqual
8808:lnE,lneqq 8808.65024:lvertneqq,lvnE 8809:gnE,gneqq 8809.65024:gvertneqq,gvnE 8810:ll,Lt,NestedLessLess
8810.824:nLtv,NotLessLess 8810.8402:nLt 8811:gg,Gt,NestedGreaterGreater 8811.824:nGtv,NotGreaterGreater 8811.8402:nGt
8812:between,twixt 8813:NotCupCap 8814:nless,nlt,NotLess 8815:ngt,ngtr,NotGreater 8816:nle,nleq,NotLessEqual
8817:nge,ngeq,NotGreaterEqual 8818:lesssim,LessTilde,lsim 8819:GreaterTilde,gsim,gtrsim 8820:nlsim,NotLessTilde
8821:ngsim,NotGreaterTilde 8822:LessGreater,lessgtr,lg 8823:gl,GreaterLess,gtrless 8824:NotLessGreater,ntlg
8825:NotGreaterLess,ntgl 8826:pr,prec,Precedes 8827:sc,succ,Succeeds 8828:prcue,preccurlyeq,PrecedesSlantEqual
8829:sccue,succcurlyeq,SucceedsSlantEqual 8830:PrecedesTilde,precsim,prsim 8831:scsim,SucceedsTilde,succsim
8831.824:NotSucceedsTilde 8832:NotPrecedes,npr,nprec 8833:NotSucceeds,nsc,nsucc 8834:sub,subset
8834.8402:NotSubset,nsubset,vnsub 8835:sup,Superset,supset 8835.8402:NotSuperset,nsupset,vnsup 8836:nsub 8837:nsup
8838:sube,subseteq,SubsetEqual 8839:supe,SupersetEqual,supseteq 8840:NotSubsetEqual,nsube,nsubseteq
8841:NotSupersetEqual,nsupe,nsupseteq 8842:subne,subsetneq 8842.65024:varsubsetneq,vsubne 8843:supne,supsetneq
8843.65024:varsupsetneq,vsupne 8845:cupdot 8846:UnionPlus,uplus 8847:sqsub,sqsubset,SquareSubset 8847.824:NotSquareSubset
8848:sqsup,sqsupset,SquareSuperset 8848.824:NotSquareSuperset 8849:sqsube,sqsubseteq,SquareSubsetEqual
8850:sqsupe,sqsupseteq,SquareSupersetEqual 8851:sqcap,SquareIntersection 8851.65024:sqcaps 8852:sqcup,SquareUnion
8852.65024:sqcups 8853:CirclePlus,oplus 8854:CircleMinus,ominus 8855:CircleTimes,otimes 8856:osol 8857:CircleDot,odot
8858:circledcirc,ocir 8859:circledast,oast 8861:circleddash,odash 8862:boxplus,plusb 8863:boxminus,minusb
8864:boxtimes,timesb 8865:dotsquare,sdotb 8866:RightTee,vdash 8867:dashv,LeftTee 8868:DownTee,top 8869:bot,bottom,perp,UpTee
8871:models 8872:DoubleRightTee,vDash 8873:Vdash 8874:Vvdash 8875:VDash 8876:nvdash 8877:nvDash 8878:nVdash 8879:nVDash
8880:prurel 8882:LeftTriangle,vartriangleleft,vltri 8883:RightTriangle,vartriangleright,vrtri
8884:LeftTriangleEqual,ltrie,trianglelefteq 8884.8402:nvltrie 8885:RightTriangleEqual,rtrie,trianglerighteq 8885.8402:nvrtrie
8886:origof 8887:imof 8888:multimap,mumap 8889:hercon 8890:intcal,intercal 8891:veebar 8893:barvee 8894:angrtvb 8895:lrtri
8896:bigwedge,Wedge,xwedge 8897:bigvee,Vee,xvee 8898:bigcap,Intersection,xcap 8899:bigcup,Union,xcup
8900:diam,Diamond,diamond 8901:sdot 8902:sstarf,Star 8903:divideontimes,divonx 8904:bowtie 8905:ltimes 8906:rtimes
8907:leftthreetimes,lthree 8908:rightthreetimes,rthree 8909:backsimeq,bsime 8910:curlyvee,cuvee 8911:curlywedge,cuwed
8912:Sub,Subset 8913:Sup,Supset 8914:Cap 8915:Cup 8916:fork,pitchfork 8917:epar 8918:lessdot,ltdot 8919:gtdot,gtrdot 8920:Ll
8920.824:nLl 8921:Gg,ggg 8921.824:nGg 8922:leg,lesseqgtr,LessEqualGreater 8922.65024:lesg 8923:gel,GreaterEqualLess,gtreqless
8923.65024:gesl 8926:cuepr,curlyeqprec 8927:cuesc,curlyeqsucc 8928:NotPrecedesSlantEqual,nprcue
8929:NotSucceedsSlantEqual,nsccue 8930:NotSquareSubsetEqual,nsqsube 8931:NotSquareSupersetEqual,nsqsupe 8934:lnsim 8935:gnsim
8936:precnsim,prnsim 8937:scnsim,succnsim 8938:nltri,NotLeftTriangle,ntriangleleft 8939:NotRightTriangle,nrtri,ntriangleright
8940:nltrie,NotLeftTriangleEqual,ntrianglelefteq 8941:NotRightTriangleEqual,nrtrie,ntrianglerighteq 8942:vellip 8943:ctdot
8944:utdot 8945:dtdot 8946:disin 8947:isinsv 8948:isins 8949:isindot 8949.824:notindot 8950:notinvc 8951:notinvb 8953:isinE
8953.824:notinE 8954:nisd 8955:xnis 8956:nis 8957:notnivc 8958:notnivb 8965:barwed,barwedge 8966:Barwed,doublebarwedge
8968:lceil,LeftCeiling 8969:rceil,RightCeiling 8970:LeftFloor,lfloor 8971:rfloor,RightFloor 8972:drcrop 8973:dlcrop
8974:urcrop 8975:ulcrop 8976:bnot 8978:profline 8979:profsurf 8981:telrec 8982:target 8988:ulcorn,ulcorner
8989:urcorn,urcorner 8990:dlcorn,llcorner 8991:drcorn,lrcorner 8994:frown,sfrown 8995:smile,ssmile 9005:cylcty 9006:profalar
9014:topbot 9021:ovbar 9023:solbar 9084:angzarr 9136:lmoust,lmoustache 9137:rmoust,rmoustache 9140:OverBracket,tbrk
9141:bbrk,UnderBracket 9142:bbrktbrk 9180:OverParenthesis 9181:UnderParenthesis 9182:OverBrace 9183:UnderBrace 9186:trpezium
9191:elinters 9251:blank 9416:circledS,oS 9472:boxh,HorizontalLine 9474:boxv 9484:boxdr 9488:boxdl 9492:boxur 9496:boxul
9500:boxvr 9508:boxvl 9516:boxhd 9524:boxhu 9532:boxvh 9552:boxH 9553:boxV 9554:boxdR 9555:boxDr 9556:boxDR 9557:boxdL
9558:boxDl 9559:boxDL 9560:boxuR 9561:boxUr 9562:boxUR 9563:boxuL 9564:boxUl 9565:boxUL 9566:boxvR 9567:boxVr 9568:boxVR
9569:boxvL 9570:boxVl 9571:boxVL 9572:boxHd 9573:boxhD 9574:boxHD 9575:boxHu 9576:boxhU 9577:boxHU 9578:boxvH 9579:boxVh
9580:boxVH 9600:uhblk 9604:lhblk 9608:block 9617:blk14 9618:blk12 9619:blk34 9633:squ,Square,square
9642:blacksquare,FilledVerySmallSquare,squarf,squf 9643:EmptyVerySmallSquare 9645:rect 9646:marker 9649:fltns
9651:bigtriangleup,xutri 9652:blacktriangle,utrif 9653:triangle,utri 9656:blacktriangleright,rtrif 9657:rtri,triangleright
9661:bigtriangledown,xdtri 9662:blacktriangledown,dtrif 9663:dtri,triangledown 9666:blacktriangleleft,ltrif
9667:ltri,triangleleft 9674:loz,lozenge 9675:cir 9708:tridot 9711:bigcirc,xcirc 9720:ultri 9721:urtri 9722:lltri
9723:EmptySmallSquare 9724:FilledSmallSquare 9733:bigstar,starf 9734:star 9742:phone 9792:female 9794:male
9824:spades,spadesuit 9827:clubs,clubsuit 9829:hearts,heartsuit 9830:diamondsuit,diams 9834:sung 9837:flat 9838:natur,natural
9839:sharp 10003:check,checkmark 10007:cross 10016:malt,maltese 10038:sext 10072:VerticalSeparator 10098:lbbrk 10099:rbbrk
10184:bsolhsub 10185:suphsol 10214:LeftDoubleBracket,lobrk 10215:RightDoubleBracket,robrk 10216:lang,langle,LeftAngleBracket
10217:rang,rangle,RightAngleBracket 10218:Lang 10219:Rang 10220:loang 10221:roang 10229:LongLeftArrow,longleftarrow,xlarr
10230:LongRightArrow,longrightarrow,xrarr 10231:LongLeftRightArrow,longleftrightarrow,xharr
10232:DoubleLongLeftArrow,Longleftarrow,xlArr 10233:DoubleLongRightArrow,Longrightarrow,xrArr
10234:DoubleLongLeftRightArrow,Longleftrightarrow,xhArr 10236:longmapsto,xmap 10239:dzigrarr 10498:nvlArr 10499:nvrArr
10500:nvHarr 10501:Map 10508:lbarr 10509:bkarow,rbarr 10510:lBarr 10511:dbkarow,rBarr 10512:drbkarow,RBarr 10513:DDotrahd
10514:UpArrowBar 10515:DownArrowBar 10518:Rarrtl 10521:latail 10522:ratail 10523:lAtail 10524:rAtail 10525:larrfs
10526:rarrfs 10527:larrbfs 10528:rarrbfs 10531:nwarhk 10532:nearhk 10533:hksearow,searhk 10534:hkswarow,swarhk 10535:nwnear
10536:nesear,toea 10537:seswar,tosa 10538:swnwar 10547:rarrc 10547.824:nrarrc 10549:cudarrr 10550:ldca 10551:rdca
10552:cudarrl 10553:larrpl 10556:curarrm 10557:cularrp 10565:rarrpl 10568:harrcir 10569:Uarrocir 10570:lurdshar
10571:ldrushar 10574:LeftRightVector 10575:RightUpDownVector 10576:DownLeftRightVector 10577:LeftUpDownVector
10578:LeftVectorBar 10579:RightVectorBar 10580:RightUpVectorBar 10581:RightDownVectorBar 10582:DownLeftVectorBar
10583:DownRightVectorBar 10584:LeftUpVectorBar 10585:LeftDownVectorBar 10586:LeftTeeVector 10587:RightTeeVector
10588:RightUpTeeVector 10589:RightDownTeeVector 10590:DownLeftTeeVector 10591:DownRightTeeVector 10592:LeftUpTeeVector
10593:LeftDownTeeVector 10594:lHar 10595:uHar 10596:rHar 10597:dHar 10598:luruhar 10599:ldrdhar 10600:ruluhar 10601:rdldhar
10602:lharul 10603:llhard 10604:rharul 10605:lrhard 10606:udhar,UpEquilibrium 10607:duhar,ReverseUpEquilibrium
10608:RoundImplies 10609:erarr 10610:simrarr 10611:larrsim 10612:rarrsim 10613:rarrap 10614:ltlarr 10616:gtrarr 10617:subrarr
10619:suplarr 10620:lfisht 10621:rfisht 10622:ufisht 10623:dfisht 10629:lopar 10630:ropar 10635:lbrke 10636:rbrke
10637:lbrkslu 10638:rbrksld 10639:lbrksld 10640:rbrkslu 10641:langd 10642:rangd 10643:lparlt 10644:rpargt 10645:gtlPar
10646:ltrPar 10650:vzigzag 10652:vangrt 10653:angrtvbd 10660:ange 10661:range 10662:dwangle 10663:uwangle 10664:angmsdaa
10665:angmsdab 10666:angmsdac 10667:angmsdad 10668:angmsdae 10669:angmsdaf 10670:angmsdag 10671:angmsdah 10672:bemptyv
10673:demptyv 10674:cemptyv 10675:raemptyv 10676:laemptyv 10677:ohbar 10678:omid 10679:opar 10681:operp 10683:olcross
10684:odsold 10686:olcir 10687:ofcir 10688:olt 10689:ogt 10690:cirscir 10691:cirE 10692:solb 10693:bsolb 10697:boxbox
10701:trisb 10702:rtriltri 10703:LeftTriangleBar 10703.824:NotLeftTriangleBar 10704:RightTriangleBar
10704.824:NotRightTriangleBar 10716:iinfin 10717:infintie 10718:nvinfin 10723:eparsl 10724:smeparsl 10725:eqvparsl
10731:blacklozenge,lozf 10740:RuleDelayed 10742:dsol 10752:bigodot,xodot 10753:bigoplus,xoplus 10754:bigotimes,xotime
10756:biguplus,xuplus 10758:bigsqcup,xsqcup 10764:iiiint,qint 10765:fpartint 10768:cirfnint 10769:awint 10770:rppolint
10771:scpolint 10772:npolint 10773:pointint 10774:quatint 10775:intlarhk 10786:pluscir 10787:plusacir 10788:simplus
10789:plusdu 10790:plussim 10791:plustwo 10793:mcomma 10794:minusdu 10797:loplus 10798:roplus 10799:Cross 10800:timesd
10801:timesbar 10803:smashp 10804:lotimes 10805:rotimes 10806:otimesas 10807:Otimes 10808:odiv 10809:triplus 10810:triminus
10811:tritime 10812:intprod,iprod 10815:amalg 10816:capdot 10818:ncup 10819:ncap 10820:capand 10821:cupor 10822:cupcap
10823:capcup 10824:cupbrcap 10825:capbrcup 10826:cupcup 10827:capcap 10828:ccups 10829:ccaps 10832:ccupssm 10835:And 10836:Or
10837:andand 10838:oror 10839:orslope 10840:andslope 10842:andv 10843:orv 10844:andd 10845:ord 10847:wedbar 10854:sdote
10858:simdot 10861:congdot 10861.824:ncongdot 10862:easter 10863:apacir 10864:apE 10864.824:napE 10865:eplus 10866:pluse
10867:Esim 10868:Colone 10869:Equal 10871:ddotseq,eDDot 10872:equivDD 10873:ltcir 10874:gtcir 10875:ltquest 10876:gtquest
10877:leqslant,les,LessSlantEqual 10877.824:nleqslant,nles,NotLessSlantEqual 10878:geqslant,ges,GreaterSlantEqual
10878.824:ngeqslant,nges,NotGreaterSlantEqual 10879:lesdot 10880:gesdot 10881:lesdoto 10882:gesdoto 10883:lesdotor
10884:gesdotol 10885:lap,lessapprox 10886:gap,gtrapprox 10887:lne,lneq 10888:gne,gneq 10889:lnap,lnapprox 10890:gnap,gnapprox
10891:lEg,lesseqqgtr 10892:gEl,gtreqqless 10893:lsime 10894:gsime 10895:lsimg 10896:gsiml 10897:lgE 10898:glE 10899:lesges
10900:gesles 10901:els,eqslantless 10902:egs,eqslantgtr 10903:elsdot 10904:egsdot 10905:el 10906:eg 10909:siml 10910:simg
10911:simlE 10912:simgE 10913:LessLess 10913.824:NotNestedLessLess 10914:GreaterGreater 10914.824:NotNestedGreaterGreater
10916:glj 10917:gla 10918:ltcc 10919:gtcc 10920:lescc 10921:gescc 10922:smt 10923:lat 10924:smte 10924.65024:smtes 10925:late
10925.65024:lates 10926:bumpE 10927:pre,PrecedesEqual,preceq 10927.824:NotPrecedesEqual,npre,npreceq
10928:sce,SucceedsEqual,succeq 10928.824:NotSucceedsEqual,nsce,nsucceq 10931:prE 10932:scE 10933:precneqq,prnE
10934:scnE,succneqq 10935:prap,precapprox 10936:scap,succapprox 10937:precnapprox,prnap 10938:scnap,succnapprox 10939:Pr
10940:Sc 10941:subdot 10942:supdot 10943:subplus 10944:supplus 10945:submult 10946:supmult 10947:subedot 10948:supedot
10949:subE,subseteqq 10949.824:nsubE,nsubseteqq 10950:supE,supseteqq 10950.824:nsupE,nsupseteqq 10951:subsim 10952:supsim
10955:subnE,subsetneqq 10955.65024:varsubsetneqq,vsubnE 10956:supnE,supsetneqq 10956.65024:varsupsetneqq,vsupnE 10959:csub
10960:csup 10961:csube 10962:csupe 10963:subsup 10964:supsub 10965:subsub 10966:supsup 10967:suphsub 10968:supdsub
10969:forkv 10970:topfork 10971:mlcp 10980:Dashv,DoubleLeftTee 10982:Vdashl 10983:Barv 10984:vBar 10985:vBarv 10987:Vbar
10988:Not 10989:bNot 10990:rnmid 10991:cirmid 10992:midcir 10993:topcir 10994:nhpar 10995:parsim 11005:parsl
11005.8421:nparsl 64256:fflig 64257:filig 64258:fllig 64259:ffilig 64260:ffllig 119964:Ascr 119966:Cscr 119967:Dscr
119970:Gscr 119973:Jscr 119974:Kscr 119977:Nscr 119978:Oscr 119979:Pscr 119980:Qscr 119982:Sscr 119983:Tscr 119984:Uscr
119985:Vscr 119986:Wscr 119987:Xscr 119988:Yscr 119989:Zscr 119990:ascr 119991:bscr 119992:cscr 119993:dscr 119995:fscr
119997:hscr 119998:iscr 119999:jscr 120000:kscr 120001:lscr 120002:mscr 120003:nscr 120005:pscr 120006:qscr 120007:rscr
120008:sscr 120009:tscr 120010:uscr 120011:vscr 120012:wscr 120013:xscr 120014:yscr 120015:zscr 120068:Afr 120069:Bfr
120071:Dfr 120072:Efr 120073:Ffr 120074:Gfr 120077:Jfr 120078:Kfr 120079:Lfr 120080:Mfr 120081:Nfr 120082:Ofr 120083:Pfr
120084:Qfr 120086:Sfr 120087:Tfr 120088:Ufr 120089:Vfr 120090:Wfr 120091:Xfr 120092:Yfr 120094:afr 120095:bfr 120096:cfr
120097:dfr 120098:efr 120099:ffr 120100:gfr 120101:hfr 120102:ifr 120103:jfr 120104:kfr 120105:lfr 120106:mfr 120107:nfr
120108:ofr 120109:pfr 120110:qfr 120111:rfr 120112:sfr 120113:tfr 120114:ufr 120115:vfr 120116:wfr 120117:xfr 120118:yfr
120119:zfr 120120:Aopf 120121:Bopf 120123:Dopf 120124:Eopf 120125:Fopf 120126:Gopf 120128:Iopf 120129:Jopf 120130:Kopf
120131:Lopf 120132:Mopf 120134:Oopf 120138:Sopf 120139:Topf 120140:Uopf 120141:Vopf 120142:Wopf 120143:Xopf 120144:Yopf
120146:aopf 120147:bopf 120148:copf 120149:dopf 120150:eopf 120151:fopf 120152:gopf 120153:hopf 120154:iopf 120155:jopf
120156:kopf 120157:lopf 120158:mopf 120159:nopf 120160:oopf 120161:popf 120162:qopf 120163:ropf 120164:sopf 120165:topf
120166:uopf 120167:vopf 120168:wopf 120169:xopf 120170:yopf 120171:zopf
`.trim().split(/\s+/)) {
  const [points, names] = row.split(':');
  const value = String.fromCodePoint(...points.split('.').map(Number));
  for (const name of names.split(',')) entities.set(name, value);
}
