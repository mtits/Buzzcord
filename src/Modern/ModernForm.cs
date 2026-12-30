using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

namespace Buzzcord
{
    // The modern layout: one window for every account, drawn by the page in ui\ (built into the
    // exe). The page asks for things by name (Call below) and is told what changed; it never gets
    // the token, a file path, or a way to reach Discord except through this class. The buddy
    // lists stay alive but hidden: they still do alerts, auto-save, the archive and ringing.
    public partial class ModernForm : Form
    {
        const string Origin = "https://app.buzzcord.example/";
        internal const string Pictures = "https://cdn.discordapp.com https://media.discordapp.net https://images-ext-1.discordapp.net https://images-ext-2.discordapp.net";
        const string Policy = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob: https://i.scdn.co "
            + Pictures + "; media-src " + Pictures + "; base-uri 'none'; form-action 'none'";
        const string BuzzText = "BUZZ!!!";

        public static bool Chosen { get { return Settings.Get("Layout", "classic") == "modern"; } }

        class Account
        {
            public BuddyListForm Window;
            public Session Session;
            public readonly Dictionary<string, string> Previews = new Dictionary<string, string>();
            public HashSet<string> People = new HashSet<string>();   // everyone the last snapshot named
            public string OpenGuild, Sent;
            public bool Dirty = true;
            public Action Undo;
        }

        readonly AppContext app;
        readonly WebView2 view = new WebView2 { Dock = DockStyle.Fill };
        readonly List<Account> accounts = new List<Account>();
        readonly Timer push = new Timer { Interval = 350 };
        readonly StringBuilder outbox = new StringBuilder();
        readonly Dictionary<string, string> attached = new Dictionary<string, string>();   // id the page knows -> path
        // The conversation on screen, with Discord's own messages (edits arrive in pieces).
        Account openAccount;
        Channel openChannel;
        readonly Dictionary<string, JObj> open = new Dictionary<string, JObj>();
        DateTime lastTyping = DateTime.MinValue;
        bool pageReady, pageShowing, failed, membersDirty, callDirty = true;
        string pendingKey, pendingChannel;
        JObj pendingInbox;
        int badge = -1;

        public bool Exiting;

        public ModernForm(AppContext app)
        {
            this.app = app;
            Text = "Buzzcord";
            Icon = Icons.AppIcon(32);
            StartPosition = FormStartPosition.CenterScreen;
            MinimumSize = Dpi.S(420, 420);
            var area = Screen.PrimaryScreen.WorkingArea;
            Size = new Size(Math.Min(Dpi.S(Settings.GetInt("Modern.Width", 1120)), area.Width), Math.Min(Dpi.S(Settings.GetInt("Modern.Height", 760)), area.Height));
            if (Settings.GetBool("Modern.Maximized", false)) WindowState = FormWindowState.Maximized;
            Controls.Add(view);
            Theme.Attach(this, () => { Paper(); Event("theme", Theme.IsDark); });
            Paper();

            push.Tick += (s, e) => Push();
            Action all = () => { foreach (var a in accounts) a.Dirty = true; };
            Action call = () => { callDirty = true; all(); };
            Action<Session> one = s => { var a = Find(s); if (a != null) a.Dirty = true; };
            VoiceManager.Changed += call;
            PresenceManager.Instance.Changed += all;
            GroupOrder.Changed += SendSettings;
            Favorites.Changed += one;
            Action downloads = () => downloadsDirty = true;
            ChatDownloads.Changed += downloads;
            Notifier.HistoryChanged += one;
            FormClosed += (s, e) =>
            {
                VoiceManager.Changed -= call;
                PresenceManager.Instance.Changed -= all;
                GroupOrder.Changed -= SendSettings;
                Favorites.Changed -= one;
                ChatDownloads.Changed -= downloads;
                Notifier.HistoryChanged -= one;
                push.Dispose();
                CloseWindows();
                LeaveChat();
                while (accounts.Count > 0) { accounts[0].Undo(); accounts.RemoveAt(0); }
            };
            push.Start();
            var handle = Handle;   // so the page starts even while the window waits in the tray
            handle = view.Handle;
            StartPage();
        }

        void Paper()
        {
            BackColor = Theme.IsDark ? Color.FromArgb(0x1C, 0x19, 0x25) : Color.White;
            view.DefaultBackgroundColor = BackColor;
            Native.SetDarkTitleBar(Handle, Theme.IsDark);
        }

        // ---- accounts ----

        Account Find(Session s) { return accounts.Find(a => a.Session == s); }

