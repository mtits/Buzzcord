import CryptoKit
import Foundation
import Network

// One connection to a Discord voice server (voice gateway v8): the websocket for signalling and
// DAVE, and UDP for RTP audio with aead_aes256_gcm_rtpsize transport encryption. Opus frames go
// in and out; audio devices live in AudioEngine. The video half (a camera, or a screen share on
// a connection of its own) is in VoiceConnectionVideo.swift. Everything runs on one serial queue.
final class VoiceConnection: @unchecked Sendable {
    static let mode = "aead_aes256_gcm_rtpsize"
    static let payloadType: UInt8 = 0x78   // Opus
    static var keyPatience: TimeInterval = 20

    private let url: URL?
    private let serverId: String, sessionId: String, token: String
    private let userId: UInt64
    let dave: DaveSession
    private(set) var video: VideoLine?
    let q = DispatchQueue(label: "Buzzcord voice", qos: .userInteractive)

    private var ws: URLSessionWebSocketTask?
    private let closeCodes = SocketCloseCodes()
    private lazy var http = SocketCloseCodes.makeSession(closeCodes)
    private var heartbeat: DispatchSourceTimer?
    private var lastAck = Date()
    private var udp: NWConnection?
    private var transport: SymmetricKey?
    private var ssrcUsers: [UInt32: UInt64] = [:]
    private(set) var ssrc: UInt32 = 0
    private var sendNonce: UInt32 = 0, rtpTimestamp: UInt32 = 0
    private var rtpSeq: UInt16 = 0
    private var lastSeq: Int64 = -1
    private var resumable = false, stopped = false
    private var online = false                        // the voice gateway is answering right now
    private var attempts = 0
    private var keepAlive: UInt64 = 0, lastKeepAlive = Date()
    private var upkeep: DispatchSourceTimer?

    // All called on q.
    var onState: ((String) -> Void)?                  // "Connected" while the voice gateway answers
    var onReady: (() -> Void)?                        // audio can flow
    var onClosed: ((Int) -> Void)?                    // over for good (voice gateway close code, 0 for the network, -1 for silence): a new session is needed
    var onOpus: ((UInt64, UInt16, Data) -> Void)?     // user, RTP sequence, Opus frame
    var onSpeaking: ((UInt64, Bool) -> Void)?         // op 5, which doesn't mean they can be heard
    var onUserLeft: ((UInt64) -> Void)?
    var onPing: ((Int) -> Void)?
    var onKeysChanged: (() -> Void)?                  // the encryption's state

    var isReady: Bool { transport != nil }

    // group: the DAVE group's id, which is the channel's for a call. video: nil for sound only.
    init(endpoint: String, serverId: String, userId: UInt64, group: UInt64, sessionId: String, token: String, video: VideoLine.Kind? = nil) {
        var host = endpoint
        while host.hasSuffix("/") { host.removeLast() }
        if !host.hasPrefix("ws://") && !host.hasPrefix("wss://") { host = "wss://" + host }
        url = URL(string: host + "/?v=8")
        self.serverId = serverId
        self.userId = userId
        self.sessionId = sessionId
        self.token = token
        dave = DaveSession(selfUserId: userId, channelId: group)
        dave.onSendBinary = { [weak self] op, payload in self?.sendBinary(op, Data(payload)) }
        dave.onSendJson = { [weak self] op, d in self?.send(op, d) }
        dave.onLog = { Log.write($0) }
        self.video = video.map { VideoLine(self, $0) }
        dave.onStateChanged = { [weak self] in
            self?.video?.askOurselvesForKeyframe()   // new keys: a full picture everyone can open
            self?.onKeysChanged?()
        }
    }

    func start() { q.async { self.connect() } }
    func stop() { q.async { self.shutDown() } }

    private func shutDown() {
        guard !stopped else { return }
        stopped = true
        online = false
        heartbeat?.cancel()
        upkeep?.cancel()
        video?.shutDown()
        ws?.cancel(with: .normalClosure, reason: nil)
        udp?.cancel()
        http.finishTasksAndInvalidate()
    }

    static func trace(_ s: String) { Log.write("voice: " + s) }

    // After a network drop or a crashed voice server the session usually still exists. Any
    // other close code means it's gone, and VoiceCall asks Discord for a new one.
    private static func canResume(_ code: Int) -> Bool { code < 4000 || code == 4013 || code == 4015 }

