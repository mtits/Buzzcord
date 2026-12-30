'use strict';
// The page of a downloaded chat (ChatDownload.cs). The messages wait in pages\0.js, 1.js and so on,
// 500 in each, and are loaded as you scroll, so a chat of any size opens at once.

const $ = id => document.getElementById(id);
function h(tag, props, ...kids) {
  const [name, ...cls] = tag.split('.'), e = document.createElement(name); e.className = cls.join(' ');
  for (const k in props || {}) if (props[k] != null && props[k] !== false) { if (k.startsWith('on')) e.addEventListener(k.slice(2), props[k]); else e.setAttribute(k, props[k] === true ? '' : props[k]); }
  for (const k of kids.flat(Infinity)) if (k != null && k !== false) e.append(k);
  return e;
}
const when = id => new Date(Number((BigInt(id) >> 22n) + 1420070400000n));
const dayOf = d => d.toLocaleDateString([], { weekday: 'long', month: 'long', day: 'numeric', year: 'numeric' }), clock = d => d.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
const web = u => /^https?:\/\//i.test(u || '') ? u : null, html = (cls, s) => { const e = h(cls); e.innerHTML = s; return e; };   // s was escaped by Buzzcord
const count = (n, one) => n.toLocaleString() + ' ' + one + (n === 1 ? '' : 's');

let info, lo = 0, hi = -1, busy = false;
const data = [], waiting = {}, chat = $('chat'), box = $('messages');

function page(n, list) { data[n] = list; if (waiting[n]) waiting[n](); }
const load = n => data[n] ? Promise.resolve() : new Promise((ok, no) => { waiting[n] = ok; document.head.append(h('script', { src: 'Whole%20chat%20data/pages/' + n + '.js', onerror: () => no(new Error('A part of this chat is missing.')) })); });

// ---- one message ----

function picture(f) {
  const size = { width: f.w, height: f.h };
  const inner = f.kind === 'video' ? h('video', { src: f.src, controls: true, preload: 'metadata', ...size }) : f.kind === 'gif' ? h('video', { src: f.src, autoplay: true, loop: true, muted: true, ...size }) : h('img', { src: f.src, alt: f.name || '', loading: 'lazy', ...size });
  if (f.kind === 'gif') inner.muted = true;
  if (f.kind === 'video' || f.kind === 'gif') return h('div.pic', null, inner);
  const a = h('a.pic' + (f.spoiler ? '.hide' : ''), { href: f.src, target: '_blank', title: f.name });
  a.append(inner); a.addEventListener('click', e => { if (a.classList.contains('hide')) { e.preventDefault(); a.classList.remove('hide'); } });
  return a;
}
function file(f) {
  if (!f.src) return h('div.file', null, f.name, h('small', null, 'couldn’t be saved'));
  if (f.kind === 'image' || f.kind === 'video') return picture(f);
  const link = h('a.file', { href: f.src, target: '_blank' }, f.name, h('small', null, f.size));
  return f.kind === 'audio' ? h('div', null, link, h('audio', { src: f.src, controls: true, preload: 'none' })) : link;
}
function embed(e) {
  if (e.kind !== 'card') return e.src ? picture(e) : null;
  const url = web(e.url);
  return h('div.card', null, e.site && h('span.dim', null, e.site), e.author && h('b', null, e.author), e.title && h('b', null, url ? h('a', { href: url, target: '_blank', rel: 'noreferrer' }, e.title) : e.title), e.html && html('div', e.html),
    e.fields.map(f => h('div', null, h('b', null, f.name), html('div', f.html || ''))), e.pic && e.pic.src && picture(Object.assign({ kind: 'image' }, e.pic)), e.footer && h('span.dim', null, e.footer));
}
function draw(list, before) {
  const out = []; let day = before ? dayOf(when(before.id)) : null, prev = before;
  for (const m of list) {
    const t = when(m.id), d = dayOf(t);
    if (d !== day) { out.push(h('div.day', null, d)); day = d; prev = null; }
    if (m.sys) { out.push(h('div.service', { id: 'm' + m.id }, m.sys + ' ' + clock(t))); prev = null; continue; }
    const first = !prev || prev.sys || prev.by !== m.by || t - when(prev.id) > 300000; prev = m;
    const pic = first && !m.mine ? h('span.av', null, m.pic ? h('img', { src: m.pic, alt: '' }) : [...(m.name || '?')][0].toUpperCase()) : h('span.av.none');
    out.push(h('div.msg' + (first ? '.first' : '') + (m.mine ? '.mine' : ''), { id: 'm' + m.id }, !m.mine && pic, h('div.bub', null,
      first && !m.mine && h('div.name', null, m.name), m.forwarded && h('div.dim', null, 'Forwarded'),
      m.reply && h((m.reply.id ? 'a' : 'div') + '.quote', { onclick: () => m.reply.id && goTo(m.reply.id) }, h('b', null, m.reply.name), m.reply.text || 'Message'),
      m.html && html('div.text' + (m.big ? '.big' : ''), m.html), m.files.map(file), m.stickers.map(s => s.src ? h('div.pic', null, h('img', { src: s.src, alt: s.name, width: 150, height: 150 })) : h('div.dim', null, 'Sticker: ' + s.name)), m.embeds.map(embed),
      m.reactions.length > 0 && h('div.reacts', null, m.reactions.map(r => h('span', { title: r.text }, r.pic ? h('img', { src: r.pic, alt: r.text }) : r.text, ' ' + r.count))),
      h('time', { title: t.toLocaleString() }, clock(t) + (m.edited ? ', edited' : '')))));
  }
  return out;
}
box.addEventListener('click', e => { const s = e.target.closest('.sp'); if (s) s.classList.toggle('show'); });

