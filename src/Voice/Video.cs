using System;
using System.Collections.Generic;

namespace Buzzcord
{
    // One RTP packet of video before transport encryption.
    public sealed class RtpPacket
    {
        public uint Ssrc, Timestamp;
        public ushort Seq;
        public byte Type;
        public bool Marker;
        public byte[] Payload;
    }

    // Our outgoing video on one connection: cuts encoded pictures into packets, and remembers the
    // last few seconds to send again what got lost.
    public sealed class VideoSender
    {
        public const byte Type = 101, RepairType = 102;
        const int MaxPayload = 1100, History = 2048;

        public readonly uint Ssrc, RepairSsrc;
        ushort seq, repairSeq;
        uint packets, bytes, lastTimestamp;
        DateTime lastAt;
        readonly RtpPacket[] sent = new RtpPacket[History];
        readonly DateTime[] repaired = new DateTime[History];

        public VideoSender(uint ssrc, uint repairSsrc)
        {
            Ssrc = ssrc;
            RepairSsrc = repairSsrc;
            var r = Mls.Random(4);
            seq = (ushort)(r[0] << 7 | r[1]);
            repairSeq = (ushort)(r[2] << 7 | r[3]);
        }

        public List<RtpPacket> Cut(byte[] frame, uint timestamp, DateTime now)
        {
            var list = new List<RtpPacket>();
            Action<byte[]> add = p => list.Add(new RtpPacket { Ssrc = Ssrc, Type = Type, Timestamp = timestamp, Payload = p });
            foreach (var n in H264.Nals(frame))
            {
                if (n.Value <= MaxPayload) { add(Bytes.Slice(frame, n.Key, n.Value)); continue; }
                byte head = frame[n.Key];
                int pieces = (n.Value - 1 + MaxPayload - 1) / MaxPayload, size = (n.Value - 1 + pieces - 1) / pieces;   // even ones
                for (int at = 1; at < n.Value; at += size)
                {
                    int len = Math.Min(size, n.Value - at);
                    var p = new byte[len + 2];
                    p[0] = (byte)(head & 0xE0 | 28);
                    p[1] = (byte)((at == 1 ? 0x80 : 0) | (at + len == n.Value ? 0x40 : 0) | head & 0x1F);
                    Buffer.BlockCopy(frame, n.Key + at, p, 2, len);
                    add(p);
                }
            }
            if (list.Count == 0) return list;
            list[list.Count - 1].Marker = true;
            lock (sent)
            {
                foreach (var p in list)
                {
                    p.Seq = seq++;
                    sent[p.Seq % History] = p;
                    repaired[p.Seq % History] = DateTime.MinValue;
                    packets++;
                    bytes += (uint)p.Payload.Length;
                }
                lastTimestamp = timestamp;
                lastAt = now;
            }
            return list;
        }

        // The packet again, for someone who missed it; null if it's too old or only just sent again.
        public RtpPacket Again(ushort lost, DateTime now)
        {
            lock (sent)
            {
                var p = sent[lost % History];
                if (p == null || p.Seq != lost || now - repaired[lost % History] < TimeSpan.FromMilliseconds(30)) return null;
                repaired[lost % History] = now;
                return new RtpPacket { Ssrc = RepairSsrc, Type = RepairType, Timestamp = p.Timestamp, Marker = p.Marker, Seq = repairSeq++,
                    Payload = Bytes.Concat(new[] { (byte)(lost >> 8), (byte)lost }, p.Payload) };
            }
        }

        // An RTCP sender report, or null while nothing has been sent.
        public byte[] Report(DateTime now)
        {
            lock (sent)
            {
                if (packets == 0) return null;
                ulong ntp = Rtcp.Ntp(now);
                return new TlsWriter().U8(0x80).U8(200).U16(6).U32(Ssrc).U64(ntp)
                    .U32(lastTimestamp + (uint)((now - lastAt).TotalSeconds * 90000)).U32(packets).U32(bytes).ToArray();
            }
        }
    }

    // One incoming video: puts packets in order, asks for missing ones, joins them into pictures,
    // and asks for a fresh full picture when there's no other way.
    public sealed class VideoReceiver
    {
        const int MaxWaitMs = 500, AskEveryMs = 60, MaxGap = 1500;

        sealed class Gap { public DateTime Since, Asked; }

