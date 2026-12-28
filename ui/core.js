'use strict';
// The bridge to Buzzcord (ModernForm.cs, or ModernWindow.swift on the Mac), the state it sends,
// and small DOM helpers.

// The Mac app sets this before the page loads; without it, this is Windows. Everything that
// differs between the two asks here: the bridge, a few words, and which keys do what.
const MAC = window.__platform === 'mac';
if (MAC) document.documentElement.dataset.platform = 'mac';
const keys = (k, shift) => MAC ? (shift ? '⇧' : '') + '⌘' + k : 'Ctrl+' + k;

const $ = (s, root = document) => root.querySelector(s);

// h('div.cls', {onclick, title}, child, 'text'): text is always set as text, never as HTML.
function h(tag, props, ...kids) {
  const [name, ...cls] = tag.split('.');
  const e = document.createElement(name || 'div');
  if (cls.length) e.className = cls.join(' ');
  for (const k in props || {}) {
    const v = props[k];
    if (v == null || v === false) continue;
    if (k.startsWith('on')) e.addEventListener(k.slice(2), v);
    else if (k === 'style') e.style.cssText = v;
    else if (k in e && k !== 'list' && typeof v !== 'string') e[k] = v;
    else e.setAttribute(k, v === true ? '' : v);
  }
  add(e, kids);
  return e;
}
function add(e, kids) {
  for (const k of kids.flat(Infinity)) if (k != null && k !== false) e.append(k);
  return e;
}
const fill = (e, ...kids) => { e.replaceChildren(); return add(e, kids); };

