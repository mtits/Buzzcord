'use strict';
// What the classic layout keeps in windows of its own, as parts of this one: audio, the shortcut,
// signing in, donating, blocked people, my games, and Buzzcord's own questions. The host's side is
// ModernWindows.cs on Windows and ModernWindows.swift on the Mac.

// ---- Settings > General > Audio ----

const mic = { on: false, show: null };
function stopMic() { if (mic.on) { mic.on = false; quiet(host('micTest', false)); } mic.show = null; }
on('mic', db => { if (db === null) mic.on = false; if (mic.show) mic.show(db); });

function audioBox() {
  const box = h('div.audio', null, h('h3', null, 'Audio'), h('p.dim', null, 'Loading…'));
  host('audio').then(a => { if (box.isConnected) drawAudio(box, a); }).catch(e => fill(box, h('h3', null, 'Audio'), h('p.err', null, e.message)));
  return box;
}
function drawAudio(box, a) {
  const save = (k, v) => say('setAudio', k, String(v)).then(r => { a = r; return r; });
  // Windows knows a device by its name, the Mac by an id beside the name.
  const devices = (label, key, list, now) => {
    const all = list.map(d => d.id ? d : { id: d, name: d }), e = h('select', { onchange: () => quiet(save(key, e.value)) }, h('option', { value: '' }, a[key + 'Default'] || 'Windows default'), all.map(d => h('option', { value: d.id }, d.name)), now && !all.some(d => d.id === now) && h('option', { value: now }, (a[key + 'Name'] || now) + ' (not connected)'));
    e.value = now || ''; return field(label, e);
  };
  const slider = (label, key, min, max, unit) => {
    const now = h('span.dim'), e = h('input', { type: 'range', min: String(min), max: String(max), value: String(a[key]), 'aria-label': label, oninput: () => { now.textContent = e.value + unit; place(); }, onchange: () => quiet(save(key, e.value)) });
    now.textContent = e.value + unit; return { e, row: h('label.field', null, h('span.between', null, h('span', null, label), now), e) };
  };
  const level = h('i'), mark = h('b'), meter = h('div.meter', { hidden: true, role: 'img', 'aria-label': 'Microphone level' }, level, mark), said = h('small', { hidden: true });
  const place = () => { mark.style.left = (Number(sens.e.value) + 80) / .8 + '%'; mark.hidden = ptt; };
  const sens = slider('Sensitivity', 'sensitivity', -80, 0, ' dB'), gain = slider('Mic volume', 'gain', 0, 200, '%');
  let ptt = a.ptt;
  const mode = v => { ptt = v; for (const b of modes.children) b.setAttribute('aria-pressed', String((b.dataset.v === '1') === v)); sens.row.hidden = v; keyRow.hidden = !v; place(); };
  const modes = h('div.seg', { role: 'group', 'aria-label': 'When to send my voice' }, [['Voice activity', '0'], ['Push to talk', '1']].map(([n, v]) => h('button', { type: 'button', 'data-v': v, onclick: () => { mode(v === '1'); quiet(save('ptt', v)); } }, n)));
  // The Mac can only watch for the keys that are held with others, so there it's a choice of those.
  const keyBtn = a.keys ? h('select', { 'aria-label': 'Key to hold while talking', onchange: () => quiet(save('key', keyBtn.value)) }, a.keys.map(([v, n]) => h('option', { value: v, selected: v === a.key }, n))) : btn(a.keyName, () => catchKey(keyBtn, e => save('key', e.keyCode || { 3: 5, 4: 6 }[e.button]).then(r => { keyBtn.textContent = r.keyName; }))), keyRow = h('div.between', null, h('span', null, 'Key to hold while talking'), keyBtn);
  const test = btn('Test my mic', () => mic.on ? off() : host('micTest', true).then(() => { mic.on = true; test.textContent = 'Stop the test'; meter.hidden = said.hidden = false; }, e => toast(e.message)));
  const off = () => { stopMic(); mic.show = show; show(null); };
  const show = db => {
    if (db === null) { test.textContent = 'Test my mic'; meter.hidden = said.hidden = true; return; }
    const open = ptt || db > Number(sens.e.value); level.style.width = Math.max(0, Math.min(100, (db + 80) / .8)) + '%'; meter.classList.toggle('open', open);
    said.textContent = ptt ? 'This is your microphone’s level.' : open ? 'Others hear this.' : 'Too quiet to send. Move Sensitivity left if this is your voice.';
  };
  mic.show = show;
  fill(box, h('h3', null, 'Audio'), h('div.two', null, devices('Microphone', 'input', a.inputs, a.input), devices('Speakers or headphones', 'output', a.outputs, a.output)),
    h('div.field', null, h('span', null, 'When to send my voice'), modes), sens.row, keyRow, gain.row, h('div.acts.mictest', null, test, meter), said,
    toggle('Join calls muted', a.joinMuted, v => quiet(save('joinMuted', v ? '1' : '0'))), h('p.dim', null, MAC ? 'Buzzcord cancels echo whenever macOS can do that with your mic and speakers. If others hear themselves, use headphones.' : 'Headphones work best. Buzzcord has no echo cancellation yet.'));
  mode(a.ptt);
}
// The next key (or side mouse button) pressed goes to f. Escape, or a click elsewhere, gives up.
function catchKey(b, f) {
  const old = b.textContent; b.textContent = 'Press a key…'; b.classList.add('primary');
  const done = keep => { removeEventListener('keydown', key, true); removeEventListener('mousedown', mouse, true); removeEventListener('blur', stop); b.classList.remove('primary'); if (keep) b.textContent = old; };
  const stop = () => done(true);
  const take = e => { e.preventDefault(); e.stopPropagation(); if (e.key === 'Escape') return stop(); done(true); Promise.resolve(f(e)).catch(() => { }); };
  const key = e => { if (b.dataset.combo && [16, 17, 18, 91, 92].includes(e.keyCode)) { e.preventDefault(); return; } take(e); };
  const mouse = e => { if (!b.dataset.combo && (e.button === 3 || e.button === 4)) take(e); else stop(); };
  addEventListener('keydown', key, true); addEventListener('mousedown', mouse, true); addEventListener('blur', stop);
}

