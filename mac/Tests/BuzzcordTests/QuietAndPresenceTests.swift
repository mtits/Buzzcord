import XCTest
@testable import Buzzcord

// Quiet While Gaming, and "friends can't see your game". Star Courier is made up.
@MainActor
final class QuietAndPresenceTests: XCTestCase {
    private let game = GameDetector.Running(key: "77", name: "Star Courier", appId: "77", start: 1000)
    private var realFind: (() -> [GameDetector.Running])!

    override func setUp() async throws {
        realFind = GameDetector.shared.findGames
        GameDetector.demo = false
        Prefs.set("DetectGames", false)
        Prefs.set("QuietWhileGaming", nil)
    }

    override func tearDown() async throws {
        GameDetector.demo = false
        GameDetector.shared.findGames = { [] }
        GameDetector.shared.scan()
        GameDetector.shared.findGames = realFind
        Playing.onChange = nil
        Prefs.set("DetectGames", nil)
        Prefs.set("QuietWhileGaming", nil)
    }

    private func session() -> Session {
        let s = Session(token: "quiet.token")
        s.inject("READY", ["user": ["id": "1", "username": "me"], "user_settings": ["custom_status": ["text": "hello"]]] as JObj)
        return s
    }

    private func run(_ games: [GameDetector.Running]) {
        GameDetector.shared.findGames = { games }
        GameDetector.shared.scan()
    }

    func testDecide() {
        func d(_ status: String, _ gaming: Bool, _ quiet: Bool, _ popups: Bool = true) -> Notifier.Decision {
            Notifier.decide(status: status, gaming: gaming, quietWhileGaming: quiet, popups: popups)
        }
        XCTAssertEqual(d("online", false, true), .init(popup: true, sound: true, banner: true))
        XCTAssertEqual(d("online", false, true, false), .init(popup: false, sound: true, banner: true))
        XCTAssertEqual(d("online", true, true), .init(popup: false, sound: false, banner: true), "a game: only the banner")
        XCTAssertEqual(d("online", true, false), .init(popup: true, sound: true, banner: true), "the option is off")
        XCTAssertEqual(d("dnd", false, false), .init(), "Busy: the history only")
        XCTAssertEqual(d("dnd", true, true), .init())
    }

    // The rule that matters: Quiet While Gaming looks for games, and nothing about them leaves the Mac.
    func testQuietNeverSharesTheGame() {
        let s = session()
        var pushes = 0
        Playing.onChange = { pushes += 1; s.pushPresence() }
        XCTAssertTrue(Notifier.quietWhileGaming, "on by default")
        XCTAssertFalse(GameDetector.enabled, "sharing is off by default")
        run([game])
        XCTAssertTrue(GameDetector.shared.gaming)
        XCTAssertFalse(Notifier.decide(for: s).sound)
        XCTAssertFalse(Notifier.decide(for: s).popup)

        XCTAssertTrue(GameDetector.shared.running.isEmpty)
        XCTAssertTrue(Playing.items.isEmpty)
        XCTAssertEqual(pushes, 0, "no presence update for it either")
        let sent = s.buildPresence()
        XCTAssertEqual(sent.objs("activities").map { $0.long("type") }, [4], "just the status message")
        XCTAssertFalse(Json.string(sent).contains("Star Courier"))
        XCTAssertFalse(Json.string(sent).contains("77"))
        XCTAssertFalse(GameDetector.enabled, "and it didn't turn sharing on")

        run([])
        XCTAssertFalse(GameDetector.shared.gaming)
        XCTAssertTrue(Notifier.decide(for: s).sound)
    }

    func testTurnedOffQuietLooksForNothing() {
        Prefs.set("QuietWhileGaming", false)
        XCTAssertFalse(GameDetector.watching)
        GameDetector.shared.findGames = { XCTFail("looked for games"); return [] }
        GameDetector.shared.scan()
        XCTAssertFalse(GameDetector.shared.gaming)
    }

    func testSharingOffOnOneAccountStillKeepsQuiet() {
        GameDetector.demo = true   // sharing on, without the setting
        let s = session()
        Prefs.set("ShareActivity." + s.tokenKey, false)
        defer { Prefs.set("ShareActivity." + s.tokenKey, nil) }
        run([game])
        XCTAssertEqual(Playing.items.map(\.name), ["Star Courier"])
        XCTAssertFalse(Json.string(s.buildPresence()).contains("Star Courier"))
        XCTAssertFalse(Notifier.decide(for: s).sound)
        Prefs.set("ShareActivity." + s.tokenKey, true)
        XCTAssertTrue(Json.string(s.buildPresence()).contains("Star Courier"))
    }

