'use strict';
// Right side: who's here, one person, or a message search. Settings are at the end.

const info = $('#info');
let shown = null;     // { kind: 'chat' | 'person' | 'search', ... }

function panel(title, ...body) { fill(info, h('header.chead', null, h('b.grow', null, title), iconBtn('close', 'Close', hideInfo)), h('div.infobody', null, body)); info.hidden = false; }
function hideInfo() { const chat = shown && shown.kind === 'chat'; shown = null; info.hidden = true; if (chat) quiet(set('info', false)); }
function toggleInfo() { if (!info.hidden && shown && shown.kind === 'chat') return hideInfo(); quiet(set('info', true)); showChatInfo(); }
// Remembered from the last chat, but only where there's room beside the messages.
function showInfoIfWanted() { shown = null; info.hidden = true; if (S.settings.info && innerWidth > 1200) showChatInfo(); }

async function showChatInfo() {
  const v = CV; if (!v || !v.c) return;
  if (v.c.kind === 'dm') { shown = { kind: 'chat', person: v.c.user }; return drawPerson(v.acc, v.c.user); }
  shown = { kind: 'chat' }; drawMembers();
  const m = await host('members', v.a, v.id).catch(() => null); if (v === CV && m) { v.members = m; drawMembers(); }
}
function showPerson(a, id, guild) { if (!a) return; shown = { kind: 'person', person: id, guild }; drawPerson(a, id, guild); }

// ---- Members ----

function drawMembers() {
  const v = CV; if (!shown || shown.kind !== 'chat' || shown.person || !v) return;
  const m = v.members, a = v.acc, old = $('.infobody', info), top = old && shown.drawn ? old.scrollTop : 0;
  panel(m ? m.title : 'Members', m ? m.groups.map(g => h('section', null, h('h3', null, g.name), g.people.map(p => h('button.row.slim', { type: 'button', onclick: () => showPerson(a, p.id, v.c.guild), oncontextmenu: e => personMenu(e, a, p.id, v.c.guild) },
    withDot(avatar(p.id, p.name, p.pic, 32), p.status), h('span.mid', null, h('span.name' + (p.color ? '.role' : ''), { style: p.color ? '--c:' + css(p.color) : null }, p.name, p.bot && h('span.tag', null, 'App')), p.line && h('span.line' + (p.active ? '.playing' : ''), null, p.line)))))) : h('p.empty', null, 'Loading…'));
  shown.drawn = true; $('.infobody', info).scrollTop = top;
}
on('members', m => { if (CV) { CV.members = m || CV.members; drawMembers(); } });

// ---- One person ----