const ICONS = {
  plus: 'M12 5v14M5 12h14', search: 'M11 4a7 7 0 1 0 0 14 7 7 0 0 0 0-14zM16 16l4.5 4.5', gear: 'M4 7h9M17 7h3M4 17h3M11 17h9M13 4.5v5M7 14.5v5',
  send: 'M4 12l16-8-5 16-3.5-6.5L4 12zM11.5 13.5L20 4', clip: 'M19 11.5l-7.5 7.5a4.5 4.5 0 0 1-6.4-6.4L13 4.8a3 3 0 0 1 4.3 4.3l-7.6 7.6a1.5 1.5 0 0 1-2.2-2.2l6.8-6.7',
  smile: 'M12 3.5a8.5 8.5 0 1 0 0 17 8.5 8.5 0 0 0 0-17zM8.5 14c1.7 2.6 5.3 2.6 7 0M9 9.5v.1M15 9.5v.1', mic: 'M12 4a2.5 2.5 0 0 0-2.5 2.5v5a2.5 2.5 0 0 0 5 0v-5A2.5 2.5 0 0 0 12 4zM6 11.5a6 6 0 0 0 12 0M12 17.5V21',
  close: 'M6 6l12 12M18 6L6 18', back: 'M14.5 5l-7 7 7 7', down: 'M5 9l7 7 7-7', save: 'M12 4v11M7.5 11l4.5 4.5 4.5-4.5M5 20h14', info: 'M12 3.5a8.5 8.5 0 1 0 0 17 8.5 8.5 0 0 0 0-17zM12 11v5M12 8v.1',
  pin: 'M9 4h6l-1 6 3 3H7l3-3-1-6zM12 13v7', mute: 'M5 9v6h3l5 4V5L8 9H5zM17 9.5l4 5M21 9.5l-4 5', check: 'M5 12.5l4.5 4.5L19 7.5', checks: 'M2 12.5L6.5 17 16 7.5M11 15.5l1.5 1.5L22 7.5', people: 'M9 5a3.5 3.5 0 1 0 0 7 3.5 3.5 0 0 0 0-7zM3 20c0-7 12-7 12 0M16 5.5a3 3 0 0 1 0 6M17.5 14.5c2.5.5 3.5 2.5 3.5 5.5',
  reply: 'M10 6l-6 6 6 6v-4c5 0 8 1 10 4 0-6-4-8-10-8V6z', play: 'M8 5l11 7-11 7V5z', pause: 'M8 5v14M16 5v14', file: 'M7 3h7l4 4v14H7zM14 3v4h4', folder: 'M3 6h6l2 2h10v11H3z', edit: 'M4 20l1-4L16 5l3 3L8 19z', hash: 'M9.5 4L7.5 20M16.5 4l-2 16M4.5 9h16M3.5 15h16', voice: 'M4 10v4h3l5 4V6L7 10H4zM15.5 9.5a3.5 3.5 0 0 1 0 5M18 7a7 7 0 0 1 0 10', phone: 'M6 4h3.5l1.5 4.5-2 1.5a12 12 0 0 0 5 5l1.5-2 4.5 1.5V18a2 2 0 0 1-2 2A14 14 0 0 1 4 6a2 2 0 0 1 2-2z', bell: 'M6 16V11a6 6 0 0 1 12 0v5l1.5 2h-15L6 16zM10 20.5h4', phones: 'M4 14v-2a8 8 0 0 1 16 0v2M4 14h3v5H5.5A1.5 1.5 0 0 1 4 17.5zM20 14h-3v5h1.5a1.5 1.5 0 0 0 1.5-1.5z', deaf: 'M4 14v-2a8 8 0 0 1 16 0v2M4 14h3v5H5.5A1.5 1.5 0 0 1 4 17.5zM20 14h-3v5h1.5a1.5 1.5 0 0 0 1.5-1.5zM4 4l16 16', star: 'M12 4l2.4 5.2 5.6.6-4.2 3.8 1.2 5.6L12 16.4 7 19.2l1.2-5.6L4 9.8l5.6-.6L12 4z', buzz: 'M13 3L5 13.5h6L10 21l8.5-10.5h-6L13 3z',
  micoff: 'M9.5 9.5v2a2.5 2.5 0 0 0 4 2M14.5 11V6.5a2.5 2.5 0 0 0-4.8-1M6 11.5a6 6 0 0 0 9.5 4.9M18 11.5a6 6 0 0 1-.6 2.6M12 17.5V21M4 4l16 16',
  cam: 'M4 7h11v10H4zM15 10.5l5-3v9l-5-3', screen: 'M3.5 5h17v11h-17zM9 20h6M12 16v4', full: 'M4 9V4h5M15 4h5v5M20 15v5h-5M9 20H4v-5',
  eye: 'M2.5 12c4-8 15-8 19 0-4 8-15 8-19 0zM12 9.5a2.5 2.5 0 1 0 0 5 2.5 2.5 0 0 0 0-5z',
  dots: 'M12 5.5v.1M12 12v.1M12 18.5v.1', trash: 'M5 7h14M9 7V4h6v3M7 7l1 13h8l1-13', chat: 'M4 5h16v11H11l-5 4v-4H4z', lock: 'M6 11h12v9H6zM8.5 11V8a3.5 3.5 0 0 1 7 0v3', archive: 'M4 5h16v4H4zM5.5 9v10h13V9M10 13h4', channel: 'M4 10v4h3l9 4V6l-9 4H4zM19 9.5a4 4 0 0 1 0 5'
};
function icon(name, size = 20) {
  const s = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  s.setAttribute('viewBox', '0 0 24 24'); s.setAttribute('width', size); s.setAttribute('height', size);
  s.setAttribute('class', 'ic'); s.setAttribute('aria-hidden', 'true');
  const p = document.createElementNS('http://www.w3.org/2000/svg', 'path');
  p.setAttribute('d', ICONS[name]); s.append(p);
  return s;
}
const iconBtn = (name, label, onclick, cls = '') => h('button.ib' + (cls && '.' + cls), { title: label, 'aria-label': label, onclick, type: 'button' }, icon(name));
const btn = (label, onclick, cls = '') => h('button.btn' + (cls && '.' + cls), { onclick, type: 'button' }, label);

// ---- Bridge ----

const bridge = window.__bridge || (MAC ? {
  post: s => webkit.messageHandlers.host.postMessage(s),
  listen: f => { window.__receive = f; }
} : {
  post: (s, files) => files ? chrome.webview.postMessageWithAdditionalObjects(s, files) : chrome.webview.postMessage(s),
  listen: f => chrome.webview.addEventListener('message', e => f(e.data))
});
const waiting = new Map();
let nextId = 1;

function hostWith(files, fn, ...args) {
  const id = nextId++;
  return new Promise((ok, no) => {
    waiting.set('r' + id, v => v && v.error ? no(new Error(v.error)) : ok(v));
    bridge.post(JSON.stringify({ id, fn, args }), files);
  });
}
const host = (fn, ...args) => hostWith(null, fn, ...args);

function receive(batch) {
  for (const line of batch.split('\n')) {
    if (!line) continue;
    const i = line.indexOf('|'), j = line.indexOf('|', i + 1), key = line.slice(i + 1, j), value = JSON.parse(line.slice(j + 1));
    try {
      if (line.startsWith('ret|')) { const f = waiting.get('r' + key); waiting.delete('r' + key); if (f) f(value); }
      else emit(key, value);
    } catch (e) { console.error(e); if (!window.__bridge) host('log', key + ' ' + e.stack).catch(() => { }); }
  }
}

