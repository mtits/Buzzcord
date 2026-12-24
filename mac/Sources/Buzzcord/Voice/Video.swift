import Foundation

// One RTP packet of video before transport encryption.
struct RtpPacket {
    var ssrc: UInt32 = 0, timestamp: UInt32 = 0
    var seq: UInt16 = 0
    var type: UInt8 = 0
    var marker = false
    var payload: [UInt8]
}

// Our outgoing video on one connection: cuts encoded pictures into packets, and remembers the
// last few seconds to send again what got lost.
final class VideoSender {
    static let type: UInt8 = 101, repairType: UInt8 = 102
    private static let maxPayload = 1100, history = 2048

    let ssrc: UInt32, repairSsrc: UInt32
    private var seq = UInt16.random(in: 0..<0x8000), repairSeq = UInt16.random(in: 0..<0x8000)
    private var packets: UInt32 = 0, bytes: UInt32 = 0, lastTimestamp: UInt32 = 0
    private var lastAt = Date()
    private var sent = [RtpPacket?](repeating: nil, count: history)
    private var repaired = [Date](repeating: .distantPast, count: history)

    init(_ ssrc: UInt32, _ repairSsrc: UInt32) { self.ssrc = ssrc; self.repairSsrc = repairSsrc }

    func cut(_ frame: [UInt8], _ timestamp: UInt32, _ now: Date) -> [RtpPacket] {
        var list: [RtpPacket] = []
        func add(_ p: [UInt8]) { list.append(RtpPacket(ssrc: ssrc, timestamp: timestamp, type: VideoSender.type, payload: p)) }
        for n in H264.nals(frame) {
            if n.count <= VideoSender.maxPayload { add(Array(frame[n])); continue }
            let head = frame[n.lowerBound], body = n.count - 1
            let pieces = (body + VideoSender.maxPayload - 1) / VideoSender.maxPayload, size = (body + pieces - 1) / pieces   // even ones
            for at in stride(from: n.lowerBound + 1, to: n.upperBound, by: size) {
                let end = min(at + size, n.upperBound)
                var p = [head & 0xE0 | 28, (at == n.lowerBound + 1 ? 0x80 : 0) | (end == n.upperBound ? 0x40 : 0) | head & 0x1F]
                p += frame[at..<end]
                add(p)
            }
        }
        if list.isEmpty { return list }
        list[list.count - 1].marker = true
        for i in list.indices {
            list[i].seq = seq
            let at = Int(seq) % VideoSender.history
            sent[at] = list[i]
            repaired[at] = .distantPast
            seq &+= 1
            packets &+= 1
            bytes &+= UInt32(list[i].payload.count)
        }
        lastTimestamp = timestamp
        lastAt = now
        return list
    }

    // The packet again, for someone who missed it; nil if it's too old or only just sent again.
    func again(_ lost: UInt16, _ now: Date) -> RtpPacket? {
        let at = Int(lost) % VideoSender.history
        guard let p = sent[at], p.seq == lost, now.timeIntervalSince(repaired[at]) >= 0.03 else { return nil }
        repaired[at] = now
        defer { repairSeq &+= 1 }
        return RtpPacket(ssrc: repairSsrc, timestamp: p.timestamp, seq: repairSeq, type: VideoSender.repairType, marker: p.marker,
                         payload: [UInt8(lost >> 8), UInt8(lost & 0xFF)] + p.payload)
    }

    // An RTCP sender report, or nil while nothing has been sent.
    func report(_ now: Date) -> [UInt8]? {
        if packets == 0 { return nil }
        let since = UInt32(truncatingIfNeeded: Int64(now.timeIntervalSince(lastAt) * 90000))
        return TlsWriter().u8(0x80).u8(200).u16(6).u32(ssrc).u64(Rtcp.ntp(now)).u32(lastTimestamp &+ since).u32(packets).u32(bytes).toArray()
    }
}

// One incoming video: puts packets in order, asks for missing ones, joins them into pictures,
// and asks for a fresh full picture when there's no other way.
final class VideoReceiver {
    private static let maxWait = 0.5, askEvery = 0.06
    private static let maxGap: Int64 = 1500

