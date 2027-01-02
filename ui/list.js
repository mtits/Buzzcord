'use strict';
// Left side: the accounts, then everything you can talk in as one list. A server is one row; it
// opens in the same column into its channels, so there is never a second rail of icons to learn.

const UI = { query: '', found: null, server: new Map(), rows: new Map(), all: new Set(), typing: new Map() };

// ---- Accounts ----

function drawRail() {
  if (dragging) return;
  fill($('#rail'), S.order.map(key => {
    const a = S.accounts.get(key), me = a && a.ready && person(a, a.me), name = me ? me.name : 'Signing in…';
    return h('button.acc' + (key === S.cur ? '.on' : ''), {
      type: 'button', title: name + (a && a.unread ? ', ' + a.unread + ' unread' : ''), 'aria-label': 'Account ' + name, 'aria-current': key === S.cur ? 'true' : null,
      'data-key': key, onpointerdown: dragAccount, ondragstart: e => e.preventDefault(), onclick: () => switchTo(key), oncontextmenu: e => { switchTo(key); accountMenu(e, a); }
    }, me ? avatar(a.me, name, me.pic, 42) : h('span.av', { style: 'width:42px;height:42px;background:var(--dim)' }, '…'), me && dot(a.shown), a && a.unread ? h('span.badge.hot', null, a.unread > 99 ? '99+' : a.unread) : null);
  }), h('button.acc.add', { type: 'button', title: 'Add another account', 'aria-label': 'Add another account', onclick: () => signInDialog(), oncontextmenu: e => MAC ? null : showMenu(e, [['Reveal Accounts', revealAccounts]]) }, icon('plus')),
    h('span.grow'), h('button.acc.add', { type: 'button', title: 'Settings', 'aria-label': 'Settings', onclick: () => settingsDialog() }, icon('gear')));
}
const redrawRail = throttled(drawRail);

// Drag an account up or down to reorder them. The others move out of its way as it passes.
let dragging = null;
function dragAccount(e) {
  if (e.button || S.order.length < 2) return;
  const me = e.currentTarget, from = e.clientY, before = S.order.join();
  const move = ev => {
    if (!dragging && Math.abs(ev.clientY - from) < 6) return;
    dragging = me; me.classList.add('drag');
    for (let near; (near = me.previousElementSibling) && ev.clientY < middle(near);) me.after(near);
    for (let near; (near = me.nextElementSibling) && near.dataset.key && ev.clientY > middle(near);) me.before(near);
  };
  const end = ev => {
    removeEventListener('pointermove', move); removeEventListener('pointerup', end); removeEventListener('pointercancel', end); removeEventListener('blur', end);
    if (!dragging) return;
    // The click that ends a drag isn't a click on the account.
    const eat = c => { c.stopPropagation(); c.preventDefault(); }; addEventListener('click', eat, true); setTimeout(() => removeEventListener('click', eat, true));
    dragging = null;
    if (ev.type === 'pointerup') { S.order = [...$('#rail').querySelectorAll('[data-key]')].map(b => b.dataset.key); if (S.order.join() !== before) quiet(say('order', S.cur, ...S.order)); }
    drawRail();
  };
  addEventListener('pointermove', move); addEventListener('pointerup', end); addEventListener('pointercancel', end); addEventListener('blur', end);
}
const middle = e => { const r = e.getBoundingClientRect(); return r.top + r.height / 2; };