// ---- Events inside the page ----

const listeners = {};
const on = (name, f) => { (listeners[name] = listeners[name] || []).push(f); };
const emit = (name, ...v) => { for (const f of listeners[name] || []) f(...v); };

// Run at most once per frame (or soon, while the window is hidden).
function throttled(f, ms = 60) {
  let t = 0;
  return () => { if (!t) t = setTimeout(() => { t = 0; f(); }, ms); };
}

// ---- State ----

// accounts: key -> the last snapshot of that account (ModernModel.Account). open: the chat view.
// starting: the Mac app is still reading who's signed in, so no accounts doesn't mean none.
const S = { accounts: new Map(), order: [], cur: null, settings: {}, call: null };
const acc = () => S.accounts.get(S.cur);
const person = (a, id) => a && a.people && a.people[id] || { name: 'Someone', status: 'offline' };
const set = (k, v) => { S.settings[k] = v; return host('set', k, v === true ? '1' : v === false ? '0' : String(v)); };
// For actions the user asked for: say what went wrong.
const say = (...args) => host(...args).catch(e => { toast(e.message); throw e; });
const quiet = p => p.catch(() => { });

// Discord ids carry their time.
const timeOf = id => Number((BigInt(id) >> 22n) + 1420070400000n) / 1000;
const older = (x, y) => { const p = BigInt(x || 0), q = BigInt(y || 0); return p < q ? -1 : p > q ? 1 : 0; };

// ---- Words and numbers ----

const plural = (n, one, many) => n.toLocaleString() + ' ' + (n === 1 ? one : many || one + 's');
const pad = n => String(n).padStart(2, '0');
const clock = s => { s = Math.max(0, Math.round(s)); return (s >= 3600 ? Math.floor(s / 3600) + ':' + pad(Math.floor(s / 60) % 60) : Math.floor(s / 60)) + ':' + pad(s % 60); };
const duration = s => s < 60 ? plural(s, 'second') : s < 3600 ? plural(Math.round(s / 60), 'minute') : s < 86400 ? plural(Math.round(s / 3600), 'hour') : plural(Math.round(s / 86400), 'day');
const time = t => new Date(t * 1000).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
const dayStart = d => new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
const daysAgo = t => Math.round((dayStart(new Date()) - dayStart(new Date(t * 1000))) / 864e5);
function dateText(t) {
  const d = daysAgo(t), x = new Date(t * 1000);
  return d === 0 ? 'Today' : d === 1 ? 'Yesterday' : x.toLocaleDateString([], { month: 'long', day: 'numeric', year: x.getFullYear() === new Date().getFullYear() ? undefined : 'numeric' });
}
function shortTime(t) {
  const d = daysAgo(t), x = new Date(t * 1000);
  return d <= 0 ? time(t) : d < 7 ? x.toLocaleDateString([], { weekday: 'short' }) : x.toLocaleDateString([], { month: 'short', day: 'numeric', year: d > 300 ? '2-digit' : undefined });
}
// ---- Pictures ----

const COLORS = ['#c2410c', '#a16207', '#4d7c0f', '#0f766e', '#0369a1', '#4f46e5', '#9333ea', '#be185d'];
const colorOf = id => COLORS[Number(BigInt(id || 0) % 8n)];
const css = n => '#' + n.toString(16).padStart(6, '0');

// Initials until the picture has loaded, and if it never does.
function avatar(id, name, pic, size = 40, square) {
  const words = (name || '?').trim().split(/\s+/), first = w => [...(w || '')][0] || '';
  const e = h('span.av' + (square ? '.sq' : ''), { style: `width:${size}px;height:${size}px;font-size:${Math.round(size * .38)}px;background:${colorOf(id)}`, 'aria-hidden': 'true' },
    (first(words[0]) + (words.length > 1 ? first(words[words.length - 1]) : '')).toUpperCase());
  if (pic) { const i = new Image(); i.alt = ''; i.onload = () => fill(e, i); i.src = pic; }
  return e;
}
const STATUS = { online: 'Online', idle: 'Away', dnd: 'Busy', invisible: 'Invisible', offline: 'Offline' };
const dot = s => h('i.st.' + (s || 'offline'), { title: STATUS[s] || 'Offline' });
const withDot = (av, s) => h('span.avwrap', null, av, dot(s));