let ticking = 0;
async function drawPerson(a, id, guild) {
  const want = shown, p = await host('person', a.key, id).catch(() => null); if (want !== shown || !p) return;
  const act = p.activity, since = h('small'), line = act && act.end > act.start && act.start ? h('i') : null;
  const tick = () => {
    if (!act || !act.start) return;
    const now = Date.now() - act.start; since.textContent = line ? clock(Math.min(now, act.end - act.start) / 1000) + ' of ' + clock((act.end - act.start) / 1000) : 'for ' + clock(now / 1000);
    if (line) line.style.width = Math.min(100, now * 100 / (act.end - act.start)) + '%';
  };
  clearInterval(ticking); tick(); if (act && act.start) ticking = setInterval(tick, 1000);
  const rel = p.relation, here = shown.kind === 'chat', do_ = (fn, done) => async () => { await say(fn, a.key, id).then(() => done && toast(done), () => { }); };
  // Redrawn when their status changes: what was already there stays, and so does your place in it.
  const again = want.rest || MAC && h('div'), top = want.rest ? $('.infobody', info).scrollTop : 0, rest = want.rest = again || h('div.about', null, h('p.dim', null, 'Loading the rest…'));
  if (!again) aboutOf(a, id, guild).then(x => {
    fill(rest, aboutRows(a, id, x));
    if (want !== shown || !x.banner && x.color == null && !x.pronouns) return;
    want.top = x; const c = $('.pcard', info); if (c) dress(c, x);
  });
  const dress = (c, x) => {
    if (x.banner || x.color != null) { c.classList.add('banner'); c.style.setProperty('--c', x.color != null ? css(x.color) : 'var(--accent)'); if (x.banner) c.style.setProperty('--pic', 'url("' + x.banner + '")'); }
    if (x.pronouns) $('.dim', c).append(' · ' + x.pronouns);
  };
  panel(here ? 'Profile' : p.name, h('div.pcard', null, withDot(avatar(id, p.name, p.pic, 96), p.status), h('h2', null, p.name), h('span.dim', null, '@' + p.user), h('span', null, STATUS[p.status], p.line && !p.active ? ', ' + p.line : '')),
    act && h('div.setbox.actcard', null, act.pic ? h('span.art', null, h('img', { src: act.pic, alt: '' }), act.small && h('img.small', { src: act.small, alt: '' })) : null, h('div', null, h('b', null, act.title), act.lines.map(t => h('div', null, t)), since, !MAC && p.app && btn('Add to my games', e => showMenu(e, gameItems(a, p.app, act.title.replace(/^Playing /, ''))), 'link'), line && h('div.progress', null, line))),
    h('div.acts', null, !here && !p.me && btn('Message', () => openPerson(a, id), 'primary'), MAC && btn('Full profile', () => host('profile', a.key, id, guild || null)), rel === 3 && btn('Accept request', do_('accept')), rel === 0 && !p.me && btn('Add friend', do_('accept', 'Friend request sent.')), iconBtn('dots', 'More', e => personMenu(e, a, id, guild))),
    h('dl', null, h('dt', null, 'On Discord since'), h('dd', null, p.since), rel === 1 && [h('dt', null, 'Friends'), h('dd', null, 'Yes')], rel === 2 && [h('dt', null, 'Blocked'), h('dd', null, 'Yes')], rel === 4 && [h('dt', null, 'Friend request'), h('dd', null, 'Sent')]), rest);
  if (want.top) dress($('.pcard', info), want.top);
  if (top) $('.infobody', info).scrollTop = top;
}

// The rest of the profile, asked for once per person every few minutes: Discord counts these.
const abouts = new Map();
// My games changed: ask again, and show it if it's on screen.
function forgetAbout(a, id) { for (const k of [...abouts.keys()]) if (k.startsWith(a.key + ',' + id + ',')) abouts.delete(k); if (shown && shown.person === id && !info.hidden) { shown.rest = null; drawPerson(a, id, shown.guild); } }
function aboutOf(a, id, guild) {
  const k = [a.key, id, guild].join(), old = abouts.get(k);
  if (old && Date.now() - old.at < 3e5) return old.got;
  const got = host('about', a.key, id, guild || null).catch(e => ({ problem: e.message }));
  abouts.set(k, { at: Date.now(), got }); got.then(p => { if (p.problem) abouts.delete(k); });
  return got;
}
function aboutRows(a, id, p) {
  const sec = (name, ...rows) => h('section', null, h('h3', null, name), rows);
  return [p.problem && h('p.dim', null, p.problem),
    p.bio && sec('About me', html(p.bio)),
    p.joined && sec('Member of ' + p.joined.server + ' since', h('span', null, p.joined.since), p.nick && h('span.dim', null, 'As ' + p.nick)),
    (p.boards || []).map(b => sec(b.title, p.mine && b.type && btn('Add a game', () => addGame(a, b.type, b.title), 'link'), b.games.map(g => h('button.pgame', { type: 'button', title: 'Your game lists', onclick: e => gameMenu(e, a, g, p.mine && b.type) }, avatar(g.id, g.name, g.pic, 40, true), h('span.mid', null, h('b', null, g.name), g.tags.length ? h('small', null, g.tags.join(', ')) : null, g.comment && h('small', null, g.comment)))))),
    p.links && p.links.length ? sec('Connections', p.links.map(c => h('div.plink', null, h('span.dim', null, c.type), c.url ? h('a', { href: c.url }, c.name) : h('span', null, c.name), c.verified && h('span.dim', { title: 'Verified' }, icon('check', 14))))) : null,
    p.friends && p.friends.length ? sec(plural(p.friends.length, 'mutual friend'), p.friends.map(f => h('button.row.slim', { type: 'button', onclick: () => showPerson(a, f.id) }, avatar(f.id, f.name, f.pic, 28), h('span.mid', null, h('span.name', null, f.name))))) : null,
    p.servers && p.servers.length ? sec(plural(p.servers.length, 'mutual server'), p.servers.map(g => h('button.row.slim', { type: 'button', onclick: () => openServer(a, g.id) }, avatar(g.id, g.name, g.icon, 28, true), h('span.mid', null, h('span.name', null, g.name), g.nick && h('span.line', null, 'As ' + g.nick))))) : null];
}
// The person's own row changed: status, game or friendship.
function refreshPerson() {
  if (!shown || !shown.person || info.hidden) return;
  const a = acc(), now = JSON.stringify([person(a, shown.person), a.friends.includes(shown.person), a.blocked.includes(shown.person), a.incoming.includes(shown.person), a.outgoing.includes(shown.person)]);
  if (shown.sig && shown.sig !== now) drawPerson(a, shown.person, shown.guild);
  shown.sig = now;
}

