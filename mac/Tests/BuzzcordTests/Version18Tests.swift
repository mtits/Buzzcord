import XCTest
@testable import Buzzcord

// 1.8.0: the Windows 1.6.0 / 1.7.0 features ported to the Mac (Playing now, "typing..." in the
// buddy list, Jump to a Chat, the picture disk cache, text size, group order) and the Mac's own
// additions (last seen, sign-in watch, pause alerts, drafts).
@MainActor
final class Version18Tests: XCTestCase {
    func snowflake(minutesAgo: Double) -> String {
        let ms = Int64((Date().timeIntervalSince1970 - minutesAgo * 60) * 1000)
        return String((ms - 1_420_070_400_000) << 22)
    }

    func session() -> Session {
        let s = Session(token: "v18test.token")
        func u(_ id: String, _ name: String, _ global: String) -> JObj { ["id": id, "username": name, "global_name": global] }
        s.inject("READY", [
            "user": u("1", "me", "Me"),
            "users": [u("2", "alyssa", "Alyssa"), u("3", "ben", "Ben"), u("4", "dina", "Dina"), u("5", "carlo", "Carlo"), u("6", "zed", "Zed"), u("7", "bea_alonzo", "Mary Bea")],
            "relationships": [["id": "2", "type": 1], ["id": "3", "type": 1], ["id": "4", "type": 1], ["id": "5", "type": 1], ["id": "6", "type": 2], ["id": "7", "type": 1]],
            "private_channels": [
                ["id": "10", "type": 1, "recipient_ids": ["2"], "last_message_id": snowflake(minutesAgo: 5)],
                ["id": "11", "type": 3, "name": "Valo squad", "recipient_ids": ["2", "3"], "last_message_id": snowflake(minutesAgo: 1)],
                ["id": "12", "type": 1, "recipient_ids": ["6"], "last_message_id": snowflake(minutesAgo: 2)],          // blocked
                ["id": "13", "type": 1, "recipient_ids": ["5"], "last_message_id": snowflake(minutesAgo: 3), "is_message_request": true],
                ["id": "14", "type": 1, "recipient_ids": ["3"], "last_message_id": snowflake(minutesAgo: 60)],
            ],
            "guilds": [[
                "id": "20", "properties": ["name": "PH Gamers", "owner_id": "9"],
                "roles": [["id": "20", "name": "@everyone", "permissions": "1071698660929", "position": 0]],
                "channels": [
                    ["id": "21", "type": 0, "name": "general", "position": 0],
                    ["id": "22", "type": 0, "name": "valorant-lfg", "position": 1],
                    ["id": "23", "type": 2, "name": "Valorant voice", "position": 2],
                    ["id": "24", "type": 0, "name": "mods-only", "position": 3,
                     "permission_overwrites": [["id": "20", "type": 0, "allow": "0", "deny": "1024"]]],
                ],
            ]],
            "read_state": ["entries": [[String: Any]]()],
            "presences": [
                ["user": ["id": "2"], "status": "online", "activities": [["type": 0, "name": "VALORANT"]]],
                ["user": ["id": "3"], "status": "idle", "activities": [["type": 0, "name": "Apex Legends"]]],
                ["user": ["id": "4"], "status": "dnd", "activities": [["type": 2, "name": "Spotify", "details": "Ikaw"]]],
                ["user": ["id": "5"], "status": "online", "activities": [["type": 4, "name": "Custom Status", "state": "hi"], ["type": 0, "name": "VALORANT"]]],
            ],
        ] as JObj)
        return s
    }

    // MARK: Playing now

    func testPlayingGame() {
        XCTAssertEqual(Presence(status: "online", activities: [["type": 0, "name": "Hades"]]).playingGame, "Hades")
        XCTAssertNil(Presence(status: "offline", activities: [["type": 0, "name": "Hades"]]).playingGame, "not while offline")
        XCTAssertNil(Presence(status: "online", activities: [["type": 2, "name": "Spotify"]]).playingGame, "listening isn't playing")
        XCTAssertNil(Presence(status: "online", activities: [["type": 4, "name": "Custom Status", "state": "x"]]).playingGame)
        XCTAssertNil(Presence(status: "online", activities: [["type": 0, "name": ""]]).playingGame)
        XCTAssertEqual(Presence(status: "dnd", activities: [["type": 4, "name": "Custom Status"], ["type": 0, "name": "Dota 2"]]).playingGame, "Dota 2")
    }

