using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

namespace Buzzcord
{
    // The video window of a call, for both layouts: everyone's cameras and shared screens, and
    // ours. The page (ui\call.html) films, encodes and decodes; VoiceCall sends and receives.
    // Closing it turns our camera and screen share off, and leaves the call itself alone.
    public class CallWindow : Form
    {
        const string Origin = "https://call.buzzcord.example/";
        const string Policy = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob: " + ModernForm.Pictures + "; media-src 'self' blob:; base-uri 'none'; form-action 'none'";

        static CallWindow current;
        // The self-test uses Chromium's pretend camera and screen.
        internal static string ExtraArguments = "", DataFolder = "WebView2-call";

        readonly VoiceCall call;
        WebView2 view = new WebView2 { Dock = DockStyle.Fill };
        readonly System.Windows.Forms.Timer refresh = new System.Windows.Forms.Timer { Interval = 150 };
        readonly Dictionary<string, int> waiting = new Dictionary<string, int>();   // pictures on their way to the page, per tile
        string sentState, first;
        bool pageReady;

        // action: null, "camera", "screen", or "watch" with the user whose screen to watch.
        public static void Open(VoiceCall call, string action = null, string user = null)
        {
            if (call == null) return;
            if (current == null || current.IsDisposed || current.call != call)
            {
                if (current != null && !current.IsDisposed) current.Close();
                current = new CallWindow(call);
            }
            if (action == "watch") call.Watch(user);
            else if (action != null) current.Do(action);
            current.Show();
            if (current.WindowState == FormWindowState.Minimized) current.WindowState = FormWindowState.Normal;
            current.Activate();
        }

        // The Camera and Share buttons elsewhere: on opens the window, off needs no window.
        public static void Toggle(VoiceCall call, bool screen)
        {
            if (call == null) return;
            if (screen ? call.Sharing : call.CameraOn) { if (current != null && !current.IsDisposed) current.Do(screen ? "screen" : "camera"); }
            else Open(call, screen ? "screen" : "camera");
        }

        internal CallWindow(VoiceCall call)
        {
            this.call = call;
            Text = call.Title;
            Icon = Icons.AppIcon(32);
            StartPosition = FormStartPosition.CenterScreen;
            MinimumSize = Dpi.S(380, 320);
            var area = Screen.PrimaryScreen.WorkingArea;
            Size = new Size(Math.Min(Dpi.S(Settings.GetInt("Call.Width", 960)), area.Width), Math.Min(Dpi.S(Settings.GetInt("Call.Height", 640)), area.Height));
            Controls.Add(view);
            Theme.Attach(this, Paper);
            Paper();
            call.Picture += OnPicture;
            call.KeyframeWanted += OnKeyframe;
            call.BitrateWanted += OnBitrate;
            call.Notice += OnNotice;
            VoiceManager.Changed += CallChanged;
            refresh.Tick += (s, e) => SendState();
            FormClosed += (s, e) =>
            {
                refresh.Dispose();
                call.Picture -= OnPicture;
                call.KeyframeWanted -= OnKeyframe;
                call.BitrateWanted -= OnBitrate;
                call.Notice -= OnNotice;
                VoiceManager.Changed -= CallChanged;
                call.StopSharing();
                if (call.CameraOn) call.SetCamera(false, 0, 0);
                call.ShowVideo(false);
                Native.FreeEdge();
                if (current == this) current = null;
            };
            call.ShowVideo(true);
            StartPage();
        }

        void Paper()
        {
            BackColor = Theme.IsDark ? Color.FromArgb(0x13, 0x11, 0x19) : Color.FromArgb(0xEF, 0xEC, 0xF6);
            view.DefaultBackgroundColor = BackColor;
            Native.SetDarkTitleBar(Handle, Theme.IsDark);
            Icon = Icons.AppIcon(32);
            if (pageReady) Event("theme", Theme.IsDark);
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (WindowState == FormWindowState.Normal && FormBorderStyle != FormBorderStyle.None)
            {
                Settings.SetInt("Call.Width", (int)Math.Round(Width / Dpi.Scale));
                Settings.SetInt("Call.Height", (int)Math.Round(Height / Dpi.Scale));
                Settings.Save();
            }
            base.OnFormClosing(e);
        }

        void CallChanged()
        {
            if (IsDisposed) return;
            if (VoiceManager.Current != call) { Close(); return; }
            SendState();
        }

        // ---- the page ----

