import AppKit
import AVFoundation
import Combine
import os

// The one call Buzzcord is in, across all accounts (there's only one mic). Joining another
// call, on any account, leaves this one first.
@MainActor
final class VoiceManager: ObservableObject {
    static let shared = VoiceManager()
    @Published private(set) var current: VoiceCall?
    static var quiet = false   // tests and the demo: no audio devices, sounds or alerts

    func isIn(_ s: Session, _ channelId: String) -> Bool { current?.session === s && current?.channel.id == channelId }

    // Joins a server voice channel, or a DM/group call (ringing the others if nobody's in it yet).
    // `then` runs once Discord has let us in.
    func join(_ account: AccountController, _ channel: Channel, then: ((VoiceCall) -> Void)? = nil) {
        Task {
            await join(account.session, channel, account)
            if let current, isIn(account.session, channel.id) { then?(current) }
        }
    }

    func join(_ session: Session, _ channel: Channel, _ account: AccountController? = nil) async {
        if isIn(session, channel.id) { return }
        current?.leave()
        if !VoiceManager.quiet {
            guard await VoiceManager.micAllowed() else {
                showError("Buzzcord needs the microphone for calls. Allow it in System Settings > Privacy & Security > Microphone, then try again.")
                return
            }
        }
        let call = VoiceCall(session: session, channel: channel, account: account)
        current = call
        await call.connect()
    }

    func leave() { current?.leave() }

    func ended(_ call: VoiceCall) {
        if current === call { current = nil }
    }

    func pretend(_ call: VoiceCall) { current = call }

    static func micAllowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    // MARK: settings

    static var pushToTalk: Bool { Prefs.bool("VoicePushToTalk", false) }
    static var pushToTalkKey: String { Prefs.string("VoicePttKey") ?? "option" }
    static var sensitivity: Float { Float((Prefs.d.object(forKey: "VoiceSensitivity") as? NSNumber)?.doubleValue ?? -50) }
    static var gainPercent: Int { (Prefs.d.object(forKey: "VoiceGain") as? NSNumber)?.intValue ?? 100 }
    static var joinMuted: Bool { Prefs.bool("VoiceJoinMuted", false) }

    static let pttKeys: [(String, String, NSEvent.ModifierFlags)] = [
        ("option", "Option (⌥)", .option), ("control", "Control (⌃)", .control), ("fn", "Fn / Globe", .function), ("shift", "Shift (⇧)", .shift),
    ]

    static func apply(_ audio: AudioEngine) {
        audio.usePushToTalk = pushToTalk
        audio.pushToTalkKey = pttKeys.first { $0.0 == pushToTalkKey }?.2 ?? .option
        audio.sensitivityDb = sensitivity
        audio.inputGain = Float(gainPercent) / 100
    }

    static func sound(_ name: String) { if !quiet { Notifier.play(name) } }
}

@MainActor
final class VoiceCall: ObservableObject {
    let session: Session
    @Published private(set) var channel: Channel
    weak var account: AccountController?
    @Published var state = "Connecting..."
    @Published var error: String?
    @Published var pingMs = -1
    @Published var muted: Bool
    @Published var deafened = false
    @Published var meTalking = false
    @Published private(set) var tick = 0   // speaking indicators and DAVE state

    private(set) var conn: VoiceConnection?
    private(set) lazy var video = CallVideo(self)
    private let onAir = OSAllocatedUnfairLock<VoiceConnection?>(initialState: nil)   // conn, for the audio thread
    private(set) var audio: AudioEngine?
    private(set) var ended = false
    private var poll: Timer?

    init(session: Session, channel: Channel, account: AccountController? = nil) {
        self.session = session
        self.channel = channel
        self.account = account
        muted = VoiceManager.joinMuted
    }