    func testPlayingFriendsByGameThenName() {
        let s = session()
        // Ben (Apex) first; then VALORANT: Alyssa before Carlo. Dina (Spotify) isn't listed.
        XCTAssertEqual(BuddyRows.playingFriends(s), ["3", "2", "5"])
        s.inject("PRESENCE_UPDATE", ["user": ["id": "2"], "status": "offline", "activities": [[String: Any]]()])
        XCTAssertEqual(BuddyRows.playingFriends(s), ["3", "5"])
    }

    func testGroupOrder() {
        let d = GroupOrder.defaultOrder
        XCTAssertEqual(d.firstIndex(of: "Playing"), d.firstIndex(of: "Groups")! + 1, "by default right after Group chats")
        // An order saved before Playing now existed gets it after Group chats too.
        let old = ["Servers", "Groups", "Favorites", "Recent", "Friends", "Offline", "Requests"]
        XCTAssertEqual(GroupOrder.normalize(old, defaults: d), ["Servers", "Groups", "Playing", "Favorites", "Recent", "Friends", "Offline", "Requests"])
        XCTAssertEqual(GroupOrder.normalize(["Bogus", "Friends", "Friends"], defaults: d).sorted(), d.sorted(), "unknown and repeated keys dropped, missing ones added")
        XCTAssertEqual(GroupOrder.normalize(d, defaults: d), d)
        for k in d { XCTAssertNotEqual(GroupOrder.label(k), "", k) }
        XCTAssertEqual(GroupOrder.label("Playing"), "Playing now")
    }

    // MARK: typing in the buddy list

    func testTypingInADm() {
        let s = session()
        XCTAssertFalse(s.isTyping("2"))
        s.inject("TYPING_START", ["channel_id": "10", "user_id": "2"])
        XCTAssertTrue(s.isTyping("2"))
        XCTAssertFalse(s.isTyping("2", now: Date().addingTimeInterval(Session.typingShown + 1)), "gone after 10 s")
        s.inject("MESSAGE_CREATE", ["id": snowflake(minutesAgo: 0), "channel_id": "10", "author": ["id": "2", "username": "alyssa"], "content": "hi"])
        XCTAssertFalse(s.isTyping("2"), "their message arriving ends it")

        s.inject("TYPING_START", ["channel_id": "11", "user_id": "3"])
        XCTAssertFalse(s.isTyping("3"), "typing in a group chat isn't typing to you")
        s.inject("TYPING_START", ["channel_id": "21", "user_id": "3", "guild_id": "20"])
        XCTAssertFalse(s.isTyping("3"), "nor in a server channel")
        s.inject("TYPING_START", ["channel_id": "12", "user_id": "6"])
        XCTAssertFalse(s.isTyping("6"), "blocked users never show")
        s.inject("TYPING_START", ["channel_id": "10", "user_id": "1"])
        XCTAssertFalse(s.isTyping("1"), "your own typing from another device")
    }

    // MARK: Jump to a Chat

    func testScore() {
        XCTAssertEqual(QuickSwitch.score("Alyssa", "aly"), 3)
        XCTAssertEqual(QuickSwitch.score("Alyssa", "ALY"), 3)
        XCTAssertEqual(QuickSwitch.score("Mary Bea", "be"), 2, "a word starts with it")
        XCTAssertEqual(QuickSwitch.score("valorant-lfg", "lfg"), 2)
        XCTAssertEqual(QuickSwitch.score("Alyssa", "ss"), 1)
        XCTAssertEqual(QuickSwitch.score("Alyssa", "x"), 0)
        XCTAssertEqual(QuickSwitch.score("banana band", "an"), 1, "no later occurrence starts a word")
        XCTAssertEqual(QuickSwitch.score("ab-cab cab", "cab"), 2, "a later occurrence can")
        XCTAssertEqual(QuickSwitch.score("José", "jose"), 3)
        XCTAssertEqual(QuickSwitch.score(nil, "a"), 0)
        XCTAssertEqual(QuickSwitch.score("Alyssa", ""), 0)
    }

    func testFindEmptyListsRecentChats() {
        let hits = QuickSwitch.find([session()], "  ")
        // Newest first; the blocked DM and the message request are left out; no friends or channels.
        XCTAssertEqual(hits.map { $0.channel?.id }, ["11", "10", "14"])
        XCTAssertEqual(hits.first?.sub, "3 people")
    }

