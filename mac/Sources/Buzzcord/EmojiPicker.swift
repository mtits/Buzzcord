import AppKit
import SwiftUI

// The smiley picker (insert into a message, or react to one): a grid of emoji, then the server's own.
struct EmojiPicker: View {
    // A unicode emoji, or a server emoji (id and name).
    enum Item: Hashable {
        case text(String)
        case server(id: String, name: String)

        var insertion: String {
            switch self {
            case .text(let e): return e
            case .server(let id, let name): return "<:\(name):\(id)>"
            }
        }

        var reactionKey: String {
            switch self {
            case .text(let e): return e
            case .server(let id, let name): return name + ":" + id
            }
        }
    }

    let server: [Item]
    let picked: (Item) -> Void
    @State private var hover: Item?

    // Animated ones need Nitro in a message, so they're only offered for reactions.
    static func serverItems(_ emojis: [JObj], allowAnimated: Bool) -> [Item] {
        Array(emojis.lazy.filter { (allowAnimated || !$0.bool("animated")) && (!$0.has("available") || $0.bool("available")) }
            .compactMap { e in e.str("id").map { Item.server(id: $0, name: e.str("name") ?? "") } }.prefix(64))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            grid(ChatWindowController.smileys.map(Item.text))
            if !server.isEmpty {
                Text("THIS SERVER").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.sub).padding(.leading, 4)
                ScrollView { grid(server) }.frame(maxHeight: 180)
            }
        }
        .padding(6)
        .fixedSize()
    }

    private func grid(_ items: [Item]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 0), count: 8), spacing: 0) {
            ForEach(items, id: \.self) { item in
                Button { picked(item) } label: {
                    glyph(item).frame(width: 24, height: 24).scaleEffect(hover == item ? 1.15 : 1)
                        .frame(width: 34, height: 34)
                        .background(RoundedRectangle(cornerRadius: 8).fill(hover == item ? Theme.group : .clear).padding(2))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { if $0 { hover = item } else if hover == item { hover = nil } }
            }
        }
    }

    @ViewBuilder private func glyph(_ item: Item) -> some View {
        switch item {
        case .text(let e): Text(e).font(.system(size: 21))
        case .server(let id, let name): RemoteImage(url: "https://cdn.discordapp.com/emojis/\(id).png?size=48").help(":\(name):")
        }
    }
}
