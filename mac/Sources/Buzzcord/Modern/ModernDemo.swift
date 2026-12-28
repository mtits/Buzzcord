import AppKit
import WebKit

//   Buzzcord --demo --modern            the modern layout with made-up accounts; nothing leaves the Mac
//   --demo --modern --dark / --light    in that theme, without saving it
//   --demo --modern --pictures <dir>    saves the chat, a server, the inbox and the settings there, light and dark, and quits
// The page and everything behind it is the real thing; only Discord is stood in for (Api.stub).
@MainActor
enum ModernDemo {
    static let me = "552000000000000100", second = "552000000000000101"
    static let mia = "552000000000000200", otto = "552000000000000201", juno = "552000000000000202", pia = "552000000000000203", wren = "552000000000000204", theo = "552000000000000205", kit = "552000000000000206"
    static let dm = "500", group = "501", server = "900", general = "911"

    private static let people: [(id: String, name: String, color: String)] = [
        (me, "Robin", "#6a45d1"), (second, "Robin at work", "#7a8f2c"), (mia, "Mia", "#2a9d8f"), (otto, "Otto", "#e07a3f"), (juno, "Juno", "#4287d6"),
        (pia, "Pia", "#c9527f"), (wren, "Wren", "#b5652b"), (theo, "Theo", "#5b8c5a"), (kit, "Kit", "#8c5bd6")]
    private static let started = Date()
    private static var history: [String: [JObj]] = [:]   // by channel, oldest first

    static func ago(_ minutes: Double) -> String {
        String((Int64((started.timeIntervalSince1970 - minutes * 60) * 1000) - 1_420_070_400_000) << 22)
    }

    private static func svg(_ body: String, _ w: Int, _ h: Int) -> String {
        "data:image/svg+xml;base64," + Data("<svg xmlns='http://www.w3.org/2000/svg' width='\(w)' height='\(h)' viewBox='0 0 \(w) \(h)'>\(body)</svg>".utf8).base64EncodedString()
    }

    private static func face(_ color: String) -> String {
        svg("<rect width='128' height='128' fill='\(color)'/><circle cx='64' cy='64' r='42' fill='#ffd84a'/><g fill='#3a2508'><ellipse cx='50' cy='54' rx='5' ry='8'/><ellipse cx='78' cy='54' rx='5' ry='8'/></g><path d='M42 72q22 22 44 0' fill='none' stroke='#3a2508' stroke-width='6' stroke-linecap='round'/>", 128, 128)
    }

    private static let sunset = svg("<defs><linearGradient id='g' x2='0' y2='1'><stop stop-color='#4b2f8f'/><stop offset='.6' stop-color='#d9688f'/><stop offset='1' stop-color='#f2a07b'/></linearGradient></defs><rect width='840' height='480' fill='url(#g)'/><circle cx='570' cy='270' r='50' fill='#ffe7a8'/><path d='M0 330Q160 220 300 290T560 250 840 240V480H0z' fill='#8a4b94'/><path d='M0 380Q200 280 420 360T840 340V480H0z' fill='#56307a'/><path d='M0 430Q260 370 520 420T840 400V480H0z' fill='#2c1b4d'/>", 840, 480)

    private static func user(_ id: String) -> JObj {
        let name = people.first { $0.id == id }?.name ?? "Someone"
        return ["id": id, "username": name.lowercased().replacingOccurrences(of: " ", with: "."), "global_name": name, "avatar": JNull, "discriminator": "0"]
    }

    private static func say(_ channel: String, _ by: String, _ minutes: Double, _ text: String, _ more: JObj = [:]) {
        let m: JObj = ["id": ago(minutes), "channel_id": channel, "type": 0, "content": text, "author": user(by)]
        history[channel, default: []].append(m.merging(more) { $1 })
    }

    private static func picture(_ reactions: [JObj]) -> JObj {
        // A .gif is shown as it is, so the drawing needn't come from Discord's resizer.
        ["attachments": [["id": "1", "filename": "sunset.gif", "content_type": "image/gif", "url": "https://example.com/sunset.gif", "proxy_url": sunset, "width": 840, "height": 480, "size": 1_250_000]], "reactions": reactions]
    }

