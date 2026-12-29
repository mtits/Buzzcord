'use strict';
// The open conversation: history, message actions and the composer.

let CV = null;                 // the open chat view
const drafts = new Map();      // unsent text, by account + chat
const BUZZ = 'BUZZ!!!';

class ChatView {
  constructor(a, id) {
    Object.assign(this, { a, id, c: null, msgs: new Map(), blocks: new Map(), pending: [], files: [], notes: [], atEnd: false, done: false, busy: true, reply: null, edit: null, divider: null, stick: true, members: null, mentions: [], lastLook: 0, error: '' });
    this.scroller = h('div.scroller', { tabindex: '-1' }); this.inner = h('div.msgs', { role: 'log', 'aria-label': 'Messages' }); this.scroller.append(this.inner);
    this.jump = h('button.jump', { type: 'button', title: 'Newest messages', 'aria-label': 'Newest messages', hidden: true, onclick: () => this.toEnd() }, icon('down'));
    this.redraw = throttled(() => this.draw(), 16);
    this.see = throttled(() => this.markSeen(), 250);
    this.scroller.onscroll = () => { this.stick = this.nearEnd(); this.jump.hidden = this.stick && this.atEnd; this.more(); this.see(); };
    this.watch = new ResizeObserver(() => { if (this.stick) this.bottom(); }); this.watch.observe(this.inner); this.watch.observe(this.scroller);
  }
  get acc() { return S.accounts.get(this.a); }
  // The live row for this chat, or what it looked like when it was opened.
  get chat() { const a = this.acc; return a && a.ready && (a.chats.find(c => c.id === this.id) || a.guild && a.guild.groups.flatMap(g => g.items).find(c => c.id === this.id)) || this.c; }
  sorted() { return [...this.msgs.values()].sort((x, y) => older(x.id, y.id)); }
  nearEnd() { const s = this.scroller; return s.scrollHeight - s.scrollTop - s.clientHeight < 60; }
  bottom() { this.scroller.scrollTop = this.scroller.scrollHeight; this.see(); }
  put(list) { let n = 0; for (const m of list) { if (!this.msgs.has(m.id)) n++; this.msgs.set(m.id, m); } return n; }
  history(where, id) { return host('history', this.a, this.id, where || '', id || ''); }

  async load(at) {
    this.busy = true; this.error = ''; this.draw();
    try {
      const r = await this.history(at && 'around', at);
      if (this !== CV) return;
      this.put(r.messages); this.done = !at && !r.full; this.atEnd = !at; this.lastLook = Date.now();
    } catch (e) { if (this !== CV) return; this.error = e.message; this.done = this.atEnd = true; }
    this.busy = false; this.stick = false; this.draw();
    const mark = at ? this.node(at) : $('.divider', this.inner);
    if (mark) { mark.scrollIntoView({ block: at ? 'center' : 'start' }); if (at) flash(mark); this.stick = this.atEnd && this.nearEnd(); } else { this.stick = true; this.bottom(); }
    this.jump.hidden = this.stick && this.atEnd;
    this.see(); this.more();
  }
  async more() {
    if (this.busy || this !== CV || !this.msgs.size) return;
    const s = this.scroller, up = s.scrollTop < 900 && !this.done, down = !this.atEnd && s.scrollHeight - s.scrollTop - s.clientHeight < 900;
    if (!up && !down) return;
    this.busy = true;
    const all = this.sorted();
    try {
      const r = await this.history(up ? 'before' : 'after', up ? all[0].id : all[all.length - 1].id);
      this.put(r.messages);
      if (!r.full) up ? this.done = true : this.atEnd = true;
    } catch (e) { toast(e.message); if (up) this.done = true; else this.atEnd = true; }
    this.busy = false; this.draw();
    setTimeout(() => this.more(), 250);   // Discord asks apps not to hurry
  }
  // Whatever was missed while the connection was down; big servers also don't send everything live.
  async catchUp() {
    if (this.busy || !this.atEnd || !this.msgs.size || this !== CV) return;
    this.lastLook = Date.now(); this.busy = true;
    const all = this.sorted(), r = await this.history('after', all[all.length - 1].id).catch(() => null);
    this.busy = false; if (!r || this !== CV) return;
    if (r.full) { this.msgs.clear(); this.done = false; return this.load(); }
    if (this.put(r.messages)) { this.draw(); this.see(); }
  }
  async toEnd() {
    if (!this.atEnd) { this.msgs.clear(); this.done = false; this.divider = null; await this.load(); }
    this.stick = true; this.bottom();
  }
  async goTo(id) {
    const n = this.node(id);
    if (n) { n.scrollIntoView({ block: 'center', behavior: 'smooth' }); return flash(n); }
    this.msgs.clear(); this.done = this.atEnd = false; await this.load(id);
  }
  node(id) { return $(`[data-id="${id}"]`, this.inner); }

