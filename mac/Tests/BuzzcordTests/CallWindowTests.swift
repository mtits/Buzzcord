import AppKit
import CoreVideo
import os
import XCTest
@testable import Buzzcord

// The call window itself, never seen on screen: made-up pictures go through the Mac's own encoder,
// a fake voice server and back, and clicks go straight to the window.
@MainActor
final class CallWindowTests: XCTestCase {
    override func setUp() async throws {
        _ = NSApplication.shared
        CallStage.pretend = { screen, q, frame in CallDemo.Pretend(screen ? "" : "🐙", q, frame) }
    }

    override func tearDown() async throws { CallStage.pretend = nil }

    // Another person with the same engine, who films and looks.
    private final class Person {
        let friend: Friend
        private var encoder: VideoEncoder?, film: CallDemo.Pretend?
        private let decoder: VideoDecoder
        private let lock = NSLock()
        private nonisolated(unsafe) var seen: [(width: Int, height: Int)] = []
        var pictures: Int { lock.withLock { seen.count } }
        var size: String { lock.withLock { seen.last.map { "\($0.width)x\($0.height)" } ?? "none" } }

        init(_ d: FakeDiscord, _ room: String, _ kind: VideoLine.Kind) async throws {
            friend = try await Friend(d, room, kind)
            nonisolated(unsafe) var add: (CVPixelBuffer) -> Void = { _ in }
            let line = friend.line
            decoder = VideoDecoder(onFrame: { add($0) }, onBroken: { line.restartVideo(100) })
            add = { [weak self] p in self?.saw(CVPixelBufferGetWidth(p), CVPixelBufferGetHeight(p)) }
            // Set after the first full picture may have gone by: the decoder has to sort that out.
            line.q.sync { [decoder] in line.video?.onPicture = { u, f, key, time in if u == 100 { decoder.add(f, key: key, time: time) } } }
        }

        private nonisolated func saw(_ width: Int, _ height: Int) { lock.withLock { seen.append((width, height)) } }

        func turnOn() {
            let line = friend.line
            let e = VideoEncoder(max: 720, onPicture: { f, t in line.sendPicture(f, t) }, onSize: { w, h in line.startVideo(w, h, 2_500_000) }, onFail: { _ in })
            line.q.sync { line.video?.onKeyframeWanted = { e.key() } }
            film = CallDemo.Pretend("🦊", e.q) { e.add($0) }
            encoder = e
        }

        func leave() { film?.stop(); encoder?.stop(); friend.line.stop() }
    }

    private func says(_ d: FakeDiscord, _ what: JObj) {
        d.session.inject("VOICE_STATE_UPDATE", ["user_id": "200", "channel_id": "914", "guild_id": "900", "session_id": "x"].merging(what) { $1 })
    }

    func testCamerasBothWays() async throws {
        try await FakeDiscord.inCall { d, call in
            let them = try await Person(d, "900", .camera)
            defer { them.leave() }
            let window = CallWindow.make(call), stage = window.stage
            stage.toggleCamera()
            try await until("the friend never saw a real picture of us", 8) { them.pictures > 15 }
            try check(them.size == "640x360" && call.cameraOn && stage.pictures[.camera("100")]?.shown == true, "our camera: \(them.size)")

            // Their pictures get here before Discord says that their camera is on.
            them.turnOn()
            try await Task.sleep(nanoseconds: 600_000_000)
            try check(stage.pictures[.camera("200")] == nil, "a picture of someone whose camera is off")
            says(d, ["self_video": true])
            try await until("their camera never showed", 6) { stage.pictures[.camera("200")]?.shown == true }

            d.voice.close(4006)   // a whole new voice session
            try await until("the call didn't come back", 12) { d.joins >= 2 && FakeDiscord.up(call) }
            let before = them.pictures
            try await until("no real pictures after the call came back", 8) { them.pictures > before + 15 }

            says(d, ["self_video": false])
            try await until("their tile kept its picture", 3) { stage.pictures[.camera("200")] == nil }

            // Closing the window: our camera goes off, theirs is dropped, and the call stays. The voice
            // server isn't told to send less, because that silences people.
            window.close()
            try check(!call.cameraOn && !call.session.selfVideo && FakeDiscord.up(call) && CallWindow.current == nil, "closing the window")
            try await Task.sleep(nanoseconds: 200_000_000)
            let after = them.pictures, used = OSAllocatedUnfairLock(initialState: 0)
            call.video.wires.set { $0.onPicture = { _, _, _, _ in used.withLock { $0 += 1 } } }
            try await Task.sleep(nanoseconds: 500_000_000)
            try check(them.pictures <= after + 3, "pictures still go out with the window closed")
            try check(used.withLock { $0 } == 0, "their video is still used with the window closed")
            try check(d.voice.seen.asks.allSatisfy { $0.long("any", -1) == 100 }, "asked the voice server to hold things back: \(d.voice.seen.asks)")
        }
    }

