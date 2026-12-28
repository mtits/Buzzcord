import AppKit
import ServiceManagement

// What the page can ask for, by the names ui/ uses. ModernTests reads those names out of the page
// and fails if one is missing here.
enum AppCall: String, CaseIterable {
    case ready, log, openUrl, set, `do`, pick, paste, drop, detach, close, unread, hangup, video, mute, deafen, volume
    case audio, setAudio, micTest, hotkey, setHotkey, setOrder, presence, links, games, answer, signIn   // ModernWindows.swift
    case current       // Mac only: the account on screen, which the menu bar works on
    case catchHotkey   // Mac only: Windows' page catches the keys itself
}

enum AccountCall: String, CaseIterable {
    case guild, find, readGuild, status, custom, shares, hiddenGame, mentions, alerts, clearAlerts, readUnread, pinServer, savedAll, signOut, order
    case person, about, picture, pictures, game, dm, add, accept, remove, block, unblock
    case watch     // Mac only: Tell Me When They Sign In
}

enum ChatCall: String, CaseIterable {
    case open, history, search, read, typing, send, buzz, edit, delete, react, members, pin, follow, closeDm, saved, call, videoCall
    case draft     // Mac only: unsent text, kept for the next start
}

enum ModernSetting: String, CaseIterable {
    case theme, startup, away, awayLocked, info, closed, tab
    case QuietWhileGaming, SignInAlerts, Sounds, AutoSaveDMs, AutoSaveGroups, AutoSaveAvatars, ArchiveChats, DetectGames, AutoUpdate
    case Banners, SendTyping, pause   // Mac only

    // On or off, saved under the same name as on Windows. The value is what an unset one means.
    @MainActor var toggle: Bool? {
        switch self {
        case .AutoSaveDMs: return AutoSaver.saveDms
        case .AutoSaveGroups: return AutoSaver.saveGroups
        case .ArchiveChats: return Archive.enabled
        case .DetectGames: return GameDetector.enabled
        case .AutoUpdate: return UpdateController.automatic
        case .QuietWhileGaming, .SignInAlerts, .Sounds, .AutoSaveAvatars, .Banners, .SendTyping: return Prefs.bool(rawValue, true)
        default: return nil
        }
    }
}

// What only the app can do.
enum Doing: String, CaseIterable {
    case classic, unread, update, log, saveFolder, exit
}

// What the page sent along. Numbers and true/false arrive as they are in JSON.
struct Args {
    let list: [Any]
    init(_ list: [Any]) { self.list = list }
    subscript(_ i: Int) -> String? {
        guard list.indices.contains(i) else { return nil }
        return list[i] as? String ?? (list[i] as? NSNumber)?.stringValue
    }
    func yes(_ i: Int) -> Bool { list.indices.contains(i) && (list[i] as? NSNumber)?.boolValue == true }
    func strs(_ i: Int) -> [String] { list.indices.contains(i) ? (list[i] as? [Any])?.compactMap { $0 as? String } ?? [] : [] }
}

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

extension ModernWindowController {
    func answer(_ fn: String, _ args: Args) async throws -> Any {
        if let f = AppCall(rawValue: fn) { return try await answer(f, args) }
        // Everything else is about one account.
        guard let seat = seats.first(where: { $0.session.tokenKey == args[0] }) else { throw Problem("That account isn't signed in anymore.") }
        if let f = AccountCall(rawValue: fn) { return try await answer(f, seat, args) }
        guard let c = seat.session.findChannel(args[1]) else { throw Problem("That chat isn't there anymore.") }
        guard let f = ChatCall(rawValue: fn) else { throw Problem("unknown function " + fn) }
        return try await answer(f, seat, c, args)
    }

