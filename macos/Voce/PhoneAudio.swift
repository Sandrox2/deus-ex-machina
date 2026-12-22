@preconcurrency import AVFoundation
import Foundation

// A phone is used in the street and in the car, where steady noise would look like someone who never stops talking.
// The level is that of the quietest tenth of a second of the last three; speech rises well above it.
struct Floor {
    private var lows = [Float]()
    private var sum: Float = 0
    private var frames = 0
    private(set) var level: Float = 0
    var bar: Float { level * 2.5 }

    mutating func hear(_ frame: ArraySlice<Float>) {
        sum += frame.reduce(Float.zero) { $0 + $1 * $1 } / Float(max(1, frame.count))
        frames += 1
        guard frames == 5 else { return }
        lows = lows.suffix(29) + [(sum / 5).squareRoot()]
        // A call can begin with a voice: until there is a second to judge by, believe only in moderate noise.
        level = min(lows.count < 10 ? 0.015 : 0.05, lows.min()!)
        sum = 0
        frames = 0
    }
}

// A phone's microphone and loudspeaker in the place of this Mac's. The page sends speech at 16 kHz, already cleaned of
// echo by the phone, and plays what it receives. Everything else in a conversation stays the same.
@MainActor final class PhoneAudio: AudioPort {
    var onSamples: (([Float]) -> Void)?
    var onOutput: ((Bool) -> Void)?
    var onFailure: ((String) -> Void)?
    var onChange: (() -> Void)?
    var onDevice: ((String) -> Void)?
    private(set) var playing = false
    private(set) var settling = false        // the line dropped and the page is calling back
    var away: Bool { settling }
    private(set) var lastFrame = Date.distantPast
    var send: ((Data) -> Void)?
    var tell: (([String: Any]) -> Void)?
    // Speech sent before it can be heard sits in the network, where an interruption cannot reach it.
    static let ahead = 3.0
    private static var last: UInt32 = 0
    private let home: URL
    private let network = URLSession(configuration: .ephemeral)
    private var running = false
    private var noise = Floor()
    var floor: Float { noise.bar }
    private var task: Task<Void, Never>?
    private var current: UInt32 = 0
    private var finished: UInt32 = 0
    private var spoken: String?
    private var began: Date?                 // when the phone started to play it
    private var cut: String?                 // what was left of it when a sound or a dropped line stopped it
    private var tries = 0

    init(home: URL = Connection.home) { self.home = home }

    func start() throws { running = true; lastFrame = Date() }
    func stop() {
        running = false
        silence()
    }

