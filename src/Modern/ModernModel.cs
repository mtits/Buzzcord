using System;
using System.Collections.Generic;
using System.Globalization;

namespace Buzzcord
{
    // What the modern layout's page (ui\) shows, as plain JSON built from a Session. The page never
    // sees the token or raw Discord data: names, permissions and picture addresses are settled here.
    public static class ModernModel
    {
        // One account's whole left side. previews: last message text by channel id, for the chats
        // seen since start. openGuild: the server whose channels are listed (the others only send
        // their totals, so big accounts stay light).
        public static JObj Account(Session s, IDictionary<string, string> previews, string openGuild)
        {
            var o = Json.O("key", s.TokenKey, "ready", s.IsReady, "conn", s.ConnectionState, "connected", s.Gateway.Connected);
            if (!s.IsReady) return o;

            var ids = new HashSet<string> { s.Me.Id };
            var acts = PresenceManager.Instance.ActivitiesFor(s);
            o["me"] = s.Me.Id;
            o["status"] = s.Status;
            o["shown"] = s.ShownStatus;
            o["custom"] = s.CustomStatusText ?? "";
            o["shares"] = PresenceManager.Instance.Shares(s);
            o["game"] = acts.Count > 0 ? Presence.Describe(acts[0]) : null;
            o["playing"] = acts.FindAll(x => x.Str("application_id") != null).ConvertAll(x => (object)Json.O("id", x.Str("application_id"), "name", x.Str("name")));
            o["gameHidden"] = acts.Count > 0 && (s.DiscordSharesGames == false || s.FriendsMissGame);
            o["unread"] = s.BadgeCount();
            o["alerts"] = Notifier.Unseen(s);

            var rel = new[] { null, "friends", "blocked", "incoming", "outgoing" };
            for (int t = 1; t <= 4; t++)
            {
                var list = new List<object>();
                foreach (var id in s.RelationshipsOfType(t)) { list.Add(id); ids.Add(id); }
                o[rel[t]] = list;
            }

            var chats = new List<object>();
            var listed = new HashSet<string>();
            foreach (var c in s.PrivateChannels.Values)
            {
                chats.Add(Chat(s, c, previews));
                listed.Add(c.Id);
                foreach (var id in c.RecipientIds) ids.Add(id);
            }
            var pins = new List<object>();
            foreach (var id in Favorites.Pinned(s))
            {
                var c = s.FindChannel(id);
                if (Favorites.PinnedServer(s, id) != null) pins.Add(id);
                if (c == null) continue;
                pins.Add(id);
                if (listed.Add(id)) chats.Add(Chat(s, c, previews));
            }
            foreach (var kv in s.Mentions)
            {
                var c = kv.Value > 0 ? s.FindChannel(kv.Key) : null;
                if (c != null && listed.Add(c.Id)) chats.Add(Chat(s, c, previews));
            }
            o["chats"] = chats;
            o["pins"] = pins;

            var guilds = new List<object>();
            foreach (var gid in s.GuildOrder)
            {
                Guild g;
                if (!s.Guilds.TryGetValue(gid, out g)) continue;
                int unread = 0, mentions = 0;
                foreach (var c in g.Channels.Values)
                    if (c.IsText)
                    {
                        mentions += s.MentionCount(c.Id);
                        if (s.IsUnread(c) && g.CanView(c, s.Me.Id)) unread++;
                    }
                guilds.Add(Json.O("id", g.Id, "name", g.Name, "icon", g.IconUrl(128), "muted", s.IsGuildMuted(g.Id), "unread", unread, "mentions", mentions, "pinned", Favorites.IsServerPinned(s, g.Id)));
                if (gid == openGuild) o["guild"] = Json.O("id", g.Id, "groups", Channels(s, g, previews, ids));
            }
            o["guilds"] = guilds;

            var people = new JObj();
            foreach (var id in ids) if (id != null) people[id] = Person(s, id);
            o["people"] = people;
            return o;
        }

        public static JObj Person(Session s, string id)
        {
            var u = s.GetUser(id);
            var p = s.PresenceOf(id);
            return Json.O("name", s.NameOf(id), "user", u.Username, "pic", u.AvatarUrl(128), "status", p.Status, "line", p.Summary,
                "active", p.MainActivity != null, "game", p.PlayingGame, "bot", u.Bot);
        }

