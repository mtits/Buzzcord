import AppKit
import CoreVideo

// Buzzcord --demo --call [light|dark|big]: the call window with made-up people, in the background.
// No camera, microphone, network or Discord. The moving pictures are drawn here, and go through the
// real encoder and decoder. "big" starts with the shared screen large.
@MainActor
enum CallDemo {
    private static var films: [AnyObject] = []

    static func run(_ words: [String]) {
        VoiceManager.quiet = true
        CallStage.pretend = { screen, q, frame in Pretend(screen ? "" : "🐙", q, frame) }
        let me = "1001", mia = "1002", otto = "1003", june = "1004", lounge = "2001"
        func user(_ id: String, _ name: String) -> JObj { ["id": id, "username": name.lowercased(), "global_name": name, "avatar": JNull, "discriminator": "0"] }
        let s = Session(token: "demo.call")
        // Plain colours instead of Discord's default pictures, which come from the network.
        for (id, name, color) in [(me, "Robin", NSColor.systemPurple), (mia, "Mia", .systemTeal), (otto, "Otto", .systemOrange), (june, "June", .systemPink)] {
            ImageCache.shared.preload("demo://call/\(id)", NSImage(size: NSSize(width: 128, height: 128), flipped: false) { r in
                color.setFill()
                r.fill()
                let t = NSAttributedString(string: String(name.prefix(1)), attributes: [.font: NSFont.systemFont(ofSize: 60, weight: .semibold), .foregroundColor: NSColor.white])
                t.draw(at: NSPoint(x: (r.width - t.size().width) / 2, y: (r.height - t.size().height) / 2))
                return true
            })
            User.demoAvatars[id] = "demo://call/\(id)"
        }
        s.inject("READY", [
            "user": user(me, "Robin"), "users": [user(mia, "Mia"), user(otto, "Otto"), user(june, "June")], "relationships": [Any](), "private_channels": [Any](),
            "guilds": [["id": "3001", "properties": ["name": "Tidepool", "owner_id": me], "roles": [["id": "3001", "name": "@everyone", "permissions": "1071698660929", "position": 0]],
                        "channels": [["id": lounge, "type": 2, "name": "Lounge", "position": 0]],
                        "voice_states": [["user_id": mia, "channel_id": lounge, "self_video": true], ["user_id": otto, "channel_id": lounge, "self_video": true, "self_stream": true],
                                         ["user_id": june, "channel_id": lounge, "self_mute": true]]]],
        ])
        guard let channel = s.findChannel(lounge) else { return }
        let call = VoiceCall(session: s, channel: channel)
        call.pretend("48213 07756 91340 22685 60917 35528", talking: [1002])
        VoiceManager.shared.pretend(call)
        let window = CallWindow.make(call)
        if let look = words.first(where: { ["light", "dark"].contains($0) }) { window.window?.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua) }

