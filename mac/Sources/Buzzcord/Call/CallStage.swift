import AppKit
import AVFoundation
import Combine
import os

// What the call window films and shows: our camera and screen on their way out, and a decoder
// and a picture for everyone else's. CallView draws it; CallVideo sends and receives.
@MainActor
final class CallStage: ObservableObject {
    struct Toast: Identifiable {
        let id = UUID()
        let text: String
    }

    // Our camera or screen while it's on.
    final class Film {
        let encoder: VideoEncoder
        var source: VideoSource?
        init(_ encoder: VideoEncoder) { self.encoder = encoder }
    }

    // The demo and the tests film made-up pictures: (is it the screen, the queue, where pictures go).
    static var pretend: ((Bool, DispatchQueue, @escaping (CVPixelBuffer) -> Void) -> VideoSource)?

    let call: VoiceCall
    weak var window: NSWindow?
    @Published private(set) var camera: Film?
    @Published private(set) var screen: Film?
    @Published private(set) var spotlight: VideoTile?
    @Published var fullTile: VideoTile?
    @Published private(set) var toasts: [Toast] = []
    private(set) var pictures: [VideoTile: PictureView] = [:]

    private let decoders = OSAllocatedUnfairLock(uncheckedState: [VideoTile: VideoDecoder]())   // the connections look here
    private var busy = false, closed = false
    private var hadCamera = false, wasSharing = false
    private var watching: AnyCancellable?
    // Sharing another window means this one is behind it, and it has to keep going.
    private let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "Video call")

    init(_ call: VoiceCall) {
        self.call = call
        let decoders = decoders
        call.video.wires.set {
            $0.onPicture = { tile, frame, key, time in decoders.withLockUnchecked { $0[tile] }?.add(frame, key: key, time: time) }
            $0.onKeyframeWanted = { [weak self] screen in DispatchQueue.main.async { self?.film(screen)?.encoder.key() } }
            $0.onBitrateWanted = { [weak self] screen, bps in DispatchQueue.main.async { self?.film(screen)?.encoder.rate(bps) } }
        }
        call.video.onNotice = { [weak self] in self?.toast($0) }
        call.video.show(true)
        watching = call.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.sync() }
        sync()
    }

    func close() {
        if closed { return }
        closed = true
        watching = nil
        stop(false)
        stop(true)
        call.video.show(false)
        call.video.wires.set { $0.onPicture = nil; $0.onKeyframeWanted = nil; $0.onBitrateWanted = nil }
        call.video.onNotice = nil
        decoders.withLockUnchecked { $0 = [:] }
        ProcessInfo.processInfo.endActivity(activity)
    }

    private var me: String { call.session.me?.id ?? "" }
    private func film(_ screen: Bool) -> Film? { screen ? self.screen : camera }

    // MARK: - our camera and screen

    func toggleCamera(_ id: String? = nil) {
        if camera != nil && id == nil { stop(false); return }
        if busy { return }
        busy = true
        Task {
            defer { busy = false }
            if let why = await startCamera(id) {
                toast(why)
                stop(false)
            }
        }
    }

    // What went wrong, or nil.
    private func startCamera(_ id: String?) async -> String? {
        if let pretend = CallStage.pretend { start(false) { q, frame, _ in pretend(false, q, frame) }; return nil }
        if let id { Prefs.set(Camera.choice, id) }
        guard let device = Camera.preferred else { return "No camera found. Plug one in and try again." }
        if let why = await Camera.allowed() { return why }
        if closed || call.ended { return nil }
        do { try start(false) { q, frame, lost in try Camera(device, q, onFrame: frame, onLost: { lost($0) }) } } catch {
            Log.write("camera: \(error.localizedDescription)")
            return Camera.didntStart
        }
        return nil
    }

    func toggleScreen() {
        if screen != nil { stop(true); return }
        if let pretend = CallStage.pretend { start(true) { q, frame, _ in pretend(true, q, frame) }; return }
        ScreenPicker.shared.open(without: window?.windowNumber ?? 0) { [weak self] answer in
            guard let self, !closed, !call.ended else { return }
            switch answer {
            case .picked(let filter):
                if let share = screen?.source as? ScreenShare { share.change(filter); return }
                let max = call.maxScreenHeight
                start(true) { q, frame, lost in ScreenShare(filter, max, q, onFrame: frame, onEnd: lost) }
            case .cancelled: if screen == nil { ScreenPicker.shared.close() }
            case .failed(let why):
                toast(why)
                if screen == nil { ScreenPicker.shared.close() }
            }
        }
    }

    private typealias Source = (DispatchQueue, @escaping (CVPixelBuffer) -> Void, @escaping (String?) -> Void) throws -> VideoSource

    private func start(_ isScreen: Bool, _ source: Source) rethrows {
        let wires = call.video.wires
        weak var mine: Film?
        // News from this film only, while it's still the one that's on.
        func now(_ what: @escaping @MainActor (CallStage) -> Void) {
            DispatchQueue.main.async { [weak self] in if let self, let mine, film(isScreen) === mine { what(self) } }
        }
        let encoder = VideoEncoder(max: isScreen ? call.maxScreenHeight : 720, onPicture: { f, t in if isScreen { wires.sendScreen(f, t) } else { wires.sendCamera(f, t) } },
                                   onSize: { w, h in now { if isScreen { $0.call.video.startSharing(w, h) } else { $0.call.video.setCamera(true, w, h) } } },
                                   onFail: { why in now { $0.toast(why); $0.stop(isScreen) } })
        let made = Film(encoder)
        mine = made
        let view = picture(isScreen ? .screen(me) : .camera(me), mirrored: !isScreen)
        do {
            made.source = try source(encoder.q, { view.show($0); encoder.add($0) }, { why in now { if let why { $0.toast(why) }; $0.stop(isScreen) } })
        } catch {
            encoder.stop()
            throw error
        }
        // Another camera: the call goes on with the new one's pictures.
        if isScreen { screen = made } else {
            end(camera)
            camera = made
        }
    }

    private func end(_ film: Film?) {
        film?.source?.stop()
        film?.encoder.stop()
    }

    private func stop(_ isScreen: Bool) {
        end(film(isScreen))
        if isScreen {
            screen = nil
            ScreenPicker.shared.close()
            if call.sharing { call.video.stopSharing() }
        } else {
            camera = nil
            if call.cameraOn { call.video.setCamera(false) }
        }
        pictures.removeValue(forKey: isScreen ? .screen(me) : .camera(me))
    }

    func showCameraMenu() {
        let menu = NSMenu(), all = CallStage.pretend == nil ? Camera.all : [], using = (camera?.source as? Camera)?.device.uniqueID
        for c in all {
            let item = ClosureMenuItem(title: c.localizedName) { [weak self] in self?.toggleCamera(c.uniqueID) }
            item.state = c.uniqueID == using ? .on : .off
            menu.addItem(item)
        }
        if all.isEmpty { menu.addItem(withTitle: "No camera found", action: nil, keyEquivalent: "") }
        if let event = NSApp.currentEvent, let view = window?.contentView { NSMenu.popUpContextMenu(menu, with: event, for: view) }
    }

    // MARK: - everyone's pictures

    private func sync() {
        if closed { return }
        // Discord ended ours, or the call came back without video: let go of the camera or screen too.
        if hadCamera && !call.cameraOn && camera != nil { stop(false) }
        if wasSharing && !call.sharing && screen != nil { stop(true) }
        hadCamera = call.cameraOn
        wasSharing = call.sharing

        var wanted: Set<VideoTile> = []
        for u in call.participants where u != me {
            if call.hasCamera(u) { wanted.insert(.camera(u)) }
            if call.isWatching(u) { wanted.insert(.screen(u)) }
        }
        let have = Set(decoders.withLockUnchecked { $0.keys })
        for tile in wanted.subtracting(have) {
            let view = picture(tile), video = call.video
            let decoder = VideoDecoder(onFrame: { view.show($0) }, onBroken: { [weak video] in DispatchQueue.main.async { video?.restart(tile) } })
            decoders.withLockUnchecked { $0[tile] = decoder }
        }
        for tile in have.subtracting(wanted) {
            decoders.withLockUnchecked { $0[tile] = nil }
            pictures.removeValue(forKey: tile)
        }
        if let t = spotlight, !tiles.contains(t) { spotlight = nil }
        if let t = fullTile, !tiles.contains(t) { full(t) }
    }

    private func picture(_ tile: VideoTile, mirrored: Bool = false) -> PictureView {
        let v = PictureView(mirrored: mirrored)
        v.onFirst = { [weak self] in DispatchQueue.main.async { self?.objectWillChange.send() } }
        pictures[tile] = v
        return v
    }

    // A tile for everyone, one more for every shared screen.
    var tiles: [VideoTile] {
        call.participants.flatMap { u in call.hasScreen(u) || u == me && screen != nil ? [.camera(u), .screen(u)] : [VideoTile.camera(u)] }
    }

    func watch(_ owner: String) {
        spotlight = .screen(owner)
        call.video.watch(owner)
    }

    // MARK: - clicks

    private var clicked: (tile: VideoTile, before: VideoTile?)?

    // One click for a big tile and the rest in a strip, two for the full screen. The first click
    // already moved things, so the second one belongs to the tile that was clicked then.
    func click(_ tile: VideoTile, count: Int) {
        if count > 1, let c = clicked {
            spotlight = c.before
            full(c.tile)
            clicked = nil
            return
        }
        clicked = (tile, spotlight)
        spotlight = spotlight == tile ? nil : tile
    }

    private var wasFull = false   // the window already filled the screen before a tile did

    func full(_ tile: VideoTile) {
        guard let window else { return }
        let isFull = window.styleMask.contains(.fullScreen)
        if fullTile != nil {
            fullTile = nil
            if isFull && !wasFull { window.toggleFullScreen(nil) }
        } else {
            wasFull = isFull
            fullTile = tile
            if !isFull { window.toggleFullScreen(nil) }
        }
    }

    // MARK: - messages

    func toast(_ text: String) {
        let t = Toast(text: text)
        toasts = (toasts + [t]).suffix(4)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { [weak self] in self?.toasts.removeAll { $0.id == t.id } }
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}

