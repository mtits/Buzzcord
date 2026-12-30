using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace Buzzcord
{
    // Download whole chat: every message, picture, video and file of a DM or group chat, back to the
    // first one, into the chat's saved folder, with a page that shows it all without the internet:
    //   Whole chat.html                 the page (ui\saved.*)
    //   Whole chat data\messages.jsonl  the messages as Discord sent them, one per line
    //   Whole chat data\state.json      how far it got, so it can go on after a stop or a crash
    //   Whole chat data\files.txt       which saved file belongs to which attachment
    //   Whole chat data\media\          emoji, stickers, profile pictures and link previews
    //   Whole chat data\pages\          the messages as the page shows them
    // Files go beside the ones Buzzcord saves by itself, and those aren't downloaded twice.
    // It asks Discord for 100 messages at a time with a pause in between, one chat at a time.
    public class ChatDownload
    {
        public static int PauseMs = 1000;        // at least this long between requests, and up to twice that
        const int PerPage = 500;

        public readonly Session Session;
        public readonly Channel Channel;
        public readonly string Title, Folder;
        public string State = "waiting";         // waiting, messages, page, done, stopped, failed
        public string Note;                      // why it's waiting or failed
        public int Messages, Files, Missing;
        public string Reached;                   // the day it has got back to
        public Action Progress = () => { };

        readonly CancellationTokenSource stop = new CancellationTokenSource();
        readonly HashSet<string> have = new HashSet<string>();                                 // message ids
        readonly Dictionary<string, string> files = new Dictionary<string, string>();          // attachment id -> file name
        readonly HashSet<string> names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);   // of files
        readonly Dictionary<string, JObj> missing = new Dictionary<string, JObj>();            // attachment id -> what couldn't be saved
        readonly HashSet<string> noMedia = new HashSet<string>();
        readonly Random random = new Random();
        HttpClient http;

        // Messages are read from the newest back. top: everything up to here is saved. While reading,
        // cursor is the oldest message reached and passTop the newest; both null when nothing is half done.
        string top, cursor, passTop;

        public ChatDownload(Session s, Channel c)
        {
            Session = s;
            Channel = c;
            Title = s.ChannelTitle(c);
            Folder = FolderFor(s, c);
        }

        public bool Active { get { return State == "waiting" || State == "messages" || State == "page"; } }
        string Data { get { return Path.Combine(Folder, "Whole chat data"); } }
        public string PagePath { get { return Path.Combine(Folder, "Whole chat.html"); } }
        string MessagesPath { get { return Path.Combine(Data, "messages.jsonl"); } }

        // The folder stays the same when a friend changes their name. Two chats with the same name
        // don't share one.
        static string FolderFor(Session s, Channel c)
        {
            string key = "ChatDownload." + s.TokenKey + "." + c.Id, folder = Settings.Get(key, "");
            if (folder.Length > 0 && Directory.Exists(folder)) return folder;
            folder = AutoSaver.FolderFor(s, c);
            var state = ReadState(folder);
            if (state != null && state.Str("channel") != c.Id) folder += " " + c.Id;
            return folder;
        }

        static JObj ReadState(string folder)
        {
            try { return Json.ParseObj(File.ReadAllText(Path.Combine(folder, "Whole chat data", "state.json"))); }
            catch (Exception) { return null; }
        }

        public void Stop() { stop.Cancel(); }
        public bool Stopping { get { return stop.IsCancellationRequested; } }
        public Task Wait(int ms) { return Task.Delay(ms, stop.Token); }

        // Throws when it's stopped or something goes wrong; running it again goes on from there.
        public async Task Run()
        {
            Note = null;
            State = "messages";
            Progress();
            Settings.Set("ChatDownload." + Session.TokenKey + "." + Channel.Id, Folder);
            Settings.Save();
            await Task.Run(() => Load());
            Progress();
            using (http = Api.NewHttp())
            {
                await RetryMissing();
                // Going on with a half-done pass misses what was sent since it began, so look once more.
                bool again = cursor != null;
                await Pass();
                if (again) await Pass();
            }
            State = "page";
            Progress();
            await MakePage();
            State = "done";
            Progress();
        }

        // ---- what's on disk ----

        void Load()
        {
            Directory.CreateDirectory(Path.Combine(Data, "media"));
            Directory.CreateDirectory(Path.Combine(Data, "pages"));
            have.Clear();
            files.Clear();
            names.Clear();
            missing.Clear();
            var state = ReadState(Folder) ?? new JObj();
            top = state.Str("top");
            cursor = state.Str("cursor");
            passTop = state.Str("passTop");
            foreach (var m in state.Objs("missing")) if (m.Str("id") != null) missing[m.Str("id")] = m;
            foreach (var line in Lines(MessagesPath)) have.Add(line.Id);
            if (have.Count == 0) top = cursor = passTop = null;   // the messages were deleted: start over
            string list = Path.Combine(Data, "files.txt");
            if (File.Exists(list))
                foreach (var line in File.ReadAllLines(list))
                {
                    int tab = line.IndexOf('\t');
                    if (tab > 0 && File.Exists(Path.Combine(Folder, line.Substring(tab + 1)))) files[line.Substring(0, tab)] = line.Substring(tab + 1);
                }
            foreach (var name in files.Values) names.Add(name);
            Count();
        }

        void Count()
        {
            Messages = have.Count;
            lock (files) { Files = files.Count; Missing = missing.Count; }
        }

        void SaveState()
        {
            var lost = new List<object>();
            lock (files) foreach (var m in missing.Values) lost.Add(m);
            string path = Path.Combine(Data, "state.json"), fresh = path + ".new";
            File.WriteAllText(fresh, Json.Write(Json.O("channel", Channel.Id, "title", Title, "top", top, "cursor", cursor, "passTop", passTop, "missing", lost)), new UTF8Encoding(false));
            if (File.Exists(path)) File.Replace(fresh, path, null); else File.Move(fresh, path);
        }

        static void Append(string path, string text)
        {
            using (var f = new FileStream(path, FileMode.OpenOrCreate, FileAccess.ReadWrite))
            {
                // A line cut short by a crash is closed first, so the next one stays whole.
                bool cut = false;
                if (f.Length > 0) { f.Seek(-1, SeekOrigin.End); cut = f.ReadByte() != '\n'; }
                f.Seek(0, SeekOrigin.End);
                var bytes = Encoding.UTF8.GetBytes((cut ? "\n" : "") + text);
                f.Write(bytes, 0, bytes.Length);
            }
        }

        struct Line { public string Id; public long At; public int Length; }

        // Where each message is in the file, without keeping them all in memory. Every line starts
        // with {"id":"123", ; one that doesn't end with } was cut short.
        static List<Line> Lines(string path)
        {
            var all = new List<Line>();
            if (!File.Exists(path)) return all;
            using (var f = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 1 << 16))
            {
                var head = new byte[40];
                long start = 0, at = 0;
                int n = 0, b, last = 0;
                while ((b = f.ReadByte()) >= 0)
                {
                    at++;
                    if (b != '\n') { if (n < head.Length) head[n++] = (byte)b; last = b; continue; }
                    var id = Regex.Match(Encoding.ASCII.GetString(head, 0, n), "^\\{\"id\":\"(\\d+)\"");
                    if (id.Success && last == '}') all.Add(new Line { Id = id.Groups[1].Value, At = start, Length = (int)(at - 1 - start) });
                    start = at;
                    n = last = 0;
                }
            }
            return all;
        }

        // ---- reading the chat ----

        async Task Pass()
        {
            while (true)
            {
                stop.Token.ThrowIfCancellationRequested();
                var raw = await Session.Api.Get("/channels/" + Channel.Id + "/messages?limit=100" + (cursor != null ? "&before=" + cursor : "")) as List<object>;
                stop.Token.ThrowIfCancellationRequested();
                var list = new List<JObj>();
                foreach (var o in raw ?? new List<object>()) if (o is JObj && ((JObj)o).Str("id") != null) list.Add((JObj)o);
                list.Sort((x, y) => Snowflake.Compare(y.Str("id"), x.Str("id")));
                bool end = list.Count == 0;
                var fresh = new List<JObj>();
                foreach (var m in list)
                {
                    if (top != null && Snowflake.Compare(m.Str("id"), top) <= 0) { end = true; break; }
                    fresh.Add(m);
                }
                if (fresh.Count > 0)
                {
                    // Files first: their links only work for about a day, so a stop here asks for these messages again.
                    await SaveFiles(fresh);
                    var sb = new StringBuilder();
                    foreach (var m in fresh)
                        if (have.Add(m.Str("id")))
                        {
                            var line = Json.O("id", m.Str("id"));
                            foreach (var kv in m) line[kv.Key] = kv.Value;
                            sb.Append(Json.Write(line)).Append('\n');
                        }
                    Append(MessagesPath, sb.ToString());
                    if (passTop == null) passTop = fresh[0].Str("id");
                    cursor = fresh[fresh.Count - 1].Str("id");
                    Reached = Snowflake.Time(cursor).ToString("MMM d, yyyy", CultureInfo.InvariantCulture);
                }
                if (end) break;
                SaveState();
                Count();
                Progress();
                await Task.Delay(PauseMs + random.Next(PauseMs + 1), stop.Token);
            }
            top = passTop ?? top;
            cursor = passTop = null;
            SaveState();
            Count();
            Progress();
        }

        // A forwarded message keeps its text and files in a copy of the original.
        static JObj Unwrap(JObj m)
        {
            foreach (var snap in m.Objs("message_snapshots"))
            {
                var inner = snap.Obj("message");
                if (inner == null) continue;
                var o = new JObj();
                foreach (var kv in m) o[kv.Key] = kv.Value;
                foreach (var k in new[] { "content", "attachments", "embeds", "sticker_items" }) if (inner.Has(k)) o[k] = inner[k];
                o["forwarded"] = true;
                return o;
            }
            return m;
        }

        async Task SaveFiles(List<JObj> list)
        {
            var work = new List<Func<Task>>();
            var media = new HashSet<string>();
            foreach (var x in list)
            {
                var m = Unwrap(x);
                foreach (var a in m.Objs("attachments"))
                {
                    if (a.Str("id") == null || a.Str("url") == null) continue;
                    var file = Json.O("id", a.Str("id"), "url", a.Str("url"), "name", AutoSaver.NameFor(m, a), "size", a.Long("size"));
                    work.Add(() => SaveFile(file));
                }
                Media(ModernModel.Message(Session, m), url => { media.Add(url); return null; });
            }
            foreach (var url in media) { string u = url; work.Add(() => SaveMedia(u)); }

            // Three at a time.
            int next = -1;
            Func<Task> worker = async () =>
            {
                for (int i; (i = Interlocked.Increment(ref next)) < work.Count; )
                {
                    stop.Token.ThrowIfCancellationRequested();
                    await work[i]();
                }
            };
            await Task.WhenAll(worker(), worker(), worker());
        }

        async Task SaveFile(JObj f)
        {
            string id = f.Str("id");
            lock (files) if (files.ContainsKey(id)) return;
            Func<string, bool> used = n => { lock (files) return names.Contains(n); };
            string name = await Try(() => AutoSaver.Fetch(http, id, f.Str("url"), Folder, f.Str("name"), f.Long("size"), used, stop.Token), f.Str("name"));
            lock (files)
            {
                if (name == null) missing[id] = f;
                else
                {
                    files[id] = name;
                    names.Add(name);
                    missing.Remove(id);
                    Append(Path.Combine(Data, "files.txt"), id + "\t" + name + "\n");
                }
            }
            Count();
            Progress();
        }

        async Task SaveMedia(string url)
        {
            string path = Path.Combine(Data, "media", MediaName(url));
            lock (files) if (noMedia.Contains(url)) return;
            if (File.Exists(path)) return;
            if (await Try(async () => { await Api.Download(http, url, path, stop.Token); return path; }, url) == null) lock (files) noMedia.Add(url);
        }

        // Three tries. Null if the file can't be had; a full disk or a stop ends the download instead.
        async Task<string> Try(Func<Task<string>> get, string what)
        {
            for (int n = 1; ; n++)
            {
                string problem;
                try { return await get(); }
                catch (Exception ex)
                {
                    var why = ex.GetBaseException();
                    if (stop.IsCancellationRequested) throw new OperationCanceledException();
                    if (IsDisk(why)) throw;
                    problem = why.Message;
                    if (why is Api.GoneException) n = 3;
                }
                if (n >= 3) { Program.Log("chat download: " + what + ": " + problem); return null; }
                await Task.Delay(PauseMs * n * 2, stop.Token);
            }
        }

        public static bool IsDisk(Exception ex)
        {
            int code = ex.HResult & 0xFFFF;
            return ex is UnauthorizedAccessException || ex is DirectoryNotFoundException || ex is PathTooLongException || ex is IOException && (code == 112 || code == 39);
        }

        // What couldn't be saved last time gets another chance, with links that work again.
        async Task RetryMissing()
        {
            var list = new List<JObj>(missing.Values);
            for (int i = 0; i < list.Count; i += 50)
            {
                var some = list.GetRange(i, Math.Min(50, list.Count - i));
                try
                {
                    var r = await Session.Api.Post("/attachments/refresh-urls", Json.O("attachment_urls", some.ConvertAll(f => (object)f.Str("url")))) as JObj;
                    if (r != null)
                        foreach (var u in r.Objs("refreshed_urls"))
                            foreach (var f in some) if (f.Str("url") == u.Str("original") && u.Str("refreshed") != null) f["url"] = u.Str("refreshed");
                }
                catch (ApiException ex) { Program.Log("chat download: fresh links: " + ex.Message); }
                foreach (var f in some) await SaveFile(f);
                SaveState();
                await Task.Delay(PauseMs, stop.Token);
            }
        }

        // ---- the page ----

        static string MediaName(string url)
        {
            string path = url.Split('?')[0], ext = Path.GetExtension(path.Substring(path.LastIndexOf('/') + 1)).ToLowerInvariant();
            if (url.Contains("format=webp")) ext = ".webp";
            if (Array.IndexOf(new[] { ".png", ".jpg", ".jpeg", ".gif", ".webp", ".mp4", ".webm" }, ext) < 0) ext = ".img";
            using (var sha = SHA256.Create())
                return BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(url)), 0, 10).Replace("-", "").ToLowerInvariant() + ext;
        }

        static readonly Regex Emoji = new Regex("<img class=\"e\" src=\"([^\"]+)\" alt=\"([^\"]*)\"[^>]*>", RegexOptions.Compiled);
        static readonly Regex AppLinks = new Regex("<a class=\"mention\" href=\"[^\"]*\">(.*?)</a>", RegexOptions.Compiled);

        // Hands every small picture of a message to swap and puts what it returns (or nothing) in
        // its place. Only Discord's own servers are asked: link previews come through its proxy.
        static void Media(JObj o, Func<string, string> swap)
        {
            Func<string, string> one = url =>
            {
                Uri u;
                if (url == null || !Uri.TryCreate(url, UriKind.Absolute, out u) || u.Scheme != "https") return null;
                return u.Host == "cdn.discordapp.com" || u.Host.EndsWith(".discordapp.net") ? swap(url) : null;
            };
            Func<string, string> html = text => text == null ? null : AppLinks.Replace(Emoji.Replace(text, x =>
            {
                string src = one(x.Groups[1].Value);
                return src != null ? "<img class=\"e\" src=\"" + src + "\" alt=\"" + x.Groups[2].Value + "\" title=\"" + x.Groups[2].Value + "\">" : x.Groups[2].Value;
            }), "<span class=\"mention\">$1</span>");
            o["pic"] = one(o.Str("pic"));
            o["html"] = html(o.Str("html"));
            foreach (var r in o.Objs("reactions")) r["pic"] = one(r.Str("pic"));
            foreach (var st in o.Objs("stickers")) st["src"] = one(st.Str("src"));
            foreach (var e in o.Objs("embeds"))
            {
                if (e.Has("src")) e["src"] = one(e.Str("src"));
                if (e.Obj("pic") != null) e.Obj("pic")["src"] = one(e.Obj("pic").Str("src"));
                e["html"] = html(e.Str("html"));
                foreach (var f in e.Objs("fields")) f["html"] = html(f.Str("html"));
            }
        }

        // One message for the page: everything it shows is a file in this folder.
        JObj ForPage(JObj raw)
        {
            var m = Unwrap(raw);
            var o = ModernModel.Message(Session, m);
            Media(o, url => File.Exists(Path.Combine(Data, "media", MediaName(url))) ? "Whole%20chat%20data/media/" + MediaName(url) : null);
            var ids = new Dictionary<string, string>();
            foreach (var a in m.Objs("attachments")) if (a.Str("url") != null) ids[a.Str("url")] = a.Str("id");
            foreach (var f in o.Objs("files"))
            {
                string id, name;
                f["src"] = ids.TryGetValue(f.Str("url") ?? "", out id) && id != null && files.TryGetValue(id, out name) ? Uri.EscapeDataString(name) : null;
                f.Remove("url");
                f.Remove("big");
            }
            foreach (var e in o.Objs("embeds")) { e.Remove("big"); if (e.Obj("pic") != null) { e.Obj("pic").Remove("big"); e.Obj("pic").Remove("url"); } }
            foreach (var k in new[] { "channel", "text", "canDelete", "ping", "blocked", "bot", "color" }) o.Remove(k);
            if (m.Bool("forwarded")) o["forwarded"] = true;
            return o;
        }

        async Task MakePage()
        {
            var lines = await Task.Run(() =>
            {
                var last = new Dictionary<string, Line>();
                foreach (var l in Lines(MessagesPath)) last[l.Id] = l;
                var sorted = new List<Line>(last.Values);
                sorted.Sort((x, y) => Snowflake.Compare(x.Id, y.Id));
                return sorted;
            });
            var pages = new List<object>();
            using (var f = new FileStream(MessagesPath, FileMode.OpenOrCreate, FileAccess.Read, FileShare.ReadWrite))
                for (int start = 0; start < lines.Count; start += PerPage)
                {
                    var some = new List<object>();
                    int end = Math.Min(lines.Count, start + PerPage);
                    for (int i = start; i < end; i++)
                    {
                        var bytes = new byte[lines[i].Length];
                        f.Seek(lines[i].At, SeekOrigin.Begin);
                        for (int got = 0, n; got < bytes.Length && (n = f.Read(bytes, got, bytes.Length - got)) > 0; ) got += n;
                        JObj m = null;
                        try { m = Json.ParseObj(Encoding.UTF8.GetString(bytes)); }
                        catch (Exception ex) { Program.Log("chat download: message " + lines[i].Id + ": " + ex.Message); }
                        if (m != null) some.Add(ForPage(m));
                        // Names come from the live session, so this stays on its thread, in small steps.
                        if (i % 25 == 24) await Task.Delay(1, stop.Token);
                    }
                    File.WriteAllText(Path.Combine(Data, "pages", pages.Count + ".js"), "page(" + pages.Count + "," + Json.Write(some) + ");", new UTF8Encoding(false));
                    pages.Add(Json.O("from", lines[start].Id, "to", lines[end - 1].Id, "n", some.Count));
                }
            var about = Json.O("title", Title, "account", Session.Me != null ? Session.Me.DisplayName : "", "group", Channel.IsGroup, "messages", lines.Count, "files", files.Count, "missing", missing.Count,
                "made", DateTime.Now.ToString("MMMM d, yyyy, h:mm tt", CultureInfo.InvariantCulture), "pages", pages);
            File.WriteAllText(Path.Combine(Data, "about.js"), "about(" + Json.Write(about) + ");", new UTF8Encoding(false));
            foreach (var name in new[] { "saved.js", "saved.css" }) File.WriteAllText(Path.Combine(Data, name), Resource(name), new UTF8Encoding(false));
            File.WriteAllText(PagePath, Resource("saved.html"), new UTF8Encoding(false));
        }

        static string Resource(string name)
        {
            using (var r = new StreamReader(typeof(ChatDownload).Assembly.GetManifestResourceStream("Buzzcord.ui." + name), Encoding.UTF8)) return r.ReadToEnd();
        }
    }

    // The chats being downloaded: one at a time, the rest wait their turn. Ones that weren't finished
    // go on when Buzzcord starts again. Everything here runs on the UI thread.
    public static class ChatDownloads
    {
        public static readonly List<ChatDownload> All = new List<ChatDownload>();
        public static event Action Changed;
        static bool running, closing;

        public static void Tell() { if (Changed != null) Changed(); }

        public static ChatDownload Find(Session s, string channelId) { return All.Find(d => d.Session == s && d.Channel.Id == channelId); }

        // The finished page of a chat, or null.
        public static string PageOf(Session s, Channel c)
        {
            string page = new ChatDownload(s, c).PagePath;
            return File.Exists(page) ? page : null;
        }

        public static ChatDownload Start(Session s, Channel c)
        {
            if (!c.IsPrivate) throw new InvalidOperationException("Only direct messages and group chats can be downloaded.");
            var d = Find(s, c.Id);
            if (d != null && d.Active) return d;
            if (d != null) All.Remove(d);
            d = new ChatDownload(s, c);
            d.Progress = Tell;
            All.Add(d);
            Remember();
            Tell();
            Next();
            return d;
        }

        public static void Cancel(ChatDownload d)
        {
            d.Stop();
            if (d.State == "waiting") { d.State = "stopped"; d.Note = null; }   // it isn't running, or only waiting for the connection
            Remember();
            Tell();
        }

        // Takes a finished one off the list; its files stay.
        public static void Dismiss(ChatDownload d)
        {
            if (d.Active) return;
            All.Remove(d);
            Tell();
        }

        // The account is signed out.
        public static void Forget(Session s)
        {
            foreach (var d in All.FindAll(x => x.Session == s)) { if (d.Active) Cancel(d); All.Remove(d); }
            Tell();
        }

        // Buzzcord is closing: stop, but go on next time.
        public static void Close()
        {
            closing = true;
            foreach (var d in All) d.Stop();
        }

        static void Remember()
        {
            var list = new List<string>();
            foreach (var d in All) if (d.Active && !d.Stopping) list.Add(d.Session.TokenKey + ":" + d.Channel.Id);
            // Accounts that haven't connected yet keep theirs.
            foreach (var old in Settings.Get("ChatDownloads", "").Split(','))
                if (old.Length > 0 && !list.Contains(old) && !All.Exists(d => old == d.Session.TokenKey + ":" + d.Channel.Id)) list.Add(old);
            Settings.Set("ChatDownloads", string.Join(",", list));
            Settings.Save();
        }

        // The account has connected.
        public static void Resume(Session s)
        {
            foreach (var x in Settings.Get("ChatDownloads", "").Split(','))
            {
                if (!x.StartsWith(s.TokenKey + ":")) continue;
                Channel c;
                if (s.PrivateChannels.TryGetValue(x.Substring(s.TokenKey.Length + 1), out c) && Find(s, c.Id) == null) Start(s, c);
            }
        }

        static async void Next()
        {
            if (running || closing) return;
            var d = All.Find(x => x.State == "waiting");
            if (d == null) return;
            running = true;
            int wait = 15;
            while (d.Active)
            {
                Exception ex = null;
                try { await d.Run(); }
                catch (Exception e) { ex = e.GetBaseException(); }
                if (ex == null) break;
                if (d.Stopping) { d.State = "stopped"; break; }
                Program.Log("chat download: " + ex.GetType().Name + ": " + ex.Message);
                var api = ex as ApiException;
                bool refused = api != null && api.Status < 500 && api.Status != 429;
                // Only what looks like a connection problem is worth another try.
                if (refused || ChatDownload.IsDisk(ex) || !(api != null || ex is HttpRequestException || ex is System.Net.WebException || ex is OperationCanceledException || ex is IOException || ex is TimeoutException || ex is System.Net.Sockets.SocketException))
                {
                    d.State = "failed";
                    d.Note = ex.Message;
                    break;
                }
                d.State = "waiting";
                d.Note = api != null && api.Status == 429 ? "Discord asked to slow down. Trying again soon." : "No connection. Trying again soon.";
                Tell();
                wait = Math.Min(wait * 2, 600);
                try { await d.Wait(ChatDownload.PauseMs * wait); }
                catch (OperationCanceledException) { d.State = "stopped"; }
            }
            running = false;
            if (closing) return;
            Remember();
            Tell();
            if (d.State == "done" || d.State == "failed") Announce(d);
            Next();
        }

        static void Announce(ChatDownload d)
        {
            if (Notifier.App == null || HiddenAccounts.Is(d.Session) || !Notifier.DecideFor(d.Session).Balloon) return;
            if (d.State == "done") Notifier.App.BalloonAction(6000, "Chat downloaded", d.Title + ": " + Summary(d) + ". Click to open it.", () => Open(d.PagePath));
            else Notifier.App.BalloonAction(6000, "Chat download stopped", d.Title + ": " + d.Note, () => { });
        }

        public static void Open(string page)
        {
            try { System.Diagnostics.Process.Start(page); }
            catch (Exception ex) { Program.Log("open " + page + ": " + ex.Message); }
        }

        static string N(int n, string one) { return n.ToString("N0", CultureInfo.InvariantCulture) + " " + one + (n == 1 ? "" : "s"); }

        public static string Summary(ChatDownload d)
        {
            return N(d.Messages, "message") + ", " + N(d.Files, "file") + (d.Missing > 0 ? ", " + N(d.Missing, "file") + " couldn't be saved" : "");
        }

        // One line for either layout.
        public static string Describe(ChatDownload d)
        {
            switch (d.State)
            {
                case "waiting": return d.Note ?? "Waiting for its turn";
                case "messages": return Summary(d) + (d.Reached != null ? ", back to " + d.Reached : "");
                case "page": return "Making the page. " + Summary(d);
                case "done": return Summary(d);
                case "failed": return d.Note;
                default: return "Stopped. " + Summary(d);
            }
        }
    }
}