        public static JObj Chat(Session s, Channel c, IDictionary<string, string> previews)
        {
            string preview;
            if (previews == null || !previews.TryGetValue(c.Id, out preview)) preview = null;
            var g = s.GuildOf(c);
            return Json.O("id", c.Id, "kind", c.IsDm ? "dm" : c.IsGroup ? "group" : c.IsVoice ? "voice" : "channel",
                "name", c.IsPrivate ? s.ChannelTitle(c) : c.Name, "user", c.IsDm && c.RecipientIds.Count > 0 ? c.RecipientIds[0] : null,
                "users", c.IsGroup ? new List<object>(c.RecipientIds) : null,
                "icon", c.IsGroup && !string.IsNullOrEmpty(c.Icon) ? "https://cdn.discordapp.com/channel-icons/" + c.Id + "/" + c.Icon + ".png?size=128" : null,
                "guild", c.GuildId, "guildName", g != null ? g.Name : null, "topic", c.Topic, "last", c.LastMessageId,
                "unread", s.IsUnread(c), "request", c.IsRequest, "mentions", s.MentionCount(c.Id), "muted", s.IsMuted(c),
                "pinned", Favorites.IsPinned(s, c.Id), "followed", !c.IsDm && Favorites.IsFollowed(s, c.Id), "preview", preview);
        }

        // The server's channels you can see, by category, with who's in each voice channel.
        static List<object> Channels(Session s, Guild g, IDictionary<string, string> previews, HashSet<string> ids)
        {
            var groups = new List<object>();
            string last = "\0";
            List<object> items = null;
            foreach (var c in VisibleChannels(s, g))
            {
                if (c.ParentId != last)
                {
                    Channel cat;
                    items = new List<object>();
                    groups.Add(Json.O("name", c.ParentId != null && g.Channels.TryGetValue(c.ParentId, out cat) ? cat.Name : null, "items", items));
                    last = c.ParentId;
                }
                var o = Chat(s, c, previews);
                if (c.IsVoice)
                {
                    var inside = new List<object>();
                    foreach (var id in s.VoiceMembers(c.Id))
                    {
                        VoiceState v;
                        if (!s.VoiceStates.TryGetValue(id, out v)) continue;
                        ids.Add(id);
                        inside.Add(Json.O("id", id, "muted", v.SelfMute || v.Mute, "deaf", v.SelfDeaf || v.Deaf, "live", v.SelfStream));
                    }
                    o["inside"] = inside;
                }
                items.Add(o);
            }
            return groups;
        }

        // Server channels whose name has q in it, for the search box (chats, friends and servers are
        // already on the page).
        public static List<object> FindChannels(Session s, string q, IDictionary<string, string> previews)
        {
            var hits = new List<object>();
            if (string.IsNullOrEmpty(q)) return hits;
            foreach (var gid in s.GuildOrder)
            {
                Guild g;
                if (!s.Guilds.TryGetValue(gid, out g)) continue;
                foreach (var c in VisibleChannels(s, g))
                    if (c.Name != null && c.Name.IndexOf(q, StringComparison.CurrentCultureIgnoreCase) >= 0)
                    {
                        hits.Add(Chat(s, c, previews));
                        if (hits.Count >= 40) return hits;
                    }
            }
            return hits;
        }

        // Text and voice channels in Discord's order: by category, then by position.
        public static List<Channel> VisibleChannels(Session s, Guild g)
        {
            var list = new List<Channel>();
            foreach (var c in g.Channels.Values) if ((c.IsText || c.IsVoice) && g.CanView(c, s.Me.Id)) list.Add(c);
            Func<Channel, int> category = c =>
            {
                Channel p;
                return c.ParentId != null && g.Channels.TryGetValue(c.ParentId, out p) ? p.Position : -1;
            };
            list.Sort((a, b) =>
            {
                int n = category(a).CompareTo(category(b));
                if (n == 0) n = string.CompareOrdinal(a.ParentId ?? "", b.ParentId ?? "");
                if (n == 0) n = a.IsVoice.CompareTo(b.IsVoice);
                if (n == 0) n = a.Position.CompareTo(b.Position);
                return n != 0 ? n : Snowflake.Compare(a.Id, b.Id);
            });
            return list;
        }

