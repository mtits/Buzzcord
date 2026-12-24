import Foundation
import os

// One picture on the call window: someone's camera, or the screen they share.
enum VideoTile: Hashable {
    case camera(String), screen(String)   // user id
    var owner: String { switch self { case .camera(let u), .screen(let u): return u } }
    var isScreen: Bool { if case .screen = self { return true } else { return false } }
}

// Encoded pictures between the window's encoders and decoders and whichever connections are up
// right now. Used from the encoder's, the connections' and the main thread.
final class VideoWires: Sendable {
    struct Ends {
        var camera: VoiceConnection?, screen: VoiceConnection?
        var onPicture: ((VideoTile, [UInt8], Bool, UInt32) -> Void)?   // Annex B picture, a full one, its RTP time
        // What the encoder should do; true is the screen's.
        var onKeyframeWanted: ((Bool) -> Void)?
        var onBitrateWanted: ((Bool, Int) -> Void)?
    }
    private let ends = OSAllocatedUnfairLock(uncheckedState: Ends())

    func set(_ f: (inout Ends) -> Void) { ends.withLockUnchecked { f(&$0) } }
    private var now: Ends { ends.withLockUnchecked { $0 } }

    func sendCamera(_ frame: [UInt8], _ time: UInt32) { now.camera?.sendPicture(frame, time) }
    func sendScreen(_ frame: [UInt8], _ time: UInt32) { now.screen?.sendPicture(frame, time) }

    func receive(_ tile: VideoTile, _ frame: [UInt8], _ key: Bool, _ time: UInt32) { now.onPicture?(tile, frame, key, time) }

    // What a connection reports, passed on. tile is nil on the call's own, which carries cameras.
    func connect(_ v: VideoLine, _ tile: VideoTile? = nil) {
        v.onPicture = { [weak self] u, f, key, time in self?.receive(tile ?? .camera(String(u)), f, key, time) }
        v.onKeyframeWanted = { [weak self] in self?.now.onKeyframeWanted?(tile != nil) }
        v.onBitrateWanted = { [weak self] bps in self?.now.onBitrateWanted?(tile != nil, bps) }
    }
}

// The video half of a call. Cameras travel on the call's own connection. Every screen share is a
// connection of its own, which Discord calls a stream: we ask the main gateway for it, and it
// tells us where to connect. Both come back by themselves after the call does.
@MainActor
final class CallVideo {
    // Our screen share, or one we're watching.
    private final class Share {
        let owner: String, own: Bool
        var key = "", rtcServer: String?, endpoint: String?, token: String?
        var live = false, asking = false
        var conn: VoiceConnection?
        var line = 0, tries = 0          // line counts attempts, so news about an old one is ignored
        var lostAt = Date(), liveAt: Date?
        init(_ owner: String, own: Bool) { self.owner = owner; self.own = own }
    }

    private static let cameraBitrate = 2_500_000
    private static let streamAudio: UInt64 = 1 << 63   // a share's sound plays next to its owner's voice

    private unowned let call: VoiceCall   // owns us
    nonisolated let wires = VideoWires()
    var onNotice: ((String) -> Void)?     // something the user should know
    private(set) var cameraOn = false, refused = false
    private var shares: [Share] = []
    private var showing = false
    private var camera = (width: 0, height: 0), screen = (width: 0, height: 0)
    private var failures = 0

    init(_ call: VoiceCall) { self.call = call }

    private var me: String { call.session.me?.id ?? "" }
    private func find(_ owner: String) -> Share? { shares.first { $0.owner == owner } }

    var sharing: Bool { find(me) != nil }
    func isLive(_ owner: String) -> Bool { find(owner)?.live ?? false }
    func isWatching(_ owner: String) -> Bool { owner != me && find(owner) != nil }

    // A window shows this call, so other people's video should come in.
    func show(_ on: Bool) {
        showing = on
        call.conn?.wantVideo(on)
        if !on { for s in shares where !s.own { stopWatching(s.owner) } }
    }

    // MARK: - camera

    func setCamera(_ on: Bool, _ width: Int = 0, _ height: Int = 0) {
        if call.ended { return }
        camera = (width, height)
        let changed = on != cameraOn
        cameraOn = on
        call.session.selfVideo = on
        if on { call.conn?.startVideo(width, height, CallVideo.cameraBitrate) } else { call.conn?.stopVideo() }
        if changed { call.update() }
        call.changed()
    }

    // The call has a session again: carry on where the old one was.
    func again(_ c: VoiceConnection, canSend: Bool, first: Bool) {
        failures = 0
        c.wantVideo(showing)
        if cameraOn {
            if canSend { c.startVideo(camera.width, camera.height, CallVideo.cameraBitrate) }
            else {
                setCamera(false)
                onNotice?("The call came back without video, so your camera is off.")
            }
        }
        if !first { for s in shares { again(s, "the call reconnected") } }
    }

