using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Threading;

namespace Buzzcord
{
    // Video without a camera: made-up pictures through encryption, packets, loss and reconnects.
    // The real camera, encoder and decoder are tried in RenderCall.
    static partial class SelfTest
    {
        const string TestSps = "6742c01f8c8d405005bb0110000003001000000303c0f1831";   // 1280 x 720

        // Settings, then a picture part with a valid header and noise. Never two zeros in a row.
        static byte[] FakePicture(bool key, int size, int seed)
        {
            var noise = new byte[size];
            new Random(seed).NextBytes(noise);
            for (int i = 0; i < size; i++) if (noise[i] == 0) noise[i] = 1;
            var w = new TlsWriter();
            if (key) w.U32(1).Raw(H264.RewriteSps(Hex.Decode(TestSps))).U32(1).Raw(Hex.Decode("68ce3c80"));
            return w.U32(1).U8(key ? 0x65 : 0x41).U8(0x88).U8(0x84).Raw(noise).ToArray();
        }

        static bool Contains(byte[] all, byte[] part)
        {
            for (int i = 0; i + part.Length <= all.Length; i++) if (Bytes.Equal(all, i, part, 0, part.Length)) return true;
            return false;
        }

        static string VideoEncryptionTest()
        {
            var secret = Mls.Random(16);
            var enc = new FrameEncryptor(new HashRatchet(secret));
            var dec = new FrameDecryptor(new HashRatchet(secret), DateTime.UtcNow.AddSeconds(-5));
            for (int i = 0; i < 300; i++)
            {
                var frame = FakePicture(i % 30 == 0, 20 + i * 37, i);
                var hidden = enc.EncryptVideo(frame);
                Assert(hidden != null, "couldn't encrypt picture " + i);
                Assert(H264.Nals(hidden).Count == H264.Nals(frame).Count, "encryption made a false start code in picture " + i);
                Assert(!Contains(hidden, Bytes.Slice(frame, frame.Length - 16, 16)), "picture " + i + " is readable");
                var parsed = DaveFrame.Parse(hidden);
                Assert(parsed != null && parsed.Clear.Count > 0, "picture " + i + " has no readable parts");
                var back = dec.Decrypt(parsed, hidden, DateTime.UtcNow.AddSeconds(i / 30.0));
                Assert(back != null && Bytes.Equal(back, frame), "picture " + i + " came back different");
            }
            // The readable parts are sealed too: changing one has to be noticed.
            var sealedFrame = enc.EncryptVideo(FakePicture(true, 900, 1));
            sealedFrame[6] ^= 1;
            Assert(dec.Decrypt(DaveFrame.Parse(sealedFrame), sealedFrame, DateTime.UtcNow.AddSeconds(20)) == null, "a changed header wasn't noticed");
            // Short start codes come out long.
            var shortCodes = Hex.Decode("0000016588844142434445");
            var opened = enc.EncryptVideo(shortCodes);
            opened = dec.Decrypt(DaveFrame.Parse(opened), opened, DateTime.UtcNow.AddSeconds(20));
            Assert(Hex.Encode(opened) == "000000016588844142434445", "short start code: " + Hex.Encode(opened));

            // SPS: rewriting twice changes nothing more, and everything before the extra settings stays.
            var sps = Hex.Decode(TestSps);
            var once = H264.RewriteSps(sps);
            Assert(!Bytes.Equal(once, sps) && Bytes.Equal(once, H264.RewriteSps(once)), "SPS rewrite isn't stable: " + Hex.Encode(once));
            Assert(Hex.Encode(once).StartsWith("6742c01f8c8d405005b"), "SPS size settings changed: " + Hex.Encode(once));

            var big = FakePicture(true, 200000, 9);
            var clock = Stopwatch.StartNew();
            for (int i = 0; i < 10; i++) enc.EncryptVideo(big);
            double speed = 2.0 / clock.Elapsed.TotalSeconds;
            Assert(speed > 5, "encryption is too slow for video: " + speed.ToString("0.0") + " MB/s");
            return speed.ToString("0") + " MB/s; a 6 Mbit/s share needs under 1";
        }

