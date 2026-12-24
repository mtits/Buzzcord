import CoreVideo
import XCTest
@testable import Buzzcord

// Real H.264 from this Mac's encoder, with made-up pictures: through encryption, packets and loss
// to the decoder, and the picture that comes out has to be the one that went in.
final class VideoCodecTests: XCTestCase {
    // A gradient with a bright square that moves a little with every picture.
    static func picture(_ width: Int, _ height: Int, _ n: Int) -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let p = made!
        CVPixelBufferLockBaseAddress(p, [])
        defer { CVPixelBufferUnlockBaseAddress(p, []) }
        let y = CVPixelBufferGetBaseAddressOfPlane(p, 0)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRowOfPlane(p, 0)
        let side = height / 4, left = n * 8 % (width - side), top = height / 3
        let plain = (0..<width).map { UInt8(30 + 120 * $0 / width) }
        let square = plain.indices.map { $0 >= left && $0 < left + side ? 220 : plain[$0] }
        for j in 0..<height { memcpy(y + j * row, j >= top && j < top + side ? square : plain, width) }
        let c = CVPixelBufferGetBaseAddressOfPlane(p, 1)!.assumingMemoryBound(to: UInt8.self), crow = CVPixelBufferGetBytesPerRowOfPlane(p, 1)
        for j in 0..<(height / 2) { memset(c + j * crow, Int32(90 + 60 * j / (height / 2)), width / 2 * 2) }
        return p
    }

    // How far apart two pictures are, per pixel (0 to 255), brightness and colour.
    static func difference(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Double {
        guard CVPixelBufferGetWidth(a) == CVPixelBufferGetWidth(b), CVPixelBufferGetHeight(a) == CVPixelBufferGetHeight(b) else { return 255 }
        CVPixelBufferLockBaseAddress(a, .readOnly); CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(a, .readOnly); CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        var sum = 0, count = 0
        for plane in 0..<2 {
            let pa = CVPixelBufferGetBaseAddressOfPlane(a, plane)!.assumingMemoryBound(to: UInt8.self), pb = CVPixelBufferGetBaseAddressOfPlane(b, plane)!.assumingMemoryBound(to: UInt8.self)
            let ra = CVPixelBufferGetBytesPerRowOfPlane(a, plane), rb = CVPixelBufferGetBytesPerRowOfPlane(b, plane)
            for j in stride(from: 0, to: CVPixelBufferGetHeightOfPlane(a, plane), by: 3) {
                for i in stride(from: 0, to: CVPixelBufferGetWidth(a), by: 3) { sum += abs(Int(pa[j * ra + i]) - Int(pb[j * rb + i])); count += 1 }
            }
        }
        return Double(sum) / Double(count)
    }

    // What the encoder made, one entry for every picture.
    private final class Tape: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [(frame: [UInt8], time: UInt32)] = [], sizes: [String] = [], failure: String?
        var pictures: [(frame: [UInt8], time: UInt32)] { lock.withLock { list } }
        var said: (sizes: [String], failure: String?) { lock.withLock { (sizes, failure) } }

        func encoder(_ max: Int, soft: Bool = false) -> VideoEncoder {
            VideoEncoder(max: max, soft: soft, onPicture: { f, t in self.lock.withLock { self.list.append((f, t)) } }, onSize: { w, h in self.lock.withLock { self.sizes.append("\(w)x\(h)") } },
                         onFail: { e in self.lock.withLock { self.failure = e } })
        }
    }

    private func film(_ e: VideoEncoder, _ width: Int, _ height: Int, _ frames: Range<Int>, _ before: (Int) -> Void = { _ in }) {
        for i in frames {
            before(i)
            let p = VideoCodecTests.picture(width, height, i)
            e.q.sync { e.add(p) }
            usleep(33_500)
        }
        usleep(100_000)
        e.q.sync {}
    }

    // 1280 x 720 through a line that loses every tenth packet.
    func testCameraThroughABadLine() throws { try throughABadLine(soft: false) }

    // The same when the hardware can't: another encoder with other habits.
    func testWithoutTheHardware() throws { try throughABadLine(soft: true) }

    private func throughABadLine(soft: Bool) throws {
        let tape = Tape(), e = tape.encoder(720, soft: soft)
        defer { e.stop() }
        film(e, 1280, 720, 0..<60)
        let sent = tape.pictures
        try check(tape.said.failure == nil && tape.said.sizes == ["1280x720"], "encoder: \(tape.said)")
        try check(sent.count >= 50, "only \(sent.count) of 60 pictures were encoded")
        try check(H264.isKeyframe(sent[0].frame) && H264.hasSettings(sent[0].frame), "the first picture isn't a full one")
        try check(sent.dropFirst().allSatisfy { !H264.isKeyframe($0.frame) }, "a full picture nobody asked for")
        let sps = H264.nals(sent[0].frame).map { Array(sent[0].frame[$0]) }.first { $0[0] & 0x1F == H264.sps } ?? []
        print("VideoToolbox SPS: \(Hex.encode(sps)), sent as \(Hex.encode(H264.rewriteSps(sps)))")
        try check(sps.count > 4 && sps[1] == 0x42 && sps[2] & 0x40 != 0 && sps[3] <= 0x1F, "not constrained baseline 3.1 or lower: \(Hex.encode(sps))")

        let secret = [UInt8](1...16)
        let seal = FrameEncryptor(HashRatchet(secret)), unseal = FrameDecryptor(HashRatchet(secret), Date().addingTimeInterval(-5))
        let sender = VideoSender(5, 6), receiver = VideoReceiver(1, 5)
        var now = Date(), dice = Dice(4), arrived: [([UInt8], Bool, UInt32)] = [], asked: [UInt16] = [], keys = 0, lost = 0
        receiver.decrypt = { f in DaveFrame.parse(f).flatMap { unseal.decrypt($0, f, now) } }
        receiver.onPicture = { arrived.append(($0, $1, $2)) }
        receiver.onMissing = { asked += $0 }
        receiver.onWantsKeyframe = { keys += 1 }
        func repair() {
            receiver.tick(now)
            for s in asked { if let again = sender.again(s, now) { receiver.addRepaired(again, now) } }
            asked = []
        }
        for (i, p) in sent.enumerated() {
            guard let hidden = seal.encryptVideo(H264.withPlainSettings(p.frame)) else { throw CheckFailed(description: "couldn't encrypt a real picture") }
            for packet in sender.cut(hidden, p.time, now) {
                if i > 0 && Int.random(in: 0..<100, using: &dice) < 10 { lost += 1; continue }
                receiver.add(packet, now)
            }
            now += 0.033
            repair()
        }
        for _ in 0..<10 { now += 0.07; repair() }
        try check(lost > 0 && keys == 0 && arrived.count == sent.count, "\(arrived.count) of \(sent.count) pictures arrived, \(lost) packets lost, \(keys) full pictures asked for")

        let (seen, broken) = decode(arrived, soft: soft)
        try check(broken == 0 && seen.count == sent.count, "\(seen.count) of \(sent.count) pictures decoded, \(broken) times broken")
        // Which picture it is can't be told from the packets (the encoder may leave some out), so find the closest.
        let last = (40..<60).map { VideoCodecTests.difference(VideoCodecTests.picture(1280, 720, $0), seen[seen.count - 1]) }.min() ?? 255
        print("Video end to end: \(sent.count) pictures, \(lost) packets lost, the last one is \(String(format: "%.2f", last)) of 255 off")
        try check(last < 3, "the picture that came out isn't the one that went in: \(last) of 255 off")
        let empty = VideoCodecTests.difference(VideoCodecTests.picture(1280, 720, 0), seen[seen.count - 1])
        try check(empty > last + 2, "the comparison can't tell pictures apart: \(empty) and \(last)")
    }

    private func decode(_ pictures: [([UInt8], Bool, UInt32)], soft: Bool = false) -> ([CVPixelBuffer], Int) {
        let lock = NSLock()
        nonisolated(unsafe) var seen: [CVPixelBuffer] = [], broken = 0
        let d = VideoDecoder(soft: soft, onFrame: { p in lock.withLock { seen.append(p) } }, onBroken: { lock.withLock { broken += 1 } })
        for (f, key, time) in pictures { d.add(f, key: key, time: time); usleep(3000) }
        for _ in 0..<100 where lock.withLock({ seen.count < pictures.count && broken == 0 }) { usleep(20_000) }
        return lock.withLock { (seen, broken) }
    }

    // Asking for a full picture, a new bitrate, a still picture, and a window that changes size.
    func testEncoderFollows() throws {
        let tape = Tape(), e = tape.encoder(1080)
        defer { e.stop() }
        film(e, 3024, 1964, 0..<20) { i in if i == 10 { e.key() } }
        let fit = VideoEncoder.fit(3024, 1964, 1080)
        try check(tape.said.sizes == ["\(fit.width)x\(fit.height)"] && fit.height == 1080, "size: \(tape.said.sizes)")
        try check(tape.pictures.filter { H264.isKeyframe($0.frame) }.count == 2, "asked once, got \(tape.pictures.filter { H264.isKeyframe($0.frame) }.count - 1)")
        let sps = H264.lengths(tape.pictures[0].frame).settings.first ?? []
        try check(sps.count > 3 && sps[1] == 0x42 && sps[3] <= 0x28, "1080p isn't baseline 4.0 or lower: \(Hex.encode(sps))")

        // Nothing moves: about one picture a second, and one right away when it's wanted.
        var before = tape.pictures.count
        usleep(2_300_000)
        try check((1...3).contains(tape.pictures.count - before), "a still screen sent \(tape.pictures.count - before) pictures in 2.3 s")
        before = tape.pictures.count
        e.key()
        usleep(500_000)
        try check(tape.pictures.dropFirst(before).contains { H264.isKeyframe($0.frame) }, "a still screen can't give a full picture")

        film(e, 801, 603, 0..<6)
        try check(tape.said.sizes.last == "\(VideoEncoder.fit(801, 603, 1080).width)x\(VideoEncoder.fit(801, 603, 1080).height)" && tape.said.sizes.count == 2, "resized: \(tape.said.sizes)")
        guard let key = tape.pictures.last(where: { H264.isKeyframe($0.frame) }) else { throw CheckFailed(description: "no full picture") }
        try check(decode([(key.frame, true, key.time)]).0.first.map { CVPixelBufferGetHeight($0) } == VideoEncoder.fit(801, 603, 1080).height, "the resized picture doesn't decode")
    }

    // A quarter of the bitrate gives a smaller stream. The pictures are noise, which costs bits.
    func testBitrate() throws {
        func bytes(_ bps: Int) -> Int {
            let tape = Tape(), e = tape.encoder(720)
            defer { e.stop() }
            e.rate(bps)
            var dice = Dice(3)
            for _ in 0..<45 {
                let p = VideoCodecTests.picture(640, 360, 0)
                CVPixelBufferLockBaseAddress(p, [])
                let y = CVPixelBufferGetBaseAddressOfPlane(p, 0)!.assumingMemoryBound(to: UInt64.self)
                for i in 0..<(CVPixelBufferGetBytesPerRowOfPlane(p, 0) * 360 / 8) { y[i] = dice.next() & 0x7F7F_7F7F_7F7F_7F7F }
                CVPixelBufferUnlockBaseAddress(p, [])
                e.q.sync { e.add(p) }
                usleep(33_500)
            }
            usleep(100_000)
            return tape.pictures.dropFirst(15).reduce(0) { $0 + $1.frame.count }
        }
        let much = bytes(4_000_000), little = bytes(1_000_000)
        print("Bitrate: \(much) and \(little) bytes a second at 4 and 1 Mbit/s")
        try check(little < much * 2 / 3, "the bitrate isn't followed: \(much) and \(little)")
    }

    // Garbage and pictures without their beginning ask for a full one, and it goes on from there.
    func testDecoderRecovers() throws {
        let tape = Tape(), e = tape.encoder(720)
        film(e, 640, 360, 0..<8) { i in if i == 5 { e.key() } }
        e.stop()
        let all = tape.pictures
        guard let second = all.lastIndex(where: { H264.isKeyframe($0.frame) }), second > 0 else { throw CheckFailed(description: "no second full picture") }
        let lock = NSLock()
        nonisolated(unsafe) var seen = 0, broken = 0
        let d = VideoDecoder(onFrame: { _ in lock.withLock { seen += 1 } }, onBroken: { lock.withLock { broken += 1 } })
        d.add(all[1].frame, key: false, time: 1)
        d.add(H264.start + [0x65, 1, 2, 3], key: true, time: 2)   // no settings
        d.add(H264.start + [0x67, 0x42] + H264.start + [0x68] + H264.start + [0x65, 1, 2, 3], key: true, time: 3)
        usleep(200_000)
        d.add(all[1].frame, key: false, time: 4)   // already asked
        usleep(50_000)
        try check(lock.withLock { seen == 0 && broken == 3 }, "garbage: \(seen) seen, \(broken) broken")
        for p in all[second...] { d.add(p.frame, key: H264.isKeyframe(p.frame), time: p.time) }
        usleep(400_000)
        try check(lock.withLock { seen == all.count - second && broken == 3 }, "after a full picture: \(seen) of \(all.count - second) seen, \(broken) broken")
    }

    // A 1200 x 900 point window on a Retina screen, shown at three quarters to fit the stream.
    func testSharedWindowSize() {
        let rect = CGRect(x: 0, y: 0, width: 900, height: 675).dictionaryRepresentation
        XCTAssertEqual(ScreenShare.original([.contentRect: rect, .contentScale: 0.75, .scaleFactor: 2.0]), CGSize(width: 2400, height: 1800))
        XCTAssertNil(ScreenShare.original([.contentRect: rect, .contentScale: 0.0, .scaleFactor: 2.0]))
        XCTAssertNil(ScreenShare.original([:]))
    }

    func testFit() {
        XCTAssert(VideoEncoder.fit(1920, 1080, 720) == (1280, 720))
        XCTAssert(VideoEncoder.fit(640, 480, 720) == (640, 480))
        XCTAssert(VideoEncoder.fit(3440, 1440, 1080) == (1920, 804))
        XCTAssert(VideoEncoder.fit(1080, 1920, 720) == (406, 720))
        XCTAssert(VideoEncoder.fit(1, 1, 720) == (2, 2))
    }
}