        // ---- the channel a server opens on ----

        static string LastKey(Session s) { return "Modern.Channels." + s.TokenKey; }

        // "server:channel" for each server, newest last.
        static List<string> LastChannels(Session s) { return new List<string>(Settings.Get(LastKey(s), "").Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries)); }

        public static void RememberChannel(Session s, Channel c)
        {
            if (!c.IsText) return;
            var list = LastChannels(s);
            string now = c.GuildId + ":" + c.Id;
            if (list.Contains(now)) return;
            list.RemoveAll(x => x.StartsWith(c.GuildId + ":"));
            list.Add(now);
            Settings.Set(LastKey(s), string.Join(" ", list));
            Settings.Save();
        }

        // The last channel you opened there, or else the first one you can read, as Discord does.
        public static string StartChannel(Session s, Guild g)
        {
            var text = VisibleChannels(s, g).FindAll(c => c.IsText);
            var c0 = text.Find(c => LastChannels(s).Contains(g.Id + ":" + c.Id)) ?? (text.Count > 0 ? text[0] : null);
            return c0 != null ? c0.Id : null;
        }

        // ---- a full profile ----

        public static JObj About(Session s, JObj p, string id, string guildId)
        {
            JObj u = p.Obj("user") ?? new JObj(), up = p.Obj("user_profile") ?? new JObj(), member = p.Obj("guild_member");
            string banner = u.Str("banner") ?? up.Str("banner"), bio = up.Str("bio") ?? u.Str("bio");
            long color = u.Has("accent_color") && u["accent_color"] != null ? u.Long("accent_color") : up.Has("accent_color") && up["accent_color"] != null ? up.Long("accent_color") : -1;
            var o = Json.O("banner", banner != null ? "https://cdn.discordapp.com/banners/" + id + "/" + banner + (banner.StartsWith("a_") ? ".gif" : ".png") + "?size=600" : null, "color", color >= 0 ? (object)color : null,
                "pronouns", up.Str("pronouns"), "bio", string.IsNullOrEmpty(bio) ? null : MessageHtml.Content(s, bio, true), "nick", member != null ? member.Str("nick") : null);

            Guild g = null;
            DateTime joined;
            if (member != null && guildId != null && s.Guilds.TryGetValue(guildId, out g) && DateTime.TryParse(member.Str("joined_at"), CultureInfo.InvariantCulture, DateTimeStyles.AdjustToUniversal, out joined))
                o["joined"] = Json.O("server", g.Name, "since", joined.ToLocalTime().ToString("MMMM d, yyyy"));

            bool mine = s.Me != null && id == s.Me.Id;
            var boards = new List<object>();
            foreach (var kind in GameBoard.Kinds)
            {
                var games = new List<object>();
                foreach (var e in GameBoard.Entries(p.Arr("widgets"), kind.Type))
                {
                    string gid = e.Str("game_id");
                    if (gid == null) continue;
                    var game = GameBoard.Cached(gid);
                    var tags = new List<object>();
                    foreach (var t in e.Arr("tags") ?? new List<object>()) tags.Add(GameBoard.TagText(Convert.ToString(t)));
                    games.Add(Json.O("id", gid, "name", game != null && game.Name != null ? game.Name : "Game " + gid, "pic", game != null ? game.IconUrl : null, "tags", tags, "comment", e.Str("comment")));
                }
                if (games.Count > 0 || mine) boards.Add(Json.O("type", kind.Type, "title", kind.Title, "games", games));
            }
            o["boards"] = boards;
            o["mine"] = mine;

            var servers = new List<object>();
            foreach (var m in p.Objs("mutual_guilds"))
                if (s.Guilds.TryGetValue(m.Str("id") ?? "", out g)) servers.Add(Json.O("id", g.Id, "name", g.Name, "icon", g.IconUrl(64), "nick", m.Str("nick")));
            o["servers"] = servers;
            var friends = new List<object>();
            foreach (var f in p.Objs("mutual_friends"))
                if (f.Str("id") != null) friends.Add(Json.O("id", f.Str("id"), "name", User.From(f).DisplayName, "pic", User.From(f).AvatarUrl(64)));
            o["friends"] = friends;
            var links = new List<object>();
            foreach (var c in p.Objs("connected_accounts"))
                links.Add(Json.O("type", ProfileForm.Title(c.Str("type")), "name", c.Str("name"), "url", ProfileForm.ConnectionUrl(c.Str("type"), c.Str("name"), c.Str("id")), "verified", c.Bool("verified")));
            o["links"] = links;
            return o;
        }

