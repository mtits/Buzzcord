import CryptoKit
import XCTest
@testable import Buzzcord

// Video without a camera: made-up pictures through encryption, packets, loss and reconnects.
// Port of src/Voice/VideoTests.cs.
let testSps = "6742c01f8c8d405005bb0110000003001000000303c0f1831"   // 1280 x 720

// The same numbers every run.
struct Dice: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: Int) { state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 &+ 1 }
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
}

// Settings, then a picture part with a valid header and noise. Never two zeros in a row.
func fakePicture(_ key: Bool, _ size: Int, _ seed: Int) -> [UInt8] {
    var dice = Dice(seed)
    var f: [UInt8] = []
    if key { f += H264.start + H264.rewriteSps(Hex.decode(testSps)) + H264.start + Hex.decode("68ce3c80") }
    f += H264.start + [key ? 0x65 : 0x41, 0x88, 0x84]
    f.reserveCapacity(f.count + size)
    for _ in 0..<size { f.append(max(1, UInt8(truncatingIfNeeded: dice.next()))) }
    return f
}

final class VideoPacketTests: XCTestCase {
    func testEncryption() throws {
        let secret = (0..<16).map { _ in UInt8.random(in: 0...255) }
        let enc = FrameEncryptor(HashRatchet(secret))
        let dec = FrameDecryptor(HashRatchet(secret), Date().addingTimeInterval(-5))
        for i in 0..<300 {
            let frame = fakePicture(i % 30 == 0, 20 + i * 37, i)
            guard let hidden = enc.encryptVideo(frame) else { throw CheckFailed(description: "couldn't encrypt picture \(i)") }
            try check(H264.nals(hidden).count == H264.nals(frame).count, "encryption made a false start code in picture \(i)")
            try check(Data(hidden).range(of: Data(frame.suffix(16))) == nil, "picture \(i) is readable")
            guard let parsed = DaveFrame.parse(hidden), !parsed.clear.isEmpty else { throw CheckFailed(description: "picture \(i) has no readable parts") }
            try check(dec.decrypt(parsed, hidden, Date().addingTimeInterval(Double(i) / 30)) == frame, "picture \(i) came back different")
        }
        // The readable parts are sealed too: changing one has to be noticed.
        var sealed = enc.encryptVideo(fakePicture(true, 900, 1)) ?? []
        sealed[6] ^= 1
        try check(DaveFrame.parse(sealed).map { dec.decrypt($0, sealed, Date().addingTimeInterval(20)) == nil } == true, "a changed header wasn't noticed")
        // Short start codes come out long.
        let long = enc.encryptVideo(Hex.decode("0000016588844142434445")) ?? []
        try same(DaveFrame.parse(long).flatMap { dec.decrypt($0, long, Date().addingTimeInterval(20)) }, "000000016588844142434445", "short start code")

        // SPS: rewriting twice changes nothing more, and everything before the extra settings stays.
        let sps = Hex.decode(testSps), once = H264.rewriteSps(sps)
        try check(once != sps && once == H264.rewriteSps(once), "SPS rewrite isn't stable: \(Hex.encode(once))")
        try check(Hex.encode(once).hasPrefix("6742c01f8c8d405005b"), "SPS size settings changed: \(Hex.encode(once))")

        let big = fakePicture(true, 200_000, 9)
        let start = Date()
        for _ in 0..<10 { _ = enc.encryptVideo(big) }
        let speed = 2 / Date().timeIntervalSince(start)
        print("Video encryption: \(Int(speed)) MB/s; a 6 Mbit/s share needs under 1")
        try check(speed > 5, "encryption is too slow for video: \(speed) MB/s")
    }

    // Ranges that overlap, run past the end or make no sense never get as far as the keys.
    func testBadTrailers() {
        func frame(_ ranges: [UInt8]) -> [UInt8] {
            [UInt8](repeating: 7, count: 20) + [UInt8](repeating: 0, count: 8) + [1] + ranges + [UInt8(8 + 1 + ranges.count + 3), 0xFA, 0xFA]
        }
        XCTAssertEqual(DaveFrame.parse(frame([0, 5, 10, 10]))?.clear, [0..<5, 10..<20])
        XCTAssertNil(DaveFrame.parse(frame([0, 5, 4, 2])))
        XCTAssertNil(DaveFrame.parse(frame([15, 6])))
        XCTAssertNil(DaveFrame.parse(frame([3])))
        XCTAssertNil(DaveFrame.parse(frame([0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 1])))
    }