  // ---- Drawing ----

  draw() {
    if (this !== CV) return;
    const list = this.sorted(), out = [], used = new Set(), group = this.c && this.c.kind !== 'dm';
    let day = '', prev = null, split = !this.divider;
    // Hold on to the first message on screen, so loading older ones doesn't move the view.
    let hold = null, holdAt = 0;
    if (!this.stick) { const top = this.scroller.getBoundingClientRect().top; for (const e of this.inner.children) { const r = e.getBoundingClientRect(); if (r.bottom > top && e.dataset.id) { hold = e; holdAt = r.top; break; } } }
    if (this.done && list.length) out.push(this.kept('start', '1', used, () => h('div.service', null, 'This is the start of the conversation')));
    for (let i = 0; i < list.length; i++) {
      const m = list[i], t = timeOf(m.id), d = dateText(t);
      if (d !== day) { day = d; out.push(this.kept('day' + d, d, used, () => h('div.day', null, d))); prev = null; }
      if (!split && older(m.id, this.divider) > 0 && !m.mine) { split = true; out.push(this.kept('new', 'new', used, () => h('div.divider', null, 'New messages'))); prev = null; }
      if (m.sys) { out.push(this.kept(m.id, m.sys, used, () => h('div.service', { 'data-id': m.id }, m.sys))); prev = null; continue; }
      const next = list[i + 1], together = (x, y) => x && y && !y.sys && x.by === y.by && timeOf(y.id) - timeOf(x.id) < 300 && dateText(timeOf(y.id)) === dateText(timeOf(x.id));
      const first = !prev || !together(prev, m), last = !together(m, next); prev = m;
      out.push(this.kept(m.id, [first, last, m.v || 0].join(), used, () => this.bubble(m, { first, last, group })));
    }
    for (const p of this.pending) out.push(this.kept(p.id, p.state + p.done, used, () => this.waiting(p)));
    if (!list.length && !this.pending.length) out.push(this.kept('none', this.busy + this.error, used, () => h('div.empty', null, this.busy ? 'Loading…' : this.error || 'No messages here yet. Say hi!')));
    for (const key of [...this.blocks.keys()]) if (!used.has(key)) this.blocks.delete(key);
    let at = this.inner.firstChild;
    for (const e of out) { if (e === at) at = at.nextSibling; else this.inner.insertBefore(e, at); }
    while (at) { const n = at.nextSibling; at.remove(); at = n; }
    if (this.stick) this.bottom();
    else if (hold) { const now = hold.isConnected ? hold : this.node(hold.dataset.id); if (now) this.scroller.scrollTop += now.getBoundingClientRect().top - holdAt; }
  }
  kept(key, sig, used, make) {
    used.add(key);
    const old = this.blocks.get(key);
    if (old && old.sig === sig) return old.e;
    const e = make(); this.blocks.set(key, { sig, e }); return e;
  }

