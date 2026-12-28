import XCTest
@testable import Buzzcord

// The modern layout's side of the Windows self-tests (ModernModelTest and ModernMessageTest in
// src/SelfTest.cs). The page is shared, so the keys have to be the Windows ones.
@MainActor
final class ModernTests: XCTestCase {
    // A signed-in account with friends, a server, a voice channel with two people and an unread DM.
    static func fakeSession(_ token: String = "MTIzNDU2Nzg5.fake.token") -> Session {
        let s = Session(token: token)
        func user(_ id: String, _ name: String, _ shown: String?) -> JObj { ["id": id, "username": name, "global_name": shown ?? JNull, "avatar": JNull] }
        let text = ["id": "910", "type": 4, "name": "Text Channels", "position": 0] as JObj
        s.inject("READY", [
            "user": user("100", "robin", "Robin"),
            "users": [user("200", "mia", "Mia"), user("201", "otto", "Otto"), user("202", "juno", nil), user("203", "pia", "Pia"),
                      user("204", "wren", "♡ Wren ♡"), user("205", "kit", "Kit"), user("206", "lark", "Lark")],
            "relationships": [["id": "200", "type": 1], ["id": "201", "type": 1], ["id": "202", "type": 1], ["id": "203", "type": 1], ["id": "204", "type": 1],
                              ["id": "205", "type": 3], ["id": "206", "type": 4]],
            "private_channels": [
                ["id": "500", "type": 1, "recipient_ids": ["200"], "last_message_id": "1300000000000000000"],
                ["id": "501", "type": 3, "name": "Boat trip", "recipient_ids": ["200", "201", "202"], "last_message_id": "1290000000000000000"],
            ],
            "guilds": [[
                "id": "900", "properties": ["name": "Harbor Club", "icon": JNull, "owner_id": "999"],
                "roles": [["id": "900", "permissions": "3072", "position": 0], ["id": "901", "permissions": "0", "position": 1, "name": "Mods", "color": 15277667]],
                "emojis": [["id": "77", "name": "wave"], ["id": "78", "name": "spin", "animated": true]],
                "channels": [
                    text,
                    ["id": "911", "type": 0, "name": "general", "parent_id": "910", "position": 0, "last_message_id": "1300000000000000001"],
                    ["id": "912", "type": 0, "name": "clips", "parent_id": "910", "position": 1, "last_message_id": "1300000000000000009"],
                    ["id": "913", "type": 0, "name": "mods-only", "parent_id": "910", "position": 2,
                     "permission_overwrites": [["id": "900", "type": 0, "allow": "0", "deny": "1024"]]],
                    ["id": "914", "type": 2, "name": "Lounge", "parent_id": "910", "position": 3],
                ],
                "voice_states": [["user_id": "200", "channel_id": "914", "session_id": "a"], ["user_id": "201", "channel_id": "914", "session_id": "b", "self_mute": true]],
            ]],
            "merged_members": [[["user_id": "100", "roles": ["901"]]]],
            "read_state": ["entries": [["id": "500", "last_message_id": "1200000000000000000"]]],
            "user_guild_settings": ["entries": [["guild_id": "900", "muted": false, "message_notifications": 1, "suppress_everyone": true,
                                                 "channel_overrides": [["channel_id": "912", "muted": true]]]]],
            "merged_presences": ["friends": [
                ["user_id": "200", "status": "online", "activities": [["type": 0, "name": "Star Courier", "application_id": "700", "details": "Night run", "state": "In a convoy",
                                                                       "timestamps": ["start": 1_700_000_000_000], "party": ["size": [2, 5]], "assets": ["large_image": "mp:external/abc/cover.png"]]]],
                ["user_id": "201", "status": "idle", "activities": [["type": 4, "name": "Custom Status", "state": "brb eating"]]],
                ["user_id": "204", "status": "online", "activities": [Any]()],
                ["user_id": "203", "status": "dnd", "activities": [["type": 2, "name": "Spotify", "details": "Low Tide", "state": "The Made Ups"]]],
            ]],
        ] as JObj)
        return s
    }

    // What the page reads: through text and back.
    static func sent(_ o: JObj) throws -> JObj { try XCTUnwrap(Json.parse(Json.data(o)) as? JObj) }