    private func answer(_ fn: AppCall, _ args: Args) async throws -> Any {
        let call = VoiceManager.shared.current
        switch fn {
        case .ready: return begin()
        case .log: Log.write("modern page: " + (args[0] ?? "").prefix(400))
        case .openUrl: openWeb(args[0] ?? "")
        case .set: return try set(args[0] ?? "", args[1] ?? "")
        case .do:
            guard let what = Doing(rawValue: args[0] ?? "") else { throw Problem("unknown command " + (args[0] ?? "")) }
            DispatchQueue.main.async { self.do(what) }   // after this call: these can open windows that wait
        case .pick: return await attach(await pick() ?? [])
        case .paste: return await paste()
        case .drop: return await attach([])   // the window takes drops itself (ModernWeb)
        case .detach: attached.removeValue(forKey: args[0] ?? "")
        case .close: leaveChat()
        case .unread: return await unread()
        case .hangup: VoiceManager.shared.leave()
        case .video:
            switch args[0] {
            case "camera"?: CallWindow.toggle(call, screen: false)
            case "screen"?: CallWindow.toggle(call, screen: true)
            case "watch"?: CallWindow.open(call, args[1].map { .watch($0) })
            default: CallWindow.open(call)
            }
        case .mute: if let call { call.setMuted(!call.muted) }
        case .deafen: if let call { call.setDeafened(!call.deafened) }
        case .volume: if let id = args[0], let n = args[1].flatMap({ Int($0) }) { call?.setVolume(id, max(0, min(200, n))) }
        case .audio: return audio()
        case .setAudio: try setAudio(args[0] ?? "", args[1] ?? ""); return audio()
        case .micTest: if args.yes(0) { try await startMic() } else { stopMic() }
        case .hotkey: return hotkey()
        case .setHotkey: return setHotkey(args.yes(0) ? GlobalShortcut.saved : nil)
        case .catchHotkey: return await catchHotkey()
        case .setOrder:
            let order = args.list.indices.compactMap { args[$0] }.filter(GroupOrder.defaultOrder.contains)
            GroupOrder.save(order.isEmpty ? GroupOrder.defaultOrder : order)
            sendSettings()   // ahead of the answer: the page draws the new order when it gets that
        case .presence: return app?.richPresenceText() ?? ""
        case .links: return Self.links()
        case .games:
            await GameCatalog.shared.ensureLoaded()
            return GameCatalog.shared.search(args[0] ?? "", max: 40).map { ["id": $0.id, "name": $0.name] as JObj }
        case .answer: reply(args[0], args.yes(1))
        case .signIn:
            switch args[0] {
            case "qr"?: DispatchQueue.main.async { self.startQr() }   // after this call: the first-run notice waits for you
            case "token"?: try await signIn(args[1] ?? "")
            default: stopQr()
            }
        case .current: account = seats.first { $0.session.tokenKey == args[0] }?.account
        }
        return true
    }

    private func answer(_ fn: AccountCall, _ seat: Seat, _ args: Args) async throws -> Any {
        let s = seat.session, a = seat.account, id = args[1] ?? ""
        switch fn {
        case .guild:   // answers with the channel to show: the last one opened there, or the first
            seat.openGuild = args[1]
            sendState(seat)
            return s.guilds[id].flatMap { ModernModel.startChannel(s, $0) } ?? JNull
        case .order: app?.orderAccounts(args.list.indices.dropFirst().compactMap { args[$0] })   // args[0] is the account on screen, not part of the order
        case .find: return ModernModel.findChannels(s, String(id.drop { $0 == "#" }), seat.previews)
        case .readGuild: for c in s.guilds[id]?.channels.values.filter(\.isText) ?? [] { s.markRead(c) }
        case .status: s.setStatus(id)
        case .custom: s.setCustomStatus(id)
        case .shares: s.sharesGames = args.yes(1)
        case .hiddenGame: Task { await s.explainHiddenGame() }
        case .mentions:
            let page: [JObj]
            if let demo = AlertsWindowController.demoMentions {
                page = Array(demo.filter { args[1] == nil || Snowflake.compare($0.str("id"), id) < 0 }.prefix(25))
            } else {
                page = (try await s.api.get("/users/@me/mentions?limit=25&roles=true&everyone=true" + (args[1] == nil ? "" : "&before=" + id)) as? [Any] ?? []).compactMap { $0 as? JObj }
            }
            return ["list": ModernModel.mentions(s, page), "more": page.count == 25] as JObj
        case .alerts:
            let log = ModernModel.alerts(a.alerts.entries)
            a.alerts.markSeen()
            return log
        case .clearAlerts: a.alerts.clear()
        case .readUnread:
            if let c = s.findChannel(id), c.lastMessageId != nil { s.markRead(c) } else { s.markRead(channelId: id, upTo: Snowflake.now()) }
        case .pinServer: Favorites.setServerPinned(s, id, args.yes(2))
        case .savedAll: AutoSaver.reveal(AutoSaver.accountFolder(s))
        case .signOut: DispatchQueue.main.async { a.app?.removeAccount(a) }
        case .person:
            let app = s.presence(id).mainActivity?.str("application_id")
            return person(s, id, icon: app == nil ? nil : await GameBoard.info(app ?? "").iconUrl)
        case .about: return await about(s, id, args[2])
        case .picture:
            let u = s.user(id)
            guard let url = Picture.avatar(u) else { throw Problem("\(s.name(id)) hasn't set a profile picture.") }
            PictureWindowController.show(url: url, title: s.name(id) + " - Profile Picture", fileName: Picture.fileName(u, "profile picture", url: url))
        case .pictures: AutoSaver.reveal(SavedPictures.folder(s, s.user(id)))
        case .game: return await GameBoard.update(s, type: id, appId: args[2] ?? "", add: args.yes(3)) ?? JNull   // on or off one of my own game lists
        case .dm: return ModernModel.chat(s, try await s.openDm(id), seat.previews)
        case .add: try await s.sendFriendRequest(id)
        case .accept: try await s.addOrAcceptFriend(id, location: "Friends")
        case .remove: try await s.removeRelationship(id, location: "Friends")   // a friend, or a request either way
        case .block: try await s.block(id, location: "Friends")
        case .unblock: try await s.unblock(id, location: "Friends")
        case .watch: SignInWatch.set(s, id, args.yes(2))
        }
        return true
    }

