'use strict';
// H.264 in and out of the page: a camera or screen becomes encoded pictures, and other people's
// pictures become frames on a canvas. Sending them is Buzzcord's job (CallWindow.cs).

const toBase64 = b => { if (b.toBase64) return b.toBase64(); let s = ''; for (let i = 0; i < b.length; i += 32768) s += String.fromCharCode.apply(null, b.subarray(i, i + 32768)); return btoa(s); };
const fromBase64 = s => { if (Uint8Array.fromBase64) return Uint8Array.fromBase64(s); const t = atob(s), b = new Uint8Array(t.length); for (let i = 0; i < t.length; i++) b[i] = t.charCodeAt(i); return b; };

// Films a track. onsize(w, h) comes before the first picture and when a shared window is resized.
class Sender {
  constructor(track, max, send, onsize, onfail) {
    Object.assign(this, { track, max, send, onsize, onfail, bps: 1500000, wantKey: true, last: null, lastAt: 0, size: '', soft: false, errors: 0 });
    this.reader = new MediaStreamTrackProcessor({ track, maxBufferSize: 2 }).readable.getReader();
    this.pump();
    // A still screen gives no frames; people who just joined, or lost some, need one anyway.
    this.idle = setInterval(() => { if (this.last && performance.now() - this.lastAt > (this.wantKey ? 100 : 900)) this.encode(this.last.clone()); }, 150);
  }
  async pump() {
    try {
      for (;;) {
        const { value, done } = await this.reader.read();
        if (done || this.stopped) { if (value) value.close(); return; }
        if (performance.now() - this.lastAt < 30) { this.keep(value); continue; }   // 30 a second is plenty
        this.keep(value.clone()); await this.encode(value);
      }
    } catch (e) { if (!this.stopped) this.onfail(e); }
  }
  keep(f) { if (this.last) this.last.close(); this.last = f; }
  async configure(f) {
    const { displayWidth: w, displayHeight: h } = f, k = Math.min(1, this.max * 16 / 9 / w, this.max / h), even = x => Math.max(2, Math.round(x * k / 2) * 2);
    const width = even(w), height = even(h), level = width * height > 1280 * 720 ? '28' : '1f';
    let found = null;
    // The plain profile every phone and browser reads, then the ones above it.
    for (const profile of ['42e0', '4200', '4d00', '6400']) {
      const c = { codec: 'avc1.' + profile + level, width, height, bitrate: this.bps, framerate: 30, latencyMode: 'realtime', avc: { format: 'annexb' }, hardwareAcceleration: this.soft ? 'prefer-software' : 'no-preference' };
      if ((await VideoEncoder.isConfigSupported(c)).supported) { found = c; break; }
    }
    if (!found) throw new Error('This PC can’t encode video.');
    if (this.stopped) return;
    if (this.enc && this.enc.state !== 'closed') this.enc.close();
    this.enc = new VideoEncoder({
      output: c => { const b = new Uint8Array(c.byteLength); c.copyTo(b); this.errors = 0; if (!this.stopped) this.send(b, Math.round(c.timestamp * .09) % 4294967296); },
      error: e => { this.enc = null; this.soft = true; if (++this.errors > 5) this.onfail(e); }
    });
    this.enc.configure(found); this.config = found; this.wantKey = true;
    if (this.size !== width + 'x' + height) { this.size = width + 'x' + height; this.onsize(width, height); }
  }
  async encode(f) {
    if (this.busy) { f.close(); return; }
    this.busy = true;
    try {
      const shape = f.displayWidth + 'x' + f.displayHeight;
      if (!this.enc || this.enc.state === 'closed' || shape !== this.shape) { this.shape = shape; await this.configure(f); }
      if (this.stopped || this.enc.encodeQueueSize > 2) return;
      this.lastAt = performance.now();
      const g = new VideoFrame(f, { timestamp: Math.round(this.lastAt * 1000) }), keyFrame = this.wantKey;
      this.wantKey = false; this.enc.encode(g, { keyFrame }); g.close();
    } catch (e) { this.enc = null; if (++this.errors > 5) this.onfail(e); }
    finally { f.close(); this.busy = false; }
  }
  rate(bps) { this.bps = bps; if (this.enc && this.enc.state === 'configured') { this.config = { ...this.config, bitrate: bps }; this.enc.configure(this.config); } }
  key() { this.wantKey = true; }
  stop() {
    this.stopped = true; clearInterval(this.idle); this.reader.cancel().catch(() => { }); this.track.stop();
    if (this.enc && this.enc.state !== 'closed') this.enc.close();
    if (this.last) this.last.close(); this.last = null;
  }
}

// Shows someone's pictures on a canvas. restart(): the next one has to be a full picture.
class Receiver {
  constructor(canvas, restart, onfirst) { Object.assign(this, { canvas, restart, onfirst, codec: '', shown: 0, needKey: true, soft: false }); this.ctx = canvas.getContext('2d'); }
  picture(key, time, data) {
    if (this.needKey && !key) return;
    try {
      if (key) {
        const codec = Receiver.codecOf(data) || this.codec || 'avc1.42e01f';
        if (!this.dec || this.dec.state !== 'configured' || codec !== this.codec) this.open(codec);
        this.needKey = false;
      }
      if (this.dec.decodeQueueSize > 30) { this.fail(); return; }
      this.dec.decode(new EncodedVideoChunk({ type: key ? 'key' : 'delta', timestamp: Math.round(time / .09), data }));
    } catch (e) { this.fail(); }
  }
  static codecOf(b) {
    for (let i = 0; i + 7 < b.length; i++) if (!b[i] && !b[i + 1] && b[i + 2] === 1 && (b[i + 3] & 31) === 7) return 'avc1.' + [b[i + 4], b[i + 5], b[i + 6]].map(x => x.toString(16).padStart(2, '0')).join('');
    return '';
  }
  open(codec) {
    this.close(); this.codec = codec;
    this.dec = new VideoDecoder({ output: f => this.show(f), error: () => { this.soft = !this.soft; this.fail(); } });
    this.dec.configure({ codec, optimizeForLatency: true, hardwareAcceleration: this.soft ? 'prefer-software' : 'no-preference' });
  }
  fail() { this.needKey = true; this.close(); this.restart(); }
  show(f) {
    if (this.next) this.next.close(); this.next = f;
    if (!this.waiting) { this.waiting = true; requestAnimationFrame(() => this.draw()); }
  }
  draw() {
    this.waiting = false; const f = this.next, c = this.canvas; this.next = null; if (!f) return;
    if (c.width !== f.displayWidth || c.height !== f.displayHeight) { c.width = f.displayWidth; c.height = f.displayHeight; }
    this.ctx.drawImage(f, 0, 0, c.width, c.height); f.close();
    if (!this.shown++) this.onfirst();
  }
  close() { if (this.dec && this.dec.state !== 'closed') this.dec.close(); this.dec = null; if (this.next) { this.next.close(); this.next = null; } }
}