        // ---- unread, mentions and notifications ----

        public static JObj UnreadRow(Session s, string channelId, int count, UnreadForm.Detail d)
        {
            var c = s.FindChannel(channelId);
            var o = Json.O("key", s.TokenKey, "id", channelId, "count", (long)count, "canOpen", c != null, "title", UnreadForm.TitleOf(s, c, d), "kind", UnreadForm.KindOf(s, c, count),
                "when", UnreadForm.When(c != null && c.LastMessageId != null ? c.LastMessageId : d != null ? d.LastId : null));
            if (d != null) { o["lines"] = d.Previews; o["problem"] = d.Problem; }
            return o;
        }

        // One page of Discord's mentions inbox, newest first.
        public static List<object> Mentions(Session s, IEnumerable<JObj> page)
        {
            var list = new List<object>();
            foreach (var m in page)
            {
                var c = s.FindChannel(m.Str("channel_id"));
                var o = Message(s, m);
                o["where"] = c != null ? s.ChannelTitle(c) : "a channel you can't see";
                o["canOpen"] = c != null;
                list.Add(o);
            }
            return list;
        }

        // Every alert Buzzcord raised, newest first.
        public static List<object> Alerts(Session s)
        {
            var list = new List<object>();
            foreach (var a in Notifier.History(s))
                list.Add(Json.O("kind", a.Kind.ToString(), "title", a.Title, "text", a.Text, "channel", a.ChannelId, "user", a.UserId, "fresh", !a.Seen,
                    "time", (a.Time.ToUniversalTime() - new DateTime(1970, 1, 1)).TotalSeconds));
            return list;
        }

        // ---- messages ----

        const int MaxW = 420, MaxH = 340;

        public static JObj Message(Session s, JObj m)
        {
            string id = m.Str("id"), text = m.Str("content") ?? "";
            var author = m.Obj("author");
            string by = author != null ? author.Str("id") : null;
            var u = author != null ? User.From(author) : new User { Id = "0", Username = "?" };
            var c = s.FindChannel(m.Str("channel_id"));
            var g = s.GuildOf(c);
            var member = m.Obj("member");
            bool mine = s.Me != null && by == s.Me.Id;
            var o = Json.O("id", id, "channel", m.Str("channel_id"), "by", by, "name", by != null && s.Users.ContainsKey(by) ? s.NameOf(by) : u.DisplayName,
                "pic", u.AvatarUrl(128), "bot", u.Bot, "color", g != null && member != null ? g.ColorFor(member.Arr("roles")) : 0,
                "mine", mine, "ping", !mine && s.MentionsMe(m), "sys", MessageHtml.SystemText(s, m, (int)m.Long("type")),
                "text", text, "html", text.Length > 0 ? MessageHtml.Content(s, text, true) : "", "big", Emoji.OnlyEmoji(text),
                "edited", m.Str("edited_timestamp") != null, "canDelete", mine || MessageHtml.CanManage(s, m), "blocked", s.IsBlocked(by));

            var r = m.Obj("referenced_message");
            if (r != null)
            {
                var ra = r.Obj("author");
                string rid = ra != null ? ra.Str("id") : null;
                o["reply"] = Json.O("id", r.Str("id"), "name", rid != null ? s.Users.ContainsKey(rid) ? s.NameOf(rid) : User.From(ra).DisplayName : "?",
                    "text", s.IsBlocked(rid) ? "(blocked message)" : Plain(s, r));
            }
            else if (m.Long("type") == 19) o["reply"] = Json.O("id", null, "name", "", "text", "Deleted message");

            o["files"] = Map(m.Objs("attachments"), Attachment);
            o["stickers"] = Map(m.Objs("sticker_items"), Sticker);
            o["embeds"] = Map(m.Objs("embeds"), e => Embed(s, e));
            o["reactions"] = Map(m.Objs("reactions"), x =>
            {
                var e = x.Obj("emoji");
                bool custom = e != null && e.Str("id") != null;
                return e == null ? null : Json.O("key", MessageHtml.EmojiKey(e), "text", e.Str("name"), "count", x.Long("count"), "me", x.Bool("me"),
                    "pic", custom ? "https://cdn.discordapp.com/emojis/" + e.Str("id") + (e.Bool("animated") ? ".gif" : ".png") + "?size=48" : null);
            });
            return o;
        }

