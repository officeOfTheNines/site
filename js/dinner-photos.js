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

  // ---- The row of thumbnails for a dinner card. Empty (and hidden) when there are no photos. ----
  var cache = {};   // event id -> { photos, urls, at }
  function strip(eventId, onShown) {
    var box = el('div', { className: 'dc-photos', hidden: true });
    function fill(c) {
      if (!c.photos.length) return;
      var row = el('div', { className: 'dc-photo-row' });
      c.photos.forEach(function (p, i) {
        var b = el('button', { type: 'button', className: 'dc-photo', 'aria-label': p.caption ? p.caption : 'Photo ' + (i + 1) });
        b.appendChild(el('img', { src: c.urls[p.path] || '', alt: '', loading: 'lazy' }));
        b.addEventListener('click', function () { viewer(c.photos, c.urls, i); });
        row.appendChild(b);
      });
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

  window.NinesDinnerPhotos = {
    BUCKET: BUCKET, upload: upload, removeFile: removeFile, list: list, signedUrls: signedUrls,
    strip: strip, viewer: viewer, photoBlob: photoBlob
  };
})();