    // Two accounts in the app's modern window, and what "Discord" knows about their chats.
    static func fill(_ app: AppDelegate) {
        for p in people { User.demoAvatars[p.id] = face(p.color) }
        history = [:]
        say(dm, mia, 75, "hey are you on later?")
        say(dm, me, 72, "yeah after dinner **for sure** 😎")
        say(dm, mia, 41, "sunset from the ridge today", picture([["emoji": ["name": "🔥"], "count": 2, "me": true]]))
        say(dm, me, 37, "take me next time!", ["type": 19, "referenced_message": ["id": ago(41), "author": user(mia), "content": "sunset from the ridge today"]])
        say(dm, mia, 4, "bring the map, we’re 2 stops from the harbor 🔥🔥")
        say(group, otto, 90, "boat leaves at nine")
        say(group, kit, 80, "says who")
        say(group, juno, 21, "five of us tonight?")
        say(general, otto, 65, "who’s in tonight?")
        say(general, mia, 62, "me! after dinner")
        say(general, me, 59, "same, **saving you all a slot** 😎")
        say(general, juno, 45, "sunset from the ridge today", picture([["emoji": ["name": "🔥"], "count": 3, "me": true], ["emoji": ["name": "😂"], "count": 1, "me": false]]))
        say(general, otto, 13, "<@\(me)> look at this", ["mentions": [user(me)]])
        Api.stub = answer

        let now = Int64(started.timeIntervalSince1970 * 1000)
        func playing(_ minutes: Int64) -> [JObj] {
            [["type": 0, "name": "Star Courier", "details": "Night run", "state": "In a convoy", "party": ["size": [2, 5]], "timestamps": ["start": now - minutes * 60_000 - 39_000]]]
        }
        let a = AccountController(token: "demo-robin.made.up", app: app, index: 0)
        app.accounts.append(a)
        a.session.inject("READY", [
            "user": user(me).merging(["premium_type": 0]) { $1 },
            "users": [mia, otto, juno, pia, wren, theo, kit].map(user),
            "relationships": [mia, otto, juno, pia, wren].map { ["id": $0, "type": 1] } + [["id": theo, "type": 3], ["id": kit, "type": 2]],
            "private_channels": [
                ["id": dm, "type": 1, "recipient_ids": [mia], "last_message_id": ago(4)],
                ["id": "502", "type": 1, "recipient_ids": [otto], "last_message_id": ago(142)],
                ["id": "503", "type": 1, "recipient_ids": [pia], "last_message_id": ago(2900)],
                ["id": "504", "type": 1, "recipient_ids": [wren], "last_message_id": ago(7400)],
                ["id": group, "type": 3, "name": "Boat trip", "recipient_ids": [mia, otto, juno, kit], "last_message_id": ago(21)],
            ],
            "guilds": [
                ["id": server, "properties": ["name": "Harbor Club", "icon": JNull, "owner_id": otto], "premium_tier": 0,
                 "roles": [["id": server, "name": "@everyone", "permissions": "1071698660929", "position": 0], ["id": "901", "name": "Mods", "permissions": "0", "position": 1, "color": 15_277_667]],
                 "channels": [
                    ["id": "909", "type": 0, "name": "rules", "position": 0, "last_message_id": ago(90_000)],
                    ["id": "910", "type": 4, "name": "Text channels", "position": 0],
                    ["id": general, "type": 0, "name": "general", "parent_id": "910", "position": 0, "last_message_id": ago(13), "topic": "Anything about the harbor"],
                    ["id": "912", "type": 0, "name": "clips", "parent_id": "910", "position": 1, "last_message_id": ago(30)],
                    ["id": "913", "type": 0, "name": "looking-for-crew", "parent_id": "910", "position": 2, "last_message_id": ago(50)],
                    ["id": "920", "type": 4, "name": "Voice", "position": 1],
                    ["id": "914", "type": 2, "name": "Lounge", "parent_id": "920", "position": 0],
                    ["id": "915", "type": 2, "name": "Quiet room", "parent_id": "920", "position": 1],
                 ],
                 "voice_states": [["user_id": mia, "channel_id": "914", "session_id": "a", "self_stream": true], ["user_id": otto, "channel_id": "914", "session_id": "b", "self_mute": true]]] as JObj,
                ["id": "930", "properties": ["name": "Map Makers", "icon": JNull, "owner_id": pia], "roles": [["id": "930", "permissions": "1071698660929", "position": 0]],
                 "channels": [["id": "931", "type": 0, "name": "sketches", "position": 0, "last_message_id": ago(400)]]] as JObj,
            ],
            "merged_members": [[["user_id": me, "roles": ["901"]]], [["user_id": me, "roles": [String]()]]],
            "read_state": ["entries": [["id": dm, "last_message_id": ago(37)], ["id": group, "last_message_id": ago(80)], ["id": "502", "last_message_id": ago(142)],
                                       ["id": "503", "last_message_id": ago(2900)], ["id": "504", "last_message_id": ago(7400)], ["id": "909", "last_message_id": ago(90_000)],
                                       ["id": general, "last_message_id": ago(45), "mention_count": 1], ["id": "912", "last_message_id": ago(500)], ["id": "931", "last_message_id": ago(400)]]],
            "user_guild_settings": ["entries": [["guild_id": server, "muted": false, "message_notifications": 1, "channel_overrides": [["channel_id": "913", "muted": true]]]]],
            "presences": [
                ["user": ["id": mia], "status": "online", "activities": playing(12)],
                ["user": ["id": juno], "status": "online", "activities": playing(40)],
                ["user": ["id": otto], "status": "idle", "activities": [["type": 4, "name": "Custom Status", "state": "brb eating"]]],
                ["user": ["id": pia], "status": "dnd", "activities": [["type": 2, "name": "Spotify", "details": "Low Tide", "state": "The Made Ups"]]],
            ],
            "user_settings": ["status": "online", "custom_status": ["text": "out by the water"]],
        ] as JObj)
        a.session.noteLastSeen(wren, at: started.addingTimeInterval(-7800))
        a.session.connectionState = "Connected"
        a.session.gateway.forTest = { _ in }

        let b = AccountController(token: "demo-work.made.up", app: app, index: 1)
        app.accounts.append(b)
        b.session.inject("READY", ["user": user(second), "user_settings": ["status": "dnd"]])
        b.session.gateway.forTest = { _ in }

        Favorites.setPinned(a.session, general, true)
        Favorites.setServerPinned(a.session, server, true)
        Favorites.setFollowed(a.session, general, true)
        SignInWatch.set(a.session, wren, true)
        a.alerts.clear()
        a.alerts.record(AlertEntry(time: started.addingTimeInterval(-9000), kind: .signIn, title: "Pia", text: "signed in.", user: pia))
        a.alerts.markSeen()
        a.alerts.record(AlertEntry(time: started.addingTimeInterval(-3000), kind: .friendRequest, title: "Friend request", text: "Theo wants to be your friend.", user: theo))
        a.alerts.record(AlertEntry(time: started.addingTimeInterval(-780), kind: .mention, title: "Otto in #general (Harbor Club)", text: "@Robin look at this", channel: general))
        a.alerts.record(AlertEntry(time: started.addingTimeInterval(-240), kind: .message, title: "Mia", text: "bring the map, we’re 2 stops from the harbor 🔥🔥", channel: dm))
    }

