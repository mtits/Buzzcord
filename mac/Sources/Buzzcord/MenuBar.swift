import AppKit
import SwiftUI

// The menu bar icon, like the Windows tray icon: double-click brings back every account's
// buddy list; a single click (or right-click) opens a menu of accounts. Shows the unread count.
@MainActor
final class MenuBarIcon: NSObject {
    private weak var app: AppDelegate?
    private var item: NSStatusItem?
    private var pendingMenu: Timer?

    static var enabled: Bool { Prefs.bool("MenuBarIcon", true) || menuBarOnly }
    // No Dock icon: Buzzcord lives in the menu bar only (then the icon can't be turned off).
    static var menuBarOnly: Bool { demoMenuBarOnly ?? Prefs.bool("MenuBarOnly", false) }
    static var demoMenuBarOnly: Bool?   // --demo --menubar-only

    // Dock icon or not. Windows that were open stay in front.
    func applyDockIcon() {
        let policy: NSApplication.ActivationPolicy = Self.menuBarOnly ? .accessory : .regular
        apply()
        guard NSApp.activationPolicy() != policy else { return }
        let front = NSApp.windows.filter { $0.isVisible }
        NSApp.setActivationPolicy(policy)
        // Changing the policy sends the app to the background; bring it straight back.
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            for w in front { w.orderFront(nil) }
        }
    }

    init(app: AppDelegate) {
        self.app = app
        super.init()
    }

    func apply() {
        if Self.enabled { install() } else if let item { NSStatusBar.system.removeStatusItem(item); self.item = nil }
    }

    private func install() {
        guard item == nil else { return }
        let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        it.button?.image = AppIcon.current(18)
        it.button?.imagePosition = .imageLeading
        it.button?.target = self
        it.button?.action = #selector(clicked(_:))
        it.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item = it
        setUnread(unread)
    }

    func freshIcon() {
        item?.button?.image = AppIcon.current(18)
        setUnread(unread)
    }

    private var unread = 0

    func setUnread(_ n: Int) {
        unread = n
        item?.button?.title = n > 0 ? " \(n)" : ""
        item?.button?.toolTip = n > 0 ? "Buzzcord: \(n) unread" : "Buzzcord: double-click " + (app?.modern == nil ? "for your buddy lists" : "to open it")
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true { showMenu(); return }
        if (e?.clickCount ?? 1) >= 2 {
            pendingMenu?.invalidate()
            pendingMenu = nil
            app?.showAllBuddyLists()
            return
        }
        // Wait to see whether a second click is coming.
        pendingMenu = Timer.scheduledTimer(withTimeInterval: NSEvent.doubleClickInterval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.pendingMenu = nil; self?.showMenu() }
        }
    }

    private func showMenu() {
        guard let app, let button = item?.button else { return }
        let menu = NSMenu()
        for a in app.accounts {
            let s = a.session
            let label = s.shownStatus != s.status ? "Away (idle)" : Theme.statusLabel(s.status)
            let title = (s.me?.displayName ?? "Signing in...") + "  " + label + (s.badgeCount > 0 ? "  (\(s.badgeCount) unread)" : "")
            let mi = NSMenuItem(title: title, action: #selector(showAccount(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = a
            mi.image = Self.statusImage(s.status == "invisible" ? "offline" : s.shownStatus)
            menu.addItem(mi)
        }
        if !app.accounts.isEmpty { menu.addItem(.separator()) }
        let total = app.accounts.reduce(0) { $0 + $1.session.badgeCount }
        add(menu, total > 0 ? "Unread Messages (\(total))..." : "Unread Messages...", #selector(showUnread(_:))).isHidden = app.accounts.isEmpty
        add(menu, "Jump to a Chat...", #selector(jump(_:))).isHidden = app.accounts.isEmpty
        add(menu, app.modern == nil ? "Show All Buddy Lists" : "Open Buzzcord", #selector(showAll(_:)))
        if let until = Notifier.pausedUntil() { add(menu, "Resume Alerts (" + Notifier.pauseLabel(until).replacingOccurrences(of: "Alerts paused", with: "paused") + ")", #selector(resumeAlerts(_:))) }
        add(menu, "Mentions & Notifications", #selector(showAlerts(_:))).isHidden = app.accounts.isEmpty
        add(menu, "Add Account...", #selector(addAccount(_:)))
        add(menu, "Donate \u{2665}...", #selector(donate(_:)))
        if Updater.staged != nil, Updater.cannotInstall() == nil {
            let up = add(menu, "Restart to Update to \(Updater.stagedVersion)", #selector(installUpdate(_:)))
            up.attributedTitle = NSAttributedString(string: up.title, attributes: [.font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)])
        }
        menu.addItem(.separator())
        // With no Dock icon the app's own menu bar never shows, so its menus live here.
        if Self.menuBarOnly, let main = NSApp.mainMenu {
            for title in ["Options", "Help"] {
                guard let sub = main.items.first(where: { $0.title == title })?.submenu?.copy() as? NSMenu else { continue }
                let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                mi.submenu = sub
                menu.addItem(mi)
            }
            add(menu, "About Buzzcord", #selector(about(_:)))
            menu.addItem(.separator())
        }
        add(menu, "Quit Buzzcord", #selector(quit(_:)))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @discardableResult private func add(_ menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let mi = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        mi.target = self
        return mi
    }

    private static func statusImage(_ status: String) -> NSImage? {
        let r = ImageRenderer(content: StatusIcon(status: status, size: 14))
        r.scale = NSScreen.main?.backingScaleFactor ?? 2
        return r.nsImage
    }

    @objc private func showAccount(_ sender: NSMenuItem) {
        guard let a = sender.representedObject as? AccountController else { return }
        if let modern = app?.modern { modern.showAccount(a.session) } else { AppDelegate.bringForward(a.buddy.window) }
    }

    @objc private func showAll(_ sender: Any?) { app?.showAllBuddyLists() }

    @objc private func jump(_ sender: Any?) {
        guard let app else { return }
        if let modern = app.modern { modern.act(.jump) } else { QuickSwitchController.show(app, near: nil) }
    }

    @objc private func resumeAlerts(_ sender: Any?) { Notifier.shared.pause(until: nil) }

    @objc private func showUnread(_ sender: Any?) { app?.showUnread(nil) }

    @objc private func showAlerts(_ sender: Any?) {
        NSApp.activate(ignoringOtherApps: true)
        if let modern = app?.modern { modern.showInbox(nil, "mentions"); return }
        for a in app?.accounts ?? [] { AlertsWindowController.show(a) }
    }

    @objc private func addAccount(_ sender: Any?) { app?.showLogin() }

    @objc private func donate(_ sender: Any?) { DonateWindowController.show() }

    @objc private func installUpdate(_ sender: Any?) { UpdateController.shared.install() }

    @objc private func about(_ sender: Any?) { app?.about(nil) }

    @objc private func quit(_ sender: Any?) { NSApp.terminate(nil) }
}
