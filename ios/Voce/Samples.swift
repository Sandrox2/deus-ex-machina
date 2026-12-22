import AVFAudio
import Synchronization

// One side writes, the other reads, nobody waits: the audio thread must never be made to.
final class Ring: @unchecked Sendable {
    private let memory: UnsafeMutablePointer<Float>, size: Int
    private let written = Atomic<Int>(0), taken = Atomic<Int>(0), skipped = Atomic<Int>(0)     // samples since the beginning

    init(_ size: Int) {
        self.size = size
        memory = .allocate(capacity: size)
        memory.initialize(repeating: 0, count: size)
    }
    deinit { memory.deallocate() }

    // Where to read from first, then how far one can: the other way round the end could come before the beginning.
    private var from: Int { max(taken.load(ordering: .acquiring), skipped.load(ordering: .acquiring)) }
    var count: Int { let at = from; return written.load(ordering: .acquiring) - at }

    // What was skipped is room again at once, not when it is next read: a loudspeaker that has stopped reads nothing, and
    // a ring left full would stay silent for ever.
    func write(_ samples: UnsafeBufferPointer<Float>) {
        let at = written.load(ordering: .relaxed), n = min(samples.count, size - (at - from))
        for i in 0..<n { memory[(at + i) % size] = samples[i] }
        written.store(at + n, ordering: .releasing)
    }
    func read(_ out: UnsafeMutableBufferPointer<Float>) -> Int {
        let at = from, n = min(out.count, written.load(ordering: .acquiring) - at)
        for i in 0..<n { out[i] = memory[(at + i) % size] }
        taken.store(at + n, ordering: .releasing)
        return n
    }
    // What is still in there will not be read.
    func skip() { skipped.store(written.load(ordering: .relaxed), ordering: .releasing) }
}

// Claude's voice: 24 kHz pieces in, what the loudspeaker asks for out. It starts with a little in hand, so that an uneven
// line does not chop words, and says when it has really finished, because until then the Mac must expect an echo.
// Everything but `render` is called on the sound queue.
final class Mouth: @unchecked Sendable {
    static let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
    var finished: ((UInt32) -> Void)?
    private(set) var speaking = false           // from the first sound of a reply to its last, also when it runs dry
    private let ring = Ring(24000 * 20)
    private let open = Atomic<Bool>(false), loud = Atomic<Float>(0)
    private var flowing = false, over = false
    private var id: UInt32 = 0, need = 0.12, tail = 0
    // In a call, silence sounds like a line that has dropped: while Claude works there are two soft notes now and then.
    var working = false { didSet { if working != oldValue { waited = 0 } } }
    private var waited = 0                       // in ticks
    private let note = Atomic<Int>(-1)           // how far the loudspeaker is in the notes, less than zero for none
    private let notes: [Float] = (0..<10800).map { i in
        func one(_ hz: Double, _ start: Double) -> Double {
            let t = Double(i) / 24000 - start
            return t < 0 ? 0 : sin(2 * .pi * hz * t) * min(1, t / 0.008) * exp(-t / 0.055)
        }
        return Float(0.06 * (one(523, 0) + one(659, 0.13)))
    }

