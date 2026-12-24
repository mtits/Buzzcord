using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace Buzzcord
{
    // A call has to outlive bad connections. A stand-in for Discord (main gateway answers and a
    // voice server) lets things go wrong in the ways they do for real, and the call must still be
    // connected afterwards, without the user doing anything.
    static partial class SelfTest
    {
        sealed class FakeDiscord : IDisposable
        {
            public readonly Session Session = FakeSession();
            readonly List<TcpListener> servers = new List<TcpListener>();
            readonly UdpClient udp = new UdpClient(new IPEndPoint(IPAddress.Loopback, 0));
            readonly object gate = new object();
            TcpClient open;
            volatile bool done;
            int tokens;

            public volatile int Joins, Leaves, Identifies, Resumes;   // what the app asked for
            public volatile bool AckHeartbeats = true, Online = true;
            public volatile int RejectResumeWith;                     // a close code, or 0 to accept
            public volatile int Dave, Server;                         // DAVE version; which voice server new joins get
            public volatile string LastToken;
            public string[] Others = new string[0];
            public int HeartbeatMs = 30000;

            // The video side: whoever connects to the same room gets each other's video.
            sealed class Client { public Stream Stream; public string User, Room; public uint Ssrc; public IPEndPoint At; public JObj Video; }
            readonly List<Client> clients = new List<Client>();
            readonly Dictionary<string, Client> left = new Dictionary<string, Client>();            // by session, for resuming
            readonly Dictionary<string, string> rooms = new Dictionary<string, string>();   // stream key -> its room
            readonly Random dice = new Random(5);
            uint ssrcs = 21;
            public volatile int LosePercent, Lost, Shares, VideoOffers;
            public volatile bool RefuseVideo, IgnoreShares;
            public string RoomOf(string streamKey) { lock (rooms) return rooms[streamKey]; }

            public FakeDiscord()
            {
                Session.Gateway.ForTest = Sent;
                new Thread(UdpLoop) { IsBackground = true }.Start();
                AddServer();
            }

            public int AddServer()
            {
                var t = new TcpListener(IPAddress.Loopback, 0);
                t.Start();
                servers.Add(t);
                new Thread(() => { try { while (!done) { var c = t.AcceptTcpClient(); new Thread(() => Serve(c)) { IsBackground = true }.Start(); } } catch (Exception) { } }) { IsBackground = true }.Start();
                return servers.Count - 1;
            }

            public string Endpoint { get { return "ws://127.0.0.1:" + ((IPEndPoint)servers[Server].LocalEndpoint).Port; } }

            // The main gateway: answers a join or leave the way Discord does.
            public volatile int DeafJoins;   // this many joins get no answer
            void Sent(JObj p)
            {
                if (Online && p.Long("op") >= 18) Task.Run(() => Stream(p.Long("op"), p.Obj("d")));
                if (!Online || p.Long("op") != 4) return;
                string channel = p.Obj("d").Str("channel_id");
                if (channel == null) Leaves++; else Joins++;
                if (channel != null && DeafJoins > 0) { DeafJoins--; return; }
                VoiceState now;
                Session.VoiceStates.TryGetValue("100", out now);
                if (channel != null && now != null && now.ChannelId == channel) return;   // already there: Discord says nothing
                Task.Run(() =>
                {
                    State(channel);
                    if (channel != null) SendServer();
                });
            }

            public void State(string channel) { Session.Inject("VOICE_STATE_UPDATE", Json.O("user_id", "100", "channel_id", channel, "guild_id", "900", "session_id", "vs1")); }
            public void SendServer() { Session.Inject("VOICE_SERVER_UPDATE", Json.O("token", "t" + ++tokens, "guild_id", "900", "endpoint", Endpoint)); }

            void Stream(long op, JObj d)
            {
                string key = d.Str("stream_key");
                if (op == 18) { Shares++; key = d.Str("type") + ":" + d.Str("guild_id") + ":" + d.Str("channel_id") + ":100"; }
                if (op == 19) { Session.Inject("STREAM_DELETE", Json.O("stream_key", key, "reason", "user_requested")); return; }
                if (op == 22 || IgnoreShares) return;
                string room;
                lock (rooms) if (!rooms.TryGetValue(key, out room)) rooms[key] = room = (7000 + rooms.Count).ToString();
                Session.Inject("STREAM_CREATE", Json.O("stream_key", key, "rtc_server_id", room));
                Session.Inject("STREAM_SERVER_UPDATE", Json.O("stream_key", key, "endpoint", Endpoint, "token", "s" + ++tokens));
            }

            // The screen share's connection breaks, with no goodbye.
            public void DropRoom(string room) { lock (gate) foreach (var c in clients) if (c.Room == room && c.User == "100") c.Stream.Close(); }

            void Relay(Client from, int op, JObj d)
            {
                lock (gate) foreach (var c in clients.ToArray()) if (c != from && c.Room == from.Room && c.Video != null) try { Text(c.Stream, op, d); } catch (Exception) { }
            }

            void Serve(TcpClient c)
            {
                Client me = null;
                Stream mine = null;
                try
                {
                    var s = c.GetStream();
                    mine = s;
                    var request = new StringBuilder();
                    while (!request.ToString().EndsWith("\r\n\r\n")) request.Append((char)s.ReadByte());
                    string key = null;
                    foreach (var line in request.ToString().Split('\n'))
                        if (line.StartsWith("Sec-WebSocket-Key:", StringComparison.OrdinalIgnoreCase)) key = line.Substring(18).Trim();
                    string accept;
                    using (var sha = SHA1.Create()) accept = Convert.ToBase64String(sha.ComputeHash(Encoding.ASCII.GetBytes(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")));
                    var reply = Encoding.ASCII.GetBytes("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + accept + "\r\n\r\n");
                    s.Write(reply, 0, reply.Length);
                    if (!Online) { c.Close(); return; }
                    while (!done)
                    {
                        int op;
                        var payload = ReadFrame(s, out op);
                        if (op == 8) return;
                        if (op != 1) continue;
                        var m = Json.ParseObj(Encoding.UTF8.GetString(payload));
                        var d = m.Obj("d");
                        switch ((int)m.Long("op", -1))
                        {
                            case 0:
                                Identifies++;
                                LastToken = d.Str("token");
                                me = new Client { Stream = s, User = d.Str("user_id"), Room = d.Str("server_id"), Video = d.Bool("video") ? Json.O("streams", new List<object>()) : null };
                                lock (gate)
                                {
                                    me.Ssrc = ssrcs += 10;
                                    if (me.Room == "900" && me.User == "100") open = c;
                                    clients.Add(me);
                                    left[d.Str("session_id") + me.Room] = me;
                                }
                                if (me.Video != null) { VideoOffers++; if (RefuseVideo) { Frame(s, 8, new byte[] { 0x0F, 0xAC }); return; } }
                                Text(s, 8, Json.O("heartbeat_interval", (long)HeartbeatMs));
                                Text(s, 2, Json.O("ssrc", (long)me.Ssrc, "streams", me.Video == null ? null : new List<object> { Json.O("type", "video", "rid", "100", "quality", 100L, "ssrc", me.Ssrc + 1L, "rtx_ssrc", me.Ssrc + 2L) }, "ip", "127.0.0.1", "port", (long)((IPEndPoint)udp.Client.LocalEndPoint).Port, "modes", new List<object> { VoiceConnection.Mode }));
                                break;
                            case 1:
                                var secret = new List<object>();
                                for (int i = 0; i < 32; i++) secret.Add((long)i);
                                Text(s, 4, Json.O("mode", VoiceConnection.Mode, "secret_key", secret, "dave_protocol_version", (long)Dave));
                                foreach (var other in Others0(me))
                                {
                                    Text(s, 11, Json.O("user_ids", new List<object> { other.User }));
                                    if (other.Video != null) Text(s, 12, other.Video);
                                }
                                if (Others.Length > 0) Text(s, 11, Json.O("user_ids", new List<object>(Others)));
                                break;
                            case 12:
                                d["user_id"] = me.User;
                                me.Video = d;
                                Relay(me, 12, d);
                                break;
                            case 3: if (AckHeartbeats) Text(s, 6, Json.O("t", d.Long("t"))); break;
                            case 7:
                                Resumes++;
                                lock (gate)
                                {
                                    if (d.Str("server_id") == "900") open = c;
                                    if (RejectResumeWith == 0 && left.TryGetValue(d.Str("session_id") + d.Str("server_id"), out me)) { me.Stream = s; clients.Add(me); }
                                }
                                if (RejectResumeWith != 0) { CloseWith(RejectResumeWith); return; }
                                Text(s, 8, Json.O("heartbeat_interval", (long)HeartbeatMs));
                                Text(s, 9, null);
                                break;
                        }
                    }
                }
                catch (Exception) { }
                finally
                {
                    c.Close();
                    lock (gate) if (me != null && me.Stream == mine) clients.Remove(me);
                }
            }

            List<Client> Others0(Client me) { lock (gate) return clients.FindAll(x => x != me && x.Room == me.Room && x.User != me.User); }

            static byte[] Read(Stream s, int n)
            {
                var b = new byte[n];
                int got = 0;
                while (got < n) { int r = s.Read(b, got, n - got); if (r <= 0) throw new IOException("closed"); got += r; }
                return b;
            }

            static byte[] ReadFrame(Stream s, out int op)
            {
                var h = Read(s, 2);
                op = h[0] & 0x0F;
                int len = h[1] & 0x7F;
                if (len == 126) { var l = Read(s, 2); len = (l[0] << 8) | l[1]; }
                var mask = Read(s, 4);
                var p = Read(s, len);
                for (int i = 0; i < p.Length; i++) p[i] ^= mask[i % 4];
                return p;
            }

            void Frame(Stream s, int op, byte[] payload)
            {
                var w = new TlsWriter().U8(0x80 | op);
                if (payload.Length < 126) w.U8(payload.Length); else w.U8(126).U16(payload.Length);
                var b = w.Raw(payload).ToArray();
                lock (gate) s.Write(b, 0, b.Length);
            }

            void Text(Stream s, int op, JObj d) { Frame(s, 1, Encoding.UTF8.GetBytes(Json.Write(Json.O("op", (long)op, "d", d)))); }

            // The voice connection breaks, with no goodbye.
            public void Drop() { TcpClient c; lock (gate) { c = open; open = null; } try { if (c != null) { c.Client.LingerState = new LingerOption(true, 0); c.Close(); } } catch (Exception) { } }

            public void CloseWith(int code)
            {
                TcpClient c;
                lock (gate) c = open;
                if (c != null) Frame(c.GetStream(), 8, new[] { (byte)(code >> 8), (byte)code });
            }

            void UdpLoop()
            {
                while (!done)
                    try
                    {
                        var from = new IPEndPoint(IPAddress.Any, 0);
                        var p = udp.Receive(ref from);
                        if (p.Length != 74 || p[1] != 1) { Pass(p, from); continue; }
                        lock (gate) foreach (var c in clients) if (c.Ssrc == (uint)(p[4] << 24 | p[5] << 16 | p[6] << 8 | p[7])) c.At = from;
                        var reply = new byte[74];
                        reply[1] = 2; reply[3] = 70;
                        Encoding.ASCII.GetBytes("127.0.0.1").CopyTo(reply, 8);
                        reply[72] = (byte)(from.Port >> 8); reply[73] = (byte)from.Port;
                        udp.Send(reply, reply.Length, from);
                    }
                    catch (Exception) { }
            }

            // Everyone in a room has the same key here, so packets pass as they are, minus the lost ones.
            void Pass(byte[] p, IPEndPoint from)
            {
                lock (gate)
                {
                    var me = clients.Find(x => from.Equals(x.At));
                    if (me == null || p.Length <= 8) return;
                    if ((p[1] & 0x7F) == VideoSender.Type && dice.Next(100) < LosePercent) { Lost++; return; }
                    foreach (var c in clients) if (c != me && c.Room == me.Room && c.At != null) udp.Send(p, p.Length, c.At);
                }
            }

            public void Dispose()
            {
                done = true;
                VoiceManager.Leave();
                Drop();
                foreach (var t in servers) t.Stop();
                udp.Close();
            }
        }

        static void Until(string what, int seconds, Func<bool> ok)
        {
            var end = DateTime.UtcNow.AddSeconds(seconds);
            while (!ok()) { Assert(DateTime.UtcNow < end, what); Thread.Sleep(20); }
        }

        // Runs one story with a call already up.
        static string InCall(Action<FakeDiscord, VoiceCall> story, Action<FakeDiscord> before = null)
        {
            bool devices = VoiceManager.OpenDevices;
            var context = SynchronizationContext.Current;
            VoiceManager.OpenDevices = false;
            SynchronizationContext.SetSynchronizationContext(null);
            try
            {
                using (var d = new FakeDiscord())
                {
                    if (before != null) before(d);
                    var join = VoiceManager.Join(d.Session, d.Session.Guilds["900"].Channels["914"]);
                    var call = VoiceManager.Current;
                    Until("the call never connected", 5, () => call.Connected && call.State == "Voice connected");
                    story(d, call);
                }
            }
            finally { VoiceManager.OpenDevices = devices; SynchronizationContext.SetSynchronizationContext(context); }
            return null;
        }

        static bool Up(VoiceCall c) { return VoiceManager.Current == c && c.Connected && c.State == "Voice connected"; }

        static string VoiceManyDropsTest()
        {
            return InCall((d, call) =>
            {
                for (int i = 1; i <= 6; i++)
                {
                    int before = d.Resumes + d.Identifies;
                    d.Drop();
                    Until("gave up after connection drop " + i, 8, () => d.Resumes + d.Identifies > before && Up(call));
                }
            });
        }

        static string VoiceFrozenTest()
        {
            return InCall((d, call) =>
            {
                Thread.Sleep(500);
                d.AckHeartbeats = false;
                Until("a voice server that stopped answering was never noticed", 5, () => d.Resumes + d.Identifies > 1);
                d.AckHeartbeats = true;
                Until("not back after a frozen connection", 8, () => Up(call));
            }, d => d.HeartbeatMs = 300);
        }

        static string VoiceSessionLostTest()
        {
            foreach (int code in new[] { 4006, 4009, 4015 })
                InCall((d, call) =>
                {
                    d.RejectResumeWith = code == 4015 ? 4006 : code;
                    if (code == 4015) d.CloseWith(4015); else d.Drop();
                    Until("close code " + code + " ended the call", 12, () => d.Identifies >= 2 && d.Joins >= 2 && Up(call));
                });
            return null;
        }

        static string VoiceServerMoveTest()
        {
            return InCall((d, call) =>
            {
                d.Server = d.AddServer();
                string token = d.LastToken;
                d.SendServer();
                Until("didn't follow the call to its new server", 8, () => d.LastToken != token && Up(call));
                Assert(d.Joins == 1, "a move needs no new join");
            });
        }

        static string VoiceNewSessionTest()
        {
            return InCall((d, call) =>
            {
                // The main gateway came back with a new session: Discord has forgotten we're in a call.
                d.CloseWith(4014);
                d.Session.Inject("READY", FreshReady());
                Until("not back in the call after the main connection started over", 12, () => d.Joins >= 2 && d.Identifies >= 2 && Up(call));
            });
        }

        static JObj FreshReady()
        {
            return Json.O("session_id", "new", "user", Json.O("id", "100", "username", "marc"),
                "guilds", new List<object> { Json.O("id", "900", "name", "Guild", "channels", new List<object> { Json.O("id", "914", "type", 2L, "name", "Lounge") }) });
        }

        static string VoiceOutageTest()
        {
            return InCall((d, call) =>
            {
                d.Online = false;
                d.RejectResumeWith = 4006;
                d.Drop();
                Thread.Sleep(12000);
                Assert(VoiceManager.Current == call, "gave up during a 12-second outage");
                d.State(null);   // Discord noticed we were gone, and says so once we're back
                d.Online = true;
                Until("not back after the outage", 25, () => Up(call));
            });
        }

        // Hung up and called again at once: Discord sometimes never answers that join.
        static string VoiceRejoinTest()
        {
            return InCall((d, call) =>
            {
                var lounge = call.Channel;
                call.Leave();
                d.DeafJoins = 1;
                var again = VoiceManager.Join(d.Session, lounge);
                Until("the unanswered join was never asked again", 8, () => VoiceManager.Current != null && Up(VoiceManager.Current));
            });
        }

        static string VoiceKickedTest()
        {
            return InCall((d, call) =>
            {
                d.State(null);
                d.CloseWith(4014);
                Until("still in a call we were removed from", 6, () => VoiceManager.Current == null);
                Thread.Sleep(1500);
                Assert(d.Joins == 1, "went back in after being removed");
            });
        }

        static string VoiceNoKeysTest()
        {
            var patience = VoiceConnection.KeyPatience;
            VoiceConnection.KeyPatience = TimeSpan.FromSeconds(2);
            try
            {
                return InCall((d, call) => Until("sat in a call nobody could hear", 12, () => d.Identifies >= 2),
                    d => { d.Dave = 1; d.Others = new[] { "200" }; });
            }
            finally { VoiceConnection.KeyPatience = patience; }
        }
    }
}
