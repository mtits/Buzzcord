import AppKit
import CryptoKit
import Security
import SwiftUI
import UserNotifications

// Account tokens live in the login keychain (the Mac counterpart of DPAPI on Windows), as one
// item holding the list, so macOS asks at most once for access.
enum Accounts {
    private static let service = "Buzzcord"
    private static let account = "accounts"

    static func load() -> [String] {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
              let list = Json.parse(data) as? [String] else { return [] }
        return list
    }

    static var saving: (([String]) -> Void)?   // the tests' stand-in for the keychain

    static func save(_ tokens: [String]) {
        if let saving { saving(tokens); return }
        // The demo's accounts are made up, and the keychain is the real app's.
        guard !CommandLine.arguments.contains("--demo") else { return }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        let data = Json.data(tokens)
        if SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "Buzzcord accounts"
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}

// Pictures whose address contains their own hash (avatars, server icons, emoji, stickers, game
// art, Spotify art) are also kept on disk, so the buddy list fills in at start without the
// network. A saved copy can never go stale: a new picture has a new address. Attachments
// aren't kept. Least recently used files go once the folder passes 150 MB. Same rules as the
// Windows version's ImageCache.
enum DiskImageCache {
    static let maxBytes: Int64 = 150 << 20, trimTo: Int64 = 120 << 20

    static let folder: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Buzzcord/images", isDirectory: true)
    }()

    static func cacheable(_ url: String) -> Bool {
        guard let u = URL(string: url), u.scheme == "https", let host = u.host?.lowercased() else { return false }
        if host == "i.scdn.co" { return true }   // Spotify album art
        guard host == "cdn.discordapp.com" || host == "media.discordapp.net" else { return false }
        let path = u.path
        return ["/avatars/", "/icons/", "/emojis/", "/app-icons/", "/app-assets/", "/embed/avatars/", "/guilds/", "/banners/",
                "/avatar-decoration-presets/", "/stickers/"].contains { path.hasPrefix($0) }
    }

    static func path(_ url: String, in dir: URL = folder) -> URL {
        let digest = SHA256.hash(data: Data(url.utf8)).prefix(20).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(digest)
    }

    static func read(_ url: String, in dir: URL = folder) -> Data? {
        let p = path(url, in: dir)
        guard let data = try? Data(contentsOf: p), !data.isEmpty else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: p.path)   // recently used
        return data
    }

    static func write(_ url: String, _ data: Data, in dir: URL = folder) {
        guard !data.isEmpty else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: path(url, in: dir), options: .atomic)
    }

    // Deletes the least recently used files until the folder is under `trimTo`, when it's over `max`.
    @discardableResult
    static func trim(in dir: URL = folder, max: Int64 = maxBytes, to: Int64 = trimTo) -> Int {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return 0 }
        var entries: [(url: URL, size: Int64, used: Date)] = []
        var total: Int64 = 0
        for f in files {
            guard let v = try? f.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            let size = Int64(v.fileSize ?? 0)
            total += size
            entries.append((f, size, v.contentModificationDate ?? .distantPast))
        }
        guard total > max else { return 0 }
        var removed = 0
        for e in entries.sorted(by: { $0.used < $1.used }) where total > to {
            if (try? FileManager.default.removeItem(at: e.url)) != nil { total -= e.size; removed += 1 }
        }
        return removed
    }
}

// Avatars, server icons and emoji: in memory (a few MB at most), with DiskImageCache behind it.
@MainActor
final class ImageCache {
    static let shared = ImageCache()
    private let cache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.totalCostLimit = 40 << 20; return c }()
    private var inflight: [String: [(NSImage?) -> Void]] = [:]
    private var trimmed = false

    func cached(_ url: String) -> NSImage? { cache.object(forKey: url as NSString) }

    func preload(_ url: String, _ img: NSImage) { cache.setObject(img, forKey: url as NSString, cost: Int(img.size.width * img.size.height * 4)) }

    func load(_ url: String, _ done: @escaping (NSImage?) -> Void) {
        if let img = cached(url) { done(img); return }
        if inflight[url] != nil { inflight[url]!.append(done); return }
        inflight[url] = [done]
        if !trimmed {
            trimmed = true
            Task.detached(priority: .background) { DiskImageCache.trim() }
        }
        Task {
            var img: NSImage?
            let keep = DiskImageCache.cacheable(url)
            if keep, let data = await Task.detached(operation: { DiskImageCache.read(url) }).value { img = NSImage(data: data) }
            if img == nil, let u = URL(string: url), let (data, resp) = try? await Api.plain.data(from: u) {
                img = NSImage(data: data)
                if keep, img != nil, (resp as? HTTPURLResponse)?.statusCode == 200 {
                    Task.detached(priority: .utility) { DiskImageCache.write(url, data) }
                }
            }
            if let img { cache.setObject(img, forKey: url as NSString, cost: Int(img.size.width * img.size.height * 4)) }
            let waiting = inflight.removeValue(forKey: url) ?? []
            for w in waiting { w(img) }
        }
    }

    func get(_ url: String) async -> NSImage? {
        await withCheckedContinuation { c in load(url) { c.resume(returning: $0) } }
    }
}

