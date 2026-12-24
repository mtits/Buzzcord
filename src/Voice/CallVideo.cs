using System;
using System.Collections.Generic;
using System.Threading.Tasks;

namespace Buzzcord
{
    // The video half of a call. Cameras travel on the call's own connection. Every screen share is
    // a connection of its own, which Discord calls a stream: we ask the main gateway for it, and it
    // tells us where to connect. Both come back by themselves after the call does.
    public sealed partial class VoiceCall
    {
        // Our screen share, or one we're watching.
        sealed class Share
        {
            public string Owner, Key, RtcServer, Endpoint, Token;
            public bool Own, Live, Asking;
            public VoiceConnection Conn;
            public int Line, Tries;          // Line counts attempts, so news about an old one is ignored
            public DateTime LostAt, LiveAt;
        }

        const int CameraBitrate = 2500000;
        const ulong StreamAudio = 1UL << 63;   // a share's sound plays next to its owner's voice

        readonly List<Share> shares = new List<Share>();
        bool showing, cameraOn, videoRefused;
        int cameraWidth, cameraHeight, screenWidth, screenHeight, failedWithVideo;

        // "<user>" for a camera, "s<user>" for a screen; then the picture, whether it's a full one, and
        // its time. Any thread. The other two say what the encoder should do (true: the screen's).
        public event Action<string, byte[], bool, uint> Picture;
        public event Action<bool> KeyframeWanted;
        public event Action<bool, int> BitrateWanted;
        public event Action<string> Notice;    // something the user should know (UI thread)

        string Me { get { return Session.Me != null ? Session.Me.Id : ""; } }
        public bool CameraOn { get { return cameraOn && !ended; } }
        public bool Sharing { get { return Find(Me) != null; } }
        public bool IsLive(string owner) { var s = Find(owner); return s != null && s.Live; }
        public bool IsWatching(string owner) { return owner != Me && Find(owner) != null; }

        public bool HasCamera(string userId)
        {
            VoiceState s;
            return userId == Me ? CameraOn : Session.VoiceStates.TryGetValue(userId, out s) && s.ChannelId == ChannelId && s.SelfVideo;
        }

        public bool HasScreen(string userId)
        {
            VoiceState s;
            return userId == Me ? Sharing : Session.VoiceStates.TryGetValue(userId, out s) && s.ChannelId == ChannelId && s.SelfStream;
        }

        // Discord's own limits for sharing: 1080p with Nitro or on a boosted server, else 720p.
        public int MaxScreenHeight
        {
            get
            {
                Guild g;
                bool boosted = Session.Guilds.TryGetValue(GuildId ?? "", out g) && g.PremiumTier >= 2;
                int nitro = Session.Me != null ? Session.Me.PremiumType : 0;
                return boosted || nitro == 1 || nitro == 2 ? 1080 : 720;
            }
        }

        // A window shows this call, so other people's video should come in.
        public void ShowVideo(bool on)
        {
            showing = on;
            if (conn != null) conn.WantVideo(on);
            if (!on) foreach (var s in shares.ToArray()) if (!s.Own) StopWatching(s.Owner);
        }

        // ---- camera ----

        public void SetCamera(bool on, int width, int height)
        {
            if (ended) return;
            cameraWidth = width;
            cameraHeight = height;
            bool changed = on != cameraOn;
            cameraOn = on;
            Session.SelfVideo = on;
            if (conn != null)
            {
                if (on) conn.StartVideo(width, height, 30, CameraBitrate); else conn.StopVideo();
            }
            if (changed) Update();
        }

        public void SendCamera(byte[] picture, uint time) { var c = conn; if (c != null && cameraOn) c.SendPicture(picture, time); }

        // A new connection for the call: carry on where the old one was.
        void WireVideo(VoiceConnection c, Action<Action> now)
        {
            c.VideoReceived += (u, f, key, time) => { if (Picture != null) Picture(u.ToString(), f, key, time); };
            c.KeyframeWanted += () => { if (KeyframeWanted != null) KeyframeWanted(false); };
            c.BitrateWanted += bps => { if (BitrateWanted != null) BitrateWanted(false, bps); };
            c.VideoChanged += () => now(Raise);
        }

