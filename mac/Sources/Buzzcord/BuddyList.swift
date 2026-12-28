import AppKit
import SwiftUI

@MainActor
final class BuddyListWindowController: AccountWindowController, NSWindowDelegate, ObservableObject {
    @Published var filter = "" { didSet { if filter != oldValue { selected = nil } } }
    @Published var collapsed: Set<String>
    @Published var openGuilds: Set<String>
    @Published var selected: String?
    @Published var focusSearchTick = 0
    @Published private(set) var note: String?  // "You and Ben are now friends", in place of the connection state for a while
    @Published private(set) var keyMoves = 0   // the arrow keys moved the selection: scroll to it
    private var closingForGood = false

    init(account: AccountController, index: Int) {
        let key = account.session.tokenKey
        collapsed = Set(Prefs.d.stringArray(forKey: "Collapsed." + key) ?? ["Offline"])
        openGuilds = Set(Prefs.strings("OpenGuilds." + key))
        let w = BuddyListWindow(contentRect: NSRect(x: 0, y: 0, width: 290, height: 640),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Buzzcord"
        w.minSize = NSSize(width: 230, height: 360)
        w.isReleasedWhenClosed = false
        super.init(window: w)
        self.account = account
        w.delegate = self
        w.contentView = NSHostingView(rootView: BuddyListView(session: account.session, list: self))
        w.onKey = { [weak self] key, typing in self?.key(key, typing: typing) ?? false }
        if !w.setFrameUsingName("Buddy." + key) {
            if let vf = NSScreen.main?.visibleFrame {
                w.setFrame(NSRect(x: vf.maxX - 300 - CGFloat(index) * 300, y: vf.maxY - 680, width: 290, height: min(660, vf.height - 40)), display: false)
            }
        }
        w.setFrameAutosaveName("Buddy." + key)
    }

    required init?(coder: NSCoder) { fatalError() }

    func saveState() {
        guard let key = accountSession?.tokenKey else { return }
        Prefs.set("Collapsed." + key, Array(collapsed))
        Prefs.set("OpenGuilds." + key, Array(openGuilds))
    }

    func toggle(_ key: String) {
        if collapsed.contains(key) { collapsed.remove(key) } else { collapsed.insert(key) }
        saveState()
    }

    // From search results, a server opens in the normal list. Under Favorites it opens on its own ("fav<id>").
    func toggleGuild(_ row: BuddyRow, _ g: Guild) {
        if !filter.trimmingCharacters(in: .whitespaces).isEmpty {
            openGuilds.insert(g.id)
            collapsed.remove("Servers")
            filter = ""
        } else {
            let key = BuddyRows.openKey(row.id, g.id)
            if openGuilds.contains(key) { openGuilds.remove(key) } else { openGuilds.insert(key) }
        }
        saveState()
    }

    // Closing the buddy list only hides it; the Dock icon (or Messenger > Buddy Lists) brings it back.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if closingForGood { return true }
        sender.orderOut(nil)
        return false
    }

    func closeForGood() {
        closingForGood = true
        window?.close()
    }

    @objc func focusSearch(_ sender: Any?) {
        window?.makeKeyAndOrderFront(nil)
        focusSearchTick += 1
    }

    func say(_ text: String) {
        note = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in if self?.note == text { self?.note = nil } }
    }

    // MARK: - clicks and keys

    func click(_ row: BuddyRow) {
        switch row.kind {
        case .group(let key, _): toggle(key)
        case .guild(let g, _): toggleGuild(row, g)
        case .addFriend(let q): addFriendNamed(q)
        default: selected = row.id
        }
    }

    func activate(_ row: BuddyRow) {
        switch row.kind {
        case .friend(let id): account?.openChat(userId: id)
        case .dm(let c), .groupChat(let c), .channel(let c, _, _): account?.openChat(c)
        case .pending(let id, _): account?.showProfile(id, guildId: nil)
        case .voice(let c, _, _): if let account { VoiceManager.shared.join(account, c) }
        case .voiceUser(let id, let c): account?.showProfile(id, guildId: c.guildId)
        case .category, .note: break
        default: click(row)
        }
    }

    // Up, Down, Page Up, Page Down, Home and End move the selection and Return opens it. From the
    // search box Down goes into the results and Return opens the first one.
    private func key(_ code: UInt16, typing: Bool) -> Bool {
        guard let s = accountSession, s.isReady else { return false }
        let rows = BuddyRows.build(s, self).filter(\.selectable)
        let at = rows.firstIndex { $0.id == selected }
        let to: Int
        switch code {
        case 125: to = at.map { $0 + 1 } ?? 0
        case 126: to = at.map { $0 - 1 } ?? 0
        case 121: to = (at ?? 0) + 15
        case 116: to = (at ?? 0) - 15
        case 115 where !typing: to = 0
        case 119 where !typing: to = rows.count - 1
        case 36, 76:
            guard let row = at.map({ rows[$0] }) ?? (filter.isEmpty ? nil : rows.first) else { return false }
            activate(row)
            return true
        default: return false
        }
        guard !rows.isEmpty else { return false }
        selected = rows[min(max(to, 0), rows.count - 1)].id
        keyMoves += 1
        return true
    }
}

