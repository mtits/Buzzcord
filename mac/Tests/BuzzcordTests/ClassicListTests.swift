import AppKit
import XCTest
@testable import Buzzcord

// The classic buddy list's 1.9.0 and 2.0 features: unread notes on the group headers, favorite
// servers, clearing a chat that's gone, and moving around with the keyboard.
@MainActor
final class ClassicListTests: XCTestCase {
    private func at(_ hoursAgo: Double) -> String {
        String((Int64((Date().timeIntervalSince1970 - hoursAgo * 3600) * 1000) - 1_420_070_400_000) << 22)
    }

    // Server 900's first channel has the server's own id, as old servers do.
    private func session() -> Session {
        let s = Session(token: "classic.token")
        let new = at(1), old = at(5)
        s.inject("READY", [
            "user": ["id": "1", "username": "me"],
            "users": [["id": "2", "username": "mika"], ["id": "3", "username": "noel"], ["id": "4", "username": "zed"]],
            "relationships": [["id": "2", "type": 1], ["id": "3", "type": 1], ["id": "4", "type": 2]],
            "private_channels": [
                ["id": "10", "type": 1, "recipient_ids": ["2"], "last_message_id": new],
                ["id": "11", "type": 3, "name": "Trivia night", "recipient_ids": ["2", "3"], "last_message_id": new],
                ["id": "12", "type": 3, "name": "Quiet group", "recipient_ids": ["2", "3"], "last_message_id": old],
            ],
            "guilds": [
                ["id": "900", "properties": ["name": "Board Games", "owner_id": "9"],
                 "roles": [["id": "900", "name": "@everyone", "permissions": "1071698660929", "position": 0]],
                 "channels": [
                    ["id": "900", "type": 0, "name": "general", "position": 0, "last_message_id": new],
                    ["id": "901", "type": 2, "name": "Table one", "position": 1],
                 ],
                 "voice_states": [["user_id": "3", "channel_id": "901", "self_mute": true]]],
                ["id": "800", "properties": ["name": "Film Club", "owner_id": "9"],
                 "roles": [["id": "800", "name": "@everyone", "permissions": "1071698660929", "position": 0]],
                 "channels": [["id": "801", "type": 0, "name": "reviews", "position": 0, "last_message_id": new]]],
            ],
            "read_state": ["entries": [
                ["id": "10", "last_message_id": old], ["id": "11", "last_message_id": old, "mention_count": 3], ["id": "12", "last_message_id": old],
                ["id": "900", "last_message_id": old, "mention_count": 2], ["id": "801", "last_message_id": old, "mention_count": 1],
                ["id": "99", "last_message_id": old, "mention_count": 1],   // a thread Buzzcord hasn't loaded, or a deleted chat
            ]],
        ] as JObj)
        return s
    }

    private func pin(_ s: Session, _ pins: [String]) {
        Prefs.set("Favorites." + s.tokenKey, pins)
        addTeardownBlock { @MainActor in Prefs.set("Favorites." + s.tokenKey, [String]()) }
    }

    private func title(_ rows: [BuddyRow], _ key: String) -> String? {
        for r in rows { if case .group(key, let t) = r.kind { return t } }
        return nil
    }

    func testUnreadNotesPerGroup() {
        let s = session()
        pin(s, ["10", "g900"])
        let all: Set<String> = ["Favorites", "Groups", "Servers"]
        let rows = BuddyRows.build(s, collapsed: all, openGuilds: [])
        XCTAssertEqual(title(rows, "Favorites"), "Favorites (2) - 3 unread", "the DM, and two mentions in the pinned server")
        XCTAssertEqual(title(rows, "Groups"), "Group chats (2) - 3 unread")
        XCTAssertEqual(title(rows, "Servers"), "Servers (2) - 4 unread", "both servers and the thread")
        XCTAssertEqual(s.badgeCount, 8)
        XCTAssertFalse(rows.contains { if case .groupChat = $0.kind { return true } else { return false } }, "collapsed")
        XCTAssertEqual(title(BuddyRows.build(s, collapsed: [], openGuilds: []), "Groups"), "Group chats (2) - 3 unread", "open says the same")
        XCTAssertEqual(BuddyRows.unreadNote(s.unreadEntries) { $0 == "12" }, "")
    }

    func testMarkReadClearsAChatThatIsGone() {
        let s = session()
        s.markRead(channelId: "99", upTo: Snowflake.now())
        XCTAssertNil(s.unreadEntries.first { $0.channelId == "99" })
        XCTAssertEqual(s.badgeCount, 7)
    }

    func testServerPinsAndChatPinsStayApart() {
        let s = session()
        pin(s, [])
        Favorites.setServerPinned(s, "900", true)
        XCTAssertEqual(Favorites.pinned(s), ["g900"])
        XCTAssertTrue(Favorites.isServerPinned(s, "900"))
        XCTAssertFalse(Favorites.isPinned(s, "900"), "not its first channel, which has the same id")
        XCTAssertIdentical(Favorites.pinnedServer(s, "g900"), s.guilds["900"])
        XCTAssertNil(Favorites.pinnedServer(s, "900"))
        Favorites.setPinned(s, "900", true)
        Favorites.setServerPinned(s, "900", false)
        XCTAssertEqual(Favorites.pinned(s), ["900"])
    }

