using System;
using System.Collections.Generic;
using System.Drawing;
using System.Windows.Forms;

namespace Buzzcord
{
    // The classic layout's window for chats being downloaded. The modern one shows them under its list.
    public class ChatDownloadsForm : Form
    {
        static ChatDownloadsForm open;
        readonly ListView list = new ListView { Dock = DockStyle.Fill, View = View.Details, FullRowSelect = true, HideSelection = false, MultiSelect = false, BorderStyle = BorderStyle.None, ShowItemToolTips = true };
        readonly Button stop = new Button { Text = "Stop", AutoSize = true }, go = new Button { Text = "Continue", AutoSize = true }, show = new Button { Text = "Open", AutoSize = true };
        readonly Timer refresh = new Timer { Interval = 500 };
        bool dirty = true;

        public const string Question = "This saves every message, picture, video and file in this chat, back to the first one, with a page you can read without the internet.\n\n"
            + "It goes slowly on purpose, so a long chat can take hours and a lot of disk space. You can keep using Buzzcord, and it goes on after a restart.\n\n"
            + "Discord doesn't allow apps like Buzzcord, and downloading a lot is easier to notice than normal use.\n\nDownload it?";

        public static async void Offer(BuddyListForm owner, Session s, Channel c)
        {
            string page = ChatDownloads.PageOf(s, c);
            bool yes = await AppContext.Ask(owner, "Download whole chat", page != null ? "You've downloaded this chat before. Add what's new since then?" : Question, "Download", "Cancel");
            if (!yes) { if (page != null) Open(); return; }
            try { ChatDownloads.Start(s, c); }
            catch (Exception ex) { var told = AppContext.Tell(owner, ex.Message); return; }
            Open();
        }

        public static void Open()
        {
            if (open == null || open.IsDisposed) open = new ChatDownloadsForm();
            open.Fill();
            open.Show();
            open.Activate();
        }

        ChatDownloadsForm()
        {
            Text = "Chat downloads";
            Icon = Icons.AppIcon(32);
            Font = Dpi.F("Tahoma", 8.25f);
            Size = new Size(620, 260);
            MinimumSize = new Size(380, 180);
            StartPosition = FormStartPosition.CenterScreen;
            KeyPreview = true;
            var bar = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 38, Padding = new Padding(6, 4, 6, 4), FlowDirection = FlowDirection.RightToLeft };
            bar.Controls.AddRange(new Control[] { show, go, stop });
            Controls.Add(list);
            Controls.Add(bar);
            Dpi.Fit(this);
            list.Columns.Add("Chat", Dpi.S(170));
            list.Columns.Add("Progress", Dpi.S(420));
            Action changed = () => dirty = true;
            ChatDownloads.Changed += changed;
            refresh.Tick += (s, e) => { if (dirty) Fill(); };
            refresh.Start();
            FormClosed += (s, e) => { ChatDownloads.Changed -= changed; refresh.Dispose(); };
            list.SelectedIndexChanged += (s, e) => Buttons();
            stop.Click += (s, e) => { var d = Chosen; if (d != null) ChatDownloads.Cancel(d); };
            go.Click += (s, e) => { var d = Chosen; if (d != null) ChatDownloads.Start(d.Session, d.Channel); };
            Action page = () => { var d = Chosen; if (d != null && ChatDownloads.PageOf(d.Session, d.Channel) != null) ChatDownloads.Open(d.PagePath); };
            show.Click += (s, e) => page();
            list.DoubleClick += (s, e) => page();
            KeyDown += (o, e) => { if (e.KeyCode == Keys.Escape) Close(); };
            Action colors = () => { BackColor = Theme.Panel; list.BackColor = Theme.Window; list.ForeColor = Theme.Text; };
            Theme.Attach(this, colors);
            Theme.Apply(this);
            colors();
        }

        ChatDownload Chosen { get { return list.SelectedItems.Count > 0 ? (ChatDownload)list.SelectedItems[0].Tag : null; } }

        void Fill()
        {
            dirty = false;
            var shown = ChatDownloads.All.FindAll(d => !HiddenAccounts.Is(d.Session));
            var chosen = Chosen;
            list.BeginUpdate();
            while (list.Items.Count > shown.Count) list.Items.RemoveAt(list.Items.Count - 1);
            for (int i = 0; i < shown.Count; i++)
            {
                var d = shown[i];
                string text = ChatDownloads.Describe(d);
                if (i == list.Items.Count) list.Items.Add(new ListViewItem(new[] { "", "" }));
                var item = list.Items[i];
                item.Tag = d;
                item.Text = d.Title;
                item.SubItems[1].Text = text;
                item.ToolTipText = text;
                item.Selected = d == chosen || chosen == null && i == shown.Count - 1;
            }
            list.EndUpdate();
            Buttons();
        }

        void Buttons()
        {
            var d = Chosen;
            stop.Enabled = d != null && d.Active && !d.Stopping;
            go.Enabled = d != null && !d.Active;
            show.Enabled = d != null && d.State == "done";
        }
    }
}
