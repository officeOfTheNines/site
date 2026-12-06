// "I have been too" on the members map (js/reco-supports.js): supports under each reco on a restaurant card.
//   NinesRecoSupports.attach(list, place, options)
//     list     the card's <ul> of recos; each reco's <li> carries data-comment-id and .recoComment (its row)
//     place    { id } the restaurant
//     options  { canSupport(comment) -> bool, onLayout(), onChanged(what) }  what: 'added' | 'deleted'
// Under each reco: "N supports ▾" (opens the list: who, when they went, note, photo, tags) and the button
// "I have been too" (a short form: date, optional note, photo and #tags). One support per member per reco,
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
    beenToo: 'J’y suis allé aussi', youWent: 'Vous y êtes allé aussi', went: 'y est allé le ', you: 'Vous',
    when: 'Quand y êtes-vous allé ?', note: 'Une note (facultatif)', photo: 'Une photo (facultatif)',
    tags: 'Des #tags (facultatif)', tagsHint: 'Mots en minuscules reliés par des tirets, ex. #diner-en-amoureux',
    send: 'Envoyer', cancel: 'Annuler', del: 'Supprimer', delAsk: 'Supprimer votre soutien ?', sending: 'Envoi…',
    future: 'La date ne peut pas être dans le futur.', noDate: 'Indiquez la date de votre visite.',
    badTags: 'Ces tags ne conviennent pas : ', tooMany: '12 tags au maximum.', photoOf: 'Photo de ',
    notImage: 'Ce fichier n’est pas une image.', tooBig: 'Cette photo dépasse 15 Mo.', unreadable: 'Cette image ne peut pas être lue.',
    failed: 'Impossible d’enregistrer votre soutien. ', delFailed: 'Impossible de supprimer votre soutien. ',
    already: 'Vous avez déjà soutenu cette reco.',
    hint: 'Votre soutien compte comme une reco de plus, à la date de la reco d’origine.'
  } : {
    supports: function (n) { return n + (n === 1 ? ' support' : ' supports'); },
    beenToo: 'I have been too', youWent: 'You have been too', went: 'went on ', you: 'You',
    when: 'When did you go?', note: 'A note (optional)', photo: 'A photo (optional)',
    tags: 'Some #tags (optional)', tagsHint: 'Lowercase words joined by hyphens, e.g. #date-night',
    send: 'Send', cancel: 'Cancel', del: 'Delete', delAsk: 'Delete your support?', sending: 'Sending…',
    future: 'The date cannot be in the future.', noDate: 'Please give the date you went.',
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
    var formSlot = el('div', { className: 'reco-support-form-slot' });
    if (mine) {
      bar.appendChild(el('span', { className: 'reco-support-mine muted small', text: W.youWent }));
    } else if (options.canSupport && options.canSupport(c)) {
      var add = el('button', { type: 'button', className: 'button secondary reco-support-add', text: W.beenToo });
      add.addEventListener('click', function () {
        add.hidden = true;
        formSlot.replaceChildren(form(c, function () { add.hidden = false; formSlot.replaceChildren(); if (options.onLayout) options.onLayout(); }, options));
        if (options.onLayout) options.onLayout();
        var first = formSlot.querySelector('input');
        if (first) first.focus();
      });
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
    box.appendChild(formSlot);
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
    var parts = [el('p', { className: 'reco-support-head' }, [who, el('span', { className: 'muted', text: ' ' + W.went + day(s.visited_on) })])];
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

  function form(c, onCancel, options) {
    var uid = 'sup-' + c.comment_id;
    var dateInput = el('input', { type: 'date', id: uid + '-date', value: today(), max: today(), required: true });
    var noteInput = el('textarea', { id: uid + '-note', rows: '2', maxlength: String(NOTE_MAX) });
    var photoInput = el('input', { type: 'file', id: uid + '-photo', accept: 'image/*' });
    var tagsInput = el('input', { type: 'text', id: uid + '-tags', placeholder: '#date-night', autocomplete: 'off', spellcheck: 'false', 'aria-describedby': uid + '-tags-hint' });
    var error = el('p', { className: 'message error', role: 'alert' });
    var send = el('button', { type: 'submit', className: 'button', text: W.send });
    var cancel = el('button', { type: 'button', className: 'button secondary', text: W.cancel });
    cancel.addEventListener('click', onCancel);
    var f = el('form', { className: 'reco-support-form', novalidate: true }, [
      el('div', { className: 'field' }, [el('label', { 'for': uid + '-date', text: W.when }), dateInput]),
      el('div', { className: 'field' }, [el('label', { 'for': uid + '-note', text: W.note }), noteInput]),
      el('div', { className: 'field' }, [el('label', { 'for': uid + '-photo', text: W.photo }), photoInput]),
      el('div', { className: 'field' }, [el('label', { 'for': uid + '-tags', text: W.tags }), tagsInput,
        el('p', { className: 'hint', id: uid + '-tags-hint', text: W.tagsHint })]),
      error,
      el('div', { className: 'reco-support-form-actions' }, [send, cancel]),
      el('p', { className: 'hint', text: W.hint })
    ]);
    f.addEventListener('submit', async function (e) {
      e.preventDefault();
      error.textContent = '';
      var visited = dateInput.value;
      if (!visited) { error.textContent = W.noDate; return; }
      if (visited > today()) { error.textContent = W.future; return; }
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
        var r = await N.client.from('reco_supports').insert({
          reco_id: c.comment_id, visited_on: visited, note: noteInput.value.trim() || null, photo_path: path, tags: parsed.tags
        }).select('id');
        if (r.error) throw r.error;
        expanded[c.comment_id] = true;
        if (options.onChanged) options.onChanged('added');
      } catch (err) {
        if (path) N.client.storage.from(BUCKET).remove([path]);   // no orphan photo
        error.textContent = W.failed + (/reco_supports_once|duplicate key/.test(String(err && err.message)) ? W.already : N.friendlyError(err));
        send.disabled = false;
        send.textContent = W.send;
        if (options.onLayout) options.onLayout();
      }
    });
    return f;
  }

  window.NinesRecoSupports = { attach: attach, parseTags: parseTags };
})();
