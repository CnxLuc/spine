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
    for (var j = 0; j < inline.length; j++) inline[j].setAttribute('data-spine-inline', '');
    var html = document.documentElement.outerHTML;
    for (var k = 0; k < inline.length; k++) inline[k].removeAttribute('data-spine-inline');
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