    func testAccount() throws {
        let s = Self.fakeSession()
        s.noteLastSeen("202", at: Date().addingTimeInterval(-7300))
        defer { Prefs.set("LastSeen." + s.tokenKey, nil) }
        let previews = ["500": "see you"]
        let a = try Self.sent(ModernModel.account(s, alerts: 3, previews: previews, openGuild: "900"))
        XCTAssertTrue(a.bool("ready"))
        XCTAssertEqual(a.str("me"), "100")
        XCTAssertEqual(a.strs("friends").count, 5)
        XCTAssertEqual(a.strs("incoming"), ["205"])
        XCTAssertEqual(a.strs("outgoing"), ["206"])
        XCTAssertEqual(a.long("alerts"), 3)
        let people = try XCTUnwrap(a.obj("people"))
        XCTAssertEqual(people.obj("200")?.str("game"), "Star Courier")
        XCTAssertNil(people.obj("203")?.str("game"), "music isn't a game")
        XCTAssertEqual(people.obj("201")?.str("line"), "brb eating")
        XCTAssertEqual(people.obj("202")?.str("status"), "offline")
        XCTAssertEqual(people.obj("202")?.str("line"), "last seen 2 h ago", "an offline friend says when they were last here")
        let dm = try XCTUnwrap(a.objs("chats").first { $0.str("id") == "500" })
        XCTAssertEqual([dm.str("kind"), dm.str("user"), dm.str("preview")], ["dm", "200", "see you"])
        XCTAssertTrue(dm.bool("unread"))
        let items = a.obj("guild")?.objs("groups").flatMap { $0.objs("items") } ?? []
        XCTAssertEqual(items.map { $0.str("name") }, ["general", "clips", "Lounge"], "text then voice, without the channel you can't see")
        XCTAssertEqual(items.last?.str("kind"), "voice")
        XCTAssertEqual(items.last?.objs("inside").map { $0.bool("muted") }, [false, true], "who's in the voice channel")
        XCTAssertTrue(items[1].bool("muted"))
        XCTAssertEqual(ModernModel.findChannels(s, "CLIP", previews).map { $0.str("id") }, ["912"])
        XCTAssertEqual(ModernModel.findChannels(s, "mods", previews).count, 0, "search doesn't show hidden channels")
        let row = ModernModel.unreadRow(s, "911", 2, nil)
        XCTAssertEqual([row.str("title"), row.str("kind")], ["#general — Harbor Club", "2 mentions"])
        XCTAssertTrue(row.bool("canOpen"))
    }

    // A server in Favorites is never mixed up with a chat of the same id.
    func testPinnedServer() throws {
        let s = Self.fakeSession()
        Favorites.setServerPinned(s, "900", true)
        defer { Prefs.set("Favorites." + s.tokenKey, nil) }
        let a = try Self.sent(ModernModel.account(s, alerts: 0, previews: [:], openGuild: nil))
        XCTAssertEqual(a.strs("pins"), ["g900"])
        XCTAssertEqual(a.objs("guilds").first?.bool("pinned"), true)
        XCTAssertNil(a.obj("guild"), "closed servers send only their totals")
    }

    func testMessage() throws {
        let s = Self.fakeSession()
        let m = try Self.sent(ModernModel.message(s, [
            "id": "1300000000000000003", "channel_id": "911", "type": 0,
            "content": "<img src=x onerror=alert(1)> **hi** <@100> <#912> ||x|| [y](javascript:alert(1))", "mentions": [["id": "100"]],
            "author": ["id": "200", "username": "mia"],
            "attachments": [["id": "1", "filename": "SPOILER_a.png", "content_type": "image/png", "url": "https://cdn.discordapp.com/a.png",
                             "proxy_url": "https://media.discordapp.net/a.png", "size": 1000, "width": 4000, "height": 1000]],
            "embeds": [["type": "rich", "title": "T", "url": "javascript:alert(2)", "description": "<script>alert(3)</script>"]],
        ]))
        let html = try XCTUnwrap(m.str("html"))
        XCTAssertFalse(html.contains("<img src=x"))
        XCTAssertTrue(html.contains("&lt;img"))
        XCTAssertFalse(html.lowercased().contains("href=\"javascript"))
        XCTAssertTrue(html.contains("app://profile/100") && html.contains("app://channel/912"), "mentions open in the app: \(html)")
        XCTAssertEqual([m.bool("ping"), m.bool("mine"), m.bool("canDelete")], [true, false, false])
        let f = try XCTUnwrap(m.objs("files").first)
        XCTAssertEqual(f.str("kind"), "image")
        XCTAssertTrue(f.bool("spoiler"))
        XCTAssertEqual([f.long("w"), f.long("h")], [420, 105], "fitted to 420 by 340")
        XCTAssertEqual(f.str("big"), "https://media.discordapp.net/a.png?format=webp&width=2048&height=512", "the viewer gets the whole picture, not a square cut from it")
        let e = try XCTUnwrap(m.objs("embeds").first)
        XCTAssertNil(e.str("url"))
        XCTAssertEqual(e.str("html")?.contains("<script"), false)
    }