    func testLoss() throws {
        let sender = VideoSender(5, 6), receiver = VideoReceiver(1, 5)
        var got: [[UInt8]] = [], asked: [UInt16] = [], frames: [[UInt8]] = []
        var keyframes = 0, packets = 0, lost = 0
        receiver.onPicture = { f, _, _ in got.append(f) }
        receiver.onMissing = { asked += Rtcp.read(Rtcp.nack(1, 5, $0), 5).lost }
        receiver.onWantsKeyframe = { keyframes += 1 }
        var now = Date()
        var dice = Dice(4)
        for i in 0..<200 {
            let frame = fakePicture(i == 0, i % 7 == 0 ? 9000 : 700, i)
            frames.append(frame)
            var cut = sender.cut(frame, UInt32(i * 3000), now)
            for p in cut { try check(p.payload.count <= 1200, "packet too big: \(p.payload.count)") }
            if cut.count > 2 && i % 3 == 0 { cut.swapAt(0, 1) }   // out of order
            for p in cut {
                packets += 1
                if i > 0 && Int.random(in: 0..<100, using: &dice) < 10 { lost += 1; continue }
                receiver.add(p, now)
            }
            now += 0.033
            receiver.tick(now)
            for s in asked { if let again = sender.again(s, now), Int.random(in: 0..<100, using: &dice) >= 10 { receiver.addRepaired(again, now) } }
            asked = []
        }
        for _ in 0..<20 {
            now += 0.07
            receiver.tick(now)
            for s in asked { if let again = sender.again(s, now) { receiver.addRepaired(again, now) } }
            asked = []
        }
        print("Video loss: \(lost) of \(packets) packets lost, \(got.count) of 200 pictures arrived")
        try check(lost > packets / 20, "the dice lost almost nothing")
        try check(got.count >= 199, "only \(got.count) of 200 pictures arrived with 10% loss")
        for i in got.indices { try check(got[i] == frames[i], "picture \(i) is damaged") }
        try check(keyframes == 0, "asked for a full picture though everything could be repaired")

        // Loss nobody repairs: ask for a full picture, then go on from there.
        let before = got.count
        var broken = sender.cut(fakePicture(false, 5000, 1), 900_000, now)
        broken.remove(at: 2)
        for p in broken { receiver.add(p, now) }
        for _ in 0..<12 { now += 0.06; receiver.tick(now) }
        try check(keyframes > 0 && got.count == before, "a hopeless picture has to end in asking for a full one")
        for p in sender.cut(fakePicture(false, 500, 2), 903_000, now) { receiver.add(p, now) }
        try check(got.count == before, "showed a picture that needs the lost one")
        for p in sender.cut(fakePicture(true, 5000, 3), 906_000, now) { receiver.add(p, now) }
        try check(got.count == before + 1, "didn't go on after the full picture")
    }

    // STAP-A, which other apps use for the settings.
    func testBundledSettings() throws {
        let stap = VideoReceiver(1, 9), now = Date()
        var whole: [UInt8]?
        stap.onPicture = { f, _, _ in whole = f }
        stap.add(RtpPacket(seq: 65535, payload: Hex.decode("7800026742000968ce")), now)
        stap.add(RtpPacket(seq: 0, marker: true, payload: Hex.decode("658884aa")), now)
        try check(whole == nil, "a malformed bundle was accepted")
        stap.add(RtpPacket(timestamp: 1, seq: 1, payload: Hex.decode("780003674201000268ce")), now)
        stap.add(RtpPacket(timestamp: 1, seq: 2, marker: true, payload: Hex.decode("658884aa")), now)
        try same(whole, "00000001674201" + "0000000168ce" + "00000001658884aa", "bundled settings")
    }

