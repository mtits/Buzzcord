import CryptoKit
import Foundation
import Network
import XCTest
@testable import Buzzcord

// A stand-in for Discord (main gateway answers and voice servers) that lets things go wrong in
// the ways they do for real. Port of FakeDiscord in src/Voice/VoiceRecoveryTests.cs.
@MainActor
final class FakeDiscord {
    let session = FakeDiscord.fakeSession()
    let voice = FakeVoice()
    private var tokens = 0
    private(set) var joins = 0, leaves = 0, shares = 0   // what the app asked for
    var deafJoins = 0        // this many joins get no answer
    var ignoreShares = false
    var server = 0           // which voice server new joins get

    init() throws {
        try voice.addServer()
        session.gateway.forTest = { [weak self] p in self?.sent(p) }
    }

    static func fakeSession() -> Session {
        let s = Session(token: "MTIzNDU2Nzg5.fake.token")
        s.inject("READY", [
            "session_id": "x", "user": ["id": "100", "username": "marc", "global_name": "Marc"],
            "users": [["id": "200", "username": "alyssa", "global_name": "Alyssa"], ["id": "201", "username": "ben", "global_name": "Ben"]],
            "guilds": [["id": "900", "properties": ["name": "PH Gamers", "owner_id": "999"], "roles": [["id": "900", "permissions": "3072", "position": 0]],
                        "channels": [["id": "914", "type": 2, "name": "Lounge", "position": 3], ["id": "915", "type": 2, "name": "Other room", "position": 4]]]],
        ])
        return s
    }

    static func freshReady() -> JObj {
        ["session_id": "new", "user": ["id": "100", "username": "marc"],
         "guilds": [["id": "900", "name": "Guild", "channels": [["id": "914", "type": 2, "name": "Lounge"]]]]]
    }

    // The main gateway: answers a join or leave the way Discord does.
    private func sent(_ p: JObj) {
        let op = p.long("op"), d = p.obj("d") ?? JObj()
        guard voice.online else { return }
        if op >= 18 { DispatchQueue.main.async { self.stream(op, d) }; return }
        guard op == 4 else { return }
        let channel = d.str("channel_id")
        if channel == nil { leaves += 1 } else { joins += 1 }
        if channel != nil && deafJoins > 0 { deafJoins -= 1; return }
        if let channel, session.voiceStates["100"]?.channelId == channel { return }   // already there: Discord says nothing
        DispatchQueue.main.async {
            self.state(channel)
            if channel != nil { self.sendServer() }
        }
    }

    func state(_ channel: String?) {
        session.inject("VOICE_STATE_UPDATE", ["user_id": "100", "channel_id": channel ?? JNull, "guild_id": "900", "session_id": "vs1"])
    }

    func sendServer() {
        tokens += 1
        session.inject("VOICE_SERVER_UPDATE", ["token": "t\(tokens)", "guild_id": "900", "endpoint": voice.endpoint(server)])
    }

    private var rooms: [String: String] = [:]   // stream key -> its room
    func roomOf(_ key: String) -> String { rooms[key] ?? "" }

    private func stream(_ op: Int64, _ d: JObj) {
        var key = d.str("stream_key") ?? ""
        if op == 18 {
            shares += 1
            key = "\(d.str("type") ?? ""):\(d.str("guild_id") ?? ""):\(d.str("channel_id") ?? ""):100"
        }
        if op == 19 { session.inject("STREAM_DELETE", ["stream_key": key, "reason": "user_requested"]); return }
        if op == 22 || ignoreShares { return }
        let room = rooms[key] ?? String(7000 + rooms.count)
        rooms[key] = room
        tokens += 1
        session.inject("STREAM_CREATE", ["stream_key": key, "rtc_server_id": room])
        session.inject("STREAM_SERVER_UPDATE", ["stream_key": key, "endpoint": voice.endpoint(server), "token": "s\(tokens)"])
    }

    func stop() {
        VoiceManager.shared.leave()
        voice.stop()
    }

    // Runs one story with a call already up.
    static func inCall(_ before: (FakeDiscord) -> Void = { _ in }, _ story: (FakeDiscord, VoiceCall) async throws -> Void) async throws {
        VoiceManager.quiet = true
        let d = try FakeDiscord()
        defer { d.stop() }
        before(d)
        guard let lounge = d.session.findChannel("914") else { throw CheckFailed(description: "no lounge") }
        await VoiceManager.shared.join(d.session, lounge)
        guard let call = VoiceManager.shared.current else { throw CheckFailed(description: "no call") }
        try await until("the call never connected", 5) { up(call) }
        try await story(d, call)
    }

