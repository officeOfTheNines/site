// Supports on the members map (js/reco-supports.js): "Support reco" under each reco on a restaurant card.
//   NinesRecoSupports.attach(list, place, options)
//     list     the card's <ul> of recos; each reco's <li> carries data-comment-id and .recoComment (its row)
//     place    { id } the restaurant
//     options  { canSupport(comment) -> bool, placeName, onLayout(), onChanged(what) }  what: 'added' | 'deleted'
// Under each reco: "N supports ▾" (opens the list: who, when they went, note, photo, tags) and the button
// "Support reco", which opens "Have you been?": when (Today / This month / This year / Before that),
// optional #tags, photo and note. One support per member per reco,
// never on your own reco, never a future date, never on an "Only me" reco (the database checks it all).
// Who supported comes from reco_supports_list(venue) (migration 022): a short name, a link only for visible
// members. Photos live in the private "reco-photos" bucket, re-drawn on a canvas first (no location or
// camera details kept, longest side 1280 px), shown through signed links that expire after an hour.
(function () {
  'use strict';

  var N = window.Nines;
  if (!N || N.loadFailed) return;
  var el = N.el;
  var fr = N.lang === 'fr';
  var BUCKET = 'reco-photos';
  var MAX_INPUT_BYTES = 15 * 1024 * 1024;
  var PHOTO_SIDE = 1280;
  var NOTE_MAX = 500;
  var TAG_RE = /^[a-z0-9]+(-[a-z0-9]+)*$/;
  var dateFormat = new Intl.DateTimeFormat(fr ? 'fr-FR' : 'en-GB', { day: 'numeric', month: 'short', year: 'numeric' });
  var expanded = {};   // comment id -> true: its list stays open when the card is redrawn

  var W = fr ? {
    supports: function (n) { return n + (n === 1 ? ' soutien' : ' soutiens'); },
    support: 'Soutenir la reco', youSupport: 'Vous soutenez cette reco', you: 'Vous',
    title: 'Vous y êtes allé ?', about: function (who, place) { return 'Vous soutenez la reco de ' + who + ' sur ' + place + '.'; },
    when: 'Quand ?', today: 'Aujourd’hui', thisMonth: 'Ce mois-ci', thisYear: 'Cette année', earlier: 'Avant',
    wentDay: function (d) { return 'y est allé le ' + d; }, wentMonth: function (m) { return 'y est allé en ' + m; },
    wentYear: function (y) { return 'y est allé en ' + y; }, wentEarlier: 'y est allé il y a un moment', note: 'Une note (facultatif)', photo: 'Une photo (facultatif)',
    tags: 'Des #tags (facultatif)', tagsHint: 'Mots en minuscules reliés par des tirets, ex. #diner-en-amoureux',
    send: 'Soutenir', cancel: 'Annuler', del: 'Supprimer', delAsk: 'Supprimer votre soutien ?', sending: 'Envoi…',
    noDate: 'Dites-nous quand vous y êtes allé.',
    badTags: 'Ces tags ne conviennent pas : ', tooMany: '12 tags au maximum.', photoOf: 'Photo de ',
    notImage: 'Ce fichier n’est pas une image.', tooBig: 'Cette photo dépasse 15 Mo.', unreadable: 'Cette image ne peut pas être lue.',
    failed: 'Impossible d’enregistrer votre soutien. ', delFailed: 'Impossible de supprimer votre soutien. ',
    already: 'Vous avez déjà soutenu cette reco.',
    hint: 'Votre soutien compte comme une reco de plus, à la date de la reco d’origine.'
  } : {
    supports: function (n) { return n + (n === 1 ? ' support' : ' supports'); },
    support: 'Support reco', youSupport: 'You support this reco', you: 'You',
    title: 'Have you been?', about: function (who, place) { return 'You are supporting ' + who + '’s reco of ' + place + '.'; },
    when: 'When?', today: 'Today', thisMonth: 'This month', thisYear: 'This year', earlier: 'Before that',
    wentDay: function (d) { return 'went on ' + d; }, wentMonth: function (m) { return 'went in ' + m; },
    wentYear: function (y) { return 'went in ' + y; }, wentEarlier: 'went a while ago', note: 'A note (optional)', photo: 'A photo (optional)',
    tags: 'Some #tags (optional)', tagsHint: 'Lowercase words joined by hyphens, e.g. #date-night',
    send: 'Support this reco', cancel: 'Cancel', del: 'Delete', delAsk: 'Delete your support?', sending: 'Sending…',
    noDate: 'Please say when you went.',
    badTags: 'These tags do not work: ', tooMany: '12 tags at most.', photoOf: 'Photo by ',
    notImage: 'That file is not an image.', tooBig: 'That photo is larger than 15 MB.', unreadable: 'That image could not be read.',
    failed: 'Could not save your support. ', delFailed: 'Could not delete your support. ',
    already: 'You have already supported this reco.',
    hint: 'Your support counts as one more reco, at the date of the original reco.'
  };

  function today() {
    var d = new Date();
    return d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0');
  }
  function day(text) { return dateFormat.format(new Date(String(text).slice(0, 10) + 'T12:00:00')); }
  var monthFormat = new Intl.DateTimeFormat(fr ? 'fr-FR' : 'en-GB', { month: 'long', year: 'numeric' });
  // when they went, as saved: today -> that day; this month -> the 1st; this year -> 1 January; before that -> none
  function visitFor(pick) {
    var t = today();
    if (pick === 'day') return { visited_when: 'day', visited_on: t };
    if (pick === 'month') return { visited_when: 'month', visited_on: t.slice(0, 8) + '01' };
    if (pick === 'year') return { visited_when: 'year', visited_on: t.slice(0, 5) + '01-01' };
    return { visited_when: 'earlier', visited_on: null };
  }
  function wentText(s) {
    var w = s.visited_when || 'day';
    if (w === 'earlier' || !s.visited_on) return W.wentEarlier;
    if (w === 'year') return W.wentYear(String(s.visited_on).slice(0, 4));
    if (w === 'month') return W.wentMonth(monthFormat.format(new Date(String(s.visited_on).slice(0, 10) + 'T12:00:00')));
    return W.wentDay(day(s.visited_on));
  }

  // "#Date-night, wine  #natural-wine" -> { tags: ['date-night', 'wine', 'natural-wine'], bad: [] }
  function parseTags(text) {
    var tags = [], bad = [];
    String(text || '').split(/[\s,]+/).forEach(function (w) {
      w = w.replace(/^#+/, '').toLowerCase();
      if (!w) return;
      if (!TAG_RE.test(w) || w.length > 30) { bad.push('#' + w); return; }
      if (tags.indexOf(w) === -1) tags.push(w);
    });
    return { tags: tags, bad: bad };
  }

  // a JPEG of at most 1280 px on its longest side; the re-drawing drops every bit of metadata
  async function photoBlob(file) {
    if (!/^image\//.test(file.type || '')) throw new Error(W.notImage);
    if (file.size > MAX_INPUT_BYTES) throw new Error(W.tooBig);
    var source;
    try { source = await createImageBitmap(file, { imageOrientation: 'from-image' }); }
    catch (e) { source = await loadImage(file); }
    var w = source.width, h = source.height;
    if (!w || !h) throw new Error(W.unreadable);
    var k = Math.min(1, PHOTO_SIDE / Math.max(w, h));
    var canvas = document.createElement('canvas');
    canvas.width = Math.round(w * k);
    canvas.height = Math.round(h * k);
    var ctx = canvas.getContext('2d');
    ctx.fillStyle = '#0E2A1E';
    ctx.fillRect(0, 0, canvas.width, canvas.height);
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(source, 0, 0, canvas.width, canvas.height);
    if (source.close) source.close();
    var blob = await new Promise(function (resolve) { canvas.toBlob(resolve, 'image/jpeg', 0.8); });
    if (!blob) throw new Error(W.unreadable);
    return blob;
  }
  function loadImage(file) {
    return new Promise(function (resolve, reject) {
      var url = URL.createObjectURL(file);
      var img = new Image();
      img.onload = function () { URL.revokeObjectURL(url); resolve(img); };
      img.onerror = function () { URL.revokeObjectURL(url); reject(new Error(W.unreadable)); };
      img.src = url;
    });
  }
  function newId() {
    if (window.crypto && window.crypto.randomUUID) return window.crypto.randomUUID();
    var b = window.crypto.getRandomValues(new Uint8Array(16));
    b[6] = (b[6] & 15) | 64; b[8] = (b[8] & 63) | 128;
    var h = Array.prototype.map.call(b, function (x) { return (x + 256).toString(16).slice(1); }).join('');
    return h.slice(0, 8) + '-' + h.slice(8, 12) + '-' + h.slice(12, 16) + '-' + h.slice(16, 20) + '-' + h.slice(20);
  }

  async function attach(list, place, options) {
    var lines = Array.prototype.slice.call(list.querySelectorAll('li[data-comment-id]'));
    if (!lines.length) return;
    var r = await N.client.rpc('reco_supports_list', { p_venue: place.id });
    if (r.error) return;   // e.g. migration 022 not run yet: no supports shown
    var rows = r.data || [];
    var byReco = {};
    rows.forEach(function (s) { (byReco[s.reco_id] = byReco[s.reco_id] || []).push(s); });
    var urls = {};
    var paths = rows.map(function (s) { return s.photo_path; }).filter(Boolean);
    if (paths.length) {
      var signed = await N.client.storage.from(BUCKET).createSignedUrls(paths, 3600);
      if (!signed.error) (signed.data || []).forEach(function (x) { if (x.signedUrl) urls[x.path] = x.signedUrl; });
    }
    lines.forEach(function (li) {
      if (!li.isConnected && !list.contains(li)) return;
      var c = li.recoComment;
      if (c) render(li, c, byReco[c.comment_id] || [], urls, options);
    });
    if (options.onLayout) options.onLayout();
  }

  function render(li, c, sups, urls, options) {
    var old = li.querySelector('.reco-support');
    if (old) old.remove();
    var box = el('div', { className: 'reco-support', 'data-no-i18n': true });
    var mine = sups.some(function (s) { return s.is_mine; });
    var bar = el('div', { className: 'reco-support-bar' });
    var open = !!expanded[c.comment_id] && sups.length > 0;
    var toggle = el('button', { type: 'button', className: 'button link reco-support-toggle', 'aria-expanded': String(open),
      text: W.supports(sups.length) + (sups.length ? (open ? ' ▴' : ' ▾') : '') });
    toggle.disabled = !sups.length;
    bar.appendChild(toggle);
    if (mine) {
      bar.appendChild(el('span', { className: 'reco-support-mine muted small', text: W.youSupport }));
    } else if (options.canSupport && options.canSupport(c)) {
      var add = el('button', { type: 'button', className: 'button secondary reco-support-add', text: W.support });
      add.addEventListener('click', function () { openDialog(c, options, add); });
      bar.appendChild(add);
    }
    var listNode = el('ul', { className: 'reco-support-list' });
    listNode.hidden = !open;
    sups.forEach(function (s) { listNode.appendChild(item(s, urls, options)); });
    toggle.addEventListener('click', function () {
      var nowOpen = listNode.hidden;
      listNode.hidden = !nowOpen;
      if (nowOpen) expanded[c.comment_id] = true; else delete expanded[c.comment_id];
      toggle.setAttribute('aria-expanded', String(nowOpen));
      toggle.textContent = W.supports(sups.length) + (nowOpen ? ' ▴' : ' ▾');
      if (options.onLayout) options.onLayout();
    });
    box.appendChild(bar);
    box.appendChild(listNode);
    li.appendChild(box);
  }

  function item(s, urls, options) {
    var who;
    if (s.author_id && window.NinesMemberRecos && !s.is_mine) {
      who = el('button', { type: 'button', className: 'reco-author reco-author-link', text: s.author_label });
      who.addEventListener('click', function (e) { e.stopPropagation(); window.NinesMemberRecos.open(s.author_id); });
    } else {
      who = el('span', { className: 'reco-author', text: s.is_mine ? W.you : s.author_label });
    }
    var parts = [el('p', { className: 'reco-support-head' }, [who, el('span', { className: 'muted', text: ' ' + wentText(s) })])];
    if (s.note) parts.push(el('p', { className: 'reco-support-note', text: s.note }));
    if (s.tags && s.tags.length) parts.push(el('p', { className: 'reco-tags' }, s.tags.map(function (t) { return el('span', { className: 'reco-tag', text: '#' + t }); })));
    var url = s.photo_path && urls[s.photo_path];
    if (url) {
      parts.push(el('a', { className: 'reco-support-photo', href: url, target: '_blank', rel: 'noopener' }, [
        el('img', { src: url, alt: W.photoOf + (s.is_mine ? W.you : s.author_label), loading: 'lazy', width: '72', height: '72' })
      ]));
    }
    if (s.is_mine) {
      var del = el('button', { type: 'button', className: 'button link danger-link', text: W.del });
      del.addEventListener('click', async function () {
        if (!window.confirm(W.delAsk)) return;
        del.disabled = true;
        var r = await N.client.from('reco_supports').delete().eq('id', s.id).select('id');
        if (r.error || !r.data || r.data.length !== 1) { del.disabled = false; window.alert(W.delFailed + (r.error ? N.friendlyError(r.error) : '')); return; }
        if (s.photo_path) await N.client.storage.from(BUCKET).remove([s.photo_path]);
        if (options.onChanged) options.onChanged('deleted');
      });
      parts.push(del);
    }
    return el('li', { className: 'reco-support-item' }, parts);
  }

  // "Have you been?": a dialog over the map (phones and computers alike)
  function openDialog(c, options, opener) {
    var uid = 'sup-' + c.comment_id;
    var picks = [['day', W.today], ['month', W.thisMonth], ['year', W.thisYear], ['earlier', W.earlier]];
    var whenBox = el('div', { className: 'reco-when', role: 'radiogroup', 'aria-labelledby': uid + '-when' }, picks.map(function (p, i) {
      var id = uid + '-w-' + p[0];
      return el('span', { className: 'reco-when-option' }, [
        el('input', { type: 'radio', name: uid + '-when', id: id, value: p[0], checked: i === 0 }),
        el('label', { 'for': id, text: p[1] })
      ]);
    }));
    var noteInput = el('textarea', { id: uid + '-note', rows: '2', maxlength: String(NOTE_MAX) });
    var photoInput = el('input', { type: 'file', id: uid + '-photo', accept: 'image/*' });
    var tagsInput = el('input', { type: 'text', id: uid + '-tags', placeholder: '#date-night', autocomplete: 'off', spellcheck: 'false', 'aria-describedby': uid + '-tags-hint' });
    var error = el('p', { className: 'message error', role: 'alert' });
    var send = el('button', { type: 'submit', className: 'button', text: W.send });
    var cancel = el('button', { type: 'button', className: 'button secondary', text: W.cancel });
    var f = el('form', { className: 'reco-support-form', novalidate: true }, [
      el('h2', { id: uid + '-title', text: W.title }),
      el('p', { className: 'muted small', text: W.about(c.author_label, options.placeName || '') }),
      el('div', { className: 'field' }, [el('p', { className: 'field-label', id: uid + '-when', text: W.when }), whenBox]),
      el('div', { className: 'field' }, [el('label', { 'for': uid + '-tags', text: W.tags }), tagsInput,
        el('p', { className: 'hint', id: uid + '-tags-hint', text: W.tagsHint })]),
      el('div', { className: 'field' }, [el('label', { 'for': uid + '-photo', text: W.photo }), photoInput]),
      el('div', { className: 'field' }, [el('label', { 'for': uid + '-note', text: W.note }), noteInput]),
      error,
      el('div', { className: 'actions' }, [send, cancel]),
      el('p', { className: 'hint', text: W.hint })
    ]);
    var dialog = el('dialog', { className: 'dialog reco-support-dialog', 'aria-labelledby': uid + '-title', 'data-no-i18n': true }, [f]);
    document.body.appendChild(dialog);
    function done() { if (dialog.open) dialog.close(); dialog.remove(); if (opener && opener.isConnected) opener.focus(); }
    cancel.addEventListener('click', done);
    dialog.addEventListener('cancel', function (e) { e.preventDefault(); done(); });   // Escape
    dialog.addEventListener('click', function (e) { if (e.target === dialog) done(); });   // a tap outside the box
    f.addEventListener('submit', async function (e) {
      e.preventDefault();
      error.textContent = '';
      var chosen = f.querySelector('input[name="' + uid + '-when"]:checked');
      if (!chosen) { error.textContent = W.noDate; return; }
      var parsed = parseTags(tagsInput.value);
      if (parsed.bad.length) { error.textContent = W.badTags + parsed.bad.join(' '); return; }
      if (parsed.tags.length > 12) { error.textContent = W.tooMany; return; }
      send.disabled = true;
      send.textContent = W.sending;
      var path = null;
      try {
        var file = photoInput.files && photoInput.files[0];
        if (file) {
          var blob = await photoBlob(file);
          path = 'supports/' + newId() + '.jpg';
          var up = await N.client.storage.from(BUCKET).upload(path, blob, { contentType: 'image/jpeg', upsert: false });
          if (up.error) { path = null; throw up.error; }
        }
        var visit = visitFor(chosen.value);
        var r = await N.client.from('reco_supports').insert({
          reco_id: c.comment_id, visited_when: visit.visited_when, visited_on: visit.visited_on,
          note: noteInput.value.trim() || null, photo_path: path, tags: parsed.tags
        }).select('id');
        if (r.error) throw r.error;
        expanded[c.comment_id] = true;
        done();
        if (options.onChanged) options.onChanged('added');
      } catch (err) {
        if (path) N.client.storage.from(BUCKET).remove([path]);   // no orphan photo
        error.textContent = W.failed + (/reco_supports_once|duplicate key/.test(String(err && err.message)) ? W.already : N.friendlyError(err));
        send.disabled = false;
        send.textContent = W.send;
      }
    });
    dialog.showModal();
    var first = f.querySelector('input[type=radio]');
    if (first) first.focus();
  }

  window.NinesRecoSupports = { attach: attach, parseTags: parseTags };
})();