    // The Video button turns the camera on while the call is still joining.
    func testCameraOnBeforeDiscordAnswers() async throws {
        var told: [Bool] = []
        try await FakeDiscord.inCall({ d in
            let answer = d.session.gateway.forTest
            d.session.gateway.forTest = { p in
                answer?(p)
                guard p.long("op") == 4, let v = p.obj("d"), v.str("channel_id") != nil else { return }
                told.append(v.bool("self_video"))
                if told.count == 1 { VoiceManager.shared.current?.video.setCamera(true, 640, 360) }
            }
        }) { _, call in
            try check(call.cameraOn && told.first == false && told.last == true, "others weren't told that the camera is on: \(told)")
        }
    }

    func testSharingAndWatching() async throws {
        try await FakeDiscord.inCall { d, call in
            let stage = CallWindow.make(call).stage
            stage.toggleScreen()
            try await until("our screen never went live", 8) { call.isLive("100") }
            let viewer = try await Person(d, d.roomOf("guild:900:914:100"), .screen)
            defer { viewer.leave() }
            try await until("nobody saw our screen", 8) { viewer.pictures > 15 }
            try check(viewer.size == "1280x720" && stage.tiles.contains(.screen("100")), "our screen: \(viewer.size), \(stage.tiles)")

            says(d, ["self_stream": true])
            stage.watch("200")
            try check(stage.spotlight == .screen("200"), "watching makes it big")
            try await until("never got to their screen", 8) { call.isLive("200") }
            let them = try await Person(d, d.roomOf("guild:900:914:200"), .screen)
            defer { them.leave() }
            them.turnOn()
            try await until("their screen never showed", 8) { stage.pictures[.screen("200")]?.shown == true }

            // Discord ends ours: the screen is let go of, and it says why.
            d.session.inject("STREAM_DELETE", ["stream_key": "guild:900:914:100", "reason": "unauthorized"])
            try await until("still filming a screen nobody gets", 3) { stage.screen == nil }
            try check(stage.toasts.map(\.text) == ["Discord doesn't allow that screen share for this account."], "messages: \(stage.toasts.map(\.text))")

            // The call ends: the window goes with it.
            call.leave()
            try await until("the window outlived its call", 3) { CallWindow.current == nil }
        }
    }

    // MARK: - clicks