// Sees the keys that move around the list before the search box does.
final class BuddyListWindow: NSWindow {
    var onKey: ((UInt16, Bool) -> Bool)?   // key code, whether a text box has the focus

    override func sendEvent(_ event: NSEvent) {
        let text = firstResponder as? NSTextView
        if event.type == .keyDown, text?.hasMarkedText() != true, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           onKey?(event.keyCode, text != nil) == true { return }
        super.sendEvent(event)
    }
}

// MARK: - rows

enum RowKind {
    case group(String, String)           // key, title
    case friend(String)                  // user id
    case dm(Channel)
    case groupChat(Channel)
    case guild(Guild, Bool)              // open
    case category(String)
    case channel(Channel, Guild?, Bool)  // show guild name
    case voice(Channel, Guild?, Bool)    // show guild name
    case voiceUser(String, Channel)
    case pending(String, Bool)           // user id, incoming
    case note(String)
    case addFriend(String)
}

struct BuddyRow: Identifiable {
    let id: String
    let kind: RowKind
    var indent: CGFloat = 0
}

@MainActor
enum BuddyRows {
    // Online friends who are in a game, by game and then by name, so a squad sits together.
    // Only games count: listening, watching or a custom status doesn't put someone here.
    static func playingFriends(_ s: Session) -> [String] {
        let ids = s.relationships.filter { $0.value == 1 && s.presence($0.key).playingGame != nil }.map(\.key)
        return ids.sorted { a, b in
            let ga = s.presence(a).playingGame ?? "", gb = s.presence(b).playingGame ?? ""
            let byGame = ga.localizedCaseInsensitiveCompare(gb)
            if byGame != .orderedSame { return byGame == .orderedAscending }
            let byName = s.name(a).localizedCaseInsensitiveCompare(s.name(b))
            return byName != .orderedSame ? byName == .orderedAscending : a < b
        }
    }

    static func build(_ s: Session, _ list: BuddyListWindowController) -> [BuddyRow] {
        build(s, filter: list.filter, collapsed: list.collapsed, openGuilds: list.openGuilds)
    }

    // " - 2 unread" for a group's header, so a collapsed group still shows where the red badge
    // comes from. Counts the same entries as the badge and the Unread Messages window.
    static func unreadNote(_ entries: [(channelId: String, count: Int)], _ inGroup: (String) -> Bool) -> String {
        let n = entries.reduce(0) { $0 + (inGroup($1.channelId) ? $1.count : 0) }
        return n > 0 ? " - \(n) unread" : ""
    }

    // Which entry of the open servers a server's row stands for.
    static func openKey(_ rowId: String, _ guildId: String) -> String { rowId.hasPrefix("fav") ? "fav" + guildId : guildId }

