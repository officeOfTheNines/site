// The vote screen (members/vote.html?event=<dinner>), phone first.
// dinner_voting_state(dinner) says whether this member may vote (attended, not a brigadier of that
// dinner, voting open, not voted yet) and gives the club's criteria and scale. cast_dinner_vote(dinner,
// scores) records the vote and returns the vote number, once: the database keeps that this member voted,
// never what, so the number cannot be shown again later. This phone keeps it (js/vote.js) for "Show my
// vote number". If the connection drops, the member taps Confirm again: the database never counts a vote
// twice, and a retry that finds the vote already recorded says so.
(function () {
  'use strict';

  var N = window.Nines;
  if (!N || N.loadFailed) {
    window.NinesPageLoadFailed();
    return;
  }
  var el = N.el;
  var fr = N.lang === 'fr';
  var T = function (s) { return window.NinesI18n ? window.NinesI18n.translate(s) : s; };
  var V = window.NinesVote;

  var eventId = new URLSearchParams(window.location.search).get('event') || '';
  var state = null;
  var userId = 'me';
  var sending = false;
  var triedOnce = false;   // a send already went out (its answer may have been lost)

  var statusNode = document.getElementById('vote-status');
  var errorNode = document.getElementById('vote-error');
  var form = document.getElementById('vote-form');
  var fields = document.getElementById('vote-fields');
  var confirmBox = document.getElementById('vote-confirm');
  var summary = document.getElementById('vote-summary');
  var sendButton = document.getElementById('vote-send');
  var doneBox = document.getElementById('vote-done');

  var dayFormat = new Intl.DateTimeFormat(fr ? 'fr-FR' : 'en-GB', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric' });
  function dayText(iso) { var p = String(iso).split('-').map(Number); return dayFormat.format(new Date(p[0], p[1] - 1, p[2])); }
  function numText(n) { return Number(n).toLocaleString(fr ? 'fr-FR' : 'en-GB', { maximumFractionDigits: 2 }); }
  function showError(text) { errorNode.textContent = text || ''; errorNode.hidden = !text; }
  function step(name) {
    form.hidden = name !== 'form';
    confirmBox.hidden = name !== 'confirm';
    doneBox.hidden = name !== 'done';
    window.scrollTo(0, 0);
  }

  // "8,5" or "8.5" -> 8.5; empty -> null; anything else (or more than two decimals) -> NaN
  function parse(text) {
    var v = String(text || '').trim().replace(',', '.');
    if (v === '') return null;
    return /^\d+(\.\d{1,2})?$/.test(v) ? Number(v) : NaN;
  }

  function buildFields() {
    var scale = state.scale;
    document.getElementById('vote-scale').textContent = T('Each score is out of') + ' ' + scale + T(', with up to two decimals.');
    fields.replaceChildren.apply(fields, state.criteria.map(function (c) {
      var id = 'vote-' + c.code;
      var slider = el('input', { type: 'range', min: '0', max: String(scale), step: '0.5', value: String(scale / 2),
                                 className: 'vote-slider is-unset', 'aria-label': c.label, 'data-code': c.code });
      var input = el('input', { type: 'text', id: id, inputmode: 'decimal', autocomplete: 'off', className: 'vote-number',
                                placeholder: '–', 'data-code': c.code });
      slider.addEventListener('input', function () {
        input.value = numText(slider.value);
        slider.classList.remove('is-unset');
        input.classList.remove('is-invalid');
      });
      input.addEventListener('input', function () {
        var v = parse(input.value);
        var ok = v === null || (!isNaN(v) && v <= scale);
        input.classList.toggle('is-invalid', !ok);
        if (v !== null && ok) { slider.value = String(v); slider.classList.remove('is-unset'); }
      });
      return el('div', { className: 'vote-field' }, [
        el('div', { className: 'vote-field-head' }, [
          el('label', c.builtin ? { for: id, text: c.label } : { for: id, 'data-no-i18n': true, text: c.label }),
          el('span', { className: 'vote-field-value' }, [input, el('span', { className: 'muted', 'data-no-i18n': true, text: '/ ' + scale })])
        ]),
        slider
      ]);
    }));
  }

  function values() {
    var out = {}, bad = null;
    state.criteria.forEach(function (c) {
      var input = document.getElementById('vote-' + c.code);
      var v = parse(input.value);
      if (!bad && (v === null || isNaN(v) || v > state.scale)) bad = { code: c.code, input: input, empty: v === null };
      out[c.code] = v;
    });
    return { scores: out, bad: bad };
  }

  form.addEventListener('submit', function (e) {
    e.preventDefault();
    var r = values();
    if (r.bad) {
      showError(r.bad.empty ? T('Please give every score.') : T('Scores are from 0 to') + ' ' + state.scale + T(', with up to two decimals.'));
      r.bad.input.classList.add('is-invalid');
      r.bad.input.focus();
      return;
    }
    showError('');
    summary.replaceChildren.apply(summary, state.criteria.map(function (c) {
      return el('li', null, [
        el('span', c.builtin ? { text: c.label } : { 'data-no-i18n': true, text: c.label }),
        el('strong', { 'data-no-i18n': true, text: numText(r.scores[c.code]) + ' / ' + state.scale })
      ]);
    }));
    step('confirm');
    sendButton.focus();
  });

  document.getElementById('vote-back').addEventListener('click', function () { showError(''); step('form'); });

  function showDone(code) {
    document.getElementById('vote-done-text').textContent = code ? T('Your vote number is:') : '';
    document.getElementById('vote-code').textContent = code || '';
    document.getElementById('vote-code').hidden = !code;
    document.getElementById('vote-done-help').hidden = !code;
    document.getElementById('vote-screenshot').hidden = !code;
    if (!code) {
      document.getElementById('vote-done-text').textContent =
        T('Your vote was recorded, but the connection dropped before your vote number arrived, so it cannot be shown.');
    }
    statusNode.textContent = '';
    step('done');
  }

  sendButton.addEventListener('click', async function () {
    if (sending) return;
    var r = values();
    if (r.bad) { step('form'); return; }
    sending = true;
    sendButton.disabled = true;
    showError('');
    statusNode.textContent = T('Sending your vote…');
    var res;
    try {
      res = await N.client.rpc('cast_dinner_vote', { p_event: eventId, p_scores: r.scores });
    } catch (err) {
      res = { error: err };
    }
    sending = false;
    sendButton.disabled = false;
    statusNode.textContent = '';
    if (!res.error && res.data) {
      V.saveCode(userId, eventId, res.data);
      showDone(res.data);
      return;
    }
    var msg = String((res.error && res.error.message) || '');
    if (/already voted/i.test(msg) && triedOnce) {
      // the first send went through but its answer was lost
      showDone(null);
      return;
    }
    if (/failed to fetch|network|load failed|timeout|abort/i.test(msg) || !msg) triedOnce = true;
    showError(T('Your vote was not sent.') + ' ' + N.friendlyError(res.error) + ' ' + T('Tap "Confirm my vote" to try again.'));
  });

  function explain(s) {
    if (s.i_voted) return 'You have already voted for this dinner.';
    if (s.status === 'not_open') return 'Voting is not open for this dinner yet.';
    if (s.status === 'closed') return 'Voting for this dinner is closed.';
    if (s.is_brigadier) return 'Brigadiers do not vote on their own dinner.';
    if (!s.attended) return 'Only members who attended this dinner can vote.';
    return '';
  }

  N.guardMembersPage().then(async function (access) {
    if (!access) return;
    userId = access.session && access.session.user ? access.session.user.id : 'me';
    N.showState('ready');
    if (!/^[0-9a-f-]{36}$/i.test(eventId)) { statusNode.textContent = T('This link is not complete. Open the vote from the home page.'); return; }
    var r = await N.client.rpc('dinner_voting_state', { p_event: eventId });
    if (r.error) { statusNode.textContent = ''; showError(T('Could not load the vote.') + ' ' + N.friendlyError(r.error)); return; }
    state = r.data;
    document.getElementById('vote-dinner').textContent = (state.venue_name ? state.venue_name + ' · ' : '') + dayText(state.event_date);
    if (!state.i_can_vote) {
      var text = T(explain(state));
      var code = state.i_voted ? V.savedCode(userId, eventId) : null;
      statusNode.textContent = text;
      if (code) {
        statusNode.appendChild(document.createTextNode(' ' + T('Your vote number:') + ' '));
        statusNode.appendChild(el('strong', { className: 'vote-code', 'data-no-i18n': true, text: code }));
      }
      return;
    }
    statusNode.textContent = '';
    buildFields();
    step('form');
  });
})();
