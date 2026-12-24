import CoreMedia
import Foundation
import VideoToolbox

// H.264 in and out with VideoToolbox: a camera or screen becomes encoded pictures, and other
// people's pictures become frames to show. Sending them is CallVideo's job. VideoToolbox puts a
// length before every part and keeps the settings apart; Discord wants start codes (Annex B) and
// the settings in front of every full picture.

// Films a source. onSize comes before the first picture and when a shared window is resized.
final class VideoEncoder: @unchecked Sendable {
    let q = DispatchQueue(label: "Buzzcord video encoder", qos: .userInitiated)   // sources deliver here
    private let max: Int   // height, of a 16:9 picture
    private let onPicture: ([UInt8], UInt32) -> Void, onSize: (Int, Int) -> Void, onFail: (String) -> Void

    private var session: VTCompressionSession?
    private var shape = (0, 0), size = (0, 0)
    private var bps = 1_500_000
    private var wantKey = true, soft: Bool, stopped = false
    private var last: CVPixelBuffer?, lastAt = 0.0
    private var waiting = 0, errors = 0
    private var idle: DispatchSourceTimer?

    init(max: Int, soft: Bool = false, onPicture: @escaping ([UInt8], UInt32) -> Void, onSize: @escaping (Int, Int) -> Void, onFail: @escaping (String) -> Void) {
        self.max = max
        self.soft = soft
        self.onPicture = onPicture
        self.onSize = onSize
        self.onFail = onFail
        // A still screen gives no frames; people who just joined, or lost some, need one anyway.
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + .milliseconds(150), repeating: .milliseconds(150))
        t.setEventHandler { [weak self] in
            guard let self, let last, VideoEncoder.now - lastAt > (wantKey ? 0.1 : 0.9) else { return }
            encode(last)
        }
        idle = t
        t.resume()
    }

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    func key() { q.async { self.wantKey = true } }

    func rate(_ bitsPerSecond: Int) {
        q.async {
            self.bps = bitsPerSecond
            self.applyRate()
        }
    }

    func stop() {
        q.async {
            self.stopped = true
            self.idle?.cancel()
            self.close()
            self.last = nil
        }
    }

    // On q.
    func add(_ picture: CVPixelBuffer) {
        if stopped { return }
        last = picture
        if VideoEncoder.now - lastAt >= 0.025 { encode(picture) }   // 30 a second is plenty, and they come a little early or late
    }

    // How big a source goes out: never enlarged, and always even.
    static func fit(_ width: Int, _ height: Int, _ max: Int) -> (width: Int, height: Int) {
        let w = Double(width), h = Double(height), most = Double(max)
        let k = min(1, most * 16 / 9 / w, most / h)
        func even(_ x: Double) -> Int { Swift.max(2, Int((x * k / 2).rounded()) * 2) }
        return (even(w), even(h))
    }

    private func configure(_ width: Int, _ height: Int) -> Bool {
        close()
        let to = VideoEncoder.fit(width, height, max)
        // Not the low-latency mode: on a slow line it shows one picture a second, and this one stays at 30.
        let spec: [CFString: Any] = soft ? [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: false] : [:]
        var made: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: nil, width: Int32(to.width), height: Int32(to.height), codecType: kCMVideoCodecType_H264,
                                                encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                                outputCallback: nil, refcon: nil, compressionSessionOut: &made)
        guard status == noErr, let made else { failed(status); return false }
        func set(_ key: CFString, _ value: Any) { VTSessionSetProperty(made, key: key, value: value as CFTypeRef) }
        set(kVTCompressionPropertyKey_RealTime, true)
        // The plain profile every phone and browser reads. The software encoder only knows it as
        // Baseline, and with its own choice it holds on to more pictures than we let wait.
        set(kVTCompressionPropertyKey_ProfileLevel, soft ? kVTProfileLevel_H264_Baseline_AutoLevel : kVTProfileLevel_H264_ConstrainedBaseline_AutoLevel)
        set(kVTCompressionPropertyKey_AllowFrameReordering, false)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, 30)
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, Int32.max)   // full pictures only when somebody asks
        // Said in the stream, or every receiver makes its own guess.
        set(kVTCompressionPropertyKey_ColorPrimaries, kCMFormatDescriptionColorPrimaries_ITU_R_709_2)
        set(kVTCompressionPropertyKey_TransferFunction, kCMFormatDescriptionTransferFunction_ITU_R_709_2)
        set(kVTCompressionPropertyKey_YCbCrMatrix, kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2)
        session = made
        applyRate()
        VTCompressionSessionPrepareToEncodeFrames(made)
        wantKey = true
        if size != (to.width, to.height) {
            size = (to.width, to.height)
            onSize(to.width, to.height)
        }
        return true
    }

    private func applyRate() {
        guard let session else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bps as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: [bps * 3 / 2 / 8, 1] as CFArray)   // bytes, in a second
    }

    private func close() {
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
        waiting = 0
    }

    private func failed(_ status: OSStatus) {
        Log.write("video: the encoder failed (\(status))" + (soft ? "" : ", trying without the hardware"))
        close()
        soft = true
        wantKey = true
        errors += 1
        if errors > 5 {
            stopped = true
            idle?.cancel()
            onFail("This Mac can't encode video.")
        }
    }

    private func encode(_ picture: CVPixelBuffer) {
        if stopped { return }
        let now = (CVPixelBufferGetWidth(picture), CVPixelBufferGetHeight(picture))
        if session == nil || now != shape {
            shape = now
            if !configure(now.0, now.1) { return }
        }
        guard let session, waiting <= 2 else { return }
        lastAt = VideoEncoder.now
        let full = wantKey
        wantKey = false
        waiting += 1
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: picture, presentationTimeStamp: CMTime(value: Int64(lastAt * 90000), timescale: 90000), duration: .invalid,
                                                     frameProperties: full ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil, infoFlagsOut: nil) { [weak self] status, _, sample in
            guard let self else { return }
            q.async {
                guard session === self.session else { return }
                self.waiting -= 1
                if status != noErr { self.failed(status); return }
                guard let sample, let frame = H264.annexB(sample) else { if full { self.wantKey = true }; return }   // left out to keep the bitrate
                self.errors = 0
                self.onPicture(frame, UInt32(truncatingIfNeeded: CMSampleBufferGetPresentationTimeStamp(sample).value))
            }
        }
        if status != noErr { failed(status) }
    }
}

