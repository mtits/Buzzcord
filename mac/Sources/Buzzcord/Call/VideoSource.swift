import AVFoundation
import ScreenCaptureKit

// Where our own video comes from. Pictures arrive on the queue that was given, the encoder's.
protocol VideoSource: AnyObject {
    func stop()
}

final class Camera: NSObject, VideoSource, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    static let choice = "Camera"   // the setting: which one, if there's more than one
    static let didntStart = "The camera is in use by another app, or didn't start."

    static var all: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video, position: .unspecified).devices
    }

    // The chosen one while it's there, else the Mac's own choice.
    static var preferred: AVCaptureDevice? {
        Prefs.string(choice).flatMap { AVCaptureDevice(uniqueID: $0) } ?? AVCaptureDevice.default(for: .video) ?? all.first
    }

    // nil when we may film; otherwise what to tell the user.
    static func allowed() async -> String? {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return nil
        case .notDetermined: if await AVCaptureDevice.requestAccess(for: .video) { return nil }
        default: break
        }
        return "macOS is blocking the camera. Turn it on in System Settings > Privacy & Security > Camera."
    }

    let device: AVCaptureDevice
    private let session = AVCaptureSession()
    private let work = DispatchQueue(label: "Buzzcord camera")   // starting takes a second or so
    private let onFrame: (CVPixelBuffer) -> Void
    private var watching: [NSObjectProtocol] = []

    // onLost: it was unplugged, or stopped with an error.
    init(_ device: AVCaptureDevice, _ q: DispatchQueue, onFrame: @escaping (CVPixelBuffer) -> Void, onLost: @escaping (String) -> Void) throws {
        self.device = device
        self.onFrame = onFrame
        super.init()
        let input = try AVCaptureDeviceInput(device: device), output = AVCaptureVideoDataOutput()
        guard session.canAddInput(input), session.canAddOutput(output) else { throw NSError(domain: "Buzzcord", code: 1) }
        session.beginConfiguration()
        session.addInput(input)
        session.addOutput(output)
        session.sessionPreset = session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .high
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: q)
        session.commitConfiguration()
        let center = NotificationCenter.default
        watching = [
            center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: .main) { _ in onLost("The camera was unplugged or turned off.") },
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { n in
                Log.write("camera: \((n.userInfo?[AVCaptureSessionErrorKey] as? Error)?.localizedDescription ?? "stopped")")
                onLost(Camera.didntStart)
            },
        ]
        work.async { self.session.startRunning() }
    }

    func stop() {
        for w in watching { NotificationCenter.default.removeObserver(w) }
        watching = []
        work.async { self.session.stopRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        if let p = CMSampleBufferGetImageBuffer(sample) { onFrame(p) }
    }
}