        // One line for a message, for the chat list, replies and searches.
        public static string Plain(Session s, JObj m)
        {
            string sys = MessageHtml.SystemText(s, m, (int)m.Long("type"));
            if (sys != null) return sys;
            string t = MessageHtml.PlainText(s, m.Str("content") ?? "");
            if (t.Length > 0) return t.Length > 160 ? t.Substring(0, 160) + "…" : t;
            foreach (var a in m.Objs("attachments"))
            {
                string kind = Kind(a);
                return kind == "image" ? "Photo" : kind == "video" ? "Video" : kind == "audio" ? "Voice or audio" : a.Str("filename") ?? "File";
            }
            foreach (var st in m.Objs("sticker_items")) return "Sticker: " + st.Str("name");
            foreach (var e in m.Objs("embeds")) return e.Str("title") ?? "Link";
            return "";
        }

        static List<object> Map(IEnumerable<JObj> list, Func<JObj, JObj> f)
        {
            var r = new List<object>();
            foreach (var x in list) { var o = f(x); if (o != null) r.Add(o); }
            return r;
        }

        public static bool IsWeb(string url)
        {
            return url != null && (url.StartsWith("https://", StringComparison.OrdinalIgnoreCase) || url.StartsWith("http://", StringComparison.OrdinalIgnoreCase));
        }

        static string Kind(JObj a)
        {
            string type = (a.Str("content_type") ?? "").ToLowerInvariant(), name = (a.Str("filename") ?? "").ToLowerInvariant();
            int dot = name.LastIndexOf('.');
            string ext = dot >= 0 ? name.Substring(dot + 1) : "";
            if (a.Long("width") > 0 && (type.StartsWith("image/") || Array.IndexOf(new[] { "png", "jpg", "jpeg", "gif", "webp", "avif" }, ext) >= 0)) return "image";
            if (type.StartsWith("video/") || Array.IndexOf(new[] { "mp4", "webm", "mov", "m4v" }, ext) >= 0) return "video";
            if (type.StartsWith("audio/") || Array.IndexOf(new[] { "mp3", "ogg", "wav", "m4a", "flac", "opus" }, ext) >= 0) return "audio";
            return "file";
        }

        // A picture at the size it's shown (twice that, for sharp screens), resized by Discord.
        static JObj Picture(string full, string proxy, long w, long h, bool still, int maxW = MaxW, int maxH = MaxH)
        {
            int sw, sh;
            MessageHtml.Fit(w, h, maxW, maxH, out sw, out sh);
            string src = proxy ?? full, big = src;
            if (still && w > 0)
            {
                // For the viewer. Discord cuts a picture to the size asked for, so ask in its own proportions.
                double shrink = Math.Min(1, 2048.0 / Math.Max(w, h));
                big = MessageHtml.WithQuery(src, "format=webp&width=" + Math.Max(1, (long)Math.Round(w * shrink)) + "&height=" + Math.Max(1, (long)Math.Round(h * shrink)));
                src = MessageHtml.WithQuery(src, "format=webp&width=" + Math.Min(w, sw * 2) + "&height=" + Math.Min(h, sh * 2));
            }
            return Json.O("url", full, "src", src, "big", big, "w", sw, "h", sh);
        }