struct RemoteImage: View {
    let url: String?
    var corner: CGFloat = 0
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else {
                Theme.panel
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: corner))
        .task(id: url) {
            guard let url else { image = nil; return }
            image = ImageCache.shared.cached(url)
            if image == nil { image = await ImageCache.shared.get(url) }
        }
    }
}

// The Yahoo-ish palette, in light and dark.
enum Theme {
    static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { ap in
            let v = ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        })
    }

    static let headerTop = dyn(0xFFF3B0, 0x3A3150)
    static let headerBottom = dyn(0xFFD94A, 0x2A2438)
    static let group = dyn(0xE6DEF5, 0x2C2640)
    static let groupText = dyn(0x3B2470, 0xD6C8F5)
    static let panel = dyn(0xF4F1FA, 0x1E1B26)
    static let window = dyn(0xFFFFFF, 0x17141F)
    static let accent = dyn(0x5B2C8F, 0xC4A8F0)
    static let accentLight = dyn(0xC9BFE2, 0x4D3F6B)
    static let sub = dyn(0x777777, 0x9A93AE)
    static let activity = dyn(0x2E8B2E, 0x7BD67B)
    static let selected = dyn(0xDCD0F5, 0x3B2F57)
    static let buzz = Color(red: 0.82, green: 0.2, blue: 0.2)
    static let hiddenGame = Color(red: 0xD0 / 255, green: 0x30 / 255, blue: 0x30 / 255)
    static let unread = Color(red: 0xE5 / 255, green: 0x48 / 255, blue: 0x4D / 255)
    static let overLimit = Color(red: 0.8, green: 0.15, blue: 0.15)

    static var header: LinearGradient { LinearGradient(colors: [headerTop, headerBottom], startPoint: .top, endPoint: .bottom) }

    static func statusLabel(_ s: String) -> String {
        switch s {
        case "online": return "Available"
        case "idle": return "Away"
        case "dnd": return "Busy"
        case "invisible": return "Invisible"
        default: return "Offline"
        }
    }
}

struct StatusIcon: View {
    let status: String
    var size: CGFloat = 16

    var body: some View {
        // Yahoo-style: a yellow smiley when available.
        let (fill, symbol): (Color, String) = switch status {
        case "online": (Color(red: 1, green: 0.83, blue: 0.15), "face.smiling")
        case "idle": (Color.orange, "moon.fill")
        case "dnd": (Color(red: 0.9, green: 0.2, blue: 0.2), "minus")
        default: (Color.gray.opacity(0.55), "face.smiling")
        }
        ZStack {
            Circle().fill(fill)
            Circle().stroke(Color.black.opacity(0.25), lineWidth: 0.5)
            Image(systemName: symbol)
                .font(.system(size: size * (symbol == "face.smiling" ? 0.95 : 0.55), weight: .bold))
                .foregroundStyle(status == "online" || status == "offline" ? Color.black.opacity(0.7) : Color.white)
        }
        .frame(width: size, height: size)
    }
}