    static func build(_ s: Session, filter: String = "", collapsed: Set<String>, openGuilds: Set<String>) -> [BuddyRow] {
        guard s.isReady, let me = s.me else { return [BuddyRow(id: "wait", kind: .note(s.connectionState == "Online" ? "Signing in..." : s.connectionState))] }
        let q = filter.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { return search(s, q, me.id) }

        var rows: [BuddyRow] = []
        func group(_ key: String, _ title: String, _ children: () -> Void) {
            rows.append(BuddyRow(id: "h" + key, kind: .group(key, title)))
            if !collapsed.contains(key) { children() }
        }
        let byName: (String, String) -> Bool = { s.name($0).localizedCaseInsensitiveCompare(s.name($1)) == .orderedAscending }

        // A server's row and, when it's open, its channels. keys: "fav" under Favorites, where it opens on its own.
        func server(_ g: Guild, _ keys: String) {
            let id = keys + "g" + g.id
            let open = openGuilds.contains(openKey(id, g.id))
            rows.append(BuddyRow(id: id, kind: .guild(g, open)))
            if open { serverChannels(s, g, me.id, keys, &rows) }
        }

        let unread = s.unreadEntries
        var sections: [String: () -> Void] = [:]

        let incoming = s.relationships(ofType: 3).sorted(by: byName)
        let outgoing = s.relationships(ofType: 4).sorted(by: byName)
        sections["Requests"] = {
            if incoming.isEmpty && outgoing.isEmpty { return }
            group("Requests", "Friend requests" + (incoming.isEmpty ? " (\(outgoing.count) sent)" : " (\(incoming.count) new)")) {
                for id in incoming { rows.append(BuddyRow(id: "p" + id, kind: .pending(id, true))) }
                for id in outgoing { rows.append(BuddyRow(id: "p" + id, kind: .pending(id, false))) }
            }
        }

        let pins = Favorites.pinned(s)
        let pinned = pins.compactMap { s.findChannel($0) }
        let pinnedServers = pins.compactMap { Favorites.pinnedServer(s, $0) }
        sections["Favorites"] = {
            if pinned.isEmpty && pinnedServers.isEmpty { return }
            let note = unreadNote(unread) { id in pinned.contains { $0.id == id } || pinnedServers.contains { $0.channels[id] != nil } }
            group("Favorites", "Favorites (\(pinned.count + pinnedServers.count))" + note) {
                for c in pinned {
                    if c.isDm { rows.append(BuddyRow(id: "fav" + c.id, kind: .dm(c))) }
                    else if c.isGroup { rows.append(BuddyRow(id: "fav" + c.id, kind: .groupChat(c))) }
                    else { rows.append(BuddyRow(id: "fav" + c.id, kind: .channel(c, s.guild(of: c), true))) }
                }
                for g in pinnedServers { server(g, "fav") }
            }
        }

        let friends = s.relationships.filter { $0.value == 1 }.map(\.key)
        let online = friends.filter { s.presence($0).status != "offline" }.sorted(by: byName)
        let offline = friends.filter { s.presence($0).status == "offline" }.sorted(by: byName)
        sections["Friends"] = {
            group("Friends", "Friends (\(online.count)/\(friends.count))") {
                for id in online { rows.append(BuddyRow(id: "f" + id, kind: .friend(id))) }
            }
        }
        let playing = playingFriends(s)
        sections["Playing"] = {
            if playing.isEmpty { return }   // only there while someone's in a game
            group("Playing", "Playing now (\(playing.count))") {
                for id in playing { rows.append(BuddyRow(id: "pl" + id, kind: .friend(id))) }
            }
        }
        sections["Offline"] = {
            group("Offline", "Offline friends (\(offline.count))") {
                for id in offline { rows.append(BuddyRow(id: "f" + id, kind: .friend(id))) }
            }
        }

        let recent: (Channel, Channel) -> Bool = { Snowflake.compare($0.lastMessageId ?? $0.id, $1.lastMessageId ?? $1.id) > 0 }
        let dms = s.privateChannels.values.filter { !$0.isGroup }.sorted(by: recent)
        let groups = s.privateChannels.values.filter { $0.isGroup }.sorted(by: recent)
        let unreadDms = dms.filter { s.isUnread($0) }.count
        sections["Recent"] = {
            group("Recent", "Recent chats" + (unreadDms > 0 ? " (\(unreadDms) new)" : "")) {
                for c in dms.prefix(25) { rows.append(BuddyRow(id: "c" + c.id, kind: .dm(c))) }
            }
        }
        sections["Groups"] = {
            if groups.isEmpty { return }
            group("Groups", "Group chats (\(groups.count))" + unreadNote(unread) { id in groups.contains { $0.id == id } }) {
                for c in groups { rows.append(BuddyRow(id: "c" + c.id, kind: .groupChat(c))) }
            }
        }

        sections["Servers"] = {
            group("Servers", "Servers (\(s.guildOrder.count))" + unreadNote(unread) { s.privateChannels[$0] == nil }) {
                for gid in s.guildOrder { if let g = s.guilds[gid] { server(g, "") } }
            }
        }

        // Someone waiting for an answer comes before everything else.
        if !incoming.isEmpty { sections.removeValue(forKey: "Requests")?() }
        for key in GroupOrder.current { sections[key]?() }
        return rows
    }

    private static func serverChannels(_ s: Session, _ g: Guild, _ me: String, _ keys: String, _ rows: inout [BuddyRow]) {
        let cats = g.channels.values.filter(\.isCategory).reduce(into: [String: Channel]()) { $0[$1.id] = $1 }
        let visible = g.channels.values.filter { ($0.isText || $0.isVoice) && g.canView($0, me: me) }.sorted { a, b in
            let pa = a.parentId.flatMap { cats[$0]?.position } ?? -1
            let pb = b.parentId.flatMap { cats[$0]?.position } ?? -1
            if pa != pb { return pa < pb }
            if a.parentId != b.parentId { return (a.parentId ?? "") < (b.parentId ?? "") }
            if a.isVoice != b.isVoice { return !a.isVoice }
            return a.position != b.position ? a.position < b.position : Snowflake.compare(a.id, b.id) < 0
        }
        var lastParent: String? = "\0"
        for c in visible {
            if c.parentId != lastParent, let pid = c.parentId, let cat = cats[pid] {
                rows.append(BuddyRow(id: keys + "cat" + pid, kind: .category((cat.name ?? "").uppercased()), indent: 14))
            }
            lastParent = c.parentId
            if c.isVoice { voiceChannel(s, c, g, false, keys, 14, &rows) }
            else { rows.append(BuddyRow(id: keys + "c" + c.id, kind: .channel(c, g, false), indent: 14)) }
        }
    }

    // A voice channel, then the people in it.
    private static func voiceChannel(_ s: Session, _ c: Channel, _ g: Guild, _ showGuild: Bool, _ keys: String, _ indent: CGFloat, _ rows: inout [BuddyRow]) {
        rows.append(BuddyRow(id: keys + "v" + c.id, kind: .voice(c, g, showGuild), indent: indent))
        for uid in s.voiceMembers(c.id).sorted(by: { s.name($0).localizedCaseInsensitiveCompare(s.name($1)) == .orderedAscending }) {
            rows.append(BuddyRow(id: keys + "vu" + c.id + "/" + uid, kind: .voiceUser(uid, c), indent: indent + 16))
        }
    }

