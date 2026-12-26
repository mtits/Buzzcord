using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;

namespace Buzzcord
{
    // The one call Buzzcord is in, across all accounts (there's only one mic). Joining another
    // call, on any account, leaves this one first.
    public static class VoiceManager
    {
        public static VoiceCall Current { get; private set; }
        public static event Action Changed;     // UI thread: a call started, changed or ended
        public static bool OpenDevices = true;  // the self-test runs calls without audio devices

        public static bool IsIn(Session s, string channelId)
        {
            var c = Current;
            return c != null && c.Session == s && c.ChannelId == channelId;
        }

        // Joins a server voice channel, or a DM/group call (ringing the others if nobody's in it yet).
        public static async Task Join(Session s, Channel channel)
        {
            if (IsIn(s, channel.Id)) return;
            if (Current != null) Current.Leave();
            var call = new VoiceCall(s, channel);
            Current = call;
            call.Changed += Raise;
            Raise();
            await call.Connect().ConfigureAwait(true);
        }

        public static void Leave() { if (Current != null) Current.Leave(); }

        internal static void Ended(VoiceCall call)
        {
            if (Current != call) return;
            Current = null;
            Raise();
        }

        internal static void SetForTest(VoiceCall call) { Current = call; Raise(); }

        static void Raise() { if (Changed != null) Changed(); }

        // ---- settings ----

        public static bool PushToTalk { get { return Settings.GetBool("VoicePushToTalk", false); } }
        public static int PushToTalkKey { get { return Settings.GetInt("VoicePttKey", 0x14); } }
        public static int Sensitivity { get { return Settings.GetInt("VoiceSensitivity", -50); } }
        public static int InputGainPercent { get { return Settings.GetInt("VoiceGain", 100); } }
        public static bool JoinMuted { get { return Settings.GetBool("VoiceJoinMuted", false); } }
        public static string InputDevice { get { return Settings.Get("VoiceInputDevice", ""); } }
        public static string OutputDevice { get { return Settings.Get("VoiceOutputDevice", ""); } }

        public static void Apply(AudioEngine audio)
        {
            audio.UsePushToTalk = PushToTalk;
            audio.PushToTalkKey = PushToTalkKey;
            audio.SensitivityDb = Sensitivity;
            audio.InputGain = InputGainPercent / 100f;
        }
    }

    public sealed partial class VoiceCall
    {
        public readonly Session Session;
        public Channel Channel { get; private set; }
        public string GuildId { get { return Channel.GuildId; } }
        public string ChannelId { get { return Channel.Id; } }
        public string State = "Connecting...", Error;
        public int PingMs = -1;
        public bool Muted, Deafened, MeTalking;
        public event Action Changed;   // UI thread

        string fakeSpeaker;
        internal AudioEngine AudioForTest { get { return audio; } }
        readonly SynchronizationContext ui;
        VoiceConnection conn;
        AudioEngine audio;
        bool ended;

        public VoiceCall(Session session, Channel channel)
        {
            Session = session;
            Channel = channel;
            ui = SynchronizationContext.Current;
            Muted = VoiceManager.JoinMuted;
        }

        public bool Connected { get { return (conn != null && conn.IsReady || testConnected) && !ended; } }

        // For the self-test's screenshots: a call that looks connected, with someone talking.
        bool testConnected;
        internal void FakeForTest(string speakingUser)
        {
            testConnected = true;
            State = "Voice connected";
            PingMs = 38;
            fakeSpeaker = speakingUser;
        }
        public bool Encrypted { get { return conn != null && conn.Dave.ProtocolVersion > 0 && conn.Dave.Established; } }
        // Connected, but the end-to-end group isn't set up yet: no one can hear anyone until it is.
        // Alone in the call there's nothing to set up: Discord makes the group when a second person joins.
        public bool Securing { get { return Connected && conn != null && conn.Dave.ProtocolVersion > 0 && !conn.Dave.Established && Participants.Count > 1; } }
        public string PrivacyCode { get { return conn != null ? conn.Dave.PrivacyCode : null; } }

        public string Title
        {
            get
            {
                if (Channel.IsPrivate) return "Call with " + Session.ChannelTitle(Channel);
                Guild g;
                return "#" + Channel.Name + (Session.Guilds.TryGetValue(GuildId ?? "", out g) ? " — " + g.Name : "");
            }
        }

        // Everyone in the call, us included.
        public List<string> Participants
        {
            get
            {
                var list = Session.VoiceMembers(ChannelId);
                if (Session.Me != null && !list.Contains(Session.Me.Id) && !ended) list.Insert(0, Session.Me.Id);
                return list;
            }
        }

