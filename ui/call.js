'use strict';
// The call window: a tile for everyone, one more for every shared screen, and the buttons.

const stage = $('#stage'), bar = $('#cbar'), headEl = $('#chead');
const tiles = new Map();              // "<user>" or "s<user>" -> tile
const out = { c: null, s: null };     // our camera and screen: {stream, sender}
let C = null, focused = null;

// ---- our camera and screen ----

const why = {
  NotFoundError: 'No camera found. Plug one in and try again.',
  NotReadableError: 'The camera is in use by another app, or didn’t start.',
  NotAllowedError: 'Windows is blocking the camera. Turn it on in Settings > Privacy & security > Camera.'
};

function begin(kind, stream) {
  const [track] = stream.getVideoTracks(), screen = kind === 's';
  if (screen) track.contentHint = 'detail';
  const o = out[kind] = { stream };
  o.sender = new Sender(track, screen ? C.maxScreen : 720,
    (b, time) => bridge.post('v|' + kind + '|' + time + '|' + toBase64(b)),
    (w, h) => quiet(host(screen ? 'screen' : 'camera', w, h)),
    e => { toast(e.message); stop(kind); });
  track.onended = () => { if (out[kind] !== o) return; stop(kind); if (!screen) toast('The camera was unplugged or turned off.'); };
  draw();
}
function stop(kind) {
  const o = out[kind]; if (!o) return;
  out[kind] = null; o.sender.stop(); quiet(host(kind === 's' ? 'screenOff' : 'cameraOff')); draw();
}
async function toggleCamera(id) {
  if (out.c && !id) return stop('c');
  if (toggleCamera.busy) return;
  toggleCamera.busy = true;
  try {
    if (id) localStorage.camera = id;
    const want = { width: { ideal: 1280 }, height: { ideal: 720 }, frameRate: { ideal: 30, max: 30 } };
    if (localStorage.camera) want.deviceId = { ideal: localStorage.camera };
    if (out.c) { const old = out.c; out.c = null; old.sender.stop(); }
    begin('c', await navigator.mediaDevices.getUserMedia({ video: want }));
  } catch (e) { toast(why[e.name] || 'The camera didn’t start: ' + e.message); if (C.camera) quiet(host('cameraOff')); }
  finally { toggleCamera.busy = false; }
}
async function toggleScreen() {
  if (out.s) return stop('s');
  if (toggleScreen.busy) return;
  if (!C.maxScreen) return toast('Sharing your screen needs Buzzcord.exe itself. This copy was started by run.ps1.');
  toggleScreen.busy = true;
  try {
    await host('picking', true);
    begin('s', await navigator.mediaDevices.getDisplayMedia({ video: { frameRate: { ideal: 30, max: 30 } }, audio: false }));
  }
  catch (e) { if (e.name !== 'NotAllowedError') toast('The screen can’t be shared: ' + e.message); }   // not allowed: they pressed Cancel
  finally { toggleScreen.busy = false; quiet(host('picking', false)); }
}
async function cameraMenu(ev) {
  const at = { clientX: ev.clientX, clientY: ev.clientY, target: ev.target, preventDefault() { }, stopPropagation() { } };
  const all = (await navigator.mediaDevices.enumerateDevices()).filter(d => d.kind === 'videoinput'), using = out.c && out.c.stream.getVideoTracks()[0].getSettings().deviceId;
  showMenu(at, all.length ? all.map((d, i) => [d.label || 'Camera ' + (i + 1), () => toggleCamera(d.deviceId), { on: d.deviceId === using }]) : [['No camera found', () => { }]]);
}

on('key', screen => { const o = out[screen ? 's' : 'c']; if (o) o.sender.key(); });
on('rate', r => { const o = out[r.screen ? 's' : 'c']; if (o) o.sender.rate(r.bps); });
on('notice', text => { toast(text); if (out.s && !C.sharing) stop('s'); });

// ---- tiles ----

function tile(id, p) {
  let t = tiles.get(id);
  if (t) return t;
  const screen = id[0] === 's', user = screen ? id.slice(1) : id;
  t = { id, user, screen, el: h('section.tile' + (screen ? '.screen' : ''), { tabIndex: 0, 'aria-label': p.name + (screen ? '’s screen' : '') }) };
  t.media = h('div.media'); t.label = h('div.tlabel'); t.mid = h('div.tmid');
  add(t.el, [t.media, t.mid, t.label, h('div.ttools', null, iconBtn('full', 'Full screen', e => { e.stopPropagation(); full(t); }))]);
  t.el.onclick = () => { focused = focused === id ? null : id; layout(); };
  t.el.ondblclick = () => full(t);
  t.el.onkeydown = e => { if (e.key === 'Enter' && e.target === t.el) t.el.click(); };
  tiles.set(id, t); stage.append(t.el);
  return t;
}
function full(t) { if (document.fullscreenElement) document.exitFullscreen(); else t.el.requestFullscreen(); }
function drop(id) { const t = tiles.get(id); if (!t) return; if (t.rec) t.rec.close(); t.el.remove(); tiles.delete(id); if (focused === id) focused = null; }

// What a tile shows: our own live picture, someone's decoded one, or nothing yet.
function show(t, own, remote) {
  if (own) { if (t.own !== own.stream) { t.own = own.stream; const v = h('video' + (t.screen ? '' : '.mirror'), { muted: true, autoplay: true, playsInline: true }); v.srcObject = own.stream; fill(t.media, v); } }
  else if (t.own) { t.own = null; fill(t.media); }
  if (remote && !t.rec) { const c = h('canvas'); t.rec = new Receiver(c, () => quiet(host('restart', t.id)), draw); fill(t.media, c); }
  else if (!remote && t.rec) { t.rec.close(); t.rec = null; fill(t.media); }
  return !!own || !!(t.rec && t.rec.shown);
}