        static string VideoLossTest()
        {
            var sender = new VideoSender(5, 6);
            var receiver = new VideoReceiver(1, 5);
            var got = new List<byte[]>();
            var asked = new List<ushort>();
            int keyframes = 0;
            receiver.Picture = (f, key, time) => got.Add(f);
            receiver.Missing = lost => { foreach (var s in Rtcp.Read(Rtcp.Nack(1, 5, lost), 5).Lost) asked.Add(s); };
            receiver.WantsKeyframe = () => keyframes++;
            var now = DateTime.UtcNow;
            var dice = new Random(4);
            var frames = new List<byte[]>();
            int packets = 0, lostCount = 0;
            for (int i = 0; i < 200; i++)
            {
                var frame = FakePicture(i == 0, i % 7 == 0 ? 9000 : 700, i);
                frames.Add(frame);
                var cut = sender.Cut(frame, (uint)(i * 3000), now);
                foreach (var p in cut) Assert(p.Payload.Length <= 1200, "packet too big: " + p.Payload.Length);
                if (cut.Count > 2 && i % 3 == 0) { var x = cut[0]; cut[0] = cut[1]; cut[1] = x; }   // out of order
                foreach (var p in cut)
                {
                    packets++;
                    if (i > 0 && dice.Next(100) < 10) { lostCount++; continue; }
                    receiver.Add(p, now);
                }
                now = now.AddMilliseconds(33);
                receiver.Tick(now);
                foreach (var s in asked)
                {
                    var again = sender.Again(s, now);
                    if (again != null && dice.Next(100) >= 10) receiver.AddRepaired(again, now);
                }
                asked.Clear();
            }
            for (int i = 0; i < 20; i++)
            {
                now = now.AddMilliseconds(70);
                receiver.Tick(now);
                foreach (var s in asked) { var again = sender.Again(s, now); if (again != null) receiver.AddRepaired(again, now); }
                asked.Clear();
            }
            Assert(got.Count >= 199, "only " + got.Count + " of 200 pictures arrived with 10% loss");
            for (int i = 0; i < got.Count; i++) Assert(Bytes.Equal(got[i], frames[i]), "picture " + i + " is damaged");
            Assert(keyframes == 0, "asked for a full picture though everything could be repaired");

            // Loss nobody repairs: ask for a full picture, then go on from there.
            int before = got.Count;
            var broken = sender.Cut(FakePicture(false, 5000, 1), 900000, now);
            broken.RemoveAt(2);
            foreach (var p in broken) receiver.Add(p, now);
            for (int i = 0; i < 12; i++) { now = now.AddMilliseconds(60); receiver.Tick(now); }
            Assert(keyframes > 0 && got.Count == before, "a hopeless picture has to end in asking for a full one");
            foreach (var p in sender.Cut(FakePicture(false, 500, 2), 903000, now)) receiver.Add(p, now);
            Assert(got.Count == before, "showed a picture that needs the lost one");
            foreach (var p in sender.Cut(FakePicture(true, 5000, 3), 906000, now)) receiver.Add(p, now);
            Assert(got.Count == before + 1, "didn't go on after the full picture");

            // STAP-A, which other apps use for the settings.
            var stap = new VideoReceiver(1, 9);
            byte[] whole = null;
            stap.Picture = (f, key, time) => whole = f;
            stap.Add(new RtpPacket { Seq = 65535, Payload = Hex.Decode("780002674200" + "0968ce") }, now);
            stap.Add(new RtpPacket { Seq = 0, Marker = true, Payload = Hex.Decode("658884aa") }, now);
            Assert(whole == null, "a malformed bundle was accepted");
            stap.Add(new RtpPacket { Seq = 1, Timestamp = 1, Payload = Hex.Decode("780003674201" + "000268ce") }, now);
            stap.Add(new RtpPacket { Seq = 2, Timestamp = 1, Marker = true, Payload = Hex.Decode("658884aa") }, now);
            Assert(whole != null && Hex.Encode(whole) == "00000001674201" + "0000000168ce" + "00000001658884aa", "bundled settings: " + (whole != null ? Hex.Encode(whole) : "nothing"));

            // Feedback, and how much video to send.
            Assert(Rtcp.Read(Rtcp.Pli(1, 5), 5).WantsKeyframe && !Rtcp.Read(Rtcp.Pli(1, 5), 6).WantsKeyframe, "PLI");
            double limit = Rtcp.Read(Rtcp.Remb(1, 3000000, new List<uint> { 5 }), 5).BitsPerSecond ?? 0;
            Assert(Math.Abs(limit - 3000000) < 30000, "REMB: " + limit);
            var pilot = new BitratePilot(150000, 2500000);
            for (int i = 0; i < 5; i++) pilot.Lost(0.3);
            Assert(pilot.Current < 700000, "didn't slow down for a bad line: " + pilot.Current);
            for (int i = 0; i < 40; i++) pilot.Lost(0);
            Assert(pilot.Current == 2500000, "didn't recover: " + pilot.Current);
            return lostCount + " of " + packets + " packets lost, all " + got.Count + " pictures intact";
        }