    private func answer(_ fn: ChatCall, _ seat: Seat, _ c: Channel, _ args: Args) async throws -> Any {
        let s = seat.session, path = "/channels/" + c.id, mid = args[2] ?? ""
        switch fn {
        case .open:
            enterChat(seat, c)
            var info = ModernModel.chat(s, c, seat.previews)
            info["canSend"] = s.canSend(c)
            // Static ones only: sending animated emoji needs Nitro.
            info["emoji"] = (s.guild(of: c)?.emojis ?? []).filter { !$0.bool("animated") && $0.str("id") != nil }.map { ModernModel.obj(["id": $0.str("id"), "name": $0.str("name")]) }
            // The last message already read, for the "New messages" line.
            info["readTo"] = s.isUnread(c) ? s.readStates[c.id] ?? JNull : JNull
            info["draft"] = Drafts.get(s, c.id) ?? JNull
            return info
        case .history: return try await history(seat, c, mid, args[3] ?? "")
        case .search: return try await search(s, c, mid, everywhere: args.yes(3), offset: args[4].flatMap { Int($0) } ?? 0)
        case .read: s.markRead(c)
        case .typing:
            guard Prefs.bool("SendTyping", true), Date().timeIntervalSince(lastTyping) >= 8 else { return true }
            lastTyping = Date()
            try await s.api.post(path + "/typing", nil)
        case .send: try await send(s, c, mid, args[3], args.strs(4))
        case .buzz: try await s.api.sendMessage(c.id, ChatWindowController.buzzText, replyTo: nil, attachments: [])
        case .edit: try await s.api.patch(path + "/messages/" + mid, ["content": args[3] ?? ""])
        case .delete: try await s.api.delete(path + "/messages/" + mid)
        case .react:
            let key = args[3] ?? "", to = path + "/messages/\(mid)/reactions/\(key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key)/@me?location=Message"
            if args.yes(4) { try await s.api.put(to + "&type=0", nil) } else { try await s.api.delete(to + "&burst=false") }
        case .members: return ModernModel.members(s, c) ?? JNull
        case .pin: Favorites.setPinned(s, c.id, args.yes(2))
        case .follow: Favorites.setFollowed(s, c.id, args.yes(2))
        case .closeDm: if c.isDm && !Favorites.isPinned(s, c.id) { try await s.closeDm(c) }
        case .saved: AutoSaver.reveal(AutoSaver.folder(s, c))
        case .call: VoiceManager.shared.join(seat.account, c)
        case .videoCall:
            cameraFor = (s, c.id, Date().addingTimeInterval(60))
            if VoiceManager.shared.isIn(s, c.id) { startCamera() } else { VoiceManager.shared.join(seat.account, c) }
        case .draft: Drafts.set(s, c.id, args[2] ?? "")
        }
        return true
    }

    // MARK: - settings