        async void StartPage()
        {
            try
            {
                CaptchaForm.UseLoader();
                // Sharing a game or another window means this one is behind it, and it has to keep going.
                var options = new CoreWebView2EnvironmentOptions(
                    "--autoplay-policy=no-user-gesture-required --disable-background-timer-throttling --disable-backgrounding-occluded-windows --disable-renderer-backgrounding --disable-features=CalculateNativeWinOcclusion " + ExtraArguments);
                CoreWebView2Environment env = null;
                for (int i = 0; ; i++)
                {
                    try
                    {
                        // An Edge left over from a crash or an older Buzzcord holds on to its folder while
                        // it shuts down. Give it a few seconds, then use another folder.
                        env = await CoreWebView2Environment.CreateAsync(null, Path.Combine(Settings.Folder, DataFolder + (i >= 8 ? "-2" : "")), options);
                        await view.EnsureCoreWebView2Async(env);
                        break;
                    }
                    catch (Exception ex)
                    {
                        if (IsDisposed || i >= 11) throw;
                        Program.Log("call window: Edge isn't ready, trying again: " + ex.GetBaseException().Message);
                    }
                    await System.Threading.Tasks.Task.Delay(500);
                    if (IsDisposed) return;
                    Controls.Remove(view);
                    view.Dispose();
                    view = new WebView2 { Dock = DockStyle.Fill };
                    Controls.Add(view);
                    Paper();
                }
                if (IsDisposed) return;
                var core = view.CoreWebView2;
                core.Settings.AreDevToolsEnabled = Settings.GetBool("DevTools", false);
                core.Settings.AreDefaultContextMenusEnabled = false;
                core.Settings.IsStatusBarEnabled = false;
                core.Settings.AreBrowserAcceleratorKeysEnabled = false;
                core.AddWebResourceRequestedFilter(Origin + "*", CoreWebView2WebResourceContext.All);
                core.WebResourceRequested += (s, e) => e.Response = ModernForm.Serve(env, new Uri(e.Request.Uri).AbsolutePath.TrimStart('/'), Policy);
                core.WebMessageReceived += Received;
                core.NavigationStarting += (s, e) => { if (!e.Uri.StartsWith(Origin)) e.Cancel = true; };
                core.NewWindowRequested += (s, e) => e.Handled = true;
                core.PermissionRequested += (s, e) =>
                    e.State = e.Uri.StartsWith(Origin) && e.PermissionKind == CoreWebView2PermissionKind.Camera ? CoreWebView2PermissionState.Allow : CoreWebView2PermissionState.Deny;
                core.ContainsFullScreenElementChanged += (s, e) => FullScreen(core.ContainsFullScreenElement);
                core.ProcessFailed += (s, e) =>
                {
                    Program.Log("call page: " + e.ProcessFailedKind);
                    if (e.ProcessFailedKind != CoreWebView2ProcessFailedKind.RenderProcessExited) return;
                    // The camera and screen went down with the page; bring the camera back, and ask again for the screen.
                    pageReady = false;
                    first = call.CameraOn ? "camera" : null;
                    if (call.CameraOn) call.SetCamera(false, 0, 0);
                    call.StopSharing();
                    core.Reload();
                };
                core.Navigate(Origin + "call.html");
            }
            catch (Exception ex)
            {
                if (IsDisposed) return;
                Program.Log("call window: " + ex);
                var shown = AppContext.Tell(this, "Video needs Microsoft Edge WebView2, and it didn't start:\n" + ex.GetBaseException().Message + "\n\nThe call goes on without video. If this keeps happening, restart the PC.");
                Close();
            }
        }

        Rectangle before;
        FormWindowState beforeState;

        void FullScreen(bool on)
        {
            if (on == (FormBorderStyle == FormBorderStyle.None)) return;
            if (on)
            {
                beforeState = WindowState;
                WindowState = FormWindowState.Normal;
                before = Bounds;
                FormBorderStyle = FormBorderStyle.None;
                Bounds = Screen.FromControl(this).Bounds;
            }
            else
            {
                FormBorderStyle = FormBorderStyle.Sizable;
                Bounds = before;
                WindowState = beforeState;
            }
        }

        // Clicks the page's button. Picking a screen needs a real click, which this counts as.
        // Edge's screen picker belongs to this window. Its list photographs every window with the ones
        // belonging to it, so this window's picture makes the picker photograph itself, and closing it
        // at that moment locks Edge and Buzzcord up for good. Windows without a title aren't listed.
        bool picking;

        void Do(string action)
        {
            if (!pageReady) { first = action; return; }
            var x = view.CoreWebView2.CallDevToolsProtocolMethodAsync("Runtime.evaluate", Json.Write(Json.O("expression", action == "screen" ? "toggleScreen()" : "toggleCamera()", "userGesture", true)));
        }

