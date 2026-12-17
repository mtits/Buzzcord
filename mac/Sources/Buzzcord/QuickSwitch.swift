import AppKit
import SwiftUI

// Command+K, Jump to a Chat: type a few letters of a friend, chat, group or server channel
// (any signed-in account) and press Return to open it. Empty, it lists recent chats.
// A port of the Windows version's QuickSwitch.cs, with the same ranking.
@MainActor
enum QuickSwitch {
    enum Kind { case friend, dm, group, channel }

    struct Hit: Identifiable {
        let kind: Kind
        let session: Session
        let userId: String?
        let channel: Channel?
        let title: String
        let sub: String
        let id: String
        let recent: String?
        let score: Int
    }

    static let limit = 50

    // 3: the name starts with it; 2: a word in it does; 1: it's in there; 0: no match.
    nonisolated static func score(_ name: String?, _ q: String) -> Int {
        guard let name, !name.isEmpty, !q.isEmpty else { return 0 }
        let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        var from = name.startIndex
        var found = false
        while let r = name.range(of: q, options: opts, range: from..<name.endIndex) {
            if r.lowerBound == name.startIndex { return 3 }
            let before = name[name.index(before: r.lowerBound)]
            if !(before.isLetter || before.isNumber) { return 2 }
            found = true
            from = name.index(after: r.lowerBound)
        }
        return found ? 1 : 0
    }

    // Everything that matches, best first. Ties go to the most recent chat, then the name.
    static func find(_ sessions: [Session], _ query: String) -> [Hit] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let many = sessions.filter { $0.me != nil }.count > 1
        var hits: [Hit] = []
        for s in sessions {
            guard let me = s.me else { continue }
            let account = many ? me.displayName : nil
            var dmWith: Set<String> = []
            for c in s.privateChannels.values where !c.isRequest {
                let uid = c.isDm ? c.recipientIds.first : nil
                if let uid { dmWith.insert(uid) }
                if let uid, s.isBlocked(uid) { continue }
                let title = s.title(c)
                let sc = q.isEmpty ? 1 : max(score(title, q), score(uid.flatMap { s.user($0).username }, q))
                if sc == 0 { continue }
                let sub = c.isDm ? presenceLine(s, uid) : "\(c.recipientIds.count + 1) people"
                hits.append(Hit(kind: c.isDm ? .dm : .group, session: s, userId: uid, channel: c, title: title, sub: join(sub, account),
                                id: s.tokenKey + "c" + c.id, recent: c.lastMessageId, score: sc))
            }
            if q.isEmpty { continue }
            for (uid, rel) in s.relationships where rel == 1 && !dmWith.contains(uid) {
                let title = s.name(uid)
                let sc = max(score(title, q), score(s.user(uid).username, q))
                if sc == 0 { continue }
                hits.append(Hit(kind: .friend, session: s, userId: uid, channel: nil, title: title, sub: join(presenceLine(s, uid), account),
                                id: s.tokenKey + "f" + uid, recent: nil, score: sc))
            }
            for g in s.guilds.values {
                for c in g.channels.values where c.isText && g.canView(c, me: me.id) {
                    let sc = score(c.name, q)
                    if sc == 0 { continue }
                    hits.append(Hit(kind: .channel, session: s, userId: nil, channel: c, title: c.name ?? "", sub: join(g.name, account),
                                    id: s.tokenKey + "c" + c.id, recent: c.lastMessageId, score: sc - (s.isMuted(c) ? 1 : 0)))
                }
            }
        }
        hits.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            let r = Snowflake.compare(b.recent, a.recent)
            if r != 0 { return r < 0 }
            return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        }
        return Array(hits.prefix(limit))
    }

    private static func presenceLine(_ s: Session, _ uid: String?) -> String {
        guard let uid else { return "" }
        if s.isTyping(uid) { return "typing..." }
        let p = s.presence(uid)
        return p.summary ?? Theme.statusLabel(p.status)
    }

    private static func join(_ a: String, _ b: String?) -> String {
        guard let b, !b.isEmpty else { return a }
        return a.isEmpty ? b : a + "  ·  " + b
    }
}

@MainActor
final class QuickSwitchModel: ObservableObject {
    @Published var query = "" { didSet { rebuild() } }
    @Published private(set) var hits: [QuickSwitch.Hit] = []
    @Published var selected = 0
    private weak var app: AppDelegate?
    var onGo: ((QuickSwitch.Hit) -> Void)?
    var onCancel: (() -> Void)?

    init(_ app: AppDelegate) {
        self.app = app
        rebuild()
    }

    private func rebuild() {
        hits = QuickSwitch.find(app?.accounts.map(\.session) ?? [], query)
        selected = 0
    }

    func move(_ by: Int) {
        guard !hits.isEmpty else { return }
        selected = min(hits.count - 1, max(0, selected + by))
    }

    func go() { if hits.indices.contains(selected) { onGo?(hits[selected]) } }

    // Arrow keys, Page Up/Down, Return and Esc, taken before the text field sees them.
    func key(_ code: UInt16) -> Bool {
        switch code {
        case 125: move(1)
        case 126: move(-1)
        case 121: move(8)
        case 116: move(-8)
        case 36, 76: go()
        case 53: onCancel?()
        default: return false
        }
        return true
    }
}

final class QuickSwitchPanel: NSPanel {
    var onKey: ((UInt16) -> Bool)?

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        // Return confirms an input method's composition before it opens anything.
        let composing = (firstResponder as? NSTextView)?.hasMarkedText() == true
        if event.type == .keyDown, !composing, onKey?(event.keyCode) == true { return }
        super.sendEvent(event)
    }
}

