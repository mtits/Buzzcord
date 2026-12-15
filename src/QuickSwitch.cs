using System;
using System.Collections.Generic;
using System.Drawing;
using System.Windows.Forms;

namespace Buzzcord
{
    // Ctrl+K from the buddy list or any chat: type a few letters of a friend, chat, group or
    // channel (any signed-in account) and press Enter to open it. Empty, it lists recent chats.
    public class QuickSwitchForm : Form
    {
        enum Kind { Friend, Dm, Group, Channel }

        class Hit
        {
            public Kind Kind;
            public BuddyListForm Window;
            public string UserId, Title, Sub, Key, Recent;
            public Channel Channel;
            public int Score;
        }

        static QuickSwitchForm open;
        readonly AppContext app;
        readonly TextBox box = new TextBox { Dock = DockStyle.Top, BorderStyle = BorderStyle.FixedSingle };
        readonly RowList list = new RowList { Dock = DockStyle.Fill };
        static readonly Font fTitle = Dpi.F("Tahoma", 9f), fTitleBold = Dpi.F("Tahoma", 9f, FontStyle.Bold), fSub = Dpi.F("Tahoma", 7.5f),
            fHash = Dpi.F("Tahoma", 11f, FontStyle.Bold);
        const TextFormatFlags Flags = TextFormatFlags.EndEllipsis | TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix | TextFormatFlags.NoPadding;

        public static void Open(AppContext app, Form owner)
        {
            if (app == null) return;
            if (open != null && !open.IsDisposed) { open.Activate(); open.box.SelectAll(); return; }
            open = new QuickSwitchForm(app);
            if (owner != null && owner.Visible)
            {
                var wa = Screen.FromControl(owner).WorkingArea;
                int x = owner.Left + (owner.Width - open.Width) / 2, y = owner.Top + Dpi.S(60);
                open.Location = new Point(Math.Max(wa.Left, Math.Min(x, wa.Right - open.Width)), Math.Max(wa.Top, Math.Min(y, wa.Bottom - open.Height)));
            }
            else open.StartPosition = FormStartPosition.CenterScreen;
            open.Show(owner);
        }

        QuickSwitchForm(AppContext app)
        {
            this.app = app;
            Text = "Jump to";
            Icon = Icons.AppIcon(32);
            Font = Dpi.F("Tahoma", 8.25f);
            FormBorderStyle = FormBorderStyle.FixedToolWindow;
            ShowInTaskbar = false;
            StartPosition = FormStartPosition.Manual;
            KeyPreview = true;
            BackColor = Icons.Panel;
            ClientSize = new Size(380, 380);
            Padding = new Padding(6);

            box.Font = Dpi.F("Tahoma", 10f);
            box.HandleCreated += (s, e) => Native.SetCueBanner(box, "Jump to a friend, chat or channel...");
            box.TextChanged += (s, e) => Rebuild();
            var gap = new Panel { Dock = DockStyle.Top, Height = 6, BackColor = Icons.Panel };
            var border = new Panel { Dock = DockStyle.Fill, Padding = new Padding(1), BackColor = Icons.PurpleLight };
            border.Controls.Add(list);
            Controls.Add(border);
            Controls.Add(gap);
            Controls.Add(box);
            Dpi.Fit(this);

            list.RowHeight = r => Dpi.S(34);
            list.RowKey = r => ((Hit)r).Key;
            list.DrawRow += (g, r, b, sel, hov) => DrawHit(g, (Hit)r, b, sel, hov);
            list.RowActivate += r => Go((Hit)r);
            KeyDown += (s, e) =>
            {
                switch (e.KeyCode)
                {
                    case Keys.Escape: Close(); break;
                    case Keys.Down: list.MoveSelection(1); break;
                    case Keys.Up: list.MoveSelection(-1); break;
                    case Keys.PageDown: list.MoveSelection(8); break;
                    case Keys.PageUp: list.MoveSelection(-8); break;
                    case Keys.Enter: Go(list.SelectedRow as Hit); break;
                    default: return;
                }
                e.Handled = e.SuppressKeyPress = true;
            };
            Deactivate += (s, e) => { if (!IsDisposed && !KeepOpenForTest) BeginInvoke((Action)Close); };   // like a menu: click away and it's gone
            FormClosed += (s, e) => { if (open == this) open = null; };
            Theme.Attach(this, () => list.Invalidate());
            Rebuild();
        }

        public static bool KeepOpenForTest;   // the self-test's window isn't in front, so it would close at once
        public void SearchForTest(string q) { box.Text = q; }

        protected override void OnShown(EventArgs e)
        {
            base.OnShown(e);
            box.Focus();
        }

        void Rebuild()
        {
            string q = box.Text.Trim();
            var hits = Find(app, q);
            list.SetRows(hits.ConvertAll(h => (object)h));
            list.MoveSelection(0);
        }

