// Dinner dashboard (members/dinner-admin.html?club=<club>&dinner=<dinner>): one dinner on one screen for
// admins of its club and super admins. Members never get here (sent back to the member home); every call
// below is a database function that checks the caller is an admin of the dinner's club.
//   the dinner ........... admin_club_events(club)            replies ........ admin_event_answers(dinner)
//   change an answer ..... admin_set_answer(dinner, member, answer or null)
//   close replies ........ admin_set_rsvp_status(dinner, 'closed')
//   voting ............... admin_event_ratings(dinner) (counts, criteria, ratings, the club's settings)
//                          admin_set_voting(dinner, true / false): open, close, reopen; never touches ratings
//   votes ................ admin_dinner_votes(dinner); admin_add_ballot(dinner, scores); admin_delete_ballot(dinner, code)
//   averages ............. admin_vote_averages(dinner) (fills the ratings boxes; nothing saved)
//   ratings .............. admin_save_ratings(dinner, {code: value}): the only action that writes ratings
//   brigadiers voting .... admin_set_brigadiers_vote(club, on)
//   photos ............... dinner_photos(dinner) and js/dinner-photos.js (add here; captions and order in Manage dinners)
// Nothing changes until a button is pressed.
(function () {
  'use strict';

  var N = window.Nines;
  if (!N || N.loadFailed) {
    window.NinesPageLoadFailed();
    return;
  }

  var client = N.client;
  var el = N.el;
  var DA = window.NinesDinnerAdmin;
  var DP = window.NinesDinnerPhotos;
  var T = function (s) { return window.NinesI18n ? window.NinesI18n.translate(s) : s; };
  var $ = function (id) { return document.getElementById(id); };
  var PHOTOS_MAX = 30;
  var REPLIES_TEXT = { not_open: 'Replies not open', open: 'Replies open', closed: 'Replies closed' };
  var VOTING_TEXT = { not_open: 'Voting not open', open: 'Voting open', closed: 'Voting closed' };

  var club = null, tz = 'Europe/London', slug = null;
  var D = DA.dates(function () { return tz; });
  var dinnerId = new URLSearchParams(window.location.search).get('dinner');
  var ev = null;                                    // the dinner's row from admin_club_events
  var rows = [], filter = 'all';                     // replies
  var rd = null;                                    // admin_event_ratings
  var avgs = { ballot_count: 0, averages: {} };     // admin_vote_averages
  var votes = [], votesShown = false, sureDelete = null;
  var saveConfirm = false;
  var timer = null;
  var photos = [], urls = {};

  function showError(text) { $('dash-status').textContent = ''; $('dash-error').textContent = text || ''; }
  function showStatus(text) { $('dash-error').textContent = ''; $('dash-status').textContent = text || ''; }
  function fail(prefix, error) { showError(T(prefix) + ' ' + T(N.friendlyError(error))); }
  function label(c) { return c.builtin ? T(c.label) : c.label; }
  function dated() { return ev && ev.event_date && ev.event_date <= D.clubToday(); }   // today's dinner or a past one
  function brigadiersVote() { return !!(rd && rd.brigadiers_vote); }
  function votingStarted() { return rd && rd.voting_status !== 'not_open'; }

  // ---- Header and details ----

  function renderHead() {
    $('dash-title').textContent = ev.venue_name || T('Venue to be announced');
    $('dash-date').textContent = D.dayText(ev.event_date);
    var rb = $('dash-replies-badge');
    rb.textContent = T(REPLIES_TEXT[ev.rsvp_status] || ev.rsvp_status);
    rb.className = 'status-badge status-' + ev.rsvp_status;
    $('dash-brigadiers').textContent = ev.brigadiers && ev.brigadiers.length ? T('Brigadiers:') + ' ' + ev.brigadiers.join(' & ') : '';
    $('dash-close-replies').hidden = ev.rsvp_status === 'closed';
    var past = ev.event_date < D.clubToday();
    $('dash-as-member').href = past
      ? 'recos.html?view=dinners&dinner=' + encodeURIComponent(ev.event_id) + '&club=' + encodeURIComponent(club.id)
      : 'index.html?club=' + encodeURIComponent(club.id);
    var list = $('details-list');
    var item = function (k, v) { return [el('dt', { text: k }), el('dd', { 'data-no-i18n': true, text: v })]; };
    var replies = T(REPLIES_TEXT[ev.rsvp_status] || ev.rsvp_status) + (ev.rsvp_deadline ? ', ' + T('until') + ' ' + D.stampText(ev.rsvp_deadline) : '');
    list.replaceChildren.apply(list, [].concat(
      item(T('Date'), D.dayText(ev.event_date)),
      item(T('Venue'), ev.venue_name || T('Venue to be announced')),
      item(T('Brigadiers'), ev.brigadiers && ev.brigadiers.length ? ev.brigadiers.join(' & ') : T('None')),
      item(T('Replies'), replies)));
  }

  $('dash-close-replies').addEventListener('click', async function () {
    if (!window.confirm(T('Close replies? Members can no longer answer; nothing is deleted.'))) return;
    var r = await client.rpc('admin_set_rsvp_status', { p_event: ev.event_id, p_status: 'closed' });
    if (r.error) { fail('Could not close replies.', r.error); return; }
    showStatus('Replies closed.');
    await loadEvent();
  });

  async function loadEvent() {
    var r = await client.rpc('admin_club_events', { p_club: club.id });
    if (r.error) { fail('Could not load the dinner.', r.error); return false; }
    ev = (r.data || []).find(function (e) { return e.event_id === dinnerId; }) || null;
    if (!ev) return false;
    renderHead();
    return true;
  }

  // ---- Replies ----

  function matches(r, f) {
    if (f === 'attending') return r.answer === 'attending';
    if (f === 'not_attending') return r.answer === 'not_attending';
    if (f === 'none') return !r.answer && r.is_member;
    if (f === 'not_voted') return DA.notVotedYet(r, brigadiersVote());
    return true;
  }
  function setFilter(f) {
    filter = f;
    document.querySelectorAll('#replies-filter [data-filter], #dash-tiles [data-filter]').forEach(function (b) {
      b.setAttribute('aria-checked', String(b.dataset.filter === filter));
    });
    renderReplies();
  }
  document.querySelectorAll('#replies-filter [data-filter]').forEach(function (b) {
    b.addEventListener('click', function () { setFilter(b.dataset.filter); });
  });
  document.querySelectorAll('#dash-tiles [data-filter]').forEach(function (b) {
    b.addEventListener('click', function () { setFilter(filter === b.dataset.filter ? 'all' : b.dataset.filter); });
  });

  async function loadReplies() {
    var r = await client.rpc('admin_event_answers', { p_event: ev.event_id });
    if (r.error) { fail('Could not load the replies.', r.error); return; }
    rows = r.data || [];
    renderReplies();
  }

  // the vote mark: green tick voted, red cross not yet, white cross brigadier not voting, grey dash not
  // attending (or no answer); nothing for attending members before voting opens
  function voteState(r) {
    if (r.answer !== 'attending') return 'absent';
    if (!votingStarted()) return null;
    if (DA.brigadierOut(r, brigadiersVote())) return 'brigadier';
    return r.has_voted ? 'done' : 'missing';
  }
  var VOTE_TEXT = { done: 'Voted', missing: 'Not voted yet', brigadier: 'Brigadier, not voting', absent: 'Not attending' };
  var VOTE_MARK = { done: '✓', missing: '✕', brigadier: '✕', absent: '–' };

  function renderReplies() {
    ['attending', 'not_attending', 'none', 'not_voted'].forEach(function (f) {
      var n = f === 'not_voted' && !votingStarted() ? '–' : String(rows.filter(function (r) { return matches(r, f); }).length);
      document.querySelector('[data-count="' + f + '"]').textContent = n;
    });
    var shown = rows.filter(function (r) { return matches(r, filter); });
    var body = $('replies-body');
    body.replaceChildren();
    // one compact line per member; a tap opens the details and the change buttons
    shown.forEach(function (r) {
      var vs = voteState(r);
      var line = el('button', { type: 'button', className: 'reply-line' + (r.is_member ? '' : ' is-former'),
        'aria-label': r.display_name + (r.is_brigadier ? ' (' + T('Brigadier') + ')' : '') + ', ' + T(DA.answerText(r.answer)) + (vs && vs !== 'absent' ? ', ' + T(VOTE_TEXT[vs]) : '') }, [
        el('span', { className: 'reply-line-name' + (r.is_brigadier ? ' is-brigadier' : ''), 'data-no-i18n': true, text: r.display_name }),
        el('span', { className: 'reply-line-answer answer-pill answer-' + (r.answer || 'none'), text: r.answer ? DA.answerText(r.answer) : 'No answer' }),
        el('span', { className: 'vote-mark' + (vs ? ' vote-mark-' + vs : ''), 'aria-hidden': 'true', 'data-no-i18n': true,
                     title: vs ? T(VOTE_TEXT[vs]) : '', text: vs ? VOTE_MARK[vs] : '' })
      ]);
      line.addEventListener('click', function () { openReply(r); });
      body.appendChild(el('li', null, [line]));
    });
    if (!shown.length) body.appendChild(el('li', { className: 'muted small', text: 'Nobody in this list.' }));
    // chasing the members who have not voted
    var chase = $('dash-chase');
    chase.hidden = filter !== 'not_voted' || !votingStarted();
    if (!chase.hidden) {
      $('dash-chase-text').textContent = shown.length === 1 ? T('1 attending member has not voted yet.')
        : shown.length + ' ' + T('attending members have not voted yet.');
      $('dash-copy-emails').hidden = !shown.length;
    }
    var foot = T('Showing') + ' ' + shown.length + ' ' + T('of') + ' ' + rows.length + '.';
    if (rd && !brigadiersVote() && rd.has_brigadiers && votingStarted()) foot += ' ' + T('At this club the brigadiers do not vote, so they are not listed as missing (club setting).');
    $('replies-foot').textContent = foot;
  }

  // the pop-up: answer, dates, who set it, the vote flag, and the change buttons
  var replyDialog = $('reply-dialog');
  function openReply(r) {
    $('reply-dialog-name').textContent = r.display_name;
    var vs = voteState(r);
    var facts = [
      [T('Answer'), T(DA.answerText(r.answer))],
      r.first_answered_at ? [T('First answered'), D.stampText(r.first_answered_at)] : null,
      r.last_changed_at ? [T('Last changed'), D.stampText(r.last_changed_at)] : null,
      r.set_by ? [T('Set by'), T(r.set_by === 'admin' ? 'An admin (locked)' : 'The member')] : null,
      vs && vs !== 'absent' ? [T('Vote'), T(VOTE_TEXT[vs])] : null,
      r.is_member ? null : [T('Member'), T('No longer a member')],
      r.is_brigadier ? [T('Role'), T('Brigadier of this dinner')] : null
    ].filter(Boolean);
    var dl = $('reply-dialog-facts');
    dl.replaceChildren.apply(dl, [].concat.apply([], facts.map(function (f) {
      return [el('dt', { 'data-no-i18n': true, text: f[0] }), el('dd', { 'data-no-i18n': true, text: f[1] })];
    })));
    var acts = $('reply-dialog-actions');
    acts.replaceChildren();
    [['attending', 'Attending'], ['not_attending', 'Not attending']].forEach(function (pair) {
      var b = el('button', { type: 'button', className: 'button' + (r.answer === pair[0] ? ' secondary' : ''), text: pair[1] });
      b.disabled = r.answer === pair[0] && r.set_by === 'admin';
      b.addEventListener('click', function () { replyDialog.close(); setAnswer(r, pair[0]); });
      acts.appendChild(b);
    });
    if (r.answer) {
      var clear = el('button', { type: 'button', className: 'button link danger-link', text: 'Clear the answer' });
      clear.addEventListener('click', function () { replyDialog.close(); setAnswer(r, null); });
      acts.appendChild(clear);
    }
    if (replyDialog.showModal) replyDialog.showModal(); else replyDialog.setAttribute('open', '');
  }
  $('reply-dialog-close').addEventListener('click', function () { replyDialog.close(); });

  async function setAnswer(r, answer) {
    var res = await client.rpc('admin_set_answer', { p_event: ev.event_id, p_profile: r.profile_id, p_answer: answer });
    if (res.error) { fail('Could not set the answer.', res.error); return; }
    showStatus(answer ? T('Answer set for') + ' ' + r.display_name + '.' : T('Answer cleared for') + ' ' + r.display_name + '.');
    await loadReplies();
    loadVoting(false);
  }

  $('dash-copy-emails').addEventListener('click', async function () {
    var emails = rows.filter(function (r) { return matches(r, filter); }).map(function (r) { return r.email; }).filter(Boolean);
    var text = emails.join(', ');
    try {
      await navigator.clipboard.writeText(text);
      showStatus(emails.length === 1 ? '1 email copied.' : emails.length + ' ' + T('emails copied.'));
    } catch (e) {
      window.prompt(T('Copy these emails:'), text);
    }
  });

  // Replies fold on phones (closed at first, so Voting and Ratings are close at hand)
  var phone = window.matchMedia ? window.matchMedia('(max-width: 720px)') : { matches: false };
  function setRepliesOpen(open) {
    $('replies-card').classList.toggle('is-collapsed', !open);
    $('replies-collapse').setAttribute('aria-expanded', String(open || !phone.matches));
  }
  setRepliesOpen(!phone.matches);
  $('replies-collapse').addEventListener('click', function () {
    if (phone.matches) setRepliesOpen($('replies-card').classList.contains('is-collapsed'));
  });
  document.querySelectorAll('#dash-tiles [data-filter]').forEach(function (b) {
    b.addEventListener('click', function () { setRepliesOpen(true); });
  });

  // sync (next to Ratings): reload the votes and replies, then offer to set the ratings to the
  // averages of the votes, in a pop-up showing the figures and how the Overall is worked out
  var syncValues = null;
  $('dash-refresh').addEventListener('click', async function () {
    var b = this;
    b.disabled = true;
    b.classList.add('is-spinning');
    try { await Promise.all([loadReplies(), loadVoting(false)]); }
    finally { b.disabled = false; b.classList.remove('is-spinning'); }
    if (!rd || !dated()) return;
    if (!avgs.ballot_count) { $('ratings-note').textContent = T('No votes yet.'); return; }
    openSync();
  });

  function round2(n) { return n == null || isNaN(n) ? null : Math.round(Number(n) * 100) / 100; }

  function openSync() {
    var crit = rd.criteria, w = rd.weights || {};
    var now = {}, next = {};
    crit.forEach(function (c) { now[c.code] = c.value == null ? null : Number(c.value); next[c.code] = round2(avgs.averages[c.code]); });
    syncValues = next;
    var changed = function (c) { return now[c.code] !== next[c.code]; };
    var same = !crit.some(changed);
    $('sync-dialog-count').textContent = T('Averages of the votes') + ' (' + avgs.ballot_count + ').';
    var row = function (cells, cls) { return el('tr', cls ? { className: cls } : null, cells); };
    var overallNow = rd.overall == null ? null : Number(rd.overall), overallNext = DA.overallOf(next, w);
    $('sync-table').replaceChildren(
      el('thead', null, [row([el('th', { scope: 'col', text: '' }), el('th', { scope: 'col', text: T('Now') }), el('th', { scope: 'col', text: T('From the votes') })])]),
      el('tbody', null, crit.map(function (c) {
        return row([el('td', { text: label(c) }), el('td', { text: DA.fixed2(now[c.code]) }), el('td', { text: DA.fixed2(next[c.code]) })], changed(c) ? 'is-changed' : '');
      }).concat([row([el('td', { text: T('Overall') }), el('td', { text: DA.fixed2(overallNow) }), el('td', { text: DA.fixed2(overallNext) })],
        'votes-average' + (round2(overallNow) !== round2(overallNext) ? ' is-changed' : ''))]))
    );
    var weighted = crit.filter(function (c) { return Number(w[c.code]) > 0; });
    var total = weighted.reduce(function (t, c) { return t + Number(w[c.code]); }, 0);
    $('sync-formula').textContent = T('Overall') + ' = (' + weighted.map(function (c) { return label(c) + ' × ' + Number(w[c.code]); }).join(' + ') + ') ÷ ' + total;
    $('sync-formula-values').textContent = '= (' + weighted.map(function (c) { return DA.fixed2(next[c.code]) + ' × ' + Number(w[c.code]); }).join(' + ') + ') ÷ ' + total + ' = ' + DA.fixed2(overallNext);
    $('sync-dialog-same').hidden = !same;
    $('sync-dialog-save').hidden = same;
    var d = $('sync-dialog');
    if (typeof d.showModal === 'function') d.showModal(); else d.setAttribute('open', '');
  }
  $('sync-dialog-close').addEventListener('click', function () { $('sync-dialog').close(); });
  $('sync-dialog-save').addEventListener('click', async function () {
    var b = this;
    b.disabled = true;
    var r = await client.rpc('admin_save_ratings', { p_event: ev.event_id, p_ratings: syncValues });
    b.disabled = false;
    $('sync-dialog').close();
    if (r.error) { fail('Could not save the ratings.', r.error); return; }
    await loadVoting(true);
    $('ratings-note').textContent = T('Ratings updated from the votes.');
  });

  $('replies-csv').addEventListener('click', function () {
    DA.downloadRepliesCsv(rows, { started: votingStarted(), brigadiersVote: brigadiersVote(), stampText: D.stampText, date: ev.event_date });
  });

  // ---- Voting ----

  async function loadVoting(fillForm) {
    var r = await client.rpc('admin_event_ratings', { p_event: ev.event_id });
    if (r.error) { fail('Could not load the ratings.', r.error); return; }
    rd = r.data;
    var a = await client.rpc('admin_vote_averages', { p_event: ev.event_id });
    if (!a.error && a.data) avgs = { ballot_count: a.data.ballot_count || 0, averages: a.data.averages || {} };
    renderVoting();
    if (fillForm) renderRatingsForm(); else compareRatings();
    renderReplies();
    if (votesShown) await loadVotes();
  }

  function renderVoting() {
    var st = rd.voting_status;
    var hb = $('dash-voting-badge');
    hb.hidden = st === 'not_open';
    hb.textContent = T(VOTING_TEXT[st]);
    hb.className = 'status-badge status-' + (st === 'open' ? 'open' : 'closed');
    $('voting-before').hidden = dated();
    $('voting-body').hidden = !dated();
    var b = $('voting-badge');
    b.textContent = T(VOTING_TEXT[st]);
    b.className = 'status-badge status-' + (st === 'open' ? 'open' : 'closed');
    $('voting-count').textContent = T(DA.votedText(rd));
    $('voting-bar').style.width = (rd.eligible_count ? Math.min(100, Math.round(rd.voted_count / rd.eligible_count * 100)) : 0) + '%';
    $('voting-toggle').textContent = T(st === 'open' ? 'Close voting' : st === 'closed' ? 'Reopen voting' : 'Open voting');
    $('voting-toggle').className = 'button' + (st === 'open' ? ' secondary' : '');
    var on = brigadiersVote();
    $('brig-line').textContent = T(on ? 'At this club, brigadiers vote on their own dinner too.' : 'At this club, brigadiers do not vote on their own dinner.');
    $('brig-toggle').textContent = T(on ? 'Stop brigadiers voting' : 'Let brigadiers vote');
    if (timer) { clearInterval(timer); timer = null; }
    if (st === 'open') timer = setInterval(function () { if (!document.hidden) { loadVoting(false); loadReplies(); } }, 20000);
  }

  $('voting-toggle').addEventListener('click', async function () {
    var st = rd.voting_status, open = st !== 'open';
    if (st === 'not_open' && !window.confirm(T('Open voting for this dinner? Members who attended can then vote on their phone.'))) return;
    if (st === 'open' && !window.confirm(T('Close voting? The ratings are not changed. You can reopen it.'))) return;
    this.disabled = true;
    var r = await client.rpc('admin_set_voting', { p_event: ev.event_id, p_open: open });
    this.disabled = false;
    if (r.error) { fail(open ? 'Could not open voting.' : 'Could not close voting.', r.error); return; }
    showStatus(open ? 'Voting is open.' : 'Voting closed.');
    await loadVoting(false);
  });

  $('brig-toggle').addEventListener('click', async function () {
    var on = !brigadiersVote();
    if (!window.confirm(T(on ? 'Let brigadiers vote on their own dinner? This applies to every dinner of the club.'
                              : 'Stop brigadiers voting on their own dinner? This applies to every dinner of the club.'))) return;
    var r = await client.rpc('admin_set_brigadiers_vote', { p_club: club.id, p_on: on });
    if (r.error) { fail('Could not change the setting.', r.error); return; }
    showStatus('Setting saved.');
    await loadVoting(false);
    await loadReplies();
  });

  // the votes, on demand: vote number and scores, never a name
  async function loadVotes() {
    var r = await client.rpc('admin_dinner_votes', { p_event: ev.event_id });
    if (r.error) { fail('Could not load the votes.', r.error); return; }
    votes = r.data || [];
    renderVotes();
  }

  function renderVotes() {
    var crit = rd.criteria;
    var head = el('tr', null, [el('th', { scope: 'col', text: 'Vote number' })]
      .concat(crit.map(function (c) { return el('th', { scope: 'col', 'data-no-i18n': true, text: label(c) }); }))
      .concat([el('th', { scope: 'col' }, [el('span', { className: 'visually-hidden', text: 'Delete' })])]));
    var body = votes.map(function (v) {
      var del = el('button', { type: 'button', className: 'button link danger-link', 'aria-label': T('Delete vote') + ' ' + v.code,
                               text: T(sureDelete === v.code ? 'Sure? Delete' : 'Delete') });
      del.addEventListener('click', function () {
        if (sureDelete !== v.code) { sureDelete = v.code; renderVotes(); return; }
        deleteVote(v.code);
      });
      return el('tr', { className: v.admin_added ? 'is-added' : '' }, [
        el('td', { className: 'vote-code' }, [el('span', { 'data-no-i18n': true, text: v.code }),
          v.admin_added ? el('span', { className: 'vote-tag', text: 'Added by admin' }) : null])
      ].concat(crit.map(function (c) {
        var n = v.scores ? v.scores[c.code] : null;
        return el('td', { 'data-no-i18n': true, text: n == null ? '–' : DA.fixed2(n) });
      })).concat([el('td', null, [del])]));
    });
    var n = avgs.ballot_count;
    if (n) {
      body.push(el('tr', { className: 'votes-average' }, [el('td', { text: T('Average') + ' (' + (n === 1 ? T('1 vote') : n + ' ' + T('votes')) + ')' })]
        .concat(crit.map(function (c) { return el('td', { 'data-no-i18n': true, text: DA.fixed2(avgs.averages[c.code]) }); }))
        .concat([el('td')])));
    } else {
      body.push(el('tr', null, [el('td', { colspan: String(crit.length + 2), className: 'muted', text: 'No votes yet.' })]));
    }
    $('votes-table').replaceChildren(el('thead', null, [head]), el('tbody', null, body));
    var fields = $('add-vote-fields');
    if (fields.dataset.ready !== String(rd.event_id)) {
      fields.dataset.ready = String(rd.event_id);
      fields.replaceChildren.apply(fields, crit.map(function (c) {
        var id = 'add-' + c.code;
        return el('div', { className: 'rating-field' }, [
          el('label', { for: id, 'data-no-i18n': true, text: label(c) }),
          el('input', { type: 'text', id: id, inputmode: 'decimal', autocomplete: 'off', 'data-code': c.code, placeholder: '0–' + rd.scale })
        ]);
      }));
    }
  }

  $('votes-show').addEventListener('click', async function () {
    votesShown = !votesShown;
    sureDelete = null;
    this.textContent = T(votesShown ? 'Hide votes' : 'Show votes');
    this.setAttribute('aria-expanded', String(votesShown));
    $('votes-box').hidden = !votesShown;
    if (votesShown) await loadVotes();
  });

  async function deleteVote(code) {
    sureDelete = null;
    var r = await client.rpc('admin_delete_ballot', { p_event: ev.event_id, p_code: code });
    if (r.error) { fail('Could not delete the vote.', r.error); return; }
    showStatus(T('Vote') + ' ' + code + ' ' + T('deleted.'));
    await loadVoting(false);
  }

  $('add-vote-form').addEventListener('submit', async function (e) {
    e.preventDefault();
    var scores = {}, bad = null;
    $('add-vote-fields').querySelectorAll('input[data-code]').forEach(function (i) {
      var v = DA.readNumber(i.value);
      if (!bad && (v == null || isNaN(v) || v > rd.scale)) bad = i;
      scores[i.dataset.code] = v;
    });
    var note = $('add-vote-note');
    if (bad) { note.textContent = T('Enter every score, from 0 to') + ' ' + rd.scale + T(', with up to two decimals.'); bad.focus(); return; }
    $('add-vote').disabled = true;
    var r = await client.rpc('admin_add_ballot', { p_event: ev.event_id, p_scores: scores });
    $('add-vote').disabled = false;
    if (r.error) { note.textContent = ''; fail('Could not add the vote.', r.error); return; }
    $('add-vote-fields').querySelectorAll('input').forEach(function (i) { i.value = ''; });
    note.textContent = '';
    $('add-vote-dialog').close();
    showStatus(T('Vote') + ' ' + r.data + ' ' + T('added.'));
    await loadVoting(false);
  });
  // adding a vote is rare: a link under the votes table opens the form in a pop-up
  $('add-vote-open').addEventListener('click', function () {
    $('add-vote-note').textContent = '';
    var d = $('add-vote-dialog');
    if (typeof d.showModal === 'function') d.showModal(); else d.setAttribute('open', '');
    var first = $('add-vote-fields').querySelector('input');
    if (first) first.focus();
  });
  $('add-vote-close').addEventListener('click', function () { $('add-vote-dialog').close(); });

  // ---- Ratings ----

  function formValues() {
    var out = {};
    $('ratings-fields').querySelectorAll('input[data-code]').forEach(function (i) { out[i.dataset.code] = DA.readNumber(i.value); });
    return out;
  }

  function renderRatingsForm() {
    $('ratings-before').hidden = dated();
    $('ratings-form').hidden = !dated();
    var fields = $('ratings-fields');
    fields.replaceChildren.apply(fields, rd.criteria.map(function (c) {
      var id = 'rating-' + c.code;
      var input = el('input', { type: 'text', id: id, inputmode: 'decimal', autocomplete: 'off', 'data-code': c.code, value: DA.decimal(c.value) });
      input.addEventListener('input', function () { setConfirm(false); $('ratings-note').textContent = ''; compareRatings(); });
      return el('div', { className: 'rating-field' }, [
        el('label', { for: id, 'data-no-i18n': true, text: label(c) }),
        input,
        el('span', { className: 'muted small', 'data-no-i18n': true, text: '/ ' + rd.scale })
      ]);
    }));
    var w = rd.weights || {};
    $('ratings-weights').textContent = '(' + rd.criteria.filter(function (c) { return Number(w[c.code]) > 0; })
      .map(function (c) { return label(c).toLowerCase() + ' ' + Number(w[c.code]); }).join(', ') + ')';
    $('ratings-overall').textContent = DA.scoreText(rd.overall);
    setConfirm(false);
    compareRatings(true);
  }

  // the badge, the help line and the orange box: the figures against the averages of the current votes
  function compareRatings(keepOverall) {
    if (!rd || !$('ratings-fields').children.length) return;
    var values = formValues();
    if (!keepOverall) $('ratings-overall').textContent = DA.scoreText(DA.overallOf(values, rd.weights));
    // the SAVED final ratings against the votes: red ring on the sync icon and Compute, and a warning
    var saved = {};
    rd.criteria.forEach(function (c) { saved[c.code] = c.value == null ? null : Number(c.value); });
    var stale = !!avgs.ballot_count && DA.differences(rd.criteria, saved, avgs.averages).length > 0;
    $('ratings-compute').classList.toggle('needs-sync', stale);
    $('dash-refresh').classList.toggle('needs-sync', stale);
    $('ratings-mismatch').hidden = !stale;
    var n = avgs.ballot_count;
    var diffs = n ? DA.differences(rd.criteria, values, avgs.averages) : [];
    var src = $('ratings-source');
    src.hidden = !n;
    var saved = rd.criteria.some(function (c) { return c.value != null; });
    src.textContent = T(!diffs.length ? 'From the votes' : saved ? 'Edited by an admin' : 'Not saved yet');
    src.className = 'status-badge ' + (diffs.length ? 'status-edited' : 'status-open');
    var help = T('Out of') + ' ' + rd.scale + T(', with up to two decimals.') + ' ';
    help += n ? T('Votes so far') + ' (' + n + '): ' + rd.criteria.map(function (c) { return label(c).toLowerCase() + ' ' + DA.fixed2(avgs.averages[c.code]); }).join(', ') + '. '
              : T('No votes for this dinner.') + ' ';
    help += T('Type over a figure to correct it. Every save is logged with your name and the time; the votes are never changed.');
    $('ratings-help').textContent = help;
    $('ratings-warning').hidden = !diffs.length;
    $('ratings-diff').textContent = diffs.map(function (d) {
      return label(d) + ' ' + DA.fixed2(d.value) + ' (' + T('votes:') + ' ' + DA.fixed2(d.average) + ')';
    }).join(', ') + '.';
    if (!diffs.length) setConfirm(false);
    return diffs;
  }
  $('ratings-help').setAttribute('data-no-i18n', '');

  function setConfirm(on) {
    saveConfirm = on;
    $('ratings-save').textContent = T(on ? 'Save anyway' : 'Save final ratings');
    $('ratings-cancel').hidden = !on;
    $('ratings-confirm').hidden = !on;
  }
  $('ratings-cancel').addEventListener('click', function () { setConfirm(false); });

  $('ratings-compute').addEventListener('click', function () {
    setConfirm(false);
    if (!avgs.ballot_count) { $('ratings-note').textContent = T('No votes yet.'); return; }
    $('ratings-fields').querySelectorAll('input[data-code]').forEach(function (i) {
      var a = avgs.averages[i.dataset.code];
      i.value = a == null ? '0' : String(Number(a));
    });
    $('ratings-note').textContent = T('Filled from the votes. Nothing is saved yet.');
    compareRatings();
  });

  $('ratings-form').addEventListener('submit', async function (e) {
    e.preventDefault();
    var values = formValues(), bad = null;
    rd.criteria.forEach(function (c) {
      var v = values[c.code];
      if (!bad && v != null && (isNaN(v) || v > rd.scale)) bad = c;
    });
    if (bad) {
      showError(T('Scores are from 0 to') + ' ' + rd.scale + T(', with up to two decimals.'));
      $('rating-' + bad.code).focus();
      return;
    }
    var diffs = compareRatings() || [];
    if (diffs.length && !saveConfirm) { setConfirm(true); return; }   // first tap: the warning only
    $('ratings-save').disabled = true;
    var r = await client.rpc('admin_save_ratings', { p_event: ev.event_id, p_ratings: values });
    $('ratings-save').disabled = false;
    if (r.error) { fail('Could not save the ratings.', r.error); return; }
    await loadVoting(true);   // the Overall the database computed
    $('ratings-note').textContent = T(diffs.length ? 'Saved. The difference from the votes is logged.' : 'Saved.');
  });

  // ---- Menu (step 35): a PDF or a photo in the club's folder of the private menus bucket ----

  var menuUrl = null;
  var MENU_TYPES = { 'application/pdf': 'pdf', 'image/jpeg': 'jpg', 'image/png': 'png', 'image/webp': 'webp' };
  function ownFile(url) { return !!url && !!slug && url.indexOf('menus/' + slug + '/') === 0; }

  async function loadMenu() {
    var r = await client.rpc('admin_event_menu', { p_event: ev.event_id });
    if (r.error) { $('dash-menu-state').textContent = T('Could not load the menu.'); return; }
    menuUrl = r.data || null;
    renderMenu();
  }
  function renderMenu() {
    $('dash-menu-state').textContent = T(menuUrl ? (/^https:/.test(menuUrl) ? 'A link to the menu is set.' : 'A menu is uploaded.') : 'No menu yet.');
    $('dash-menu-view').hidden = !menuUrl;
    $('dash-menu-remove').hidden = !menuUrl;
    $('dash-menu-upload-text').textContent = T(menuUrl ? 'Replace menu' : 'Upload menu');
  }
  $('dash-menu-view').addEventListener('click', function () {
    if (window.NinesMenuViewer) window.NinesMenuViewer.open(menuUrl, (ev.venue_name ? ev.venue_name + ' · ' : '') + T('Menu'));
  });
  $('dash-menu-input').addEventListener('change', async function () {
    var input = this, file = input.files && input.files[0];
    input.value = '';
    if (!file) return;
    var ext = MENU_TYPES[file.type];
    if (!ext) { showError(T('The menu must be a PDF or a photo (JPEG, PNG, WebP).')); return; }
    if (file.size > 20 * 1024 * 1024) { showError(T('The menu is too large: up to 20 MB.')); return; }
    if (!slug) { showError(T('Could not upload the menu.')); return; }
    var old = menuUrl;
    var path = slug + '/' + ev.event_id.slice(0, 8) + '-' + Date.now() + '.' + ext;
    $('dash-menu-state').textContent = T('Uploading…');
    var up = await client.storage.from('menus').upload(path, file, { contentType: file.type, upsert: false });
    if (up.error) { renderMenu(); fail('Could not upload the menu.', up.error); return; }
    var r = await client.rpc('admin_set_menu', { p_event: ev.event_id, p_menu: 'menus/' + path });
    if (r.error) { client.storage.from('menus').remove([path]); renderMenu(); fail('Could not upload the menu.', r.error); return; }
    if (ownFile(old)) client.storage.from('menus').remove([old.replace(/^menus\//, '')]);   // the replaced file
    menuUrl = r.data;
    renderMenu();
    showStatus(old ? 'Menu replaced.' : 'Menu uploaded.');
  });
  $('dash-menu-remove').addEventListener('click', async function () {
    if (!window.confirm(T('Remove this dinner\'s menu? Members will no longer see it.'))) return;
    var old = menuUrl;
    var r = await client.rpc('admin_set_menu', { p_event: ev.event_id, p_menu: null });
    if (r.error) { fail('Could not remove the menu.', r.error); return; }
    if (ownFile(old)) client.storage.from('menus').remove([old.replace(/^menus\//, '')]);
    menuUrl = null;
    renderMenu();
    showStatus('Menu removed.');
  });

  // ---- Photos ----

  async function loadPhotos() {
    $('photos-before').hidden = dated();
    $('photos-body').hidden = !dated();
    if (!dated() || !DP) return;
    try {
      photos = await DP.list(ev.event_id);
      var missing = photos.map(function (p) { return p.path; }).filter(function (p) { return !urls[p]; });
      Object.assign(urls, await DP.signedUrls(missing));
    } catch (error) { fail('Could not load the photos.', error); return; }
    var grid = $('photos-grid');
    grid.replaceChildren.apply(grid, photos.map(function (p, i) {
      var b = el('button', { type: 'button', className: 'photo-thumb', 'aria-label': T('View photo') + ' ' + (i + 1) }, [el('img', { src: urls[p.path] || '', alt: '' })]);
      b.addEventListener('click', function () { DP.viewer(photos, urls, i); });
      return el('li', null, [b]);
    }));
    $('photos-count').textContent = photos.length + ' ' + T('of') + ' ' + PHOTOS_MAX + '. ' + T('Only members of this club can see them.');
    $('photos-input').disabled = photos.length >= PHOTOS_MAX;
  }

  $('photos-input').addEventListener('change', async function () {
    var input = this, files = Array.prototype.slice.call(input.files || []);
    input.value = '';
    if (!files.length) return;
    showError(''); showStatus('');
    var room = PHOTOS_MAX - photos.length, added = 0, list = $('photos-uploads');
    for (var i = 0; i < files.length; i++) {
      var state = el('span', { className: 'upload-state muted', text: i < room ? 'Uploading…' : 'Not added: a dinner can have up to 30 photos.' });
      var li = el('li', { className: 'upload-line' + (i < room ? '' : ' is-error') }, [el('span', { className: 'upload-name', 'data-no-i18n': true, text: files[i].name }), state]);
      list.appendChild(li);
      if (i >= room) continue;
      try {
        await DP.upload(files[i], slug, ev.event_id, null);
        added++;
        li.classList.add('is-done');
        state.textContent = T('Added');
      } catch (error) {
        li.classList.add('is-error');
        state.textContent = T('Not added:') + ' ' + T(N.friendlyError(error));
      }
    }
    await loadPhotos();
    if (added) showStatus(added === 1 ? '1 photo added.' : added + ' photos added.');
    setTimeout(function () { list.querySelectorAll('.is-done').forEach(function (x) { x.remove(); }); }, 4000);
  });

  // ---- Start ----

  N.guardMembersPage().then(async function (access) {
    if (!access) return;
    club = N.pickClub(access, true);
    // members, and admins of another club: back to the member home
    if (club.role !== 'admin' || !dinnerId) { window.location.replace('index.html'); return; }
    var c = await client.from('clubs').select('timezone, slug').eq('id', club.id).maybeSingle();
    if (!c.error && c.data && c.data.timezone) tz = c.data.timezone;
    if (!c.error && c.data && c.data.slug) slug = c.data.slug;
    if (!(await loadEvent())) { window.location.replace('index.html'); return; }
    var q = '?club=' + encodeURIComponent(club.id);
    $('dash-back').href = 'dinners.html' + q;
    $('details-edit').href = 'dinners.html' + q + '&edit=' + encodeURIComponent(ev.event_id);
    $('photos-manage').href = 'dinners.html' + q + '&photos=' + encodeURIComponent(ev.event_id);
    document.title = T('Dinner dashboard') + ' · ' + D.dayText(ev.event_date);
    N.showState('ready');
    await loadVoting(true);
    await loadReplies();
    loadPhotos();
    loadMenu();
  });
})();
