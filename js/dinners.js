// Dinners admin screen (members/dinners.html): the club's dinners, adding / editing one, and its replies.
// Club admins of that club only (super admins: every club). Normal members never get here: the menu item
// is admin-only and this page sends anyone else straight back to the member home.
// Every action is an existing database function that checks the caller is an admin of the dinner's club:
//   list ............................ admin_club_events(club)
//   "No answer" counts, Replies ..... admin_event_answers(dinner)   (every active member and their answer)
//   add / edit (date, venue, group) . admin_save_event(club, date, venue, group, dinner)
//   status, "Close dinner" .......... admin_set_rsvp_status(dinner, status)
//   deadline ........................ admin_set_rsvp_deadline(dinner, deadline)   (entered in the club's time zone)
//   venue search .................... admin_venue_options(query)
//   brigadier groups ................ admin_brigadier_group_options(club); a new one: admin_save_brigadier_group
//   force / clear an answer ......... admin_set_answer(dinner, member, answer or null)
//   past dinners: who attended ...... admin_past_attendee_options(dinner); save: admin_save_past_attendees(dinner, ids)
//   ratings (today and past) ........ admin_event_ratings(dinner); save: admin_save_ratings(dinner, {code: value})
//   "Load ratings from votes" ....... admin_vote_averages(dinner): fills the form (3 votes or more); nothing saved
//   "Show votes" .................... admin_dinner_votes(dinner): each vote number and its scores, on demand (no names)
//   photos (today and past) ......... dinner_photos(dinner); add: upload + admin_add_dinner_photo (js/dinner-photos.js);
//                                     caption / order: admin_update_dinner_photo; delete: admin_delete_dinner_photo + the file
//   attendees' vote ................. admin_set_voting(dinner, true); admin_close_voting(dinner, overwrite)
//                                     (the count "7 of 10 voted" comes from admin_event_ratings; never any scores)
// Nothing else is ever deleted from here (saving attendees takes the people left out off that dinner's list).
(function () {
  'use strict';

  var N = window.Nines;
  if (!N || N.loadFailed) {
    window.NinesPageLoadFailed();
    return;
  }

  var client = N.client;
  var el = N.el;
  var fr = N.lang === 'fr';
  var T = function (s) { return window.NinesI18n ? window.NinesI18n.translate(s) : s; };
  var STATUS_TEXT = { not_open: 'Not open', open: 'Open', closed: 'Closed' };
  var NEW_GROUP = 'new';

  var club = null;
  var tz = 'Europe/London';
  var clubSlug = null;
  var events = [];
  var groups = [];
  var members = [];          // [{ id, name }] of the club, for a new brigadier group
  var editing = null;        // the dinner being edited, or null when adding
  var chosenVenue = null;    // { id, name } or null = venue to be announced
  var replies = { event: null, rows: [], filter: 'all' };
  var att = { event: null, people: [], chosen: {}, saved: '' };   // the past dinner whose attendees are edited

  var errorBox = document.getElementById('dinners-error');
  var statusBox = document.getElementById('dinners-status');
  var views = { list: document.getElementById('view-list'), form: document.getElementById('view-form'), replies: document.getElementById('view-replies'),
                attendees: document.getElementById('view-attendees'), ratings: document.getElementById('view-ratings'),
                photos: document.getElementById('view-photos') };
  var form = document.getElementById('event-form');
  var dateInput = document.getElementById('event-date');
  var dateWarning = document.getElementById('date-warning');
  var venueCurrent = document.getElementById('venue-current');
  var venueClear = document.getElementById('venue-clear');
  var venueQuery = document.getElementById('venue-query');
  var venueResults = document.getElementById('venue-results');
  var groupSelect = document.getElementById('event-group');
  var newGroup = document.getElementById('new-group');
  var newGroup1 = document.getElementById('new-group-1');
  var newGroup2 = document.getElementById('new-group-2');
  var statusSelect = document.getElementById('event-status');
  var openHint = document.getElementById('open-hint');
  var deadlineInput = document.getElementById('event-deadline');
  var saveButton = document.getElementById('event-save');
  var closeButton = document.getElementById('event-close');
  var addButton = document.getElementById('add-dinner');
  var ratingsLink = document.getElementById('event-ratings');

  function showError(text) { statusBox.textContent = ''; errorBox.textContent = text || ''; }
  function showStatus(text) { errorBox.textContent = ''; statusBox.textContent = text || ''; }
  function fail(prefix, error) { showError(prefix + ' ' + N.friendlyError(error)); }

  function show(view) {
    Object.keys(views).forEach(function (k) { views[k].hidden = k !== view; });
    if (view !== 'ratings') stopVotingRefresh();
    addButton.hidden = view !== 'list';
    window.scrollTo(0, 0);
  }
  document.querySelectorAll('[data-back]').forEach(function (b) {
    b.addEventListener('click', function () { showError(''); showStatus(''); show('list'); });
  });

  // ---- Dates and times (dinners have a date only; the deadline is a time in the club's time zone) ----

  var dayFormat = new Intl.DateTimeFormat(fr ? 'fr-FR' : 'en-GB', { weekday: 'short', day: 'numeric', month: 'short', year: 'numeric' });
  function dayText(iso) {
    var p = String(iso).split('-').map(Number);
    return dayFormat.format(new Date(p[0], p[1] - 1, p[2]));
  }
  function zoneParts(date) {
    var out = {};
    new Intl.DateTimeFormat('en-GB', { timeZone: tz, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
      .formatToParts(date).forEach(function (x) { out[x.type] = x.value; });
    return out;
  }
  function clubToday() { var p = zoneParts(new Date()); return p.year + '-' + p.month + '-' + p.day; }
  // timestamptz -> "YYYY-MM-DDTHH:MM" in the club's time zone (for <input type="datetime-local">)
  function toClubInput(ts) {
    if (!ts) return '';
    var p = zoneParts(new Date(ts));
    return p.year + '-' + p.month + '-' + p.day + 'T' + p.hour + ':' + p.minute;
  }
  // "YYYY-MM-DDTHH:MM" in the club's time zone -> ISO timestamp (handles summer time)
  function fromClubInput(value) {
    var m = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})/.exec(value || '');
    if (!m) return null;
    var wanted = Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5]);
    var guess = wanted;
    for (var i = 0; i < 3; i++) {
      var p = zoneParts(new Date(guess));
      guess += wanted - Date.UTC(+p.year, +p.month - 1, +p.day, +p.hour, +p.minute);
    }
    return new Date(guess).toISOString();
  }
  function stampText(ts) {
    if (!ts) return '';
    return new Intl.DateTimeFormat(fr ? 'fr-FR' : 'en-GB', { timeZone: tz, day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit', hour12: false }).format(new Date(ts));
  }
  function names(list) { return (list || []).join(' & '); }

  // ---- 1. List ----

  async function loadEvents() {
    var result = await client.rpc('admin_club_events', { p_club: club.id });
    document.getElementById('events-loading').hidden = true;
    if (result.error) { fail('Could not load the dinners.', result.error); return; }
    events = result.data || [];
    renderEvents();
    // "No answer": active members without an answer, for upcoming dinners
    var today = clubToday();
    events.filter(function (e) { return e.event_date >= today; }).forEach(async function (ev) {
      var r = await client.rpc('admin_event_answers', { p_event: ev.event_id });
      if (r.error) return;
      ev.no_answer = (r.data || []).filter(function (x) { return x.is_member && !x.answer; }).length;
      var slot = document.querySelector('[data-no-answer="' + ev.event_id + '"]');
      if (slot) slot.textContent = String(ev.no_answer);
    });
    // "7 of 10 voted" for dinners with voting open
    events.filter(function (e) { return e.voting_status === 'open'; }).forEach(async function (ev) {
      var r = await client.rpc('admin_event_ratings', { p_event: ev.event_id });
      if (r.error || !r.data) return;
      var slot = document.querySelector('[data-voted="' + ev.event_id + '"]');
      if (slot) slot.textContent = votedText(r.data);
    });
  }

  function votedText(d) { return d.voted_count + ' of ' + d.eligible_count + ' voted'; }
  var VOTING_TEXT = { open: 'Voting open', closed: 'Voting closed' };

  function renderEvents() {
    var today = clubToday();
    var upcoming = events.filter(function (e) { return e.event_date >= today; })
      .sort(function (a, b) { return a.event_date < b.event_date ? -1 : a.event_date > b.event_date ? 1 : 0; });
    var past = events.filter(function (e) { return e.event_date < today; });   // newest first, from the database
    var upList = document.getElementById('upcoming-list'), pastList = document.getElementById('past-list');
    upList.replaceChildren.apply(upList, upcoming.map(function (ev) { return eventCard(ev, true); }));
    pastList.replaceChildren.apply(pastList, past.map(function (ev) { return eventCard(ev, false); }));
    document.getElementById('upcoming-heading').hidden = !upcoming.length;
    document.getElementById('past-heading').hidden = !past.length;
    document.getElementById('events-empty').hidden = events.length > 0;
  }

  function count(label, value, slot) {
    return el('li', null, [el('span', { className: 'count-label', text: label }), document.createTextNode(' '),
      el('strong', slot ? { 'data-no-answer': slot, text: value } : { text: value })]);
  }

  function eventCard(ev, upcoming) {
    var repliesButton = el('button', { type: 'button', className: 'button secondary', text: 'Replies' });
    repliesButton.addEventListener('click', function () { openReplies(ev); });
    var editButton = el('button', { type: 'button', className: 'button secondary', text: 'Edit' });
    editButton.addEventListener('click', function () { openForm(ev); });
    var attendeesButton = null;
    if (!upcoming) {
      attendeesButton = el('button', { type: 'button', className: 'button secondary', text: 'Attendees' });
      attendeesButton.addEventListener('click', function () { openAttendees(ev); });
    }
    var ratingsButton = null, photosButton = null;
    if (ev.event_date && ev.event_date <= clubToday()) {   // today's dinner and past ones
      ratingsButton = el('button', { type: 'button', className: 'button secondary', text: 'Ratings' });
      ratingsButton.addEventListener('click', function () { openRatings(ev); });
      if (window.NinesDinnerPhotos && clubSlug) {
        photosButton = el('button', { type: 'button', className: 'button secondary', text: 'Photos' });
        photosButton.addEventListener('click', function () { openPhotos(ev); });
      }
    }
    var votingLine = null;
    if (ev.voting_status === 'open') {
      votingLine = el('p', { className: 'admin-dinner-voting' }, [
        el('span', { className: 'status-badge status-open', text: 'Voting open' }), document.createTextNode(' '),
        el('span', { className: 'muted small', 'data-voted': ev.event_id, text: '…' })]);
    } else if (ev.voting_status === 'closed') {
      votingLine = el('p', { className: 'admin-dinner-voting muted small',
        text: ev.voters_count === 1 ? 'Voting closed: 1 vote' : 'Voting closed: ' + (ev.voters_count || 0) + ' votes' });
    }
    return el('li', { className: 'admin-dinner' + (upcoming ? '' : ' is-past') }, [
      el('div', { className: 'admin-dinner-head' }, [
        el('p', { className: 'admin-dinner-date', 'data-no-i18n': true, text: dayText(ev.event_date) }),
        el('span', { className: 'status-badge status-' + ev.rsvp_status, text: STATUS_TEXT[ev.rsvp_status] || ev.rsvp_status })
      ]),
      ev.venue_name
        ? el('p', { className: 'admin-dinner-venue', 'data-no-i18n': true, text: ev.venue_name })
        : el('p', { className: 'admin-dinner-venue muted', text: 'Venue to be announced' }),
      ev.brigadiers && ev.brigadiers.length ? el('p', { className: 'admin-dinner-brigadiers muted', 'data-no-i18n': true, text: names(ev.brigadiers) }) : null,
      upcoming ? el('ul', { className: 'admin-dinner-counts' }, [
        count('Attending', String(ev.attending)),
        count('Not attending', String(ev.not_attending)),
        count('No answer', ev.no_answer === undefined ? '…' : String(ev.no_answer), ev.event_id)
      ]) : el('ul', { className: 'admin-dinner-counts' }, [count('Attendees', String(ev.attending || 0))]),
      votingLine,
      el('div', { className: 'row-actions' }, [ratingsButton, photosButton, attendeesButton, repliesButton, editButton])
    ]);
  }

  addButton.addEventListener('click', function () { openForm(null); });

  // ---- 2. Add / edit ----

  function fillGroups(selected) {
    groupSelect.replaceChildren(el('option', { value: '', text: 'No brigadier group yet' }));
    groups.forEach(function (g) {
      groupSelect.appendChild(el('option', { value: String(g.id), 'data-no-i18n': true, text: names(g.names) || ('#' + g.id) }));
    });
    groupSelect.appendChild(el('option', { value: NEW_GROUP, text: 'New group from two members…' }));
    groupSelect.value = selected ? String(selected) : '';
    newGroup.hidden = groupSelect.value !== NEW_GROUP;
  }
  function fillMembers() {
    [newGroup1, newGroup2].forEach(function (s) {
      s.replaceChildren(el('option', { value: '', text: 'Choose a member' }));
      members.forEach(function (m) { s.appendChild(el('option', { value: m.id, 'data-no-i18n': true, text: m.name })); });
    });
  }
  groupSelect.addEventListener('change', function () { newGroup.hidden = groupSelect.value !== NEW_GROUP; });

  function setVenue(v) {
    chosenVenue = v;
    venueCurrent.textContent = v ? v.name : T('Venue to be announced');
    venueCurrent.classList.toggle('muted', !v);
    venueClear.hidden = !v;
    venueQuery.value = '';
    venueResults.hidden = true;
    venueResults.replaceChildren();
  }
  venueClear.addEventListener('click', function () { setVenue(null); venueQuery.focus(); });

  var venueTimer = null, venueSeq = 0;
  venueQuery.addEventListener('input', function () {
    clearTimeout(venueTimer);
    var q = venueQuery.value.trim();
    if (!q) { venueResults.hidden = true; return; }
    venueTimer = setTimeout(async function () {
      var seq = ++venueSeq;
      var result = await client.rpc('admin_venue_options', { p_query: q });
      if (seq !== venueSeq) return;
      if (result.error) { fail('Could not search the venues.', result.error); return; }
      venueResults.replaceChildren();
      (result.data || []).forEach(function (v) {
        var b = el('button', { type: 'button', className: 'venue-option' }, [
          el('span', { className: 'venue-option-name', 'data-no-i18n': true, text: v.name }),
          v.address ? el('span', { className: 'muted small', 'data-no-i18n': true, text: v.address }) : null
        ]);
        b.addEventListener('click', function () { setVenue({ id: v.id, name: v.name }); });
        venueResults.appendChild(el('li', null, [b]));
      });
      if (!result.data || !result.data.length) venueResults.appendChild(el('li', { className: 'muted small', text: 'No venue found.' }));
      venueResults.hidden = false;
    }, 250);
  });

  function sameDateDinner() {
    return events.find(function (e) { return e.event_date === dateInput.value && (!editing || e.event_id !== editing.event_id); });
  }
  function updateDateWarning() {
    var other = dateInput.value && sameDateDinner();
    dateWarning.hidden = !other;
    dateWarning.textContent = other ? T('Another dinner of this club is on the same date:') + ' ' + (other.venue_name || T('Venue to be announced')) : '';
  }
  dateInput.addEventListener('input', updateDateWarning);
  dateInput.addEventListener('change', updateDateWarning);

  function updateOpenHint() { openHint.hidden = statusSelect.value !== 'open'; }
  statusSelect.addEventListener('change', updateOpenHint);

  function openForm(ev) {
    editing = ev;
    showError(''); showStatus('');
    form.reset();
    dateInput.value = ev ? ev.event_date : '';
    setVenue(ev && ev.venue_id ? { id: ev.venue_id, name: ev.venue_name } : null);
    fillGroups(ev ? ev.brigadier_group_id : null);
    fillMembers();
    statusSelect.value = ev ? ev.rsvp_status : 'not_open';
    deadlineInput.value = ev ? toClubInput(ev.rsvp_deadline) : '';
    updateOpenHint();
    updateDateWarning();
    document.getElementById('form-heading').textContent = ev ? 'Edit the dinner' : 'Add a dinner';
    saveButton.textContent = ev ? 'Save dinner' : 'Add dinner';
    closeButton.hidden = !ev || ev.rsvp_status === 'closed';
    ratingsLink.hidden = !ev || !ev.event_date || ev.event_date > clubToday();
    show('form');
    dateInput.focus();
  }

  form.addEventListener('submit', async function (e) {
    e.preventDefault();
    if (!dateInput.value) { showError('Please choose a date.'); dateInput.focus(); return; }
    var isPast = editing && editing.event_date < clubToday();
    if (isPast && !window.confirm(T('This dinner is in the past. Save your changes anyway?'))) return;
    var groupId = groupSelect.value && groupSelect.value !== NEW_GROUP ? Number(groupSelect.value) : null;
    if (groupSelect.value === NEW_GROUP) {
      if (!newGroup1.value || !newGroup2.value || newGroup1.value === newGroup2.value) {
        showError('Choose two different members for the new brigadier group.'); newGroup1.focus(); return;
      }
    }
    saveButton.disabled = true;
    try {
      if (groupSelect.value === NEW_GROUP) {
        var g = await client.rpc('admin_save_brigadier_group', { p_club: club.id, p_group_id: null, p_profile_ids: [newGroup1.value, newGroup2.value] });
        if (g.error) throw g.error;
        groupId = g.data;
        await loadGroups();
      }
      var saved = await client.rpc('admin_save_event', {
        p_club: club.id, p_event_date: dateInput.value, p_venue_id: chosenVenue ? chosenVenue.id : null,
        p_brigadier_group_id: groupId, p_event: editing ? editing.event_id : null
      });
      if (saved.error) throw saved.error;
      var id = saved.data;
      var wantStatus = statusSelect.value;
      if (wantStatus !== (editing ? editing.rsvp_status : 'not_open')) {
        var st = await client.rpc('admin_set_rsvp_status', { p_event: id, p_status: wantStatus });
        if (st.error) throw st.error;
      }
      var wantDeadline = deadlineInput.value ? fromClubInput(deadlineInput.value) : null;
      var hadDeadline = editing && editing.rsvp_deadline ? new Date(editing.rsvp_deadline).toISOString() : null;
      if (wantDeadline !== hadDeadline) {
        var dl = await client.rpc('admin_set_rsvp_deadline', { p_event: id, p_deadline: wantDeadline });
        if (dl.error) throw dl.error;
      }
      show('list');
      showStatus(editing ? 'Dinner saved.' : (wantStatus === 'open' ? 'Dinner added and open for replies.' : 'Dinner added. Open it for replies when you are ready.'));
      editing = null;
      await loadEvents();
    } catch (error) {
      fail('Could not save the dinner.', error);
    } finally {
      saveButton.disabled = false;
    }
  });

  // "Close dinner": replies closed (nothing is ever deleted)
  closeButton.addEventListener('click', async function () {
    if (!editing) return;
    if (!window.confirm(T('Close this dinner? Replies stop; nothing is deleted.'))) return;
    var r = await client.rpc('admin_set_rsvp_status', { p_event: editing.event_id, p_status: 'closed' });
    if (r.error) { fail('Could not close the dinner.', r.error); return; }
    show('list');
    showStatus('Dinner closed.');
    editing = null;
    await loadEvents();
  });

  // ---- 3. Replies ----

  function answerText(a) { return a === 'attending' ? 'Attending' : a === 'not_attending' ? 'Not attending' : 'No answer yet'; }

  async function openReplies(ev) {
    replies.event = ev;
    replies.filter = 'all';
    showError(''); showStatus('');
    document.getElementById('replies-dinner').textContent = dayText(ev.event_date) + ' · ' + (ev.venue_name || T('Venue to be announced'));
    paintFilter();
    show('replies');
    await loadReplies();
  }

  async function loadReplies() {
    var result = await client.rpc('admin_event_answers', { p_event: replies.event.event_id });
    if (result.error) { fail('Could not load the replies.', result.error); return; }
    replies.rows = result.data || [];
    renderReplies();
  }

  function paintFilter() {
    document.querySelectorAll('#replies-filter [data-filter]').forEach(function (b) {
      b.setAttribute('aria-checked', String(b.dataset.filter === replies.filter));
    });
  }
  document.querySelectorAll('#replies-filter [data-filter]').forEach(function (b) {
    b.addEventListener('click', function () { replies.filter = b.dataset.filter; paintFilter(); renderReplies(); });
  });

  // the Voted flag: only once voting has been opened for this dinner
  function votingStarted() { return replies.event && replies.event.voting_status && replies.event.voting_status !== 'not_open'; }
  function notVotedYet(r) { return r.answer === 'attending' && r.is_member && !r.is_brigadier && !r.has_voted; }

  function renderReplies() {
    var rows = replies.rows;
    var started = votingStarted();
    document.querySelector('#replies-filter [data-filter="not_voted"]').hidden = !started;
    if (!started && replies.filter === 'not_voted') { replies.filter = 'all'; paintFilter(); }
    var yes = rows.filter(function (r) { return r.answer === 'attending'; }).length;
    var no = rows.filter(function (r) { return r.answer === 'not_attending'; }).length;
    var none = rows.filter(function (r) { return r.is_member && !r.answer; }).length;
    var totals = document.getElementById('replies-totals');
    totals.replaceChildren(count('Attending', String(yes)), count('Not attending', String(no)), count('No answer', String(none)));
    if (started) {
      totals.appendChild(count('Voted', String(rows.filter(function (r) { return r.has_voted; }).length)));
      totals.appendChild(count('Not voted yet', String(rows.filter(notVotedYet).length)));
    }
    var list = document.getElementById('replies-list');
    list.replaceChildren();
    rows.filter(function (r) {
      if (replies.filter === 'attending') return r.answer === 'attending';
      if (replies.filter === 'not_attending') return r.answer === 'not_attending';
      if (replies.filter === 'none') return !r.answer && r.is_member;
      if (replies.filter === 'not_voted') return notVotedYet(r);
      return true;
    }).forEach(function (r) {
      var actions = el('div', { className: 'row-actions' });
      [['attending', 'Force attending'], ['not_attending', 'Force not attending']].forEach(function (pair) {
        if (r.answer === pair[0] && r.set_by === 'admin') return;
        var b = el('button', { type: 'button', className: 'button secondary small', text: pair[1] });
        b.addEventListener('click', function () { force(r, pair[0]); });
        actions.appendChild(b);
      });
      if (r.answer) {
        var clear = el('button', { type: 'button', className: 'button link danger-link', text: 'Clear' });
        clear.addEventListener('click', function () { force(r, null); });
        actions.appendChild(clear);
      }
      var meta = [];
      if (r.last_changed_at) meta.push(el('span', { 'data-no-i18n': true, text: stampText(r.last_changed_at) }));
      if (r.set_by) meta.push(el('span', { text: r.set_by === 'admin' ? 'Set by an admin (locked)' : 'Set by the member' }));
      var vote = null;
      if (started && r.answer === 'attending') {
        vote = r.is_brigadier ? el('span', { className: 'vote-flag vote-brigadier', text: 'Brigadier, not voting' })
          : r.has_voted ? el('span', { className: 'vote-flag vote-done', text: 'Voted' })
          : el('span', { className: 'vote-flag vote-missing', text: 'Not voted yet' });
      } else if (started && r.has_voted) {
        vote = el('span', { className: 'vote-flag vote-done', text: 'Voted' });
      }
      list.appendChild(el('li', { className: 'reply-row' }, [
        el('div', { className: 'reply-who' }, [
          el('span', { className: 'reply-name', 'data-no-i18n': true, text: r.display_name }),
          r.is_member ? null : el('span', { className: 'muted small', text: '(no longer a member)' })
        ]),
        el('div', { className: 'reply-answer' }, [
          el('span', { className: 'answer-badge answer-' + (r.answer || 'none'), text: answerText(r.answer) }),
          vote,
          meta.length ? el('span', { className: 'reply-meta muted small' }, meta.reduce(function (acc, n, i) { return acc.concat(i ? [document.createTextNode(' · '), n] : [n]); }, [])) : null
        ]),
        actions
      ]));
    });
  }

  async function force(r, answer) {
    var result = await client.rpc('admin_set_answer', { p_event: replies.event.event_id, p_profile: r.profile_id, p_answer: answer });
    if (result.error) { fail('Could not set the answer.', result.error); return; }
    showStatus(answer ? 'Answer set for ' + r.display_name + '. They can no longer change it.' : 'Answer cleared for ' + r.display_name + '.');
    await loadReplies();
    loadEvents();
  }

  // CSV of the replies, built in the browser (nothing leaves the page)
  document.getElementById('replies-csv').addEventListener('click', function () {
    var cell = function (v) {
      v = v == null ? '' : String(v);
      if (/^[=+\-@\t\r]/.test(v)) v = "'" + v;
      return /[",;\r\n]/.test(v) ? '"' + v.replace(/"/g, '""') + '"' : v;
    };
    var started = votingStarted();
    var head = ['Member', 'Answer', 'Answered', 'Set by', 'Still a member'].concat(started ? ['Voted'] : []).map(T);
    var lines = [head.map(cell).join(';')];
    replies.rows.forEach(function (r) {
      var row = [r.display_name, r.answer ? T(answerText(r.answer)) : '', stampText(r.last_changed_at), r.set_by ? T(r.set_by === 'admin' ? 'Admin' : 'Member') : '', T(r.is_member ? 'Yes' : 'No')];
      if (started) row.push(r.answer !== 'attending' ? '' : r.is_brigadier ? T('Brigadier, not voting') : T(r.has_voted ? 'Yes' : 'No'));
      lines.push(row.map(cell).join(';'));
    });
    var blob = new Blob(['﻿' + lines.join('\r\n')], { type: 'text/csv;charset=utf-8' });
    var a = el('a', { href: URL.createObjectURL(blob), download: 'replies-' + replies.event.event_date + '.csv' });
    document.body.appendChild(a);
    a.click();
    setTimeout(function () { URL.revokeObjectURL(a.href); a.remove(); }, 0);
  });

  // ---- 4. Ratings and the attendees' vote (today's dinner and past ones) ----
  // The form writes the dinner's scores (admin_save_ratings: an empty field clears that score). The vote
  // box opens voting, shows "7 of 10 voted" (refreshed every 20 s while open) and closes it, which saves
  // the averages. Admins never see a ballot or a partial average.

  var rt = { event: null, data: null, timer: null };
  var ratingsForm = document.getElementById('ratings-form');
  var ratingsFields = document.getElementById('ratings-fields');
  var ratingsOverall = document.getElementById('ratings-overall');
  var ratingsSave = document.getElementById('ratings-save');
  var votingState = document.getElementById('voting-state');
  var votingCount = document.getElementById('voting-count');
  var votingOpen = document.getElementById('voting-open');
  var votingClose = document.getElementById('voting-close');
  var votingRefresh = document.getElementById('voting-refresh');
  var votingChase = document.getElementById('voting-chase');
  var votesShow = document.getElementById('votes-show');
  var votesBox = document.getElementById('votes-box');
  var loadBox = document.getElementById('ratings-load-box');
  var loadButton = document.getElementById('ratings-load');
  var loadNote = document.getElementById('ratings-load-note');

  // Fills the fields with the votes' averages; the admin can still change any of them, then saves.
  loadButton.addEventListener('click', async function () {
    loadButton.disabled = true;
    var r = await client.rpc('admin_vote_averages', { p_event: rt.event.event_id });
    loadButton.disabled = false;
    if (r.error) { fail('Could not load the votes.', r.error); return; }
    var avg = r.data.averages || {};
    ratingsFields.querySelectorAll('input[data-code]').forEach(function (i) {
      if (avg[i.dataset.code] != null) i.value = String(Number(avg[i.dataset.code]));
    });
    updateOverall();
    showStatus('Averages of ' + r.data.ballot_count + ' votes loaded. Check them, then save.');
  });

  ratingsLink.addEventListener('click', function () { if (editing) openRatings(editing); });

  function stopVotingRefresh() { if (rt.timer) { clearInterval(rt.timer); rt.timer = null; } }
  function decimal(n) { return n == null ? '0' : String(Number(n)); }   // not rated yet: starts at 0
  function scoreText(n) { return n == null ? '–' : Number(n).toLocaleString(fr ? 'fr-FR' : 'en-GB', { maximumFractionDigits: 2 }); }
  function readNumber(input) {
    var v = input.value.trim().replace(',', '.');
    if (v === '') return null;
    return /^\d+(\.\d{1,2})?$/.test(v) ? Number(v) : NaN;
  }

  async function openRatings(ev) {
    rt.event = ev;
    showError(''); showStatus('');
    document.getElementById('ratings-dinner').textContent = dayText(ev.event_date) + ' · ' + (ev.venue_name || T('Venue to be announced'));
    ratingsFields.replaceChildren();
    votingState.textContent = T('Loading…');
    [votingCount, votingOpen, votingClose, votingRefresh, votingChase, votesShow].forEach(function (b) { b.hidden = true; });
    hideVotes();
    show('ratings');
    await loadRatings(true);
  }

  async function loadRatings(fillForm) {
    var r = await client.rpc('admin_event_ratings', { p_event: rt.event.event_id });
    if (r.error) { fail('Could not load the ratings.', r.error); return; }
    rt.data = r.data;
    rt.event.voting_status = r.data.voting_status;
    if (fillForm) renderRatingsForm();
    renderVoting();
  }

  function renderRatingsForm() {
    var d = rt.data;
    document.getElementById('ratings-scale').textContent = T('Each score is out of') + ' ' + d.scale + T(', with up to two decimals.');
    ratingsFields.replaceChildren.apply(ratingsFields, d.criteria.map(function (c) {
      var id = 'rating-' + c.code;
      var input = el('input', { type: 'text', id: id, inputmode: 'decimal', autocomplete: 'off', 'data-code': c.code,
                                value: decimal(c.value), placeholder: '0–' + d.scale });
      input.addEventListener('input', updateOverall);
      return el('div', { className: 'rating-field' }, [
        el('label', c.builtin ? { for: id, text: c.label } : { for: id, 'data-no-i18n': true, text: c.label }),
        input,
        el('span', { className: 'muted small', 'data-no-i18n': true, text: '/ ' + d.scale })
      ]);
    }));
    updateOverall();
    // "Load ratings from votes": phone votes, 3 or more (fewer would show one member's vote)
    var n = d.ballot_count || 0;
    loadBox.hidden = n === 0;
    loadButton.disabled = n < 3;
    loadNote.textContent = n < 3 ? 'At least 3 votes are needed to load averages (' + n + ' so far).' : n + ' votes on phones.';
  }

  // the club's Overall: sum(weight x score) / sum(weights), only when every weighted score is there
  function formValues() {
    var out = {};
    ratingsFields.querySelectorAll('input[data-code]').forEach(function (i) { out[i.dataset.code] = readNumber(i); });
    return out;
  }
  function overallOf(values, weights) {
    var sum = 0, total = 0, ok = true;
    Object.keys(weights || {}).forEach(function (k) {
      var w = Number(weights[k]);
      if (!(w > 0)) return;
      var v = values[k];
      if (v == null || isNaN(v)) { ok = false; return; }
      sum += w * v; total += w;
    });
    return ok && total > 0 ? Math.round(sum / total * 100) / 100 : null;
  }
  function updateOverall() { ratingsOverall.textContent = scoreText(overallOf(formValues(), rt.data && rt.data.weights)); }

  ratingsForm.addEventListener('submit', async function (e) {
    e.preventDefault();
    var d = rt.data, values = formValues(), bad = null;
    d.criteria.forEach(function (c) {
      var v = values[c.code];
      if (!bad && v != null && (isNaN(v) || v > d.scale)) bad = c;
    });
    if (bad) {
      showError(T('Scores are from 0 to') + ' ' + d.scale + T(', with up to two decimals.'));
      document.getElementById('rating-' + bad.code).focus();
      return;
    }
    ratingsSave.disabled = true;
    var r = await client.rpc('admin_save_ratings', { p_event: rt.event.event_id, p_ratings: values });
    ratingsSave.disabled = false;
    if (r.error) { fail('Could not save the ratings.', r.error); return; }
    showStatus('Ratings saved.');
    await loadRatings(true);
    loadEvents();
  });

  function renderVoting() {
    var d = rt.data, st = d.voting_status;
    stopVotingRefresh();
    votingOpen.hidden = st !== 'not_open' || !d.can_edit;
    votingClose.hidden = st !== 'open';
    votingRefresh.hidden = st !== 'open';
    votingChase.hidden = st === 'not_open';
    votesShow.hidden = !(d.ballot_count > 0);
    votingCount.hidden = st === 'not_open';
    if (st === 'not_open') {
      votingState.textContent = T('Voting is not open.');
    } else if (st === 'open') {
      votingState.textContent = T('Voting is open. It stays open until you close it.');
      votingCount.textContent = votedText(d);
      rt.timer = setInterval(function () { if (!document.hidden) loadRatings(false); }, 20000);
    } else {
      votingState.textContent = T('Voting is closed. The averages were saved.');
      votingCount.textContent = d.voters_count === 1 ? '1 vote' : (d.voters_count || 0) + ' votes';
    }
  }

  votingRefresh.addEventListener('click', function () { loadRatings(false).then(function () { if (!votesBox.hidden) showVotes(); }); });

  // "Show votes": every vote number with its scores, in vote-number order; never a name
  function hideVotes() {
    votesBox.hidden = true;
    votesBox.replaceChildren();
    votesShow.textContent = T('Show votes');
    votesShow.setAttribute('aria-expanded', 'false');
  }
  async function showVotes() {
    var r = await client.rpc('admin_dinner_votes', { p_event: rt.event.event_id });
    if (r.error) { fail('Could not load the votes.', r.error); return; }
    var crit = rt.data.criteria, rows = r.data || [];
    var head = el('tr', null, [el('th', { scope: 'col', text: 'Vote number' })].concat(crit.map(function (c) {
      return el('th', c.builtin ? { scope: 'col', text: c.label } : { scope: 'col', 'data-no-i18n': true, text: c.label });
    })));
    var body = rows.map(function (v) {
      return el('tr', null, [el('td', { className: 'vote-code', 'data-no-i18n': true, text: v.code })].concat(crit.map(function (c) {
        var n = v.scores ? v.scores[c.code] : null;
        return el('td', { 'data-no-i18n': true, text: n == null ? '–' : scoreText(n) });
      })));
    });
    votesBox.replaceChildren(
      el('p', { className: 'muted small', text: rows.length === 1 ? '1 vote' : rows.length + ' votes' }),
      el('div', { className: 'votes-table-wrap' }, [el('table', { className: 'votes-table' }, [el('thead', null, [head]), el('tbody', null, body)])]));
    votesBox.hidden = false;
    votesShow.textContent = T('Hide votes');
    votesShow.setAttribute('aria-expanded', 'true');
  }
  votesShow.addEventListener('click', function () { if (votesBox.hidden) showVotes(); else hideVotes(); });
  votingChase.addEventListener('click', function () {
    var ev = rt.event;
    openReplies(ev).then(function () { replies.filter = 'not_voted'; paintFilter(); renderReplies(); });
  });

  votingOpen.addEventListener('click', async function () {
    if (!window.confirm(T('Open voting for this dinner? Members who attended can then vote on their phone.'))) return;
    votingOpen.disabled = true;
    var r = await client.rpc('admin_set_voting', { p_event: rt.event.event_id, p_open: true });
    votingOpen.disabled = false;
    if (r.error) { fail('Could not open voting.', r.error); return; }
    showStatus('Voting is open.');
    await loadRatings(false);
    loadEvents();
  });

  votingClose.addEventListener('click', async function () {
    if (!window.confirm(T('Close voting and save the averages as this dinner\'s ratings? Voting stops. This cannot be undone.'))) return;
    votingClose.disabled = true;
    try {
      var r = await client.rpc('admin_close_voting', { p_event: rt.event.event_id, p_overwrite: false });
      if (r.error && r.error.hint === 'overwrite') {
        if (!window.confirm(T('This dinner already has ratings. Replace them with the averages of the votes?'))) return;
        r = await client.rpc('admin_close_voting', { p_event: rt.event.event_id, p_overwrite: true });
      }
      if (r.error) { fail('Could not close voting.', r.error); return; }
      showStatus('Voting closed. The averages are saved.');
      await loadRatings(true);
      loadEvents();
    } finally {
      votingClose.disabled = false;
    }
  });

  // ---- 5. Photos (today's dinner and past ones) ----
  // Several pictures at once, each with its own progress line and error; a caption each (saved when the
  // field is left), up / down to reorder (the first is the cover), delete with a confirmation.

  var DP = window.NinesDinnerPhotos;
  var ph = { event: null, photos: [], urls: {} };
  var photosInput = document.getElementById('photos-input');
  var photosList = document.getElementById('photos-list');
  var photosUploads = document.getElementById('photos-uploads');
  var PHOTOS_MAX = 30;

  async function openPhotos(ev) {
    ph = { event: ev, photos: [], urls: {} };
    showError(''); showStatus('');
    document.getElementById('photos-dinner').textContent = dayText(ev.event_date) + ' · ' + (ev.venue_name || T('Venue to be announced'));
    photosList.replaceChildren();
    photosUploads.replaceChildren();
    show('photos');
    await loadPhotos();
  }

  async function loadPhotos() {
    try {
      ph.photos = await DP.list(ph.event.event_id);
      var missing = ph.photos.map(function (p) { return p.path; }).filter(function (p) { return !ph.urls[p]; });
      Object.assign(ph.urls, await DP.signedUrls(missing));
    } catch (error) { fail('Could not load the photos.', error); return; }
    renderPhotos();
  }

  function renderPhotos() {
    var n = ph.photos.length;
    document.getElementById('photos-count').textContent = n + ' / ' + PHOTOS_MAX;
    document.getElementById('photos-empty').hidden = n > 0;
    photosInput.disabled = n >= PHOTOS_MAX;
    photosList.replaceChildren.apply(photosList, ph.photos.map(function (p, i) {
      var caption = el('input', { type: 'text', maxlength: '200', placeholder: 'Caption (optional)', value: p.caption || '',
                                  'aria-label': 'Caption of photo ' + (i + 1) });
      caption.addEventListener('change', function () { savePhoto(p, { p_caption: caption.value }); });
      var up = el('button', { type: 'button', className: 'button secondary small', 'aria-label': 'Move photo ' + (i + 1) + ' up', text: '↑' });
      var down = el('button', { type: 'button', className: 'button secondary small', 'aria-label': 'Move photo ' + (i + 1) + ' down', text: '↓' });
      var del = el('button', { type: 'button', className: 'button link danger-link', text: 'Delete' });
      up.disabled = i === 0; down.disabled = i === n - 1;
      up.addEventListener('click', function () { savePhoto(p, { p_position: i - 1 }); });
      down.addEventListener('click', function () { savePhoto(p, { p_position: i + 1 }); });
      del.addEventListener('click', function () { deletePhoto(p); });
      var thumb = el('button', { type: 'button', className: 'photo-thumb', 'aria-label': 'View photo ' + (i + 1) },
        [el('img', { src: ph.urls[p.path] || '', alt: '' })]);
      thumb.addEventListener('click', function () { DP.viewer(ph.photos, ph.urls, i); });
      return el('li', { className: 'photo-item' }, [
        thumb,
        el('div', { className: 'photo-item-body' }, [
          i === 0 ? el('span', { className: 'status-badge status-open', text: 'Cover' }) : null,
          caption,
          el('div', { className: 'row-actions' }, [up, down, del])
        ])
      ]);
    }));
  }

  async function savePhoto(p, change) {
    var r = await client.rpc('admin_update_dinner_photo', Object.assign({ p_id: p.id, p_caption: null, p_position: null }, change));
    if (r.error) { fail('Could not save the photo.', r.error); return; }
    showStatus(change.p_caption !== undefined ? 'Caption saved.' : 'Order saved.');
    await loadPhotos();
  }

  async function deletePhoto(p) {
    if (!window.confirm(T('Delete this photo? It is removed for every member.'))) return;
    var r = await client.rpc('admin_delete_dinner_photo', { p_id: p.id });
    if (r.error) { fail('Could not delete the photo.', r.error); return; }
    try { await DP.removeFile(r.data); } catch (e) { /* the row is gone; the file is unreachable without it */ }
    showStatus('Photo deleted.');
    await loadPhotos();
  }

  photosInput.addEventListener('change', async function () {
    var files = Array.prototype.slice.call(photosInput.files || []);
    photosInput.value = '';
    if (!files.length) return;
    showError(''); showStatus('');
    var room = PHOTOS_MAX - ph.photos.length;
    var ev = ph.event;
    var lines = files.map(function (f, i) {
      var state = el('span', { className: 'upload-state muted', text: i < room ? 'Waiting…' : 'Not added: a dinner can have up to 30 photos.' });
      var li = el('li', { className: 'upload-line' + (i < room ? '' : ' is-error') }, [el('span', { className: 'upload-name', 'data-no-i18n': true, text: f.name }), state]);
      photosUploads.appendChild(li);
      return { file: f, li: li, state: state, ok: i < room };
    });
    var added = 0;
    for (var i = 0; i < lines.length; i++) {
      var L = lines[i];
      if (!L.ok) continue;
      L.state.textContent = T('Uploading…');
      try {
        await DP.upload(L.file, clubSlug, ev.event_id, null);
        added++;
        L.li.classList.add('is-done');
        L.state.textContent = T('Added');
      } catch (error) {
        L.li.classList.add('is-error');
        L.state.textContent = T('Not added:') + ' ' + T(N.friendlyError(error));
      }
    }
    if (ph.event === ev) await loadPhotos();
    if (added) showStatus(added === 1 ? '1 photo added.' : added + ' photos added.');
    setTimeout(function () { photosUploads.querySelectorAll('.is-done').forEach(function (li) { li.remove(); }); }, 4000);
  });

  // ---- 6. Attendees of a past dinner ----
  // Pick from the club's people (current members first; former members can be added too, they were
  // there). Saved as one list: admin_save_past_attendees makes the dinner's attendees exactly these.

  var attChosen = document.getElementById('attendees-chosen');
  var attQuery = document.getElementById('attendees-query');
  var attResults = document.getElementById('attendees-results');
  var attCount = document.getElementById('attendees-count');
  var attSave = document.getElementById('attendees-save');
  var fold = function (t) { return String(t || '').normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase(); };
  var byName = function (a, b) { return a.display_name.localeCompare(b.display_name, fr ? 'fr' : 'en-GB', { sensitivity: 'base' }); };
  function chosenIds() { return Object.keys(att.chosen).filter(function (k) { return att.chosen[k]; }).sort(); }

  async function openAttendees(ev) {
    att = { event: ev, people: [], chosen: {}, saved: '' };
    showError(''); showStatus('');
    document.getElementById('attendees-dinner').textContent = dayText(ev.event_date) + ' · ' + (ev.venue_name || T('Venue to be announced'));
    attQuery.value = '';
    attChosen.replaceChildren();
    attResults.replaceChildren();
    attCount.textContent = '';
    show('attendees');
    var result = await client.rpc('admin_past_attendee_options', { p_event: ev.event_id });
    if (result.error) { fail('Could not load the members.', result.error); return; }
    att.people = (result.data || []).slice().sort(byName);
    att.people.forEach(function (p) { if (p.attending) att.chosen[p.profile_id] = true; });
    att.saved = chosenIds().join();
    renderAttendees();
  }

  function renderAttendees() {
    var chosen = att.people.filter(function (p) { return att.chosen[p.profile_id]; });
    attCount.textContent = chosen.length === 1 ? '1 attendee' : chosen.length + ' attendees';
    attChosen.replaceChildren.apply(attChosen, chosen.map(function (p) {
      var remove = el('button', { type: 'button', className: 'chip-remove', 'aria-label': 'Remove ' + p.display_name, title: 'Remove ' + p.display_name, text: '×' });
      remove.addEventListener('click', function () { att.chosen[p.profile_id] = false; renderAttendees(); attQuery.focus(); });
      return el('li', { className: 'attendee-chip' }, [
        el('span', { 'data-no-i18n': true, text: p.display_name }),
        p.is_member ? null : el('span', { className: 'muted small', text: '(no longer a member)' }),
        remove
      ]);
    }));
    var changed = chosenIds().join() !== att.saved;
    attSave.disabled = !changed;
    renderAttendeeResults();
  }

  function renderAttendeeResults() {
    var q = fold(attQuery.value.trim());
    attResults.replaceChildren();
    if (!q) return;
    var found = att.people.filter(function (p) {
      return !att.chosen[p.profile_id] && fold(p.display_name).split(/\s+/).concat([fold(p.display_name)]).some(function (w) { return w.indexOf(q) === 0; });
    }).sort(function (a, b) { return (b.is_member - a.is_member) || byName(a, b); }).slice(0, 8);
    if (!found.length) { attResults.appendChild(el('li', { className: 'muted small', text: 'No member matches.' })); return; }
    found.forEach(function (p) {
      var b = el('button', { type: 'button', className: 'attendee-add' }, [
        el('span', { 'data-no-i18n': true, text: p.display_name }),
        p.is_member ? null : el('span', { className: 'muted small', text: '(no longer a member)' }),
        el('span', { className: 'attendee-add-plus', 'aria-hidden': 'true', text: '+' })
      ]);
      b.setAttribute('aria-label', T('Add') + ' ' + p.display_name);
      b.addEventListener('click', function () { att.chosen[p.profile_id] = true; attQuery.value = ''; renderAttendees(); attQuery.focus(); });
      attResults.appendChild(el('li', null, [b]));
    });
  }
  attQuery.addEventListener('input', renderAttendeeResults);
  attQuery.addEventListener('keydown', function (e) {
    if (e.key !== 'Enter') return;
    e.preventDefault();
    var first = attResults.querySelector('.attendee-add');
    if (first) first.click();
  });

  attSave.addEventListener('click', async function () {
    attSave.disabled = true;
    var ids = chosenIds();
    var result = await client.rpc('admin_save_past_attendees', { p_event: att.event.event_id, p_profile_ids: ids });
    if (result.error) { attSave.disabled = false; fail('Could not save the attendees.', result.error); return; }
    att.saved = ids.join();
    att.event.attending = result.data;
    renderAttendees();
    showStatus(result.data === 1 ? 'Saved: 1 attendee.' : 'Saved: ' + result.data + ' attendees.');
    loadEvents();
  });

  // ---- Start ----

  async function loadGroups() {
    var g = await client.rpc('admin_brigadier_group_options', { p_club: club.id });
    groups = g.error ? [] : (g.data || []);
  }
  async function loadMembers() {
    var r = await client.from('club_profiles').select('profile_id, profiles(display_name)').eq('club_id', club.id);
    members = r.error ? [] : (r.data || []).filter(function (x) { return x.profiles; })
      .map(function (x) { return { id: x.profile_id, name: x.profiles.display_name }; })
      .sort(function (a, b) { return a.name.localeCompare(b.name); });
  }

  N.guardMembersPage().then(async function (access) {
    if (!access) return;
    club = N.pickClub(access, true);
    if (club.role !== 'admin') {
      var firstAdminClub = (access.clubs || []).find(function (c) { return c.role === 'admin'; });
      // normal members: nothing to see here, back to the member home
      if (!firstAdminClub) { window.location.replace('index.html'); return; }
      window.location.replace('dinners.html?club=' + encodeURIComponent(firstAdminClub.club_id));
      return;
    }
    var c = await client.from('clubs').select('timezone, slug').eq('id', club.id).maybeSingle();
    if (!c.error && c.data && c.data.timezone) tz = c.data.timezone;
    if (!c.error && c.data && c.data.slug) clubSlug = c.data.slug;
    document.getElementById('deadline-hint').textContent = T('Date and time in the club\'s time zone:') + ' ' + tz.replace('_', ' ') + '.';
    N.setText('[data-slot="club-name"]', club.name);
    N.renderClubPicker(document.getElementById('club-picker'), club);
    if (!club.isHome) document.title = 'Dinners: ' + club.name + ' · The Nines';
    N.showState('ready');
    show('list');
    await Promise.all([loadGroups(), loadMembers()]);
    await loadEvents();
  });
})();
