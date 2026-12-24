import Foundation

// What the modern layout's page (ui/) shows, as plain JSON built from a Session. The page never
// sees the token or raw Discord data: names, permissions and picture addresses are settled here.
// Key for key the same as src/Modern/ModernModel.cs, because Windows runs the same page.
@MainActor
enum ModernModel {
    // A JSON object; nil is written as null.
    static func obj(_ pairs: KeyValuePairs<String, Any?>) -> JObj {
        var o = JObj(minimumCapacity: pairs.count)
        for (k, v) in pairs { o[k] = v ?? JNull }
        return o
    }

    // One account's whole left side. previews: last message text by channel id, for the chats
    // seen since start. openGuild: the server whose channels are listed (the others only send
    // their totals, so big accounts stay light).
    static func account(_ s: Session, alerts: Int, previews: [String: String], openGuild: String?) -> JObj {
        var o = obj(["key": s.tokenKey, "ready": s.isReady, "conn": s.connectionState, "connected": s.gateway.connected])
        guard s.isReady, let me = s.me else { o["ready"] = false; return o }

        var ids: Set<String> = [me.id]
        let game = s.sharesGames ? Playing.activities.first : nil
        o["me"] = me.id
        o["status"] = s.status
        o["shown"] = s.shownStatus
        o["custom"] = s.customStatusText ?? ""
        o["shares"] = s.sharesGames
        o["game"] = Presence.describe(game) ?? JNull
        // MERGE: game != nil && (s.discordSharesGames == false || s.friendsMissGame)
        o["gameHidden"] = false
        o["unread"] = s.badgeCount
        o["alerts"] = alerts
        o["watched"] = SignInWatch.list(s)

        for (type, name) in [1: "friends", 2: "blocked", 3: "incoming", 4: "outgoing"] {
            let list = s.relationships.filter { $0.value == type }.keys.sorted()
            o[name] = list
            ids.formUnion(list)
        }

        var chats: [JObj] = []
        var listed: Set<String> = []
        for c in s.privateChannels.values.sorted(by: { Snowflake.compare($0.id, $1.id) < 0 }) {
            chats.append(chat(s, c, previews))
            listed.insert(c.id)
            ids.formUnion(c.recipientIds)
        }
        var pins: [String] = []
        for id in Favorites.pinned(s) {
            if Favorites.pinnedServer(s, id) != nil { pins.append(id) }
            guard let c = s.findChannel(id) else { continue }
            pins.append(id)
            if listed.insert(id).inserted { chats.append(chat(s, c, previews)) }
        }
        for (id, count) in s.mentions.sorted(by: { $0.key < $1.key }) where count > 0 {
            if let c = s.findChannel(id), listed.insert(id).inserted { chats.append(chat(s, c, previews)) }
        }
        o["chats"] = chats
        o["pins"] = pins

        var guilds: [JObj] = []
        for gid in s.guildOrder {
            guard let g = s.guilds[gid] else { continue }
            var unread = 0, mentions = 0
            for c in g.channels.values where c.isText {
                mentions += s.mentionCount(c.id)
                if s.isUnread(c) && g.canView(c, me: me.id) { unread += 1 }
            }
            guilds.append(obj(["id": g.id, "name": g.name, "icon": g.iconUrl(128), "muted": s.isGuildMuted(g.id), "unread": unread, "mentions": mentions,
                               "pinned": Favorites.isServerPinned(s, g.id)]))
            if gid == openGuild { o["guild"] = obj(["id": g.id, "groups": channels(s, g, me.id, previews, &ids)]) }
        }
        o["guilds"] = guilds

        var people = JObj()
        for id in ids { people[id] = person(s, id) }
        o["people"] = people
        return o
    }

    static func person(_ s: Session, _ id: String) -> JObj {
        let u = s.user(id), p = s.presence(id)
        var line = p.summary
        // Friends only: Discord doesn't say when anyone else was here.
        if (line ?? "").isEmpty, p.status == "offline", s.relationships[id] == 1 { line = s.lastSeenDate(id).map { LastSeen.describe($0) } }
        return obj(["name": s.name(id), "user": u.username, "pic": u.avatarUrl(128), "status": p.status, "line": line,
                    "active": p.mainActivity != nil, "game": p.playingGame, "bot": u.bot])
    }