        public void Attach(BuddyListForm w)
        {
            var s = w.Session;
            var a = new Account { Window = w, Session = s };
            accounts.Add(a);
            var handle = w.Handle;   // hidden, but it still owns message boxes and ends calls when closed

            Action dirty = () => a.Dirty = true;
            Action ready = () =>
            {
                a.Dirty = true;
                // Back after a lost connection: the chat on screen may have missed messages.
                if (a == openAccount) Event("again", null);
            };
            Action<string> state = x => a.Dirty = true;
            Action<string> presence = id =>
            {
                if (a.People.Contains(id)) a.Dirty = true;
                if (a == openAccount && openChannel.GuildId != null) membersDirty = true;
            };
            Action<JObj> created = m => NewMessage(a, m);
            Action<JObj> updated = m =>
            {
                JObj old;
                if (a != openAccount || !open.TryGetValue(m.Str("id") ?? "", out old)) return;
                foreach (var kv in m) old[kv.Key] = kv.Value;   // updates can be partial
                Changed(old);
            };
            Action<string, string> deleted = (cid, mid) => { if (a == openAccount && cid == openChannel.Id && open.Remove(mid)) Event("gone", mid); };
            Action<string, JObj> reaction = (t, d) =>
            {
                JObj m;
                if (a != openAccount || s.Me == null || !open.TryGetValue(d.Str("message_id") ?? "", out m)) return;
                Session.ApplyReaction(m, t, d, s.Me.Id);
                Changed(m);
            };
            Action<string, string> typing = (cid, uid) =>
            {
                if (s.Me != null && uid == s.Me.Id) return;
                // Server channels only when they're open: big servers type all the time.
                if (s.PrivateChannels.ContainsKey(cid) || a == openAccount && cid == openChannel.Id)
                    Event("typing", Json.O("key", s.TokenKey, "channel", cid, "user", uid, "name", s.NameOf(uid)));
            };
            Action<string> members = gid => { if (a == openAccount && gid == openChannel.GuildId) membersDirty = true; };

            s.Ready += ready; s.ListChanged += dirty; s.StateChanged += state; s.PresenceChanged += presence;
            s.MessageCreated += created; s.MessageUpdated += updated; s.MessageDeleted += deleted; s.ReactionChanged += reaction;
            s.Typing += typing; s.MemberListChanged += members; s.VoiceStateChanged += state; s.CallChanged += state;
            a.Undo = () =>
            {
                s.Ready -= ready; s.ListChanged -= dirty; s.StateChanged -= state; s.PresenceChanged -= presence;
                s.MessageCreated -= created; s.MessageUpdated -= updated; s.MessageDeleted -= deleted; s.ReactionChanged -= reaction;
                s.Typing -= typing; s.MemberListChanged -= members; s.VoiceStateChanged -= state; s.CallChanged -= state;
            };
            SendAccounts();
        }

        public void Detach(BuddyListForm w)
        {
            var a = Find(w.Session);
            if (a == null) return;
            if (a == openAccount) LeaveChat();
            a.Undo();
            accounts.Remove(a);
            SendAccounts();
        }

        // In the order the accounts are kept in.
        public void SortAccounts()
        {
            accounts.Sort((x, y) => app.Windows.IndexOf(x.Window).CompareTo(app.Windows.IndexOf(y.Window)));
            SendAccounts();
        }

        void SendAccounts()
        {
            Event("accounts", accounts.ConvertAll(a => (object)a.Session.TokenKey));
            downloadsDirty = true;
        }

        // The whole chats being downloaded, and the finished ones until they're put away.
        bool downloadsDirty;

        void SendDownloads()
        {
            downloadsDirty = false;
            var list = new List<object>();
            foreach (var d in ChatDownloads.All)
                if (Find(d.Session) != null)
                    list.Add(Json.O("key", d.Session.TokenKey, "id", d.Channel.Id, "title", d.Title, "active", d.Active && !d.Stopping, "done", d.State == "done", "text", ChatDownloads.Describe(d)));
            Event("downloads", list);
        }

        void NewMessage(Account a, JObj m)
        {
            string cid = m.Str("channel_id"), id = m.Str("id");
            var s = a.Session;
            var c = s.FindChannel(cid);
            if (c == null || id == null) return;
            var author = m.Obj("author");
            string by = author != null ? author.Str("id") : null;
            bool mine = s.Me != null && by == s.Me.Id;
            if (c.IsPrivate || Favorites.IsPinned(s, cid) || a.OpenGuild == c.GuildId || s.MentionCount(cid) > 0)
                a.Previews[cid] = s.IsBlocked(by) ? "Blocked message" : (mine ? "You: " : c.IsDm || by == null ? "" : s.NameOf(by) + ": ") + ModernModel.Plain(s, m);
            Event("stoptyping", Json.O("key", s.TokenKey, "channel", cid, "user", by));
            a.Dirty = true;
            if (!mine && c.IsPrivate && !s.IsBlocked(by) && m.Str("content") == BuzzText && Visible && Notifier.DecideFor(s).Sound) Shake();
            if (a != openAccount || cid != openChannel.Id) return;
            open[id] = m;
            Event("message", ModernModel.Message(s, m));
        }

        void Changed(JObj m) { Event("edit", ModernModel.Message(openAccount.Session, m)); }

        // ---- telling the page ----

        // Lines wait here and go out together; the page isn't told anything before it asked for "ready".
        void Post(string line)
        {
            if (!pageReady || IsDisposed) return;
            if (outbox.Length == 0) BeginInvoke((Action)Flush);
            outbox.Append(line).Append('\n');
        }

        void Flush()
        {
            if (outbox.Length == 0 || IsDisposed || view.CoreWebView2 == null) return;
            string all = outbox.ToString();
            outbox.Length = 0;
            view.CoreWebView2.PostWebMessageAsString(all);
        }

        void Event(string name, object value) { Post("ev|" + name + "|" + Json.Write(value)); }

        // Whatever changed since the last look, at most three times a second and never while hidden.
        void Push()
        {
            if (!pageReady || !pageShowing) return;
            foreach (var a in accounts) if (a.Dirty) SendState(a);
            if (downloadsDirty) SendDownloads();
            if (callDirty)
            {
                callDirty = false;
                Event("call", ModernModel.Call(VoiceManager.Current));
            }
            if (membersDirty && openChannel != null)
            {
                membersDirty = false;
                Event("members", ModernModel.Members(openAccount.Session, openChannel));
            }
        }