function switchTo(key) {
  if (key === S.cur || !S.accounts.has(key)) return;
  S.cur = key; UI.rows.clear(); searchFor('', true); closeChat(); drawRail(); drawSide(); drawChat(); tellCurrent();
}
// The Mac's menu bar works on the account on screen.
const tellCurrent = () => { if (MAC) quiet(host('current', S.cur)); };
function accountMenu(e, a) {
  if (!a || !a.ready) return;
  showMenu(e, [['online', 'idle', 'dnd', 'invisible'].map(s => [STATUS[s], () => say('status', a.key, s), { on: a.status === s }]),
    null, ['Set a status message…', () => customStatus(a)], ['Share my game activity', () => say('shares', a.key, !a.shares), { on: a.shares }], ...(MAC ? [] : (a.playing || []).map(g => ['Hide ' + g.name + ' from others', () => hideGame(g)])), !MAC && ['Hidden games…', hiddenGamesDialog], ['My profile', () => showPerson(a, a.me)], null,
    ['Open saved files', () => host('savedAll', a.key)], ['Blocked users…', () => blockedDialog(a)],
    !MAC && ['Hide this account…', () => hideAccount(a)],
    ['Sign out', async () => { if (await confirmBox('Sign out ' + person(a, a.me).name + '?', 'Buzzcord forgets this account on this ' + (MAC ? 'Mac' : 'PC') + '. Saved files stay.', 'Sign out', true)) host('signOut', a.key); }, { danger: true }]].filter(x => x !== false).flatMap(x => x && Array.isArray(x[0]) ? x : [x]));
}
// Hidden: signed in, but out of sight and silent until Reveal Accounts on the + (Windows so far).
async function hideAccount(a) {
  if (!await confirmBox('Hide ' + person(a, a.me).name + '?', 'It stays signed in, but you won’t see or hear anything from it: no messages, calls or notifications. If you’re in a call on it, you leave the call. To bring it back, right-click the + under your accounts and pick Reveal Accounts.', 'Hide')) return;
  if (UI.query) searchFor('', true);
  hideInfo(); closeChat(); say('hide', a.key);
}
const revealAccounts = () => say('reveal').then(n => { if (!n) toast('No accounts are hidden.'); });
function customStatus(a) {
  const i = h('input', { value: a.custom, maxlength: 128, placeholder: 'What’s on your mind?', 'aria-label': 'Status message' });
  dialog('Status message', i, [a.custom && ['Clear', () => host('custom', a.key, '')], ['Save', () => host('custom', a.key, i.value), 'primary']].filter(Boolean));
}

// ---- Frame ----

const searchBox = h('input', { type: 'search', placeholder: 'Search friends, chats, servers', 'aria-label': 'Search', spellcheck: 'false', title: keys('K') });
const meBox = h('div.mebox'), tabs = h('div.tabs'), listBox = h('div.list', { tabindex: '-1' }), net = h('div.netstate', { role: 'status', hidden: true }), callBox = h('div.callbox', { hidden: true });

function buildSide() {
  fill($('#side'), meBox, h('div.sidehead', null, h('div.search', null, icon('search', 18), searchBox), iconBtn('plus', 'Add a friend', () => addFriend(''))), net, tabs, listBox, downloadBox, callBox);
}
function drawMe(a) {
  const me = person(a, a.me), line = a.game ? a.game : a.custom || 'Set a status message';
  fill(meBox, h('button.mecard', { type: 'button', title: 'Your status', onclick: e => accountMenu(e, a) }, withDot(avatar(a.me, me.name, me.pic, 38), a.shown),
    h('span.mid', null, h('b.name', null, me.name), h('small.line', null, STATUS[a.shown] + (a.shown !== a.status ? ' (idle)' : '') + ', ' + (a.game ? line : line.toLowerCase() === 'set a status message' ? 'set a status message' : line)))),
    a.gameHidden && h('button.tag.bad', { type: 'button', title: 'Friends can’t see your game. Click to see why.', onclick: () => host('hiddenGame', a.key) }, 'Game hidden'),
    h('span.bellwrap', null, iconBtn('bell', a.alerts ? 'Mentions and notifications, ' + a.alerts + ' new' : 'Mentions and notifications (' + keys('M', true) + ')', () => openInbox(a.alerts ? 'alerts' : a.unread ? 'unread' : 'mentions')), a.alerts ? h('span.badge.hot', null, a.alerts > 99 ? '99+' : a.alerts) : null));
}
const callIsIn = (a, id) => S.call && S.call.key === a.key && S.call.channel === id;

// ---- Rows ----

