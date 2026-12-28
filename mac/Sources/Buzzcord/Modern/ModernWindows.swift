import AppKit
import Carbon.HIToolbox
import SwiftUI

// What the classic layout does in windows of its own, for the modern page (ui/windows.js): audio,
// the shortcut, signing in, donating, and every question or message Buzzcord has. The rule: in the
// modern layout nothing opens in the classic look. Same names as src/Modern/ModernWindows.cs.
extension ModernWindowController {
    // MARK: - audio

    func audio() -> JObj {
        let all = AudioDevices.all()
        func list(_ input: Bool) -> [JObj] { all.filter { (input ? $0.inputs : $0.outputs) > 0 }.map { ["id": $0.uid, "name": $0.name] } }
        func normal(_ input: Bool) -> String {
            let id = AudioDevices.defaultDevice(input: input)
            return "System default" + (all.first { $0.id == id }.map { " (\($0.name))" } ?? "")
        }
        return ModernModel.obj([
            "inputs": list(true), "input": AudioDevices.savedInput, "inputName": Prefs.string(AudioDevices.inputKey + "Name"), "inputDefault": normal(true),
            "outputs": list(false), "output": AudioDevices.savedOutput, "outputName": Prefs.string(AudioDevices.outputKey + "Name"), "outputDefault": normal(false),
            "ptt": VoiceManager.pushToTalk, "key": VoiceManager.pushToTalkKey, "keys": VoiceManager.pttKeys.map { [$0.0, $0.1] },
            "sensitivity": Int(VoiceManager.sensitivity.rounded()), "gain": VoiceManager.gainPercent, "joinMuted": VoiceManager.joinMuted,
        ])
    }

    // Saved and used at once, also by a call that's going on.
    func setAudio(_ key: String, _ value: String) throws {
        func number(_ low: Int, _ high: Int) throws -> Int {
            guard let n = Int(value) else { throw Problem("That isn't a number: " + value) }
            return max(low, min(high, n))
        }
        switch key {
        case "input", "output":
            let k = key == "input" ? AudioDevices.inputKey : AudioDevices.outputKey
            // One that isn't connected keeps the name it had.
            if let d = AudioDevices.all().first(where: { $0.uid == value }) { Prefs.set(k + "Name", d.name) }
            Prefs.set(k, value)
        case "ptt": Prefs.set("VoicePushToTalk", value == "1")
        case "key":
            guard VoiceManager.pttKeys.contains(where: { $0.0 == value }) else { throw Problem("Push to talk can't use that key.") }
            Prefs.set("VoicePttKey", value)
        case "sensitivity": Prefs.set("VoiceSensitivity", Double(try number(-80, 0)))
        case "gain": Prefs.set("VoiceGain", Double(try number(0, 200)))
        case "joinMuted": Prefs.set("VoiceJoinMuted", value == "1")
        default: throw Problem("unknown audio setting " + key)
        }
        let device = key == "input" || key == "output"
        if let call = VoiceManager.shared.current {
            if device { call.devicesChanged() } else { call.applySettings() }
        } else if let mic = extras.mic {
            if device { mic.restart() } else { mic.inputGain = Float(VoiceManager.gainPercent) / 100 }
        }
    }