    // Everything whose name contains the search text, flat: friends, chats, servers, channels.
    static func search(_ s: Session, _ q: String, _ me: String) -> [BuddyRow] {
        func hit(_ x: String?) -> Bool { x?.localizedCaseInsensitiveContains(q) == true }
        var users: [String] = []
        for (id, rel) in s.relationships where rel != 2 {
            let u = s.user(id)
            if hit(s.name(id)) || hit(u.username) || hit(u.globalName) { users.append(id) }
        }
        for c in s.privateChannels.values where c.isDm && c.recipientIds.count == 1 && !users.contains(c.recipientIds[0]) {
            let u = s.user(c.recipientIds[0])
            if hit(s.name(u.id)) || hit(u.username) { users.append(u.id) }
        }
        users.sort { s.name($0).localizedCaseInsensitiveCompare(s.name($1)) == .orderedAscending }
        var rows: [BuddyRow] = []
        var body: [BuddyRow] = []
        for id in users {
            let rel = s.relationships[id] ?? 0
            body.append(BuddyRow(id: "f" + id, kind: rel == 3 || rel == 4 ? .pending(id, rel == 3) : .friend(id)))
        }
        for c in s.privateChannels.values where c.isGroup && hit(s.title(c)) { body.append(BuddyRow(id: "c" + c.id, kind: .groupChat(c))) }
        let servers = s.guildOrder.compactMap { s.guilds[$0] }
        body += servers.filter { hit($0.name) }.map { BuddyRow(id: "g" + $0.id, kind: .guild($0, false)) }
        for g in servers {
            for c in g.channels.values where hit(c.name) && g.canView(c, me: me) {
                if c.isText { body.append(BuddyRow(id: "c" + c.id, kind: .channel(c, g, true))) }
                else if c.isVoice { voiceChannel(s, c, g, true, "", 0, &body) }
            }
        }
        rows.append(BuddyRow(id: "hSearch", kind: .note("\(body.count) result\(body.count == 1 ? "" : "s") for \"\(q)\"")))
        rows += body
        if q.count >= 2 && !q.contains(" ") { rows.append(BuddyRow(id: "add", kind: .addFriend(q))) }
        return rows
    }
}

// MARK: - views

struct BuddyListView: View {
    @ObservedObject var session: Session
    @ObservedObject var list: BuddyListWindowController
    @FocusState private var searchFocused: Bool

    var body: some View {
        let _ = session.revision
        let rows = BuddyRows.build(session, list)
        let selected = rows.first { $0.id == list.selected }
        VStack(spacing: 0) {
            BuddyHeader(session: session, account: list.account)
            TextField("Search friends, chats, servers...", text: $list.filter)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .padding(.horizontal, 8).padding(.vertical, 6)
                .onChange(of: list.focusSearchTick) { searchFocused = true }
                .onExitCommand { list.filter = "" }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in RowView(row: row, session: session, list: list) }
                    }
                }
                .onChange(of: list.keyMoves) { if let id = list.selected { proxy.scrollTo(id) } }
            }
            .background(Theme.window)
            if let id = selected?.person, let act = session.presence(id).mainActivity {
                ActivityCard(activity: act).padding(6).background(Theme.panel)
            }
            VoiceBarHost(session: session)
            Divider()
            HStack(spacing: 12) {
                Button { list.addFriend(nil) } label: { Label("Add a Friend", systemImage: "person.badge.plus") }
                Button("Send IM") { if let selected { list.activate(selected) } }.disabled(selected == nil)
                    .help("Message the selected friend or chat")
                if let alerts = list.account?.alerts { MentionsButton(alerts: alerts) { list.showAlerts(nil) } }
                Spacer()
            }
            .buttonStyle(.borderless)
            .font(.system(size: ts(12)))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Theme.panel)
            HStack(spacing: 6) {
                Text(list.note ?? session.connectionState).font(.system(size: ts(11))).foregroundStyle(Theme.sub).lineLimit(1)
                Spacer()
                if let until = Notifier.pausedUntil() {
                    Image(systemName: "bell.slash.fill").font(.system(size: ts(9))).foregroundStyle(Theme.sub)
                    Text(Notifier.pauseLabel(until)).font(.system(size: ts(11))).foregroundStyle(Theme.sub).lineLimit(1)
                    Button("Resume") { Notifier.shared.pause(until: nil) }.buttonStyle(.link).font(.system(size: ts(11)))
                }
                let unread = session.badgeCount
                if unread > 0 {
                    Button { list.account?.app?.showUnread(nil) } label: {
                        Text("\(unread) unread").font(.system(size: ts(11), weight: .bold)).foregroundStyle(Theme.unread).underline()
                    }
                    .buttonStyle(.plain).fixedSize()
                    .help("Show what the red badge on the menu bar and Dock icons is about (Shift-Cmd-U)")
                }
            }
            .padding(.horizontal, 10).padding(.bottom, 5)
            .background(Theme.panel)
        }
        .frame(minWidth: 230)
    }
}