// A window or display, picked in macOS's own picker. That also gives permission for just that one,
// so Buzzcord never needs Screen Recording access.
final class ScreenShare: NSObject, VideoSource, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let q: DispatchQueue, max: Int
    private let onFrame: (CVPixelBuffer) -> Void, onEnd: (String?) -> Void
    private var stream: SCStream?
    private var source = CGSize.zero   // in pixels

    // onEnd: the window was closed, or sharing was stopped in the menu bar (nil), or it failed (why).
    init(_ filter: SCContentFilter, _ max: Int, _ q: DispatchQueue, onFrame: @escaping (CVPixelBuffer) -> Void, onEnd: @escaping (String?) -> Void) {
        self.q = q
        self.max = max
        self.onFrame = onFrame
        self.onEnd = onEnd
        super.init()
        source = ScreenShare.size(filter)
        let s = SCStream(filter: filter, configuration: settings(), delegate: self)
        stream = s
        do { try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: q) } catch { onEnd(ScreenShare.failed(error)); return }
        s.startCapture { error in
            if let error { DispatchQueue.main.async { onEnd(ScreenShare.failed(error)) } }
        }
    }

    static func failed(_ e: Error) -> String { "The screen can't be shared: \(e.localizedDescription)" }

    private static func size(_ f: SCContentFilter) -> CGSize {
        CGSize(width: f.contentRect.width * CGFloat(f.pointPixelScale), height: f.contentRect.height * CGFloat(f.pointPixelScale))
    }

    // As big as it goes out, so the scaling is done by the time a picture gets here.
    private func settings() -> SCStreamConfiguration {
        let c = SCStreamConfiguration(), to = VideoEncoder.fit(Int(Swift.max(source.width, 2)), Int(Swift.max(source.height, 2)), max)
        c.width = to.width
        c.height = to.height
        c.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        c.colorSpaceName = CGColorSpace.itur_709
        c.queueDepth = 6   // the encoder and the window hold on to a few
        return c
    }

    // Another window, picked from the menu bar while sharing.
    func change(_ filter: SCContentFilter) {
        q.async {
            self.source = ScreenShare.size(filter)
            self.stream?.updateContentFilter(filter) { e in if let e { Log.write("screen: \(e.localizedDescription)") } }
            self.stream?.updateConfiguration(self.settings()) { _ in }
        }
    }

    func stop() { q.async { self.stream?.stopCapture { _ in }; self.stream = nil } }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) { take(sample) }

    func take(_ sample: CMSampleBuffer) {
        let notes = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first ?? [:]
        guard (notes[.status] as? Int).flatMap(SCFrameStatus.init(rawValue:)) == .complete, let p = CMSampleBufferGetImageBuffer(sample) else { return }   // nothing new to see
        if let now = ScreenShare.original(notes), abs(now.width - source.width) > 1 || abs(now.height - source.height) > 1 {
            source = now   // the shared window changed size
            stream?.updateConfiguration(settings()) { _ in }
        }
        onFrame(p)
    }

    // How big the shared window is, in pixels, from what macOS says about a picture of it.
    static func original(_ notes: [SCStreamFrameInfo: Any]) -> CGSize? {
        guard let dict = notes[.contentRect] as? NSDictionary, let r = CGRect(dictionaryRepresentation: dict), let shrunk = notes[.contentScale] as? Double,
              let perPoint = notes[.scaleFactor] as? Double, shrunk > 0, r.width > 0, r.height > 0 else { return nil }
        return CGSize(width: (r.width / shrunk * perPoint).rounded(), height: (r.height / shrunk * perPoint).rounded())
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let code = (error as NSError).code
        Log.write("screen: stopped (\(code))")
        let theyDid = [SCStreamError.userStopped, .noCaptureSource, .userDeclined].contains { $0.rawValue == code }
        DispatchQueue.main.async { self.onEnd(theyDid ? nil : ScreenShare.failed(error)) }
    }
}

// macOS's own picker for a window or display.
@MainActor
final class ScreenPicker: NSObject, SCContentSharingPickerObserver {
    enum Answer { case picked(SCContentFilter), cancelled, failed(String) }
    static let shared = ScreenPicker()
    private var answer: ((Answer) -> Void)?

    // It stays in the menu bar while sharing, so there can be more than one answer.
    func open(without window: Int, _ answer: @escaping (Answer) -> Void) {
        let picker = SCContentSharingPicker.shared
        if self.answer == nil { picker.add(self) }
        self.answer = answer
        var c = SCContentSharingPickerConfiguration()
        c.allowedPickerModes = [.singleWindow, .singleDisplay]
        c.excludedWindowIDs = [window]   // a picture of itself in itself
        picker.defaultConfiguration = c
        picker.isActive = true
        picker.present()
    }

    func close() {
        guard answer != nil else { return }
        answer = nil
        SCContentSharingPicker.shared.isActive = false
        SCContentSharingPicker.shared.remove(self)
    }

    private nonisolated func say(_ a: Answer) {
        nonisolated(unsafe) let a = a
        DispatchQueue.main.async { self.answer?(a) }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) { say(.picked(filter)) }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) { say(.cancelled) }
    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) { say(.failed(ScreenShare.failed(error))) }
}