// ---- The other settings ----

async function hotkeyDialog() {
  let k = await say('hotkey').catch(() => null); if (!k) return;
  const note = h('p.err', { role: 'alert' }), drawn = r => { k = r; pick.textContent = r.text; pick.disabled = !r.on; on.input.checked = r.on; note.textContent = r.problem || ''; }, use = (...x) => say('setHotkey', ...x).then(drawn, () => { });
  // On the Mac the app listens: a page isn't told about keys the menu bar uses.
  const listen = () => { pick.textContent = 'Press the new keys…'; pick.classList.add('primary'); return say('catchHotkey').then(drawn, () => { pick.textContent = k.text; }).then(() => pick.classList.remove('primary')); };
  const pick = btn(k.text, () => MAC ? listen() : catchKey(pick, e => use(true, (e.altKey ? 1 : 0) | (e.ctrlKey ? 2 : 0) | (e.shiftKey ? 4 : 0) | (e.metaKey ? 8 : 0), e.keyCode))), on = toggle('Use a shortcut', k.on, v => use(v));
  pick.dataset.combo = '1'; pick.disabled = !k.on;
  dialog('Keyboard shortcut', [h('p', null, 'Brings Buzzcord forward from any app.'), on, h('div.between', null, h('span', null, 'Shortcut'), pick), h('p.dim', null, 'Click it and press the new keys. It needs ' + (MAC ? 'Command, Option or Control.' : 'Ctrl, Alt or Win.')), note], [['Done', null, 'primary']]);
}
function arrangeDialog() {
  let order = S.settings.order.slice(); const list = h('div');
  const save = () => { draw(); quiet(say('setOrder', ...order.map(o => o.id))); };
  const move = (i, by) => { const [x] = order.splice(i, 1); order.splice(i + by, 0, x); save(); const b = list.children[i + by].querySelectorAll('button')[by < 0 ? 0 : 1]; (b.disabled ? b.parentNode.querySelector('button:not(:disabled)') : b).focus(); };
  const draw = () => fill(list, order.map((o, i) => { const up = iconBtn('down', 'Move ' + o.name + ' up', () => move(i, -1), 'up'), down = iconBtn('down', 'Move ' + o.name + ' down', () => move(i, 1)); up.disabled = !i; down.disabled = i === order.length - 1; return h('div.item', null, h('span', null, o.name), up, down); }));
  draw();
  dialog('Arrange groups', [h('p.dim', null, 'The order of the groups in the list, for every account.'), list], [['Default order', async () => { await host('setOrder'); order = S.settings.order.slice(); setTimeout(() => { order = S.settings.order.slice(); draw(); }, 80); return false; }], ['Done', null, 'primary']]);
}
async function presenceDialog() { const t = await say('presence').catch(() => null); if (t) dialog('Rich presence', h('p.lines', null, t), [['OK', null, 'primary']]); }