struct BuddyHeader: View {
    @ObservedObject var session: Session
    let account: AccountController?
    @ObservedObject private var games = GameDetector.shared
    @ObservedObject private var rich = RichPresence.shared

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RemoteImage(url: session.me?.avatarUrl(128), corner: 4)
                .frame(width: 56, height: 56)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.accentLight))
                .onTapGesture { if let me = session.me { account?.showProfile(me.id, guildId: nil) } }
                .help("Your profile and game lists")
            VStack(alignment: .leading, spacing: 3) {
                let _ = session.revision
                Text(session.me?.displayName ?? "Signing in...").font(.system(size: ts(15), weight: .bold)).lineLimit(1)
                Menu {
                    Button("Available") { session.setStatus("online") }
                    Button("Away") { session.setStatus("idle") }
                    Button("Busy") { session.setStatus("dnd") }
                    Button("Invisible") { session.setStatus("invisible") }
                } label: {
                    HStack(spacing: 4) {
                        StatusIcon(status: session.status == "invisible" ? "offline" : session.shownStatus, size: 13)
                        Text(session.shownStatus != session.status ? "Away (idle)" : Theme.statusLabel(session.status)).underline().foregroundStyle(Theme.accent)
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .font(.system(size: ts(12)))
                Button {
                    if let text = askText(title: "Status message", message: "What should your friends see under your name? Leave it empty to clear it.",
                                          initial: session.customStatusText ?? "", ok: "Set", window: nil) {
                        session.setCustomStatus(text.trimmingCharacters(in: .whitespaces))
                    }
                } label: {
                    Text(session.customStatusText.flatMap { $0.isEmpty ? nil : $0 } ?? "[set a status message]")
                        .italic().foregroundStyle(Theme.sub).lineLimit(1)
                }
                .buttonStyle(.plain)
                .font(.system(size: ts(11)))
                let _ = (games.running, rich.entries)
                if session.gameHiddenByDiscord { hiddenGame } else { ForEach(Playing.items) { g in playing(g) } }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Theme.header)
        // friendsMissGame only turns true 15 s after a push; look again then.
        .task(id: session.lastPresencePush) {
            try? await Task.sleep(for: .seconds(16))
            if !Task.isCancelled && session.friendsMissGame { session.changed() }
        }
    }
}

extension BuddyHeader {
    // What this account tells friends it's playing, with the game's options.
    @ViewBuilder private func gameMenu(_ g: Playing.Item) -> some View {
        if let id = g.appId {
            GameBoard.addMenu(session, appId: id, name: g.name) { showError($0, title: g.name) }
        }
        Button("Don't Share \(g.name)") { GameDetector.hide(g.name) }
        Button(session.sharesGames ? "Stop Sharing Games on This Account" : "Share Games on This Account") { session.sharesGames.toggle() }
    }

    // Click for why friends can't see it; the usual menu is on right-click.
    private var hiddenGame: some View {
        ForEach(Playing.items) { g in
            Button { Task { await session.explainHiddenGame() } } label: {
                Text("Playing \(g.name) (friends can't see it)").underline().foregroundStyle(Theme.hiddenGame).lineLimit(1)
            }
            .buttonStyle(.plain)
            .font(.system(size: ts(11)))
            .help("Friends can't see \(g.name). Click to find out why.")
            .contextMenu {
                Button("Why Can't Friends See It?") { Task { await session.explainHiddenGame() } }
                gameMenu(g)
            }
        }
    }

    private func playing(_ g: Playing.Item) -> some View {
        Menu { gameMenu(g) } label: {
            Text((session.sharesGames ? "Playing " : "Playing (not shared) ") + g.name)
                .foregroundStyle(session.sharesGames ? Theme.activity : Theme.sub).lineLimit(1)
                .help([g.activity.str("details"), g.activity.str("state")].compactMap { $0 }.joined(separator: "\n"))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .font(.system(size: ts(11)))
    }
}

// One click selects a row, two open it. A row with buttons (friend requests) must not have this
// on the whole row: the row's tap gestures take the click and the buttons never fire.
struct RowClicks: ViewModifier {
    let enabled: Bool
    let single: () -> Void
    let double: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.gesture(TapGesture(count: 2).onEnded { double() }.exclusively(before: TapGesture().onEnded { single() }))
        } else {
            content
        }
    }
}

extension BuddyRow {
    // What the arrow keys stop at.
    var selectable: Bool {
        switch kind {
        case .group, .category, .note: return false
        default: return true
        }
    }

    // The person whose activity shows under the list while this row is selected.
    var person: String? {
        switch kind {
        case .friend(let id): return id
        case .dm(let c): return c.recipientIds.first
        default: return nil
        }
    }

    // Rows whose own buttons must get their clicks.
    var hasButtons: Bool { if case .pending = kind { return true } else { return false } }
}

struct RowView: View {
    let row: BuddyRow
    let session: Session
    @ObservedObject var list: BuddyListWindowController

    var body: some View {
        content
            .padding(.leading, row.indent)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(list.selected == row.id ? Theme.selected : Color.clear)
            .contentShape(Rectangle())
            .modifier(RowClicks(enabled: !row.hasButtons, single: { list.click(row) }, double: { list.activate(row) }))
            .contextMenu { menu }
    }

    private var account: AccountController? { list.account }

