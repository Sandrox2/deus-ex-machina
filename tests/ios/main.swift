// The iPhone app's own call, line and sound on this Mac, in a make-believe room: someone who speaks and a loudspeaker the
// microphone can hear. tests/phone-call.sh runs it (ENGINES="app-echo-40 app-drop"). The scenarios are those of
// tests/phone-virtual.js; the line is cut by tests/phone-proxy.js, as a network would.
//   app-phone units      the sound code alone, in a second
//   app-phone door       pairing, who is let in and the line, with the Mac's real server (scripts/test-mac.sh)
//   app-phone lock       the Mac's lock screen, a made-up one. guess: too many wrong passwords. leave: hung up before it
//                        opens. hand: locked and opened by somebody else before the end
import AVFAudio
import Combine
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let scenario = CommandLine.arguments[1]
if scenario == "units" { Task { units(); await silence(); exit(0) }; dispatchMain() }
let door = (Int(ProcessInfo.processInfo.environment["VOCE_PORTS"] ?? "") ?? 18790) + 1
if scenario == "door" { Task { await doorstep(); exit(0) }; dispatchMain() }
if ["lock", "guess", "leave", "hand"].contains(scenario) { Task { await lockScreen() }; dispatchMain() }
let began = Date()
func say(_ words: String) { print(String(format: "%6.2f  ", Date().timeIntervalSince(began)) + words) }
func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated(work) }
}

// The phrases of the recording, without the silence between them, as loud as a phone held at arm's length.
let phrases: [[Float]] = {
    let file = try! AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[2]))
    let all = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try! file.read(into: all)
    var out = [[Float]](), zeros = Int.max / 2
    for x in UnsafeBufferPointer(start: all.floatChannelData![0], count: Int(all.frameLength)) {
        if x != 0 { if zeros > 43000 { out.append([]) }; zeros = 0 } else { zeros += 1 }
        if !out.isEmpty && zeros < 43000 { out[out.count - 1].append(x * 0.3) }
    }
    return out
}()