    var guildId: String? { channel.guildId }
    var connected: Bool { ready && !ended }
    var encrypted: Bool { pretending || conn.map { $0.dave.protocolVersion > 0 && $0.dave.established } == true }
    // Connected, but the end-to-end group isn't set up yet: no one can hear anyone until it is.
    // Alone in the call there's nothing to set up: Discord makes the group when a second person joins.
    var securing: Bool { connected && participants.count > 1 && (conn.map { $0.dave.protocolVersion > 0 && !$0.dave.established } ?? false) }
    var privacyCode: String? { pretendCode ?? conn?.dave.privacyCode }

    var title: String {
        if channel.isPrivate { return "Call with " + session.title(channel) }
        return "#" + (channel.name ?? "") + (session.guild(of: channel).map { " — " + $0.name } ?? "")
    }

    // Everyone in the call, us included.
    var participants: [String] {
        var list = session.voiceMembers(channel.id).sorted { session.name($0).localizedCaseInsensitiveCompare(session.name($1)) == .orderedAscending }
        if let me = session.me, !list.contains(me.id), !ended { list.insert(me.id, at: 0) }
        return list
    }

    // Their sound is playing here. Not Discord's own "speaking" message: that comes once when they
    // join and stays, so everyone looked like they were talking even when nothing could be heard.
    func isSpeaking(_ userId: String) -> Bool {
        if userId == session.me?.id { return meTalking && !muted }
        guard let u = UInt64(userId) else { return false }
        return pretendTalking.contains(u) || (audio?.isPlaying(u) ?? false)
    }

    // MARK: - staying connected
    // A call lasts until the user leaves, Discord removes us, or five minutes pass without a
    // connection. Whatever else happens, the answer is the same: ask Discord for a new voice
    // session and connect to it. `line` counts sessions, so news about an old one is ignored.

    static let giveUp: TimeInterval = 300, settled: TimeInterval = 30
    private var line = 0, tries = 0, repairs = 0
    private var lostAt = Date.distantPast, readyAt: Date?
    private var ready = false, online = false   // the voice connection has a session; and it's answering right now
    private(set) var server: VoiceServer?

    func connect() async {
        Log.write("call: joining " + (channel.isPrivate ? "a private call" : "a voice channel"))
        session.onVoiceNews = { [weak self] news in
            guard let self, !self.ended else { return }
            switch news {
            case .moved(let to): self.moved(to)
            case .forgotten: Log.write("call: the main connection started over"); self.redial()
            case .removed: self.removed()
            case .stream(let what, let d): self.video.onStream(what, d)
            }
        }
        let startCall = channel.isPrivate && session.voiceMembers(channel.id).isEmpty
        let a = AudioEngine()
        audio = a
        a.muted = muted
        a.deafened = deafened
        VoiceManager.apply(a)
        for id in session.voiceMembers(channel.id) { if let u = UInt64(id) { a.setVolume(u, Float(volume(id)) / 100) } }
        a.onFrame = { [onAir] f in onAir.withLock { $0 }?.sendOpus(f) }
        a.onTransmitting = { [weak self, onAir] t in
            onAir.withLock { $0 }?.setSpeaking(t)
            DispatchQueue.main.async { self?.meTalking = t }
        }
        a.onRestart = { [weak self] in self?.describeAudio() }
        line += 1
        let mine = line
        do {
            try await join(mine)
            if ended { return }
            if startCall {
                do { try await session.ringCall(channel.id) } catch { Log.write("ring: \(error.localizedDescription)") }
            }
        } catch {
            if ended || mine != line { return }
            session.setVoice(guildId: guildId, channelId: nil, selfMute: false, selfDeaf: false)
            end("Couldn't join: " + error.localizedDescription)
        }
    }

    // Asks Discord to let us in, and connects.
    private func join(_ mine: Int) async throws {
        let asked = (muted, deafened, video.cameraOn)
        let found = try await session.joinVoice(guildId: guildId, channelId: channel.id, selfMute: muted, selfDeaf: deafened) { !self.ended && mine == self.line }
        if ended || mine != line { return }
        open(found)
        if asked != (muted, deafened, video.cameraOn) { update() }   // a button was clicked before Discord answered
    }