        public readonly ulong User;
        public readonly uint Ssrc;
        public Func<byte[], byte[]> Decrypt;            // null when it can't be trusted
        public Action<byte[], bool, uint> Picture;      // Annex B frame, is it a full picture, RTP time
        public Action<List<ushort>> Missing;
        public Action WantsKeyframe;

        readonly Dictionary<long, RtpPacket> packets = new Dictionary<long, RtpPacket>();
        readonly Dictionary<long, Gap> gaps = new Dictionary<long, Gap>();
        long next = -1, highest = -1, first, received, reportedExpected, reportedReceived;
        bool waitingForKey = true;
        DateTime askedForKey;
        uint reportStamp;
        DateTime reportAt;
        public int Pictures, Undecryptable;

        public VideoReceiver(ulong user, uint ssrc) { User = user; Ssrc = ssrc; }

        public void Add(RtpPacket p, DateTime now)
        {
            received++;
            long at = highest < 0 ? 65536 + p.Seq : highest + (short)(p.Seq - (ushort)highest);
            if (highest >= 0 && Math.Abs(at - highest) > MaxGap) { packets.Clear(); gaps.Clear(); next = -1; Broken(now); }
            if (next < 0) { next = first = highest = at; received = 1; reportedExpected = reportedReceived = 0; }
            if (at < next && Pictures == 0 && next == first && next - at < 50) next = first = at;   // the very first packets swapped places
            if (at < next) return;   // already used, or given up on
            for (long i = highest + 1; i < at; i++) gaps[i] = new Gap { Since = now };
            highest = Math.Max(highest, at);
            gaps.Remove(at);
            packets[at] = p;
            Join(now);
        }

        // A repaired packet: the original sequence number, then the original payload.
        public void AddRepaired(RtpPacket p, DateTime now)
        {
            if (p.Payload.Length < 3 || highest < 0) return;   // the server pads this channel to measure speed
            p.Seq = (ushort)(p.Payload[0] << 8 | p.Payload[1]);
            p.Payload = Bytes.Slice(p.Payload, 2, p.Payload.Length - 2);
            Add(p, now);
        }

        void Join(DateTime now)
        {
            while (true)
            {
                RtpPacket p;
                if (!packets.TryGetValue(next, out p)) return;
                uint time = p.Timestamp;
                long i = next;
                bool whole = false;
                while (!whole && packets.TryGetValue(i, out p))
                {
                    if (p.Timestamp != time) break;
                    i++;
                    whole = p.Marker;
                }
                if (!whole && !packets.ContainsKey(i)) return;
                var parts = new List<byte[]>();
                for (; next < i; next++)
                {
                    if (packets[next].Payload.Length > 0) parts.Add(packets[next].Payload);
                    packets.Remove(next);
                }
                if (parts.Count > 0) Use(Assemble(parts), time, now);
            }
        }

        void Use(byte[] frame, uint time, DateTime now)
        {
            if (frame == null) { Broken(now); return; }
            bool key = H264.IsKeyframe(frame);
            if (waitingForKey && !key || Pictures == 0 && !H264.HasSettings(frame)) return;
            var plain = Decrypt != null ? Decrypt(frame) : frame;
            if (plain == null) { Undecryptable++; Broken(now); return; }
            waitingForKey = false;
            Pictures++;
            if (Picture != null) Picture(plain, key, time);
        }

        void Broken(DateTime now)
        {
            waitingForKey = true;
            AskForKey(now);
        }

        void AskForKey(DateTime now)
        {
            if (now - askedForKey < TimeSpan.FromMilliseconds(700)) return;
            askedForKey = now;
            if (WantsKeyframe != null) WantsKeyframe();
        }

        // Someone has to start over: the picture on screen broke, or was never complete.
        public void Restart(DateTime now) { Broken(now); }