  bubble(m, o) {
    const media = m.files.filter(f => f.kind === 'image' || f.kind === 'video'), rest = m.files.filter(f => !media.includes(f));
    // A pasted picture or GIF link shows as the picture alone, not with its address over it.
    const onlyLink = m.embeds.length === 1 && m.embeds[0].kind !== 'card' && /^https?:\/\/\S+$/.test(m.text.trim());
    const text = m.html && !onlyLink ? textOf(m) : null;
    const bare = !m.reply && (m.big && !m.files.length || !text && !m.files.length && !m.embeds.length && m.stickers.length > 0);
    const foot = h('div.meta', null, m.edited ? 'edited' : null, h('time', { title: dateText(timeOf(m.id)) + ', ' + time(timeOf(m.id)) }, time(timeOf(m.id))));
    const reacts = m.reactions.length ? h('div.reacts', null, m.reactions.map(r => h('button.react', { type: 'button', 'aria-pressed': String(r.me), title: r.text, onclick: () => react(this, m, r.key, !r.me) }, r.pic ? h('img.re', { src: r.pic, alt: r.text }) : r.text, ' ' + r.count))) : null;
    const buzz = m.text === BUZZ;
    let parts = [
      o.group && !m.mine && o.first && !bare ? h('button.who', { type: 'button', style: '--c:' + (m.color ? css(m.color) : colorOf(m.by)), onclick: () => showPerson(this.acc, m.by, this.c.guild) }, m.name, m.bot && h('span.tag', null, 'App')) : null,
      m.reply && h('button.quote', { type: 'button', disabled: !m.reply.id, onclick: () => this.goTo(m.reply.id) }, h('b', null, m.reply.name), h('span', null, m.reply.text || 'Message')),
      buzz ? h('div.buzzed', null, icon('buzz', 22), m.mine ? 'You sent a BUZZ!' : m.name + ' buzzed you!') : text,
      media.length > 1 ? h('div.album.n' + Math.min(media.length, 4), null, media.map(f => h('div', null, mediaBox(f, this, m)))) : media.map(f => mediaBox(f, this, m)),
      rest.map(fileBox), m.stickers.map(s => s.src ? h('div.sticker', { title: s.name }, h('img', { src: s.src, alt: s.name })) : h('div.dim', null, 'Sticker: ' + s.name)), m.embeds.map(e => embedBox(e, this, m))
    ];
    if (m.blocked) { const inside = h('div', { hidden: true }, parts); parts = [h('button.dim', { type: 'button', onclick: () => { inside.hidden = !inside.hidden; } }, 'Blocked message'), inside]; }
    return h('div.msg' + (m.mine ? '.out' : '') + (o.first ? '.first' : '') + (o.last ? '.last' : '') + (m.ping ? '.ping' : ''), { 'data-id': m.id, oncontextmenu: ev => { if (getSelection().toString() || ev.target.closest('a')) return; messageMenu(ev, this, m); }, ondblclick: ev => { if (!ev.target.closest('button,a,input,video,audio,.frame,.text')) this.setReply(m); } },
      o.group && !m.mine ? h('span.side', null, o.last ? h('button.plain', { type: 'button', title: m.name, onclick: () => showPerson(this.acc, m.by, this.c.guild) }, avatar(m.by, m.name, m.pic, 32)) : null) : null,
      h('div.col', null, h('div.bub' + (bare ? '.bare' : ''), null, parts, reacts, foot)),
      h('div.tools', null, iconBtn('smile', 'React', ev => reactMenu(ev, this, m)), iconBtn('reply', 'Reply', () => this.setReply(m)), iconBtn('dots', 'More', ev => messageMenu(ev, this, m))));
  }
  // Something you just sent, until Discord sends it back.
  waiting(p) {
    return h('div.msg.out.first.last.waiting', null, h('div.col', null, h('div.bub', null, p.text && h('div.text', null, p.text), p.files.map(f => h('div.file', null, f.thumb ? h('img.thumb', { src: f.thumb, alt: '' }) : icon('file', 24), h('div', null, h('b', null, f.name), h('small', null, f.size)))),
      p.state === 'failed' ? h('div.failed', { role: 'alert' }, p.why) : p.files.length ? h('div.progress', { role: 'progressbar', 'aria-valuenow': p.done }, h('i', { style: `width:${p.done}%` })) : null,
      h('div.meta', null, p.state === 'failed' ? [btn('Try again', () => this.deliver(p), 'link'), btn('Discard', () => { this.drop(p); for (const f of p.files) host('detach', f.id); }, 'link')] : 'Sending…'))));
  }

  // ---- Sending ----

  drop(p) { const i = this.pending.indexOf(p); if (i >= 0) { this.pending.splice(i, 1); this.redraw(); } }
  async deliver(p) {
    p.state = 'sending'; p.done = 0; this.redraw();
    try {
      await host('send', this.a, this.id, p.send, p.reply, p.files.map(f => f.id));
      // The message itself arrives by its own road; if it doesn't, go and get it.
      setTimeout(() => { if (this.pending.includes(p)) this.catchUp().then(() => this.drop(p)); }, 2500);
    } catch (e) { p.state = 'failed'; p.why = e.message; this.redraw(); }
  }
  setReply(m) { this.reply = m; if (this.edit) { this.edit = null; composer.text.value = ''; } drawComposer(); composer.text.focus(); }
  setEdit(m) { this.edit = m; this.reply = null; composer.text.value = m.text; drawComposer(); grow(); composer.text.focus(); }

  markSeen() {
    const c = this.chat;
    if (this !== CV || !c || !(c.unread || c.mentions) || !this.stick || !this.atEnd || document.hidden || !document.hasFocus()) return;
    quiet(host('read', this.a, this.id));
  }
}
const flash = e => { e.classList.add('flash'); setTimeout(() => e.classList.remove('flash'), 1500); };