    static func chat(_ s: Session, _ c: Channel, _ previews: [String: String]) -> JObj {
        let icon = c.icon ?? ""
        return obj(["id": c.id, "kind": c.isDm ? "dm" : c.isGroup ? "group" : c.isVoice ? "voice" : "channel",
                    "name": c.isPrivate ? s.title(c) : c.name, "user": c.isDm ? c.recipientIds.first : nil,
                    "users": c.isGroup ? c.recipientIds : nil,
                    "icon": c.isGroup && !icon.isEmpty ? "https://cdn.discordapp.com/channel-icons/\(c.id)/\(icon).png?size=128" : nil,
                    "guild": c.guildId, "guildName": s.guild(of: c)?.name, "topic": c.topic, "last": c.lastMessageId,
                    "unread": s.isUnread(c), "request": c.isRequest, "mentions": s.mentionCount(c.id), "muted": s.isMuted(c),
                    "pinned": Favorites.isPinned(s, c.id), "followed": !c.isDm && Favorites.isFollowed(s, c.id), "preview": previews[c.id]])
    }

    // The server's channels you can see, by category, with who's in each voice channel.
    private static func channels(_ s: Session, _ g: Guild, _ me: String, _ previews: [String: String], _ ids: inout Set<String>) -> [JObj] {
        var groups: [(name: String?, parent: String?, items: [JObj])] = []
        for c in visibleChannels(g, me) {
            if groups.isEmpty || groups[groups.count - 1].parent != c.parentId {
                groups.append((c.parentId.flatMap { g.channels[$0]?.name }, c.parentId, []))
            }
            var o = chat(s, c, previews)
            if c.isVoice {
                var inside: [JObj] = []
                for id in s.voiceMembers(c.id).sorted() {
                    guard let v = s.voiceStates[id] else { continue }
                    ids.insert(id)
                    inside.append(obj(["id": id, "muted": v.selfMute || v.mute, "deaf": v.selfDeaf || v.deaf, "live": v.selfStream]))
                }
                o["inside"] = inside
            }
            groups[groups.count - 1].items.append(o)
        }
        return groups.map { obj(["name": $0.name, "items": $0.items]) }
    }

    // Server channels whose name has q in it, for the search box (chats, friends and servers are
    // already on the page).
    static func findChannels(_ s: Session, _ q: String, _ previews: [String: String]) -> [JObj] {
        guard !q.isEmpty, let me = s.me else { return [] }
        var hits: [JObj] = []
        for gid in s.guildOrder {
            guard let g = s.guilds[gid] else { continue }
            for c in visibleChannels(g, me.id) where c.name?.localizedCaseInsensitiveContains(q) == true {
                hits.append(chat(s, c, previews))
                if hits.count >= 40 { return hits }
            }
        }
        return hits
    }

    // Text and voice channels in Discord's order: by category, then by position.
    private static func visibleChannels(_ g: Guild, _ me: String) -> [Channel] {
        func category(_ c: Channel) -> Int { c.parentId.flatMap { g.channels[$0]?.position } ?? -1 }
        return g.channels.values.filter { ($0.isText || $0.isVoice) && g.canView($0, me: me) }.sorted { a, b in
            let ca = category(a), cb = category(b), pa = a.parentId ?? "", pb = b.parentId ?? ""
            if ca != cb { return ca < cb }
            if pa != pb { return pa < pb }
            if a.isVoice != b.isVoice { return b.isVoice }
            return a.position != b.position ? a.position < b.position : Snowflake.compare(a.id, b.id) < 0
        }
    }

    // MARK: - unread, mentions and notifications

    static func unreadRow(_ s: Session, _ channelId: String, _ count: Int, _ d: UnreadDetail?) -> JObj {
        let c = s.findChannel(channelId)
        var o = obj(["key": s.tokenKey, "id": channelId, "count": count, "canOpen": c != nil, "title": UnreadDetail.title(s, c, d),
                     "kind": UnreadDetail.kind(s, c, count), "when": UnreadDetail.when(c?.lastMessageId ?? d?.lastId)])
        if let d { o["lines"] = d.lines; o["problem"] = d.problem ?? JNull }
        return o
    }

    // One page of Discord's mentions inbox, newest first.
    static func mentions(_ s: Session, _ page: [JObj]) -> [JObj] {
        page.map { m in
            let c = s.findChannel(m.str("channel_id"))
            var o = message(s, m)
            o["where"] = c.map { s.title($0) } ?? "a channel you can't see"
            o["canOpen"] = c != nil
            return o
        }
    }