    static func up(_ c: VoiceCall?) -> Bool { c != nil && VoiceManager.shared.current === c && c?.connected == true && c?.state == "Voice connected" }
}

@MainActor
func until(_ what: String, _ seconds: Double, _ ok: () -> Bool) async throws {
    let end = Date().addingTimeInterval(seconds)
    while !ok() {
        try check(Date() < end, what)
        try await Task.sleep(nanoseconds: 20_000_000)
    }
}

// The voice servers. Whoever connects to the same room (server id) gets each other's packets
// and video states; everyone in a room has the same key, so packets pass as they are.
final class FakeVoice: @unchecked Sendable {
    final class Client {
        var ws: NWConnection
        let user: String, room: String, ssrc: UInt32
        var udp: NWConnection?
        var video: JObj?     // its last op 12, or an empty one; nil for a client that never offered video
        init(_ ws: NWConnection, _ user: String, _ room: String, _ ssrc: UInt32, _ video: JObj?) {
            self.ws = ws; self.user = user; self.room = room; self.ssrc = ssrc; self.video = video
        }
    }

    // Everything below is read and written on q; the properties hop there.
    private let q = DispatchQueue(label: "fake voice")
    private var servers: [NWListener] = []
    private var udp: NWListener?
    private var clients: [Client] = []
    private var left: [String: Client] = [:]      // by session and room, for resuming
    private var sockets: [ObjectIdentifier: NWConnection] = [:]
    private var open: NWConnection?               // the call's own connection
    private var ssrcs: UInt32 = 21
    private var state = State()

    struct State {
        var identifies = 0, resumes = 0, videoOffers = 0, lost = 0
        var acks = true, online = true, refuseVideo = false
        var rejectResumeWith = 0                  // a close code, or 0 to accept
        var dave = 0, losePercent = 0, heartbeatMs = 30000
        var lastToken = ""
        var others: [String] = []
        var asks: [JObj] = []                     // op 15 from our own call connection
        var states: [JObj] = []                   // op 12, the same
    }

    private func on<T>(_ f: () -> T) -> T { q.sync(execute: f) }
    var online: Bool { on { state.online } }
    var seen: State { on { state } }
    func set(_ f: (inout State) -> Void) { on { f(&state) } }

