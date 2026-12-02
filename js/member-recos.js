// A member's recos, and the member card for people outside their club (js/member-recos.js).
//   NinesMemberRecos.countButton(profileId, shortName, count) -> the fork icon + number button
//       (44px target; "0" greyed; aria-label "12 recos by Jean-Baptiste S."); a tap opens the panel
//   NinesMemberRecos.fillCounts(container)  every [data-reco-count="<profile id>"] slot inside gets its
//       button, from ONE member_reco_counts() call (hidden / former members: no button)
//   NinesMemberRecos.open(profileId)        the panel: bottom sheet on phones, side panel on computers
// Everything comes from the database, which decides per viewer (migration 019):
//   member_card(id)  kind 'full'  -> the person's directory card in a club the viewer shares
//                    kind 'simplified' -> ONLY short name, clubs they post from, a blurred 24 px photo
//                    (<id>/blur.jpg; the original photo cannot be opened by these viewers), follow state
//   member_recos(id) their recos the viewer may see, newest first; the count is the same query counted
//   member_follows   Follow / Following (a member adds or removes only their own rows)
(function () {
  'use strict';

  var N = window.Nines;
  if (!N || N.loadFailed) return;
  var el = N.el;
  var fr = N.lang === 'fr';
  var T = function (s) { return window.NinesI18n ? (window.NinesI18n.translate(s) || s) : s; };
  var BUCKET = 'headshots';
  var dateFormat = new Intl.DateTimeFormat(fr ? 'fr-FR' : 'en-GB', { day: 'numeric', month: 'short', year: 'numeric' });

  // a fork, drawn as a stroke icon (no emoji)
  var FORK = '<svg viewBox="0 0 24 24" width="18" height="18" aria-hidden="true" focusable="false"><path d="M7 3v7a2.5 2.5 0 0 0 5 0V3M9.5 3v18M17 3c-1.7 1.2-2.5 3.6-2.5 6.5V13h2.5v8" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/></svg>';

  // Michelin stars next to a restaurant's name: n small gold star icons (1 to 3), labelled for screen readers
  var STAR = '<svg viewBox="0 0 24 24" width="14" height="14" aria-hidden="true" focusable="false"><path d="M12 2.8l2.7 5.6 6.1.9-4.4 4.3 1 6.1L12 16.8l-5.4 2.9 1-6.1-4.4-4.3 6.1-.9z" fill="currentColor"/></svg>';
  function michelin(n) {
    n = Number(n) || 0;
    if (n < 1) return null;
    n = Math.min(n, 3);
    var label = fr ? (n === 1 ? '1 étoile Michelin' : n + ' étoiles Michelin') : (n === 1 ? '1 Michelin star' : n + ' Michelin stars');
    var span = el('span', { className: 'michelin', role: 'img', 'aria-label': label, title: label, 'data-no-i18n': true });
    for (var i = 0; i < n; i++) span.insertAdjacentHTML('beforeend', STAR);
    return span;
  }

  function recosLabel(n, name) {
    if (fr) return n + (n === 1 ? ' reco de ' : ' recos de ') + name;
    return n + (n === 1 ? ' reco by ' : ' recos by ') + name;
  }

  function countButton(profileId, shortName, count) {
    var b = el('button', { type: 'button', className: 'reco-count' + (count ? '' : ' is-zero'), 'data-no-i18n': true,
                           'aria-label': recosLabel(count, shortName), title: recosLabel(count, shortName) });
    b.insertAdjacentHTML('afterbegin', FORK);
    b.appendChild(el('span', { className: 'reco-count-n', text: String(count) }));
    b.addEventListener('click', function (e) { e.preventDefault(); e.stopPropagation(); open(profileId); });
    return b;
  }

  // one call for every slot on the page
  async function fillCounts(container) {
    var slots = Array.prototype.slice.call((container || document).querySelectorAll('[data-reco-count]:not([data-filled])'));
    var ids = slots.map(function (s) { return s.getAttribute('data-reco-count'); }).filter(function (v, i, a) { return v && a.indexOf(v) === i; });
    if (!ids.length) return;
    var r = await N.client.rpc('member_reco_counts', { p_profiles: ids });
    if (r.error) return;   // e.g. migration 019 not run yet: no buttons
    var byId = {};
    (r.data || []).forEach(function (row) { byId[row.profile_id] = row.reco_count; });
    slots.forEach(function (s) {
      var id = s.getAttribute('data-reco-count');
      s.setAttribute('data-filled', '');
      if (!Object.prototype.hasOwnProperty.call(byId, id)) return;   // hidden or former: nothing
      s.replaceChildren(countButton(id, s.getAttribute('data-name') || '', byId[id]));
    });
  }

  // ---- the panel ----
  var panel = null, backdrop = null, bodyNode = null, lastFocus = null, seq = 0;
  function ensurePanel() {
    if (panel) return;
    backdrop = el('div', { className: 'member-sheet-backdrop', hidden: true });
    backdrop.addEventListener('click', close);
    var closeButton = el('button', { type: 'button', className: 'member-sheet-close', 'aria-label': T('Close'), text: '×' });
    closeButton.addEventListener('click', close);
    bodyNode = el('div', { className: 'member-sheet-body' });
    panel = el('aside', { className: 'member-sheet', role: 'dialog', 'aria-modal': 'true', 'aria-label': T('Member'), hidden: true, tabindex: '-1' },
      [closeButton, bodyNode]);
    document.body.appendChild(backdrop);
    document.body.appendChild(panel);
    document.addEventListener('keydown', function (e) { if (e.key === 'Escape' && !panel.hidden) close(); });
  }
  function close() {
    if (!panel || panel.hidden) return;
    panel.hidden = true;
    backdrop.hidden = true;
    document.body.classList.remove('has-member-sheet');
    if (lastFocus && lastFocus.focus) lastFocus.focus();
  }

  async function signed(path) {
    if (!path) return null;
    var r = await N.client.storage.from(BUCKET).createSignedUrl(path, 3600);
    return r.error || !r.data ? null : r.data.signedUrl;
  }

  function followButton(card) {
    var on = !!card.following;
    var b = el('button', { type: 'button', className: 'button ' + (on ? 'secondary' : '') + ' follow-button', 'aria-pressed': String(on), text: on ? 'Following' : 'Follow' });
    b.addEventListener('click', async function () {
      b.disabled = true;
      var me = window.NinesMemberRecos.me;
      var r = on
        ? await N.client.from('member_follows').delete().eq('follower_id', me).eq('followed_id', card.profile_id)
        : await N.client.from('member_follows').insert({ follower_id: me, followed_id: card.profile_id });
      b.disabled = false;
      if (r.error) { b.title = N.friendlyError(r.error); return; }
      on = !on;
      b.textContent = T(on ? 'Following' : 'Follow');
      b.setAttribute('aria-pressed', String(on));
      b.className = 'button ' + (on ? 'secondary' : '') + ' follow-button';
    });
    return b;
  }

  function recoList(rows) {
    if (!rows.length) return el('p', { className: 'muted', text: 'No recos yet' });
    return el('ul', { className: 'member-reco-list' }, rows.map(function (r) {
      var href = 'recos.html?venue=' + encodeURIComponent(r.venue_id);
      return el('li', null, [
        el('a', { className: 'member-reco', href: href }, [
          el('span', { className: 'member-reco-name' }, [el('span', { 'data-no-i18n': true, text: r.venue_name }), michelin(r.michelin_stars)]),
          el('span', { className: 'member-reco-meta muted', 'data-no-i18n': true, text: [r.area, dateFormat.format(new Date(r.created_at))].filter(Boolean).join(' · ') }),
          el('span', { className: 'member-reco-body', 'data-no-i18n': true, text: r.body })
        ]),
        el('a', { className: 'member-reco-map', href: href, text: 'See on map' })
      ]);
    }));
  }

  async function open(profileId) {
    ensurePanel();
    var mine = ++seq;
    lastFocus = document.activeElement;
    bodyNode.replaceChildren(el('p', { className: 'muted', text: 'Loading…' }));
    panel.hidden = false;
    backdrop.hidden = false;
    document.body.classList.add('has-member-sheet');
    panel.focus();
    var results = await Promise.all([
      N.client.rpc('member_card', { p_profile: profileId }),
      N.client.rpc('member_recos', { p_profile: profileId })
    ]);
    if (mine !== seq) return;
    var card = !results[0].error && results[0].data && results[0].data[0];
    if (!card) { bodyNode.replaceChildren(el('p', { className: 'muted', text: 'This member is not available.' })); return; }
    var recos = results[1].error ? [] : (results[1].data || []);
    var clubNames = (card.clubs || []).map(function (c) { return c.name; }).join(' · ');
    var parts = [];

    if (card.kind === 'full' && card.full_club_id) {
      // the person's full card, exactly as in that club's directory
      var d = await N.client.rpc('directory', { p_club: card.full_club_id });
      if (mine !== seq) return;
      var row = !d.error && (d.data || []).find(function (x) { return x.profile_id === card.profile_id; });
      if (row && window.NinesPeople) {
        var urls = {};
        try { urls = await window.NinesPeople.signedPhotoUrls([row.photo_path]); } catch (e) { urls = {}; }
        if (mine !== seq) return;
        parts.push(window.NinesPeople.renderCard(row, urls[row.photo_path] || null, { headingTag: 'h2' }));
      } else {
        parts.push(el('h2', { className: 'member-sheet-name', 'data-no-i18n': true, text: card.short_name }));
      }
    } else {
      // simplified: blurred photo (a 24 px copy, never the original), short name, club
      var url = await signed(card.blur_path);
      if (mine !== seq) return;
      var face = url
        ? el('img', { className: 'avatar member-blur', src: url, alt: '', width: '96', height: '96' })
        : el('div', { className: 'avatar avatar-initials', 'aria-hidden': 'true', text: window.NinesPeople ? window.NinesPeople.initials(card.short_name) : '' });
      if (url) face.addEventListener('error', function () { face.replaceWith(el('div', { className: 'avatar avatar-initials', 'aria-hidden': 'true', text: window.NinesPeople ? window.NinesPeople.initials(card.short_name) : '' })); });
      parts.push(el('div', { className: 'member-sheet-head' }, [face, el('div', null, [
        el('h2', { className: 'member-sheet-name', 'data-no-i18n': true, text: card.short_name }),
        clubNames ? el('p', { className: 'muted', 'data-no-i18n': true, text: clubNames }) : null
      ])]));
    }
    if (!card.is_me && window.NinesMemberRecos.me) parts.push(el('div', { className: 'member-sheet-actions' }, [followButton(card)]));
    parts.push(el('h3', { className: 'member-sheet-recos-title' }, [
      el('span', { text: 'Recos' }), document.createTextNode(' '), el('span', { 'data-no-i18n': true, className: 'muted', text: '(' + recos.length + ')' })
    ]));
    parts.push(recoList(recos));
    bodyNode.replaceChildren.apply(bodyNode, parts);
    panel.setAttribute('aria-label', card.short_name);
  }

  window.NinesMemberRecos = { michelin: michelin, countButton: countButton, fillCounts: fillCounts, open: open, close: close, me: null,
    start: function (access) { this.me = access && access.profile ? access.profile.id : null; } };
})();