        // Every few milliseconds: ask again for what's missing, and stop waiting when it's hopeless.
        public void Tick(DateTime now)
        {
            if (waitingForKey && highest >= 0) AskForKey(now);
            if (gaps.Count == 0) return;
            List<ushort> ask = null;
            bool hopeless = false;
            foreach (var g in gaps)
            {
                if (now - g.Value.Since > TimeSpan.FromMilliseconds(MaxWaitMs)) hopeless = true;
                if (now - g.Value.Asked < TimeSpan.FromMilliseconds(AskEveryMs)) continue;
                g.Value.Asked = now;
                (ask = ask ?? new List<ushort>()).Add((ushort)g.Key);
            }
            if (hopeless)
            {
                // Go on from what did arrive, after the last hole that is too old.
                long resume = next;
                foreach (var g in gaps) if (now - g.Value.Since > TimeSpan.FromMilliseconds(MaxWaitMs)) resume = Math.Max(resume, g.Key + 1);
                foreach (var k in new List<long>(gaps.Keys)) if (k < resume) gaps.Remove(k);
                foreach (var k in new List<long>(packets.Keys)) if (k < resume) packets.Remove(k);
                next = resume;
                Broken(now);
                Join(now);
                return;
            }
            if (ask != null && Missing != null) { ask.Sort(); Missing(ask); }
        }

        // Joins one picture's packets (RFC 6184: single, STAP-A and FU-A). Null if a piece is missing.
        static byte[] Assemble(List<byte[]> parts)
        {
            var o = new TlsWriter();
            bool open = false;
            foreach (var p in parts)
            {
                int type = p[0] & 0x1F;
                if (type >= 1 && type <= 23)
                {
                    if (open) return null;
                    o.U32(1).Raw(p);
                }
                else if (type == 24)
                {
                    if (open) return null;
                    for (int at = 1; at + 2 < p.Length;)
                    {
                        int n = p[at] << 8 | p[at + 1];
                        at += 2;
                        if (n == 0 || at + n > p.Length) return null;
                        o.U32(1).Raw(Bytes.Slice(p, at, n));
                        at += n;
                    }
                }
                else if (type == 28 && p.Length > 2)
                {
                    bool start = (p[1] & 0x80) != 0;
                    if (start == open) return null;
                    if (start) o.U32(1).U8(p[0] & 0xE0 | p[1] & 0x1F);
                    o.Raw(Bytes.Slice(p, 2, p.Length - 2));
                    open = (p[1] & 0x40) == 0;
                }
                else return null;
            }
            return open ? null : o.ToArray();
        }

        public void SenderReport(ulong ntp, DateTime now) { reportStamp = (uint)(ntp >> 16); reportAt = now; }

        // This video's block in a receiver report: how much arrives.
        public void Report(TlsWriter w, DateTime now)
        {
            long expected = highest - first + 1, lost = Math.Max(0, expected - received);
            long newExpected = expected - reportedExpected, newLost = newExpected - (received - reportedReceived);
            reportedExpected = expected;
            reportedReceived = received;
            int fraction = newExpected > 0 && newLost > 0 ? (int)Math.Min(255, newLost * 256 / newExpected) : 0;
            w.U32(Ssrc).U8(fraction).U8((int)(lost >> 16)).U16((int)(lost & 0xFFFF)).U32((uint)highest).U32(0)
                .U32(reportStamp).U32(reportStamp == 0 ? 0 : (uint)((now - reportAt).TotalSeconds * 65536));
        }

        public bool Started { get { return highest >= 0; } }
    }

    // Decides how much video to send: less when packets get lost, slowly more when they don't.
    public sealed class BitratePilot
    {
        public readonly int Min, Max;
        double target, ceiling;
        int told;

        public BitratePilot(int min, int max)
        {
            Min = min;
            Max = max;
            ceiling = max;
            target = told = max / 2;
        }

        public int Current { get { return told; } }

        // The share of packets lost since the last report. True when the encoder should change.
        public bool Lost(double share)
        {
            if (share > 0.1) target *= 1 - share / 2 - 0.15;
            else if (share < 0.02) target *= 1.08;
            return Settle();
        }

        // What the server thinks the line can carry.
        public bool Limit(double bitsPerSecond) { ceiling = bitsPerSecond; return Settle(); }

        bool Settle()
        {
            target = Math.Max(Min, Math.Min(Max, target));
            int now = (int)Math.Max(Min, Math.Min(target, ceiling));
            if (Math.Abs(now - told) < told * 0.1 && !(now == Max && told != Max)) return false;
            told = now;
            return true;
        }
    }

    // RTCP: the messages about media (what got lost, send a full picture, how fast it goes).
    public static class Rtcp
    {
        public static ulong Ntp(DateTime utc)
        {
            double s = (utc - new DateTime(1900, 1, 1)).TotalSeconds;
            uint whole = (uint)s;
            return (ulong)whole << 32 | (uint)((s - whole) * uint.MaxValue);
        }