const isTyping = (a, id) => (UI.typing.get(a.key + id) || []).filter(t => t.until > Date.now());
function typingText(a, c) {
  const t = isTyping(a, c.id); if (!t.length) return '';
  return c.kind === 'dm' ? 'typing…' : t.length > 2 ? t.length + ' people are typing…' : t.map(x => x.name).join(' and ') + (t.length > 1 ? ' are' : ' is') + ' typing…';
}
const chatTitle = (a, c) => c.kind === 'dm' && c.user ? person(a, c.user).name : c.name;
function chatPic(a, c, size) {
  if (c.kind === 'dm') { const p = person(a, c.user); return withDot(avatar(c.user, p.name, p.pic, size), p.status); }
  if (c.kind === 'group') {
    if (c.icon) return h('span.avwrap', null, avatar(c.id, c.name, c.icon, size));
    const two = c.users.slice(0, 2), s = Math.round(size * .68);
    return h('span.avwrap.pair', { style: `width:${size}px;height:${size}px` }, two.length ? two.map(u => { const p = person(a, u); return avatar(u, p.name, p.pic, s); }) : avatar(c.id, c.name, null, size));
  }
  return h('span.avwrap', null, h('span.av.chan', { style: `width:${size}px;height:${size}px` }, icon(c.kind === 'voice' ? 'voice' : 'hash', Math.round(size * .5))));
}
function badges(c) {
  const quiet = c.muted ? '.quiet' : '';
  return c.mentions ? h('span.badge.hot', { title: plural(c.mentions, c.kind === 'dm' ? 'new message' : 'mention') }, c.mentions > 99 ? '99+' : c.mentions) : c.unread ? h('span.newdot' + quiet, { title: 'Unread', role: 'img', 'aria-label': 'Unread' }) : null;
}
function chatRow(a, c, where) {
  const typing = typingText(a, c), p = c.kind === 'dm' ? person(a, c.user) : null, people = c.kind === 'group' ? plural(c.users.length + 1, 'person', 'people') : '';
  const line = typing ? h('span.typing', null, typing) : c.preview || (p ? p.line || STATUS[p.status] || '' : c.kind === 'group' ? people : c.topic || '');
  return h('button.row' + (CV && CV.a === a.key && CV.id === c.id ? '.on' : '') + (c.unread ? '.unread' : ''), { type: 'button', 'data-id': c.id, onclick: () => c.kind === 'voice' ? voiceMenu(null, a, c) : openChat(a.key, c.id), oncontextmenu: e => c.kind === 'voice' ? voiceMenu(e, a, c) : chatMenu(e, a, c) },
    chatPic(a, c, 42), h('span.mid', null,
      h('span.top', null, h('span.name', null, chatTitle(a, c)), c.kind === 'channel' && where && h('small.where', null, c.guildName), c.muted && h('span.muted', { title: 'Muted' }, icon('mute', 13)), c.followed && h('span.muted', { title: 'You get a notification for every message' }, icon('bell', 13)),
        c.request && h('span.tag', null, 'Request'), callIsIn(a, c.id) && h('span.tag.good', null, 'In call'), h('span.grow'), c.last && h('time', null, shortTime(timeOf(c.last)))),
      h('span.bot', null, h('span.line' + (p && !typing && !c.preview && p.active ? '.playing' : ''), null, line), badges(c))));
}
const isWatched = (a, id) => (a.watched || []).includes(id);
function friendRow(a, id) {
  const p = person(a, id), dm = a.chats.find(c => c.kind === 'dm' && c.user === id), typing = dm && typingText(a, dm);
  return h('button.row.slim' + (dm && CV && CV.id === dm.id ? '.on' : '') + (dm && dm.unread ? '.unread' : ''), { type: 'button', 'data-id': 'f' + id, onclick: () => openPerson(a, id), oncontextmenu: e => personMenu(e, a, id) },
    withDot(avatar(id, p.name, p.pic, 34), p.status), h('span.mid', null, h('span.top', null, h('span.name', null, p.name), isWatched(a, id) && h('span.muted', { title: 'You’re told when they sign in' }, icon('bell', 13))), h('span.line' + (p.active ? '.playing' : ''), null, typing ? h('span.typing', null, typing) : p.line || STATUS[p.status])), dm && badges(dm));
}
function requestRow(a, id, mine) {
  const p = person(a, id), act = (label, fn, cls) => btn(label, async ev => { ev.target.disabled = true; await say(fn, a.key, id).catch(() => { ev.target.disabled = false; }); }, cls);
  return h('div.row.slim.req', { 'data-id': 'p' + id, oncontextmenu: e => personMenu(e, a, id) }, h('button.plain', { type: 'button', title: 'Profile', onclick: () => showPerson(a, id) }, avatar(id, p.name, p.pic, 34)),
    h('span.mid', null, h('span.name', null, p.name), h('span.line', null, mine ? 'Request sent' : '@' + p.user)), mine ? act('Cancel', 'remove') : [act('Accept', 'accept', 'primary'), act('Ignore', 'remove')]);
}
function serverRow(a, g) {
  return h('button.row.slim' + (g.unread ? '.unread' : ''), { type: 'button', 'data-id': 'g' + g.id, onclick: () => openServer(a, g.id), oncontextmenu: e => showMenu(e, [['Open', () => openServer(a, g.id)], ...serverItems(a, g)]) },
    avatar(g.id, g.name, g.icon, 34, true), h('span.mid', null, h('span.top', null, h('span.name', null, g.name), g.muted && h('span.muted', { title: 'Muted' }, icon('mute', 13))),
      h('span.line', null, g.unread ? plural(g.unread, 'unread channel') : 'Nothing new')), g.mentions ? h('span.badge.hot', { title: plural(g.mentions, 'mention') }, g.mentions) : g.unread ? h('span.newdot' + (g.muted ? '.quiet' : '')) : null, h('span.more', null, icon('back', 14)));
}