    var settings: JObj {
        let root = AutoSaver.root
        var o = ModernModel.obj([
            "theme": ThemeChoice.current, "startup": startsAtLogin, "away": AutoAway.minutes, "awayChoices": [0, 5, 10, 15, 30], "awayLocked": AutoAway.whenLocked,
            // Names, not the path: the page never gets one.
            "saveFolder": root.lastPathComponent + ", in " + FileManager.default.displayName(atPath: root.deletingLastPathComponent().path),
            "closed": Prefs.string("Modern.Closed") ?? "Offline", "tab": Prefs.string("Modern.Tab") ?? "All", "info": Prefs.bool("ShowMembers", true), "version": Updater.current.description,
            "paused": Notifier.pausedUntil().map { Notifier.pauseLabel($0) },
            "order": GroupOrder.current.map { ["id": $0, "name": GroupOrder.label($0)] },
        ])
        for k in ModernSetting.allCases { if let on = k.toggle { o[k.rawValue] = on } }
        return o
    }

    func set(_ key: String, _ value: String) throws -> JObj {
        guard let k = ModernSetting(rawValue: key) else { throw Problem("unknown setting " + key) }
        let on = value == "1"
        switch k {
        case .theme: if ThemeChoice.choices.contains(where: { $0.key == value }) { ThemeChoice.set(value) }
        case .startup:
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            startsAtLogin = SMAppService.mainApp.status == .enabled
        case .away: Prefs.set("AutoAwayMinutes", Int(value) ?? 10); AutoAway.shared.check()
        case .awayLocked: Prefs.set("AwayWhenLocked", on); AutoAway.shared.check()
        case .info: Prefs.set("ShowMembers", on)
        case .closed: Prefs.set("Modern.Closed", value)
        case .tab: Prefs.set("Modern.Tab", value)
        case .pause:
            let minutes = Int(value) ?? 0
            Notifier.shared.pause(until: minutes == 0 ? nil : minutes < 0 ? Notifier.nextMorning() : Date().addingTimeInterval(Double(minutes) * 60))
        case .DetectGames: Prefs.set(key, on); Playing.apply()
        case .QuietWhileGaming: Prefs.set(key, on); GameDetector.shared.start()
        case .SignInAlerts, .Sounds, .AutoSaveDMs, .AutoSaveGroups, .AutoSaveAvatars, .ArchiveChats, .AutoUpdate, .Banners, .SendTyping: Prefs.set(key, on)
        }
        return settings
    }

    private func `do`(_ what: Doing) {
        guard let app else { return }
        switch what {
        case .classic: app.setLayout(modern: false)
        case .unread: showInbox(nil, "unread")
        case .update: UpdateController.shared.check(manual: true)
        case .log: app.openLogFolder(nil)
        case .saveFolder: app.changeSaveFolder(nil)
        case .exit: NSApp.terminate(nil)
        }
    }

    // MARK: - asking Discord

    private func person(_ s: Session, _ id: String, icon: String?) -> JObj {
        var o = ModernModel.person(s, id)
        o["id"] = id
        o["relation"] = s.relationships[id] ?? 0
        o["me"] = id == s.me?.id
        o["activity"] = ModernModel.activity(s, id, icon: icon) ?? JNull
        o["app"] = s.presence(id).mainActivity?.str("application_id") ?? JNull
        let f = DateFormatter()
        f.dateFormat = "MMMM d, yyyy"
        o["since"] = f.string(from: Snowflake.time(id))
        return o
    }

    // The rest of a profile. Discord may refuse it; the panel then says why under what it already shows.
    private func about(_ s: Session, _ id: String, _ guildId: String?) async -> JObj {
        do {
            let demo = ProfileWindowController.demoProfiles[id]
            let p: JObj
            if let demo { p = demo } else {
                let path = "/users/\(id)/profile?with_mutual_guilds=true&with_mutual_friends=true" + (guildId.map { "&guild_id=" + $0 } ?? "")
                guard let got = try await s.api.get(path) as? JObj else { return ["problem": "Discord sent an empty profile."] }
                p = got
            }
            if let u = p.obj("user"), u.str("id") == id { s.rememberUser(u) }
            if SavedPictures.enabled && demo == nil && Api.stub == nil {
                Task { _ = await SavedPictures.save(s, s.user(id), profile: p, guildId: guildId) }   // logs its own failures
            }
            await GameBoard.fetchAll(GameBoard.uniqueIds(p.arr("widgets")))
            return ModernModel.about(s, p, id, guildId)
        } catch {
            Log.write("modern about: \(error.localizedDescription)")
            return ["problem": (error as? ApiError)?.status == 403 ? "Discord only shares full profiles of friends and people in your servers." : error.localizedDescription]
        }
    }

