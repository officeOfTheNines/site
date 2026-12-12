// Shared by the dinner admin screens: Manage dinners (members/dinners.html, js/dinners.js) and the dinner
// dashboard (members/dinner-admin.html, js/dinner-admin.js). No data and no database calls here: dates in
// the club's time zone, scores, the Overall, the vote comparison, the replies' "not voted yet" rule and
// the replies CSV.
(function () {
  'use strict';

  var fr = document.documentElement.lang === 'fr' || (window.Nines && window.Nines.lang === 'fr');
  var T = function (s) { return window.NinesI18n ? window.NinesI18n.translate(s) : s; };

  // ---- Dates: dinners have a date only; times are shown in the club's time zone ----
  function dates(getTz) {
    var dayFormat = new Intl.DateTimeFormat(fr ? 'fr-FR' : 'en-GB', { weekday: 'short', day: 'numeric', month: 'short', year: 'numeric' });
    function zoneParts(date) {
      var out = {};
      new Intl.DateTimeFormat('en-GB', { timeZone: getTz(), year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
        .formatToParts(date).forEach(function (x) { out[x.type] = x.value; });
      return out;
    }
    return {
      zoneParts: zoneParts,
      dayText: function (iso) {
        var p = String(iso).split('-').map(Number);
        return dayFormat.format(new Date(p[0], p[1] - 1, p[2]));
      },
      clubToday: function () { var p = zoneParts(new Date()); return p.year + '-' + p.month + '-' + p.day; },
      stampText: function (ts) {
        if (!ts) return '';
        return new Intl.DateTimeFormat(fr ? 'fr-FR' : 'en-GB', { timeZone: getTz(), day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit', hour12: false }).format(new Date(ts));
      }
    };
  }

  // ---- Replies ----
  function answerText(a) { return a === 'attending' ? 'Attending' : a === 'not_attending' ? 'Not attending' : 'No answer yet'; }
  // attending, a current member, not voted; brigadiers left out unless the club lets them vote
  function notVotedYet(r, brigadiersVote) {
    return r.answer === 'attending' && r.is_member && !r.has_voted && (brigadiersVote || !r.is_brigadier);
  }
  function brigadierOut(r, brigadiersVote) { return r.is_brigadier && !brigadiersVote; }

  // CSV of the replies, built in the browser (nothing leaves the page)
  function downloadRepliesCsv(rows, opts) {
    var cell = function (v) {
      v = v == null ? '' : String(v);
      if (/^[=+\-@\t\r]/.test(v)) v = "'" + v;
      return /[",;\r\n]/.test(v) ? '"' + v.replace(/"/g, '""') + '"' : v;
    };
    var head = ['Member', 'Answer', 'Answered', 'Set by', 'Still a member'].concat(opts.started ? ['Voted'] : []).map(T);
    var lines = [head.map(cell).join(';')];
    rows.forEach(function (r) {
      var row = [r.display_name, r.answer ? T(answerText(r.answer)) : '', opts.stampText(r.last_changed_at), r.set_by ? T(r.set_by === 'admin' ? 'Admin' : 'Member') : '', T(r.is_member ? 'Yes' : 'No')];
      if (opts.started) row.push(r.answer !== 'attending' ? '' : brigadierOut(r, opts.brigadiersVote) ? T('Brigadier, not voting') : T(r.has_voted ? 'Yes' : 'No'));
      lines.push(row.map(cell).join(';'));
    });
    var blob = new Blob(['﻿' + lines.join('\r\n')], { type: 'text/csv;charset=utf-8' });
    var a = document.createElement('a');
    a.href = URL.createObjectURL(blob);
    a.download = 'replies-' + opts.date + '.csv';
    document.body.appendChild(a);
    a.click();
    setTimeout(function () { URL.revokeObjectURL(a.href); a.remove(); }, 0);
  }

  // ---- Scores ----
  function decimal(n) { return n == null ? '0' : String(Number(n)); }   // not rated yet: starts at 0
  function scoreText(n) { return n == null ? '–' : Number(n).toLocaleString(fr ? 'fr-FR' : 'en-GB', { maximumFractionDigits: 2 }); }
  function fixed2(n) { return n == null || isNaN(n) ? '–' : Number(n).toLocaleString(fr ? 'fr-FR' : 'en-GB', { minimumFractionDigits: 2, maximumFractionDigits: 2 }); }
  // "8,5" or "8.5"; '' -> null; anything else that is not 0-2 decimals -> NaN
  function readNumber(text) {
    var v = String(text == null ? '' : text).trim().replace(',', '.');
    if (v === '') return null;
    return /^\d+(\.\d{1,2})?$/.test(v) ? Number(v) : NaN;
  }
  // the club's Overall: sum(weight x score) / sum(weights), only when every weighted score is there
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
  // criteria whose figure differs from the votes' average at two decimals: [{ code, label, value, average }]
  function differences(criteria, values, averages) {
    if (!averages || !Object.keys(averages).length) return [];
    return criteria.filter(function (c) {
      var v = values[c.code], a = averages[c.code];
      var vs = v == null || isNaN(v) ? 'x' : Number(v).toFixed(2);
      var as = a == null ? 'x' : Number(a).toFixed(2);
      return vs !== as;
    }).map(function (c) { return { code: c.code, label: c.label, builtin: c.builtin, value: values[c.code], average: averages[c.code] }; });
  }
  function votedText(d) { return d.voted_count + ' of ' + d.eligible_count + ' voted'; }

  window.NinesDinnerAdmin = {
    dates: dates, answerText: answerText, notVotedYet: notVotedYet, brigadierOut: brigadierOut,
    downloadRepliesCsv: downloadRepliesCsv, decimal: decimal, scoreText: scoreText, fixed2: fixed2,
    readNumber: readNumber, overallOf: overallOf, differences: differences, votedText: votedText
  };
})();