    // Every alert Buzzcord raised, newest first. The page knows the kinds by their Windows names.
    static func alerts(_ entries: [AlertEntry]) -> [JObj] {
        entries.map { a in
            let kind = a.kind.rawValue
            return obj(["kind": kind.prefix(1).uppercased() + kind.dropFirst(), "title": a.title, "text": a.text, "channel": a.channel, "user": a.user,
                        "fresh": !a.seen, "time": a.time.timeIntervalSince1970])
        }
    }

    // MARK: - messages

    static func message(_ s: Session, _ m: JObj) -> JObj {
        let text = m.str("content") ?? ""
        let author = m.obj("author"), by = author?.str("id")
        let u = author.map { User.from($0) } ?? { let u = User(); u.id = "0"; u.username = "?"; return u }()
        let g = s.guild(of: s.findChannel(m.str("channel_id")))
        let mine = by != nil && by == s.me?.id
        var o = obj(["id": m.str("id"), "channel": m.str("channel_id"), "by": by, "name": by.flatMap { s.users[$0] != nil ? s.name($0) : nil } ?? u.displayName,
                     "pic": u.avatarUrl(128), "bot": u.bot, "color": m.obj("member").flatMap { g?.colorFor($0.strs("roles")) } ?? 0,
                     "mine": mine, "ping": !mine && s.mentionsMe(m), "sys": MessageHtml.systemText(s, m, Int(m.long("type"))),
                     "text": text, "html": text.isEmpty ? "" : MessageHtml.content(s, text, modern: true), "big": MessageHtml.onlyEmoji(text),
                     "edited": m.str("edited_timestamp") != nil, "canDelete": mine || MessageHtml.canManage(s, m), "blocked": s.isBlocked(by)])

        if let r = m.obj("referenced_message") {
            let ra = r.obj("author"), rid = ra?.str("id")
            let name = rid.flatMap { s.users[$0] != nil ? s.name($0) : nil } ?? ra.map { User.from($0).displayName } ?? "?"
            o["reply"] = obj(["id": r.str("id"), "name": name, "text": s.isBlocked(rid) ? "(blocked message)" : plain(s, r)])
        } else if m.long("type") == 19 {
            o["reply"] = obj(["id": nil, "name": "", "text": "Deleted message"])
        }

        o["files"] = m.objs("attachments").compactMap(attachment)
        o["stickers"] = m.objs("sticker_items").map(sticker)
        o["embeds"] = m.objs("embeds").compactMap { embed(s, $0) }
        o["reactions"] = m.objs("reactions").compactMap { x -> JObj? in
            guard let e = x.obj("emoji") else { return nil }
            return obj(["key": MessageHtml.emojiKey(e), "text": e.str("name"), "count": x.long("count"), "me": x.bool("me"),
                        "pic": e.str("id").map { "https://cdn.discordapp.com/emojis/" + $0 + (e.bool("animated") ? ".gif" : ".png") + "?size=48" }])
        }
        return o
    }

    // One line for a message, for the chat list, replies and searches.
    static func plain(_ s: Session, _ m: JObj) -> String {
        if let sys = MessageHtml.systemText(s, m, Int(m.long("type"))) { return sys }
        let t = MessageHtml.plainText(s, m.str("content") ?? "")
        if !t.isEmpty { return t.count > 160 ? t.prefix(160) + "…" : t }
        if let a = m.objs("attachments").first {
            switch kind(a) {
            case "image": return "Photo"
            case "video": return "Video"
            case "audio": return "Voice or audio"
            default: return a.str("filename") ?? "File"
            }
        }
        if let st = m.objs("sticker_items").first { return "Sticker: " + (st.str("name") ?? "") }
        if let e = m.objs("embeds").first { return e.str("title") ?? "Link" }
        return ""
    }

    static func isWeb(_ url: String?) -> Bool {
        guard let l = url?.lowercased() else { return false }
        return l.hasPrefix("https://") || l.hasPrefix("http://")
    }

    private static func kind(_ a: JObj) -> String {
        let type = (a.str("content_type") ?? "").lowercased()
        let ext = ((a.str("filename") ?? "") as NSString).pathExtension.lowercased()
        if a.long("width") > 0 && (type.hasPrefix("image/") || ["png", "jpg", "jpeg", "gif", "webp", "avif"].contains(ext)) { return "image" }
        if type.hasPrefix("video/") || ["mp4", "webm", "mov", "m4v"].contains(ext) { return "video" }
        if type.hasPrefix("audio/") || ["mp3", "ogg", "wav", "m4a", "flac", "opus"].contains(ext) { return "audio" }
        return "file"
    }

