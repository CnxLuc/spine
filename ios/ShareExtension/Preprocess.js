// Runs in the page when you share it from Safari, so Spine gets the article as
// you see it, signed in and all, not just its address.
var Preprocess = function () {};

Preprocess.prototype = {
  run: function (args) {
    var canonical = document.querySelector('link[rel="canonical"]');
    args.completionFunction({
      url: document.URL,
      canonical: canonical ? canonical.href : '',
      title: document.title,
      html: document.documentElement.outerHTML,
    });
  },
  finalize: function () {},
};

var ExtensionPreprocessingJS = new Preprocess();
