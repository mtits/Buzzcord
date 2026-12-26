using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;

namespace Buzzcord
{
    // Video on a voice connection: H.264 pictures in and out as RTP, lost packets sent again both
    // ways, and as much quality as the line carries.
    public sealed partial class VoiceConnection
    {
        readonly string video;
        VideoSender sender;
        BitratePilot pilot;
        Thread packetSender;
        volatile bool sending, unwatched;
        JObj sendingState;                 // what op 12 says while our video is on
        readonly BlockingCollection<RtpPacket> outgoing = new BlockingCollection<RtpPacket>();
        readonly Dictionary<uint, VideoReceiver> receivers = new Dictionary<uint, VideoReceiver>();   // by SSRC, and locked
        readonly Dictionary<uint, uint> repairs = new Dictionary<uint, uint>();                       // repair SSRC -> video SSRC
        readonly Dictionary<ulong, uint> showing = new Dictionary<ulong, uint>();                     // the layer we get of each person
        DateTime nextTick, nextReport, nextSenderReport, lastAskedOurselves;
        volatile bool wantVideo;

        public event Action<ulong, byte[], bool, uint> VideoReceived;   // user, Annex B picture, full picture, RTP time (UDP thread)
        public event Action VideoChanged;           // someone turned video on or off
        public event Action KeyframeWanted;         // send a full picture next
        public event Action<int> BitrateWanted;     // bits per second

        bool VideoFlowing { get { return sending || wantVideo; } }

        static void OfferVideo(JObj identify, string kind)
        {
            identify["video"] = true;
            identify["streams"] = new List<object> { Json.O("type", kind, "rid", "100", "quality", 100L) };
        }

        void OfferVideo(JObj identify) { OfferVideo(identify, video); }

        static List<object> Codecs()
        {
            return new List<object>
            {
                Json.O("name", "opus", "type", "audio", "priority", 1000L, "payload_type", (long)PayloadType),
                Json.O("name", "H264", "type", "video", "priority", 1000L, "payload_type", (long)VideoSender.Type, "rtx_payload_type", (long)VideoSender.RepairType, "encode", true, "decode", true)
            };
        }

        void VideoReady(JObj ready)
        {
            foreach (var s in ready.Objs("streams"))
            {
                uint own = (uint)s.Long("ssrc"), repair = (uint)s.Long("rtx_ssrc");
                if (own == 0) continue;
                sender = new VideoSender(own, repair != 0 ? repair : own + 1);
                break;
            }
            Trace(sender != null ? "video is available" : "the voice server offers no video");
        }

        async Task VideoUp()
        {
            if (packetSender == null) (packetSender = new Thread(SendVideoPackets) { IsBackground = true, Name = "Buzzcord video" }).Start();
            await SendVideoState().ConfigureAwait(false);
            await SendWants().ConfigureAwait(false);
            SetSpeaking(false);   // a connection has to say it once before anything flows
        }

        Task SendVideoState()
        {
            return Send(12, sendingState ?? Json.O("audio_ssrc", (long)ssrc, "video_ssrc", 0L, "rtx_ssrc", 0L, "streams", new List<object>()));
        }

        // Always everything. "any" covers voice too: with 0 while no window showed video, the server
        // soon stopped sending people's voices as well (2026-12-25: "received 0 packets" for whole calls).
        Task SendWants() { return Send(15, Json.O("any", 100L)); }

        static void Forget(Task t) { t.ContinueWith(x => { var ignored = x.Exception; }); }

        // Use other people's video or not. It still arrives while no window shows it, and is dropped.
        public void WantVideo(bool want)
        {
            if (video == null || want == wantVideo) return;
            wantVideo = want;
            if (want) lock (receivers) foreach (var r in receivers.Values) r.Restart(DateTime.UtcNow);
        }

        // ---- sending ----

        public bool CanSendVideo { get { return sender != null && IsReady; } }

        public void StartVideo(int width, int height, int fps, int maxBitrate)
        {
            if (!CanSendVideo) return;
            sendingState = Json.O("audio_ssrc", (long)ssrc, "video_ssrc", (long)sender.Ssrc, "rtx_ssrc", (long)sender.RepairSsrc, "streams", new List<object>
            {
                Json.O("type", "video", "rid", "100", "ssrc", (long)sender.Ssrc, "active", true, "quality", 100L, "rtx_ssrc", (long)sender.RepairSsrc,
                    "max_bitrate", (long)maxBitrate, "max_framerate", (long)fps, "max_resolution", Json.O("type", "fixed", "width", (long)width, "height", (long)height))
            });
            if (pilot == null || pilot.Max != maxBitrate) pilot = new BitratePilot(150000, maxBitrate);
            if (video == "screen") SetSpeaking(true);
            Forget(SendVideoState());
            sending = true;
            if (BitrateWanted != null) BitrateWanted(pilot.Current);
            AskOurselvesForKeyframe();
        }

        public void StopVideo()
        {
            if (!sending) return;
            sending = false;
            sendingState = null;
            Forget(SendVideoState());
        }

