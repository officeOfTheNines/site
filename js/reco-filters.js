// Map filters on the members map (js/reco-filters.js), spec "Filters".
//   NinesRecoFilters.create(container, options) -> { test(place), active() -> number of choices, clear() }
//     container  where the "Filters" button goes (the top bar, after the search)
//     options    { places() -> the restaurants in scope (for the counts), onChange() }
// Three groups: Guide (Michelin stars, Bib Gourmand, Green Star), member #tags (from recos and supports),
// and "Hide closed". Within a group the choices combine with OR, across groups with AND. The filters are
// applied before choosing which pins show (js/reco-pins.js), so a filtered map is never sparse.
// The choices last until the page is reloaded.
(function () {
  'use strict';

  var N = window.Nines;
  if (!N || N.loadFailed) return;
  var el = N.el;
  var fr = N.lang === 'fr';

  var W = fr ? {
    filters: 'Filtres', title: 'Filtrer la carte', guide: 'Guide', tags: 'Tags des membres', other: 'Autre',
    stars: 'Étoiles Michelin', bib: 'Bib Gourmand', green: 'Étoile verte', hideClosed: 'Masquer les fermés',
    noTags: 'Pas encore de tags. Ajoutez-en à vos recos ou à vos soutiens.',
    show: function (n) { return n === 1 ? 'Voir 1 restaurant' : 'Voir ' + n + ' restaurants'; },
    clear: 'Tout effacer', close: 'Fermer',
    button: function (n) { return n ? 'Filtres · ' + n : 'Filtres'; },
    buttonLabel: function (n) { return n ? 'Filtres, ' + n + (n === 1 ? ' choisi' : ' choisis') : 'Filtres'; }
  } : {
    filters: 'Filters', title: 'Filter the map', guide: 'Guide', tags: 'Member tags', other: 'Other',
    stars: 'Michelin stars', bib: 'Bib Gourmand', green: 'Green Star', hideClosed: 'Hide closed',
    noTags: 'No tags yet. Add some to your recos or supports.',
    show: function (n) { return n === 1 ? 'Show 1 restaurant' : 'Show ' + n + ' restaurants'; },
    clear: 'Clear all', close: 'Close',
    button: function (n) { return n ? 'Filters · ' + n : 'Filters'; },
    buttonLabel: function (n) { return n ? 'Filters, ' + n + ' chosen' : 'Filters'; }
  };

  var GUIDE = [
    { value: 'stars', label: W.stars, test: function (p) { return ['1_star', '2_stars', '3_stars'].indexOf(p.distinction) !== -1; } },
    { value: 'bib', label: W.bib, test: function (p) { return p.distinction === 'bib'; } },
    { value: 'green', label: W.green, test: function (p) { return !!p.green; } }
  ];

  function create(container, options) {
    var state = { guide: {}, tags: {}, hideClosed: false };

    function chosen(group) { return Object.keys(state[group]).filter(function (k) { return state[group][k]; }); }
    function active() { return chosen('guide').length + chosen('tags').length + (state.hideClosed ? 1 : 0); }

    function test(p) {
      if (state.hideClosed && p.closed) return false;
      var g = chosen('guide');
      if (g.length && !GUIDE.some(function (x) { return g.indexOf(x.value) !== -1 && x.test(p); })) return false;
      var t = chosen('tags');
      if (t.length && !(p.tags || []).some(function (x) { return t.indexOf(x) !== -1; })) return false;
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

    function changed() { paintButton(); if (options.onChange) options.onChange(); }

    function clear() {
      state = { guide: {}, tags: {}, hideClosed: false };
      changed();
    }

    // a chip: a checkbox with its label, styled as a pill
    var uid = 0;
    function chip(text, checked, onToggle, count) {
      var id = 'rf-' + (++uid);
      var input = el('input', { type: 'checkbox', id: id, checked: !!checked });
      input.addEventListener('change', function () { onToggle(input.checked); });
      var parts = [el('span', { text: text })];
      if (count != null) parts.push(el('span', { className: 'chip-count', text: String(count) }));
      return el('span', { className: 'filter-chip' }, [input, el('label', { 'for': id }, parts)]);
    }

    function openDialog() {
      var all = options.places ? options.places() : [];
      // tags, most used first (number of restaurants), then A to Z
      var counts = {};
      all.forEach(function (p) { (p.tags || []).forEach(function (t) { counts[t] = (counts[t] || 0) + 1; }); });
      chosen('tags').forEach(function (t) { if (!counts[t]) counts[t] = 0; });
      var tagList = Object.keys(counts).sort(function (a, b) { return counts[b] - counts[a] || (a < b ? -1 : 1); });

      var showButton = el('button', { type: 'button', className: 'button' });
      function paintShow() {
        var n = all.filter(test).length;
        showButton.textContent = W.show(n);
      }
      function update() { paintShow(); changed(); }

      var guideBox = el('div', { className: 'filter-chips' }, GUIDE.map(function (g) {
        return chip(g.label, state.guide[g.value], function (on) { state.guide[g.value] = on; update(); });
      }));
      var tagsBox = tagList.length
        ? el('div', { className: 'filter-chips filter-tags' }, tagList.map(function (t) {
            return chip('#' + t, state.tags[t], function (on) { state.tags[t] = on; update(); }, counts[t]);
          }))
        : el('p', { className: 'muted small', text: W.noTags });
      var otherBox = el('div', { className: 'filter-chips' }, [
        chip(W.hideClosed, state.hideClosed, function (on) { state.hideClosed = on; update(); })
      ]);
      var clearButton = el('button', { type: 'button', className: 'button secondary', text: W.clear });
      var closeX = el('button', { type: 'button', className: 'bar-button sheet-close', 'aria-label': W.close, text: '×' });

      var dialog = el('dialog', { className: 'dialog recos-filter-dialog', 'aria-labelledby': 'rf-title', 'data-no-i18n': true }, [
        el('div', { className: 'sheet-head' }, [el('h2', { id: 'rf-title', text: W.title }), closeX]),
        el('fieldset', { className: 'filter-group' }, [el('legend', { text: W.guide }), guideBox]),
        el('fieldset', { className: 'filter-group' }, [el('legend', { text: W.tags }), tagsBox]),
        el('fieldset', { className: 'filter-group' }, [el('legend', { text: W.other }), otherBox]),
        el('div', { className: 'actions' }, [showButton, clearButton])
      ]);
      document.body.appendChild(dialog);
      paintShow();

      function done() { if (dialog.open) dialog.close(); dialog.remove(); button.focus(); }
      showButton.addEventListener('click', done);
      closeX.addEventListener('click', done);
      clearButton.addEventListener('click', function () {
        dialog.querySelectorAll('input[type=checkbox]').forEach(function (i) { i.checked = false; });
        state = { guide: {}, tags: {}, hideClosed: false };
        update();
      });
      dialog.addEventListener('cancel', function (e) { e.preventDefault(); done(); });   // Escape
      dialog.addEventListener('click', function (e) { if (e.target === dialog) done(); });   // a tap outside
      dialog.showModal();
      var first = dialog.querySelector('input');
      if (first) first.focus();
    }
    button.addEventListener('click', openDialog);

    return { test: test, active: active, clear: clear };
  }

  window.NinesRecoFilters = { create: create };
})();
