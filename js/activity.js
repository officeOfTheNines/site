// Home page activity (members/index.html):
//   "Recent activity": recos and comments by others, from activity_feed(scope, club), with four views:
//                      [current club] = members of the current club; Partners = recos the clubs that
//                      partner with it shared (Partners or All visible level; hidden when it has no
//                      partners); All = every reco the member may see, from any club; Following.
//                      A caption says which.
//                      Flat list: round avatar (photo when the viewer shares a club with the author,
//                      initials otherwise), name, club tag (not in the club view), reco count, then
//                      "added Restaurant", postcode and date, and the description.
//   "My activity":     the member's own recos and comments, from my_reco_activity().
// The database decides what each member may see; this file only shows it. Each card opens the reco on
// the Recos map (recos.html?venue=<id>), centred with its card open.
(function () {
  'use strict';

  var N = window.Nines;
  if (!N || N.loadFailed) return;

  var el = N.el;
  var PAGE = 20;
  var fr = N.lang === 'fr';
  var dayMonth = new Intl.DateTimeFormat(fr ? 'fr-FR' : 'en-GB', { day: 'numeric', month: 'short' });
  var dayMonthYear = new Intl.DateTimeFormat(fr ? 'fr-FR' : 'en-GB', { day: 'numeric', month: 'short', year: 'numeric' });

  // "just now", "5m ago", "2h ago", "3d ago", then the date
  function ago(iso) {
    var t = new Date(iso);
    var s = Math.max(0, (Date.now() - t.getTime()) / 1000);
    if (s < 60) return 'just now';
    if (s < 3600) return Math.floor(s / 60) + 'm ago';
    if (s < 86400) return Math.floor(s / 3600) + 'h ago';
    if (s < 7 * 86400) return Math.floor(s / 86400) + 'd ago';
    return (t.getFullYear() === new Date().getFullYear() ? dayMonth : dayMonthYear).format(t);
  }

  function price(n) { return n > 0 ? (fr ? '€' : '£').repeat(Math.min(n, 4)) : null; }

  // Initials for the avatar: "James LF" -> "JL", "Jean-Baptiste S." -> "JS"
  function initials(name) {
    var words = String(name || '').split(/\s+/).map(function (w) { return w.replace(/[^\p{L}]/gu, ''); }).filter(Boolean);
    return words.slice(0, 2).map(function (w) { return w.charAt(0).toUpperCase(); }).join('') || '?';
  }

  // One flat item. mine = the member's own activity ("You added ..."): no avatar, no name.
  // showClub = the club tag next to the name (not in the club view, where every item is that club's).
  function card(ev, mine, showClub) {
    var verb = mine
      ? (ev.event_type === 'reco_added' ? 'You added' : 'You commented on')
      : (ev.event_type === 'reco_added' ? 'added' : 'commented on');
    var line = el('p', { className: 'feed-line' }, [el('span', { className: 'muted', text: verb }), document.createTextNode(' '),
      el('strong', { 'data-no-i18n': true, text: ev.venue_name })]);
    // stars = the restaurant's Michelin stars (icons next to its name)
    var mich = window.NinesMemberRecos && window.NinesMemberRecos.michelin(ev.stars);
    if (mich) line.appendChild(mich);

    var meta = el('p', { className: 'activity-meta' });
    [ev.area, price(ev.price_level)].filter(Boolean).forEach(function (part) {
      meta.appendChild(el('span', { 'data-no-i18n': true, text: part }));
    });
    // the reco's level when it is not the usual Partners (migration 025)
    var level = { me: 'Only me', club: 'My club', all: 'All visible' }[ev.visibility];
    if (mine && level) meta.appendChild(el('span', { text: level }));
    meta.appendChild(el('time', { datetime: ev.created_at, title: dayMonthYear.format(new Date(ev.created_at)), text: ago(ev.created_at) }));

    var link = el('a', { className: 'feed-link', href: 'recos.html?venue=' + encodeURIComponent(ev.venue_id) }, [
      line, meta,
      ev.snippet ? el('p', { className: 'activity-snippet', 'data-no-i18n': true, text: ev.snippet }) : null
    ]);
    if (mine) return el('li', { className: 'feed-item feed-item-mine' }, [el('div', { className: 'feed-body' }, [link])]);

    // who wrote it: a visible member's name opens their recos (js/member-recos.js); their reco count
    var name = ev.author_id && window.NinesMemberRecos
      ? el('button', { type: 'button', className: 'activity-author activity-author-link', 'data-no-i18n': true, text: ev.author_label })
      : el('span', { className: 'activity-author', 'data-no-i18n': true, text: ev.author_label });
    if (name.tagName === 'BUTTON') name.addEventListener('click', function () { window.NinesMemberRecos.open(ev.author_id); });
    var who = el('div', { className: 'feed-who' }, [
      name,
      showClub && ev.club_name ? el('span', { className: 'feed-club', 'data-no-i18n': true, text: ev.club_name }) : null,
      ev.author_id ? el('span', { className: 'reco-count-slot feed-count', 'data-reco-count': ev.author_id, 'data-name': ev.author_label }) : null
    ]);
    // photo only when the database sends its path (the viewer shares a club with the author), else initials
    var avatar = el('span', { className: 'feed-avatar', 'aria-hidden': 'true', 'data-no-i18n': true, text: initials(ev.author_label) });
    if (ev.author_photo) avatar.setAttribute('data-photo', ev.author_photo);
    return el('li', { className: 'feed-item' }, [avatar, el('div', { className: 'feed-body' }, [who, link])]);
  }

  // Swap initials for photos, with one signed-link request for the page of items just added
  async function fillPhotos(list) {
    var slots = Array.prototype.slice.call(list.querySelectorAll('.feed-avatar[data-photo]:not([data-filled])'));
    if (!slots.length || !window.NinesPeople) return;
    slots.forEach(function (s) { s.setAttribute('data-filled', ''); });
    var urls = {};
    try { urls = await window.NinesPeople.signedPhotoUrls(slots.map(function (s) { return s.getAttribute('data-photo'); })); } catch (e) { return; }
    slots.forEach(function (s) {
      var url = urls[s.getAttribute('data-photo')];
      if (!url) return;
      var img = el('img', { src: url, alt: '', width: '40', height: '40' });
      img.addEventListener('error', function () { img.remove(); s.classList.remove('has-photo'); });
      s.classList.add('has-photo');
      s.appendChild(img);
    });
  }

  // A list that loads PAGE items at a time ("Load more" asks for items older than the last one).
  function feedList(opts) {
    var list = document.getElementById(opts.list);
    var more = document.getElementById(opts.more);
    var loading = document.getElementById(opts.loading);
    var empty = document.getElementById(opts.empty);
    var error = document.getElementById(opts.error);
    var last = null;
    var seq = 0;

    async function load(reset) {
      var mySeq = ++seq;
      if (reset) { list.replaceChildren(); last = null; empty.hidden = true; }
      error.textContent = '';
      more.hidden = true;
      loading.hidden = false;
      try {
        var result = await opts.fetch(PAGE, last);
        if (mySeq !== seq) return; // a newer request (for example the toggle) took over
        if (result.error) throw result.error;
        var rows = result.data || [];
        var showClub = opts.showClub ? opts.showClub() : false;
        rows.forEach(function (ev) { list.appendChild(card(ev, opts.mine, showClub)); });
        if (window.NinesMemberRecos) window.NinesMemberRecos.fillCounts(list);
        if (!opts.mine) fillPhotos(list);
        if (rows.length) last = rows[rows.length - 1].created_at;
        empty.hidden = list.children.length > 0;
        more.hidden = rows.length < PAGE;
      } catch (e) {
        if (mySeq !== seq) return;
        error.textContent = 'Could not load the activity. ' + N.friendlyError(e);
        more.hidden = !last;
      } finally {
        if (mySeq === seq) loading.hidden = true;
      }
    }
    more.addEventListener('click', function () { load(false); });
    return { load: load };
  }

  // ---- The four views ----
  // club = members of the current club; partners = what its partner clubs shared; all = every reco the
  // member may see (their clubs, partners, All visible recos of any club); following. The database scope for each, and the choice remembered per member.
  var VIEWS = [
    { key: 'club', scope: 'my_clubs' },
    { key: 'partners', scope: 'partner_clubs', label: 'Partners' },
    { key: 'all', scope: 'visible', label: 'All' },
    { key: 'following', scope: 'following', label: fr ? 'Suivis' : 'Following', own: true }
  ];
  function viewKey(userId) { return 'nines.feed.' + (userId || 'anyone'); }
  function readView(userId) {
    try {
      var v = window.localStorage.getItem(viewKey(userId));
      if (VIEWS.some(function (x) { return x.key === v; })) return v;
      // the old "My clubs | All clubs | Following" choice
      var old = window.localStorage.getItem('nines.scope.' + (userId || 'anyone'));
      return old === 'following' ? 'following' : old === 'all_clubs' ? 'all' : 'club';
    } catch (e) { return 'club'; }
  }
  function saveView(userId, v) {
    try { window.localStorage.setItem(viewKey(userId), v); } catch (e) { /* not remembered */ }
  }

  // The caption under the title: what the view shows
  function caption(node, view, clubName, partners) {
    var parts;
    if (view === 'club') parts = [el('span', { text: 'Recos from members of' }), ' ', el('span', { 'data-no-i18n': true, text: clubName })];
    else if (view === 'partners') parts = [el('span', { text: 'Shared by partner clubs:' }), ' ',
      el('span', { 'data-no-i18n': true, text: partners.map(function (p) { return p.name; }).join(', ') })];
    else if (view === 'all') parts = [el('span', { text: 'Every reco you can see, from any club' })];
    else parts = [el('span', { text: 'Members you follow, from any club you can see' })];
    node.replaceChildren.apply(node, parts.map(function (p) { return typeof p === 'string' ? document.createTextNode(p) : p; }));
  }

  // A segmented control (radio group), arrow keys move between options; options can be hidden
  function viewControl(container, current, onChange) {
    var group = el('div', { className: 'scope-toggle', role: 'radiogroup', 'aria-label': 'Show recos from' });
    var buttons = VIEWS.map(function (v) {
      var b = el('button', { type: 'button', className: 'scope-option', role: 'radio', 'data-view': v.key });
      if (v.label) b.textContent = v.label;
      if (v.own || v.key === 'club') b.setAttribute('data-no-i18n', '');   // the club's name; Following has its own French
      b.addEventListener('click', function () { choose(v.key); });
      b.addEventListener('keydown', function (e) {
        if (['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown'].indexOf(e.key) === -1) return;
        e.preventDefault();
        var shown = buttons.filter(function (x) { return !x.hidden; });
        var i = shown.indexOf(b), step = e.key === 'ArrowLeft' || e.key === 'ArrowUp' ? -1 : 1;
        var next = shown[(i + step + shown.length) % shown.length];
        choose(next.getAttribute('data-view'));
        next.focus();
      });
      group.appendChild(b);
      return b;
    });
    function paint() {
      buttons.forEach(function (b) {
        var on = b.getAttribute('data-view') === current;
        b.setAttribute('aria-checked', on ? 'true' : 'false');
        b.tabIndex = on ? 0 : -1;
      });
    }
    function choose(key) {
      if (key === current) return;
      current = key;
      paint();
      onChange(key);
    }
    paint();
    container.replaceChildren(group);
    return {
      setClub: function (name) { buttons[0].textContent = name; },
      showPartners: function (yes) { buttons[1].hidden = !yes; },
      value: function () { return current; },
      set: function (key) { current = key; paint(); }
    };
  }

  function start(access) {
    var section = document.getElementById('activity-section');
    if (!section) return;
    section.hidden = false;
    var userId = access.session && access.session.user && access.session.user.id;
    var view = readView(userId);
    var partners = [];
    if (window.NinesMemberRecos) window.NinesMemberRecos.start(access);
    var captionNode = document.getElementById('activity-caption');
    function club() { return window.NinesClubSwitch ? window.NinesClubSwitch.get() : { club_id: N.clubId, name: N.clubName }; }
    function scopeOf(v) { return VIEWS.filter(function (x) { return x.key === v; })[0].scope; }

    var feed = feedList({
      list: 'activity-list', more: 'activity-more', loading: 'activity-loading', empty: 'activity-empty', error: 'activity-error',
      mine: false,
      showClub: function () { return view !== 'club'; },
      fetch: function (limit, before) {
        return N.client.rpc('activity_feed', { p_scope: scopeOf(view), p_limit: limit, p_before: before, p_club: club().club_id });
      }
    });
    var control = viewControl(document.getElementById('activity-scope'), view, function (v) {
      view = v;
      saveView(userId, v);
      caption(captionNode, view, club().name, partners);
      feed.load(true);
    });

    // the current club: its name on the first option, and its partners (none: no Partners option)
    var clubSeq = 0;
    async function useClub() {
      var mine = ++clubSeq;
      var c = club();
      control.setClub(c.name);
      var r = await N.client.rpc('club_partners', { p_club: c.club_id });
      if (mine !== clubSeq) return;
      partners = r.error ? [] : (r.data || []);
      control.showPartners(partners.length > 0);
      if (view === 'partners' && !partners.length) { view = 'club'; control.set('club'); }
      caption(captionNode, view, c.name, partners);
      feed.load(true);
    }
    useClub();
    if (window.NinesClubSwitch) window.NinesClubSwitch.onChange(useClub);

    var mineSection = document.getElementById('my-activity-section');
    if (access.profile && mineSection) {
      mineSection.hidden = false;
      feedList({
        list: 'my-activity-list', more: 'my-activity-more', loading: 'my-activity-loading', empty: 'my-activity-empty', error: 'my-activity-error',
        mine: true,
        fetch: function (limit, before) {
          return N.client.rpc('my_reco_activity', { p_limit: limit, p_before: before });
        }
      }).load(true);
    }
  }

  window.NinesActivity = { start: start, ago: ago };
})();
