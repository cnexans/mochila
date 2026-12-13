/*
 * Lecturas EPUB paginator (docs/SPEC.md «EPUB», D26). One script, the same on every platform:
 *  - Apple: injected as a WKUserScript into its own content world («lecturas-paginator»); the book's own scripts are
 *    already stripped by the sanitizer and page JavaScript is disabled.
 *  - Android: injected with the per-document CSP nonce; the app calls it through evaluateJavascript.
 *
 * It never changes <body>: it only adds one <style> to <head> and scrolls the document. Pages are CSS columns of the
 * viewport's width; the app draws highlights, search hits, sticky icons and marker strokes in a native layer from the
 * rects reported here (Range.getClientRects, viewport coordinates in CSS px).
 *
 * Positions are (path, offset): `path` = 0-based indexes of element children from <body> down to the deepest element
 * containing the position; `offset` = UTF-16 offset into that element's textContent (text and CDATA nodes, comments
 * excluded). Identical to the core's EPUBTextMap.
 *
 * API (window.LecturasPaginator; every function returns JSON-serializable values):
 *   setup(settings) -> Promise<{pages, page}>   settings: {width, height, margin, fontSize, typeface: 'serif'|'sans',
 *                                                 theme: 'white'|'sepia'|'dark', columns: 1|2, fixed: bool,
 *                                                 fontBase: URL prefix of the reader fonts, lang}
 *   pages() -> n                                 screen pages of this spine item
 *   goTo(page) -> page                           0-based screen page (clamped)
 *   page() -> page
 *   firstVisible() -> {path, offset} | null      first character of the current screen page
 *   pageOf(path, offset) -> page | null
 *   rects(startPath, startOffset, endPath, endOffset) -> [[x, y, w, h]]  rects on the current screen page
 *   caretRect(path, offset) -> [x, y, w, h] | null
 *   hit(x, y) -> {path, offset, block: {path, x, y, w, h}, link: href | null} | null
 *   blockRect(path) -> [x, y, w, h] | null
 *   textMap() -> [[path, length], …]             every element under <body> (body included), document order
 */
