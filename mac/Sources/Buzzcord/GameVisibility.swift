import AppKit

// Whether friends really see the game you share. Discord drops it when the account's Activity
// Privacy setting is off, and lists what it does broadcast in SESSIONS_REPLACE.
extension Session {
    // Buzzcord sent a game more than 15 seconds ago and Discord still isn't showing one.
    var friendsMissGame: Bool { friendsMissGame(sharing: !sharedGames.isEmpty) }

    func friendsMissGame(sharing: Bool, now: Date = Date()) -> Bool {
        guard let broadcast, sharing, now.timeIntervalSince(lastPresencePush) >= 15 else { return false }
        return !broadcast.contains { $0.long("type") != 4 }
    }

    // The red line in the buddy list.
    var gameHiddenByDiscord: Bool { !sharedGames.isEmpty && (discordSharesGames == false || friendsMissGame) }

    // "all" is what others see of all your signed-in apps together; with one session Discord may leave it out.
    func applySessions(_ sessions: [JObj]) {
        guard let shown = sessions.first(where: { $0.str("session_id") == "all" }) ?? (sessions.count == 1 ? sessions[0] : nil) else { return }
        let was = broadcast.map(Session.activityNames)
        let now = shown.objs("activities")
        broadcast = now
        if was != Session.activityNames(now) { Log.write("presence \(me?.id ?? ""): Discord shows [\(Session.activityNames(now))]") }
        if let me { onPresence?(me.id) }
        changed()
    }

    static func activityNames(_ acts: [JObj]) -> String {
        acts.map { $0.long("type") == 4 ? "custom status" : $0.str("name") ?? "?" }.joined(separator: ", ")
    }

    // Turns on Discord's "Share your detected activities with others" for this account.
    func shareGamesOnDiscord() async throws {
        try await api.send("PATCH", "/users/@me/settings", ["show_current_game": true])
        discordSharesGames = true
        pushPresence()
    }

    static func hiddenGameText(discordSharesGames: Bool?) -> String {
        discordSharesGames == false
            ? "Discord's own \"Share your detected activities with others\" setting is off for this account, so Discord removes your game before friends see it.\n\nTurn it on now?"
            : "Buzzcord sent your game to Discord, but Discord isn't showing it to others.\n\n"
                + "The usual cause is the account's Activity Privacy setting (\"Share your detected activities with others\"). "
                + "Another Discord app signed in to this account (phone or the official app) can also take over what friends see.\n\n"
                + "Turn the sharing setting on now?"
    }

    func explainHiddenGame() {
        let alert = NSAlert()
        alert.messageText = "Friends can't see your game"
        alert.informativeText = Session.hiddenGameText(discordSharesGames: discordSharesGames)
        alert.addButton(withTitle: "Yes")
        alert.addButton(withTitle: "No")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            do { try await shareGamesOnDiscord() } catch {
                Log.write("show_current_game: \(error.localizedDescription)")
                showError("Discord didn't accept the change. Turn it on in the Discord app or website instead: User Settings > Activity Privacy > \"Share your detected activities with others\".")
            }
        }
    }
}