    func changed() { tick += 1 }

    // The demo's call: it looks connected and reaches nobody.
    private var pretendCode: String?
    private var pretendTalking: Set<UInt64> = []
    var pretending: Bool { pretendCode != nil }

    func pretend(_ code: String, talking: Set<UInt64>) {
        pretendCode = code
        pretendTalking = talking
        ready = true
        state = "Voice connected"
        pingMs = 24
    }

    private func use(_ c: VoiceConnection?) {
        conn?.stop()
        conn = c
        onAir.withLock { $0 = c }
        video.wires.set { $0.camera = c }
        ready = false
        online = false
    }

    // Connects to a voice server, instead of the one we had if any.
    private func open(_ to: VoiceServer) {
        guard let uid = UInt64(session.me?.id ?? ""), let cid = UInt64(channel.id) else { return }
        line += 1
        let mine = line
        server = to
        let c = VoiceConnection(endpoint: to.endpoint, serverId: to.serverId, userId: uid, group: cid, sessionId: to.sessionId, token: to.token,
                                video: video.refused ? nil : .camera)
        let now: (@escaping @MainActor (VoiceCall) -> Void) -> Void = { [weak self] what in
            DispatchQueue.main.async { if let self, !self.ended, mine == self.line { what(self) } }
        }
        c.onOpus = { [audio] u, seq, f in audio?.receive(u, seq, f) }
        c.onReady = { [weak c] in
            let canSend = c?.video?.canSend ?? false
            now { $0.nowReady(canSend) }
        }
        c.onState = { st in
            now {
                $0.online = st == "Connected"
                $0.state = $0.online ? $0.connectedState : $0.readyAt == nil ? st : "Reconnecting..."
            }
        }
        c.onClosed = { code in
            now {
                if !$0.ready && code >= 4000 { $0.video.failed() }
                $0.lost(code)
            }
        }
        if let v = c.video {
            video.wires.connect(v)
            v.onChanged = { now { $0.changed() } }
        }
        c.onPing = { ms in now { $0.pingMs = ms } }
        c.onUserLeft = { [audio] u in audio?.removeUser(u); now { $0.tick += 1 } }
        c.onKeysChanged = { now { $0.tick += 1 } }
        use(c)
        c.start()
    }