    func testPinnedServerOpensOnItsOwn() {
        let s = session()
        pin(s, ["g900", "900", "g777"])   // 777: a server you left
        var rows = BuddyRows.build(s, collapsed: [], openGuilds: [])
        XCTAssertEqual(title(rows, "Favorites"), "Favorites (2) - 2 unread")
        XCTAssertEqual(rows.filter { $0.id.hasPrefix("fav") }.map(\.id), ["fav900", "favg900"], "chats first, then servers")

        rows = BuddyRows.build(s, collapsed: [], openGuilds: ["fav900"])
        XCTAssertEqual(rows.filter { $0.id.hasPrefix("fav") }.map(\.id), ["fav900", "favg900", "favc900", "favv901", "favvu901/3"])
        XCTAssertFalse(rows.contains { $0.id == "c900" }, "still closed under Servers")

        rows = BuddyRows.build(s, collapsed: [], openGuilds: ["fav900", "900"])
        XCTAssertTrue(rows.contains { $0.id == "c900" })
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count, "every row has its own id")
    }

    func testSearchFindsServersAndVoiceChannels() {
        let s = session()
        XCTAssertEqual(BuddyRows.build(s, filter: "board", collapsed: [], openGuilds: []).map(\.id).filter { $0 != "hSearch" }.prefix(1), ["g900"])
        XCTAssertTrue(BuddyRows.build(s, filter: "table", collapsed: [], openGuilds: []).map(\.id).starts(with: ["hSearch", "v901", "vu901/3"]))
        XCTAssertEqual(VoiceUserLabel.flag(s.voiceStates["3"]), "(muted)")
        XCTAssertNil(VoiceUserLabel.flag(nil))
    }

    func testBlockedMessageDoesNotMakeAChatNew() {
        let s = session()
        XCTAssertFalse(s.isUnread(s.findChannel("12")))
        s.inject("MESSAGE_CREATE", ["id": Snowflake.now(), "channel_id": "12", "author": ["id": "4", "username": "zed"], "content": "hi"])
        XCTAssertFalse(s.isUnread(s.findChannel("12")))
        s.inject("MESSAGE_CREATE", ["id": Snowflake.now(), "channel_id": "11", "author": ["id": "4", "username": "zed"], "content": "hi"])
        XCTAssertTrue(s.isUnread(s.findChannel("11")), "it was unread already")
    }

    func testKeyboardInTheList() throws {
        let s = session()
        pin(s, [])
        let app = AppDelegate()
        let a = AccountController(token: "classic.keys", app: app, index: 0)
        defer { a.buddy.close() }
        a.session.inject("READY", ["user": ["id": "1", "username": "me"],
                                   "users": [["id": "2", "username": "mika"], ["id": "3", "username": "noel"]],
                                   "relationships": [["id": "2", "type": 1], ["id": "3", "type": 1]],
                                   "presences": [["user": ["id": "2"], "status": "online"], ["user": ["id": "3"], "status": "online"]]] as JObj)
        let list = a.buddy!
        list.collapsed = []
        let w = try XCTUnwrap(list.window)
        func press(_ code: UInt16) throws {
            w.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                                       characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)))
        }
        w.makeFirstResponder(nil)
        try press(125)
        XCTAssertEqual(list.selected, "f2", "Down starts at the first friend, past the group's header")
        try press(125)
        XCTAssertEqual(list.selected, "f3")
        try press(125)
        XCTAssertEqual(list.selected, "f3", "stops at the end")
        try press(115)
        XCTAssertEqual(list.selected, "f2", "Home")
        try press(119)
        XCTAssertEqual(list.selected, "f3", "End")
        list.filter = "mi"
        XCTAssertNil(list.selected)
        try press(125)
        XCTAssertEqual(list.selected, "f2")
    }

    func testFriendActionWords() {
        let gone = ApiError(status: 401, body: nil, raw: "")
        XCTAssertEqual(RowView.friendActionError(.accept, "Noel", gone), "Couldn't accept Noel's friend request.\n\nDiscord signed this account out. Sign in again.")
        XCTAssertTrue(RowView.friendActionError(.cancel, "Noel", gone).hasPrefix("Couldn't cancel your friend request to Noel.\n\n"))
        func said(_ code: Int) -> String { AccountWindowController.addFriendError("noel", ApiError(status: 400, body: ["code": code], raw: "")) }
        XCTAssertEqual(said(80004), "There's no one called \"noel\" on Discord. Check the spelling: it's their username, not their display name.")
        XCTAssertEqual(said(80007), "You're already friends with noel.")
        XCTAssertEqual(said(80000), "noel isn't accepting friend requests from you (their privacy settings).")
    }
}