const serverItems = (a, g) => [[g.pinned ? 'Unpin from Favorites' : 'Pin to Favorites', () => say('pinServer', a.key, g.id, !g.pinned)], ['Mark server as read', () => say('readGuild', a.key, g.id)]];

// A row is kept until something it shows changes, so scrolling, focus and pictures stay put.
function kept(key, what, make) {
  const sig = JSON.stringify(what), old = UI.rows.get(key);
  if (old && old.sig === sig) return old.e;
  const e = make(); UI.rows.set(key, { sig, e }); return e;
}
const today = () => new Date().getDate();
const keptChat = (a, c, tag, where) => kept(tag + c.id, [c, typingText(a, c), c.kind === 'dm' ? person(a, c.user) : c.kind === 'group' ? c.users.slice(0, 2).map(u => person(a, u).pic) : 0, CV && CV.id === c.id, callIsIn(a, c.id), today()], () => chatRow(a, c, where));
const keptFriend = (a, id, tag) => { const dm = a.chats.find(c => c.kind === 'dm' && c.user === id); return kept(tag + id, [person(a, id), isWatched(a, id), dm && [dm.unread, dm.mentions, dm.muted, typingText(a, dm), CV && CV.id === dm.id]], () => friendRow(a, id)); };

// ---- The list ----

const TABS = [['All', null], ['Chats', ['Favorites', 'Recent', 'Groups']], ['Friends', ['Requests', 'Playing', 'Friends', 'Offline']], ['Servers', ['Servers']]];

function sections(a) {
  const byName = (x, y) => person(a, x).name.localeCompare(person(a, y).name), recent = (x, y) => older(y.last || y.id, x.last || x.id);
  const online = a.friends.filter(f => person(a, f).status !== 'offline').sort(byName), offline = a.friends.filter(f => person(a, f).status === 'offline').sort(byName);
  const chats = (list, tag, where) => list.map(c => () => keptChat(a, c, tag, where)), dms = a.chats.filter(c => c.kind === 'dm').sort(recent), groups = a.chats.filter(c => c.kind === 'group').sort(recent);
  const fresh = list => list.filter(c => c.unread || c.mentions).length;
  const pins = a.pins.map(id => a.chats.find(c => c.id === id)).filter(Boolean), servers = a.pins.map(id => a.guilds.find(g => 'g' + g.id === id)).filter(Boolean), server = tag => g => () => kept(tag + g.id, g, () => serverRow(a, g));
  const playing = online.filter(f => person(a, f).game).sort((x, y) => person(a, x).game.localeCompare(person(a, y).game) || byName(x, y));
  return {
    Favorites: { rows: chats(pins, 'v', true).concat(servers.map(server('w'))), fresh: fresh(pins) + servers.filter(g => g.mentions).length }, Recent: { rows: chats(dms, 'c'), fresh: fresh(dms) }, Groups: { rows: chats(groups, 'c'), fresh: fresh(groups) },
    Playing: { rows: playing.map(f => () => keptFriend(a, f, 'y')) }, Friends: { rows: online.map(f => () => keptFriend(a, f, 'f')), note: online.length + ' of ' + a.friends.length }, Offline: { rows: offline.map(f => () => keptFriend(a, f, 'f')) },
    Servers: { rows: a.guilds.map(server('g')), fresh: a.guilds.filter(g => g.mentions).length },
    Requests: { rows: a.outgoing.map(f => () => kept('p' + f, person(a, f), () => requestRow(a, f, true))) }
  };
}
const closedNow = () => new Set((S.settings.closed || '').split('|').filter(Boolean));
function toggleSection(id) { const c = closedNow(); c.has(id) ? c.delete(id) : c.add(id); quiet(set('closed', [...c].join('|'))); drawSide(); }
const secHead = (id, name, note, closed, fresh) => h('button.sec', { type: 'button', 'aria-expanded': String(!closed), onclick: () => toggleSection(id) }, icon('down', 14), h('span', null, name), h('small', null, note), h('span.grow'), closed && fresh ? h('span.badge.hot', null, fresh) : null);