// Turns someone's pictures into frames. onBroken: the next one has to be a full picture.
final class VideoDecoder: @unchecked Sendable {
    private let q = DispatchQueue(label: "Buzzcord video decoder", qos: .userInitiated)
    private let onFrame: (CVPixelBuffer) -> Void, onBroken: () -> Void
    private var session: VTDecompressionSession?, format: CMVideoFormatDescription?
    private var settings: [[UInt8]] = []
    private var needKey = true, asked = false, soft: Bool, waiting = 0

    init(soft: Bool = false, onFrame: @escaping (CVPixelBuffer) -> Void, onBroken: @escaping () -> Void) {
        self.soft = soft
        self.onFrame = onFrame
        self.onBroken = onBroken
    }
    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    // One Annex B picture. time: 90 kHz.
    func add(_ frame: [UInt8], key: Bool, time: UInt32) {
        q.async { [self] in
            if needKey && !key {   // came in halfway
                if !asked { failed() }
                return
            }
            let (settings, body) = H264.lengths(frame)
            if key && (session == nil || !settings.isEmpty && settings != self.settings) {
                guard open(settings.isEmpty ? self.settings : settings) else { failed(); return }
            }
            guard let session, let format, let sample = H264.sample(body, format, time) else { failed(); return }
            needKey = false
            asked = false
            if waiting > 30 { failed(); return }   // too far behind: skip to a full picture
            waiting += 1
            let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression], infoFlagsOut: nil) { [weak self] status, _, image, _, _ in
                guard let self else { return }
                if let image, status == noErr { onFrame(image) }
                q.async {
                    guard session === self.session else { return }
                    self.waiting -= 1
                    if status != noErr { self.soft.toggle(); self.failed() }
                }
            }
            if status != noErr { soft.toggle(); failed() }
        }
    }

    private func open(_ settings: [[UInt8]]) -> Bool {
        close()
        self.settings = settings
        guard let format = H264.format(settings) else { return false }
        let spec: [CFString: Any] = soft ? [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: false] : [:]
        let wanted: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any]]
        VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: spec as CFDictionary, imageBufferAttributes: wanted as CFDictionary,
                                     outputCallback: nil, decompressionSessionOut: &session)
        if let session { VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue) }
        self.format = format
        return session != nil
    }

    private func close() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        waiting = 0
    }

    private func failed() {
        needKey = true
        asked = true
        close()
        onBroken()
    }
}

