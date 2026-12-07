// Reco pins on the members map (js/reco-pins.js): how a restaurant's pin looks, and which pins show.
//   NinesRecoPins.svg(place)   the teardrop pin as SVG text (36 x 48 px, anchored at the tip)
//   NinesRecoPins.icon(place)  the same as a Leaflet icon
//   NinesRecoPins.pick(items, options) -> the ids of the pins to show (see below)
// place: { score (0-99, or null), distinction ('none' | 'plate' | 'bib' | '1_star' | '2_stars' | '3_stars'),
//          green (Green Star), closed, dined (the current club has dined there),
//          otherDined (a club the member is not in has dined there, the current club has not) }
//
// Look (spec "Pin look"): every pin the same size, 2px outline #0b1a14. Fill gold when the current club has
// dined there, bronze when a club the member is not in has (and the current club has not), white otherwise; closed restaurants grey with a small red cross. The score in the middle in
// bold dark text. Stars under the score, all the same small size: Michelin 1 to 3 (dark), or one red star
// for a Bib Gourmand, then a Green Star last (so up to 4). 1 star centred, 2 side by side, 3 as an inverted
// triangle, 4 as three across and one below; with 3 or more the score moves up 2.5 px.
(function () {
  'use strict';

  var OUTLINE = '#0b1a14';
  var GOLD = '#d9b45b';
  var BRONZE = '#cd7f32';
  var WHITE = '#ffffff';
  var GREY = '#56635b';
  var RED = '#c8102e';
  var GREEN = '#2e9e6b';
  var W = 36, H = 48;
  var CX = 18, CY = 17;          // centre of the round head
  var STAR_R = 3.75;             // 0.75 of a 5 px star
  var STAR_GAP = 8;              // between star centres

  // a 5-point star centred on (x, y)
  function star(x, y, colour) {
    var pts = [];
    for (var i = 0; i < 10; i++) {
      var r = i % 2 ? STAR_R * 0.45 : STAR_R;
      var a = -Math.PI / 2 + i * Math.PI / 5;
      pts.push((x + r * Math.cos(a)).toFixed(2) + ',' + (y + r * Math.sin(a)).toFixed(2));
    }
    return '<polygon points="' + pts.join(' ') + '" fill="' + colour + '"/>';
  }

  function starColours(place) {
    var list = [];
    var n = { '1_star': 1, '2_stars': 2, '3_stars': 3 }[place.distinction] || 0;
    for (var i = 0; i < n; i++) list.push(OUTLINE);
    if (place.distinction === 'bib') list.push(RED);
    if (place.green) list.push(GREEN);
    return list;
  }

  // star centres for 1 to 4 stars, and where the score sits
  function layout(count) {
    var g = STAR_GAP;
    if (count === 0) return { scoreY: CY, stars: [] };
    if (count === 1) return { scoreY: CY - 3, stars: [[CX, CY + 7]] };
    if (count === 2) return { scoreY: CY - 3, stars: [[CX - g / 2, CY + 7], [CX + g / 2, CY + 7]] };
    if (count === 3) return { scoreY: CY - 5.5, stars: [[CX - g / 2, CY + 4.5], [CX + g / 2, CY + 4.5], [CX, CY + 11]] };
    return { scoreY: CY - 5.5, stars: [[CX - g, CY + 4.5], [CX, CY + 4.5], [CX + g, CY + 4.5], [CX, CY + 11]] };
  }

  function svg(place) {
    var closed = !!place.closed;
    var fill = closed ? GREY : place.dined ? GOLD : place.otherDined ? BRONZE : WHITE;
    var ink = closed ? '#eef1ef' : OUTLINE;
    var colours = starColours(place).slice(0, 4);
    var lay = layout(colours.length);
    var parts = [];
    parts.push('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' + W + ' ' + H + '" width="' + W + '" height="' + H + '" aria-hidden="true" focusable="false">');
    parts.push('<path class="drop-shape" d="M18 46C14.5 39.5 3 29.5 3 17a15 15 0 1 1 30 0c0 12.5-11.5 22.5-15 29z" fill="' + fill + '" stroke="' + OUTLINE + '" stroke-width="2" stroke-linejoin="round"/>');
    if (typeof place.score === 'number') {
      parts.push('<text x="' + CX + '" y="' + lay.scoreY + '" text-anchor="middle" dominant-baseline="central" font-family="system-ui, -apple-system, Segoe UI, sans-serif" font-size="13" font-weight="700" fill="' + ink + '">' + Math.max(0, Math.min(99, Math.round(place.score))) + '</text>');
    } else {
      parts.push('<circle cx="' + CX + '" cy="' + lay.scoreY + '" r="2.5" fill="' + ink + '"/>');
    }
    colours.forEach(function (c, i) { parts.push(star(lay.stars[i][0], lay.stars[i][1], closed && c === OUTLINE ? ink : c)); });
    if (closed) {
      parts.push('<circle class="drop-badge" cx="29.5" cy="6.5" r="5.5" fill="' + RED + '" stroke="' + OUTLINE + '" stroke-width="1.5"/>');
      parts.push('<path d="M27.3 4.3l4.4 4.4M31.7 4.3l-4.4 4.4" stroke="#fff" stroke-width="1.6" stroke-linecap="round"/>');
    }
    parts.push('</svg>');
    return parts.join('');
  }

  function icon(place) {
    return window.L.divIcon({ className: 'reco-pin reco-drop' + (place.closed ? ' is-closed' : '') + (place.dined ? ' is-dined' : '') + (place.otherDined ? ' is-other-dined' : ''),
      html: svg(place), iconSize: [W, H], iconAnchor: [CX, H - 2], popupAnchor: [0, -(H - 4)] });
  }

  // Which pins show (spec "Which pins show"), run whenever the map stops moving:
  //   items: [{ id, x, y, score }] in screen pixels (Leaflet latLngToContainerPoint), only those in view
  //   options: { zoom, settings: { score_floor, base_zoom, pin_spacing_px, cell_px }, keep: [ids always shown],
  //              all: true to skip the floor and the spacing (e.g. while a search is typed) }
  // Highest score first; a pin closer than the spacing to one already placed is skipped (the higher score
  // wins). A pin needs score_floor / 2^(zoom - base_zoom) points, halving with each zoom level, except the
  // best pin of each cell_px square, which is always eligible (a new city is never empty), still subject to
  // the spacing. The kept pins (the selected one) are placed first, whatever their score.
  function pick(items, options) {
    var s = options.settings || {};
    var spacing = Number(s.pin_spacing_px) || 38;
    var cell = Number(s.cell_px) || 150;
    var floor = (s.score_floor == null ? 25 : Number(s.score_floor)) / Math.pow(2, options.zoom - (Number(s.base_zoom) || 12));
    var keep = {};
    (options.keep || []).forEach(function (id) { if (id) keep[id] = true; });
    var scoreOf = function (it) { return typeof it.score === 'number' ? it.score : -1; };
    var sorted = items.slice().sort(function (a, b) { return scoreOf(b) - scoreOf(a) || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0); });
    if (options.all) return sorted.map(function (it) { return it.id; });
    var best = {};
    sorted.forEach(function (it) {
      var key = Math.floor(it.x / cell) + ':' + Math.floor(it.y / cell);
      if (!best[key]) best[key] = it;
    });
    var placed = [];
    var shown = [];
    sorted.forEach(function (it) { if (keep[it.id]) { placed.push(it); shown.push(it.id); } });
    var sq = spacing * spacing;
    sorted.forEach(function (it) {
      if (keep[it.id]) return;
      var key = Math.floor(it.x / cell) + ':' + Math.floor(it.y / cell);
      if (scoreOf(it) < floor && best[key] !== it) return;
      for (var i = 0; i < placed.length; i++) {
        var dx = placed[i].x - it.x, dy = placed[i].y - it.y;
        if (dx * dx + dy * dy < sq) return;
      }
      placed.push(it);
      shown.push(it.id);
    });
    return shown;
  }

  window.NinesRecoPins = { svg: svg, icon: icon, pick: pick, colours: { gold: GOLD, bronze: BRONZE, grey: GREY, red: RED, green: GREEN, outline: OUTLINE } };
})();