    @discardableResult
    func addServer() throws -> Int {
        if udp == nil {
            let u = try NWListener(using: .udp, on: .any)
            u.newConnectionHandler = { [weak self] c in
                guard let self else { return }
                c.start(queue: self.q)
                self.receiveUdp(c)
            }
            try wait(u)
            udp = u
        }
        let p = NWParameters.tcp
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        p.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        let l = try NWListener(using: p, on: .any)
        l.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            guard self.state.online else { c.forceCancel(); return }
            self.sockets[ObjectIdentifier(c)] = c
            c.start(queue: self.q)
            self.receive(c, nil)
        }
        try wait(l)
        return on { servers.append(l); return servers.count - 1 }
    }

    private func wait(_ l: NWListener) throws {
        let ready = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        l.start(queue: q)
        try check(ready.wait(timeout: .now() + 5) == .success, "a fake server didn't start")
    }

    func endpoint(_ i: Int) -> String { on { "ws://127.0.0.1:\(servers[i].port?.rawValue ?? 0)" } }

    func stop() {
        on {
            state.online = false
            servers.forEach { $0.cancel() }
            udp?.cancel()
            sockets.values.forEach { $0.forceCancel() }
            clients.forEach { $0.udp?.cancel() }
        }
    }

    // The voice connection breaks, with no goodbye.
    func drop() { on { open?.forceCancel(); open = nil } }
    // The screen share's connection breaks the same way.
    func dropRoom(_ room: String) { on { for c in clients where c.room == room && c.user == "100" { c.ws.forceCancel() } } }
    func close(_ code: Int) { on { if let open { close(open, code) } } }

    // Something the voice server says to the call.
    func say(_ op: Int, _ d: JObj) { on { if let open { text(open, op, d) } } }

    private func close(_ c: NWConnection, _ code: Int) {
        let meta = NWProtocolWebSocket.Metadata(opcode: .close)
        meta.closeCode = .privateCode(UInt16(code))
        c.send(content: nil, contentContext: .init(identifier: "bye", metadata: [meta]), isComplete: true, completion: .contentProcessed { _ in })
    }

    private func text(_ c: NWConnection, _ op: Int, _ d: Any) {
        let ctx = NWConnection.ContentContext(identifier: "m", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        c.send(content: Json.data(["op": op, "d": d]), contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
    }

    private func gone(_ c: NWConnection) {
        sockets.removeValue(forKey: ObjectIdentifier(c))
        clients.removeAll { $0.ws === c }
        c.cancel()
    }

    private func receive(_ c: NWConnection, _ known: Client?) {
        c.receiveMessage { [weak self] data, ctx, _, error in
            guard let self else { return }
            let meta = ctx?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if error != nil || meta == nil || meta?.opcode == .close { self.gone(c); return }
            var me = known
            if meta?.opcode == .text, let data, let m = Json.parse(data) as? JObj { me = self.handle(c, me, Int(m.long("op", -1)), m.obj("d") ?? JObj()) }
            self.receive(c, me)
        }
    }

    private func handle(_ c: NWConnection, _ known: Client?, _ op: Int, _ d: JObj) -> Client? {
        var me = known
        switch op {
        case 0:
            state.identifies += 1
            state.lastToken = d.str("token") ?? ""
            let offers = d.bool("video")
            ssrcs += 10
            let new = Client(c, d.str("user_id") ?? "", d.str("server_id") ?? "", ssrcs, offers ? ["streams": [Any]()] : nil)
            me = new
            if new.room == "900" && new.user == "100" { open = c }
            clients.append(new)
            left[(d.str("session_id") ?? "") + new.room] = new
            if offers {
                state.videoOffers += 1
                if state.refuseVideo { close(c, 4012); return me }
            }
            text(c, 8, ["heartbeat_interval": state.heartbeatMs])
            let stream: JObj = ["type": "video", "rid": "100", "quality": 100, "active": false, "ssrc": Int(new.ssrc) + 1, "rtx_ssrc": Int(new.ssrc) + 2]
            text(c, 2, ["ssrc": Int(new.ssrc), "streams": offers ? [stream] : JNull, "ip": "127.0.0.1", "port": Int(udp?.port?.rawValue ?? 0), "modes": [VoiceConnection.mode]] as JObj)
        case 1:
            text(c, 4, ["mode": VoiceConnection.mode, "secret_key": Array(0..<32), "dave_protocol_version": state.dave] as JObj)
            for other in clients where other !== me && other.room == me?.room && other.user != me?.user {
                text(c, 11, ["user_ids": [other.user]])
                if let v = other.video { text(c, 12, v) }
            }
            if !state.others.isEmpty { text(c, 11, ["user_ids": state.others]) }
        case 12:
            guard let me else { break }
            var mine = d
            mine["user_id"] = me.user
            me.video = mine
            if me.user == "100" && me.room == "900" { state.states.append(d) }
            for other in clients where other !== me && other.room == me.room && other.video != nil { text(other.ws, 12, mine) }
        case 15: if me?.user == "100" && me?.room == "900" { state.asks.append(d) }
        case 3: if state.acks { text(c, 6, ["t": d.long("t")]) }
        case 7:
            state.resumes += 1
            if d.str("server_id") == "900" { open = c }
            if state.rejectResumeWith != 0 { close(c, state.rejectResumeWith); break }
            if let back = left[(d.str("session_id") ?? "") + (d.str("server_id") ?? "")] {
                back.ws = c
                me = back
                clients.removeAll { $0 === back }
                clients.append(back)
            }
            text(c, 8, ["heartbeat_interval": state.heartbeatMs])
            text(c, 9, JNull)
        default: break
        }
        return me
    }

    private func receiveUdp(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            guard let self, error == nil else { return }
            if let p = data.map({ [UInt8]($0) }) { self.passOn(p, c) }
            self.receiveUdp(c)
        }
    }

    private var dice = SystemRandomNumberGenerator()

    private func passOn(_ p: [UInt8], _ from: NWConnection) {
        if p.count == 74 && p[1] == 1 {
            // IP discovery: tells the client its address and port, and us which client this is.
            let ssrc = VoiceConnection.readU32(p, 4)
            clients.first { $0.ssrc == ssrc }?.udp = from
            var reply = [UInt8](repeating: 0, count: 74)
            reply[1] = 2; reply[3] = 70
            let address = Array("127.0.0.1".utf8)
            reply.replaceSubrange(8..<(8 + address.count), with: address)
            if case .hostPort(_, let port) = from.endpoint { reply[72] = UInt8(port.rawValue >> 8); reply[73] = UInt8(port.rawValue & 0xFF) }
            from.send(content: Data(reply), completion: .contentProcessed { _ in })
            return
        }
        guard p.count > 8, let me = clients.first(where: { $0.udp === from }) else { return }
        if p[1] & 0x7F == 101 && Int.random(in: 0..<100, using: &dice) < state.losePercent { state.lost += 1; return }
        for c in clients where c !== me && c.room == me.room { c.udp?.send(content: Data(p), completion: .contentProcessed { _ in }) }
    }
}