        void SendState(Account a)
        {
            a.Dirty = false;
            var o = ModernModel.Account(a.Session, a.Previews, a.OpenGuild);
            var people = o.Obj("people");
            if (people != null) a.People = new HashSet<string>(people.Keys);
            string json = Json.Write(o);
            if (json == a.Sent) return;
            a.Sent = json;
            Post("ev|state|" + json);
        }

        static readonly string[] Toggles = { "QuietWhileGaming", "SignInAlerts", "Sounds", "AutoSaveDMs", "AutoSaveGroups", "AutoSaveAvatars", "ArchiveChats", "DetectGames", "AutoUpdate" };

        void SendSettings() { Event("settings", SettingsNow()); }

        static JObj SettingsNow()
        {
            var o = Json.O("theme", Theme.Mode, "startup", AppContext.StartsWithWindows, "saveFolder", Settings.SaveFolder, "away", AutoAway.Minutes, "awayChoices", new List<object>(Array.ConvertAll(AutoAway.Choices, x => (object)x)),
                "awayLocked", AutoAway.WhenLocked, "closed", Settings.Get("Modern.Closed", "Offline"), "tab", Settings.Get("Modern.Tab", "All"), "info", Settings.GetBool("ShowMembers", true), "version", Program.Version);
            foreach (var k in Toggles) o[k] = Settings.GetBool(k, true);
            var order = new List<object>();
            foreach (var k in GroupOrder.Current) order.Add(Json.O("id", k, "name", GroupOrder.Label(k)));
            o["order"] = order;
            return o;
        }

        // ---- the window ----

        // Hidden or minimized, nothing is drawn, so nothing is sent; the page catches up when shown.
        void Showing()
        {
            bool now = Visible && WindowState != FormWindowState.Minimized;
            if (now == pageShowing) return;
            pageShowing = now;
            if (!now) StopMic();
            try
            {
                if (view.CoreWebView2 != null)
                    view.CoreWebView2.MemoryUsageTargetLevel = now ? CoreWebView2MemoryUsageTargetLevel.Normal : CoreWebView2MemoryUsageTargetLevel.Low;
            }
            catch (Exception) { }   // older WebView2 runtimes don't have it
            Push();
        }

        protected override void OnVisibleChanged(EventArgs e) { base.OnVisibleChanged(e); Showing(); }
        protected override void OnResize(EventArgs e) { base.OnResize(e); Showing(); }

        public void ShowWindow()
        {
            Show();
            if (WindowState == FormWindowState.Minimized) WindowState = Settings.GetBool("Modern.Maximized", false) ? FormWindowState.Maximized : FormWindowState.Normal;
            Activate();
            view.Focus();
        }

        public void ShowAccount(Session s)
        {
            ShowWindow();
            Event("account", s.TokenKey);
        }

        public void OpenChat(Session s, string channelId)
        {
            ShowWindow();
            if (pageReady) Event("open", Json.O("key", s.TokenKey, "channel", channelId));
            else { pendingKey = s.TokenKey; pendingChannel = channelId; }
        }

        // The page's own Unread / Mentions / Notifications panel. s: null keeps the account on screen.
        public void ShowInbox(Session s, string tab)
        {
            ShowWindow();
            var o = Json.O("key", s != null ? s.TokenKey : null, "tab", tab);
            if (pageReady) Event("inbox", o); else pendingInbox = o;
        }

        // Every unread chat on every account, with its newest messages.
        async Task<object> Unread()
        {
            var waiting = new List<Task<JObj>>();
            foreach (var a in accounts)
                foreach (var e in a.Session.UnreadEntries())
                    if (waiting.Count < 40) waiting.Add(UnreadRow(a.Session, e.Key, e.Value));
            return new List<object>(await Task.WhenAll(waiting));
        }

        static async Task<JObj> UnreadRow(Session s, string channelId, int count)
        {
            return ModernModel.UnreadRow(s, channelId, count, await UnreadForm.Fetch(s, channelId, count));
        }

        // The chat is on screen and this window is in front: its messages count as seen.
        public bool IsReading(Session s, string channelId)
        {
            return openAccount != null && openAccount.Session == s && openChannel.Id == channelId && Form.ActiveForm == this;
        }

        public void SetBadge(int count)
        {
            if (count == badge) return;
            badge = count;
            Text = count > 0 ? "(" + count + ") Buzzcord" : "Buzzcord";
            if (count <= 0) { Native.SetOverlay(this, null, null); return; }
            using (var icon = Icons.CountBadge(count)) Native.SetOverlay(this, icon, count + " unread");
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (WindowState != FormWindowState.Minimized) Settings.SetBool("Modern.Maximized", WindowState == FormWindowState.Maximized);
            if (WindowState == FormWindowState.Normal)
            {
                Settings.SetInt("Modern.Width", (int)Math.Round(Width / Dpi.Scale));
                Settings.SetInt("Modern.Height", (int)Math.Round(Height / Dpi.Scale));
            }
            Settings.Save();
            if (!Exiting && e.CloseReason == CloseReason.UserClosing)
            {
                e.Cancel = true;   // like the buddy list: still signed in, in the tray
                Hide();
                app.HintTray();
                return;
            }
            base.OnFormClosing(e);
        }

