import Foundation

// Video on a voice connection: H.264 pictures in and out as RTP, lost packets sent again both
// ways, and as much quality as the line carries. Everything runs on the connection's queue.
final class VideoLine: @unchecked Sendable {
    enum Kind: String { case camera = "video", screen }   // a call with cameras, or a screen share

    let kind: Kind
    private unowned let line: VoiceConnection             // owns us
    private var sender: VideoSender?
    private var pilot: BitratePilot?
    private var sending = false, unwatched = false, want = false
    private var sendingState: JObj?                       // what op 12 says while our video is on
    private var outgoing: [RtpPacket] = []
    private var pumping = false
    private var receivers: [UInt32: VideoReceiver] = [:]  // by SSRC
    private var repairs: [UInt32: UInt32] = [:]           // repair SSRC -> video SSRC
    private var showing: [UInt64: UInt32] = [:]           // the layer we get of each person
    private var timer: DispatchSourceTimer?
    private var nextReport = Date.distantPast, nextSenderReport = Date.distantPast, lastAskedOurselves = Date.distantPast

    var onPicture: ((UInt64, [UInt8], Bool, UInt32) -> Void)?   // user, Annex B picture, full picture, RTP time
    var onChanged: (() -> Void)?                // someone turned video on or off
    var onKeyframeWanted: (() -> Void)?         // send a full picture next
    var onBitrateWanted: ((Int) -> Void)?       // bits per second

    init(_ line: VoiceConnection, _ kind: Kind) { self.line = line; self.kind = kind }

    // MARK: - setting up

    var offer: JObj { ["video": true, "streams": [["type": kind.rawValue, "rid": "100", "quality": 100] as JObj]] }

    static let codecs: [JObj] = [
        ["name": "opus", "type": "audio", "priority": 1000, "payload_type": Int(VoiceConnection.payloadType)],
        ["name": "H264", "type": "video", "priority": 1000, "payload_type": Int(VideoSender.type), "rtx_payload_type": Int(VideoSender.repairType), "encode": true, "decode": true],
    ]

    // The SSRCs the voice server gives us in op 2. It says they're inactive: we haven't sent anything yet.
    func ready(_ d: JObj) {
        if let s = d.objs("streams").lazy.compactMap(VideoLine.ssrcs).first { sender = VideoSender(s.own, s.repair) }
        VoiceConnection.trace(sender != nil ? "video is available" : "the voice server offers no video")
    }

    // A stream's SSRC, and the one its repairs come on.
    private static func ssrcs(_ s: JObj) -> (own: UInt32, repair: UInt32)? {
        let own = UInt32(truncatingIfNeeded: s.long("ssrc")), repair = UInt32(truncatingIfNeeded: s.long("rtx_ssrc"))
        return own == 0 ? nil : (own, repair != 0 ? repair : own &+ 1)
    }

    func up() {
        sendState()
        sendWants()
        line.saySpeaking(false)   // a connection has to say it once before anything flows
    }

    private func sendState() {
        line.send(12, sendingState ?? ["audio_ssrc": Int(line.ssrc), "video_ssrc": 0, "rtx_ssrc": 0, "streams": [Any]()])
    }

    // Always everything. "any" covers voice too: with 0 while no window showed video, the server
    // soon stopped sending people's voices as well (seen on Windows, 2026-12-25).
    private func sendWants() { line.send(15, ["any": 100]) }

    // Use other people's video or not. It still arrives while no window shows it, and is dropped.
    func want(_ on: Bool) {
        if on == want { return }
        want = on
        if on {
            // Start clean: what was dropped meanwhile isn't lost, so it shouldn't be asked for again.
            for (ssrc, old) in receivers {
                let r = receiver(old.user, ssrc)
                receivers[ssrc] = r
                r.restart(Date())
            }
        }
        setTimer()
    }

    // Whether arriving video is worth decrypting.
    var isWanted: Bool { want }

    // MARK: - sending

    var canSend: Bool { sender != nil && line.isReady }