    static func closeDm(_ session: Session, _ c: Channel) {
        Log.write("recent: close \(c.id)")
        Task { @MainActor in
            do { try await session.closeDm(c) } catch {
                Log.write("recent: close \(c.id) failed: \(error.localizedDescription)")
                showError("Couldn't remove \(session.title(c)) from Recent chats.\n\n\(Blocking.reason(error))")
            }
        }
    }

    // Accept, Ignore and Cancel on a friend request: the last two ask first, and a failure says why.
    enum FriendAction: String { case accept, ignore, cancel }

    private func friendAction(_ what: FriendAction, _ id: String) {
        let session = session, list = list, name = session.name(id)
        switch what {
        case .accept: break
        case .ignore: guard confirm("Ignore \(name)'s friend request?", ok: "Ignore") else { return }
        case .cancel: guard confirm("Cancel your friend request to \(name)?", ok: "Cancel Request", cancel: "Keep It") else { return }
        }
        Log.write("friend: \(what.rawValue) \(id)")
        Task { @MainActor in
            do {
                if what == .accept { try await session.addOrAcceptFriend(id, location: "Friends") }
                else { try await session.removeRelationship(id, location: "Friends") }
                switch what {
                case .accept: list.say("You and \(name) are now friends")
                case .ignore: list.say("Ignored \(name)'s friend request")
                case .cancel: list.say("Cancelled your friend request to \(name)")
                }
            } catch {
                Log.write("friend: \(what.rawValue) \(id) failed: \(error.localizedDescription)")
                showError(RowView.friendActionError(what, name, error))
            }
        }
    }

    static func friendActionError(_ what: FriendAction, _ name: String, _ error: Error) -> String {
        let did = switch what {
        case .accept: "accept \(name)'s friend request"
        case .ignore: "ignore \(name)'s friend request"
        case .cancel: "cancel your friend request to \(name)"
        }
        return "Couldn't \(did).\n\n\(Blocking.reason(error))"
    }

    @ViewBuilder private var menu: some View {
        switch row.kind {
        case .friend(let id):
            Button("Send Instant Message") { account?.openChat(userId: id) }
            Button("View Profile") { account?.showProfile(id, guildId: nil) }
            copyUsername(id)
            if let c = dmChannel(id) {
                pinButton(c)
                Button("Mark as Read") { session.markRead(c) }
                Button("Open Saved Files") { AutoSaver.reveal(AutoSaver.folder(session, c)) }
            }
            Button(SignInWatch.isOn(session, id) ? "Stop Telling Me When They Sign In" : "Tell Me When They Sign In") {
                SignInWatch.set(session, id, !SignInWatch.isOn(session, id))
            }
            Divider()
            Button("Remove Friend...") { removeFriend(id) }
            Button("Block...") { Blocking.block(session, id, location: "Friends") }
        case .dm(let c):
            Button("Send Instant Message") { account?.openChat(c) }
            if let id = c.recipientIds.first {
                Button("View Profile") { account?.showProfile(id, guildId: nil) }
                copyUsername(id)
            }
            pinButton(c)
            Button("Mark as Read") { session.markRead(c) }
            Button("Open Saved Files") { AutoSaver.reveal(AutoSaver.folder(session, c)) }
            // Only in Recent chats (Favorites rows start with "fav"), and not while it's pinned:
            // closing the chat would take it out of Favorites too.
            if row.id.hasPrefix("c") && !Favorites.isPinned(session, c.id) {
                Button("Remove from Recent") { RowView.closeDm(session, c) }
            }
            if let id = c.recipientIds.first, !session.isBlocked(id), id != session.me?.id {
                Divider()
                if session.relationships[id] == 1 { Button("Remove Friend...") { removeFriend(id) } }
                Button("Block...") { Blocking.block(session, id, location: "DM Channel") }
            }
        case .groupChat(let c), .channel(let c, _, _):
            Button("Open") { account?.openChat(c) }
            pinButton(c)
            Button(Favorites.isFollowed(session, c.id) ? "Stop Notifying Me About Every Message" : "Notify Me About Every Message") {
                Favorites.setFollowed(session, c.id, !Favorites.isFollowed(session, c.id))
            }
            Button("Mark as Read") { session.markRead(c) }
            if c.isGroup { Button("Open Saved Files") { AutoSaver.reveal(AutoSaver.folder(session, c)) } }
        case .guild(let g, _):
            let pinned = Favorites.isServerPinned(session, g.id)
            Button(pinned ? "Unpin Server from Favorites" : "Pin Server to Favorites") { Favorites.setServerPinned(session, g.id, !pinned) }
            Button("Mark Server as Read") { for c in g.channels.values where c.isText { session.markRead(c) } }
        case .pending(let id, let incoming):
            if incoming { Button("Accept") { friendAction(.accept, id) } }
            Button(incoming ? "Ignore" : "Cancel Request") { friendAction(incoming ? .ignore : .cancel, id) }
            Button("View Profile") { account?.showProfile(id, guildId: nil) }
            Button("Send Instant Message") { account?.openChat(userId: id) }
            Divider()
            Button("Block...") { Blocking.block(session, id, location: "Friends") }
        case .voiceUser(let id, let c):
            Button("View Profile") { account?.showProfile(id, guildId: c.guildId) }
            if let call = VoiceManager.shared.current, VoiceManager.shared.isIn(session, c.id), id != session.me?.id {
                Menu("Volume: \(call.volume(id))%") {
                    ForEach([0, 25, 50, 75, 100, 150, 200], id: \.self) { v in Button("\(v)%") { call.setVolume(id, v) } }
                }
            }
        case .voice(let c, _, _):
            if VoiceManager.shared.isIn(session, c.id) { Button("Leave Voice Channel") { VoiceManager.shared.leave() } }
            else { Button("Join Voice Channel") { if let account { VoiceManager.shared.join(account, c) } } }
            Button("Voice Settings...") { VoiceSettingsWindowController.show() }
        default:
            EmptyView()
        }
    }