        public static byte[] Nack(uint from, uint about, List<ushort> lost)
        {
            var pairs = new List<int[]>();
            foreach (var s in lost)
            {
                int d = pairs.Count > 0 ? (ushort)(s - pairs[pairs.Count - 1][0]) : 0;
                if (d >= 1 && d <= 16) pairs[pairs.Count - 1][1] |= 1 << (d - 1);
                else pairs.Add(new[] { (int)s, 0 });
            }
            if (pairs.Count > 250) pairs.RemoveRange(250, pairs.Count - 250);
            var w = new TlsWriter().U8(0x81).U8(205).U16(2 + pairs.Count).U32(from).U32(about);
            foreach (var p in pairs) w.U16(p[0]).U16(p[1]);
            return w.ToArray();
        }

        public static byte[] Pli(uint from, uint about) { return new TlsWriter().U8(0x81).U8(206).U16(2).U32(from).U32(about).ToArray(); }

        // "I can receive this much": the server doesn't guess lower than what arrives fine.
        public static byte[] Remb(uint from, uint bitsPerSecond, List<uint> about)
        {
            int exp = 0;
            while (bitsPerSecond >> exp >= 1 << 18) exp++;
            uint mantissa = bitsPerSecond >> exp;
            var w = new TlsWriter().U8(0x8F).U8(206).U16(4 + about.Count).U32(from).U32(0).U32(0x52454D42)
                .U8(about.Count).U8(exp << 2 | (int)(mantissa >> 16)).U16((int)(mantissa & 0xFFFF));
            foreach (var s in about) w.U32(s);
            return w.ToArray();
        }

        // What a compound packet says. `about` is our own video.
        public sealed class News
        {
            public readonly List<ushort> Lost = new List<ushort>();
            public bool WantsKeyframe;
            public double? LostShare, BitsPerSecond;
            public readonly List<KeyValuePair<uint, ulong>> SenderReports = new List<KeyValuePair<uint, ulong>>();
        }

        static uint U32(byte[] b, int o) { return (uint)(b[o] << 24 | b[o + 1] << 16 | b[o + 2] << 8 | b[o + 3]); }

        public static News Read(byte[] p, uint about)
        {
            var n = new News();
            for (int at = 0; at + 8 <= p.Length;)
            {
                int count = p[at] & 0x1F, type = p[at + 1], end = at + 4 + 4 * (p[at + 2] << 8 | p[at + 3]);
                if (p[at] >> 6 != 2 || end > p.Length) break;
                if (type == 200 || type == 201)
                {
                    int block = at + (type == 200 ? 28 : 8);
                    if (type == 200 && end >= at + 16) n.SenderReports.Add(new KeyValuePair<uint, ulong>(U32(p, at + 4), (ulong)U32(p, at + 8) << 32 | U32(p, at + 12)));
                    for (int i = 0; i < count && block + 24 <= end; i++, block += 24)
                        if (U32(p, block) == about) n.LostShare = p[block + 4] / 256.0;
                }
                else if (type == 205 && count == 1 && end >= at + 12 && U32(p, at + 8) == about)
                {
                    for (int o = at + 12; o + 4 <= end; o += 4)
                    {
                        int id = p[o] << 8 | p[o + 1], more = p[o + 2] << 8 | p[o + 3];
                        n.Lost.Add((ushort)id);
                        for (int i = 0; i < 16; i++) if ((more >> i & 1) != 0) n.Lost.Add((ushort)(id + i + 1));
                    }
                }
                else if (type == 206 && count == 1 && end >= at + 12 && U32(p, at + 8) == about) n.WantsKeyframe = true;
                else if (type == 206 && count == 4)
                {
                    for (int o = at + 12; o + 8 <= end; o += 8) if (U32(p, o) == about) n.WantsKeyframe = true;
                }
                else if (type == 206 && count == 15 && end >= at + 20 && U32(p, at + 12) == 0x52454D42)
                    n.BitsPerSecond = ((p[at + 17] & 3) << 16 | p[at + 18] << 8 | p[at + 19]) * Math.Pow(2, p[at + 17] >> 2);
                at = end;
            }
            return n;
        }
    }
}
