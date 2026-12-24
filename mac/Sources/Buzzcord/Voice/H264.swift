import Foundation

// The little H.264 that sending video needs: finding the parts (NAL units) of an encoded
// picture, which bytes stay readable for the voice server, and settings (SPS) other apps won't
// have to rewrite. Encoding and decoding happen in Call/VideoCodec.swift.
enum H264 {
    static let slice: UInt8 = 1, idr: UInt8 = 5, sei: UInt8 = 6, sps: UInt8 = 7, pps: UInt8 = 8
    static let start: [UInt8] = [0, 0, 0, 1]

    // The next start code (00 00 01, or 00 00 00 01) at or after `from`, exactly as libdave looks
    // for it: both ends of a call have to agree on where the parts begin.
    static func nextStart(_ b: [UInt8], _ from: Int, _ end: Int) -> (offset: Int, nal: Int)? {
        b.withUnsafeBufferPointer { b in
            var i = from
            while i < end - 3 {
                if b[i + 2] > 1 { i += 3 }
                else if b[i + 2] == 1 {
                    if b[i + 1] == 0 && b[i] == 0 { return (i > from && b[i - 1] == 0 ? i - 1 : i, i + 3) }
                    i += 3
                } else { i += 1 }
            }
            return nil
        }
    }

    // Where every part is, without its start code.
    static func nals(_ frame: [UInt8]) -> [Range<Int>] {
        var list: [Range<Int>] = []
        var at = nextStart(frame, 0, frame.count)
        while let here = at {
            at = nextStart(frame, here.nal, frame.count)
            let end = at?.offset ?? frame.count
            if end > here.nal { list.append(here.nal..<end) }
        }
        return list
    }

    static func isKeyframe(_ frame: [UInt8]) -> Bool { has(frame, idr) }
    static func hasSettings(_ frame: [UInt8]) -> Bool { has(frame, sps) }
    private static func has(_ frame: [UInt8], _ type: UInt8) -> Bool { nals(frame).contains { frame[$0.lowerBound] & 0x1F == type } }

    // How much of a part travels unencrypted: all of the settings, and of a picture only its
    // header up to the settings id, which packetizers read. nil when the header makes no sense.
    static func clearBytes(_ b: [UInt8], _ nal: Range<Int>) -> Int? {
        let type = b[nal.lowerBound] & 0x1F
        if type != slice && type != idr { return nal.count }
        let bits = (nal.count - 1) * 8, at = nal.lowerBound + 1
        var bit = 0, zeros = 0, values = 0
        while bit < bits && values < 3 {
            let i = bit / 8, k = bit % 8
            if k == 0 && i >= 2 && b[at + i] == 3 && b[at + i - 1] == 0 && b[at + i - 2] == 0 { bit += 8; continue }
            if b[at + i] & (0x80 >> UInt8(k)) == 0 {
                bit += 1
                zeros += 1
                if zeros >= 32 { return nil }
            } else {
                values += 1
                bit += 1 + zeros
                zeros = 0
            }
        }
        let clear = 1 + bit / 8 + 1
        return clear > nal.count ? nil : clear
    }

    // MARK: - SPS

    // Chrome and Discord rewrite the settings of a picture they receive unless they say "no
    // reordering", and that would break its encryption seal. So they say so before it's sealed.
    static func withPlainSettings(_ frame: [UInt8]) -> [UInt8] {
        let parts = nals(frame)
        guard parts.contains(where: { frame[$0.lowerBound] & 0x1F == sps }) else { return frame }
        var out: [UInt8] = []
        out.reserveCapacity(frame.count + 32)
        for n in parts {
            out += start
            if frame[n.lowerBound] & 0x1F == sps { out += rewriteSps(Array(frame[n])) } else { out += frame[n] }
        }
        return out
    }

    private struct BadSps: Error {}

    private struct BitReader {
        let b: [UInt8]
        var position = 0

        mutating func bits(_ n: Int) throws -> UInt32 {
            var v: UInt32 = 0
            for _ in 0..<n {
                guard position / 8 < b.count else { throw BadSps() }
                v = v << 1 | UInt32(b[position / 8] >> UInt8(7 - position % 8) & 1)
                position += 1
            }
            return v
        }