    let user: UInt64, ssrc: UInt32
    var decrypt: (([UInt8]) -> [UInt8]?)?                  // nil when it can't be trusted
    var onPicture: (([UInt8], Bool, UInt32) -> Void)?      // Annex B frame, is it a full picture, RTP time
    var onMissing: (([UInt16]) -> Void)?
    var onWantsKeyframe: (() -> Void)?

    private var packets: [Int64: RtpPacket] = [:]
    private var gaps: [Int64: (since: Date, asked: Date)] = [:]
    private var next: Int64 = -1, highest: Int64 = -1, first: Int64 = 0
    private var received: Int64 = 0, reportedExpected: Int64 = 0, reportedReceived: Int64 = 0
    private var waitingForKey = true
    private var askedForKey = Date.distantPast
    private var reportStamp: UInt32 = 0
    private var reportAt = Date()
    private var pictures = 0

    init(_ user: UInt64, _ ssrc: UInt32) { self.user = user; self.ssrc = ssrc }

    var started: Bool { highest >= 0 }

    func add(_ p: RtpPacket, _ now: Date) {
        received += 1
        let at = highest < 0 ? 65536 + Int64(p.seq) : highest + Int64(Int16(bitPattern: p.seq &- UInt16(truncatingIfNeeded: highest)))
        if highest >= 0 && abs(at - highest) > VideoReceiver.maxGap {
            packets.removeAll()
            gaps.removeAll()
            next = -1
            broken(now)
        }
        if next < 0 {
            next = at; first = at; highest = at
            received = 1; reportedExpected = 0; reportedReceived = 0
        }
        if at < next && pictures == 0 && next == first && next - at < 50 { next = at; first = at }   // the very first packets swapped places
        if at < next { return }   // already used, or given up on
        if at > highest + 1 { for i in (highest + 1)..<at { gaps[i] = (now, .distantPast) } }
        highest = max(highest, at)
        gaps.removeValue(forKey: at)
        packets[at] = p
        join(now)
    }

    // A repaired packet: the original sequence number, then the original payload.
    func addRepaired(_ p: RtpPacket, _ now: Date) {
        if p.payload.count < 3 || highest < 0 { return }   // the server pads this channel to measure speed
        var original = p
        original.seq = UInt16(p.payload[0]) << 8 | UInt16(p.payload[1])
        original.payload.removeFirst(2)
        add(original, now)
    }

    private func join(_ now: Date) {
        while let time = packets[next]?.timestamp {
            var i = next
            var whole = false
            while !whole, let p = packets[i], p.timestamp == time {
                i += 1
                whole = p.marker
            }
            if !whole && packets[i] == nil { return }
            var parts: [[UInt8]] = []
            while next < i {
                if let p = packets.removeValue(forKey: next)?.payload, !p.isEmpty { parts.append(p) }
                next += 1
            }
            if !parts.isEmpty { use(VideoReceiver.assemble(parts), time, now) }
        }
    }

    private func use(_ frame: [UInt8]?, _ time: UInt32, _ now: Date) {
        guard let frame else { broken(now); return }
        let key = H264.isKeyframe(frame)
        if waitingForKey && !key || pictures == 0 && !H264.hasSettings(frame) { return }
        guard let plain = decrypt.map({ $0(frame) }) ?? frame else { broken(now); return }
        waitingForKey = false
        pictures += 1
        onPicture?(plain, key, time)
    }

    private func broken(_ now: Date) {
        waitingForKey = true
        askForKey(now)
    }

    private func askForKey(_ now: Date) {
        if now.timeIntervalSince(askedForKey) < 0.7 { return }
        askedForKey = now
        onWantsKeyframe?()
    }

    // Someone has to start over: the picture on screen broke, or was never complete.
    func restart(_ now: Date) { broken(now) }

