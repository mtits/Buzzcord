using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace Buzzcord
{
    // --selftest <report> [--live] [--ui <folder>]
    //   offline checks always; --live also talks to Discord without signing in;
    //   --ui renders the windows with made-up data into PNGs.
    static partial class SelfTest
    {
        static StringBuilder report;
        static int failures;

        public static int Run(string reportPath, string[] args)
        {
            report = new StringBuilder();
            // --only "Voice:,Video:" or --skip: checks by the start of their name, to run parts side by side
            // (each needs its own TMP, since the test data goes there).
            only = Names(args, "--only");
            skip = Names(args, "--skip");
            if (PresenceManager.Instance == null) PresenceManager.Instance = new PresenceManager();   // whichever part runs
            failures = 0;
            bool live = Array.IndexOf(args, "--live") >= 0;
            int ui = Array.IndexOf(args, "--ui");
            string uiDir = ui >= 0 && ui + 1 < args.Length ? args[ui + 1] : null;
            // --dpi: render as a system-DPI-aware app on this screen (150% on a 4K monitor, say).
            bool dpi = Array.IndexOf(args, "--dpi") >= 0;
            // --text 130: render with Options > Text size set (in percent).
            int text = Array.IndexOf(args, "--text");
            Settings.SetInt("TextSize", text >= 0 && text + 1 < args.Length ? int.Parse(args[text + 1]) : 100);
            Dpi.ForTest(dpi);

            Check("JSON round trip", JsonRoundTrip);
            Check("Message HTML escapes and formats", MarkupTest);
            Check("QR code layout", QrTest);
            Check("Permission math", PermissionTest);
            Check("Rich presence pipe", PipeTest);
            Check("Quiet rules (Busy, gaming, normal)", QuietTest);
            Check("Friend sign-in detection", SignInTest);
            Check("Game visibility to friends", GameVisibilityTest);
            Check("Profile game lists", GameBoardTest);
            Check("Discord mutes and mention rules", MuteTest);
            Check("Reaction updates", ReactionTest);
            Check("Message archive", ArchiveTest);
            Check("Unfriend detection", UnfriendTest);
            Check("Unfriend log: live, while closed, permanent", UnfriendLogTest);
            Check("Hidden accounts: silent, uncounted, back on reveal", HiddenAccountTest);
            Check("Download whole chat: everything, once, and on from a stop", ChatDownloadTest);
            Check("Download whole chat: the queue", ChatDownloadQueueTest);
            Check("Hidden games stay out of what others see", HiddenGamesTest);
            Check("Group order", GroupOrderTest);
            Check("Accepting a friend request, captcha included", AcceptFriendTest);
            Check("The channel a server opens on", StartChannelTest);
            Check("Modern layout: a full profile", AboutTest);
            Check("Playing now: friends in a game, by game", PlayingGroupTest);
            Check("Modern layout: what the page is told", ModernModelTest);
            Check("Modern layout: messages, escaped", ModernMessageTest);
            Check("Modern layout: the page is inside the exe", ModernPageTest);
            Check("Auto-Away rules", AutoAwayTest);
            Check("Unread: never-opened DMs and message requests", UnreadRulesTest);
            Check("Notification reply targeting", ReplyTargetTest);
            Check("Buddy list shortcut parsing", HotkeyParseTest);
            Check("Server member list", MemberListTest);
            Check("Color emoji", EmojiTest);
            Check("Updates: versions, releases, unpacking", UpdateParseTest);
            Check("Updates: newest Windows release from the list", UpdatePickTest);
            Check("Updates: the release feed when GitHub limits requests", UpdateFeedTest);
            Check("Friend request links take their own clicks", RowActionTest);
            Check("Friend request errors are explained", FriendErrorTest);
            Check("Blocking: the block list", BlockListTest);
            Check("Blocking: blocking a friend yourself isn't an unfriend alert", BlockNoAlertTest);
            Check("Blocking: blocked messages are folded and don't count", BlockedMessagesTest);
            Check("Remove from Recent: one-to-one chats only", RemoveFromRecentTest);
            Check("Mentions & notifications: newest at the bottom", AlertsOrderTest);
            Check("Uploads: Discord's limits by Nitro and server boost", UploadLimitsTest);
            Check("Uploads: what Buzzcord says about the limit", UploadMessagesTest);
            Check("Uploads: attaching within the limit, 10 files at most", UploadCheckTest);
            Check("Paste: files, text, and pictures in their own format (GIF stays GIF)", PasteTest);
            Check("Updates: swapping files and rolling back", UpdateApplyTest);
            Check("Ctrl+K: best matches first", QuickSwitchScoreTest);
            Check("Picture cache: only addresses that never change", ImageCacheRulesTest);
            Check("Donate QR codes", DonateQrTest);
            Check("Shortcut and startup command", LaunchCommandTest);
            Check("Voice: AES-GCM", GcmTest);
            Check("Voice: HKDF and MLS encoding", HkdfAndTlsTest);
            Check("Voice: P-256 keys, ECDH, ECDSA", P256Test);
            Check("Voice: HPKE", HpkeTest);
            Check("MLS: tree math", MlsTreeMathTest);
            Check("MLS: crypto basics", MlsCryptoBasicsTest);
            Check("MLS: key schedule", MlsKeyScheduleTest);
            Check("MLS: transcript hashes", MlsTranscriptTest);
            Check("MLS: message encoding", MlsMessagesTest);
            Check("MLS: tree validation", MlsTreeValidationTest);
            Check("MLS: tree operations", MlsTreeOperationsTest);
            Check("MLS: TreeKEM update paths", MlsTreeKemTest);
            Check("MLS: Welcome", MlsWelcomeTest);
            Check("MLS: message protection", MlsMessageProtectionTest);
            Check("MLS: joining from a Welcome", () => MlsPassiveClientTest("passive-client-welcome"));
            Check("MLS: following commits", () => MlsPassiveClientTest("passive-client-handling-commit"));
            Check("DAVE: frame format", DaveFrameTest);
            Check("DAVE: simulated call", DaveCallTest);
            Check("Voice: RTP transport encryption", RtpTest);
            Check("Voice: Opus, voice activity, jitter buffer", OpusTest);
            Check("Voice: call against a fake voice server", VoiceCallTest);
            Check("Voice: call events and ringing", CallEventsTest);
            Check("Voice: joining and leaving through the call manager", VoiceManagerTest);
            Check("Voice: survives six connection drops", VoiceManyDropsTest);
            Check("Voice: notices a server that stopped answering", VoiceFrozenTest);
            Check("Voice: starts a new session when the old one is refused", VoiceSessionLostTest);
            Check("Voice: follows the call to another server", VoiceServerMoveTest);
            Check("Voice: rejoins when the main connection starts over", VoiceNewSessionTest);
            Check("Voice: outlasts an internet outage", VoiceOutageTest);
            Check("Voice: calls again right after hanging up", VoiceRejoinTest);
            Check("Voice: stays out after being removed", VoiceKickedTest);
            Check("Voice: starts over when the encryption keys never come", VoiceNoKeysTest);
            Check("Video: end-to-end encryption of H.264", VideoEncryptionTest);
            Check("Video: packets, loss and repair", VideoLossTest);
            Check("Video: cameras both ways, through loss and reconnects", VideoCameraTest);
            Check("Video: sharing a screen, through reconnects", VideoShareTest);
            Check("Video: watching a shared screen", VideoWatchTest);
            Check("Video: a share Discord refuses", VideoShareDeniedTest);
            Check("Video: voice still works where video is refused", VideoRefusedTest);
            if (live)
            {
                Check("Gateway rejects a fake token with 4004", GatewayTest);
                Check("QR login handshake reaches a code", () => RemoteAuthTest(uiDir));
                Check("Updates: GitHub's latest release", UpdateLiveTest);
                Check("Updates: GitHub's release feed", UpdateFeedLiveTest);
            }
            if (uiDir != null) Check("Render windows", () => RenderUi(uiDir));
            Settings.SetInt("TextSize", 100);
            Dpi.ForTest(false);

            report.AppendLine(failures == 0 ? "ALL PASSED" : failures + " FAILED");
            File.WriteAllText(reportPath, report.ToString());
            return failures == 0 ? 0 : 1;
        }

        static string[] only, skip;

        static string[] Names(string[] args, string option)
        {
            int i = Array.IndexOf(args, option);
            return i >= 0 && i + 1 < args.Length ? args[i + 1].Split(',') : new string[0];
        }

        static void Check(string name, Func<string> test)
        {
            if (only.Length > 0 && !only.Any(name.StartsWith) || skip.Any(name.StartsWith)) return;
            try
            {
                string detail = test();
                report.AppendLine("PASS  " + name + (string.IsNullOrEmpty(detail) ? "" : "  -- " + detail));
            }
            catch (Exception ex)
            {
                failures++;
                report.AppendLine("FAIL  " + name + "  -- " + ex.GetBaseException().Message);
            }
        }

        static void Assert(bool ok, string what) { if (!ok) throw new Exception(what); }

        static string JsonRoundTrip()
        {
            string src = "{\"a\":[1,2.5,\"x\\n\\u00e9\\\"\",true,null,{\"b\":-3}],\"id\":\"123456789012345678\",\"big\":1234567890123}";
            var o = Json.ParseObj(src);
            Assert(o.Arr("a").Count == 6, "array length");
            Assert((string)o.Arr("a")[2] == "x\né\"", "string escapes");
            Assert(o.Long("big") == 1234567890123L, "long");
            string back = Json.Write(o);
            Assert(Json.Write(Json.ParseObj(back)) == back, "stable output");
            return back.Length + " chars";
        }

        // Discord's inbox (40 mentions, newest first) from a stand-in: the first page lands at the
        // bottom, newest last, and "Show older mentions" puts the next page above it.
        static void RenderMentions(Session s, BuddyListForm list, string dir)
        {
            var all = new List<object>();
            for (int i = 40; i >= 1; i--)
                all.Add(Json.O("id", (1300000000000000000L + i * 1000000000000L).ToString(), "channel_id", "911", "type", 0L,
                    "content", "@Marc mention number " + i.ToString("00"), "mentions", new List<object> { Json.O("id", "100") }, "author", Json.O("id", i % 2 == 0 ? "200" : "201")));
            AlertsForm.MentionsForTest = before =>
            {
                var page = new List<object>();
                foreach (JObj m in all) if ((before == null || Snowflake.Compare(m.Str("id"), before) < 0) && page.Count < 25) page.Add(m);
                return page;
            };
            var f = new AlertsForm(s, list) { StartPosition = FormStartPosition.Manual, Location = new Point(360, 80) };
            try
            {
                f.Show();
                Pump(1500);
                f.ShowMentionsTab();
                Pump(1500);
                string text = f.PageText();
                Assert(text.IndexOf("mention number 16") >= 0 && text.IndexOf("mention number 16") < text.IndexOf("mention number 40"), "first page should read oldest to newest");
                Assert(text.IndexOf("mention number 15") < 0 && text.TrimStart().StartsWith("Show older mentions"), "the older link sits at the top");
                Capture(f, Path.Combine(dir, "alerts-mentions.png"));
                f.LoadOlderMentions();
                Pump(1200);
                text = f.PageText();
                Assert(text.TrimStart().StartsWith("No older mentions."), "after the last page: " + text.Substring(0, Math.Min(80, text.Length)));
                int a = text.IndexOf("mention number 01"), b = text.IndexOf("mention number 15"), c = text.IndexOf("mention number 16"), d = text.IndexOf("mention number 40");
                Assert(a >= 0 && a < b && b < c && c < d, "the older page should go in above, oldest first");
            }
            finally
            {
                AlertsForm.MentionsForTest = null;
                f.Close();
            }
        }

        // The strip above the message box: a picture, a file near the limit, and one over it
        // (refused, with the note).
        static void RenderAttachments(ChatForm chat, string dir)
        {
            string tmp = Path.Combine(Path.GetTempPath(), "Buzzcord-selftest-attach");
            Directory.CreateDirectory(tmp);
            string pic = Path.Combine(tmp, "screenshot.png"), near = Path.Combine(tmp, "gameplay clip.mp4"), big = Path.Combine(tmp, "full match.mp4");
            using (var bmp = new Bitmap(64, 48))
            {
                using (var g = Graphics.FromImage(bmp)) using (var br = new System.Drawing.Drawing2D.LinearGradientBrush(new Rectangle(0, 0, 64, 48), Color.MediumPurple, Color.Orange, 30f)) g.FillRectangle(br, 0, 0, 64, 48);
                bmp.Save(pic, System.Drawing.Imaging.ImageFormat.Png);
            }
            using (var fs = File.Create(near)) fs.SetLength(19 * UploadLimits.MB);
            using (var fs = File.Create(big)) fs.SetLength(84 * UploadLimits.MB);
            try
            {
                chat.AttachForTest(new[] { pic, near, big });
                Pump(800);
                Capture(chat, Path.Combine(dir, "chat-attach.png"));
            }
            finally
            {
                chat.ClearAttachmentsForTest();
                foreach (var f in new[] { pic, near, big }) try { File.Delete(f); } catch (Exception) { }
            }
        }

        static Session FakeSession(string token = "MTIzNDU2Nzg5.fake.token")
        {
            var s = new Session(token);
            s.Inject("READY", Json.ParseObj(@"{
                ""session_id"":""x"",
                ""user"":{""id"":""100"",""username"":""marc"",""global_name"":""Marc"",""avatar"":null,""discriminator"":""0""},
                ""users"":[
                    {""id"":""200"",""username"":""alyssa"",""global_name"":""Alyssa"",""avatar"":null,""discriminator"":""0""},
                    {""id"":""201"",""username"":""ben"",""global_name"":""Ben"",""avatar"":null,""discriminator"":""0""},
                    {""id"":""202"",""username"":""carlo"",""global_name"":null,""avatar"":null,""discriminator"":""0""},
                    {""id"":""203"",""username"":""dina"",""global_name"":""Dina"",""avatar"":null,""discriminator"":""0""},
                    {""id"":""204"",""username"":""xenia"",""global_name"":""\u2661 \ud835\udce7\ud835\udcee\ud835\udcf7\ud835\udcf2\ud835\udcea \u2661 \u2728"",""avatar"":null,""discriminator"":""0""},
                    {""id"":""205"",""username"":""kawakaze"",""global_name"":""Kawakaze"",""avatar"":null,""discriminator"":""0""},
                    {""id"":""206"",""username"":""lyne"",""global_name"":""Lyne"",""avatar"":null,""discriminator"":""0""}],
                ""relationships"":[{""id"":""200"",""type"":1},{""id"":""201"",""type"":1},{""id"":""202"",""type"":1},{""id"":""203"",""type"":1},{""id"":""204"",""type"":1},{""id"":""205"",""type"":3},{""id"":""206"",""type"":4}],
                ""private_channels"":[
                    {""id"":""500"",""type"":1,""recipient_ids"":[""200""],""last_message_id"":""1300000000000000000""},
                    {""id"":""501"",""type"":3,""name"":""Valo squad"",""recipient_ids"":[""200"",""201"",""202""],""last_message_id"":""1290000000000000000""}],
                ""guilds"":[{""id"":""900"",""properties"":{""name"":""PH Gamers"",""icon"":null,""owner_id"":""999""},
                    ""roles"":[{""id"":""900"",""permissions"":""3072"",""position"":0},{""id"":""901"",""permissions"":""0"",""position"":1,""name"":""Mods"",""color"":15277667}],
                    ""emojis"":[],
                    ""channels"":[
                        {""id"":""910"",""type"":4,""name"":""Text Channels"",""position"":0},
                        {""id"":""911"",""type"":0,""name"":""general"",""parent_id"":""910"",""position"":0,""last_message_id"":""1300000000000000001""},
                        {""id"":""912"",""type"":0,""name"":""clips"",""parent_id"":""910"",""position"":1,""last_message_id"":""1300000000000000009""},
                        {""id"":""913"",""type"":0,""name"":""mods-only"",""parent_id"":""910"",""position"":2,
                            ""permission_overwrites"":[{""id"":""900"",""type"":0,""allow"":""0"",""deny"":""1024""}]},
                        {""id"":""914"",""type"":2,""name"":""Lounge"",""parent_id"":""910"",""position"":3}],
                    ""voice_states"":[{""user_id"":""200"",""channel_id"":""914"",""session_id"":""a""},{""user_id"":""201"",""channel_id"":""914"",""session_id"":""b"",""self_mute"":true}]}],
                ""merged_members"":[[{""user_id"":""100"",""roles"":[""901""]}]],
                ""read_state"":{""entries"":[{""id"":""500"",""last_message_id"":""1200000000000000000""}]},
                ""user_guild_settings"":{""entries"":[{""guild_id"":""900"",""muted"":false,""message_notifications"":1,""suppress_everyone"":true,
                    ""channel_overrides"":[{""channel_id"":""912"",""muted"":true}]}]},
                ""merged_presences"":{""friends"":[
                    {""user_id"":""200"",""status"":""online"",""activities"":[{""type"":0,""name"":""VALORANT"",""application_id"":""700136079562375258"",""details"":""Competitive"",""state"":""In Queue"",""timestamps"":{""start"":" + (PresenceManager.NowMs() - 754000) + @"},""party"":{""size"":[2,5]}}]},
                    {""user_id"":""201"",""status"":""idle"",""activities"":[{""type"":4,""name"":""Custom Status"",""state"":""brb eating""}]},
                    {""user_id"":""204"",""status"":""online"",""activities"":[]},
                    {""user_id"":""203"",""status"":""dnd"",""activities"":[{""type"":2,""name"":""Spotify"",""details"":""Ikaw"",""state"":""Yeng Constantino""}]}]}
            }"));
            return s;
        }

        static string MarkupTest()
        {
            if (PresenceManager.Instance == null) PresenceManager.Instance = new PresenceManager();
            var s = FakeSession();
            string html = MessageHtml.Content(s, "<script>alert(1)</script> **bold** <@200> https://example.com/a_b_c?x=1&y=2 `<i>` <t:0:D> [link](javascript:alert(1)) ||spoil||");
            Assert(!html.Contains("<script"), "script tag leaked");
            Assert(html.Contains("<b>bold</b>"), "bold");
            Assert(html.Contains("@Alyssa"), "mention: " + html);
            Assert(html.Contains("href=\"https://example.com/a_b_c?x=1&amp;y=2\""), "link: " + html);
            Assert(html.Contains("<code>&lt;i&gt;</code>"), "inline code");
            Assert(!html.Contains("href=\"javascript"), "javascript link");
            Assert(html.Contains("class=\"sp\""), "spoiler");
            var msg = Json.ParseObj("{\"id\":\"1300000000000000002\",\"channel_id\":\"500\",\"type\":0,\"content\":\"hi\",\"author\":{\"id\":\"200\",\"username\":\"alyssa\"},"
                + "\"attachments\":[{\"id\":\"1\",\"filename\":\"clip.mp4\",\"url\":\"https://cdn.discordapp.com/x/clip.mp4?ex=1\",\"proxy_url\":\"https://media.discordapp.net/x/clip.mp4?ex=1\",\"size\":2048000,\"width\":1920,\"height\":1080,\"content_type\":\"video/mp4\"},"
                + "{\"id\":\"2\",\"filename\":\"\\\"><img src=x onerror=alert(1)>.png\",\"url\":\"javascript:alert(1)\",\"size\":10}]}");
            string full = MessageHtml.Render(s, msg);
            Assert(full.Contains("<video"), "video element");
            Assert(!full.Contains("<img src=x"), "attribute injection: " + full);
            Assert(!full.Contains("src=\"javascript"), "javascript src");
            return html.Length + "+" + full.Length + " chars";
        }

        static string QrTest()
        {
            var qr = QrCode.Encode("https://discord.com/ra/abcdefghijklmnopqrstuvwxyz0123456789ABCDEFG");
            Assert(qr.Version == 5 && qr.Size == 37, "expected version 5, got " + qr.Version);
            // Finder corners and timing pattern.
            Assert(qr[0, 0] && qr[6, 0] && qr[0, 6] && !qr[1, 1] && qr[3, 3], "top-left finder");
            Assert(qr[qr.Size - 1, 0] && qr[0, qr.Size - 1], "other finders");
            for (int i = 8; i < qr.Size - 8; i++) Assert(qr[i, 6] == (i % 2 == 0) && qr[6, i] == (i % 2 == 0), "timing at " + i);
            Assert(qr[8, qr.Size - 8], "dark module");
            // Both copies of the format bits must agree.
            int a = 0, b = 0;
            for (int i = 0; i <= 5; i++) a |= (qr[8, i] ? 1 : 0) << i;
            a |= (qr[8, 7] ? 1 : 0) << 6; a |= (qr[8, 8] ? 1 : 0) << 7; a |= (qr[7, 8] ? 1 : 0) << 8;
            for (int i = 9; i < 15; i++) a |= (qr[14 - i, 8] ? 1 : 0) << i;
            for (int i = 0; i < 8; i++) b |= (qr[qr.Size - 1 - i, 8] ? 1 : 0) << i;
            for (int i = 8; i < 15; i++) b |= (qr[8, qr.Size - 15 + i] ? 1 : 0) << i;
            Assert(a == b, "format copies differ");
            int fmt = a ^ 0x5412;
            Assert((fmt >> 13) == 0, "ECC level is not M");
            return "version " + qr.Version + ", mask " + ((fmt >> 10) & 7);
        }

        static string PermissionTest()
        {
            var s = FakeSession();
            var g = s.Guilds["900"];
            Assert(g.CanView(g.Channels["911"], "100"), "general visible");
            Assert(!g.CanView(g.Channels["913"], "100"), "mods-only hidden");
            Assert(s.IsUnread(s.PrivateChannels["500"]), "DM unread");
            return null;
        }

        static string HiddenGamesTest()
        {
            var before = PresenceManager.Instance;
            string kept = Settings.Get("HiddenGames", "");
            try
            {
                Settings.Set("HiddenGames", "");
                var pm = PresenceManager.Instance = new PresenceManager();
                pm.NameForTest("111", "Odd | na:me, 50% é");
                pm.NameForTest("222", "Sun Haven");
                pm.SetRpc(1, "111", Json.O("details", "Ranked"), 1);
                pm.SetRpc(2, "222", Json.O("details", "Farming"), 2);
                for (int i = 0; i < 50 && pm.Playing().Count < 2; i++) Pump(100);
                Func<string> seen = () => string.Join(",", pm.ActivitiesFor(null).ConvertAll(a => a.Str("application_id")).ToArray());
                Assert(pm.Playing().Count == 2 && seen().Length == 7, "both games shared at first: " + seen());
                int pushes = 0;
                pm.Changed += () => pushes++;
                string odd = pm.Playing().Find(g => g.AppId == "111").Name;
                HiddenGames.Set("111", odd, true);
                Assert(seen() == "222" && pushes == 1, "hidden at once, and Discord told: " + seen());
                Assert(HiddenGames.All().Count == 1 && HiddenGames.All()[0].Name == odd, "the name is kept");
                HiddenGames.Set("999", "SUN HAVEN", true);   // the same game under the id of Discord's list
                Assert(seen() == "" && pm.Playing().Count == 2, "hidden by name too");
                Assert(HiddenGames.Choices().Count == 2, "each game listed once");
                HiddenGames.Set("222", "Sun Haven", false);
                Assert(seen() == "222" && HiddenGames.All().Count == 1, "shared again under either id");
                HiddenGames.Set("555", PresenceManager.Unnamed, true);
                Assert(!HiddenGames.Has(HiddenGames.All(), "666", PresenceManager.Unnamed), "a game without a name doesn't hide the others");
                return null;
            }
            finally { Settings.Set("HiddenGames", kept); Settings.Save(); PresenceManager.Instance = before; }
        }

        static string PipeTest()
        {
            if (PresenceManager.Instance == null) PresenceManager.Instance = new PresenceManager();
            var server = new RpcServer();
            Assert(server.Start(), "no free pipe");
            using (var client = new NamedPipeClientStream(".", server.PipeName, PipeDirection.InOut))
            {
                client.Connect(3000);
                WriteFrame(client, 0, "{\"v\":1,\"client_id\":\"356875221078245376\"}");
                var ready = ReadFrame(client);
                Assert(ready.Str("evt") == "READY", "no READY");
                WriteFrame(client, 1, "{\"cmd\":\"SET_ACTIVITY\",\"nonce\":\"n1\",\"args\":{\"pid\":1234,\"activity\":{\"details\":\"Ranked\",\"state\":\"Lobby\",\"timestamps\":{\"start\":1700000000},\"assets\":{\"large_image\":\"https://example.com/a.png\"},\"buttons\":[{\"label\":\"Watch\",\"url\":\"https://example.com\"}]}}}");
                var ack = ReadFrame(client);
                Assert(ack.Str("cmd") == "SET_ACTIVITY" && ack.Str("nonce") == "n1", "no SET_ACTIVITY reply");
                // Only ours: with no Discord running, real programs connect to the test's pipe too.
                Func<List<JObj>> ours = () => PresenceManager.Instance.ActivitiesFor(null).FindAll(x => x.Str("application_id") == "356875221078245376");
                List<JObj> acts = null;
                for (int i = 0; i < 50; i++)
                {
                    acts = ours();
                    if (acts.Count > 0) break;
                    Thread.Sleep(100);
                }
                Assert(acts.Count == 1, "activity not recorded");
                var a = acts[0];
                Assert(a.Obj("timestamps").Long("start") == 1700000000000L, "timestamp not converted to ms");
                Assert(a.Arr("buttons").Count == 1 && a.Obj("metadata") != null, "buttons not converted");
                string name = a.Str("name");
                client.Close();
                for (int i = 0; i < 30 && ours().Count > 0; i++) Thread.Sleep(100);
                int others = PresenceManager.Instance.ActivitiesFor(null).Count;
                Assert(ours().Count == 0, "activity not cleared on disconnect");
                server.Stop();
                return server.PipeName + ", app name \"" + name + "\"" + (others > 0 ? ", " + others + " from other programs" : "");
            }
        }

        static void WriteFrame(Stream s, int op, string json)
        {
            var body = Encoding.UTF8.GetBytes(json);
            s.Write(BitConverter.GetBytes(op), 0, 4);
            s.Write(BitConverter.GetBytes(body.Length), 0, 4);
            s.Write(body, 0, body.Length);
            s.Flush();
        }

        static JObj ReadFrame(Stream s)
        {
            var h = new byte[8];
            int got = 0;
            while (got < 8) got += s.Read(h, got, 8 - got);
            int len = BitConverter.ToInt32(h, 4);
            var body = new byte[len];
            got = 0;
            while (got < len) got += s.Read(body, got, len - got);
            return Json.ParseObj(Encoding.UTF8.GetString(body));
        }

        static string GatewayTest()
        {
            var gw = new Gateway("fake.token.value", null);
            var done = new ManualResetEvent(false);
            var states = new List<string>();
            gw.StateChanged += st => { lock (states) states.Add(st); };
            gw.AuthFailed += () => done.Set();
            gw.Start();
            bool ok = done.WaitOne(20000);
            gw.Stop();
            Assert(ok, "no auth failure within 20 s; states: " + string.Join(" > ", states));
            return string.Join(" > ", states);
        }

        static string RemoteAuthTest(string outDir)
        {
            using (var ra = new RemoteAuth())
            {
                string url = null, error = null;
                var done = new ManualResetEvent(false);
                ra.QrReady += u => { url = u; done.Set(); };
                ra.Failed += m => { error = m; done.Set(); };
                ra.Start();
                Assert(done.WaitOne(20000), "no answer within 20 s");
                Assert(url != null, "failed: " + error);
                Assert(url.StartsWith("https://discord.com/ra/"), "odd URL " + url);
                if (outDir != null)
                {
                    Directory.CreateDirectory(outDir);
                    using (var bmp = QrCode.Encode(url).ToBitmap(6, 4)) bmp.Save(Path.Combine(outDir, "qr.png"));
                    File.WriteAllText(Path.Combine(outDir, "qr.txt"), url);
                }
                return "code for " + url.Substring(0, 30) + "...";
            }
        }

        // ---- window rendering ----

        [DllImport("user32.dll")]
        static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);

        static void Capture(Control f, string path)
        {
            using (var bmp = new Bitmap(f.Width, f.Height))
            {
                using (var g = Graphics.FromImage(bmp))
                {
                    IntPtr hdc = g.GetHdc();
                    PrintWindow(f.Handle, hdc, 2); // PW_RENDERFULLCONTENT
                    g.ReleaseHdc(hdc);
                }
                bmp.Save(path);
            }
        }

        static void Pump(int ms)
        {
            var until = DateTime.UtcNow.AddMilliseconds(ms);
            while (DateTime.UtcNow < until) { Application.DoEvents(); Thread.Sleep(15); }
        }

        static string QuietTest()
        {
            var busy = Notifier.Decide("dnd", true, true, true);
            Assert(!busy.Popup && !busy.Sound && !busy.Balloon, "Busy should be silent");
            var gaming = Notifier.Decide("online", true, true, true);
            Assert(!gaming.Popup && !gaming.Sound && gaming.Balloon, "gaming should be balloon only");
            var gamingOff = Notifier.Decide("online", true, false, true);
            Assert(gamingOff.Popup && gamingOff.Sound && gamingOff.Balloon, "quiet-while-gaming off should behave normally");
            var normal = Notifier.Decide("idle", false, true, false);
            Assert(!normal.Popup && normal.Sound && normal.Balloon, "pop-ups off should still ding and balloon");
            return null;
        }

        static string SignInTest()
        {
            var s = FakeSession();
            var fired = new List<string>();
            s.FriendSignedIn += id => fired.Add(id);
            Func<string, string, JObj> presence = (id, st) => Json.O("user", Json.O("id", id), "status", st, "activities", new List<object>());
            s.Inject("PRESENCE_UPDATE", presence("202", "online"));
            Assert(fired.Count == 0, "fired inside the grace period after READY");
            var grace = Session.SignInGrace;
            Session.SignInGrace = TimeSpan.Zero;
            try
            {
                s.Inject("PRESENCE_UPDATE", presence("202", "offline"));
                s.Inject("PRESENCE_UPDATE", presence("202", "online"));
                s.Inject("PRESENCE_UPDATE", presence("202", "idle"));       // already online: no second alert
                s.Inject("PRESENCE_UPDATE", presence("999", "online"));     // not a friend
                var guildOnly = presence("203", "online");
                guildOnly["guild_id"] = "900";                                // a server-member presence, not a friend update
                s.Inject("PRESENCE_UPDATE", guildOnly);
            }
            finally { Session.SignInGrace = grace; }
            Assert(fired.Count == 1 && fired[0] == "202", "expected one alert for 202, got " + string.Join(",", fired));
            return null;
        }

        static string GameVisibilityTest()
        {
            if (PresenceManager.Instance == null) PresenceManager.Instance = new PresenceManager();
            var s = FakeSession();
            Assert(s.DiscordSharesGames == null && s.Broadcast == null, "visibility should start unknown");
            s.Inject("USER_SETTINGS_UPDATE", Json.O("show_current_game", false));
            Assert(s.DiscordSharesGames == false, "Activity Privacy off not picked up");
            var game = Json.O("type", 0, "name", "Stellar Blade");
            Func<object[], object[], JObj> sessions = (mine, all) => Json.O("list", new List<object> {
                Json.O("session_id", "abc", "status", "online", "activities", new List<object>(mine)),
                Json.O("session_id", "all", "status", "online", "activities", new List<object>(all)) });
            s.Inject("SESSIONS_REPLACE", sessions(new object[] { game }, new object[0]));
            Assert(s.Broadcast != null && s.Broadcast.Count == 0, "should read the 'all' session, not ours");
            s.Inject("SESSIONS_REPLACE", sessions(new object[] { game }, new object[] { game }));
            Assert(s.Broadcast.Count == 1 && s.Broadcast[0].Str("name") == "Stellar Blade", "broadcast game not read");
            Assert(!s.FriendsMissGame, "game is visible, nothing should be flagged");
            return null;
        }

        static string GameBoardTest()
        {
            var widgets = Json.Parse(@"[
                {""id"":""1"",""data"":{""type"":""played_games"",""games"":[{""game_id"":""10""}]}},
                {""id"":""2"",""data"":{""type"":""favorite_games"",""games"":[{""game_id"":""20"",""comment"":""goat"",""tags"":[""expert""]}]}},
                {""id"":""3"",""data"":{""type"":""current_games"",""games"":[{""game_id"":""31""},{""game_id"":""32""},{""game_id"":""33""},{""game_id"":""34""},{""game_id"":""35""}]}},
                {""id"":""4"",""data"":{""type"":""application"",""application_id"":""99""}}]") as List<object>;
            Assert(GameBoard.Change(widgets, "played_games", "11", true) == null, "add to Games I Like");
            var liked = GameBoard.Entries(widgets, "played_games");
            Assert(liked.Count == 2 && liked[0].Str("game_id") == "11", "new game should go first");
            Assert(GameBoard.Change(widgets, "played_games", "11", true) != null, "duplicate should be refused");
            Assert(GameBoard.Change(widgets, "favorite_games", "21", true) == null, "new favorite");
            var fav = GameBoard.Entries(widgets, "favorite_games");
            Assert(fav.Count == 1 && fav[0].Str("game_id") == "21", "favorite should be replaced, not added");
            Assert(GameBoard.Change(widgets, "current_games", "36", true) != null, "rotation holds 5");
            Assert(GameBoard.Change(widgets, "want_to_play_games", "40", true) == null && GameBoard.Entries(widgets, "want_to_play_games").Count == 1, "new list created");
            Assert(GameBoard.Change(widgets, "played_games", "10", false) == null && GameBoard.Entries(widgets, "played_games").Count == 1, "remove");
            Assert(new List<string>(GameBoard.GameIds(widgets)).Count == 8, "game ids");
            Assert(widgets.Count == 5 && ((JObj)widgets[3]).Obj("data").Str("application_id") == "99", "other widgets must be kept");
            return null;
        }

        static string EmojiTest()
        {
            var img = Emoji.Get("\U0001F600", 48);
            Assert(img != null, "no color emoji (DirectWrite unavailable?)");
            int yellow = 0, clear = 0;
            for (int y = 0; y < img.Height; y++)
                for (int x = 0; x < img.Width; x++)
                {
                    var c = img.GetPixel(x, y);
                    if (c.A == 0) clear++;
                    else if (c.A > 200 && c.R > 200 && c.G > 140 && c.B < 120) yellow++;
                }
            Assert(yellow > 200, "the grinning face isn't yellow (" + yellow + " yellow pixels): drawn in black and white?");
            Assert(clear > 200, "no transparent background");
            Assert(Emoji.Get("\U0001F600", 48) == img, "not cached");

            // Sequences count as one emoji; plain text and digits don't count at all.
            Func<string, int> one = e => Emoji.Match(e, 0) == e.Length ? 1 : 0;
            Assert(one("\U0001F44D\U0001F3FD") == 1, "thumbs up with a skin tone");
            Assert(one("\U0001F468‍\U0001F469‍\U0001F467") == 1, "family (ZWJ sequence)");
            Assert(one("❤️") == 1 && one("1️⃣") == 1 && one("\U0001F1F5\U0001F1ED") == 1, "heart, keycap, flag");
            Assert(Emoji.Match("123", 0) == 0 && Emoji.Match("☺", 0) == 0 && Emoji.Match("abc", 0) == 0, "text taken for emoji");
            Assert(Emoji.ReplaceAll("a\U0001F600b✅", e => "[" + e.Length + "]") == "a[2]b[1]", "replace");
            Assert(Emoji.OnlyEmoji("\U0001F525 \U0001F525") && !Emoji.OnlyEmoji("hot \U0001F525"), "emoji-only check");

            var s = FakeSession();
            string html = MessageHtml.Content(s, "gg \U0001F525 `\U0001F600 in code`");
            Assert(html.Contains("<img class=\"emo\"") && html.Contains("width=\"" + Dpi.Px(20) + "\""), "emoji in text not drawn in color: " + html.Substring(0, Math.Min(200, html.Length)));
            Assert(html.Contains("<code>&#128512; in code</code>") || html.Contains("<code>\U0001F600 in code</code>"), "emoji in code changed");
            Assert(MessageHtml.Content(s, "\U0001F525\U0001F525").Contains("width=\"" + Dpi.Px(44) + "\""), "emoji-only message not big");
            return yellow + " yellow px";
        }

        static string UpdateParseTest()
        {
            Assert(Updater.ParseTag("v1.3.0") == new Version(1, 3, 0, 0), "v1.3.0");
            Assert(Updater.ParseTag("1.10") == new Version(1, 10, 0, 0), "1.10");
            Assert(Updater.ParseTag("v2.0.0-beta") == null, "pre-release accepted");
            Assert(Updater.ParseTag("latest") == null, "junk accepted");
            Assert(Updater.ParseTag("v1.10.0") > Updater.ParseTag("v1.9.9"), "1.10 > 1.9.9");
            var j = Json.ParseObj(@"{""tag_name"":""v9.1.0"",""html_url"":""https://github.com/mtits/Buzzcord/releases/tag/v9.1.0"",""body"":""## What's new\n- **Color** emoji\n"",
                ""draft"":false,""prerelease"":false,""assets"":[
                {""name"":""Buzzcord-9.1.0-mac.zip"",""browser_download_url"":""https://example.com/mac.zip""},
                {""name"":""Buzzcord-9.1.0-windows.zip"",""browser_download_url"":""https://example.com/win.zip""},
                {""name"":""Buzzcord-9.1.0-windows.zip.sha256"",""browser_download_url"":""https://example.com/win.zip.sha256""}]}");
            var r = Updater.ParseRelease(j);
            Assert(r != null && r.Version == new Version(9, 1, 0, 0), "release version");
            Assert(r.ZipUrl == "https://example.com/win.zip" && r.ShaUrl == "https://example.com/win.zip.sha256", "picked the wrong assets");
            Assert(Updater.Summary(r) == "What's new\n- Color emoji", "summary: " + Updater.Summary(r));
            j["prerelease"] = true;
            Assert(Updater.ParseRelease(j) == null, "pre-release offered");
            Assert(Updater.Hash(System.Text.Encoding.ASCII.GetBytes("abc")) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "sha-256");

            // A zip that tries to write outside its folder is refused.
            string dir = Path.Combine(Path.GetTempPath(), "Buzzcord-update-test");
            var ms = new MemoryStream();
            using (var z = new System.IO.Compression.ZipArchive(ms, System.IO.Compression.ZipArchiveMode.Create, true))
            {
                using (var w = new StreamWriter(z.CreateEntry("Buzzcord.exe").Open())) w.Write("new exe");
                using (var w = new StreamWriter(z.CreateEntry("voice/Concentus.dll").Open())) w.Write("new dll");
            }
            Updater.Unpack(ms.ToArray(), dir);
            Assert(File.ReadAllText(Path.Combine(dir, "voice", "Concentus.dll")) == "new dll", "unpack");
            var bad = new MemoryStream();
            using (var z = new System.IO.Compression.ZipArchive(bad, System.IO.Compression.ZipArchiveMode.Create, true))
                using (var w = new StreamWriter(z.CreateEntry("../evil.txt").Open())) w.Write("x");
            bool refused = false;
            try { Updater.Unpack(bad.ToArray(), dir + "-bad"); } catch (InvalidOperationException) { refused = true; }
            Assert(refused && !File.Exists(Path.Combine(Path.GetTempPath(), "evil.txt")), "path escape not refused");
            Directory.Delete(dir, true);
            if (Directory.Exists(dir + "-bad")) Directory.Delete(dir + "-bad", true);
            return null;
        }

        static string QuickSwitchScoreTest()
        {
            Assert(QuickSwitchForm.Score("general", "gen") == 3, "start of the name");
            Assert(QuickSwitchForm.Score("off-topic", "top") == 2, "start of a word");
            Assert(QuickSwitchForm.Score("Mega Man", "man") == 2, "start of a later word, any case");
            Assert(QuickSwitchForm.Score("Romana", "man") == 1, "inside a word");
            Assert(QuickSwitchForm.Score("general", "xyz") == 0, "no match");
            Assert(QuickSwitchForm.Score(null, "a") == 0 && QuickSwitchForm.Score("a", "") == 0, "nothing to match");
            return null;
        }

        static string ImageCacheRulesTest()
        {
            Assert(ImageCache.Cacheable("https://cdn.discordapp.com/avatars/1/abc.png?size=64"), "avatars");
            Assert(ImageCache.Cacheable("https://cdn.discordapp.com/icons/1/abc.png?size=32"), "server icons");
            Assert(ImageCache.Cacheable("https://cdn.discordapp.com/emojis/1.png"), "emoji");
            Assert(ImageCache.Cacheable("https://i.scdn.co/image/ab67"), "Spotify art");
            Assert(!ImageCache.Cacheable("https://cdn.discordapp.com/attachments/1/2/cat.png?ex=1&hm=2"), "attachments expire");
            Assert(!ImageCache.Cacheable("https://media.discordapp.net/attachments/1/2/cat.png"), "attachment previews expire");
            Assert(!ImageCache.Cacheable("http://cdn.discordapp.com/avatars/1/abc.png"), "plain http");
            Assert(!ImageCache.Cacheable("https://example.com/avatars/1.png"), "other sites");
            Assert(ImageCache.CachePath("https://cdn.discordapp.com/avatars/1/a.png") != ImageCache.CachePath("https://cdn.discordapp.com/avatars/1/b.png"), "one file per picture");
            Assert(ImageCache.CachePath("x").StartsWith(Settings.Folder), "cache lives in Buzzcord's own folder");
            return null;
        }

        static string UpdateApplyTest()
        {
            string root = Path.Combine(Path.GetTempPath(), "Buzzcord-apply-test");
            if (Directory.Exists(root)) Directory.Delete(root, true);
            string bin = Path.Combine(root, "bin"), staged = Path.Combine(root, "staged");
            Directory.CreateDirectory(Path.Combine(bin, "voice"));
            Directory.CreateDirectory(Path.Combine(staged, "voice"));
            File.WriteAllText(Path.Combine(bin, "Buzzcord.exe"), "old exe");
            File.WriteAllText(Path.Combine(bin, "voice", "Concentus.dll"), "old dll");
            File.WriteAllText(Path.Combine(staged, "Buzzcord.exe"), "new exe");
            File.WriteAllText(Path.Combine(staged, "voice", "Concentus.dll"), "new dll");
            File.WriteAllText(Path.Combine(staged, "README.txt"), "new readme");

            // A file in use (opened without sharing) can't be renamed: everything rolls back.
            using (new FileStream(Path.Combine(bin, "voice", "Concentus.dll"), FileMode.Open, FileAccess.Read, FileShare.None))
            {
                bool failed = false;
                try { Updater.Apply(staged, bin); } catch (Exception) { failed = true; }
                Assert(failed, "apply should fail while a file is locked");
            }
            Assert(File.ReadAllText(Path.Combine(bin, "Buzzcord.exe")) == "old exe", "exe not rolled back");
            Assert(!File.Exists(Path.Combine(bin, "README.txt")) && !File.Exists(Path.Combine(bin, "Buzzcord.exe.old")), "rollback left files");

            // A running exe can be renamed, which is what makes the real swap work.
            Updater.Apply(staged, bin);
            Assert(File.ReadAllText(Path.Combine(bin, "Buzzcord.exe")) == "new exe", "exe not replaced");
            Assert(File.ReadAllText(Path.Combine(bin, "voice", "Concentus.dll")) == "new dll", "dll not replaced");
            Assert(File.ReadAllText(Path.Combine(bin, "Buzzcord.exe.old")) == "old exe", "old copy not kept until restart");
            Updater.CleanupOld(bin);
            Assert(Directory.GetFiles(bin, "*.old", SearchOption.AllDirectories).Length == 0, "old copies not cleaned up");
            Directory.Delete(root, true);
            return null;
        }

        class ClickableRowList : RowList
        {
            public void Down(int x, int y, int clicks) { OnMouseDown(new MouseEventArgs(MouseButtons.Left, clicks, x, y, 0)); }
            public void Double(int x, int y) { OnMouseDoubleClick(new MouseEventArgs(MouseButtons.Left, 2, x, y, 0)); }
        }

        // A link on a row that's half off the bottom of the list: selecting that row scrolls it into
        // view, which used to move the link away before the click was hit-tested.
        static string RowActionTest()
        {
            // Creating a control would install WinForms' synchronization context on this thread, and
            // later tests' async code would then wait for a message loop that never runs.
            var context = System.Threading.SynchronizationContext.Current;
            WindowsFormsSynchronizationContext.AutoInstall = false;
            try { return RowActionChecks(); }
            finally
            {
                WindowsFormsSynchronizationContext.AutoInstall = true;
                System.Threading.SynchronizationContext.SetSynchronizationContext(context);
            }
        }

        static string RowActionChecks()
        {
            Func<ClickableRowList> make = () =>
            {
                var l = new ClickableRowList { Size = new Size(200, 100) };
                l.RowHeight = r => 30;
                l.CreateControl();
                var rows = new List<object>();
                for (int i = 0; i < 10; i++) rows.Add("row" + i);
                l.SetRows(rows);
                return l;
            };
            // Without the hook (as before): the click selects row 3 and scrolls it, so its link moves.
            var old = make();
            int before = old.BoundsOf("row3").Y;
            old.Down(20, 95, 1);
            Assert(old.SelectedRow as string == "row3" && old.BoundsOf("row3").Y != before, "setup: selecting a half-visible row should scroll it");

            var list = make();
            int actions = 0, activations = 0;
            list.RowActivate += r => activations++;
            // The "link" is the left half of each row.
            list.RowAction = (r, e) =>
            {
                if (!list.BoundsOf(r).Contains(e.Location) || e.X >= 100) return false;
                if (e.Clicks == 1) actions++;
                return true;
            };
            before = list.BoundsOf("row3").Y;
            list.Down(20, 95, 1);
            Assert(actions == 1, "the link click didn't reach the link");
            Assert(list.SelectedRow == null && list.BoundsOf("row3").Y == before, "the row was selected or scrolled under the click");
            list.Down(20, 95, 2);
            list.Double(20, 95);
            Assert(actions == 1 && activations == 0, "a double-click on the link acted twice or opened the row");
            list.Down(150, 95, 1);
            Assert(list.SelectedRow as string == "row3", "a click beside the link should still select the row");
            list.Dispose();
            old.Dispose();
            return null;
        }

        static string FriendErrorTest()
        {
            var captcha = new ApiException(400, Json.O("captcha_sitekey", "x", "captcha_key", new List<object> { "captcha-required" }), "");
            string m = BuddyListForm.FriendActionError("accept", "Alyssa", captcha);
            Assert(m.StartsWith("Couldn't accept Alyssa's friend request.") && m.Contains("captcha"), m);
            m = BuddyListForm.FriendActionError("cancel", "Ben", new ApiException(401, Json.O("message", "401: Unauthorized"), ""));
            Assert(m.StartsWith("Couldn't cancel your friend request to Ben.") && m.Contains("signed this account out"), m);
            m = BuddyListForm.FriendActionError("ignore", "Dina", new ApiException(500, Json.O("message", "Internal Server Error"), ""));
            Assert(m.StartsWith("Couldn't ignore Dina's friend request.") && m.Contains("Internal Server Error"), m);
            return null;
        }

        // The blocking checks mirror mac/Tests/BuzzcordTests/BlockingTests.swift.
        static Session BlockingSession()
        {
            string read = SnowflakeDaysAgo(1);
            var s = new Session("MTIzNDU2Nzg5.blocking.test");
            s.Inject("READY", Json.O(
                "session_id", "x",
                "user", Json.O("id", "1", "username", "me"),
                "users", new List<object> { Json.O("id", "2", "username", "alyssa"), Json.O("id", "3", "username", "ben"), Json.O("id", "4", "username", "zed") },
                "relationships", new List<object> { Json.O("id", "2", "type", 1L), Json.O("id", "3", "type", 1L), Json.O("id", "4", "type", 2L) },
                "private_channels", new List<object> {
                    Json.O("id", "10", "type", 1L, "recipient_ids", new List<object> { "2" }, "last_message_id", read),
                    Json.O("id", "11", "type", 3L, "recipient_ids", new List<object> { "2", "4" }, "last_message_id", read) },
                "read_state", Json.O("entries", new List<object> {
                    Json.O("id", "10", "last_message_id", read),
                    Json.O("id", "11", "last_message_id", read) })));
            return s;
        }

        static string BlockListTest()
        {
            var s = BlockingSession();
            Assert(s.IsBlocked("4") && !s.IsBlocked("2") && !s.IsBlocked(null) && !s.IsBlocked("999"), "IsBlocked");
            Assert(string.Join(",", s.BlockedUsers()) == "4", "block list: " + string.Join(",", s.BlockedUsers()));
            s.Inject("RELATIONSHIP_ADD", Json.O("id", "5", "type", 2L, "user", Json.O("id", "5", "username", "amy")));
            Assert(string.Join(",", s.BlockedUsers()) == "5,4", "sorted by name (amy, zed): " + string.Join(",", s.BlockedUsers()));
            Assert(Blocking.Question(s, "2") == "Block alyssa?\n\nThey won't be able to message or call you, and their messages in servers and group chats are hidden. If you're friends, this also removes them as a friend. They aren't told.", Blocking.Question(s, "2"));
            Assert(Blocking.ErrorText("unblock", "zed", new ApiException(401, Json.O("message", "401: Unauthorized"), "")).StartsWith("Couldn't unblock zed.\n\nDiscord signed this account out"), "unblock error text");
            return null;
        }

        // Blocking a friend yourself isn't reported as them unfriending you, whichever way Discord
        // sends it (remove + add, or one update). The fake token makes the calls themselves fail.
        static string BlockNoAlertTest()
        {
            var s = BlockingSession();
            var fired = new List<string>();
            s.Unfriended += id => fired.Add(id);
            s.Block("2", "Friends").ContinueWith(t => { var ignored = t.Exception; });
            s.Inject("RELATIONSHIP_REMOVE", Json.O("id", "2", "type", 1L));
            s.Inject("RELATIONSHIP_ADD", Json.O("id", "2", "type", 2L, "user", Json.O("id", "2", "username", "alyssa")));
            s.Block("3", "Friends").ContinueWith(t => { var ignored = t.Exception; });
            s.Inject("RELATIONSHIP_UPDATE", Json.O("id", "3", "type", 2L));
            Assert(fired.Count == 0, "alerted: " + string.Join(",", fired));
            Assert(string.Join(",", s.BlockedUsers()) == "2,3,4", "block list: " + string.Join(",", s.BlockedUsers()));
            s.Inject("RELATIONSHIP_REMOVE", Json.O("id", "4", "type", 2L));   // unblocked
            Assert(!s.IsBlocked("4") && fired.Count == 0, "unblocking isn't an unfriend");
            // Later friends again, and this time they remove you: that is reported.
            s.Inject("RELATIONSHIP_REMOVE", Json.O("id", "3", "type", 2L));
            s.Inject("RELATIONSHIP_ADD", Json.O("id", "3", "type", 1L));
            s.Inject("RELATIONSHIP_REMOVE", Json.O("id", "3", "type", 1L));
            Assert(fired.Count == 1 && fired[0] == "3", "a real unfriend after a block wasn't reported: " + string.Join(",", fired));
            return null;
        }

        static string BlockedMessagesTest()
        {
            var s = BlockingSession();
            string theirId = SnowflakeDaysAgo(0.02), friendId = SnowflakeDaysAgo(0.01);
            var theirs = Json.O("id", theirId, "channel_id", "11", "type", 0L, "content", "hello there", "author", Json.O("id", "4", "username", "zed"));
            string html = MessageHtml.Render(s, theirs);
            Assert(html.Contains("class=\"blk\"") && html.Contains(") Blocked message</a>"), "not folded: " + html);
            Assert(html.Split(new[] { "id=\"m" + theirId + "\"" }, StringSplitOptions.None).Length == 2, "one element with the message's id, so edits and deletes find it");
            Assert(html.Contains("hello there"), "one click shows it, so the text is there (hidden)");
            Assert(MessageHtml.Page.Contains("function blk("), "the page has the show/hide script");

            var friend = Json.O("id", friendId, "channel_id", "11", "type", 0L, "content", "hi", "author", Json.O("id", "2", "username", "alyssa"),
                "referenced_message", Json.O("id", theirId, "content", "hello there", "author", Json.O("id", "4")));
            string reply = MessageHtml.Render(s, friend);
            Assert(!reply.Contains("class=\"blk\"") && reply.Contains("(blocked message)") && !reply.Contains("hello there"), "a reply doesn't quote the blocked message: " + reply);

            s.Inject("MESSAGE_CREATE", theirs);
            Assert(!s.IsUnread(s.FindChannel("11")) && s.BadgeCount() == 0, "a blocked user's message in a group chat counts as new");
            s.Inject("MESSAGE_CREATE", friend);
            Assert(s.IsUnread(s.FindChannel("11")) && s.BadgeCount() == 1, "a friend's message should count, badge " + s.BadgeCount());
            s.Inject("MESSAGE_CREATE", Json.O("id", SnowflakeDaysAgo(0.005), "channel_id", "11", "type", 0L, "content", "again", "author", Json.O("id", "4")));
            Assert(s.IsUnread(s.FindChannel("11")) && s.BadgeCount() == 1, "a blocked message adds nothing to an unread chat, badge " + s.BadgeCount());
            return null;
        }

        static string RemoveFromRecentTest()
        {
            var s = BlockingSession();
            Channel dm = s.FindChannel("10"), group = s.FindChannel("11");
            Assert(Blocking.CanRemoveFromRecent(s, dm, true), "offered for a DM in Recent chats");
            Assert(!Blocking.CanRemoveFromRecent(s, dm, false), "not offered outside Recent chats");
            Assert(!Blocking.CanRemoveFromRecent(s, group, true), "never offered for a group chat");
            Favorites.SetPinned(s, "10", true);
            try { Assert(!Blocking.CanRemoveFromRecent(s, dm, true), "not offered while pinned to Favorites"); }
            finally { Favorites.SetPinned(s, "10", false); }

            Assert(s.CloseDm(group).IsCompleted && s.PrivateChannels.ContainsKey("11"), "closing a group would leave it: it must never run");
            var t = s.CloseDm(dm);
            Assert(!s.PrivateChannels.ContainsKey("10"), "the DM should leave the list right away");
            bool done;
            try { done = t.Wait(30000); }
            catch (AggregateException) { done = true; }
            if (!done) return "Discord didn't answer; skipped the put-back check";
            Assert(t.IsFaulted && s.PrivateChannels.ContainsKey("10"), "a DM Discord refused to close (fake token) should come back");
            return null;
        }

        // Mentions & notifications read like a chat log. Mirrors mac/Tests/BuzzcordTests/AlertsOrderTests.swift.
        static string AlertsOrderTest()
        {
            var now = DateTime.Now;
            // Notifier keeps (and saves) them newest first.
            var entries = new List<AlertEntry> {
                new AlertEntry { Time = now, Kind = AlertKind.Message, Title = "Newest", Text = "c", ChannelId = "10" },
                new AlertEntry { Time = now.AddMinutes(-1), Kind = AlertKind.Mention, Title = "Middle", Text = "b", ChannelId = "11", Seen = true },
                new AlertEntry { Time = now.AddMinutes(-2), Kind = AlertKind.SignIn, Title = "Oldest", Text = "a", UserId = "2", Seen = true } };
            string h = AlertsForm.HistoryHtml(entries);
            int o = h.IndexOf("Oldest"), m = h.IndexOf("Middle"), n = h.IndexOf("Newest");
            Assert(o >= 0 && o < m && m < n, "history should read oldest to newest: " + h);
            int hl = h.IndexOf("class=\"m hl\"");
            Assert(hl > m && hl == h.LastIndexOf("class=\"m hl\""), "only the unseen (newest) entry is highlighted");
            Assert(AlertsForm.HistoryHtml(new List<AlertEntry>()) == "", "empty history");
            Assert(entries[0].Title == "Newest", "showing them doesn't change the stored order");

            var s = FakeSession();
            Func<string, string, JObj> mention = (id, text) => Json.O("id", id, "channel_id", "911", "type", 0L, "content", text, "author", Json.O("id", "200", "username", "alyssa"));
            // Discord's inbox sends newest first.
            var page = new List<JObj> { mention("1300000000000000300", "third mention"), mention("1300000000000000200", "second mention"), mention("1300000000000000100", "first mention") };
            string p = AlertsForm.MentionsHtml(s, page);
            int a = p.IndexOf("first mention"), b = p.IndexOf("second mention"), c = p.IndexOf("third mention");
            Assert(a >= 0 && a < b && b < c, "a mentions page should read oldest to newest: " + p);
            Assert(p.Contains("app://channel/911"), "open chat link");
            // The page script puts an older page above and keeps your place; append follows the
            // bottom only when you're already there (the same rule as IM windows).
            Assert(MessageHtml.Page.Contains("function prepend(") && MessageHtml.Page.Contains("function setOlder(") && MessageHtml.Page.Contains("if(s){bottom();"), "page script");
            return null;
        }

        // A session whose own account and one server can be set up for the upload limit.
        static Session UploadSession(int premiumType, int premiumTier)
        {
            var s = new Session("MTIzNDU2Nzg5.upload.test");
            s.Inject("READY", Json.O(
                "session_id", "x",
                "user", Json.O("id", "1", "username", "me", "premium_type", (long)premiumType),
                "private_channels", new List<object> { Json.O("id", "10", "type", 1L, "recipient_ids", new List<object> { "2" }), Json.O("id", "11", "type", 3L, "recipient_ids", new List<object> { "2", "3" }) },
                "guilds", new List<object> { Json.O("id", "20", "properties", Json.O("name", "G", "owner_id", "9", "premium_tier", (long)premiumTier),
                    "roles", new List<object> { Json.O("id", "20", "permissions", "1071698660929", "position", 0L) },
                    "channels", new List<object> { Json.O("id", "21", "type", 0L, "name", "general", "position", 0L) }) }));
            return s;
        }

        static string UploadLimitsTest()
        {
            const long MB = UploadLimits.MB;
            Assert(MB == 1048576 && UploadLimits.Free == 20971520, "MB means MiB, 20 MB = 20,971,520 bytes");
            Assert(UploadLimits.Account(0) == 20 * MB && UploadLimits.Account(1) == 50 * MB && UploadLimits.Account(2) == 1024 * MB
                && UploadLimits.Account(3) == 50 * MB && UploadLimits.Account(7) == 20 * MB, "account limits by premium_type");
            Assert(UploadLimits.Server(0) == 20 * MB && UploadLimits.Server(1) == 20 * MB && UploadLimits.Server(2) == 50 * MB && UploadLimits.Server(3) == 100 * MB, "server limits by boost level");
            // DMs and group chats: the account's own limit, whatever servers you're in.
            Assert(UploadLimits.Effective(0, null) == 20 * MB && UploadLimits.Effective(3, null) == 50 * MB && UploadLimits.Effective(2, null) == 1024 * MB, "DM limits");
            // Servers: the larger of the two.
            Assert(UploadLimits.Effective(0, 0) == 20 * MB && UploadLimits.Effective(0, 1) == 20 * MB, "unboosted server");
            Assert(UploadLimits.Effective(0, 2) == 50 * MB && UploadLimits.Effective(0, 3) == 100 * MB, "boosted server, no Nitro");
            Assert(UploadLimits.Effective(3, 2) == 50 * MB && UploadLimits.Effective(3, 3) == 100 * MB && UploadLimits.Effective(2, 3) == 1024 * MB, "boosted server with Nitro");
            Assert(UploadLimits.MaxFiles == 10, "10 files per message");

            // Read from READY, USER_UPDATE and GUILD_UPDATE.
            var s = UploadSession(3, 2);
            Assert(s.UploadContextFor(s.FindChannel("10")).Limit == 50 * MB && s.UploadContextFor(s.FindChannel("10")).GuildTier == null, "Nitro Basic DM");
            Assert(s.UploadContextFor(s.FindChannel("11")).Limit == 50 * MB, "Nitro Basic group chat");
            Assert(s.UploadContextFor(s.FindChannel("21")).Limit == 50 * MB && s.UploadContextFor(s.FindChannel("21")).GuildTier == 2, "Level 2 server");
            s.Inject("USER_UPDATE", Json.O("id", "1", "username", "me", "premium_type", 0L));
            Assert(s.UploadContextFor(s.FindChannel("10")).Limit == 20 * MB, "Nitro ended: 20 MB in DMs");
            Assert(s.UploadContextFor(s.FindChannel("21")).Limit == 50 * MB, "the server's boost still gives 50 MB there");
            s.Inject("GUILD_UPDATE", Json.O("id", "20", "name", "G", "premium_tier", 3L));
            Assert(s.UploadContextFor(s.FindChannel("21")).Limit == 100 * MB, "Level 3 from GUILD_UPDATE");
            s.Inject("USER_UPDATE", Json.O("id", "1", "premium_type", 2L));
            Assert(s.UploadContextFor(s.FindChannel("21")).Limit == 1024 * MB && s.UploadContextFor(s.FindChannel("10")).Limit == 1024 * MB, "Nitro: 1 GB everywhere");
            Assert(UploadSession(0, 0).UploadContextFor(UploadSession(0, 0).FindChannel("21")).Limit == 20 * MB, "unboosted, no Nitro");
            return null;
        }

        static string UploadMessagesTest()
        {
            const long MB = UploadLimits.MB;
            Func<int, int?, UploadContext> ctx = (p, t) => new UploadContext { PremiumType = p, GuildTier = t };
            Action<string, string> eq = (got, want) => Assert(got == want, "got \"" + got + "\", want \"" + want + "\"");
            eq(Uploads.Size(84 * MB), "84 MB");
            eq(Uploads.Size((long)(9.6 * MB)), "9.6 MB");
            eq(Uploads.Size(820 * 1024), "820 KB");
            eq(Uploads.Size(1024 * MB), "1 GB");
            eq(Uploads.Size(20 * MB + 10486, true), "20.1 MB");
            eq(Uploads.Size(150 * MB), "150 MB");
            eq(Uploads.TooBig("clip.mov", 84 * MB, ctx(0, null)), "clip.mov is 84 MB. You can send up to 20 MB here (50 MB with Nitro Basic or 1 GB with Nitro).");
            eq(Uploads.TooBig("clip.mov", 84 * MB, ctx(0, 0)), "clip.mov is 84 MB. You can send up to 20 MB here (50 MB with Nitro Basic, 1 GB with Nitro, or 50-100 MB in a boosted server).");
            eq(Uploads.TooBig("clip.mov", 84 * MB, ctx(0, 2)), "clip.mov is 84 MB. You can send up to 50 MB in this server, thanks to its Level 2 boost (1 GB with Nitro or 100 MB if this server reaches boost Level 3).");
            eq(Uploads.TooBig("clip.mov", 150 * MB, ctx(0, 3)), "clip.mov is 150 MB. You can send up to 100 MB in this server, thanks to its Level 3 boost (1 GB with Nitro).");
            eq(Uploads.TooBig("clip.mov", 84 * MB, ctx(3, null)), "clip.mov is 84 MB. You can send up to 50 MB with Nitro Basic (1 GB with Nitro).");
            eq(Uploads.TooBig("clip.mov", 84 * MB, ctx(1, null)), "clip.mov is 84 MB. You can send up to 50 MB with Nitro Classic (1 GB with Nitro).");
            eq(Uploads.TooBig("clip.mov", 84 * MB, ctx(3, 0)), "clip.mov is 84 MB. You can send up to 50 MB with Nitro Basic (1 GB with Nitro or 100 MB if this server reaches boost Level 3).");
            eq(Uploads.TooBig("movie.mkv", 2048 * MB, ctx(2, null)), "movie.mkv is 2 GB. You can send up to 1 GB with Nitro, the most Discord allows.");
            eq(Uploads.Folder("Photos"), "Photos is a folder. Zip it first to send it.");
            eq(Uploads.TooMany(new List<string> { "p3.png" }), "Discord allows 10 files per message, so p3.png wasn't attached. Send these first, then add the rest.");
            eq(Uploads.TooMany(new List<string> { "p3.png", "p4.png" }), "Discord allows 10 files per message, so p3.png and p4.png weren't attached. Send these first, then add the rest.");
            eq(Uploads.TooMany(new List<string> { "p3.png", "p4.png", "p5.png" }), "Discord allows 10 files per message, so p3.png and 2 more weren't attached. Send these first, then add the rest.");
            eq(Uploads.Refused(ctx(0, null)), "Discord refused the file as too big, so nothing was sent. You can send up to 20 MB here (50 MB with Nitro Basic or 1 GB with Nitro).");
            // Discord's refusals, final and named as such; the old "10 MB" text is gone.
            var e413 = new ApiException(413, null, "Upload failed");
            var e40005 = new ApiException(400, Json.O("code", 40005L, "message", "Request entity too large"), "");
            var e50045 = new ApiException(400, Json.O("code", 50045L, "message", "File uploaded exceeds the maximum size"), "");
            Assert(Uploads.IsTooLarge(e413) && Uploads.IsTooLarge(e40005) && Uploads.IsTooLarge(e50045) && Uploads.IsTooLarge(new AggregateException(e50045)), "too-large refusals");
            Assert(!Uploads.IsTooLarge(new ApiException(400, Json.O("code", 50035L), "")) && !Uploads.IsTooLarge(new Exception("x")), "other errors aren't");
            Assert(e413.Message == "Discord refused the file as too big, so nothing was sent." && !e413.Message.Contains("10 MB"), e413.Message);
            return null;
        }

        static string UploadCheckTest()
        {
            const long MB = UploadLimits.MB;
            var free = new UploadContext { PremiumType = 0 };
            Func<string, long, Uploads.Candidate> f = (name, size) => new Uploads.Candidate { Name = name, Size = size };
            // Over the limit and folders aren't attached; the rest are.
            var r = Uploads.Check(0, new List<Uploads.Candidate> { f("a.png", MB), f("clip.mov", 84 * MB), new Uploads.Candidate { Name = "Photos", IsFolder = true }, f("b.png", 20 * MB) }, free);
            Assert(string.Join(",", r.Accepted) == "0,3", "accepted " + string.Join(",", r.Accepted));
            Assert(r.Notes.Count == 2 && r.Notes[0].StartsWith("clip.mov is 84 MB.") && r.Notes[1] == "Photos is a folder. Zip it first to send it.", string.Join(" | ", r.Notes));
            // The 10-file cap counts what's already attached.
            r = Uploads.Check(8, new List<Uploads.Candidate> { f("p1.png", 1), f("p2.png", 1), f("p3.png", 1), f("p4.png", 1) }, free);
            Assert(string.Join(",", r.Accepted) == "0,1" && r.Notes.Count == 1 && r.Notes[0].Contains("so p3.png and p4.png weren't attached"), string.Join(" | ", r.Notes));
            var many = new List<Uploads.Candidate>();
            for (int i = 1; i <= 11; i++) many.Add(f("p" + i + ".png", 1));
            r = Uploads.Check(0, many, free);
            Assert(r.Accepted.Count == 10 && r.Notes.Count == 1 && r.Notes[0].Contains("so p11.png wasn't attached"), "an 11th file isn't attached");
            r = Uploads.Check(10, new List<Uploads.Candidate> { f("x.png", 1) }, free);
            Assert(r.Accepted.Count == 0 && r.Notes.Count == 1, "a full tray takes nothing more");
            // Exactly the limit is fine; one byte over isn't.
            Assert(Uploads.Check(0, new List<Uploads.Candidate> { f("edge.mp4", 20 * MB) }, free).Accepted.Count == 1, "exactly 20 MB fits");
            Assert(Uploads.Check(0, new List<Uploads.Candidate> { f("edge.mp4", 20 * MB + 1) }, free).Accepted.Count == 0, "20 MB + 1 byte doesn't");
            // The tray's warnings: orange at 90%, red over the limit.
            bool over;
            string w = Uploads.TrayWarning(new List<Uploads.Candidate> { f("a.png", MB), f("big.mp4", 19 * MB) }, free, out over);
            Assert(w == "big.mp4 is close to the 20 MB limit here." && !over, w);
            w = Uploads.TrayWarning(new List<Uploads.Candidate> { f("big.mp4", 21 * MB) }, free, out over);
            Assert(w == "big.mp4 is over the 20 MB limit here. Remove it to send." && over, w);
            Assert(Uploads.TrayWarning(new List<Uploads.Candidate> { f("a.png", MB) }, free, out over) == null, "no warning well under the limit");
            Assert(Uploads.Summary(new List<Uploads.Candidate> { f("a.png", MB), f("b.png", MB) }, free) == "2 files, 2 MB. Up to 20 MB each here. Enter sends, Esc removes all.", Uploads.Summary(new List<Uploads.Candidate> { f("a.png", MB), f("b.png", MB) }, free));
            return null;
        }

        // A 1x1 GIF89a.
        static readonly byte[] TinyGif = { 0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 1, 0, 1, 0, 0x80, 0, 0, 0xFF, 0xFF, 0xFF, 0, 0, 0, 0x21, 0xF9, 4, 0, 0, 0, 0, 0, 0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, 0x44, 1, 0, 0x3B };

        static string PasteTest()
        {
            Func<string[], string, string, string> pick = (formats, text, src) => PastePick.Choose(formats, text, src).ToString();
            Action<string, string> eq = (got, want) => Assert(got == want, "got \"" + got + "\", want \"" + want + "\"");
            // Files copied in Explorer attach as files.
            eq(pick(new[] { "FileDrop", "FileNameW", "FileName" }, null, null), "Files");
            // Plain copied text pastes as text, even with a picture of it alongside (Word, Excel).
            eq(pick(new[] { "UnicodeText", "Text" }, "hello there", null), "Text");
            eq(pick(new[] { "Rich Text Format", "HTML Format", "Bitmap", "UnicodeText" }, "Q3 totals", null), "Text");
            eq(pick(new[] { "Rich Text Format", "UnicodeText", "Bitmap" }, "https://example.com", null), "Text");
            // A browser's Copy image: still frames on the clipboard, the original at its address.
            eq(pick(new[] { "HTML Format", "PNG", "DeviceIndependentBitmap", "Bitmap" }, null, "https://media.tenor.com/abc/dance.gif"), "Remote https://media.tenor.com/abc/dance.gif");
            eq(pick(new[] { "HTML Format", "UnicodeText", "Bitmap" }, "https://example.com/cat.gif", "https://example.com/cat.gif"), "Remote https://example.com/cat.gif");
            // GIF data wins over the still PNG next to it; then the original formats as they are.
            eq(pick(new[] { "PNG", "GIF", "Bitmap" }, null, null), "Data GIF.gif");
            eq(pick(new[] { "image/gif", "PNG" }, null, "https://x/y.gif"), "Data image/gif.gif");
            eq(pick(new[] { "JFIF", "Bitmap" }, null, null), "Data JFIF.jpg");
            eq(pick(new[] { "image/webp" }, null, null), "Data image/webp.webp");
            eq(pick(new[] { "video/mp4" }, null, null), "Data video/mp4.mp4");
            eq(pick(new[] { "PNG", "DeviceIndependentBitmap", "Bitmap" }, null, null), "Data PNG.png");
            // Only a bitmap (Snipping Tool, Print Screen): the one case made into PNG.
            eq(pick(new[] { "DeviceIndependentBitmap", "Bitmap" }, null, null), "Image");
            eq(pick(new string[0], null, null), "Text");

            Assert(PastePick.IsJustLink("https://x.com/a.gif") && PastePick.IsJustLink("  ") && !PastePick.IsJustLink("see https://x.com") && !PastePick.IsJustLink("hello"), "IsJustLink");
            string html = "Version:0.9\r\nStartHTML:0000000105\r\n<html><body>\r\n<!--StartFragment--><img src=\"https://media.tenor.com/abc/dance.gif\" alt=\"dance\"><!--EndFragment-->\r\n</body></html>";
            eq(PastePick.ImageSrc(html), "https://media.tenor.com/abc/dance.gif");
            Assert(PastePick.ImageSrc(html.Replace("<img", "Look at this <img")) == null, "a picture with words around it isn't a picture copy");
            Assert(PastePick.ImageSrc(html.Replace("<!--EndFragment-->", "<img src=\"https://x/2.png\"><!--EndFragment-->")) == null, "two pictures");
            Assert(PastePick.ImageSrc(html.Replace("https://media.tenor.com/abc/dance.gif", "file:///C:/x.gif")) == null, "only web and data addresses");
            Assert(PastePick.DataUrl("data:image/gif;base64," + Convert.ToBase64String(TinyGif)).Length == TinyGif.Length, "data: URL");

            // GIF stays GIF: the clipboard's GIF bytes are saved as they are, not through GetImage().
            var data = new DataObject();
            data.SetData("GIF", new MemoryStream(TinyGif));
            using (var bmp = new Bitmap(4, 4)) using (var png = new MemoryStream()) { bmp.Save(png, System.Drawing.Imaging.ImageFormat.Png); data.SetData("PNG", new MemoryStream(png.ToArray())); }
            var choice = PastePick.Choose(data.GetFormats(false), null, null);
            Assert(choice.Kind == PastePick.Kind.Data && choice.Format == "GIF", "picked " + choice);
            var file = ChatForm.PasteLocal(data, choice);
            Assert(file != null && file.Value.Value == "gif" && Convert.ToBase64String(file.Value.Key) == Convert.ToBase64String(TinyGif), "the GIF's bytes changed");
            Assert(PastePick.Sniff(TinyGif) == "gif" && PastePick.Sniff(new byte[] { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0 }) == "png"
                && PastePick.Sniff(new byte[] { 0xFF, 0xD8, 0xFF, 0xE0, 0, 0, 0, 0, 0, 0, 0, 0 }) == "jpg" && PastePick.Sniff(Encoding.ASCII.GetBytes("RIFF0000WEBPVP8 ")) == "webp"
                && PastePick.Sniff(Encoding.ASCII.GetBytes("0000ftypisom0000")) == "mp4" && PastePick.Sniff(Encoding.ASCII.GetBytes("plain text here")) == null, "Sniff");
            string path = PastePick.SaveTemp(file.Value.Key, file.Value.Value);
            try
            {
                Assert(Path.GetFileName(path).StartsWith("image-") && path.EndsWith(".gif") && Convert.ToBase64String(File.ReadAllBytes(path)) == Convert.ToBase64String(TinyGif), "saved as " + path);
                string second = PastePick.SaveTemp(file.Value.Key, "gif");
                Assert(second != path, "a second paste in the same second gets its own name");
                File.Delete(second);
            }
            finally { File.Delete(path); }
            return null;
        }

        static JObj FakeRelease(string tag, bool draft, bool pre, params string[] assets)
        {
            var list = new List<object>();
            foreach (var a in assets) list.Add(Json.O("name", a, "browser_download_url", "https://example.com/" + a));
            return Json.O("tag_name", tag, "html_url", "https://github.com/mtits/Buzzcord/releases/tag/" + tag, "body", "",
                "draft", draft, "prerelease", pre, "assets", list);
        }

        // GitHub's list is newest first by date; the pick must be the highest version that has a
        // Windows zip and its checksum, skipping Mac-only releases, drafts and pre-releases.
        static string UpdatePickTest()
        {
            var feed = new List<object> {
                FakeRelease("v1.3.3", true, false, "Buzzcord-1.3.3-windows.zip", "Buzzcord-1.3.3-windows.zip.sha256"),  // draft
                FakeRelease("v1.3.2", false, false, "Buzzcord-1.3.2-mac.zip", "Buzzcord-1.3.2-mac.zip.sha256"),          // Mac only
                FakeRelease("v1.4.0", false, true, "Buzzcord-1.4.0-windows.zip", "Buzzcord-1.4.0-windows.zip.sha256"),  // pre-release flag
                FakeRelease("v1.5.0-beta", false, false, "Buzzcord-1.5.0-beta-windows.zip", "Buzzcord-1.5.0-beta-windows.zip.sha256"),
                FakeRelease("v1.3.9", false, false, "Buzzcord-1.3.9-windows.zip"),                                       // no checksum
                FakeRelease("v1.3.8", false, false, "Buzzcord-1.3.7-windows.zip", "Buzzcord-1.3.7-windows.zip.sha256"),  // wrong version in the name
                FakeRelease("v1.3.0", false, false, "Buzzcord-1.3.0-mac.zip", "Buzzcord-1.3.0-windows.zip", "Buzzcord-1.3.0-windows.zip.sha256"),
                FakeRelease("v1.3.1", false, false, "Buzzcord-1.3.1-windows.zip", "Buzzcord-1.3.1-windows.zip.sha256"),  // listed out of order
                FakeRelease("v1.2.0", false, false, "Buzzcord-1.2.0-windows.zip", "Buzzcord-1.2.0-windows.zip.sha256") };
            var r = Updater.NewestForWindows(feed);
            Assert(r != null && r.Tag == "v1.3.1", "picked " + (r != null ? r.Tag : "nothing"));
            Assert(r.ZipUrl == "https://example.com/Buzzcord-1.3.1-windows.zip" && r.ShaUrl == "https://example.com/Buzzcord-1.3.1-windows.zip.sha256", "assets");
            Assert(Updater.NewestForWindows(new List<object> { feed[1] }) == null, "a Mac-only list offers nothing");
            Assert(Updater.NewestForWindows(feed[7]).Tag == "v1.3.1", "a single release object still works");
            Assert(Updater.NewestForWindows(new List<object>()) == null && Updater.NewestForWindows(null) == null, "empty feed");
            return r.Tag;
        }

        static string UpdateFeedTest()
        {
            string atom = "<feed><link href=\"https://github.com/mtits/Buzzcord/releases\"/>";
            foreach (var tag in new[] { "v1.9.0", "v1.12.0", "v1.13.0-beta", "v1.11.0", "v1.10.0" })
                atom += "<entry>\n<link rel=\"alternate\" href=\"https://github.com/mtits/Buzzcord/releases/tag/" + tag + "\"/>\n<title>x</title>" +
                    "<content type=\"html\">&lt;h2&gt;New&lt;/h2&gt;\n&lt;ul&gt;\n&lt;li&gt;&lt;strong&gt;Hide&lt;/strong&gt; &amp;amp; seek&lt;/li&gt;\n&lt;/ul&gt;</content></entry>";
            atom += "</feed>";
            Func<string, System.Threading.Tasks.Task<string>> limited = url =>
            {
                if (url == Updater.ListApi) throw new Updater.LimitException("403");
                Assert(url == Updater.FeedUrl, "asked for " + url);
                return System.Threading.Tasks.Task.FromResult(atom);
            };
            // 1.12.0 is Mac only.
            var asked = new List<string>();
            Func<string, System.Threading.Tasks.Task<bool>> exists = url => { asked.Add(url); return System.Threading.Tasks.Task.FromResult(!url.Contains("1.12.0")); };
            var r = Updater.Check(limited, exists, new Version(1, 9, 0, 0)).Result;
            Assert(r != null && r.Tag == "v1.11.0", "picked " + (r != null ? r.Tag : "nothing"));
            Assert(r.ZipUrl == "https://github.com/mtits/Buzzcord/releases/download/v1.11.0/Buzzcord-1.11.0-windows.zip" && r.ShaUrl == r.ZipUrl + ".sha256", "files: " + r.ZipUrl);
            Assert(Updater.Summary(r) == "New\n- Hide & seek", "summary: " + Updater.Summary(r));
            asked.Clear();
            Assert(Updater.Check(limited, exists, new Version(1, 12, 0, 0)).Result == null && asked.Count == 0, "up to date");

            string said = null;
            try { var x = Updater.Check(url => { throw new Updater.LimitException("403"); }, exists, new Version(1, 0, 0, 0)).Result; }
            catch (AggregateException ex) { said = ex.InnerException.Message; }
            Assert(said != null && said.StartsWith("GitHub is getting too many requests"), "limited twice: " + said);
            said = null;
            try { var x = Updater.Check(url => { throw new System.Net.Http.HttpRequestException("offline"); }, exists, new Version(1, 0, 0, 0)).Result; }
            catch (AggregateException ex) { said = ex.InnerException.Message; }
            Assert(said == "offline", "offline: " + said);
            return null;
        }

        // The real feed and the real files, with the API's refusal made up.
        static string UpdateFeedLiveTest()
        {
            var t = System.Threading.Tasks.Task.Run(() => Updater.CheckFeedOnly(new Version(1, 0, 0, 0)));
            Assert(t.Wait(30000), "GitHub didn't answer in 30 s");
            Assert(t.Result != null, "no Windows release found in the feed");
            Assert(Updater.Summary(t.Result).Length > 0 && !Updater.Summary(t.Result).Contains("<"), "notes: " + Updater.Summary(t.Result));
            return t.Result.Tag;
        }

        static string UpdateLiveTest()
        {
            var t = System.Threading.Tasks.Task.Run(async () =>
            {
                using (var http = new System.Net.Http.HttpClient())
                {
                    http.DefaultRequestHeaders.TryAddWithoutValidation("User-Agent", "Buzzcord-selftest");
                    return await http.GetStringAsync(Updater.ListApi);
                }
            });
            Assert(t.Wait(20000), "GitHub didn't answer in 20 s");
            var r = Updater.NewestForWindows(Json.Parse(t.Result));
            Assert(r != null, "no release with a Windows zip and checksum: updates would find nothing");
            return r.Tag + (r.Version > Updater.Current ? " (newer than this build)" : " (not newer than this build)");
        }

        static string LaunchCommandTest()
        {
            string target, args;
            // An unsigned release exe unzipped anywhere starts itself (there's no run.ps1 beside it).
            Shortcuts.Command(true, true, false, @"D:\Apps\Buzzcord\Buzzcord.exe", @"D:\Apps\Buzzcord", out target, out args);
            Assert(target == @"D:\Apps\Buzzcord\Buzzcord.exe" && args == "--background", "release exe: " + target + " " + args);
            // From source through PowerShell, unsigned: back through run.ps1.
            Shortcuts.Command(false, false, false, @"C:\src\bin\Buzzcord.exe", @"C:\src", out target, out args);
            Assert(target.EndsWith("conhost.exe") && args.Contains(@"C:\src\run.ps1") && !args.Contains("--background"), "source copy: " + args);
            // From source with a signed exe in bin\: the exe.
            Shortcuts.Command(false, false, true, @"C:\src\bin\Buzzcord.exe", @"C:\src", out target, out args);
            Assert(target == @"C:\src\bin\Buzzcord.exe" && args == "", "signed source copy: " + target);
            return null;
        }

        static string DonateQrTest()
        {
            foreach (var name in new[] { "gcash.png", "bank.png" })
                using (var img = DonateForm.LoadQr(name))
                {
                    Assert(img != null, name + " isn't built into the exe");
                    Assert(img.Width >= 400 && img.Width == img.Height, name + " is " + img.Width + "x" + img.Height);
                }
            return null;
        }

        static string MuteTest()
        {
            var s = FakeSession();
            var g = s.Guilds["900"];
            Assert(s.IsMuted(g.Channels["912"]) && !s.IsUnread(g.Channels["912"]), "muted channel shows unread");
            Assert(!s.IsMuted(g.Channels["911"]), "unmuted channel reported muted");
            Func<string, bool, bool, JObj> msg = (cid, me, everyone) => Json.O("id", "1300000000000000100", "channel_id", cid, "guild_id", "900",
                "mention_everyone", everyone, "mentions", me ? new List<object> { Json.O("id", "100") } : new List<object>());
            Assert(s.ShouldNotifyMention(msg("912", true, false)), "a direct mention in a muted channel must still alert");
            Assert(!s.ShouldNotifyMention(msg("912", false, true)), "@everyone in a muted channel alerted");
            Assert(!s.ShouldNotifyMention(msg("911", false, true)), "@everyone alerted despite suppress_everyone");
            Assert(s.ShouldNotifyMention(msg("911", true, false)), "a direct mention did not alert");
            s.Inject("USER_GUILD_SETTINGS_UPDATE", Json.O("guild_id", "900", "muted", true, "channel_overrides", new List<object>()));
            Assert(s.IsGuildMuted("900") && s.IsMuted(g.Channels["911"]), "server mute ignored");
            return null;
        }

        static string ReactionTest()
        {
            var m = Json.O("id", "1");
            var thumbs = Json.O("id", null, "name", "\U0001F44D");
            var blob = Json.O("id", "123", "name", "blob");
            Session.ApplyReaction(m, "MESSAGE_REACTION_ADD", Json.O("user_id", "7", "emoji", thumbs), "100");
            Session.ApplyReaction(m, "MESSAGE_REACTION_ADD", Json.O("user_id", "100", "emoji", thumbs), "100");
            Session.ApplyReaction(m, "MESSAGE_REACTION_ADD", Json.O("user_id", "100", "emoji", thumbs), "100"); // duplicate of ours
            var r = (JObj)m.Arr("reactions")[0];
            Assert(r.Long("count") == 2 && r.Bool("me"), "add: count " + r.Long("count"));
            Session.ApplyReaction(m, "MESSAGE_REACTION_ADD", Json.O("user_id", "7", "emoji", blob), "100");
            Assert(m.Arr("reactions").Count == 2 && MessageHtml.EmojiKey(blob) == "blob:123", "custom emoji");
            Session.ApplyReaction(m, "MESSAGE_REACTION_REMOVE", Json.O("user_id", "100", "emoji", thumbs), "100");
            Assert(r.Long("count") == 1 && !r.Bool("me"), "remove ours");
            Session.ApplyReaction(m, "MESSAGE_REACTION_REMOVE", Json.O("user_id", "7", "emoji", thumbs), "100");
            Session.ApplyReaction(m, "MESSAGE_REACTION_REMOVE_EMOJI", Json.O("emoji", blob), "100");
            Assert(!m.Has("reactions"), "reactions should be gone");
            string html = MessageHtml.Render(FakeSession(), Json.O("id", "1300000000000000003", "channel_id", "500", "type", 0L, "content", "x",
                "author", Json.O("id", "200"), "reactions", new List<object> { Json.O("emoji", thumbs, "count", 3L, "me", true) }));
            Assert(html.Contains("app://react/") && html.Contains("re mine"), "reaction chip is not clickable");
            return null;
        }

        static string ArchiveTest()
        {
            var s = FakeSession();
            long baseId = long.Parse(Api.Nonce());
            Func<long, string, JObj> msg = (id, text) => Json.O("id", id.ToString(), "channel_id", "500", "content", text, "author", Json.O("id", "200"));
            string path = Archive.LogPath(s, s.PrivateChannels["500"]);
            long before = File.Exists(path) ? new FileInfo(path).Length : 0;
            Assert(Archive.Consider(s, msg(baseId, "first")), "first message not archived");
            Assert(!Archive.Consider(s, msg(baseId, "first")), "duplicate archived");
            Assert(!Archive.Consider(s, msg(baseId - 5, "older")), "older message archived");
            Assert(Archive.Consider(s, msg(baseId + 1, "second\nline two")), "next message not archived");
            Assert(!Archive.Consider(s, Json.O("id", (baseId + 2).ToString(), "channel_id", "911", "content", "server")), "server message archived");
            string added = File.ReadAllText(path).Substring((int)before);
            Assert(added.Contains("Alyssa: first") && added.Contains("Alyssa: second") && added.Contains("    line two"), "log text: " + added);
            return path;
        }

        static string UnfriendTest()
        {
            var s = FakeSession();
            var fired = new List<string>();
            s.Unfriended += id => fired.Add(id);
            s.Inject("RELATIONSHIP_REMOVE", Json.O("id", "201", "type", 1L));     // they removed you
            s.RemoveRelationship("202", "Friends").ContinueWith(t => { var ignored = t.Exception; }); // you removed them (fake token: the call itself fails)
            s.Inject("RELATIONSHIP_REMOVE", Json.O("id", "202", "type", 1L));
            s.Inject("RELATIONSHIP_REMOVE", Json.O("id", "205", "type", 3L));     // a request going away isn't an unfriend
            Assert(fired.Count == 1 && fired[0] == "201", "expected only 201, got " + string.Join(",", fired));
            Assert(!s.Relationships.ContainsKey("201") && !s.Relationships.ContainsKey("202"), "relationships not removed");
            return null;
        }

        static string UnfriendLogTest()
        {
            var s = FakeSession("dW5mcmllbmQ.fake.token");
            string key = s.TokenKey, log = Path.Combine(Settings.Folder, "unfriends-" + key + ".jsonl"), friends = Path.Combine(Settings.Folder, "friends-" + key + ".json");
            File.Delete(log);
            File.Delete(friends);
            Notifier.Clear(s);
            Notifier.Quietly(s, AlertKind.Unfriended, "Old Pal (oldpal) is no longer your friend", "", null, "300");
            Assert(UnfriendLog.Compare(s).Count == 0 && File.Exists(friends), "the first look only saves the list");
            Func<List<UnfriendLog.Entry>> mine = () => UnfriendLog.All().FindAll(e => e.AccountKey == key);
            Assert(mine().Count == 1 && mine()[0].Id == "300" && mine()[0].Name == "Old Pal" && mine()[0].User == "oldpal", "alerts from before the log are brought in");
            Notifier.Clear(s);
            Assert(mine().Count == 1, "clearing the notifications leaves the log alone");
            // While Buzzcord was closed: 201 left, 202 was blocked by you, 203 was removed by you as the connection dropped.
            s.Relationships.Remove("201");
            s.Relationships["202"] = 2;
            s.RemoveRelationship("203", "Friends").ContinueWith(t => { var ignored = t.Exception; });
            s.Relationships.Remove("203");
            var gone = UnfriendLog.Compare(s);
            Assert(gone.Count == 1 && gone[0].Id == "201" && gone[0].Name == "Ben" && gone[0].After != null, "only 201: " + string.Join(",", gone.ConvertAll(e => e.Id)));
            Assert(UnfriendLog.When(gone[0]).StartsWith("Between "), "says it isn't an exact time");
            Assert(UnfriendLog.Compare(s).Count == 0, "told once");
            // Friends again, and out again: counted.
            s.Inject("RELATIONSHIP_ADD", Json.O("id", "201", "type", 1L));
            s.Unfriended += id => UnfriendLog.Add(s, id);
            s.Inject("RELATIONSHIP_REMOVE", Json.O("id", "201", "type", 1L));
            File.AppendAllText(log, "{\"time\":\"20");   // a line cut short
            var top = mine()[0];
            Assert(mine().Count == 3 && top.Id == "201" && top.Count == 2 && top.After == null && (DateTime.Now - top.Time).TotalMinutes < 1, "the second time, with its time");
            UnfriendLog.Add(s, "204");
            Assert(mine().Count == 4, "an entry after the cut line is whole");
            HiddenAccounts.Set(s, true);
            Assert(mine().Count == 0, "a hidden account's log is hidden");
            HiddenAccounts.Set(s, false);
            Assert(mine().Count == 4, "and back");
            return null;
        }

        static string HiddenAccountTest()
        {
            var before = SynchronizationContext.Current;
            if (PresenceManager.Instance == null) PresenceManager.Instance = new PresenceManager();
            bool auto = WindowsFormsSynchronizationContext.AutoInstall;
            WindowsFormsSynchronizationContext.AutoInstall = false;
            var app = new AppContext(false, true);
            var s = FakeSession("aGlkZGVu.fake.token");
            var s2 = FakeSession("dmlzaWJsZQ.fake.token");
            HiddenAccounts.Set(s, false);
            var w = new BuddyListForm(s, app);
            var w2 = new BuddyListForm(s2, app);
            try
            {
                app.Windows.Add(w);
                app.Windows.Add(w2);
                Notifier.Clear(s);
                w.Show();
                w.OpenChatById("500");
                Assert(Application.OpenForms.OfType<ChatForm>().Any(), "a chat to close");
                app.HideAccount(w);
                Assert(!w.Visible && !Application.OpenForms.OfType<ChatForm>().Any(), "its windows are gone");
                Assert(app.Shown.Count == 1 && app.Shown[0] == w2 && app.Windows.Count == 2, "out of every list, still signed in");
                Favorites.SetPinned(s, "500", true);
                Favorites.SetFollowed(s, "911", true);
                int forms = Application.OpenForms.Count;
                s.Inject("MESSAGE_CREATE", Json.O("id", "1400000000000000001", "channel_id", "500", "content", "psst", "author", Json.O("id", "200", "username", "alyssa")));
                s.Inject("MESSAGE_CREATE", Json.O("id", "1400000000000000002", "channel_id", "911", "guild_id", "900", "content", "followed", "author", Json.O("id", "201", "username", "ben")));
                s.Inject("CALL_CREATE", Json.O("channel_id", "500", "message_id", "1", "ringing", new List<object> { "100" }));
                s.Inject("CALL_DELETE", Json.O("channel_id", "500"));
                s.Inject("RELATIONSHIP_ADD", Json.O("id", "207", "type", 3L, "user", Json.O("id", "207", "username", "zed")));
                s.Inject("RELATIONSHIP_REMOVE", Json.O("id", "201", "type", 1L));
                Assert(Application.OpenForms.Count == forms && !w.Visible, "a favorite's message, a followed channel, a call, a request and an unfriend open nothing");
                var kinds = Notifier.History(s).ConvertAll(a => a.Kind.ToString());
                Assert(string.Join(",", kinds) == "Unfriended,FriendRequest,Call,Followed,Message", "all wait in the history: " + string.Join(",", kinds));
                Assert(HiddenAccounts.Is(s) && Settings.Get("Hidden." + s.TokenKey, "").Length > 0, "kept for the next start");
                Assert(app.RevealAccounts() == 1 && app.RevealAccounts() == 0, "revealed once");
                Assert(w.Visible && app.Shown.Count == 2 && w.UnreadCount() > 0, "back, with its unread messages");
                return null;
            }
            finally
            {
                HiddenAccounts.Set(s, false);
                Favorites.SetPinned(s, "500", false);
                Favorites.SetFollowed(s, "911", false);
                foreach (var x in new[] { w, w2 }) { app.Windows.Remove(x); x.Exiting = true; x.Close(); }
                app.Dispose();
                WindowsFormsSynchronizationContext.AutoInstall = auto;
                SynchronizationContext.SetSynchronizationContext(before);
            }
        }

        // Discord, as far as a test needs it: remembers what it was asked and answers from the test.
        class PretendApi : System.Net.Http.HttpMessageHandler
        {
            public Func<string, JObj, System.Net.Http.HttpRequestMessage, JObj> Answer;   // an answer with "code" is an error
            public readonly List<string> Asked = new List<string>();
            protected override async Task<System.Net.Http.HttpResponseMessage> SendAsync(System.Net.Http.HttpRequestMessage r, CancellationToken stop)
            {
                string body = r.Content != null ? await r.Content.ReadAsStringAsync() : "", what = r.Method + " " + r.RequestUri.PathAndQuery.Replace("/api/v9", "");
                lock (Asked) Asked.Add(what + (body.Length > 0 ? " " + body : ""));
                // What Discord does with "&guild_id=" and friends.
                var a = System.Text.RegularExpressions.Regex.IsMatch(what, "=(&|$)") ? Json.O("code", 50035L, "message", "Invalid Form Body") : Answer(what, body.Length > 0 ? Json.ParseObj(body) : null, r);
                return new System.Net.Http.HttpResponseMessage(a.Has("code") || a.Has("captcha_sitekey") ? System.Net.HttpStatusCode.BadRequest : System.Net.HttpStatusCode.OK)
                    { Content = new System.Net.Http.StringContent(a.Has("list") ? Json.Write(a["list"]) : Json.Write(a)) };
            }
        }

        // A chat of any length on a pretend Discord: message n is sent n minutes after 1 Jan 2025.
        class PretendChat : System.Net.Http.HttpMessageHandler
        {
            public readonly List<JObj> Messages = new List<JObj>();
            public readonly List<string> Asked = new List<string>();
            public Func<string, int> Fails = url => 0;   // a status to answer with instead
            public Func<JObj, byte[]> Bytes = a => new byte[a.Long("size")];
            public static string Id(int n) { return (((1735689600000L + n * 60000L - 1420070400000L) << 22) + n).ToString(); }

            public JObj Add(int n, string by, string text, params object[] more)
            {
                var m = Json.O("type", 0L, "content", text, "channel_id", "500", "author", Json.O("id", by, "username", by == "100" ? "marc" : "alyssa", "global_name", by == "100" ? "Marc" : "Alyssa"),
                    "attachments", new List<object>(), "embeds", new List<object>(), "id", Id(n));
                for (int i = 0; i < more.Length; i += 2) m[(string)more[i]] = more[i + 1];
                Messages.Add(m);
                return m;
            }

            public static JObj File(string id, string name, int size, string type)
            {
                return Json.O("id", id, "filename", name, "size", (long)size, "content_type", type, "width", 40L, "height", 30L, "url", "https://cdn.discordapp.com/attachments/500/" + id + "/" + name + "?ex=1", "proxy_url", "https://media.discordapp.net/attachments/500/" + id + "/" + name + "?ex=1");
            }

            protected override Task<System.Net.Http.HttpResponseMessage> SendAsync(System.Net.Http.HttpRequestMessage r, CancellationToken stop)
            {
                string url = r.RequestUri.ToString();
                lock (Asked) Asked.Add(url);
                int status = Fails(url);
                var answer = new System.Net.Http.HttpResponseMessage(status == 0 ? System.Net.HttpStatusCode.OK : (System.Net.HttpStatusCode)status);
                var page = System.Text.RegularExpressions.Regex.Match(url, @"/channels/500/messages\?limit=100(?:&before=(\d+))?$");
                if (status != 0) answer.Content = new System.Net.Http.StringContent("{}");
                else if (page.Success)
                {
                    var list = Messages.FindAll(m => !page.Groups[1].Success || Snowflake.Compare(m.Str("id"), page.Groups[1].Value) < 0);
                    list.Sort((x, y) => Snowflake.Compare(y.Str("id"), x.Str("id")));
                    answer.Content = new System.Net.Http.StringContent(Json.Write(list.Take(100).Cast<object>().ToList()));
                }
                else if (url.EndsWith("/refresh-urls")) answer.Content = new System.Net.Http.StringContent("{\"refreshed_urls\":[{\"original\":\"https://cdn.discordapp.com/attachments/500/9002/lost.zip?ex=1\",\"refreshed\":\"https://cdn.discordapp.com/attachments/500/9002/lost.zip?ex=2\"}]}");
                else
                {
                    var file = Messages.SelectMany(m => m.Objs("attachments")).FirstOrDefault(a => url.Contains("/" + a.Str("id") + "/"));
                    answer.Content = new System.Net.Http.ByteArrayContent(file != null ? Bytes(file) : TinyPng);
                }
                return Task.FromResult(answer);
            }
            static readonly byte[] TinyPng = Convert.FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==");
            public int Count(string part) { lock (Asked) return Asked.Count(x => x.Contains(part)); }
        }

        static void WithChat(PretendChat d, Action<Session, string> test)
        {
            string old = Settings.Get("SaveFolder", ""), dir = Path.Combine(Path.GetTempPath(), "Buzzcord chat " + Guid.NewGuid().ToString("N").Substring(0, 8));
            int pause = ChatDownload.PauseMs;
            Settings.Set("SaveFolder", dir);
            ChatDownload.PauseMs = 0;
            Api.HandlerForTest = d;
            try { test(FakeSession("ZG93bmxvYWQ.fake.token"), dir); }
            finally
            {
                Api.HandlerForTest = null;
                ChatDownload.PauseMs = pause;
                Settings.Set("SaveFolder", old);
                Settings.Set("ChatDownloads", "");
                try { Directory.Delete(dir, true); } catch (Exception) { }
            }
        }

        static void FillChat(PretendChat d)
        {
            for (int i = 1; i <= 1234; i++) d.Add(i, i % 3 == 0 ? "100" : "200", "message " + i);
            // Two pictures with one name, sent together; a file that's gone; a video; a voice note.
            d.Add(1300, "200", "", "attachments", new List<object> { PretendChat.File("9000", "image.png", 1000, "image/png"), PretendChat.File("9001", "image.png", 2000, "image/png") });
            d.Add(1301, "200", "", "attachments", new List<object> { PretendChat.File("9002", "lost.zip", 10, "application/zip") });
            d.Add(1302, "100", "see <b>this</b> <:kek:777> <@200> https://example.com/a", "attachments", new List<object> { PretendChat.File("9003", "clip & more #1.mp4", 3000, "video/mp4") });
            d.Add(1303, "200", "", "message_reference", Json.O("type", 1L), "message_snapshots", new List<object> { Json.O("message", Json.O("content", "passed on", "attachments", new List<object> { PretendChat.File("9004", "forwarded.png", 500, "image/png") })) });
        }

        static string ChatDownloadTest()
        {
            var d = new PretendChat();
            FillChat(d);
            string said = null;
            WithChat(d, (s, dir) =>
            {
                var c = s.FindChannel("500");
                Func<ChatDownload, Exception> run = x => { try { Task.Run(() => x.Run()).Wait(); return null; } catch (AggregateException ex) { return ex.GetBaseException(); } };
                // One of the pictures was saved by itself before, under the name Buzzcord gives it.
                string folder = AutoSaver.FolderFor(s, c);
                Directory.CreateDirectory(folder);
                string mine = Path.Combine(folder, AutoSaver.NameFor(d.Messages.Last(m => m.Arr("attachments").Count == 2), PretendChat.File("9000", "image.png", 1000, "image/png")));
                File.WriteAllBytes(mine, new byte[1000]);

                // The connection goes after five pages.
                int pages = 0;
                d.Fails = url => url.Contains("lost.zip") ? 404 : url.Contains("/messages?") && ++pages > 5 ? 502 : 0;
                var first = new ChatDownload(s, c);
                Assert(run(first) is ApiException && first.Messages == 500, "stopped after " + first.Messages);
                Assert(!File.Exists(first.PagePath), "no page yet");
                // Discord sends more before it goes on, and a crash cut the last line short.
                d.Add(1400, "200", "while it was stopped");
                File.AppendAllText(Path.Combine(folder, "Whole chat data", "messages.jsonl"), "{\"id\":\"123\",\"cont");
                d.Fails = url => url.Contains("lost.zip") ? 404 : 0;
                int asked = d.Count("/messages?");
                var second = new ChatDownload(s, c);
                var ex2 = run(second);
                Assert(ex2 == null, "second run: " + ex2);
                Assert(second.Messages == 1239 && second.State == "done", "all of them: " + second.Messages);
                Assert(d.Count("/messages?") - asked <= 11, "it went on instead of starting over: " + (d.Count("/messages?") - asked) + " requests");
                Assert(second.Files == 4 && second.Missing == 1, second.Files + " files, " + second.Missing + " missing");
                Assert(d.Count("/attachments/500/9000/") == 0, "a file that was already saved isn't downloaded again");
                Assert(Directory.GetFiles(folder, "*image*.png").Length == 2 && Directory.GetFiles(folder, "*.part", SearchOption.AllDirectories).Length == 0, "two pictures with one name");

                // The page: every message once, in order, nothing from the internet, nothing unescaped.
                string data = Path.Combine(folder, "Whole chat data");
                var all = new List<JObj>();
                for (int i = 0; File.Exists(Path.Combine(data, "pages", i + ".js")); i++)
                {
                    string js = File.ReadAllText(Path.Combine(data, "pages", i + ".js"));
                    foreach (var o in (List<object>)Json.Parse(js.Substring(js.IndexOf(',') + 1, js.Length - js.IndexOf(',') - 3))) all.Add((JObj)o);
                }
                Assert(all.Count == 1239, "on the page: " + all.Count);
                for (int i = 1; i < all.Count; i++) Assert(Snowflake.Compare(all[i - 1].Str("id"), all[i].Str("id")) < 0, "order at " + i);
                var clip = all.Find(m => m.Str("html").Contains("this"));
                Assert(clip.Str("html").Contains("&lt;b&gt;") && !clip.Str("html").Contains("app://") && clip.Str("html").Contains("<img class=\"e\" src=\"Whole%20chat%20data/media/"), "text: " + clip.Str("html"));
                foreach (var f in all.SelectMany(m => m.Objs("files")))
                    Assert(f.Str("name") == "lost.zip" ? f.Str("src") == null : File.Exists(Path.Combine(folder, Uri.UnescapeDataString(f.Str("src")))), "file " + f.Str("name") + ": " + f.Str("src"));
                Assert(!Json.Write(all).Contains("discordapp"), "nothing points at Discord");
                Assert(all.Exists(m => m.Bool("forwarded") && m.Str("html") == "passed on" && m.Arr("files").Count == 1), "a forwarded message");
                Assert(File.ReadAllText(second.PagePath).Contains("Content-Security-Policy"), "the page");

                // Later: only what's new is asked for, and the lost file turns up with a fresh link.
                d.Add(1500, "100", "one more");
                d.Fails = url => url.Contains("lost.zip?ex=1") ? 404 : 0;
                asked = d.Count("/messages?");
                var third = new ChatDownload(s, c);
                var ex3 = run(third);
                Assert(ex3 == null && third.Messages == 1240 && third.Missing == 0 && third.Files == 5, "later: " + ex3 + " " + third.Messages + ", " + third.Missing + " missing");
                Assert(d.Count("/messages?") - asked == 1, "one request for what's new");
                said = third.Messages + " messages, " + d.Asked.Count + " requests";
            });
            return said;
        }

        static string ChatDownloadQueueTest()
        {
            var d = new PretendChat();
            for (int i = 1; i <= 250; i++) d.Add(i, "200", "message " + i);
            var before = SynchronizationContext.Current;
            SynchronizationContext.SetSynchronizationContext(null);
            try
            {
                WithChat(d, (s, dir) =>
                {
                    Func<ChatDownload, string, bool> gets = (x, state) => SpinWait.SpinUntil(() => x.State == state, 20000);
                    int bad = 0;
                    d.Fails = url => url.Contains("before") && bad++ < 2 ? 503 : 0;
                    var a = ChatDownloads.Start(s, s.FindChannel("500"));
                    Assert(ChatDownloads.Start(s, s.FindChannel("500")) == a, "one download for one chat");
                    Assert(gets(a, "done") && a.Messages == 250, "it tries again by itself: " + a.State + " " + a.Note);
                    Assert(SpinWait.SpinUntil(() => Settings.Get("ChatDownloads", "") == "", 5000), "nothing left to go on with");
                    Assert(ChatDownloads.PageOf(s, s.FindChannel("500")) == a.PagePath, "its page");

                    d.Fails = url => url.Contains("/messages?") ? 403 : 0;
                    var b = ChatDownloads.Start(s, s.FindChannel("500"));
                    Assert(b != a && gets(b, "failed") && b.Note != null, "refused: " + b.State);

                    // Stopped by the user while it waits for the connection: not remembered.
                    ChatDownload.PauseMs = 100;
                    d.Fails = url => url.Contains("/messages?") ? 503 : 0;
                    var c = ChatDownloads.Start(s, s.FindChannel("500"));
                    Assert(SpinWait.SpinUntil(() => c.State == "waiting" && c.Note != null, 20000), "waiting: " + c.State);
                    Assert(Settings.Get("ChatDownloads", "") == s.TokenKey + ":500", "goes on after a restart");
                    ChatDownloads.Cancel(c);
                    Assert(gets(c, "stopped") && Settings.Get("ChatDownloads", "") == "", "stopped");
                    Thread.Sleep(200);
                    ChatDownloads.Forget(s);
                    Assert(ChatDownloads.All.Count == 0, "gone with its account");
                    bool refused = false;
                    try { ChatDownloads.Start(s, s.FindChannel("911")); } catch (InvalidOperationException) { refused = true; }
                    Assert(refused, "servers aren't downloaded");
                });
            }
            finally { SynchronizationContext.SetSynchronizationContext(before); }
            return null;
        }

        static T With<T>(PretendApi d, Func<T> make)
        {
            Api.HandlerForTest = d;
            try { return make(); } finally { Api.HandlerForTest = null; }
        }

        static string AcceptFriendTest()
        {
            string key = null;
            int asked = 0;
            var d = new PretendApi { Answer = (what, body, r) =>
            {
                if (what.StartsWith("PUT") && what.EndsWith("/205") && !body.Bool("confirm_stranger_request")) return Json.O("code", 80000L, "message", "You must confirm the friend request to add this user.");
                IEnumerable<string> k;
                if (!r.Headers.TryGetValues("X-Captcha-Key", out k)) return Json.O("captcha_sitekey", "x", "captcha_rqtoken", "y");
                key = k.First();
                return new JObj();
            } };
            var s = With(d, () => FakeSession());
            var old = Captcha.Solve;
            Captcha.Solve = c => { asked++; return Task.FromResult("solved"); };
            try
            {
                s.AddOrAcceptFriend("205", "Friends").Wait();
                Assert(asked == 1 && key == "solved", "the captcha came up and its answer was sent");
                Assert(d.Asked.Count == 2 && d.Asked[1].Contains("confirm_stranger_request"), string.Join(" | ", d.Asked));
                s.AddOrAcceptFriend("999", "Friends").Wait();
                Assert(!d.Asked.Last().Contains("confirm"), "a new request says nothing about strangers: " + d.Asked.Last());
            }
            finally { Captcha.Solve = old; }
            return d.Asked[1];
        }

        static string StartChannelTest()
        {
            var s = FakeSession();
            var g = s.Guilds["900"];
            Settings.Set("Modern.Channels." + s.TokenKey, "");
            Assert(ModernModel.StartChannel(s, g) == "911", "the first one: " + ModernModel.StartChannel(s, g));
            ModernModel.RememberChannel(s, g.Channels["912"]);
            Assert(ModernModel.StartChannel(s, g) == "912", "the last one opened");
            ModernModel.RememberChannel(s, g.Channels["914"]);
            Assert(ModernModel.StartChannel(s, g) == "912", "never a voice channel");
            ModernModel.RememberChannel(s, g.Channels["913"]);
            Assert(ModernModel.StartChannel(s, g) == "911", "not one you can't see any more");
            Settings.Set("Modern.Channels." + s.TokenKey, "");
            return "ok";
        }

        static JObj FakeProfile()
        {
            return Json.O("user", Json.O("id", "200", "username", "alyssa", "global_name", "Alyssa", "banner", "abc", "accent_color", null), "user_profile", Json.O("bio", "Duelist main <script>alert(1)</script>", "pronouns", "she/her", "accent_color", 255L),
                "mutual_guilds", new List<object> { Json.O("id", "900", "nick", "Aly"), Json.O("id", "12345") }, "mutual_friends", new List<object> { Json.O("id", "201", "username", "ben") },
                "connected_accounts", new List<object> { Json.O("type", "github", "name", "aly", "id", "1", "verified", true) },
                "widgets", new List<object> { Json.O("data", Json.O("type", "favorite_games", "games", new List<object> { Json.O("game_id", "31", "comment", "Since the beta", "tags", new List<object> { "team_player" }) })) },
                "guild_member", Json.O("nick", "Aly", "joined_at", "2022-06-01T10:00:00+00:00"));
        }

        static string AboutTest()
        {
            var s = FakeSession();
            var o = ModernModel.About(s, FakeProfile(), "200", "900");
            Assert(o.Str("banner").Contains("/banners/200/abc.png") && o.Long("color") == 255, "banner and color");
            Assert(o.Str("bio").Contains("Duelist main") && !o.Str("bio").Contains("<script"), "bio is safe: " + o.Str("bio"));
            Assert(o.Obj("joined").Str("server") == "PH Gamers" && o.Obj("joined").Str("since").Contains("2022"), "joined");
            Assert(o.Objs("servers").Count() == 1 && o.Objs("friends").First().Str("name") == "ben", "mutuals, without servers you aren't in");
            Assert(o.Objs("links").First().Str("url") == "https://github.com/aly", "links");
            Assert(o.Objs("boards").First().Objs("games").First().Str("comment") == "Since the beta", "board");
            var empty = ModernModel.About(s, new JObj(), "200", null);
            Assert(empty.Str("bio") == null && !empty.Objs("boards").Any(), "an empty profile");
            return Json.Write(o).Length + " chars";
        }

        static string GroupOrderTest()
        {
            Settings.Set("GroupOrder", "");
            Assert(string.Join(",", GroupOrder.Current) == "Favorites,Recent,Groups,Playing,Friends,Offline,Servers,Requests", "default order");
            Settings.Set("GroupOrder", "Servers,Friends,bogus");
            string order = string.Join(",", GroupOrder.Current);
            Assert(order == "Favorites,Recent,Groups,Playing,Servers,Requests,Friends,Offline", "partial order: " + order);
            // An order saved before Playing now existed gets it after Group chats.
            Settings.Set("GroupOrder", "Friends,Offline,Recent,Groups,Favorites,Servers,Requests");
            string old = string.Join(",", GroupOrder.Current);
            Assert(old == "Friends,Offline,Recent,Groups,Playing,Favorites,Servers,Requests", "older saved order: " + old);
            Settings.Set("GroupOrder", "");
            return order;
        }

        static string PlayingGroupTest()
        {
            var s = FakeSession();
            var ids = new List<string>();
            foreach (var kv in s.Relationships) if (kv.Value == 1) ids.Add(kv.Key);
            var playing = BuddyListForm.PlayingFriends(s, ids);
            foreach (var id in playing)
            {
                var p = s.PresenceOf(id);
                Assert(p.PlayingGame != null && p.Status != "offline", s.NameOf(id) + " isn't in a game");
            }
            foreach (var id in ids)
            {
                var p = s.PresenceOf(id);
                bool game = p.Status != "offline" && p.MainActivity != null && p.MainActivity.Long("type") == 0;
                Assert(game == playing.Contains(id), s.NameOf(id) + ": in a game " + game + ", listed " + playing.Contains(id));
            }
            Assert(playing.Count > 0, "the test friends include someone playing");
            var names = playing.ConvertAll(id => s.NameOf(id) + " (" + s.PresenceOf(id).PlayingGame + ")");
            return string.Join(", ", names.ToArray());
        }

        // Mirrors mac/Tests/AutoAwayTests.swift.
        static string AutoAwayTest()
        {
            Assert(!AutoAway.ShouldBeAway(30, false, 10, true), "30 s idle isn't away");
            Assert(AutoAway.ShouldBeAway(600, false, 10, true), "10 minutes idle is away");
            Assert(!AutoAway.ShouldBeAway(6000, false, 0, true), "Off means never by idle time");
            Assert(AutoAway.ShouldBeAway(0, true, 0, true), "locking Windows");
            Assert(!AutoAway.ShouldBeAway(0, true, 10, false), "locking doesn't count when turned off");
            double idle = AutoAway.IdleSeconds;
            Assert(idle >= 0, "reads the idle time");

            var s = FakeSession();
            s.Status = "online";
            s.SetAutoAway(true);
            Assert(s.ShownStatus == "idle", "Available shows as Away");
            var p = s.BuildPresence();
            Assert(p.Str("status") == "idle" && p.Bool("afk") && p.Long("since") > 0, "presence: " + Json.Write(p));
            Assert(s.Status == "online", "the saved status isn't changed");
            s.Status = "dnd";
            Assert(s.ShownStatus == "dnd", "Busy stays Busy");
            s.Status = "invisible";
            Assert(s.ShownStatus == "invisible", "Invisible stays invisible");
            s.Status = "online";
            s.SetAutoAway(false);
            p = s.BuildPresence();
            Assert(s.ShownStatus == "online" && !p.Bool("afk") && p.Long("since") == 0, "back again: " + Json.Write(p));
            return "idle now " + (int)idle + " s";
        }

        static string SnowflakeDaysAgo(double days)
        {
            long ms = (long)(DateTime.UtcNow.AddDays(-days) - new DateTime(1970, 1, 1)).TotalMilliseconds;
            return ((ms - 1420070400000L) << 22).ToString();
        }

        // Mirrors mac/Tests/UnreadTests.swift.
        static string UnreadRulesTest()
        {
            string old = SnowflakeDaysAgo(200), recent = SnowflakeDaysAgo(1), older = SnowflakeDaysAgo(2);
            var s = new Session("MTIzNDU2Nzg5.unread.test");
            s.Inject("READY", Json.O(
                "session_id", "x",
                "user", Json.O("id", "1", "username", "me"),
                "users", new List<object> { Json.O("id", "2", "username", "a"), Json.O("id", "3", "username", "b") },
                "private_channels", new List<object> {
                    Json.O("id", "10", "type", 1L, "recipient_ids", new List<object> { "2" }, "last_message_id", old),      // never opened, months old
                    Json.O("id", "11", "type", 1L, "recipient_ids", new List<object> { "3" }, "last_message_id", recent),   // never opened, yesterday
                    Json.O("id", "12", "type", 1L, "recipient_ids", new List<object> { "2" }, "last_message_id", recent),   // read up to an older message
                    Json.O("id", "13", "type", 1L, "recipient_ids", new List<object> { "3" }, "last_message_id", recent, "is_message_request", true),
                    Json.O("id", "14", "type", 3L, "recipient_ids", new List<object> { "2", "3" }, "last_message_id", old) },  // read, nothing new
                "guilds", new List<object> { Json.O("id", "20", "properties", Json.O("name", "G", "owner_id", "9"),
                    "roles", new List<object> { Json.O("id", "20", "permissions", "1071698660929", "position", 0L) },
                    "channels", new List<object> { Json.O("id", "21", "type", 0L, "name", "general", "position", 0L, "last_message_id", recent) }) },
                "read_state", Json.O("entries", new List<object> {
                    Json.O("id", "12", "last_message_id", older),
                    Json.O("id", "14", "last_message_id", old),
                    Json.O("id", "21", "last_message_id", older, "mention_count", 2L),
                    Json.O("id", "99", "last_message_id", older, "mention_count", 1L) })));   // a thread Buzzcord hasn't loaded
            Assert(!s.IsUnread(s.FindChannel("10")), "months-old DM nobody opened stays quiet");
            Assert(s.IsUnread(s.FindChannel("11")), "a new DM nobody opened yet counts");
            Assert(s.IsUnread(s.FindChannel("12")), "DM with newer messages counts");
            Assert(!s.IsUnread(s.FindChannel("13")), "message requests don't count");
            Assert(!s.IsUnread(s.FindChannel("14")), "read group");
            var entries = new List<string>();
            foreach (var e in s.UnreadEntries()) entries.Add(e.Key + "=" + e.Value);
            entries.Sort(StringComparer.Ordinal);
            Assert(string.Join(",", entries) == "11=1,12=1,21=2,99=1", "entries: " + string.Join(",", entries));
            Assert(s.BadgeCount() == 5, "the tray number is the Unread window's rows added up, got " + s.BadgeCount());
            Assert(BuddyListForm.UnreadNote(s, id => !s.PrivateChannels.ContainsKey(id)) == " - 3 unread", "Servers header counts mentions, threads included");
            Assert(BuddyListForm.UnreadNote(s, id => id == "14") == "", "a group with nothing unread has no note");
            Assert(Math.Abs((DateTime.Now - Snowflake.Time(Snowflake.At(DateTime.UtcNow))).TotalSeconds) < 5, "Snowflake.At round trip");
            s.MarkRead("99", Snowflake.At(DateTime.UtcNow));
            Assert(s.BadgeCount() == 4, "marking a thread read clears it");
            Assert(Session.NeverOpenedCounts(s.FindChannel("11"), SnowflakeDaysAgo(13.9), DateTime.Now), "13.9 days old counts");
            Assert(!Session.NeverOpenedCounts(s.FindChannel("11"), SnowflakeDaysAgo(14.1), DateTime.Now), "14.1 days old doesn't");
            return null;
        }

        static string ReplyTargetTest()
        {
            var s = FakeSession();
            Assert(Session.ReplyTargetFor(s.FindChannel("911"), "777") == "777", "server channel replies reference the message");
            Assert(Session.ReplyTargetFor(s.FindChannel("500"), "777") == null, "DM replies are plain messages");
            Assert(Session.ReplyTargetFor(s.FindChannel("501"), "777") == null, "group replies are plain messages");
            Assert(Session.ReplyTargetFor(s.FindChannel("911"), null) == null, "no message id, no reference");
            return null;
        }

        // Mirrors the shortcut half of mac/Tests/DeviceAndShortcutTests.swift.
        static string HotkeyParseTest()
        {
            Assert(HotkeyCombo.Standard.ToString() == "Ctrl+Alt+B", "default is Ctrl+Alt+B");
            var c = HotkeyCombo.Parse("ctrl + alt + f5");
            Assert(c != null && c.Modifiers == (HotkeyCombo.ModControl | HotkeyCombo.ModAlt) && c.Key == System.Windows.Forms.Keys.F5, "lenient parsing");
            Assert(HotkeyCombo.Parse("Win+Shift+Alt+Ctrl+9").ToString() == "Ctrl+Alt+Shift+Win+9", "modifiers in Windows' order");
            Assert(HotkeyCombo.Parse(HotkeyCombo.Standard.ToString()).ToString() == "Ctrl+Alt+B", "round trip");
            Assert(HotkeyCombo.Parse("") == null && HotkeyCombo.Parse("Ctrl+") == null && HotkeyCombo.Parse("Ctrl+A+B") == null && HotkeyCombo.Parse("Ctrl+Bogus") == null && HotkeyCombo.Parse("Ctrl+65") == null, "rejects junk");
            Assert(!HotkeyCombo.Parse("Shift+B").IsUsable, "Shift alone would steal typing");
            Assert(!HotkeyCombo.Usable(0), "no modifiers");
            Assert(HotkeyCombo.Usable(HotkeyCombo.ModControl) && HotkeyCombo.Parse("Win+B").IsUsable, "Ctrl or Win is enough");
            return null;
        }

        static JObj MemberItem(string id, string status, string game, string nick, params string[] roles)
        {
            var acts = new List<object>();
            if (game != null) acts.Add(Json.O("type", 0L, "name", game));
            return Json.O("member", Json.O("user", Json.O("id", id), "nick", nick, "roles", new List<object>(roles),
                "presence", Json.O("status", status, "activities", acts)));
        }

        static void InjectMemberList(Session s)
        {
            s.Inject("GUILD_MEMBER_LIST_UPDATE", Json.O("guild_id", "900", "id", "everyone", "member_count", 40L, "online_count", 3L,
                "ops", new List<object> { Json.O("op", "SYNC", "range", new List<object> { 0L, 99L }, "items", new List<object> {
                    Json.O("group", Json.O("id", "901", "count", 1L)),
                    MemberItem("200", "online", "VALORANT", null, "901"),
                    Json.O("group", Json.O("id", "online", "count", 2L)),
                    MemberItem("201", "idle", null, null),
                    MemberItem("202", "dnd", "Minecraft", "Carlo the Great"),
                    Json.O("group", Json.O("id", "offline", "count", 1L)),
                    MemberItem("203", "offline", null, null) }) }));
        }

        static string MemberListTest()
        {
            var s = FakeSession();
            var ch = s.Guilds["900"].Channels["911"];
            s.SubscribeMembers(ch);                       // not connected: only records the subscription
            InjectMemberList(s);
            var ml = s.MembersFor(ch);
            Assert(ml != null && ml.Items.Count == 7 && ml.OnlineCount == 3, "sync");
            Assert(s.Guilds["900"].ColorFor(new List<object> { "901" }) == 15277667, "role colour");
            s.Inject("GUILD_MEMBER_LIST_UPDATE", Json.O("guild_id", "900", "id", "everyone", "ops", new List<object> {
                Json.O("op", "INSERT", "index", 3L, "item", MemberItem("206", "online", null, null)),
                Json.O("op", "UPDATE", "index", 4L, "item", MemberItem("201", "online", "Sun Haven", null)),
                Json.O("op", "DELETE", "index", 7L) }));
            Assert(ml.Items.Count == 7, "after ops: " + ml.Items.Count);
            Assert(ml.Items[3].Obj("member").Obj("user").Str("id") == "206", "insert");
            Assert(ml.Items[4].Obj("member").Obj("presence").Str("status") == "online", "update");
            Assert(s.PresenceOf("206").Status == "online", "non-friend member presence not stored");
            s.UnsubscribeMembers(ch);
            Assert(s.MembersFor(ch) == null, "unsubscribe keeps the binding");
            return null;
        }

        static readonly Color[] artColors = { Color.FromArgb(0xF2, 0x9E, 0x4C), Color.FromArgb(0x5B, 0xA8, 0xE0), Color.FromArgb(0x8E, 0x6B, 0xD8),
                                              Color.FromArgb(0x4C, 0xB8, 0x8A), Color.FromArgb(0xE0, 0x6B, 0x8B), Color.FromArgb(0xD8, 0xB0, 0x3C) };

        // Avatars: a smiley on a pastel square. Game art: a play button on dark purple.
        static Image FakeArt(string url)
        {
            bool avatar = url.Contains("/embed/avatars/") || url.Contains("/avatars/");
            bool game = url.Contains("/app-assets/") || url.Contains("/app-icons/");
            if (!avatar && !game) return null;
            var bmp = new Bitmap(128, 128);
            using (var g = Graphics.FromImage(bmp))
            {
                g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
                g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.HighQualityBicubic;
                if (avatar)
                {
                    using (var br = new SolidBrush(artColors[(url.GetHashCode() & 0x7fffffff) % artColors.Length])) g.FillRectangle(br, 0, 0, 128, 128);
                    g.DrawImage(Icons.Status("online", 80), new Rectangle(24, 24, 80, 80));
                }
                else
                {
                    using (var br = new System.Drawing.Drawing2D.LinearGradientBrush(new Rectangle(0, 0, 128, 128), Color.FromArgb(0x3A, 0x1F, 0x6B), Color.FromArgb(0x1A, 0x10, 0x30), 90f))
                        g.FillRectangle(br, 0, 0, 128, 128);
                    using (var pen = new Pen(Color.White, 6)) g.DrawEllipse(pen, 30, 30, 68, 68);
                    g.FillPolygon(Brushes.White, new[] { new Point(56, 46), new Point(56, 82), new Point(84, 64) });
                }
            }
            return bmp;
        }

        static string ModernModelTest()
        {
            var s = FakeSession();
            var previews = new Dictionary<string, string> { { "500", "see you" } };
            string sent = Json.Write(ModernModel.Account(s, previews, "900"));
            Assert(sent.IndexOf("fake.token") < 0 && sent.IndexOf("mfa.") < 0, "the sign-in token never goes to the page");
            var a = Json.ParseObj(sent);
            Assert(a.Bool("ready") && a.Str("me") == "100" && a.Arr("friends").Count == 5, "me and friends");
            Assert((string)a.Arr("incoming")[0] == "205" && (string)a.Arr("outgoing")[0] == "206", "friend requests");
            var people = a.Obj("people");
            Assert(people.Obj("200").Str("game") != null && people.Obj("203").Str("game") == null, "music isn't a game");
            Assert(people.Obj("201").Str("line") == "brb eating" && people.Obj("202").Str("status") == "offline", "status lines");
            var dm = a.Objs("chats").First(c => c.Str("id") == "500");
            Assert(dm.Str("kind") == "dm" && dm.Str("user") == "200" && dm.Str("preview") == "see you" && dm.Bool("unread"), "the DM");
            var items = a.Obj("guild").Objs("groups").SelectMany(g => g.Objs("items")).ToList();
            Assert(items.Any(c => c.Str("id") == "911") && !items.Any(c => c.Str("id") == "913"), "a channel you can't see isn't listed");
            var lounge = items.First(c => c.Str("id") == "914");
            Assert(lounge.Str("kind") == "voice" && lounge.Objs("inside").Count() == 2, "who's in the voice channel");
            Assert(items.First(c => c.Str("id") == "912").Bool("muted"), "muted channel");
            var found = ModernModel.FindChannels(s, "CLIP", previews);
            Assert(found.Count == 1 && ((JObj)found[0]).Str("id") == "912", "search by channel name");
            Assert(ModernModel.FindChannels(s, "mods", previews).Count == 0, "search doesn't show hidden channels");

            // A server in Favorites, in both layouts' order, and not mixed up with a chat of the same id.
            Favorites.SetServerPinned(s, "900", true);
            try
            {
                a = Json.ParseObj(Json.Write(ModernModel.Account(s, previews, "900")));
                Assert(a.Arr("pins").Contains("g900") && a.Objs("guilds").First(g => g.Str("id") == "900").Bool("pinned"), "a pinned server");
                Assert(!Favorites.IsPinned(s, "900") && Favorites.PinnedServer(s, "g900") == s.Guilds["900"] && Favorites.PinnedServer(s, "900") == null, "a server isn't a chat");
            }
            finally { Favorites.SetServerPinned(s, "900", false); }
            Assert(!Favorites.IsServerPinned(s, "900"), "unpinned again");
            var row = ModernModel.UnreadRow(s, "911", 2, null);
            Assert(row.Str("title").StartsWith("#general") && row.Str("kind") == "2 mentions" && row.Bool("canOpen"), "an unread row");
            return sent.Length + " chars";
        }

        static string ModernMessageTest()
        {
            var s = FakeSession();
            Func<JObj, JObj> sent = x => Json.ParseObj(Json.Write(ModernModel.Message(s, x)));   // as the page reads it
            var m = sent(Json.O("id", "1300000000000000003", "channel_id", "911", "type", 0L,
                "content", "<img src=x onerror=alert(1)> **hi** <@100> <#912> ||x|| [y](javascript:alert(1))", "mentions", new List<object> { Json.O("id", "100") },
                "author", Json.O("id", "200", "username", "alyssa"),
                "attachments", new List<object> { Json.O("id", "1", "filename", "SPOILER_a.png", "content_type", "image/png", "url", "https://cdn.discordapp.com/a.png", "proxy_url", "https://media.discordapp.net/a.png", "size", 1000L, "width", 4000L, "height", 1000L) },
                "embeds", new List<object> { Json.O("type", "rich", "title", "T", "url", "javascript:alert(2)", "description", "<script>alert(3)</script>") }));
            string html = m.Str("html"), all = Json.Write(m);
            Assert(html.IndexOf("<img src=x") < 0 && html.IndexOf("&lt;img") >= 0, "tags are escaped: " + html);
            Assert(html.IndexOf("href=\"javascript", StringComparison.OrdinalIgnoreCase) < 0, "no script links: " + html);
            Assert(html.IndexOf("app://profile/100") >= 0 && html.IndexOf("app://channel/912") >= 0, "mentions open in the app: " + html);
            Assert(m.Bool("ping") && !m.Bool("mine") && !m.Bool("canDelete"), "it pings me, and isn't mine");
            var f = m.Objs("files").First();
            Assert(f.Str("kind") == "image" && f.Bool("spoiler") && f.Long("w") > 0 && f.Long("w") < 1000, "picture fitted and hidden");
            Assert(f.Str("big").EndsWith("width=2048&height=512"), "the viewer gets the whole picture, not a square cut from it: " + f.Str("big"));
            var e = m.Objs("embeds").First();
            Assert(e.Str("url") == null && e.Str("html").IndexOf("<script") < 0, "previews are safe: " + Json.Write(e));
            s.Inject("RELATIONSHIP_ADD", Json.O("id", "207", "type", 2L, "user", Json.O("id", "207", "username", "zedd")));
            var b = sent(Json.O("id", "1300000000000000004", "channel_id", "501", "type", 0L, "content", "ok", "author", Json.O("id", "200", "username", "alyssa"),
                "referenced_message", Json.O("id", "5", "content", "rude words", "author", Json.O("id", "207", "username", "zedd"))));
            Assert(Json.Write(b).IndexOf("rude words") < 0, "a reply doesn't quote someone you blocked");
            return all.Length + " chars";
        }

        static string ModernPageTest()
        {
            string index;
            using (var r = new StreamReader(ModernForm.PageFile("index.html"))) index = r.ReadToEnd();
            int n = 0;
            foreach (System.Text.RegularExpressions.Match m in System.Text.RegularExpressions.Regex.Matches(index, "(?:src|href)=\"([^\"]+)\""))
            {
                using (var f = ModernForm.PageFile(m.Groups[1].Value)) Assert(f != null && f.Length > 100, m.Groups[1].Value + " is missing");
                n++;
            }
            Assert(n >= 6, "index.html names " + n + " files");
            Assert(ModernForm.PageFile("dev.html") == null && ModernForm.PageFile("dev-mock.js") == null, "the made-up data stays out of the app");
            return n + " files";
        }

        // Waits until the page says yes, so a slow start isn't a failure.
        static void PageWait(ModernForm w, string js, string what)
        {
            string got = "";
            for (int i = 0; i < 60; i++)
            {
                var t = w.ScriptForTest(js);
                while (!t.IsCompleted) Pump(20);
                got = t.Result;
                if (got == "true") return;
                Pump(200);
            }
            throw new Exception("modern layout: " + what + " (" + got + ")");
        }

        // Requests on top, servers opening on their own channel, the side panel, and dragging accounts.
        static void ModernPanels(AppContext app, ModernForm w, Session s)
        {
            Action<string> run = js => { var t = w.ScriptForTest(js); while (!t.IsCompleted) Pump(20); };
            // A second account, whose Discord answers.
            var d = new PretendApi { Answer = (what, body, r) => what.Contains("/profile?") ? FakeProfile() : what.Contains("/mentions?") || what.Contains("/messages?") ? Json.O("list", new List<object>()) : new JObj() };
            var s2 = With(d, () => FakeSession("OTg3NjU0MzIx.fake.token"));
            var second = new BuddyListForm(s2, app);
            app.Windows.Add(second);
            w.Attach(second);
            string k1 = s.TokenKey, k2 = s2.TokenKey;
            Settings.Set("Modern.Channels." + k2, "");   // an earlier run's
            run("inbox && inbox.layer.close()");
            PageWait(w, "S.accounts.get('" + k2 + "') && S.accounts.get('" + k2 + "').ready", "the second account");
            run("switchTo('" + k2 + "')");
            foreach (var tab in new[] { "All", "Friends" })
            {
                run("S.settings.tab = '" + tab + "'; drawSide()");
                PageWait(w, "listBox.children[0].textContent.startsWith('Friend requests') && listBox.children[1].textContent.includes('Accept')", "friend requests first in " + tab);
            }
            run("S.settings.tab = 'All'; drawSide()");
            w.OpenChat(s2, "500");
            PageWait(w, "CV && CV.c && CV.id === '500'", "a chat before the server");
            run("openServer(acc(), '900')");
            PageWait(w, "CV && CV.c && CV.id === '911'", "a server opens on its first channel");
            run("openChat(S.cur, '912')");
            PageWait(w, "CV && CV.c && CV.id === '912'", "another channel");
            run("openPerson(acc(), '200')");
            PageWait(w, "CV && CV.c && CV.id === '500'", "back to the chat");
            run("openServer(acc(), '900')");
            PageWait(w, "CV && CV.c && CV.id === '912'", "a server opens on the channel you left");
            run("showPerson(acc(), '200')");
            PageWait(w, "$('.about', info) && $('.about', info).textContent.includes('Duelist main') && info.textContent.includes('1 mutual server')", "the full profile in the panel");
            run("openInbox('mentions')");
            PageWait(w, "inbox && inbox.body.textContent.includes('No mentions')", "mentions load");
            run("inbox.layer.close()");
            Assert(!d.Asked.Any(x => System.Text.RegularExpressions.Regex.IsMatch(x, "=(&|$)")), "nothing empty is sent: " + string.Join(" | ", d.Asked));
            // At every width the panel takes its own room: the chat and it never overlap or leave the window.
            foreach (int width in new[] { 1500, 1190, 1035, 950, 900, 780, 700, 440 })
            {
                w.Size = Dpi.S(width, 700);
                PageWait(w, "(() => { const i = info.getBoundingClientRect(), m = $('#main').getBoundingClientRect(); return i.width >= 200 && i.right <= innerWidth + 1 && (m.width === 0 || m.right <= i.left + 1 && m.width >= 300) && document.documentElement.scrollWidth <= innerWidth; })()", "the panel beside the chat at " + width);
            }
            w.Size = Dpi.S(1120, 760);
            // Drag the second account above the first.
            Assert(app.Windows.Count >= 2 && app.Windows.IndexOf(second) > 0, "the second account starts below");
            run("(() => { const b = [...document.querySelectorAll('#rail [data-key]')], from = middle(b[1]), to = b[0].getBoundingClientRect().top + 2, f = (t, y, e) => e.dispatchEvent(new PointerEvent(t, { bubbles: true, clientX: 30, clientY: y })); f('pointerdown', from, b[1]); f('pointermove', from - 10, window); f('pointermove', to, window); f('pointerup', to, window); })()");
            PageWait(w, "S.order.join() === '" + k2 + "," + k1 + "' && $('#rail [data-key]').dataset.key === '" + k2 + "'", "the accounts swap");
            for (int i = 0; i < 50 && app.Windows.IndexOf(second) != 0; i++) Pump(50);
            Assert(app.Windows.IndexOf(second) == 0, "and Buzzcord keeps the order");
            // The account on screen gives way too: the other one goes above it, and it goes below the other.
            string drag = "((i, j) => { const b = [...document.querySelectorAll('#rail [data-key]')], r = b[j].getBoundingClientRect(), from = middle(b[i]), to = j > i ? r.bottom - 2 : r.top + 2, f = (t, y, e) => e.dispatchEvent(new PointerEvent(t, { bubbles: true, clientX: 30, clientY: y })); f('pointerdown', from, b[i]); f('pointermove', (from + to) / 2, window); f('pointermove', to, window); f('pointerup', to, window); })";
            PageWait(w, "S.cur === '" + k2 + "'", "the second account on screen");
            run(drag + "(1, 0)");
            for (int i = 0; i < 50 && app.Windows.IndexOf(second) == 0; i++) Pump(50);
            Assert(app.Windows.IndexOf(second) == 1, "another account can go above the one on screen");
            PageWait(w, "S.order.join() === '" + k1 + "," + k2 + "' && $('#rail [data-key]').dataset.key === '" + k1 + "'", "and the page shows it");
            run("switchTo('" + k1 + "')");
            run(drag + "(0, 1)");
            for (int i = 0; i < 50 && app.Windows.IndexOf(second) != 0; i++) Pump(50);
            Assert(app.Windows.IndexOf(second) == 0, "the one on screen can go below another");
            // Hide it from its right-click menu, and reveal it from the one on the +.
            run("switchTo('" + k2 + "'); $('#rail [data-key=\"" + k2 + "\"]').dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, clientX: 40, clientY: 60 }))");
            run("[...document.querySelectorAll('.menu .mi')].find(b => b.textContent.startsWith('Hide this account')).click()");
            PageWait(w, "$('.row-end .primary') && $('.row-end .primary').textContent === 'Hide'", "it asks first");
            run("$('.row-end .primary').click()");
            PageWait(w, "!document.querySelector('[data-key=\"" + k2 + "\"]') && !S.accounts.has('" + k2 + "') && S.cur === '" + k1 + "' && !CV", "the hidden account leaves the page");
            Assert(HiddenAccounts.Is(s2) && !second.Visible, "hidden");
            w.OpenChat(s, "500");
            run("host('" + "unread').then(r => window.T9 = r.every(u => u.key !== '" + k2 + "'))");
            PageWait(w, "window.T9 === true", "nothing of it in Unread");
            run("$('#rail .add').dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, clientX: 40, clientY: 200 }))");
            PageWait(w, "document.querySelectorAll('.menu .mi').length === 1 && $('.menu .mi').textContent === 'Reveal Accounts'", "Reveal Accounts on the +");
            run("$('.menu .mi').click()");
            PageWait(w, "S.accounts.get('" + k2 + "') && S.accounts.get('" + k2 + "').ready && S.order.join() === '" + k2 + "," + k1 + "'", "it's back in its place");
            Assert(!HiddenAccounts.Is(s2), "revealed");
            // The unfriend log in Settings.
            UnfriendLog.Add(s, "201", "Ben", "ben", new DateTime(2026, 12, 20, 10, 40, 0), new DateTime(2026, 12, 20, 1, 2, 0));
            UnfriendLog.Add(s, "206", "Lyne", "lyne", new DateTime(2026, 12, 28, 21, 14, 0), null);
            // Whole chats being downloaded, under the list.
            ChatDownloads.All.Add(new ChatDownload(s2, s2.FindChannel("500")) { State = "messages", Messages = 23400, Files = 1412, Reached = "Mar 4, 2024" });
            ChatDownloads.All.Add(new ChatDownload(s2, s2.FindChannel("501")) { State = "done", Messages = 812, Files = 37, Missing = 1 });
            ChatDownloads.Tell();
            PageWait(w, "document.querySelectorAll('.download').length === 2 && $('.downloads').textContent.includes('23,400 messages, 1,412 files, back to Mar 4, 2024')", "downloads under the list");
            run("downloadDialog(S.accounts.get('" + k2 + "'), S.accounts.get('" + k2 + "').chats.find(c => c.id === '501'))");
            PageWait(w, "$('.dialog') && $('.dialog').textContent.includes('back to the first one')", "the question before a download");
            Pump(300);
            Capture(w, Path.Combine(ShotDir, "modern-downloads.png"));
            run("$('.dialog header button').click()");
            ChatDownloadsForm.Open();
            Pump(300);
            foreach (Form f in Application.OpenForms) if (f is ChatDownloadsForm) { Capture(f, Path.Combine(ShotDir, "chat-downloads.png")); f.Close(); break; }
            ChatDownloads.All.Clear();
            ChatDownloads.Tell();
            PageWait(w, "$('.downloads').hidden", "no downloads left");
            run("settingsDialog('Unfriends')");
            PageWait(w, "$('.setpage').textContent.includes('Lyne') && $('.setpage').textContent.includes('Between Dec 20, 2026')", "the unfriend log");
            Pump(400);
            Capture(w, Path.Combine(ShotDir, "modern-unfriends.png"));
            run("settingsOpen.close()");
            w.Detach(second);
            app.Windows.Remove(second);
            second.Exiting = true;
            second.Close();
        }

        // In the modern layout every dialog is part of the page, and what stays a window of its own matches it.
        static void ModernDialogs(AppContext app, ModernForm w, Session s, string dir)
        {
            Action<string> run = js => { var t = w.ScriptForTest(js); while (!t.IsCompleted) Pump(20); };
            int open = Application.OpenForms.Count;
            int sensitivity = VoiceManager.Sensitivity;
            bool ptt = VoiceManager.PushToTalk;
            run("settingsDialog('General')");
            PageWait(w, "$('.setpage input[type=range]') && $('.setpage').textContent.includes('Sensitivity')", "Audio in General");
            Pump(400);
            Capture(w, Path.Combine(dir, "modern-audio.png"));
            run("host('setAudio', 'sensitivity', '-37').then(a => window.T1 = a)");
            PageWait(w, "window.T1 && T1.sensitivity === -37", "audio settings come back");
            Assert(VoiceManager.Sensitivity == -37, "audio settings are kept");
            run("[...document.querySelectorAll('.seg button')].find(b => b.textContent === 'Push to talk').click()");
            for (int i = 0; i < 50 && !VoiceManager.PushToTalk; i++) Pump(50);
            Assert(VoiceManager.PushToTalk, "push to talk from the page");
            Settings.SetInt("VoiceSensitivity", sensitivity);
            Settings.SetBool("VoicePushToTalk", ptt);
            Settings.Set("HiddenGames", "40:VALORANT|41:Sun%20Haven");
            run("settingsOpen.close(); hiddenGamesDialog()");
            PageWait(w, "$('.layer') && $('.layer').querySelectorAll('.games .row').length === 2", "the hidden games");
            Pump(300);
            Capture(w, Path.Combine(dir, "modern-hidden-games.png"));
            run("$('.layer .games .btn').click()");
            PageWait(w, "$('.layer').querySelectorAll('.games .row').length === 1", "a game shared again");
            Assert(HiddenGames.All().Count == 1 && HiddenGames.All()[0].Name == "VALORANT", "sharing again is kept");
            using (var f = new HiddenGamesForm { StartPosition = FormStartPosition.Manual, Location = new Point(60, 60) }) { f.Show(); Pump(400); Capture(f, Path.Combine(dir, "hidden-games.png")); }
            Settings.Set("HiddenGames", "");
            run("$('.layer').close(); donateDialog()");
            PageWait(w, "document.querySelectorAll('.choices .btn').length === 3", "donating");
            run("document.querySelectorAll('.choices .btn')[1].click()");
            PageWait(w, "[...document.querySelectorAll('.layer img')].some(i => i.naturalWidth > 100)", "the GCash code");
            Pump(300);
            Capture(w, Path.Combine(dir, "modern-donate.png"));
            run("$('.layer').close(); host('setOrder', 'Servers').then(() => window.T2 = 1)");
            PageWait(w, "window.T2 === 1", "arranging groups");
            Assert(Settings.Get("GroupOrder", "") == "Servers", "the order of groups is kept");
            run("host('setOrder').then(() => window.T2 = 2)");
            PageWait(w, "window.T2 === 2 && !$('.layer')", "the default order");
            Assert(string.Join(",", GroupOrder.Current) == string.Join(",", GroupOrder.Default), "the default order of groups");
            // A question gets its answer, from the button or from closing it.
            foreach (bool yes in new[] { true, false })
            {
                var asked = AppContext.Ask(null, "Update ready", "Restart now?", "Restart now", "Later");
                PageWait(w, "$('.layer') && $('.layer').textContent.includes('Restart now?')", "a question in the page");
                run(yes ? "$('.layer .primary').click()" : "$('.layer').close()");
                for (int i = 0; i < 50 && !asked.IsCompleted; i++) Pump(50);
                Assert(asked.IsCompleted && asked.Result == yes, "the answer " + yes);
            }
            Assert(Application.OpenForms.Count == open, "nothing of this opened a window");
            Action<string, Func<Form, bool>> shot = (name, which) =>
            {
                foreach (Form f in Application.OpenForms) if (which(f)) { Capture(f, Path.Combine(dir, name)); f.Close(); return; }
                Assert(false, name + ": the window didn't open");
            };
            foreach (bool dark in new[] { false, true })
            {
                Theme.ForceForTest(dark);
                string end = dark ? "-dark.png" : ".png";
                IncomingCallForm.Open(app.Windows[0], s, "500", false);
                QuickReplyForm.Show(app.Windows[0], "Alyssa", "are you on later? we're 2 games from Immortal", "500", "1300000000000000002", null);
                Pump(900);
                shot("modern-incoming-call" + end, f => f is IncomingCallForm);
                shot("modern-quick-reply" + end, f => f is QuickReplyForm);
            }
            var captcha = new CaptchaForm(Json.O("captcha_sitekey", "a9b5fb07-92ff-493f-86fe-352a2803b3df", "captcha_service", "hcaptcha")) { StartPosition = FormStartPosition.Manual, Location = new Point(100, 60) };
            captcha.Show();
            for (int i = 0; i < 15 && !captcha.Result.IsCompleted; i++) Pump(200);
            if (!captcha.Result.IsCompleted) { Capture(captcha, Path.Combine(dir, "modern-captcha-dark.png")); captcha.Close(); }
            Theme.ForceForTest(false);
        }

        // The same accounts in the modern window, then back.
        static void RenderModern(AppContext app, Session s, string dir)
        {
            app.SetLayout(true);
            var w = app.Modern;
            w.WindowState = FormWindowState.Normal;
            w.Location = new Point(60, 40);
            w.Size = Dpi.S(1120, 760);
            PageWait(w, "typeof acc === 'function' && !!acc() && acc().ready && document.querySelectorAll('#side .row').length > 5", "the list");
            Pump(600);
            Capture(w, Path.Combine(dir, "modern.png"));
            w.OpenChat(s, "500");
            PageWait(w, "!!CV && !!CV.c && CV.id === '500' && !CV.busy", "opening a chat");
            string[] lines = { "hey are you on later?", "yeah after dinner **for sure** 😎", "bring the duo, we're 2 games from Immortal 🔥🔥", "check this clip https://example.com/clip", "> that ace was insane\nI know right `ez`" };
            Func<string, List<JObj>> talk = ch =>
            {
                var l = new List<JObj>();
                for (int i = 0; i < lines.Length; i++)
                    l.Add(Json.O("id", (1300000000000000000L + (long)i * 50000000000L).ToString(), "channel_id", ch, "type", 0L, "content", lines[i], "author", i % 2 == 0 ? Json.O("id", "200", "username", "alyssa") : Json.O("id", "100", "username", "marc")));
                return l;
            };
            w.InjectHistoryForTest(talk("500"));
            PageWait(w, "document.querySelectorAll('.msg').length === 5 && document.querySelectorAll('.msg.out').length === 2", "messages, mine on the right");
            // One arriving live, the way Discord sends it.
            s.Inject("MESSAGE_CREATE", Json.O("id", "1300000300000000000", "channel_id", "500", "type", 0L, "content", "you there?", "author", Json.O("id", "200", "username", "alyssa")));
            PageWait(w, "document.querySelectorAll('.msg').length === 6", "a new message");
            s.Inject("MESSAGE_DELETE", Json.O("id", "1300000300000000000", "channel_id", "500"));
            PageWait(w, "document.querySelectorAll('.msg').length === 5", "a deleted message");
            Pump(500);
            Capture(w, Path.Combine(dir, "modern-chat.png"));
            Theme.ForceForTest(true);
            PageWait(w, "document.documentElement.dataset.theme === 'dark'", "dark");
            var ignored = w.ScriptForTest("openServer(acc(), '900')");
            w.OpenChat(s, "911");
            PageWait(w, "!!CV && !!CV.c && CV.id === '911' && !CV.busy && document.querySelectorAll('.chrow').length >= 3", "a server's channels");
            w.InjectHistoryForTest(talk("911"));
            Pump(800);
            Capture(w, Path.Combine(dir, "modern-server-dark.png"));
            s.Mentions["912"] = 2;
            UnreadForm.Open(app);
            PageWait(w, "document.querySelectorAll('.inrow').length > 0", "unread messages inside the window");
            Pump(500);
            Capture(w, Path.Combine(dir, "modern-unread-dark.png"));
            app.Windows[0].ShowAlerts();
            PageWait(w, "inbox && inbox.tab === 'mentions'", "mentions inside the window");
            Theme.ForceForTest(false);
            PageWait(w, "document.documentElement.dataset.theme === 'light'", "light again");
            foreach (var look in new[] { new[] { false, false }, new[] { false, true }, new[] { true, false }, new[] { true, true } })
                using (var b = Icons.AppBitmap(128, look[0], look[1])) b.Save(Path.Combine(dir, "icon-" + (look[0] ? "modern" : "classic") + (look[1] ? "-dark" : "") + ".png"));
            ModernPanels(app, w, s);
            ModernDialogs(app, w, s, dir);
            // Back to classic from the page's own button, which closes the page that asked.
            ignored = w.ScriptForTest("host('do', 'classic')");
            for (int i = 0; i < 50 && app.Modern != null; i++) Pump(100);
            Assert(app.Modern == null && w.IsDisposed && !ModernForm.Chosen, "back to the classic layout");
            Assert(app.Windows[0].Visible, "the buddy list is back");
        }

        static string ShotDir;

        static string RenderUi(string dir)
        {
            Directory.CreateDirectory(dir);
            ShotDir = dir;
            Application.EnableVisualStyles();
            if (SynchronizationContext.Current == null) SynchronizationContext.SetSynchronizationContext(new WindowsFormsSynchronizationContext());
            PresenceManager.Instance = new PresenceManager();
            // The made-up accounts and games get drawn pictures, so the screenshots (also used on the
            // website) show no Discord or game artwork.
            ImageCache.Override = FakeArt;
            var s = FakeSession();
            var app = new AppContext(true, true);
            Theme.Init();
            Theme.ForceForTest(false);
            Settings.SetBool("Sounds", false);
            Favorites.SetPinned(s, "911", true);
            Favorites.SetFollowed(s, "911", true);
            Settings.Set("Collapsed." + s.TokenKey, "Offline|guilds|open:900");   // show the server's channels, voice included
            var list = new BuddyListForm(s, app) { StartPosition = FormStartPosition.Manual, Location = new Point(40, 40), Size = Dpi.S(280, 620) };
            list.Show();
            Pump(2500);
            Capture(list, Path.Combine(dir, "buddylist.png"));

            // In a voice channel: the voice bar, and the lounge lit up with Alyssa talking.
            var call = new VoiceCall(s, s.Guilds["900"].Channels["914"]);
            call.FakeForTest("200");
            s.Inject("VOICE_STATE_UPDATE", Json.O("user_id", "100", "channel_id", "914", "guild_id", "900", "session_id", "me"));
            VoiceManager.SetForTest(call);
            Pump(1500);
            Capture(list, Path.Combine(dir, "buddylist-voice.png"));
            list.Height = Dpi.S(980);   // tall enough to show the server's channels, voice included
            Pump(800);
            Capture(list, Path.Combine(dir, "buddylist-servers.png"));
            // The server pinned to Favorites and opened there; in Servers it stays as it was.
            Favorites.SetServerPinned(s, "900", true);
            Settings.Set("Collapsed." + s.TokenKey, "Offline|guilds|openfavg900");
            var favorite = new BuddyListForm(s, app) { StartPosition = FormStartPosition.Manual, Location = new Point(360, 40), Size = Dpi.S(280, 980) };
            favorite.Show();
            Pump(1200);
            Capture(favorite, Path.Combine(dir, "buddylist-favorite-server.png"));
            favorite.Exiting = true;
            favorite.Close();
            Favorites.SetServerPinned(s, "900", false);
            Settings.Set("Collapsed." + s.TokenKey, "Offline|guilds|open:900");
            list.Height = Dpi.S(620);
            IncomingCallForm.Open(list, s, "500", false);
            Pump(1200);
            foreach (Form f in Application.OpenForms) if (f is IncomingCallForm) { Capture(f, Path.Combine(dir, "incoming-call.png")); f.Close(); break; }
            var voiceSettings = new VoiceSettingsForm { StartPosition = FormStartPosition.Manual, Location = new Point(360, 40) };
            voiceSettings.Show();
            Pump(800);
            Capture(voiceSettings, Path.Combine(dir, "voice-settings.png"));
            voiceSettings.Close();
            Notifier.Alert(list, AlertKind.Mention, "Alyssa in #general (PH Gamers)", "@Marc are you on tonight?", "911", null, false);
            Notifier.Alert(list, AlertKind.SignIn, "Ben is online", "Ben just signed in.", null, "201", false);
            Notifier.Alert(list, AlertKind.FriendRequest, "Friend request", "Kawakaze wants to be your friend.", null, "205", false);

            var chat = new ChatForm(s, s.PrivateChannels["500"], false) { StartPosition = FormStartPosition.Manual, Location = new Point(340, 40) };
            chat.Show();
            Pump(1500);
            long t0 = 1300000000000000000L;
            string[] lines = {
                "hey are you on later?",
                "yeah after dinner **for sure** 😎",
                "bring the duo, we're 2 games from Immortal 🔥🔥",
                "check this clip https://example.com/clip",
                "> that ace was insane\nI know right `ez`" };
            for (int i = 0; i < lines.Length; i++)
            {
                string author = i % 2 == 0 ? "200" : "100";
                var m = Json.O("id", (t0 + (long)i * 50000000000L).ToString(), "channel_id", "500", "type", 0L, "content", lines[i],
                    "author", Json.O("id", author, "username", author == "100" ? "marc" : "alyssa"));
                chat.Add(m);
            }
            Pump(2500);
            Capture(chat, Path.Combine(dir, "chat.png"));
            // A server channel with its member list, and a group chat.
            var server = new ChatForm(s, s.Guilds["900"].Channels["911"], false) { StartPosition = FormStartPosition.Manual, Location = new Point(300, 60) };
            server.Show();
            Pump(400);
            InjectMemberList(s);
            Pump(1500);
            Capture(server, Path.Combine(dir, "chat-server.png"));
            // Someone you blocked is in the group: their message is folded, and a reply doesn't quote it.
            s.Inject("RELATIONSHIP_ADD", Json.O("id", "207", "type", 2L, "user", Json.O("id", "207", "username", "zedd", "global_name", "Zed")));
            var groupChat = new ChatForm(s, s.PrivateChannels["501"], false) { StartPosition = FormStartPosition.Manual, Location = new Point(320, 80) };
            groupChat.Show();
            Pump(1500);
            const string blockedId = "1300000000000000100";
            groupChat.Add(Json.O("id", blockedId, "channel_id", "501", "type", 0L, "content", "you're all trash at this game", "author", Json.O("id", "207", "username", "zedd")));
            groupChat.Add(Json.O("id", "1300000000000000200", "channel_id", "501", "type", 0L, "content", "ignore him lol", "author", Json.O("id", "200", "username", "alyssa"),
                "referenced_message", Json.O("id", blockedId, "content", "you're all trash at this game", "author", Json.O("id", "207"))));
            Pump(800);
            Capture(groupChat, Path.Combine(dir, "chat-group.png"));
            groupChat.Close();
            BlockedForm.Open(s);
            Pump(1500);
            foreach (Form f in Application.OpenForms) if (f is BlockedForm) { Capture(f, Path.Combine(dir, "blocked.png")); f.Close(); break; }

            var alerts = new AlertsForm(s, list) { StartPosition = FormStartPosition.Manual, Location = new Point(360, 80) };
            alerts.Show();
            Pump(2500);
            Capture(alerts, Path.Combine(dir, "alerts.png"));
            Theme.ForceForTest(true);
            Pump(1500);
            Capture(list, Path.Combine(dir, "buddylist-dark.png"));
            VoiceManager.SetForTest(null);
            Capture(chat, Path.Combine(dir, "chat-dark.png"));
            Capture(alerts, Path.Combine(dir, "alerts-dark.png"));
            Capture(server, Path.Combine(dir, "chat-server-dark.png"));
            server.Close();
            alerts.Close();
            Theme.ForceForTest(false);
            RenderMentions(s, list, dir);
            for (int i = 0; i < 6; i++) { chat.Size = new Size(chat.Width + 40, chat.Height + 30); Pump(120); }
            Pump(800);
            Capture(chat, Path.Combine(dir, "chat-resized.png"));
            RenderAttachments(chat, dir);

            ProfileForm.Open(s, "200", null);
            Pump(3000);
            foreach (Form f in Application.OpenForms) if (f is ProfileForm) { f.Location = new Point(700, 40); Pump(800); Capture(f, Path.Combine(dir, "profile.png")); f.Close(); break; }

            // Discord's public hCaptcha site key: checks the widget really loads in the window.
            var captcha = new CaptchaForm(Json.O("captcha_sitekey", "a9b5fb07-92ff-493f-86fe-352a2803b3df", "captcha_service", "hcaptcha"))
                { StartPosition = FormStartPosition.Manual, Location = new Point(100, 60) };
            captcha.Show();
            // hCaptcha may hand out a key without a puzzle (the window then closes by itself);
            // otherwise it shows the checkbox. Either proves the widget runs on the discord.com page.
            for (int i = 0; i < 60 && !captcha.Result.IsCompleted; i++) Pump(200);
            string captchaOutcome;
            if (captcha.Result.IsCompleted)
            {
                string key = captcha.Result.Result;
                Assert(key != null && key.StartsWith("P1_"), "captcha closed without a key");
                captchaOutcome = "hCaptcha issued a key without a puzzle";
            }
            else
            {
                Capture(captcha, Path.Combine(dir, "captcha.png"));
                captcha.Close();
                captchaOutcome = "hCaptcha widget shown (captcha.png)";
            }

            var login = new LoginForm { StartPosition = FormStartPosition.Manual, Location = new Point(980, 40) };
            login.Show();
            Pump(4000);
            Capture(login, Path.Combine(dir, "login.png"));
            login.Close();
            var notice = new NoticeForm { StartPosition = FormStartPosition.Manual, Location = new Point(980, 40) };
            notice.Show();
            Pump(500);
            Capture(notice, Path.Combine(dir, "notice.png"));
            notice.Close();
            var picker = new EmojiPicker(null, false, it => { });
            picker.Show(new Point(980, 60));
            Pump(600);
            Capture(picker, Path.Combine(dir, "emoji-picker.png"));
            picker.Close();
            var donate = new DonateForm { StartPosition = FormStartPosition.Manual, Location = new Point(980, 40) };
            donate.Show();
            Pump(300);
            Capture(donate, Path.Combine(dir, "donate.png"));
            foreach (Control c in donate.Controls) if (c is Button && c.Text.StartsWith("GCash")) ((Button)c).PerformClick();
            Pump(500);
            Capture(donate, Path.Combine(dir, "donate-gcash.png"));
            donate.Close();

            UnfriendLog.Add(s, "201", "Ben", "ben", new DateTime(2026, 12, 20, 10, 40, 0), new DateTime(2026, 12, 20, 1, 2, 0));
            UnfriendLogForm.Open();
            Pump(300);
            foreach (Form f in Application.OpenForms) if (f is UnfriendLogForm) { Capture(f, Path.Combine(dir, "unfriend-log.png")); f.Close(); break; }

            // Auto-Away under your name, the quick-reply alert and the Unread Messages window.
            app.Windows.Add(list);
            s.SetAutoAway(true);
            list.Invalidate(true);
            Pump(500);
            Capture(list, Path.Combine(dir, "buddylist-away.png"));
            s.SetAutoAway(false);
            QuickReplyForm.Show(list, "Alyssa", "are you on later? we're 2 games from Immortal", "500", "1300000000000000002", null);
            Pump(800);
            foreach (Form f in Application.OpenForms) if (f is QuickReplyForm) { Capture(f, Path.Combine(dir, "quick-reply.png")); f.Close(); break; }
            s.PrivateChannels["500"].LastMessageId = SnowflakeDaysAgo(0.01);
            s.ReadStates["500"] = SnowflakeDaysAgo(0.5);
            s.Mentions["911"] = 2;
            s.Mentions["123456789012345678"] = 1;   // a thread Buzzcord hasn't loaded
            Favorites.SetFollowed(s, "911", true);   // any change redraws the list
            Pump(800);
            Capture(list, Path.Combine(dir, "buddylist-unread.png"));
            Theme.ForceForTest(true);
            Pump(600);
            Capture(list, Path.Combine(dir, "buddylist-unread-dark.png"));
            Theme.ForceForTest(false);
            Pump(300);
            UnreadForm.Open(app);
            Pump(3000);
            foreach (Form f in Application.OpenForms) if (f is UnreadForm) { Capture(f, Path.Combine(dir, "unread.png")); f.Close(); break; }
            // "typing..." under a friend who's typing to you in a DM.
            s.Inject("TYPING_START", Json.O("channel_id", "500", "user_id", s.PrivateChannels["500"].RecipientIds[0]));
            Pump(600);
            Capture(list, Path.Combine(dir, "buddylist-typing.png"));
            // Ctrl+K: recent chats, then a search.
            QuickSwitchForm.KeepOpenForTest = true;
            QuickSwitchForm.Open(app, list);
            Pump(800);
            foreach (Form f in Application.OpenForms)
                if (f is QuickSwitchForm)
                {
                    Capture(f, Path.Combine(dir, "quick-switch.png"));
                    ((QuickSwitchForm)f).SearchForTest("g");
                    Pump(500);
                    Capture(f, Path.Combine(dir, "quick-switch-search.png"));
                    f.Close();
                    break;
                }
            RenderModern(app, s, dir);
            captchaOutcome += "; video call: " + RenderCall(dir) + "; real capture: " + RenderRealShare() + ", " + RenderAfterShare();
            app.Windows.Remove(list);
            chat.Close();
            list.Exiting = true;
            list.Close();
            app.Dispose();
            return "PNGs in " + dir + "; " + captchaOutcome;
        }
    }
}
