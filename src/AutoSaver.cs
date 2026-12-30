using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Net.Http;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace Buzzcord
{
    // Saves every file sent in DMs (and group chats) to Documents\Buzzcord Saved\<account>\<chat>.
    // An index of saved attachment ids makes it skip files it already has.
    public static class AutoSaver
    {
        static readonly string IndexPath = Path.Combine(Settings.Folder, "saved.idx");
        static readonly HashSet<string> saved = new HashSet<string>();
        static readonly BlockingCollection<Job> queue = new BlockingCollection<Job>();
        static bool started;

        class Job { public string Id, Url, Path; }

        public static bool SaveDms { get { return Settings.GetBool("AutoSaveDMs", true); } }
        public static bool SaveGroups { get { return Settings.GetBool("AutoSaveGroups", true); } }

        public static event Action<string> FileSaved; // path, on a worker thread

        static void EnsureStarted()
        {
            if (started) return;
            started = true;
            try
            {
                if (File.Exists(IndexPath))
                    foreach (var line in File.ReadAllLines(IndexPath)) if (line.Length > 0) saved.Add(line.Trim());
            }
            catch (Exception) { }
            var t = new Thread(Worker) { IsBackground = true, Name = "AutoSaver" };
            t.Start();
        }

        public static string FolderFor(Session s, Channel c)
        {
            string account = Clean(s.Me != null ? s.Me.Username : "account");
            string chat = Clean(c.IsDm ? s.ChannelTitle(c) : (s.ChannelTitle(c) + (c.IsGroup ? " (group)" : "")));
            return Path.Combine(Settings.SaveFolder, account, chat);
        }

        // Call for any message seen, live or from history. UI thread.
        public static void Consider(Session s, JObj m)
        {
            var atts = m.Arr("attachments");
            if (atts == null || atts.Count == 0) return;
            var c = s.FindChannel(m.Str("channel_id"));
            if (c == null || !(c.IsDm && SaveDms || c.IsGroup && SaveGroups)) return;
            EnsureStarted();
            string folder = FolderFor(s, c);
            foreach (var o in atts)
            {
                var a = o as JObj;
                if (a == null || a.Str("id") == null || a.Str("url") == null) continue;
                lock (saved) if (saved.Contains(a.Str("id"))) continue;
                queue.Add(new Job { Id = a.Str("id"), Url = a.Str("url"), Path = Path.Combine(folder, NameFor(m, a)) });
            }
        }

        // When it was sent, then its own name; a long one is cut without losing its extension.
        public static string NameFor(JObj m, JObj a)
        {
            string file = Clean((a.Str("filename") ?? "file"), 200);
            if (file.Length > 80)
            {
                int dot = file.LastIndexOf('.');
                string ext = dot > 0 && file.Length - dot <= 10 ? file.Substring(dot) : "";
                file = file.Substring(0, 80 - ext.Length) + ext;
            }
            return Snowflake.Time(m.Str("id")).ToString("yyyy-MM-dd HH.mm.ss") + " " + file;
        }

        // Files being written right now, by this or by a chat download, so neither does the other's.
        static readonly HashSet<string> busy = new HashSet<string>(), taken = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        // For Download whole chat: the name of this file in folder, downloading it if it isn't there.
        // used: whether a name belongs to another file of the chat.
        public static async Task<string> Fetch(HttpClient http, string id, string url, string folder, string name, long size, Func<string, bool> used, CancellationToken stop)
        {
            EnsureStarted();
            while (true)
            {
                lock (saved) if (busy.Add(id)) break;
                await Task.Delay(200, stop).ConfigureAwait(false);
            }
            string path = null;
            try
            {
                lock (saved) path = Free(Path.Combine(folder, name), p => size > 0 && new FileInfo(p).Length == size && !used(Path.GetFileName(p)));
                if (!File.Exists(path)) await Api.Download(http, url, path, stop).ConfigureAwait(false);
                Remember(id);
                return Path.GetFileName(path);
            }
            finally { Done(id, path); }
        }

        // The first of "name.ext", "name (2).ext" and so on that no file has, or that mine says is the
        // one meant. Kept for the caller until Done. Call with saved locked.
        static string Free(string wanted, Func<string, bool> mine)
        {
            string path = wanted;
            for (int n = 2; ; n++)
            {
                if (!taken.Contains(path) && (!File.Exists(path) || mine(path))) break;
                path = Path.Combine(Path.GetDirectoryName(wanted), Path.GetFileNameWithoutExtension(wanted) + " (" + n + ")" + Path.GetExtension(wanted));
            }
            taken.Add(path);
            return path;
        }

        static void Done(string id, string path) { lock (saved) { busy.Remove(id); if (path != null) taken.Remove(path); } }

        static void Remember(string id) { lock (saved) if (saved.Add(id)) File.AppendAllText(IndexPath, id + "\n"); }

        static void Worker()
        {
            foreach (var job in queue.GetConsumingEnumerable())
            {
                lock (saved) if (saved.Contains(job.Id) || !busy.Add(job.Id)) continue;
                string path = null;
                try
                {
                    Directory.CreateDirectory(Path.GetDirectoryName(job.Path));
                    lock (saved) path = Free(job.Path, p => false);
                    Api.Download(job.Url, path).Wait();
                    Remember(job.Id);
                    if (FileSaved != null) FileSaved(path);
                }
                catch (Exception ex) { Program.Log("autosave " + job.Url + ": " + (ex.InnerException ?? ex).Message); }
                finally { Done(job.Id, path); }
            }
        }

        public static string Clean(string name) { return Clean(name, 80); }

        static string Clean(string name, int max)
        {
            var sb = new StringBuilder();
            foreach (char ch in name ?? "")
                sb.Append(Array.IndexOf(Path.GetInvalidFileNameChars(), ch) >= 0 ? '_' : ch);
            string r = sb.ToString().Trim().TrimEnd('.');
            if (r.Length > max) r = r.Substring(0, max);
            return r.Length == 0 ? "_" : r;
        }
    }
}