function drawSide() {
  const a = acc(); if (!a) { fill(tabs); fill(meBox); net.hidden = true; return fill(listBox, S.starting && h('p.empty', null, 'Signing in…')); }   // after signing out of the last one, nothing of it stays
  const paused = a.ready && a.connected && S.settings.paused;
  net.hidden = a.ready && a.connected && !paused;
  if (paused) fill(net, paused + ' ', btn('Resume', () => quiet(host('set', 'pause', '0').then(r => { S.settings = r; drawSide(); })), 'link')); else net.textContent = a.connected ? 'Getting your chats…' : a.conn || 'Connecting…';
  if (!a.ready) { fill(tabs); fill(meBox); return fill(listBox, h('p.empty', null, 'Signing in…')); }
  drawMe(a);
  const server = !UI.query && UI.server.get(a.key), top = listBox.scrollTop, focus = listBox.contains(document.activeElement) && document.activeElement.dataset.id;
  tabs.hidden = !!UI.query || !!server;
  const tab = TABS.find(t => t[0] === S.settings.tab) || TABS[0];
  fill(tabs, TABS.map(t => h('button.tab', { type: 'button', 'aria-pressed': String(t === tab), onclick: () => { quiet(set('tab', t[0])); listBox.scrollTop = 0; drawSide(); } }, t[0], t[0] === 'Friends' && a.incoming.length ? h('span.badge.hot', null, a.incoming.length) : null)));
  const out = UI.query ? results(a) : server ? serverRows(a, server) : [];
  if (!out.length) {
    const all = sections(a), closed = closedNow();
    // Someone waiting for an answer: above every group, and never folded away.
    if (a.incoming.length && (!tab[1] || tab[0] === 'Friends')) out.push(h('div.sec.fixed', null, h('span', null, 'Friend requests'), h('span.badge.hot', null, a.incoming.length)), ...a.incoming.map(f => kept('i' + f, person(a, f), () => requestRow(a, f, false))));
    for (const { id, name } of S.settings.order || []) {
      const s = all[id]; if (!s || !s.rows.length || tab[1] && !tab[1].includes(id)) continue;
      const shut = closed.has(id) && !(tab[1] && tab[1].length === 1), max = UI.all.has(id) ? 1e9 : id === 'Recent' ? 25 : 60;
      if (!(tab[1] && tab[1].length === 1)) out.push(secHead(id, id === 'Requests' ? 'Requests you sent' : name.replace(' (online)', ''), s.note || s.rows.length, shut, s.fresh));
      if (shut) continue;
      for (const r of s.rows.slice(0, max)) out.push(r());
      if (s.rows.length > max) out.push(btn('Show all ' + s.rows.length, () => { UI.all.add(id); drawSide(); }, 'link'));
    }
    if (!out.length) out.push(h('p.empty', null, tab[0] === 'Servers' ? 'You’re not in any servers.' : 'Nothing here yet. Add a friend with the plus button above.'));
  }
  listBox.replaceChildren(...out); listBox.scrollTop = top;
  if (focus) { const r = $(`[data-id="${focus}"]`, listBox); if (r) r.focus({ preventScroll: true }); }
}
const redrawSide = throttled(drawSide, 80);

// ---- One server, opened in the same column ----

// It opens on the channel you last had open there, or the server's first one, so the chat beside
// the list is never from somewhere else. A narrow window has room for one of them: the channels.
async function openServer(a, id) {
  const was = CV;
  UI.server.set(a.key, id); if (UI.query) searchFor('', true);
  listBox.scrollTop = 0; drawSide();
  const start = await host('guild', a.key, id).catch(() => null);
  if (UI.server.get(a.key) !== id || S.cur !== a.key || CV !== was || innerWidth <= 760) return;
  if (start) openChat(a.key, start); else closeChat();
}
function leaveServer(a) { UI.server.delete(a.key); quiet(host('guild', a.key, null)); listBox.scrollTop = 0; drawSide(); }

