using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Net;
using System.Reflection;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: AssemblyTitle("Buzzcord")]
[assembly: AssemblyProduct("Buzzcord")]
[assembly: AssemblyDescription("A lightweight, old-school messenger for Discord")]
[assembly: AssemblyCompany("Marc Turtal")]
[assembly: AssemblyCopyright("Â© 2026 Marc Turtal")]
[assembly: AssemblyVersion("2.4.0.0")]
[assembly: AssemblyFileVersion("2.4.0.0")]
[assembly: AssemblyInformationalVersion("2.4.0")]

namespace Buzzcord
{
    static class Program
    {
        public const string DonateUrl = "https://paypal.me/abstinencelolph";
        public const string SiteUrl = "https://app.marcturtal.com/buzzcord/";
        public const string SourceUrl = "https://github.com/mtits/Buzzcord";
        // From the exe's own version (AssemblyVersion below), e.g. "1.3.0".
        public static string Version { get { return typeof(Program).Assembly.GetName().Version.ToString(3); } }

        public static void OpenUrl(string url)
        {
            if (string.IsNullOrEmpty(url)) return;
            try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); }
            catch (Exception ex) { Log("open url: " + ex.Message); }
        }

        [STAThread]
        static int Main(string[] args)
        {
            ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12 | (SecurityProtocolType)12288; // TLS 1.2 + 1.3
            // Buzzcord is loaded from bytes, so .NET can't find the WebView2 DLLs beside it on its own.
            AppDomain.CurrentDomain.AssemblyResolve += (s, e) =>
            {
                string name = new AssemblyName(e.Name).Name;
                string path = Path.Combine(Shortcuts.BinDir, name + ".dll");
                if (name.StartsWith("Microsoft.Web.WebView2")) return File.Exists(path) ? Assembly.LoadFrom(path) : null;
                // Concentus (Opus codec) isn't code-signed: it lives in voice\, out of Windows' way,
                // and is loaded from bytes, so Smart App Control never sees a DLL load.
                string voice = Path.Combine(Shortcuts.BinDir, "voice", name + ".dll");
                if (name == "Concentus" && File.Exists(voice)) return Assembly.Load(File.ReadAllBytes(voice));
                return null;
            };

            string export = Arg(args, "--export-icon");
            if (export != null)
            {
                File.WriteAllBytes(export, Icons.IcoBytes());
                return 0;
            }
            string selfTest = Arg(args, "--selftest");
            if (selfTest != null)
            {
                // Must happen before anything touches Settings: tests get their own data folder.
                Environment.SetEnvironmentVariable("BUZZCORD_DATA", Path.Combine(Path.GetTempPath(), "Buzzcord-selftest"));
                return SelfTest.Run(selfTest, args);
            }

            Native.TrySystemDpi();
            Native.TuneBrowserEngine();
            Shortcuts.SetAppIdentity();
            Application.EnableVisualStyles();
            try { Application.SetCompatibleTextRenderingDefault(false); }
            catch (InvalidOperationException) { } // already set when hosted in another process

            bool firstInstance;
            // A copy with its own data folder (BUZZCORD_DATA, used for testing) is a separate instance.
            string data = Environment.GetEnvironmentVariable("BUZZCORD_DATA");
            string lockName = @"Local\Buzzcord.SingleInstance" + (data != null ? "." + (data.ToLowerInvariant().GetHashCode() & 0x7fffffff) : "");
            var mutex = new Mutex(true, lockName, out firstInstance);
            // Just updated: the old copy is still closing, so wait for it to let go.
            for (int i = 0; !firstInstance && (Has(args, "--updated") || Has(args, "--restart")) && i < 40; i++)
            {
                mutex.Dispose();
                Thread.Sleep(500);
                mutex = new Mutex(true, lockName, out firstInstance);
            }
            // An update downloaded earlier goes in now, before anything opens: let go of the lock,
            // swap the files, start the new copy (which waits for this one to finish) and leave.
            if (firstInstance && !Has(args, "--updated") && Updater.CanInstall && Updater.Staged != null && Settings.GetBool("AutoUpdate", true))
            {
                try
                {
                    mutex.Dispose();
                    Updater.InstallAndRestart(Has(args, "--background"));
                    return 0;
                }
                catch (Exception ex)
                {
                    Log("update install: " + ex);
                    Settings.Set("UpdateStaged", "");
                    Settings.Save();
                    mutex = new Mutex(true, lockName, out firstInstance);
                }
            }
            using (mutex)
            {
                if (!firstInstance)
                {
                    MessageBox.Show("Buzzcord is already running. Find it in the notification area by the clock.", "Buzzcord");
                    return 0;
                }
                Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
                Application.ThreadException += (s, e) => Log("unhandled: " + e.Exception);
                AppDomain.CurrentDomain.UnhandledException += (s, e) => Log("fatal: " + e.ExceptionObject);
                TaskScheduler.UnobservedTaskException += (s, e) => { e.SetObserved(); };
                Application.Run(new AppContext(Has(args, "--background")));
                GC.KeepAlive(mutex);
            }
            return 0;
        }

        static readonly object logGate = new object();

        public static void Log(string text)
        {
            try
            {
                lock (logGate)
                {
                    Directory.CreateDirectory(Settings.Folder);
                    string path = Path.Combine(Settings.Folder, "buzzcord.log");
                    if (File.Exists(path) && new FileInfo(path).Length > 1024 * 1024)
                        File.Delete(path);
                    File.AppendAllText(path, DateTime.Now.ToString("s") + " " + text + Environment.NewLine);
                }
            }
            catch (Exception) { }
        }

        static bool Has(string[] args, string name)
        {
            foreach (var a in args) if (string.Equals(a, name, StringComparison.OrdinalIgnoreCase)) return true;
            return false;
        }

        static string Arg(string[] args, string name)
        {
            for (int i = 0; i < args.Length - 1; i++)
                if (string.Equals(args[i], name, StringComparison.OrdinalIgnoreCase)) return args[i + 1];
            return null;
        }
    }

    // Owns the tray icon, the rich presence pipe and one buddy list per account. The app keeps
    // running in the tray until Exit.
    public class AppContext : ApplicationContext
    {
        readonly NotifyIcon tray = new NotifyIcon();
        readonly List<BuddyListForm> windows = new List<BuddyListForm>();
        readonly RpcServer rpc = new RpcServer();
        readonly System.Windows.Forms.Timer pipeTimer = new System.Windows.Forms.Timer { Interval = 30000 };
        readonly Control invoker = new Control();
        readonly System.Windows.Forms.Timer badgeTimer = new System.Windows.Forms.Timer { Interval = 2000 };
        bool hinted;

        // The running app (the last one made, in the self-test), for Ctrl+K from any window.
        public static AppContext Current { get; private set; }

        // The modern layout's one window for every account; null in the classic layout. The buddy
        // lists then stay hidden and keep doing alerts, auto-save and calls.
        public ModernForm Modern { get; private set; }

        public int WindowCount { get { return windows.Count; } }
        public List<BuddyListForm> Windows { get { return windows; } }
        // Without the hidden accounts: for everything that shows, counts or names them.
        public List<BuddyListForm> Shown { get { return windows.FindAll(w => !HiddenAccounts.Is(w.Session)); } }

        public AppContext(bool background) : this(background, false) { }

        // testOnly: no tray icon, pipe or accounts; just enough for the self-test to host windows.
        public AppContext(bool background, bool testOnly)
        {
            Current = this;
            if (testOnly) return;
            invoker.CreateControl();
            // Async continuations need the WinForms context before the first form exists.
            SynchronizationContext.SetSynchronizationContext(new WindowsFormsSynchronizationContext());
            PresenceManager.Instance = new PresenceManager();
            var ui = SynchronizationContext.Current;
            Captcha.Solve = challenge => CaptchaForm.Ask(challenge, ui);
            PresenceManager.Instance.Detector.Enabled = Settings.GetBool("DetectGames", true);

            Theme.Init();
            Icons.ModernIcon = ModernForm.Chosen;
            Theme.Changed += FreshIcons;
            Notifier.App = this;
            tray.Icon = Icons.AppIcon(SystemInformation.SmallIconSize.Width);   // 24 px at 150%, drawn sharp
            tray.Text = "Buzzcord";
            tray.Visible = true;
            tray.DoubleClick += (s, e) => ShowAll();
            tray.BalloonTipClicked += (s, e) => BalloonClicked();
            badgeTimer.Tick += (s, e) => UpdateBadge();
            badgeTimer.Start();
            var menu = new ContextMenuStrip();
            Dpi.Icons(menu);
            menu.Opening += (s, e) =>
            {
                menu.Items.Clear();
                foreach (var w in Shown)
                {
                    var win = w;
                    string name = win.Session.Me != null ? win.Session.Me.DisplayName : "Signing in...";
                    menu.Items.Add(name, Icons.Status(win.Session.Status, Dpi.S(16)), (a, b) => ShowWindow(win));
                }
                menu.Items.Add(new ToolStripSeparator());
                var hk = GlobalHotkey.Saved;
                menu.Items.Add(new ToolStripMenuItem(Modern != null ? "Open Buzzcord" : "Show buddy lists", null, (a, b) => ShowAll()) { ShortcutKeyDisplayString = hk != null ? hk.ToString() : null });
                int unread = 0;
                foreach (var w in Shown) unread += w.UnreadCount();
                menu.Items.Add(new ToolStripMenuItem("Unread messages" + (unread > 0 ? " (" + unread + ")" : ""), null, (a, b) => UnreadForm.Open(this))
                {
                    ShortcutKeyDisplayString = "Ctrl+Shift+U",
                    Font = new Font(menu.Font, unread > 0 ? FontStyle.Bold : FontStyle.Regular)
                });
                menu.Items.Add(new ToolStripSeparator());
                HiddenAccounts.OfferReveal(menu.Items.Add("Add account...", null, (a, b) => AddAccount()), this);
                menu.Items.Add("Rich presence status", null, (a, b) => Tell(null, RpcStatus(), "Rich presence"));
                menu.Items.Add("Donate \u2665", null, (a, b) => { if (Modern != null) Modern.ShowPage("donate", null); else DonateForm.Open(null); });
                if (Updater.Staged != null && Updater.CanInstall)
                    menu.Items.Add(new ToolStripMenuItem("Restart to update to " + Updater.StagedVersion, null, (a, b) => InstallUpdate(false)) { Font = new Font(menu.Font, FontStyle.Bold) });
                menu.Items.Add(new ToolStripSeparator());
                menu.Items.Add("Exit", null, (a, b) => ExitAll());
                e.Cancel = false;
            };
            tray.ContextMenuStrip = menu;

            Shortcuts.Ensure();
            // Start with Windows is chosen in the first-run notice (or Options); refresh the command
            // so it matches how Buzzcord launches now (signed exe, or the PowerShell route).
            if (Settings.GetBool("StartWithWindows", false)) SetStartWithWindows(true);

            rpc.Start();
            pipeTimer.Tick += (s, e) => EnsurePipe();
            pipeTimer.Start();

            AutoAway.Start(() => windows.ConvertAll(w => w.Session));
            GlobalHotkey.Instance = new GlobalHotkey(ShowAll);
            if (!GlobalHotkey.Instance.Apply())
                tray.ShowBalloonTip(6000, "Buddy list shortcut is off", GlobalHotkey.Instance.Problem, ToolTipIcon.Warning);

            // Updates: first look 20 s after start, then every 6 hours.
            updateTimer.Tick += (s, e) => { updateTimer.Interval = 6 * 3600 * 1000; CheckForUpdates(false); };
            updateTimer.Start();
            string from = Settings.Get("UpdatedFrom", "");
            if (from.Length > 0)
            {
                Settings.Set("UpdatedFrom", "");
                Settings.Save();
                Task.Run(() => Updater.CleanupOld(Shortcuts.BinDir));
                BalloonAction(6000, "Buzzcord is up to date", "Updated to " + Program.Version + ". Click to see what's new.", () => Program.OpenUrl(Updater.ReleasesUrl + "/tag/v" + Program.Version));   // "latest" may be a Mac-only release
            }

            if (ModernForm.Chosen) Modern = new ModernForm(this);
            Start(background);
        }

        async void Start(bool background)
        {
            // Read the web app's current build number before connecting (once a day).
            await Task.Run(() => ClientInfo.LoadBuildNumber());
            PresenceManager.Instance.Detector.Start();
            var tokens = Accounts.Load();
            if (tokens.Count == 0)
            {
                if (!NoticeForm.Accept(null) || !AddAccount()) { ExitAll(); return; }
            }
            else
            {
                foreach (var t in tokens) Open(t, !background);
                if (!background && Modern != null && Shown.Count == 0) Modern.ShowWindow();
            }
        }

        BuddyListForm Open(string token, bool show)
        {
            var session = new Session(token);
            PresenceManager.Instance.Sessions.Add(session);
            var w = new BuddyListForm(session, this);
            windows.Add(w);
            bool hidden = HiddenAccounts.Is(session);
            if (hidden) { var handle = w.Handle; }   // never shown, but it still does alerts and saving
            else if (Modern != null) Modern.Attach(w);
            session.Start();
            if (show && !hidden) ShowWindow(w);
            return w;
        }

        // The windows' and the tray's icon in the current look.
        void FreshIcons()
        {
            Icons.Refresh();
            foreach (var w in windows) w.Icon = Icons.AppIcon(32);
            lastUnread = -1;
            UpdateBadge();
        }

        // Swaps the layout while running: same accounts, same connections.
        public void SetLayout(bool modern)
        {
            if (modern == (Modern != null)) return;
            Settings.Set("Layout", modern ? "modern" : "classic");
            Settings.Save();
            Icons.ModernIcon = modern;
            if (modern)
            {
                Modern = new ModernForm(this);
                foreach (var w in windows)
                {
                    w.CloseChats();
                    w.Hide();
                    if (!HiddenAccounts.Is(w.Session)) Modern.Attach(w);
                }
                Modern.ShowWindow();
            }
            else
            {
                var old = Modern;
                Modern = null;
                foreach (var w in Shown) ShowWindow(w);
                old.Exiting = true;
                old.Close();
            }
            FreshIcons();
        }

        // In the modern layout the page asks, and SignedIn follows; without an account it waits there.
        public bool AddAccount()
        {
            if (Modern != null) { Modern.ShowPage("addaccount", null); return true; }
            using (var login = new LoginForm())
            {
                if (login.ShowDialog() != DialogResult.OK || login.Token == null) return false;
                SignedIn(login.Token);
                return true;
            }
        }

        public void SignedIn(string token)
        {
            foreach (var w in windows)
                if (w.Session.Token == token)
                {
                    if (HiddenAccounts.Is(w.Session)) Reveal(new List<BuddyListForm> { w });
                    ShowWindow(w);
                    return;
                }
            // Signing in again to a hidden account, with a new token: the new sign-in replaces the hidden one.
            string key = new Session(token).TokenKey;
            var old = windows.Find(w => w.Session.TokenKey == key && HiddenAccounts.Is(w.Session));
            if (old != null) HiddenAccounts.Set(old.Session, false);
            var win = Open(token, true);
            if (old != null) RemoveAccount(old, "signed in again");
            PersistAccounts();
            ShowWindow(win);
        }

        // ---- hidden accounts ----

        public void HideAccount(BuddyListForm w)
        {
            var s = w.Session;
            if (HiddenAccounts.Is(s)) return;
            HiddenAccounts.Set(s, true);   // first, so what closing its windows records stays quiet
            if (VoiceManager.Current != null && VoiceManager.Current.Session == s) VoiceManager.Leave();
            if (Modern != null) Modern.Detach(w);
            w.CloseChats();
            HiddenAccounts.CloseWindows(s);
            w.Hide();
            if (balloonFrom == w)
            {
                balloonFrom = null;
                tray.Visible = false;   // takes a balloon that's still up with it
                tray.Visible = true;
            }
            UnfriendLogForm.Refill();
            ChatDownloads.Tell();
            lastUnread = -1;
            UpdateBadge();
        }

        // Brings every hidden account back, with what came in meanwhile. Returns how many there were.
        public int RevealAccounts()
        {
            var list = windows.FindAll(w => HiddenAccounts.Is(w.Session));
            if (list.Count > 0) Reveal(list);
            return list.Count;
        }

        void Reveal(List<BuddyListForm> list)
        {
            var news = new List<string>();
            BuddyListForm loud = null;
            foreach (var w in list)
            {
                var s = w.Session;
                var since = HiddenAccounts.Since(s);
                HiddenAccounts.Set(s, false);
                if (Modern != null) Modern.Attach(w); else ShowWindow(w);
                int unread = w.UnreadCount(), alerts = Notifier.History(s).FindAll(a => !a.Seen && a.Time >= since).Count;
                if (unread + alerts == 0) continue;
                if (Notifier.DecideFor(s).Balloon) loud = w;
                news.Add((s.Me != null ? s.Me.DisplayName : "Account") + ": " + unread + " unread, " + alerts + (alerts == 1 ? " notification" : " notifications"));
            }
            if (Modern != null) Modern.SortAccounts();
            UnfriendLogForm.Refill();
            ChatDownloads.Tell();
            lastUnread = -1;
            UpdateBadge();
            if (loud != null)
            {
                Balloon(loud, "While hidden", string.Join("\n", news), null, null);
                if (Notifier.DecideFor(loud.Session).Sound) Sounds.Ding();
            }
            foreach (var w in list) w.Revealed();
        }

        // Every question and message goes through these two, so each layout asks in its own look.
        // no: null for just one button. True for yes.
        public static Task<bool> Ask(Control owner, string title, string text, string yes, string no)
        {
            if (Current != null && Current.Modern != null) return Current.Modern.Ask(title, text, yes, no);
            if (owner != null && owner.IsDisposed) owner = null;
            var answer = MessageBox.Show(owner, text, title, no != null ? MessageBoxButtons.YesNo : MessageBoxButtons.OK, no != null ? MessageBoxIcon.Information : MessageBoxIcon.None);
            return Task.FromResult(answer == DialogResult.Yes || answer == DialogResult.OK);
        }

        public static Task Tell(Control owner, string text, string title = "Buzzcord") { return Ask(owner, title, text, "OK", null); }

        // The accounts in the order the user dragged them into; kept for the next start.
        public void OrderAccounts(List<string> keys)
        {
            var old = new List<BuddyListForm>(windows);
            Func<BuddyListForm, int> place = w => { int i = keys.IndexOf(w.Session.TokenKey); return i < 0 ? keys.Count + old.IndexOf(w) : i; };
            windows.Sort((a, b) => place(a).CompareTo(place(b)));
            PersistAccounts();
        }

        // The accounts file always mirrors the accounts that are signed in right now.
        void PersistAccounts()
        {
            var tokens = new List<string>();
            foreach (var w in windows) tokens.Add(w.Session.Token);
            Accounts.Save(tokens);
        }

        public void RemoveAccount(BuddyListForm w, string reason)
        {
            Program.Log("accounts: removing " + (w.Session.Me != null ? w.Session.Me.Username : "?") + " (" + reason + ")");
            w.Session.Stop();
            ChatDownloads.Forget(w.Session);
            if (HiddenAccounts.Is(w.Session)) HiddenAccounts.Set(w.Session, false);
            PresenceManager.Instance.Sessions.Remove(w.Session);
            windows.Remove(w);
            if (Modern != null) Modern.Detach(w);
            PersistAccounts();
            w.Exiting = true;
            w.Close();
            if (windows.Count == 0 && !AddAccount()) ExitAll();
        }

        // Starts a new copy (which waits for this one to finish) and exits: for settings that
        // only apply at start, like the text size.
        public void Restart()
        {
            string target, args;
            Shortcuts.Command(false, out target, out args);
            Settings.Save();
            try { Process.Start(new ProcessStartInfo(target, (args + " --restart").Trim()) { UseShellExecute = false, WorkingDirectory = Shortcuts.BinDir }); }
            catch (Exception ex) { Program.Log("restart: " + ex.Message); Tell(null, "Couldn't restart Buzzcord: " + ex.Message); return; }
            ExitAll();
        }

        public void ExitAll()
        {
            ChatDownloads.Close();
            badgeTimer.Stop();
            pipeTimer.Stop();
            updateTimer.Stop();
            foreach (var w in new List<BuddyListForm>(windows))
            {
                w.Session.Stop();
                w.Exiting = true;
                w.Close();
            }
            if (Modern != null)
            {
                Modern.Exiting = true;
                Modern.Close();
            }
            rpc.Stop();
            AutoAway.Stop();
            if (GlobalHotkey.Instance != null) GlobalHotkey.Instance.Dispose();
            tray.Visible = false;
            tray.Dispose();
            Settings.Save();
            ExitThread();
        }

        // Every buddy list to the front: tray double-click and the global shortcut.
        public void ShowAll()
        {
            if (Modern != null) Modern.ShowWindow();
            else foreach (var w in Shown) ShowWindow(w);
        }

        void ShowWindow(BuddyListForm w)
        {
            if (Modern != null) { Modern.ShowAccount(w.Session); return; }
            w.Show();
            if (w.WindowState == FormWindowState.Minimized) w.WindowState = FormWindowState.Normal;
            w.Activate();
        }

        public void HintTray()
        {
            if (hinted) return;
            hinted = true;
            tray.ShowBalloonTip(4000, "Buzzcord is still running", "You're still signed in. Double-click the tray icon to bring it back; right-click it to exit.", ToolTipIcon.Info);
        }

        // What the last balloon was about, so clicking it opens that chat (or profile).
        BuddyListForm balloonFrom;
        string balloonChannel, balloonUser;

        public void Balloon(BuddyListForm from, string title, string text, string channelId, string userId)
        {
            if (string.IsNullOrEmpty(text)) text = "(sent a file)";
            if (text.Length > 200) text = text.Substring(0, 200) + "...";
            string prefix = Shown.Count > 1 && from.Session.Me != null ? "[" + from.Session.Me.DisplayName + "] " : "";
            balloonAction = null;
            balloonFrom = from;
            balloonChannel = channelId;
            balloonUser = userId;
            tray.ShowBalloonTip(5000, prefix + title, text, ToolTipIcon.None);
        }

        public void QuickReply(BuddyListForm from, string title, string text, string channelId, string messageId)
        {
            string account = Shown.Count > 1 && from.Session.Me != null ? from.Session.Me.DisplayName : null;
            QuickReplyForm.Show(from, title, text, channelId, messageId, account);
        }

        Action balloonAction;

        // A tray balloon that runs an action when clicked (updates, donations).
        public void BalloonAction(int ms, string title, string text, Action clicked)
        {
            balloonFrom = null;
            balloonAction = clicked;
            tray.ShowBalloonTip(ms, title, text, ToolTipIcon.Info);
        }

        // ---- updates ----

        readonly System.Windows.Forms.Timer updateTimer = new System.Windows.Forms.Timer { Interval = 20000 };
        bool checking;

        // manual: from Help > Check for updates, which always answers. The timer stays quiet unless
        // there's news, and only runs while automatic updates are on.
        public async void CheckForUpdates(bool manual)
        {
            if (checking || (!manual && !Settings.GetBool("AutoUpdate", true))) return;
            checking = true;
            string problem = null;
            try
            {
                if (Updater.Staged != null) { UpdateReady(manual, null); return; }
                var r = await Updater.Check();
                if (r == null)
                {
                    if (manual) await Tell(null, "You have the latest Buzzcord (" + Program.Version + ").", "Up to date");
                    return;
                }
                if (!Updater.CanInstall)
                {
                    // Running from source: just say so, once per release.
                    if (manual || Settings.Get("UpdateNoticed", "") != r.Tag)
                    {
                        Settings.Set("UpdateNoticed", r.Tag);
                        Settings.Save();
                        BalloonAction(8000, "Buzzcord " + r.Version.ToString(3) + " is out", "Click to open the download page.", () => Program.OpenUrl(r.PageUrl));
                    }
                    return;
                }
                await Updater.Download(r);
                Program.Log("update: " + r.Tag + " downloaded and verified");
                UpdateReady(manual, r);
            }
            catch (Exception ex)
            {
                Program.Log("update: " + ex.Message);
                if (manual) problem = ex.Message;
            }
            finally { checking = false; }
            if (problem != null) await Tell(null, "Couldn't check for updates: " + problem);
        }

        async void UpdateReady(bool manual, Updater.Release r)
        {
            string v = Updater.StagedVersion;
            if (manual)
            {
                string notes = r != null ? Updater.Summary(r) : "";
                bool now = await Ask(null, "Update ready", "Buzzcord " + v + " is ready to install." + (notes.Length > 0 ? "\n\n" + notes : "") +
                    "\n\nRestart now to update? (Otherwise it installs the next time Buzzcord starts.)", "Restart now", "Later");
                if (now) InstallUpdate(false);
                return;
            }
            BalloonAction(10000, "Buzzcord " + v + " is ready", "Click to restart and update now, or it installs the next time Buzzcord starts.", () => InstallUpdate(false));
        }

        // Swaps in the downloaded files and restarts. False if it couldn't (Buzzcord keeps running).
        public bool InstallUpdate(bool background)
        {
            try
            {
                Updater.InstallAndRestart(background);
                ExitAll();
                return true;
            }
            catch (Exception ex)
            {
                Program.Log("update install: " + ex);
                Settings.Set("UpdateStaged", "");
                Settings.Save();
                Tell(null, "Couldn't install the update: " + ex.Message + "\n\nYou can download it from " + Updater.ReleasesUrl + ".");
                return false;
            }
        }

        void BalloonClicked()
        {
            if (balloonAction != null) { var a = balloonAction; balloonAction = null; a(); return; }
            var w = balloonFrom;
            if (w == null || w.IsDisposed) { ShowAll(); return; }
            if (balloonChannel != null) w.OpenChatById(balloonChannel);
            else if (balloonUser != null && Modern != null) Modern.ShowPage("person", Json.O("key", w.Session.TokenKey, "id", balloonUser));
            else if (balloonUser != null) ProfileForm.Open(w.Session, balloonUser, null);
            else ShowWindow(w);
            balloonFrom = null;
        }

        // Red dot on the tray icon and a count in its tooltip while anything is unread.
        int lastUnread = -1;

        void UpdateBadge()
        {
            int total = 0;
            foreach (var w in windows)
            {
                int n = HiddenAccounts.Is(w.Session) ? 0 : w.UnreadCount();
                total += n;
                w.SetTaskbarBadge(n);
            }
            if (Modern != null) Modern.SetBadge(total);
            if (total == lastUnread) return;
            lastUnread = total;
            var old = tray.Icon;
            tray.Icon = Icons.AppIcon(SystemInformation.SmallIconSize.Width, total > 0);
            tray.Text = total > 0 ? "Buzzcord - " + total + " unread" : "Buzzcord";
            if (old != null) old.Dispose();
        }

        void EnsurePipe()
        {
            // If the official Discord app had discord-ipc-0 when we started and has since quit,
            // take it over so games find us first.
            if (rpc.PipeName != "discord-ipc-0") rpc.TryClaimPrimary();
        }

        public string RpcStatus()
        {
            if (rpc.PipeName == null) return "Rich presence is not available: every Discord pipe is taken.";
            string text = "Games' rich presence is received on \\\\.\\pipe\\" + rpc.PipeName + ".";
            if (rpc.PipeName != "discord-ipc-0")
                text += "\n\nThe official Discord app is holding discord-ipc-0, so games will talk to it first. Quit Discord (from its tray icon) and Buzzcord will take over within 30 seconds.";
            var running = new List<string>();
            foreach (var g in PresenceManager.Instance.Detector.Running) running.Add(g.Name);
            text += "\n\nDetected games running: " + (running.Count > 0 ? string.Join(", ", running) : "none");
            var acts = PresenceManager.Instance.ActivitiesFor(null);
            text += "\nShared activity: " + (acts.Count > 0 ? Presence.Describe(acts[0]) : "nothing right now");
            var hidden = HiddenGames.All();
            if (hidden.Count > 0) text += "\nGames you hide: " + string.Join(", ", hidden.ConvertAll(g => g.Name).ToArray());
            return text;
        }

        public static bool StartsWithWindows
        {
            get
            {
                using (var k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run"))
                    return k != null && k.GetValue("Buzzcord") != null;
            }
        }

        public static void SetStartWithWindows(bool on)
        {
            Settings.SetBool("StartWithWindows", on);
            Settings.Save();
            using (var k = Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run"))
            {
                if (!on) { k.DeleteValue("Buzzcord", false); return; }
                k.SetValue("Buzzcord", Shortcuts.CommandLine(true));
            }
        }
    }
}