// ---- What's inside a bubble ----

// The host has already escaped the message and turned its markup into tags (MessageHtml.Content).
function textOf(m) { const e = h('div.text' + (m.big ? '.big' : '')); e.innerHTML = m.html; return e; }

const spoil = (e, on) => { if (on) { e.classList.add('hide'); e.addEventListener('click', ev => { if (e.classList.contains('hide')) { ev.stopPropagation(); ev.preventDefault(); e.classList.remove('hide'); } }, true); } return e; };
function mediaBox(f, v, m) {
  const size = `width:${f.w}px;aspect-ratio:${f.w}/${f.h}`;
  if (f.kind === 'video') return spoil(h('div.frame', { style: size }, h('video', { src: f.url, poster: f.src, controls: true, preload: 'none' })), f.spoiler);
  return spoil(h('button.frame', { type: 'button', style: size, 'aria-label': 'Open picture ' + (f.name || ''), onclick: () => viewMedia(v, f, m) }, h('img', { src: f.src, alt: f.name || '', loading: 'lazy' })), f.spoiler);
}
function fileBox(f) {
  const info = h('div', null, h('b', null, f.name), h('small', null, f.size));
  if (f.kind === 'audio') return h('div.voice', null, h('div', null, info, h('audio', { src: f.url, controls: true, preload: 'none' })));
  return h('a.file', { href: f.url, title: 'Download in your browser' }, h('span.fic', null, icon('file', 22)), info);
}
function embedBox(e, v, m) {
  if (e.kind === 'gif') return h('div.frame', { style: `width:${e.w}px;aspect-ratio:${e.w}/${e.h}` }, h('video', { src: e.src, autoplay: true, loop: true, muted: true, playsInline: true }));
  if (e.kind === 'image') return mediaBox(e, v, m);
  return h('div.preview', { style: e.color ? '--c:' + css(e.color) : null }, e.site && h('small', null, e.site), e.author && h('b.eauthor', null, e.author), e.title && (e.url ? h('a.etitle', { href: e.url }, e.title) : h('b.etitle', null, e.title)), e.html && html(e.html),
    e.fields.length ? h('div.efields', null, e.fields.map(f => h('div' + (f.inline ? '' : '.whole'), null, h('b', null, f.name), html(f.html)))) : null,
    e.pic && h('button.frame', { type: 'button', 'aria-label': 'Open picture', style: `width:${e.pic.w}px;aspect-ratio:${e.pic.w}/${e.pic.h}`, onclick: () => e.url ? host('openUrl', e.url) : viewMedia(v, Object.assign({ kind: 'image' }, e.pic), m) }, h('img', { src: e.pic.src, alt: '', loading: 'lazy' })), e.footer && h('small', null, e.footer));
}
// Links in messages: people and channels open here, everything else in the normal browser.
document.addEventListener('click', e => {
  const sp = e.target.closest('.sp'); if (sp && !sp.classList.contains('shown')) { sp.classList.add('shown'); e.preventDefault(); return; }
  const a = e.target.closest('a[href]'); if (!a) return;
  e.preventDefault();
  const url = a.getAttribute('href'), app = /^app:\/\/(profile|channel)\/(\d+)$/.exec(url), key = CV ? CV.a : S.cur;
  if (!app) host('openUrl', url); else if (app[1] === 'channel') openChat(key, app[2]); else showPerson(S.accounts.get(key), app[2], CV && CV.c.guild);
});

// Text Buzzcord already made safe (MessageHtml.Content).
const html = s => { const d = h('div.etext'); d.innerHTML = s; return d; };

function viewMedia(v, f, from) {
  const all = v.sorted().flatMap(m => m.blocked ? [] : [...m.files, ...m.embeds].filter(x => x.kind === 'image' || x.kind === 'video').map(x => ({ x, m }))), items = all.some(i => i.x === f) ? all : [{ x: f, m: from }];
  let at = Math.max(0, items.findIndex(i => i.x === f));
  const stage = h('div.stage'), head = h('div.vhead'), go = d => { if (items[at + d]) { at += d; show(); } }, prev = iconBtn('back', 'Previous', () => go(-1), 'nav'), next = iconBtn('back', 'Next', () => go(1), 'nav.next');
  const box = h('div.viewer', { tabindex: '-1' }, head, prev, stage, next, h('footer')), l = layer(box); l.classList.add('dark'); box.focus();
  box.addEventListener('keydown', e => { if (e.key === 'ArrowLeft') go(-1); if (e.key === 'ArrowRight') go(1); });
  stage.onclick = e => { if (e.target === stage) l.close(); };
  const show = () => {
    const { x, m } = items[at]; prev.style.visibility = items[at - 1] ? '' : 'hidden'; next.style.visibility = items[at + 1] ? '' : 'hidden';
    fill(head, h('span', null, m.name + ', ' + dateText(timeOf(m.id)) + ' at ' + time(timeOf(m.id))), h('span.grow'), iconBtn('save', 'Open in your browser to save it', () => host('openUrl', x.url)), iconBtn('close', 'Close', () => l.close()));
    fill(stage, x.kind === 'video' ? h('video', { src: x.url, controls: true, autoplay: true }) : h('img', { src: x.big || x.src, alt: x.name || '', onerror: e => { e.target.onerror = null; e.target.src = x.src; } }));
  };
  show();
}

