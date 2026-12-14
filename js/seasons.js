// Dinners page (members/seasons.html), for every member: the current club's dinners, one collapsible
// section per season (newest season first, open; the others closed). In a season the dinners are in date
// order (September to June) by default; tapping a score heading sorts by that score (best first), tapping
// it again goes back to the date order.
// Scores: Overall (2 x food + wine + vibe) / 4, as on the maps, then Food, Wine, Vibe. The season's top three
// in each score get a gold, silver or bronze medal around the number (ties share a medal).
// Tapping a dinner asks "Open in map?" and opens it in the member map's Dinners view (ids only in the link).
// Data: club_dinner_map(club), which answers only to members of that club.
(function () {
  'use strict';

  var N = window.Nines;
  if (!N || N.loadFailed) {
    window.NinesPageLoadFailed();
    return;
  }
  var S = window.NinesDinnerScores;
  var el = N.el;
  var COLS = [
    { key: 'overall', label: 'Overall' },
    { key: 'food', label: 'Food' },
    { key: 'wine', label: 'Wine' },
    { key: 'atmosphere', label: 'Vibe' }
  ];
  var ratingNames = {};   // the club's own names for the main criteria (migration 034)
  var MEDALS = ['gold', 'silver', 'bronze'];
  var MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  var box = document.getElementById('seasons');
  var statusNode = document.getElementById('seasons-status');
  var errorNode = document.getElementById('seasons-error');
  var dialog = document.getElementById('open-map-dialog');
  var clubId = null;
  var isAdmin = false;     // admin of the current club: the dinner dialog offers "Admin view"
  var myAccess = null;
  var sortBy = {};       // season key -> score key, or nothing (date order)
  var openSeasons = {};  // season key -> true/false, what the member chose (kept across a club reload)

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
  function monthOf(d) {
    return d.month || (MONTHS[Number(String(d.event_date).slice(5, 7)) - 1] + '-' + String(d.event_date).slice(2, 4));
  }
  // "2025/2026" from the date (September to August), for the section heading
  function yearsOf(date) {
    var y = Number(String(date).slice(0, 4)), m = Number(String(date).slice(5, 7));
    return m >= 9 ? y + '–' + String(y + 1).slice(2) : (y - 1) + '–' + String(y).slice(2);
  }
  function scoreText(v) { return v === null ? '–' : String(Number(v.toFixed(2))); }

  // medal rank of each dinner in one score: top three distinct scores of the season (ties share)
  function medalsFor(dinners, key) {
    var values = [];
    dinners.forEach(function (d) { var s = S.scoreOf(d, key); if (s !== null && values.indexOf(s) === -1) values.push(s); });
    values.sort(function (a, b) { return b - a; });
    var out = {};
    dinners.forEach(function (d) {
      var s = S.scoreOf(d, key);
      var rank = s === null ? -1 : values.indexOf(s);
      if (rank >= 0 && rank < 3) out[d.event_id] = MEDALS[rank];
    });
    return out;
  }

  function askOpen(d) {
    document.getElementById('open-map-venue').textContent = d.venue_name + ' · ' + monthOf(d);
    // admins of this club (and super admins): also the dinner's dashboard
    var adminLink = document.getElementById('open-admin');
    if (adminLink) {
      adminLink.hidden = !isAdmin;
      adminLink.href = 'dinner-admin.html?club=' + encodeURIComponent(clubId) + '&dinner=' + encodeURIComponent(d.event_id);
    }
    dialog.returnValue = '';
    dialog.onclose = function () {
      if (dialog.returnValue !== 'confirm') return;
      window.location.assign('recos.html?view=dinners&dinner=' + encodeURIComponent(d.event_id) + '&club=' + encodeURIComponent(clubId));
    };
    if (dialog.showModal) dialog.showModal();
    else if (window.confirm(window.NinesI18n ? window.NinesI18n.translate('Open in map?') || 'Open in map?' : 'Open in map?')) {
      dialog.returnValue = 'confirm'; dialog.onclose();
    }
  }

  function seasonTable(season) {
    var key = sortBy[season.key];
    var rows = season.dinners.slice();
    if (key) {
      rows.sort(function (a, b) {
        var x = S.scoreOf(a, key), y = S.scoreOf(b, key);
        if (x === null && y === null) return a.event_date < b.event_date ? -1 : 1;
        if (x === null) return 1;
        if (y === null) return -1;
        return y - x || (a.event_date < b.event_date ? -1 : 1);
      });
    }
    var medals = {};
    COLS.forEach(function (c) { medals[c.key] = medalsFor(season.dinners, c.key); });

    var headRow = el('tr', null, [
      el('th', { scope: 'col', className: 'sn-col-num', text: '#' }),
      el('th', { scope: 'col', className: 'sn-col-venue', text: 'Restaurant' })
    ]);
    COLS.forEach(function (c) {
      var on = key === c.key;
      var t = S.nameOf(ratingNames, c.key, c.label);
      var attrs = { type: 'button', className: 'sn-sort' + (on ? ' is-on' : ''), text: t.text,
                    title: on ? 'Back to the dinner order' : 'Sort by this score' };
      if (t.own) attrs['data-no-i18n'] = true;
      var b = el('button', attrs);
      b.addEventListener('click', function () {
        sortBy[season.key] = on ? null : c.key;
        var fresh = seasonTable(season);
        table.replaceWith(fresh);
        var again = fresh.querySelector('[data-col="' + c.key + '"] .sn-sort');
        if (again) again.focus();
      });
      headRow.appendChild(el('th', { scope: 'col', className: 'sn-col-score', 'data-col': c.key, 'aria-sort': on ? 'descending' : 'none' }, [b]));
    });

    var body = el('tbody');
    rows.forEach(function (d) {
      var tr = el('tr', { className: 'sn-row', tabindex: '0' }, [
        el('td', { className: 'sn-col-num', 'data-no-i18n': true, text: d.number }),
        el('td', { className: 'sn-col-venue' }, [
          el('span', { className: 'sn-venue', 'data-no-i18n': true, text: d.venue_name }),
          el('span', { className: 'sn-meta muted', 'data-no-i18n': true }, [el('span', { className: 'sn-name', text: monthOf(d) })].concat(
            [].concat.apply([], (d.brigadiers || []).map(function (b, i) {   // each name kept on one line
              return [document.createTextNode(i ? ' & ' : ' · '), el('span', { className: 'sn-name', text: shortName(b) })];
            }))))
        ])
      ]);
      COLS.forEach(function (c) {
        var s = S.scoreOf(d, c.key), medal = medals[c.key][d.event_id];
        tr.appendChild(el('td', { className: 'sn-col-score' }, [
          el('span', { className: 'sn-score' + (medal ? ' medal medal-' + medal : '') + (s === null ? ' is-empty' : ''), 'data-no-i18n': true, text: scoreText(s) })
        ]));
      });
      tr.setAttribute('aria-label', d.venue_name + ', ' + monthOf(d));
      tr.addEventListener('click', function () { askOpen(d); });
      tr.addEventListener('keydown', function (e) { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); askOpen(d); } });
      body.appendChild(tr);
    });
    var table = el('table', { className: 'sn-table' }, [el('thead', null, [headRow]), body]);
    return table;
  }

  function render(dinners) {
    var numbers = S.seasonNumbers(dinners);
    var bySeason = {};
    dinners.forEach(function (d) {
      var n = numbers[d.event_id] || 0;
      (bySeason[n] = bySeason[n] || { key: String(n), number: n, dinners: [] }).dinners.push(d);
    });
    var seasons = Object.keys(bySeason).map(function (k) { return bySeason[k]; })
      .sort(function (a, b) { return b.number - a.number; });   // newest season first
    box.replaceChildren();
    seasons.forEach(function (season, i) {
      season.dinners.sort(function (a, b) { return a.event_date < b.event_date ? -1 : a.event_date > b.event_date ? 1 : 0; });
      season.dinners.forEach(function (d, j) {
        var ref = d.source_ref && (String(d.source_ref).match(/#(\S+)$/) || [])[1];
        d.number = '#' + (ref || (season.number + '.' + (j + 1)));
      });
      var open = openSeasons[season.key] !== undefined ? openSeasons[season.key] : i === 0;
      var details = el('details', { className: 'panel sn-season' });
      details.open = open;
      details.addEventListener('toggle', function () { openSeasons[season.key] = details.open; });
      var count = season.dinners.length;
      details.appendChild(el('summary', null, [
        el('span', { className: 'sn-season-title' }, [el('span', { text: 'Season' }), document.createTextNode(' '),
          el('span', { 'data-no-i18n': true, text: String(season.number) })]),
        el('span', { className: 'sn-season-meta muted', 'data-no-i18n': true, text: yearsOf(season.dinners[0].event_date) }),
        el('span', { className: 'sn-season-meta muted', text: count === 1 ? '1 dinner' : count + ' dinners' })
      ]));
      details.appendChild(el('div', { className: 'sn-table-wrap' }, [seasonTable(season)]));
      box.appendChild(details);
    });
    statusNode.textContent = dinners.length ? '' : 'No dinners yet.';
  }

  async function load() {
    errorNode.hidden = true;
    var sw = window.NinesClubSwitch;
    var club = sw ? sw.get() : null;
    clubId = club && club.club_id ? club.club_id : N.clubId;
    isAdmin = club ? club.role === 'admin' : !!(myAccess && myAccess.role === 'admin');
    N.setText('[data-slot="club-name"]', (club && club.name) || N.clubName);
    statusNode.textContent = 'Loading the dinners…';
    var result = await N.client.rpc('club_dinner_map', { p_club: clubId });
    ratingNames = await S.ratingNames(N.client, clubId);
    if (result.error) {
      statusNode.textContent = '';
      errorNode.textContent = 'Could not load the dinners. ' + N.friendlyError(result.error);
      errorNode.hidden = false;
      return;
    }
    sortBy = {};
    render(result.data || []);
  }

  N.guardMembersPage().then(async function (access) {
    if (!access) return;
    myAccess = access;
    N.showState('ready');
    if (window.NinesVote) window.NinesVote.start(access, document.getElementById('vote-cta'));
    if (window.NinesClubSwitch) window.NinesClubSwitch.onChange(function () { openSeasons = {}; load(); });
    await load();
  });
})();