    // Talking matters more than video: if the voice server keeps refusing us with it, go without.
    func failed() {
        failures += 1
        if refused || failures < 3 { return }
        refused = true
        Log.write("call: trying without video")
    }

    // A picture couldn't be shown: get a full one.
    func restart(_ tile: VideoTile) {
        guard let u = UInt64(tile.owner) else { return }
        (tile.isScreen ? find(tile.owner)?.conn : call.conn)?.restartVideo(u)
    }

    // MARK: - screens

    private func keyFor(_ owner: String) -> String { (call.guildId.map { "guild:" + $0 } ?? "call") + ":" + call.channel.id + ":" + owner }
    private var screenBitrate: Int { screen.height > 720 ? 6_000_000 : 4_000_000 }

    // Discord's own limits for sharing: 1080p with Nitro or on a boosted server, else 720p.
    var maxScreenHeight: Int {
        let boosted = (call.session.guild(of: call.channel)?.premiumTier ?? 0) >= 2
        return boosted || [1, 2].contains(call.session.me?.premiumType ?? 0) ? 1080 : 720
    }

    func startSharing(_ width: Int, _ height: Int) {
        if call.ended { return }
        screen = (width, height)
        guard let s = find(me) else { begin(me); return }
        if s.live { s.conn?.startVideo(width, height, screenBitrate) }   // the shared window changed size
    }

    func stopSharing() { finish(find(me)) }
    func watch(_ owner: String) { if !call.ended && owner != me && find(owner) == nil { begin(owner) } }
    func stopWatching(_ owner: String) { if owner != me { finish(find(owner)) } }

    func setVolume(_ user: UInt64, _ v: Float) { call.audio?.setVolume(CallVideo.streamAudio | user, v) }

    private func begin(_ owner: String) {
        let s = Share(owner, own: owner == me)
        shares.append(s)
        Log.write("call: " + (s.own ? "sharing the screen" : "watching a screen"))
        if call.pretending { s.live = true } else { ask(s) }
        call.changed()
    }

    private func has(_ s: Share, _ line: Int) -> Bool { !call.ended && line == s.line && shares.contains { $0 === s } }
    private func tell(_ op: Int, _ d: JObj) { call.session.gateway.send(["op": op, "d": d]) }

    private func later(_ s: Share, _ ms: Int, _ then: @escaping @MainActor (CallVideo) -> Void) {
        let mine = s.line
        Task { [weak self, weak call] in   // the call owns us, so while it's here we are too
            try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
            if call != nil, let self, self.has(s, mine) { then(self) }
        }
    }

    // Asks Discord for the stream; the answer comes as events. Nothing within ten seconds: again.
    private func ask(_ s: Share) {
        s.line += 1
        s.key = keyFor(s.owner)   // a moderator may have moved us
        s.rtcServer = nil; s.endpoint = nil; s.token = nil
        s.asking = true
        if s.own { tell(18, ["type": call.guildId != nil ? "guild" : "call", "guild_id": call.guildId ?? JNull, "channel_id": call.channel.id, "preferred_region": JNull]) }
        else { tell(20, ["stream_key": s.key]) }
        later(s, 10000) { if s.conn == nil { $0.again(s, "no answer from Discord") } }
    }

    private func again(_ s: Share, _ why: String) {
        guard has(s, s.line) else { return }
        Log.write("call: the \(s.own ? "screen share" : "watched screen") starts over: \(why)")
        s.line += 1
        let wasLive = s.live
        drop(s)
        s.asking = false
        if wasLive, let at = s.liveAt, Date().timeIntervalSince(at) > VoiceCall.settled { s.tries = 0 }
        if wasLive || s.tries == 0 { s.lostAt = Date() }
        call.changed()
        if s.liveAt == nil && s.tries >= 1 || Date().timeIntervalSince(s.lostAt) > VoiceCall.giveUp {
            finish(s, s.own ? "Discord didn't start your screen share. You may not have permission in this channel." : "Couldn't open that screen share.")
            return
        }
        tell(19, ["stream_key": s.key])   // Discord may still have the old one
        let wait = min(15000, 800 << min(s.tries, 5))
        s.tries += 1
        later(s, wait) { if $0.call.connected { $0.ask(s) } }   // else the call asks again once it's back
    }

    private func drop(_ s: Share) {
        s.live = false
        s.conn?.stop()
        s.conn = nil
        if s.own { wires.set { $0.screen = nil } }
        if let u = UInt64(s.owner) { call.audio?.removeUser(CallVideo.streamAudio | u) }
    }