    func start(_ width: Int, _ height: Int, _ fps: Int, _ maxBitrate: Int) {
        guard canSend, let sender else { return }
        let ssrc = Int(sender.ssrc), repair = Int(sender.repairSsrc)
        sendingState = ["audio_ssrc": Int(line.ssrc), "video_ssrc": ssrc, "rtx_ssrc": repair, "streams": [
            ["type": "video", "rid": "100", "ssrc": ssrc, "active": true, "quality": 100, "rtx_ssrc": repair, "max_bitrate": maxBitrate,
             "max_framerate": fps, "max_resolution": ["type": "fixed", "width": width, "height": height] as JObj] as JObj,
        ]]
        let p = pilot?.max == maxBitrate ? pilot : nil
        let steer = p ?? BitratePilot(min: 150_000, max: maxBitrate)
        pilot = steer
        if kind == .screen { line.saySpeaking(true) }
        sendState()
        sending = true
        setTimer()
        onBitrateWanted?(steer.current)
        askOurselvesForKeyframe()
    }

    func stop() {
        guard sending else { return }
        sending = false
        sendingState = nil
        sendState()
        setTimer()
    }

    // One encoded picture (Annex B). timestamp: 90 kHz.
    func send(_ frame: [UInt8], _ timestamp: UInt32) {
        guard sending, line.isReady, let sender else { return }
        if unwatched { unwanted += 1; return }
        guard let sealed = line.dave.encryptVideo(H264.withPlainSettings(frame)) else { heldBack += 1; return }
        // Far behind: what's waiting is old news, and a fresh picture gets there sooner.
        if outgoing.count > 1500 {
            outgoing.removeAll()
            askOurselvesForKeyframe()
            return
        }
        sentPictures += 1
        outgoing += sender.cut(sealed, timestamp, Date())
        pump()
    }

    // A few packets at a time: a full picture sent in one go overflows somebody's router.
    private func pump() {
        if pumping || outgoing.isEmpty { return }
        let some = outgoing.prefix(24).map { p -> (RtpPacket, [UInt8]) in
            // Playout delay (0 to 100 ms) and which layer this is: 100, the only one.
            let id: UInt8 = p.type == VideoSender.type ? 11 : 12
            return (p, [0x62, 0, 0, 10, id << 4 | 2, UInt8(ascii: "1"), UInt8(ascii: "0"), UInt8(ascii: "0")] + p.payload)
        }
        outgoing.removeFirst(some.count)
        line.sendRtp(some)
        if outgoing.isEmpty { return }
        pumping = true
        line.q.asyncAfter(deadline: .now() + .milliseconds(1)) { [weak line] in
            guard let me = line?.video else { return }
            me.pumping = false
            me.pump()
        }
    }

    func askOurselvesForKeyframe() {
        let now = Date()
        guard sending, now.timeIntervalSince(lastAskedOurselves) >= 0.25 else { return }
        lastAskedOurselves = now
        onKeyframeWanted?()
    }

    // Op 15: how much of our video is wanted.
    func wanted(_ d: JObj) {
        guard let sender else { return }
        let quality = d.long(String(sender.ssrc), d.long("any", 100))
        unwatched = quality <= 0   // nobody is looking: don't use their upload
        if quality > 0 { askOurselvesForKeyframe() }
    }

    // MARK: - receiving

    // Op 12: which SSRCs carry someone's video.
    func state(_ uid: UInt64, _ d: JObj) {
        var now = d.objs("streams").filter { !$0.has("active") || $0.bool("active") }.compactMap(VideoLine.ssrcs)
        let main = UInt32(truncatingIfNeeded: d.long("video_ssrc"))
        if main != 0 && d.arr("streams") == nil { now.append((main, main &+ 1)) }
        for (ssrc, r) in receivers where r.user == uid && !now.contains(where: { $0.own == ssrc }) { remove(ssrc) }
        for s in now where receivers[s.own] == nil {
            receivers[s.own] = receiver(uid, s.own)
            repairs[s.repair] = s.own
        }
        onChanged?()
    }

