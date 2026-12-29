// Runs in the page when you share it from Safari, so Spine gets the article as
// you see it, signed in and all, not just its address.
var Preprocess = function () {};

Preprocess.prototype = {
  run: function (args) {
    // Safari's PDF viewer is a page with only the PDF in it. Spine fetches the
    // PDF itself, from its address.
    if (document.contentType === 'application/pdf') {
      args.completionFunction({ url: document.URL, canonical: '', title: document.title, html: '' });
      return;
    }
    var canonical = document.querySelector('link[rel="canonical"]');
    // In the HTML alone every div is a block, but some pages build a line of
    // text from divs they show inline, like the links in an X article. Those
    // carry a mark into the HTML, and the page is left as it was. The app's
    // hidden renderer marks them the same way (Spine/Engine/Extractor.swift).
    var divs = document.getElementsByTagName('div');
    var inline = [];
    for (var i = 0; i < divs.length; i++) {
      if (getComputedStyle(divs[i]).display === 'inline') inline.push(divs[i]);
    }
    // X styles bold and italic runs in long posts with CSS classes rather than
    // <strong>/<em>, so carry those marks into the snapshot too.
    var strong = [];
    var em = [];
    var tweets = document.querySelectorAll('[data-testid="tweetText"]');
    for (var t = 0; t < tweets.length; t++) {
      var baseStyle = getComputedStyle(tweets[t]);
      var baseWeight = parseInt(baseStyle.fontWeight, 10) || 400;
      var spans = tweets[t].querySelectorAll('span');
      for (var s = 0; s < spans.length; s++) {
        var cs = getComputedStyle(spans[s]);
        var w = cs.fontWeight === 'bold' || cs.fontWeight === 'bolder' ? 700 : parseInt(cs.fontWeight, 10) || 400;
        if (w >= 600 && w > baseWeight) strong.push(spans[s]);
        if (cs.fontStyle === 'italic' && baseStyle.fontStyle !== 'italic') em.push(spans[s]);
      }
    }
    for (var j = 0; j < inline.length; j++) inline[j].setAttribute('data-spine-inline', '');
    for (var sb = 0; sb < strong.length; sb++) strong[sb].setAttribute('data-spine-strong', '');
    for (var se = 0; se < em.length; se++) em[se].setAttribute('data-spine-em', '');
    var html = document.documentElement.outerHTML;
    for (var k = 0; k < inline.length; k++) inline[k].removeAttribute('data-spine-inline');
    for (var ub = 0; ub < strong.length; ub++) strong[ub].removeAttribute('data-spine-strong');
    for (var ue = 0; ue < em.length; ue++) em[ue].removeAttribute('data-spine-em');
    args.completionFunction({
      url: document.URL,
      canonical: canonical ? canonical.href : '',
      title: document.title,
      html: html,
    });
  },
  finalize: function () {},
};

var ExtensionPreprocessingJS = new Preprocess();