        void Shake()
        {
            if (WindowState == FormWindowState.Normal)
            {
                var origin = Location;
                var t = new Timer { Interval = 25 };
                int step = 0;
                t.Tick += (o, e) =>
                {
                    bool done = ++step > 16 || IsDisposed;
                    if (done) t.Dispose();
                    if (!IsDisposed) Location = done ? origin : new Point(origin.X + Dpi.S(step % 2 == 0 ? 8 : -8), origin.Y + Dpi.S(step % 4 < 2 ? 4 : -4));
                };
                t.Start();
            }
            Sounds.Ding();
        }

        // ---- the page ----

        async void StartPage()
        {
            try
            {
                CaptchaForm.UseLoader();
                var env = await CoreWebView2Environment.CreateAsync(null, Path.Combine(Settings.Folder, "WebView2-modern"),
                    new CoreWebView2EnvironmentOptions("--autoplay-policy=no-user-gesture-required"));   // GIFs, which are silent videos
                await view.EnsureCoreWebView2Async(env);
                if (IsDisposed) return;
                var core = view.CoreWebView2;
                core.Settings.AreDevToolsEnabled = Settings.GetBool("DevTools", false);
                core.Settings.IsStatusBarEnabled = false;
                core.Settings.IsPasswordAutosaveEnabled = false;
                core.Settings.IsGeneralAutofillEnabled = false;
                core.Settings.AreBrowserAcceleratorKeysEnabled = false;
                view.ZoomFactor = Settings.GetInt("TextSize", 100) / 100.0;
                core.AddWebResourceRequestedFilter(Origin + "*", CoreWebView2WebResourceContext.All);
                core.WebResourceRequested += (s, e) => e.Response = Serve(env, new Uri(e.Request.Uri).AbsolutePath.TrimStart('/'), Policy);
                core.WebMessageReceived += Received;
                // The page never leaves the app: links open in the normal browser.
                core.NavigationStarting += (s, e) => { if (!e.Uri.StartsWith(Origin)) { e.Cancel = true; OpenWeb(e.Uri); } };
                core.NewWindowRequested += (s, e) => { e.Handled = true; OpenWeb(e.Uri); };
                core.PermissionRequested += (s, e) => e.State = CoreWebView2PermissionState.Deny;
                core.ProcessFailed += (s, e) =>
                {
                    Program.Log("modern page: " + e.ProcessFailedKind);
                    if (e.ProcessFailedKind == CoreWebView2ProcessFailedKind.RenderProcessExited) { pageReady = false; core.Reload(); }
                };
                core.Navigate(Origin + "index.html");
            }
            catch (Exception ex)
            {
                if (IsDisposed || failed) return;
                failed = true;
                Program.Log("modern layout: " + ex);
                MessageBox.Show("The modern layout needs Microsoft Edge WebView2, and it didn't start:\n" + ex.GetBaseException().Message + "\n\nBuzzcord goes back to the classic layout.", "Buzzcord");
                app.SetLayout(false);
            }
        }

        static readonly Dictionary<string, string> Types = new Dictionary<string, string> { { ".html", "text/html" }, { ".js", "text/javascript" }, { ".css", "text/css" } };

        // A file of the page, or null. Public for the self-test.
        public static Stream PageFile(string name) { return Assembly.GetExecutingAssembly().GetManifestResourceStream("Buzzcord.ui." + name); }

        internal static CoreWebView2WebResourceResponse Serve(CoreWebView2Environment env, string name, string policy)
        {
            string type;
            var file = Types.TryGetValue(Path.GetExtension(name), out type) ? PageFile(name) : null;
            if (file == null) return env.CreateWebResourceResponse(null, 404, "Not Found", "");
            return env.CreateWebResourceResponse(file, 200, "OK", "Content-Type: " + type + "; charset=utf-8\nCache-Control: no-store\nContent-Security-Policy: " + policy);
        }

        static void OpenWeb(string url)
        {
            if (ModernModel.IsWeb(url)) Program.OpenUrl(url);
        }

        async void Received(object sender, CoreWebView2WebMessageReceivedEventArgs e)
        {
            if (!e.Source.StartsWith(Origin)) return;
            var m = Json.ParseObj(e.TryGetWebMessageAsString());
            var files = new List<string>();
            if (m.Str("fn") == "drop")
                foreach (var o in e.AdditionalObjects) { var f = o as CoreWebView2File; if (f != null) files.Add(f.Path); }
            object result;
            try
            {
                result = files.Count > 0 ? AttachFiles(files) : await Call(m.Str("fn"), m.Arr("args") ?? new List<object>());
            }
            catch (Exception ex)
            {
                Program.Log("modern " + m.Str("fn") + ": " + ex.GetBaseException().Message);
                result = Json.O("error", Blocking.Reason(ex));
            }
            Post("ret|" + m.Long("id") + "|" + Json.Write(result));
        }

        // ---- what the page can ask for ----

