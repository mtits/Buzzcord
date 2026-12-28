import AppKit
import Combine
import QuickLookThumbnailing
import ServiceManagement
import WebKit

// The modern layout: one window for every account, drawn by the page in ui/ (the same files as on
// Windows). The page asks for things by name (ModernCalls.swift) and is told what changed; it never
// gets the token, a file path, or a way to reach Discord except through this class. The buddy
// lists stay alive but hidden, and the account controllers still do alerts, auto-save and ringing.
@MainActor
final class ModernWindowController: AccountWindowController, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    static var chosen: Bool { Prefs.string("Layout") == "modern" }
    static var available: Bool { ModernPage.files.allSatisfy { ModernPage.file($0) != nil } }

    // One account in this window.
    final class Seat {
        let account: AccountController
        var previews: [String: String] = [:]   // last message text by channel id, for chats seen since start
        var people: Set<String> = []           // everyone the last snapshot named
        var openGuild: String?
        var sent = ""
        var dirty = true
        var watchers: Set<AnyCancellable> = []
        init(_ a: AccountController) { account = a }
        @MainActor var session: Session { account.session }
    }

    weak var app: AppDelegate?
    let web: ModernWeb
    private(set) var seats: [Seat] = []
    // The conversation on screen, with Discord's own messages (edits arrive in pieces).
    private(set) var openSeat: Seat?
    private(set) var openChannel: Channel?
    var open: [String: JObj] = [:]
    var attached: [String: URL] = [:]   // id the page knows -> the file
    var lastTyping = Date.distantPast
    var cameraFor: (session: Session, channel: String, until: Date)?   // Video call: the camera follows once the call is up
    var pasteboard = NSPasteboard.general

    private(set) var pageReady = false
    private(set) var showing = false
    private var outbox: [String] = []
    private var flushing = false, pushing = false
    private var membersDirty = false, callDirty = true, settingsDirty = false
    private var sentCall = "", sentSettings = ""
    private var pending: [(name: String, value: JObj)] = []   // a chat, the inbox or a dialog, asked for before the page was up
    let extras = Extras()   // ModernWindows.swift
    private(set) static weak var current: ModernWindowController?   // while the modern layout is the one in use
    private var watchers: Set<AnyCancellable> = []
    private var callWatch: AnyCancellable?
    private var appearance: NSKeyValueObservation?
    private var closingForGood = false
    var startsAtLogin = false

    init(app: AppDelegate, keepsData: Bool = true) {
        self.app = app
        defer { Self.current = self }
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(ModernPage(), forURLScheme: ModernPage.scheme)
        config.websiteDataStore = keepsData ? .default() : .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = []   // GIFs, which are silent videos
        config.preferences.tabFocusesLinks = true
        config.userContentController.addUserScript(WKUserScript(source: "window.__platform = 'mac'", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        web = ModernWeb(frame: .zero, configuration: config)
        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1120, height: 760)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: min(1120, screen.width), height: min(760, screen.height - 30)),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Buzzcord"
        w.contentMinSize = NSSize(width: 420, height: 420)
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        super.init(window: w)
        w.delegate = self
        w.contentView = web
        w.initialFirstResponder = web
        w.center()
        if keepsData { w.setFrameAutosaveName("Modern") }

        config.userContentController.add(Weak(self), name: "host")
        web.navigationDelegate = self
        web.uiDelegate = self
        web.pageZoom = TextSize.scale
        web.canTake = { [weak self] in self?.canAttach ?? false }
        web.onDrag = { [weak self] over in self?.event("drag", over) }
        web.onDropFiles = { [weak self] urls in Task { await self?.give(urls) } }
        appearance = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.paper(); self?.event("theme", ModernWindowController.dark) }
        }
        paper()

        VoiceManager.shared.$current.sink { [weak self] c in
            guard let self else { return }
            self.callWatch = c?.objectWillChange.sink { [weak self] _ in self?.callChanged() }
            self.callChanged()
            // $current speaks before it changes.
            DispatchQueue.main.async { self.startCamera() }
        }.store(in: &watchers)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.settingsChanged() }.store(in: &watchers)
        web.load(URLRequest(url: ModernPage.start))
    }

    required init?(coder: NSCoder) { fatalError() }

    static var dark: Bool { NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    // What shows before the page has drawn, and past its edges.
    private func paper() {
        let c = Self.dark ? NSColor(srgbRed: 0x1C / 255, green: 0x19 / 255, blue: 0x25 / 255, alpha: 1) : .white
        window?.backgroundColor = c
        web.underPageBackgroundColor = c
    }

    // MARK: - accounts

    func seat(_ s: Session) -> Seat? { seats.first { $0.session === s } }

    func attach(_ a: AccountController) {
        let seat = Seat(a), s = a.session
        seats.append(seat)
        let dirty: () -> Void = { [weak self, weak seat] in seat?.dirty = true; self?.touch() }
        s.$revision.dropFirst().sink { _ in dirty() }.store(in: &seat.watchers)
        s.$connectionState.dropFirst().sink { _ in dirty() }.store(in: &seat.watchers)
        a.alerts.$entries.dropFirst().sink { _ in dirty() }.store(in: &seat.watchers)
        s.$memberRevision.dropFirst().sink { [weak self, weak seat] _ in
            guard let self, seat === self.openSeat else { return }
            self.membersDirty = true
            self.touch()
        }.store(in: &seat.watchers)
        if account == nil { account = a }
        sendAccounts()
        touch()
    }

    func detach(_ a: AccountController) {
        guard let seat = seat(a.session) else { return }
        if seat === openSeat { leaveChat() }
        seats.removeAll { $0 === seat }
        if account === a { account = seats.first?.account }
        sendAccounts()
    }

    // Not while the accounts are still being read: none yet isn't none.
    func sendAccounts() { if app?.starting != true || !seats.isEmpty { event("accounts", seats.map { $0.session.tokenKey }) } }

    // As the app has them, after one was dragged to another place.
    func sortSeats() {
        let order = (app?.accounts ?? []).map { ObjectIdentifier($0) }
        func place(_ s: Seat) -> Int { order.firstIndex(of: ObjectIdentifier(s.account)) ?? order.count }
        seats.sort { place($0) < place($1) }
        sendAccounts()
    }

    // MARK: - what the sessions tell (see AccountController)

    // Signed in again after a lost connection: the chat on screen may have missed messages.
    func ready(_ s: Session) { if openSeat?.session === s { event("again", JNull) } }

    func presence(_ s: Session, _ userId: String) {
        guard let seat = seat(s) else { return }
        if seat.people.contains(userId) { seat.dirty = true }
        if seat === openSeat && openChannel?.guildId != nil { membersDirty = true }
        touch()
    }

    func created(_ s: Session, _ m: JObj) {
        guard let seat = seat(s), let cid = m.str("channel_id"), let id = m.str("id"), let c = s.findChannel(cid) else { return }
        let by = m.obj("author")?.str("id"), mine = by != nil && by == s.me?.id
        if c.isPrivate || Favorites.isPinned(s, cid) || seat.openGuild == c.guildId || s.mentionCount(cid) > 0 {
            seat.previews[cid] = s.isBlocked(by) ? "Blocked message" : (mine ? "You: " : c.isDm || by == nil ? "" : s.name(by) + ": ") + ModernModel.plain(s, m)
        }
        event("stoptyping", ModernModel.obj(["key": s.tokenKey, "channel": cid, "user": by]))
        seat.dirty = true
        touch()
        if !mine && c.isPrivate && !s.isBlocked(by) && m.str("content") == ChatWindowController.buzzText && showing && Notifier.decide(for: s).sound && !Notifier.paused { shake() }
        guard seat === openSeat, cid == openChannel?.id else { return }
        open[id] = m
        event("message", ModernModel.message(s, m))
    }

    func updated(_ s: Session, _ m: JObj) {
        guard openSeat?.session === s, let id = m.str("id"), let old = open[id] else { return }
        change(old.merging(m) { $1 })   // updates can be partial
    }

    func deleted(_ s: Session, _ cid: String, _ mid: String) {
        if openSeat?.session === s && cid == openChannel?.id && open.removeValue(forKey: mid) != nil { event("gone", mid) }
    }

    func reaction(_ s: Session, _ t: String, _ d: JObj) {
        guard openSeat?.session === s, let me = s.me, var m = open[d.str("message_id") ?? ""] else { return }
        Session.applyReaction(&m, t, d, myId: me.id)
        change(m)
    }

    private func change(_ m: JObj) {
        guard let s = openSeat?.session, let id = m.str("id") else { return }
        open[id] = m
        event("edit", ModernModel.message(s, m))
    }

    func typing(_ s: Session, _ cid: String, _ uid: String) {
        // Server channels only when they're open: big servers type all the time.
        guard uid != s.me?.id, s.privateChannels[cid] != nil || (openSeat?.session === s && cid == openChannel?.id) else { return }
        event("typing", ["key": s.tokenKey, "channel": cid, "user": uid, "name": s.name(uid)])
    }

    // MARK: - telling the page

    // Lines wait here and go out together. Nothing goes before the page asked for "ready" or while
    // the window is hidden; then the open chat's news waits for it to come back.
    func post(_ line: String) {
        guard pageReady else { return }
        outbox.append(line)
        if !showing && outbox.count > 300 {
            // A busy chat behind a hidden window: the page asks for what it missed instead.
            outbox.removeAll { ["ev|message|", "ev|edit|", "ev|gone|"].contains(where: $0.hasPrefix) }
            if !outbox.contains("ev|again|null") { outbox.append("ev|again|null") }
        }
        guard showing, !flushing else { return }
        flushing = true
        DispatchQueue.main.async { [weak self] in self?.flush() }
    }

    private func flush() {
        flushing = false
        guard pageReady, showing, !outbox.isEmpty else { return }
        let all = outbox.joined(separator: "\n")
        outbox.removeAll()
        web.evaluateJavaScript("__receive(" + Json.js(all) + ")")
    }

    func event(_ name: String, _ value: Any) {
        if !showing && ["typing", "stoptyping", "drag"].contains(name) { return }
        post("ev|" + name + "|" + ModernPage.json(value))
    }

    // Whatever changed since the last look, at most three times a second.
    func touch() {
        guard pageReady, showing, !pushing else { return }
        pushing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.pushing = false
            self?.push()
        }
    }

    private func push() {
        guard pageReady, showing else { return }
        for seat in seats where seat.dirty { sendState(seat) }
        if callDirty {
            callDirty = false
            let json = ModernPage.json(ModernModel.call(VoiceManager.shared.current) ?? JNull)
            if json != sentCall { sentCall = json; post("ev|call|" + json) }
        }
        if membersDirty, let s = openSeat?.session, let c = openChannel {
            membersDirty = false
            event("members", ModernModel.members(s, c) ?? JNull)
        }
        if settingsDirty {
            settingsDirty = false
            let json = ModernPage.json(settings)
            if json != sentSettings { sentSettings = json; post("ev|settings|" + json) }
        }
    }

    func sendState(_ seat: Seat) {
        seat.dirty = false
        let o = ModernModel.account(seat.session, alerts: seat.account.alerts.unseen, previews: seat.previews, openGuild: seat.openGuild)
        if let people = o.obj("people") { seat.people = Set(people.keys) }
        let json = ModernPage.json(o)
        guard json != seat.sent else { return }
        seat.sent = json
        post("ev|state|" + json)
    }

    private func callChanged() {
        callDirty = true
        for seat in seats { seat.dirty = true }
        touch()
    }

    func startCamera() {
        guard let want = cameraFor, let call = VoiceManager.shared.current else { return }
        cameraFor = nil
        if want.until > Date(), VoiceManager.shared.isIn(want.session, want.channel), !call.cameraOn { CallWindow.open(call, .camera) }
    }

    func settingsChanged() { settingsDirty = true; touch() }

    func sendSettings() { settingsDirty = true; push() }

    // The page has just started, or started over after a crash or a reload.
    func begin() -> JObj {
        pageReady = true
        outbox.removeAll()
        callDirty = true
        sentCall = ""
        leaveChat()
        sendAccounts()
        for seat in seats { seat.sent = ""; sendState(seat) }
        touch()
        for p in pending { event(p.name, p.value) }
        pending = []
        askAgain()
        startsAtLogin = SMAppService.mainApp.status == .enabled
        let now = settings
        sentSettings = ModernPage.json(now)
        return ["settings": now, "dark": Self.dark, "starting": app?.starting == true && seats.isEmpty]
    }

    // MARK: - the window

    // Hidden or minimized, nothing is drawn, so nothing is sent; the page catches up when shown.
    func look() { setShowing(window.map { $0.isVisible && !$0.isMiniaturized } ?? false) }

    func setShowing(_ now: Bool) {
        guard now != showing else { return }
        showing = now
        if now { startsAtLogin = SMAppService.mainApp.status == .enabled; settingsDirty = true; push(); flush() } else { stopMic(); caught(nil) }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { look() }
    func windowDidMiniaturize(_ notification: Notification) { look() }
    func windowDidDeminiaturize(_ notification: Notification) { look() }

    func show() {
        AppDelegate.bringForward(window)
        window?.makeFirstResponder(web)
        look()
    }

    func showAccount(_ s: Session) {
        show()
        event("account", s.tokenKey)
    }

    func openChat(_ s: Session, _ channelId: String) {
        show()
        ask("open", ["key": s.tokenKey, "channel": channelId])
    }

    // The page's own Unread / Mentions / Notifications panel. s: nil keeps the account on screen.
    func showInbox(_ s: Session?, _ tab: String) {
        show()
        ask("inbox", ModernModel.obj(["key": s?.tokenKey, "tab": tab]))
    }

    func ask(_ name: String, _ value: JObj) {
        if pageReady { event(name, value); return }
        pending.removeAll { $0.name == name }
        pending.append((name, value))
    }

    // Someone's profile, in the panel on the right.
    func showPerson(_ s: Session, _ id: String) {
        show()
        ask("person", ["key": s.tokenKey, "id": id])
    }

    // The menu bar's commands that only the page can do (ACTS in ui/app.js).
    enum Act: String, CaseIterable { case jump, find, search, info, add, older, next, previous, voice, hotkey, arrange, presence, status, blocked, me }

    func act(_ a: Act) {
        show()
        event("act", a.rawValue)
    }

    var isInFront: Bool { window?.isKeyWindow == true && NSApp.isActive }

    // The chat is on screen and this window is in front: its messages count as seen.
    func isReading(_ s: Session, _ channelId: String) -> Bool { openSeat?.session === s && openChannel?.id == channelId && isInFront }

    func setBadge(_ n: Int) { window?.title = n > 0 ? "(\(n)) Buzzcord" : "Buzzcord" }

    // Closing the window only hides it, like the buddy lists: still signed in.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if closingForGood { return true }
        sender.orderOut(nil)
        look()
        return false
    }

    func closeForGood() {
        closingForGood = true
        if Self.current === self { Self.current = nil }
        stopWindows()
        for q in extras.questions { reply(q.id, false) }
        leaveChat()
        seats.removeAll()
        watchers.removeAll()
        callWatch = nil
        appearance = nil
        web.stopLoading()
        web.configuration.userContentController.removeAllScriptMessageHandlers()
        window?.setFrameAutosaveName("")   // the next one takes the name, and with it the size
        window?.close()
        showing = false
        pageReady = false
    }

    private func shake() {
        if let w = window, !w.styleMask.contains(.fullScreen) { ChatWindowController.shake(w) }
        Notifier.play("Sosumi")
    }

    // MARK: - the open chat

    func enterChat(_ seat: Seat, _ c: Channel) {
        if seat === openSeat && c === openChannel { return }
        leaveChat()
        openSeat = seat
        openChannel = c
        lastTyping = .distantPast
        if c.guildId != nil { ModernModel.rememberChannel(seat.session, c); seat.session.subscribeMembers(c) }
    }

    func leaveChat() {
        if let c = openChannel, c.guildId != nil { openSeat?.session.unsubscribeMembers(c) }
        openSeat = nil
        openChannel = nil
        open.removeAll()
        attached.removeAll()
    }

    // MARK: - files to send

    private var canAttach: Bool { openChannel.map { openSeat?.session.canSend($0) ?? false } ?? false }

    // Checks new files against Discord's limits and gives the page an id for each one, never the
    // path: only files picked, pasted or dropped here can be sent.
    func attach(_ urls: [URL]) async -> JObj {
        guard let s = openSeat?.session, let c = openChannel else { return ["files": [Any](), "notes": [Any]()] }
        let files = Uploads.candidates(urls)
        let check = Uploads.check(existing: attached.count, files.map(\.file), s.uploadContext(c))
        var list: [JObj] = []
        let taken = check.accepted.map { (id: UUID().uuidString, url: files[$0].url, file: files[$0].file) }
        for t in taken { attached[t.id] = t.url }
        for t in taken {
            list.append(ModernModel.obj(["id": t.id, "name": t.file.name, "size": Uploads.size(t.file.size), "thumb": await Self.thumbnail(t.url)]))
        }
        return ["files": list, "notes": check.notes]
    }

    func give(_ urls: [URL]) async { event("files", await attach(urls)) }

    // The picture or a video frame, as Quick Look draws it; nil for other files (the page has an icon).
    private static func thumbnail(_ url: URL) async -> String? {
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 96, height: 96), scale: 1, representationTypes: .thumbnail)
        guard let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req),
              let png = NSBitmapImageRep(cgImage: rep.cgImage).representation(using: .png, properties: [:]) else { return nil }
        return "data:image/png;base64," + png.base64EncodedString()
    }

    // The same rules as the classic chat window (InputTextView.paste). Words go back to the page as text.
    func paste() async -> JObj {
        let pb = pasteboard, items = (pb.pasteboardItems ?? []).map { $0.types.map(\.rawValue) }, text = pb.string(forType: .string), chat = openChannel
        var urls: [URL] = []
        switch PastePick.choose(items, text: text, imageSrc: PastePick.imageSrc(pb.string(forType: .html)), canMakeImage: { NSImage.canInit(with: pb) }) {
        case .files: urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        case .data(let want): urls = PastePick.save(pb, want)
        case .remote(let src, let want):
            // The pasteboard's own copy is saved now: it may have changed by the time the original is here.
            urls = PastePick.save(pb, want)
            if let data = await PastePick.fetchOriginal(src), let url = PastePick.saveOriginal(data) { urls = [url] }
            if chat !== openChannel { return ["files": [Any](), "notes": [Any]()] }   // another chat was opened meanwhile
        case .imageFallback: urls = PastePick.saveImageFallback(pb).map { [$0] } ?? []
        case .text: break
        }
        if urls.isEmpty { return ModernModel.obj(["files": [Any](), "notes": [Any](), "text": text]) }
        return await attach(urls)
    }

    // MARK: - the page

    // WebKit keeps its message handler for as long as the page lives; this lets the window go.
    private final class Weak: NSObject, WKScriptMessageHandler {
        weak var to: ModernWindowController?
        init(_ to: ModernWindowController) { self.to = to }
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) { to?.userContentController(c, didReceive: message) }
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.protocol == ModernPage.scheme,
              let text = message.body as? String, let m = Json.parse(Data(text.utf8)) as? JObj, let fn = m.str("fn") else { return }
        Task { [weak self] in
            var result: Any
            do { result = try await self?.answer(fn, Args(m.arr("args") ?? [])) ?? JNull } catch {
                Log.write("modern \(fn): \(error.localizedDescription)")
                result = ["error": error.localizedDescription]
            }
            self?.post("ret|\(m.long("id"))|" + ModernPage.json(result))
        }
    }

    // The page never leaves the app: links open in the normal browser.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url?.absoluteString ?? ""
        let ours = url.hasPrefix(ModernPage.origin)
        decisionHandler(ours ? .allow : .cancel)
        if !ours { openWeb(url) }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        openWeb(action.request.url?.absoluteString ?? "")
        return nil
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) { decisionHandler(.deny) }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Log.write("modern page: its process stopped; loading it again")
        pageReady = false
        stopWindows()
        webView.load(URLRequest(url: ModernPage.start))
    }

    var openWeb: (String) -> Void = { openExternal($0) }   // http and https only

    // MARK: - menu bar

    override func addFriend(_ sender: Any?) { act(.add) }
    override func showAlerts(_ sender: Any?) { showInbox(accountSession, "mentions") }
    override func showMyProfile(_ sender: Any?) { act(.me) }
    override func showBlocked(_ sender: Any?) { act(.blocked) }
    override func setStatusMessage(_ sender: Any?) { act(.status) }

    @objc func focusSearch(_ sender: Any?) { act(.find) }
    @objc func searchMessages(_ sender: Any?) { act(.search) }
    @objc func loadOlderMenu(_ sender: Any?) { act(.older) }
    @objc func toggleMembers(_ sender: Any?) { act(.info) }
    @objc func sendFile(_ sender: Any?) { Task { if let urls = await pick() { await give(urls) } } }
    @objc func buzz(_ sender: Any?) { if let k = accountSession?.tokenKey, let c = openChannel { fromMenu("buzz", k, c.id) } }
    @objc func openSaved(_ sender: Any?) { if let s = openSeat?.session, let c = openChannel { AutoSaver.reveal(AutoSaver.folder(s, c)) } }
    @objc func togglePin(_ sender: Any?) { if let s = openSeat?.session, let c = openChannel { Favorites.setPinned(s, c.id, !Favorites.isPinned(s, c.id)) } }
    @objc func toggleFollow(_ sender: Any?) { if let s = openSeat?.session, let c = openChannel { Favorites.setFollowed(s, c.id, !Favorites.isFollowed(s, c.id)) } }

    @objc func call(_ sender: Any?) {
        guard let a = openSeat?.account, let c = openChannel else { return }
        if VoiceManager.shared.isIn(a.session, c.id) { VoiceManager.shared.leave() } else { VoiceManager.shared.join(a, c) }
    }

    @objc func toggleOnTop(_ sender: Any?) { window?.level = window?.level == .floating ? .normal : .floating }

    private func fromMenu(_ fn: String, _ args: Any...) {
        Task { do { _ = try await answer(fn, Args(args)) } catch { showError(error.localizedDescription) } }
    }

    func pick() async -> [URL]? {
        guard let window else { return nil }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.title = "Send files"
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }

    override func validateExtra(_ item: NSMenuItem) -> Bool {
        let s = openSeat?.session, c = openChannel
        switch item.action {
        case #selector(searchMessages(_:)), #selector(loadOlderMenu(_:)): return c != nil
        case #selector(toggleMembers(_:)):
            item.state = Prefs.bool("ShowMembers", true) ? .on : .off
            return c != nil
        case #selector(sendFile(_:)): return canAttach
        case #selector(buzz(_:)): return c?.isPrivate == true && canAttach
        case #selector(openSaved(_:)): return c?.isPrivate == true
        case #selector(call(_:)):
            item.title = c.map { c in s.map { VoiceManager.shared.isIn($0, c.id) } ?? false } == true ? "Hang Up" : "Call"
            return c?.isPrivate == true
        case #selector(togglePin(_:)):
            item.title = c.map { c in s.map { Favorites.isPinned($0, c.id) } ?? false } == true ? "Unpin from Favorites" : "Pin to Favorites"
            return c != nil
        case #selector(toggleFollow(_:)):
            item.state = c.map { c in s.map { Favorites.isFollowed($0, c.id) } ?? false } == true ? .on : .off
            return c.map { !$0.isDm } ?? false
        case #selector(toggleOnTop(_:)): item.state = window?.level == .floating ? .on : .off
        default: break
        }
        return true
    }
}