    // One packet from the page: four bytes of header, then 16-bit samples. Muted, only the header arrives.
    func receive(_ packet: Data) {
        guard running, packet.count >= 4, packet.count % 2 == 0, packet.first == 1 else { return }
        lastFrame = Date()
        if playing, began == nil, packet[packet.startIndex + 1] & 1 == 1 { began = Date() }
        let samples = Self.samples(packet)
        if packet.count > 4 {        // muted there is nothing to learn from
            for start in stride(from: 0, to: samples.count, by: 320) { noise.hear(samples[start..<min(start + 320, samples.count)]) }
        }
        onSamples?(samples)
    }
    // Never exact zeros: on this Mac they mean a dead microphone, on a phone a quiet room with its noise taken away. A
    // phone's microphone that has stopped is seen, and said, by the page.
    static func samples(_ packet: Data) -> [Float] {
        if packet.count == 4 { return [Float](repeating: 0.000001, count: 640) }
        return packet.dropFirst(4).withUnsafeBytes { raw in
            (0..<raw.count / 2).map {
                let value = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))
                return value == 0 ? 0.000001 : Float(value) / 32768
            }
        }
    }
    func played(_ id: UInt32) { finished = id }

    func dropped() {
        guard !settling else { return }
        cut = nil
        pause()
        settling = true
        onChange?()
    }
    func back() {
        guard settling else { return }
        settling = false
        lastFrame = Date()
        onChange?()
        if running, let text = cut { say(text) }
    }

    func silence() {
        cut = nil
        hush()
    }
    func pause() {
        guard playing, let spoken else { return }
        cut = Self.rest(of: spoken, after: began.map { Date().timeIntervalSince($0) } ?? 0)
        hush()
    }
    func again() {
        guard running, !settling, !playing, let cut, tries < 3 else { return }
        tries += 1
        Trace.write("phone reply taken up again")
        tell?(["t": "eco"])
        say(cut)
    }
    // Traffic, a cough or a slammed door come back from the transcription as a lone "Yeah." or "Mm.". Over a reply it
    // is never a reason to stop; otherwise it counts only if it was loud enough to be someone at the phone.
    func accepts(_ text: String, _ samples: [Float], over: Bool) -> Bool {
        let words = text.lowercased().split { !$0.isLetter }
        guard words.count <= 2, words.allSatisfy({ Self.fillers.contains(String($0)) }) else { return true }
        let power = samples.reduce(Float.zero) { $0 + $1 * $1 } / Float(max(1, samples.count))
        return !over && power.squareRoot() > 0.015
    }
    static let fillers: Set<String> = ["yeah", "yep", "mm", "mmm", "mh", "mhm", "hm", "hmm", "uh", "huh", "um", "uhm", "ehm", "eh", "ah", "oh"]
    // From the clause that was being said, judging by the usual pace of speech, to the end.
    static func rest(of text: String, after seconds: Double) -> String {
        let all = Array(text), said = min(all.count - 12, Int(max(0, seconds - 1) * 13))
        guard said > 1, let stop = (1..<said).last(where: { all[$0].isWhitespace && ".!?;:,".contains(all[$0 - 1]) }) else { return text }
        return String(all[(stop + 1)...])
    }
    private func hush() {
        task?.cancel()
        task = nil
        spoken = nil
        began = nil
        guard playing else { return }
        playing = false
        tell?(["t": "basta"])
        onOutput?(false)
    }
    func speak(_ text: String) {
        silence()
        tries = 0
        say(text)
    }
    private func say(_ text: String) {
        cut = nil
        Self.last &+= 1
        let id = Self.last
        current = id
        spoken = text
        playing = true
        onOutput?(true)
        task = Task { [weak self] in
            guard let self else { return }
            let heard = await self.deliver(text, id)
            guard self.current == id, !Task.isCancelled else { return }
            if !heard { self.onFailure?("Audio non disponibile") }
            self.spoken = nil
            self.began = nil
            self.task = nil
            self.playing = false
            self.onOutput?(false)
        }
    }

    private func deliver(_ text: String, _ id: UInt32) async -> Bool {
        var pace = Pace()
        do { try await stream(text, id, &pace) }
        catch {
            // Nothing went out: ask for the whole reply, made by whichever voice answers.
            guard !Task.isCancelled, pace.seconds == 0, let whole = try? await whole(text) else {
                if pace.seconds == 0 { return false }
                tell?(["t": "fine", "id": id])
                return true
            }
            for start in stride(from: 0, to: whole.count, by: 9600) {
                guard await push(Array(whole[start..<min(start + 9600, whole.count)]), id, &pace) else { return true }
            }
        }
        guard current == id, !Task.isCancelled, pace.seconds > 0 else { return pace.seconds > 0 }
        tell?(["t": "fine", "id": id])
        // The phone says when the last word has left its loudspeaker. Do not wait for ever for a page that is gone.
        let deadline = Date().addingTimeInterval(pace.lead + 5)
        while finished != id && Date() < deadline && !Task.isCancelled { try? await Task.sleep(nanoseconds: 20_000_000) }
        return true
    }

    // How much speech has been sent, against the time since it started.
    private struct Pace {
        var seconds = 0.0
        var since: Date?
        var lead: Double { seconds - (since.map { Date().timeIntervalSince($0) } ?? 0) }
    }
    private func push(_ bytes: [UInt8], _ id: UInt32, _ pace: inout Pace) async -> Bool {
        while pace.lead > Self.ahead && !Task.isCancelled { try? await Task.sleep(nanoseconds: 50_000_000) }
        guard current == id, !Task.isCancelled else { return false }
        if pace.since == nil { pace.since = Date() }
        pace.seconds += Double(bytes.count) / 48000
        var packet = Data([2, 0, 0, 0])
        withUnsafeBytes(of: id.littleEndian) { packet.append(contentsOf: $0) }
        packet.append(contentsOf: bytes)
        send?(packet)
        return true
    }
    private func stream(_ text: String, _ id: UInt32, _ pace: inout Pace) async throws {
        let (bytes, response) = try await network.bytes(for: Audio.request("tts_flusso", text, home))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Audio.AudioError.badResponse }
        var packet = [UInt8]()
        for try await byte in bytes {
            packet.append(byte)
            if packet.count == 2400 {
                guard await push(packet, id, &pace) else { return }
                packet.removeAll(keepingCapacity: true)
            }
        }
        if packet.count >= 2 { _ = await push(Array(packet.prefix(packet.count & ~1)), id, &pace) }
        if pace.seconds == 0 { throw Audio.AudioError.noSound }
    }
    private func whole(_ text: String) async throws -> [UInt8] {
        let (data, response) = try await network.data(for: Audio.request("tts", text, home))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Audio.AudioError.badResponse }
        return try Self.pcm(data, response.mimeType ?? "")
    }
    // MP3, WAV or M4A to what the page plays: 24 kHz, 16-bit, mono.
    static func pcm(_ data: Data, _ type: String) throws -> [UInt8] {
        let kind = type.contains("wav") ? "wav" : type.contains("mp4") ? "m4a" : "mp3"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + kind)
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forReading: url)
        let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24000, channels: 1, interleaved: true)!
        guard let converter = AVAudioConverter(from: file.processingFormat, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(
                Double(file.length) * 24000 / file.processingFormat.sampleRate) + 1024) else { throw Audio.AudioError.noSound }
        try file.read(into: input)
        var given = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            status.pointee = given ? .endOfStream : .haveData
            defer { given = true }
            return given ? nil : input
        }
        guard error == nil, output.frameLength > 0, let samples = output.int16ChannelData?[0] else { throw Audio.AudioError.noSound }
        return UnsafeBufferPointer(start: samples, count: Int(output.frameLength)).flatMap {
            [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)]
        }
    }
}