(function () {
  'use strict';
  if (window.LecturasPaginator) { return; }

  var STYLE_ID = 'lecturas-paginator-style';
  var THEMES = { white: ['#FFFFFF', '#1D1D1F'], sepia: ['#F4ECD8', '#3B2F1E'], dark: ['#1E1E20', '#E6E3DD'] };
  var BLOCKS = { P: 1, DIV: 1, LI: 1, H1: 1, H2: 1, H3: 1, H4: 1, H5: 1, H6: 1, BLOCKQUOTE: 1, PRE: 1, TD: 1, TH: 1,
    DD: 1, DT: 1, FIGCAPTION: 1, SECTION: 1, ARTICLE: 1, ASIDE: 1, HEADER: 1, FOOTER: 1, FIGURE: 1, TABLE: 1, UL: 1, OL: 1,
    DL: 1, NAV: 1, MAIN: 1, ADDRESS: 1, HR: 1, BODY: 1 };
  var s = { width: 800, height: 600, margin: 48, fontSize: 18, typeface: 'serif', theme: 'white', columns: 1, fixed: false,
    fontBase: '', lang: '' };
  var current = 0;

  function body() { return document.body; }
  function stride() { return s.width; }

  function css() {
    var t = THEMES[s.theme] || THEMES.white;
    var family = s.typeface === 'sans' ? "'Lecturas Sans', 'Inter', -apple-system, sans-serif"
                                        : "'Lecturas Serif', 'STIX Two Text', Georgia, serif";
    var faces = '';
    if (s.fontBase) {
      faces = "@font-face{font-family:'Lecturas Serif';src:url('" + s.fontBase + "STIXTwoText-Variable.ttf');font-weight:400 700;font-style:normal}" +
        "@font-face{font-family:'Lecturas Serif';src:url('" + s.fontBase + "STIXTwoText-Italic-Variable.ttf');font-weight:400 700;font-style:italic}" +
        "@font-face{font-family:'Lecturas Sans';src:url('" + s.fontBase + "InterVariable.ttf');font-weight:100 900;font-style:normal}" +
        "@font-face{font-family:'Lecturas Sans';src:url('" + s.fontBase + "InterVariable-Italic.ttf');font-weight:100 900;font-style:italic}";
    }
    var m = s.margin, w = s.width, h = s.height;
    if (s.fixed) {
      return faces + 'html{margin:0!important;padding:0!important;overflow:hidden!important;background:' + t[0] + '!important}' +
        'body{margin:0!important}';
    }
    var cols = s.columns === 2 ? 2 : 1;
    var gap = 2 * m;
    var colW = cols === 2 ? (w - 2 * m - gap) / 2 : (w - 2 * m);
    return faces +
      'html{width:' + w + 'px!important;height:' + h + 'px!important;overflow:hidden!important;margin:0!important;' +
      'padding:0!important;background:' + t[0] + '!important;-webkit-text-size-adjust:none!important}' +
      'body{box-sizing:border-box!important;height:' + h + 'px!important;margin:0!important;padding:' + m + 'px ' + m + 'px!important;' +
      'column-width:' + colW + 'px!important;column-gap:' + gap + 'px!important;column-fill:auto!important;' +
      'font-family:' + family + '!important;font-size:' + s.fontSize + 'px!important;line-height:1.5!important;' +
      'color:' + t[1] + '!important;background:transparent!important;text-align:justify;' +
      '-webkit-hyphens:auto;hyphens:auto;overflow-wrap:break-word;max-width:none!important;width:auto!important}' +
      'body *{font-family:inherit!important;color:inherit!important;background-color:transparent!important;' +
      'border-color:currentColor;line-height:inherit}' +
      'body h1,body h2,body h3,body h4,body h5,body h6{text-align:left;-webkit-hyphens:manual;hyphens:manual;line-height:1.25!important}' +
      'body h1{font-size:1.6em!important}body h2{font-size:1.35em!important}body h3{font-size:1.15em!important}' +
      'img,svg,video,audio,picture{max-width:100%!important;max-height:' + (h - 2 * m) + 'px!important;object-fit:contain;' +
      'break-inside:avoid}' +
      'pre,code{white-space:pre-wrap!important;font-family:ui-monospace,Menlo,monospace!important}' +
      'table{max-width:100%!important}' +
      'a{color:inherit!important;text-decoration:underline;text-decoration-thickness:1px}' +
      'body.lecturas-placeholder::before{content:"Este capítulo no se puede mostrar";display:block;margin-top:40%;' +
      'text-align:center;font-style:italic;opacity:.6}';
  }

  function applyStyle() {
    var el = document.getElementById(STYLE_ID);
    if (!el) {
      el = document.createElementNS('http://www.w3.org/1999/xhtml', 'style');
      el.setAttribute('id', STYLE_ID);
      var head = document.head || document.getElementsByTagName('head')[0];
      if (!head) {
        head = document.createElementNS('http://www.w3.org/1999/xhtml', 'head');
        document.documentElement.insertBefore(head, document.documentElement.firstChild);
      }
      head.appendChild(el);
    }
    el.textContent = css();
    if (s.lang) { document.documentElement.setAttribute('lang', s.lang); }
    if (s.fixed) { fitFixed(); }
  }

  function fitFixed() {
    var b = body();
    if (!b) { return; }
    var meta = document.querySelector('meta[name="viewport"]');
    var vw = 0, vh = 0;
    if (meta) {
      var c = meta.getAttribute('content') || '';
      var mw = /width\s*=\s*(\d+)/.exec(c), mh = /height\s*=\s*(\d+)/.exec(c);
      if (mw) { vw = +mw[1]; }
      if (mh) { vh = +mh[1]; }
    }
    if (!vw || !vh) { vw = Math.max(b.scrollWidth, 1); vh = Math.max(b.scrollHeight, 1); }
    var k = Math.min(s.width / vw, s.height / vh);
    var de = document.documentElement;
    de.style.setProperty('transform-origin', '0 0');
    de.style.setProperty('transform', 'translate(' + ((s.width - vw * k) / 2) + 'px,' + ((s.height - vh * k) / 2) + 'px) scale(' + k + ')');
  }

  function pages() {
    if (s.fixed) { return 1; }
    var w = Math.max(document.documentElement.scrollWidth, body() ? body().scrollWidth : 0);
    return Math.max(1, Math.ceil((w - 1) / stride()));
  }

  function goTo(p) {
    var n = pages();
    current = Math.max(0, Math.min(n - 1, p | 0));
    window.scrollTo(current * stride(), 0);
    if (document.scrollingElement) { document.scrollingElement.scrollLeft = current * stride(); }
    return current;
  }

  function waitImages() {
    var imgs = Array.prototype.slice.call(document.images || []);
    return Promise.all(imgs.map(function (img) {
      if (img.complete) { return Promise.resolve(); }
      return new Promise(function (r) { img.addEventListener('load', r); img.addEventListener('error', r); setTimeout(r, 1500); });
    }));
  }

  // MARK: Positions

  function isText(n) { return n && (n.nodeType === 3 || n.nodeType === 4); }

  function elementPath(el) {
    var path = [], b = body();
    while (el && el !== b) {
      var parent = el.parentElement;
      if (!parent) { return null; }
      path.unshift(Array.prototype.indexOf.call(parent.children, el));
      el = parent;
    }
    return el === b ? path : null;
  }

  function elementAt(path) {
    var el = body();
    for (var i = 0; i < path.length; i++) {
      if (!el || !el.children || path[i] >= el.children.length) { return null; }
      el = el.children[path[i]];
    }
    return el;
  }

  function textWalker(root) {
    return document.createTreeWalker(root, NodeFilter.SHOW_TEXT | 8 /* CDATA */, null, false);
  }

  /** (node, nodeOffset) → {path, offset} with the deepest element containing the position. */
  function position(node, nodeOffset) {
    var el, b = body();
    if (isText(node)) {
      el = node.parentElement;
    } else if (node && node.nodeType === 1) {
      // Element + child index: the text position before that child.
      var child = node.childNodes[nodeOffset] || null;
      var w0 = textWalker(node), t, before = 0;
      while ((t = w0.nextNode())) {
        if (child && (child === t || child.contains(t) ||
            (child.compareDocumentPosition(t) & Node.DOCUMENT_POSITION_FOLLOWING))) { break; }
        before += t.data.length;
      }
      el = node;
      var p0 = elementPath(el);
      return p0 ? { path: p0, offset: before } : null;
    } else { return null; }
    if (!el || !b.contains(el)) { return null; }
    var w = textWalker(el), n, off = 0;
    while ((n = w.nextNode())) {
      if (n === node) { off += nodeOffset; break; }
      off += n.data.length;
    }
    var p = elementPath(el);
    return p ? { path: p, offset: off } : null;
  }

  /** {path, offset} → (text node, offset); `end` prefers the end of the previous node at a boundary. */
  function domPoint(path, offset, end) {
    var el = elementAt(path);
    if (!el) { return null; }
    var w = textWalker(el), n, last = null, left = offset;
    while ((n = w.nextNode())) {
      var len = n.data.length;
      if (left < len || (end && left === len)) { return { node: n, offset: left }; }
      left -= len;
      last = n;
    }
    if (last) { return { node: last, offset: last.data.length }; }
    return { node: el, offset: 0 };
  }

  function rangeFor(sp, so, ep, eo) {
    var a = domPoint(sp, so, false), b = domPoint(ep, eo, true);
    if (!a || !b) { return null; }
    var r = document.createRange();
    try { r.setStart(a.node, a.offset); r.setEnd(b.node, b.offset); } catch (e) { return null; }
    return r;
  }

  function visibleRects(r) {
    var out = [], list = r.getClientRects();
    for (var i = 0; i < list.length; i++) {
      var q = list[i];
      if (q.width <= 0.1 && q.height <= 0.1) { continue; }
      if (q.right <= 0 || q.left >= s.width) { continue; }
      out.push([q.left, q.top, q.width, q.height]);
    }
    return out;
  }

  function pageOfRect(q) { return Math.max(0, Math.floor((q.left + q.width / 2 + window.scrollX) / stride())); }

  function caretRect(path, offset) {
    var a = domPoint(path, offset, false);
    if (!a) { return null; }
    var r = document.createRange();
    try {
      r.setStart(a.node, a.offset);
      if (isText(a.node) && a.offset < a.node.data.length) { r.setEnd(a.node, a.offset + 1); } else { r.collapse(true); }
    } catch (e) { return null; }
    var list = r.getClientRects();
    var q = list.length ? list[0] : r.getBoundingClientRect();
    if (!q || (q.width === 0 && q.height === 0 && q.left === 0 && q.top === 0)) {
      var el = isText(a.node) ? a.node.parentElement : a.node;
      if (!el) { return null; }
      q = el.getBoundingClientRect();
    }
    return q;
  }

  function firstVisible() {
    var b = body();
    if (!b) { return null; }
    var nodes = [], w = textWalker(b), n;
    while ((n = w.nextNode())) { if (n.data.replace(/\s+/g, '').length) { nodes.push(n); } }
    if (!nodes.length) { return { path: [], offset: 0 }; }
    var r = document.createRange();
    function pageOfNodeEnd(node) {
      r.selectNodeContents(node);
      var l = r.getClientRects();
      if (!l.length) { return -1; }
      return pageOfRect(l[l.length - 1]);
    }
    // First node whose last line is on or after the current page (nodes run in page order).
    var lo = 0, hi = nodes.length - 1, found = nodes.length - 1;
    while (lo <= hi) {
      var mid = (lo + hi) >> 1;
      if (pageOfNodeEnd(nodes[mid]) >= current) { found = mid; hi = mid - 1; } else { lo = mid + 1; }
    }
    var node = nodes[found];
    // First character of that node on the current page.
    var a = 0, z = node.data.length - 1, best = 0;
    while (a <= z) {
      var m = (a + z) >> 1;
      r.setStart(node, m); r.setEnd(node, Math.min(m + 1, node.data.length));
      var l2 = r.getClientRects();
      var pg = l2.length ? pageOfRect(l2[0]) : current;
      if (pg >= current) { best = m; z = m - 1; } else { a = m + 1; }
    }
    return position(node, best);
  }

  function pageOf(path, offset) {
    if (s.fixed) { return 0; }
    var q = caretRect(path, offset);
    if (!q) { return null; }
    return pageOfRect(q);
  }

  function blockOf(el) {
    var b = body();
    while (el && el !== b && !BLOCKS[(el.localName || '').toUpperCase()]) { el = el.parentElement; }
    return el || b;
  }

  function hit(x, y) {
    var node = null, off = 0;
    if (document.caretRangeFromPoint) {
      var r = document.caretRangeFromPoint(x, y);
      if (r) { node = r.startContainer; off = r.startOffset; }
    } else if (document.caretPositionFromPoint) {
      var c = document.caretPositionFromPoint(x, y);
      if (c) { node = c.offsetNode; off = c.offset; }
    }
    var target = document.elementFromPoint(x, y);
    var link = null, t = target;
    while (t && t !== body()) {
      if ((t.localName || '').toLowerCase() === 'a') {
        link = t.getAttribute('data-lecturas-href') || t.getAttribute('href');
        break;
      }
      t = t.parentElement;
    }
    var blockEl = blockOf(isText(node) ? node.parentElement : (node && node.nodeType === 1 ? node : target));
    var bq = blockEl ? blockEl.getBoundingClientRect() : null;
    var pos = node ? position(node, off) : null;
    if (!pos && !bq) { return null; }
    return {
      path: pos ? pos.path : null, offset: pos ? pos.offset : 0,
      block: bq ? { path: elementPath(blockEl) || [], x: bq.left, y: bq.top, w: bq.width, h: bq.height } : null,
      link: link
    };
  }

  function textMap() {
    var out = [], b = body();
    if (!b) { return out; }
    (function walk(el, path) {
      out.push([path, el.textContent.length]);
      for (var i = 0; i < el.children.length; i++) { walk(el.children[i], path.concat([i])); }
    })(b, []);
    return out;
  }

  window.LecturasPaginator = {
    setup: function (settings) {
      for (var k in settings) { if (Object.prototype.hasOwnProperty.call(settings, k)) { s[k] = settings[k]; } }
      applyStyle();
      var fonts = document.fonts && document.fonts.ready ? document.fonts.ready : Promise.resolve();
      return Promise.all([fonts, waitImages()]).then(function () {
        if (s.fixed) { fitFixed(); }
        goTo(current);
        return { pages: pages(), page: current };
      });
    },
    pages: pages,
    goTo: goTo,
    page: function () { return current; },
    firstVisible: firstVisible,
    pageOf: pageOf,
    rects: function (sp, so, ep, eo) { var r = rangeFor(sp, so, ep, eo); return r ? visibleRects(r) : []; },
    caretRect: function (path, offset) { var q = caretRect(path, offset); return q ? [q.left, q.top, q.width, q.height] : null; },
    hit: hit,
    blockRect: function (path) {
      var el = elementAt(path);
      if (!el) { return null; }
      var q = el.getBoundingClientRect();
      return [q.left, q.top, q.width, q.height];
    },
    textMap: textMap
  };
})();