    // Test my mic: the level, about 15 times a second, until the page or this window goes away.
    func startMic() async throws {
        stopMic()
        guard VoiceManager.shared.current == nil else { throw Problem("You're in a call, and it uses what you change here right away. Test your mic when it's over.") }
        guard await VoiceManager.micAllowed() else { throw Problem("Microphone access is off for Buzzcord. Turn it on in System Settings > Privacy & Security > Microphone.") }
        guard showing, VoiceManager.shared.current == nil else { return }
        let a = AudioEngine()
        a.muted = true
        a.inputGain = Float(VoiceManager.gainPercent) / 100
        a.onLevel = { [weak self] db in DispatchQueue.main.async { self?.extras.level = db } }
        extras.level = -100
        try a.start(captureOnly: true)
        extras.mic = a
        extras.tick = Timer.scheduledTimer(withTimeInterval: 0.066, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if VoiceManager.shared.current != nil { self.stopMic(); return }   // a call began: it has the mic now
                let db = self.extras.level
                self.event("mic", db.isFinite ? (Double(db) * 10).rounded() / 10 : -100)
            }
        }
    }

    func stopMic() {
        guard let mic = extras.mic else { return }
        extras.tick?.invalidate()
        extras.tick = nil
        mic.stop()
        extras.mic = nil
        event("mic", JNull)
    }

    // MARK: - the shortcut

    func hotkey(_ problem: String? = nil) -> JObj {
        ModernModel.obj(["on": GlobalShortcut.combo != nil, "text": GlobalShortcut.saved.display, "problem": problem])
    }

    // One that macOS refuses isn't kept.
    func setHotkey(_ combo: GlobalShortcut.Combo?) -> JObj {
        if let combo, !GlobalShortcut.Combo.usable(combo.modifiers) { return hotkey("Include Command, Option or Control. A shortcut with only Shift would get in the way of typing.") }
        let old = GlobalShortcut.combo, was = GlobalShortcut.saved
        GlobalShortcut.combo = combo
        if GlobalShortcut.shared.apply() { return hotkey() }
        let problem = GlobalShortcut.shared.problem
        GlobalShortcut.combo = was
        GlobalShortcut.combo = old
        GlobalShortcut.shared.apply()
        return hotkey(problem)
    }

    // The next keys pressed become the shortcut. Escape, a click or leaving the window gives up.
    // While it waits, the old shortcut is off, so pressing it records it.
    func catchHotkey() async -> JObj {
        caught(nil)
        GlobalShortcut.shared.unregister()
        extras.keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] e in
            guard let self, self.extras.wait != nil else { return e }
            if e.type != .keyDown || self.window?.isKeyWindow != true { self.caught(nil); return e }
            self.caught(e.keyCode == UInt16(kVK_Escape) ? nil
                : GlobalShortcut.Combo(keyCode: UInt32(e.keyCode), modifiers: GlobalShortcut.Combo.carbon(e.modifierFlags), key: GlobalShortcut.Combo.keyName(e)))
            return nil
        }
        let combo = await withCheckedContinuation { extras.wait = $0 }
        guard let combo else { GlobalShortcut.shared.apply(); return hotkey() }
        let r = setHotkey(combo)
        if r.str("problem") != nil { GlobalShortcut.shared.apply() }
        return r
    }

    func caught(_ combo: GlobalShortcut.Combo?) {
        if let k = extras.keys { NSEvent.removeMonitor(k); extras.keys = nil }
        extras.wait?.resume(returning: combo)
        extras.wait = nil
    }

    // MARK: - questions and messages

    // no: nil for a message with just one button. Closing it counts as no.
    func question(_ title: String, _ text: String, yes: String, no: String?) async -> Bool {
        show()
        extras.lastQuestion += 1
        let id = String(extras.lastQuestion)
        let what = ModernModel.obj(["id": id, "title": title, "text": text, "yes": yes, "no": no])
        return await withCheckedContinuation { k in
            extras.questions.append((id, what, k))
            event("ask", what)
        }
    }

    func reply(_ id: String?, _ yes: Bool) {
        guard let i = extras.questions.firstIndex(where: { $0.id == id }) else { return }
        extras.questions.remove(at: i).reply.resume(returning: yes)
    }

    // The page has just (re)started: what it was asked before that.
    func askAgain() {
        stopWindows()
        for q in extras.questions { event("ask", q.what) }
    }

    func stopWindows() {
        stopMic()
        stopQr()
        caught(nil)
    }

    // MARK: - signing in

    func stopQr() {
        extras.auth?.cancel()
        extras.auth = nil
    }

    func startQr() {
        stopQr()
        guard Notice.accept() else {
            // Quit on the first-run notice: nothing to stay open for without an account.
            if app?.accounts.isEmpty == true { NSApp.terminate(nil) }
            event("signin", ["problem": "Sign-in was cancelled."])
            return
        }
        let me = RemoteAuth()
        extras.auth = me
        func say(_ pairs: KeyValuePairs<String, Any?>) { if extras.auth === me { event("signin", ModernModel.obj(pairs)) } }
        me.onQr = { url in say(["qr": LoginModel.qrImage(url).flatMap(Self.data), "text": "Waiting for you to scan…"]) }
        me.onScanned = { name, picture in say(["picture": picture, "text": "Hi \(name)! Confirm the login on your phone."]) }
        me.onFailed = { why in say(["problem": why]) }
        me.onSuccess = { [weak self] token in
            say(["text": "Signing in…"])
            Task { do { try await self?.signIn(token) } catch { say(["problem": error.localizedDescription]) } }
        }
        extras.startAuth(me)
    }

    // The token goes to Discord and the keychain, never back to the page.
    func signIn(_ token: String) async throws {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        guard !t.isEmpty else { throw Problem("Paste your token first.") }
        guard Notice.accept() else { throw Problem("Sign-in was cancelled.") }
        do { _ = try await Api(token: t).get("/users/@me") } catch let e as ApiError where e.status == 401 { throw Problem("Discord didn't accept that token.") }
        stopQr()
        event("signin", ["done": true])
        if let to = extras.signedIn { to(t) } else { app?.addAccount(t, save: true) }
    }

    // MARK: - pictures

    static func data(_ image: NSImage) -> String? {
        guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return nil }
        return "data:image/png;base64," + png.base64EncodedString()
    }

    static func links() -> JObj {
        func qr(_ q: DonateQR) -> String? { q.url.flatMap { try? Data(contentsOf: $0) }.map { "data:image/png;base64," + $0.base64EncodedString() } }
        return ModernModel.obj(["site": AppDelegate.siteUrl, "source": AppDelegate.sourceUrl, "paypal": AppDelegate.donateUrl, "gcash": qr(.gcash), "bank": qr(.bank)])
    }

    // What the functions above keep between calls.
    final class Extras {
        var mic: AudioEngine?
        var tick: Timer?
        var level: Float = -100
        var keys: Any?
        var wait: CheckedContinuation<GlobalShortcut.Combo?, Never>?
        var questions: [(id: String, what: JObj, reply: CheckedContinuation<Bool, Never>)] = []
        var lastQuestion = 0
        var auth: RemoteAuth?
        // The tests stand in for Discord and the keychain here.
        var startAuth: @MainActor (RemoteAuth) -> Void = { $0.start() }
        var signedIn: ((String) -> Void)?
    }
}