// ---- moving around ----

const part = n => h('div', { 'data-page': n }, draw(data[n], n > lo && data[n - 1] ? data[n - 1][data[n - 1].length - 1] : null));
const lastDay = p => { const all = p.querySelectorAll('.day'); return all.length ? all[all.length - 1].textContent : null; };
async function show(n) { await load(n); lo = hi = n; box.replaceChildren(part(n)); }
async function more() {
  if (busy) return; busy = true;
  try {
    while (lo > 0 && chat.scrollTop < 1500) { await load(lo - 1); lo--; const old = chat.scrollHeight, next = box.firstChild, now = part(lo); if (lastDay(now) === next.firstChild.textContent) next.firstChild.remove(); box.prepend(now); chat.scrollTop += chat.scrollHeight - old; }
    while (hi < info.pages.length - 1 && chat.scrollHeight - chat.scrollTop - chat.clientHeight < 1500) { await load(hi + 1); hi++; box.append(part(hi)); }
  } catch (e) { $('about').textContent = e.message; } finally { busy = false; }
}
chat.addEventListener('scroll', more, { passive: true });
async function goTo(id, top) {
  const want = BigInt(id); let n = info.pages.findIndex(p => BigInt(p.to) >= want); if (n < 0) n = info.pages.length - 1;
  if (n < lo || n > hi) await show(n);
  const m = data[n].find(x => BigInt(x.id) >= want) || data[n][data[n].length - 1], e = $('m' + m.id);
  e.scrollIntoView({ block: top ? 'start' : 'center' });
  if (!top) { e.classList.add('found'); setTimeout(() => e.classList.remove('found'), 2500); }
  more();
}

// ---- search ----

let asked = 0;
const plain = m => { const e = new DOMParser().parseFromString((m.html || '').replace(/<br>/g, ' '), 'text/html').body; return (e.textContent + ' ' + m.files.map(f => f.name).join(' ')).trim(); };
async function search() {
  const q = $('find').value.trim().toLowerCase(), me = ++asked, out = $('results'); out.hidden = !q; if (!q) return;
  out.replaceChildren(h('p', null, 'Searching…'));
  const hits = []; let total = 0;
  for (let n = info.pages.length - 1; n >= 0; n--) {
    await load(n); if (me !== asked) return;
    for (let i = data[n].length - 1; i >= 0; i--) { const m = data[n][i]; if (m.sys) continue; m.plain = m.plain || plain(m); if (m.plain.toLowerCase().includes(q) && ++total <= 200) hits.push(m); }
  }
  out.replaceChildren(h('p', null, total ? count(total, 'result') + (total > 200 ? ', the newest 200 shown' : '') : 'Nothing found.'), ...hits.map(m => h('button', { type: 'button', onclick: () => goTo(m.id) }, h('b', null, m.name), h('small', null, when(m.id).toLocaleString([], { dateStyle: 'medium', timeStyle: 'short' })), h('div', null, m.plain.slice(0, 160)))));
}
let typing; $('find').addEventListener('input', () => { clearTimeout(typing); typing = setTimeout(search, 250); });
addEventListener('keydown', e => { if (e.key === 'Escape') { $('results').hidden = true; } });

async function about(x) {
  info = x; document.title = x.title + ' (whole chat)'; $('title').textContent = x.title;
  $('about').textContent = count(x.messages, 'message') + ', ' + count(x.files, 'file') + (x.missing ? ', ' + count(x.missing, 'file') + ' couldn’t be saved' : '') + '. Saved ' + x.made + '.';
  if (!x.pages.length) return box.replaceChildren(h('div.day', null, 'No messages in this chat.'));
  const months = [], first = when(x.pages[0].from), last = when(x.pages[x.pages.length - 1].to);
  for (let d = new Date(last.getFullYear(), last.getMonth(), 1); d >= new Date(first.getFullYear(), first.getMonth(), 1); d = new Date(d.getFullYear(), d.getMonth() - 1, 1)) months.push(d);
  $('months').append(...months.map(d => h('option', { value: String(BigInt(Math.max(d.getTime() - 1420070400000, 0)) << 22n) }, d.toLocaleDateString([], { month: 'long', year: 'numeric' }))));
  $('months').addEventListener('change', () => goTo($('months').value, true));
  await show(x.pages.length - 1); chat.scrollTop = chat.scrollHeight; chat.focus(); more();
}
