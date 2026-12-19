// A shared article's blocks, held to the shape Spine's rebuilder gives them
// (extract.js), whatever the link carries: only its elements, attributes and
// classes, and only web addresses. A shared page builds the article from
// these, as the extension builds it from the page, so the same notes fit.
import { allowedTag, cleanAttribute, DROP } from '../../share/lib/clean-policy.js';

function clean(node) {
  if (node.nodeType === Node.TEXT_NODE) return document.createTextNode(node.data);
  if (node.nodeType !== Node.ELEMENT_NODE) return null;
  const tag = node.localName;
  if (DROP.has(tag)) return null;
  const allowed = allowedTag(tag);
  const out = allowed ? document.createElement(tag) : document.createDocumentFragment();
  if (allowed) {
    for (const { name, value } of node.attributes) {
      const safe = cleanAttribute(tag, name, value);
      if (safe !== null) out.setAttribute(name, safe);
    }
  }
  for (const child of node.childNodes) {
    const copy = clean(child);
    if (copy) out.append(copy);
  }
  return out;
}

// One block's HTML as elements of this document: usually exactly one.
export function cleanBlock(html) {
  const parsed = new DOMParser().parseFromString(`<!doctype html><body>${html}`, 'text/html');
  const out = [];
  for (const node of parsed.body.childNodes) {
    const copy = clean(node);
    if (!copy) continue;
    const elements = copy.nodeType === Node.DOCUMENT_FRAGMENT_NODE ? [...copy.children] : [copy];
    out.push(...elements.filter(element => element.nodeType === Node.ELEMENT_NODE));
  }
  return out;
}