final class Room: @unchecked Sendable {
    let sound: Sound
    private let lock = NSLock()
    private var person = [Float](), at = 0, n = 0, replyAt = 0, rumble: Float = 0, wave: Float = 1
    private var air = [Float](repeating: 0, count: 48000)       // what left the loudspeaker in the last second
    private let decibel = Float(scenario.firstMatch(of: #/-\d+/#).flatMap { Double($0.0) } ?? -45)

    init(_ sound: Sound) { self.sound = sound; sound.rate(48000) }
    func speak(_ x: [Float]) { lock.withLock { person = x; at = 0 } }
    func replyStarted() { lock.withLock { replyAt = n } }
    func run() {
        let thread = Thread { [self] in
            while true {
                while Double(n) < Date().timeIntervalSince(began) * 48000 { lock.withLock(block) }
                usleep(5000)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }
    private func block() {
        var out = [Float](repeating: 0, count: 240), heard = [Float](repeating: 0, count: 480)
        out.withUnsafeMutableBufferPointer { sound.mouth.render($0) }
        let age = Float(n - replyAt) / 48000
        let db = !scenario.hasPrefix("leak") ? decibel : age < 1.2 ? decibel + (-45 - decibel) * max(0, age - 0.2) : -45
        let back = pow(10, db / 20)
        if n % 24000 == 0 { wave = .random(in: 0.5...1.5) }
        for i in 0..<480 {
            let t = n + i, hiss = Float.random(in: -0.5...0.5)
            air[t % 48000] = out[i / 2]
            rumble += (hiss - rumble) * 0.03
            heard[i] = (scenario == "street" ? rumble * wave * 0.15 : scenario == "talk" ? rumble * wave * 0.6 : hiss * 0.002) + air[(t + 48000 - 5760) % 48000] * back
            if at < person.count { heard[i] += person[at]; at += 1 }
        }
        heard.withUnsafeBufferPointer(sound.ear.hear)
        n += 480
    }
}

@MainActor final class Test {
    let sound = Sound()
    let room: Room, call: Call
    var watch: AnyCancellable?
    var shown = 0, label = "", replies = 0, finished = 0, cuts = 0, last = 0

    init() {
        room = Room(sound)
        call = Call(Mac(origin: "http://127.0.0.1:\(door)", secret: "prova"), sound)
        call.onConnected = { say("the Mac took the call") }
        call.onEnd = { [weak self] why in say("CALL ENDED " + why.replacingOccurrences(of: "\n", with: " ")); after(0.7) { self?.end() } }
        call.onSilence = { say("SILENT MICROPHONE") }
        call.onGoodbye = { work in Task { await work(); say("goodbye received") } }
        watch = call.$face.sink { [weak self] face in
            guard let self else { return }
            for row in face.rows where row.id > shown { shown = row.id; say(row.who + ": " + row.text.prefix(90)) }
            if ["Collegamento…", "Riconnessione…"].contains(face.label), face.label != label { say(face.label) }
            label = face.label
        }
        let ended = sound.mouth.finished
        sound.mouth.finished = { [weak self] id in
            ended?(id)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.replyEnded() } }
        }
        room.run()
        call.start()
        var speaking = false
        Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { [weak self] _ in MainActor.assumeIsolated {
            guard let self else { return }
            let now = self.sound.queue.sync { self.sound.mouth.speaking }
            if now && !speaking { self.replyStarted() }
            if !now && speaking { DispatchQueue.main.async { MainActor.assumeIsolated { self.replyStopped() } } }
            speaking = now
        } }
    }
    func speak(_ i: Int, in seconds: Double) { after(seconds) { say("person: phrase \(i + 1)"); self.room.speak(phrases[i]) } }
    func hold(_ i: Int) {
        say("button down"); call.press()
        speak(i, in: 0.2)
        after(0.3 + Double(phrases[i].count) / 48000) { say("button up"); self.call.release() }
    }
    // Cut at both ends, or only at the phone's ("meta"); for how long nobody can come in, or no line can ("linea").
    func cut(_ ms: Int, _ how: String = "tutto") {
        say("LINE CUT")
        Task { _ = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(door)/taglia/\(how)/\(ms)")!) }
    }
    func replyStarted() {
        replies += 1
        room.replyStarted()
        say("reply starts")
        switch scenario {
        case "drop", "swap":
            if replies == 1 { after(2.5) { self.cut(self.isSwap ? 0 : 2000, self.isSwap ? "meta" : "tutto") } }
            if replies == 3 { after(1.5, end) }
        case "grip": after(1.5, end)
        case "talk": if replies == 2 { after(1.5, end) }
        default:
            if replies == 1, scenario == "bang" { after(5) { say("BANG"); self.room.speak((0..<24000).map { .random(in: -0.25...0.25) * sin(.pi * Float($0) / 24000) }) } }
            guard finished == 1 else { return }
            last += 1
            if last == 1 { speak(2, in: 3) } else { after(1.5, end) }
        }
    }
    var isSwap: Bool { scenario == "swap" }
    func replyEnded() {
        finished += 1
        say("reply ends")
        switch scenario {
        case "drop", "swap": if finished == 1 { speak(1, in: 1) }
        case "talk": if finished == 1 { speak(1, in: 0.5); after(5) { self.hold(2) } }
        default: if finished == 1 { speak(1, in: 1.2) }
        }
    }
    func replyStopped() { if replies - finished > cuts { cuts += 1; say("reply cut") } }
    func begin() {
        switch scenario {
        case "away": after(3) { self.cut(4000) }
        case "bye": after(2) { self.cut(1500); after(0.5) { say("hung up without a line"); self.call.end() } }
        case "late": after(2) { self.cut(15000, "linea"); after(2) { say("hung up while the line was coming back"); self.call.end() } }
        case "talk": after(1) { self.call.mute(true); self.hold(0) }
        case "grip":
            after(1) { self.call.mute(true); say("button down"); self.call.press(); self.speak(0, in: 0.2) }
            after(2.3) { self.cut(1500) }
            after(6) { self.hold(1) }
        default: speak(0, in: 1)
        }
        after(45) { say("GAVE UP"); self.end(code: 1) }
    }
    func end() { if !["bye", "late"].contains(scenario) || finished < 0 { end(code: 0) } else { finished = -1; after(2.5) { self.end(code: 0) } } }
    func end(code: Int32) {
        say("END replies=\(replies) finished=\(max(0, finished)) cut=\(cuts)")
        call.end()
        after(0.3) { exit(code) }
    }
}

// Rates, joins, a dry line, the end of a reply, an interruption, the echo of a reply that has cut itself.
func units() {
    func check(_ yes: Bool, _ what: String) { if !yes { print("FAILED: " + what); exit(1) } }
    func note(_ n: Int, _ f: Double, _ hz: Double, _ a: Float = 0.5) -> [Float] { (0..<n).map { a * Float(sin(2 * .pi * f * Double($0) / hz)) } }
    for hz in [48000.0, 44100, 24000, 16000] {
        let ear = Ear()
        ear.rate(hz)
        var out = [Float](), steps = 0
        let x = note(Int(hz), 440, hz), block = Int(hz / 50)
        for start in stride(from: 0, to: x.count, by: block) {
            Array(x[start..<min(start + block, x.count)]).withUnsafeBufferPointer(ear.hear)
            for step in ear.take(said: 0) { steps += 1; check(step.count == 320, "\(hz): a step of \(step.count)"); out += step }
        }
        check((48...50).contains(steps), "\(hz): \(steps) steps in a second")
        let middle = Array(out[400..<(out.count - 400)])
        check(abs(Ear.level(middle) - 0.3536) < 0.004, "\(hz): loudness \(Ear.level(middle))")
        let jump = zip(middle, middle.dropFirst()).map { abs($1 - $0) }.max()!
        check(jump < 0.5 * 2 * .pi * 440 / 16000 * 1.05, "\(hz): a click of \(jump)")
        if hz >= 44100 {
            let high = Ear()
            high.rate(hz)
            note(Int(hz), 11000, hz).withUnsafeBufferPointer(high.hear)
            check(Ear.level(Array(high.take(said: 0).joined().dropFirst(400))) < 0.003, "\(hz): aliasing")
        }
    }
    // Half a second of reply, given in pieces: it waits for a little in hand, plays it all, ends once with its own number.
    let mouth = Mouth()
    var ends = [UInt32](), heard = [Float]()
    mouth.finished = { ends.append($0) }
    let pcm = note(12000, 440, 24000).reduce(into: Data()) { data, v in withUnsafeBytes(of: Int16(v * 32767).littleEndian) { data.append(contentsOf: $0) } }
    func turn(_ times: Int) {
        for _ in 0..<times {
            mouth.tick()
            var out = [Float](repeating: 9, count: 480)
            out.withUnsafeMutableBufferPointer { mouth.render($0) }
            heard += out
        }
    }
    mouth.play(7, pcm.prefix(4800)); turn(5)
    check(!mouth.speaking && Ear.level(heard) == 0, "it speaks before it has something in hand")
    mouth.play(7, pcm.dropFirst(4800)); mouth.end(7); turn(50)
    check(ends == [7] && !mouth.speaking, "ends \(ends)")
    check(abs(heard.filter { $0 != 0 }.count - 12000) < 60, "\(heard.filter { $0 != 0 }.count) samples of sound")
    // The line falls behind in the middle: it goes quiet, waits for more, and is still the same reply.
    heard = []; ends = []
    mouth.play(8, pcm.prefix(12000)); turn(20)
    check(mouth.speaking && ends.isEmpty, "a dry line is not the end")
    mouth.play(8, pcm.dropFirst(12000)); mouth.end(8); turn(40)
    check(ends == [8] && abs(heard.filter { $0 != 0 }.count - 12000) < 60, "the rest is played")
    // An interruption is silent at once, and what was left of the old reply is never heard.
    mouth.play(9, pcm); turn(5); mouth.hush(); heard = []; turn(5)
    check(Ear.level(heard) == 0 && !mouth.speaking, "an interruption is silent at once")
    mouth.play(10, Data(count: 9600)); mouth.end(10); heard = []; turn(40)
    check(Ear.level(heard) == 0 && ends == [8, 10], "nothing of the old reply comes back")
    // A loudspeaker that has stopped (Siri, an alarm) while more than it can keep arrives: the next reply is heard again.
    for _ in 0..<45 { mouth.play(11, pcm) }
    mouth.play(12, pcm); mouth.end(12); heard = []; turn(50)
    check(ends.last == 12 && abs(heard.filter { $0 != 0 }.count - 12000) < 60, "silent after a full loudspeaker")
    // While Claude works: silence at first, then notes now and then, which are not a reply and leave one as it is.
    mouth.working = true; _ = mouth.loudness(); heard = []; turn(74)
    check(Ear.level(heard) == 0, "a short wait has no notes")
    turn(26)
    check((0.02...0.12).contains(heard.max()!) && !mouth.speaking && mouth.loudness() == 0, "the notes are soft and are not a reply: \(heard.max()!)")
    heard = []; turn(100)
    check(Ear.level(heard) == 0, "silence between the notes")
    heard = []; turn(50)
    check(Ear.level(heard) > 0, "the notes come back")
    mouth.working = false; heard = []; turn(200)
    check(Ear.level(heard) == 0, "no notes once Claude has finished")
    // Echo at a tenth of the reply: untouched until a reply has cut itself, then turned down; a person over it is not.
    let ear = Ear()
    ear.rate(48000)
    func hears(_ seconds: Double, _ echo: Float, _ person: Float) -> Float {
        var last = [Float]()
        for _ in 0..<Int(seconds * 50) {
            let voice = note(960, 750, 48000, 0.3), other = note(960, 2300, 48000, person)
            zip(voice, other).map { $0 * echo + $1 }.withUnsafeBufferPointer(ear.hear)
            last = ear.take(said: Ear.level(voice)).last ?? last
        }
        return Ear.level(last)
    }
    check(hears(1, 0.1, 0) > 0.018, "nothing is touched at first")
    ear.wary()
    check(hears(1, 0.1, 0) < 0.006, "then the echo is turned down")
    check(hears(0.3, 0.1, 0.2) > 0.1, "a person over it is heard")
    // Only the Mac's own code is a code.
    let good = "https://mac.tail1234.ts.net:18772/#abbina=" + String(repeating: "0123456789abcdef", count: 2)
    check(Mac.code(good)?.origin == "https://mac.tail1234.ts.net:18772" && Mac.code(good)?.code.count == 32, "the code is read")
    for bad in [good + "0", good.replacingOccurrences(of: "https", with: "http"), good.replacingOccurrences(of: ".ts.net", with: ".ts.net.evil.example"),
                good.replacingOccurrences(of: "18772", with: "443"), "https://user@evil.example/#abbina=x", "sill://pair?v=1"] {
        check(Mac.code(bad) == nil, "not a code: " + bad)
    }
    print("OK: iPhone app: sound at 48, 44.1, 24 and 16 kHz, a dry line, end of a reply, interruption, echo, the pairing code")
}

// When the microphone has to be opened again: nothing at all comes from it, or only zeros for a while, also after a long
// time in which nothing came. A quiet room is not zeros.
func silence() async {
    let sound = Sound()
    sound.rate(48000)
    sound.start()
    func window(_ level: Float?) async -> Bool {
        if let level { [Float](repeating: level, count: 4800).withUnsafeBufferPointer(sound.ear.hear) }
        try? await Task.sleep(nanoseconds: 60_000_000)
        return await sound.figures().silent
    }
    func sees(_ level: Float?, _ expected: [Bool], _ what: String) async {
        for (i, yes) in expected.enumerated() where await window(level) != yes { print("FAILED: \(what), window \(i + 1)"); exit(1) }
    }
    await sees(nil, .init(repeating: true, count: 14), "no microphone")
    await sees(0, [false, false, true, false], "only zeros")
    await sees(0.0001, [false, false, false, false], "a quiet room")
    sound.mute(true)
    await sees(0, [false, false, false, false], "muted")
    sound.stop()
    print("OK: iPhone app: a dead microphone is noticed, a quiet room is not one")
}

// The Mac's lock screen, a made-up one (tests/mac/phone/main.swift): the button, a wrong password, the right one; or too
// many wrong ones, and there is no button any more.
@MainActor func lockScreen() async {
    func check(_ yes: Bool, _ what: String) { if !yes { print("FAILED: " + what); exit(1) } }
    let mac = Mac(origin: "http://127.0.0.1:\(door)", secret: "prova"), call = Call(mac, Sound())
    func sees(_ what: String, _ yes: (Call.Face) -> Bool) async {
        for _ in 0..<160 where !yes(call.face) { try? await Task.sleep(nanoseconds: 25_000_000) }
        check(yes(call.face), what)
    }
    func wrong() async {
        call.unlock(Data("sbagliata".utf8))
        check(call.face.opening, "on its way")
        await sees("a wrong password") { $0.wrong && !$0.opening }
    }
    call.start()
    await sees("the button") { $0.locked && !$0.wrong && !$0.opening }
    switch scenario {
    case "guess":
        for _ in 0..<5 { check(call.face.locked, "another try"); await wrong() }
        check(!call.face.locked, "too many")
        // Without the app, on a line of its own: the Mac does not even try. Nor is another call another chance.
        let raw = Line(mac, call: "") { line, event in if case .open = event { line.hand(Data([2, 0, 0, 0]) + Data("sbagliata".utf8)) } }
        raw.start()
        try? await Task.sleep(nanoseconds: 700_000_000)
        raw.goodbye()
        try? await Task.sleep(nanoseconds: 300_000_000)
        let next = Call(mac, Sound())
        next.start()
        for _ in 0..<80 where !next.face.connected { try? await Task.sleep(nanoseconds: 25_000_000) }
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        check(next.face.connected && !next.face.locked, "the same in the next call")
        next.end()
    case "leave":
        call.unlock(Data("giusta è".utf8))
        call.end()
    case "hand":
        call.unlock(Data("giusta è".utf8))
        await sees("open") { !$0.locked }
        await sees("locked by somebody") { $0.locked && !$0.wrong }
        await sees("opened by somebody") { !$0.locked }
        call.end()
    default:
        await wrong()
        check(call.face.locked, "still locked")
        call.unlock(Data("giusta è".utf8))
        await sees("open") { !$0.locked && !$0.wrong && !$0.opening }
        call.unlock(Data("di nuovo".utf8))
        check(!call.face.opening, "an open Mac gets no password")
        call.end()
    }
    try? await Task.sleep(nanoseconds: 300_000_000)
    print("OK: iPhone app: the lock screen, \(scenario)")
    exit(0)
}

// The Mac's server is on the first port, with one code and the call "c1"; Tailscale on the second, somebody else's account
// on the third.
func doorstep() async {
    func check(_ yes: Bool, _ what: String) { if !yes { print("FAILED: " + what); exit(1) } }
    let origin = "http://127.0.0.1:\(door)", code = String(repeating: "0123456789abcdef", count: 2)
    for _ in 0..<50 where await Mac(origin: origin, secret: "").ask() == .absent { try? await Task.sleep(nanoseconds: 100_000_000) }
    let unknown = Mac(origin: origin, secret: String(repeating: "0", count: 64))
    check(await unknown.ask() == .unpaired, "an unknown phone")
    check(await Mac.pair(origin, String(code.reversed())) == nil, "a wrong code")
    guard let mac = await Mac.pair(origin, code) else { return check(false, "the right code") }
    check(mac.secret.count == 64 && (try? JSONDecoder().decode(Mac.self, from: JSONEncoder().encode(mac))) == mac, "the secret is kept")
    check(await Mac.pair(origin, code) == nil, "a code is good once")
    check(await mac.ask() == .ready(call: "c1"), "a paired phone")
    check(await Mac(origin: "http://127.0.0.1:\(door + 1)", secret: mac.secret).ask() == .stranger, "somebody else's account")
    check(await Mac(origin: "http://127.0.0.1:\(door + 5)", secret: mac.secret).ask() == .absent, "nobody there")
    // Lines: what comes back, in order; an old call and an unknown phone are not let in; a line ends once.
    func line(_ mac: Mac, _ call: String) async -> [String] {
        let heard = Heard()
        let line = Line(mac, call: call) { line, event in
            switch event {
            case .open: heard.add("open"); for i in 0..<30 { line.send(Data([1, UInt8(i)])) }; line.tell(["t": "a"])
            case .data(let d): heard.add("\(d[d.startIndex + 1])")
            case .text(let t): heard.add(t); line.end()
            case .gone: heard.add("gone")
            }
        }
        line.start()
        for _ in 0..<40 where heard.all.last != "gone" { try? await Task.sleep(nanoseconds: 50_000_000) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        return heard.all
    }
    let numbers = (0..<30).map(String.init)
    for call in ["", "c1"] {
        let all = await line(mac, call)
        check(all == ["open"] + numbers + ["echo {\"t\":\"a\"}", "gone"], "the line «\(call)»: \(all)")
    }
    check(await line(mac, "c0") == ["gone"], "an old call")
    check(await line(unknown, "") == ["gone"], "an unknown phone's line")
    await mac.goodbye("c0")
    check(await mac.ask() == .ready(call: "c1"), "an old goodbye changes nothing")
    await mac.goodbye("c1")
    check(await mac.ask() == .ready(call: ""), "a goodbye without a line")
    print("OK: iPhone app: pairing once, who is let in, sound in order, an old call, a goodbye without a line")
}
final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var words = [String]()
    var all: [String] { lock.withLock { words } }
    func add(_ word: String) { lock.withLock { words.append(word) } }
}

let test = MainActor.assumeIsolated { Test() }
MainActor.assumeIsolated { test.begin() }
RunLoop.main.run()