    // Straight to the window: no pointer moves and nothing is activated.
    private func press(_ w: NSWindow, _ x: CGFloat, _ y: CGFloat) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let h = w.contentView?.frame.height, let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: h - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                               windowNumber: w.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) { w.sendEvent(e) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
    }

    // Pretends to fill the screen, so nothing moves on the real one.
    private final class PaperWindow: NSWindow {
        var full = false
        override var styleMask: NSWindow.StyleMask { get { full ? super.styleMask.union(.fullScreen) : super.styleMask } set { super.styleMask = newValue } }
        override func toggleFullScreen(_ sender: Any?) { full.toggle() }
    }

    private func demoCall() throws -> VoiceCall {
        VoiceManager.quiet = true
        let s = FakeDiscord.fakeSession()
        guard let lounge = s.findChannel("914") else { throw CheckFailed(description: "no channel") }
        s.inject("VOICE_STATE_UPDATE", ["user_id": "200", "channel_id": "914", "guild_id": "900", "session_id": "x", "self_stream": true])
        let call = VoiceCall(session: s, channel: lounge)
        call.pretend("12345", talking: [])
        VoiceManager.shared.pretend(call)
        return call
    }

    func testButtonsAndTiles() throws {
        let call = try demoCall()
        let c = CallWindow.make(call), stage = c.stage
        guard let w = c.window, let view = w.contentView else { throw CheckFailed(description: "no window") }
        w.setContentSize(NSSize(width: 960, height: 640))
        // Buttons only work in a window that's there, so it is: at the very back, and invisible.
        w.alphaValue = 0
        w.ignoresMouseEvents = true
        w.orderBack(nil)
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        // The buttons, by their place in the bar: 46 wide, 10 apart, the camera with its little arrow.
        let y: CGFloat = 640 - 33, left: CGFloat = (960 - (46 * 5 + 20 + 40)) / 2
        press(w, left + 23, y)
        try check(call.muted, "Mute")
        press(w, left + 23, y)
        press(w, left + 79, y)
        try check(call.deafened && call.muted, "Deafen")
        press(w, left + 79, y)
        press(w, left + 135, y)
        try check(stage.camera != nil, "Camera")
        press(w, left + 211, y)
        try check(stage.screen != nil, "Share")
        press(w, left + 211, y)
        try check(stage.screen == nil && stage.camera != nil, "Stop sharing")

        // A click on a tile makes it big, another one puts it back. It works on a moving picture too.
        try check(stage.tiles == [.camera("100"), .camera("200"), .screen("200")] || stage.tiles == [.camera("200"), .screen("200"), .camera("100")], "tiles: \(stage.tiles)")
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let stageSize = CGSize(width: 944, height: 640 - 41 - 67 - 16), grid = CallView.grid(3, stageSize)
        let mine = stage.tiles.firstIndex(of: .camera("100")) ?? 0
        try check(stage.pictures[.camera("100")]?.shown == true, "our picture isn't there to click on")
        press(w, grid[mine].midX + 8, grid[mine].midY + 49)
        try check(stage.spotlight == .camera("100"), "a click on our own picture: \(String(describing: stage.spotlight))")
        press(w, 480, 300)
        press(w, grid[mine].minX + 8 + 30, grid[mine].maxY + 49 - 18)
        try check(stage.spotlight == .camera("100"), "a click on the name")
        press(w, 480, 300)
        try check(stage.spotlight == nil, "a second click puts it back")
        let theirs = stage.tiles.firstIndex(of: .screen("200")) ?? 0
        press(w, grid[theirs].midX + 8, grid[theirs].midY + 49 + 40)   // Watch, under the text
        try check(call.isWatching("200") && stage.spotlight == .screen("200"), "Watch")

        press(w, left + 267, y)   // Hang up
        try check(call.ended && VoiceManager.shared.current == nil, "Hang up")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        try check(CallWindow.current == nil && stage.camera == nil, "the window and the camera go with the call")
    }

    func testFullScreen() throws {
        let call = try demoCall()
        let c = CallWindow.make(call), stage = c.stage
        defer { call.leave(); c.close() }
        let paper = PaperWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        stage.window = paper
        // Two clicks: the first one already moved the tile, the second may land on another.
        stage.click(.camera("200"), count: 1)
        stage.click(.camera("100"), count: 2)
        try check(stage.fullTile == .camera("200") && paper.full && stage.spotlight == nil, "two clicks: \(String(describing: stage.fullTile))")
        stage.full(.camera("200"))
        try check(stage.fullTile == nil && !paper.full, "leaving the full screen")
        // The whole window was already on the full screen: it stays there.
        paper.full = true
        stage.full(.camera("200"))
        stage.full(.camera("200"))
        try check(stage.fullTile == nil && paper.full, "back to the window that fills the screen")
        // The person leaves while their tile fills the screen.
        paper.full = false
        stage.full(.camera("200"))
        call.session.inject("VOICE_STATE_UPDATE", ["user_id": "200", "channel_id": JNull, "guild_id": "900", "session_id": "x"])
        call.changed()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        try check(stage.fullTile == nil && !paper.full, "a full screen of someone who left")
    }

    // Four at a time, and they go away.
    func testMessages() throws {
        let call = try demoCall()
        let c = CallWindow.make(call), stage = c.stage
        defer { call.leave(); c.close() }
        for i in 1...6 { stage.toast("message \(i)") }
        XCTAssertEqual(stage.toasts.map(\.text), ["message 3", "message 4", "message 5", "message 6"])
        RunLoop.main.run(until: Date().addingTimeInterval(4.8))
        XCTAssert(stage.toasts.isEmpty)
    }

    func testGrid() {
        let one = CallView.grid(1, CGSize(width: 944, height: 516))
        XCTAssertEqual(one[0].width, 917)
        XCTAssertEqual(CallView.grid(0, .zero), [])
        for n in 1...12 {
            let size = CGSize(width: 944, height: 516), g = CallView.grid(n, size)
            XCTAssertEqual(g.count, n)
            for (i, r) in g.enumerated() {
                XCTAssert(r.minX >= -0.5 && r.maxX <= size.width + 0.5 && r.minY >= -0.5 && r.maxY <= size.height + 0.5, "\(n) tiles, number \(i) sticks out: \(r)")
                for other in g[(i + 1)...] { XCTAssertFalse(r.insetBy(dx: 1, dy: 1).intersects(other), "\(n) tiles overlap") }
            }
        }
        XCTAssertEqual(CallView.grid(3, CGSize(width: 100, height: 100))[0].width, 120)   // never smaller
    }
}