        mutating func ue() throws -> UInt32 {
            var zeros = 0
            while try bits(1) == 0 {
                zeros += 1
                if zeros > 31 { throw BadSps() }
            }
            return try (1 << UInt32(zeros)) - 1 &+ bits(zeros)
        }

        mutating func skip(_ values: Int) throws { for _ in 0..<values { _ = try ue() } }
    }

    private struct BitWriter {
        var b: [UInt8] = []
        var used = 0

        mutating func bits(_ v: UInt32, _ n: Int) {
            for i in stride(from: n - 1, through: 0, by: -1) {
                if used % 8 == 0 { b.append(0) }
                if v >> UInt32(i) & 1 != 0 { b[b.count - 1] |= 0x80 >> UInt8(used % 8) }
                used += 1
            }
        }

        mutating func ue(_ v: UInt32) {
            let n = 31 - (v &+ 1).leadingZeroBitCount
            bits(0, n)
            bits(v &+ 1, n + 1)
        }
    }

    static func rewriteSps(_ nal: [UInt8]) -> [UInt8] { (try? plain(nal)) ?? nal }

    private static func plain(_ nal: [UInt8]) throws -> [UInt8] {
        var raw: [UInt8] = []
        for i in nal.indices where !(i >= 2 && nal[i] == 3 && nal[i - 1] == 0 && nal[i - 2] == 0) { raw.append(nal[i]) }
        var r = BitReader(b: raw)
        _ = try r.bits(8)
        let profile = try r.bits(8)
        _ = try r.bits(16)
        _ = try r.ue()
        if [100, 110, 122, 244, 44, 83, 86, 118, 128].contains(profile) {
            if try r.ue() == 3 { _ = try r.bits(1) }
            try r.skip(2)
            _ = try r.bits(1)
            if try r.bits(1) != 0 { return nal }   // custom scaling tables: no encoder here makes them
        }
        _ = try r.ue()
        let order = try r.ue()
        if order == 0 { _ = try r.ue() }
        else if order == 1 {
            _ = try r.bits(1)
            try r.skip(2)
            for _ in 0..<(try r.ue()) { _ = try r.ue() }
        }
        let references = try r.ue()
        _ = try r.bits(1)
        try r.skip(2)
        if try r.bits(1) == 0 { _ = try r.bits(1) }
        _ = try r.bits(1)
        if try r.bits(1) != 0 { try r.skip(4) }
        let vui = r.position

        var colour: UInt32?, description: UInt32?
        if try r.bits(1) != 0 {
            if try r.bits(1) != 0, try r.bits(8) == 255 { _ = try r.bits(32) }
            if try r.bits(1) != 0 { _ = try r.bits(1) }
            if try r.bits(1) != 0 {
                colour = try r.bits(4)
                if try r.bits(1) != 0 { description = try r.bits(24) }
            }
        }

        var w = BitWriter()
        var copy = BitReader(b: raw)
        for _ in 0..<vui { w.bits(try copy.bits(1), 1) }
        w.bits(1, 1); w.bits(0, 2)   // extra settings follow; no aspect ratio or overscan
        w.bits(colour != nil ? 1 : 0, 1)
        if let colour {
            w.bits(colour, 4); w.bits(description != nil ? 1 : 0, 1)
            if let description { w.bits(description, 24) }
        }
        w.bits(0, 5)                 // chroma location, timing, two HRDs, picture structure
        // Bitstream restriction: pictures come in order, and only the references are kept.
        w.bits(1, 1); w.bits(1, 1); w.ue(2); w.ue(1); w.ue(16); w.ue(16); w.ue(0); w.ue(references)
        w.bits(1, 1)

        var out: [UInt8] = []
        var zeros = 0
        for x in w.b {
            if zeros >= 2 && x <= 3 { out.append(3); zeros = 0 }
            out.append(x)
            zeros = x == 0 ? zeros + 1 : 0
        }
        return out
    }
}
