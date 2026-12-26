'use strict';
// Unread messages, mentions and notifications: one panel over the chats.

let inbox = null;   // the open panel: { layer, tab, body, bar, sum }
const INBOX = [['unread', 'Unread'], ['mentions', 'Mentions'], ['alerts', 'Notifications']];
const unreadNow = () => S.order.map(k => (S.accounts.get(k) || {}).unread || 0).join();

function openInbox(tab, key) {
  if (key && key !== S.cur) switchTo(key);
  if (inbox && inbox.layer.isConnected) return showInbox(tab);
  const bar = h('div.tabs'), body = h('div.inbox');
  inbox = { bar, body, tab, layer: dialog('Inbox', h('div', null, bar, body), [], { wide: true, onclose: () => { inbox = null; } }) };
  showInbox(tab);
}
function showInbox(tab) {
  inbox.tab = tab;
  fill(inbox.bar, INBOX.map(([id, name]) => h('button.tab', { type: 'button', 'aria-pressed': String(id === tab), onclick: () => showInbox(id) }, name)));
  fill(inbox.body, h('p.empty', null, 'Loading…'));
  loadInbox();
}
async function loadInbox(more) {
  const box = inbox, tab = box.tab, a = acc(); if (!a) return;
  const mine = () => inbox === box && box.tab === tab;
  try {
    if (tab === 'unread') {
      box.sum = unreadNow();
      const list = await host('unread'); if (mine()) drawUnread(list);
    } else if (tab === 'mentions') {
      const r = await host('mentions', a.key, more || null); if (mine()) drawMentions(a, r, !!more);
    } else {
      const list = await host('alerts', a.key); if (mine()) drawAlerts(a, list);
    }
  } catch (e) { if (mine()) fill(box.body, h('p.empty', { role: 'alert' }, e.message)); }
}
function goFromInbox(key, channel, at) { inbox.layer.close(); openChat(key, channel, false, at); }

function drawUnread(list) {
  if (!list.length) return fill(inbox.body, h('p.empty', null, 'Nothing unread.'));
  const many = new Set(list.map(u => u.key)).size > 1, rows = [];
  let last = null;
  for (const u of list) {
    const a = S.accounts.get(u.key);
    if (many && u.key !== last) rows.push(h('div.sec', null, h('span', null, a && a.ready ? person(a, a.me).name : 'Account')));
    last = u.key;
    rows.push(h('article.inrow', null, h('div.top', null, h('b.name', null, u.title), h('span.badge.hot', null, u.count), h('span.grow'), h('time', null, u.when)), h('small', null, u.kind),
      u.problem ? h('p.dim', null, u.problem) : (u.lines || []).map(t => h('p.inline', null, t)),
      h('div.acts', null, u.canOpen && btn('Open', () => goFromInbox(u.key, u.id), 'primary'), btn('Mark as read', () => say('readUnread', u.key, u.id).then(() => loadInbox())))));
  }
  const all = btn('Mark all as read', async () => {
    all.disabled = true; all.textContent = 'Marking…';
    // Discord takes about one read marker a second.
    for (const u of list) { await quiet(host('readUnread', u.key, u.id)); await new Promise(ok => setTimeout(ok, 1100)); }
    if (inbox && inbox.tab === 'unread') loadInbox();
  });
  fill(inbox.body, h('div.inhead', null, h('span.dim', null, plural(list.length, 'chat')), all), rows);
}
function drawMentions(a, r, more) {
  const old = $('.moreb', inbox.body); if (old) old.remove();
  if (!more) fill(inbox.body, !r.list.length && h('p.empty', null, 'No mentions. Nice and quiet.'));
  add(inbox.body, r.list.map(m => h('article.inrow', null, h('div.top', null, avatar(m.by, m.name, m.pic, 28), h('b.name', null, m.name), h('small.where', null, m.where), h('span.grow'), h('time', null, shortTime(timeOf(m.id)))), textOf(m),
    m.files.length ? h('small', null, plural(m.files.length, 'file')) : null, m.canOpen && h('div.acts', null, btn('Open chat', () => goFromInbox(a.key, m.channel, m.id))))));
  if (r.more) add(inbox.body, [btn('Show older mentions', () => loadInbox(r.list[r.list.length - 1].id), 'link.moreb')]);
}
const ALERT = { Mention: 'Mention', FriendRequest: 'Friend request', FriendAccepted: 'New friend', SignIn: 'Online', Followed: 'Followed', Unfriended: 'Unfriended', Call: 'Call', Message: 'Message' };
function drawAlerts(a, list) {
  if (!list.length) return fill(inbox.body, h('p.empty', null, 'Nothing yet. Alerts Buzzcord shows you are listed here.'));
  fill(inbox.body, h('div.inhead', null, h('span.dim', null, plural(list.length, 'alert') + ', newest first'), btn('Clear', async () => { if (await confirmBox('Clear the notification history?', 'Your messages aren’t touched.', 'Clear', true)) { await say('clearAlerts', a.key); if (inbox) loadInbox(); } })),
    list.map(n => h('article.inrow' + (n.fresh ? '.fresh' : ''), null, h('div.top', null, h('span.tag' + (n.kind === 'Unfriended' ? '.bad' : ''), null, ALERT[n.kind] || n.kind), h('b.name', null, n.title), h('span.grow'), h('time', null, shortTime(n.time))), n.text && h('p.inline', null, n.text),
      (n.channel || n.user) && h('div.acts', null, n.channel ? btn('Open chat', () => goFromInbox(a.key, n.channel)) : btn('Profile', () => { inbox.layer.close(); showPerson(a, n.user); })))));
}

on('inbox', o => openInbox(o.tab, o.key));
on('state', a => {
  if (!inbox) return;
  if (inbox.tab === 'unread' && inbox.sum !== unreadNow()) loadInbox();
  else if (inbox.tab === 'alerts' && a.key === S.cur && a.alerts) loadInbox();
});