function serverRows(a, id) {
  const g = a.guilds.find(x => x.id === id); if (!g) { UI.server.delete(a.key); return []; }
  const out = [h('div.srvhead', null, iconBtn('back', 'Back to all chats', () => leaveServer(a)), avatar(g.id, g.name, g.icon, 34, true), h('b.name', null, g.name), h('span.grow'), iconBtn('dots', 'More', e => showMenu(e, serverItems(a, g))))];
  if (!a.guild || a.guild.id !== id) return out.concat(h('p.empty', null, 'Loading…'));
  const closed = closedNow();
  for (const s of a.guild.groups) {
    const key = 'cat' + (s.items[0] && s.items[0].id), shut = s.name && closed.has(key), fresh = s.items.filter(c => c.mentions).length;
    if (s.name) out.push(secHead(key, s.name, '', shut, fresh));
    if (shut) continue;
    for (const c of s.items) out.push(kept('n' + c.id, [c, c.inside && c.inside.map(x => person(a, x.id)), callIsIn(a, c.id) && S.call.people, CV && CV.id === c.id, isTyping(a, c.id).length], () => channelRow(a, c)));
  }
  return out;
}
function channelRow(a, c) {
  const on = CV && CV.a === a.key && CV.id === c.id, here = callIsIn(a, c.id);
  const row = h('button.chrow' + (on ? '.on' : '') + (c.unread ? '.unread' : '') + (c.muted ? '.dimmed' : '') + (here ? '.here' : ''), { type: 'button', 'data-id': c.id, onclick: e => c.kind === 'voice' ? voiceMenu(e, a, c) : openChat(a.key, c.id), oncontextmenu: e => c.kind === 'voice' ? voiceMenu(e, a, c) : chatMenu(e, a, c) },
    icon(c.kind === 'voice' ? 'voice' : 'hash', 17), h('span.name', null, c.name), isTyping(a, c.id).length ? h('span.typing', null, 'typing…') : null, c.followed && h('span.muted', { title: 'You get a notification for every message' }, icon('bell', 13)), c.muted && h('span.muted', { title: 'Muted' }, icon('mute', 13)), h('span.grow'), c.kind === 'voice' ? here ? h('span.tag.good', null, 'You’re in') : null : badges(c));
  if (!c.inside || !c.inside.length) return row;
  const live = here ? new Map(S.call.people.map(p => [p.id, p])) : new Map();
  return h('div', null, row, c.inside.map(v => { const p = person(a, v.id), t = live.get(v.id); return h('button.vperson' + (t && t.talking ? '.talking' : ''), { type: 'button', onclick: () => showPerson(a, v.id, c.guild), oncontextmenu: e => personMenu(e, a, v.id, c.guild) }, avatar(v.id, p.name, p.pic, 24), h('span.name', null, p.name), h('span.grow'), v.live && h('span.tag.bad', null, 'Live'), v.deaf ? h('span.muted', { title: 'Deafened' }, icon('deaf', 14)) : v.muted ? h('span.muted', { title: 'Muted' }, icon('micoff', 14)) : null); }));
}
function voiceMenu(e, a, c) {
  const items = callIsIn(a, c.id) ? [['Leave voice', () => host('hangup'), { danger: true }]] : [['Join voice', () => say('call', a.key, c.id)]];
  if (!e) return items[0][1]();
  showMenu(e, items.concat([['Voice settings…', () => settingsDialog('General')]]));
}

// ---- Search: names on this page at once, channels in every server from the host ----

const norm = s => (s || '').toLowerCase().normalize('NFKD').replace(/[\u0300-\u036f]/g, '');
const matches = (q, ...names) => names.some(n => n && norm(n).includes(norm(q)));
let searchTimer = 0;
searchBox.oninput = () => {
  clearTimeout(searchTimer); UI.query = searchBox.value.trim(); UI.found = null; listBox.scrollTop = 0; drawSide();
  if (UI.query.length > 1) searchTimer = setTimeout(async () => { const q = UI.query, a = acc(), r = await host('find', a.key, q).catch(() => []); if (q === UI.query && a.key === S.cur) { UI.found = r; drawSide(); } }, 150);
};
searchBox.onkeydown = e => {
  if (e.key === 'Escape') { searchFor(''); e.stopPropagation(); }
  if (e.key === 'ArrowDown' || e.key === 'Enter') { const r = $('button.row,button.chrow', listBox); if (r) { e.key === 'Enter' ? r.click() : r.focus(); e.preventDefault(); } }
};
listBox.onkeydown = e => {
  if (e.key !== 'ArrowDown' && e.key !== 'ArrowUp') return;
  const all = [...listBox.querySelectorAll('button.row,button.chrow,.sec')], n = all[all.indexOf(document.activeElement) + (e.key === 'ArrowDown' ? 1 : -1)];
  if (n) n.focus(); else if (e.key === 'ArrowUp') searchBox.focus();
  e.preventDefault();
};
function searchFor(q, still) { searchBox.value = q; UI.query = q; UI.found = null; if (!still) { drawSide(); searchBox.focus(); } }

