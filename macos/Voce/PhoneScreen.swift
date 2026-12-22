import CoreMedia
import Foundation
@preconcurrency import ScreenCaptureKit
import VideoToolbox

// How much picture the line can carry. The phone confirms every frame; from that come the speed of the line, the size
// of the next frames and how many bytes may be on their way at once.
struct PhoneLine {
    private struct Flight { let bytes: Int; let at: TimeInterval; let delivered: Int; let full: Bool }
    private var flights = [UInt32: Flight]()
    private var delivered = 0
    private var samples = [(at: TimeInterval, speed: Double)]()
    private(set) var inFlight = 0
    private(set) var speed = 400_000.0               // bytes a second, before the first measure
    private(set) var delay = 0.15                    // the shortest round trip seen

    // A quarter of a second of line, plus the round trip. More would only be old pictures waiting in a queue.
    var allowance: Int { Int(min(1_500_000, max(48_000, speed * (delay + 0.25)))) }
    var free: Bool { inFlight < allowance }
    var bitrate: Int { Int(min(10_000_000, max(500_000, speed * 8 * 0.75))) }

    mutating func sent(_ number: UInt32, _ bytes: Int, at now: TimeInterval) {
        inFlight += bytes
        flights[number] = Flight(bytes: bytes, at: now, delivered: delivered, full: inFlight >= allowance)
    }
    mutating func received(_ number: UInt32, at now: TimeInterval) {
        guard let flight = flights.removeValue(forKey: number) else { return }
        inFlight -= flight.bytes
        delivered += flight.bytes
        let time = max(0.001, now - flight.at)
        delay = min(delay * 1.002, time)
        let measured = Double(delivered - flight.delivered) / time
        // With little to send the measure says how much was sent, not how much would fit: it can only raise the figure.
        if flight.full || measured > speed { samples.append((now, measured)) }
        samples.removeAll { now - $0.at > 6 }
        if let best = samples.map(\.speed).max() { speed = best }
    }
}

