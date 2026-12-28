import XCTest
@testable import Buzzcord

// A call has to outlive bad connections: whatever goes wrong, it must be connected afterwards
// without the user doing anything. Port of src/Voice/VoiceRecoveryTests.cs.
@MainActor
final class VoiceRecoveryTests: XCTestCase {
    private func up(_ c: VoiceCall?) -> Bool { FakeDiscord.up(c) }

    func testManyDrops() async throws {
        try await FakeDiscord.inCall { d, call in
            for i in 1...6 {
                let before = d.voice.seen.resumes + d.voice.seen.identifies
                d.voice.drop()
                try await until("gave up after connection drop \(i)", 8) { d.voice.seen.resumes + d.voice.seen.identifies > before && up(call) }
            }
            try check(d.joins == 1, "a dropped connection should resume, not join again (\(d.joins) joins)")
        }
    }

    func testFrozenConnection() async throws {
        try await FakeDiscord.inCall({ $0.voice.set { $0.heartbeatMs = 300 } }) { d, call in
            try await Task.sleep(nanoseconds: 500_000_000)
            d.voice.set { $0.acks = false }
            try await until("a voice server that stopped answering was never noticed", 5) { d.voice.seen.resumes + d.voice.seen.identifies > 1 }
            d.voice.set { $0.acks = true }
            try await until("not back after a frozen connection", 8) { up(call) }
        }
    }

    func testSessionLost() async throws {
        for code in [4006, 4009, 4015] {
            try await FakeDiscord.inCall { d, call in
                d.voice.set { $0.rejectResumeWith = code == 4015 ? 4006 : code }
                if code == 4015 { d.voice.close(4015) } else { d.voice.drop() }
                try await until("close code \(code) ended the call", 12) { d.voice.seen.identifies >= 2 && d.joins >= 2 && up(call) }
            }
        }
    }

    func testServerMove() async throws {
        try await FakeDiscord.inCall { d, call in
            d.server = try d.voice.addServer()
            let token = d.voice.seen.lastToken
            d.sendServer()
            try await until("didn't follow the call to its new server", 8) { d.voice.seen.lastToken != token && up(call) }
            try check(d.joins == 1, "a move needs no new join")
        }
    }

    // A moderator moves us to another channel: the call follows, and knows where it is.
    func testChannelMove() async throws {
        try await FakeDiscord.inCall { d, call in
            let token = d.voice.seen.lastToken
            d.state("915")
            d.sendServer()
            try await until("didn't follow the call to its new channel", 8) { d.voice.seen.lastToken != token && up(call) }
            try check(call.channel.id == "915" && call.title == "#Other room — PH Gamers" && d.joins == 1, "still says \(call.title)")
        }
    }

    // The main gateway came back with a new session: Discord has forgotten we're in a call.
    func testNewGatewaySession() async throws {
        try await FakeDiscord.inCall { d, call in
            d.voice.close(4014)
            d.session.inject("READY", FakeDiscord.freshReady())
            try await until("not back in the call after the main connection started over", 12) { d.joins >= 2 && d.voice.seen.identifies >= 2 && up(call) }
        }
    }

    func testOutage() async throws {
        try await FakeDiscord.inCall { d, call in
            d.voice.set { $0.online = false; $0.rejectResumeWith = 4006 }
            d.voice.drop()
            try await Task.sleep(nanoseconds: 12_000_000_000)
            try check(VoiceManager.shared.current === call, "gave up during a 12-second outage")
            d.state(nil)   // Discord noticed we were gone, and says so once we're back
            d.voice.set { $0.online = true }
            try await until("not back after the outage", 25) { up(call) }
        }
    }

    // Hung up and called again at once: Discord sometimes never answers that join.
    func testRejoinAfterUnansweredJoin() async throws {
        try await FakeDiscord.inCall { d, call in
            let lounge = call.channel
            call.leave()
            d.deafJoins = 1
            let again = Task { await VoiceManager.shared.join(d.session, lounge) }
            defer { again.cancel() }
            try await until("the unanswered join was never asked again", 8) { up(VoiceManager.shared.current) }
        }
    }

    func testKicked() async throws {
        try await FakeDiscord.inCall { d, _ in
            d.state(nil)
            d.voice.close(4014)
            try await until("still in a call we were removed from", 6) { VoiceManager.shared.current == nil }
            try await Task.sleep(nanoseconds: 1_500_000_000)
            try check(d.joins == 1, "went back in after being removed")
        }
    }

    func testNoKeys() async throws {
        let patience = VoiceConnection.keyPatience
        VoiceConnection.keyPatience = 2
        defer { VoiceConnection.keyPatience = patience }
        try await FakeDiscord.inCall({ $0.voice.set { $0.dave = 1; $0.others = ["200"] } }) { d, _ in
            try await until("sat in a call nobody could hear", 12) { d.voice.seen.identifies >= 2 }
        }
    }

    // Alone there's no one to make keys with, so the call says connected; with someone else in it,
    // it says it's still being secured.
    func testSecuring() async throws {
        try await FakeDiscord.inCall({ $0.voice.set { $0.dave = 1 } }) { d, call in
            try check(call.participants == ["100"] && !call.securing, "alone, but still securing")
            d.session.inject("VOICE_STATE_UPDATE", ["user_id": "200", "channel_id": "914", "guild_id": "900", "session_id": "a"])
            try check(call.securing, "someone's here without keys, and it doesn't say so")
        }
    }

    // The ring follows sound that plays here. Discord's "speaking" alone says nothing about that.
    func testSpeakingFollowsSound() async throws {
        try await FakeDiscord.inCall { d, call in
            d.voice.say(5, ["user_id": "200", "ssrc": 99, "speaking": 1])
            try await Task.sleep(nanoseconds: 300_000_000)
            try check(!call.isSpeaking("200"), "looks like talking, but there's no sound from them")
            guard let audio = call.audio else { throw CheckFailed(description: "no audio engine") }
            for i in 1...3 { audio.receive(200, UInt16(i), AudioEngine.silenceFrame) }
            _ = audio.mix()
            try check(call.isSpeaking("200"), "their sound plays and the ring is off")
            for _ in 0..<10 { _ = audio.mix() }
            try check(!call.isSpeaking("200"), "the ring stays on after they went quiet")
        }
    }

    // A mic or speakers count as stopped after three seconds without a callback, not before.
    func testDevicePulse() {
        var p = DevicePulse()
        let t = Date()
        p.reset(t)
        XCTAssertFalse(p.stopped(5, t.addingTimeInterval(2)))
        XCTAssertFalse(p.stopped(5, t.addingTimeInterval(4)))
        XCTAssertTrue(p.stopped(5, t.addingTimeInterval(5.5)))
        XCTAssertFalse(p.stopped(9, t.addingTimeInterval(6)))
    }
}