    func testFindRanksAndFilters() {
        let s = session()
        let val = QuickSwitch.find([s], "val")
        // "Valo squad" and "valorant-lfg" both start with it; the group has a recent message.
        XCTAssertEqual(val.map(\.title), ["Valo squad", "valorant-lfg"], "voice channels aren't listed")
        XCTAssertEqual(val.map(\.kind), [.group, .channel])
        XCTAssertEqual(val[1].sub, "PH Gamers")

        let be = QuickSwitch.find([s], "be")
        // Ben has a DM (starts with it, recent); Mary Bea is a friend without one, found by a word and by username.
        XCTAssertEqual(be.map(\.title), ["Ben", "Mary Bea"])
        XCTAssertEqual(be.map(\.kind), [.dm, .friend])
        XCTAssertEqual(QuickSwitch.find([s], "bea_al").map(\.title), ["Mary Bea"], "usernames match too")

        XCTAssertTrue(QuickSwitch.find([s], "zed").isEmpty, "blocked users aren't offered")
        XCTAssertTrue(QuickSwitch.find([s], "mods").isEmpty, "channels you can't see aren't offered")
        XCTAssertEqual(QuickSwitch.find([s], "alyssa").count, 1, "a friend with a DM is listed once")
        XCTAssertEqual(QuickSwitch.find([s], "alyssa").first?.sub, "Playing VALORANT")
    }

    func testFindAcrossAccounts() {
        let a = session(), b = Session(token: "v18other.token")
        b.inject("READY", ["user": ["id": "50", "username": "alt", "global_name": "Alt"], "users": [["id": "51", "username": "alyx", "global_name": "Alyx"]],
                           "relationships": [["id": "51", "type": 1]], "private_channels": [[String: Any]](), "guilds": [[String: Any]]()] as JObj)
        let hits = QuickSwitch.find([a, b], "aly")
        XCTAssertEqual(Set(hits.map(\.title)), ["Alyssa", "Alyx"])
        XCTAssertTrue(hits.allSatisfy { $0.sub.contains("Me") || $0.sub.contains("Alt") }, "with two accounts each row says whose it is")
        XCTAssertEqual(Set(hits.map(\.id)).count, hits.count)
    }

    // MARK: picture disk cache

    func testCacheable() {
        for ok in ["https://cdn.discordapp.com/avatars/1/abc.png?size=64", "https://cdn.discordapp.com/icons/2/def.png?size=64",
                   "https://cdn.discordapp.com/emojis/3.png?size=32", "https://cdn.discordapp.com/embed/avatars/2.png",
                   "https://cdn.discordapp.com/app-assets/4/5.png?size=128", "https://i.scdn.co/image/ab67616d",
                   "https://cdn.discordapp.com/banners/1/x.png?size=600", "https://cdn.discordapp.com/stickers/9.png"] {
            XCTAssertTrue(DiskImageCache.cacheable(ok), ok)
        }
        for no in ["https://cdn.discordapp.com/attachments/1/2/cat.png", "https://media.discordapp.net/attachments/1/2/cat.png",
                   "http://cdn.discordapp.com/avatars/1/abc.png", "https://example.com/avatars/1/abc.png", "demo://face/1",
                   "data:image/png;base64,AAAA", "https://media.discordapp.net/external/x/https/i.imgur.com/a.png"] {
            XCTAssertFalse(DiskImageCache.cacheable(no), no)
        }
    }