    private func finish(_ share: Share?, _ why: String? = nil) {
        guard let s = share, let i = shares.firstIndex(where: { $0 === s }) else { return }
        shares.remove(at: i)
        s.line += 1
        drop(s)
        tell(19, ["stream_key": s.key])
        Log.write("call: the \(s.own ? "screen share" : "watched screen") ended" + (why.map { ": " + $0 } ?? ""))
        if let why { onNotice?(why) }
        call.changed()
    }

    // STREAM_CREATE, _SERVER_UPDATE and _DELETE.
    func onStream(_ what: String, _ d: JObj) {
        guard let s = shares.first(where: { $0.key == d.str("stream_key") }) else { return }
        if what == "STREAM_DELETE" {
            if !s.asking { return }   // the answer to our own op 19
            let reason = d.str("reason")
            if d.bool("unavailable") || s.own && reason != "stream_full" && reason != "unauthorized" { again(s, "Discord dropped it") }
            else if reason == "stream_ended" { ended(s) }
            else { finish(s, reason == "stream_full" ? "That screen share is full." : reason == "unauthorized" ? "Discord doesn't allow that screen share for this account." : nil) }
            return
        }
        if what == "STREAM_CREATE" {
            s.rtcServer = d.str("rtc_server_id") ?? s.rtcServer
            if s.conn != nil { return }
        } else {
            guard let endpoint = d.str("endpoint"), let token = d.str("token") else { return }
            if s.conn != nil && token == s.token && endpoint == s.endpoint { return }
            s.endpoint = endpoint
            s.token = token
        }
        open(s)
    }

    // They stopped, or only lost their connection for a moment.
    private func ended(_ s: Share) {
        s.line += 1
        drop(s)
        s.asking = false
        call.changed()
        later(s, 3000) { if $0.call.hasScreen(s.owner) { $0.again(s, "it's still on") } else { $0.finish(s) } }
    }

    private func open(_ s: Share) {
        guard let rtcServer = s.rtcServer, let endpoint = s.endpoint, let token = s.token, let uid = UInt64(me), let group = UInt64(rtcServer), group > 0,
              let session = call.server?.sessionId else { return }
        s.line += 1
        let mine = s.line
        s.conn?.stop()
        s.live = false
        let c = VoiceConnection(endpoint: endpoint, serverId: rtcServer, userId: uid, group: group - 1, sessionId: session, token: token, video: .screen)
        let now: (@escaping @MainActor (CallVideo) -> Void) -> Void = { [weak self, weak call] what in
            DispatchQueue.main.async { if call != nil, let self, self.has(s, mine) { what(self) } }
        }
        c.onReady = { now { $0.live(s) } }
        c.onClosed = { code in now { $0.again(s, "connection lost (code \(code))") } }
        if let v = c.video { wires.connect(v, .screen(s.owner)) }
        if !s.own, let owner = UInt64(s.owner), let audio = call.audio {
            audio.setVolume(CallVideo.streamAudio | owner, Float(call.volume(s.owner)) / 100)
            c.onOpus = { u, seq, f in audio.receive(CallVideo.streamAudio | u, seq, f) }
        }
        s.conn = c
        if s.own { wires.set { $0.screen = c } }
        c.start()
    }

    private func live(_ s: Share) {
        s.live = true
        s.liveAt = Date()
        Log.write("call: the \(s.own ? "screen share" : "watched screen") is live")
        if s.own {
            s.conn?.startVideo(screen.width, screen.height, screenBitrate)
            tell(22, ["stream_key": s.key, "paused": false])
        } else { s.conn?.wantVideo(true) }
        call.changed()
    }

    // The call is over.
    func end() {
        for s in shares {
            s.line += 1
            drop(s)
            tell(19, ["stream_key": s.key])
        }
        shares.removeAll()
        cameraOn = false
        call.session.selfVideo = false
    }
}

// What the layouts show about video.
@MainActor
extension VoiceCall {
    var cameraOn: Bool { video.cameraOn }
    var sharing: Bool { video.sharing }
    var maxScreenHeight: Int { video.maxScreenHeight }

    func hasCamera(_ userId: String) -> Bool { userId == session.me?.id ? cameraOn : state(of: userId)?.selfVideo ?? false }
    func hasScreen(_ userId: String) -> Bool { userId == session.me?.id ? sharing : state(of: userId)?.selfStream ?? false }
    func isMuted(_ userId: String) -> Bool {
        if userId == session.me?.id { return muted || deafened }
        return state(of: userId).map { $0.selfMute || $0.mute || $0.selfDeaf || $0.deaf } ?? false
    }
    // The share's connection is up: ours goes out, or theirs comes in.
    func isLive(_ owner: String) -> Bool { video.isLive(owner) }
    func isWatching(_ owner: String) -> Bool { video.isWatching(owner) }

    private func state(of userId: String) -> VoiceState? {
        guard let s = session.voiceStates[userId], s.channelId == channel.id else { return nil }
        return s
    }
}