        internal static CallWindow ForTest { get { return current; } }
        internal System.Threading.Tasks.Task<string> ScriptForTest(string js) { return pageReady ? view.CoreWebView2.ExecuteScriptAsync(js) : null; }

        void Post(string s)
        {
            if (IsDisposed || !pageReady || view.CoreWebView2 == null) return;
            view.CoreWebView2.PostWebMessageAsString(s);
        }

        void Event(string name, object value) { Post("ev|" + name + "|" + Json.Write(value)); }

        void OnUi(Action a)
        {
            try { if (IsHandleCreated && !IsDisposed) BeginInvoke(a); }
            catch (InvalidOperationException) { }   // closing
        }

        void OnKeyframe(bool screen) { OnUi(() => Event("key", screen)); }
        void OnBitrate(bool screen, int bps) { OnUi(() => Event("rate", Json.O("screen", screen, "bps", (long)bps))); }
        void OnNotice(string text) { OnUi(() => Event("notice", text)); }

        void OnPicture(string tile, byte[] picture, bool key, uint time)
        {
            // The page can't keep up, or is still loading: skip to the next full picture.
            int n;
            lock (waiting)
            {
                waiting.TryGetValue(tile, out n);
                if (!pageReady || n > 60 || n < 0 && !key)
                {
                    if (n >= 0) { waiting[tile] = -1; OnUi(() => call.RestartPicture(tile)); }
                    return;
                }
                waiting[tile] = Math.Max(0, n) + 1;
            }
            string s = "p|" + tile + "|" + (key ? "1" : "0") + "|" + time + "|" + Convert.ToBase64String(picture);
            OnUi(() =>
            {
                lock (waiting) { int left; if (waiting.TryGetValue(tile, out left) && left > 0) waiting[tile] = left - 1; }
                Post(s);
            });
        }

        void Received(object sender, CoreWebView2WebMessageReceivedEventArgs e)
        {
            if (!e.Source.StartsWith(Origin)) return;
            string s = e.TryGetWebMessageAsString();
            if (s.StartsWith("v|"))
            {
                // v|c or s|time|picture
                int a = s.IndexOf('|', 4);
                var picture = Convert.FromBase64String(s.Substring(a + 1));
                uint time = uint.Parse(s.Substring(4, a - 4));
                if (s[2] == 's') call.SendScreen(picture, time); else call.SendCamera(picture, time);
                return;
            }
            var m = Json.ParseObj(s);
            object result = true;
            try { result = Run(m.Str("fn"), m.Arr("args") ?? new List<object>()); }
            catch (Exception ex) { Program.Log("call window: " + ex); result = Json.O("error", ex.Message); }
            Post("ret|" + m.Long("id") + "|" + Json.Write(result));
        }

        object Run(string fn, List<object> args)
        {
            Func<int, string> text = i => i < args.Count ? args[i] as string : null;
            Func<int, int> number = i => i < args.Count && args[i] != null ? Convert.ToInt32(args[i]) : 0;
            switch (fn)
            {
                case "ready":
                    pageReady = true;
                    picking = false;
                    sentState = null;
                    refresh.Start();
                    SendState();
                    if (first != null) { string f = first; first = null; BeginInvoke((Action)(() => Do(f))); }
                    return Theme.IsDark;
                case "camera": call.SetCamera(true, number(0), number(1)); return true;
                case "cameraOff": call.SetCamera(false, 0, 0); return true;
                case "picking":
                    picking = args.Count > 0 && true.Equals(args[0]);
                    Text = picking ? "" : call.Title;
                    return true;
                case "screen": call.StartSharing(number(0), number(1)); return true;
                case "screenOff": call.StopSharing(); return true;
                case "watch": call.Watch(text(0)); return true;
                case "unwatch": call.StopWatching(text(0)); return true;
                case "restart": call.RestartPicture(text(0)); return true;
                case "mute": call.SetMuted(!call.Muted); return true;
                case "deafen": call.SetDeafened(!call.Deafened); return true;
                case "hangup": call.Leave(); return true;
                case "volume": call.SetVolume(text(0), number(1)); return true;
                case "log": Program.Log("call page: " + text(0)); return true;
            }
            return null;
        }

        void SendState()
        {
            if (!pageReady) return;
            if (!picking && Text != call.Title) Text = call.Title;
            string s = Json.Write(ModernModel.Call(call));
            if (s == sentState) return;
            sentState = s;
            Post("ev|call|" + s);
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing) view.Dispose();
            base.Dispose(disposing);
        }
    }
}
