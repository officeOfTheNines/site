// Shared top bar for every page under members/.
//
// Usage: put <header class="site-header" data-nav="home"></header> at the top of the page
// (data-nav = the key of the current page) and load this script before the page script.
// To add a link in a later step, add an entry to LINKS below.
(function () {
  'use strict';

  var LINKS = [
    { key: 'home', label: 'Home', href: 'index.html' },
    { key: 'directory', label: 'Members', href: 'directory.html' },
    { key: 'recos', label: 'Map', href: 'recos.html' },          // the members map (Recos | Dinners)
    { key: 'seasons', label: 'Dinners', href: 'seasons.html' },
    { key: 'profile', label: 'My profile', href: 'profile.html' }
  ];
  // Admins only, under "Admin" (a small menu). The public dinner maps are listed here for now.
  var ADMIN_LINKS = [
    { key: 'dinners', label: 'Manage dinners', href: 'dinners.html' },
    { key: 'admin', label: 'Manage members', href: 'admin.html' }
  ].concat(window.NINES_CLUB && !window.NINES_CLUB.MAP_URL ? [] :   // a club without a public map: no link
    [{ key: 'map', label: 'Public map', href: (window.NINES_CLUB && window.NINES_CLUB.MAP_URL) || 'https://map.thenines.club', external: true }]);

  // Pages where the links make sense: a member who is allowed in, or an admin-only page turning a member away.
  var LINK_STATES = 'ready not-admin not-found no-card';

  var header = document.querySelector('header[data-nav]');
  if (!header) return;
  var current = header.getAttribute('data-nav');

  function make(tag, attrs, text) {
    var node = document.createElement(tag);
    Object.keys(attrs || {}).forEach(function (key) {
      if (attrs[key] === true) node.setAttribute(key, '');
      else if (attrs[key] !== null && attrs[key] !== undefined) node.setAttribute(key, attrs[key]);
    });
    if (text) node.textContent = text;
    return node;
  }

  var inner = make('div', { class: 'site-header-inner' });

  var brand = make('a', { class: 'brand', href: 'index.html' });
  var logo = make('img', { 'data-logo': true, src: '../favicon.png', alt: '', width: '36', height: '36' });
  logo.addEventListener('error', function () { logo.hidden = true; });
  brand.appendChild(logo);
  var clubConfig = window.NINES_CLUB || { NAME: 'The Nines', MAP_URL: 'https://map.thenines.club' };
  brand.appendChild(make('span', null, clubConfig.NAME));
  inner.appendChild(brand);
  // members of several clubs: the current club switch (js/club-switch.js fills it)
  inner.appendChild(make('div', { class: 'club-switch', 'data-club-switch': true, hidden: true }));

  var nav = make('nav', { class: 'site-nav', 'aria-label': 'Members', 'data-state': LINK_STATES, hidden: true });

  var toggle = make('button', {
    type: 'button',
    class: 'button secondary nav-toggle',
    'aria-expanded': 'false',
    'aria-controls': 'nav-menu'
  });
  toggle.appendChild(make('span', { 'aria-hidden': 'true', class: 'nav-toggle-icon' }));
  toggle.appendChild(make('span', null, 'Menu'));
  nav.appendChild(toggle);

  var list = make('ul', { id: 'nav-menu', class: 'nav-menu' });
  function linkNode(link) {
    var attrs = { class: 'nav-link', href: link.href };
    if (link.external) {
      attrs.target = '_blank';
      attrs.rel = 'noopener';
    }
    if (link.key === current) attrs['aria-current'] = 'page';
    var a = make('a', attrs, link.label);
    if (link.external) a.appendChild(make('span', { class: 'visually-hidden' }, ' (opens in a new tab)'));
    return a;
  }
  LINKS.forEach(function (link) {
    var item = make('li');
    item.appendChild(linkNode(link));
    list.appendChild(item);
  });

  // "Admin ▾": shown by auth.js to admins only (data-admin-only)
  var adminItem = make('li', { class: 'has-submenu nav-admin', 'data-admin-only': true, hidden: true });
  var adminButton = make('button', { type: 'button', class: 'nav-link nav-menu-button', 'aria-expanded': 'false', 'aria-controls': 'nav-admin-menu' });
  if (ADMIN_LINKS.some(function (l) { return l.key === current; })) adminButton.classList.add('is-current');
  adminButton.appendChild(make('span', null, 'Admin'));
  adminButton.appendChild(make('span', { class: 'nav-caret', 'aria-hidden': 'true' }, '▾'));
  var adminSub = make('ul', { id: 'nav-admin-menu', class: 'nav-submenu', hidden: true });
  ADMIN_LINKS.forEach(function (link) {
    var li = make('li', link.key === 'map' ? { id: 'nav-map-item' } : null);
    li.appendChild(linkNode(link));
    adminSub.appendChild(li);
  });
  adminItem.appendChild(adminButton);
  adminItem.appendChild(adminSub);
  list.appendChild(adminItem);
  function openAdmin(open) {
    adminButton.setAttribute('aria-expanded', String(open));
    adminSub.hidden = !open;
  }
  adminButton.addEventListener('click', function (event) {
    event.stopPropagation();
    openAdmin(adminSub.hidden);
  });
  document.addEventListener('click', function (event) {
    if (!adminSub.hidden && !adminItem.contains(event.target)) openAdmin(false);
  });
  document.addEventListener('keydown', function (event) {
    if (event.key === 'Escape' && !adminSub.hidden) { openAdmin(false); adminButton.focus(); }
  });

  var signOutItem = make('li');
  signOutItem.appendChild(make('button', { type: 'button', class: 'nav-link nav-signout', 'data-action': 'sign-out' }, 'Sign out'));
  list.appendChild(signOutItem);
  nav.appendChild(list);
  inner.appendChild(nav);

  header.replaceChildren(inner);

  function setOpen(open) {
    toggle.setAttribute('aria-expanded', String(open));
    nav.classList.toggle('is-open', open);
  }
  toggle.addEventListener('click', function () {
    setOpen(toggle.getAttribute('aria-expanded') !== 'true');
  });
  document.addEventListener('keydown', function (event) {
    if (event.key === 'Escape' && nav.classList.contains('is-open')) {
      setOpen(false);
      toggle.focus();
    }
  });
  document.addEventListener('click', function (event) {
    if (nav.classList.contains('is-open') && !nav.contains(event.target)) setOpen(false);
  });

  // Admins in several clubs: one "Public map" link per club (all public), in the Admin menu.
  // Called by auth.js once it knows the person's clubs.
  function setClubs(clubs) {
    var withMaps = (clubs || []).filter(function (c) { return c.map_url && /^https:\/\//.test(c.map_url); });
    var mapItem = document.getElementById('nav-map-item');
    if (!mapItem || withMaps.length < 2) return;
    var items = withMaps.map(function (c) {
      var li = make('li');
      var a = make('a', { class: 'nav-link', href: c.map_url, target: '_blank', rel: 'noopener' }, c.name + ' public map');
      a.appendChild(make('span', { class: 'visually-hidden' }, ' (opens in a new tab)'));
      li.appendChild(a);
      return li;
    });
    items.forEach(function (li) { mapItem.parentNode.insertBefore(li, mapItem); });
    mapItem.remove();
  }

  window.NinesNav = { setClubs: setClubs };
})();