    private func receiver(_ uid: UInt64, _ about: UInt32) -> VideoReceiver {
        let r = VideoReceiver(uid, about)
        r.decrypt = { [unowned line] in line.dave.decrypt($0, from: uid) }
        r.onMissing = { [unowned line] in line.sendRtcp(Rtcp.nack(line.ssrc, about, $0)) }
        r.onWantsKeyframe = { [unowned self] in if want { line.sendRtcp(Rtcp.pli(line.ssrc, about)) } }
        r.onPicture = { [unowned self] frame, key, time in
            // While the server changes layers both can arrive; a full picture decides.
            if key { showing[uid] = about }
            if showing[uid] != about { return }
            shownPictures += 1
            onPicture?(uid, frame, key, time)
        }
        return r
    }

    private func remove(_ ssrc: UInt32) {
        receivers.removeValue(forKey: ssrc)
        repairs = repairs.filter { $0.value != ssrc }
    }

    func drop(_ uid: UInt64) {
        for (ssrc, r) in receivers where r.user == uid { remove(ssrc) }
        showing.removeValue(forKey: uid)
        onChanged?()
    }

    // Someone's video couldn't be decoded: get a full picture.
    func restart(_ user: UInt64) { for r in receivers.values where r.user == user { r.restart(Date()) } }

    func receive(_ p: RtpPacket) {
        guard want else { return }
        videoPackets += 1
        if p.type == VideoSender.type { receivers[p.ssrc]?.add(p, Date()) }
        else if let main = repairs[p.ssrc] { receivers[main]?.addRepaired(p, Date()) }
    }

    // MARK: - RTCP

    func feedback(_ packet: [UInt8]) {
        let now = Date()
        let news = Rtcp.read(packet, sender?.ssrc ?? 0)
        for sr in news.senderReports { receivers[sr.ssrc]?.senderReport(sr.ntp, now) }
        guard sending, let sender, var steer = pilot else { return }
        let again = news.lost.compactMap { sender.again($0, now) }
        repaired += again.count
        outgoing += again
        pump()
        if news.wantsKeyframe { askOurselvesForKeyframe() }
        var change = news.lostShare.map { steer.lost($0) } ?? false
        if let limit = news.bitsPerSecond, steer.limit(limit) { change = true }
        pilot = steer
        if change { onBitrateWanted?(steer.current) }
    }

    // Runs while video flows, whether or not something arrives.
    private func setTimer() {
        if !sending && !want { timer?.cancel(); timer = nil; return }
        if timer != nil { return }
        let t = DispatchSource.makeTimerSource(queue: line.q)
        t.schedule(deadline: .now(), repeating: .milliseconds(15), leeway: .milliseconds(3))
        t.setEventHandler { [weak line] in line?.video?.tick(Date()) }
        timer = t
        t.resume()
    }

    func shutDown() { timer?.cancel() }

    private func tick(_ now: Date) {
        if sending && now >= nextSenderReport {
            nextSenderReport = now.addingTimeInterval(2)
            if let report = sender?.report(now) { line.sendRtcp(report) }
        }
        log(now)
        guard want else { return }
        for r in receivers.values { r.tick(now) }
        if now < nextReport { return }
        nextReport = now.addingTimeInterval(1)
        let live = receivers.values.filter(\.started).prefix(25)
        if live.isEmpty { return }
        let w = TlsWriter().u8(0x80 | live.count).u8(201).u16(1 + 6 * live.count).u32(line.ssrc)
        for r in live { r.report(w, now) }
        line.sendRtcp(w.toArray() + Rtcp.remb(line.ssrc, 20_000_000, live.map(\.ssrc)))
    }

    private var sentPictures = 0, heldBack = 0, unwanted = 0, shownPictures = 0, videoPackets = 0, repaired = 0
    private var lastStats = Date()

    private func log(_ now: Date) {
        if now.timeIntervalSince(lastStats) < 10 { return }
        lastStats = now
        if sentPictures + heldBack + unwanted + videoPackets == 0 { return }
        VoiceConnection.trace("\(kind.rawValue) last 10 s: sent \(sentPictures) pictures (\(heldBack) held back until encrypted, \(unwanted) nobody asked for, \(repaired) packets sent again) at "
            + "\((pilot?.current ?? 0) / 1000) kbit/s; received \(videoPackets) packets, \(shownPictures) pictures")
        sentPictures = 0; heldBack = 0; unwanted = 0; shownPictures = 0; videoPackets = 0; repaired = 0
    }
}
