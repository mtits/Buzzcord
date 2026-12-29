using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Text;
using System.Windows.Forms;

namespace Buzzcord
{
    // Who unfriended you and when, kept for good: nothing in Buzzcord deletes these files.
    // Discord keeps no such history, so Buzzcord saves your friends list and compares it at every
    // sign-in; that finds the ones that happened while it was closed.
    //   unfriends-<account>.jsonl  one line per unfriend, only ever added to
    //   friends-<account>.json     your friends when Buzzcord last looked
    public static class UnfriendLog
    {
        public class Entry
        {
            public DateTime Time;        // when Buzzcord noticed (local time)
            public DateTime? After;      // happened while Buzzcord wasn't watching: you were still friends at this time
            public string Id, Name, User, AccountKey, Account;
            public int Count;            // how many times they've done it so far, this one included
        }

        static string LogPath(string key) { return Path.Combine(Settings.Folder, "unfriends-" + key + ".jsonl"); }
        static string FriendsPath(string key) { return Path.Combine(Settings.Folder, "friends-" + key + ".json"); }

        static DateTime? ReadTime(string text)
        {
            DateTime t;
            return DateTime.TryParse(text, CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out t) ? t.ToLocalTime() : (DateTime?)null;
        }

        // ---- the log ----

        // They unfriended you just now, or (with after) at some point since then.
        public static bool Add(Session s, string id, string name, string user, DateTime time, DateTime? after)
        {
            try
            {
                Directory.CreateDirectory(Settings.Folder);
                var line = Json.O("time", time.ToUniversalTime().ToString("o"), "after", after != null ? after.Value.ToUniversalTime().ToString("o") : null,
                    "id", id, "name", name, "user", user, "account", s.Me != null ? s.Me.DisplayName : null);
                using (var f = new FileStream(LogPath(s.TokenKey), FileMode.OpenOrCreate, FileAccess.ReadWrite))
                {
                    // A line cut short by a crash is closed first, so this one stays whole.
                    bool cut = false;
                    if (f.Length > 0) { f.Seek(-1, SeekOrigin.End); cut = f.ReadByte() != '\n'; }
                    f.Seek(0, SeekOrigin.End);
                    var bytes = Encoding.UTF8.GetBytes((cut ? "\n" : "") + Json.Write(line) + "\n");
                    f.Write(bytes, 0, bytes.Length);
                }
                return true;
            }
            catch (Exception ex) { Program.Log("unfriend log: " + ex.Message); return false; }
        }

        public static bool Add(Session s, string id)
        {
            var u = s.GetUser(id);
            return Add(s, id, u.DisplayName, u.Username, DateTime.Now, null);
        }

        // Every account's log, newest first, also for accounts since signed out. Hidden ones are left out.
        public static List<Entry> All()
        {
            var all = new List<Entry>();
            try
            {
                if (Directory.Exists(Settings.Folder))
                    foreach (var path in Directory.GetFiles(Settings.Folder, "unfriends-*.jsonl"))
                    {
                        string key = Path.GetFileNameWithoutExtension(path).Substring("unfriends-".Length);
                        if (!HiddenAccounts.Is(key)) all.AddRange(Read(path, key));
                    }
            }
            catch (Exception ex) { Program.Log("unfriend log: " + ex.Message); }
            all.Sort((a, b) => b.Time.CompareTo(a.Time));
            return all;
        }

        static List<Entry> Read(string path, string key)
        {
            var list = new List<Entry>();
            var count = new Dictionary<string, int>();
            foreach (var line in File.ReadAllLines(path, Encoding.UTF8))
            {
                if (line.Trim().Length == 0) continue;
                JObj o;
                try { o = Json.ParseObj(line); }
                catch (Exception) { continue; }   // a line cut short by a crash doesn't cost the rest
                var time = o != null ? ReadTime(o.Str("time")) : null;
                if (time == null || o.Str("id") == null) continue;
                int n;
                count.TryGetValue(o.Str("id"), out n);
                count[o.Str("id")] = ++n;
                list.Add(new Entry { Time = time.Value, After = ReadTime(o.Str("after")), Id = o.Str("id"), Name = o.Str("name") ?? "Someone", User = o.Str("user"), AccountKey = key, Account = o.Str("account"), Count = n });
            }
            return list;
        }

        public static string When(Entry e)
        {
            const string f = "MMM d, yyyy, h:mm tt";
            return e.After == null ? e.Time.ToString(f) : "Between " + e.After.Value.ToString(f) + " and " + e.Time.ToString(e.Time.Date == e.After.Value.Date ? "h:mm tt" : f);
        }

        // ---- the saved friends list ----

        // Your friends right now, with the time: you were still friends with them all at this moment.
        public static void SaveFriends(Session s)
        {
            if (!s.IsReady) return;
            try
            {
                var friends = new JObj();
                foreach (var id in s.RelationshipsOfType(1))
                {
                    var u = s.GetUser(id);
                    friends[id] = Json.O("name", u.DisplayName, "user", u.Username);
                }
                Directory.CreateDirectory(Settings.Folder);
                string path = FriendsPath(s.TokenKey), tmp = path + ".tmp";
                File.WriteAllText(tmp, Json.Write(Json.O("seen", DateTime.UtcNow.ToString("o"), "friends", friends)), new UTF8Encoding(false));
                if (File.Exists(path)) File.Replace(tmp, path, null);
                else File.Move(tmp, path);
            }
            catch (Exception ex) { Program.Log("friends list: " + ex.Message); }
        }