    private func finish(_ code: Int) {
        if stopped { return }
        shutDown()
        onClosed?(code)
    }

    private func connect() {
        guard !stopped else { return }
        guard let url else { VoiceConnection.trace("the voice server's address makes no sense"); finish(0); return }
        onState?(resumable ? "Reconnecting..." : "Connecting...")
        var req = URLRequest(url: url)
        req.setValue("https://discord.com", forHTTPHeaderField: "Origin")
        req.setValue(ClientInfo.userAgent, forHTTPHeaderField: "User-Agent")
        let task = http.webSocketTask(with: req)
        ws = task
        task.resume()
        VoiceConnection.trace((resumable ? "resuming " : "connecting to ") + (url.host ?? ""))
        if resumable {
            send(7, ["server_id": serverId, "session_id": sessionId, "token": token, "seq_ack": lastSeq])
        } else {
            let identify: JObj = ["server_id": serverId, "user_id": String(userId), "session_id": sessionId, "token": token,
                                  "max_dave_protocol_version": DaveSession.maxProtocolVersion]
            send(0, identify.merging(video?.offer ?? [:]) { $1 })
        }
        receive(task)
        q.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, task === self.ws, !self.online else { return }
            self.closed(0)
        }
    }

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            self.q.async {
                guard task === self.ws, !self.stopped else { return }
                switch result {
                case .success(.data(let d)):
                    self.handleBinary(d)
                    self.receive(task)
                case .success(.string(let s)):
                    if let p = Json.parse(Data(s.utf8)) as? JObj { self.handleJson(p) }
                    self.receive(task)
                case .success:
                    self.receive(task)
                case .failure:
                    // The close code arrives separately, a moment later.
                    self.q.asyncAfter(deadline: .now() + 0.15) { if task === self.ws { self.closed(self.closeCodes.code(for: task)) } }
                }
            }
        }
    }

    // The socket is over; resume the session if it can still be there.
    private func closed(_ code: Int) {
        heartbeat?.cancel()
        ws?.cancel()
        ws = nil
        if stopped { return }
        VoiceConnection.trace("voice server closed the connection (code \(code))")
        if online { attempts = 0 }
        online = false
        attempts += 1
        if transport == nil || !VoiceConnection.canResume(code) || attempts > 3 { finish(code); return }
        resumable = true
        q.asyncAfter(deadline: .now() + .milliseconds(500 * attempts)) { self.connect() }
    }

    private func up() {
        online = true
        onState?("Connected")
    }

    // MARK: - health

    private var sentFrames = 0, sentEncrypted = 0, receivedPackets = 0, played = 0, unknownSsrc = 0, transportFailed = 0, daveFailed = 0
    private var lastStats = Date()
    private var reportedSsrcs: Set<UInt32> = []

    private func logStats(_ now: Date) {
        if now.timeIntervalSince(lastStats) < 10 { return }
        lastStats = now
        if sentFrames == 0 && receivedPackets == 0 { return }
        VoiceConnection.trace("audio last 10 s: sent \(sentFrames) frames (\(sentEncrypted) end-to-end encrypted); received \(receivedPackets) packets: \(played) played, "
            + "\(unknownSsrc) from unknown SSRCs, \(transportFailed) failed transport decryption, \(daveFailed) failed DAVE decryption")
        sentFrames = 0; sentEncrypted = 0; receivedPackets = 0; played = 0; unknownSsrc = 0; transportFailed = 0; daveFailed = 0
    }

    // Connected but silent is as bad as disconnected, and nothing closes the connection for
    // us then. Each of these means people can't hear each other; a new session fixes it.
    private var noKeysSince: Date?, unreadableSince = Date()
    private var lastEcho = Date()
    private var unreadable = 0, echoes = 0

    private func checkHealth(_ now: Date) {
        var wrong: String?
        if !dave.waitingForKeys { noKeysSince = nil }
        else if let since = noKeysSince { if now.timeIntervalSince(since) > VoiceConnection.keyPatience { wrong = "the end-to-end keys never came" } }
        else { noKeysSince = now }
        if unreadable > 250 && now.timeIntervalSince(unreadableSince) > 10 { wrong = "nothing people say can be decrypted" }
        // The server echoes our keepalives (every 5 s). Judged only once it has.
        if echoes > 1 && now.timeIntervalSince(lastEcho) > 25 { wrong = "the audio route is dead" }
        guard let wrong else { return }
        VoiceConnection.trace(wrong + "; starting over")
        finish(-1)
    }

    private func readable(_ ok: Bool) {
        if ok { unreadable = 0; return }
        if unreadable == 0 { unreadableSince = Date() }
        unreadable += 1
    }

    // MARK: - messages

    // Binary DAVE messages: sequence number, opcode, payload.
    private func handleBinary(_ data: Data) {
        let b = [UInt8](data)
        guard b.count >= 3 else { return }
        VoiceConnection.trace("received DAVE op \(b[2]) (\(b.count - 3) bytes)")
        lastSeq = Int64(b[0]) << 8 | Int64(b[1])
        dave.onBinary(op: Int(b[2]), payload: Array(b[3...]))
    }

    private func handleJson(_ p: JObj) {
        if let s = p["seq"] as? NSNumber { lastSeq = s.int64Value }
        let d = p.obj("d") ?? JObj()
        let op = p.long("op", -1)
        if op != 6 && op != 4 { VoiceConnection.trace("received op \(op): \(Json.string(d))") }
        switch op {
        case 12:  // a client's audio/video SSRCs; sent for people already in the call
            guard let uid = UInt64(d.str("user_id") ?? "") else { break }
            let audio = d.long("audio_ssrc")
            if audio > 0 { ssrcUsers[UInt32(truncatingIfNeeded: audio)] = uid }
            dave.setMember(uid, inCall: true)
            if uid != userId { video?.state(uid, d) }
        case 15: video?.wanted(d)
        case 8:   // hello
            startHeartbeat(Int(d.long("heartbeat_interval", 13750)))
        case 2:   // ready
            ssrc = UInt32(truncatingIfNeeded: d.long("ssrc"))
            video?.ready(d)
            let modes = d.strs("modes")
            guard modes.isEmpty || modes.contains(VoiceConnection.mode), let ip = d.str("ip"),
                  let port = UInt16(exactly: d.long("port")).flatMap(NWEndpoint.Port.init(rawValue:)) else {
                VoiceConnection.trace("voice server doesn't offer \(VoiceConnection.mode), or no address")
                finish(0)
                return
            }
            setUpUdp(ip, port)
        case 4:   // session description
            VoiceConnection.trace("session description: mode \(d.str("mode") ?? ""), DAVE version \(d.long("dave_protocol_version"))")
            let key = (d.arr("secret_key") ?? []).compactMap { ($0 as? NSNumber)?.uint8Value }
            transport = SymmetricKey(data: key)
            dave.start(protocolVersion: Int(d.long("dave_protocol_version")))
            video?.up()
            up()
            onReady?()
        case 9:   // resumed
            up()
        case 6:   // heartbeat ack
            lastAck = Date()
            if d.has("t") { onPing?(Int(Int64(Date().timeIntervalSince1970 * 1000) - d.long("t"))) }
        case 5:   // someone's speaking state, which also tells us their SSRC
            guard let uid = UInt64(d.str("user_id") ?? "") else { break }
            ssrcUsers[UInt32(truncatingIfNeeded: d.long("ssrc"))] = uid
            onSpeaking?(uid, d.long("speaking") != 0)
        case 11:  // clients connected
            for s in d.strs("user_ids") {
                guard let uid = UInt64(s) else { continue }
                dave.setMember(uid, inCall: true)
            }
            video?.askOurselvesForKeyframe()
        case 13:  // client disconnected
            guard let uid = UInt64(d.str("user_id") ?? "") else { break }
            dave.setMember(uid, inCall: false)
            ssrcUsers = ssrcUsers.filter { $0.value != uid }
            video?.drop(uid)
            onUserLeft?(uid)
        case 21: dave.onPrepareTransition(transitionId: Int(d.long("transition_id")), protocolVersion: Int(d.long("protocol_version")))
        case 22: dave.onExecuteTransition(transitionId: Int(d.long("transition_id")))
        case 24: dave.onPrepareEpoch(epoch: Int(d.long("epoch")), protocolVersion: Int(d.long("protocol_version")))
        default: break
        }
    }

    private func startHeartbeat(_ asked: Int) {
        heartbeat?.cancel()
        let interval = max(100, min(asked, 5000))   // like Discord's web client, so a dead connection shows quickly
        lastAck = Date()
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now(), repeating: .milliseconds(interval))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            if Date().timeIntervalSince(self.lastAck) * 1000 > Double(interval * 5 / 2) {
                VoiceConnection.trace("the voice server stopped answering")
                self.closed(0)
                return
            }
            self.send(3, ["t": Int64(Date().timeIntervalSince1970 * 1000), "seq_ack": self.lastSeq])
        }
        heartbeat = t
        t.resume()
    }

    func send(_ op: Int, _ d: JObj) {
        if op == 0 { VoiceConnection.trace("sent op 0 (identify), max DAVE version \(DaveSession.maxProtocolVersion)") }
        else if op == 7 { VoiceConnection.trace("sent op 7 (resume)") }
        else if op != 3 && op != 5 { VoiceConnection.trace("sent op \(op): \(Json.string(d))") }
        ws?.send(.string(Json.string(["op": op, "d": d]))) { e in if let e { Log.write("voice send: \(e.localizedDescription)") } }
    }

    private func sendBinary(_ op: Int, _ payload: Data) {
        VoiceConnection.trace("sent DAVE op \(op) (\(payload.count) bytes)")
        ws?.send(.data(Data([UInt8(op)]) + payload)) { e in if let e { Log.write("voice send: \(e.localizedDescription)") } }
    }

    // MARK: - UDP

    private func setUpUdp(_ ip: String, _ port: NWEndpoint.Port) {
        udp?.cancel()
        let c = NWConnection(host: NWEndpoint.Host(ip), port: port, using: .udp)
        udp = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, c === self.udp, case .failed(let error) = state else { return }
            VoiceConnection.trace("the audio route is gone (\(error.localizedDescription))")
            self.finish(0)
        }
        c.start(queue: q)
        // IP discovery: ask the server what address and port it sees us on.
        var probe = [UInt8](repeating: 0, count: 74)
        probe[1] = 1
        probe[3] = 70
        VoiceConnection.writeU32(&probe, 4, ssrc)
        discover(c, Data(probe), attempt: 0)
    }

    private func discover(_ c: NWConnection, _ probe: Data, attempt: Int) {
        guard c === udp, !stopped else { return }
        if attempt >= 3 {
            VoiceConnection.trace("voice server didn't answer IP discovery")
            finish(0)
            return
        }
        var answered = false
        c.send(content: probe, completion: .contentProcessed { _ in })
        c.receiveMessage { [weak self] data, _, _, _ in
            guard let self else { return }
            self.q.async {
                guard !answered, let r = data.map({ [UInt8]($0) }), r.count >= 74, r[1] == 2 else { return }
                answered = true
                var end = 8
                while end < 72 && r[end] != 0 { end += 1 }
                let address = String(decoding: r[8..<end], as: UTF8.self)
                let ourPort = Int(r[72]) << 8 | Int(r[73])
                var select: JObj = ["protocol": "udp", "data": ["address": address, "port": ourPort, "mode": VoiceConnection.mode] as JObj]
                if self.video != nil { select["codecs"] = VideoLine.codecs }
                self.send(1, select)
                self.receiveUdp(c)
                self.startUpkeep()
            }
        }
        q.asyncAfter(deadline: .now() + 2) { if !answered { self.discover(c, probe, attempt: attempt + 1) } }
    }

    // Runs four times a second while there's a connection.
    private func startUpkeep() {
        upkeep?.cancel()
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now(), repeating: .milliseconds(250), leeway: .milliseconds(50))
        t.setEventHandler { [weak self] in
            guard let self, !self.stopped else { return }
            let now = Date()
            self.logStats(now)
            // Keeps NAT mappings open while nobody talks.
            if now.timeIntervalSince(self.lastKeepAlive) >= 5 {
                self.lastKeepAlive = now
                var v = self.keepAlive.littleEndian
                self.keepAlive += 1
                self.udp?.send(content: Data(bytes: &v, count: 8), completion: .contentProcessed { _ in })
            }
            self.checkHealth(now)
        }
        upkeep = t
        t.resume()
    }

    private func receiveUdp(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            guard let self, c === self.udp, !self.stopped else { return }
            if let data { self.handlePacket([UInt8](data)) }
            if error == nil || c.state == .ready { self.receiveUdp(c) }
        }
    }

    private func handlePacket(_ packet: [UInt8]) {
        if packet.count <= 8 { echoes += 1; lastEcho = Date(); return }   // our keepalives come back
        guard let key = transport else { return }
        if packet[1] >= 200 && packet[1] <= 206 {
            if let video, let p = VoiceConnection.openRtcp(key, packet) { video.feedback(p) }
            return
        }
        let type = packet[1] & 0x7F
        if let video, type == VideoSender.type || type == VideoSender.repairType {
            guard video.isWanted else { return }   // no window shows it: don't even decrypt it
            guard let (seq, from, payload) = VoiceConnection.openRtp(key, packet) else { transportFailed += 1; return }
            video.receive(RtpPacket(ssrc: from, timestamp: VoiceConnection.readU32(packet, 4), seq: seq, type: type, marker: packet[1] & 0x80 != 0, payload: payload))
            return
        }
        if type != VoiceConnection.payloadType { return }   // WebRTC clients also send video/RTX keepalives and padding probes
        receivedPackets += 1
        guard let (seq, packetSsrc, payload) = VoiceConnection.openRtp(key, packet) else { transportFailed += 1; readable(false); return }
        guard let uid = ssrcUsers[packetSsrc] else {
            unknownSsrc += 1
            if reportedSsrcs.insert(packetSsrc).inserted { VoiceConnection.trace("audio from SSRC \(packetSsrc), which no op 5/12 has named yet") }
            return
        }
        guard let frame = dave.decrypt(payload, from: uid) else { daveFailed += 1; readable(false); return }
        readable(true)
        played += 1
        onOpus?(uid, seq, Data(frame))
    }

    // MARK: - RTP with aead_aes256_gcm_rtpsize

    // Sends one Opus frame (20 ms): DAVE first, then RTP and transport encryption.
    func sendOpus(_ opus: Data) {
        q.async {
            guard let key = self.transport, let c = self.udp else { return }
            let plain = [UInt8](opus)
            let frame = self.dave.encrypt(plain)
            self.sentFrames += 1
            if frame.count != plain.count { self.sentEncrypted += 1 }
            self.sendNonce &+= 1
            guard let packet = VoiceConnection.sealRtp(key, self.rtpSeq, self.rtpTimestamp, self.ssrc, self.sendNonce, frame) else { return }
            self.rtpSeq &+= 1
            self.rtpTimestamp &+= 960
            c.send(content: Data(packet), completion: .contentProcessed { _ in })
        }
    }

    func sendPicture(_ frame: [UInt8], _ time: UInt32) { q.async { self.video?.send(frame, time) } }
    func startVideo(_ width: Int, _ height: Int, _ maxBitrate: Int) { q.async { self.video?.start(width, height, 30, maxBitrate) } }
    func stopVideo() { q.async { self.video?.stop() } }
    func wantVideo(_ on: Bool) { q.async { self.video?.want(on) } }
    func restartVideo(_ user: UInt64) { q.async { self.video?.restart(user) } }

    func setSpeaking(_ speaking: Bool) { q.async { self.saySpeaking(speaking) } }

    func saySpeaking(_ speaking: Bool) {
        send(5, ["speaking": !speaking ? 0 : video?.kind == .screen ? 2 : 1, "delay": 0, "ssrc": Int(ssrc)])
    }

    // Video packets, each with its two words of header extensions in front of the payload.
    func sendRtp(_ packets: [(RtpPacket, [UInt8])]) {
        guard let key = transport, let c = udp else { return }
        c.batch {
            for (p, payload) in packets {
                sendNonce &+= 1
                guard let sealed = VoiceConnection.sealRtp(key, p.seq, p.timestamp, p.ssrc, sendNonce, payload, type: p.type | (p.marker ? 0x80 : 0), extended: true) else { continue }
                c.send(content: Data(sealed), completion: .contentProcessed { _ in })
            }
        }
    }

    // The first 8 bytes stay readable, the rest is encrypted.
    func sendRtcp(_ p: [UInt8]) {
        guard let key = transport, let c = udp, !stopped else { return }
        sendNonce &+= 1
        var counter = [UInt8](repeating: 0, count: 4)
        VoiceConnection.writeU32(&counter, 0, sendNonce)
        guard let box = try? AES.GCM.seal(p[8...], using: key, nonce: VoiceConnection.nonce(counter[...]), authenticating: p[..<8]) else { return }
        c.send(content: Data(p[..<8] + [UInt8](box.ciphertext) + [UInt8](box.tag) + counter), completion: .contentProcessed { _ in })
    }

    static func openRtcp(_ key: SymmetricKey, _ p: [UInt8]) -> [UInt8]? {
        let n = p.count
        guard n >= 8 + 16 + 4,
              let box = try? AES.GCM.SealedBox(nonce: nonce(p[(n - 4)...]), ciphertext: p[8..<(n - 20)], tag: p[(n - 20)..<(n - 4)]),
              let plain = try? AES.GCM.open(box, using: key, authenticating: p[..<8]) else { return nil }
        return p[..<8] + [UInt8](plain)
    }

    static func writeU32(_ b: inout [UInt8], _ o: Int, _ v: UInt32) {
        b[o] = UInt8(v >> 24); b[o + 1] = UInt8((v >> 16) & 0xFF); b[o + 2] = UInt8((v >> 8) & 0xFF); b[o + 3] = UInt8(v & 0xFF)
    }

    static func readU32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) << 24 | UInt32(b[o + 1]) << 16 | UInt32(b[o + 2]) << 8 | UInt32(b[o + 3])
    }

    private static func nonce(_ counter: ArraySlice<UInt8>) -> AES.GCM.Nonce {
        try! AES.GCM.Nonce(data: Array(counter) + [UInt8](repeating: 0, count: 8))
    }

    // Header (the AAD), then ciphertext and tag, then the 4-byte nonce counter. extended: the
    // payload starts with two words of header extensions.
    static func sealRtp(_ key: SymmetricKey, _ seq: UInt16, _ timestamp: UInt32, _ ssrc: UInt32, _ nonceValue: UInt32, _ payload: [UInt8],
                        type: UInt8 = payloadType, extended: Bool = false) -> [UInt8]? {
        var header = [UInt8](repeating: 0, count: extended ? 16 : 12)
        header[0] = extended ? 0x90 : 0x80
        header[1] = type
        if extended { header[12] = 0xBE; header[13] = 0xDE; header[15] = 2 }
        header[2] = UInt8(seq >> 8)
        header[3] = UInt8(seq & 0xFF)
        writeU32(&header, 4, timestamp)
        writeU32(&header, 8, ssrc)
        var counter = [UInt8](repeating: 0, count: 4)
        writeU32(&counter, 0, nonceValue)
        guard let box = try? AES.GCM.seal(payload, using: key, nonce: nonce(counter[...]), authenticating: header) else { return nil }
        return header + [UInt8](box.ciphertext) + [UInt8](box.tag) + counter
    }

    // The RTP payload of a voice packet, or nil for RTCP, junk or anything that fails to decrypt.
    // The header and any extension preamble are the AAD; the extension body is encrypted.
    static func openRtp(_ key: SymmetricKey, _ p: [UInt8]) -> (UInt16, UInt32, [UInt8])? {
        guard p.count >= 12 + 16 + 4, p[0] >> 6 == 2, !(p[1] >= 200 && p[1] <= 204) else { return nil }
        var header = 12 + 4 * Int(p[0] & 0x0F)
        let extensionPresent = p[0] & 0x10 != 0
        var extensionWords = 0
        if extensionPresent {
            header += 4
            guard p.count >= header + 16 + 4 else { return nil }
            extensionWords = Int(p[header - 2]) << 8 | Int(p[header - 1])
        }
        guard p.count >= header + 16 + 4 else { return nil }
        let seq = UInt16(p[2]) << 8 | UInt16(p[3])
        let ssrc = readU32(p, 8)
        let body = p[header..<(p.count - 4 - 16)]
        let tag = p[(p.count - 4 - 16)..<(p.count - 4)]
        guard let box = try? AES.GCM.SealedBox(nonce: nonce(p[(p.count - 4)...]), ciphertext: body, tag: tag),
              let plainData = try? AES.GCM.open(box, using: key, authenticating: p[0..<header]) else { return nil }
        let plain = [UInt8](plainData)
        let skip = extensionPresent ? extensionWords * 4 : 0
        var end = plain.count
        if p[0] & 0x20 != 0 && end > 0 { end -= Int(plain[end - 1]) }   // RTP padding
        guard skip <= end else { return nil }
        return (seq, ssrc, Array(plain[skip..<end]))
    }
}