        // Their sound is playing here. Not Discord's own "speaking" message: that comes once when they
        // join and stays, so everyone looked like they were talking even when nothing could be heard.
        public bool IsSpeaking(string userId)
        {
            if (Session.Me != null && userId == Session.Me.Id) return MeTalking && !Muted;
            ulong u;
            if (!ulong.TryParse(userId, out u)) return false;
            return userId == fakeSpeaker || audio != null && audio.IsPlaying(u);
        }

        void Post(Action a)
        {
            if (ui == null) lock (this) a();   // the self-test
            else ui.Post(_ => a(), null);
        }

        void Raise() { if (Changed != null) Changed(); }

        // ---- staying connected ----
        // A call lasts until the user leaves, Discord removes us, or five minutes pass without a
        // connection. Whatever else happens, the answer is the same: ask Discord for a new voice
        // session and connect to it. `line` counts sessions, so news about an old one is ignored.

        static readonly TimeSpan GiveUp = TimeSpan.FromMinutes(5), Settled = TimeSpan.FromSeconds(30);
        int line, tries, repairs;
        DateTime lostAt, readyAt;
        VoiceServer server;

        internal async Task Connect()
        {
            Program.Log("call: joining " + (Channel.IsPrivate ? "a private call" : "a voice channel"));
            Session.VoiceServerChanged += Moved;
            Session.VoiceForgotten += Forgotten;
            Session.VoiceRemoved += Removed;
            Session.StreamNews += StreamNews;
            try
            {
                bool startCall = Channel.IsPrivate && Session.VoiceMembers(ChannelId).Count == 0;
                audio = new AudioEngine { Muted = Muted, Deafened = Deafened };
                VoiceManager.Apply(audio);
                foreach (var uid in Session.VoiceMembers(ChannelId))
                {
                    ulong u;
                    if (ulong.TryParse(uid, out u)) audio.SetVolume(u, Settings.GetInt("VoiceVolume." + uid, 100) / 100f);
                }
                audio.FrameReady += f => { var c = conn; if (c != null) c.SendOpus(f); };
                audio.TransmittingChanged += t => { var c = conn; if (c != null) c.SetSpeaking(t); Post(() => { MeTalking = t; Raise(); }); };
                audio.PlayingChanged += () => Post(() => { if (!ended) Raise(); });
                audio.DevicesChanged += problem => Post(() => { if (ended) return; Error = problem; Raise(); });
                int mine = ++line;
                var found = await Session.JoinVoice(GuildId, ChannelId, Muted, Deafened, () => !ended && mine == line).ConfigureAwait(true);
                if (ended || mine != line) return;
                Open(found);
                if (startCall)
                {
                    try { await Session.RingCall(ChannelId).ConfigureAwait(true); }
                    catch (Exception ex) { Program.Log("ring: " + ex.Message); }
                }
            }
            catch (Exception ex)
            {
                if (ended) return;
                var leave = Session.SetVoice(GuildId, null, false, false).ContinueWith(t => { var ignored = t.Exception; });
                End("Couldn't join: " + ex.Message);
            }
        }

        // Connects to a voice server, instead of the one we had if any.
        void Open(VoiceServer to)
        {
            int mine = ++line;
            if (conn != null) conn.Stop();
            server = to;
            var c = new VoiceConnection(to.Endpoint, to.ServerId, ulong.Parse(Session.Me.Id), ulong.Parse(ChannelId), to.SessionId, to.Token, videoRefused ? null : "video");
            Action<Action> now = a => Post(() => { if (!ended && mine == line) a(); });
            c.OpusReceived += (u, seq, f) => audio.Receive(u, seq, f);
            WireVideo(c, now);
            bool up = false;
            c.Ready += () => now(() =>
            {
                bool first = readyAt == DateTime.MinValue;
                up = true;
                readyAt = DateTime.UtcNow;
                Program.Log(first ? "call: connected" : "call: connected again");
                if (MeTalking) c.SetSpeaking(true);
                VideoAgain(c, first);
                if (!first) return;
                if (VoiceManager.OpenDevices) audio.Start(VoiceManager.InputDevice, VoiceManager.OutputDevice);
                Sounds.Joined();
            });
            c.StateChanged += st => now(() => { State = st == "Connected" ? "Voice connected" : readyAt == DateTime.MinValue ? st : "Reconnecting..."; Raise(); });
            c.Closed += code => now(() => { if (!up && code >= 4000) VideoFailed(); Lost(code); });
            c.Ping += ms => now(() => { PingMs = ms; Raise(); });
            c.UserLeft += u => { audio.RemoveUser(u); now(Raise); };
            c.Dave.StateChanged += () => now(Raise);
            conn = c;
            c.Start();
        }