        // The other person in the call, with the same engine.
        sealed class Friend : IDisposable
        {
            public readonly VoiceConnection Line;
            public volatile int Pictures;
            public volatile byte[] Last;
            volatile bool up;

            public Friend(FakeDiscord d, string room, string kind)
            {
                Line = new VoiceConnection(d.Endpoint, room, 200, 1, "vs2", "f", kind);
                Line.Ready += () => { Line.WantVideo(true); up = true; };
                Line.VideoReceived += (u, f, key, time) => { if (u == 100) { Last = f; Pictures++; } };
                Line.Start();
                Until("the friend never connected", 5, () => up);
            }

            public void Dispose() { Line.Dispose(); }
        }

        // Films a made-up picture 30 times a second into `send` until disposed.
        sealed class FakeCamera : IDisposable
        {
            readonly Timer timer;
            volatile bool key = true;
            int n;
            public volatile int Keyframes;

            public FakeCamera(Action<byte[], uint> send)
            {
                timer = new Timer(x =>
                {
                    lock (this)
                    {
                        int i = n++;
                        bool full = key;
                        key = false;
                        if (full) Keyframes++;
                        send(FakePicture(full, full ? 20000 : 3000, i), (uint)(i * 3000));
                    }
                }, null, 0, 33);
            }

            public void Key() { key = true; }
            public void Dispose() { timer.Dispose(); }
        }

        static void Flows(string what, int seconds, Func<int> count)
        {
            int from = count();
            Until(what, seconds, () => count() > from + 15);
        }