    // The member list a real server sends once a channel is open.
    static func sendMembers(_ s: Session) {
        func member(_ id: String, _ roles: [String] = []) -> JObj { ["member": ["user": user(id), "roles": roles]] }
        s.inject("GUILD_MEMBER_LIST_UPDATE", ["guild_id": server, "id": "everyone", "member_count": 40, "online_count": 3, "ops": [["op": "SYNC", "range": [0, 99], "items": [
            ["group": ["id": "901", "count": 1]], member(otto, ["901"]), ["group": ["id": "online", "count": 2]], member(mia), member(juno), ["group": ["id": "offline", "count": 1]], member(wren)]]]])
    }

    // Discord, as far as the page asks for it. What you send comes back as the message it would be.
    private static func answer(_ method: String, _ path: String, _ body: Any?) throws -> Any? {
        guard let parts = URLComponents(string: path) else { return nil }
        let q = Dictionary((parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { $1 }
        let way = parts.path.split(separator: "/").map(String.init), a = (NSApp.delegate as? AppDelegate)?.accounts.first ?? sessions.first
        if way.starts(with: ["users", "@me", "mentions"]) { return Array((history[general] ?? []).filter { !$0.objs("mentions").isEmpty }.reversed()) }
        if way.count == 3, way[0] == "users", way[2] == "profile" { return profile(way[1], q["guild_id"]) }
        guard way.count >= 3, way[0] == "channels" || way[0] == "guilds" else { return nil }
        let id = way[1]
        if way[2] == "messages", way.last == "search" {
            let hits = (way[0] == "guilds" ? history[general] : history[id])?.filter { ($0.str("content") ?? "").localizedCaseInsensitiveContains(q["content"] ?? "") } ?? []
            return ["messages": hits.reversed().map { [$0] }, "total_results": hits.count] as JObj
        }
        guard way[2] == "messages" else { return nil }
        switch (method, way.count) {
        case ("GET", 3):
            var list = history[id] ?? []
            if let b = q["before"] { list = list.filter { Snowflake.compare($0.str("id"), b) < 0 } }
            if let f = q["after"] { list = list.filter { Snowflake.compare($0.str("id"), f) > 0 } }
            return Array(list.suffix(Int(q["limit"] ?? "") ?? 50).reversed())
        case ("POST", 3):
            guard let o = body as? JObj else { return nil }
            var m: JObj = ["id": Snowflake.now(), "channel_id": id, "type": 0, "content": o.str("content") ?? "", "author": user(me)]
            if let r = o.obj("message_reference")?.str("message_id"), let to = history[id]?.first(where: { $0.str("id") == r }) { m["type"] = 19; m["referenced_message"] = to }
            m["attachments"] = o.objs("attachments").map { ["id": $0.str("id") ?? "", "filename": $0.str("filename") ?? "", "url": "https://example.com/file", "size": 2048] as JObj }
            history[id, default: []].append(m)
            DispatchQueue.main.async { a?.session.inject("MESSAGE_CREATE", m) }
            return m
        case ("PATCH", 4):
            guard let i = history[id]?.firstIndex(where: { $0.str("id") == way[3] }), let text = (body as? JObj)?.str("content") else { return nil }
            history[id]?[i]["content"] = text
            DispatchQueue.main.async { a?.session.inject("MESSAGE_UPDATE", ["id": way[3], "channel_id": id, "content": text, "edited_timestamp": "now"]) }
        case ("DELETE", 4):
            history[id]?.removeAll { $0.str("id") == way[3] }
            DispatchQueue.main.async { a?.session.inject("MESSAGE_DELETE", ["id": way[3], "channel_id": id]) }
        default: break
        }
        return nil
    }

    private static func profile(_ id: String, _ guild: String?) -> JObj {
        for (g, name) in [("701", "Star Courier"), ("702", "Tide Pools"), ("703", "Lantern Keep")] { GameBoard.remember(.init(id: g, name: name)) }
        var o: JObj = ["user": user(id).merging(["accent_color": 0x2A9D8F]) { $1 },
                       "user_profile": ["bio": "Sails on weekends. **Always** up for a night run ⛵", "pronouns": "they/them"],
                       "widgets": [["data": ["type": "favorite_games", "games": [["game_id": "701", "comment": "Best with friends", "tags": ["team_player"]]]]],
                                   ["data": ["type": "played_games", "games": [["game_id": "702"], ["game_id": "703"]]]]] as [Any],
                       "mutual_guilds": [["id": server, "nick": "Captain"]], "mutual_friends": [user(otto), user(juno)],
                       "connected_accounts": [["type": "github", "name": "made-up", "id": "1", "verified": true], ["type": "spotify", "name": "Made Up"]]]
        if guild != nil { o["guild_member"] = ["nick": "Captain", "joined_at": "2024-03-05T10:20:30.123000+00:00"] }
        return o
    }

    static var sessions: [AccountController] = []   // the tests' accounts, which have no app delegate

    // MARK: - on screen

    static func run(_ app: AppDelegate) {
        let args = CommandLine.arguments
        for k in ["AutoSaveDMs", "AutoSaveGroups"] { Prefs.set(k, false) }   // the pictures are drawings, there's nothing to download
        if args.contains("--dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if args.contains("--light") { NSApp.appearance = NSAppearance(named: .aqua) }
        let m = app.startModern(keepsData: false)
        fill(app)
        // Shown without coming to the front: the demo runs beside whatever you're doing.
        m.window?.orderFrontRegardless()
        m.look()
        if let i = args.firstIndex(of: "--pictures"), i + 1 < args.count {
            Task { await pictures(app, m, URL(fileURLWithPath: args[i + 1], isDirectory: true)); NSApp.terminate(nil) }
        } else { m.ask("open", ["key": m.seats[0].session.tokenKey, "channel": dm]) }
    }

    private static func pictures(_ app: AppDelegate, _ m: ModernWindowController, _ dir: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        m.window?.setContentSize(NSSize(width: 1240, height: 780))
        let s = m.seats[0].session
        func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
        func run(_ js: String) async { _ = try? await m.web.evaluateJavaScript(js + ";0") }
        while !m.pageReady { await wait(0.1) }
        for (theme, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: look)
            await wait(0.2)
            if let icon = NSApp.applicationIconImage?.tiffRepresentation { try? icon.write(to: dir.appendingPathComponent("icon-\(theme).tiff")) }
            func save(_ name: String) async {
                await wait(1.2)
                let c = WKSnapshotConfiguration()
                c.afterScreenUpdates = true
                guard let img = try? await m.web.takeSnapshot(configuration: c), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { print("no picture for \(name)"); return }
                try? png.write(to: dir.appendingPathComponent("\(name)-\(theme).png"))
            }
            m.event("open", ["key": s.tokenKey, "channel": dm])
            await save("chat")
            await run("openServer(acc(), '\(server)')")
            m.event("open", ["key": s.tokenKey, "channel": general])
            await wait(0.5)
            sendMembers(s)   // one for each channel opened: opening the server opened one too
            sendMembers(s)
            await save("server")
            if let c = s.findChannel("914"), let call = ModernModel.call(VoiceCall(session: s, channel: c)) {   // made, never joined
                m.event("call", call.merging(["state": "Connected", "connected": true, "ping": 38, "code": "20417 88350 61924"]) { $1 })
                await save("call")
                m.event("call", JNull)
            }
            await run("leaveServer(acc())")
            for (name, tab) in [("inbox-unread", "unread"), ("inbox-mentions", "mentions"), ("inbox-alerts", "alerts")] {
                m.event("inbox", ["key": s.tokenKey, "tab": tab])
                await save(name)
                await run("document.querySelectorAll('.layer').forEach(l => l.close ? l.close() : l.remove())")
            }
            await run("showPerson(acc(), '\(mia)')")
            await save("profile")
            await run("showPerson(acc(), acc().me)")
            await save("my-games")
            await run("hideInfo()")
            for (name, open) in [("shortcut", "hotkeyDialog()"), ("arrange", "arrangeDialog()"), ("presence", "presenceDialog()"), ("donate", "donateDialog()"), ("blocked", "blockedDialog(acc())"),
                                 ("question", "emit('ask', { id: 'demo', title: 'Buzzcord 9.9 is ready to install', text: 'Restart now to update? Otherwise it installs the next time Buzzcord starts.', yes: 'Restart to update', no: 'Later' })")] {
                await run(open)
                await save(name)
                await run("document.querySelectorAll('.layer').forEach(l => l.close ? l.close() : l.remove())")
            }
            // The ringing call is a window of its own. Quietly, and gone again at once.
            if let c = s.findChannel(dm) {
                let sounds = Prefs.d.object(forKey: "Sounds")
                Prefs.set("Sounds", false)
                IncomingCallWindowController.show(m.seats[0].account, c)
                await wait(0.8)
                if let v = NSApp.windows.first(where: { $0.title == "Incoming call" && $0.isVisible })?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("ringing-\(theme).png"))
                }
                IncomingCallWindowController.dismiss(m.seats[0].account, dm)
                Prefs.set("Sounds", sounds)
            }
            m.event("accounts", [String]())
            await save("no-account")
            m.sendAccounts()
            for seat in m.seats { seat.sent = ""; m.sendState(seat) }
            for tab in ["Look", "Notifications", "Saving", "General", "About"] {
                await run("settingsDialog(); [...document.querySelectorAll('.layer .tab')].find(b => b.textContent === '\(tab)').click()")
                await save("settings-" + tab.lowercased())
                await run("document.querySelectorAll('.layer').forEach(l => l.close ? l.close() : l.remove())")
            }
        }
    }
}
