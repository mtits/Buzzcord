import AppKit
import Combine
import SwiftUI

enum CallAction {
    case camera, screen
    case watch(String)   // whose screen
}

// The video window of a call, for both layouts: everyone's cameras and shared screens, and ours.
// Closing it turns our camera and screen share off, and leaves the call itself alone.
@MainActor
enum CallWindow {
    private(set) static var current: CallWindowController?

    static func open(_ call: VoiceCall?, _ action: CallAction? = nil) {
        guard let call, !call.ended else { return }
        let c = make(call)
        switch action {
        case .watch(let owner): call.video.watch(owner)
        case .camera: if c.stage.camera == nil { c.stage.toggleCamera() }
        case .screen: if c.stage.screen == nil { c.stage.toggleScreen() }
        case nil: break
        }
        AppDelegate.bringForward(c.window)
    }

    // The Camera and Share buttons elsewhere: on opens the window, off needs no window.
    static func toggle(_ call: VoiceCall?, screen: Bool) {
        guard let call else { return }
        if !(screen ? call.sharing : call.cameraOn) { open(call, screen ? .screen : .camera); return }
        if screen { current?.stage.toggleScreen() } else { current?.stage.toggleCamera() }
    }

    // The window for this call, without showing it.
    static func make(_ call: VoiceCall) -> CallWindowController {
        if let current, current.stage.call === call { return current }
        current?.close()
        let c = CallWindowController(call)
        current = c
        return c
    }

    fileprivate static func closed(_ c: CallWindowController) { if current === c { current = nil } }
}

@MainActor
final class CallWindowController: NSWindowController, NSWindowDelegate {
    private final class Window: NSWindow {
        var leaveFull: (() -> Void)?
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 && styleMask.contains(.fullScreen) { leaveFull?() } else { super.keyDown(with: event) }   // Esc
        }
    }

    let stage: CallStage
    private var watching: [AnyCancellable] = []

    fileprivate init(_ call: VoiceCall) {
        stage = CallStage(call)
        let area = NSScreen.main?.visibleFrame.size ?? CGSize(width: 960, height: 640)
        func saved(_ key: String, _ usual: Double) -> Double { (Prefs.d.object(forKey: key) as? NSNumber)?.doubleValue ?? usual }
        let size = CGSize(width: min(saved("Call.Width", 960), area.width), height: min(saved("Call.Height", 640), area.height))
        let w = Window(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init(window: w)
        w.isReleasedWhenClosed = false
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.toolbar = NSToolbar()   // empty: it lines the window's buttons up with our header
        w.toolbarStyle = .unifiedCompact
        w.titlebarSeparatorStyle = .none
        w.collectionBehavior = .fullScreenPrimary
        w.contentMinSize = CGSize(width: 380, height: 320)
        w.contentView = NSHostingView(rootView: CallView(stage: stage, call: call))
        w.setContentSize(size)
        w.center()
        w.delegate = self
        w.leaveFull = { [weak self] in
            guard let self else { return }
            if let t = stage.fullTile { stage.full(t) } else { window?.toggleFullScreen(nil) }
        }
        stage.window = w
        w.title = call.title
        watching = [
            VoiceManager.shared.$current.receive(on: DispatchQueue.main).sink { [weak self] now in if now !== call { self?.close() } },
            call.$channel.receive(on: DispatchQueue.main).sink { [weak w] _ in w?.title = call.title },
        ]
    }

    required init?(coder: NSCoder) { fatalError() }

    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposed: NSApplication.PresentationOptions) -> NSApplication.PresentationOptions {
        [.fullScreen, .autoHideMenuBar, .autoHideDock, .autoHideToolbar]
    }
    func windowDidExitFullScreen(_ notification: Notification) { stage.fullTile = nil }
    func windowDidEnterFullScreen(_ notification: Notification) { stage.objectWillChange.send() }

    func windowWillClose(_ notification: Notification) {
        if let window, let size = window.contentView?.frame.size, !window.styleMask.contains(.fullScreen), !VoiceManager.quiet {
            Prefs.set("Call.Width", Double(size.width))
            Prefs.set("Call.Height", Double(size.height))
        }
        stage.close()
        CallWindow.closed(self)
    }
}