let links = null;
const getLinks = async () => links = links || await say('links');
async function donateDialog() {
  const l = await getLinks().catch(() => null); if (!l) return;
  const pic = h('div.qr', { hidden: true }), qr = (name, src, text) => { const b = btn(name, () => {
    const was = b.getAttribute('aria-pressed') === 'true'; for (const x of choices.children) x.setAttribute('aria-pressed', 'false');
    pic.hidden = was; if (was) return; b.setAttribute('aria-pressed', 'true'); fill(pic, src ? h('img', { src, alt: name + ' QR code' }) : null, h('p.dim', null, src ? text : 'The QR code is missing from this copy of Buzzcord.'));
  }); return b; };
  const choices = h('div.choices', null, btn('PayPal (international)', () => host('openUrl', l.paypal)), qr('GCash (Philippines)', l.gcash, 'Scan with GCash, or any bank app that takes InstaPay QR.'), qr('Bank transfer (Philippines)', l.bank, 'Scan with your bank’s app (InstaPay QR).'));
  dialog('Buy me a coffee', [h('p', null, 'Buzzcord is free, with no ads and no tracking. If it made your day a little better, a small tip keeps it going and helps pay for code signing, so ' + (MAC ? 'macOS' : 'Windows') + ' stops warning about it.'), choices, pic]);
}
on('donate', donateDialog);

// ---- Settings > Unfriends: the permanent log ----

function unfriendsBox() {
  const list = h('div', null, h('p.dim', null, 'Loading…'));
  host('unfriends').then(all => {
    const many = new Set(all.map(u => u.account)).size > 1;
    fill(list, all.length ? all.map(u => {
      const a = S.accounts.get(u.key), who = [avatar(u.id, u.name, u.pic, 34), h('span.mid', null, h('b.name', null, u.name + (u.user && u.user !== u.name ? ' (' + u.user + ')' : '')), h('small', null, u.when + (many && u.account ? ' · from ' + u.account : '')))];
      return h('div.item', null, who, u.count > 1 && h('span.tag.bad', { title: 'How often they’ve unfriended you so far' }, u.count + ' times'), u.again && h('span.tag.good', null, 'Friends again'),
        a && a.ready && !u.again && btn('Add back', async e => { const b = e.target; b.disabled = true; try { await host('accept', u.key, u.id); b.textContent = 'Request sent'; } catch (x) { b.disabled = false; toast(x.message); } }));
    }) : h('p.empty', null, 'Nobody has unfriended you.'));
  }).catch(e => fill(list, h('p.err', null, e.message)));
  return h('div', null, h('p.dim', null, 'Everyone who unfriended you, kept for good. Buzzcord also checks at every start for what happened while it was closed.'), list,
    h('p.dim', null, 'Discord doesn’t say who ended a friendship, so someone you removed on another device, or a deleted account, shows up here too.'));
}