    // Every few milliseconds: ask again for what's missing, and stop waiting when it's hopeless.
    func tick(_ now: Date) {
        if waitingForKey && highest >= 0 { askForKey(now) }
        if gaps.isEmpty { return }
        // Go on from what did arrive, after the last hole that is too old.
        if let last = gaps.filter({ now.timeIntervalSince($0.value.since) > VideoReceiver.maxWait }).keys.max() {
            next = max(next, last + 1)
            gaps = gaps.filter { $0.key >= next }
            packets = packets.filter { $0.key >= next }
            broken(now)
            join(now)
            return
        }
        let ask = gaps.filter { now.timeIntervalSince($0.value.asked) >= VideoReceiver.askEvery }.keys.sorted()
        for k in ask { gaps[k]?.asked = now }
        if !ask.isEmpty { onMissing?(ask.map { UInt16(truncatingIfNeeded: $0) }) }
    }

    // Joins one picture's packets (RFC 6184: single, STAP-A and FU-A). nil if a piece is missing.
    private static func assemble(_ parts: [[UInt8]]) -> [UInt8]? {
        var o: [UInt8] = []
        o.reserveCapacity(parts.reduce(0) { $0 + $1.count + 4 })
        var open = false
        for p in parts {
            let type = p[0] & 0x1F
            if type >= 1 && type <= 23 {
                if open { return nil }
                o += H264.start
                o += p
            } else if type == 24 {
                if open { return nil }
                var at = 1
                while at + 2 < p.count {
                    let n = Int(p[at]) << 8 | Int(p[at + 1])
                    at += 2
                    if n == 0 || at + n > p.count { return nil }
                    o += H264.start
                    o += p[at..<(at + n)]
                    at += n
                }
            } else if type == 28 && p.count > 2 {
                let start = p[1] & 0x80 != 0
                if start == open { return nil }
                if start {
                    o += H264.start
                    o.append(p[0] & 0xE0 | p[1] & 0x1F)
                }
                o += p[2...]
                open = p[1] & 0x40 == 0
            } else { return nil }
        }
        return open ? nil : o
    }

    func senderReport(_ ntp: UInt64, _ now: Date) {
        reportStamp = UInt32(truncatingIfNeeded: ntp >> 16)
        reportAt = now
    }

    // This video's block in a receiver report: how much arrives.
    func report(_ w: TlsWriter, _ now: Date) {
        let expected = highest - first + 1, lost = max(0, expected - received)
        let newExpected = expected - reportedExpected, newLost = newExpected - (received - reportedReceived)
        reportedExpected = expected
        reportedReceived = received
        let fraction = newExpected > 0 && newLost > 0 ? min(255, newLost * 256 / newExpected) : 0
        w.u32(ssrc).u8(Int(fraction)).u8(Int(lost >> 16)).u16(Int(lost & 0xFFFF)).u32(UInt32(truncatingIfNeeded: highest)).u32(0)
            .u32(reportStamp).u32(reportStamp == 0 ? 0 : UInt32(truncatingIfNeeded: Int64(now.timeIntervalSince(reportAt) * 65536)))
    }
}

// Decides how much video to send: less when packets get lost, slowly more when they don't.
struct BitratePilot {
    let min: Int, max: Int
    private(set) var current: Int
    private var target: Double, ceiling: Double

    init(min: Int, max: Int) {
        self.min = min
        self.max = max
        ceiling = Double(max)
        target = Double(max / 2)
        current = max / 2
    }

    // The share of packets lost since the last report. True when the encoder should change.
    mutating func lost(_ share: Double) -> Bool {
        if share > 0.1 { target *= 1 - share / 2 - 0.15 }
        else if share < 0.02 { target *= 1.08 }
        return settle()
    }

    // What the server thinks the line can carry.
    mutating func limit(_ bitsPerSecond: Double) -> Bool { ceiling = bitsPerSecond; return settle() }

    private mutating func settle() -> Bool {
        target = Swift.max(Double(min), Swift.min(Double(max), target))
        let now = Int(Swift.max(Double(min), Swift.min(target, ceiling)))
        if Double(abs(now - current)) < Double(current) * 0.1 && !(now == max && current != max) { return false }
        current = now
        return true
    }
}

// RTCP: the messages about media (what got lost, send a full picture, how fast it goes).
enum Rtcp {
    static func ntp(_ now: Date) -> UInt64 {
        let s = now.timeIntervalSince1970 + 2_208_988_800   // from 1900
        return UInt64(s) << 32 | UInt64((s - s.rounded(.down)) * Double(UInt32.max))
    }

