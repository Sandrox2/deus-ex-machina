import Foundation

// The sound of a call, without the device that makes it: what the microphone hears goes to the Mac in 40 ms packets, what
// the Mac says goes to the loudspeaker. `Device` gives it a phone, the tests give it a make-believe one.
final class Sound: @unchecked Sendable {
    let ear = Ear(), mouth = Mouth()
    let queue = DispatchQueue(label: "voce.sound", qos: .userInteractive)
    private var clock: DispatchSourceTimer?
    private weak var line: Line?
    private var half: [Float]?                  // a packet is two steps of the ear
    private var muted = false, held = false
    private var release: DispatchWorkItem?
    private var echo = Meter(), quiet = Meter(), packets = 0, empty = 0, since = DispatchTime.now()

    init() {
        mouth.finished = { [weak self] in self?.line?.tell(["t": "finito", "id": Int($0)]) }
    }

    func start() {
        queue.async { [self] in
            let next = DispatchSource.makeTimerSource(queue: queue)
            next.schedule(deadline: .now(), repeating: 0.02, leeway: .milliseconds(2))
            next.setEventHandler { [weak self] in self?.tick() }
            clock = next
            next.resume()
            since = .now()
        }
    }
    func stop() {
        queue.async { [self] in
            clock?.cancel()
            clock = nil
            line = nil
            mouth.hush()
        }
    }
    // Where the sound goes, and the only line it is taken from. Without one the reply stops.
    func use(_ next: Line?) {
        queue.async { [self] in
            line = next
            if next == nil { mouth.hush(); mouth.working = false }
        }
    }
    func rate(_ hz: Double) { queue.async { [self] in ear.rate(hz) } }

    // Packets and orders about a reply arrive in one order and must be carried out in that order.
    func receive(_ packet: Data, from: Line) {
        guard packet.count > 8, packet.first == 2 else { return }
        let id = packet.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
        queue.async { [self] in if line === from { mouth.play(id, packet.dropFirst(8)) } }
    }
    func end(_ id: UInt32, from: Line) { queue.async { [self] in if line === from { mouth.end(id) } } }
    func hush(from: Line) { queue.async { [self] in if line === from { mouth.hush() } } }
    func wary() { queue.async { [self] in ear.wary() } }
    func working(_ on: Bool) { queue.async { [self] in mouth.working = on } }

    // Muted, nothing that is heard leaves the phone, except what is said while the big button is held.
    func mute(_ on: Bool) { queue.async { [self] in muted = on } }
    func hold(_ down: Bool) {
        queue.async { [self] in
            release?.cancel()
            if down { return held = true }
            // The last syllable is still on its way.
            let later = DispatchWorkItem { [weak self] in self?.held = false }
            release = later
            queue.asyncAfter(deadline: .now() + 0.3, execute: later)
        }
    }
    func letGo() { queue.async { [self] in release?.cancel(); held = false } }

    private func tick() {
        mouth.tick()
        for step in ear.take(said: mouth.loudness()) {
            guard let first = half else { half = step; continue }
            half = nil
            let samples = first + step, level = Double(Ear.level(samples))
            if mouth.speaking { echo.add(level) } else { quiet.add(level) }
            packets += 1
            var packet = Data([1, mouth.speaking ? 1 : 0, 0, 0])
            if !muted || held {
                for x in samples {
                    let v = UInt16(bitPattern: Int16(max(-32768, min(32767, (x * 32767).rounded()))))
                    packet.append(UInt8(v & 0xff))
                    packet.append(UInt8(v >> 8))
                }
            }
            line?.send(packet)
        }
    }

    // How loud the microphone was while Claude spoke and while it did not, and how many milliseconds of it are missing:
    // numbers only, to judge a call afterwards. The second value says that the microphone has to be opened again: it has
    // given nothing at all, or only zeros for a while, which iOS can do without telling. Muted, zeros are right.
    func figures() async -> (report: [String: Any], silent: Bool) {
        await withCheckedContinuation { done in
            queue.async { [self] in
                let passed = Double(DispatchTime.now().uptimeNanoseconds - since.uptimeNanoseconds) / 1e6
                var report: [String: Any] = ["persi": max(0, Int(passed) - packets * 40)]
                report["eco"] = echo.figures
                report["fondo"] = quiet.figures
                empty = packets > 0 && max(echo.peak, quiet.peak) == 0 && !muted ? empty + 1 : 0
                let silent = packets == 0 || empty == 3 || empty == 12
                echo = Meter(); quiet = Meter(); packets = 0; since = .now()
                done.resume(returning: (report, silent))
            }
        }
    }
    private struct Meter {
        var n = 0, sum = 0.0, peak = 0.0
        mutating func add(_ level: Double) { n += 1; sum += level; peak = max(peak, level) }
        var figures: [Int]? { n == 0 ? nil : [sum / Double(n), peak].map { $0 > 0 ? Int((20 * log10($0)).rounded()) : -99 } }
    }
}