    func play(_ id: UInt32, _ pcm: Data) {
        turn(to: id)
        let samples = pcm.withUnsafeBytes { raw in
            (0..<raw.count / 2).map { Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))) / 32768 }
        }
        samples.withUnsafeBufferPointer(ring.write)
    }
    func end(_ id: UInt32) {
        turn(to: id)
        over = true
    }
    func hush() {
        open.store(false, ordering: .releasing)
        ring.skip()
        speaking = false; flowing = false; over = false
        need = 0.12; tail = 0
    }
    private func turn(to id: UInt32) {
        guard id != self.id else { return }
        hush()
        self.id = id
    }
    // Every 20 ms.
    func tick() {
        remind()
        let ready = ring.count
        if !flowing, ready > 0, over || Double(ready) >= need * Self.format.sampleRate {
            flowing = true; speaking = true
            open.store(true, ordering: .releasing)
        } else if flowing, ready == 0 {
            flowing = false
            open.store(false, ordering: .releasing)
            need = 0.25                         // the line fell behind
        }
        guard over, ready == 0 else { return tail = 0 }
        tail += 1
        guard tail > 9 else { return }          // what was just written still has to leave the loudspeaker
        hush()
        finished?(id)
    }
    // After a second and a half, then every three seconds; in a long job every ten.
    private func remind() {
        guard working, !speaking else { return }
        waited += 1
        if waited >= 75, (waited - 75) % (waited < 1500 ? 150 : 500) == 0 { note.store(0, ordering: .releasing) }
    }
    // How loud it was since the last time somebody asked.
    func loudness() -> Float { loud.exchange(0, ordering: .relaxed) }

    // On the audio thread.
    func render(_ out: UnsafeMutableBufferPointer<Float>) {
        let n = open.load(ordering: .acquiring) ? ring.read(out) : 0
        var sum: Float = 0
        for i in 0..<n { sum += out[i] * out[i] }
        for i in n..<out.count { out[i] = 0 }
        loud.store(max(loud.load(ordering: .relaxed), (sum / Float(max(1, out.count))).squareRoot()), ordering: .relaxed)
        let at = note.load(ordering: .acquiring)
        guard at >= 0 else { return }
        let end = min(at + out.count, notes.count)
        for i in at..<end { out[i - at] += notes[i] }
        note.store(end < notes.count ? end : -1, ordering: .releasing)
    }
}

// Microphone: whatever rate the phone or the earphones have in, 20 ms of 16 kHz at a time out. iOS cancels the echo and
// Voce relies on that. Only if a reply has interrupted itself, what comes back no louder than it was measured to come
// back is turned down: a person is louder. Everything but `hear` is called on the sound queue.
final class Ear: @unchecked Sendable {
    static let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
    static let step = 320
    private let ring = Ring(48000 * 2)
    private var converter: AVAudioConverter?
    private var ready = [Float]()
    private var recent = [Float](repeating: 0, count: 24)       // how loud the loudspeaker was in the last half second
    private var returned = [Float]()                            // how much of it came back, in the last five seconds of speech
    private var turn = 0, echo: Float = 0

    func rate(_ hz: Double) {
        converter = AVAudioFormat(standardFormatWithSampleRate: hz, channels: 1).flatMap { AVAudioConverter(from: $0, to: Self.format) }
        converter?.primeMethod = .none
        ring.skip()
        ready = []
    }
    func wary() {
        let known = returned.sorted()
        echo = max(echo * 1.5, known.isEmpty ? 0 : known[Int(Double(known.count) * 0.9)])
    }
    // On the audio thread.
    func hear(_ samples: UnsafeBufferPointer<Float>) { ring.write(samples) }

    // Every 20 ms, with how loud the loudspeaker was meanwhile.
    func take(said: Float) -> [[Float]] {
        turn += 1
        recent[turn % recent.count] = said
        ready += convert()
        var out = [[Float]]()
        while ready.count >= Self.step {
            out.append(clean(Array(ready.prefix(Self.step))))
            ready.removeFirst(Self.step)
        }
        return out
    }
    private func convert() -> [Float] {
        let waiting = ring.count
        guard let converter, waiting > 0, let input = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: AVAudioFrameCount(waiting)),
              let output = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(
                Double(waiting) * Self.format.sampleRate / converter.inputFormat.sampleRate) + 64) else { return [] }
        input.frameLength = AVAudioFrameCount(ring.read(UnsafeMutableBufferPointer(start: input.floatChannelData![0], count: waiting)))
        var given = false
        converter.convert(to: output, error: nil) { _, status in
            defer { given = true }
            status.pointee = given ? .noDataNow : .haveData
            return given ? nil : input
        }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }
    private func clean(_ x: [Float]) -> [Float] {
        let said = recent.max()!
        guard said >= 0.003 else { return x }
        let back = Self.level(x) / said
        if said > 0.05 { returned = returned.suffix(249) + [back] }
        let own = back < echo * 2
        echo *= 0.9995                          // the canceller may have settled since
        return own ? x.map { $0 * 0.15 } : x
    }
    static func level(_ x: [Float]) -> Float { (x.reduce(0) { $0 + $1 * $1 } / Float(max(1, x.count))).squareRoot() }
}