// ---- Searching messages ----

function searchChat() {
  const v = CV; if (!v) return; shown = { kind: 'search' };
  const q = h('input', { type: 'search', placeholder: 'Words to look for', 'aria-label': 'Search messages' }), out = h('div'), wide = v.c.kind === 'channel' ? toggle('Search the whole server', false, () => q.value.trim() && go(0)) : null;
  const go = async from => {
    const t = q.value.trim(); if (!t) return;
    if (!from) fill(out, h('p.empty', null, 'Searching…'));
    try {
      const r = await host('search', v.a, v.id, t, !!(wide && wide.input.checked), from); if (!from) fill(out, h('p.dim', null, r.total ? plural(r.total, 'result') : 'Nothing found.'));
      const more = $('.moreb', out); if (more) more.remove();
      add(out, r.hits.map(m => h('button.row.hit', { type: 'button', onclick: () => m.where ? openChat(v.a, m.channel, true, m.id) : v.goTo(m.id) }, avatar(m.by, m.name, m.pic, 32), h('span.mid', null, h('span.top', null, h('span.name', null, m.name), m.where && h('small.where', null, m.where), h('span.grow'), h('time', null, shortTime(timeOf(m.id)))), h('span.hittext', null, m.plain)))));
      if (r.next < r.total && r.hits.length) add(out, [btn('Show more', () => go(r.next), 'link.moreb')]);
    } catch (e) { fill(out, h('p.empty', null, e.message)); }
  };
  q.onkeydown = e => { if (e.key === 'Enter') { e.preventDefault(); go(0); } };
  panel('Search in ' + (v.c.kind === 'channel' ? '#' + v.c.name : chatTitle(v.acc, v.chat)), h('div', null, q, wide, h('small', null, 'Press Enter to search.')), out); q.focus();
}

// ---- Settings ----