// ---- Toasts, menus, dialogs ----

function toast(text, action, label) {
  const e = h('div.toast', null, h('span', null, text), action && btn(label, () => { e.remove(); action(); }, 'link'));
  $('#toasts').append(e);
  while ($('#toasts').children.length > 4) $('#toasts').firstChild.remove();
  setTimeout(() => e.remove(), action ? 8000 : 4500);
}

let menuOpen = null;
function closeMenu() { if (menuOpen) { menuOpen.remove(); menuOpen = null; } }
// items: [label, action, {icon, danger, on}] or null for a divider.
function showMenu(ev, items) {
  ev.preventDefault(); ev.stopPropagation(); closeMenu();
  const back = document.activeElement;
  const m = h('div.menu', { role: 'menu' }, items.map(i => !i ? h('hr') : i instanceof Node ? i
    : h('button.mi' + (i[2] && i[2].danger ? '.danger' : ''), { type: 'button', role: 'menuitem', onclick: () => { closeMenu(); i[1](); } }, h('span', null, i[0]), i[2] && i[2].on && icon('check', 16))));
  document.body.append(m); menuOpen = m;
  let x = ev.clientX, y = ev.clientY;
  if (!x && !y) { const r = ev.target.getBoundingClientRect(); x = r.left; y = r.bottom; }
  m.style.left = Math.max(6, Math.min(x, innerWidth - m.offsetWidth - 6)) + 'px';
  m.style.top = Math.max(6, Math.min(y, innerHeight - m.offsetHeight - 6)) + 'px';
  m.addEventListener('keydown', e => {
    const all = [...m.querySelectorAll('button')], at = all.indexOf(document.activeElement);
    if (e.key === 'ArrowDown') all[(at + 1) % all.length].focus();
    else if (e.key === 'ArrowUp') all[(at - 1 + all.length) % all.length].focus();
    else if (e.key === 'Escape') { closeMenu(); if (back) back.focus(); } else return;
    e.preventDefault(); e.stopPropagation();
  });
  const first = $('button', m); if (first) first.focus({ preventScroll: true });
}
addEventListener('mousedown', e => { if (menuOpen && !menuOpen.contains(e.target)) closeMenu(); }, true);
addEventListener('blur', closeMenu);

function layer(node, onclose) {
  const back = document.activeElement;
  const l = h('div.layer', { onmousedown: e => { if (e.target === l) l.close(); } }, node);
  l.close = v => { if (!l.isConnected) return; l.remove(); if (onclose) onclose(v); if (back && back.isConnected) back.focus(); };
  l.addEventListener('keydown', e => { if (e.key === 'Escape') { e.stopPropagation(); l.close(); } });
  $('#layers').append(l);
  const f = $('[autofocus],input,textarea,button', node); if (f) f.focus();
  return l;
}
// buttons: [label, action, class]; an action that returns false (or throws) keeps the dialog open.
function dialog(title, body, buttons, opts = {}) {
  let l;
  const err = h('p.err', { role: 'alert' });
  const run = async (b, f) => {
    err.textContent = ''; b.disabled = true;
    try { if (!f || await f() !== false) l.close(true); } catch (e) { err.textContent = e.message; }
    b.disabled = false;
  };
  const form = h('form.dialog' + (opts.wide ? '.wide' : ''), { role: 'dialog', 'aria-label': title, onsubmit: e => { e.preventDefault(); const p = $('.row-end .primary,.row-end .danger', form); if (p) p.click(); } },
    h('header', null, h('h2', null, title), iconBtn('close', 'Close', () => l.close())),
    h('div.body', null, body), err,
    buttons && buttons.length ? h('div.row-end', null, buttons.map(([t, f, c]) => { const b = btn(t, () => run(b, f), c || ''); return b; })) : null);
  l = layer(form, opts.onclose);
  return l;
}
const confirmBox = (title, text, label, danger) => new Promise(ok => {
  let yes = false;
  dialog(title, h('p', null, text), [['Cancel'], [label, () => { yes = true; }, danger ? 'danger' : 'primary']], { onclose: () => ok(yes) });
});
const field = (label, input, note) => h('label.field', null, h('span', null, label), input, note && h('small', null, note));
function toggle(label, value, onchange, note) {
  const i = h('input', { type: 'checkbox', checked: value, onchange: () => onchange && onchange(i.checked) });
  const e = h('label.toggle', null, h('span', null, h('b', null, label), note && h('small', null, note)), i, h('i'));
  e.input = i; return e;
}