        void VideoAgain(VoiceConnection c, bool first)
        {
            failedWithVideo = 0;
            c.WantVideo(showing);
            if (cameraOn)
            {
                if (c.CanSendVideo) c.StartVideo(cameraWidth, cameraHeight, 30, CameraBitrate);
                else
                {
                    SetCamera(false, 0, 0);
                    if (Notice != null) Notice("The call came back without video, so your camera is off.");
                }
            }
            if (!first) foreach (var s in shares.ToArray()) Again(s, "the call reconnected");
        }

        // Talking matters more than video: if the voice server keeps refusing us with it, go without.
        void VideoFailed()
        {
            if (videoRefused || ++failedWithVideo < 3) return;
            videoRefused = true;
            Program.Log("call: trying without video");
        }

        // The page couldn't show someone's picture and needs a full one.
        public void RestartPicture(string tile)
        {
            bool screen = tile.StartsWith("s");
            var share = screen ? Find(tile.Substring(1)) : null;
            var c = screen ? share != null ? share.Conn : null : conn;
            ulong u;
            if (c != null && ulong.TryParse(screen ? tile.Substring(1) : tile, out u)) c.RestartVideo(u);
        }

        // ---- screens ----

        Share Find(string owner) { foreach (var s in shares.ToArray()) if (s.Owner == owner) return s; return null; }

        string KeyFor(string owner) { return (GuildId != null ? "guild:" + GuildId : "call") + ":" + ChannelId + ":" + owner; }

        public void StartSharing(int width, int height)
        {
            if (ended) return;
            screenWidth = width;
            screenHeight = height;
            var s = Find(Me);
            if (s == null) Begin(Me);
            else if (s.Live) s.Conn.StartVideo(width, height, 30, ScreenBitrate);   // the shared window changed size
        }

        int ScreenBitrate { get { return screenHeight > 720 ? 6000000 : 4000000; } }

        public void SendScreen(byte[] picture, uint time)
        {
            var s = Find(Me);
            if (s != null && s.Live) s.Conn.SendPicture(picture, time);
        }

        public void StopSharing() { Finish(Find(Me), null); }
        public void Watch(string owner) { if (!ended && owner != Me && Find(owner) == null) Begin(owner); }
        public void StopWatching(string owner) { if (owner != Me) Finish(Find(owner), null); }

        void Begin(string owner)
        {
            var s = new Share { Owner = owner, Own = owner == Me, LostAt = DateTime.UtcNow };
            shares.Add(s);
            Program.Log("call: " + (s.Own ? "sharing the screen" : "watching a screen"));
            Ask(s);
            Raise();
        }

        void Tell(long op, JObj d) { Session.Gateway.Send(Json.O("op", op, "d", d)).ContinueWith(t => { var ignored = t.Exception; }); }

        // Asks Discord for the stream; the answer comes as events. Nothing within ten seconds: again.
        async void Ask(Share s)
        {
            int mine = ++s.Line;
            s.Key = KeyFor(s.Owner);   // a moderator may have moved us
            s.RtcServer = s.Endpoint = s.Token = null;
            s.Asking = true;
            if (s.Own) Tell(18, Json.O("type", GuildId != null ? "guild" : "call", "guild_id", GuildId, "channel_id", ChannelId, "preferred_region", null));
            else Tell(20, Json.O("stream_key", s.Key));
            await Task.Delay(10000).ConfigureAwait(true);
            if (!ended && mine == s.Line && s.Conn == null && shares.Contains(s)) Again(s, "no answer from Discord");
        }

        async void Again(Share s, string why)
        {
            if (ended || !shares.Contains(s)) return;
            Program.Log("call: the " + (s.Own ? "screen share" : "watched screen") + " starts over: " + why);
            int mine = ++s.Line;
            bool wasLive = s.Live;
            Drop(s);
            s.Asking = false;
            if (wasLive && DateTime.UtcNow - s.LiveAt > Settled) s.Tries = 0;
            if (wasLive || s.Tries == 0) s.LostAt = DateTime.UtcNow;
            Raise();
            if (s.LiveAt == DateTime.MinValue && s.Tries >= 1 || DateTime.UtcNow - s.LostAt > GiveUp)
            {
                Finish(s, s.Own ? "Discord didn't start your screen share. You may not have permission in this channel." : "Couldn't open that screen share.");
                return;
            }
            Tell(19, Json.O("stream_key", s.Key));   // Discord may still have the old one
            await Task.Delay(Math.Min(15000, 800 << Math.Min(s.Tries++, 5))).ConfigureAwait(true);
            if (ended || mine != s.Line || !shares.Contains(s)) return;
            if (Connected) Ask(s);   // else the call asks again once it's back
        }

