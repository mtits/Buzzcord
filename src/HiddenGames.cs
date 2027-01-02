using System;
using System.Collections.Generic;
using System.Drawing;
using System.Windows.Forms;

namespace Buzzcord
{
    // Games you don't want others to see you in. They apply to every account and stay out of
    // everything Buzzcord tells Discord; "Quiet while gaming" still works in them.
    public static class HiddenGames
    {
        const string Key = "HiddenGames";   // id:name|id:name, names escaped

        public static List<GameDetector.Game> All()
        {
            var list = new List<GameDetector.Game>();
            foreach (var part in Settings.Get(Key, "").Split('|'))
            {
                int colon = part.IndexOf(':');
                if (colon > 0) list.Add(new GameDetector.Game { AppId = part.Substring(0, colon), Name = Uri.UnescapeDataString(part.Substring(colon + 1)) });
            }
            list.Sort((a, b) => string.Compare(a.Name, b.Name, StringComparison.CurrentCultureIgnoreCase));
            return list;
        }

        // By name too: a game's own rich presence often comes under another id than the one in Discord's game list.
        static bool Same(GameDetector.Game g, string appId, string name)
        {
            return g.AppId == appId || name != null && name != PresenceManager.Unnamed && string.Equals(g.Name.Trim(), name.Trim(), StringComparison.OrdinalIgnoreCase);
        }

        public static bool Has(List<GameDetector.Game> hidden, string appId, string name) { return hidden.Exists(g => Same(g, appId, name)); }

        public static void Set(string appId, string name, bool hide)
        {
            if (string.IsNullOrEmpty(appId)) return;
            var list = All();
            list.RemoveAll(g => Same(g, appId, name));
            if (hide) list.Add(new GameDetector.Game { AppId = appId, Name = string.IsNullOrEmpty(name) ? PresenceManager.Unnamed : name });
            Settings.Set(Key, string.Join("|", list.ConvertAll(g => g.AppId + ":" + Uri.EscapeDataString(g.Name)).ToArray()));
            Settings.Save();
            if (PresenceManager.Instance != null) PresenceManager.Instance.Push();
        }

        // Running now first, then the hidden ones that aren't.
        public static List<GameDetector.Game> Choices()
        {
            var list = PresenceManager.Instance.Playing();
            foreach (var g in All()) if (!list.Exists(x => Same(g, x.AppId, x.Name))) list.Add(g);
            return list;
        }

        public static List<object> ForPage()
        {
            var hidden = All();
            var playing = PresenceManager.Instance.Playing();
            return Choices().ConvertAll(g => (object)Json.O("id", g.AppId, "name", g.Name, "hidden", Has(hidden, g.AppId, g.Name), "now", playing.Exists(x => x.AppId == g.AppId)));
        }
    }

    // The classic layout's window for them. The modern one has a dialog in its page.
    public class HiddenGamesForm : Form
    {
        readonly CheckedListBox list = new CheckedListBox { Dock = DockStyle.Fill, IntegralHeight = false, CheckOnClick = true };
        bool filling;

        public HiddenGamesForm()
        {
            Text = "Hidden games";
            Icon = Icons.AppIcon(32);
            Font = Dpi.F("Tahoma", 8.25f);
            ClientSize = new Size(340, 320);
            StartPosition = FormStartPosition.CenterParent;
            MinimizeBox = MaximizeBox = false;
            ShowInTaskbar = false;
            var note = new Label { Dock = DockStyle.Top, Height = 46, Text = "Friends don't see you playing the games ticked here, on any of your accounts. Games running now are listed too." };
            var buttons = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 34, FlowDirection = FlowDirection.RightToLeft, Padding = new Padding(4) };
            var close = new Button { Text = "Close", DialogResult = DialogResult.Cancel };
            var add = new Button { Text = "Add a game...", AutoSize = true };
            buttons.Controls.Add(close);
            buttons.Controls.Add(add);
            CancelButton = close;
            var body = new Panel { Dock = DockStyle.Fill, Padding = new Padding(6) };
            body.Controls.Add(list);
            body.Controls.Add(note);
            Controls.Add(body);
            Controls.Add(buttons);
            Dpi.Fit(this);
            list.ItemCheck += (s, e) =>
            {
                var g = (GameDetector.Game)list.Items[e.Index];
                if (!filling) HiddenGames.Set(g.AppId, g.Name, e.NewValue == CheckState.Checked);
            };
            add.Click += (s, e) =>
            {
                using (var f = new GamePickerForm("Hide a game"))
                    if (f.ShowDialog(this) == DialogResult.OK && f.AppId != null) { HiddenGames.Set(f.AppId, f.GameName, true); Fill(); }
            };
            Fill();
            Theme.Attach(this, null);
        }

        void Fill()
        {
            filling = true;
            list.Items.Clear();
            var hidden = HiddenGames.All();
            foreach (var g in HiddenGames.Choices()) list.Items.Add(g, HiddenGames.Has(hidden, g.AppId, g.Name));
            filling = false;
        }
    }
}