        // Everything that matches, best first: name starts with it, then a word in it starts with
        // it, then it's anywhere in the name. Ties go to the most recent chat. Empty: recent chats.
        static List<Hit> Find(AppContext app, string q)
        {
            var hits = new List<Hit>();
            bool many = app.Windows.Count > 1;
            foreach (var w in app.Windows)
            {
                var s = w.Session;
                if (s.Me == null) continue;
                string account = many ? s.Me.DisplayName : null;
                var dmWith = new HashSet<string>();
                foreach (var c in s.PrivateChannels.Values)
                {
                    if (c.IsRequest) continue;
                    string uid = c.IsDm && c.RecipientIds.Count > 0 ? c.RecipientIds[0] : null;
                    if (uid != null) dmWith.Add(uid);
                    if (uid != null && s.IsBlocked(uid)) continue;
                    string title = s.ChannelTitle(c);
                    string username = uid != null ? s.GetUser(uid).Username : null;
                    int score = q.Length == 0 ? 1 : Math.Max(Score(title, q), Score(username, q));
                    if (score == 0) continue;
                    string sub = c.IsDm ? Presence(s, uid) : (c.RecipientIds.Count + 1) + " people";
                    hits.Add(new Hit { Kind = c.IsDm ? Kind.Dm : Kind.Group, Window = w, Channel = c, UserId = uid, Title = title,
                        Sub = Join(sub, account), Key = s.TokenKey + "c" + c.Id, Recent = c.LastMessageId, Score = score });
                }
                if (q.Length == 0) continue;
                foreach (var rel in s.Relationships)
                {
                    if (rel.Value != 1 || dmWith.Contains(rel.Key)) continue;
                    string title = s.NameOf(rel.Key);
                    int score = Math.Max(Score(title, q), Score(s.GetUser(rel.Key).Username, q));
                    if (score == 0) continue;
                    hits.Add(new Hit { Kind = Kind.Friend, Window = w, UserId = rel.Key, Title = title, Sub = Join(Presence(s, rel.Key), account),
                        Key = s.TokenKey + "f" + rel.Key, Score = score });
                }
                foreach (var g in s.Guilds.Values)
                    foreach (var c in g.Channels.Values)
                    {
                        if (!c.IsText || !g.CanView(c, s.Me.Id)) continue;
                        int score = Score(c.Name, q);
                        if (score == 0) continue;
                        hits.Add(new Hit { Kind = Kind.Channel, Window = w, Channel = c, Title = c.Name, Sub = Join(g.Name, account),
                            Key = s.TokenKey + "c" + c.Id, Recent = c.LastMessageId, Score = score - (s.IsMuted(c) ? 1 : 0) });
                    }
            }
            hits.Sort((a, b) =>
            {
                if (a.Score != b.Score) return b.Score.CompareTo(a.Score);
                int r = Snowflake.Compare(b.Recent, a.Recent);
                return r != 0 ? r : string.Compare(a.Title, b.Title, StringComparison.CurrentCultureIgnoreCase);
            });
            if (hits.Count > 50) hits.RemoveRange(50, hits.Count - 50);
            return hits;
        }

        // 3: the name starts with it; 2: a word in it does; 1: it's in there; 0: no match.
        public static int Score(string name, string q)
        {
            if (string.IsNullOrEmpty(name) || string.IsNullOrEmpty(q)) return 0;
            int i = name.IndexOf(q, StringComparison.CurrentCultureIgnoreCase);
            if (i < 0) return 0;
            if (i == 0) return 3;
            for (; i > 0; i = name.IndexOf(q, i + 1, StringComparison.CurrentCultureIgnoreCase))
                if (!char.IsLetterOrDigit(name[i - 1])) return 2;
            return 1;
        }

        static string Presence(Session s, string uid)
        {
            if (uid == null) return null;
            var p = s.PresenceOf(uid);
            return p.Summary ?? Icons.StatusLabel(p.Status);
        }

        static string Join(string a, string b)
        {
            if (string.IsNullOrEmpty(b)) return a;
            return string.IsNullOrEmpty(a) ? b : a + "  ·  " + b;
        }

        async void Go(Hit h)
        {
            if (h == null) return;
            Hide();
            Close();
            var w = h.Window;
            if (w.IsDisposed) return;
            try
            {
                var c = h.Channel ?? await w.Session.OpenDm(h.UserId);
                w.OpenChat(c, true);
            }
            catch (Exception ex) { MessageBox.Show(w, ex.Message, "Buzzcord"); }
        }

        void DrawHit(Graphics g, Hit h, Rectangle b, bool selected, bool hover)
        {
            using (var br = new SolidBrush(selected ? Theme.Selected : hover ? Theme.Hover : Theme.Window)) g.FillRectangle(br, b);
            var s = h.Window.Session;
            int x = b.X + Dpi.S(8), iconY = b.Y + (b.Height - Dpi.S(16)) / 2;
            switch (h.Kind)
            {
                case Kind.Friend:
                case Kind.Dm:
                    g.DrawImage(Icons.Status(s.PresenceOf(h.UserId).Status, Dpi.S(16)), x, iconY, Dpi.S(16), Dpi.S(16));
                    break;
                case Kind.Group:
                    g.DrawImage(Icons.Status("online", Dpi.S(12)), x, iconY - Dpi.S(2), Dpi.S(12), Dpi.S(12));
                    g.DrawImage(Icons.Status("online", Dpi.S(12)), x + Dpi.S(5), iconY + Dpi.S(4), Dpi.S(12), Dpi.S(12));
                    break;
                case Kind.Channel:
                    TextRenderer.DrawText(g, "#", fHash, new Rectangle(x, b.Y, Dpi.S(18), b.Height), Theme.SubText,
                        TextFormatFlags.VerticalCenter | TextFormatFlags.HorizontalCenter | TextFormatFlags.NoPadding);
                    break;
            }
            int tx = x + Dpi.S(26), tw = b.Right - tx - Dpi.S(6);
            bool unread = h.Channel != null && s.IsUnread(h.Channel);
            TextRenderer.DrawText(g, h.Title, unread ? fTitleBold : fTitle, new Rectangle(tx, b.Y + Dpi.S(2), tw, Dpi.S(17)), unread ? Icons.Purple : Theme.Text, Flags);
            if (!string.IsNullOrEmpty(h.Sub))
                TextRenderer.DrawText(g, h.Sub, fSub, new Rectangle(tx, b.Y + Dpi.S(19), tw, Dpi.S(14)),
                    h.Kind == Kind.Channel ? Theme.SubText : s.PresenceOf(h.UserId ?? "").MainActivity != null ? Theme.Playing : Theme.SubText, Flags);
        }
    }
}