        async void Lost(int code)
        {
            Program.Log("call: lost the voice session (code " + code + ")");
            int mine = line;
            State = "Reconnecting...";
            Raise();
            if (code == 4014 || code == 4022)
            {
                // Removed, moved, or the call is over. The main gateway says which, a moment before or after.
                await Task.Delay(2000).ConfigureAwait(true);
                if (ended || mine != line) return;
                if (Session.Gateway.Connected && !Session.InVoice(ChannelId)) { End(code == 4014 ? "Disconnected (removed from the call)" : "The call ended"); return; }
            }
            // Connected but silent: worth starting over, but not forever if someone else's app is at fault.
            if (code == -1 && ++repairs > 5) { End("Disconnected (the call's audio couldn't be repaired)"); return; }
            Redial();
        }

        async void Redial()
        {
            int mine = ++line;
            if (conn != null) conn.Stop();
            conn = null;
            State = "Reconnecting...";
            Raise();
            if (tries == 0 || readyAt > lostAt && DateTime.UtcNow - readyAt > Settled) { tries = 0; lostAt = DateTime.UtcNow; }
            while (true)
            {
                await Task.Delay(Math.Min(15000, 500 << Math.Min(tries++, 5))).ConfigureAwait(true);
                if (ended || mine != line) return;
                if (DateTime.UtcNow - lostAt > GiveUp)
                {
                    var leave = Session.SetVoice(GuildId, null, false, false).ContinueWith(t => { var ignored = t.Exception; });
                    End("Disconnected (no connection for five minutes)");
                    return;
                }
                try
                {
                    Program.Log("call: joining again, try " + tries);
                    var found = await Session.JoinVoice(GuildId, ChannelId, Muted, Deafened, () => !ended && mine == line).ConfigureAwait(true);
                    if (!ended && mine == line) Open(found);
                    return;
                }
                catch (Exception ex)
                {
                    if (ended || mine != line) return;
                    Program.Log("call: " + ex.Message);
                }
            }
        }

        void Moved(VoiceServer to)
        {
            if (ended || server != null && to.Token == server.Token && to.Endpoint == server.Endpoint && to.ChannelId == ChannelId) return;
            Program.Log("call: Discord moved it to another " + (to.ChannelId == ChannelId ? "server" : "channel"));
            Channel = Session.FindChannel(to.ChannelId) ?? Channel;
            State = "Reconnecting...";
            Open(to);
            Raise();
        }

        void Forgotten()
        {
            if (ended) return;
            Program.Log("call: the main connection started over");
            Redial();
        }

        async void Removed()
        {
            // While our own connection is down this only says Discord noticed; Redial takes care of it.
            if (ended || conn == null || !conn.Online) return;
            int mine = line;
            await Task.Delay(2000).ConfigureAwait(true);
            if (!ended && mine == line && !Session.InVoice(ChannelId)) End("Disconnected (removed from the call)");
        }

        public void SetMuted(bool muted)
        {
            Muted = muted;
            if (!muted && Deafened) Deafened = false;   // unmuting also undeafens, as in Discord
            Update();
        }

        public void SetDeafened(bool deafened)
        {
            Deafened = deafened;
            if (deafened) Muted = true;
            else Muted = VoiceManager.JoinMuted && Muted;
            Update();
        }

        void Update()
        {
            if (audio != null) { audio.Muted = Muted; audio.Deafened = Deafened; }
            if (!ended && conn != null) Session.SetVoice(GuildId, ChannelId, Muted, Deafened).ContinueWith(t => { var ignored = t.Exception; });
            Raise();
        }

        public void SetVolume(string userId, int percent)
        {
            Settings.SetInt("VoiceVolume." + userId, percent);
            Settings.Save();
            ulong u;
            if (audio != null && ulong.TryParse(userId, out u)) audio.SetVolume(u, percent / 100f);
        }

        // Settings changed while in the call.
        // devices: a different mic or speakers, so open them again (a short gap in the call).
        public void ApplySettings(bool devices = true)
        {
            if (audio == null) return;
            VoiceManager.Apply(audio);
            if (devices && VoiceManager.OpenDevices && Connected) audio.Start(VoiceManager.InputDevice, VoiceManager.OutputDevice);
            Raise();
        }

        public void Leave()
        {
            if (ended) return;
            Session.SetVoice(GuildId, null, false, false).ContinueWith(t => { var ignored = t.Exception; });
            End("Disconnected");
        }

        void End(string why)
        {
            if (ended) return;
            ended = true;
            State = why;
            Program.Log("call: " + why);
            Session.VoiceServerChanged -= Moved;
            Session.VoiceForgotten -= Forgotten;
            Session.VoiceRemoved -= Removed;
            Session.StreamNews -= StreamNews;
            EndVideo();
            Session.VoiceOver();
            if (conn != null) conn.Stop();
            if (audio != null) audio.Dispose();
            if (why != null && why.StartsWith("Couldn't")) Error = why;
            Sounds.Left();
            Raise();
            VoiceManager.Ended(this);
        }
    }
}