        async Task<object> Call(string fn, List<object> args)
        {
            // The page's null stays null: as empty text it ends up in Discord's addresses ("&guild_id=").
            Func<int, string> str = i => i < args.Count && args[i] != null ? Convert.ToString(args[i], CultureInfo.InvariantCulture) : null;
            Func<int, bool> yes = i => i < args.Count && args[i] is bool && (bool)args[i];
            switch (fn)
            {
                case "ready":
                    pageReady = true;
                    callDirty = true;
                    LeaveChat();
                    foreach (var x in accounts) { x.Dirty = true; x.Sent = null; }
                    SendAccounts();
                    foreach (var x in accounts) SendState(x);
                    if (pendingChannel != null) Event("open", Json.O("key", pendingKey, "channel", pendingChannel));
                    if (pendingInbox != null) Event("inbox", pendingInbox);
                    pendingKey = pendingChannel = null;
                    pendingInbox = null;
                    AskAgain();
                    return Json.O("settings", SettingsNow(), "dark", Theme.IsDark);
                case "log": Program.Log("modern page: " + (str(0) ?? "").Substring(0, Math.Min(400, (str(0) ?? "").Length))); return true;
                case "openUrl": OpenWeb(str(0)); return true;
                case "set": return Set(str(0), str(1));
                case "do": BeginInvoke((Action)(() => Do(str(0)))); return true;   // after this call: these can open windows that wait
                case "pick":
                    using (var d = new OpenFileDialog { Multiselect = true, Title = "Send files", Filter = "All files|*.*|Pictures and videos|*.png;*.jpg;*.jpeg;*.gif;*.webp;*.mp4;*.mov;*.webm" })
                        return d.ShowDialog(this) == DialogResult.OK ? AttachFiles(d.FileNames) : AttachFiles(new string[0]);
                case "paste": return AttachFiles(await PasteFiles());
                case "detach": attached.Remove(str(0)); return true;
                case "close": LeaveChat(); return true;
                case "unread": return await Unread();
                case "hangup": VoiceManager.Leave(); return true;
                case "video":
                    string what = args.Count > 0 ? args[0] as string : null;
                    if (what == "camera" || what == "screen") CallWindow.Toggle(VoiceManager.Current, what == "screen");
                    else CallWindow.Open(VoiceManager.Current, what, args.Count > 1 ? args[1] as string : null);
                    return true;
                case "mute": if (VoiceManager.Current != null) VoiceManager.Current.SetMuted(!VoiceManager.Current.Muted); return true;
                case "deafen": if (VoiceManager.Current != null) VoiceManager.Current.SetDeafened(!VoiceManager.Current.Deafened); return true;
                case "volume": if (VoiceManager.Current != null) VoiceManager.Current.SetVolume(str(0), Math.Max(0, Math.Min(200, int.Parse(str(1))))); return true;
            }

            var own = await CallWindows(fn, args);
            if (own != NotMine) return own;

            // Everything else is about one account.
            var a = accounts.Find(x => x.Session.TokenKey == str(0));
            if (a == null) throw new InvalidOperationException("That account isn't signed in anymore.");
            var s = a.Session;
            string id = str(1);
            switch (fn)
            {
                case "guild":   // answers with the channel to show: the last one opened there, or the first
                    a.OpenGuild = id;
                    SendState(a);
                    Guild into;
                    return id != null && s.Guilds.TryGetValue(id, out into) ? ModernModel.StartChannel(s, into) : null;
                case "order":
                    var keys = new List<string>();
                    for (int i = 1; i < args.Count; i++) keys.Add(str(i));   // args[0] is the account on screen, not part of the order
                    app.OrderAccounts(keys);
                    SortAccounts();
                    return true;
                case "find": return ModernModel.FindChannels(s, (id ?? "").TrimStart('#'), a.Previews);
                case "readGuild":
                    Guild g;
                    if (s.Guilds.TryGetValue(id, out g)) foreach (var c in g.Channels.Values) if (c.IsText) s.MarkRead(c);
                    return true;
                case "status": s.SetStatus(str(1)); a.Dirty = true; return true;
                case "custom": s.SetCustomStatus(str(1)); a.Dirty = true; return true;
                case "shares": PresenceManager.Instance.SetShares(s, yes(1)); a.Dirty = true; return true;
                case "hiddenGame": BeginInvoke((Action)a.Window.ExplainHiddenGame); return true;
                case "mentions":
                    var page = new List<JObj>();
                    var found = AlertsForm.MentionsForTest != null ? AlertsForm.MentionsForTest(id)
                        : await s.Api.Get("/users/@me/mentions?limit=25&roles=true&everyone=true" + (id != null ? "&before=" + id : "")) as List<object>;
                    foreach (var o in found ?? new List<object>()) if (o is JObj) page.Add((JObj)o);
                    return Json.O("list", ModernModel.Mentions(s, page), "more", page.Count == 25);
                case "alerts":
                    var log = ModernModel.Alerts(s);
                    Notifier.MarkSeen(s);
                    return log;
                case "clearAlerts": Notifier.Clear(s); return true;
                case "readUnread": UnreadForm.MarkRead(s, id, null); return true;
                case "pinServer": Favorites.SetServerPinned(s, id, yes(2)); return true;
                case "savedAll": BuddyListForm.OpenFolder(Path.Combine(Settings.SaveFolder, AutoSaver.Clean(s.Me != null ? s.Me.Username : ""))); return true;
                case "hide": BeginInvoke((Action)(() => app.HideAccount(a.Window))); return true;   // after this call
                case "signOut": BeginInvoke((Action)(() => app.RemoveAccount(a.Window, "signed out from the modern layout"))); return true;
                case "person": return Person(s, id, await PresenceManager.AppIconUrl(AppOf(s, id)));
                case "about": return await About(s, id, str(2));
                case "picture": ProfileForm.OpenPicture(s, id); return true;
                case "pictures": BuddyListForm.OpenFolder(ProfileForm.PictureFolder(s, s.GetUser(id))); return true;
                case "game":   // on or off one of my own game lists; answers with what went wrong, if anything
                    return await GameBoard.Update(s, id, str(2), yes(3));
                case "dm": return ModernModel.Chat(s, await s.OpenDm(id), a.Previews);
                case "add": await s.SendFriendRequest(id); return true;
                case "accept": await s.AddOrAcceptFriend(id, "Friends"); return true;
                case "remove": await s.RemoveRelationship(id, "Friends"); return true;   // a friend, or a request either way
                case "block": await s.Block(id, "Friends"); return true;
                case "unblock": await s.Unblock(id, "Friends"); return true;
            }

            var ch = s.FindChannel(id);
            if (ch == null) throw new InvalidOperationException("That chat isn't there anymore.");
            switch (fn)
            {
                case "open":
                    EnterChat(a, ch);
                    var info = ModernModel.Chat(s, ch, a.Previews);
                    info["canSend"] = s.CanSend(ch);
                    info["emoji"] = ServerEmoji(s.GuildOf(ch));
                    info["readTo"] = ReadTo(s, ch);
                    return info;
                case "history": return await History(a, ch, str(2), str(3));
                case "search": return await Search(s, ch, str(2), yes(3), (int)long.Parse(str(4) ?? "0"));
                case "read": s.MarkRead(ch); return true;
                case "typing":
                    if (DateTime.UtcNow - lastTyping < TimeSpan.FromSeconds(8)) return true;
                    lastTyping = DateTime.UtcNow;
                    await s.Api.Post("/channels/" + ch.Id + "/typing", null);
                    return true;
                case "send": await Send(s, ch, str(2), str(3), args.Count > 4 ? args[4] as List<object> : null); return true;
                case "buzz": await s.Api.SendMessage(ch.Id, BuzzText, null, null); return true;
                case "edit": await s.Api.Patch("/channels/" + ch.Id + "/messages/" + str(2), Json.O("content", str(3))); return true;
                case "delete": await s.Api.Delete("/channels/" + ch.Id + "/messages/" + str(2)); return true;
                case "react":
                    string path = "/channels/" + ch.Id + "/messages/" + str(2) + "/reactions/" + Uri.EscapeDataString(str(3)) + "/@me?location=Message";
                    if (yes(4)) await s.Api.Put(path + "&type=0", null);
                    else await s.Api.Delete(path + "&burst=false");
                    return true;
                case "members": return ModernModel.Members(s, ch);
                case "pin": Favorites.SetPinned(s, ch.Id, yes(2)); return true;
                case "follow": Favorites.SetFollowed(s, ch.Id, yes(2)); return true;
                case "closeDm":
                    if (Blocking.CanRemoveFromRecent(s, ch, true)) await s.CloseDm(ch);
                    return true;
                case "saved": BuddyListForm.OpenFolder(AutoSaver.FolderFor(s, ch)); return true;
                case "downloaded": return ChatDownloads.PageOf(s, ch) != null;
                case "download": ChatDownloads.Start(s, ch); return true;
                case "downloadStop": case "downloadHide": case "downloadOpen":
                    var dl = ChatDownloads.Find(s, ch.Id);
                    if (fn == "downloadOpen") { string saved = ChatDownloads.PageOf(s, ch); if (saved != null) ChatDownloads.Open(saved); }
                    else if (dl != null && fn == "downloadStop") ChatDownloads.Cancel(dl);
                    else if (dl != null) ChatDownloads.Dismiss(dl);
                    return true;
                case "call": await VoiceManager.Join(s, ch); return true;
                case "videoCall":
                    await VoiceManager.Join(s, ch);
                    if (VoiceManager.IsIn(s, ch.Id) && !VoiceManager.Current.CameraOn) CallWindow.Open(VoiceManager.Current, "camera");
                    return true;
            }
            throw new ArgumentException("unknown function " + fn);
        }

