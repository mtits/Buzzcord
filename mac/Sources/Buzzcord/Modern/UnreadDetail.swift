import Foundation

// A chat behind the unread count, as the modern window's Unread tab lists it: its newest unread
// messages, and for a chat Buzzcord hasn't got (a thread) its name. The wording is
// src/UnreadForm.cs, which the page is written for.
@MainActor
struct UnreadDetail {
    var lines: [String] = []
    var title: String?
    var lastId: String?
    var problem: String?
    let count: Int   // unread count it was loaded for; reloaded when that changes

    static func title(_ s: Session, _ c: Channel?, _ d: UnreadDetail?) -> String {
        guard let c else { return d?.title ?? "A thread or channel" }
        if c.isPrivate { return s.title(c) }
        return "#" + (c.name ?? "") + (s.guild(of: c).map { " — " + $0.name } ?? "")
    }

    static func kind(_ s: Session, _ c: Channel?, _ count: Int) -> String {
        guard let c, c.isPrivate else { return count == 1 ? "1 mention" : "\(count) mentions" }
        let what = c.isGroup ? "Group chat" : "Direct message"
        return s.readStates[c.id] != nil ? what : what + ", never opened"
    }

    static func when(_ id: String?, now: Date = Date()) -> String {
        guard let id else { return "" }
        let then = Snowflake.time(id), secs = now.timeIntervalSince(then)
        let hours = Int(secs / 3600), days = Int(secs / 86400)
        if secs < 60 { return "just now" }
        if hours < 1 { return "\(Int(secs / 60)) min ago" }
        if days < 1 { return "\(hours) hour\(hours == 1 ? "" : "s") ago" }
        if days < 7 { return "\(days) day\(days == 1 ? "" : "s") ago" }
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        return f.string(from: then)
    }

    // The unread messages themselves: the newest few in a DM or group, and in a server channel
    // the ones that mention you.
    static func load(_ s: Session, _ channelId: String, _ count: Int) async -> UnreadDetail {
        var d = UnreadDetail(count: count)
        do {
            let c = s.findChannel(channelId)
            if c == nil, let j = try await s.api.get("/channels/\(channelId)") as? JObj {
                d.title = "#" + (j.str("name") ?? "thread") + (j.str("guild_id").flatMap { s.guilds[$0]?.name }.map { " — " + $0 } ?? "")
                d.lastId = j.str("last_message_id")
            }
            let read = s.readStates[channelId], isPrivate = c?.isPrivate ?? false
            var q = "/channels/\(channelId)/messages?limit=" + (isPrivate ? String(min(5, max(count, 1))) : "50")
            if !isPrivate, let read { q += "&after=" + read }
            var msgs = (try await s.api.get(q) as? [Any] ?? []).compactMap { $0 as? JObj }
            msgs.sort { Snowflake.compare($0.str("id"), $1.str("id")) < 0 }   // oldest first
            if let read { msgs = msgs.filter { Snowflake.compare($0.str("id"), read) > 0 } }
            if !isPrivate {
                let mentioning = msgs.filter { m in m.bool("mention_everyone") || m.objs("mentions").contains { $0.str("id") == s.me?.id } || !m.strs("mention_roles").isEmpty }
                if !mentioning.isEmpty { msgs = mentioning }
            }
            d.lastId = d.lastId ?? msgs.last?.str("id")
            d.lines = msgs.suffix(3).map { m in
                var text = MessageHtml.plainText(s, m.str("content") ?? "")
                if text.isEmpty { text = !m.objs("attachments").isEmpty ? "(sent a file)" : !m.objs("embeds").isEmpty ? "(a link or embed)" : "(no text)" }
                return s.name(m.obj("author")?.str("id")) + ": " + text
            }
        } catch let e as ApiError where e.status == 403 || e.status == 404 {
            d.problem = "This chat is gone, or you can't open it any more. Mark it as read to clear it."
        } catch {
            d.problem = "Couldn't load the messages: " + error.localizedDescription
        }
        return d
    }
}
