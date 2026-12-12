// The "Vote" call to action on the member home and the Dinners page, for the member's current club.
// voting_open_dinners(club) lists the club's dinners with voting open that this member attended and is
// not a brigadier of (the database decides; members who did not attend, brigadiers and other clubs get
// nothing). Not voted yet: a Vote button to members/vote.html. Voted: a line saying so and, when this
// phone kept it, "Show my vote number". The vote number lives only on the phone (localStorage).
(function () {
  'use strict';

  var N = window.Nines;
  if (!N || N.loadFailed) return;
  var el = N.el;
  var fr = N.lang === 'fr';
  var dateFormat = new Intl.DateTimeFormat(fr ? 'fr-FR' : 'en-GB', { weekday: 'short', day: 'numeric', month: 'short' });

  function dayText(iso) {
    var p = String(iso).split('-').map(Number);
    return dateFormat.format(new Date(p[0], p[1] - 1, p[2]));
  }

  // The vote number kept on this phone, per member and dinner. Storage can be missing or blocked.
  function key(userId, eventId) { return 'nines.vote.' + userId + '.' + eventId; }
  function savedCode(userId, eventId) {
    try { return window.localStorage.getItem(key(userId, eventId)); } catch (e) { return null; }
  }
  function saveCode(userId, eventId, code) {
    try { window.localStorage.setItem(key(userId, eventId), code); } catch (e) { /* convenience only */ }
  }

  function card(d, userId) {
    var where = el('p', { className: 'vote-cta-dinner', 'data-no-i18n': true,
      text: (d.venue_name || '') + (d.venue_name ? ' · ' : '') + dayText(d.event_date) });
    if (!d.i_voted) {
      return el('section', { className: 'panel vote-cta' }, [
        el('h2', { text: 'Vote for the dinner' }),
        where,
        el('p', { className: 'muted small', text: 'Anonymous: nobody sees what you vote.' }),
        el('a', { className: 'button vote-cta-button', href: 'vote.html?event=' + encodeURIComponent(d.event_id), text: 'Vote' })
      ]);
    }
    var code = savedCode(userId, d.event_id);
    var out = el('p', { className: 'vote-code-reveal', hidden: true }, [
      el('span', { text: 'Your vote number:' }), document.createTextNode(' '),
      el('strong', { className: 'vote-code', 'data-no-i18n': true, text: code || '' })]);
    var showButton = null;
    if (code) {
      showButton = el('button', { type: 'button', className: 'button link', text: 'Show my vote number' });
      showButton.addEventListener('click', function () { out.hidden = !out.hidden; });
    }
    return el('section', { className: 'panel vote-cta is-done' }, [
      el('p', { className: 'vote-cta-done' }, [el('span', { text: 'You have voted.' }), document.createTextNode(' '), where]),
      showButton, code ? out : null
    ]);
  }

  // Shows the callouts for the current club in `box`; refreshes on club change and when the page comes back.
  function start(access, box) {
    if (!box) return;
    var userId = access && access.session && access.session.user ? access.session.user.id : 'me';
    var sw = window.NinesClubSwitch;
    var seq = 0;
    async function load() {
      var mine = ++seq;
      var clubId = sw ? sw.get().club_id : N.clubId;
      var r = await N.client.rpc('voting_open_dinners', { p_club: clubId });
      if (mine !== seq) return;
      if (r.error) return;   // keep whatever is shown; voting is never the page's main content
      box.replaceChildren.apply(box, (r.data || []).map(function (d) { return card(d, userId); }));
    }
    load();
    if (sw) sw.onChange(function () { box.replaceChildren(); load(); });
    document.addEventListener('visibilitychange', function () { if (document.visibilityState === 'visible') load(); });
  }

  window.NinesVote = { start: start, savedCode: savedCode, saveCode: saveCode };
})();
