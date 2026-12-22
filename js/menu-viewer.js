// A dinner's menu in a pop-up over the page (as on the public dinner maps), instead of a new tab.
//   NinesMenuViewer.open(menuUrl, title)
// menuUrl is club_events.menu_url: an https link (a Google Drive file opens in Drive's preview), or a path
// in the private "menus" bucket ("menus/<club slug>/<file>"), opened through a link that expires in 5 minutes.
// A PDF shows in a frame, a photo as an image. "Open in a new tab" stays at hand, for phones that show only
// the first page of a PDF in a frame. Used by the members' map (js/recos.js) and the dinner dashboard.
// Phones (touch screens up to 700px wide, or any coarse pointer): a PDF inside a frame shows at its printed
// size with no zoom, so there each page is drawn by pdf.js (js/vendor/pdfjs, served from this site) at the
// width of the screen, and a photo likewise; pinch, double-tap and the - / + buttons zoom (1x to 4x), one
// finger scrolls. A Google Drive link opens in a new tab on phones (Drive's own viewer zooms).
(function () {
  'use strict';

  var N = window.Nines;
  if (!N || N.loadFailed) return;
  var el = N.el;
  var T = function (s) { return window.NinesI18n ? window.NinesI18n.translate(s) : s; };
  var dialog = null, body = null, titleNode = null, newTab = null, zoomButtons = null;

  function build() {
    titleNode = el('h2', { className: 'menu-view-title', id: 'menu-view-title', 'data-no-i18n': true });
    newTab = el('a', { className: 'button secondary small', id: 'menu-view-tab', target: '_blank', rel: 'noopener', href: '#', text: 'Open in a new tab' });
    var close = el('button', { type: 'button', className: 'icon-button', id: 'menu-view-close', 'aria-label': 'Close', title: 'Close' });
    close.innerHTML = '<svg viewBox="0 0 24 24" width="22" height="22" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><line x1="18" y1="6" x2="6" y2="18"/><line x1="6" y1="6" x2="18" y2="18"/></svg>';
    body = el('div', { className: 'menu-view-body' });
    zoomButtons = el('span', { className: 'menu-zoom-buttons' });
    dialog = el('dialog', { className: 'menu-view', id: 'menu-view', 'aria-labelledby': 'menu-view-title' }, [
      el('div', { className: 'menu-view-head' }, [titleNode, el('div', { className: 'menu-view-actions' }, [zoomButtons, newTab, close])]),
      body
    ]);
    document.body.appendChild(dialog);
    close.autofocus = true;   // the dialog opens with focus on Close, not on the new-tab link
    close.addEventListener('click', function () { dialog.close(); });
    dialog.addEventListener('click', function (e) { if (e.target === dialog) dialog.close(); });   // tap outside
    dialog.addEventListener('close', function () { body.replaceChildren(); });
  }

  var SCRIPT = document.currentScript && document.currentScript.src;
  function phone() { return window.matchMedia('(max-width: 700px), (pointer: coarse)').matches; }
  var pdfjs = null;
  async function loadPdfjs() {
    if (pdfjs) return pdfjs;
    var base = new URL('vendor/pdfjs/', SCRIPT || window.location.href);
    var lib = await import(new URL('pdf.min.js', base).href);
    lib.GlobalWorkerOptions.workerSrc = new URL('pdf.worker.min.js', base).href;
    pdfjs = lib;
    return lib;
  }

  // ---- Phones: pages fitted to the width, with our own zoom ----
  var ZMIN = 1, ZMAX = 4;
  function zoomer() {
    var pages = el('div', { className: 'menu-pages' });
    var scroller = el('div', { className: 'menu-scroll' }, [pages]);
    var minus = el('button', { type: 'button', className: 'icon-button menu-zoom', id: 'menu-zoom-out', 'aria-label': 'Zoom out', title: 'Zoom out', text: '−' });
    var plus = el('button', { type: 'button', className: 'icon-button menu-zoom', id: 'menu-zoom-in', 'aria-label': 'Zoom in', title: 'Zoom in', text: '+' });
    var z = 1;
    // zoom to n, keeping the point (cx, cy) of the scroller (default: its centre) where it is
    function setZoom(n, cx, cy) {
      n = Math.max(ZMIN, Math.min(ZMAX, n));
      if (cx === undefined) { cx = scroller.clientWidth / 2; cy = scroller.clientHeight / 2; }
      var x = (scroller.scrollLeft + cx) / z, y = (scroller.scrollTop + cy) / z;
      z = n;
      pages.style.width = (z * 100) + '%';   // CSSOM: allowed by the page's policy
      scroller.scrollLeft = x * z - cx;
      scroller.scrollTop = y * z - cy;
      minus.disabled = z <= ZMIN + 0.01; plus.disabled = z >= ZMAX - 0.01;
    }
    minus.addEventListener('click', function () { setZoom(z / 1.5); });
    plus.addEventListener('click', function () { setZoom(z * 1.5); });
    // pinch with two fingers; one finger scrolls natively
    var pinch = null, lastTap = 0;
    function pt(e, i) { var r = scroller.getBoundingClientRect(); return { x: e.touches[i].clientX - r.left, y: e.touches[i].clientY - r.top }; }
    function dist(a, b) { return Math.hypot(a.x - b.x, a.y - b.y); }
    scroller.addEventListener('touchstart', function (e) {
      if (e.touches.length === 2) {
        var a = pt(e, 0), b = pt(e, 1);
        pinch = { d: dist(a, b) || 1, z: z };
        e.preventDefault();
      } else if (e.touches.length === 1) {
        var now = Date.now();
        if (now - lastTap < 300) {   // double tap: in to 2.5x there, or back out to the width
          var p = pt(e, 0);
          setZoom(z > 1.2 ? 1 : 2.5, p.x, p.y);
          e.preventDefault();
          lastTap = 0;
        } else lastTap = now;
      }
    }, { passive: false });
    scroller.addEventListener('touchmove', function (e) {
      if (!pinch || e.touches.length !== 2) return;
      var a = pt(e, 0), b = pt(e, 1);
      setZoom(pinch.z * dist(a, b) / pinch.d, (a.x + b.x) / 2, (a.y + b.y) / 2);
      e.preventDefault();
    }, { passive: false });
    scroller.addEventListener('touchend', function (e) { if (e.touches.length < 2) pinch = null; });
    setZoom(1);
    return { scroller: scroller, pages: pages, buttons: [minus, plus], zoom: function () { return z; }, setZoom: setZoom };
  }

  async function drawPdf(href, zm) {
    var lib = await loadPdfjs();
    var doc = await lib.getDocument({ url: href, isEvalSupported: false }).promise;
    var width = zm.scroller.clientWidth || 360;
    var dpr = Math.min(window.devicePixelRatio || 1, 3);
    for (var i = 1; i <= doc.numPages; i++) {
      var page = await doc.getPage(i);
      var base = page.getViewport({ scale: 1 });
      // sharp up to about 2.5x zoom, without huge canvases
      var px = Math.min(2600, Math.round(width * dpr * 2.5));
      var vp = page.getViewport({ scale: px / base.width });
      var canvas = el('canvas', { className: 'menu-page', 'aria-label': T('Menu') + ' ' + i + ' / ' + doc.numPages });
      canvas.width = Math.round(vp.width); canvas.height = Math.round(vp.height);
      zm.pages.appendChild(canvas);
      await page.render({ canvasContext: canvas.getContext('2d'), viewport: vp }).promise;
    }
  }

  function isImage(path) { return /\.(jpe?g|png|webp|heic)(\?|$)/i.test(path); }

  // a Google Drive "view" link -> its preview page, which can sit in a frame
  function drivePreview(url) {
    var m = /^https:\/\/drive\.google\.com\/file\/d\/([A-Za-z0-9_-]+)/.exec(url);
    return m ? 'https://drive.google.com/file/d/' + m[1] + '/preview' : null;
  }

  async function open(url, title) {
    if (!url) return;
    if (!dialog) build();
    titleNode.textContent = title || T('Menu');
    body.replaceChildren(el('p', { className: 'muted menu-view-wait', text: 'Loading…' }));
    var href = url, frame = null;
    if (/^https:\/\//.test(url)) {
      frame = drivePreview(url);
      // another site (it may refuse a frame), or Drive on a phone (its own viewer zooms): a new tab
      if (!frame || phone()) { window.open(url, '_blank', 'noopener'); return; }
    }
    if (typeof dialog.showModal === 'function') dialog.showModal(); else dialog.setAttribute('open', '');
    if (!frame) {
      var r = await N.client.storage.from('menus').createSignedUrl(url.replace(/^menus\//, ''), 300);
      if (r.error || !r.data || !r.data.signedUrl) {
        body.replaceChildren(el('p', { className: 'message error', text: T('Could not open the menu.') + ' ' + T(N.friendlyError(r.error)) }));
        newTab.hidden = true;
        return;
      }
      href = r.data.signedUrl;
    }
    newTab.hidden = false;
    newTab.href = href;
    zoomButtons.replaceChildren();
    if (!frame && phone()) {
      var zm = zoomer();
      body.replaceChildren(zm.scroller);
      zoomButtons.replaceChildren.apply(zoomButtons, zm.buttons);
      try {
        if (isImage(url)) zm.pages.appendChild(el('img', { className: 'menu-page', src: href, alt: T('Menu') }));
        else await drawPdf(href, zm);
      } catch (e) {
        body.replaceChildren(el('p', { className: 'message error', text: T('Could not open the menu.') }));
        zoomButtons.replaceChildren();
      }
      return;
    }
    body.replaceChildren(isImage(url)
      ? el('img', { className: 'menu-view-image', src: href, alt: T('Menu') })
      : el('iframe', { className: 'menu-view-frame', src: frame || href, title: T('Menu') }));
  }

  window.NinesMenuViewer = { open: open };
})();