// Between start codes and VideoToolbox's lengths.
extension H264 {
    // An encoded picture with start codes, the settings in front of a full one.
    static func annexB(_ sample: CMSampleBuffer) -> [UInt8]? {
        guard let block = CMSampleBufferGetDataBuffer(sample), let format = CMSampleBufferGetFormatDescription(sample) else { return nil }
        var data = [UInt8](repeating: 0, count: CMBlockBufferGetDataLength(block)), body: [UInt8] = []
        guard !data.isEmpty, CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: data.count, destination: &data) == noErr else { return nil }
        body.reserveCapacity(data.count)
        var at = 0
        while at + 4 < data.count {
            let n = Int(VoiceConnection.readU32(data, at))
            if n > data.count - at - 4 { return nil }
            // Timing notes stay out: they belong to settings that rewriteSps takes away, and a
            // strict decoder refuses the whole picture then.
            if n > 0 && data[at + 4] & 0x1F != sei { body += start + data[(at + 4)..<(at + 4 + n)] }
            at += 4 + n
        }
        let notes = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        if notes?.first?[kCMSampleAttachmentKey_NotSync] as? Bool == true { return body }
        var out: [UInt8] = [], count = 0
        CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
        for i in 0..<count {
            var p: UnsafePointer<UInt8>?, n = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: &p, parameterSetSizeOut: &n, parameterSetCountOut: nil,
                                                                     nalUnitHeaderLengthOut: nil) == noErr, let p else { return nil }
            out += start + UnsafeBufferPointer(start: p, count: n)
        }
        return out + body
    }

    // The other way: the settings, and the rest with lengths.
    static func lengths(_ frame: [UInt8]) -> (settings: [[UInt8]], body: [UInt8]) {
        var settings: [[UInt8]] = [], body: [UInt8] = []
        body.reserveCapacity(frame.count + 16)
        for n in nals(frame) {
            let type = frame[n.lowerBound] & 0x1F
            if type == sps || type == pps { settings.append(Array(frame[n])); continue }
            body += withUnsafeBytes(of: UInt32(n.count).bigEndian) { Array($0) }
            body += frame[n]
        }
        return (settings, body)
    }

    static func format(_ settings: [[UInt8]]) -> CMVideoFormatDescription? {
        guard settings.contains(where: { $0[0] & 0x1F == sps }), settings.contains(where: { $0[0] & 0x1F == pps }) else { return nil }
        var format: CMVideoFormatDescription?
        let flat = settings.flatMap { $0 }
        flat.withUnsafeBufferPointer { b in
            guard let base = b.baseAddress else { return }
            var at = 0
            let starts = settings.map { s in defer { at += s.count }; return base + at }
            CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: settings.count, parameterSetPointers: starts, parameterSetSizes: settings.map(\.count),
                                                                nalUnitHeaderLength: 4, formatDescriptionOut: &format)
        }
        return format
    }

    static func sample(_ body: [UInt8], _ format: CMVideoFormatDescription, _ time: UInt32) -> CMSampleBuffer? {
        var block: CMBlockBuffer?, sample: CMSampleBuffer?
        guard !body.isEmpty,
              CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: body.count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: body.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block,
              CMBlockBufferReplaceDataBytes(with: body, blockBuffer: block, offsetIntoDestination: 0, dataLength: body.count) == noErr else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: Int64(time), timescale: 90000), decodeTimeStamp: .invalid)
        var size = body.count
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                  sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        return sample
    }
}