// ---- Message actions ----

const QUICK = ['👍', '❤️', '😂', '😮', '😢', '🔥'];
const react = (v, m, key, on) => quiet(say('react', v.a, v.id, m.id, key, on));
const quickRow = (v, m) => h('div.quick', null, QUICK.map(e => h('button', { type: 'button', 'aria-label': 'React with ' + e, onclick: () => { closeMenu(); react(v, m, e, true); } }, e)), h('button', { type: 'button', title: 'More', 'aria-label': 'More emoji', onclick: () => { closeMenu(); pickerPanel(e => react(v, m, e.key, true)); } }, icon('plus', 18)));
const reactMenu = (ev, v, m) => showMenu(ev, [quickRow(v, m)]);
function messageMenu(ev, v, m) {
  showMenu(ev, [quickRow(v, m), ['Reply', () => v.setReply(m)], m.text && ['Copy text', () => { const t = $('.text', v.node(m.id)); copy(t ? t.innerText : m.text); }], m.mine && ['Edit', () => v.setEdit(m)], !m.mine && ['Profile', () => showPerson(v.acc, m.by, v.c.guild)],
    m.canDelete && ['Delete…', async () => { if (await confirmBox('Delete this message?', 'It disappears for everyone, and this can’t be undone.', 'Delete', true)) quiet(say('delete', v.a, v.id, m.id)); }, { danger: true }]].filter(Boolean));
}
function copy(text) {   // the clipboard API asks for a permission the page doesn't have
  const t = h('textarea', { style: 'position:fixed;opacity:0' }); t.value = text; document.body.append(t); t.select(); document.execCommand('copy'); t.remove(); toast('Copied.');
}

// ---- Opening ----

async function openChat(key, id, keep, at) {
  const a = S.accounts.get(key); if (!a) return;
  if (key !== S.cur) switchTo(key);
  if (CV && CV.a === key && CV.id === id) { if (!info.hidden && innerWidth <= 760) hideInfo(); if (at) CV.goTo(at); return composer.text.focus(); }
  saveDraft(); hidePicker();
  const v = CV = new ChatView(key, id);
  if (UI.query && !keep) searchFor('', true);
  drawSide();
  try { v.c = await host('open', key, id); if (v.c.draft && !drafts.has(key + id)) drafts.set(key + id, v.c.draft); } catch (e) { if (CV === v) { CV = null; drawChat(); drawSide(); } return toast(e.message); }
  if (v !== CV) return;
  v.divider = at ? null : v.c.readTo;
  document.body.classList.add('inchat'); drawChat(); showInfoIfWanted();
  await v.load(at);
}
function closeChat() {
  if (!CV) return;
  saveDraft(); hidePicker(); CV.watch.disconnect(); CV = null; quiet(host('close'));
  document.body.classList.remove('inchat'); $('#info').hidden = true; drawChat(); drawSide();
}
function saveDraft() {
  if (!CV || !CV.c || CV.edit) return;   // until the chat has opened, the box still holds the last one's text
  const t = composer.text.value, k = CV.a + CV.id; if (t.trim()) drafts.set(k, t); else drafts.delete(k);
  if (MAC) quiet(host('draft', CV.a, CV.id, t));   // the Mac app keeps them for the next start
}
const keepDraft = throttled(saveDraft, 500);

const composer = { text: h('textarea', { rows: '1', 'aria-label': 'Message', spellcheck: 'true', maxlength: 4000 }), bar: h('div.compose'), top: h('div.cbars'), hint: h('div.hint', { hidden: true }) };
const head = h('header.chead');

