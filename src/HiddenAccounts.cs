using System;
using System.Collections.Generic;
using System.Globalization;
using System.Windows.Forms;

namespace Buzzcord
{
    // Accounts put out of sight until Reveal Accounts (right-click the + that adds an account).
    // A hidden account stays signed in and keeps saving files, chat logs, alerts and unfriends,
    // but nothing on screen, in the tray or in the speakers says it's there. Kept across restarts.
    public static class HiddenAccounts
    {
        static string Setting(string key) { return "Hidden." + key; }

        public static bool Is(string key) { return Settings.Get(Setting(key), "").Length > 0; }
        public static bool Is(Session s) { return Is(s.TokenKey); }

        // When it was hidden; what came in after that is news when it's revealed.
        public static DateTime Since(Session s)
        {
            DateTime t;
            return DateTime.TryParse(Settings.Get(Setting(s.TokenKey), ""), CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out t) ? t : DateTime.Now;
        }

        public static void Set(Session s, bool hidden)
        {
            Settings.Set(Setting(s.TokenKey), hidden ? DateTime.Now.ToString("o") : "");
            Settings.Save();
        }

        // Every window that belongs to this account alone; each sets its Tag to the session.
        public static void CloseWindows(Session s)
        {
            var mine = new List<Form>();
            foreach (Form f in Application.OpenForms) if (f.Tag == s) mine.Add(f);
            foreach (var f in mine) f.Close();
        }

        // Right-clicking an "Add account" menu item offers Reveal Accounts, like the + in the modern
        // layout. It's there whether or not anything is hidden, so it gives nothing away.
        public static void OfferReveal(ToolStripItem addAccount, AppContext app)
        {
            addAccount.MouseUp += (s, e) =>
            {
                if (e.Button != MouseButtons.Right) return;
                var at = Cursor.Position;
                var menu = new ContextMenuStrip();
                menu.Items.Add("Reveal Accounts", null, (a, b) => { if (app.RevealAccounts() == 0) AppContext.Tell(null, "No accounts are hidden."); });
                menu.Closed += (a, b) => menu.BeginInvoke((Action)menu.Dispose);
                menu.Show(at);
            };
        }
    }
}
