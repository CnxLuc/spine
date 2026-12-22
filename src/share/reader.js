// The reader on a shared page. The article and its notes come with the link, so
// nothing is found on the page and no one is asked to read. Whoever opens it may
// never have seen Spine: the page says who sent the piece, shows a newcomer once
// what the marks mean, and ends with a way to keep it and read others like it.
import { cleanBlock } from '../content/clean.js';
import { Reader, el } from '../content/reader.js';
import { loadSettings } from '../content/settings.js';

const SITE = 'https://cnxluc.github.io/spine/';
const APP = 'https://testflight.apple.com/join/XtqdvDAX';
// An iPad says it's a Mac, but no Mac has a touch screen.
const IOS = /iPhone|iPad|iPod/.test(navigator.userAgent) || (/^Mac/.test(navigator.platform) && navigator.maxTouchPoints > 1);
// Set once a newcomer has seen what the marks mean, on any shared page.
const MET = 'spine:met';

const link = (className, text, href) => {
  const a = el('a', className, text);
  a.href = href;
  return a;
};
const outside = (className, text, href) => {
  const a = link(className, text, href);
  a.target = '_blank';
  a.rel = 'noopener';
  return a;
};

export class SharedReader extends Reader {
  // file: where the page keeps a file of Spine's, by name.
  constructor(shared, file) {
    super({ shared });
    this.file = file;
  }

  async openShared() {
    const shared = this.shared;
    this.settings = await loadSettings();
    this.applyAppearance();
    this.layer.reveal();
    const blocks = shared.article.blocks.flatMap(cleanBlock);
    this.mount({ meta: { ...shared.article.meta }, blocks, words: shared.article.words }, `share:${shared.id}`);
    const head = this.article.root.querySelector('.doc-head');
    head.prepend(this.sender());
    this.article.root.querySelector('.doc-foot .end-mark')?.after(this.invitation());
    // Notes fit only the text they were written for.
    const fits = Boolean(shared.notes) && shared.fingerprint === this.article.fingerprint;
    if (shared.notes && !fits) console.warn('Spine: the shared notes don’t fit this text, so it shows as written');
    if (fits) {
      this.applyNotes(shared.notes, { settled: true });
      if (shared.lists) this.applyLists(shared.lists);
      if (shared.bridges) this.applyBridges(shared.bridges);
      if (!met()) head.append(this.guide());
    }
    this.layer.show();
    this.setAI(fits ? 'ready' : 'plain', { ...shared.by, cached: true });
    await this.restorePosition();
  }

  sender() {
    const line = el('p', 'sender');
    const mark = el('img');
    mark.src = this.file('icon-32.png');
    mark.alt = '';
    line.append(mark, this.shared.from ? `${this.shared.from} shared this with you` : 'Shared with you');
    return line;
  }

  // What the marks mean, until it's answered or scrolled past.
  guide() {
    const card = el('aside', 'guide');
    const text = el('p');
    text.append(
      el('strong', null, 'New to Spine?'),
      this.touch.matches
        ? ' The blue sentences carry the piece. Tap a grey paragraph to read it in full.'
        : ' As you scroll, the sentences that carry the piece turn blue and the rest fades.',
    );
    const actions = el('div', 'actions');
    const button = (className, label, action) => {
      const b = el('button', className, label);
      b.type = 'button';
      b.addEventListener('click', () => {
        meet();
        card.remove();
        action?.();
      });
      actions.append(b);
    };
    const [short] = ['outline', 'supercut']
      .map(lens => ({ lens, time: this.lensMinutes(lens) }))
      .filter(({ time }) => time && time < this.lensMinutes('read'))
      .sort((a, b) => a.time - b.time);
    if (short) {
      button('button primary', `Start with the ${short.time} min version`, () => {
        this.setLens(short.lens);
        const tap = this.touch.matches ? 'Tap' : 'Click';
        this.toast(short.lens === 'outline' ? `${tap} a note to read its whole section.` : `${tap} … to read what’s folded.`, { duration: 5000 });
      });
    }
    button('button', 'Got it');
    card.append(text, actions);
    new IntersectionObserver(([entry], observer) => {
      if (entry.isIntersecting || entry.boundingClientRect.bottom > 0) return;
      meet();
      observer.disconnect();
    }).observe(card);
    return card;
  }

  // Past the end: how to keep this piece, and read others like it.
  invitation() {
    const card = el('aside', 'invite');
    const actions = el('div', 'actions');
    card.append(el('h2', null, 'Read more like this'));
    if (IOS) {
      card.append(el('p', null, 'Spine is a free app. It keeps what people send you, with the notes, and reads your own articles this way on your ChatGPT plan.'));
      actions.append(outside('button primary', 'Get Spine', APP), link('button', 'Open in the app', this.appLink()));
    } else {
      card.append(el('p', null, 'Spine is a free browser extension. It reads any long article you open this way, on your ChatGPT or Claude plan.'));
      actions.append(outside('button primary', 'Get Spine', SITE));
    }
    card.append(actions);
    return card;
  }

  // The app keeps the piece with its notes, under its own address.
  appLink() {
    return `spine://open?url=${encodeURIComponent(location.href)}`;
  }

  getSpine() {
    window.open(IOS ? APP : SITE, '_blank', 'noopener');
  }

  // The top of the share menu.
  linkItems(item) {
    const address = `${location.host}${location.pathname}`;
    if (this.touch.matches && navigator.share) {
      item('share', 'Share this link', address, () => {
        this.layer.closePanels();
        // Turning the share sheet down isn't an error.
        navigator.share({ title: this.article.meta.title, url: location.href }).catch(() => {});
      });
    } else item('link', 'Copy this link', address, () => this.copy(location.href, 'Link copied'));
    if (IOS) item('book-open', 'Open in the Spine app', 'Keeps it in your library, with the notes', () => location.assign(this.appLink()));
  }
}

// Private windows can keep the page from its storage; the guide then shows again.
function met() {
  try {
    return localStorage.getItem(MET) !== null;
  } catch {
    return false;
  }
}
function meet() {
  try {
    localStorage.setItem(MET, 'true');
  } catch {}
}