@MainActor
final class QuickSwitchController: NSObject, NSWindowDelegate {
    private static var current: QuickSwitchController?
    static var keepOpenForDemo = false   // the demo's panel isn't always in front, so it would close at once
    private let panel: QuickSwitchPanel
    private let model: QuickSwitchModel
    private weak var app: AppDelegate?

    static func show(_ app: AppDelegate, near: NSWindow?) {
        if let c = current { c.panel.makeKeyAndOrderFront(nil); return }
        guard !app.accounts.isEmpty else { app.showLogin(); return }
        let c = QuickSwitchController(app)
        current = c
        c.place(near)
        NSApp.activate(ignoringOtherApps: true)
        c.panel.makeKeyAndOrderFront(nil)
    }

    static func demo(_ app: AppDelegate, query: String) {
        keepOpenForDemo = true
        show(app, near: app.accounts.first?.buddy.window)
        current?.model.query = query
        current?.panel.orderFrontRegardless()   // the demo may be running behind other apps
    }

    private init(_ app: AppDelegate) {
        self.app = app
        model = QuickSwitchModel(app)
        panel = QuickSwitchPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 420),
                                 styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        panel.title = "Jump to a Chat"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.delegate = self
        panel.onKey = { [weak self] code in self?.model.key(code) ?? false }
        model.onGo = { [weak self] hit in self?.go(hit) }
        model.onCancel = { [weak self] in self?.close() }
        let host = NSHostingView(rootView: QuickSwitchView(model: model))
        host.sizingOptions = []   // the panel keeps its own size; the view fills it, title bar included
        panel.contentView = host
        panel.setContentSize(NSSize(width: 400, height: 420))
    }

    // Over the window it was opened from, a little below its top; else the middle of the screen.
    private func place(_ near: NSWindow?) {
        guard let near, near.isVisible, let vf = (near.screen ?? NSScreen.main)?.visibleFrame else { panel.center(); return }
        let size = panel.frame.size
        var x = near.frame.midX - size.width / 2, y = near.frame.maxY - 60 - size.height
        x = max(vf.minX, min(x, vf.maxX - size.width))
        y = max(vf.minY, min(y, vf.maxY - size.height))
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    // Like a menu: click away and it's gone.
    func windowDidResignKey(_ notification: Notification) {
        if !QuickSwitchController.keepOpenForDemo { close() }
    }

    private func close() {
        guard QuickSwitchController.current === self else { return }
        QuickSwitchController.current = nil
        panel.orderOut(nil)
    }

    private func go(_ hit: QuickSwitch.Hit) {
        close()
        guard let account = app?.accounts.first(where: { $0.session === hit.session }) else { return }
        if let c = hit.channel { account.openChat(c) } else if let uid = hit.userId { account.openChat(userId: uid) }
    }
}

struct QuickSwitchView: View {
    @ObservedObject var model: QuickSwitchModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.sub)
                TextField("Jump to a friend, chat or channel...", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: ts(15)))
                    .focused($focused)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(Theme.header)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(model.hits.enumerated()), id: \.element.id) { i, hit in
                            row(hit, selected: i == model.selected)
                                .id(hit.id)
                                .contentShape(Rectangle())
                                .onTapGesture { model.selected = i; model.go() }
                        }
                        if model.hits.isEmpty {
                            Text(model.query.trimmingCharacters(in: .whitespaces).isEmpty ? "No recent chats yet." : "Nothing matches \"\(model.query)\".")
                                .font(.system(size: ts(12))).foregroundStyle(Theme.sub).padding(16)
                        }
                    }
                }
                .onChange(of: model.selected) {
                    if model.hits.indices.contains(model.selected) { proxy.scrollTo(model.hits[model.selected].id) }
                }
            }
            .background(Theme.window)
            Divider()
            Text(model.query.trimmingCharacters(in: .whitespaces).isEmpty ? "Recent chats. Type to search every account." : "Return opens  ·  Up and Down choose  ·  Esc closes")
                .font(.system(size: ts(10))).foregroundStyle(Theme.sub)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(Theme.panel)
        }
        .frame(width: 400, height: 420)
        .ignoresSafeArea()
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private func row(_ h: QuickSwitch.Hit, selected: Bool) -> some View {
        let unread = h.channel.map { h.session.isUnread($0) } ?? false
        let playing = h.userId.map { h.session.presence($0).mainActivity != nil } ?? false
        return HStack(spacing: 8) {
            Group {
                switch h.kind {
                case .friend, .dm: StatusIcon(status: h.session.presence(h.userId).status, size: 16)
                case .group: Image(systemName: "person.2.fill").font(.system(size: 11)).foregroundStyle(Color(red: 0.95, green: 0.7, blue: 0.1))
                case .channel: Text("#").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.sub)
                }
            }
            .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(h.title).font(.system(size: ts(13), weight: unread ? .bold : .regular))
                    .foregroundStyle(unread ? Theme.accent : Color.primary).lineLimit(1)
                if !h.sub.isEmpty {
                    Text(h.sub).font(.system(size: ts(11))).lineLimit(1)
                        .foregroundStyle(h.kind != .channel && playing ? Theme.activity : Theme.sub)
                }
            }
            Spacer(minLength: 0)
            if let uid = h.userId, h.kind != .group {
                RemoteImage(url: h.session.user(uid).avatarUrl(64), corner: 3).frame(width: 24, height: 24)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Theme.selected : Color.clear)
    }
}