    // A picture at the size it's shown (twice that, for sharp screens), resized by Discord.
    private static func picture(_ full: String?, _ proxy: String?, _ of: JObj, still: Bool, maxW: Int = 420, maxH: Int = 340) -> JObj {
        let w = of.long("width"), h = of.long("height")
        let (sw, sh) = MessageHtml.fit(w, h, maxW, maxH)
        var src = proxy ?? full ?? "", big = src
        if still && w > 0 {
            // For the viewer. Discord cuts a picture to the size asked for, so ask in its own proportions.
            let shrink = min(1, 2048 / Double(max(w, h)))
            func size(_ n: Int64) -> Int64 { max(1, Int64((Double(n) * shrink).rounded(.toNearestOrEven))) }
            big = MessageHtml.withQuery(src, "format=webp&width=\(size(w))&height=\(size(h))")
            src = MessageHtml.withQuery(src, "format=webp&width=\(min(w, Int64(sw * 2)))&height=\(min(h, Int64(sh * 2)))")
        }
        return obj(["url": full, "src": src, "big": big, "w": sw, "h": sh])
    }

    private static func attachment(_ a: JObj) -> JObj? {
        guard let url = a.str("url"), isWeb(url) else { return nil }
        let name = a.str("filename") ?? "file", kind = kind(a)
        var o = kind == "image" || kind == "video"
            ? picture(url, a.str("proxy_url"), a, still: kind == "video" || !name.lowercased().hasSuffix(".gif"))
            : obj(["url": url])
        o["kind"] = kind
        o["name"] = name
        o["size"] = Uploads.size(a.long("size"))
        o["spoiler"] = name.hasPrefix("SPOILER_")
        return o
    }

    private static func sticker(_ st: JObj) -> JObj {
        let f = st.long("format_type")   // 3 is Lottie, which this layout names instead of playing
        return obj(["name": st.str("name"), "src": f == 3 ? nil : "https://media.discordapp.net/stickers/" + (st.str("id") ?? "") + (f == 4 ? ".gif" : ".png") + "?size=160"])
    }

    private static func embed(_ s: Session, _ e: JObj) -> JObj? {
        let type = e.str("type"), url = isWeb(e.str("url")) ? e.str("url") : nil
        let thumb = e.obj("thumbnail"), image = e.obj("image")
        // GIF links: the clip comes through Discord's proxy, so the site it's on isn't contacted.
        if type == "gifv", let video = e.obj("video"), let proxy = video.str("proxy_url") {
            var v = picture(url ?? video.str("url"), proxy, video, still: false, maxW: 320, maxH: 260)
            v["kind"] = "gif"
            return v
        }
        if type == "image", let thumb, let link = thumb.str("url"), isWeb(link) {
            var p = picture(link, thumb.str("proxy_url"), thumb, still: !link.lowercased().contains(".gif"))
            p["kind"] = "image"
            return p
        }
        let author = e.obj("author")?.str("name")
        let pic = (image ?? thumb).flatMap { isWeb($0.str("url")) ? $0 : nil }
        var desc = e.str("description")
        if e.str("title") == nil && desc == nil && author == nil && pic == nil && e.arr("fields") == nil { return nil }
        if let d = desc, d.count > 1000 { desc = d.prefix(1000) + "…" }
        let wide = image != nil || type == "video"
        return obj(["kind": "card", "site": e.obj("provider")?.str("name"), "author": author, "title": e.str("title"), "url": url,
                    "html": desc.map { MessageHtml.content(s, $0, modern: true) }, "color": e.long("color"),
                    "fields": e.objs("fields").map { obj(["name": $0.str("name"), "html": MessageHtml.content(s, $0.str("value") ?? "", modern: true), "inline": $0.bool("inline")]) },
                    "pic": pic.map { picture($0.str("url"), $0.str("proxy_url"), $0, still: true, maxW: wide ? 380 : 120, maxH: wide ? 280 : 90) },
                    "footer": e.obj("footer")?.str("text")])
    }

    // MARK: - who's here