    // MARK: friends can't see your game

    func testDiscordsOwnSetting() {
        let s = session()
        XCTAssertNil(s.discordSharesGames)
        XCTAssertFalse(s.gameHiddenByDiscord)
        s.inject("USER_SETTINGS_UPDATE", ["show_current_game": false])
        XCTAssertEqual(s.discordSharesGames, false)
        XCTAssertFalse(s.gameHiddenByDiscord, "nothing is shared, so nothing is missing")
        GameDetector.demo = true
        run([game])
        XCTAssertTrue(s.gameHiddenByDiscord)
        XCTAssertTrue(Session.hiddenGameText(discordSharesGames: s.discordSharesGames).hasPrefix("Discord's own \"Share your detected activities"))
        XCTAssertTrue(Session.hiddenGameText(discordSharesGames: nil).hasPrefix("Buzzcord sent your game to Discord, but"))
        s.inject("USER_SETTINGS_UPDATE", ["show_current_game": true])
        XCTAssertFalse(s.gameHiddenByDiscord)
        let other = Session(token: "quiet.other")
        other.inject("READY", ["user": ["id": "1", "username": "me"], "user_settings": ["show_current_game": false]] as JObj)
        XCTAssertEqual(other.discordSharesGames, false, "READY says it too")
    }

    func testWhatDiscordShowsOthers() {
        let s = session()
        GameDetector.demo = true
        run([game])
        let mine: JObj = ["session_id": "abc", "activities": [["name": "Star Courier", "type": 0]]]
        s.inject("SESSIONS_REPLACE", ["list": [mine, ["session_id": "all", "activities": [Any]()]]])
        XCTAssertEqual(s.broadcast?.count, 0, "\"all\" is what others see")
        s.lastPresencePush = Date()
        XCTAssertFalse(s.friendsMissGame, "Discord gets 15 seconds")
        s.lastPresencePush = Date().addingTimeInterval(-20)
        XCTAssertTrue(s.friendsMissGame)
        s.inject("SESSIONS_REPLACE", ["list": [["session_id": "all", "activities": [["name": "hello", "type": 4]]], mine]])
        XCTAssertTrue(s.friendsMissGame, "a status message isn't the game")
        s.inject("SESSIONS_REPLACE", ["list": [mine, ["session_id": "all", "activities": [["name": "Star Courier", "type": 0]]]]])
        XCTAssertEqual(s.broadcast?.count, 1)
        XCTAssertFalse(s.friendsMissGame)
        s.inject("SESSIONS_REPLACE", ["list": [["session_id": "x", "activities": [Any]()], ["session_id": "y", "activities": [Any]()]]])
        XCTAssertEqual(s.broadcast?.count, 1, "several sessions and no \"all\": says nothing")
        s.inject("SESSIONS_REPLACE", ["list": [["session_id": "x", "activities": [Any]()]]])
        XCTAssertTrue(s.friendsMissGame, "one session stands for all")
        GameDetector.demo = false
        GameDetector.shared.scan()
        XCTAssertFalse(s.friendsMissGame, "only while sharing")
    }

    func testPictureFiles() {
        let s = session()
        s.inject("GUILD_CREATE", ["id": "900", "properties": ["name": "Board/Games"]])
        s.inject("USER_UPDATE", ["id": "2", "username": "mika"])
        let u = User.from(["id": "2", "username": "mika", "avatar": "a_111"])
        let profile: JObj = ["user": ["banner": "222"], "guild_member": ["avatar": "333"]]
        let files = SavedPictures.files(s, u, profile: profile, guildId: "900")
        XCTAssertEqual(files.map(\.name), ["avatar a_111.gif", "banner 222.png", "server avatar (Board_Games) 333.png"])
        XCTAssertEqual(files.map(\.url), ["https://cdn.discordapp.com/avatars/2/a_111.gif?size=4096", "https://cdn.discordapp.com/banners/2/222.png?size=4096",
                                          "https://cdn.discordapp.com/guilds/900/users/2/avatars/333.png?size=4096"])
        XCTAssertEqual(SavedPictures.files(s, User.from(["id": "2", "username": "mika"]), profile: nil, guildId: nil).count, 0)
        XCTAssertTrue(SavedPictures.folder(s, u).path.hasSuffix("/me/Profile pictures/mika"))
        XCTAssertTrue(SavedPictures.enabled, "on by default")
    }
}