        // At every sign-in: who was a friend last time and isn't now. Logs them and returns them.
        public static List<Entry> Compare(Session s)
        {
            var gone = new List<Entry>();
            JObj saved = null;
            try
            {
                if (File.Exists(FriendsPath(s.TokenKey))) saved = Json.ParseObj(File.ReadAllText(FriendsPath(s.TokenKey), Encoding.UTF8));
            }
            catch (Exception ex) { Program.Log("friends list: " + ex.Message); }
            var friends = saved != null ? saved.Obj("friends") : null;
            var seen = saved != null ? ReadTime(saved.Str("seen")) : null;
            bool kept = true;
            if (friends == null || seen == null) ImportAlerts(s);
            else
                foreach (var kv in friends)
                {
                    int now;
                    s.Relationships.TryGetValue(kv.Key, out now);
                    // Still friends, blocked by you, or removed by you just before the connection dropped.
                    if (now == 1 || now == 2 || s.TakeRemovedByMe(kv.Key)) continue;
                    var was = kv.Value as JObj ?? new JObj();
                    var e = new Entry { Time = DateTime.Now, After = seen, Id = kv.Key, Name = was.Str("name") ?? "Someone", User = was.Str("user") };
                    kept &= Add(s, e.Id, e.Name, e.User, e.Time, e.After);
                    gone.Add(e);
                }
            // If the log couldn't be written, keep the old list so the next sign-in tries again.
            if (kept) SaveFriends(s);
            return gone;
        }

        // The first time: the unfriend alerts still in the notification history, with their own times.
        static void ImportAlerts(Session s)
        {
            if (File.Exists(LogPath(s.TokenKey))) return;
            const string end = " is no longer your friend";
            var old = Notifier.History(s).FindAll(a => a.Kind == AlertKind.Unfriended && a.UserId != null && a.Title != null && a.Title.EndsWith(end));
            old.Reverse();   // oldest first, as the log is
            foreach (var a in old)
            {
                string name = a.Title.Substring(0, a.Title.Length - end.Length), user = null;
                int at = name.EndsWith(")") ? name.LastIndexOf(" (") : -1;
                if (at > 0) { user = name.Substring(at + 2, name.Length - at - 3); name = name.Substring(0, at); }
                Add(s, a.UserId, name, user, a.Time, null);
            }
        }
    }

    // Options > Unfriend log, in the classic layout. The modern one has it in Settings.
    public class UnfriendLogForm : Form
    {
        static UnfriendLogForm open;
        readonly ListView list = new ListView { Dock = DockStyle.Fill, View = View.Details, FullRowSelect = true, HideSelection = false, BorderStyle = BorderStyle.None, ShowItemToolTips = true };

        public const string Note = "This log is permanent. Discord doesn't say who ended a friendship, so someone you removed on another device, or a deleted account, shows up here too.";

        public static void Open()
        {
            if (open == null || open.IsDisposed) open = new UnfriendLogForm();
            open.Fill();
            open.Show();
            open.Activate();
        }

        // After an account is hidden or revealed.
        public static void Refill() { if (open != null && !open.IsDisposed) open.Fill(); }

        UnfriendLogForm()
        {
            Text = "Unfriend log";
            Icon = Icons.AppIcon(32);
            Font = Dpi.F("Tahoma", 8.25f);
            Size = new Size(640, 420);
            MinimumSize = new Size(360, 240);
            StartPosition = FormStartPosition.CenterScreen;
            KeyPreview = true;
            var note = new Label { Dock = DockStyle.Bottom, Height = 46, Padding = new Padding(10, 6, 10, 6), Text = Note };
            Controls.Add(list);
            Controls.Add(note);
            Dpi.Fit(this);
            list.Columns.Add("Who", Dpi.S(190));
            list.Columns.Add("When", Dpi.S(290));
            list.Columns.Add("Times", Dpi.S(45));
            list.Columns.Add("Your account", Dpi.S(90));
            KeyDown += (o, e) => { if (e.KeyCode == Keys.Escape) Close(); };
            Action colors = () =>
            {
                BackColor = Theme.Panel;
                list.BackColor = Theme.Window;
                list.ForeColor = Theme.Text;
                note.ForeColor = Theme.SubText;
            };
            Theme.Attach(this, colors);
            Theme.Apply(this);
            colors();
        }

        void Fill()
        {
            list.BeginUpdate();
            list.Items.Clear();
            foreach (var e in UnfriendLog.All())
            {
                string who = e.Name + (e.User != null && e.User != e.Name ? " (" + e.User + ")" : "");
                list.Items.Add(new ListViewItem(new[] { who, UnfriendLog.When(e), e.Count.ToString(), e.Account ?? "" }) { ToolTipText = who + "\n" + UnfriendLog.When(e) });
            }
            if (list.Items.Count == 0) list.Items.Add("Nobody has unfriended you.");
            list.EndUpdate();
        }
    }
}