    private func dmChannel(_ uid: String) -> Channel? {
        session.privateChannels.values.first { $0.isDm && $0.recipientIds == [uid] }
    }

    private func removeFriend(_ id: String) {
        guard confirm("Remove \(session.name(id)) from your friends?", ok: "Remove") else { return }
        Task {
            do { try await session.removeRelationship(id, location: "Friends") }
            catch { showError(Blocking.reason(error)) }
        }
    }

    @ViewBuilder private func copyUsername(_ id: String) -> some View {
        if let name = session.user(id).username {
            Button("Copy Username (\(name))") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(name, forType: .string)
            }
        }
    }

    @ViewBuilder private func pinButton(_ c: Channel) -> some View {
        let pinned = Favorites.isPinned(session, c.id)
        Button(pinned ? "Unpin from Favorites" : "Pin to Favorites") { Favorites.setPinned(session, c.id, !pinned) }
    }

    @ViewBuilder private var content: some View {
        switch row.kind {
        case .group(let key, let title):
            HStack(spacing: 5) {
                Image(systemName: list.collapsed.contains(key) ? "chevron.right" : "chevron.down").font(.system(size: ts(9), weight: .bold))
                Text(title).font(.system(size: ts(12), weight: .bold))
            }
            .foregroundStyle(Theme.groupText)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.group)
        case .friend(let id):
            person(id, unread: dmChannel(id).map { session.isUnread($0) } ?? false, mentions: dmChannel(id).map { session.mentionCount($0.id) } ?? 0)
        case .dm(let c):
            person(c.recipientIds.first, unread: session.isUnread(c), mentions: session.mentionCount(c.id))
        case .groupChat(let c):
            HStack(spacing: 6) {
                Image(systemName: "person.2.fill").foregroundStyle(Color(red: 0.95, green: 0.7, blue: 0.1)).frame(width: 18)
                Text(session.title(c)).font(.system(size: ts(12), weight: session.isUnread(c) ? .bold : .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                badge(session.mentionCount(c.id))
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
        case .guild(let g, let open):
            HStack(spacing: 6) {
                Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: ts(8), weight: .bold)).foregroundStyle(Theme.sub).frame(width: 8)
                if let icon = g.iconUrl(64) {
                    RemoteImage(url: icon, corner: 9).frame(width: 18, height: 18)
                } else {
                    Circle().fill(Theme.accentLight).frame(width: 18, height: 18)
                        .overlay(Text(String(g.name.prefix(1))).font(.system(size: ts(9), weight: .bold)))
                }
                let meId = session.me?.id ?? ""
                let unread = g.channels.values.contains { $0.isText && session.isUnread($0) && g.canView($0, me: meId) }
                Text(g.name).font(.system(size: ts(12), weight: unread ? .bold : .regular)).lineLimit(1)
                    .foregroundStyle(session.isGuildMuted(g.id) ? Theme.sub : Color.primary)
                Spacer(minLength: 0)
                badge(g.channels.keys.reduce(0) { $0 + session.mentionCount($1) })
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
        case .category(let name):
            Text(name).font(.system(size: ts(10), weight: .semibold)).foregroundStyle(Theme.sub)
                .padding(.horizontal, 8).padding(.top, 5).padding(.bottom, 1)
        case .channel(let c, let g, let showGuild):
            HStack(spacing: 4) {
                Text("#").foregroundStyle(Theme.sub)
                Text(c.name ?? "").font(.system(size: ts(12), weight: session.isUnread(c) ? .bold : .regular)).lineLimit(1)
                    .foregroundStyle(session.isMuted(c) ? Theme.sub : Color.primary)
                if showGuild, let g { Text("- " + g.name).font(.system(size: ts(11))).foregroundStyle(Theme.sub).lineLimit(1) }
                if Favorites.isFollowed(session, c.id) { Circle().fill(Theme.accent).frame(width: 5, height: 5) }
                Spacer(minLength: 0)
                badge(session.mentionCount(c.id))
            }
            .font(.system(size: ts(12)))
            .padding(.horizontal, 8).padding(.vertical, 2)
        case .voice(let c, let g, let showGuild):
            let here = VoiceManager.shared.isIn(session, c.id)
            HStack(spacing: 4) {
                Image(systemName: "speaker.wave.2.fill").font(.system(size: ts(10))).foregroundStyle(here ? Theme.activity : Theme.sub)
                Text(c.name ?? "").font(.system(size: ts(12), weight: here ? .bold : .regular)).foregroundStyle(here ? Theme.activity : Color.primary).lineLimit(1)
                if showGuild, let g { Text("- " + g.name).font(.system(size: ts(11))).foregroundStyle(Theme.sub).lineLimit(1) }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 2)
        case .voiceUser(let id, let c):
            if let call = VoiceManager.shared.current, VoiceManager.shared.isIn(session, c.id) { TalkingVoiceUser(session: session, id: id, call: call) }
            else { VoiceUserLabel(session: session, id: id, talking: false) }
        case .pending(let id, let incoming):
            HStack(spacing: 6) {
                // Clicks on the picture and name select / open the chat; the buttons get their own.
                HStack(spacing: 6) {
                    RemoteImage(url: session.user(id).avatarUrl(64), corner: 3).frame(width: 26, height: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(session.name(id)).font(.system(size: ts(12), weight: .semibold)).lineLimit(1)
                        Text(incoming ? "wants to be your friend" : "request sent").font(.system(size: ts(10))).foregroundStyle(Theme.sub)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .modifier(RowClicks(enabled: true, single: { list.click(row) }, double: { list.activate(row) }))
                if incoming {
                    Button("Accept") { friendAction(.accept, id) }
                    Button("Ignore") { friendAction(.ignore, id) }
                } else {
                    Button("Cancel") { friendAction(.cancel, id) }
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 8).padding(.vertical, 4)
        case .note(let text):
            Text(text).font(.system(size: ts(12))).foregroundStyle(Theme.sub).padding(10)
        case .addFriend(let q):
            Label("Add \"\(q)\" as a friend...", systemImage: "person.badge.plus").font(.system(size: ts(12)))
                .foregroundStyle(Theme.accent).padding(.horizontal, 8).padding(.vertical, 5)
        }
    }

    private func person(_ id: String?, unread: Bool, mentions: Int) -> some View {
        let p = session.presence(id)
        return HStack(spacing: 6) {
            StatusIcon(status: p.status, size: 16)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    Text(session.name(id)).font(.system(size: ts(12), weight: unread ? .heavy : .semibold)).lineLimit(1)
                    if let id, SignInWatch.isOn(session, id) {
                        Image(systemName: "bell.fill").font(.system(size: ts(8))).foregroundStyle(Theme.accent).help("You're told when they sign in")
                    }
                }
                // While they type to you, "typing..." takes the place of their status line.
                if session.isTyping(id) {
                    Text("typing...").font(.system(size: ts(11))).italic().foregroundStyle(Theme.accent).lineLimit(1)
                } else if let sum = p.summary, !sum.isEmpty {
                    Text(sum).font(.system(size: ts(11))).foregroundStyle(p.mainActivity != nil ? Theme.activity : Theme.sub).lineLimit(1)
                } else if p.status == "offline", let seen = session.lastSeenDate(id), session.relationships[id ?? ""] == 1 {
                    Text(LastSeen.describe(seen)).font(.system(size: ts(11))).foregroundStyle(Theme.sub).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            badge(unread ? max(mentions, 1) : 0)
            RemoteImage(url: session.user(id).avatarUrl(64), corner: 3).frame(width: 30, height: 30)
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
    }

    @ViewBuilder private func badge(_ n: Int) -> some View {
        if n > 0 {
            Text(n > 99 ? "99+" : "\(n)").font(.system(size: ts(10), weight: .bold)).foregroundStyle(.white)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(Capsule().fill(Color.red))
        }
    }
}

// Someone in a voice channel: a green ring while they talk (in your own call), and whether
// they're deafened, muted or live.
struct VoiceUserLabel: View {
    let session: Session
    let id: String
    let talking: Bool

    static func flag(_ v: VoiceState?) -> String? {
        guard let v else { return nil }
        return v.selfDeaf || v.deaf ? "(deafened)" : v.selfMute || v.mute ? "(muted)" : v.selfStream ? "(live)" : nil
    }

    var body: some View {
        HStack(spacing: 5) {
            RemoteImage(url: session.user(id).avatarUrl(64), corner: 8).frame(width: 16, height: 16)
                .overlay(Circle().stroke(talking ? Color.green : Color.clear, lineWidth: 2))
            Text(session.name(id)).font(.system(size: ts(11), weight: talking ? .bold : .regular)).lineLimit(1)
            if let flag = VoiceUserLabel.flag(session.voiceStates[id]) { Text(flag).font(.system(size: ts(10))).foregroundStyle(Theme.sub) }
        }
        .padding(.horizontal, 8).padding(.vertical, 1)
    }
}

private struct TalkingVoiceUser: View {
    let session: Session
    let id: String
    @ObservedObject var call: VoiceCall

    var body: some View { VoiceUserLabel(session: session, id: id, talking: call.isSpeaking(id)) }
}

struct MentionsButton: View {
    @ObservedObject var alerts: AlertHistory
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(alerts.unseen > 0 ? "Mentions (\(alerts.unseen))" : "Mentions", systemImage: alerts.unseen > 0 ? "bell.badge" : "bell")
                .fontWeight(alerts.unseen > 0 ? .bold : .regular)
        }
        .help("Mentions & notifications (Shift-Cmd-M)")
    }
}