function results(a) {
  const q = UI.query.replace(/^#/, ''), out = [], sec = (name, rows) => { if (rows.length) out.push(h('div.sec', null, h('span', null, name), h('small', null, rows.length)), ...rows); };
  const dms = a.chats.filter(c => c.kind === 'dm' && matches(q, chatTitle(a, c), person(a, c.user).user)), have = new Set(dms.map(c => c.user)), chats = dms.concat(a.chats.filter(c => c.kind === 'group' && matches(q, c.name))).sort((x, y) => older(y.last, x.last));
  sec('Chats', chats.slice(0, 40).map(c => chatRow(a, c)));
  sec('Friends', a.friends.filter(f => !have.has(f) && matches(q, person(a, f).name, person(a, f).user)).slice(0, 40).map(f => friendRow(a, f)));
  sec('Servers', a.guilds.filter(g => matches(q, g.name)).slice(0, 20).map(g => serverRow(a, g)));
  sec('Channels', (UI.found || []).map(c => chatRow(a, c, true)));
  if (!/\s/.test(q)) out.push(h('button.row.slim', { type: 'button', onclick: () => addFriend(q) }, h('span.av.chan', { style: 'width:34px;height:34px' }, icon('plus', 18)), h('span.mid', null, h('span.name', null, 'Add “' + q + '” as a friend'), h('span.line', null, 'By their Discord username'))));
  return out.length ? out : [h('p.empty', null, 'Nothing found for “' + UI.query + '”.')];
}
function addFriend(name) {
  const i = h('input', { value: name, 'aria-label': 'Discord username', spellcheck: 'false', placeholder: 'username' });
  dialog('Add a friend', field('Their Discord username', i, 'The username, not the display name.'), [['Cancel'], ['Send request', async () => { if (!i.value.trim()) return false; await host('add', acc().key, i.value.trim()); toast('Friend request sent to ' + i.value.trim() + '.'); if (UI.query) searchFor(''); }, 'primary']]);
}

// ---- Right-click ----

function chatMenu(e, a, c) {
  if (c.kind === 'dm' && c.user) return personMenu(e, a, c.user, null, c);
  showMenu(e, chatItems(a, c));
}
const chatItems = (a, c) => [['Open', () => openChat(a.key, c.id)], (c.unread || c.mentions) && ['Mark as read', () => say('read', a.key, c.id)],
  [c.pinned ? 'Unpin from Favorites' : 'Pin to Favorites', () => say('pin', a.key, c.id, !c.pinned)], c.kind !== 'dm' && ['Notify me about every message', () => say('follow', a.key, c.id, !c.followed), { on: c.followed }],
  c.kind === 'channel' ? null : ['Open saved files', () => host('saved', a.key, c.id)], !MAC && c.kind !== 'channel' && ['Download whole chat…', () => downloadDialog(a, c)]].filter(x => x);
function personMenu(e, a, id, guild, c) {
  c = c || a.chats.find(x => x.kind === 'dm' && x.user === id);
  const rel = a.friends.includes(id) ? 1 : a.blocked.includes(id) ? 2 : a.incoming.includes(id) ? 3 : a.outgoing.includes(id) ? 4 : 0, me = id === a.me, t = callIsIn(a, S.call && S.call.channel) && S.call.people.find(p => p.id === id);
  const block = async () => { if (await confirmBox('Block ' + person(a, id).name + '?', 'They won’t be able to message or call you, and their messages in servers and groups are folded away. If you’re friends, this also removes them as a friend. They aren’t told.', 'Block', true)) say('block', a.key, id); };
  showMenu(e, [...(c ? chatItems(a, c) : me ? [] : [['Message', () => openPerson(a, id)]]), ['Profile', () => showPerson(a, id, guild)], ['Full picture', () => say('picture', a.key, id)], ['Saved pictures', () => host('pictures', a.key, id)], ['Copy username', () => copy(person(a, id).user)],
    t && !me && h('label.mi', null, h('span', null, 'Volume'), h('input', { type: 'range', min: '0', max: '200', value: t.volume, oninput: ev => host('volume', id, ev.target.value) })),
    ...(me ? [] : [null, rel === 0 && ['Add friend', () => say('accept', a.key, id).then(() => toast('Friend request sent.'))], rel === 3 && ['Accept friend request', () => say('accept', a.key, id)], rel === 4 && ['Cancel friend request', () => say('remove', a.key, id)],
      c && !c.pinned && ['Remove from Recent', () => { if (CV && CV.id === c.id) closeChat(); say('closeDm', a.key, c.id); }],
      rel === 1 && a.watched && ['Tell me when they sign in', () => say('watch', a.key, id, !isWatched(a, id)), { on: isWatched(a, id) }],
      rel === 1 && ['Remove friend', async () => { if (await confirmBox('Remove ' + person(a, id).name + '?', 'They won’t be told, and you can add them again later.', 'Remove friend', true)) say('remove', a.key, id); }, { danger: true }],
      rel === 2 ? ['Unblock', () => say('unblock', a.key, id)] : ['Block…', block, { danger: true }]])].filter(x => x !== false && x !== undefined));
}
async function openPerson(a, id) {
  const c = a.chats.find(x => x.kind === 'dm' && x.user === id);
  if (c) return openChat(a.key, c.id);
  try { openChat(a.key, (await host('dm', a.key, id)).id); } catch (e) { toast(e.message); }
}

// ---- Whole chats being downloaded, under the list ----

async function downloadDialog(a, c) {
  const have = await say('downloaded', a.key, c.id).catch(() => null); if (have === null) return;
  const go = () => host('download', a.key, c.id);
  if (have) return dialog('Download whole chat', h('p', null, 'You’ve downloaded this chat before. Buzzcord can add what’s new since then.'), [['Open it', () => host('downloadOpen', a.key, c.id)], ['Get what’s new', go, 'primary']]);
  dialog('Download whole chat', [h('p', null, 'Saves every message, picture, video and file in ' + chatTitle(a, c) + ', back to the first one, with a page you can read without the internet.'),
    h('p.dim.gap', null, 'It goes slowly on purpose, so a long chat can take hours and a lot of disk space. You can keep using Buzzcord, and it goes on after a restart.'),
    h('p.dim.gap', null, 'Discord doesn’t allow apps like Buzzcord, and downloading a lot is easier to notice than normal use.')], [['Cancel'], ['Download', go, 'primary']]);
}
const downloadBox = h('div.downloads', { hidden: true });
on('downloads', list => {
  downloadBox.hidden = !list.length;
  fill(downloadBox, list.map(d => h('div.download', null, icon('save', 18), h('span.mid', null, h('b.name', null, d.title), h('small', { title: d.text }, d.text)),
    d.done && btn('Open', () => host('downloadOpen', d.key, d.id), 'link'), !d.active && !d.done && btn('Continue', () => say('download', d.key, d.id), 'link'),
    iconBtn('close', d.active ? 'Stop downloading ' + d.title : 'Put away', () => say(d.active ? 'downloadStop' : 'downloadHide', d.key, d.id)))));
});

// ---- The call, under the list ----

function drawCall() {
  const v = S.call; callBox.hidden = !v; if (!v) return;
  const b = (name, label, fn, on, cls = '') => { const e = iconBtn(name, label, () => host(fn), cls); if (on !== undefined) e.setAttribute('aria-pressed', String(on)); return e; };
  const video = (name, label, what, on) => { const e = iconBtn(name, label, () => quiet(say('video', what)), 'on'); e.setAttribute('aria-pressed', String(on)); return e; };
  const others = v.people.filter(p => !p.me), sharer = others.find(p => p.screen), cams = others.filter(p => p.camera);
  const seen = sharer ? sharer.name + ' is sharing their screen' : cams.length === 1 ? cams[0].name + '’s camera is on' : cams.length ? cams.length + ' cameras are on' : null;
  fill(callBox, h('button.calltitle', { type: 'button', title: 'Open the chat', onclick: () => openChat(v.key, v.channel, true) }, h('i.st.' + (v.connected ? 'online' : 'idle')), h('span.mid', null, h('b.name', null, v.title), h('small.line', null, v.state + (v.connected && v.ping >= 0 ? ', ' + v.ping + ' ms' : '')))),
    h('div.callpeople', null, v.people.slice(0, 8).map(p => h('span.cp' + (p.talking ? '.talking' : ''), { title: p.name + (p.muted ? ', muted' : p.talking ? ', talking' : '') }, avatar(p.id, p.name, p.pic, 30), p.muted && h('i', null, icon('micoff', 11)))), v.people.length > 8 ? h('small', null, '+' + (v.people.length - 8)) : null),
    h('div.callbtns', null, b(v.muted ? 'micoff' : 'mic', v.muted ? 'Unmute' : 'Mute', 'mute', v.muted), b(v.deaf ? 'deaf' : 'phones', v.deaf ? 'Undeafen' : 'Deafen', 'deafen', v.deaf), video('cam', v.camera ? 'Turn the camera off' : 'Turn the camera on', 'camera', v.camera), video('screen', v.sharing ? 'Stop sharing' : 'Share a screen or window', 'screen', v.sharing), b('phone', 'Hang up', 'hangup', undefined, 'hang')),
    seen && h('button.watchline', { type: 'button', onclick: () => say('video', sharer ? 'watch' : null, sharer ? sharer.id : null) }, icon(sharer ? 'screen' : 'cam', 16), h('span.grow', null, seen), 'Watch'),
    v.code && h('small.lockline', { title: 'End-to-end encrypted. If everyone in the call sees the same code, nobody is listening in.' }, icon('lock', 13), h('span', null, v.code)));
}