        func film(_ tile: VideoTile, _ face: String) {
            let encoder = VideoEncoder(max: 720, onPicture: { f, t in call.video.wires.receive(tile, f, H264.isKeyframe(f), t) }, onSize: { _, _ in }, onFail: { Log.write($0) })
            films += [encoder, Pretend(face, encoder.q) { encoder.add($0) }]
        }
        film(.camera(mia), "🦊")
        film(.camera(otto), "🐻")
        film(.screen(otto), "")
        window.stage.watch(otto)
        if !words.contains("big") { window.stage.click(.screen(otto), count: 1) }
        window.stage.toggleCamera()
        window.window?.orderFrontRegardless()
        print("call window \(window.window?.windowNumber ?? 0)")
        fflush(stdout)
    }

    // Films a drawing: a face that floats around, or (without one) a page somebody works on.
    final class Pretend: VideoSource, @unchecked Sendable {
        private let timer: DispatchSourceTimer
        private var n = 0

        init(_ face: String, _ q: DispatchQueue, _ onFrame: @escaping (CVPixelBuffer) -> Void) {
            timer = DispatchSource.makeTimerSource(queue: q)
            timer.schedule(deadline: .now(), repeating: .milliseconds(33))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                if let p = Pretend.draw(face, n) { onFrame(p) }
                n += 1
            }
            timer.resume()
        }

        func stop() { timer.cancel() }
        deinit { timer.cancel() }

        private static func draw(_ face: String, _ n: Int) -> CVPixelBuffer? {
            let w = face.isEmpty ? 1280 : 640, h = w * 9 / 16
            var made: CVPixelBuffer?
            CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
            guard let p = made else { return nil }
            CVPixelBufferLockBaseAddress(p, [])
            defer { CVPixelBufferUnlockBaseAddress(p, []) }
            guard let c = CGContext(data: CVPixelBufferGetBaseAddress(p), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(p), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            let t = Double(n) / 30, size = CGSize(width: w, height: h)
            if face.isEmpty { page(size, t) } else { room(face, size, t) }
            return p
        }

        private static func room(_ face: String, _ size: CGSize, _ t: Double) {
            let hue: CGFloat = ["🐙": 0.55, "🦊": 0.38, "🐻": 0.13][face] ?? 0.8
            NSGradient(starting: NSColor(hue: hue, saturation: 0.45, brightness: 0.95, alpha: 1), ending: NSColor(hue: hue, saturation: 0.6, brightness: 0.55, alpha: 1))?.draw(in: CGRect(origin: .zero, size: size), angle: -70)
            NSColor(white: 1, alpha: 0.18).setFill()
            for i in 0..<4 {
                let x = size.width * (0.12 + 0.25 * Double(i)) + 20 * sin(t * 0.7 + Double(i)), y = size.height * (0.6 + 0.2 * cos(t * 0.5 + Double(i) * 2))
                NSBezierPath(ovalIn: CGRect(x: x, y: y, width: 60, height: 60)).fill()
            }
            let s = NSAttributedString(string: face, attributes: [.font: NSFont.systemFont(ofSize: size.height * 0.55)]), box = s.size()
            s.draw(at: CGPoint(x: (size.width - box.width) / 2 + 40 * sin(t * 1.1), y: (size.height - box.height) / 2 + 14 * sin(t * 2.3)))
        }

        private static func page(_ size: CGSize, _ t: Double) {
            NSColor(white: 0.93, alpha: 1).setFill()
            CGRect(origin: .zero, size: size).fill()
            let sheet = CGRect(x: 60, y: 40, width: size.width - 120, height: size.height - 80)
            NSColor.white.setFill()
            sheet.fill()
            func say(_ text: String, _ at: CGPoint, _ size: CGFloat, _ weight: NSFont.Weight = .regular, _ color: NSColor = .black) {
                NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]).draw(at: at)
            }
            say("Aquarium opening hours", CGPoint(x: 100, y: size.height - 130), 44, .bold)
            for (i, line) in ["Visitors by day, first week of spring", "The octopus likes Thursdays best"].enumerated() { say(line, CGPoint(x: 100, y: size.height - 180 - CGFloat(i) * 34), 24, .regular, .darkGray) }
            for i in 0..<7 {
                let height = 90 + 190 * abs(sin(Double(i) * 1.3 + 0.6)) * (0.9 + 0.1 * sin(t * 1.5 + Double(i)))
                NSColor(hue: 0.72, saturation: 0.25 + 0.08 * CGFloat(i), brightness: 0.85, alpha: 1).setFill()
                NSBezierPath(roundedRect: CGRect(x: 120 + CGFloat(i) * 145, y: 110, width: 100, height: height), xRadius: 8, yRadius: 8).fill()
                say(["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"][i], CGPoint(x: 145 + CGFloat(i) * 145, y: 72), 24, .medium, .darkGray)
            }
            let at = CGPoint(x: 640 + 420 * cos(t * 0.6), y: 300 + 150 * sin(t * 0.9)), arrow = NSBezierPath()
            for (i, d) in [(0, 0), (0, -34), (8, -26), (15, -40), (21, -37), (14, -24), (25, -24)].enumerated() {
                let q = CGPoint(x: at.x + CGFloat(d.0), y: at.y + CGFloat(d.1))
                if i == 0 { arrow.move(to: q) } else { arrow.line(to: q) }
            }
            arrow.close()
            NSColor.black.setFill()
            arrow.fill()
            NSColor.white.setStroke()
            arrow.lineWidth = 2
            arrow.stroke()
        }
    }
}