    static func nack(_ from: UInt32, _ about: UInt32, _ lost: [UInt16]) -> [UInt8] {
        var pairs: [(id: UInt16, more: UInt16)] = []
        for s in lost {
            let d = pairs.last.map { s &- $0.id } ?? 0
            if d >= 1 && d <= 16 { pairs[pairs.count - 1].more |= 1 << (d - 1) } else { pairs.append((s, 0)) }
        }
        pairs = Array(pairs.prefix(250))
        let w = TlsWriter().u8(0x81).u8(205).u16(2 + pairs.count).u32(from).u32(about)
        for p in pairs { w.u16(Int(p.id)).u16(Int(p.more)) }
        return w.toArray()
    }

    static func pli(_ from: UInt32, _ about: UInt32) -> [UInt8] { TlsWriter().u8(0x81).u8(206).u16(2).u32(from).u32(about).toArray() }

    // "I can receive this much": the server doesn't guess lower than what arrives fine.
    static func remb(_ from: UInt32, _ bitsPerSecond: UInt32, _ about: [UInt32]) -> [UInt8] {
        var exp: UInt32 = 0
        while bitsPerSecond >> exp >= 1 << 18 { exp += 1 }
        let mantissa = bitsPerSecond >> exp
        let w = TlsWriter().u8(0x8F).u8(206).u16(4 + about.count).u32(from).u32(0).u32(0x52454D42)
            .u8(about.count).u8(Int(exp << 2 | mantissa >> 16)).u16(Int(mantissa & 0xFFFF))
        for s in about { w.u32(s) }
        return w.toArray()
    }

    // What a compound packet says. `about` is our own video.
    struct News {
        var lost: [UInt16] = []
        var wantsKeyframe = false
        var lostShare: Double?, bitsPerSecond: Double?
        var senderReports: [(ssrc: UInt32, ntp: UInt64)] = []
    }

    static func read(_ p: [UInt8], _ about: UInt32) -> News {
        let u32 = VoiceConnection.readU32
        var n = News()
        var at = 0
        while at + 8 <= p.count {
            let count = Int(p[at] & 0x1F), type = p[at + 1], end = at + 4 + 4 * (Int(p[at + 2]) << 8 | Int(p[at + 3]))
            if p[at] >> 6 != 2 || end > p.count { break }
            if type == 200 || type == 201 {
                if type == 200 && end >= at + 16 { n.senderReports.append((u32(p, at + 4), UInt64(u32(p, at + 8)) << 32 | UInt64(u32(p, at + 12)))) }
                var block = at + (type == 200 ? 28 : 8)
                for _ in 0..<count where block + 24 <= end {
                    if u32(p, block) == about { n.lostShare = Double(p[block + 4]) / 256 }
                    block += 24
                }
            } else if type == 205 && count == 1 && end >= at + 12 && u32(p, at + 8) == about {
                for o in stride(from: at + 12, to: end - 3, by: 4) {
                    let id = UInt16(p[o]) << 8 | UInt16(p[o + 1]), more = UInt16(p[o + 2]) << 8 | UInt16(p[o + 3])
                    n.lost.append(id)
                    for i in 0..<16 as Range<UInt16> where more >> i & 1 != 0 { n.lost.append(id &+ i &+ 1) }
                }
            } else if type == 206 && count == 1 && end >= at + 12 && u32(p, at + 8) == about {
                n.wantsKeyframe = true
            } else if type == 206 && count == 4 {
                for o in stride(from: at + 12, to: end - 7, by: 8) where u32(p, o) == about { n.wantsKeyframe = true }
            } else if type == 206 && count == 15 && end >= at + 20 && u32(p, at + 12) == 0x52454D42 {
                let mantissa = Int(p[at + 17] & 3) << 16 | Int(p[at + 18]) << 8 | Int(p[at + 19])
                n.bitsPerSecond = Double(mantissa) * pow(2, Double(p[at + 17] >> 2))
            }
            at = end
        }
        return n
    }
}