// A question or a message from anywhere in the app: part of the modern window when that's the
// layout, an ordinary alert otherwise. no: nil for a message with one button.
@MainActor
func question(_ title: String, _ text: String, yes: String, no: String?) async -> Bool {
    if let m = ModernWindowController.current, m.pageReady { return await m.question(title, text, yes: yes, no: no) }
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = text
    alert.addButton(withTitle: yes)
    if let no { alert.addButton(withTitle: no) }
    return alert.runModal() == .alertFirstButtonReturn
}

// The modern look for a window that can't be part of the page because it comes up while that's
// hidden: a ringing call and the captcha. The colours are the page's own (ui/style.css).
enum Flat {
    @MainActor static var on: Bool { ModernWindowController.current != nil }

    private static func c(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            let v = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        })
    }
    static let back = c(0xFFFFFF, 0x1C1925), ink = c(0x211C2C, 0xEDEAF4), dim = c(0x6A627A, 0xA49CB6), green = c(0x1F8A50, 0x1F8A50), red = c(0xCF2F47, 0xCF2F47)
}

struct FlatButton: ButtonStyle {
    let fill: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: ts(13), weight: .semibold)).foregroundStyle(.white)
            .frame(maxWidth: .infinity).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 8).fill(fill.opacity(configuration.isPressed ? 0.8 : 1)))
    }
}