        static string VideoCameraTest()
        {
            string told = null;
            InCall((d, call) =>
            {
                using (var friend = new Friend(d, "900", "video"))
                {
                    int seen = 0;
                    call.Picture += (tile, f, key, time) => { if (tile == "200") seen++; };
                    call.ShowVideo(true);
                    using (var camera = new FakeCamera(call.SendCamera))
                    using (var theirs = new FakeCamera(friend.Line.SendPicture))
                    {
                        call.KeyframeWanted += screen => camera.Key();
                        friend.Line.KeyframeWanted += theirs.Key;
                        call.SetCamera(true, 1280, 720);
                        friend.Line.StartVideo(1280, 720, 30, 2500000);
                        Flows("the friend never saw our camera", 5, () => friend.Pictures);
                        Flows("we never saw the friend's camera", 5, () => seen);

                        d.LosePercent = 8;
                        Flows("video stopped at 8% packet loss", 6, () => friend.Pictures);
                        Flows("their video stopped at 8% packet loss", 6, () => seen);
                        d.LosePercent = 0;

                        // Everything that happens to a call happens to its video.
                        d.Drop();
                        Until("no resume", 8, () => d.Resumes > 0 && Up(call));
                        Flows("our camera didn't come back after a dropped connection", 8, () => friend.Pictures);
                        Flows("their camera didn't come back after a dropped connection", 8, () => seen);
                        d.CloseWith(4006);
                        Until("no new session", 12, () => d.Joins >= 2 && Up(call));
                        Flows("our camera didn't come back in a new session", 8, () => friend.Pictures);
                        Flows("their camera didn't come back in a new session", 8, () => seen);
                        told = d.Lost + " packets lost on the way, " + friend.Pictures + " and " + seen + " pictures seen, through a resume and a new session";

                        call.SetCamera(false, 0, 0);
                        Thread.Sleep(300);
                        int after = friend.Pictures;
                        Thread.Sleep(400);
                        Assert(friend.Pictures == after && !call.Session.SelfVideo, "the camera is off but pictures still go out");
                    }
                }
            });
            return told;
        }

        static string VideoShareTest()
        {
            return InCall((d, call) =>
            {
                call.ShowVideo(true);
                using (var screen = new FakeCamera(call.SendScreen))
                {
                    call.KeyframeWanted += s => { if (s) screen.Key(); };
                    call.StartSharing(1280, 720);
                    Until("the screen share never went live", 6, () => call.IsLive("100"));
                    string room = d.RoomOf("guild:900:914:100");
                    using (var friend = new Friend(d, room, "screen"))
                    {
                        Flows("the friend never saw our screen", 5, () => friend.Pictures);
                        d.DropRoom(room);
                        Flows("the share didn't survive a dropped connection", 10, () => friend.Pictures);
                        d.Session.Inject("STREAM_DELETE", Json.O("stream_key", "guild:900:914:100", "unavailable", true));
                        Until("the share didn't start over after an outage", 8, () => d.Shares >= 2 && call.IsLive("100"));
                        d.CloseWith(4006);   // the call itself starts over, and the share with it
                        Until("the share didn't come back with the call", 15, () => d.Shares >= 3 && Up(call) && call.IsLive("100"));
                        Flows("no picture after the call came back", 8, () => friend.Pictures);
                    }
                    call.StopSharing();
                    Assert(!call.Sharing && Up(call), "stopping the share");
                }
            });
        }

        // Watching theirs, and them stopping.
        static string VideoWatchTest()
        {
            return InCall((d, call) =>
            {
                int seen = 0;
                call.ShowVideo(true);
                call.Picture += (tile, f, key, time) => { if (tile == "s200") seen++; };
                d.Session.Inject("VOICE_STATE_UPDATE", Json.O("user_id", "200", "channel_id", "914", "guild_id", "900", "session_id", "x", "self_stream", true));
                Assert(call.HasScreen("200"), "their share isn't shown");
                call.Watch("200");
                Until("never got to their share", 6, () => call.IsLive("200"));
                using (var them = new Friend(d, d.RoomOf("guild:900:914:200"), "screen"))
                using (var screen = new FakeCamera(them.Line.SendPicture))
                {
                    them.Line.KeyframeWanted += screen.Key;
                    them.Line.StartVideo(1280, 720, 30, 4000000);
                    Flows("never saw their screen", 6, () => seen);
                }
                d.Session.Inject("VOICE_STATE_UPDATE", Json.O("user_id", "200", "channel_id", "914", "guild_id", "900", "session_id", "x"));
                d.Session.Inject("STREAM_DELETE", Json.O("stream_key", "guild:900:914:200", "reason", "stream_ended"));
                Until("still watching a share that ended", 6, () => !call.IsWatching("200"));
            });
        }