// Shows frames as they come, from whatever thread they come on.
final class PictureView: NSView {
    private nonisolated(unsafe) let frames: AVSampleBufferVideoRenderer   // made for any thread
    private let display = AVSampleBufferDisplayLayer()
    private nonisolated let seen = OSAllocatedUnfairLock(initialState: false)
    nonisolated(unsafe) var onFirst: (() -> Void)?
    nonisolated var shown: Bool { seen.withLock { $0 } }

    init(mirrored: Bool) {
        frames = display.sampleBufferRenderer
        super.init(frame: .zero)
        layer = CALayer()
        wantsLayer = true
        display.videoGravity = .resizeAspect
        if mirrored { display.transform = CATransform3DMakeScale(-1, 1, 1) }
        layer?.addSublayer(display)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        display.bounds = bounds
        display.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    nonisolated func show(_ p: CVPixelBuffer) {
        var format: CMVideoFormatDescription?, sample: CMSampleBuffer?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: p, formatDescriptionOut: &format)
        guard let format else { return }
        var now = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: p, formatDescription: format, sampleTiming: &now, sampleBufferOut: &sample)
        guard let sample else { return }
        if let notes = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] { notes.first?[kCMSampleAttachmentKey_DisplayImmediately] = true }
        if frames.status == .failed { frames.flush() }
        frames.enqueue(sample)
        if !seen.withLock({ s in defer { s = true }; return s }) { onFirst?() }
    }
}