    // The classic list: someone waiting for an answer comes before every group, wherever Requests is in the order.
    func testIncomingRequestsComeFirst() {
        let s = Self.fakeSession(), all = Set(GroupOrder.defaultOrder)
        func groups() -> [String] { BuddyRows.build(s, collapsed: all, openGuilds: []).compactMap { if case .group(let key, _) = $0.kind { return key } else { return nil } } }
        XCTAssertEqual(groups().first, "Requests")
        XCTAssertEqual(groups().filter { $0 == "Requests" }.count, 1)
        s.inject("RELATIONSHIP_REMOVE", ["id": "205", "type": 3])
        XCTAssertEqual(groups().last, "Requests", "one you sent stays in its place")
    }

    func testReplyDoesNotQuoteSomeoneBlocked() throws {
        let s = Self.fakeSession()
        func reply() throws -> JObj {
            try Self.sent(ModernModel.message(s, [
                "id": "1300000000000000004", "channel_id": "501", "type": 19, "content": "ok", "author": ["id": "200", "username": "mia"],
                "referenced_message": ["id": "5", "content": "rude words", "author": ["id": "207", "username": "zed"]],
            ]))
        }
        XCTAssertEqual(try reply().obj("reply")?.str("text"), "rude words")
        s.inject("RELATIONSHIP_ADD", ["id": "207", "type": 2, "user": ["id": "207", "username": "zed"]])
        XCTAssertEqual(try reply().obj("reply")?.str("text"), "(blocked message)")
    }

    func testPlainTextAndEmoji() {
        let s = Self.fakeSession()
        XCTAssertEqual(MessageHtml.plainText(s, "**hey** <@200> & \"co\" ||secret||\nsee <#912> <:wave:77>"), "hey @Mia & \"co\" ███ see #clips :wave:")
        XCTAssertEqual(ModernModel.plain(s, ["content": "", "attachments": [["filename": "a.png", "width": 5, "content_type": "image/png"]]]), "Photo")
        for (text, only) in [("🔥 🔥", true), ("hot 🔥", false), ("1", false), ("1️⃣", true), ("❤️", true), ("", false), (String(repeating: "🔥", count: 28), false)] {
            XCTAssertEqual(MessageHtml.onlyEmoji(text), only, text)
        }
    }

    func testMembersAndActivity() throws {
        let s = Self.fakeSession()
        let group = try Self.sent(XCTUnwrap(ModernModel.members(s, XCTUnwrap(s.findChannel("501")))))
        XCTAssertEqual(group.str("title"), "4 members")
        XCTAssertEqual(group.objs("groups").map { $0.str("name") }, ["Online (3)", "Offline (1)"])
        XCTAssertEqual(group.objs("groups").first?.objs("people").map { $0.str("name") }, ["Mia", "Otto", "Robin"])
        XCTAssertNil(ModernModel.members(s, try XCTUnwrap(s.findChannel("911"))), "a server's list hasn't come yet")

        let card = try Self.sent(XCTUnwrap(ModernModel.activity(s, "200", icon: nil)))
        XCTAssertEqual(card.str("title"), "Playing Star Courier")
        XCTAssertEqual(card.strs("lines"), ["Night run", "In a convoy (2 of 5)"])
        XCTAssertEqual(card.str("pic"), "https://media.discordapp.net/external/abc/cover.png?format=png")
        XCTAssertEqual(card.long("start"), 1_700_000_000_000)
        XCTAssertNil(ModernModel.activity(s, "201", icon: nil), "a status message isn't an activity")
    }

    // The page's own names for the alerts, from the ALERT table in ui/inbox.js.
    func testAlertKindsAreTheOnesThePageKnows() throws {
        let kinds: [AlertKind] = [.message, .mention, .friendRequest, .friendAccepted, .signIn, .followed, .unfriended, .call]
        let js = try String(contentsOf: Self.ui.appendingPathComponent("inbox.js"), encoding: .utf8)
        for a in ModernModel.alerts(kinds.map { AlertEntry(time: Date(timeIntervalSince1970: 60), kind: $0, title: "T", text: "x") }) {
            let kind = try XCTUnwrap(a.str("kind"))
            XCTAssertTrue(js.contains(kind + ":"), "inbox.js has no label for \(kind)")
            XCTAssertEqual(a.long("time"), 60)
        }
    }

    // The page's sources, next to the mac folder.
    static let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("ui")
}