    // Every unread chat on every account, with its newest messages.
    private func unread() async -> [JObj] {
        let rows = seats.flatMap { seat in seat.session.unreadEntries.map { (seat.session, $0.channelId, $0.count) } }.prefix(40)
        let loading = rows.map { s, id, n in Task { ModernModel.unreadRow(s, id, n, await UnreadDetail.load(s, id, n)) } }
        var out: [JObj] = []
        for t in loading { out.append(await t.value) }
        return out
    }

    // where: "" for the newest, or "before", "after", "around" a message.
    private func history(_ seat: Seat, _ c: Channel, _ where_: String, _ id: String) async throws -> JObj {
        let s = seat.session
        let raw = try await s.api.get("/channels/\(c.id)/messages?limit=50" + (where_.isEmpty ? "" : "&\(where_)=\(id)")) as? [Any] ?? []
        let list = raw.compactMap { $0 as? JObj }.sorted { Snowflake.compare($0.str("id"), $1.str("id")) < 0 }
        let shown = list.map { m -> JObj in
            var m = m
            if m.str("channel_id") == nil { m["channel_id"] = c.id }
            AutoSaver.consider(s, m)
            if where_.isEmpty { Archive.consider(s, m) }
            if seat === openSeat && c === openChannel, let mid = m.str("id") { open[mid] = m }
            return ModernModel.message(s, m)
        }
        return ["messages": shown, "full": raw.count >= 50]
    }

    private func search(_ s: Session, _ c: Channel, _ text: String, everywhere: Bool, offset: Int) async throws -> JObj {
        let q = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let path = (c.guildId.map { "/guilds/" + $0 } ?? "/channels/" + c.id) + "/messages/search?content=" + q
            + (c.guildId != nil && !everywhere ? "&channel_id=" + c.id : "") + (offset > 0 ? "&offset=\(offset)" : "")
        let r = try await s.api.get(path) as? JObj
        guard let r, let groups = r.arr("messages") else { throw Problem("Discord is still indexing this chat. Try again in a few seconds.") }
        let hits = groups.compactMap { g -> JObj? in
            let near = (g as? [Any] ?? []).compactMap { $0 as? JObj }
            guard let hit = near.first(where: { $0.bool("hit") }) ?? near.first else { return nil }
            let at = s.findChannel(hit.str("channel_id"))
            var v = ModernModel.message(s, hit)
            v["plain"] = ModernModel.plain(s, hit)
            v["where"] = at.flatMap { $0 === c ? nil : "#" + ($0.name ?? "") } ?? JNull
            return v
        }
        return ["hits": hits, "total": r.long("total_results"), "next": offset + groups.count]
    }

    private func send(_ s: Session, _ c: Channel, _ text: String, _ replyTo: String?, _ ids: [String]) async throws {
        var text = text
        while text.last?.isWhitespace == true { text.removeLast() }
        let urls = ids.compactMap { attached[$0] }
        guard !text.isEmpty || !urls.isEmpty else { return }
        // Checked again: a file may have changed since it was attached.
        let files = Uploads.candidates(urls), ctx = s.uploadContext(c)
        if let gone = urls.first(where: { u in !files.contains { $0.url == u } }) { throw Problem("\(gone.lastPathComponent) isn't there any more, so nothing was sent.") }
        let notes = Uploads.check(existing: 0, files.map(\.file), ctx).notes
        if !notes.isEmpty { throw Problem(notes.joined(separator: "\n")) }

        let total = files.reduce(0) { $0 + Double($1.file.size) }
        var uploaded: [JObj] = [], done = 0.0, last = -1
        do {
            for (i, f) in files.enumerated() {
                let before = done, size = Double(f.file.size)
                uploaded.append(try await s.api.uploadFile(c.id, f.url, index: i) { [weak self] p in
                    Task { @MainActor in
                        let percent = total > 0 ? Int((before + p * size) * 100 / total) : 100
                        guard percent > last else { return }
                        last = percent
                        self?.event("upload", percent)
                    }
                })
                done += size
            }
            try await s.api.sendMessage(c.id, text, replyTo: replyTo.flatMap { $0.isEmpty ? nil : $0 }, attachments: uploaded)
        } catch let e as ApiError where e.isTooLarge {
            Log.write("upload refused as too big in \(c.id)")
            throw Problem(Uploads.refused(ctx))
        }
        for id in ids { attached.removeValue(forKey: id) }
    }
}