        // One encoded picture (Annex B). timestamp: 90 kHz.
        public void SendPicture(byte[] frame, uint timestamp)
        {
            if (!sending || unwatched || stopped || transport == null) return;
            var sealedFrame = Dave.EncryptVideo(H264.WithPlainSettings(frame));
            if (sealedFrame == null) { heldBack++; return; }
            // Far behind: what's waiting is old news, and a fresh picture gets there sooner.
            if (outgoing.Count > 1500)
            {
                RtpPacket old;
                while (outgoing.TryTake(out old)) { }
                AskOurselvesForKeyframe();
                return;
            }
            sentPictures++;
            foreach (var p in sender.Cut(sealedFrame, timestamp, DateTime.UtcNow)) Queue(p);
        }

        void Queue(RtpPacket p)
        {
            try { outgoing.Add(p); }
            catch (InvalidOperationException) { }   // the call just ended
        }

        // A few packets at a time: a full picture sent in one go overflows somebody's router.
        void SendVideoPackets()
        {
            int burst = 0;
            foreach (var p in outgoing.GetConsumingEnumerable())
            {
                if (stopped) return;
                var t = transport;
                var socket = udp;
                if (t == null || socket == null) continue;
                // Playout delay (0 to 100 ms) and which layer this is: 100, the only one.
                var payload = Bytes.Concat(new byte[] { 0x62, 0, 0, 10, (byte)((p.Type == VideoSender.Type ? 11 : 12) << 4 | 2), (byte)'1', (byte)'0', (byte)'0' }, p.Payload);
                uint n;
                lock (rtpLock) n = ++sendNonce;
                try
                {
                    var packet = SealRtp(t, (byte)(p.Type | (p.Marker ? 0x80 : 0)), p.Seq, p.Timestamp, p.Ssrc, n, payload, true);
                    socket.Send(packet, packet.Length, server);
                }
                catch (Exception ex) { if (!stopped) Program.Log("video send: " + ex.Message); }
                burst = outgoing.Count == 0 ? 0 : burst + 1;
                if (burst >= 24) { burst = 0; Thread.Sleep(1); }
            }
        }

        void AskOurselvesForKeyframe()
        {
            if (!sending || DateTime.UtcNow - lastAskedOurselves < TimeSpan.FromMilliseconds(250)) return;
            lastAskedOurselves = DateTime.UtcNow;
            if (KeyframeWanted != null) KeyframeWanted();
        }

        void Wanted(JObj d)
        {
            string mine = sender.Ssrc.ToString();
            long quality = d.Has(mine) ? d.Long(mine) : d.Long("any", 100);
            unwatched = quality <= 0;   // nobody is looking: don't use their upload
            if (quality > 0) AskOurselvesForKeyframe();
        }

        // ---- receiving ----

        public bool HasVideo(ulong user)
        {
            lock (receivers) foreach (var r in receivers.Values) if (r.User == user) return true;
            return false;
        }

        // Op 12: which SSRCs carry someone's video.
        void VideoState(ulong uid, JObj d)
        {
            if (uid == userId) return;
            var now = new Dictionary<uint, uint>();
            foreach (var s in d.Objs("streams"))
            {
                uint own = (uint)s.Long("ssrc"), repair = (uint)s.Long("rtx_ssrc");
                if (own != 0 && (!s.Has("active") || s.Bool("active"))) now[own] = repair != 0 ? repair : own + 1;
            }
            uint main = (uint)d.Long("video_ssrc");
            if (main != 0 && d.Arr("streams") == null) now[main] = main + 1;
            lock (receivers)
            {
                foreach (var old in new List<uint>(receivers.Keys)) if (receivers[old].User == uid && !now.ContainsKey(old)) Remove(old);
                foreach (var s in now)
                    if (!receivers.ContainsKey(s.Key))
                    {
                        var r = new VideoReceiver(uid, s.Key);
                        uint about = s.Key;
                        r.Decrypt = frame => Dave.Decrypt(uid, frame);
                        r.Missing = lost => SendRtcp(Rtcp.Nack(ssrc, about, lost));
                        r.WantsKeyframe = () => { if (wantVideo) SendRtcp(Rtcp.Pli(ssrc, about)); };
                        r.Picture = (frame, key, time) =>
                        {
                            // While the server changes layers both can arrive; a full picture decides.
                            uint shown;
                            if (key) showing[uid] = about;
                            if (!showing.TryGetValue(uid, out shown) || shown != about) return;
                            shownPictures++;
                            if (VideoReceived != null) VideoReceived(uid, frame, key, time);
                        };
                        receivers[s.Key] = r;
                        repairs[s.Value] = s.Key;
                    }
            }
            if (VideoChanged != null) VideoChanged();
        }

        void Remove(uint s)
        {
            receivers.Remove(s);
            foreach (var r in new List<uint>(repairs.Keys)) if (repairs[r] == s) repairs.Remove(r);
        }

        void DropVideo(ulong uid)
        {
            lock (receivers)
            {
                foreach (var s in new List<uint>(receivers.Keys)) if (receivers[s].User == uid) Remove(s);
                showing.Remove(uid);
            }
            if (VideoChanged != null) VideoChanged();
        }

