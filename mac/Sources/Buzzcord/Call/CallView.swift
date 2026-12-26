import SwiftUI

// The call window's contents: a tile for everyone, one more for every shared screen, and the
// buttons. The same look as ui/style.css gives it on Windows.
private enum Look {
    static let bg = Theme.dyn(0xFFFFFF, 0x1C1925), stage = Theme.dyn(0xEFECF6, 0x131119), line = Theme.dyn(0xE2DDEC, 0x322D3F)
    static let ink = Theme.dyn(0x211C2C, 0xEDEAF4), dim = Theme.dyn(0x6A627A, 0xA49CB6)
    static let accent = Theme.dyn(0x6A45D1, 0xA68AF5), accentInk = Theme.dyn(0xFFFFFF, 0x171226)
    static let soft = Theme.dyn(0xE9E2FB, 0x352B57), hover = Theme.dyn(0xEEEAF6, 0x262133)
    static let ok = Theme.dyn(0x177A45, 0x6CD79B), bad = Theme.dyn(0xC02A3F, 0xFF8C9B), badBg = Theme.dyn(0xFBE3E6, 0x472029)
    static let hang = hex(0xCF2F47), talking = hex(0x2EC04F), screen = hex(0x0B0910), onScreen = hex(0xEDEAF4), dimOnScreen = hex(0xC9C2D8)
    static let plate = Color(.sRGB, red: 18 / 255, green: 12 / 255, blue: 32 / 255, opacity: 0.72)
    static let faces: [UInt32] = [0xC2410C, 0xA16207, 0x4D7C0F, 0x0F766E, 0x0369A1, 0x4F46E5, 0x9333EA, 0xBE185D]

    static func hex(_ v: UInt32) -> Color { Theme.dyn(v, v) }
}

struct CallView: View {
    @ObservedObject var stage: CallStage
    @ObservedObject var call: VoiceCall

