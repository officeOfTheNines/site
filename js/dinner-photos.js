// Dinner photos (step 30), shared by the dinner card on the map (js/recos.js) and the admin Photos panel
// (js/dinners.js). Files live in the private "dinner-photos" bucket at <club slug>/<dinner id>/<id>.jpg;
// the list comes from dinner_photos(dinner), which answers only to members of the dinner's club (and
// super admins). Links to the files are signed when shown and expire after 10 minutes.
// Before upload every picture is re-drawn on a canvas: that drops camera data and location, and makes a
// JPEG of at most 1600 px on its longest side.
(function () {
  'use strict';

  var N = window.Nines;
  if (!N || N.loadFailed) return;
  var el = N.el;
  var BUCKET = 'dinner-photos';
  var SIDE = 1600;
  var MAX_INPUT_BYTES = 15 * 1024 * 1024;
  var LINK_SECONDS = 600;

  // ---- Upload: a clean JPEG ----
  function loadImage(file) {
    return new Promise(function (resolve, reject) {
      var url = URL.createObjectURL(file);
      var img = new Image();
      img.onload = function () { URL.revokeObjectURL(url); resolve(img); };
      img.onerror = function () { URL.revokeObjectURL(url); reject(new Error('That image could not be read.')); };
      img.src = url;
    });
  }
  async function photoBlob(file) {
    if (!/^image\//.test(file.type || '')) throw new Error('That file is not an image.');
    if (file.size > MAX_INPUT_BYTES) throw new Error('That photo is larger than 15 MB.');
    var source;
    try { source = await createImageBitmap(file, { imageOrientation: 'from-image' }); }
    catch (e) { source = await loadImage(file); }
    var w = source.width, h = source.height;
    if (!w || !h) throw new Error('That image could not be read.');
    var k = Math.min(1, SIDE / Math.max(w, h));
    var canvas = document.createElement('canvas');
    canvas.width = Math.round(w * k);
    canvas.height = Math.round(h * k);
    var ctx = canvas.getContext('2d');
    ctx.fillStyle = '#0E2A1E';
    ctx.fillRect(0, 0, canvas.width, canvas.height);
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(source, 0, 0, canvas.width, canvas.height);
    if (source.close) source.close();
    var blob = await new Promise(function (resolve) { canvas.toBlob(resolve, 'image/jpeg', 0.85); });
    if (!blob) throw new Error('That image could not be read.');
    return blob;
  }
  function newId() {
    if (window.crypto && crypto.randomUUID) return crypto.randomUUID();
    var b = crypto.getRandomValues(new Uint8Array(16));
    b[6] = (b[6] & 15) | 64; b[8] = (b[8] & 63) | 128;
    var h = Array.prototype.map.call(b, function (x) { return (x + 256).toString(16).slice(1); }).join('');
    return h.slice(0, 8) + '-' + h.slice(8, 12) + '-' + h.slice(12, 16) + '-' + h.slice(16, 20) + '-' + h.slice(20);
  }
  // Re-draws, uploads, then records the photo; a failed record removes the file again (no orphan).
  async function upload(file, clubSlug, eventId, caption) {
    var blob = await photoBlob(file);
    var path = clubSlug + '/' + eventId + '/' + newId() + '.jpg';
    var up = await N.client.storage.from(BUCKET).upload(path, blob, { contentType: 'image/jpeg', upsert: false });
    if (up.error) throw up.error;
    var r = await N.client.rpc('admin_add_dinner_photo', { p_event: eventId, p_path: path, p_caption: caption || null });
    if (r.error) { N.client.storage.from(BUCKET).remove([path]); throw r.error; }
    return (r.data || [])[0];
  }
  async function removeFile(path) {
    if (path) await N.client.storage.from(BUCKET).remove([path]);
  }

  // ---- Reading ----
  async function list(eventId) {
    var r = await N.client.rpc('dinner_photos', { p_event: eventId });
    if (r.error) throw r.error;
    return r.data || [];
  }
  async function signedUrls(paths) {
    var out = {};
    if (!paths.length) return out;
    var r = await N.client.storage.from(BUCKET).createSignedUrls(paths, LINK_SECONDS);
    (r.data || []).forEach(function (x) { if (x && x.signedUrl && x.path) out[x.path] = x.signedUrl; });
    return out;
  }

  // ---- Full screen viewer: arrows, swipe, Escape, the caption ----
  function viewer(photos, urls, start) {
    var index = start || 0;
    var img = el('img', { className: 'pv-img', alt: '' });
    var caption = el('p', { className: 'pv-caption', 'data-no-i18n': true });
    var counter = el('p', { className: 'pv-counter', 'data-no-i18n': true });
    var prev = el('button', { type: 'button', className: 'pv-nav pv-prev', 'aria-label': 'Previous photo', text: '‹' });
    var next = el('button', { type: 'button', className: 'pv-nav pv-next', 'aria-label': 'Next photo', text: '›' });
    var close = el('button', { type: 'button', className: 'pv-close', 'aria-label': 'Close', text: '×' });
    var dialog = el('dialog', { className: 'photo-viewer', 'aria-label': 'Dinner photos' }, [
      close, el('div', { className: 'pv-stage' }, [prev, img, next]), caption, counter]);
    function show(i) {
      index = (i + photos.length) % photos.length;
      var p = photos[index];
      img.src = urls[p.path] || '';
      img.alt = p.caption || '';
      caption.textContent = p.caption || '';
      caption.hidden = !p.caption;
      counter.textContent = (index + 1) + ' / ' + photos.length;
      prev.hidden = next.hidden = photos.length < 2;
    }
    function done() { if (dialog.open) dialog.close(); dialog.remove(); }
    prev.addEventListener('click', function () { show(index - 1); });
    next.addEventListener('click', function () { show(index + 1); });
    close.addEventListener('click', done);
    dialog.addEventListener('close', function () { dialog.remove(); });
    dialog.addEventListener('keydown', function (e) {
      if (e.key === 'ArrowLeft') show(index - 1);
      else if (e.key === 'ArrowRight') show(index + 1);
    });
    dialog.addEventListener('click', function (e) { if (e.target === dialog) done(); });
    var x0 = null;
    img.addEventListener('touchstart', function (e) { x0 = e.touches[0].clientX; }, { passive: true });
    img.addEventListener('touchend', function (e) {
      if (x0 === null) return;
      var dx = e.changedTouches[0].clientX - x0;
      x0 = null;
      if (Math.abs(dx) > 40) show(index + (dx < 0 ? 1 : -1));
    });
    document.body.appendChild(dialog);
    show(index);
    if (typeof dialog.showModal === 'function') dialog.showModal(); else dialog.setAttribute('open', '');
    close.focus();
    return dialog;
  }

  // ---- The row of thumbnails for a dinner card. Empty (and hidden) when there are no photos, unless an
  // "add" tile is given (brigadiers and admins, step 36): it ends the row, or stands alone. ----
  var cache = {};   // event id -> { photos, urls, at }
  function strip(eventId, onShown, addTile) {
    var box = el('div', { className: 'dc-photos', hidden: true });
    if (addTile) { box.replaceChildren(el('div', { className: 'dc-photo-row' }, [addTile])); box.hidden = false; }
    function fill(c) {
      if (!c.photos.length) return;
      var row = el('div', { className: 'dc-photo-row' });
      c.photos.forEach(function (p, i) {
        var b = el('button', { type: 'button', className: 'dc-photo', 'aria-label': p.caption ? p.caption : 'Photo ' + (i + 1) });
        b.appendChild(el('img', { src: c.urls[p.path] || '', alt: '', loading: 'lazy' }));
        b.addEventListener('click', function () { viewer(c.photos, c.urls, i); });
        row.appendChild(b);
      });
      if (addTile) row.appendChild(addTile);
      box.replaceChildren(row);
      box.hidden = false;
      if (onShown) onShown();
    }
    var c = cache[eventId];
    if (c && Date.now() - c.at < (LINK_SECONDS - 60) * 1000) { fill(c); return box; }
    list(eventId).then(async function (photos) {
      var urls = await signedUrls(photos.map(function (p) { return p.path; }));
      cache[eventId] = { photos: photos, urls: urls, at: Date.now() };
      fill(cache[eventId]);
    }, function () { /* nothing shown */ });
    return box;
  }

  // ---- "Add photos" from a dinner card (step 36): the dinner's brigadiers and the club's admins ----
  //   manage({ eventId, clubSlug, title, onDone })
  // Add (several at once), caption, reorder; Delete only where dinner_photo_rights allows it (admins: every
  // photo; brigadiers: the ones they added). The database checks every step again.
  var T = function (s) { return window.NinesI18n ? window.NinesI18n.translate(s) : s; };
  var MAX = 30;
  function manage(opts) {
    var st = { photos: [], urls: {}, rights: { mine: [] }, changed: false };
    var status = el('p', { className: 'muted small dpm-status', 'aria-live': 'polite' });
    var input = el('input', { type: 'file', id: 'dpm-input', accept: 'image/*', multiple: true, className: 'visually-hidden' });
    var count = el('span', { className: 'muted small', 'data-no-i18n': true });
    var uploads = el('ul', { className: 'photos-uploads', 'aria-live': 'polite' });
    var listNode = el('ul', { className: 'photos-list', 'aria-label': 'Photos' });
    var empty = el('p', { className: 'muted', text: 'No photos yet.', hidden: true });
    var close = el('button', { type: 'button', className: 'icon-button dialog-close', id: 'dpm-close', 'aria-label': 'Close', title: 'Close' });
    close.innerHTML = '<svg viewBox="0 0 24 24" width="22" height="22" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><line x1="18" y1="6" x2="6" y2="18"/><line x1="6" y1="6" x2="18" y2="18"/></svg>';
    var dialog = el('dialog', { className: 'dialog photo-manager', id: 'photo-manager', 'aria-labelledby': 'dpm-title' }, [
      close,
      el('h2', { id: 'dpm-title', text: 'Photos' }),
      el('p', { className: 'muted', 'data-no-i18n': true, text: opts.title || '' }),
      el('p', { className: 'muted small', text: 'Only members of this club see these photos. Each picture is made smaller and its camera and location details are removed before it is sent. Up to 30 photos; the first one is the cover.' }),
      el('div', { className: 'photos-add' }, [el('label', { className: 'button', for: 'dpm-input', text: 'Add photos' }), input, count]),
      status, uploads, listNode, empty
    ]);
    function say(text, isError) { status.textContent = text ? T(text) : ''; status.className = 'small dpm-status ' + (isError ? 'message error' : 'muted'); }
    function canDelete(p) { return !!st.rights.is_admin || (st.rights.mine || []).indexOf(p.id) !== -1; }
    async function load() {
      try {
        var r = await N.client.rpc('dinner_photo_rights', { p_event: opts.eventId });
        if (r.error) throw r.error;
        st.rights = r.data || { mine: [] };
        st.photos = await list(opts.eventId);
        var missing = st.photos.map(function (p) { return p.path; }).filter(function (p) { return !st.urls[p]; });
        Object.assign(st.urls, await signedUrls(missing));
      } catch (e) { say(T('Could not load the photos.') + ' ' + T(N.friendlyError(e)), true); return; }
      render();
    }
    function render() {
      var n = st.photos.length;
      count.textContent = n + ' / ' + MAX;
      empty.hidden = n > 0;
      input.disabled = n >= MAX || !st.rights.can_add;
      listNode.replaceChildren.apply(listNode, st.photos.map(function (p, i) {
        var caption = el('input', { type: 'text', maxlength: '200', placeholder: 'Caption (optional)', value: p.caption || '', 'aria-label': 'Caption of photo ' + (i + 1) });
        caption.addEventListener('change', function () { save(p, { p_caption: caption.value }); });
        var up = el('button', { type: 'button', className: 'button secondary small', 'aria-label': 'Move photo ' + (i + 1) + ' up', text: '↑' });
        var down = el('button', { type: 'button', className: 'button secondary small', 'aria-label': 'Move photo ' + (i + 1) + ' down', text: '↓' });
        up.disabled = i === 0; down.disabled = i === n - 1;
        up.addEventListener('click', function () { save(p, { p_position: i - 1 }); });
        down.addEventListener('click', function () { save(p, { p_position: i + 1 }); });
        var del = canDelete(p) ? el('button', { type: 'button', className: 'button link danger-link', text: 'Delete' }) : null;
        if (del) del.addEventListener('click', function () { remove(p); });
        var thumb = el('button', { type: 'button', className: 'photo-thumb', 'aria-label': 'View photo ' + (i + 1) }, [el('img', { src: st.urls[p.path] || '', alt: '' })]);
        thumb.addEventListener('click', function () { viewer(st.photos, st.urls, i); });
        return el('li', { className: 'photo-item' }, [thumb, el('div', { className: 'photo-item-body' }, [
          i === 0 ? el('span', { className: 'status-badge status-open', text: 'Cover' }) : null,
          caption, el('div', { className: 'row-actions' }, [up, down, del])])]);
      }));
    }
    async function save(p, change) {
      var r = await N.client.rpc('admin_update_dinner_photo', Object.assign({ p_id: p.id, p_caption: null, p_position: null }, change));
      if (r.error) { say(T('Could not save the photo.') + ' ' + T(N.friendlyError(r.error)), true); return; }
      st.changed = true;
      say(change.p_caption !== undefined ? 'Caption saved.' : 'Order saved.');
      await load();
    }
    async function remove(p) {
      if (!window.confirm(T('Delete this photo? It is removed for every member.'))) return;
      var r = await N.client.rpc('admin_delete_dinner_photo', { p_id: p.id });
      if (r.error) { say(T('Could not delete the photo.') + ' ' + T(N.friendlyError(r.error)), true); return; }
      try { await removeFile(r.data); } catch (e) { /* the row is gone; the file is unreachable without it */ }
      st.changed = true;
      say('Photo deleted.');
      await load();
    }
    input.addEventListener('change', async function () {
      var files = Array.prototype.slice.call(input.files || []);
      input.value = '';
      if (!files.length) return;
      say('');
      var room = MAX - st.photos.length, added = 0;
      var lines = files.map(function (f, i) {
        var state = el('span', { className: 'upload-state muted', text: i < room ? 'Waiting…' : 'Not added: a dinner can have up to 30 photos.' });
        var li = el('li', { className: 'upload-line' + (i < room ? '' : ' is-error') }, [el('span', { className: 'upload-name', 'data-no-i18n': true, text: f.name }), state]);
        uploads.appendChild(li);
        return { file: f, li: li, state: state, ok: i < room };
      });
      for (var i = 0; i < lines.length; i++) {
        var L = lines[i];
        if (!L.ok) continue;
        L.state.textContent = T('Uploading…');
        try {
          await upload(L.file, opts.clubSlug, opts.eventId, null);
          added++; L.li.classList.add('is-done'); L.state.textContent = T('Added');
        } catch (error) {
          L.li.classList.add('is-error'); L.state.textContent = T('Not added:') + ' ' + T(N.friendlyError(error));
        }
      }
      if (added) { st.changed = true; say(added === 1 ? '1 photo added.' : added + ' photos added.'); }
      await load();
      setTimeout(function () { uploads.querySelectorAll('.is-done').forEach(function (li) { li.remove(); }); }, 4000);
    });
    close.addEventListener('click', function () { dialog.close(); });
    dialog.addEventListener('close', function () {
      dialog.remove();
      if (st.changed) delete cache[opts.eventId];   // the card's thumbnails load again
      if (opts.onDone) opts.onDone(st.changed);
    });
    document.body.appendChild(dialog);
    if (typeof dialog.showModal === 'function') dialog.showModal(); else dialog.setAttribute('open', '');
    load();
    return dialog;
  }

  window.NinesDinnerPhotos = {
    BUCKET: BUCKET, upload: upload, removeFile: removeFile, list: list, signedUrls: signedUrls,
    strip: strip, viewer: viewer, photoBlob: photoBlob, manage: manage
  };
})();