// at: the page to open on.
function settingsDialog(at) {
  let s = S.settings;   // kept up to date, so a tab shows what was changed on it when you come back
  const save = (key, v) => quiet(say('set', key, v).then(r => { s = S.settings = r; drawSide(); }));
  const t = (label, key, note) => toggle(label, s[key], on => save(key, on ? '1' : '0'), note), pick = (label, key, items, now) => { const e = h('select', { onchange: () => save(key, e.value) }, items.map(([v, n]) => h('option', { value: v, selected: String(v) === String(now) }, n))); return field(label, e); };
  const pause = v => save('pause', v).then(() => l.refresh()), open = (label, what, own) => btn(label, () => { if (own && !MAC) return own(); if (what !== 'classic') return host('do', what); l.close(); host('do', what); });
  const webLink = (label, which) => btn(label, () => getLinks().then(l => host('openUrl', l[which])).catch(() => { }), 'link');
  const pages = {
    Look: () => [pick('Theme', 'theme', [['system', MAC ? 'Match macOS' : 'Match Windows'], ['light', 'Light'], ['dark', 'Dark']], s.theme), h('h3', null, 'Layout'), h('p', null, 'You’re using the modern layout. The classic one has a small buddy list and a window for each chat. Your accounts and settings stay the same in both.'), h('div.acts', null, open('Switch to the classic layout', 'classic'), open('Arrange groups…', 'arrange', arrangeDialog))],
    Notifications: () => [t('Play sounds', 'Sounds'), 'Banners' in s && t('Show notification banners', 'Banners'), t('Tell me when friends sign in', 'SignInAlerts'), t('Quiet while gaming', 'QuietWhileGaming', 'No pop-ups or sounds while a game runs.'), h('p.dim', null, 'Set your status to Busy to silence everything.'),
      'paused' in s && [h('h3', null, 'Pause alerts'), s.paused ? h('div.acts', null, h('span', null, s.paused), btn('Resume', () => pause('0'))) : h('div.acts', null, [['30 minutes', 30], ['1 hour', 60], ['2 hours', 120], ['Until 8 in the morning', -1]].map(([n, m]) => btn(n, () => pause(m))))],
      'SendTyping' in s && [h('h3', null, 'Privacy'), t('Show others when I’m typing', 'SendTyping')],
      h('h3', null, 'Away'), pick('Show me as away', 'away', s.awayChoices.map(n => [n, n ? 'After ' + n + ' minutes idle' : 'Never']), s.away), t(MAC ? 'Also when the screen locks' : 'Also when Windows is locked', 'awayLocked')],
    Saving: () => [t('Save files from direct messages', 'AutoSaveDMs'), t('Save files from group chats', 'AutoSaveGroups'), t('Save full-size profile pictures', 'AutoSaveAvatars'), t('Keep a text log of direct messages and groups', 'ArchiveChats'), h('p.dim', null, 'Saved to ' + s.saveFolder), h('div.acts', null, open('Change folder…', 'saveFolder'), acc() && acc().ready && btn('Open folder', () => host('savedAll', S.cur)))],
    General: () => [t(MAC ? 'Open at login' : 'Start with Windows', 'startup'), t('Update Buzzcord automatically', 'AutoUpdate'), t('Detect running games', 'DetectGames'), h('div.acts', null, MAC && open('Voice settings…', 'voice'), open('Keyboard shortcut…', 'hotkey', hotkeyDialog), open('Rich presence status', 'presence', presenceDialog)), !MAC && audioBox()],
    About: () => [h('p', null, 'Buzzcord ' + s.version + ', a messenger for Discord. It isn’t made or approved by Discord.'), !MAC && h('p.dim', null, 'By Marc Turtal. Free and open source under the MIT License. Not affiliated with Discord Inc. or Yahoo.'), !MAC && h('div.weblinks', null, webLink('Website', 'site'), webLink('Source code', 'source')), h('div.acts', null, open('Check for updates', 'update'), MAC && open('About', 'about'), open('Donate', 'donate', donateDialog), open('Open log folder', 'log'), open(MAC ? 'Quit Buzzcord' : 'Exit Buzzcord', 'exit'))]
  };
  const tabsBox = h('div.tabs'), body = h('div.setpage'), show = name => { stopMic(); for (const b of tabsBox.children) b.setAttribute('aria-pressed', String(b.textContent === name)); fill(body, pages[name]()); };
  add(tabsBox, Object.keys(pages).map(n => h('button.tab', { type: 'button', onclick: () => show(n) }, n)));
  const l = dialog('Settings', [tabsBox, body], [], { wide: true, onclose: stopMic }); l.refresh = () => { s = S.settings; show([...tabsBox.children].find(b => b.getAttribute('aria-pressed') === 'true').textContent); }; settingsOpen = l; show(at || 'Look');
}
let settingsOpen = null;
