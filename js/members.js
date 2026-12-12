// Member home (members/index.html).
(function () {
  'use strict';

  var N = window.Nines;
  if (!N || N.loadFailed) {
    window.NinesPageLoadFailed();
    return;
  }

  N.guardMembersPage().then(function (access) {
    if (!access) return;
    N.showState('ready');

    // A gentle prompt until the member has saved their profile themselves at least once.
    if (access.profile && access.card && !access.card.member_updated_on) {
      document.getElementById('profile-prompt').hidden = false;
    }

    // Next dinner panels (js/dinner.js)
    if (window.NinesDinner) window.NinesDinner.start(access);

    // Vote for a dinner with voting open (js/vote.js)
    if (window.NinesVote) window.NinesVote.start(access, document.getElementById('vote-cta'));

    // Map glimpse, Members and Dinners tiles, the + button (js/home-hub.js)
    if (window.NinesHomeHub) window.NinesHomeHub.start(access);

    // Recent activity and My activity (js/activity.js)
    if (window.NinesActivity) window.NinesActivity.start(access);
  });
})();