// This Mac's main display for the phone. Only what changes is sent, in hardware H.264, and never more than the line can
// carry: a slow line shows fewer frames, not old ones. When the picture stops moving it is sent again a few times, each
// time sharper, so that still text can be read.
@available(macOS 13.0, *)
final class PhoneScreen: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    enum Trouble: Error { case noDisplay, noEncoder }
    var onFormat: ((_ codec: String, _ width: Int, _ height: Int) -> Void)?
    var onFrame: ((Data) -> Void)?
    var onTrouble: ((String) -> Void)?
    static let rounds = 6                        // sharper copies of a picture that stopped moving
    static let widths = [1280, 1600, 1920, 2560]

    private let queue = DispatchQueue(label: "voce.phone.screen", qos: .userInitiated)
    private var stream: SCStream?
    private var encoder: VTCompressionSession?
    private var size = (width: 0, height: 0)
    private var wanted = 1920
    private var running = false
    private var latest: CVPixelBuffer?
    private var fresh = false                    // `latest` has not been sent yet
    private var again = 0
    private var encoding = false
    private var needsKey = true
    private var codec = ""
    private var number: UInt32 = 0
    private var line = PhoneLine()
    private var sentAt = 0.0
    private var rate = 0
    private var retry = 0
    private var ticker: DispatchSourceTimer?

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    func start() {
        queue.async { [self] in
            guard !running else { return }
            running = true
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
            timer.setEventHandler { [weak self] in self?.pump() }
            timer.resume()
            ticker = timer
            open()
        }
    }
    func stop() {
        queue.async { [self] in
            running = false
            ticker?.cancel()
            ticker = nil
            let old = stream
            stream = nil
            latest = nil
            if let encoder { VTCompressionSessionInvalidate(encoder) }
            encoder = nil
            Task { try? await old?.stopCapture() }
        }
    }
    func received(_ number: UInt32) {
        queue.async { [self] in
            line.received(number, at: Self.now())
            pump()
        }
    }
    // The phone cannot decode without a whole picture: at the start, or after losing its place.
    func whole() {
        queue.async { [self] in
            needsKey = true
            fresh = latest != nil
            pump()
        }
    }
    // Zooming on the phone asks for more pixels, going back asks for fewer.
    func want(width: Int) {
        queue.async { [self] in
            guard width != wanted, (320...8192).contains(width) else { return }
            wanted = width
            guard let stream, running, let display = Self.display() else { return }
            let next = Self.fit(display, wanted)
            guard next != size else { return }
            Task {
                try? await stream.updateConfiguration(Self.configuration(next.width, next.height))
            }
        }
    }

    private static func display() -> (width: Int, height: Int)? {
        guard let mode = CGDisplayCopyDisplayMode(CGMainDisplayID()) else { return nil }
        return (mode.pixelWidth, mode.pixelHeight)
    }
    static func fit(_ display: (width: Int, height: Int), _ wanted: Int) -> (width: Int, height: Int) {
        let step = widths.first { $0 >= wanted } ?? display.width
        let width = min(step, display.width)
        return (width & ~1, Int((Double(width) * Double(display.height) / Double(display.width)).rounded()) & ~1)
    }
    private static func configuration(_ width: Int, _ height: Int) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = width
        c.height = height
        c.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.colorSpaceName = CGColorSpace.sRGB
        c.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        c.queueDepth = 6
        c.showsCursor = true
        c.capturesAudio = false
        if #available(macOS 14.0, *) { c.captureResolution = .best }
        return c
    }

    private func open() {
        Task { [self] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let target = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first,
                      let display = Self.display() else { throw Trouble.noDisplay }
                let next = Self.fit(display, queue.sync { wanted })
                let stream = SCStream(filter: SCContentFilter(display: target, excludingWindows: []),
                                      configuration: Self.configuration(next.width, next.height), delegate: self)
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
                guard queue.sync(execute: { () -> Bool in
                    guard running else { return false }
                    self.stream = stream
                    return true
                }) else { return }
                try await stream.startCapture()
                queue.async {
                    if self.running && self.stream === stream { self.retry = 0 }
                    else { Task { try? await stream.stopCapture() } }        // the phone hung up while it was starting
                }
            } catch { queue.async { self.failed(error) } }
        }
    }
    // A display that changes, sleeps or is unplugged ends the stream. Open it again, less and less often.
    private func failed(_ error: Error) {
        guard running else { return }
        stream = nil
        retry += 1
        let e = error as NSError
        Trace.write("phone screen: \(e.domain) \(e.code)")
        if e.domain == SCStreamErrorDomain && e.code == SCStreamError.userDeclined.rawValue {
            running = false
            ticker?.cancel()
            onTrouble?("permesso")
            return
        }
        if retry == 3 { onTrouble?("schermo") }
        queue.asyncAfter(deadline: .now() + min(5, Double(retry) * 0.5)) { [weak self] in
            guard let self, self.running, self.stream == nil else { return }
            self.open()
        }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { if stream === self.stream { self.failed(error) } }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard running, type == .screen, sample.isValid, let image = sample.imageBuffer,
              let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        latest = image
        fresh = true
        pump()
    }

    private func pump() {
        guard running, !encoding, let image = latest, line.free else { return }
        let now = Self.now()
        if fresh { again = 0 }
        else {
            guard again < Self.rounds, now - sentAt > 0.12 else { return }
            again += 1
        }
        fresh = false
        encode(image, now)
    }

    private func encode(_ image: CVPixelBuffer, _ now: TimeInterval) {
        let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
        if encoder == nil || width != size.width || height != size.height {
            guard make(width, height) else { return failed(Trouble.noEncoder) }
        }
        guard let encoder else { return }
        if abs(line.bitrate - rate) > rate / 8 {
            rate = line.bitrate
            VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_AverageBitRate, value: rate as CFNumber)
        }
        let key = needsKey
        needsKey = false
        encoding = true
        sentAt = now
        let options = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let status = VTCompressionSessionEncodeFrame(
            encoder, imageBuffer: image, presentationTimeStamp: CMTime(seconds: now, preferredTimescale: 1_000_000),
            duration: .invalid, frameProperties: options, infoFlagsOut: nil) { [weak self] status, _, sample in
            guard let self else { return }
            let packet = status == noErr ? sample.flatMap(Self.annexB) : nil
            self.queue.async { self.encoded(packet, at: now) }
        }
        if status != noErr { encoded(nil, at: now) }
    }
    private func encoded(_ packet: (key: Bool, codec: String, data: Data)?, at time: TimeInterval) {
        encoding = false
        guard running else { return }
        guard let packet else {
            // The encoder can be taken away, for example after sleep. Start again with a whole picture.
            if let encoder { VTCompressionSessionInvalidate(encoder) }
            encoder = nil
            needsKey = true
            fresh = latest != nil
            return
        }
        if packet.key && !packet.codec.isEmpty {
            codec = packet.codec
            onFormat?(codec, size.width, size.height)
        }
        number &+= 1
        var out = Data([3, packet.key ? 1 : 0, 0, 0])
        withUnsafeBytes(of: number.littleEndian) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(truncatingIfNeeded: Int(time * 1000)).littleEndian) { out.append(contentsOf: $0) }
        out.append(packet.data)
        line.sent(number, out.count, at: Self.now())
        onFrame?(out)
        pump()
    }

    private func make(_ width: Int, _ height: Int) -> Bool {
        if let encoder { VTCompressionSessionInvalidate(encoder) }
        encoder = nil
        var made: VTCompressionSession?
        let special = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true] as CFDictionary
        for specification in [special, nil] where made == nil {
            _ = VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
                                           codecType: kCMVideoCodecType_H264, encoderSpecification: specification,
                                           imageBufferAttributes: nil, compressedDataAllocator: nil,
                                           outputCallback: nil, refcon: nil, compressionSessionOut: &made)
        }
        guard let made else { return false }
        rate = line.bitrate
        let settings: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,       // no frame waits for a later one
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_AutoLevel,
            kVTCompressionPropertyKey_ExpectedFrameRate: 30,
            kVTCompressionPropertyKey_AverageBitRate: rate,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: 1_000_000,    // whole pictures only when asked: nothing is lost on the way
            kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_sRGB,
            kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        ]
        for (key, value) in settings { VTSessionSetProperty(made, key: key, value: value as CFTypeRef) }
        VTCompressionSessionPrepareToEncodeFrames(made)
        encoder = made
        size = (width, height)
        needsKey = true
        return true
    }

    // Start codes instead of lengths, and the parameter sets in front of a whole picture: what a browser expects.
    static func annexB(_ sample: CMSampleBuffer) -> (key: Bool, codec: String, data: Data)? {
        guard let block = CMSampleBufferGetDataBuffer(sample), let format = CMSampleBufferGetFormatDescription(sample) else { return nil }
        let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let key = !(info?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        let start: [UInt8] = [0, 0, 0, 1]
        var out = Data(), codec = ""
        if key {
            var count = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                               parameterSetSizeOut: nil, parameterSetCountOut: &count,
                                                               nalUnitHeaderLengthOut: nil)
            for i in 0..<count {
                var bytes: UnsafePointer<UInt8>?, length = 0
                guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: &bytes,
                                                                         parameterSetSizeOut: &length, parameterSetCountOut: nil,
                                                                         nalUnitHeaderLengthOut: nil) == noErr, let bytes else { return nil }
                if i == 0 && length > 3 { codec = String(format: "avc1.%02X%02X%02X", bytes[1], bytes[2], bytes[3]) }
                out.append(contentsOf: start)
                out.append(bytes, count: length)
            }
        }
        let total = CMBlockBufferGetDataLength(block)
        var raw = [UInt8](repeating: 0, count: total)
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: total, destination: &raw) == noErr else { return nil }
        var at = 0
        while at + 4 <= total {
            let length = Int(raw[at]) << 24 | Int(raw[at + 1]) << 16 | Int(raw[at + 2]) << 8 | Int(raw[at + 3])
            guard length > 0, at + 4 + length <= total else { return nil }
            out.append(contentsOf: start)
            out.append(contentsOf: raw[(at + 4)..<(at + 4 + length)])
            at += 4 + length
        }
        return (key, codec, out)
    }
}