function drawChat() {
  if (!CV && !S.order.length && !S.starting) return fill($('#main'), h('div.welcome', null, icon('people', 46), h('h1', null, 'No account here'), h('p', null, 'Sign in with your Discord account to start.'), btn('Sign in', signInDialog, 'primary')));
  if (!CV) return fill($('#main'), h('div.welcome', null, icon('chat', 46), h('h1', null, 'Pick a chat'), h('p', null, 'Friends, groups and servers are all in the list on the left. Press ' + keys('K') + ' to jump to one by name.'), btn('Unread messages', () => host('do', 'unread'))));
  composer.text.value = drafts.get(CV.a + CV.id) || '';
  fill($('#main'), head, h('div.scrollwrap', null, CV.scroller, CV.jump), composer.top, composer.hint, composer.bar);
  drawHead(); drawComposer(); grow(); composer.text.focus();
}
function subtitle(a, c) {
  const t = typingText(a, c); if (t) return h('span.typing', null, t);
  if (c.kind === 'dm') { const p = person(a, c.user); return (STATUS[p.status] || 'Offline') + (p.line ? ', ' + p.line : ''); }
  if (c.kind === 'group') { const on = c.users.filter(u => person(a, u).status !== 'offline').length; return plural(c.users.length + 1, 'person', 'people') + (on ? ', ' + on + ' of them online' : ''); }
  return c.guildName + (c.topic ? ', ' + c.topic : '');
}
function drawHead() {
  const v = CV, c = v && v.chat, a = v && v.acc; if (!c || !a || !a.ready) return;
  const inside = callIsIn(a, c.id), title = c.kind === 'channel' ? '#' + c.name : chatTitle(a, c);
  const about = JSON.stringify([c, title, typingText(a, c), c.kind === 'dm' ? person(a, c.user) : c.users && c.users.map(u => person(a, u).status), inside, v.a]);
  if (head.about === about && head.firstChild) return; head.about = about;
  fill(head, iconBtn('back', 'Back', closeChat, 'only-narrow'), h('button.plain.chinfo', { type: 'button', title: c.kind === 'dm' ? 'Profile' : 'Who’s here', onclick: toggleInfo }, chatPic(a, c, 38), h('span.ctitle', null, h('b', null, title), h('small', null, subtitle(a, c)))),
    c.kind !== 'channel' ? h('button.callpill' + (inside ? '.on' : ''), { type: 'button', title: inside ? 'Leave the call' : 'Start a voice call (rings them), or join the one going on', onclick: () => inside ? host('hangup') : quiet(say('call', a.key, c.id)) }, icon('phone', 16), h('span', null, inside ? 'Hang up' : 'Call')) : null,
    c.kind !== 'channel' && !(inside && S.call.camera) ? iconBtn('cam', inside ? 'Turn your camera on' : 'Start a video call', () => quiet(say('videoCall', a.key, c.id))) : null,
    iconBtn('search', 'Search messages (' + keys('F') + ')', searchChat), iconBtn('people', c.kind === 'dm' ? 'Profile' : 'Who’s here', toggleInfo), iconBtn('dots', 'More', e => chatMenu(e, a, c)));
}

// ---- Composer ----

function drawComposer() {
  const v = CV; if (!v || !v.c) return;
  const a = v.acc, c = v.c, t = composer.text;
  fill(composer.top);
  if (!c.canSend) return fill(composer.bar, h('p.nowrite', null, 'You can’t send messages in this channel.'));
  if (v.reply || v.edit) { const m = v.reply || v.edit; add(composer.top, [h('div.rbar', null, icon(v.edit ? 'edit' : 'reply', 18), h('span', null, h('b', null, v.edit ? 'Edit message' : 'Reply to ' + m.name), h('br'), (m.html ? textOf(m).textContent.slice(0, 140) : '') || 'Attachment'), iconBtn('close', 'Cancel', cancelMode))]); }
  if (v.files.length) add(composer.top, [h('div.tray', null, v.files.map((f, i) => h('div.att', { title: f.name + ', ' + f.size }, f.thumb ? h('img', { src: f.thumb, alt: '' }) : icon('file', 26), h('small', null, f.name), h('small', null, f.size), iconBtn('close', 'Remove ' + f.name, () => { v.files.splice(i, 1); host('detach', f.id); drawComposer(); }))))]);
  for (const n of v.notes) add(composer.top, [h('div.note', { role: 'alert' }, h('span', null, n), iconBtn('close', 'Dismiss', () => { v.notes = []; drawComposer(); }))]);
  t.placeholder = v.files.length ? 'Add a message' : 'Message ' + (c.kind === 'channel' ? '#' + c.name : chatTitle(a, v.chat));
  fill(composer.bar, iconBtn('clip', 'Attach files', async () => addFiles(host('pick'))), t, iconBtn('smile', 'Emoji', () => pickerPanel(e => insert(e.put))), c.kind !== 'channel' ? h('button.buzzb', { type: 'button', title: 'BUZZ! Shakes their window if they use Buzzcord', onclick: () => quiet(say('buzz', v.a, v.id)) }, icon('buzz', 18), h('span', null, 'BUZZ!')) : null, iconBtn('send', 'Send', submit, 'sendb'));
}
function cancelMode() { if (CV.edit) composer.text.value = ''; CV.reply = CV.edit = null; drawComposer(); grow(); composer.text.focus(); }
function grow() { const t = composer.text; t.style.height = 'auto'; t.style.height = Math.min(t.scrollHeight, 190) + 'px'; }
function insert(x) { const t = composer.text; t.setRangeText(x, t.selectionStart, t.selectionEnd, 'end'); grow(); t.focus(); }