    // Feedback, and how much video to send.
    func testFeedback() throws {
        try same(Rtcp.pli(1, 5), "81ce00020000000100000005", "PLI")
        try same(Rtcp.nack(1, 5, [100, 101, 116, 117]), "81cd0004000000010000000500648001" + "00750000", "NACK")
        try same(Rtcp.remb(1, 3_000_000, [5]), "8fce0005" + "00000001" + "00000000" + "52454d42" + "0112dc6c" + "00000005", "REMB")
        try check(Rtcp.read(Rtcp.nack(1, 5, [100, 101, 116, 117]), 5).lost == [100, 101, 116, 117], "NACK round trip")
        try check(Rtcp.read(Rtcp.pli(1, 5), 5).wantsKeyframe && !Rtcp.read(Rtcp.pli(1, 5), 6).wantsKeyframe, "PLI round trip")
        let limit = Rtcp.read(Rtcp.remb(1, 3_000_000, [5]), 5).bitsPerSecond ?? 0
        try check(abs(limit - 3_000_000) < 30000, "REMB: \(limit)")
        // Reports cut short, or with lengths that lie, are left alone.
        for n in 0..<24 { _ = Rtcp.read(Array(Rtcp.remb(1, 3_000_000, [5]).prefix(n)), 5) }
        _ = Rtcp.read(Hex.decode("9fc8ffff0000000100000005"), 5)

        var pilot = BitratePilot(min: 150_000, max: 2_500_000)
        for _ in 0..<5 { _ = pilot.lost(0.3) }
        try check(pilot.current < 700_000, "didn't slow down for a bad line: \(pilot.current)")
        for _ in 0..<40 { _ = pilot.lost(0) }
        try check(pilot.current == 2_500_000, "didn't recover: \(pilot.current)")
    }

    // The bytes Windows puts in front of every video packet, and a feedback packet through the seal.
    func testTransport() throws {
        let key = SymmetricKey(data: [UInt8](0..<32))
        let payload = Hex.decode("6200000ab2313030") + Array("picture".utf8)
        guard let p = VoiceConnection.sealRtp(key, 7, 90000, 5, 3, payload, type: 101 | 0x80, extended: true) else { throw CheckFailed(description: "seal") }
        try same(Array(p.prefix(16)), "90e50007" + "00015f90" + "00000005" + "bede0002", "video header")
        try same(Array(p.suffix(4)), "00000003", "nonce")
        let back = VoiceConnection.openRtp(key, p)
        try check(back?.0 == 7 && back?.1 == 5 && back?.2 == Array("picture".utf8), "the extension isn't cut off")
    }
}

// The other person in the call, with the same engine.
@MainActor
final class Friend {
    let line: VoiceConnection
    private let lock = NSLock()
    private nonisolated(unsafe) var count = 0, up = false
    var pictures: Int { lock.withLock { count } }

    init(_ d: FakeDiscord, _ room: String, _ kind: VideoLine.Kind) async throws {
        line = VoiceConnection(endpoint: d.voice.endpoint(d.server), serverId: room, userId: 200, group: 1, sessionId: "vs2", token: "f", video: kind)
        line.onReady = { [unowned self] in line.video?.want(true); lock.withLock { up = true } }
        line.video?.onPicture = { [unowned self] u, _, _, _ in if u == 100 { lock.withLock { count += 1 } } }
        line.start()
        try await until("the friend never connected", 5) { lock.withLock { up } }
    }
}

// Films a made-up picture 30 times a second into `send` until stopped.
final class FakeCamera: @unchecked Sendable {
    private let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "fake camera"))
    private let lock = NSLock()
    private var wanted = true, n = 0

    init(_ send: @escaping ([UInt8], UInt32) -> Void) {
        timer.schedule(deadline: .now(), repeating: .milliseconds(33))
        timer.setEventHandler { [unowned self] in
            let full = lock.withLock { defer { wanted = false }; return wanted }
            send(fakePicture(full, full ? 20000 : 3000, n), UInt32(n * 3000))
            n += 1
        }
        timer.resume()
    }

    func key() { lock.withLock { wanted = true } }
    func stop() { timer.cancel() }
}

@MainActor
final class CallVideoTests: XCTestCase {
    private func up(_ c: VoiceCall?) -> Bool { FakeDiscord.up(c) }

    private func flows(_ what: String, _ seconds: Double, _ count: () -> Int) async throws {
        let from = count()
        try await until(what, seconds) { count() > from + 15 }
    }

