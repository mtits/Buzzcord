import WebKit
import XCTest
@testable import Buzzcord

// The modern layout from end to end: the real page in a real web view, driven through the same
// window controller the app uses, with the demo's made-up accounts (ModernDemo) and Discord stood
// in for. The window is see-through and this process can't come to the front.
@MainActor
final class ModernPageTests: XCTestCase {
    private var app: AppDelegate!
    private var m: ModernWindowController!
    private var asked: [(method: String, path: String, body: Any?)] = []
    private var saved: [String: Any?] = [:]
    private var keychain: [[String]] = []   // what would have been saved there

    override func setUp() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        keep(["Layout", "Sounds", "Banners", "AutoSaveDMs", "AutoSaveGroups", "ArchiveChats", "Theme", "SendTyping", "ShowMembers", "Modern.Tab", "AlertsPausedUntil", "QuietWhileGaming",
              "NoticeAccepted", "GroupOrder", "VoicePushToTalk", "VoicePttKey", "VoiceSensitivity", "VoiceGain", "VoiceJoinMuted", "ShortcutOff", "ShortcutKeyCode", "ShortcutModifiers", "ShortcutKey"])
        Prefs.set("NoticeAccepted", true)
        for k in ["Sounds", "Banners", "AutoSaveDMs", "AutoSaveGroups", "ArchiveChats"] { Prefs.set(k, false) }
        keychain = []
        Accounts.saving = { [weak self] in self?.keychain.append($0) }
        app = AppDelegate()
        m = app.startModern(keepsData: false)
        m.window?.alphaValue = 0
        ModernDemo.fill(app)
        ModernDemo.sessions = app.accounts
        let answer = Api.stub
        Api.stub = { [weak self] method, path, body in
            self?.asked.append((method, path, body))
            return try answer?(method, path, body)
        }
    }

    override func tearDown() async throws {
        m.closeForGood()
        for a in app.accounts { a.close() }
        app = nil
        m = nil
        Api.stub = nil
        Accounts.saving = nil
        ModernDemo.sessions = []
        for (k, v) in saved { Prefs.set(k, v) }
        for k in Prefs.d.dictionaryRepresentation().keys where k.contains(".demo-robin") || k.contains(".demo-work") { Prefs.set(k, nil) }
    }

    private func keep(_ keys: [String]) { for k in keys { saved[k] = Prefs.d.object(forKey: k) } }

    @discardableResult private func js(_ code: String) async throws -> Any? {
        try await m.web.callAsyncJavaScript("return await (async () => { \(code) })()", contentWorld: .page)
    }

    private func until(_ code: String, _ what: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<100 {
            if (try? await js("return !!(\(code))")) as? Bool == true { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("never happened: " + what, file: file, line: line)
    }

    private func pageUp() async throws {
        for _ in 0..<100 where !m.pageReady { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(m.pageReady, "the page never asked for its state")
        try await until("acc() && acc().ready && document.querySelector('#side .row')", "the list")
    }

    private func openMia() async throws {
        try await js("openChat(S.cur, '\(ModernDemo.dm)')")
        try await until("CV && CV.c && document.querySelectorAll('.msg').length === 5", "Mia's five messages")
    }

    private var robin: Session { app.accounts[0].session }

    // MARK: - the page and what it may do

    func testBothAccountsAndTheirChats() async throws {
        try await pageUp()
        let r = try await js("""
            return { platform: document.documentElement.dataset.platform, accounts: S.order, names: [...document.querySelectorAll('#side .name')].map(n => n.textContent),
              title: document.querySelector('#side').textContent.includes('last seen 2 h ago') }
            """) as? JObj
        XCTAssertEqual(r?.str("platform"), "mac")
        XCTAssertEqual(r?.strs("accounts"), ["demo-robin", "demo-work"])
        let names = r?.strs("names") ?? []
        for n in ["Harbor Club", "Mia", "Boat trip", "Juno"] { XCTAssertTrue(names.contains(n), "\(n) isn't in \(names)") }
        XCTAssertEqual(r?.bool("title"), true, "a friend who left says when they were last here")
    }

    // Everything the host says, over a session that touches each part, holds neither the token nor a path.
    func testTokenAndPathsNeverReachThePage() async throws {
        try await pageUp()
        let file = try scratch("harbor-notes.txt", Data("hello".utf8))
        try await js("window.__all = ''; const r = window.__receive; window.__receive = t => { window.__all += t; r(t); }; S.accounts.forEach(a => 0); await host('ready')")
        try await until("acc() && acc().ready", "the state again")
        try await openMia()
        await m.give([file])
        try await js("""
            const k = S.cur;
            await host('person', k, '\(ModernDemo.mia)'); await host('about', k, '\(ModernDemo.mia)', '\(ModernDemo.server)'); await host('unread'); await host('alerts', k);
            await host('audio'); await host('hotkey'); await host('presence'); await host('links'); await host('order', k, k, 'demo-work'); await host('mentions', k, null);
            await host('guild', k, '\(ModernDemo.server)'); await host('open', k, '\(ModernDemo.general)'); await host('history', k, '\(ModernDemo.general)', '', '');
            await host('find', k, 'clips'); await host('set', 'theme', 'system'); await host('search', k, '\(ModernDemo.dm)', 'sunset', false, 0);
            """)
        let all = try await js("return window.__all + document.documentElement.outerHTML + JSON.stringify(S.settings) + JSON.stringify([...S.accounts.values()])") as? String ?? ""
        XCTAssertGreaterThan(all.count, 20_000)
        XCTAssertTrue(all.contains("harbor-notes.txt") && all.contains("demo-robin"), "the recording works")
        XCTAssertFalse(all.contains("made.up"), "the token")
        XCTAssertFalse(all.contains(NSHomeDirectory()), "the home folder")
        XCTAssertFalse(all.contains(file.deletingLastPathComponent().path), "where a file is")
        XCTAssertFalse(all.contains("proxy_url") || all.contains("recipient_ids"), "Discord's own data")
    }

    func testThePageHasNoNetworkAndOnlyItsOwnFiles() async throws {
        try await pageUp()
        let r = try await js("""
            const blocked = []; addEventListener('securitypolicyviolation', e => blocked.push(e.effectiveDirective));
            const tries = {};
            for (const u of ['https://discord.com/api/v9/users/@me', 'buzzcord-ui://app/core.js']) tries[u] = await fetch(u).then(() => 'reached', () => 'refused');
            const s = document.createElement('script'); s.textContent = 'window.__ran = 1'; document.head.append(s);
            const i = new Image(); i.src = 'https://example.com/a.png'; await new Promise(ok => { i.onerror = ok; });
            document.body.insertAdjacentHTML('beforeend', '<button id=evil onclick="window.__ran = 2">x</button>'); evil.click(); evil.remove();
            await new Promise(ok => setTimeout(ok, 50));
            return { tries: Object.values(tries), ran: window.__ran || 0, blocked, styled: getComputedStyle(document.body).display };
            """) as? JObj
        XCTAssertEqual(r?.strs("tries"), ["refused", "refused"])
        XCTAssertEqual(r?.long("ran"), 0, "a script that isn't one of the files ran")
        XCTAssertTrue(r?.strs("blocked").contains("img-src") == true, "a picture from anywhere but Discord: \(r?.strs("blocked") ?? [])")
        XCTAssertEqual(r?.str("styled"), "grid", "the page's own style sheet loaded")
        for f in ["dev.html", "dev-mock.js", "call.html", "../LICENSE"] { XCTAssertNil(ModernPage.file(f), f) }
    }

    func testLinksOpenInTheBrowserAndThePageStays() async throws {
        var opened: [String] = []
        m.openWeb = { opened.append($0) }
        try await pageUp()
        try await js("""
            const a = document.createElement('a'); a.href = 'https://example.com/one'; document.body.append(a); a.click(); a.remove();
            window.open('https://example.com/two'); host('openUrl', 'https://example.com/three');
            """)
        try await until("true", "a moment")
        try? await js("location.href = 'https://example.com/four'")
        for _ in 0..<40 where opened.count < 4 { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(Set(opened), ["https://example.com/one", "https://example.com/two", "https://example.com/three", "https://example.com/four"])
        XCTAssertEqual(m.web.url?.absoluteString, ModernPage.start.absoluteString)
        try await until("acc().ready", "the page still works")
    }

    // MARK: - a conversation

    func testWriteEditReactAndDelete() async throws {
        try await pageUp()
        try await openMia()
        let first = try await js("return { divider: !!document.querySelector('.divider'), picture: document.querySelector('.frame img').src.slice(0, 10), start: document.querySelector('.service').textContent }") as? JObj
        XCTAssertEqual([first?.bool("divider"), first?.str("picture") == "data:image"], [true, true])

        try await js("composer.text.value = 'on my **way**'; composer.text.oninput(); document.querySelector('.sendb').click()")
        try await until("[...document.querySelectorAll('.msg.out .text')].some(t => t.textContent === 'on my way' && t.querySelector('b,strong'))", "the sent message, drawn")
        XCTAssertEqual(asked.filter { $0.method == "POST" && $0.path == "/channels/500/typing" }.count, 1, "typing was sent once")
        let sent = try XCTUnwrap(asked.last { $0.method == "POST" && $0.path == "/channels/500/messages" }?.body as? JObj)
        XCTAssertEqual(sent.str("content"), "on my **way**")

        let id = try XCTUnwrap(m.open.values.first { $0.str("content") == "on my **way**" }?.str("id"))
        try await js("await host('edit', S.cur, '500', '\(id)', 'almost there')")
        try await until("[...document.querySelectorAll('.msg.out .text')].some(t => t.textContent === 'almost there')", "the edit")
        robin.inject("MESSAGE_REACTION_ADD", ["user_id": ModernDemo.mia, "channel_id": "500", "message_id": id, "emoji": ["name": "👍"]])
        try await until("[...document.querySelectorAll('.msg.out')].at(-1).textContent.includes('👍')", "Mia's reaction")
        try await js("await host('react', S.cur, '500', '\(id)', '👍', true)")
        XCTAssertEqual(asked.last.map { $0.method + " " + $0.path }, "PUT /channels/500/messages/\(id)/reactions/%F0%9F%91%8D/@me?location=Message&type=0")
        try await js("await host('delete', S.cur, '500', '\(id)')")
        try await until("![...document.querySelectorAll('.text')].some(t => t.textContent === 'almost there')", "the message gone")

        robin.inject("TYPING_START", ["channel_id": "500", "user_id": ModernDemo.mia])
        try await until("document.querySelector('.chead').textContent.includes('typing')", "Mia typing")
        // BUZZ goes out as text everyone can read, and one that comes in is drawn as a BUZZ.
        try await js("await host('buzz', S.cur, '500')")
        XCTAssertEqual((asked.last { $0.path == "/channels/500/messages" }?.body as? JObj)?.str("content"), ChatWindowController.buzzText)
        try await until("document.querySelectorAll('.buzzed').length === 1", "the BUZZ you sent")
        robin.inject("MESSAGE_CREATE", ["id": Snowflake.now(), "channel_id": "500", "type": 0, "content": ChatWindowController.buzzText, "author": ["id": ModernDemo.mia, "username": "mia"]])
        try await until("document.querySelectorAll('.buzzed').length === 2", "both BUZZes")
    }

    func testBlockedMessagesAreFolded() async throws {
        try await pageUp()
        try await js("openChat(S.cur, '\(ModernDemo.group)')")
        try await until("CV && CV.c && document.querySelectorAll('.msg').length >= 2", "the group")
        try await until("[...document.querySelectorAll('.msgs button')].some(b => b.textContent === 'Blocked message' && b.nextSibling.hidden && b.nextSibling.textContent.includes('says who'))", "the blocked person's message folded away")
    }

    func testUnsentTextIsKeptForEachChat() async throws {
        try await pageUp()
        try await openMia()
        try await js("composer.text.value = 'half a thou'; composer.text.oninput(); openChat(S.cur, '\(ModernDemo.group)')")
        try await until("CV && CV.id === '\(ModernDemo.group)' && CV.c", "the group")
        XCTAssertEqual(Drafts.get(robin, ModernDemo.dm), "half a thou")
        let there = try await js("return composer.text.value") as? String
        XCTAssertEqual(there, "", "it doesn't follow you to another chat")
        try await js("openChat(S.cur, '\(ModernDemo.dm)')")
        try await until("CV && CV.c && composer.text.value === 'half a thou'", "the text back")
    }

    func testReadingMarksItRead() async throws {
        try await pageUp()
        let c = try XCTUnwrap(robin.findChannel(ModernDemo.dm))
        XCTAssertTrue(robin.isUnread(c))
        try await js("await host('read', S.cur, '\(ModernDemo.dm)')")
        XCTAssertFalse(robin.isUnread(c))
        XCTAssertTrue(asked.contains { $0.path.hasPrefix("/channels/500/messages/") && $0.path.hasSuffix("/ack") }, "Discord was told")
        try await until("!acc().chats.find(c => c.id === '500').unread", "the list")
        XCTAssertFalse(m.isReading(robin, ModernDemo.dm), "a window that isn't in front isn't being read")
    }

    // MARK: - inbox, servers, menus

    func testServerMembersInboxAndMenuCommands() async throws {
        try await pageUp()
        try await js("openServer(acc(), '\(ModernDemo.server)'); openChat(S.cur, '\(ModernDemo.general)')")
        try await until("CV && CV.c && document.querySelectorAll('.msg').length === 5 && document.querySelectorAll('.chrow').length >= 4", "the channel and its server")
        try await until("document.querySelector('#side').textContent.includes('Live')", "who's sharing in the voice channel")
        m.act(.info)   // this window is too narrow for it to open by itself
        ModernDemo.sendMembers(robin)
        try await until("document.querySelector('#info').textContent.includes('3 online of 40')", "the member list")

        m.event("inbox", ["key": "demo-robin", "tab": "unread"])
        try await until("document.querySelectorAll('.layer .inrow').length === 3 && document.querySelector('.layer').textContent.includes('five of us tonight?')", "three unread chats with their messages")
        try await js("document.querySelector('.layer').close?.(); document.querySelectorAll('.layer').forEach(l => l.remove())")
        m.event("inbox", ["key": "demo-robin", "tab": "mentions"])
        try await until("document.querySelector('.layer') && document.querySelector('.layer').textContent.includes('look at this')", "the mention")
        try await js("document.querySelectorAll('.layer').forEach(l => l.close ? l.close() : l.remove())")

        try await until("!document.querySelector('.layer')", "the inbox closed")
        m.act(.jump)
        try await until("document.activeElement === searchBox", "Jump to a Chat puts you in the search box")
        try await js("searchBox.value = 'clip'; searchBox.oninput()")
        try await until("[...document.querySelectorAll('#side .name')].some(n => n.textContent === 'clips')", "a channel found by name")
        XCTAssertEqual(m.accountSession === robin, true, "the menu bar works on the account on screen")
        try await js("switchTo('demo-work')")
        for _ in 0..<40 where m.accountSession === robin { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(m.accountSession === app.accounts[1].session)
    }

    func testSearchPicturesAndProfile() async throws {
        try await pageUp()
        try await openMia()
        try await js("document.querySelector('.frame').click()")
        try await until("document.querySelector('.viewer .stage img')", "the picture viewer")
        try await js("document.querySelectorAll('.layer').forEach(l => l.close())")
        m.act(.search)
        try await until("document.querySelector('#info input[type=search]')", "message search")
        try await js("const q = document.querySelector('#info input[type=search]'); q.value = 'ridge'; q.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter' }))")
        try await until("document.querySelectorAll('.hit').length === 1 && document.querySelector('.hit').textContent.includes('sunset from the ridge')", "one result")
        try await js("showPerson(acc(), '\(ModernDemo.mia)')")
        try await until("document.querySelector('#info').textContent.includes('Playing Star Courier') && document.querySelector('#info').textContent.includes('In a convoy (2 of 5)')", "Mia's card with her game")
    }

    // The bar under the list, from a call that never connects: no microphone, camera or network.
    func testVoiceBar() async throws {
        try await pageUp()
        let call = VoiceCall(session: robin, channel: try XCTUnwrap(robin.findChannel("914")))
        let json = try XCTUnwrap(ModernModel.call(call))
        XCTAssertEqual(json.objs("people").map { $0.str("name") }, ["Robin", "Mia", "Otto"])
        m.event("call", json)
        try await until("!document.querySelector('.callbox').hidden && document.querySelectorAll('.callbtns button').length === 5", "the bar with mute, deafen, camera, share and hang up")
        let r = try await js("return { title: document.querySelector('.calltitle .name').textContent, people: document.querySelectorAll('.cp').length, muted: document.querySelectorAll('.cp i').length }") as? JObj
        XCTAssertEqual(r?.str("title"), "#Lounge — Harbor Club")
        XCTAssertEqual([r?.long("people"), r?.long("muted")], [3, 1])
        m.event("call", JNull)
        try await until("document.querySelector('.callbox').hidden", "the bar gone after the call")
    }

    func testSettings() async throws {
        try await pageUp()
        try await js("await host('set', 'QuietWhileGaming', '0'); await host('set', 'SendTyping', '0'); await host('set', 'pause', '60')")
        XCTAssertEqual([Prefs.bool("QuietWhileGaming", true), Prefs.bool("SendTyping", true), Notifier.paused], [false, false, true])
        try await until("S.settings.paused && document.querySelector('#side').textContent.includes('paused')", "the paused line over the list")
        try await js("await host('set', 'pause', '0')")
        XCTAssertFalse(Notifier.paused)
        let refused = try await js("return [await host('set', 'Nope', '1').catch(e => e.message), await host('nope', S.cur, '500').catch(e => e.message), await host('open', 'gone', '500').catch(e => e.message)]") as? [String]
        XCTAssertEqual(refused, ["unknown setting Nope", "unknown function nope", "That account isn't signed in anymore."])
        try await openMia()
        try await js("await host('typing', S.cur, '500')")
        XCTAssertFalse(asked.contains { $0.path.hasSuffix("/typing") }, "Show Others When I'm Typing is off")
    }

    // MARK: - the windows that are part of the page (ui/windows.js)

    private func text(_ selector: String) async throws -> String {
        try await js("return document.querySelector('\(selector)')?.textContent || ''") as? String ?? ""
    }

    private func closeDialogs() async throws { try await js("document.querySelectorAll('.layer').forEach(l => l.close ? l.close() : l.remove())") }

    func testFullProfileInThePanel() async throws {
        try await pageUp()
        try await js("showPerson(acc(), '\(ModernDemo.mia)', '\(ModernDemo.server)')")
        try await until("document.querySelector('#info').textContent.includes('Tide Pools')", "the rest of the profile")
        let shown = try await text("#info")
        for t in ["Always up for a night run", "they/them", "Member of Harbor Club since", "March 5, 2024", "As Captain", "Favorite", "Star Courier", "Team player", "Best with friends", "GitHub", "2 mutual friends", "Otto", "1 mutual server"] {
            XCTAssertTrue(shown.contains(t), "\(t) isn't in \(shown)")
        }
        XCTAssertFalse(shown.contains("Add a game"), "someone else's lists can't be changed")
        XCTAssertTrue(asked.contains { $0.path == "/users/\(ModernDemo.mia)/profile?with_mutual_guilds=true&with_mutual_friends=true&guild_id=\(ModernDemo.server)" })
        // Asked for once, however often it's drawn.
        try await js("hideInfo(); showPerson(acc(), '\(ModernDemo.mia)', '\(ModernDemo.server)')")
        try await until("document.querySelector('#info').textContent.includes('Tide Pools')", "it again")
        XCTAssertEqual(asked.filter { $0.path.hasPrefix("/users/\(ModernDemo.mia)/profile") }.count, 1)
        // Yours, from an alert or the menu bar: with every list, empty or not.
        app.accounts[0].showProfile(ModernDemo.me, guildId: nil)
        try await until("document.querySelector('#info').textContent.includes('Want to Play') && document.querySelector('#info').textContent.includes('Add a game')", "my own lists")
    }

    func testRefusedProfileSaysWhy() async throws {
        let answer = Api.stub
        Api.stub = { method, path, body in
            if path.contains("/profile?") { throw ApiError(status: 403, body: nil, raw: "") }
            return try answer?(method, path, body)
        }
        try await pageUp()
        try await js("showPerson(acc(), '\(ModernDemo.wren)')")
        try await until("document.querySelector('#info').textContent.includes('Discord only shares full profiles of friends')", "why there's no more")
    }

    func testAServerOpensWhereYouLeftIt() async throws {
        try await pageUp()
        try await js("openServer(acc(), '\(ModernDemo.server)')")
        try await until("CV && CV.c && CV.id === '909'", "its first channel")
        try await js("openChat(S.cur, '\(ModernDemo.general)')")
        try await until("CV && CV.c && CV.id === '\(ModernDemo.general)'", "general")
        try await js("leaveServer(acc()); openChat(S.cur, '\(ModernDemo.dm)')")
        try await until("CV && CV.c && CV.id === '\(ModernDemo.dm)'", "Mia")
        try await js("openServer(acc(), '\(ModernDemo.server)')")
        try await until("CV && CV.c && CV.id === '\(ModernDemo.general)'", "general, the last one used there")
        XCTAssertEqual(ModernModel.startChannel(robin, try XCTUnwrap(robin.guilds["930"])), "931", "another server has its own")
    }

    // The page sends the account on screen first, then the new order; only the order counts.
    func testAccountsAreDraggedIntoAnotherOrder() async throws {
        try await pageUp()
        try await js("""
            const first = document.querySelector('#rail [data-key="demo-robin"]'), to = document.querySelector('#rail [data-key="demo-work"]').getBoundingClientRect(), r = first.getBoundingClientRect();
            const go = (t, y, el = window) => el.dispatchEvent(new PointerEvent(t, { bubbles: true, button: 0, clientX: r.left + 9, clientY: y }));
            go('pointerdown', r.top + 9, first); go('pointermove', r.top + 30); go('pointermove', to.bottom + 4); go('pointerup', to.bottom + 4);
            """)
        for _ in 0..<40 where keychain.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(app.accounts.map { $0.session.tokenKey }, ["demo-work", "demo-robin"])
        XCTAssertEqual(m.seats.map { $0.session.tokenKey }, ["demo-work", "demo-robin"])
        XCTAssertEqual(keychain, [["demo-work.made.up", "demo-robin.made.up"]])
        try await until("S.order.join() === 'demo-work,demo-robin' && S.cur === 'demo-robin'", "the page, still on the same account")
    }

    func testAcceptingAStrangersRequestSaysYouMeanIt() async throws {
        try await pageUp()
        try await js("await host('accept', S.cur, '\(ModernDemo.theo)'); await host('accept', S.cur, '777')")
        let puts = asked.filter { $0.method == "PUT" && $0.path.contains("/relationships/") }
        XCTAssertEqual(puts.map { $0.path.components(separatedBy: "/").last }, [ModernDemo.theo, "777"])
        XCTAssertEqual((puts.first?.body as? JObj)?.bool("confirm_stranger_request"), true)
        XCTAssertEqual((puts.last?.body as? JObj)?.count, 0, "a new request has nothing to confirm")
    }

    func testAudioSettings() async throws {
        try await pageUp()
        try await js("settingsDialog('General')")
        try await until("document.querySelectorAll('.audio select').length === 3 && document.querySelector('.audio').textContent.includes('System default')", "the devices and the push-to-talk keys")
        try await js("[...document.querySelectorAll('.audio .seg button')].find(b => b.textContent === 'Push to talk').click()")
        for _ in 0..<40 where !VoiceManager.pushToTalk { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(VoiceManager.pushToTalk)
        let r = try await js("await host('setAudio', 'key', 'fn'); await host('setAudio', 'sensitivity', '-200'); const a = await host('setAudio', 'gain', '150'); return { a, bad: await host('setAudio', 'key', '65').catch(e => e.message) }") as? JObj
        XCTAssertEqual(r?.obj("a")?.str("key"), "fn")
        XCTAssertEqual([r?.obj("a")?.long("sensitivity"), r?.obj("a")?.long("gain")], [-80, 150])
        XCTAssertEqual(r?.str("bad"), "Push to talk can't use that key.")
        XCTAssertEqual([VoiceManager.sensitivity, Float(VoiceManager.gainPercent)], [-80, 150])
    }

    func testShortcutAndGroupOrder() async throws {
        defer { GlobalShortcut.shared.unregister() }
        try await pageUp()
        try await js("hotkeyDialog()")
        try await until("document.querySelector('.layer [data-combo]')", "the dialog")
        try await js("document.querySelector('.layer [data-combo]').click()")
        for _ in 0..<40 where m.extras.wait == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        m.caught(.init(keyCode: 105, modifiers: 0x1900, key: "F13"))   // Command, Option, Control
        try await until("document.querySelector('.layer [data-combo]').textContent === '⌃⌥⌘F13'", "the new shortcut")
        XCTAssertEqual(GlobalShortcut.combo?.keyCode, 105)
        let r = try await js("""
            const p = host('catchHotkey'); return { off: await host('setHotkey', false), p: !!p };
            """) as? JObj
        XCTAssertEqual(r?.obj("off")?.bool("on"), false)
        XCTAssertEqual(r?.obj("off")?.str("text"), "⌃⌥⌘F13", "kept for when it's turned on again")
        m.caught(.init(keyCode: 0, modifiers: 0x200, key: "A"))   // only Shift
        XCTAssertNil(GlobalShortcut.combo)
        try await closeDialogs()

        let other = Array(GroupOrder.defaultOrder.reversed())
        let now = try await js("await host('setOrder', 'nonsense', \(other.map { "'\($0)'" }.joined(separator: ","))); return S.settings.order.map(o => o.id)") as? [String]
        XCTAssertEqual(GroupOrder.current, other)
        XCTAssertEqual(now, other, "the page has it by the time it's answered")
        try await js("arrangeDialog(); [...document.querySelectorAll('.layer button')].find(b => b.textContent === 'Default order').click()")
        try await until("document.querySelector('.layer .item').textContent.includes('Favorites')", "the default order")
        XCTAssertEqual(GroupOrder.current, GroupOrder.defaultOrder)
    }

    func testQuestionsArePartOfTheWindow() async throws {
        try await pageUp()
        let yes = Task { await question("Update ready", "Restart now?", yes: "Restart", no: "Later") }
        try await until("document.querySelector('.layer')?.textContent.includes('Restart now?')", "the question")
        try await js("[...document.querySelectorAll('.layer button')].find(b => b.textContent === 'Restart').click()")
        let first = await yes.value
        XCTAssertTrue(first)

        // One that's still open when the page starts over is asked again; closing it means no.
        let no = Task { await question("Sign out?", "Really?", yes: "Sign out", no: "Cancel") }
        try await until("document.querySelector('.layer')?.textContent.includes('Really?')", "the second question")
        try? await js("location.reload()")
        try await until("acc()?.ready && document.querySelector('.layer')?.textContent.includes('Really?')", "it again, on the new page")
        try await closeDialogs()
        let second = await no.value
        XCTAssertFalse(second)

        showError("It went wrong.", title: "Oh no")
        try await until("document.querySelector('.layer')?.textContent.includes('It went wrong.') && document.querySelectorAll('.layer .row-end button').length === 1", "a message with one button")
        try await closeDialogs()
        XCTAssertTrue(NSApp.modalWindow == nil)
    }

    func testAddingAnAccount() async throws {
        try await pageUp()
        var auth: RemoteAuth?, tokens: [String] = []
        m.extras.startAuth = { auth = $0 }
        m.extras.signedIn = { tokens.append($0) }
        try await js("window.__all = ''; const r = window.__receive; window.__receive = t => { window.__all += t; r(t); }")
        app.showLogin()
        try await until("document.querySelector('.layer .qr.code')", "the sign-in dialog")
        for _ in 0..<40 where auth == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        auth?.onQr?("https://discord.com/ra/made-up")
        try await until("document.querySelector('.qr.code img')?.src.startsWith('data:image/png')", "the code")
        auth?.onScanned?("robin.two", "")
        try await until("document.querySelector('.layer').textContent.includes('Hi robin.two!')", "who scanned it")
        auth?.onSuccess?("qr.secret.token")
        try await until("!document.querySelector('.layer')", "the dialog closed")
        XCTAssertEqual(tokens, ["qr.secret.token"])
        let all = try await js("return window.__all") as? String ?? ""
        XCTAssertTrue(all.contains("ev|signin|"))
        XCTAssertFalse(all.contains("secret"), "the token stays here")

        let answer = Api.stub
        Api.stub = { method, path, body in
            if path == "/users/@me" { throw ApiError(status: 401, body: nil, raw: "") }
            return try answer?(method, path, body)
        }
        let refused = try await js("return await host('signIn', 'token', 'nope').catch(e => e.message)") as? String
        XCTAssertEqual(refused, "Discord didn't accept that token.")
        XCTAssertEqual(tokens.count, 1)
    }

    func testWithoutAnAccountTheWindowOffersToSignIn() async throws {
        try await pageUp()
        for a in app.accounts { app.removeAccount(a) }
        try await until("document.querySelector('.welcome')?.textContent.includes('No account yet')", "a way to sign in")
        let left = try await text("#side")
        XCTAssertFalse(left.contains("Robin") || left.contains("Signing in"), left)
        XCTAssertNil(app.login, "not the classic sign-in window")
        XCTAssertEqual(m.window?.isVisible, true)
        XCTAssertEqual(keychain.last, [])
    }

    // The menu bar's items for these open the page's version, never the classic window.
    func testMenuBarOpensThePagesOwnDialogs() async throws {
        try await pageUp()
        for (what, words) in [(ModernWindowController.Act.voice, "Audio"), (.hotkey, "Keyboard shortcut"), (.arrange, "Arrange groups"), (.presence, "Rich presence"), (.status, "Status message"), (.blocked, "Kit")] {
            m.act(what)
            try await until("document.querySelector('.layer')?.textContent.includes('\(words)')", "\(what)")
            try await closeDialogs()
        }
        m.act(.me)
        try await until("!document.querySelector('#info').hidden && document.querySelector('#info').textContent.includes('@robin')", "my profile")
        app.donate(nil)
        try await until("document.querySelector('.layer')?.textContent.includes('macOS stops warning')", "donating")
    }

    func testConnectedAccountLinks() {
        XCTAssertEqual(ModernModel.linkUrl("github", "a b/../c", nil), "https://github.com/a%20b%2F..%2Fc")
        XCTAssertEqual(ModernModel.linkUrl("steam", "x", "765"), "https://steamcommunity.com/profiles/765")
        XCTAssertNil(ModernModel.linkUrl("steam", "x", nil))
        XCTAssertNil(ModernModel.linkUrl("battlenet", "x", "1"))
        XCTAssertEqual(["twitter", "steam", nil].map(ModernModel.linkTitle), ["X", "Steam", "?"])
    }

    // MARK: - files

    private func scratch(_ name: String, _ data: Data, size: UInt64? = nil) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("modern-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        if let size {   // a hole, not real bytes
            let h = try FileHandle(forWritingTo: url)
            try h.truncate(atOffset: size)
            try h.close()
        }
        return url
    }

    private func png() throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 60, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    func testDroppedFilesAreCheckedShownAndSent() async throws {
        try await pageUp()
        try await openMia()
        let picture = try scratch("harbor.png", png()), big = try scratch("film.mov", Data(), size: 30 << 20)
        let pb = NSPasteboard(name: .init("modern-test-" + UUID().uuidString))
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.writeObjects([picture as NSURL, big as NSURL])
        let drag = FakeDrag(pb)
        XCTAssertEqual(m.web.draggingEntered(drag), .copy)
        try await until("document.body.classList.contains('drop')", "the drop hint")
        XCTAssertTrue(m.web.performDragOperation(drag))
        try await until("document.querySelectorAll('.att').length === 1 && document.querySelectorAll('.note').length === 1", "one file taken, one refused for its size")
        let r = try await js("return { name: document.querySelector('.att small').textContent, thumb: !!document.querySelector('.att img'), note: document.querySelector('.note').textContent, drop: document.body.classList.contains('drop') }") as? JObj
        XCTAssertEqual(r?.str("name"), "harbor.png")
        XCTAssertEqual([r?.bool("thumb"), r?.bool("drop")], [true, false])
        XCTAssertTrue(r?.str("note")?.contains("film.mov") == true, r?.str("note") ?? "no note")

        try await js("document.querySelector('.sendb').click()")
        try await until("!document.querySelector('.att') && ![...document.querySelectorAll('.failed')].length", "sent")
        for _ in 0..<40 where !m.attached.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
        let body = asked.last { $0.method == "POST" && $0.path == "/channels/500/messages" }?.body as? JObj
        XCTAssertEqual(body?.objs("attachments").map { $0.str("filename") }, ["harbor.png"])
        XCTAssertTrue(m.attached.isEmpty)

        // A page can't name a file: only what was picked, pasted or dropped here has an id.
        let before = asked.count
        try await js("await host('send', S.cur, '500', '', null, ['\(picture.path)', 'nope']).catch(() => 0)")
        XCTAssertFalse(asked[before...].contains { $0.path.hasSuffix("/messages") })
        // Nowhere to put them: no chat open.
        try await js("closeChat()")
        for _ in 0..<40 where m.openChannel != nil { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(m.web.draggingEntered(drag), [])
    }

    func testPastedPicturesFilesAndText() async throws {
        try await pageUp()
        try await openMia()
        let pb = NSPasteboard(name: .init("modern-test-" + UUID().uuidString))
        defer { pb.releaseGlobally() }
        m.pasteboard = pb
        pb.clearContents()
        pb.setData(try png(), forType: .png)
        let image = await m.paste()
        XCTAssertEqual(image.objs("files").count, 1)
        XCTAssertNotNil(image.objs("files").first?.str("thumb"))
        pb.clearContents()
        pb.writeObjects([try scratch("list.txt", Data("a".utf8)) as NSURL])
        let file = await m.paste()
        XCTAssertEqual(file.objs("files").map { $0.str("name") }, ["list.txt"])
        pb.clearContents()
        pb.setString("just words", forType: .string)
        let words = await m.paste()
        XCTAssertEqual(words.str("text"), "just words")
        XCTAssertEqual(words.objs("files").count, 0)
    }

    // MARK: - hidden, crashed, switched

    func testHiddenWindowIsToldNothingThenCatchesUp() async throws {
        try await pageUp()
        try await openMia()
        XCTAssertFalse(m.windowShouldClose(try XCTUnwrap(m.window)), "closing only hides it")
        XCTAssertEqual([m.window?.isVisible, m.showing], [false, false])
        robin.inject("MESSAGE_CREATE", ["id": Snowflake.now(), "channel_id": "500", "type": 0, "content": "while you were away", "author": ["id": ModernDemo.mia, "username": "mia"]])
        try await Task.sleep(nanoseconds: 700_000_000)
        let quiet = try await js("return document.querySelector('.msgs').textContent.includes('while you were away')") as? Bool
        XCTAssertEqual(quiet, false)
        m.window?.orderFrontRegardless()
        m.look()
        try await until("document.querySelector('.msgs').textContent.includes('while you were away') && document.querySelector('#side').textContent.includes('while you were away')", "the message, in the chat and in the list")

        // A busy chat: past a few hundred lines the page asks Discord for what it missed instead.
        m.window?.orderOut(nil)
        m.look()
        for n in 0..<320 { m.event("message", ["id": String(n)]) }
        let before = asked.count
        m.window?.orderFrontRegardless()
        m.look()
        for _ in 0..<60 where !asked[before...].contains(where: { $0.path.hasPrefix("/channels/500/messages?") }) { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(asked[before...].contains { $0.path.hasPrefix("/channels/500/messages?") })
    }

    func testAPageThatCrashesStartsOver() async throws {
        try await pageUp()
        try await openMia()
        let pid = try XCTUnwrap((m.web.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value)   // this test's own page
        XCTAssertGreaterThan(pid, 1)
        kill(pid, SIGKILL)
        for _ in 0..<100 where m.pageReady { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertFalse(m.pageReady, "the crash was noticed")
        try await pageUp()
        try await openMia()
    }

    func testSwitchingLayoutsKeepsTheAccounts() async throws {
        try await pageUp()
        for a in app.accounts { a.buddy.window?.alphaValue = 0 }
        let sessions = app.accounts.map { ObjectIdentifier($0.session) }
        weak var old = m
        m = nil
        app.setLayout(modern: false)
        XCTAssertNil(app.modern)
        XCTAssertEqual(Prefs.string("Layout"), "classic")
        XCTAssertEqual(app.accounts.map { $0.buddy.window?.isVisible }, [true, true])
        for _ in 0..<40 where old != nil { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertNil(old, "the page and its window are let go")

        app.setLayout(modern: true)
        m = try XCTUnwrap(app.modern)
        m.window?.alphaValue = 0
        XCTAssertEqual(Prefs.string("Layout"), "modern")
        XCTAssertEqual(app.accounts.map { $0.buddy.window?.isVisible }, [false, false])
        XCTAssertEqual(app.accounts.map { ObjectIdentifier($0.session) }, sessions, "the same connections")
        try await pageUp()
        // A chat opened from anywhere in the app opens here, and signing out takes the account away.
        XCTAssertNil(app.accounts[0].openChat(try XCTUnwrap(robin.findChannel(ModernDemo.dm))))
        try await until("CV && CV.id === '500'", "the chat")
        app.accounts[1].close()
        m.detach(app.accounts[1])
        app.accounts.remove(at: 1)
        try await until("S.order.length === 1", "one account left")
    }

    func testSizeIsRemembered() throws {
        let key = "NSWindow Frame Modern", before = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        let one = ModernWindowController(app: app)
        one.window?.setFrame(NSRect(x: 60, y: 90, width: 700, height: 560), display: false)
        one.closeForGood()
        let two = ModernWindowController(app: app)
        defer { two.closeForGood() }
        XCTAssertEqual(two.window?.frame.size, NSSize(width: 700, height: 560))
    }

    // MARK: - names

    // Every function, setting and command ui/ names is one the host has, and the other way around.
    func testEveryNameThePageUsesIsAnswered() throws {
        var functions: Set<String> = [], settings: Set<String> = [], commands: Set<String> = [], acts: Set<String> = []
        func find(_ pattern: String, _ text: String, _ into: inout Set<String>) throws {
            let re = try NSRegularExpression(pattern: pattern)
            for hit in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let r = Range(hit.range(at: 1), in: text) { into.insert(String(text[r])) }
            }
        }
        for name in ModernPage.files where name.hasSuffix(".js") {
            let text = try String(contentsOf: ModernTests.ui.appendingPathComponent(name), encoding: .utf8)
            try find(#"\b(?:host|say|do_)\('(\w+)'"#, text, &functions)
            try find(#"\bhostWith\(\[[^\]]*\], '(\w+)'"#, text, &functions)                              // dropped files
            try find(#"\b(?:act|b)\((?:[^()']|'[^']*')*?, '(accept|remove|mute|deafen|hangup)'"#, text, &functions)   // buttons that take the name
            if name != "windows.js" { try find(#"\b(?:set|save)\('(\w+)',"#, text, &settings) }   // it saves audio's own, with setAudio
            try find(#"'set', '(\w+)'"#, text, &settings)
            try find(#"'do', '(\w+)'"#, text, &commands)
            if name == "info.js" {
                try find(#"\b(?:t|pick)\((?:MAC \? )?'[^']*'(?: : '[^']*')?, '(\w+)'"#, text, &settings)
                try find(#"\bopen\((?:MAC \? )?'[^']*'(?: : '[^']*')?, '(\w+)'"#, text, &commands)
            }
            if name == "app.js", let table = text.range(of: "const ACTS = {"), let end = text.range(of: "};", range: table.upperBound..<text.endIndex) {
                try find(#"(\w+): \(\) =>"#, String(text[table.upperBound..<end.lowerBound]), &acts)
            }
        }
        XCTAssertEqual(functions, Set(AppCall.allCases.map(\.rawValue) + AccountCall.allCases.map(\.rawValue) + ChatCall.allCases.map(\.rawValue)))
        XCTAssertEqual(settings, Set(ModernSetting.allCases.map(\.rawValue)))
        XCTAssertEqual(commands, Set(Doing.allCases.map(\.rawValue)))
        XCTAssertEqual(acts, Set(ModernWindowController.Act.allCases.map(\.rawValue)))
    }

    // Everything index.html loads is there, and build.sh copies exactly that.
    func testTheBundleGetsThePagesFiles() throws {
        let html = String(decoding: try XCTUnwrap(ModernPage.file("index.html")), as: UTF8.self)
        let loads = try NSRegularExpression(pattern: #"(?:src|href)="([^"]+)""#).matches(in: html, range: NSRange(html.startIndex..., in: html))
            .compactMap { Range($0.range(at: 1), in: html).map { String(html[$0]) } }
        XCTAssertEqual(Set(loads + ["index.html"]), Set(ModernPage.files))
        let build = try String(contentsOf: ModernTests.ui.deletingLastPathComponent().appendingPathComponent("mac/build.sh"), encoding: .utf8)
        XCTAssertTrue(build.contains("for f in \(ModernPage.files.joined(separator: " ")); do"))
    }

    // MARK: - icons and alerts

    func testIconFollowsLayoutAndTheme() throws {
        func colour(_ x: Double, _ y: Double, modern: Bool, dark: Bool) throws -> [Int] {
            var dots = [UInt8](repeating: 0, count: 128 * 128 * 4)
            try dots.withUnsafeMutableBytes { p in
                let g = try XCTUnwrap(CGContext(data: p.baseAddress, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 512, space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: false)
                AppIcon.image(128, modern: modern, dark: dark).draw(in: NSRect(x: 0, y: 0, width: 128, height: 128))
                NSGraphicsContext.current = nil
            }
            let i = (Int(y * 128) * 128 + Int(x * 128)) * 4   // the first row of the bitmap is the top one
            return dots[i..<i + 4].map(Int.init)
        }
        func near(_ a: [Int], _ b: [Int], _ what: String) { XCTAssertTrue(zip(a, b).allSatisfy { abs($0 - $1) <= 12 }, "\(what): \(a), not \(b)") }
        // The left eye is white in modern light and ink in modern dark; the classic face is yellow there or thereabouts.
        near(try colour(0.35, 0.325, modern: true, dark: false), [255, 255, 255, 255], "eye, modern light")
        near(try colour(0.35, 0.325, modern: true, dark: true), [0x24, 0x17, 0x4E, 255], "eye, modern dark")
        let yellow = try colour(0.5, 0.25, modern: false, dark: false)
        XCTAssertTrue(yellow[0] > 230 && yellow[1] > 190 && yellow[2] < 190, "the classic face is yellow: \(yellow)")
        // The bubble's gradient runs down the whole picture; near the bottom it is 0.74 of the way.
        near(try colour(0.1, 0.74, modern: true, dark: false), [0x66, 0x42, 0xCF, 255], "bubble, modern light")
        near(try colour(0.1, 0.74, modern: true, dark: true), [0x9D, 0x81, 0xF4, 255], "bubble, modern dark")
        near(try colour(0.1, 0.74, modern: false, dark: false), [0x6C, 0x41, 0x9E, 255], "bubble, classic light")
        near(try colour(0.1, 0.74, modern: false, dark: true), [0xA0, 0x77, 0xD4, 255], "bubble, classic dark")
        XCTAssertEqual(try colour(0.95, 0.95, modern: true, dark: false)[3], 0, "nothing beside the tail")
    }

    // A message for a chat you aren't reading goes into the history and never opens a classic window.
    func testAlertsInTheModernLayout() async throws {
        try await pageUp()
        let a = app.accounts[0], before = a.alerts.entries.count
        robin.inject("MESSAGE_CREATE", ["id": Snowflake.now(), "channel_id": "502", "type": 0, "content": "dinner?", "author": ["id": ModernDemo.otto, "username": "otto"]])
        XCTAssertEqual(a.alerts.entries.count, before + 1)
        XCTAssertEqual(a.alerts.entries.first?.text, "dinner?")
        XCTAssertTrue(app.chatWindows.isEmpty, "no pop-up IM window")
        try await until("acc().chats.find(c => c.id === '502').unread && document.querySelector('#side').textContent.includes('dinner?')", "it's in the list")
        app.updateBadge()
        XCTAssertTrue(m.window?.title.hasPrefix("(") == true, m.window?.title ?? "")
    }
}

// Just enough of a drag for ModernWeb: what's on it.
private final class FakeDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    init(_ pb: NSPasteboard) { draggingPasteboard = pb }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}