    var body: some View {
        let _ = call.tick
        Group {
            if let tile = stage.fullTile {
                TileView(stage: stage, call: call, tile: tile, small: false).background(Look.screen)
            } else {
                VStack(spacing: 0) {
                    header
                    Look.line.frame(height: 1)
                    GeometryReader { g in tiles(g.size) }.padding(8).background(Look.stage)
                    Look.line.frame(height: 1)
                    buttons
                }
            }
        }
        .foregroundStyle(Look.ink)
        .background(Look.bg)
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                ForEach(stage.toasts) { t in
                    Text(t.text).font(.system(size: 13)).foregroundStyle(.white).padding(.horizontal, 16).padding(.vertical, 9)
                        .background(Look.hex(0x2C2440), in: RoundedRectangle(cornerRadius: 12)).shadow(color: .black.opacity(0.25), radius: 10, y: 3)
                }
            }
            .frame(maxWidth: 480).padding(.horizontal, 16).padding(.bottom, 78).allowsHitTesting(false)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack(spacing: 9) {
            Circle().fill(call.connected ? Look.hex(0x2FB466) : Look.hex(0xE0A020)).frame(width: 11, height: 11).accessibilityHidden(true)
            Text(call.title).font(.system(size: 14, weight: .semibold))
            Text(status).font(.system(size: 12)).foregroundStyle(Look.dim)
            Spacer(minLength: 0)
            if call.encrypted, let code = call.privacyCode {
                Label("Encrypted", systemImage: "lock.fill").font(.system(size: 12)).foregroundStyle(Look.ok)
                    .help("End-to-end encrypted, video too. If everyone in the call sees the same code, nobody is listening in.\n" + code)
            }
        }
        .lineLimit(1)
        .padding(.trailing, 14)
        .padding(.leading, stage.window?.styleMask.contains(.fullScreen) == true ? 14 : 80)   // the window's own buttons
        .frame(height: 40)
    }

    private var status: String {
        (call.error ?? (call.securing ? "Securing the call…" : call.state)) + (call.connected && call.pingMs >= 0 ? ", \(call.pingMs) ms" : "")
    }

    // MARK: - tiles

    // The biggest 16:9 tiles that fit, or one big and the rest in a strip.
    @ViewBuilder private func tiles(_ size: CGSize) -> some View {
        let all = stage.tiles
        if let big = stage.spotlight, all.contains(big) {
            VStack(spacing: 8) {
                TileView(stage: stage, call: call, tile: big, small: false)
                if all.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(all.filter { $0 != big }, id: \.self) { TileView(stage: stage, call: call, tile: $0, small: true).frame(width: 168, height: 95) }
                        }
                        .padding(3)   // room for the talking ring
                    }
                    .frame(height: 101)
                }
            }
        } else {
            let grid = CallView.grid(all.count, size)
            ZStack {
                ForEach(Array(all.enumerated()), id: \.element) { i, tile in
                    TileView(stage: stage, call: call, tile: tile, small: false).frame(width: grid[i].width, height: grid[i].height).position(x: grid[i].midX, y: grid[i].midY)
                }
            }
        }
    }

    static func grid(_ n: Int, _ size: CGSize) -> [CGRect] {
        if n == 0 { return [] }
        let gap: CGFloat = 8
        var width: CGFloat = 0, columns = 1
        for c in 1...n {
            let rows = CGFloat((n + c - 1) / c), cols = CGFloat(c)
            let w = min((size.width - gap * (cols - 1)) / cols, (size.height - gap * (rows - 1)) / rows * 16 / 9)
            if w > width { width = w; columns = c }
        }
        width = max(width.rounded(.down), 120)
        let height = width * 9 / 16, rows = (n + columns - 1) / columns
        let top = (size.height - CGFloat(rows) * height - CGFloat(rows - 1) * gap) / 2
        return (0..<n).map { i in
            let row = i / columns, inRow = min(columns, n - row * columns)
            let left = (size.width - CGFloat(inRow) * width - CGFloat(inRow - 1) * gap) / 2
            return CGRect(x: left + CGFloat(i % columns) * (width + gap), y: top + CGFloat(row) * (height + gap), width: width, height: height)
        }
    }

    // MARK: - buttons

    private var buttons: some View {
        HStack(spacing: 10) {
            RoundButton(icon: call.muted ? "mic.slash.fill" : "mic.fill", label: call.muted ? "Unmute" : "Mute", on: call.muted, red: true) { call.setMuted(!call.muted) }
            RoundButton(icon: call.deafened ? "headphones.slash" : "headphones", label: call.deafened ? "Undeafen" : "Deafen", on: call.deafened, red: true) { call.setDeafened(!call.deafened) }
            HStack(spacing: 0) {
                RoundButton(icon: "video.fill", label: stage.camera != nil ? "Turn the camera off" : "Turn the camera on", on: stage.camera != nil) { stage.toggleCamera() }
                Button { stage.showCameraMenu() } label: { Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(Look.dim).frame(width: 20, height: 32).contentShape(Rectangle()) }
                    .buttonStyle(.plain).help("Choose a camera").accessibilityLabel("Choose a camera")
            }
            RoundButton(icon: "display", label: stage.screen != nil ? "Stop sharing" : "Share a screen or window", on: stage.screen != nil) { stage.toggleScreen() }
            RoundButton(icon: "phone.down.fill", label: "Hang up", hang: true) { call.leave() }
        }
        .padding(10)
        .frame(maxWidth: .infinity)
    }
}

private struct RoundButton: View {
    let icon: String, label: String
    var on = false, red = false, hang = false
    let action: () -> Void
    @State private var over = false