        // Not allowed to share: say so, and leave the call alone.
        static string VideoShareDeniedTest()
        {
            return InCall((d, call) =>
            {
                string notice = null;
                call.Notice += t => notice = t;
                d.IgnoreShares = true;
                call.StartSharing(1280, 720);
                Until("a share Discord ignores went on forever", 40, () => !call.Sharing);
                Assert(notice != null && Up(call), "nothing said about the refused share");
            });
        }

        // If a voice server won't have video, talking still works.
        static string VideoRefusedTest()
        {
            bool devices = VoiceManager.OpenDevices;
            var context = SynchronizationContext.Current;
            VoiceManager.OpenDevices = false;
            SynchronizationContext.SetSynchronizationContext(null);
            try
            {
                using (var d = new FakeDiscord { RefuseVideo = true })
                {
                    var join = VoiceManager.Join(d.Session, d.Session.Guilds["900"].Channels["914"]);
                    Until("no call at all without video", 20, () => VoiceManager.Current != null && Up(VoiceManager.Current));
                    return "voice only, after " + d.VideoOffers + " tries with video";
                }
            }
            finally { VoiceManager.OpenDevices = devices; SynchronizationContext.SetSynchronizationContext(context); }
        }

        // ---- the real window ----

        static void PumpUntil(string what, int seconds, Func<bool> ok)
        {
            var end = DateTime.UtcNow.AddSeconds(seconds);
            while (!ok()) { Assert(DateTime.UtcNow < end, what); Pump(50); }
        }

        static string CallScript(string js)
        {
            var w = CallWindow.ForTest;
            var t = w != null ? w.ScriptForTest(js) : null;
            if (t == null) return "";
            var end = DateTime.UtcNow.AddSeconds(10);
            while (!t.IsCompleted) { Assert(DateTime.UtcNow < end, "the call page hangs"); Pump(15); }
            return t.Result;
        }

        // How far two tiles are apart (0 to 255), and how much there is to see in the second.
        const string Compare = "(() => { const px = e => { const c = document.createElement('canvas'); c.width = 32; c.height = 18; const x = c.getContext('2d'); x.drawImage(e, 0, 0, 32, 18); return x.getImageData(0, 0, 32, 18).data; };"
            + "const a = tiles.get('A').el.querySelector('video'), b = tiles.get('B').el.querySelector('canvas'); if (!a || !b || !a.videoWidth || !b.width) return '999 0'; const p = px(a), q = px(b); let d = 0, lo = 255, hi = 0;"
            + "for (let i = 0; i < p.length; i += 4) { d += Math.abs(p[i + 1] - q[i + 1]); lo = Math.min(lo, q[i + 1]); hi = Math.max(hi, q[i + 1]); } return Math.round(d / (p.length / 4)) + ' ' + (hi - lo); })()";

        static string Alike(string ours, string theirs, string what)
        {
            string last = "";
            PumpUntil(what + " doesn't come back looking like what went out", 15, () =>
            {
                last = CallScript(Compare.Replace("'A'", "'" + ours + "'").Replace("'B'", "'" + theirs + "'")).Trim('"');
                var n = last.Split(' ');
                return n.Length == 2 && int.Parse(n[0]) < 24 && int.Parse(n[1]) > 40;
            });
            return last;
        }

        static int Shown(string tile) { int n; return int.TryParse(CallScript("(tiles.get('" + tile + "') || {}).rec ? tiles.get('" + tile + "').rec.shown : 0"), out n) ? n : 0; }

