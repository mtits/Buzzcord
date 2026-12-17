import AppKit
import SwiftUI

// The order of the buddy list's groups, shared by all accounts. Options > Arrange Groups.
// The keys and the saved format ("GroupOrder", comma-separated) match the Windows version.
@MainActor
enum GroupOrder {
    static let defaultOrder = ["Favorites", "Recent", "Groups", "Playing", "Friends", "Offline", "Servers", "Requests"]

    static func label(_ key: String) -> String {
        switch key {
        case "Favorites": return "Favorites"
        case "Recent": return "Recent chats"
        case "Groups": return "Group chats"
        case "Playing": return "Playing now"
        case "Friends": return "Friends (online)"
        case "Offline": return "Offline friends"
        case "Servers": return "Servers"
        case "Requests": return "Friend requests"
        default: return key
        }
    }

    // A saved order made valid: unknown keys dropped, and a group that didn't exist when it
    // was saved (Playing now) put right after the group it follows by default.
    nonisolated static func normalize(_ saved: [String], defaults: [String]) -> [String] {
        var list: [String] = []
        for k in saved where defaults.contains(k) && !list.contains(k) { list.append(k) }
        for (i, k) in defaults.enumerated() where !list.contains(k) {
            var at = 0
            if i > 0, let prev = list.firstIndex(of: defaults[i - 1]) { at = prev + 1 }
            list.insert(k, at: at)
        }
        return list
    }

    static var current: [String] {
        let saved = (Prefs.string("GroupOrder") ?? "").split(separator: ",").map(String.init)
        return saved.isEmpty ? defaultOrder : normalize(saved, defaults: defaultOrder)
    }

    static func save(_ order: [String]) {
        Prefs.set("GroupOrder", order == defaultOrder ? nil : order.joined(separator: ","))
        for a in (NSApp.delegate as? AppDelegate)?.accounts ?? [] { a.session.changed() }
    }
}

@MainActor
final class GroupOrderModel: ObservableObject {
    @Published var order = GroupOrder.current
    @Published var selected: String?

    func move(_ by: Int) {
        guard let sel = selected, let i = order.firstIndex(of: sel) else { return }
        let j = i + by
        guard j >= 0, j < order.count else { return }
        order.swapAt(i, j)
        GroupOrder.save(order)
    }

    func reset() {
        order = GroupOrder.defaultOrder
        GroupOrder.save(order)
    }
}

@MainActor
final class GroupOrderWindowController: NSWindowController, NSWindowDelegate {
    private static var shared: GroupOrderWindowController?

    static func show() {
        if shared == nil { shared = GroupOrderWindowController() }
        AppDelegate.bringForward(shared?.window)
    }

    private init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Arrange Groups"
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        w.contentView = NSHostingView(rootView: GroupOrderView(model: GroupOrderModel()))
        w.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) { GroupOrderWindowController.shared = nil }
}

struct GroupOrderView: View {
    @ObservedObject var model: GroupOrderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("The order of the groups in every buddy list. Pick one and move it. Playing now and a few others only show when they have someone in them.")
                .font(.system(size: 11)).foregroundStyle(Theme.sub).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 8) {
                VStack(spacing: 0) {
                    ForEach(model.order, id: \.self) { key in
                        Text(GroupOrder.label(key)).font(.system(size: 13))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(model.selected == key ? Theme.selected : Color.clear)
                            .contentShape(Rectangle())
                            .onTapGesture { model.selected = key }
                    }
                }
                .background(Theme.window)
                .overlay(Rectangle().stroke(Theme.accentLight))
                VStack(spacing: 6) {
                    Button("Move Up") { model.move(-1) }.disabled(model.selected == nil || model.order.first == model.selected)
                    Button("Move Down") { model.move(1) }.disabled(model.selected == nil || model.order.last == model.selected)
                    Spacer().frame(height: 10)
                    Button("Reset") { model.reset() }.disabled(model.order == GroupOrder.defaultOrder)
                }
                .controlSize(.small)
                .frame(width: 90)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: 300, height: 300)
        .background(Theme.panel)
    }
}