        static object Set(string key, string value)
        {
            bool on = value == "1";
            if (key == "theme" && Array.IndexOf(new[] { "system", "light", "dark" }, value) >= 0) Theme.SetMode(value);
            else if (key == "startup") AppContext.SetStartWithWindows(on);
            else if (key == "away") AutoAway.Minutes = int.Parse(value);
            else if (key == "awayLocked") AutoAway.WhenLocked = on;
            else if (key == "info") Settings.SetBool("ShowMembers", on);
            else if (key == "closed" || key == "tab") Settings.Set(key == "tab" ? "Modern.Tab" : "Modern.Closed", value);
            else if (Array.IndexOf(Toggles, key) >= 0) Settings.SetBool(key, on);
            else throw new ArgumentException("unknown setting " + key);
            Settings.Save();
            if (key == "DetectGames") { PresenceManager.Instance.Detector.Enabled = on; PresenceManager.Instance.Detector.Scan(); }
            return SettingsNow();
        }

        // What isn't a question the page waits for.
        void Do(string what)
        {
            switch (what)
            {
                case "classic": app.SetLayout(false); break;
                case "addAccount": app.AddAccount(); break;
                case "unread": UnreadForm.Open(app); break;
                case "update": app.CheckForUpdates(true); break;
                case "log": BuddyListForm.OpenFolder(Settings.Folder); break;
                case "saveFolder":
                    using (var d = new FolderBrowserDialog { SelectedPath = Settings.SaveFolder, Description = "Where should Buzzcord save files from DMs?" })
                        if (d.ShowDialog(this) == DialogResult.OK) { Settings.Set("SaveFolder", d.SelectedPath); Settings.Save(); SendSettings(); }
                    break;
                case "exit": app.ExitAll(); break;
            }
        }

