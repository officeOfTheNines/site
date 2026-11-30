// Member home shortcuts (members/index.html), for the member's current club:
//   - a glimpse of the members map: the club's home city with its dinners as small dots, frozen (no
//     dragging or zooming, so scrolling the page never gets caught); the whole tile opens the map;
//   - "Members" (how many cards are listed in the directory) and "Dinners" (the current season and how
//     many dinners it has had so far);
//   - the round + button (bottom right) that opens the map with "Add a reco" ready, for members who can post.
// Data: clubs (map home, migration 015), club_dinner_map(club) and directory(club), which answer only to
// members of that club. Follows the club switch in place.
(function () {
  'use strict';

  var N = window.Nines;
  if (!N || N.loadFailed) return;
  var S = window.NinesDinnerScores;
  var fr = N.lang === 'fr';

  var HOMES = { 1: { lat: 51.5074, lng: -0.1278, zoom: 12 }, 2: { lat: 48.8566, lng: 2.3522, zoom: 12 } };   // until clubs is read
  var TILES = 'https://{s}.basemaps.cartocdn.com/dark_all/{z}/{x}/{y}{r}.png?key=cb1_4qad_1_15e6672081357063faf80bbe';
  var ATTRIBUTION = '© OpenStreetMap © CARTO';   // plain text: the whole tile is already a link

  var map = null;
  var dots = null;
  var homesRead = false;
  var seq = 0;

  async function readHomes() {
    if (homesRead) return;
    homesRead = true;
    try {
      var r = await N.client.from('clubs').select('id, map_center_lat, map_center_lng, map_default_zoom');
      (r.data || []).forEach(function (c) {
        if (typeof c.map_center_lat === 'number' && typeof c.map_center_lng === 'number') {
          HOMES[c.id] = { lat: c.map_center_lat, lng: c.map_center_lng, zoom: typeof c.map_default_zoom === 'number' ? c.map_default_zoom : 12 };
        }
      });
    } catch (e) { /* the defaults above */ }
  }

  function setMap(clubId, dinners) {
    var node = document.getElementById('home-map');
    if (!node || !window.L) return;
    var home = HOMES[clubId] || HOMES[1];
    if (!map) {
      map = window.L.map(node, { zoomControl: false, dragging: false, touchZoom: false, doubleClickZoom: false,
                                 scrollWheelZoom: false, boxZoom: false, keyboard: false, tap: false });
      map.attributionControl.setPrefix(false);
      window.L.tileLayer(TILES, { attribution: ATTRIBUTION, maxZoom: 19, subdomains: 'abcd' }).addTo(map);
    }
    map.setView([home.lat, home.lng], Math.max(1, home.zoom - 1), { animate: false });
    if (dots) dots.remove();
    dots = window.L.layerGroup((dinners || []).map(function (d) {
      return window.L.circleMarker([d.lat, d.lng], { radius: 4, weight: 1.5, color: '#0e2a1e', fillColor: '#C8A35F', fillOpacity: 0.95, interactive: false });
    })).addTo(map);
  }

  // "Season 4 · 3 dinners": the newest season and its dinners held so far
  function seasonText(dinners) {
    var today = new Date().toISOString().slice(0, 10);
    if (!dinners.length) return '';
    var numbers = S ? S.seasonNumbers(dinners) : {};
    var newest = Math.max.apply(null, dinners.map(function (d) { return numbers[d.event_id] || 0; }));
    var held = dinners.filter(function (d) { return (numbers[d.event_id] || 0) === newest && d.event_date < today; }).length;
    if (fr) return 'Saison ' + newest + ' · ' + held + (held === 1 ? ' dîner' : ' dîners');
    return 'Season ' + newest + ' · ' + held + (held === 1 ? ' dinner' : ' dinners');
  }

  async function render(clubId) {
    var mine = ++seq;
    await readHomes();
    var membersNode = document.getElementById('home-members-count');
    var dinnersNode = document.getElementById('home-dinners-count');
    var results = await Promise.all([
      N.client.rpc('club_dinner_map', { p_club: clubId }),
      N.client.rpc('directory', { p_club: clubId })
    ]);
    if (mine !== seq) return;   // the club changed meanwhile
    var dinners = results[0].error ? [] : (results[0].data || []);
    setMap(clubId, dinners);
    if (dinnersNode) dinnersNode.textContent = seasonText(dinners);
    if (membersNode) {
      var n = results[1].error ? null : (results[1].data || []).length;
      membersNode.textContent = n === null ? '' : fr ? n + (n === 1 ? ' membre' : ' membres') : n + (n === 1 ? ' member' : ' members');
    }
  }

  function start(access) {
    var add = document.getElementById('home-add');
    if (add) add.hidden = !access.profile;   // office accounts have no profile, so cannot post
    var sw = window.NinesClubSwitch;
    function current() { return sw ? sw.get().club_id : N.pickClub(access, false).id; }
    render(current());
    if (sw) sw.onChange(function () { render(current()); });
  }

  window.NinesHomeHub = { start: start };
})();