async function addFiles(asking) {
  const v = CV; if (!v) return;
  try { const r = await asking; if (v !== CV) return; v.files.push(...r.files); v.notes = r.notes; drawComposer(); if (r.text) insert(r.text); composer.text.focus(); } catch (e) { toast(e.message); }
}
async function submit() {
  const v = CV, t = composer.text, text = t.value.trim(); if (!v || !v.c.canSend) return;
  // "@Name" picked from the suggestions goes out as Discord's mention code.
  const send = v.mentions.reduce((s, m) => s.split('@' + m.name).join('<@' + m.id + '>'), text);
  if (v.edit) {
    if (!text) return; const m = v.edit;
    if (text !== m.text.trim()) try { await host('edit', v.a, v.id, m.id, send); } catch (e) { return toast(e.message); }
    if (v === CV && v.edit === m) cancelMode(); return;
  }
  if (!text && !v.files.length) return;
  const p = { id: 'w' + nextId++, text, send, files: v.files, reply: v.reply ? v.reply.id : null, state: 'sending', done: 0 };
  v.files = []; v.notes = []; v.reply = null; v.mentions = []; v.divider = null; v.pending.push(p); t.value = ''; saveDraft(); drawComposer(); grow(); t.focus();
  if (!v.atEnd) await v.toEnd(); v.stick = true;
  v.deliver(p);
}

composer.text.oninput = () => { grow(); suggest(); keepDraft(); if (CV && composer.text.value && !CV.edit) quiet(host('typing', CV.a, CV.id)); };
composer.text.onkeydown = e => {
  const hint = composer.hint;
  if (!hint.hidden && ['ArrowDown', 'ArrowUp', 'Tab', 'Enter'].includes(e.key)) {
    const all = [...hint.children], i = all.findIndex(x => x.classList.contains('on'));
    if (e.key === 'Tab' || e.key === 'Enter') all[Math.max(0, i)].click(); else { all.forEach(x => x.classList.remove('on')); all[(i + (e.key === 'ArrowDown' ? 1 : -1) + all.length) % all.length].classList.add('on'); }
    return e.preventDefault();
  }
  if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) { e.preventDefault(); submit(); }
  else if (e.key === 'Escape') { e.stopPropagation(); if (!hint.hidden) hint.hidden = true; else if (picker) hidePicker(); else if (CV.reply || CV.edit) cancelMode(); else closeChat(); }
  else if (e.key === 'ArrowUp' && !composer.text.value) { const m = CV.sorted().reverse().find(x => x.mine && !x.sys && x.text); if (m) { e.preventDefault(); CV.setEdit(m); } }
};
// Pictures and copied files are read by the host, which knows the clipboard's original formats. On
// the Mac it also decides when a copy is both (a picture with its address, words with a picture
// of them), and hands back the words if it's those.
composer.text.onpaste = e => {
  const files = e.clipboardData.types.includes('Files'), text = e.clipboardData.types.includes('text/plain');
  if (MAC ? files || !text : files && !text) { e.preventDefault(); addFiles(host('paste')); }
};
addEventListener('dragover', e => { e.preventDefault(); if (CV && CV.c && CV.c.canSend && e.dataTransfer.types.includes('Files')) document.body.classList.add('drop'); else e.dataTransfer.dropEffect = 'none'; });
addEventListener('dragleave', e => { if (!e.relatedTarget) document.body.classList.remove('drop'); });
addEventListener('drop', e => { e.preventDefault(); document.body.classList.remove('drop'); if (CV && CV.c && CV.c.canSend && e.dataTransfer.files.length) addFiles(hostWith([...e.dataTransfer.files], 'drop')); });