        static string AppOf(Session s, string userId)
        {
            var act = s.PresenceOf(userId).MainActivity;
            return act != null ? act.Str("application_id") : null;
        }

        static JObj Person(Session s, string id, string icon)
        {
            var o = ModernModel.Person(s, id);
            int rel;
            o["id"] = id;
            o["relation"] = s.Relationships.TryGetValue(id, out rel) ? rel : 0;
            o["me"] = s.Me != null && id == s.Me.Id;
            o["activity"] = ModernModel.Activity(s, id, icon);
            o["app"] = AppOf(s, id);
            o["since"] = Snowflake.Time(id).ToString("MMMM d, yyyy");
            return o;
        }

        // The rest of a profile. Discord may refuse it; the panel then says why under what it already shows.
        static async Task<JObj> About(Session s, string id, string guildId)
        {
            JObj p;
            try { p = await ProfileForm.Fetch(s, id, guildId); }
            catch (Exception ex)
            {
                Program.Log("modern about: " + ex.GetBaseException().Message);
                return Json.O("problem", ProfileForm.Problem(ex));
            }
            if (p == null) return Json.O("problem", "Discord sent an empty profile.");
            var pictures = ProfileForm.SavePictures(s, id, guildId, p);   // logs its own failures
            await GameBoard.FetchAll(new List<string>(GameBoard.GameIds(p.Arr("widgets"))));
            return ModernModel.About(s, p, id, guildId);
        }

        // Static ones only: sending animated emoji needs Nitro.
        static List<object> ServerEmoji(Guild g)
        {
            var list = new List<object>();
            if (g != null)
                foreach (var e in g.Emojis)
                    if (!e.Bool("animated") && e.Str("id") != null) list.Add(Json.O("id", e.Str("id"), "name", e.Str("name")));
            return list;
        }

        // ---- the open chat ----

        void EnterChat(Account a, Channel c)
        {
            if (a == openAccount && c == openChannel) return;
            LeaveChat();
            openAccount = a;
            openChannel = c;
            lastTyping = DateTime.MinValue;
            if (c.GuildId == null) return;
            a.Session.SubscribeMembers(c);
            ModernModel.RememberChannel(a.Session, c);
        }

        void LeaveChat()
        {
            if (openChannel != null && openChannel.GuildId != null) openAccount.Session.UnsubscribeMembers(openChannel);
            openAccount = null;
            openChannel = null;
            open.Clear();
            attached.Clear();
        }

        // The last message already read, for the "New messages" line; null when there's nothing new.
        static string ReadTo(Session s, Channel c)
        {
            string read;
            return s.IsUnread(c) && s.ReadStates.TryGetValue(c.Id, out read) ? read : null;
        }

        // where: "" for the newest, or "before", "after", "around" a message.
        async Task<object> History(Account a, Channel c, string where, string id)
        {
            var s = a.Session;
            string q = "/channels/" + c.Id + "/messages?limit=50" + (string.IsNullOrEmpty(where) ? "" : "&" + where + "=" + id);
            var raw = await s.Api.Get(q) as List<object> ?? new List<object>();
            var list = new List<JObj>();
            foreach (var o in raw) if (o is JObj) list.Add((JObj)o);
            list.Sort((x, y) => Snowflake.Compare(x.Str("id"), y.Str("id")));
            var result = new List<object>();
            foreach (var m in list)
            {
                if (m.Str("channel_id") == null) m["channel_id"] = c.Id;
                AutoSaver.Consider(s, m);
                if (string.IsNullOrEmpty(where)) Archive.Consider(s, m);
                if (a == openAccount && c == openChannel) open[m.Str("id")] = m;
                result.Add(ModernModel.Message(s, m));
            }
            return Json.O("messages", result, "full", raw.Count >= 50);
        }

        async Task<object> Search(Session s, Channel c, string text, bool everywhere, int offset)
        {
            string path = (c.GuildId != null ? "/guilds/" + c.GuildId : "/channels/" + c.Id) + "/messages/search?content=" + Uri.EscapeDataString(text)
                + (c.GuildId != null && !everywhere ? "&channel_id=" + c.Id : "") + (offset > 0 ? "&offset=" + offset : "");
            var r = await s.Api.Get(path) as JObj;
            var groups = r != null ? r.Arr("messages") : null;
            if (groups == null) throw new InvalidOperationException("Discord is still indexing this chat. Try again in a few seconds.");
            var hits = new List<object>();
            foreach (var g in groups)
            {
                JObj hit = null;
                foreach (var o in g as List<object> ?? new List<object>())
                {
                    var m = o as JObj;
                    if (m != null && (hit == null || m.Bool("hit"))) hit = m;
                }
                if (hit == null) continue;
                var where = s.FindChannel(hit.Str("channel_id"));
                var v = ModernModel.Message(s, hit);
                v["plain"] = ModernModel.Plain(s, hit);
                v["where"] = where != null && where != c ? "#" + where.Name : null;
                hits.Add(v);
            }
            return Json.O("hits", hits, "total", r.Long("total_results"), "next", offset + groups.Count);
        }