        void Drop(Share s)
        {
            s.Live = false;
            if (s.Conn != null) s.Conn.Stop();
            s.Conn = null;
            ulong u;
            if (audio != null && ulong.TryParse(s.Owner, out u)) audio.RemoveUser(StreamAudio | u);
        }

        void Finish(Share s, string why)
        {
            if (s == null || !shares.Remove(s)) return;
            s.Line++;
            Drop(s);
            if (s.Key != null) Tell(19, Json.O("stream_key", s.Key));
            Program.Log("call: the " + (s.Own ? "screen share" : "watched screen") + " ended" + (why != null ? ": " + why : ""));
            if (why != null && Notice != null) Notice(why);
            Raise();
        }

        void StreamNews(string what, JObj d) { Post(() => OnStream(what, d)); }

        void OnStream(string what, JObj d)
        {
            Share s = null;
            foreach (var x in shares) if (x.Key == d.Str("stream_key")) s = x;
            if (s == null || ended) return;
            if (what == "STREAM_DELETE")
            {
                if (!s.Asking) return;   // the answer to our own op 19
                string reason = d.Str("reason");
                if (d.Bool("unavailable") || s.Own && reason != "stream_full" && reason != "unauthorized") Again(s, "Discord dropped it");
                else if (reason == "stream_ended") Ended(s);
                else Finish(s, reason == "stream_full" ? "That screen share is full." : reason == "unauthorized" ? "Discord doesn't allow that screen share for this account." : null);
                return;
            }
            if (what == "STREAM_CREATE") s.RtcServer = d.Str("rtc_server_id") ?? s.RtcServer;
            else
            {
                if (d.Str("endpoint") == null || s.Conn != null && d.Str("token") == s.Token && d.Str("endpoint") == s.Endpoint) return;
                s.Endpoint = d.Str("endpoint");
                s.Token = d.Str("token");
            }
            if (s.RtcServer == null || s.Endpoint == null || what == "STREAM_CREATE" && s.Conn != null) return;
            Open(s);
        }

        // They stopped, or only lost their connection for a moment.
        async void Ended(Share s)
        {
            int mine = ++s.Line;
            Drop(s);
            s.Asking = false;
            Raise();
            await Task.Delay(3000).ConfigureAwait(true);
            if (ended || mine != s.Line || !shares.Contains(s)) return;
            if (HasScreen(s.Owner)) Again(s, "it's still on"); else Finish(s, null);
        }

        void Open(Share s)
        {
            int mine = ++s.Line;
            if (s.Conn != null) s.Conn.Stop();
            s.Live = false;
            string tile = "s" + s.Owner;
            var c = new VoiceConnection(s.Endpoint, s.RtcServer, ulong.Parse(Me), ulong.Parse(s.RtcServer) - 1, server.SessionId, s.Token, "screen");
            Action<Action> now = a => Post(() => { if (!ended && mine == s.Line) a(); });
            c.Ready += () => now(() =>
            {
                s.Live = true;
                s.LiveAt = DateTime.UtcNow;
                Program.Log("call: the " + (s.Own ? "screen share" : "watched screen") + " is live");
                if (s.Own)
                {
                    c.StartVideo(screenWidth, screenHeight, 30, ScreenBitrate);
                    Tell(22, Json.O("stream_key", s.Key, "paused", false));
                }
                else c.WantVideo(true);
                Raise();
            });
            c.Closed += code => now(() => Again(s, "connection lost (code " + code + ")"));
            c.VideoReceived += (u, f, key, time) => { if (Picture != null) Picture(tile, f, key, time); };
            c.KeyframeWanted += () => { if (KeyframeWanted != null) KeyframeWanted(true); };
            c.BitrateWanted += bps => { if (BitrateWanted != null) BitrateWanted(true, bps); };
            if (!s.Own)
            {
                ulong owner = ulong.Parse(s.Owner);
                audio.SetVolume(StreamAudio | owner, Settings.GetInt("VoiceVolume." + s.Owner, 100) / 100f);
                c.OpusReceived += (u, seq, f) => audio.Receive(StreamAudio | u, seq, f);
            }
            s.Conn = c;
            c.Start();
        }

        void EndVideo()
        {
            foreach (var s in shares.ToArray())
            {
                s.Line++;
                Drop(s);
                Tell(19, Json.O("stream_key", s.Key));
            }
            shares.Clear();
            cameraOn = false;
            Session.SelfVideo = false;
        }
    }
}
