// A dinner's menu in a pop-up over the page (as on the public dinner maps), instead of a new tab.
//   NinesMenuViewer.open(menuUrl, title)
// menuUrl is club_events.menu_url: an https link (a Google Drive file opens in Drive's preview), or a path
// in the private "menus" bucket ("menus/<club slug>/<file>"), opened through a link that expires in 5 minutes.
// A PDF shows in a frame, a photo as an image. "Open in a new tab" stays at hand, for phones that show only
// the first page of a PDF in a frame. Used by the members' map (js/recos.js) and the dinner dashboard.
(function () {
  'use strict';

  var N = window.Nines;
  if (!N || N.loadFailed) return;
  var el = N.el;
  var T = function (s) { return window.NinesI18n ? window.NinesI18n.translate(s) : s; };
  var dialog = null, body = null, titleNode = null, newTab = null;

  function build() {
    titleNode = el('h2', { className: 'menu-view-title', id: 'menu-view-title', 'data-no-i18n': true });
    newTab = el('a', { className: 'button secondary small', id: 'menu-view-tab', target: '_blank', rel: 'noopener', href: '#', text: 'Open in a new tab' });
    var close = el('button', { type: 'button', className: 'icon-button', id: 'menu-view-close', 'aria-label': 'Close', title: 'Close' });
    close.innerHTML = '<svg viewBox="0 0 24 24" width="22" height="22" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><line x1="18" y1="6" x2="6" y2="18"/><line x1="6" y1="6" x2="18" y2="18"/></svg>';
    body = el('div', { className: 'menu-view-body' });
    dialog = el('dialog', { className: 'menu-view', id: 'menu-view', 'aria-labelledby': 'menu-view-title' }, [
      el('div', { className: 'menu-view-head' }, [titleNode, el('div', { className: 'menu-view-actions' }, [newTab, close])]),
      body
    ]);
    document.body.appendChild(dialog);
    close.autofocus = true;   // the dialog opens with focus on Close, not on the new-tab link
    close.addEventListener('click', function () { dialog.close(); });
    dialog.addEventListener('click', function (e) { if (e.target === dialog) dialog.close(); });   // tap outside
    dialog.addEventListener('close', function () { body.replaceChildren(); });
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
      if (!frame) { window.open(url, '_blank', 'noopener'); return; }   // another site: it may refuse a frame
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
    body.replaceChildren(isImage(url)
      ? el('img', { className: 'menu-view-image', src: href, alt: T('Menu') })
      : el('iframe', { className: 'menu-view-frame', src: frame || href, title: T('Menu') }));
  }

  window.NinesMenuViewer = { open: open };
})();