function blockedDialog(a) {
  const list = h('div'), draw = () => {
    const now = S.accounts.get(a.key) || a;
    fill(list, now.blocked.length ? now.blocked.map(id => { const p = person(now, id), b = btn('Unblock', async () => { b.disabled = true; try { await host('unblock', a.key, id); b.closest('.item').remove(); if (!list.children.length) none(); } catch (e) { b.disabled = false; toast(e.message); } });
      return h('div.item', null, avatar(id, p.name, p.pic, 34), h('span.mid', null, h('b.name', null, p.name), h('small', null, '@' + p.user)), b); }) : null);
    if (!now.blocked.length) none();
  }, none = () => fill(list, h('p.empty', null, 'You haven’t blocked anyone.'));
  draw(); dialog('Blocked people', [list, h('p.dim', null, 'Unblocking someone doesn’t make you friends again. They aren’t told.')], [['Done', null, 'primary']]);
}

// ---- My games ----

const KINDS = [['favorite_games', 'Favorite'], ['current_games', 'Games in Rotation'], ['played_games', 'Games I Like'], ['want_to_play_games', 'Want to Play']];
async function setGame(a, type, id, name, yes) {
  const title = KINDS.find(k => k[0] === type)[1], wrong = await say('game', a.key, type, id, yes);
  if (wrong) throw new Error(wrong);
  toast(name + (yes ? ' added to ' : ' removed from ') + title + '.'); forgetAbout(a, a.me);
}
const gameItems = (a, id, name) => KINDS.map(([type, title]) => ['Add to my ' + title, () => setGame(a, type, id, name, true).catch(e => toast(e.message))]);
function gameMenu(e, a, g, type) { showMenu(e, [type && ['Remove from ' + KINDS.find(k => k[0] === type)[1], () => setGame(a, type, g.id, g.name, false).catch(x => toast(x.message)), { danger: true }], ...gameItems(a, g.id, g.name).filter((x, i) => KINDS[i][0] !== type), ['Copy name', () => copy(g.name)]].filter(Boolean)); }
function addGame(a, type, title) {
  const q = h('input', { type: 'search', placeholder: 'Search games', 'aria-label': 'Search games', spellcheck: 'false' }), list = h('div.games');
  const l = dialog('Add to ' + title, [q, list]);
  const look = async () => {
    const t = q.value.trim(); if (!t) return fill(list, h('p.empty', null, 'Type a game’s name.'));
    const found = await host('games', t).catch(() => []); if (t !== q.value.trim()) return;
    fill(list, found.length ? found.map(g => h('button.row.slim', { type: 'button', onclick: () => setGame(a, type, g.id, g.name, true).then(() => l.close(), e => toast(e.message)) }, avatar(g.id, g.name, null, 30, true), h('span.mid', null, h('span.name', null, g.name)))) : h('p.empty', null, 'Nothing found.'));
  };
  let t = 0; q.oninput = () => { clearTimeout(t); t = setTimeout(look, 120); }; q.onkeydown = e => { if (e.key === 'Enter') { e.preventDefault(); const b = $('button', list); if (b) b.click(); } }; look();
}

// ---- Games others don't see (Windows so far) ----