        static JObj Attachment(JObj a)
        {
            string url = a.Str("url"), name = a.Str("filename") ?? "file", kind = Kind(a);
            if (!IsWeb(url)) return null;
            var o = kind == "image" || kind == "video"
                ? Picture(url, a.Str("proxy_url"), a.Long("width"), a.Long("height"), kind == "video" || !name.EndsWith(".gif", StringComparison.OrdinalIgnoreCase))
                : Json.O("url", url);
            o["kind"] = kind;
            o["name"] = name;
            o["size"] = Uploads.Size(a.Long("size"));
            o["spoiler"] = name.StartsWith("SPOILER_");
            return o;
        }

        static JObj Sticker(JObj st)
        {
            long f = st.Long("format_type");   // 3 is Lottie, which this layout names instead of playing
            return Json.O("name", st.Str("name"), "src", f == 3 ? null : "https://media.discordapp.net/stickers/" + st.Str("id") + (f == 4 ? ".gif" : ".png") + "?size=160");
        }

        static JObj Embed(Session s, JObj e)
        {
            string type = e.Str("type"), url = IsWeb(e.Str("url")) ? e.Str("url") : null;
            JObj thumb = e.Obj("thumbnail"), video = e.Obj("video"), image = e.Obj("image");
            // GIF links: the clip comes through Discord's proxy, so the site it's on isn't contacted.
            if (type == "gifv" && video != null && video.Str("proxy_url") != null)
            {
                var v = Picture(url ?? video.Str("url"), video.Str("proxy_url"), video.Long("width"), video.Long("height"), false, 320, 260);
                v["kind"] = "gif";
                return v;
            }
            if (type == "image" && thumb != null && IsWeb(thumb.Str("url")))
            {
                var p = Picture(thumb.Str("url"), thumb.Str("proxy_url"), thumb.Long("width"), thumb.Long("height"), !thumb.Str("url").ToLowerInvariant().Contains(".gif"));
                p["kind"] = "image";
                return p;
            }
            JObj provider = e.Obj("provider"), author = e.Obj("author"), footer = e.Obj("footer"), pic = image ?? thumb;
            string by = author != null ? author.Str("name") : null, desc = e.Str("description");
            if (e.Str("title") == null && desc == null && by == null && (pic == null || !IsWeb(pic.Str("url"))) && e.Arr("fields") == null) return null;
            if (desc != null && desc.Length > 1000) desc = desc.Substring(0, 1000) + "…";
            return Json.O("kind", "card", "site", provider != null ? provider.Str("name") : null, "author", by, "title", e.Str("title"), "url", url,
                "html", desc != null ? MessageHtml.Content(s, desc, true) : null, "color", e.Has("color") ? e.Long("color") : 0,
                "fields", Map(e.Objs("fields"), f => Json.O("name", f.Str("name"), "html", MessageHtml.Content(s, f.Str("value") ?? "", true), "inline", f.Bool("inline"))),
                "pic", pic != null && IsWeb(pic.Str("url")) ? Picture(pic.Str("url"), pic.Str("proxy_url"), pic.Long("width"), pic.Long("height"), true, image != null || type == "video" ? 380 : 120, image != null || type == "video" ? 280 : 90) : null,
                "footer", footer != null ? footer.Str("text") : null);
        }

        // ---- who's here ----

