using System;
using System.Collections.Generic;

namespace Buzzcord
{
    // The little H.264 that sending video needs: finding the parts (NAL units) of an encoded
    // picture, which bytes stay readable for the voice server, and settings (SPS) other apps
    // won't have to rewrite. Encoding and decoding happen in the call window's page.
    public static class H264
    {
        public const int Slice = 1, Idr = 5, Sps = 7;

        // The next start code (00 00 01, or 00 00 00 01) at or after `from`, exactly as libdave
        // looks for it: both ends of a call have to agree on where the parts begin.
        public static bool NextStart(byte[] b, int from, int end, out int offset, out int nal)
        {
            offset = nal = end;
            for (int i = from; i < end - 3;)
            {
                if (b[i + 2] > 1) i += 3;
                else if (b[i + 2] == 1)
                {
                    if (b[i + 1] == 0 && b[i] == 0)
                    {
                        nal = i + 3;
                        offset = i > from && b[i - 1] == 0 ? i - 1 : i;
                        return true;
                    }
                    i += 3;
                }
                else i++;
            }
            return false;
        }

        // Offset and length of every part.
        public static List<KeyValuePair<int, int>> Nals(byte[] frame)
        {
            var list = new List<KeyValuePair<int, int>>();
            int offset, nal, nextOffset, nextNal;
            bool any = NextStart(frame, 0, frame.Length, out offset, out nal);
            while (any)
            {
                any = NextStart(frame, nal, frame.Length, out nextOffset, out nextNal);
                if (nextOffset > nal) list.Add(new KeyValuePair<int, int>(nal, nextOffset - nal));
                nal = nextNal;
            }
            return list;
        }

        public static bool IsKeyframe(byte[] frame) { return Has(frame, Idr); }
        public static bool HasSettings(byte[] frame) { return Has(frame, Sps); }

        static bool Has(byte[] frame, int type)
        {
            foreach (var n in Nals(frame)) if ((frame[n.Key] & 0x1F) == type) return true;
            return false;
        }

        // How much of a part travels unencrypted: all of the settings, and of a picture only its
        // header up to the settings id, which packetizers read.
        public static int ClearBytes(byte[] b, int offset, int length)
        {
            int type = b[offset] & 0x1F;
            if (type != Slice && type != Idr) return length;
            long bit = 0, bits = (length - 1) * 8L;
            int zeros = 0, values = 0, at = offset + 1;
            while (bit < bits && values < 3)
            {
                int i = (int)(bit / 8), k = (int)(bit % 8);
                if (k == 0 && i >= 2 && b[at + i] == 3 && b[at + i - 1] == 0 && b[at + i - 2] == 0) { bit += 8; continue; }
                if ((b[at + i] & (1 << (7 - k))) == 0)
                {
                    bit++;
                    if (++zeros >= 32) return -1;
                }
                else
                {
                    values++;
                    bit += 1 + zeros;
                    zeros = 0;
                }
            }
            long clear = 1 + bit / 8 + 1;
            return clear > length ? -1 : (int)clear;
        }

        // ---- SPS ----

        // Chrome and Discord rewrite the settings of a picture they receive unless they say "no
        // reordering", and that would break its encryption seal. So they say so before it's sealed.
        public static byte[] WithPlainSettings(byte[] frame)
        {
            var parts = new List<byte[]>();
            var start = new byte[] { 0, 0, 0, 1 };
            bool changed = false;
            foreach (var n in Nals(frame))
            {
                var nal = Bytes.Slice(frame, n.Key, n.Value);
                if ((nal[0] & 0x1F) == Sps) { nal = RewriteSps(nal); changed = true; }
                parts.Add(start);
                parts.Add(nal);
            }
            return changed ? Bytes.Concat(parts.ToArray()) : frame;
        }

        sealed class BitReader
        {
            readonly byte[] b;
            public int Position;
            public BitReader(byte[] b) { this.b = b; }

            public uint Bits(int n)
            {
                uint v = 0;
                for (int i = 0; i < n; i++, Position++)
                {
                    if (Position / 8 >= b.Length) throw new FormatException("SPS too short");
                    v = (v << 1) | (uint)(b[Position / 8] >> (7 - Position % 8) & 1);
                }
                return v;
            }