    func testDiskCacheReadWriteTrim() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("buzzcord-test-cache-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = "https://cdn.discordapp.com/avatars/1/a.png", b = "https://cdn.discordapp.com/avatars/1/b.png", c = "https://cdn.discordapp.com/avatars/1/c.png"
        XCTAssertNil(DiskImageCache.read(a, in: dir))
        XCTAssertNotEqual(DiskImageCache.path(a, in: dir), DiskImageCache.path(b, in: dir))
        XCTAssertFalse(DiskImageCache.path(a, in: dir).lastPathComponent.contains("avatars"), "file names don't reveal the address")
        for (i, url) in [a, b, c].enumerated() {
            DiskImageCache.write(url, Data(repeating: UInt8(i), count: 1000), in: dir)
            // a oldest, c newest
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(Double(i - 10) * 60)], ofItemAtPath: DiskImageCache.path(url, in: dir).path)
        }
        XCTAssertEqual(DiskImageCache.read(b, in: dir), Data(repeating: 1, count: 1000))   // reading b makes it the most recently used
        XCTAssertEqual(DiskImageCache.trim(in: dir, max: 5000, to: 1500), 0, "under the limit: nothing goes")
        XCTAssertEqual(DiskImageCache.trim(in: dir, max: 2500, to: 1500), 2, "over it: least recently used first")
        XCTAssertNil(DiskImageCache.read(a, in: dir))
        XCTAssertNil(DiskImageCache.read(c, in: dir))
        XCTAssertNotNil(DiskImageCache.read(b, in: dir))
    }

    // MARK: text size

    func testTextSize() {
        XCTAssertEqual(TextSize.choices.map(\.percent), [90, 100, 115, 130], "the same steps as Windows")
        XCTAssertEqual(TextSize.valid(115), 115)
        XCTAssertEqual(TextSize.valid(250), 100)
        XCTAssertEqual(TextSize.scaled(12, percent: 100), 12)
        XCTAssertEqual(TextSize.scaled(12, percent: 130), 15.5)
        XCTAssertEqual(TextSize.scaled(11, percent: 90), 10)
        XCTAssertEqual(ts(13), TextSize.scaled(13, percent: TextSize.percent))

        // The chat page: font sizes and the emoji size scale; widths, margins and colours don't.
        let css = "body{font:13px -apple-system;padding:4px 6px;}.t{font-size:11px;}.e{width:22px;height:22px;}.emb{max-width:440px;}code{font:12px Menlo;}"
        XCTAssertEqual(MessageHtml.scaled(css, percent: 100), css)
        XCTAssertEqual(MessageHtml.scaled(css, percent: 130),
                       "body{font:17px -apple-system;padding:4px 6px;}.t{font-size:14.5px;}.e{width:28.5px;height:28.5px;}.emb{max-width:440px;}code{font:15.5px Menlo;}")
        XCTAssertTrue(MessageHtml.scaled(MessageHtml.page, percent: 100).contains("function append("), "the page's script is untouched")
    }

    // MARK: last seen

    func testLastSeenWording() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Manila")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 15, minute: 0))!
        func ago(_ s: Double) -> String { LastSeen.describe(now.addingTimeInterval(-s), now: now, calendar: cal) }
        XCTAssertEqual(ago(20), "last seen just now")
        XCTAssertEqual(ago(5 * 60), "last seen 5 min ago")
        XCTAssertEqual(ago(59 * 60), "last seen 59 min ago")
        XCTAssertEqual(ago(2.5 * 3600), "last seen 2 h ago")
        XCTAssertEqual(ago(25 * 3600), "last seen yesterday")
        XCTAssertEqual(ago(3 * 86400), "last seen 3 days ago")
        XCTAssertEqual(ago(20 * 86400), "last seen Nov 27")
        XCTAssertEqual(ago(400 * 86400), "last seen Nov 12, 2025")
    }

    func testLastSeenRecordedWhenAFriendGoesOffline() {
        let s = session()
        let before = Date()
        s.inject("PRESENCE_UPDATE", ["user": ["id": "2"], "status": "idle", "activities": [[String: Any]]()])
        let had = s.lastSeenDate("2")
        s.inject("PRESENCE_UPDATE", ["user": ["id": "2"], "status": "offline", "activities": [[String: Any]]()])
        let seen = s.lastSeenDate("2")
        XCTAssertNotNil(seen)
        XCTAssertNotEqual(seen, had == nil ? Date.distantPast : had, "going Away isn't leaving; going offline is")
        XCTAssertGreaterThanOrEqual(seen!.timeIntervalSince1970, before.timeIntervalSince1970 - 1)
        XCTAssertNil(s.lastSeenDate("99"))
        // Offline to offline (Discord repeats presences) doesn't move it.
        s.noteLastSeen("2", at: Date(timeIntervalSince1970: 1000))
        s.inject("PRESENCE_UPDATE", ["user": ["id": "2"], "status": "offline", "activities": [[String: Any]]()])
        XCTAssertEqual(s.lastSeenDate("2"), Date(timeIntervalSince1970: 1000))
    }

    func testReconnectClearsStalePresences() {
        let s = session()
        XCTAssertEqual(s.presence("2").status, "online")
        s.noteLastSeen("2", at: Date(timeIntervalSince1970: 1000))
        // A reconnect that couldn't resume: a new READY in which Alyssa is no longer online.
        s.inject("READY", ["user": ["id": "1", "username": "me"], "relationships": [["id": "2", "type": 1], ["id": "3", "type": 1]],
                           "private_channels": [[String: Any]](), "guilds": [[String: Any]](), "presences": [[String: Any]]()] as JObj)
        s.inject("READY_SUPPLEMENTAL", ["merged_presences": ["friends": [["user_id": "3", "status": "online", "activities": [[String: Any]]()]]]] as JObj)
        XCTAssertEqual(s.presence("2").status, "offline", "she left while we were disconnected")
        XCTAssertEqual(s.presence("3").status, "online")
        XCTAssertGreaterThan(s.lastSeenDate("2")!.timeIntervalSince1970, 1000, "and that counts as last seen")
    }

    // MARK: sign-in watch, pause alerts, drafts, chat cycling

    func testSignInWatch() {
        XCTAssertTrue(SignInWatch.shouldAlert(watched: true, optionOn: false, status: "online"), "a watched friend alerts even with sign-in alerts off")
        XCTAssertTrue(SignInWatch.shouldAlert(watched: false, optionOn: true, status: "idle"))
        XCTAssertFalse(SignInWatch.shouldAlert(watched: false, optionOn: false, status: "online"))
        XCTAssertFalse(SignInWatch.shouldAlert(watched: true, optionOn: true, status: "dnd"), "Busy silences it")
        let s = session()
        SignInWatch.set(s, "2", true)
        SignInWatch.set(s, "2", true)
        XCTAssertEqual(SignInWatch.list(s), ["2"])
        XCTAssertTrue(SignInWatch.isOn(s, "2"))
        SignInWatch.set(s, "2", false)
        XCTAssertFalse(SignInWatch.isOn(s, "2"))
    }

    func testPauseAlerts() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Manila")!
        let night = cal.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 23, minute: 30))!
        let early = cal.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 2, minute: 0))!
        XCTAssertEqual(Notifier.nextMorning(after: night, calendar: cal), cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 8)))
        XCTAssertEqual(Notifier.nextMorning(after: early, calendar: cal), cal.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 8)))
        XCTAssertEqual(Notifier.pauseLabel(night.addingTimeInterval(1800), now: night, calendar: cal), "Alerts paused until Fri 12:00 AM")
        XCTAssertEqual(Notifier.pauseLabel(early.addingTimeInterval(3600), now: early, calendar: cal), "Alerts paused until 3:00 AM")

        let saved = Prefs.d.object(forKey: "AlertsPausedUntil")
        defer { Prefs.set("AlertsPausedUntil", saved); Notifier.shared.scheduleResume() }
        Notifier.shared.pause(until: Date().addingTimeInterval(600))
        XCTAssertTrue(Notifier.paused)
        XCTAssertNil(Notifier.pausedUntil(now: Date().addingTimeInterval(601)), "it ends by itself")
        Notifier.shared.pause(until: nil)
        XCTAssertFalse(Notifier.paused)
    }

    func testDrafts() {
        let s = session()
        XCTAssertNil(Drafts.get(s, "10"))
        Drafts.set(s, "10", "see you at 8")
        XCTAssertEqual(Drafts.get(s, "10"), "see you at 8")
        XCTAssertNil(Drafts.get(s, "11"), "one per chat")
        XCTAssertNil(Drafts.get(Session(token: "v18other.token"), "10"), "and per account")
        Drafts.set(s, "10", "  \n ")
        XCTAssertNil(Drafts.get(s, "10"), "only blank space isn't a draft")
        Drafts.set(s, "10", "x")
        Drafts.set(s, "10", "")
        XCTAssertNil(Drafts.get(s, "10"), "sending clears it")
    }

    func testChatCycling() {
        XCTAssertNil(AppDelegate.neighbour(of: nil, count: 0, by: 1))
        XCTAssertEqual(AppDelegate.neighbour(of: nil, count: 3, by: 1), 0, "from the buddy list, the first chat")
        XCTAssertEqual(AppDelegate.neighbour(of: nil, count: 3, by: -1), 2)
        XCTAssertEqual(AppDelegate.neighbour(of: 2, count: 3, by: 1), 0, "wraps around")
        XCTAssertEqual(AppDelegate.neighbour(of: 0, count: 3, by: -1), 2)
        XCTAssertEqual(AppDelegate.neighbour(of: 0, count: 1, by: 1), 0)
    }
}