    private func nowReady(_ canSendVideo: Bool) {
        let first = readyAt == nil
        ready = true
        readyAt = Date()
        Log.write(first ? "call: connected" : "call: connected again")
        if meTalking { conn?.setSpeaking(true) }
        if let conn { video.again(conn, canSend: canSendVideo, first: first) }
        if !first { return }
        if !VoiceManager.quiet {
            do { try audio?.start() } catch { Log.write("audio: \(error.localizedDescription)") }
            describeAudio()
        }
        VoiceManager.sound("Tink")
        // Speaking rings come from the audio; refresh them a few times a second.
        poll = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick += 1 }
        }
    }

    private func lost(_ code: Int) {
        Log.write("call: lost the voice session (code \(code))")
        let mine = line
        state = "Reconnecting..."
        // Connected but silent: worth starting over, but not forever if someone else's app is at fault.
        if code == -1 {
            repairs += 1
            if repairs > 5 { leave("Disconnected (the call's audio couldn't be repaired)"); return }
        }
        guard code == 4014 || code == 4022 else { redial(); return }
        Task {
            // Removed, moved, or the call is over. The main gateway says which, a moment before or after.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if ended || mine != line { return }
            if session.gateway.connected && !session.inVoice(channel.id) { end(code == 4014 ? "Disconnected (removed from the call)" : "The call ended") } else { redial() }
        }
    }

    private func redial() {
        line += 1
        let mine = line
        use(nil)
        state = "Reconnecting..."
        if tries == 0 || readyAt.map({ $0 > lostAt && Date().timeIntervalSince($0) > VoiceCall.settled }) == true { tries = 0; lostAt = Date() }
        Task {
            while true {
                try? await Task.sleep(nanoseconds: UInt64(min(15000, 500 << min(tries, 5))) * 1_000_000)
                tries += 1
                if ended || mine != line { return }
                if Date().timeIntervalSince(lostAt) > VoiceCall.giveUp { leave("Disconnected (no connection for five minutes)"); return }
                do {
                    Log.write("call: joining again, try \(tries)")
                    try await join(mine)
                    return
                } catch {
                    if ended || mine != line { return }
                    Log.write("call: \(error.localizedDescription)")
                }
            }
        }
    }

    private func moved(_ to: VoiceServer) {
        if let server, to.token == server.token, to.endpoint == server.endpoint, to.channelId == channel.id { return }
        Log.write("call: Discord moved it to another " + (to.channelId == channel.id ? "server" : "channel"))
        channel = session.findChannel(to.channelId) ?? channel
        state = "Reconnecting..."
        open(to)
    }

    private func removed() {
        // While our own connection is down this only says Discord noticed; redial takes care of it.
        guard online else { return }
        let mine = line
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !ended && mine == line && !session.inVoice(channel.id) { end("Disconnected (removed from the call)") }
        }
    }

    // MARK: - controls

    func setMuted(_ m: Bool) {
        muted = m
        if !m && deafened { deafened = false }   // unmuting also undeafens, as in Discord
        update()
    }

    func setDeafened(_ d: Bool) {
        deafened = d
        if d { muted = true } else { muted = VoiceManager.joinMuted && muted }
        update()
    }

    func update() {
        audio?.muted = muted
        audio?.deafened = deafened
        if !ended && conn != nil { session.setVoice(guildId: guildId, channelId: channel.id, selfMute: muted, selfDeaf: deafened) }
    }

    func setVolume(_ userId: String, _ percent: Int) {
        Prefs.set("VoiceVolume." + userId, percent)
        if let u = UInt64(userId) {
            audio?.setVolume(u, Float(percent) / 100)
            video.setVolume(u, Float(percent) / 100)
        }
    }

    func volume(_ userId: String) -> Int { (Prefs.d.object(forKey: "VoiceVolume." + userId) as? NSNumber)?.intValue ?? 100 }

    // Settings changed while in the call.
    func applySettings() {
        guard let audio else { return }
        VoiceManager.apply(audio)
    }

    // A different mic or speakers chosen in Voice Settings.
    func devicesChanged() { audio?.restart() }

    // Which devices the call is on, and anything that had to fall back.
    @Published private(set) var audioInfo = ""

    private func describeAudio() {
        guard let a = audio, !ended else { return }
        audioInfo = [a.usingInput?.name, a.usingOutput?.name].compactMap { $0 }.joined(separator: " → ")
            + (a.echoCancellation ? ", echo cancellation on" : ", echo cancellation off")
        error = a.problem
        if online { state = connectedState }
    }

    private var connectedState: String {
        guard let a = audio, a.usingInput != nil || a.usingOutput != nil else { return "Voice connected" }
        if !a.note.isEmpty { return a.note }
        return a.echoCancellation ? "Voice connected" : "Voice connected (no echo cancellation: use headphones)"
    }

    func leave() { leave("Disconnected") }

    private func leave(_ why: String) {
        if ended { return }
        session.setVoice(guildId: guildId, channelId: nil, selfMute: false, selfDeaf: false)
        end(why)
    }

    private func end(_ why: String) {
        if ended { return }
        ended = true
        state = why
        Log.write("call: " + why)
        session.onVoiceNews = nil
        video.end()
        session.voiceOver()
        poll?.invalidate()
        use(nil)
        audio?.stop()
        if why.hasPrefix("Couldn't") {
            error = why
            if !VoiceManager.quiet { showError(why, title: "Voice") }
        }
        VoiceManager.sound("Bottle")
        VoiceManager.shared.ended(self)
    }
}