    // {title, groups:[{name, people:[{id,name,pic,status,line,active,color}]}]}, or nil while
    // Discord hasn't sent a server's list.
    static func members(_ s: Session, _ c: Channel) -> JObj? {
        if c.isPrivate {
            let ids = Set(c.recipientIds + (s.me.map { [$0.id] } ?? [])).sorted { s.name($0).localizedCaseInsensitiveCompare(s.name($1)) == .orderedAscending }
            let groups: [JObj] = [true, false].compactMap { online in
                let some = ids.filter { (s.presence($0).status != "offline") == online }
                guard !some.isEmpty else { return nil }
                return obj(["name": (online ? "Online" : "Offline") + " (\(some.count))", "people": some.map { member(s, $0) }])
            }
            return obj(["title": "\(ids.count) members", "groups": groups])
        }
        guard let g = s.guild(of: c), let ml = s.members(for: c) else { return nil }
        var groups: [(name: String, people: [JObj])] = []
        for case let item? in ml.items {
            if let head = item.obj("group") {
                let gid = head.str("id") ?? ""
                groups.append(((gid == "online" ? "Online" : gid == "offline" ? "Offline" : g.roles[gid]?.name ?? "Members") + " (\(head.long("count")))", []))
                continue
            }
            guard let m = item.obj("member"), let id = m.obj("user")?.str("id") else { continue }
            if groups.isEmpty { groups.append(("Members", [])) }
            var o = member(s, id)
            if let nick = m.str("nick") { o["name"] = nick }
            o["color"] = g.colorFor(m.strs("roles"))
            groups[groups.count - 1].people.append(o)
        }
        let title = ml.onlineCount > 0 ? "\(ml.onlineCount) online" + (ml.memberCount > 0 ? " of \(ml.memberCount)" : "") : "Members"
        return obj(["title": title, "groups": groups.map { obj(["name": $0.name, "people": $0.people]) }])
    }

    private static func member(_ s: Session, _ id: String) -> JObj {
        var p = person(s, id)
        p["id"] = id
        return p
    }

    // What someone is doing, for the card in the info panel; nil if nothing. icon: the game's
    // own icon, for activities without pictures.
    static func activity(_ s: Session, _ userId: String, icon: String?) -> JObj? {
        guard let a = s.presence(userId).mainActivity else { return nil }
        let assets = a.obj("assets"), times = a.obj("timestamps"), app = a.str("application_id")
        let spotify = a.str("name") == "Spotify" && a.long("type") == 2
        var lines: [String] = []
        if spotify {
            if let album = assets?.str("large_text") { lines.append("on " + album) }
        } else {
            if let d = a.str("details") { lines.append(d) }
            var state = a.str("state")
            if let size = a.obj("party")?.arr("size"), size.count == 2 { state = (state ?? "In a party") + " (\(size[0]) of \(size[1]))" }
            if let state { lines.append(state) }
        }
        return obj(["title": Presence.describe(a), "lines": lines, "app": app,
                    "pic": assetUrl(app, assets?.str("large_image")) ?? icon, "small": assetUrl(app, assets?.str("small_image")),
                    "start": times?.long("start") ?? 0, "end": times?.long("end") ?? 0])
    }

    private static func assetUrl(_ app: String?, _ asset: String?) -> String? {
        guard let asset, !asset.isEmpty else { return nil }
        if asset.hasPrefix("mp:") { return MessageHtml.withQuery("https://media.discordapp.net/" + asset.dropFirst(3), "format=png") }
        if asset.hasPrefix("spotify:") { return "https://i.scdn.co/image/" + asset.dropFirst(8) }
        if asset.hasPrefix("http") { return asset }
        return app.map { "https://cdn.discordapp.com/app-assets/\($0)/\(asset).png" }
    }

    static func call(_ v: VoiceCall?) -> JObj? {
        guard let v else { return nil }
        let s = v.session
        let people = v.participants.map { id -> JObj in
            var p = member(s, id)
            let vs = s.voiceStates[id]
            p["talking"] = v.isSpeaking(id)
            p["me"] = id == s.me?.id
            p["camera"] = v.hasCamera(id)
            p["screen"] = v.hasScreen(id)
            p["watching"] = v.isWatching(id)
            p["live"] = v.isLive(id)
            p["muted"] = vs.map { $0.selfMute || $0.mute || $0.selfDeaf || $0.deaf } ?? false
            p["volume"] = v.volume(id)
            return p
        }
        return obj(["key": s.tokenKey, "channel": v.channel.id, "title": v.title, "state": v.error ?? (v.securing ? "Securing the call…" : v.state),
                    "connected": v.connected, "ping": v.pingMs, "muted": v.muted, "deaf": v.deafened,
                    "camera": v.cameraOn, "sharing": v.sharing, "maxScreen": v.maxScreenHeight, "code": v.encrypted ? v.privacyCode : nil, "people": people])
    }
}
