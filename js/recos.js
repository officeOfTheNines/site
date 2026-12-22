// Recos (members/recos.html): members' restaurant recommendations on their own map.
// Separate from the club's dinner map. What each person sees is decided by the database
// (reco_feed(), add_reco(), find_reco_place() and row-level security): this page only shows it.
(function () {
  'use strict';

  var N = window.Nines;
  if (!N || N.loadFailed || !window.L || !window.NinesPlaces) {
    window.NinesPageLoadFailed();
    return;
  }

  var client = N.client;
  var el = N.el;
  // the ruler, left to right (migration 025); it starts on the person's own default, else the posting club's
  var VISIBILITY = ['me', 'club', 'partners', 'all'];
  var VISIBILITY_TEXT = {
    all: 'All visible: members of every club can see it.',
    partners: 'Partners: members of the club you post as and of its partner clubs can see it.',
    club: 'My club: only members of the club you post as can see it.',
    me: 'Only me: nobody else can see it.'
  };
  // the small label on a reco ("Partners", the usual level, has none)
  var VISIBILITY_LABEL = { me: 'Only me', club: 'My club', all: 'All visible' };
  // Each club's map home: where the map opens and returns to (club switch, Recos <-> Dinners). Read from
  // clubs (map_center_lat, map_center_lng, map_default_zoom, migration 015); these are only used when the
  // database has no value yet (or cannot be read): central London and central Paris.
  var HOMES = { 1: { lat: 51.5074, lng: -0.1278, zoom: 12 }, 2: { lat: 48.8566, lng: 2.3522, zoom: 12 } };
  var HOME_FLY_S = 0.6;      // the short animation when the map goes home
  // Where the back arrow goes: this club's member home (club news and recent activity).
  // Change it here if the home page moves.
  var BACK_URL = 'index.html';
  var LONG_PRESS_MS = 500;   // hold this long on the map to add a reco there (not on phones: + only)
  // Phones: the same breakpoint as the card sheet (700px). No + / − buttons (pinch and double-tap zoom) and
  // no adding by long-press, so a double-tap or a held tap only ever zooms.
  function isPhone() { return window.matchMedia('(max-width: 700px)').matches; }
  var PRESS_SLOP_PX = 8;     // moving further than this cancels the press (it is a drag)
  var NEARBY_M = 40;         // a long-press this close to a pin offers to add to that restaurant
  var TIP_KEY = 'nines.recos.longPressTipDismissed';
  // CARTO basemap key, the same one the dinner map uses. It is a browser key, so it is public by design;
  // the domains allowed to use it are set in the CARTO dashboard.
  var TILES = 'https://{s}.basemaps.cartocdn.com/dark_all/{z}/{x}/{y}{r}.png?key=cb1_4qad_1_15e6672081357063faf80bbe';
  var ATTRIBUTION = '© <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> © <a href="https://carto.com/attributions">CARTO</a>';
  var dateFormat = new Intl.DateTimeFormat(N.lang === 'fr' ? 'fr-FR' : 'en-GB', { day: 'numeric', month: 'short', year: 'numeric' });
  var collator = new Intl.Collator(N.lang === 'fr' ? 'fr' : 'en-GB', { sensitivity: 'base' });

  var errorBox = document.getElementById('recos-error');
  var statusBox = document.getElementById('recos-status');
  var countNode = document.getElementById('recos-count');
  var emptyNode = document.getElementById('recos-empty');
  var searchInput = document.getElementById('recos-search');
  var searchClear = document.getElementById('recos-search-clear');
  var searchList = document.getElementById('recos-search-results');
  var tipNode = document.getElementById('recos-tip');
  var filterEmptyNode = document.getElementById('recos-filter-empty');

  var addOpen = document.getElementById('add-open');
  var addPanel = document.getElementById('add-panel');
  var queryInput = document.getElementById('place-query');
  var searchStatus = document.getElementById('search-status');
  var resultsNode = document.getElementById('search-results');
  var placeStep = document.getElementById('place-step');
  var queryStep = document.getElementById('query-step');
  var nameInput = document.getElementById('place-name');
  var addressInput = document.getElementById('place-address');
  var bodyInput = document.getElementById('reco-body');
  var bodyCount = document.getElementById('reco-count');
  var visibilityInput = document.getElementById('reco-visibility');
  var visibilityValue = document.getElementById('reco-visibility-value');
  var postAsRow = document.getElementById('post-as-row');
  var postAs = document.getElementById('post-as');
  var duplicateBox = document.getElementById('duplicate-box');
  var duplicateComments = document.getElementById('duplicate-comments');
  var submitButton = document.getElementById('reco-submit');
  var cancelButton = document.getElementById('add-cancel');
  var closeButton = document.getElementById('add-close');
  var nameHint = document.getElementById('place-name-hint');
  var differentButton = document.getElementById('duplicate-different');

  var editDialog = document.getElementById('edit-dialog');
  var editBody = document.getElementById('edit-body');
  var editVisibility = document.getElementById('edit-visibility');
  var editError = document.getElementById('edit-error');
  var editTags = document.getElementById('edit-tags');
  var tagsInput = document.getElementById('reco-tags');
  var deleteDialog = document.getElementById('delete-reco-dialog');

  var map = null;
  var markers = {};       // place id -> Leaflet marker
  var places = [];        // [{ id, name, address, lat, lng, comments: [...] }]
  var addMap = null;
  var addMarker = null;
  var chosen = null;      // the place being added: { name, address, lat, lng, external_id }
  var duplicate = null;   // a visible matching place, when found
  var homeClub = null;
  var canAdd = false;     // members with a profile; office accounts cannot post
  var pressMarker = null; // temporary marker where a long-press happened
  var userId = null;
  var forcedId = null;    // a place opened from a link stays on the map whatever the filters
  var filters = null;     // club, member, Trend, Michelin, tags, hide closed (js/reco-filters.js)
  var myName = null;
  var myProfileId = null;      // the member's full name (first in "My club members")
  var clubPeople = {};     // club id -> [{ id, name }]: members with a reco or support I can see (short names)
  var visibleClubs = [];   // [{ club_id, name, is_mine }]: my clubs, then my partner clubs (migration 025)
  var myDefaultVisibility = null;   // the person's own default (profiles), else the club's (clubDefaults)
  var clubDefaults = {};            // club id -> its default visibility
  var visibilityTouched = false;    // the slider was moved for this reco: a new "Post as" keeps it
  var focusId = null;     // a place being opened: its pin stays while the map moves there

  // Events mode: the current club's dinners instead of the recos (club_dinner_map)
  var MODE_KEY = 'nines.recos.mode';
  var mode = 'recos';            // 'recos' or 'events'
  var dinnerVenues = [];         // [{ id, name, address, lat, lng, scale, dinners: [newest first] }]
  var dinnerMarkers = {};        // venue id -> marker
  var dinnerClubId = null;       // whose dinners are loaded
  var photoDinners = {};         // event id -> true: the card gets "Add photos" (brigadiers of it, admins)
  var scoreMode = 'overall';     // overall | food | wine | atmosphere

  // Reco scores and pins (migration 021, js/reco-pins.js). Scores are computed by the database on each
  // load (restaurant_scores: recos, supports and dinners recommended afterwards, fading with time);
  // reco_settings holds the pin rules (floor, spacing, cells, base zoom). scoreFrom: count only the
  // recos and dinners, set by "Recos from" in the filters: '' (everything I can see), 'my_clubs',
  // 'partner_clubs', 'all' or 'club:<id>'; '' each time the map opens (not remembered).
  var SCORE_CLUB_KEY = 'nines.recos.scoreClub';   // the old remembered choice, cleared
  var pinSettings = { score_floor: 25, pin_spacing_px: 38, cell_px: 150, base_zoom: 12 };
  var scoreFrom = '';
  var cardFrom = '';             // the card's "Recos from" (starts as, and follows, the Filters' one)
  var clubNames = {};            // club id -> name (from clubs, for the score filter)
  var dinedVenues = {};          // venue id -> true when one of the member's clubs has dined there (gold pins)
  var venueClubDinners = {};     // venue id -> [{ club_id, club_name, dined_month }] any club (migration 023)
  try { window.localStorage.removeItem(SCORE_CLUB_KEY); } catch (e) { /* nothing kept */ }

  var statusTimer = null;
  function showError(text) { clearTimeout(statusTimer); statusBox.textContent = ''; errorBox.textContent = text || ''; }
  function showStatus(text) {
    errorBox.textContent = '';
    statusBox.textContent = text || '';
    clearTimeout(statusTimer);
    if (text) statusTimer = setTimeout(function () { statusBox.textContent = ''; }, 5000);
  }

  function fold(text) {
    return String(text || '').normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase();
  }

  function dbMessage(error) {
    var msg = String((error && error.message) || '');
    if (/permission denied|row-level security|not allowed/i.test(msg)) return 'You do not have permission to do that.';
    if (/body_shape/.test(msg)) return 'Please write a reco of 1 to 300 characters.';
    if (/name_shape/.test(msg)) return 'Please enter the restaurant\'s name.';
    return msg || N.friendlyError(error);
  }

  // Asks a <dialog> and resolves true when confirmed.
  // "#date-night, wine" -> { tags: ['date-night', 'wine'] } or { error } (the database checks the same rule)
  function readTags(text) {
    var parse = window.NinesRecoSupports && window.NinesRecoSupports.parseTags;
    if (!parse) return { tags: [] };
    var r = parse(text);
    if (r.bad.length) return { error: 'These tags do not work: ' + r.bad.join(' ') + '. Use lowercase words joined by hyphens.' };
    if (r.tags.length > 12) return { error: 'Please use 12 tags at most.' };
    return { tags: r.tags };
  }
  function tagsText(tags) { return (tags || []).map(function (t) { return '#' + t; }).join(' '); }

  function confirmDialog(dialog) {
    return new Promise(function (resolve) {
      function done() { dialog.removeEventListener('close', done); resolve(dialog.returnValue === 'confirm'); }
      dialog.returnValue = '';
      dialog.addEventListener('close', done);
      if (typeof dialog.showModal === 'function') dialog.showModal();
      else { dialog.returnValue = window.confirm(dialog.textContent.replace(/\s+/g, ' ').trim()) ? 'confirm' : 'cancel'; done(); }
    });
  }

  // ---- One comment line: "First L., Club name: description. 17 Nov 2026" ----

  function commentLine(c, withActions) {
    var body = String(c.body || '').trim();
    if (!/[.!?…]$/.test(body)) body += '.';
    var li = el('li', { className: 'reco-line', 'data-comment-id': c.comment_id });
    li.recoComment = c;   // for the supports under it (js/reco-supports.js)
    var text = el('p', { className: 'reco-text' });
    if (c.author_id && window.NinesMemberRecos) {
      var who = el('button', { type: 'button', className: 'reco-author reco-author-link', 'data-no-i18n': true, text: c.author_label });
      who.addEventListener('click', function (e) { e.stopPropagation(); window.NinesMemberRecos.open(c.author_id); });
      text.appendChild(who);
      text.appendChild(el('span', { className: 'reco-count-slot', 'data-reco-count': c.author_id, 'data-name': c.author_label }));
      text.appendChild(el('span', { className: 'reco-author', 'data-no-i18n': true, text: ', ' + c.club_name + ': ' }));
    } else {
      text.appendChild(el('span', { className: 'reco-author', 'data-no-i18n': true, text: c.author_label + ', ' + c.club_name + ': ' }));
    }
    text.appendChild(el('span', { 'data-no-i18n': true, text: body + ' ' }));
    text.appendChild(el('span', { className: 'reco-date', 'data-no-i18n': true, text: dateFormat.format(new Date(c.created_at)) }));
    li.appendChild(text);
    if (VISIBILITY_LABEL[c.visibility]) li.appendChild(el('span', { className: 'card-label', text: VISIBILITY_LABEL[c.visibility] }));
    if (withActions && (c.is_mine || c.can_delete)) {
      var actions = el('span', { className: 'reco-actions' });
      if (c.is_mine) {
        var edit = el('button', { type: 'button', className: 'button link', text: 'Edit' });
        edit.addEventListener('click', function () { editComment(c); });
        actions.appendChild(edit);
      }
      var del = el('button', { type: 'button', className: 'button link danger-link', text: 'Delete' });
      del.addEventListener('click', function () { deleteComment(c); });
      actions.appendChild(del);
      li.appendChild(actions);
    }
    return li;
  }

  // Cards: a Leaflet popup on desktop and tablet; on phones (up to 700px) the same card in a bottom sheet
  // that slides up, as on the public dinner map (js/card-sheet.js).
  // Selected marker: the pin whose card is open gets a subtle, slowly pulsing white halo and is raised above
  // the others (same size), and every other pin fades to 45%. Cleared completely when its card closes (tap on the empty map,
  // X, swipe down, Escape), when another pin is chosen, and on any change of view, club, score or redraw;
  // clearing also removes a link's dinner / venue id from the address bar so a refresh does not reselect it.
  // Dinner cards on wider screens: a panel down the right-hand side, as on the public dinner map (not a popup).
  var cardSheet = null;
  var sidePanel = null;
  var selected = null;
  var FOCUS_ZOOM = 16;
  var SIDE_WIDTH = 400;
  function bindCard(marker, contentFn, popupOptions, side) {
    marker.bindPopup(contentFn, popupOptions);
    marker.off('click', marker._openPopup, marker);   // our own click handler picks popup, panel or sheet
    marker.on('click', function () { showCard(marker); });
    marker.cardContent = contentFn;
    marker.sideCard = !!side;
  }
  function usesSide(marker) { return !!(marker && marker.sideCard && sidePanel && !(cardSheet && window.NinesCardSheet.isPhone())); }
  function makeSidePanel() {
    var panel = el('aside', { className: 'card-side', id: 'card-side', 'aria-label': 'Selected restaurant', hidden: true });
    var close = el('button', { type: 'button', className: 'card-side-close', 'aria-label': 'Close', title: 'Close', text: '✕' });
    var body = el('div', { className: 'card-side-body', 'aria-live': 'polite' });
    panel.appendChild(close);
    panel.appendChild(body);
    document.body.appendChild(panel);
    close.addEventListener('click', function () { closeSide(); clearSelection(); });
    document.addEventListener('keydown', function (e) { if (e.key === 'Escape' && !panel.hidden && !document.querySelector('dialog[open]')) { closeSide(); clearSelection(); } });
    return { panel: panel, body: body };
  }
  function openSide(node, keepScroll) {
    var top = keepScroll ? sidePanel.panel.scrollTop : 0;
    sidePanel.body.replaceChildren(node);
    sidePanel.panel.hidden = false;
    sidePanel.panel.scrollTop = top;
    document.body.classList.add('has-card-side');
  }
  function closeSide() {
    if (!sidePanel || sidePanel.panel.hidden) return;
    sidePanel.panel.hidden = true;
    sidePanel.body.replaceChildren();
    document.body.classList.remove('has-card-side');
  }
  // the pin must not sit under the panel: move the map left when it would
  function keepClearOfSide(marker) {
    var pt = map.latLngToContainerPoint(marker.getLatLng());
    var limit = map.getSize().x - SIDE_WIDTH - 48;
    if (pt.x > limit) map.panBy([pt.x - limit + 40, 0], { animate: !window.matchMedia('(prefers-reduced-motion: reduce)').matches });
  }
  function select(marker) {
    if (selected === marker) return;
    clearSelection();
    selected = marker;
    var node = marker.getElement();
    if (node) node.classList.add('is-selected');
    marker.setZIndexOffset(10000);
    map.getContainer().classList.add('has-selection');
  }
  function clearSelection() {
    focusId = null;
    if (map) map.getContainer().classList.remove('has-selection');
    if (!selected) return;
    var node = selected.getElement();
    if (node) node.classList.remove('is-selected');
    selected.setZIndexOffset(0);
    selected = null;
    var url = new URL(window.location.href);
    ['view', 'dinner', 'club', 'venue'].forEach(function (k) { url.searchParams.delete(k); });
    if (url.href !== window.location.href) window.history.replaceState(window.history.state, '', url.pathname + url.search + url.hash);
  }
  function showCard(marker, sheetOptions) {
    if (cardSheet && window.NinesCardSheet.isPhone()) {
      map.closePopup();
      closeSide();
      cardSheet.show(marker.cardContent(), marker.getLatLng(), sheetOptions);
    } else if (usesSide(marker)) {
      if (cardSheet) cardSheet.close();
      map.closePopup();
      select(marker);              // before the content, so a refit finds it selected
      openSide(marker.cardContent());
      if (!(sheetOptions && sheetOptions.noPan)) keepClearOfSide(marker);
      return;
    } else {
      if (cardSheet) cardSheet.close();
      closeSide();
      marker.openPopup();
    }
    select(marker);
  }
  // the open card again, with fresh content (e.g. new scores)
  function rerenderCard() {
    if (!selected) return;
    if (cardSheet && window.NinesCardSheet.isPhone()) { cardSheet.show(selected.cardContent(), selected.getLatLng(), { nudge: false, keepState: true }); return; }
    if (usesSide(selected) && sidePanel && !sidePanel.panel.hidden) { openSide(selected.cardContent(), true); return; }
    if (selected.isPopupOpen && selected.isPopupOpen()) { var popup = selected.getPopup(); popup.setContent(selected.cardContent()); popup.update(); }
  }
  function closeCards() {
    map.closePopup();
    closeSide();
    if (cardSheet) cardSheet.close();
    clearSelection();
  }
  // ---- The club's map home ----
  // Never another club's: the home of the current club only (the default only when nothing is known).
  function clubHome(clubId) {
    return HOMES[clubId] || HOMES[homeClub && homeClub.id] || HOMES[1];
  }
  async function loadHomes() {
    try {
      var result = await client.from('clubs').select('id, name, map_center_lat, map_center_lng, map_default_zoom');
      if (result.error) return;   // e.g. migration 015 not run yet: the defaults above
      (result.data || []).forEach(function (c) {
        if (c.name) clubNames[c.id] = c.name;
        if (typeof c.map_center_lat !== 'number' || typeof c.map_center_lng !== 'number') return;
        HOMES[c.id] = { lat: c.map_center_lat, lng: c.map_center_lng,
                        zoom: typeof c.map_default_zoom === 'number' ? c.map_default_zoom : 12 };
      });
    } catch (e) { /* the defaults above */ }
  }
  // Not while the member has a finger or the mouse on the map (panning, pinching), nor once they have
  // pressed "find me" (until they switch Recos / Dinners, which always goes home).
  var pointersOnMap = 0;
  var locatePressed = false;
  function memberIsMoving() {
    return pointersOnMap > 0 || (map.dragging && map.dragging.moving && map.dragging.moving());
  }
  function goHome(force) {
    if (!force && (locatePressed || memberIsMoving())) return false;
    if (force) locatePressed = false;
    var home = clubHome(currentClubId());
    var reduce = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    map.flyTo([home.lat, home.lng], home.zoom, { animate: !reduce, duration: HOME_FLY_S });
    return true;
  }
  function watchMember() {
    var box = map.getContainer();
    box.addEventListener('pointerdown', function () { pointersOnMap += 1; }, true);
    ['pointerup', 'pointercancel'].forEach(function (type) {
      document.addEventListener(type, function () { pointersOnMap = Math.max(0, pointersOnMap - 1); }, true);
    });
    box.addEventListener('click', function (e) {
      if (e.target.closest && e.target.closest('.locate-button')) locatePressed = true;
    }, true);
  }

  // Opened by a link: open the card, then fly so the pin sits in the middle of the visible map (on phones,
  // above the sheet: the centre moves up by half the sheet's height), at street level.
  function focusMarker(marker) {
    var reduce = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    var phone = cardSheet && window.NinesCardSheet.isPhone();
    if (phone) showCard(marker, { nudge: false });
    var z = FOCUS_ZOOM;
    var covered = phone ? cardSheet.peekHeight() : 0;
    var side = !phone && usesSide(marker) ? SIDE_WIDTH : 0;   // the side panel covers the right: centre in what is left
    var target = map.unproject(map.project(marker.getLatLng(), z).add([side / 2, covered / 2]), z);
    if (!phone) map.once('moveend', function () { showCard(marker, { noPan: true }); });
    map.flyTo(target, z, { animate: !reduce, duration: 0.6 });
  }

  function popupContent(place) {
    var box = el('div', { className: 'reco-popup' }, [
      el('h3', { className: 'reco-place-name' }, [el('span', { 'data-no-i18n': true, text: place.name }),
        window.NinesMemberRecos ? window.NinesMemberRecos.michelin(place.michelin) : null])   // Michelin stars
    ]);
    var addressNode = place.address ? el('p', { className: 'muted small', 'data-no-i18n': true, text: place.address }) : null;
    if (addressNode) box.appendChild(addressNode);
    box.appendChild(scoreBlock(place));
    var comments = cardFrom ? place.comments.filter(function (c) { return inFrom(c, cardFrom); }) : place.comments;
    // Directions (Google Maps, by transport, from where the member is; js/map-tools.js). The phone sheet
    // peeks down to here (.peek-end).
    if (window.NinesMapTools) {
      var go = window.NinesMapTools.actions({ name: place.name, address: place.address, lat: place.lat, lng: place.lng }, N.lang,
        { linkClass: 'button popup-directions' });
      box.appendChild(el('div', { className: 'popup-place-actions peek-end' }, [go.directions]));
    } else if (addressNode) {
      addressNode.classList.add('peek-end');
    }
    var list = el('ul', { className: 'reco-lines' });
    otherClubLines(place, list);                          // "Dîner des Ronds dined here in May 2022" (not their clubs)
    if (cardScore(place).dinnerCount) countedDinners(place, list);   // "The Nines dined here in May 2022"
    comments.forEach(function (c) { list.appendChild(commentLine(c, true)); });
    if (!place.comments.length) list.appendChild(el('li', { className: 'muted small', text: 'No recos you can see.' }));
    else if (!comments.length) {
      list.appendChild(el('li', { className: 'muted small', 'data-no-i18n': true,
        text: FR ? 'Aucune reco ici pour « ' + fromLabel(cardFrom) + ' ».' : 'No recos here from “' + fromLabel(cardFrom) + '”.' }));
    }
    box.appendChild(list);
    // "N supports" and "Support reco" under each reco (migration 022)
    if (window.NinesRecoSupports && comments.length) {
      window.NinesRecoSupports.attach(list, place, {
        canSupport: function (c) { return canAdd && !c.is_mine && c.visibility !== 'me'; },
        placeName: place.name,
        onLayout: refitPopup,
        onChanged: function (what) { supportChanged(what); }
      });
    }
    box.appendChild(clubDinnersSlot(place));   // filled when this restaurant hosted a dinner of one of my clubs
    if (window.NinesMemberRecos) window.NinesMemberRecos.fillCounts(box).then(refitPopup);   // authors' reco counts
    return box;
  }

  // ---- The score on the card ----
  // The hot score (0 to 99, never shown as "/100": it is not a percentage, 30 to 40 is already good),
  // recos and supports counted, the Michelin distinction, Green Star, closed,
  // the restaurant's tags (from its recos), the raw total as a small detail, and which club's recos count.
  var FR = N.lang === 'fr';
  var DISTINCTION = {
    plate: FR ? 'Assiette Michelin' : 'Michelin plate',
    bib: 'Bib Gourmand',
    '1_star': FR ? '1 étoile Michelin' : '1 Michelin star',
    '2_stars': FR ? '2 étoiles Michelin' : '2 Michelin stars',
    '3_stars': FR ? '3 étoiles Michelin' : '3 Michelin stars'
  };
  function plural(n, one, many) { return n + ' ' + (n === 1 ? one : many); }
  function scoreBlock(place) {
    var box = el('div', { className: 'reco-score', 'data-no-i18n': true });
    var sc = cardScore(place);   // the Trend for the card's "Recos from" club
    var hasScore = typeof sc.score === 'number';
    var counts = [];
    if (hasScore) {
      counts.push(plural(sc.recoCount, 'reco', 'recos'));
      counts.push(plural(sc.supportCount, 'support', 'supports'));
      if (sc.dinnerCount) counts.push(FR ? plural(sc.dinnerCount, 'dîner', 'dîners') : plural(sc.dinnerCount, 'dinner', 'dinners'));
    }
    var HOT = FR ? 'Cote' : 'Trend';
    // no score: only "Only me" recos here (never counted), or none from the club chosen in the filters' "Recos from"
    var noScore = place.comments.length && place.comments.every(function (c) { return c.visibility === 'me'; })
      ? (FR ? (place.comments.length === 1 ? 'Privé : vous seul voyez cette reco' : 'Privé : vous seul voyez ces recos')
            : (place.comments.length === 1 ? 'Private: only you can see this reco' : 'Private: only you can see these recos'))
      : cardFrom
        ? (FR ? 'Pas encore de reco pour « ' + fromLabel(cardFrom) + ' »' : 'No recos yet from “' + fromLabel(cardFrom) + '”')
        : (FR ? 'Pas encore de cote' : 'No Trend yet');
    var HOT_HELP = FR ? 'Plus elle est haute, plus le lieu a la cote : recos et soutiens récents, dîners du club. Ce n’est pas un pourcentage.'
                      : 'The higher, the more it is trending: recent recos, supports and club dinners. Not a percentage.';
    box.appendChild(el('div', { className: 'reco-score-head' }, [
      el('span', { className: 'reco-score-value' + (hasScore ? '' : ' is-empty'), title: HOT_HELP,
                   'aria-label': hasScore ? HOT + ' ' + sc.score : noScore }, [
        el('span', { className: 'reco-score-num', text: hasScore ? String(sc.score) : '–' }), el('span', { className: 'reco-score-label', text: HOT })
      ]),
      el('span', { className: 'reco-score-counts muted small', text: hasScore ? counts.join(' · ') : noScore })
    ]));
    var facts = [];
    if (DISTINCTION[place.distinction]) facts.push(el('span', { className: 'reco-fact reco-fact-' + place.distinction.replace('_', '-'), text: DISTINCTION[place.distinction] }));
    if (place.green) facts.push(el('span', { className: 'reco-fact reco-fact-green', text: FR ? 'Étoile verte' : 'Green Star' }));
    if (place.closed) {
      var when = place.closedOn ? ' ' + (FR ? 'depuis ' : 'since ') + monthYear(place.closedOn) : '';
      facts.push(el('span', { className: 'reco-fact reco-fact-closed', text: (FR ? 'Fermé' : 'Closed') + when }));
    }
    if (facts.length) box.appendChild(el('p', { className: 'reco-facts' }, facts));
    if (place.tags && place.tags.length) {
      box.appendChild(el('p', { className: 'reco-tags' }, place.tags.map(function (t) { return el('span', { className: 'reco-tag', text: '#' + t }); })));
    }
    var foot = el('p', { className: 'reco-score-foot muted small' });
    if (hasScore) foot.appendChild(el('span', { className: 'reco-score-raw', title: FR ? 'Total avant mise à l’échelle' : 'Total before scaling', text: 'raw ' + sc.raw.toFixed(2) }));
    foot.appendChild(cardClubPicker());
    if (foot.firstChild) box.appendChild(foot);
    return box;
  }
  // "Recos from: Everything I can see ▾" on the card: only those recos in the list, and their Trend for
  // this restaurant. It starts as the Filters' "Recos from" and follows it; a choice here changes only the
  // cards (the pins and the filter keep theirs), until the page is reloaded or the filter changes.
  function cardClubPicker() {
    var choices = fromChoices();
    if (choices.length < 2 || !window.NinesRecoFilters) return el('span');
    var label = el('label', { className: 'reco-score-club' }, [el('span', { text: FR ? 'Recos de : ' : 'Recos from: ' })]);
    var select = window.NinesRecoFilters.fromSelect(choices, cardFrom);
    select.setAttribute('aria-label', FR ? 'Voir les recos de' : 'Show the recos of');
    select.addEventListener('change', function () {
      select.disabled = true;
      setCardClub(select.value).catch(function (error) { showError(N.friendlyError(error)); });
    });
    label.appendChild(select);
    return label;
  }
  // scores for the cards: the pins' own (scoreFrom) are on the places; any other choice is read once
  var cardScores = {};   // choice -> { venue id -> row }
  function cardScore(place) {
    if (cardFrom === scoreFrom) return place;
    var row = (cardScores[cardFrom] || {})[place.id];
    var out = {};
    applyScore(out, row);
    return out;
  }
  async function setCardClub(value) {
    cardFrom = value || '';
    if (cardFrom !== scoreFrom && !cardScores[cardFrom]) {
      var r = await client.rpc('restaurant_scores', scopeParams(cardFrom));
      if (r.error) throw r.error;
      var byId = {};
      (r.data || []).forEach(function (row) { byId[row.venue_id] = row; });
      cardScores[cardFrom] = byId;
    }
    rerenderCard();
  }

  // ---- "Recos from" choices (migration 025) ----
  // '' everything I can see | 'my_clubs' | 'partner_clubs' | 'all' (recos open to all clubs) | 'club:<id>'
  function partnerClubs() { return visibleClubs.filter(function (c) { return !c.is_mine; }); }
  function myClubList() { return visibleClubs.filter(function (c) { return c.is_mine; }); }
  function fromChoices() {
    var out = [{ value: '', label: FR ? 'Tout ce que je peux voir' : 'Everything I can see' }];
    var mine = myClubList(), partners = partnerClubs();
    out.push({ value: 'my_clubs', label: FR ? 'Mes clubs' : 'My clubs' });
    if (mine.length > 1) mine.forEach(function (c) { out.push({ value: 'club:' + c.club_id, label: c.name, sub: true }); });
    if (partners.length) {
      out.push({ value: 'partner_clubs', label: FR ? 'Mes clubs partenaires' : 'My partner clubs' });
      partners.forEach(function (c) { out.push({ value: 'club:' + c.club_id, label: c.name, sub: true }); });
    }
    out.push({ value: 'all', label: FR ? 'Ouvertes à tous les clubs' : 'Open to all clubs' });
    return out;
  }
  function fromLabel(value) {
    var hit = fromChoices().filter(function (x) { return x.value === value; })[0];
    return hit ? hit.label : '';
  }
  function fromClubId(value) { var m = /^club:([0-9]+)$/.exec(value || ''); return m ? Number(m[1]) : null; }
  function inFrom(c, value) {
    if (!value) return true;
    if (value === 'my_clubs') return isMemberClub(c.club_id);
    if (value === 'partner_clubs') return partnerClubs().some(function (x) { return x.club_id === c.club_id; });
    if (value === 'all') return c.visibility === 'all';
    return c.club_id === fromClubId(value);
  }
  function scopeParams(value) {
    var club = fromClubId(value);
    if (club) return { p_club: club, p_scope: 'visible' };
    return { p_club: null, p_scope: value || 'visible' };
  }
  async function loadVisibleClubs() {
    var r = await client.rpc('my_visible_clubs');
    if (!r.error && r.data && r.data.length) {
      visibleClubs = r.data;
    } else {   // before migration 025: my own clubs
      visibleClubs = memberClubs.map(function (c) { return { club_id: c.club_id, name: c.name, is_mine: true }; });
    }
  }
  function monthYear(dateText) {
    var d = new Date(String(dateText).slice(0, 10) + 'T12:00:00');
    return new Intl.DateTimeFormat(FR ? 'fr-FR' : 'en-GB', { month: 'long', year: 'numeric' }).format(d);
  }
  // dinners that count in the score (a member recommended the place after the dinner): first in the list
  function countedDinners(place, list) {
    var params = scopeParams(cardFrom);
    params.p_venue = place.id;
    client.rpc('restaurant_counted_dinners', params).then(function (r) {
      if (r.error || !r.data || !r.data.length) return;
      var first = list.firstChild;
      r.data.forEach(function (d) {
        if (memberClubs.length && !isMemberClub(d.club_id)) return;   // already said by otherClubLines
        var text = FR ? d.club_name + ' a dîné ici en ' + monthYear(d.event_date) : d.club_name + ' dined here in ' + monthYear(d.event_date);
        list.insertBefore(el('li', { className: 'reco-line reco-dined', 'data-no-i18n': true }, [el('p', { className: 'reco-text', text: text })]), first);
      });
      refitPopup();
    }, function () {});
  }

  // ---- Club dinners held at a reco's restaurant ----
  // For each club the member belongs to, club_dinner_map(club) lists that club's dinners (the database
  // answers only to members of that club). Past dinners at this venue appear on the reco card, newest
  // first, each with its attendee count (past_dinner_attendees: members of that club only) and a link
  // to the dinner in the Dinners view. Nothing at all for clubs the member is not in.
  var memberClubs = [];          // [{ club_id, name }] where the member has a role
  var myAccessClubs = [];        // access.clubs as given (role per club), for the admin icon on dinner cards
  var venueDinnersPromise = null;
  function venueDinners() {
    if (venueDinnersPromise) return venueDinnersPromise;
    var today = new Date().toISOString().slice(0, 10);
    venueDinnersPromise = Promise.all(memberClubs.map(function (c) {
      return client.rpc('club_dinner_map', { p_club: c.club_id }).then(function (r) {
        return r.error ? [] : (r.data || []).filter(function (d) { return d.event_date < today; })
          .map(function (d) { return { club: c, d: d }; });
      }, function () { return []; });
    })).then(function (lists) {
      var byVenue = {};
      [].concat.apply([], lists).forEach(function (x) { (byVenue[x.d.venue_id] = byVenue[x.d.venue_id] || []).push(x); });
      Object.keys(byVenue).forEach(function (k) {
        byVenue[k].sort(function (a, b) { return String(b.d.event_date).localeCompare(String(a.d.event_date)); });
      });
      return byVenue;
    });
    venueDinnersPromise.catch(function () { venueDinnersPromise = null; });
    return venueDinnersPromise;
  }
  function clubDinnersSlot(place) {
    var slot = el('div', { className: 'reco-club-dinners' });
    slot.hidden = true;
    if (!memberClubs.length) return slot;
    venueDinners().then(function (byVenue) {
      var here = byVenue[place.id];
      if (!here || !here.length || !slot.isConnected) return;
      var list = el('ul', { className: 'reco-dinner-list' });
      here.forEach(function (x) {
        var count = el('span', { className: 'reco-dinner-count' });
        var link = el('a', { className: 'reco-dinner-link',
          href: 'recos.html?view=dinners&dinner=' + encodeURIComponent(x.d.event_id) + '&club=' + encodeURIComponent(x.club.club_id) }, [
          memberClubs.length > 1 ? el('span', { 'data-no-i18n': true, text: x.club.name + ' · ' }) : null,
          el('span', { 'data-no-i18n': true, text: eyebrowMonth(x.d) }),
          count
        ]);
        link.addEventListener('click', function (e) { e.preventDefault(); goToDinner(x.club.club_id, x.d.event_id); });
        list.appendChild(el('li', null, [link]));
        loadAttendees(x.d.event_id).then(function (a) {
          if (a && a.count) { count.replaceChildren(document.createTextNode(' · '), el('span', { text: a.count === 1 ? '1 attendee' : a.count + ' attendees' })); refitPopup(); }
        });
      });
      slot.replaceChildren(el('p', { className: 'dc-eyebrow reco-dinners-title', text: here.length === 1 ? 'Club dinner here' : 'Club dinners here' }), list);
      slot.hidden = false;
      refitPopup();
    });
    return slot;
  }
  function eyebrowMonth(d) {
    return d.month || (MONTHS[Number(String(d.event_date).slice(5, 7)) - 1] + '-' + String(d.event_date).slice(2, 4));
  }
  // in place: the club becomes current (members of several clubs), Dinners view, that dinner's card
  async function goToDinner(clubId, eventId) {
    if (window.NinesClubSwitch) window.NinesClubSwitch.set(clubId);
    await setMode('events', false);
    if (!openDinner(eventId)) goHome(true);
  }

  // ---- Loading and drawing ----

  async function load() {
    var all = await Promise.all([client.rpc('reco_feed'), loadScores(), loadVenueDetails(), loadTags(), loadPinSettings(), loadVenueClubDinners(), loadSupporters()]);
    var result = all[0];
    if (result.error) throw result.error;
    var byId = {};
    places = [];
    (result.data || []).forEach(function (row) {
      var place = byId[row.venue_id];
      if (!place) {
        place = byId[row.venue_id] = { id: row.venue_id, name: row.venue_name, address: row.address, lat: row.lat, lng: row.lng, comments: [],
                                       michelin: row.michelin_stars, tags: [] };
        places.push(place);
      }
      if (row.comment_id) place.comments.push(row);
    });
    var scores = all[1], details = all[2];
    applyTags(all[3]);
    applySupporters(all[6]);
    places.forEach(function (p) {
      applyScore(p, scores[p.id]);
      var d = details[p.id] || {};
      p.distinction = d.michelin_distinction || (p.michelin ? ['', '1_star', '2_stars', '3_stars'][p.michelin] : 'none');
      p.michelin = { '1_star': 1, '2_stars': 2, '3_stars': 3 }[p.distinction] || null;   // the stars next to the name
      p.green = !!d.green_star;
      p.closed = !!d.closed;
      p.closedOn = d.closed_on || null;
      p.dined = !!dinedVenues[p.id];
      p.otherDined = otherDined(p);
    });
    places.forEach(function (p) {
      p.comments.sort(function (a, b) { return new Date(b.created_at) - new Date(a.created_at); });
    });
    places.sort(function (a, b) { return collator.compare(a.name, b.name); });
    draw();
  }

  function pinIcon() {
    return L.divIcon({ className: 'reco-pin', html: '<span></span>', iconSize: [22, 22], iconAnchor: [11, 11], popupAnchor: [0, -10] });
  }

  // ---- Scores, restaurant details, tags (each one optional: the map still works without it) ----
  async function loadScores() {
    var r = await client.rpc('restaurant_scores', scopeParams(scoreFrom));
    var byId = {};
    if (!r.error) (r.data || []).forEach(function (row) { byId[row.venue_id] = row; });
    return byId;
  }
  function applyScore(p, row) {
    p.score = row ? Number(row.score) : null;
    p.raw = row ? Number(row.raw) : null;
    p.recoCount = row ? row.reco_count : 0;
    p.supportCount = row ? row.support_count : 0;
    p.dinnerCount = row ? row.dinner_count : 0;
  }
  async function loadVenueDetails() {
    var r = await client.from('venues').select('id, michelin_distinction, green_star, closed, closed_on');
    var byId = {};
    if (!r.error) (r.data || []).forEach(function (row) { byId[row.id] = row; });
    return byId;
  }
  // tags: each reco's own, and its supports' (a restaurant's tags are all of them, for the card and filters)
  async function loadTags() {
    var r = await Promise.all([client.from('reco_comments').select('id, tags'), client.from('reco_supports').select('reco_id, tags')]);
    var out = { recos: {}, supports: {} };
    if (!r[0].error) (r[0].data || []).forEach(function (row) { if (row.tags && row.tags.length) out.recos[row.id] = row.tags; });
    if (!r[1].error) (r[1].data || []).forEach(function (row) {
      if (row.tags && row.tags.length) out.supports[row.reco_id] = (out.supports[row.reco_id] || []).concat(row.tags);
    });
    return out;
  }
  function applyTags(t) {
    places.forEach(function (p) {
      var seen = {};
      p.tags = [];
      p.comments.forEach(function (c) {
        c.tags = t.recos[c.comment_id] || [];
        c.supportTags = t.supports[c.comment_id] || [];
        c.tags.concat(t.supports[c.comment_id] || []).forEach(function (x) { if (!seen[x]) { seen[x] = true; p.tags.push(x); } });
      });
      p.tags.sort();
    });
  }
  // who supported each restaurant's recos (reco_supporters, migration 024; visible members and me only),
  // for "My club members"; without 024, supports simply do not count there
  async function loadSupporters() {
    var r = await client.rpc('reco_supporters');
    var byVenue = {};
    if (!r.error) (r.data || []).forEach(function (row) { (byVenue[row.venue_id] = byVenue[row.venue_id] || []).push(row.supporter_id); });
    return byVenue;
  }
  function applySupporters(byVenue) { places.forEach(function (p) { p.supporters = byVenue[p.id] || []; }); }
  var settingsLoaded = false;
  async function loadPinSettings() {
    if (settingsLoaded) return;
    var r = await client.from('reco_settings').select('score_floor, pin_spacing_px, cell_px, base_zoom').maybeSingle();
    if (!r.error && r.data) { pinSettings = r.data; settingsLoaded = true; }
  }
  // which clubs have dined at each restaurant: club and month only (reco_venue_dinners, migration 023);
  // without 023 there are simply no bronze pins and no "… dined here" lines for other clubs
  async function loadVenueClubDinners() {
    var r = await client.rpc('reco_venue_dinners');
    venueClubDinners = {};
    if (!r.error) (r.data || []).forEach(function (row) { (venueClubDinners[row.venue_id] = venueClubDinners[row.venue_id] || []).push(row); });
  }
  // bronze pin: only clubs the member is not in dined there (any dinner of their own clubs makes it gold)
  function otherDined(p) {
    if (p.dined) return false;
    return (venueClubDinners[p.id] || []).some(function (x) { return !isMemberClub(x.club_id); });
  }
  function isMemberClub(id) { return memberClubs.some(function (c) { return c.club_id === id; }); }
  // "Dîner des Ronds dined here in May 2022" for clubs the member is not in (no link, for now)
  function otherClubLines(place, list) {
    var seen = {};
    (venueClubDinners[place.id] || []).forEach(function (x) {
      if (isMemberClub(x.club_id)) return;   // their own clubs' dinners are listed with links below
      var text = FR ? x.club_name + ' a dîné ici en ' + monthYear(x.dined_month) : x.club_name + ' dined here in ' + monthYear(x.dined_month);
      if (seen[text]) return;
      seen[text] = true;
      list.appendChild(el('li', { className: 'reco-line reco-dined reco-dined-other', 'data-no-i18n': true }, [el('p', { className: 'reco-text', text: text })]));
    });
  }

  // gold pins: any of the member's clubs has dined there, whichever club is current; places already drawn
  // get their new colour
  function loadDined() {
    if (!memberClubs.length) return Promise.resolve();
    return venueDinners().then(function (byVenue) {
      dinedVenues = {};
      Object.keys(byVenue).forEach(function (id) { if (byVenue[id].length) dinedVenues[id] = true; });   // their clubs only
      var changed = false;
      places.forEach(function (p) {
        var before = !!p.dined + ':' + !!p.otherDined;
        p.dined = !!dinedVenues[p.id];
        p.otherDined = otherDined(p);
        if (before !== p.dined + ':' + p.otherDined) { changed = true; if (markers[p.id]) setPinIcon(p); }
      });
      return changed;
    }, function () {});
  }
  // a support was added or deleted: new scores straight away, the pin and the open card follow
  async function supportChanged(what) {
    cardScores = {};
    if (cardFrom !== scoreFrom) await setCardClub(cardFrom).catch(function () {});
    var got = await Promise.all([loadScores(), loadTags(), loadSupporters()]);
    var scores = got[0];
    applyTags(got[1]);
    applySupporters(got[2]);
    places.forEach(function (p) { applyScore(p, scores[p.id]); if (markers[p.id]) setPinIcon(p); });
    placePins();
    rerenderCard();
    showStatus(what === 'added' ? 'Your support is added. The score is updated.' : 'Your support is deleted.');
  }
  // ---- Filters' lists (js/reco-filters.js) ----
  function filterChanged() {
    var open = selected && places.find(function (p) { return markers[p.id] === selected; });
    if (open && filters && !filters.test(open)) closeCards();   // its restaurant is filtered out
    applyFilter();
    if (searchInput.value.trim()) showResults();
  }
  // the members of my clubs and partner clubs who have a reco or a support I can see (club_reco_people,
  // migration 025: short names only), read once
  function loadClubPeople() {
    clubPeople = {};
    return Promise.all(visibleClubs.map(function (c) {
      return client.rpc('club_reco_people', { p_club: c.club_id }).then(function (r) {
        if (r.error) return;
        clubPeople[c.club_id] = (r.data || []).map(function (m) { return { id: m.profile_id, name: m.short_name }; });
      }, function () {});
    }));
  }
  // Members tree: me at the top, then each club (mine first, then partners) > its members, A to Z;
  // only people with a reco or a support on the map now
  function filterPeople() {
    var onMap = {}, me = null;
    places.forEach(function (p) {
      p.comments.forEach(function (c) {
        if (c.author_id) onMap[c.author_id] = true;
        if (c.is_mine && c.author_id) me = me || { id: c.author_id, name: myName || c.author_label };
      });
      (p.supporters || []).forEach(function (id) { onMap[id] = true; });
    });
    if (!me && myProfileId && onMap[myProfileId]) me = { id: myProfileId, name: myName || '' };
    var clubs = visibleClubs.map(function (c) {
      var members = (clubPeople[c.club_id] || []).filter(function (m) { return onMap[m.id] && (!me || m.id !== me.id); })
        .sort(function (a, b) { return collator.compare(a.name, b.name); });
      return { id: c.club_id, name: c.name, members: members };
    });
    return { me: me, clubs: clubs };
  }
  // the 5 tags most used in my clubs: on recos posted from them and on those recos' supports
  // (counted here from what is loaded; a nightly count only if this ever gets slow)
  function topClubTags() {
    var n = {};
    places.forEach(function (p) {
      p.comments.forEach(function (c) {
        if (!isMemberClub(c.club_id)) return;
        (c.tags || []).concat(c.supportTags || []).forEach(function (t) { n[t] = (n[t] || 0) + 1; });
      });
    });
    return Object.keys(n).sort(function (a, b) { return n[b] - n[a] || (a < b ? -1 : 1); }).slice(0, 5);
  }

  // a new "Recos from": new scores, new pins, and the open card shows them
  async function setScoreClub(value) {
    scoreFrom = value || '';
    cardFrom = scoreFrom;   // the card follows the Filters' "Recos from"
    cardScores = {};
    var scores = await loadScores();
    places.forEach(function (p) { applyScore(p, scores[p.id]); if (markers[p.id]) setPinIcon(p); });
    placePins();
    rerenderCard();
  }

  function pinLabel(place) { return place.name + (typeof place.score === 'number' ? ' · ' + place.score : ''); }
  function placeIcon(place) {
    return window.NinesRecoPins ? window.NinesRecoPins.icon(place) : pinIcon();
  }
  function setPinIcon(place) {
    var marker = markers[place.id];
    marker.options.title = marker.options.alt = pinLabel(place);   // the name and the new score
    marker.setIcon(placeIcon(place));
    var node = marker.getElement();   // Leaflet reuses the element: its title is set here
    if (node) { node.title = marker.options.title; node.setAttribute('alt', marker.options.alt); if (selected === marker) node.classList.add('is-selected'); }
  }

  function draw() {
    closeSide();
    clearSelection();
    Object.keys(markers).forEach(function (id) { markers[id].remove(); });
    markers = {};
    places.forEach(function (place) {
      var label = pinLabel(place);
      var marker = L.marker([place.lat, place.lng], { icon: placeIcon(place), title: label, alt: label, keyboard: true });
      // keep the open card clear of the top bar
      bindCard(marker, function () { return popupContent(place); }, { maxWidth: 320, autoPanPaddingTopLeft: [16, 88], autoPanPaddingBottomRight: [16, 40] });
      markers[place.id] = marker;
    });
    applyFilter();
  }

  // ---- Search (top bar) ----
  // Only the recos this member may see are ever loaded (reco_feed applies the Everyone / My club /
  // Only me rules), so the search cannot find anything else. Matching ignores case and accents.
  // Each word must match. A word starting with # matches a tag of the restaurant (its recos' and supports').
  function matches(place, query) {
    var words = fold(query).split(/\s+/).filter(Boolean);
    var name = fold(place.name);
    return words.every(function (w) {
      if (w.charAt(0) === '#') return (place.tags || []).some(function (t) { return fold(t) === w.slice(1); });
      return name.indexOf(w) !== -1;
    });
  }

  function passes(p) { return !filters || p.id === forcedId || filters.test(p); }

  function shownPlaces() {
    if (mode === 'events') return shownVenues();
    var q = searchInput.value.trim();
    return places.filter(function (p) { return passes(p) && (!q || matches(p, q)); });
  }

  // Pins: only the matching recos while a search is typed.
  function applyFilter() {
    if (mode === 'events') { applyEventsFilter(); return; }
    var q = searchInput.value.trim();
    var shown = shownPlaces();
    placePins(shown);
    searchClear.hidden = !searchInput.value;
    emptyNode.hidden = places.length > 0;
    var filtering = !!(filters && filters.active());
    if (filterEmptyNode) filterEmptyNode.hidden = !(places.length > 0 && filtering && shown.length === 0);
    countNode.textContent = q || filtering
      ? (shown.length === 1 ? '1 restaurant matches' : shown.length + ' restaurants match')
      : (places.length === 1 ? '1 restaurant' : places.length + ' restaurants');
  }

  // Which of the shown places get a pin right now (js/reco-pins.js pick): only those in view, best scores
  // first, never two closer than the spacing, a score floor that halves with each zoom level, the best of
  // each screen cell always eligible. The selected pin and a place opened from a link always stay. While
  // a search is typed, every match shows. Pins not picked are removed from the map.
  // PIN_PICK off (for now: re-picking on every move made the map lag): every shown restaurant keeps its
  // pin, added once, and moving the map does no work. Turn it back on to use the selection below.
  var PIN_PICK = false;
  function placePins(shown) {
    if (!map || mode === 'events') return;
    shown = shown || shownPlaces();
    if (!PIN_PICK) {
      var all = {};
      shown.forEach(function (p) { all[p.id] = true; });
      places.forEach(function (p) {
        var mk = markers[p.id];
        if (!mk) return;
        if (all[p.id] && !map.hasLayer(mk)) mk.addTo(map);
        if (!all[p.id] && map.hasLayer(mk)) mk.remove();
      });
      return;
    }
    var size = map.getSize();
    var PAD = 24;
    var items = [];
    var keep = [];
    var searching = !!searchInput.value.trim();   // every match, in view or not (Enter flies to it)
    shown.forEach(function (p) {
      var pt = map.latLngToContainerPoint([p.lat, p.lng]);
      var isKept = (selected && markers[p.id] === selected) || p.id === forcedId || p.id === focusId;
      if (isKept) keep.push(p.id);
      if (!isKept && !searching && (pt.x < -PAD || pt.y < -PAD || pt.x > size.x + PAD || pt.y > size.y + PAD)) return;
      items.push({ id: p.id, x: pt.x, y: pt.y, score: p.score });
    });
    var on = {};
    var ids = window.NinesRecoPins
      ? window.NinesRecoPins.pick(items, { zoom: map.getZoom(), settings: pinSettings, keep: keep, all: searching })
      : items.map(function (it) { return it.id; });
    ids.forEach(function (id) { on[id] = true; });
    places.forEach(function (p) {
      var m = markers[p.id];
      if (!m) return;
      if (on[p.id] && !map.hasLayer(m)) m.addTo(map);
      if (!on[p.id] && map.hasLayer(m)) m.remove();
    });
  }

  var activeOption = -1;
  function closeResults() {
    searchList.hidden = true;
    searchList.replaceChildren();
    searchInput.setAttribute('aria-expanded', 'false');
    searchInput.removeAttribute('aria-activedescendant');
    activeOption = -1;
  }

  // The short list under the field: best matches first (names starting with the search).
  function showResults() {
    var q = fold(searchInput.value.trim());
    searchList.replaceChildren();
    activeOption = -1;
    searchInput.removeAttribute('aria-activedescendant');
    if (!q) { closeResults(); return; }
    var found = shownPlaces().slice().sort(function (a, b) {
      var sa = fold(a.name).indexOf(q) === 0 ? 0 : 1, sb = fold(b.name).indexOf(q) === 0 ? 0 : 1;
      return sa - sb || collator.compare(a.name, b.name);
    }).slice(0, 8);
    if (!found.length) {
      searchList.appendChild(el('li', { className: 'recos-search-none', text: mode === 'events' ? 'No dinners match.' : 'No recos match.' }));
    }
    found.forEach(function (p, i) {
      var li = el('li', { id: 'recos-option-' + i, role: 'option', className: 'recos-option', 'aria-selected': 'false' }, [
        el('span', { className: 'recos-option-name', 'data-no-i18n': true, text: p.name }),
        el('span', { className: 'muted small', text: p.dinners
          ? (p.dinners.length === 1 ? '1 dinner' : p.dinners.length + ' dinners')
          : (p.comments.length === 1 ? '1 reco' : p.comments.length + ' recos') })
      ]);
      li.addEventListener('mousedown', function (e) { e.preventDefault(); }); // keep focus in the field
      li.addEventListener('click', function () { pickResult(p); });
      li._place = p;
      searchList.appendChild(li);
    });
    searchList.hidden = false;
    searchInput.setAttribute('aria-expanded', 'true');
  }

  function highlight(index) {
    var options = searchList.querySelectorAll('[role="option"]');
    if (!options.length) return;
    activeOption = (index + options.length) % options.length;
    options.forEach(function (o, i) { o.setAttribute('aria-selected', i === activeOption ? 'true' : 'false'); });
    searchInput.setAttribute('aria-activedescendant', options[activeOption].id);
    options[activeOption].scrollIntoView({ block: 'nearest' });
  }

  function pickResult(place) {
    searchInput.value = place.name;
    applyFilter();
    closeResults();
    openPlace(place.id);
  }

  function clearSearch() {
    searchInput.value = '';
    applyFilter();
    closeResults();
    searchInput.focus();
  }

  searchInput.addEventListener('input', function () { applyFilter(); showResults(); });
  searchInput.addEventListener('focus', function () { if (searchInput.value.trim()) showResults(); });
  searchInput.addEventListener('blur', function () { setTimeout(closeResults, 150); });
  searchInput.addEventListener('keydown', function (e) {
    if (e.key === 'ArrowDown') { e.preventDefault(); if (searchList.hidden) showResults(); highlight(activeOption + 1); }
    else if (e.key === 'ArrowUp') { e.preventDefault(); highlight(activeOption - 1); }
    else if (e.key === 'Enter') {
      var options = searchList.querySelectorAll('[role="option"]');
      var pick = options[activeOption >= 0 ? activeOption : 0];
      if (pick) { e.preventDefault(); pickResult(pick._place); }
    } else if (e.key === 'Escape') {
      if (!searchList.hidden) closeResults(); else if (searchInput.value) clearSearch();
    }
  });
  searchClear.addEventListener('click', clearSearch);

  function openPlace(id, fromLink) {
    if (mode === 'events') { openVenue(id); return; }
    var marker = markers[id];
    if (!marker) return;
    var place = places.find(function (p) { return p.id === id; });
    focusId = id;   // its pin stays while the map moves to it, whatever its score (then: the selected pin)
    if (!map.hasLayer(marker)) {
      var q = searchInput.value.trim();
      if (q && !matches(place, q)) searchInput.value = '';
      if (filters && !filters.test(place)) forcedId = id; // outside the filters: show it anyway
      applyFilter();
    }
    if (fromLink) { focusMarker(marker); return; }
    // jump (no animation) so the card can then pan itself clear of the top bar
    map.setView(marker.getLatLng(), Math.max(map.getZoom(), 16), { animate: false });
    showCard(marker);
  }

  async function refresh(openId, fromLink) {
    try {
      await load();
      loadDined();   // gold pins where one of the member's clubs has dined (when the dinners arrive)
      if (openId) openPlace(openId, fromLink);
    } catch (error) {
      showError('Could not load the recos. ' + N.friendlyError(error));
    }
  }

  // ---- Edit and delete (own comments; club admins and super admins may delete) ----

  async function editComment(c) {
    editBody.value = c.body;
    editVisibility.value = c.visibility;
    if (editTags) editTags.value = tagsText(c.tags);
    editError.textContent = '';
    closeCards();
    if (!(await confirmDialog(editDialog))) return;
    var body = editBody.value.trim();
    if (!body || body.length > 300) { showError('Please write a reco of 1 to 300 characters.'); return; }
    var changes = { body: body, visibility: editVisibility.value };
    if (editTags) {
      var t = readTags(editTags.value);
      if (t.error) { showError(t.error); return; }
      changes.tags = t.tags;
    }
    var result = await client.from('reco_comments').update(changes)
      .eq('id', c.comment_id).select('id');
    if (result.error || !result.data || result.data.length !== 1) {
      showError('Could not save your reco. ' + (result.error ? dbMessage(result.error) : 'Please reload and try again.'));
      return;
    }
    showStatus('Your reco is saved.');
    await refresh(c.venue_id);
  }

  async function deleteComment(c) {
    closeCards();
    if (!(await confirmDialog(deleteDialog))) return;
    var result = await client.from('reco_comments').delete().eq('id', c.comment_id).select('id');
    if (result.error || !result.data || result.data.length !== 1) {
      showError('Could not delete the reco. ' + (result.error ? dbMessage(result.error) : 'Please reload and try again.'));
      return;
    }
    showStatus('The reco was deleted.');
    await refresh();
  }

  // ---- Adding a reco ----

  function visibilityChoice() { var v = VISIBILITY[Number(visibilityInput.value)]; return v || 'partners'; }
  // the person's own default, else the posting club's, else Partners
  function defaultVisibility() {
    var club = Number(postAs.value) || (homeClub && homeClub.id);
    var v = myDefaultVisibility || clubDefaults[club] || 'partners';
    return VISIBILITY.indexOf(v) === -1 ? 'partners' : v;
  }
  function setDefaultVisibility() {
    visibilityInput.value = String(VISIBILITY.indexOf(defaultVisibility()));
    visibilityTouched = false;
    updateVisibilityText();
  }
  // the defaults (migration 025; before it, Partners), read once
  async function loadVisibilityDefaults() {
    var got = await Promise.all([
      myProfileId ? client.from('profiles').select('default_reco_visibility').eq('id', myProfileId).maybeSingle() : Promise.resolve({}),
      client.from('clubs').select('id, default_reco_visibility')
    ]).catch(function () { return [{}, {}]; });
    if (got[0] && got[0].data) myDefaultVisibility = got[0].data.default_reco_visibility || null;
    if (got[1] && !got[1].error) (got[1].data || []).forEach(function (c) { clubDefaults[c.id] = c.default_reco_visibility; });
    if (!visibilityTouched && addPanel.hidden) setDefaultVisibility();
  }

  function updateVisibilityText() {
    visibilityValue.textContent = VISIBILITY_TEXT[visibilityChoice()];
    visibilityInput.setAttribute('aria-valuetext', visibilityValue.textContent);
  }

  function updateCount() { bodyCount.textContent = bodyInput.value.length + ' of 300 characters'; }

  function resetAdd() {
    removePressMarker();
    queryStep.hidden = false;
    nameHint.textContent = '';
    nameInput.placeholder = '';
    queryInput.value = '';
    resultsNode.replaceChildren();
    searchStatus.textContent = '';
    placeStep.hidden = true;
    clearDuplicate();
    chosen = null;
    nameInput.value = '';
    addressInput.value = '';
    bodyInput.value = '';
    if (tagsInput) tagsInput.value = '';
    setDefaultVisibility();
    updateCount();
  }

  // The add flow opens from the + button or from a long-press on the map.
  function openAdd() {
    closeCards();
    closeResults();
    addPanel.hidden = false;
    addOpen.hidden = true;     // the + is not needed while the form is open
    resetAdd();
  }
  function closeAdd() {
    addPanel.hidden = true;
    addOpen.hidden = mode === 'events' || !canAdd;
    removePressMarker();
    if (!addOpen.hidden) addOpen.focus();
  }
  addOpen.addEventListener('click', function () {
    if (!canAdd) { showError('You need a member profile to add a reco.'); return; }
    openAdd();
    queryInput.focus();
  });
  cancelButton.addEventListener('click', closeAdd);
  closeButton.addEventListener('click', closeAdd);
  addPanel.addEventListener('keydown', function (e) { if (e.key === 'Escape') closeAdd(); });

  function choose(place, quiet) {
    chosen = { name: place.name || '', address: place.address || '', lat: place.lat, lng: place.lng, external_id: place.external_id || null };
    nameInput.value = chosen.name;
    addressInput.value = chosen.address;
    resultsNode.replaceChildren();
    searchStatus.textContent = '';
    clearDuplicate();
    placeStep.hidden = false;

    var spot = [chosen.lat, chosen.lng];
    if (!addMap) {
      addMap = L.map('add-map', { scrollWheelZoom: false }).setView(spot, 17);
      L.tileLayer(TILES, { attribution: ATTRIBUTION, maxZoom: 19, subdomains: 'abcd' }).addTo(addMap);
      addMarker = L.marker(spot, { draggable: true, icon: pinIcon(), keyboard: true, title: 'Drag to correct the location', alt: 'Restaurant location' }).addTo(addMap);
      addMarker.on('dragend', function () {
        var ll = addMarker.getLatLng();
        chosen.lat = ll.lat;
        chosen.lng = ll.lng;
        if (pressMarker) pressMarker.setLatLng(ll);
        clearDuplicate();
      });
    } else {
      addMarker.setLatLng(spot);
      addMap.setView(spot, 17);
    }
    setTimeout(function () { addMap.invalidateSize(); }, 50);
    if (!quiet) (chosen.name ? bodyInput : nameInput).focus();
  }

  // ---- Adding by long-press on the map ----

  function removePressMarker() {
    if (pressMarker) { pressMarker.remove(); pressMarker = null; }
  }

  function distanceM(lat1, lng1, lat2, lng2) {
    var r = Math.PI / 180;
    var a = Math.sin((lat2 - lat1) * r / 2) * Math.sin((lat2 - lat1) * r / 2) +
            Math.cos(lat1 * r) * Math.cos(lat2 * r) * Math.sin((lng2 - lng1) * r / 2) * Math.sin((lng2 - lng1) * r / 2);
    return 6371000 * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
  }

  function showDuplicate(place, offerDifferent) {
    duplicate = { id: place.id, name: place.name, address: place.address, lat: place.lat, lng: place.lng };
    var known = places.find(function (p) { return p.id === place.id; });
    duplicateComments.replaceChildren();
    ((known && known.comments) || []).forEach(function (c) { duplicateComments.appendChild(commentLine(c, false)); });
    duplicateBox.hidden = false;
    differentButton.hidden = !offerDifferent;
    submitButton.textContent = 'Add my reco to it';
  }

  var pressSeq = 0;
  var lastPressAt = 0;
  // Opens the add flow at a point of the map: a temporary marker there, the nearest restaurant's
  // name suggested (or an empty name to type), and, if the point is on or next to a reco the member
  // can see, the offer to add to that restaurant instead.
  async function addAt(latlng) {
    if (!canAdd || mode === 'events') return;   // no adding from the dinners view
    // a phone may send its own long-press event just after ours: ignore that repeat
    if (!addPanel.hidden && Date.now() - lastPressAt < 900) return;
    lastPressAt = Date.now();
    dismissTip();
    openAdd();
    pressMarker = L.marker(latlng, { icon: L.divIcon({ className: 'reco-pin reco-pin-new', html: '<span></span>', iconSize: [26, 26], iconAnchor: [13, 13] }),
      keyboard: false, interactive: false, alt: 'New reco location' }).addTo(map);
    // the place is already chosen on the map: no restaurant search, the name field comes first,
    // and no field is focused (on a phone that would open the keyboard over the form)
    queryStep.hidden = true;
    choose({ name: '', address: '', lat: latlng.lat, lng: latlng.lng, external_id: null }, true);
    addPanel.scrollTop = 0;

    var nearest = null;
    places.forEach(function (p) {
      var d = distanceM(latlng.lat, latlng.lng, p.lat, p.lng);
      if (d <= NEARBY_M && (!nearest || d < nearest.d)) nearest = { place: p, d: d };
    });
    if (nearest) {
      nameInput.value = nearest.place.name;
      addressInput.value = nearest.place.address || '';
      nameHint.textContent = 'Already recommended near here.';
      showDuplicate(nearest.place, true);
      return;
    }
    await suggestName(latlng);
  }

  async function suggestName(latlng) {
    var seq = ++pressSeq;
    nameInput.placeholder = 'Looking up the nearest place…';
    nameHint.textContent = 'Looking up the nearest place…';
    var found = null;
    try {
      found = await window.NinesPlaces.nearestPlace(latlng.lat, latlng.lng);
    } catch (e) {
      found = null;
    }
    if (seq !== pressSeq || !chosen || addPanel.hidden) return;
    nameInput.placeholder = '';
    if (nameInput.value.trim()) { nameHint.textContent = ''; return; } // the member already typed a name
    if (found) {
      nameInput.value = found.name;
      if (!addressInput.value) addressInput.value = found.address || '';
      chosen.external_id = found.external_id;
      chosen.suggestedName = found.name;
      nameHint.textContent = 'Suggested from the map. Change it if needed.';
    } else {
      nameHint.textContent = 'No place found here. Type the restaurant\'s name.';
    }
  }

  differentButton.addEventListener('click', function () {
    var spot = chosen && L.latLng(chosen.lat, chosen.lng);
    nameInput.value = '';
    addressInput.value = '';
    clearDuplicate();
    if (spot) suggestName(spot);
  });

  // Long-press (touch, pen, or a long mouse press) and right-click both open the add flow.
  // A press is cancelled when the finger moves (a drag), a second finger touches (a pinch),
  // or the map starts moving or zooming.
  function setUpLongPress() {
    var box = map.getContainer();
    var press = null; // { id, x, y, timer }
    function cancel() { if (press) { clearTimeout(press.timer); press = null; } }
    box.addEventListener('pointerdown', function (e) {
      if (press && e.pointerId !== press.id) { cancel(); return; } // a second finger: a pinch
      if (e.pointerType === 'mouse' && e.button !== 0) return;
      if (e.target.closest('.leaflet-marker-icon, .leaflet-popup, .leaflet-control')) return;
      if (mode === 'events' || isPhone()) return;   // phones add with the + button only
      cancel();
      var x = e.clientX, y = e.clientY;
      press = { id: e.pointerId, x: x, y: y, timer: setTimeout(function () {
        press = null;
        addAt(map.mouseEventToLatLng({ clientX: x, clientY: y }));
      }, LONG_PRESS_MS) };
    });
    // watched on the whole page: the other finger of a pinch may land on the bar or the tip
    document.addEventListener('pointerdown', function (e) {
      if (press && e.pointerId !== press.id) cancel();
    }, true);
    document.addEventListener('pointermove', function (e) {
      if (press && e.pointerId === press.id && Math.hypot(e.clientX - press.x, e.clientY - press.y) > PRESS_SLOP_PX) cancel();
    }, true);
    ['pointerup', 'pointercancel'].forEach(function (type) {
      document.addEventListener(type, function (e) { if (press && e.pointerId === press.id) cancel(); }, true);
    });
    map.on('movestart zoomstart', cancel);
    // right-click on a computer; some phones also send this after a long-press (ignored as a repeat)
    map.on('contextmenu', function (e) { cancel(); if (!isPhone()) addAt(e.latlng); });
  }

  // ---- First-visit tip ----

  function tipDismissed() {
    try { return window.localStorage.getItem(TIP_KEY) === '1'; } catch (e) { return false; }
  }
  function dismissTip() {
    tipNode.hidden = true;
    try { window.localStorage.setItem(TIP_KEY, '1'); } catch (e) { /* private mode: shown again next time */ }
  }
  document.getElementById('recos-tip-close').addEventListener('click', dismissTip);
  function showTip() {
    if (!canAdd || tipDismissed()) return;
    var desktop = window.matchMedia && window.matchMedia('(hover: hover) and (pointer: fine)').matches;
    document.getElementById('recos-tip-text').textContent = isPhone()
      ? 'Tip: press + to add a reco.'
      : desktop ? 'Tip: right-click (or long-press) the map to add a reco.' : 'Tip: long-press the map to add a reco.';
    tipNode.hidden = false;
  }

  var searchTimer = null;
  var searchSeq = 0;
  queryInput.addEventListener('input', function () {
    clearTimeout(searchTimer);
    var text = queryInput.value.trim();
    resultsNode.replaceChildren();
    searchStatus.textContent = '';
    if (!text) return;

    var link = window.NinesPlaces.parseMapLink(text);
    if (link && link.needsFullLink) {
      searchStatus.textContent = 'Short links cannot be read. Open the link, then copy the full address from your browser and paste it here.';
      return;
    }
    if (link) {
      if (link.lat === null) {
        searchStatus.textContent = 'This link has no location. Search for the restaurant by name instead.';
        if (link.name) queryInput.value = link.name;
        return;
      }
      choose(link);
      if (!link.name) nameInput.focus();
      return;
    }
    if (text.length < 3) return;
    // wait until the member stops typing, to be gentle on the free search service
    searchTimer = setTimeout(function () { runSearch(text); }, 600);
  });

  async function runSearch(text) {
    var seq = ++searchSeq;
    searchStatus.textContent = 'Searching…';
    try {
      var centre = clubHome(currentClubId());
      var found = await window.NinesPlaces.searchPlaces(text, { lat: centre.lat, lng: centre.lng });
      if (seq !== searchSeq) return;
      resultsNode.replaceChildren();
      searchStatus.textContent = found.length ? '' : 'No places found. Try another spelling, or paste a Google Maps link.';
      found.forEach(function (place) {
        var b = el('button', { type: 'button', className: 'search-result' }, [
          el('span', { className: 'search-result-name', 'data-no-i18n': true, text: place.name }),
          el('span', { className: 'muted small', 'data-no-i18n': true, text: place.address || '' })
        ]);
        b.addEventListener('click', function () { choose(place); });
        resultsNode.appendChild(el('li', null, [b]));
      });
    } catch (error) {
      if (seq !== searchSeq) return;
      searchStatus.textContent = (error && error.message) || 'The place search is not available right now. Try again in a moment.';
    }
  }

  // A changed name or location needs a fresh duplicate check.
  function clearDuplicate() {
    duplicate = null;
    duplicateBox.hidden = true;
    differentButton.hidden = true;
    submitButton.textContent = 'Add my reco';
  }
  nameInput.addEventListener('input', function () { clearDuplicate(); nameHint.textContent = ''; });

  visibilityInput.addEventListener('input', function () { visibilityTouched = true; updateVisibilityText(); });
  postAs.addEventListener('change', function () { if (!visibilityTouched) setDefaultVisibility(); });
  bodyInput.addEventListener('input', updateCount);

  // Before adding: a matching restaurant the member can already see? Then their reco joins it.
  // (A matching place they cannot see is handled by the database, without telling them.)
  submitButton.addEventListener('click', async function () {
    if (!chosen) return;
    var name = nameInput.value.trim();
    var body = bodyInput.value.trim();
    if (!name) { showError('Please enter the restaurant\'s name.'); nameInput.focus(); return; }
    if (!body || body.length > 300) { showError('Please write a reco of 1 to 300 characters.'); bodyInput.focus(); return; }
    var newTags = readTags(tagsInput ? tagsInput.value : '');
    if (newTags.error) { showError(newTags.error); tagsInput.focus(); return; }
    var clubId = Number(postAs.value) || homeClub.id;
    // a place suggested from the map keeps its OpenStreetMap id only if its name was kept
    var externalId = chosen.suggestedName && name !== chosen.suggestedName ? null : chosen.external_id;

    submitButton.disabled = true;
    showError('');
    try {
      if (!duplicate) {
        var match = await client.rpc('find_reco_place', { p_name: name, p_lat: chosen.lat, p_lng: chosen.lng, p_external_id: externalId });
        if (match.error) throw match.error;
        if (match.data && match.data.length) {
          showDuplicate(match.data[0], false);
          duplicateBox.scrollIntoView({ block: 'nearest' });
          return; // the member confirms with a second click
        }
      }
      var result = await client.rpc('add_reco', {
        p_club: clubId,
        p_name: name,
        p_address: addressInput.value.trim() || null,
        p_lat: chosen.lat,
        p_lng: chosen.lng,
        p_external_id: externalId,
        p_body: body,
        p_visibility: visibilityChoice(),
        p_venue_id: duplicate ? duplicate.id : null
      });
      if (result.error) throw result.error;
      var added = result.data && result.data[0];
      var tagsFailed = false;
      if (newTags.tags.length && added && added.comment_id) {   // the tags go on the new reco straight after
        var tagged = await client.from('reco_comments').update({ tags: newTags.tags }).eq('id', added.comment_id).select('id');
        tagsFailed = !!(tagged.error || !tagged.data || tagged.data.length !== 1);
      }
      addPanel.hidden = true;
      addOpen.hidden = mode === 'events' || !canAdd;   // the + is back once the form is closed
      removePressMarker();
      submitButton.textContent = 'Add my reco';
      await refresh(added && added.venue_id);
      showStatus(tagsFailed ? 'Your reco is added, but its tags could not be saved. Edit it to try again.' : 'Your reco is added.');
    } catch (error) {
      showError('Could not add your reco. ' + dbMessage(error));
    } finally {
      submitButton.disabled = false;
    }
  });


  // ---- Events mode: the current club's dinners ----

  var S = window.NinesDinnerScores;
  // [ Recos | Dinners ]: two options, the active one highlighted (a radio group for screen readers)
  var modeToggle = document.getElementById('mode-toggle');
  var modeOptions = Array.prototype.slice.call(modeToggle.querySelectorAll('.mode-option'));
  var scoresNode = document.getElementById('events-scores');
  var eventsEmpty = document.getElementById('events-empty');

  function readMode() {
    try { return window.localStorage.getItem(MODE_KEY) === 'events' ? 'events' : 'recos'; } catch (e) { return 'recos'; }
  }
  function saveMode(m) {
    try { window.localStorage.setItem(MODE_KEY, m); } catch (e) { /* not remembered */ }
  }
  function currentClubId() {
    return window.NinesClubSwitch ? window.NinesClubSwitch.get().club_id : homeClub.id;
  }

  var dinnerNames = {};   // the club's own names for Plate / Bottles / Atmosphere (migration 034)
  function modeText(m) { return S.nameOf(dinnerNames, m.key, m.label); }
  async function loadDinners() {
    var club = currentClubId();
    var result = await client.rpc('club_dinner_map', { p_club: club });
    if (result.error) throw result.error;
    var byVenue = {};
    dinnerVenues = [];
    (result.data || []).forEach(function (d) {
      var v = byVenue[d.venue_id];
      if (!v) {
        v = byVenue[d.venue_id] = { id: d.venue_id, name: d.venue_name, address: d.address, lat: d.lat, lng: d.lng,
                                    scale: d.rating_scale || 10, dinners: [] };
        dinnerVenues.push(v);
      }
      v.dinners.push(d);
    });
    dinnerVenues.forEach(function (v) {
      v.dinners.sort(function (a, b) { return String(b.event_date).localeCompare(String(a.event_date)); });
    });
    dinnerVenues.sort(function (a, b) { return collator.compare(a.name, b.name); });
    dinnerClubId = club;
    dinnerNames = await S.ratingNames(client, club);
    // dinners whose card gets "Add photos": admins, every dinner up to today; brigadiers, their own
    photoDinners = {};
    if (dinnerAdmin()) {
      var today = new Date().toISOString().slice(0, 10);
      (result.data || []).forEach(function (d) { if (String(d.event_date) <= today) photoDinners[d.event_id] = true; });
    } else {
      var mine = await client.rpc('my_brigadier_dinners', { p_club: club });
      (mine.data || []).forEach(function (id) { photoDinners[typeof id === 'string' ? id : id.my_brigadier_dinners] = true; });
    }
    buildScoreButtons();
    drawDinners();
  }

  // One pin per venue, coloured by the newest dinner's selected score (grey when not rated). Season winners
  // (js/season-winners.js) for the category selected: the pin shows the winning dinner, with a gold ring,
  // four spikes and a badge with the season number; the badge only from BADGE_ZOOM, where the West End
  // pins stop piling up. Winners get no extra layering.
  var BADGE_ZOOM = 15;
  var winnersByMode = {}, seasonNumber = {};
  function showBadgesForZoom() {
    map.getContainer().classList.toggle('show-season-badges', map.getZoom() >= BADGE_ZOOM);
  }
  function drawDinners() {
    closeSide();
    clearSelection();
    Object.keys(dinnerMarkers).forEach(function (id) { dinnerMarkers[id].remove(); });
    dinnerMarkers = {};
    var all = [].concat.apply([], dinnerVenues.map(function (v) { return v.dinners; }));
    winnersByMode = S.seasonWinners(all);
    seasonNumber = S.seasonNumbers(all);
    var wins = winnersByMode[scoreMode] || {};
    dinnerVenues.forEach(function (v) {
      var won = v.dinners.filter(function (d) { return wins[d.event_id]; })
        .sort(function (a, b) { return (seasonNumber[b.event_id] || 0) - (seasonNumber[a.event_id] || 0); })[0];
      var shown = won || v.dinners[0];
      var score = S.scoreOf(shown, scoreMode);
      var label = v.name + ', ' + (score === null ? 'Not rated' : S.withScale(score, v.scale)) +
        (won ? ', winner of season ' + seasonNumber[won.event_id] : '');
      var marker = L.marker([v.lat, v.lng], { icon: S.icon(score, v.scale, won ? seasonNumber[won.event_id] : null), title: label, alt: label, keyboard: true });
      bindCard(marker, function () { return venuePopup(v); }, {
        className: 'dinner-leaflet-popup', minWidth: 260, maxWidth: 340,
        maxHeight: Math.max(260, Math.round(window.innerHeight * 0.62)),
        autoPanPaddingTopLeft: [16, 140], autoPanPaddingBottomRight: [16, 96]
      }, true);   // wider screens: in the side panel
      dinnerMarkers[v.id] = marker;
    });
    applyEventsFilter();
  }

  function shownVenues() {
    var q = searchInput.value.trim();
    return dinnerVenues.filter(function (v) { return !q || matches(v, q); });
  }

  function applyEventsFilter() {
    Object.keys(markers).forEach(function (id) { if (map.hasLayer(markers[id])) markers[id].remove(); });
    var shown = shownVenues();
    dinnerVenues.forEach(function (v) {
      var m = dinnerMarkers[v.id], on = shown.indexOf(v) !== -1;
      if (on && !map.hasLayer(m)) m.addTo(map);
      if (!on && map.hasLayer(m)) m.remove();
    });
    searchClear.hidden = !searchInput.value;
    emptyNode.hidden = true;
    if (filterEmptyNode) filterEmptyNode.hidden = true;
    eventsEmpty.hidden = dinnerVenues.length > 0;
    var q = searchInput.value.trim();
    countNode.textContent = q
      ? (shown.length === 1 ? '1 restaurant matches' : shown.length + ' restaurants match')
      : (dinnerVenues.length === 1 ? '1 restaurant' : dinnerVenues.length + ' restaurants');
  }

  function openVenue(id) {
    var marker = dinnerMarkers[id];
    if (!marker) return;
    if (!map.hasLayer(marker)) { searchInput.value = ''; applyEventsFilter(); }
    map.setView(marker.getLatLng(), Math.max(map.getZoom(), 16), { animate: false });
    showCard(marker);
  }

  // Centre and zoom on the pin of one dinner (by its club_event id) and open its card; false if the dinner
  // is not on this map (not the member's club, hidden, or no venue).
  function openDinner(eventId) {
    var v = dinnerVenues.find(function (x) { return x.dinners.some(function (d) { return d.event_id === eventId; }); });
    var marker = v && dinnerMarkers[v.id];
    if (!marker) return false;
    if (!map.hasLayer(marker)) { searchInput.value = ''; applyEventsFilter(); }
    focusMarker(marker);
    return true;
  }

  // the menu in a pop-up over the map (js/menu-viewer.js), as on the public dinner maps
  function T(x) { return window.NinesI18n ? window.NinesI18n.translate(x) : x; }
  function openMenu(url, venueName) {
    if (window.NinesMenuViewer) window.NinesMenuViewer.open(url, (venueName ? venueName + ' · ' : '') + T('Menu'));
  }

  // admins of the dinners' club: a small icon on each dinner card opens its dashboard
  function dinnerAdmin() {
    var c = (myAccessClubs || []).find(function (x) { return x.club_id === dinnerClubId; });
    return !!(c && c.role === 'admin');
  }
  var OPEN_ICON = '<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"/><polyline points="15 3 21 3 21 9"/><line x1="10" y1="14" x2="21" y2="3"/></svg>';
  function dashLink(d) {
    var a = el('a', { className: 'dc-admin', href: 'dinner-admin.html?club=' + encodeURIComponent(dinnerClubId) + '&dinner=' + encodeURIComponent(d.event_id),
                      title: T('Dinner dashboard'), 'aria-label': T('Dinner dashboard') });   // inside the season line, which i18n skips
    a.innerHTML = OPEN_ICON;
    return a;
  }

  // ---- The dinner card, as on the dinner maps (season · month · number, name, address, brigadiers,
  // the selected score, Plate / Bottles / Atmosphere bars, View menu) ----

  var MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  // "Jean-Baptiste Solanet" -> "Jean-Baptiste S." (first name + family-name initial, skipping "de", "van")
  function shortName(full) {
    var parts = String(full || '').trim().split(/\s+/).filter(Boolean);
    if (parts.length < 2) return parts[0] || '';
    for (var i = 1; i < parts.length; i++) {
      var c = parts[i].charAt(0);
      if (c !== c.toLowerCase()) return parts[0] + ' ' + c.toUpperCase() + '.';
    }
    return parts[0] + ' ' + parts[parts.length - 1].charAt(0).toUpperCase() + '.';
  }
  function joinNames(list) {
    list = list.filter(Boolean);
    return list.length <= 1 ? list.join('') : list.slice(0, -1).join(', ') + ' & ' + list[list.length - 1];
  }
  function eyebrowOf(d) {
    var month = d.month || (MONTHS[Number(String(d.event_date).slice(5, 7)) - 1] + '-' + String(d.event_date).slice(2, 4));
    var number = d.source_ref ? (String(d.source_ref).match(/#\S+$/) || [])[0] : null;
    return [d.season, month, number].filter(Boolean).join(' · ');
  }
  // own = a label written by the club (extra criterion): shown as it is, not translated
  function barFor(code, fallback, value, scale) {
    var n = S.nameOf(dinnerNames, code, fallback);
    return scoreBar(n.text, value, scale, n.own);
  }
  function scoreBar(label, value, scale, own) {
    var n = value === null || value === undefined ? null : Number(value);
    var fill = el('span', { className: 'dc-bar-fill' });
    fill.style.width = (n === null ? 0 : Math.max(0, Math.min(100, n / scale * 100))).toFixed(0) + '%';  // CSSOM: allowed by the page's policy
    return el('div', { className: 'dc-bar' }, [
      el('span', own ? { className: 'dc-bar-label', 'data-no-i18n': true, text: label } : { className: 'dc-bar-label', text: label }),
      el('span', { className: 'dc-bar-track' }, [fill]),
      el('span', { className: 'dc-bar-value', 'data-no-i18n': true, text: n === null ? '—' : n.toFixed(2) })
    ]);
  }

  function dinnerCard(d, v, first) {
    var go = null;
    var card = el('section', { className: 'dinner-card' + (first ? '' : ' dinner-card-earlier') });
    var eyebrow = el('p', { className: 'dc-eyebrow', 'data-no-i18n': true, text: eyebrowOf(d) });
    if (dinnerAdmin()) { eyebrow.classList.add('has-admin'); eyebrow.appendChild(dashLink(d)); }
    card.appendChild(eyebrow);
    // "Winner of Season 3 · Overall, Food": every category this dinner won, next to the venue name
    // (earlier dinners: under their season line)
    var wonIn = S.MODES.filter(function (m) { return (winnersByMode[m.key] || {})[d.event_id]; });
    var winLine = wonIn.length && seasonNumber[d.event_id] ? el('span', { className: 'dc-winner' }, [
      el('span', { text: 'Winner of Season' }), document.createTextNode(' '),
      el('span', { 'data-no-i18n': true, text: String(seasonNumber[d.event_id]) }), document.createTextNode(' · ')
    ].concat([].concat.apply([], wonIn.map(function (m, i) {
      var t = modeText(m);
      return (i ? [document.createTextNode(', ')] : []).concat([el('span', t.own ? { 'data-no-i18n': true, text: t.text } : { text: t.text })]);   // each label translated on its own
    })))) : null;
    if (first) {
      card.appendChild(el('h3', { className: 'dc-name' }, [el('span', { 'data-no-i18n': true, text: v.name }), winLine]));
    } else if (winLine) {
      card.appendChild(el('p', { className: 'dc-winner-row' }, [winLine]));
    }
    if (first) {
      var addressNode = v.address ? el('p', { className: 'dc-address', 'data-no-i18n': true, text: v.address }) : null;
      if (addressNode) card.appendChild(addressNode);
      go = window.NinesMapTools ? window.NinesMapTools.actions({ name: v.name, address: v.address, lat: v.lat, lng: v.lng }, N.lang,
        { linkClass: 'dc-menu dc-directions' }) : null;
    }
    if (d.brigadiers && d.brigadiers.length) {
      card.appendChild(el('p', { className: 'dc-brigadiers', 'data-no-i18n': true, text: joinNames(d.brigadiers.map(shortName)) }));
    }
    // extra criteria of the club (migration 026): [{code, label, value}], drawn after the three built-in bars
    var extras = Array.isArray(d.extras) ? d.extras : [];
    var rated = ['rating_food', 'rating_wine', 'rating_vibe'].some(function (k) { return d[k] !== null && d[k] !== undefined; }) ||
      extras.some(function (x) { return x && x.value !== null && x.value !== undefined; });
    if (rated) {
      var score = S.scoreOf(d, scoreMode);
      var mt = modeText(S.MODES.find(function (m) { return m.key === scoreMode; }) || S.MODES[0]);
      card.appendChild(el('div', { className: 'dc-score-block' + (first ? ' peek-end' : '') }, [
        el('span', mt.own ? { className: 'dc-eyebrow', 'data-no-i18n': true, text: mt.text } : { className: 'dc-eyebrow', text: mt.text + ' score' }),
        el('span', { className: 'dc-score-wrap' }, [
          el('span', { className: 'dc-score t-' + S.tier(score, v.scale), 'data-no-i18n': true, text: score === null ? '—' : score.toFixed(2) }),
          el('span', { className: 'dc-scale', 'data-no-i18n': true, text: '/' + v.scale })
        ])
      ]));
      card.appendChild(el('div', { className: 'dc-bars' }, [
        barFor('food', 'Plate', d.rating_food, v.scale),
        barFor('wine', 'Bottles', d.rating_wine, v.scale),
        barFor('vibe', 'Atmosphere', d.rating_vibe, v.scale)
      ].concat(extras.map(function (x) { return scoreBar(x.label, x.value, v.scale, true); }))));
    } else {
      card.appendChild(el('p', { className: 'dc-tbc' + (first ? ' peek-end' : ''), text: 'Ratings coming soon' }));
    }
    card.appendChild(attendeesSlot(d));   // filled when the server has a list (past dinners only)
    // the newest dinner's card: Directions (gold) next to View menu
    var buttons = first && go ? el('div', { className: 'dc-actions' }, [go.directions]) : null;
    if (d.menu_url) {
      var menu = el('button', { type: 'button', className: 'dc-menu', text: 'View menu' });
      menu.addEventListener('click', function () { openMenu(d.menu_url, v.name); });
      if (buttons) buttons.appendChild(menu); else card.appendChild(menu);
    }
    if (buttons) card.appendChild(buttons);
    if (!d.menu_url && first) card.appendChild(el('p', { className: 'dc-no-menu', text: 'Menu not yet available' }));
    // the dinner's photos (js/dinner-photos.js): members of its club only; nothing when there are none
    // the photos; for the dinner's brigadiers and the club's admins (from the day of the dinner, step 36),
    // a see-through square with a gold outline and a gold plus, at the end of the row, adds photos
    if (window.NinesDinnerPhotos) {
      var addTile = null;
      if (photoDinners[d.event_id]) {
        addTile = el('button', { type: 'button', className: 'dc-photo dc-photo-add', 'aria-label': T('Add photos'), title: T('Add photos') });
        addTile.innerHTML = '<svg viewBox="0 0 24 24" width="30" height="30" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><line x1="12" y1="5" x2="12" y2="19"/><line x1="5" y1="12" x2="19" y2="12"/></svg>';
        addTile.addEventListener('click', function () {
          var slug = ((myAccessClubs || []).find(function (x) { return x.club_id === dinnerClubId; }) || {}).slug;
          window.NinesDinnerPhotos.manage({ eventId: d.event_id, clubSlug: slug, title: eyebrowOf(d) + ' · ' + v.name,
            onDone: function (changed) { if (changed) rerenderCard(); } });
        });
      }
      card.appendChild(window.NinesDinnerPhotos.strip(d.event_id, refitPopup, addTile));
    }
    return card;
  }

  // ---- Who attended (past dinners only) ----
  // past_dinner_attendees(event) answers only for a past dinner of a club the member belongs to: short
  // names ("Jean-Baptiste S.") of the people marked attending, and the count. Upcoming dinners, other
  // clubs and dinners with no list recorded give nothing, and then the card shows nothing.
  var ATTENDEES_SHOWN = 12;      // a long list shows this many, then "Show all"
  var attendeesCache = {};       // event id -> { names: [...], count } (or null: nothing to show)
  function loadAttendees(eventId) {
    if (Object.prototype.hasOwnProperty.call(attendeesCache, eventId)) return Promise.resolve(attendeesCache[eventId]);
    return client.rpc('past_dinner_attendees', { p_event: eventId }).then(function (result) {
      if (result.error) return null;   // not stored: tried again next time the card opens
      var rows = result.data || [];
      var out = rows.length ? { names: rows.map(function (r) { return r.short_name; }).sort(collator.compare), count: rows[0].attendee_count || rows.length } : null;
      attendeesCache[eventId] = out;
      return out;
    }, function () { return null; });
  }
  function fillAttendees(slot, a) {
    var list = el('ul', { className: 'dc-attendee-list', 'data-no-i18n': true });
    a.names.forEach(function (name, i) {
      var li = el('li', { text: name });
      if (i >= ATTENDEES_SHOWN) { li.hidden = true; li.classList.add('dc-attendee-more'); }
      list.appendChild(li);
    });
    slot.replaceChildren(el('p', { className: 'dc-eyebrow dc-attendees-title', text: 'Attendees (' + a.count + ')' }), list);
    if (a.names.length > ATTENDEES_SHOWN) {
      var more = el('button', { type: 'button', className: 'dc-attendees-toggle', 'aria-expanded': 'false', text: 'Show all' });
      more.addEventListener('click', function () {
        var open = more.getAttribute('aria-expanded') !== 'true';
        more.setAttribute('aria-expanded', String(open));
        more.textContent = open ? 'Show less' : 'Show all';
        list.querySelectorAll('.dc-attendee-more').forEach(function (li) { li.hidden = !open; });
        refitPopup();
      });
      slot.appendChild(more);
    }
    slot.hidden = false;
  }
  function attendeesSlot(d) {
    var slot = el('div', { className: 'dc-attendees' });
    slot.hidden = true;
    var cached = attendeesCache[d.event_id];
    if (cached) { fillAttendees(slot, cached); return slot; }
    loadAttendees(d.event_id).then(function (a) {
      if (!a || !slot.isConnected) return;
      fillAttendees(slot, a);
      refitPopup();
    });
    return slot;
  }
  // a desktop popup that grew (names arrived, or "Show all"): resize and place it again, keeping its
  // content (popup.update() would rebuild the card, collapse "Show all" and start the loading again)
  function refitPopup() {
    if (!selected || !selected.isPopupOpen || !selected.isPopupOpen()) return;
    var popup = selected.getPopup();
    if (popup._updateLayout && popup._updatePosition) { popup._updateLayout(); popup._updatePosition(); }
  }

  function venuePopup(v) {
    var box = el('div', { className: 'dinner-popup' }, [dinnerCard(v.dinners[0], v, true)]);
    if (v.dinners.length > 1) {
      box.appendChild(el('p', { className: 'dc-earlier-heading', text: 'Earlier dinners here' }));
      v.dinners.slice(1).forEach(function (d) { box.appendChild(dinnerCard(d, v, false)); });
    }
    return box;
  }

  function buildScoreButtons() {
    scoresNode.replaceChildren();
    S.MODES.forEach(function (m) {
      var t = modeText(m);
      var b = el('button', t.own ? { type: 'button', role: 'radio', className: 'toggle-btn', 'aria-checked': String(m.key === scoreMode), 'data-no-i18n': true, text: t.text }
                                 : { type: 'button', role: 'radio', className: 'toggle-btn', 'aria-checked': String(m.key === scoreMode), text: t.text });
      b.addEventListener('click', function () {
        scoreMode = m.key;
        scoresNode.querySelectorAll('button').forEach(function (x) { x.setAttribute('aria-checked', String(x === b)); });
        closeCards();
        drawDinners();
      });
      scoresNode.appendChild(b);
    });
  }

  // Switch between the recos and the dinners. The map goes to the current club's home (recentre false:
  // the page was opened by a link to one dinner, which centres the map itself).
  async function setMode(next, recentre) {
    mode = next;
    saveMode(next);
    var ev = next === 'events';
    modeOptions.forEach(function (b) {
      var on = b.dataset.mode === next;
      b.setAttribute('aria-checked', String(on));
      b.tabIndex = on ? 0 : -1;
    });
    addOpen.hidden = ev || !canAdd;
    var filterButton = document.querySelector('.recos-filter-button');
    if (filterButton) filterButton.hidden = ev;   // the filters: Recos only
    scoresNode.hidden = !ev;
    searchInput.placeholder = ev ? 'Search dinners' : 'Search recos';
    closeCards();
    closeResults();
    if (recentre) goHome(true);
    if (ev) {
      tipNode.hidden = true;
      if (!addPanel.hidden) closeAdd();
      if (dinnerClubId !== currentClubId()) {
        try { await loadDinners(); } catch (error) { showError('Could not load the dinners. ' + N.friendlyError(error)); return; }
      } else {
        applyEventsFilter();
      }
    } else {
      Object.keys(dinnerMarkers).forEach(function (id) { dinnerMarkers[id].remove(); });
      eventsEmpty.hidden = true;
      applyFilter();
    }
    if (searchInput.value.trim()) showResults();
  }

  modeOptions.forEach(function (b) {
    b.addEventListener('click', function () { if (b.dataset.mode !== mode) setMode(b.dataset.mode, true); });
  });
  // arrow keys move between the two options, as in any radio group
  modeToggle.addEventListener('keydown', function (e) {
    if (['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown'].indexOf(e.key) === -1) return;
    e.preventDefault();
    var next = mode === 'events' ? 'recos' : 'events';
    setMode(next, true);
    modeOptions.forEach(function (b) { if (b.dataset.mode === next) b.focus(); });
  });

  // ---- Start ----

  N.guardMembersPage().then(async function (access) {
    if (!access) return;
    homeClub = N.pickClub(access, false);
    if (window.NinesMemberRecos) window.NinesMemberRecos.start(access);
    myAccessClubs = access.clubs || [];
    memberClubs = (access.clubs || []).filter(function (c) { return c.role; }).map(function (c) { return { club_id: c.club_id, name: c.name }; });
    // the clubs this person can post as (default: this site's club)
    var postable = (access.clubs || []).filter(function (c) { return c.role; });
    postAs.replaceChildren();
    postable.forEach(function (c) {
      var o = el('option', { value: String(c.club_id), text: c.name });
      if (c.club_id === homeClub.id) o.selected = true;
      postAs.appendChild(o);
    });
    if (!postable.length) postAs.appendChild(el('option', { value: String(homeClub.id), text: homeClub.name }));
    postAsRow.hidden = postable.length < 2;
    canAdd = !!access.profile; // office/staff accounts have no profile, so cannot post
    addOpen.hidden = !canAdd;
    if (!canAdd) emptyNode.textContent = 'No recos yet.';

    document.getElementById('recos-back').href = BACK_URL;
    userId = access.session && access.session.user && access.session.user.id;
    myName = access.profile && access.profile.display_name;
    myProfileId = access.profile && access.profile.id;
    loadVisibilityDefaults();
    if (window.NinesRecoFilters) {
      var scoresReady = Promise.resolve();
      filters = window.NinesRecoFilters.create(document.querySelector('.recos-bar'), {
        places: function () { return places; },
        choices: fromChoices,
        inFrom: inFrom,
        people: filterPeople,
        topTags: topClubTags,
        afterScores: function (done) { scoresReady.then(done, done); },
        onChange: function (what) {
          forcedId = null;
          if (what === 'club') {
            // "Recos from": the Trend counts that club only (new scores, then the pins and the filter)
            scoresReady = setScoreClub(filters.from()).catch(function (error) { showError(N.friendlyError(error)); })
              .then(function () { filterChanged(); });
          }
          filterChanged();
        }
      });
      loadVisibleClubs().then(loadClubPeople);
      var clearFilters = document.getElementById('recos-filter-clear');
      if (clearFilters) clearFilters.addEventListener('click', function () { filters.clear(); });
    }
    var params = new URLSearchParams(window.location.search);
    var linkedClub = /^[0-9]+$/.test(params.get('club') || '') ? Number(params.get('club')) : null;
    if (params.get('view') === 'dinners' && linkedClub && window.NinesClubSwitch) window.NinesClubSwitch.set(linkedClub);
    await loadHomes();
    N.showState('ready');
    // opens on the current club's home; pinch and double-tap zoom on (the only zoom on phones, where the
    // + / − buttons are hidden by CSS)
    var start = clubHome(currentClubId());
    map = L.map('recos-map', { zoomControl: false, touchZoom: true, doubleClickZoom: true }).setView([start.lat, start.lng], start.zoom);
    watchMember();
    cardSheet = window.NinesCardSheet ? window.NinesCardSheet.create(map, { onClose: clearSelection }) : null;   // phone cards
    sidePanel = makeSidePanel();   // dinner cards on wider screens
    map.on('click', function () { if (sidePanel && !sidePanel.panel.hidden) { closeSide(); clearSelection(); } });   // tap on the empty map
    window.matchMedia('(max-width: 700px)').addEventListener('change', function () { if (selected && selected.sideCard) closeCards(); });
    map.on('popupclose', function (e) { if (selected && e.popup === selected.getPopup()) clearSelection(); });
    map.on('zoomend', showBadgesForZoom);   // season badges only from BADGE_ZOOM
    map.on('moveend resize', function () { if (PIN_PICK) placePins(); });   // which reco pins show, after each move or zoom (when on)
    showBadgesForZoom();
    L.control.zoom({ position: 'topright' }).addTo(map);
    // "find me": asks for the position only when tapped; never stored or sent (js/map-tools.js)
    if (window.NinesMapTools) window.NinesMapTools.addLocate(map, { lang: N.lang, position: 'topright' });
    L.tileLayer(TILES, { attribution: ATTRIBUTION, maxZoom: 19, subdomains: 'abcd' }).addTo(map);
    setUpLongPress();
    updateVisibilityText();
    updateCount();
    buildScoreButtons();
    // Links into the map (ids only, never names or personal data):
    //   recos.html?venue=<id>                                (home feed) that reco, centred, card open
    //   recos.html?view=dinners&dinner=<club_event id>&club=<club id>   (home dinner panel) the Dinners view
    //       of that club, centred and zoomed on that dinner's pin with its card open; if the dinner is not
    //       on the member's map, the Dinners view opens as usual, without an error.
    var UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
    var linked = params.get('venue');
    var linkedDinner = params.get('view') === 'dinners' && UUID.test(params.get('dinner') || '') ? params.get('dinner') : null;
    var startMode = params.get('view') === 'dinners' ? 'events' : linked || params.get('add') === '1' ? 'recos' : readMode();
    if (startMode === 'recos') showTip();
    refresh(UUID.test(linked || '') ? linked : null, true).then(async function () {
      // from the home page's + button: "Add a reco" ready (members who can post); the address bar is tidied
      if (params.get('add') === '1') {
        var url = new URL(window.location.href);
        url.searchParams.delete('add');
        window.history.replaceState(window.history.state, '', url.pathname + url.search + url.hash);
        if (canAdd) { openAdd(); queryInput.focus(); }
      }
      if (startMode !== 'events') { saveMode('recos'); return; }
      await setMode('events', false);   // the map is already on the club's home
      if (linkedDinner) openDinner(linkedDinner);   // not on the member's map: stays on the home
    });
    // the current club (members of several clubs): its dinners and scale, in place
    if (window.NinesClubSwitch) {
      window.NinesClubSwitch.onChange(async function () {
        closeCards();
        goHome(false);   // the new club's home (not while the member is moving the map or used "find me")
        loadDined();     // (gold does not depend on the current club; kept so a new club's dinners are read)
        if (mode !== 'events') { dinnerClubId = null; return; }
        try { await loadDinners(); } catch (error) { showError('Could not load the dinners. ' + N.friendlyError(error)); }
      });
    }
  });
})();
