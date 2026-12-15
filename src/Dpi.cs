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
    public static class Dpi
    {
        static float scale = -1;

        public static float Scale
        {
            get
            {
                if (scale < 0)
                {
                    try { using (var g = Graphics.FromHwnd(IntPtr.Zero)) scale = Math.Max(1f, g.DpiY / 96f); }
                    catch (Exception) { scale = 1f; }
                }
                return scale;
            }
        }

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
            scale = -1;
        }
    }
}