    // How many pictures of one tile came in.
    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var count: Int { lock.withLock { n } }
        func one() { lock.withLock { n += 1 } }
    }

    func testCamera() async throws {
        try await FakeDiscord.inCall { d, call in
            // Before any video: "I have none", and "send everything", because less than that silences people.
            try await until("no video state", 3) { !d.voice.seen.states.isEmpty && !d.voice.seen.asks.isEmpty }
            let none = d.voice.seen.states[0]
            try check(none.long("video_ssrc", -1) == 0 && none.long("rtx_ssrc", -1) == 0 && none.objs("streams").isEmpty && none.long("audio_ssrc") > 0, "first video state: \(none)")
            try check(d.voice.seen.asks[0].long("any", -1) == 100, "asked the voice server to hold things back; that silences people")

            let friend = try await Friend(d, "900", .camera)
            defer { friend.line.stop() }
            let seen = Seen()
            call.video.show(true)
            let camera = FakeCamera(call.video.wires.sendCamera), theirs = FakeCamera(friend.line.sendPicture)
            defer { camera.stop(); theirs.stop() }
            call.video.wires.set {
                $0.onPicture = { tile, _, _, _ in if tile == .camera("200") { seen.one() } }
                $0.onKeyframeWanted = { _ in camera.key() }
            }
            friend.line.video?.onKeyframeWanted = theirs.key
            call.video.setCamera(true, 1280, 720)
            friend.line.startVideo(1280, 720, 2_500_000)
            try await flows("the friend never saw our camera", 5) { friend.pictures }
            try await flows("we never saw the friend's camera", 5) { seen.count }
            try check(call.cameraOn && call.session.selfVideo, "the camera is on and it doesn't say so")
            let on = d.voice.seen.states.last ?? [:], stream = on.objs("streams").first ?? [:]
            try check(on.long("video_ssrc") > 0 && stream.long("rtx_ssrc") == on.long("rtx_ssrc") && stream.long("max_bitrate") == 2_500_000 && stream.bool("active")
                      && stream.obj("max_resolution")?.long("height") == 720, "video state: \(on)")
            try check(d.voice.seen.asks.count == 1, "opening the window changes nothing for the voice server: \(d.voice.seen.asks)")

            d.voice.set { $0.losePercent = 8 }
            try await flows("video stopped at 8% packet loss", 6) { friend.pictures }
            try await flows("their video stopped at 8% packet loss", 6) { seen.count }
            d.voice.set { $0.losePercent = 0 }

            // Everything that happens to a call happens to its video.
            d.voice.drop()
            try await until("no resume", 8) { d.voice.seen.resumes > 0 && up(call) }
            try await flows("our camera didn't come back after a dropped connection", 8) { friend.pictures }
            try await flows("their camera didn't come back after a dropped connection", 8) { seen.count }
            d.voice.close(4006)
            try await until("no new session", 12) { d.joins >= 2 && up(call) }
            try await flows("our camera didn't come back in a new session", 8) { friend.pictures }
            try await flows("their camera didn't come back in a new session", 8) { seen.count }
            print("Camera: \(d.voice.seen.lost) packets lost on the way, \(friend.pictures) and \(seen.count) pictures seen, through a resume and a new session")

            // No window: their video still arrives and goes nowhere, until a window shows it again.
            call.video.show(false)
            try await Task.sleep(nanoseconds: 300_000_000)
            let dropped = seen.count
            try await Task.sleep(nanoseconds: 400_000_000)
            try check(seen.count == dropped, "video is still used with no window showing it")
            call.video.show(true)
            try await flows("their camera didn't come back with the window", 5) { seen.count }
            try check(d.voice.seen.asks.allSatisfy { $0.long("any", -1) == 100 }, "asked the voice server to hold things back: \(d.voice.seen.asks)")

            call.video.setCamera(false)
            try await Task.sleep(nanoseconds: 300_000_000)
            let after = friend.pictures
            try await Task.sleep(nanoseconds: 400_000_000)
            try check(friend.pictures == after && !call.session.selfVideo, "the camera is off but pictures still go out")
        }
    }

    func testShare() async throws {
        try await FakeDiscord.inCall { d, call in
            call.video.show(true)
            let screen = FakeCamera(call.video.wires.sendScreen)
            defer { screen.stop() }
            call.video.wires.set { $0.onKeyframeWanted = { if $0 { screen.key() } } }
            call.video.startSharing(1280, 720)
            try check(call.sharing && call.hasScreen("100") && !call.isLive("100"), "a share that has only been asked for")
            try await until("the screen share never went live", 6) { call.isLive("100") }
            let room = d.roomOf("guild:900:914:100")
            let friend = try await Friend(d, room, .screen)
            defer { friend.line.stop() }
            try await flows("the friend never saw our screen", 5) { friend.pictures }
            d.voice.dropRoom(room)
            try await flows("the share didn't survive a dropped connection", 10) { friend.pictures }
            d.session.inject("STREAM_DELETE", ["stream_key": "guild:900:914:100", "unavailable": true])
            try await until("the share didn't start over after an outage", 8) { d.shares >= 2 && call.isLive("100") }
            d.voice.close(4006)   // the call itself starts over, and the share with it
            try await until("the share didn't come back with the call", 15) { d.shares >= 3 && up(call) && call.isLive("100") }
            try await flows("no picture after the call came back", 8) { friend.pictures }
            call.video.stopSharing()
            try check(!call.sharing && up(call), "stopping the share")
        }
    }

    // Watching theirs, and them stopping.
    func testWatch() async throws {
        try await FakeDiscord.inCall { d, call in
            let seen = Seen()
            call.video.show(true)
            call.video.wires.set { $0.onPicture = { tile, _, _, _ in if tile == .screen("200") { seen.one() } } }
            d.session.inject("VOICE_STATE_UPDATE", ["user_id": "200", "channel_id": "914", "guild_id": "900", "session_id": "x", "self_stream": true])
            try check(call.hasScreen("200") && !call.isWatching("200"), "their share isn't shown")
            call.video.watch("200")
            try await until("never got to their share", 6) { call.isLive("200") }
            let them = try await Friend(d, d.roomOf("guild:900:914:200"), .screen)
            let screen = FakeCamera(them.line.sendPicture)
            them.line.video?.onKeyframeWanted = screen.key
            them.line.startVideo(1280, 720, 4_000_000)
            try await flows("never saw their screen", 6) { seen.count }
            screen.stop()
            them.line.stop()
            d.session.inject("VOICE_STATE_UPDATE", ["user_id": "200", "channel_id": "914", "guild_id": "900", "session_id": "x"])
            d.session.inject("STREAM_DELETE", ["stream_key": "guild:900:914:200", "reason": "stream_ended"])
            try await until("still watching a share that ended", 6) { !call.isWatching("200") }
        }
    }

    // Not allowed to share: say so, and leave the call alone.
    func testShareDenied() async throws {
        try await FakeDiscord.inCall { d, call in
            var notice: String?
            call.video.onNotice = { notice = $0 }
            d.ignoreShares = true
            call.video.startSharing(1280, 720)
            try await until("a share Discord ignores went on forever", 40) { !call.sharing }
            try check(notice?.hasPrefix("Discord didn't start your screen share") == true && up(call), "nothing said about the refused share")
        }
    }

    // If a voice server won't have video, talking still works.
    func testVideoRefused() async throws {
        VoiceManager.quiet = true
        let d = try FakeDiscord()
        defer { d.stop() }
        d.voice.set { $0.refuseVideo = true }
        guard let lounge = d.session.findChannel("914") else { return XCTFail() }
        await VoiceManager.shared.join(d.session, lounge)
        try await until("no call at all without video", 20) { up(VoiceManager.shared.current) }
        print("Video refused: voice only, after \(d.voice.seen.videoOffers) tries with video")
        XCTAssertEqual(d.voice.seen.videoOffers, 3)
    }

    // Whose limits: 1080p with Nitro or on a boosted server.
    func testShareLimit() throws {
        let s = FakeDiscord.fakeSession()
        guard let lounge = s.findChannel("914") else { return XCTFail() }
        let call = VoiceCall(session: s, channel: lounge)
        XCTAssertEqual(call.maxScreenHeight, 720)
        s.guild(of: lounge)?.premiumTier = 2
        XCTAssertEqual(call.maxScreenHeight, 1080)
    }
}
