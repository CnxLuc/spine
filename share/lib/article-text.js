// Shared by the three readers and intake, including standalone share deployments.
export const squash = text =>
  String(text ?? '')
    .replace(/\s+/g, ' ')
    .trim();

export const wordCount = text => {
  const words = squash(text);
  if (!words) return 0;
  // Scripts without spaces (Chinese, Japanese) count about two characters a word.
  const cjk = words.match(/[぀-ヿ㐀-鿿가-힯]/g)?.length ?? 0;
  return words.split(' ').length + Math.round(cjk / 2);
};

// A page's address without its fragment and tracking parameters, so the same
// article shared from different places finds the same notes.
const TRACKING = /^(utm_\w+|fbclid|gclid|dclid|mc_cid|mc_eid|ref|ref_src|ref_url|s|igshid|si|smid|cmpid|_hsenc|_hsmi|mkt_tok|source|sharetype)$/i;
const FT_HOST = /(^|\.)ft\.com$/i;
const FT_SHARE_PARAMS = /^(accesstoken|gifttoken|segmentid|token)$/i;
export function canonicalUrl(href) {
  try {
    const url = new URL(href);
    url.hash = '';
    const isFT = FT_HOST.test(url.hostname);
    for (const key of [...url.searchParams.keys()]) {
      if (TRACKING.test(key) || (isFT && FT_SHARE_PARAMS.test(key))) url.searchParams.delete(key);
    }
    url.searchParams.sort();
    return url.toString().replace(/\?$/, '');
  } catch {
    return String(href);
  }
}

export function syncURL(text) {
  try {
    const url = new URL(text);
    if (!['https:', 'http:'].includes(url.protocol) || url.username || url.password) return null;
    return canonicalUrl(url.href);
  } catch {
    return null;
  }
}