// The Mac app takes the drop itself: its web view is never told where a file is.
on('drag', over => document.body.classList.toggle('drop', over));
on('files', addFiles);

// "@name" suggestions, from the people in this chat.
function suggest() {
  const v = CV, t = composer.text, hint = composer.hint, m = /(^|\s)@([\p{L}\d_.]*)$/u.exec(t.value.slice(0, t.selectionStart)); hint.hidden = true;
  if (!v || !m || v.c.kind === 'dm') return;
  const all = v.members ? v.members.groups.flatMap(g => g.people) : v.c.kind === 'group' ? v.c.users.map(id => Object.assign({ id }, person(v.acc, id))) : [];
  const seen = new Set([v.acc.me]), rows = all.filter(p => !seen.has(p.id) && seen.add(p.id) && matches(m[2], p.name, p.user)).slice(0, 8);
  if (!rows.length) return;
  fill(hint, rows.map((p, i) => h('button' + (i ? '' : '.on'), { type: 'button', onclick: () => { t.setRangeText('@' + p.name + ' ', t.selectionStart - m[2].length - 1, t.selectionStart, 'end'); v.mentions.push({ name: p.name, id: p.id }); v.mentions.sort((x, y) => y.name.length - x.name.length); hint.hidden = true; grow(); t.focus(); } }, avatar(p.id, p.name, p.pic, 26), h('b', null, p.name), h('small', null, p.user))));
  hint.hidden = false;
}

let picker = null;
const hidePicker = () => { if (picker) { picker.remove(); picker = null; } };
function pickerPanel(pick) {
  if (picker) return hidePicker();
  const v = CV, server = v.c.emoji || [], q = h('input', { type: 'search', placeholder: 'Search server emoji', 'aria-label': 'Search server emoji' }), grid = h('div');
  const draw = () => {
    const t = q.value.trim(), mine = server.filter(e => matches(t, e.name));
    fill(grid, mine.length ? [h('div.sec', null, h('span', null, v.c.guildName)), h('div.egrid', null, mine.map(e => h('button', { type: 'button', title: ':' + e.name + ':', onclick: () => pick({ key: e.name + ':' + e.id, put: '<:' + e.name + ':' + e.id + '>' }) }, h('img', { src: `https://cdn.discordapp.com/emojis/${e.id}.png?size=48`, alt: e.name, loading: 'lazy' }))))] : null,
      !t && [server.length ? h('div.sec', null, h('span', null, 'Smileys and more')) : null, h('div.egrid', null, [...new Intl.Segmenter().segment(EMOJI)].map(s => h('button', { type: 'button', onclick: () => pick({ key: s.segment, put: s.segment }) }, s.segment)))]);
  };
  q.oninput = draw; draw();
  picker = h('div.picker', { role: 'dialog', 'aria-label': 'Emoji' }, h('div.pbody', null, server.length ? q : null, grid)); $('#main').append(picker);
}
addEventListener('mousedown', e => { if (picker && !picker.contains(e.target) && !e.target.closest('.compose')) hidePicker(); });

// ---- Live updates for the open chat ----

on('message', m => {
  const v = CV; if (!v || v.id !== m.channel) return;
  if (m.mine && v.pending.length) v.drop(v.pending.find(p => p.state !== 'failed'));
  if (!v.atEnd) return;
  v.put([m]);
  if (v.msgs.size > 600 && v.stick) { for (const x of v.sorted().slice(0, 300)) v.msgs.delete(x.id); v.done = false; }
  v.redraw(); setTimeout(v.see, 400);
});
on('edit', m => { const v = CV, old = v && v.msgs.get(m.id); if (old) { m.v = (old.v || 0) + 1; v.msgs.set(m.id, m); v.redraw(); } });
on('gone', id => { if (CV && CV.msgs.delete(id)) CV.redraw(); });
on('again', () => { if (CV) CV.catchUp(); });
on('history', list => { if (CV) { CV.put(list); CV.done = CV.atEnd = true; CV.busy = false; CV.error = ''; CV.draw(); } });
on('upload', n => { const p = CV && CV.pending.find(x => x.state === 'sending' && x.files.length); if (p) { p.done = n; CV.redraw(); } });
addEventListener('focus', () => { const v = CV; if (!v) return; v.see(); if (v.c && v.c.kind === 'channel' && Date.now() - v.lastLook > 30000) v.catchUp(); });