const hideGame = g => quiet(say('hideGame', g.id, g.name, true).then(() => toast('Friends won’t see you playing ' + g.name + '.', () => quiet(say('hideGame', g.id, g.name, false)), 'Undo')));
function hiddenGamesDialog() {
  const q = h('input', { type: 'search', placeholder: 'Search for a game to hide', 'aria-label': 'Search for a game to hide', spellcheck: 'false' }), list = h('div.games');
  const row = (g, now) => h('div.row.slim', null, avatar(g.id, g.name, null, 30, true), h('span.mid', null, h('span.name', null, g.name), now && h('small.line', null, now)),
    btn(g.hidden ? 'Share again' : 'Hide', e => { e.currentTarget.disabled = true; say('hideGame', g.id, g.name, !g.hidden).then(all => { q.value = ''; mine(all); }, look); }));
  let all = [];
  const mine = got => { all = got; fill(list, all.length ? all.map(g => row(g, [g.hidden ? 'Hidden' : 'Friends can see it', g.now && 'running now'].filter(Boolean).join(', '))) : h('p.empty', null, 'You aren’t hiding any games.')); };
  const look = async () => {
    const t = q.value.trim(); if (!t) return mine(all);
    const found = await host('games', t).catch(() => []); if (t !== q.value.trim()) return;
    fill(list, found.length ? found.map(g => { const hidden = all.some(x => x.hidden && (x.id === g.id || x.name.toLowerCase() === g.name.toLowerCase())); return row({ ...g, hidden }, hidden && 'Hidden'); }) : h('p.empty', null, 'Nothing found. A game that isn’t on Discord’s list shows here while it runs.'));
  };
  let t = 0; q.oninput = () => { clearTimeout(t); t = setTimeout(look, 120); }; q.onkeydown = e => { if (e.key === 'Enter') e.preventDefault(); };
  dialog('Hidden games', [h('p.dim', null, 'Friends don’t see you playing these, on any of your accounts.'), q, list], [['Done', null, 'primary']]);
  quiet(say('hiddenGames').then(mine));
}

// ---- Adding an account ----

let signing = null;
function signInDialog() {
  if (signing && signing.isConnected) return;
  const pic = h('div.qr.code'), said = h('p.center', { role: 'status' }, 'Getting a code from Discord…'), again = btn('New code', () => start(), 'link'), box = h('div');
  const start = () => { fill(pic); said.className = 'center'; said.textContent = 'Getting a code from Discord…'; quiet(say('signIn', 'qr')); };
  const token = () => {
    quiet(host('signIn', 'cancel')); const i = h('input', { type: 'password', 'aria-label': 'Token', autocomplete: 'off', spellcheck: 'false' });
    const go = btn('Sign in', async () => { go.disabled = true; said.className = 'center'; said.textContent = 'Signing in…'; try { await host('signIn', 'token', i.value); } catch (e) { said.className = 'center err'; said.textContent = e.message; } go.disabled = false; }, 'primary');
    i.onkeydown = e => { if (e.key === 'Enter') { e.preventDefault(); go.click(); } };
    said.textContent = ''; fill(box, field('Your token', i, 'Never paste one someone sent you.'), said, h('div.row-end', null, btn('Use a QR code', qr), go)); i.focus();
  };
  const qr = () => { fill(box, h('p', null, 'On your phone, open Discord, tap your profile picture, then Scan QR Code, and point it at this code.'), pic, said, h('div.between', null, again, btn('Use a token instead', token, 'link'))); start(); };
  signing = dialog('Add an account', box, [], { onclose: () => { signing = null; quiet(host('signIn', 'cancel')); } });
  signing.show = o => {
    if (o.done) return signing.close();
    if (o.qr || o.picture) fill(pic, h('img' + (o.picture ? '.face' : ''), { src: o.qr || o.picture, alt: o.qr ? 'Sign-in QR code' : '' }));
    said.className = 'center' + (o.problem ? ' err' : ''); said.textContent = o.problem || o.text;
  };
  qr();
}
on('signin', o => { if (signing) signing.show(o); });
on('addaccount', signInDialog);

// ---- Buzzcord's own questions and messages ----

on('ask', q => {
  if (document.getElementById('ask' + q.id)) return;
  let yes = false; const l = dialog(q.title, h('p.lines', null, q.text), [q.no && [q.no], [q.yes, () => { yes = true; }, 'primary']].filter(Boolean), { onclose: () => quiet(host('answer', q.id, yes)) });
  l.id = 'ask' + q.id; const b = $('.row-end .primary', l); if (b) b.focus();
});
on('person', p => { switchTo(p.key); if (acc() && acc().ready) showPerson(acc(), p.id); });