        // The page couldn't decode someone's video: get a full picture.
        public void RestartVideo(ulong user)
        {
            lock (receivers) foreach (var r in receivers.Values) if (r.User == user) r.Restart(DateTime.UtcNow);
        }

        void HandleVideo(byte[] packet, int type)
        {
            if (!wantVideo) return;
            ushort seq;
            uint from;
            var payload = OpenRtp(transport, packet, out seq, out from);
            if (payload == null) { transportFailed++; return; }
            videoPackets++;
            var p = new RtpPacket { Ssrc = from, Seq = seq, Timestamp = ReadU32(packet, 4), Marker = (packet[1] & 0x80) != 0, Payload = payload };
            lock (receivers)
            {
                VideoReceiver r;
                uint main;
                var now = DateTime.UtcNow;
                if (type == VideoSender.Type) { if (receivers.TryGetValue(from, out r)) r.Add(p, now); }
                else if (repairs.TryGetValue(from, out main) && receivers.TryGetValue(main, out r)) r.AddRepaired(p, now);
            }
        }

        // ---- RTCP ----

        // The first 8 bytes stay readable, the rest is encrypted.
        void SendRtcp(byte[] p)
        {
            var t = transport;
            var socket = udp;
            if (t == null || socket == null || stopped) return;
            var counter = new byte[4];
            lock (rtpLock) WriteU32(counter, 0, ++sendNonce);
            var packet = Bytes.Concat(Bytes.Slice(p, 0, 8), t.Seal(Nonce(counter, 0), p, 8, p.Length - 8, Bytes.Slice(p, 0, 8), 16), counter);
            try { socket.Send(packet, packet.Length, server); }
            catch (Exception ex) { if (!stopped) Program.Log("video feedback: " + ex.Message); }
        }

        void HandleRtcp(byte[] packet)
        {
            var t = transport;
            if (t == null || packet.Length < 8 + 16 + 4) return;
            var head = Bytes.Slice(packet, 0, 8);
            var body = t.Open(Nonce(packet, packet.Length - 4), packet, 8, packet.Length - 12, head, 16);
            if (body == null) return;
            var now = DateTime.UtcNow;
            var s = sender;
            var news = Rtcp.Read(Bytes.Concat(head, body), s != null ? s.Ssrc : 0);
            if (news.SenderReports.Count > 0)
                lock (receivers)
                    foreach (var sr in news.SenderReports)
                    {
                        VideoReceiver r;
                        if (receivers.TryGetValue(sr.Key, out r)) r.SenderReport(sr.Value, now);
                    }
            if (s == null || !sending) return;
            foreach (var lost in news.Lost)
            {
                var p = s.Again(lost, now);
                if (p != null) { repaired++; Queue(p); }
            }
            if (news.WantsKeyframe) AskOurselvesForKeyframe();
            var steer = pilot;
            bool change = news.LostShare.HasValue && steer.Lost(news.LostShare.Value);
            if (news.BitsPerSecond.HasValue) change |= steer.Limit(news.BitsPerSecond.Value);
            if (change && BitrateWanted != null) BitrateWanted(steer.Current);
        }

        // On the UDP thread, whether or not something arrives.
        void VideoTick()
        {
            var now = DateTime.UtcNow;
            if (video == null || now < nextTick) return;
            nextTick = now.AddMilliseconds(15);
            if (sending && now >= nextSenderReport)
            {
                nextSenderReport = now.AddSeconds(2);
                var report = sender.Report(now);
                if (report != null) SendRtcp(report);
            }
            LogVideo(now);
            if (!wantVideo) return;
            byte[] feedback = null;
            lock (receivers)
            {
                foreach (var r in receivers.Values) r.Tick(now);
                if (now >= nextReport)
                {
                    nextReport = now.AddSeconds(1);
                    var live = new List<VideoReceiver>();
                    foreach (var r in receivers.Values) if (r.Started && live.Count < 25) live.Add(r);
                    if (live.Count > 0)
                    {
                        var w = new TlsWriter().U8(0x80 | live.Count).U8(201).U16(1 + 6 * live.Count).U32(ssrc);
                        foreach (var r in live) r.Report(w, now);
                        feedback = Bytes.Concat(w.ToArray(), Rtcp.Remb(ssrc, 20000000, live.ConvertAll(r => r.Ssrc)));
                    }
                }
            }
            if (feedback != null) SendRtcp(feedback);
        }

        int sentPictures, heldBack, shownPictures, videoPackets, repaired;
        DateTime lastVideoStats = DateTime.UtcNow;

        void LogVideo(DateTime now)
        {
            if (now - lastVideoStats < TimeSpan.FromSeconds(10)) return;
            lastVideoStats = now;
            if (sentPictures + heldBack + videoPackets == 0) return;
            Trace((video == "screen" ? "screen" : "video") + " last 10 s: sent " + sentPictures + " pictures (" + heldBack + " held back until encrypted, " + repaired + " packets sent again) at " +
                (pilot != null ? pilot.Current / 1000 : 0) + " kbit/s; received " + videoPackets + " packets, " + shownPictures + " pictures");
            sentPictures = heldBack = shownPictures = videoPackets = repaired = 0;
        }
    }
}