        // {title, groups:[{name, people:[{id,name,pic,status,line,active,color}]}]}, or null while
        // Discord hasn't sent a server's list.
        public static JObj Members(Session s, Channel c)
        {
            var groups = new List<object>();
            List<object> people = null;
            Action<string> group = name => { people = new List<object>(); groups.Add(Json.O("name", name, "people", people)); };
            if (c.IsPrivate)
            {
                var ids = new List<string>(c.RecipientIds);
                if (!ids.Contains(s.Me.Id)) ids.Add(s.Me.Id);
                ids.Sort((a, b) => string.Compare(s.NameOf(a), s.NameOf(b), StringComparison.CurrentCultureIgnoreCase));
                foreach (bool online in new[] { true, false })
                {
                    var some = ids.FindAll(id => s.PresenceOf(id).Status != "offline" == online);
                    if (some.Count == 0) continue;
                    group((online ? "Online" : "Offline") + " (" + some.Count + ")");
                    foreach (var id in some) { var p = Person(s, id); p["id"] = id; people.Add(p); }
                }
                return Json.O("title", ids.Count + " members", "groups", groups);
            }
            var g = s.GuildOf(c);
            var ml = s.MembersFor(c);
            if (g == null || ml == null) return null;
            foreach (var item in ml.Items)
            {
                if (item == null) continue;
                var head = item.Obj("group");
                if (head != null)
                {
                    string gid = head.Str("id");
                    Role r;
                    group((gid == "online" ? "Online" : gid == "offline" ? "Offline" : g.Roles.TryGetValue(gid ?? "", out r) ? r.Name : "Members") + " (" + head.Long("count") + ")");
                    continue;
                }
                var m = item.Obj("member");
                var u = m != null ? m.Obj("user") : null;
                if (u == null || u.Str("id") == null) continue;
                if (people == null) group("Members");
                var o = Person(s, u.Str("id"));
                o["id"] = u.Str("id");
                if (m.Str("nick") != null) o["name"] = m.Str("nick");
                o["color"] = g.ColorFor(m.Arr("roles"));
                people.Add(o);
            }
            return Json.O("title", ml.OnlineCount > 0 ? ml.OnlineCount + " online" + (ml.MemberCount > 0 ? " of " + ml.MemberCount : "") : "Members", "groups", groups);
        }

        // What someone is doing, for the card in the info panel; null if nothing. icon: the game's
        // own icon, for activities without pictures.
        public static JObj Activity(Session s, string userId, string icon)
        {
            var a = s.PresenceOf(userId).MainActivity;
            if (a == null) return null;
            var assets = a.Obj("assets");
            var times = a.Obj("timestamps");
            bool spotify = a.Str("name") == "Spotify" && a.Long("type") == 2;
            var lines = new List<object>();
            if (!spotify && a.Str("details") != null) lines.Add(a.Str("details"));
            string state = a.Str("state");
            var size = a.Obj("party") != null ? a.Obj("party").Arr("size") : null;
            if (size != null && size.Count == 2) state = (state ?? "In a party") + " (" + size[0] + " of " + size[1] + ")";
            if (state != null && !spotify) lines.Add(state);
            if (spotify && assets != null && assets.Str("large_text") != null) lines.Add("on " + assets.Str("large_text"));
            string app = a.Str("application_id");
            return Json.O("title", Presence.Describe(a), "lines", lines, "app", app,
                "pic", (assets != null ? PresenceManager.AssetUrl(app, assets.Str("large_image")) : null) ?? icon,
                "small", assets != null ? PresenceManager.AssetUrl(app, assets.Str("small_image")) : null,
                "start", times != null ? times.Long("start") : 0, "end", times != null ? times.Long("end") : 0);
        }

        public static JObj Call(VoiceCall v)
        {
            if (v == null) return null;
            var people = new List<object>();
            foreach (var id in v.Participants)
            {
                var p = Person(v.Session, id);
                VoiceState vs;
                v.Session.VoiceStates.TryGetValue(id, out vs);
                p["id"] = id;
                p["talking"] = v.IsSpeaking(id);
                p["me"] = v.Session.Me != null && id == v.Session.Me.Id;
                p["camera"] = v.HasCamera(id);
                p["screen"] = v.HasScreen(id);
                p["watching"] = v.IsWatching(id);
                p["live"] = v.IsLive(id);
                p["muted"] = vs != null && (vs.SelfMute || vs.Mute || vs.SelfDeaf || vs.Deaf);
                p["volume"] = Settings.GetInt("VoiceVolume." + id, 100);
                people.Add(p);
            }
            return Json.O("key", v.Session.TokenKey, "channel", v.ChannelId, "title", v.Title, "state", v.Error ?? (v.Securing ? "Securing the call…" : v.State),
                "connected", v.Connected, "ping", v.PingMs, "muted", v.Muted, "deaf", v.Deafened,
                "camera", v.CameraOn, "sharing", v.Sharing, "maxScreen", Native.Hosted ? 0L : (long)v.MaxScreenHeight, "code", v.Encrypted ? v.PrivacyCode : null, "people", people);
        }
    }
}