    var body: some View {
        let back = hang ? Look.hang : on ? (red ? Look.badBg : Look.accent) : over ? Look.soft : Look.hover
        let front = hang ? .white : on ? (red ? Look.bad : Look.accentInk) : Look.ink
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 18)).foregroundStyle(front).frame(width: 46, height: 46).background(back, in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct TileView: View {
    @ObservedObject var stage: CallStage
    @ObservedObject var call: VoiceCall
    let tile: VideoTile
    let small: Bool
    @State private var over = false

    var body: some View {
        let _ = call.tick
        let u = tile.owner, name = call.session.name(u), me = u == call.session.me?.id
        let picture = stage.pictures[tile].flatMap { $0.shown ? $0 : nil }
        let shape = RoundedRectangle(cornerRadius: stage.fullTile == nil ? 14 : 0)
        ZStack {
            // The whole tile is a button, with the other ones on top of it.
            Button { stage.click(tile, count: NSApp.currentEvent.map { $0.type == .leftMouseUp ? $0.clickCount : 1 } ?? 1) } label: {
                ZStack {
                    tile.isScreen || stage.fullTile != nil ? Look.screen : Look.soft
                    if let picture { PictureHolder(view: picture).allowsHitTesting(false) } else if !tile.isScreen { face(name, me) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(Still())
            .accessibilityLabel(tile.isScreen ? name + "'s screen" : name)
            if picture == nil && tile.isScreen { screenWait(name, me) }
        }
        .overlay(alignment: .bottomLeading) { label(name, me).padding(8) }
        .overlay(alignment: .topTrailing) {
            if over && !small {
                Button { stage.full(tile) } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).frame(width: 32, height: 32)
                        .background(Look.plate, in: RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain).help("Full screen").accessibilityLabel("Full screen").padding(6)
            }
        }
        .clipShape(shape)
        .overlay { if !tile.isScreen && call.isSpeaking(u) { shape.inset(by: -1.5).stroke(Look.talking, lineWidth: 3) } }
        .onHover { over = $0 }
        .contextMenu {
            Button(stage.fullTile == nil ? "Full Screen" : "Leave Full Screen") { stage.full(tile) }
            if !me {
                Menu("Volume: \(call.volume(u))%") {
                    ForEach([0, 25, 50, 75, 100, 150, 200], id: \.self) { v in Button("\(v)%") { call.setVolume(u, v) } }
                }
            }
            if call.account != nil { Button("View Profile") { call.account?.showProfile(u, guildId: call.guildId) } }
        }
        .accessibilityElement(children: .contain)
    }

    // A picture shouldn't flash when it's pressed.
    private struct Still: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label }
    }

    private func face(_ name: String, _ me: Bool) -> some View {
        VStack(spacing: 10) {
            Face(url: call.session.user(tile.owner).avatarUrl(256), name: name, id: tile.owner, size: small ? 44 : 84)
            if !me && !small && call.hasCamera(tile.owner) { Text("Camera is starting…").font(.system(size: 12)).foregroundStyle(Look.dim) }
        }
        .padding(.bottom, small ? 10 : 20)
    }

    private func screenWait(_ name: String, _ me: Bool) -> some View {
        VStack(spacing: 10) {
            Group {
                if !small { Image(systemName: "display").font(.system(size: 34)) }
                if call.isWatching(tile.owner) { Text("Opening the screen…").font(.system(size: 12)).foregroundStyle(Look.dimOnScreen) }
                else if !me && !small { Text(name + " is sharing their screen").font(.system(size: 14, weight: .bold)).multilineTextAlignment(.center) }
            }
            .allowsHitTesting(false)
            if !me && !call.isWatching(tile.owner) {
                Button { stage.watch(tile.owner) } label: {
                    Text("Watch").font(.system(size: 13, weight: .semibold)).foregroundStyle(Look.accentInk).padding(.horizontal, 16).padding(.vertical, 7).background(Look.accent, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
        }
        .foregroundStyle(Look.onScreen)
        .padding(.init(top: 10, leading: 10, bottom: small ? 26 : 30, trailing: 10))
    }

    @ViewBuilder private func label(_ name: String, _ me: Bool) -> some View {
        let u = tile.owner
        HStack(spacing: 6) {
            Group {
                if tile.isScreen {
                    Image(systemName: "display")
                    Text(me ? "Your screen" + (call.isLive(u) ? "" : ", starting…") : name + "'s screen")
                } else {
                    if call.isMuted(u) { Image(systemName: "mic.slash.fill").accessibilityLabel("Muted") }
                    Text(me ? name + " (you)" : name)
                }
            }
            .allowsHitTesting(false)
            if tile.isScreen && call.isWatching(u) { Button { call.video.stopWatching(u) } label: { Text("Stop watching").underline() }.buttonStyle(.plain) }
        }
        .font(.system(size: 12.5, weight: .semibold)).lineLimit(1).foregroundStyle(.white)
        .padding(.horizontal, 9).padding(.vertical, 3)
        .background { RoundedRectangle(cornerRadius: 9).fill(Look.plate).allowsHitTesting(false) }
    }
}

// Initials until the picture has loaded, and if it never does.
private struct Face: View {
    let url: String, name: String, id: String, size: CGFloat
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Look.hex(Look.faces[Int((UInt64(id) ?? 0) % 8)])
            if let image { Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill) } else {
                let words = name.split(separator: " ")
                Text(String([words.first, words.count > 1 ? words.last : nil].compactMap { $0?.first }).uppercased()).font(.system(size: size * 0.38, weight: .semibold)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
        .task(id: url) { image = await ImageCache.shared.get(url) }
    }
}

// The picture moves along when its tile is drawn somewhere else (the strip, the full screen).
private struct PictureHolder: NSViewRepresentable {
    let view: PictureView

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ host: NSView, context: Context) {
        if view.superview === host { return }
        view.frame = host.bounds
        view.autoresizingMask = [.width, .height]
        host.subviews = [view]
    }
}
