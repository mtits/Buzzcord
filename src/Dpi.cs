using System;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace Buzzcord
{
    // Display scaling. Buzzcord is system-DPI aware: fonts (given in points) already grow with the
    // Windows scale setting, so every size given in pixels has to grow with them, or text at 150%
    // spills out of rows and boxes laid out for 100%. Write layout in 100% pixels and pass it
    // through S(); a window built from fixed sizes calls Fit() once, at the end of its constructor.
    // Windows itself scales the window on a monitor with a different setting than the main one.
    // On top of that, Options > Text size makes all of Buzzcord bigger or smaller (fonts through
    // F(), layout through S(), chat pages through ChatCss); it applies from the next start.
    public static class Dpi
    {
        static float scale = -1, user = -1;

        public static readonly int[] TextSizes = { 90, 100, 115, 130 };

        // Options > Text size, as a fraction (1 = normal).
        public static float User
        {
            get
            {
                if (user < 0) user = Math.Max(80, Math.Min(150, Settings.GetInt("TextSize", 100))) / 100f;
                return user;
            }
        }

        public static float Scale
        {
            get
            {
                if (scale < 0)
                {
                    float screen;
                    try { using (var g = Graphics.FromHwnd(IntPtr.Zero)) screen = Math.Max(1f, g.DpiY / 96f); }
                    catch (Exception) { screen = 1f; }
                    scale = screen * User;
                }
                return scale;
            }
        }

        // A font at the chosen text size (the screen's scale applies by itself: sizes are points).
        public static Font F(string family, float points, FontStyle style = FontStyle.Regular)
        {
            return new Font(family, points * User, style);
        }

        // For the chat, mentions, search and profile pages: their CSS with every px size grown by
        // the text size. (IE's CSS zoom would make lines wider than the window instead of wrapping.)
        public static string Css(string css)
        {
            if (User == 1f || string.IsNullOrEmpty(css)) return css;
            var inv = System.Globalization.CultureInfo.InvariantCulture;
            return System.Text.RegularExpressions.Regex.Replace(css, @"(?<![\w.#-])(\d+(?:\.\d+)?)px\b",
                m => Math.Round(double.Parse(m.Groups[1].Value, inv) * User, 1).ToString(inv) + "px");
        }

        // A size in a page's HTML (an image's width, say), grown by the text size.
        public static int Px(int px) { return (int)Math.Round(px * User); }

        public static int S(int px) { return (int)Math.Round(px * Scale); }
        public static float S(float px) { return px * Scale; }
        public static Size S(Size s) { return new Size(S(s.Width), S(s.Height)); }
        public static Size S(int w, int h) { return new Size(S(w), S(h)); }
        public static Point P(int x, int y) { return new Point(S(x), S(y)); }
        public static Rectangle R(int x, int y, int w, int h) { return new Rectangle(S(x), S(y), S(w), S(h)); }
        public static Padding Pad(int all) { return new Padding(S(all)); }
        public static Padding Pad(int l, int t, int r, int b) { return new Padding(S(l), S(t), S(r), S(b)); }

        // Scales a window or control built in 100% pixels, with everything in it: positions,
        // sizes, padding, margins and minimum sizes. Fonts are left alone (they already scale).
        // Call it once, after the controls are added and before anything sizes itself at runtime.
        public static void Fit(Control c)
        {
            if (Scale == 1f) return;
            c.Scale(new SizeF(Scale, Scale));
            Icons(c);
            Buttons(c);
        }

        // An auto-sized button has already grown to fit its scaled font, so scaling it again
        // makes it half again too big. Back to its natural size (never under the classic 75 x 23).
        static void Buttons(Control c)
        {
            var b = c as Button;
            if (b != null && b.AutoSize)
            {
                // Grow-only buttons report at least their current size; measure without that.
                var mode = b.AutoSizeMode;
                b.AutoSizeMode = AutoSizeMode.GrowAndShrink;
                var p = b.PreferredSize;
                b.AutoSizeMode = mode;
                b.Size = new Size(Math.Max(p.Width, S(75)), Math.Max(p.Height, S(23)));
            }
            foreach (Control child in c.Controls) Buttons(child);
        }

        // Toolbars and menus shrink their pictures to 16 px unless told otherwise.
        static void Icons(Control c)
        {
            var strip = c as ToolStrip;
            if (strip != null) Icons(strip);
            foreach (Control child in c.Controls) Icons(child);
        }

        public static void Icons(ToolStrip strip)
        {
            if (Scale == 1f) return;
            strip.ImageScalingSize = S(16, 16);
            foreach (ToolStripItem item in strip.Items)
            {
                var drop = item as ToolStripDropDownItem;
                if (drop != null && drop.HasDropDownItems) Icons(drop.DropDown);
            }
        }

        [DllImport("user32.dll")]
        static extern IntPtr SetThreadDpiAwarenessContext(IntPtr value);

        // The self-test renders windows the way a scaled screen shows them: the thread turns
        // system-DPI aware, chat pages scale too, and the scale is read again. Off undoes the
        // page setting for the host process (PowerShell) afterwards.
        public static void ForTest(bool on)
        {
            if (on) try { SetThreadDpiAwarenessContext(new IntPtr(-2)); } catch (Exception) { }
            Native.SetBrowserDpi(on);
            scale = user = -1;
        }
    }
}