            public uint Ue()
            {
                int zeros = 0;
                while (Bits(1) == 0) if (++zeros > 31) throw new FormatException("bad SPS");
                return (1u << zeros) - 1 + Bits(zeros);
            }
        }

        sealed class BitWriter
        {
            readonly List<byte> b = new List<byte>();
            int used;

            public BitWriter Bits(uint v, int n)
            {
                for (int i = n - 1; i >= 0; i--)
                {
                    if (used % 8 == 0) b.Add(0);
                    if ((v >> i & 1) != 0) b[b.Count - 1] |= (byte)(0x80 >> used % 8);
                    used++;
                }
                return this;
            }

            public BitWriter Ue(uint v)
            {
                int n = 0;
                while (v + 1 >> n + 1 != 0) n++;
                return Bits(0, n).Bits(v + 1, n + 1);
            }

            public byte[] Finish() { Bits(1, 1); return b.ToArray(); }
        }

        public static byte[] RewriteSps(byte[] nal)
        {
            try
            {
                var raw = new List<byte>();
                for (int i = 0; i < nal.Length; i++)
                    if (!(i >= 2 && nal[i] == 3 && nal[i - 1] == 0 && nal[i - 2] == 0)) raw.Add(nal[i]);
                var r = new BitReader(raw.ToArray());
                r.Bits(8);
                uint profile = r.Bits(8);
                r.Bits(16);
                r.Ue();
                if (Array.IndexOf(new uint[] { 100, 110, 122, 244, 44, 83, 86, 118, 128 }, profile) >= 0)
                {
                    if (r.Ue() == 3) r.Bits(1);
                    r.Ue(); r.Ue(); r.Bits(1);
                    if (r.Bits(1) != 0) return nal;   // custom scaling tables: no encoder here makes them
                }
                r.Ue();
                uint order = r.Ue();
                if (order == 0) r.Ue();
                else if (order == 1)
                {
                    r.Bits(1); r.Ue(); r.Ue();
                    for (uint n = r.Ue(); n > 0; n--) r.Ue();
                }
                uint references = r.Ue();
                r.Bits(1); r.Ue(); r.Ue();
                if (r.Bits(1) == 0) r.Bits(1);
                r.Bits(1);
                if (r.Bits(1) != 0) { r.Ue(); r.Ue(); r.Ue(); r.Ue(); }
                int vui = r.Position;

                uint colour = 0, colourDescription = 0;
                bool hasColour = false, hasDescription = false;
                if (r.Bits(1) != 0)
                {
                    if (r.Bits(1) != 0 && r.Bits(8) == 255) r.Bits(32);
                    if (r.Bits(1) != 0) r.Bits(1);
                    if (hasColour = r.Bits(1) != 0)
                    {
                        colour = r.Bits(4);
                        if (hasDescription = r.Bits(1) != 0) colourDescription = r.Bits(24);
                    }
                }

                var w = new BitWriter();
                var copy = new BitReader(raw.ToArray());
                for (int i = 0; i < vui; i++) w.Bits(copy.Bits(1), 1);
                w.Bits(1, 1).Bits(0, 2);   // extra settings follow; no aspect ratio or overscan
                w.Bits(hasColour ? 1u : 0, 1);
                if (hasColour)
                {
                    w.Bits(colour, 4).Bits(hasDescription ? 1u : 0, 1);
                    if (hasDescription) w.Bits(colourDescription, 24);
                }
                w.Bits(0, 5);              // chroma location, timing, two HRDs, picture structure
                // Bitstream restriction: pictures come in order, and only the references are kept.
                w.Bits(1, 1).Bits(1, 1).Ue(2).Ue(1).Ue(16).Ue(16).Ue(0).Ue(references);
                var body = w.Finish();

                var output = new List<byte>();
                int zeros = 0;
                foreach (var x in body)
                {
                    if (zeros >= 2 && x <= 3) { output.Add(3); zeros = 0; }
                    output.Add(x);
                    zeros = x == 0 ? zeros + 1 : 0;
                }
                return output.ToArray();
            }
            catch (FormatException) { return nal; }
        }
    }
}
