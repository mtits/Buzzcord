using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace Buzzcord
{
    // What the classic layout does in windows of its own, for the modern page (ui\windows.js):
    // audio, the shortcut, signing in, donating and every question or message Buzzcord has. The
    // rule: in the modern layout nothing opens in the classic look. What has to be a window of its
    // own (a ringing call, an alert's reply box, the captcha) uses Flat.
    public partial class ModernForm
    {
        // The page's name for "not one of these".
        static readonly object NotMine = new object();

        async Task<object> CallWindows(string fn, List<object> args)
        {
            Func<int, string> str = i => i < args.Count && args[i] != null ? Convert.ToString(args[i], CultureInfo.InvariantCulture) : null;
            Func<int, bool> yes = i => i < args.Count && args[i] is bool && (bool)args[i];
            switch (fn)
            {
                case "audio": return Audio();
                case "setAudio": SetAudio(str(0), str(1)); return Audio();
                case "micTest": if (yes(0)) StartMic(); else StopMic(); return true;
                case "hotkey": return Hotkey(null);
                case "setHotkey": return SetHotkey(yes(0), int.Parse(str(1) ?? "0"), int.Parse(str(2) ?? "0"));
                case "setOrder":
                    var order = new List<string>();
                    for (int i = 0; i < args.Count; i++) if (Array.IndexOf(GroupOrder.Default, str(i)) >= 0) order.Add(str(i));
                    GroupOrder.Save(order.Count > 0 ? order : new List<string>(GroupOrder.Default));
                    return true;
                case "presence": return app.RpcStatus();
                case "links": return Json.O("site", Program.SiteUrl, "source", Program.SourceUrl, "paypal", Program.DonateUrl, "gcash", Qr("gcash.png"), "bank", Qr("bank.png"));
                case "games":
                    var found = new List<object>();
                    foreach (var g in PresenceManager.Instance.Detector.Search(str(0), 40)) found.Add(Json.O("id", g.AppId, "name", g.Name));
                    return found;
                case "hiddenGames": return HiddenGames.ForPage();
                case "hideGame": HiddenGames.Set(str(0), str(1), yes(2)); return HiddenGames.ForPage();
                case "reveal": return app.RevealAccounts();
                case "unfriends": return Unfriends();
                case "answer": Answer(str(0), yes(1)); return true;
                case "signIn":
                    if (str(0) == "qr") StartQr();
                    else if (str(0) == "token") await SignInWith((str(1) ?? "").Trim().Trim('"'));
                    else StopQr();
                    return true;
            }
            return NotMine;
        }

        // The permanent log, newest first.
        List<object> Unfriends()
        {
            var list = new List<object>();
            foreach (var e in UnfriendLog.All())
            {
                var w = app.Windows.Find(x => x.Session.TokenKey == e.AccountKey);
                int rel = 0;
                if (w != null) w.Session.Relationships.TryGetValue(e.Id, out rel);
                list.Add(Json.O("key", w != null ? e.AccountKey : null, "id", e.Id, "name", e.Name, "user", e.User, "account", e.Account, "when", UnfriendLog.When(e), "count", e.Count,
                    "again", rel == 1, "pic", w != null ? w.Session.GetUser(e.Id).AvatarUrl(64) : null));
            }
            return list;
        }

        // ---- audio ----

        static JObj Audio()
        {
            return Json.O("inputs", AudioEngine.InputDevices().ConvertAll(x => (object)x), "outputs", AudioEngine.OutputDevices().ConvertAll(x => (object)x),
                "input", VoiceManager.InputDevice, "output", VoiceManager.OutputDevice, "ptt", VoiceManager.PushToTalk, "keyName", VoiceSettingsForm.KeyName((Keys)VoiceManager.PushToTalkKey),
                "sensitivity", VoiceManager.Sensitivity, "gain", VoiceManager.InputGainPercent, "joinMuted", VoiceManager.JoinMuted);
        }

        // Saved and used at once, also by a call that's going on.
        void SetAudio(string key, string value)
        {
            bool device = key == "input" || key == "output";
            if (key == "input") Settings.Set("VoiceInputDevice", value ?? "");
            else if (key == "output") Settings.Set("VoiceOutputDevice", value ?? "");
            else if (key == "ptt") Settings.SetBool("VoicePushToTalk", value == "1");
            else if (key == "key") Settings.SetInt("VoicePttKey", Math.Max(1, Math.Min(254, int.Parse(value))));
            else if (key == "sensitivity") Settings.SetInt("VoiceSensitivity", Math.Max(-80, Math.Min(0, int.Parse(value))));
            else if (key == "gain") Settings.SetInt("VoiceGain", Math.Max(0, Math.Min(200, int.Parse(value))));
            else if (key == "joinMuted") Settings.SetBool("VoiceJoinMuted", value == "1");
            else throw new ArgumentException("unknown audio setting " + key);
            Settings.Save();
            if (VoiceManager.Current != null) VoiceManager.Current.ApplySettings(device);
            if (mic == null) return;
            if (key == "input") StartMic(); else mic.InputGain = VoiceManager.InputGainPercent / 100f;
        }

        // Test my mic: the level, about 15 times a second, until the page or this window goes away.
        AudioEngine mic;
        Timer micTick;
        volatile float micLevel;

        void StartMic()
        {
            StopMic();
            var engine = new AudioEngine { InputGain = VoiceManager.InputGainPercent / 100f };
            engine.InputLevel += db => micLevel = db;
            micLevel = -100;
            try { engine.StartInput(AudioEngine.DeviceIndex(true, VoiceManager.InputDevice)); }
            catch (Exception) { engine.Dispose(); throw; }
            mic = engine;
            micTick = new Timer { Interval = 66 };
            micTick.Tick += (s, e) => Event("mic", Math.Round((double)micLevel, 1));
            micTick.Start();
        }

        void StopMic()
        {
            if (mic == null) return;
            micTick.Dispose();
            mic.Dispose();
            mic = null;
            Event("mic", null);
        }

        // ---- the shortcut ----

        static JObj Hotkey(string problem)
        {
            var c = GlobalHotkey.Saved;
            return Json.O("on", c != null, "text", (c ?? HotkeyCombo.Parse(Settings.Get("Hotkey", "")) ?? HotkeyCombo.Standard).ToString(), "problem", problem);
        }

        // key 0 keeps the saved combination. One that Windows refuses isn't kept.
        static JObj SetHotkey(bool on, int modifiers, int key)
        {
            var old = GlobalHotkey.Saved;
            var combo = key > 0 ? new HotkeyCombo { Modifiers = modifiers & 15, Key = (Keys)(key & 255) } : HotkeyCombo.Parse(Settings.Get("Hotkey", "")) ?? HotkeyCombo.Standard;
            if (on && !combo.IsUsable) return Hotkey("Add Ctrl, Alt or Win. A shortcut with only Shift would get in the way of typing.");
            GlobalHotkey.Save(on ? combo : null);
            var hk = GlobalHotkey.Instance;
            if (hk == null || hk.Apply()) return Hotkey(null);
            string problem = hk.Problem;
            GlobalHotkey.Save(old);
            hk.Apply();
            return Hotkey(problem);
        }

        // ---- pictures ----

        static string Qr(string name)
        {
            using (var img = DonateForm.LoadQr(name)) return img != null ? Data(img) : null;
        }

        static string Data(Image img)
        {
            using (var ms = new MemoryStream())
            {
                img.Save(ms, System.Drawing.Imaging.ImageFormat.Png);
                return "data:image/png;base64," + Convert.ToBase64String(ms.ToArray());
            }
        }

        // ---- questions and messages ----

        class Question
        {
            public JObj What;
            public readonly TaskCompletionSource<bool> Reply = new TaskCompletionSource<bool>();
        }

        readonly Dictionary<string, Question> questions = new Dictionary<string, Question>();
        readonly List<KeyValuePair<string, object>> later = new List<KeyValuePair<string, object>>();   // for a page that's still starting
        int lastQuestion;

        // no: null for a message with just one button. Closing the window counts as no.
        public Task<bool> Ask(string title, string text, string yes, string no)
        {
            ShowWindow();
            string id = (++lastQuestion).ToString(CultureInfo.InvariantCulture);
            var q = new Question { What = Json.O("id", id, "title", title, "text", text, "yes", yes, "no", no) };
            questions[id] = q;
            Event("ask", q.What);
            return q.Reply.Task;
        }

        void Answer(string id, bool yes)
        {
            Question q;
            if (id == null || !questions.TryGetValue(id, out q)) return;
            questions.Remove(id);
            q.Reply.TrySetResult(yes);
        }

        // Opens one of the page's own dialogs or panels.
        public void ShowPage(string name, object value)
        {
            ShowWindow();
            if (pageReady) Event(name, value); else later.Add(new KeyValuePair<string, object>(name, value));
        }

        // The page has just (re)started: what it was asked before that.
        void AskAgain()
        {
            StopMic();
            StopQr();
            foreach (var q in new List<Question>(questions.Values)) Event("ask", q.What);
            foreach (var x in later) Event(x.Key, x.Value);
            later.Clear();
        }

        void CloseWindows()
        {
            StopMic();
            StopQr();
            foreach (var id in new List<string>(questions.Keys)) Answer(id, false);
        }

        // ---- signing in ----

        RemoteAuth auth;

        void StopQr()
        {
            if (auth != null) auth.Dispose();
            auth = null;
        }

        void StartQr()
        {
            StopQr();
            var me = auth = new RemoteAuth();
            Action<Action> ui = a => { if (!IsDisposed) try { BeginInvoke((Action)(() => { if (me == auth) a(); })); } catch (InvalidOperationException) { } };
            me.QrReady += url => ui(() =>
            {
                using (var code = QrCode.Encode(url).ToBitmap(6, 3)) Event("signin", Json.O("qr", Data(code), "text", "Waiting for you to scan…"));
            });
            me.Scanned += (name, picture) => ui(() => Event("signin", Json.O("picture", picture, "text", "Hi " + name + "! Confirm the login on your phone.")));
            me.Succeeded += token => ui(async () =>
            {
                Event("signin", Json.O("text", "Signing in…"));
                try { await SignInWith(token); }
                catch (Exception ex) { Event("signin", Json.O("problem", ex.GetBaseException().Message)); }
            });
            me.Failed += why => ui(() => Event("signin", Json.O("problem", why)));
            me.Start();
        }

        async Task SignInWith(string token)
        {
            string problem = await LoginForm.Check(token);
            if (problem != null) throw new InvalidOperationException(problem);
            StopQr();
            Event("signin", Json.O("done", true));
            app.SignedIn(token);
        }
    }
}
