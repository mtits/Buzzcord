using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

namespace Buzzcord
{
    // The modern look for the few windows that can't be part of the page, because they come up
    // while it's hidden: a ringing call, an alert's reply box, and the captcha. The colours are
    // the page's own (ui\style.css).
    public static class Flat
    {
        public static bool On { get { return AppContext.Current != null && AppContext.Current.Modern != null; } }

        static Color C(int light, int dark) { return Color.FromArgb(255, Color.FromArgb(Theme.IsDark ? dark : light)); }

        public static Color Back { get { return C(0xFFFFFF, 0x1C1925); } }
        public static Color Line { get { return C(0xE2DDEC, 0x322D3F); } }
        public static Color Ink { get { return C(0x211C2C, 0xEDEAF4); } }
        public static Color Dim { get { return C(0x6A627A, 0xA49CB6); } }
        public static Color Accent { get { return C(0x6A45D1, 0xA68AF5); } }
        public static Color AccentInk { get { return C(0xFFFFFF, 0x171226); } }
        public static Color Hover { get { return C(0xEEEAF6, 0x262133); } }
        public static Color Soft { get { return C(0xE9E2FB, 0x352B57); } }
        public static readonly Color Green = Color.FromArgb(0x1F, 0x8A, 0x50), Red = Color.FromArgb(0xCF, 0x2F, 0x47);

        public static Font Font(float points, bool bold = false) { return Dpi.F(bold ? "Segoe UI Semibold" : "Segoe UI", points); }

        // Colours a window now and when the theme changes. After Theme.Attach, which paints the classic look.
        public static void Attach(Form f)
        {
            Action paint = () => { if (f.IsDisposed) return; Paint(f, Back); f.Invalidate(true); };
            paint();
            Native.RoundCorners(f.Handle);
            Theme.Changed += paint;
            f.FormClosed += (s, e) => Theme.Changed -= paint;
        }

        static void Paint(Control c, Color back)
        {
            c.BackColor = back;
            c.ForeColor = Ink;
            foreach (Control child in c.Controls) if (!(child is Microsoft.Web.WebView2.WinForms.WebView2)) Paint(child, back);
        }

        public static GraphicsPath Round(RectangleF r, float radius)
        {
            float d = radius * 2;
            var p = new GraphicsPath();
            p.AddArc(r.Left, r.Top, d, d, 180, 90);
            p.AddArc(r.Right - d, r.Top, d, d, 270, 90);
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            p.AddArc(r.Left, r.Bottom - d, d, d, 90, 90);
            p.CloseFigure();
            return p;
        }

        // A picture cut to a circle.
        public static void Circle(Graphics g, Image img, Rectangle r)
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (var brush = new TextureBrush(img, WrapMode.Clamp))
            {
                brush.TranslateTransform(r.X, r.Y);
                brush.ScaleTransform((float)r.Width / img.Width, (float)r.Height / img.Height);
                g.FillEllipse(brush, r);
            }
        }
    }

    // A rounded button in the modern layout, an ordinary one in the classic.
    public class FlatButton : Button
    {
        readonly bool flat = Flat.On;
        bool over;
        public Color? Fill;       // null: the quiet kind
        public bool Primary;

        public FlatButton() { if (flat) SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer, true); }

        protected override void OnMouseEnter(EventArgs e) { over = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { over = false; Invalidate(); base.OnMouseLeave(e); }

        protected override void OnPaint(PaintEventArgs e)
        {
            if (!flat) { base.OnPaint(e); return; }
            var g = e.Graphics;
            g.Clear(Parent != null ? Parent.BackColor : Flat.Back);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            Color back = Fill ?? (Primary ? Flat.Accent : over ? Flat.Soft : Flat.Hover), ink = Fill != null ? Color.White : Primary ? Flat.AccentInk : Flat.Ink;
            if (over && (Fill != null || Primary)) back = ControlPaint.Light(back, 0.15f);
            if (!Enabled) { back = Color.FromArgb(120, back); ink = Color.FromArgb(150, ink); }
            using (var path = Flat.Round(new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f), Dpi.S(8f)))
            {
                using (var br = new SolidBrush(back)) g.FillPath(br, path);
                if (Focused && ShowFocusCues) using (var pen = new Pen(Flat.Accent, Dpi.S(2f))) g.DrawPath(pen, path);
            }
            TextRenderer.DrawText(g, Text, Font, ClientRectangle, ink, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix);
        }
    }
}