        // A whole video call in the real window: Edge films its pretend camera and screen and encodes
        // them, they go to a friend over the fake server, who sends the same back, and the window
        // decodes and shows it. Then the call breaks, and has to come back by itself.
        internal static string RenderCall(string dir)
        {
            bool devices = VoiceManager.OpenDevices;
            VoiceManager.OpenDevices = false;
            // Like in the app: the call reports on the window's thread.
            SynchronizationContext.SetSynchronizationContext(new System.Windows.Forms.WindowsFormsSynchronizationContext());
            CallWindow.ExtraArguments = "--use-fake-device-for-media-stream --use-fake-ui-for-media-stream";
            try
            {
                using (var d = new FakeDiscord())
                {
                    Action<bool, bool> alyssa = (camera, screen) => d.Session.Inject("VOICE_STATE_UPDATE", Json.O("user_id", "200", "channel_id", "914", "guild_id", "900", "session_id", "x", "self_video", camera, "self_stream", screen));
                    var join = VoiceManager.Join(d.Session, d.Session.Guilds["900"].Channels["914"]);
                    var call = VoiceManager.Current;
                    PumpUntil("no call", 8, () => call.Connected);
                    alyssa(true, false);
                    using (var friend = new Friend(d, "900", "video"))
                    {
                        friend.Line.VideoReceived += (u, f, key, time) => friend.Line.SendPicture(f, time);
                        friend.Line.KeyframeWanted += () => friend.Line.RestartVideo(100);
                        CallWindow.Open(call, "camera");
                        PumpUntil("the camera never started: " + CallScript("document.querySelector('#toasts').textContent"), 25, () => call.CameraOn);
                        friend.Line.StartVideo(1280, 720, 30, 2500000);
                        PumpUntil("the camera's pictures never arrived", 10, () => friend.Pictures > 10);
                        string cam = Alike("100", "200", "the camera");
                        Theme.ForceForTest(false);
                        Pump(400);
                        Capture(CallWindow.ForTest, System.IO.Path.Combine(dir, "call-cameras.png"));

                        d.LosePercent = 5;
                        int was = Shown("200");
                        PumpUntil("the picture froze at 5% packet loss", 15, () => Shown("200") > was + 40);
                        d.LosePercent = 0;

                        CallWindow.Toggle(call, true);
                        PumpUntil("the screen share never went live", 20, () => call.IsLive("100"));
                        alyssa(true, true);
                        using (var viewer = new Friend(d, d.RoomOf("guild:900:914:100"), "screen"))
                        {
                            PumpUntil("the shared screen never arrived", 10, () => viewer.Pictures > 5);
                            CallWindow.Open(call, "watch", "200");
                            PumpUntil("never got to the friend's share", 8, () => call.IsLive("200"));
                            using (var theirs = new Friend(d, d.RoomOf("guild:900:914:200"), "screen"))
                            {
                                viewer.Line.VideoReceived += (u, f, key, time) => theirs.Line.SendPicture(f, time);
                                theirs.Line.KeyframeWanted += () => viewer.Line.RestartVideo(100);
                                theirs.Line.StartVideo(1280, 720, 30, 4000000);
                                string scr = Alike("s100", "s200", "the screen");
                                CallScript("focused = 's200', draw()");
                                Theme.ForceForTest(true);
                                Pump(900);
                                Capture(CallWindow.ForTest, System.IO.Path.Combine(dir, "call-screen-dark.png"));

                                d.CloseWith(4006);
                                PumpUntil("the call didn't come back", 15, () => d.Joins >= 2 && call.Connected);
                                int cams = Shown("200");
                                PumpUntil("the camera didn't come back with the call", 15, () => Shown("200") > cams + 20);
                                PumpUntil("the share didn't come back with the call", 15, () => call.IsLive("100") && call.IsLive("200"));
                                int screens = Shown("s200");
                                PumpUntil("the watched screen didn't come back", 15, () => Shown("s200") > screens + 3);
                                Theme.ForceForTest(false);
                                string codec = CallScript("out.c.sender.config.codec + ' ' + out.c.sender.size + ', screen ' + out.s.sender.config.codec + ' ' + out.s.sender.size + ', ' + out.s.stream.getVideoTracks()[0].label").Trim('"');
                                CallWindow.ForTest.Close();
                                Pump(300);
                                Assert(!call.CameraOn && !call.Sharing && Up(call), "closing the window has to turn the camera and share off and keep the call");
                                return codec + "; difference and contrast: camera " + cam + ", screen " + scr;
                            }
                        }
                    }
                }
            }
            finally { VoiceManager.OpenDevices = devices; CallWindow.ExtraArguments = ""; if (CallWindow.ForTest != null) CallWindow.ForTest.Close(); }
        }

