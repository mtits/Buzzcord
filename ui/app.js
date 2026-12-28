'use strict';
// Puts the pieces together: what the host sends, the keyboard, and the start.

on('accounts', keys => {
  S.order = keys; S.starting = false;
  for (const k of [...S.accounts.keys()]) if (!keys.includes(k)) S.accounts.delete(k);
  for (const k of keys) if (!S.accounts.has(k)) S.accounts.set(k, { key: k, ready: false });
  if (CV && !keys.includes(CV.a)) closeChat();
  if (!keys.includes(S.cur)) { S.cur = keys[0] || null; UI.rows.clear(); tellCurrent(); }
  drawRail(); drawSide(); if (!CV) drawChat();
});
on('state', a => {
  if (!S.accounts.has(a.key)) return;
  S.accounts.set(a.key, a); redrawRail();
  if (a.key !== S.cur) return;
  redrawSide(); drawHead(); refreshPerson();
  if (CV) CV.see();
});
on('account', switchTo);
on('open', o => openChat(o.key, o.channel));
on('call', v => { S.call = v; drawCall(); redrawSide(); drawHead(); });
on('settings', s => { S.settings = s; drawSide(); if (settingsOpen && settingsOpen.isConnected) settingsOpen.refresh(); });
on('theme', paint);
on('typing', t => {
  const k = t.key + t.channel, list = (UI.typing.get(k) || []).filter(x => x.user !== t.user);
  list.push({ user: t.user, name: t.name, until: Date.now() + 10000 }); UI.typing.set(k, list);
  redrawSide(); drawHead(); setTimeout(() => { redrawSide(); drawHead(); }, 10100);
});
on('stoptyping', t => { const k = t.key + t.channel, list = UI.typing.get(k); if (list) { UI.typing.set(k, list.filter(x => x.user !== t.user)); redrawSide(); drawHead(); } });

function paint(dark) { document.documentElement.dataset.theme = dark ? 'dark' : 'light'; }

addEventListener('keydown', e => {
  if ($('.layer')) return;
  const k = e.key.toLowerCase();
  // On the Mac the letters are the menu bar's, with Command; Control+K and the like edit text there.
  if (e.ctrlKey && !e.altKey && !(MAC && /^[a-z]$/.test(k))) {
    if (k === 'k') searchFor(''); else if (k === 'f') CV ? searchChat() : searchFor(''); else if (k === 'n') addFriend(''); else if (k === 'm') openInbox('mentions'); else if (k === 'u' && e.shiftKey) openInbox('unread');
    else if (/^[1-9]$/.test(k) && S.order[k - 1]) switchTo(S.order[k - 1]);
    else if (k === 'tab') nextChat(e.shiftKey ? -1 : 1);
    else return;
    e.preventDefault();
  } else if (e.key === 'Escape' && CV && !menuOpen) { if (!info.hidden && innerWidth <= 1200) hideInfo(); else closeChat(); }
});
// Ctrl+Tab walks the chats as the list shows them.
function nextChat(step) {
  const all = [...listBox.querySelectorAll('button.row[data-id],button.chrow[data-id]')].filter(r => !/^[gp]/.test(r.dataset.id)), i = all.findIndex(r => r.classList.contains('on')), n = all[(i + step + all.length) % all.length];
  if (n) n.click();
}
// The Mac's menu bar, for what only the page can do.
const ACTS = {
  add: () => addFriend(''), jump: () => searchFor(''), find: () => CV ? searchChat() : searchFor(''), search: () => searchChat(), info: () => toggleInfo(),
  older: () => { if (CV) CV.scroller.scrollTop = 0; }, next: () => nextChat(1), previous: () => nextChat(-1),
  voice: () => settingsDialog('General'), hotkey: () => hotkeyDialog(), arrange: () => arrangeDialog(), presence: () => presenceDialog(),
  status: () => ready() && customStatus(acc()), blocked: () => ready() && blockedDialog(acc()), me: () => ready() && showPerson(acc(), acc().me)
};
const ready = () => acc() && acc().ready;
on('act', name => { if (!$('.layer')) ACTS[name](); });
addEventListener('error', e => host('log', e.message + ' ' + (e.error && e.error.stack || '')).catch(() => { }));
addEventListener('unhandledrejection', e => { if (e.reason && e.reason.stack && !/^Error: /.test(e.reason.stack)) host('log', e.reason.stack).catch(() => { }); });

(async () => {
  bridge.listen(receive); buildSide(); drawChat();
  const r = await host('ready'); S.settings = r.settings; S.starting = !!r.starting; if (S.starting) drawChat(); paint(r.dark); drawRail(); drawSide(); searchBox.blur();
})();
