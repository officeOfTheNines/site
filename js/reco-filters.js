// Map filters on the members map (js/reco-filters.js), spec "Filters".
//   NinesRecoFilters.create(container, options) -> { test(place), active() -> number of choices, clear(), club() }
//     container  where the "Filters" button goes (the top bar, after the search)
//     options    { places()   -> the restaurants loaded (for the counts and the tag list)
//                  clubs()    -> [{ id, name }] every club (later: partner clubs only)
//                  members()  -> [{ id, name, me }] members of my clubs with a reco on the map, me first
//                  topTags()  -> the 5 tags most used by my clubs' members, most used first
//                  onChange(what) }   what = 'club' when the club changed (new Trend scores), else 'filter'
// From top to bottom:
//   Recos from (All clubs | a club): restaurants with a reco posted from that club; the Trend counts that
//     club only (the page reloads the scores; the cards' own "Recos from" follows). My club members (All
//     members | me | a member): restaurants that member recommended or supported.
//   Trend: a range from 0 to ∞ (∞ = no upper limit; 100 is never shown). Restaurants without a Trend
//     pass only while the low end is 0.
//   Michelin: a range None, Bib Gourmand … 3 stars (the whole range = no filter; Bib … 3★ = any distinction) and a Green Star toggle; a
//     restaurant passes if it is in the range or (when on) has a Green Star.
//   Tags: the 5 most used by my clubs' members as chips, any other tag through a box that completes it.
//     A restaurant passes if it has any chosen tag.
//   Hide closed.
// Different filters combine with AND. The choices last until the page is reloaded.
(function () {
  'use strict';

  var N = window.Nines;
  if (!N || N.loadFailed) return;
  var el = N.el;
  var fr = N.lang === 'fr';

  var W = fr ? {
    filters: 'Filtres', title: 'Filtrer la carte',
    from: 'Recos de', allClubs: 'Tous les clubs', who: 'Membres de mes clubs', allMembers: 'Tous les membres', me: ' (moi)',
    trend: 'Cote', michelin: 'Michelin', green: 'Étoile verte', tags: 'Tags', other: 'Autre',
    tagBox: 'Autre tag', tagHint: 'Tapez un tag puis Entrée', addTag: 'Ajouter', removeTag: function (t) { return 'Retirer #' + t; },
    noTags: 'Pas encore de tags.', hideClosed: 'Masquer les fermés',
    any: 'tous', infinity: '∞',
    show: function (n) { return n === 1 ? 'Voir 1 restaurant' : 'Voir ' + n + ' restaurants'; },
    clear: 'Tout effacer', close: 'Fermer',
    button: function (n) { return n ? 'Filtres · ' + n : 'Filtres'; },
    buttonLabel: function (n) { return n ? 'Filtres, ' + n + (n === 1 ? ' choisi' : ' choisis') : 'Filtres'; },
    min: 'minimum', max: 'maximum'
  } : {
    filters: 'Filters', title: 'Filter the map',
    from: 'Recos from', allClubs: 'All clubs', who: 'My club members', allMembers: 'All members', me: ' (me)',
    trend: 'Trend', michelin: 'Michelin', green: 'Green Star', tags: 'Tags', other: 'Other',
    tagBox: 'Another tag', tagHint: 'Type a tag, then Enter', addTag: 'Add', removeTag: function (t) { return 'Remove #' + t; },
    noTags: 'No tags yet.', hideClosed: 'Hide closed',
    any: 'any', infinity: '∞',
    show: function (n) { return n === 1 ? 'Show 1 restaurant' : 'Show ' + n + ' restaurants'; },
    clear: 'Clear all', close: 'Close',
    button: function (n) { return n ? 'Filters · ' + n : 'Filters'; },
    buttonLabel: function (n) { return n ? 'Filters, ' + n + ' chosen' : 'Filters'; },
    min: 'minimum', max: 'maximum'
  };

  // Trend: every whole number 0 … 99, then ∞ (stored as 100: no upper limit)
  var TREND_TOP = 100;
  // Michelin stops, left to right
  // (None = no Bib or star: no distinction, or only the Michelin plate)
  var STARS = ['none', 'bib', '1_star', '2_stars', '3_stars'];
  var STAR_LABEL = fr ? ['Aucune', 'Bib', '1★', '2★', '3★'] : ['None', 'Bib', '1★', '2★', '3★'];
  var STAR_TEXT = fr ? ['Aucune distinction', 'Bib Gourmand', '1 étoile', '2 étoiles', '3 étoiles'] : ['No distinction', 'Bib Gourmand', '1 star', '2 stars', '3 stars'];
  function starIndex(p) { var i = STARS.indexOf(p.distinction); return i === -1 ? 0 : i; }   // plate, unknown: None

  function blank() {
    return { club: null, member: null, trend: [0, TREND_TOP], stars: [0, STARS.length - 1], green: false, tags: [], hideClosed: false };
  }

  function create(container, options) {
    var state = blank();

    function trendOn() { return state.trend[0] > 0 || state.trend[1] < TREND_TOP; }
    function starsOn() { return state.stars[0] > 0 || state.stars[1] < STARS.length - 1; }
    function active() {
      return (state.club ? 1 : 0) + (state.member ? 1 : 0) + (trendOn() ? 1 : 0) + (starsOn() || state.green ? 1 : 0) +
             state.tags.length + (state.hideClosed ? 1 : 0);
    }

    function test(p) {
      if (state.hideClosed && p.closed) return false;
      var comments = p.comments || [];
      if (state.club && !comments.some(function (c) { return c.club_id === state.club; })) return false;
      if (state.member && !comments.some(function (c) { return c.author_id === state.member; }) &&
          (p.supporters || []).indexOf(state.member) === -1) return false;
      if (trendOn()) {
        var s = typeof p.score === 'number' ? p.score : null;
        if (s === null) { if (state.trend[0] > 0) return false; }
        else if (s < state.trend[0] || (state.trend[1] < TREND_TOP && s > state.trend[1])) return false;
      }
      if (starsOn() || state.green) {
        var i = starIndex(p);
        var inRange = starsOn() && i >= state.stars[0] && i <= state.stars[1];
        if (!inRange && !(state.green && p.green)) return false;
      }
      if (state.tags.length && !(p.tags || []).some(function (x) { return state.tags.indexOf(x) !== -1; })) return false;
      return true;
    }

    // a funnel and "Filters · 2"; on phones only the funnel and the number (room for the search),
    // the full words stay in aria-label
    var button = el('button', { type: 'button', className: 'recos-filter-button', 'aria-haspopup': 'dialog', 'data-no-i18n': true });
    button.innerHTML = '<svg viewBox="0 0 24 24" width="18" height="18" aria-hidden="true" focusable="false"><path d="M4 5h16l-6.2 7.4V19l-3.6-1.8v-4.8z" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"/></svg>';
    var words = el('span', { className: 'filter-words' });
    var badge = el('span', { className: 'filter-badge', 'aria-hidden': 'true' });
    button.appendChild(words);
    button.appendChild(badge);
    container.appendChild(button);
    function paintButton() {
      var n = active();
      words.textContent = W.button(n);
      badge.textContent = n ? String(n) : '';
      button.setAttribute('aria-label', W.buttonLabel(n));
      button.title = W.filters;
      button.classList.toggle('is-active', n > 0);
    }
    paintButton();

    function changed(what) { paintButton(); if (options.onChange) options.onChange(what || 'filter'); }

    function clear() {
      var hadClub = !!state.club;
      state = blank();
      changed(hadClub ? 'club' : 'filter');
    }

    var uid = 0;
    function nextId(prefix) { return prefix + '-' + (++uid); }

    // a chip: a checkbox with its label, styled as a pill
    function chip(text, checked, onToggle, count, extraClass) {
      var id = nextId('rf');
      var input = el('input', { type: 'checkbox', id: id, checked: !!checked });
      input.addEventListener('change', function () { onToggle(input.checked); });
      var parts = [el('span', { text: text })];
      if (count != null) parts.push(el('span', { className: 'chip-count', text: String(count) }));
      return el('span', { className: 'filter-chip' + (extraClass ? ' ' + extraClass : '') }, [input, el('label', { 'for': id }, parts)]);
    }

    // a select with its label above
    function picker(labelText, first, items, value, onPick) {
      var id = nextId('rf');
      var select = el('select', { id: id });
      select.appendChild(el('option', { value: '', text: first }));
      items.forEach(function (x) {
        var o = el('option', { value: String(x.id), text: x.name });
        if (x.id === value) o.selected = true;
        select.appendChild(o);
      });
      select.addEventListener('change', function () { onPick(select.value); });
      return el('div', { className: 'filter-pick' }, [el('label', { 'for': id, text: labelText }), select]);
    }

    // two thumbs on one gold track: [low, high] on stops 0 … top
    function range2(name, top, value, ticks, valueText, onMove) {
      var lo = el('input', { type: 'range', min: '0', max: String(top), step: '1', value: String(value[0]), 'aria-label': name + ', ' + W.min });
      var hi = el('input', { type: 'range', min: '0', max: String(top), step: '1', value: String(value[1]), 'aria-label': name + ', ' + W.max });
      var fill = el('span', { className: 'range2-fill' });
      var box = el('div', { className: 'range2' }, [el('span', { className: 'range2-track' }), fill, lo, hi]);
      var tickRow = el('div', { className: 'range2-ticks', 'aria-hidden': 'true' }, ticks.map(function (t) { return el('span', { text: t }); }));
      function paint() {
        var a = Number(lo.value), b = Number(hi.value);
        // CSSOM: allowed by the page's policy
        fill.style.left = (a / top * 100) + '%';
        fill.style.right = (100 - b / top * 100) + '%';
        lo.setAttribute('aria-valuetext', valueText(a));
        hi.setAttribute('aria-valuetext', valueText(b));
        // the low thumb on top when both sit at the right end, so it can still be dragged back
        lo.classList.toggle('is-top', a >= top - 0.5 && b >= top - 0.5);
      }
      function move(which) {
        var a = Number(lo.value), b = Number(hi.value);
        if (a > b) { if (which === lo) lo.value = String(b); else hi.value = String(a); }
        paint();
        onMove([Number(lo.value), Number(hi.value)]);
      }
      lo.addEventListener('input', function () { move(lo); });
      hi.addEventListener('input', function () { move(hi); });
      paint();
      return el('div', { className: 'range2-wrap' }, [box, tickRow]);
    }

    function openDialog() {
      var all = options.places ? options.places() : [];
      var clubs = options.clubs ? options.clubs() : [];
      var members = options.members ? options.members() : [];
      var top = options.topTags ? options.topTags() : [];

      // every tag on the loaded restaurants (the box completes from these), with its number of restaurants
      var counts = {};
      all.forEach(function (p) { (p.tags || []).forEach(function (t) { counts[t] = (counts[t] || 0) + 1; }); });
      var allTags = Object.keys(counts).sort();

      var showButton = el('button', { type: 'button', className: 'button' });
      function paintShow() { showButton.textContent = W.show(all.filter(test).length); }
      function update(what) { paintShow(); changed(what); }

      // Recos from + My club members, side by side
      var pickers = el('div', { className: 'filter-picks' }, [
        picker(W.from, W.allClubs, clubs, state.club, function (v) {
          state.club = v ? Number(v) : null;
          update('club');
          // the Trend counts change with the club: the count on the button follows once they are in
          if (options.afterScores) options.afterScores(paintShow);
        }),
        picker(W.who, W.allMembers, members.map(function (m) { return { id: m.id, name: m.name + (m.me ? W.me : '') }; }), state.member, function (v) {
          state.member = v || null;
          update();
        })
      ]);
      if (!members.length) pickers.lastChild.hidden = true;
      if (clubs.length < 2) pickers.firstChild.hidden = true;

      // Trend 0 … ∞
      var trendTicks = ['0', '25', '50', '75', W.infinity];
      var trendShown = el('span', { className: 'filter-range-value' });
      function trendText(v) { return v >= TREND_TOP ? W.infinity : String(v); }
      function paintTrend() { trendShown.textContent = trendText(state.trend[0]) + ' – ' + trendText(state.trend[1]); }
      var trendRange = range2(W.trend, TREND_TOP, state.trend, trendTicks, trendText,
        function (v) { state.trend = v; paintTrend(); update(); });
      paintTrend();

      // Michelin Bib … 3★, and the Green Star toggle on the right
      var starsShown = el('span', { className: 'filter-range-value' });
      function paintStars() {
        starsShown.textContent = starsOn()
          ? (state.stars[0] === state.stars[1] ? STAR_TEXT[state.stars[0]] : STAR_LABEL[state.stars[0]] + ' – ' + STAR_LABEL[state.stars[1]])
          : W.any;
      }
      var starsRange = range2(W.michelin, STARS.length - 1, state.stars, STAR_LABEL,
        function (v) { return STAR_TEXT[v]; },
        function (v) { state.stars = v; paintStars(); update(); });
      paintStars();
      var greenButton = el('button', { type: 'button', className: 'filter-green', title: W.green, 'aria-label': W.green, 'aria-pressed': String(state.green) });
      greenButton.innerHTML = '<svg viewBox="0 0 24 24" width="24" height="24" aria-hidden="true" focusable="false"><path d="M12 2.8l2.75 5.9 6.45.75-4.78 4.4 1.3 6.37L12 17l-5.72 3.22 1.3-6.37L2.8 9.45l6.45-.75z" stroke-linejoin="round"/></svg>';
      greenButton.addEventListener('click', function () {
        state.green = !state.green;
        greenButton.setAttribute('aria-pressed', String(state.green));
        update();
      });

      // Tags: the 5 most used in my clubs, then a box for any other
      var tagChips = el('div', { className: 'filter-chips' });
      var listId = nextId('rf-tags');
      var tagInput = el('input', { type: 'text', list: listId, autocomplete: 'off', spellcheck: false, placeholder: W.tagHint, 'aria-label': W.tagBox });
      var datalist = el('datalist', { id: listId }, allTags.map(function (t) { return el('option', { value: t }); }));
      function paintTags() {
        tagChips.replaceChildren();
        top.forEach(function (t) {
          tagChips.appendChild(chip('#' + t, state.tags.indexOf(t) !== -1, function (on) {
            if (on && state.tags.indexOf(t) === -1) state.tags.push(t);
            if (!on) state.tags = state.tags.filter(function (x) { return x !== t; });
            update();
          }, counts[t] || 0));
        });
        // other chosen tags: a chip with its ×
        state.tags.filter(function (t) { return top.indexOf(t) === -1; }).forEach(function (t) {
          var x = el('button', { type: 'button', className: 'filter-tag-chosen', 'aria-label': W.removeTag(t) }, [el('span', { text: '#' + t }), el('span', { 'aria-hidden': 'true', text: '×' })]);
          x.addEventListener('click', function () { state.tags = state.tags.filter(function (y) { return y !== t; }); paintTags(); update(); tagInput.focus(); });
          tagChips.appendChild(x);
        });
        if (!top.length && !state.tags.length && !allTags.length) tagChips.appendChild(el('p', { className: 'muted small', text: W.noTags }));
      }
      function addTyped() {
        var t = tagInput.value.trim().replace(/^#+/, '').toLowerCase();
        if (!t) return;
        if (!counts[t]) { tagInput.setCustomValidity(fr ? 'Aucun restaurant n’a ce tag' : 'No restaurant has this tag'); tagInput.reportValidity(); return; }
        tagInput.setCustomValidity('');
        if (state.tags.indexOf(t) === -1) state.tags.push(t);
        tagInput.value = '';
        paintTags();
        update();
      }
      tagInput.addEventListener('keydown', function (e) { if (e.key === 'Enter') { e.preventDefault(); addTyped(); } });
      tagInput.addEventListener('input', function (e) {
        tagInput.setCustomValidity('');
        // a tag picked from the suggestions (not typed letter by letter) is added at once
        if ((!e.inputType || e.inputType === 'insertReplacementText') && counts[tagInput.value.trim().toLowerCase()]) addTyped();
      });
      var addTagButton = el('button', { type: 'button', className: 'button secondary filter-tag-add', text: W.addTag });
      addTagButton.addEventListener('click', addTyped);
      paintTags();

      var clearButton = el('button', { type: 'button', className: 'button secondary', text: W.clear });
      var closeX = el('button', { type: 'button', className: 'bar-button sheet-close', 'aria-label': W.close, text: '×' });

      var dialog = el('dialog', { className: 'dialog recos-filter-dialog', 'aria-labelledby': 'rf-title', 'data-no-i18n': true }, [
        el('div', { className: 'sheet-head' }, [el('h2', { id: 'rf-title', text: W.title }), closeX]),
        pickers,
        el('fieldset', { className: 'filter-group filter-trend' }, [el('legend', {}, [el('span', { text: W.trend }), trendShown]), trendRange]),
        el('fieldset', { className: 'filter-group filter-michelin' }, [el('legend', {}, [el('span', { text: W.michelin }), starsShown]),
          el('div', { className: 'filter-michelin-row' }, [starsRange, greenButton])]),
        el('fieldset', { className: 'filter-group' }, [el('legend', { text: W.tags }), tagChips,
          el('div', { className: 'filter-tag-box' }, [tagInput, datalist, addTagButton])]),
        el('fieldset', { className: 'filter-group' }, [el('legend', { text: W.other }), el('div', { className: 'filter-chips' }, [
          chip(W.hideClosed, state.hideClosed, function (on) { state.hideClosed = on; update(); })
        ])]),
        el('div', { className: 'actions' }, [showButton, clearButton])
      ]);
      document.body.appendChild(dialog);
      paintShow();

      function done() { if (dialog.open) dialog.close(); dialog.remove(); button.focus(); }
      showButton.addEventListener('click', done);
      closeX.addEventListener('click', done);
      clearButton.addEventListener('click', function () { done(); clear(); openDialog(); });   // the same dialog, all reset
      dialog.addEventListener('cancel', function (e) { e.preventDefault(); done(); });   // Escape
      dialog.addEventListener('click', function (e) { if (e.target === dialog) done(); });   // a tap outside
      dialog.showModal();
      var first = dialog.querySelector('.filter-pick:not([hidden]) select, input');
      if (first) first.focus();
    }
    button.addEventListener('click', openDialog);

    return { test: test, active: active, clear: clear, club: function () { return state.club; } };
  }

  window.NinesRecoFilters = { create: create };
})();