        // Windows' real screen capture, of a window made for it (nothing else on the screen is filmed):
        // allowed, encoded, and seen by a viewer. Then again and again: Edge's picker used to lock up.
        internal static string RenderRealShare()
        {
            if (Native.Hosted) return "skipped, it needs the exe itself";
            bool devices = VoiceManager.OpenDevices;
            VoiceManager.OpenDevices = false;
            SynchronizationContext.SetSynchronizationContext(new System.Windows.Forms.WindowsFormsSynchronizationContext());
            CallWindow.ExtraArguments = "--auto-select-desktop-capture-source=Buzzcord-share-test";
            CallWindow.DataFolder = "WebView2-call-share";
            try
            {
                using (var shown = new System.Windows.Forms.Form { Text = "Buzzcord-share-test", BackColor = System.Drawing.Color.SteelBlue, Size = new System.Drawing.Size(500, 360) })
                using (var d = new FakeDiscord())
                {
                    shown.Show();
                    var join = VoiceManager.Join(d.Session, d.Session.Guilds["900"].Channels["914"]);
                    var call = VoiceManager.Current;
                    PumpUntil("no call", 8, () => call.Connected);
                    CallWindow.Open(call);
                    PumpUntil("the call page never loaded", 25, () => CallScript("typeof C === 'object' && !!C") == "true");
                    Pump(800);
                    CallWindow.Toggle(call, true);
                    try { PumpUntil("not live", 15, () => call.IsLive("100")); }
                    catch (Exception) { throw new Exception("Windows' screen capture didn't start: " + CallScript("document.querySelector('#toasts').textContent + ' ' + !!out.s")); }
                    using (var viewer = new Friend(d, d.RoomOf("guild:900:914:100"), "screen"))
                        PumpUntil("nobody saw the real capture", 12, () => viewer.Pictures > 5);
                    string what = CallScript("out.s.sender.size + ' ' + out.s.stream.getVideoTracks()[0].getSettings().displaySurface").Trim('"');
                    Assert(what.EndsWith(" window"), "captured something other than the window: " + what);
                    Assert(CallWindow.ForTest.Text == call.Title, "the title didn't come back after the picker");
                    for (int i = 0; i < 12; i++)
                    {
                        CallWindow.Toggle(call, true);
                        PumpUntil("the share didn't stop, round " + i, 8, () => !call.Sharing);
                        CallWindow.Toggle(call, true);
                        PumpUntil("the picker locked up, round " + i, 12, () => call.Sharing);
                    }
                    return what + ", 13 shares";
                }
            }
            finally { VoiceManager.OpenDevices = devices; CallWindow.ExtraArguments = ""; CallWindow.DataFolder = "WebView2-call"; if (CallWindow.ForTest != null) CallWindow.ForTest.Close(); }
        }

        // After a share, Edge still starts: Windows may have marked it with a setting that stops it.
        internal static string RenderAfterShare()
        {
            using (var f = new System.Windows.Forms.Form { ShowInTaskbar = false })
            using (var v = new Microsoft.Web.WebView2.WinForms.WebView2())
            {
                f.Controls.Add(v);
                f.Show();
                CaptchaForm.UseLoader();
                var env = Microsoft.Web.WebView2.Core.CoreWebView2Environment.CreateAsync(null, System.IO.Path.Combine(Settings.Folder, "WebView2-after"));
                PumpUntil("no Edge environment", 10, () => env.IsCompleted);
                var start = v.EnsureCoreWebView2Async(env.Result);
                PumpUntil("Edge never answered", 15, () => start.IsCompleted);
                if (start.IsFaulted) throw new Exception("Edge doesn't start after a share: " + start.Exception.GetBaseException().Message);
                return "Edge starts again";
            }
        }
    }
}