// Pop-ups and sounds, and the Dock badge.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    var onClick: ((String, String, String) -> Void)?   // account token key, channel id, user id
    var onReply: ((String, String, String, String) -> Void)?   // account, channel, message id, text
    var onMarkRead: ((String, String) -> Void)?   // account, channel

    func setUp() {
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        c.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        // Message banners get Reply (type it right in the banner) and Mark as Read.
        let reply = UNTextInputNotificationAction(identifier: "reply", title: "Reply", options: [],
                                                  textInputButtonTitle: "Send", textInputPlaceholder: "Message")
        let read = UNNotificationAction(identifier: "read", title: "Mark as Read", options: [])
        c.setNotificationCategories([UNNotificationCategory(identifier: "message", actions: [reply, read], intentIdentifiers: [])])
    }

    // message: the message being alerted about; banners for messages can be answered in place.
    func alert(account: String, channel: String?, title: String, body: String, sound: String? = "Pop", message: String? = nil, user: String? = nil, banner: Bool = true) {
        if Notifier.paused { return }   // still in Mentions & Notifications; just no sound or banner
        if let sound, Prefs.bool("Sounds", true) { NSSound(named: NSSound.Name(sound))?.play() }
        guard banner, Prefs.bool("Banners", true) else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body.count > 240 ? String(body.prefix(240)) + "..." : body
        content.userInfo = ["account": account, "channel": channel ?? "", "message": message ?? "", "user": user ?? ""]
        if message != nil && channel != nil { content.categoryIdentifier = "message" }
        content.threadIdentifier = channel ?? account
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    // Options > Pause Alerts: no sounds, banners or pop-up IM windows until a time you pick.
    // Messages still arrive, count as unread and go into the alert history.
    static func pausedUntil(now: Date = Date()) -> Date? {
        let t = Prefs.d.double(forKey: "AlertsPausedUntil")
        return t > now.timeIntervalSince1970 ? Date(timeIntervalSince1970: t) : nil
    }

    static var paused: Bool { pausedUntil() != nil }

    private var resumeTimer: Timer?

    func pause(until: Date?) {
        Prefs.set("AlertsPausedUntil", until.map { $0.timeIntervalSince1970 as Any } ?? nil)
        scheduleResume()
        onPauseChanged?()
    }

    var onPauseChanged: (() -> Void)?

    // Redraws the "Alerts paused" line away when the pause runs out.
    func scheduleResume() {
        resumeTimer?.invalidate()
        guard let until = Notifier.pausedUntil() else { return }
        resumeTimer = Timer.scheduledTimer(withTimeInterval: until.timeIntervalSinceNow + 0.5, repeats: false) { _ in
            MainActor.assumeIsolated { Notifier.shared.onPauseChanged?() }
        }
    }

    // 8 in the morning: today's if it's still ahead, else tomorrow's.
    static func nextMorning(after now: Date = Date(), calendar: Calendar = .current) -> Date {
        calendar.nextDate(after: now, matching: DateComponents(hour: 8, minute: 0, second: 0), matchingPolicy: .nextTime) ?? now.addingTimeInterval(12 * 3600)
    }

    static func pauseLabel(_ until: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = calendar.isDate(until, inSameDayAs: now) ? "h:mm a" : "EEE h:mm a"
        return "Alerts paused until " + f.string(from: until)
    }

    static func play(_ name: String) {
        if paused { return }
        if Prefs.bool("Sounds", true) { NSSound(named: NSSound.Name(name))?.play() }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let account = info["account"] as? String ?? ""
        let channel = info["channel"] as? String ?? ""
        let message = info["message"] as? String ?? ""
        let user = info["user"] as? String ?? ""
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        Task { @MainActor in
            switch action {
            case "reply":
                if !text.isEmpty { Notifier.shared.onReply?(account, channel, message, text) }
            case "read":
                Notifier.shared.onMarkRead?(account, channel)
            case UNNotificationDismissActionIdentifier:
                break
            default:
                NSApp.activate(ignoringOtherApps: true)
                Notifier.shared.onClick?(account, channel, user)
            }
        }
        completionHandler()
    }
}

// A small text prompt (Add a Friend, custom status...).
@MainActor
func askText(title: String, message: String, initial: String = "", ok: String = "OK", window: NSWindow?) -> String? {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: ok)
    alert.addButton(withTitle: "Cancel")
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    field.stringValue = initial
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
}

@MainActor
func showError(_ text: String, title: String = "Buzzcord") {
    if let m = ModernWindowController.current, m.pageReady { Task { _ = await m.question(title, text, yes: "OK", no: nil) }; return }
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = text
    alert.runModal()
}

@MainActor
func confirm(_ text: String, ok: String, cancel: String = "Cancel") -> Bool {
    let alert = NSAlert()
    alert.messageText = text
    alert.addButton(withTitle: ok)
    alert.addButton(withTitle: cancel)
    return alert.runModal() == .alertFirstButtonReturn
}

func openExternal(_ url: String) {
    let l = url.lowercased()
    guard l.hasPrefix("http://") || l.hasPrefix("https://"), let u = URL(string: url) else { return }
    NSWorkspace.shared.open(u)
}

// "Tell Me When They Sign In": friends you always get a sign-in alert for, even with
// Options > Friend Sign-in Alerts off. Per account.
@MainActor
enum SignInWatch {
    static func list(_ s: Session) -> [String] { Prefs.strings("SignInWatch." + s.tokenKey) }
    static func isOn(_ s: Session, _ userId: String) -> Bool { list(s).contains(userId) }
    static func set(_ s: Session, _ userId: String, _ on: Bool) {
        var l = list(s).filter { $0 != userId }
        if on { l.append(userId) }
        Prefs.set("SignInWatch." + s.tokenKey, l)
        s.changed()
    }

    // Whether a friend signing in raises an alert: watched friends always, the rest when the
    // option is on; never while you're Busy.
    nonisolated static func shouldAlert(watched: Bool, optionOn: Bool, status: String) -> Bool {
        status != "dnd" && (watched || optionOn)
    }
}

// "last seen 2 h ago" under an offline friend.
enum LastSeen {
    static func describe(_ then: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let secs = max(0, now.timeIntervalSince(then))
        if secs < 90 { return "last seen just now" }
        if secs < 3600 { return "last seen \(Int(secs / 60)) min ago" }
        if secs < 24 * 3600 { return "last seen \(Int(secs / 3600)) h ago" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: then), to: calendar.startOfDay(for: now)).day ?? Int(secs / 86400)
        if days <= 1 { return "last seen yesterday" }
        if days < 7 { return "last seen \(days) days ago" }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = calendar.component(.year, from: then) == calendar.component(.year, from: now) ? "MMM d" : "MMM d, yyyy"
        return "last seen " + f.string(from: then)
    }
}