function draw() {
  if (!C) return;
  const keep = new Set();
  for (const p of C.people) {
    const t = tile(p.id, p), picture = show(t, p.me && out.c, !p.me && p.camera); keep.add(p.id);
    t.el.classList.toggle('talking', p.talking); t.el.classList.toggle('empty', !picture);
    if (t.face !== p.name + p.pic + picture + p.camera) { t.face = p.name + p.pic + picture + p.camera; fill(t.mid, picture ? null : [avatar(p.id, p.name, p.pic, 84), p.camera && !p.me && h('small', null, 'Camera is starting…')]); }
    fill(t.label, p.muted && icon('micoff', 14), h('span', null, p.me ? p.name + ' (you)' : p.name));
    if (!p.screen && !(p.me && out.s)) continue;
    const s = tile('s' + p.id, p), seen = show(s, p.me && out.s, p.watching); keep.add(s.id);
    s.el.classList.toggle('empty', !seen);
    const state = seen ? 'on' : p.watching ? 'wait' : 'ask';
    if (s.face !== state) {
      s.face = state;
      fill(s.mid, state === 'ask' ? [icon('screen', 40), h('b', null, p.name + ' is sharing their screen'), btn('Watch', e => { e.stopPropagation(); focused = s.id; quiet(host('watch', p.id)); }, 'primary')] : state === 'wait' ? [icon('screen', 40), h('small', null, 'Opening the screen…')] : null);
    }
    fill(s.label, icon('screen', 14), h('span', null, p.me ? 'Your screen' + (p.live ? '' : ', starting…') : p.name + '’s screen'),
      p.watching && h('button.tstop', { type: 'button', onclick: e => { e.stopPropagation(); quiet(host('unwatch', p.id)); } }, 'Stop watching'));
  }
  for (const id of [...tiles.keys()]) if (!keep.has(id)) drop(id);
  fill(headEl, h('i.st.' + (C.connected ? 'online' : 'idle')), h('b.name', null, C.title), h('small', null, C.state + (C.connected && C.ping >= 0 ? ', ' + C.ping + ' ms' : '')), h('span.grow'),
    C.code && h('span.lockline', { title: 'End-to-end encrypted, video too. If everyone in the call sees the same code, nobody is listening in.\n' + C.code }, icon('lock', 13), 'Encrypted'));
  const b = (name, label, fn, on, cls) => h('button.cb' + (cls ? '.' + cls : ''), { type: 'button', title: label, 'aria-label': label, 'aria-pressed': on === undefined ? null : String(!!on), onclick: fn, id: 'b-' + name.replace('off', '') }, icon(name, 22));
  const at = document.activeElement && document.activeElement.id;
  fill(bar, b(C.muted ? 'micoff' : 'mic', C.muted ? 'Unmute' : 'Mute', () => host('mute'), C.muted, 'red'), b(C.deaf ? 'deaf' : 'phones', C.deaf ? 'Undeafen' : 'Deafen', () => host('deafen'), C.deaf, 'red'),
    h('span.pair', null, b('cam', out.c ? 'Turn the camera off' : 'Turn the camera on', () => toggleCamera(), out.c), h('button.pick', { type: 'button', title: 'Choose a camera', 'aria-label': 'Choose a camera', onclick: cameraMenu }, icon('down', 14))),
    b('screen', out.s ? 'Stop sharing' : 'Share a screen or window', () => toggleScreen(), out.s), b('phone', 'Hang up', () => host('hangup'), undefined, 'hang'));
  const again = at && document.getElementById(at); if (again) again.focus();
  layout();
}

// The biggest 16:9 tiles that fit, or one big and the rest in a strip.
function layout() {
  if (focused && !tiles.has(focused)) focused = null;
  const n = tiles.size, gap = 8, W = stage.clientWidth - gap * 2, H = stage.clientHeight - gap * 2;
  stage.classList.toggle('focused', !!focused);
  for (const t of tiles.values()) t.el.classList.toggle('big', t.id === focused);
  if (focused || !n) return;
  let best = 0;
  for (let cols = 1; cols <= n; cols++) { const rows = Math.ceil(n / cols), w = Math.min((W - gap * (cols - 1)) / cols, (H - gap * (rows - 1)) / rows * 16 / 9); best = Math.max(best, w); }
  stage.style.setProperty('--w', Math.floor(Math.max(best, 120)) + 'px');
}
addEventListener('resize', layout);

function picture(d) {
  const a = d.indexOf('|', 2), b = d.indexOf('|', a + 1), c = d.indexOf('|', b + 1), t = tiles.get(d.slice(2, a));
  if (t && t.rec) t.rec.picture(d.slice(a + 1, b) === '1', +d.slice(b + 1, c), fromBase64(d.slice(c + 1)));
}

function paint(dark) { document.documentElement.dataset.theme = dark ? 'dark' : 'light'; }
on('theme', paint);
on('call', v => {
  const old = C; C = v; if (!v) return;
  // Discord or the other window ended ours: let go of the camera or screen too.
  if (old && old.camera && !v.camera && out.c) stop('c');
  if (old && old.sharing && !v.sharing && out.s) stop('s');
  draw();
});
addEventListener('error', e => host('log', e.message + ' ' + (e.error && e.error.stack || '')).catch(() => { }));
addEventListener('unhandledrejection', e => { host('log', String(e.reason && e.reason.stack || e.reason)).catch(() => { }); });
bridge.listen(d => d.startsWith('p|') ? picture(d) : receive(d));
host('ready').then(paint);