        async Task Send(Session s, Channel c, string text, string replyTo, List<object> ids)
        {
            text = (text ?? "").TrimEnd();
            var paths = new List<string>();
            foreach (var x in ids ?? new List<object>())
            {
                string p;
                if (attached.TryGetValue(Convert.ToString(x, CultureInfo.InvariantCulture), out p)) paths.Add(p);
            }
            if (text.Length == 0 && paths.Count == 0) return;
            // Checked again: a file may have changed since it was attached.
            var ctx = s.UploadContextFor(c);
            var check = Uploads.Check(0, paths.ConvertAll(p => Uploads.Candidate.FromPath(p)), ctx);
            if (check.Notes.Count > 0) throw new InvalidOperationException(string.Join("\n", check.Notes));

            var uploaded = new List<JObj>();
            long total = 0, done = 0;
            foreach (var p in paths) total += new FileInfo(p).Length;
            var ui = System.Threading.SynchronizationContext.Current;
            try
            {
                for (int i = 0; i < paths.Count; i++)
                {
                    long size = new FileInfo(paths[i]).Length, before = done;
                    int last = -1;
                    uploaded.Add(await s.Api.UploadFile(c.Id, paths[i], i, p =>
                    {
                        int pct = total > 0 ? (int)((before + p * size) * 100 / total) : 100;
                        if (pct == last) return;
                        last = pct;
                        ui.Post(_ => Event("upload", pct), null);
                    }));
                    done += size;
                }
                await s.Api.SendMessage(c.Id, text, string.IsNullOrEmpty(replyTo) ? null : replyTo, uploaded);
            }
            catch (Exception ex)
            {
                if (!Uploads.IsTooLarge(ex)) throw;
                Program.Log("upload refused as too big in " + c.Id + ": " + ex.GetBaseException().Message);
                throw new InvalidOperationException(Uploads.Refused(ctx));
            }
            foreach (var x in ids ?? new List<object>()) attached.Remove(Convert.ToString(x, CultureInfo.InvariantCulture));
        }

        // ---- files to send ----

        // Checks new files against Discord's limits and gives the page an id for each one, never
        // the path: only files picked, pasted or dropped here can be sent.
        JObj AttachFiles(IEnumerable<string> paths)
        {
            var list = new List<object>();
            if (openChannel == null) return Json.O("files", list, "notes", list);
            var files = new List<string>(paths);
            var check = Uploads.Check(attached.Count, files.ConvertAll(p => Uploads.Candidate.FromPath(p)), openAccount.Session.UploadContextFor(openChannel));
            foreach (int i in check.Accepted)
            {
                string id = Guid.NewGuid().ToString("N"), thumb = null;
                attached[id] = files[i];
                using (var b = AttachmentTray.Thumbnail(files[i], 96))
                    if (b != null)
                        using (var ms = new MemoryStream())
                        {
                            b.Save(ms, System.Drawing.Imaging.ImageFormat.Png);
                            thumb = "data:image/png;base64," + Convert.ToBase64String(ms.ToArray());
                        }
                list.Add(Json.O("id", id, "name", Path.GetFileName(files[i]), "size", Uploads.Size(new FileInfo(files[i]).Length), "thumb", thumb));
            }
            return Json.O("files", list, "notes", check.Notes.ConvertAll(n => (object)n));
        }

        // The same rules as the classic chat window: files stay files, a copied picture keeps its
        // own format (a GIF stays animated, fetched from its page when the clipboard has only a still).
        static async Task<List<string>> PasteFiles()
        {
            var files = new List<string>();
            var data = Clipboard.GetDataObject();
            if (data == null) return files;
            var formats = new List<string>(data.GetFormats(false));
            string src = formats.Contains(PastePick.Html) ? PastePick.ImageSrc(data.GetData(PastePick.Html) as string) : null;
            var choice = PastePick.Choose(formats, Clipboard.ContainsText() ? Clipboard.GetText() : null, src);
            if (choice.Kind == PastePick.Kind.Text) return files;
            if (choice.Kind == PastePick.Kind.Files)
            {
                foreach (var f in Clipboard.GetFileDropList()) files.Add(f);
                return files;
            }
            bool remote = choice.Kind == PastePick.Kind.Remote;
            var local = ChatForm.PasteLocal(data, remote ? PastePick.Local(formats) : choice);
            if (remote)
                try
                {
                    var bytes = await PastePick.FetchOriginal(choice.Url);
                    if (bytes != null) local = new KeyValuePair<byte[], string>(bytes, PastePick.Sniff(bytes));
                }
                catch (Exception ex) { Program.Log("paste: couldn't fetch the copied picture: " + ex.GetBaseException().Message); }
            if (local != null) files.Add(PastePick.SaveTemp(local.Value.Key, local.Value.Value));
            return files;
        }

        // Self-test: the page's own view of things, and whether it has drawn yet.
        public Task<string> ScriptForTest(string js) { return view.CoreWebView2 == null ? Task.FromResult("null") : view.CoreWebView2.ExecuteScriptAsync(js); }
        public Task<object> CallForTest(string fn, params object[] args) { return Call(fn, new List<object>(args)); }
        public void InjectHistoryForTest(IEnumerable<JObj> list)
        {
            var o = new List<object>();
            foreach (var m in list) { open[m.Str("id")] = m; o.Add(ModernModel.Message(openAccount.Session, m)); }
            Event("history", o);
        }
    }
}
