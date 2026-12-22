import Cocoa
for path in ["http://127.0.0.1:18770", "http://127.0.0.1:18770/", "http://127.0.0.1:18770/index.html"] {
    precondition(Connection.trusted(URL(string: path)))
}
for path in ["https://127.0.0.1:18770/", "http://localhost:18770/", "http://127.0.0.1:8771/",
             "http://127.0.0.1:18770/other", "http://127.0.0.1:18770/?redirect=1", "http://127.0.0.1:18770@outside.test/"] {
    precondition(!Connection.trusted(URL(string: path)))
}
var c = Connection()
precondition(!c.canStart)
precondition(!c.update(server: true, ears: true, pid: 12))
c.pageReady = true
precondition(!c.canStart)
c.requestMic(true)
precondition(c.canStart)
precondition(!c.update(server: false, ears: true, pid: nil))
precondition(!c.canStart)
precondition(!c.update(server: true, ears: true, pid: 12))
precondition(!c.canStart)
c.pageReady = true
precondition(c.canStart)
precondition(c.update(server: true, ears: true, pid: 13))
c.pageReady = true
precondition(!c.wantsMic && !c.canStart)
_ = c.update(server: false, ears: true, pid: nil)
c.requestMic(true)
_ = c.update(server: true, ears: true, pid: 14)
c.pageReady = true
precondition(c.canStart)
_ = c.update(server: false, ears: true, pid: nil)
c.requestMic(true)
c.requestMic(false)
_ = c.update(server: true, ears: true, pid: 15)
c.pageReady = true
precondition(!c.canStart)
precondition(!c.microphone(inUse: false))
_ = c.update(server: false, ears: true, pid: nil)
c.requestMic(true)
_ = c.update(server: true, ears: true, pid: 16)
c.pageReady = true
precondition(c.canStart)
precondition(c.microphone(inUse: true) && c.blocked && !c.canStart && c.wantsMic) // a call pauses, it does not switch off
c.insist()
precondition(c.canStart)                                   // "listen anyway"
precondition(c.microphone(inUse: false) && c.canStart)     // call over: back to normal
precondition(c.microphone(inUse: true) && !c.canStart)     // the next call pauses again
c.insist()
c.requestMic(false)
c.requestMic(true)
precondition(!c.canStart)                                  // switching off forgets the exception
c.insist()
precondition(!c.insisted || c.busy)
_ = MicrophoneUse.others()                                 // must not crash without a call
c = Connection()
_ = c.update(server: true, ears: true, pid: 20)
c.pageReady = true
c.requestMic(true)
precondition(c.update(server: true, ears: true, pid: 21, handover: true) && c.wantsMic)   // voice moved on request
precondition(c.update(server: true, ears: true, pid: 22) && !c.wantsMic)                  // unknown session: mic off
c.requestMic(true)
_ = c.update(server: false, ears: true, pid: nil)                                          // its window is closed...
precondition(c.update(server: true, ears: true, pid: 23, handover: true) && c.wantsMic)   // ...and voice opened in another
c.requestMic(false)
_ = c.update(server: false, ears: true, pid: nil)
precondition(c.update(server: true, ears: true, pid: 24, handover: true) && !c.wantsMic)  // switched off stays off
print("OK: trusted navigation, explicit restart, different session, pause during startup, pause during a call")
import AVFoundation
var detector = Detector()
var starts = 0, ends = 0, partials = 0, pauses = 0
for n in 0..<115 {
    let events = detector.push([Float](repeating: (20..<80).contains(n) ? 0.045 : 0, count:320), output:false)
    for e in events {
        switch e {
        case .begin: starts += 1
        case .partial: partials += 1
        case .pause: pauses += 1
        case .end(let audio):
            precondition(audio.count >= 19200)
            ends += 1
            precondition(n == 96)
        }
    }
}
precondition(starts == 1 && ends == 1 && partials > 0 && pauses == 1)   // one partial is marked as the pause begins
precondition(!Detector.echo("No, aspetta", "No, aspetta"))
precondition(Detector.echo("Ti sento forte e chiaro", "Sì, ti sento forte e chiaro"))
let input = AVAudioFormat(standardFormatWithSampleRate:44100,channels:1)!
let converter = InputConverter(input)!
let samples = AVAudioPCMBuffer(pcmFormat:input,frameCapacity:4410)!
samples.frameLength = 4410
for i in 0..<4410 { samples.floatChannelData![0][i] = sin(Float(i) * 0.0627) }
let total = (0..<10).map { _ in converter.convert(samples).count }.reduce(0,+)
precondition(abs(total - 16000) < 320) // initial converter priming, less than one frame
let steady = (0..<10).map { _ in converter.convert(samples).count }.reduce(0,+)
precondition(abs(steady - 16000) < 320) // AVAudioConverter buffers partial packets
let longRun = (0..<100).map { _ in converter.convert(samples).count }.reduce(0,+)
precondition(abs(longRun - 160000) < 320)
// Voice processing delivers nine discrete channels with speech on the first one.
let array = AVAudioFormat(standardFormatWithSampleRate:44100,
    channelLayout:AVAudioChannelLayout(layoutTag:kAudioChannelLayoutTag_DiscreteInOrder | 9)!)
let wide = AVAudioPCMBuffer(pcmFormat:array,frameCapacity:4410)!
wide.frameLength = 4410
for i in 0..<4410 { wide.floatChannelData![0][i] = 0.2 * sin(Float(i) * 0.0627) }
let wideConverter = InputConverter(array)!
let heard = (0..<5).flatMap { _ in wideConverter.convert(wide) }
precondition(sqrt(heard.reduce(Float.zero) { $0 + $1*$1 } / Float(heard.count)) > 0.1)
// AirPods switch to 24 kHz once their microphone opens: the same converter must follow the new format.
let headset = AVAudioFormat(standardFormatWithSampleRate:24000,channels:1)!
let narrow = AVAudioPCMBuffer(pcmFormat:headset,frameCapacity:2400)!
narrow.frameLength = 2400
for i in 0..<2400 { narrow.floatChannelData![0][i] = 0.2 * sin(Float(i) * 0.115) }
let switched = (0..<10).flatMap { _ in wideConverter.convert(narrow) }
precondition(abs(switched.count - 16000) < 320)
precondition(sqrt(switched.reduce(Float.zero) { $0 + $1*$1 } / Float(switched.count)) > 0.1)
MainActor.assumeIsolated {
    let pcm = Audio.pcm([0,0,0xff,0x7f,0,0x80], format:AVAudioFormat(standardFormatWithSampleRate:24000,channels:1)!)!
    let values = pcm.floatChannelData![0]
    precondition(values[0] == 0 && values[1] > 0.999 && values[2] == -1)
}
print("OK: 44.1 kHz to 16 kHz, speech boundaries, interruption, PCM playback conversion")
// Dictation key: left Control held alone. Key code 59, device bit 0x1, generic Control bit 0x40000.
let control: UInt64 = 0x40001
var hold = KeyHold("leftControl")!
precondition(hold.modifier(59, flags: control, at: 10) == .begin && hold.holding)
precondition(hold.modifier(59, flags: 0, at: 10.8) == .end && !hold.holding)            // held and released: dictate
precondition(hold.modifier(59, flags: control, at: 20) == .begin)
precondition(hold.modifier(59, flags: 0, at: 20.1) == .cancel)                          // a tap is not a hold
precondition(hold.modifier(59, flags: control, at: 30) == .begin)
precondition(hold.other() == .cancel && hold.other() == nil)                            // Control-C, Control-click
precondition(hold.modifier(59, flags: control, at: 32) == .begin && hold.held(at: 33.5) == 1.5)
precondition(hold.other(sure: true) == nil && hold.modifier(55, flags: control | 0x100008, at: 34, sure: true) == nil)
precondition(hold.modifier(59, flags: 0, at: 35) == .end && hold.held(at: 36) == 0)     // clicks and shortcuts on the way: still a dictation
precondition(hold.modifier(59, flags: control, at: 36) == .begin && hold.other(escape: true, sure: true) == .cancel)
precondition(hold.modifier(59, flags: 0, at: 31) == nil)                                // its release means nothing now
precondition(hold.modifier(59, flags: control, at: 40) == .begin)
precondition(hold.modifier(58, flags: control | 0x80020, at: 40.05) == .cancel)         // Control-Option-Space
precondition(hold.modifier(59, flags: 0x80020, at: 40.5) == nil)
precondition(hold.modifier(59, flags: control | 0x100008, at: 50) == nil)               // Command was already down
precondition(hold.modifier(62, flags: 0x42000, at: 60) == nil)                          // right Control is another key
precondition(KeyHold("none") == nil && KeyHold("rightOption")!.code == 61)
var escape = DoubleEscape()
precondition(!escape.press(at: 1) && escape.press(at: 1.6))
precondition(!escape.press(at: 1.9) && !escape.press(at: 3.5) && escape.press(at: 4.2))  // the third starts a new pair
// Two taps leave dictation open until the next tap.
hold = KeyHold("leftControl")!
precondition(hold.modifier(59, flags: control, at: 100) == .begin)
precondition(hold.modifier(59, flags: 0, at: 100.1) == .cancel && !hold.latched)        // first tap: nothing yet
precondition(hold.modifier(59, flags: control, at: 100.3) == .begin)                    // recording starts here
precondition(hold.modifier(59, flags: 0, at: 100.4) == .latch && hold.latched)          // second tap: stays open
precondition(hold.other() == nil && hold.latched)                                       // typing meanwhile is fine
precondition(hold.modifier(59, flags: control, at: 130) == nil)
precondition(hold.other() == nil)                                                       // Control-C while dictating
precondition(hold.modifier(59, flags: 0, at: 130.2) == nil && hold.latched)             // ...is not the closing tap
precondition(hold.modifier(59, flags: control, at: 140) == nil)
precondition(hold.modifier(59, flags: 0, at: 140.1) == .end && !hold.latched)           // a lone tap closes it
precondition(hold.modifier(59, flags: control, at: 200) == .begin && hold.modifier(59, flags: 0, at: 200.1) == .cancel)
precondition(hold.modifier(59, flags: control, at: 201) == .begin)                      // too late for a double tap
precondition(hold.modifier(59, flags: 0, at: 201.1) == .cancel && !hold.latched)
precondition(hold.modifier(59, flags: control, at: 201.3) == .begin && hold.modifier(59, flags: 0, at: 201.4) == .latch)
precondition(hold.other(escape: true) == .cancel && !hold.latched)                      // Escape throws it away
precondition(hold.modifier(59, flags: control, at: 300) == .begin && hold.modifier(59, flags: 0, at: 300.1) == .cancel)
precondition(hold.other() == nil)                                                       // a key between two taps
precondition(hold.modifier(59, flags: control, at: 300.3) == .begin && hold.modifier(59, flags: 0, at: 300.4) == .cancel)
print("OK: dictation key held alone, tap, shortcut, other modifiers, double Escape, two taps to keep it open")
// The same key during a conversation: push to talk.
var talk = PushToTalk()
hold = KeyHold("leftControl")!
precondition(talk.receive(hold.modifier(59, flags: control, at: 400)!, tap: false) == .press && !talk.on)
precondition(talk.receive(hold.other()!, tap: false) == .drop && !talk.on)                  // Control-C: still always listening
precondition(talk.receive(hold.modifier(59, flags: control, at: 410)!, tap: false) == .press)
precondition(talk.receive(hold.modifier(59, flags: 0, at: 411)!, tap: false) == .send && talk.on)   // held: push to talk
precondition(talk.receive(hold.modifier(59, flags: control, at: 420)!, tap: false) == .press)
precondition(talk.receive(hold.modifier(59, flags: 0, at: 420.1)!, tap: true) == .drop && talk.on)
precondition(talk.receive(hold.modifier(59, flags: control, at: 420.3)!, tap: false) == .press)
precondition(talk.receive(hold.modifier(59, flags: 0, at: 420.4)!, tap: false) == .drop && !talk.on) // two taps: always
hold.reset()
precondition(talk.receive(hold.modifier(59, flags: control, at: 430)!, tap: false) == .press)
precondition(talk.receive(hold.modifier(59, flags: 0, at: 430.1)!, tap: true) == .drop && talk.on)   // one tap: push to talk
precondition(!Detector.voiced([Float](repeating: 0.001, count: 16000)) && !Detector.voiced([]))
precondition(Detector.voiced([Float](repeating: 0.02, count: 3200)))
var room = Detector()
for _ in 0..<20 { _ = room.push([Float](repeating: 0.045, count: 320), output: false) }
precondition(room.speaking)
room.reset()
precondition(!room.speaking && room.level == 0)
print("OK: push to talk, two taps back to always listening, shortcuts ignored, silence not sent")

// Dictation written while it is spoken: a small field that types and erases as a real one does.
struct Field {
    var text = ""
    var live = LiveText()
    mutating func show(_ whole: String) {
        let (erase, type) = live.step(to: whole)
        precondition(erase <= live.typed.count)                       // never more than what dictation wrote
        text.removeLast(erase)
        text += LiveText.chunks(type).map { String(decoding: $0, as: UTF16.self) }.joined()
        live.wrote(live.wanted(whole))
    }
}
var field = Field(text: "Prima. ")
for words in ["", "Allora", "Allora, vorrei", "Allora, vorrei che", "Allora vorrei che", "Allora vorrei che questa è"] { field.show(words) }
precondition(field.text == "Prima. Allora vorrei che questa è")
precondition(field.live.step(to: "Allora vorrei che questa è") == (0, ""))
precondition(field.live.step(to: "Allora vorrei che questa era").erase == 1)
field.show("Allora, vorrei che questa è. ")                               // the release: punctuation and the closing space
precondition(field.text == "Prima. Allora, vorrei che questa è. ")
field.show("")                                                            // Escape, or nothing but a filler
precondition(field.text == "Prima. ")
// Two taps leave dictation open: the user clicks in another field, then types there. What was written stays.
field = Field()
field.show("Uno due")
field.live.move(space: false)
var other = Field(text: "Altro: ", live: field.live)
other.show("Uno due tre")
precondition(other.text == "Altro: tre")
other.text += " (nota)"
other.live.move(space: true)
other.show("Uno due tre quattro")
precondition(other.text == "Altro: tre (nota) quattro")
precondition(other.live.step(to: "Uno due tre quattro") == (0, ""))
other.show("Uno due tre quattro cinque. ")
precondition(other.text == "Altro: tre (nota) quattro cinque. ")
// The field corrected a word by itself: nothing is erased, only the missing words are added.
var kept = LiveText()
kept.wrote("Vorrei una bozza")
precondition(kept.more(of: "Vorrei, una bozza nuova. ") == " nuova. " && kept.more(of: "Vorrei una bozza") == "")
precondition(kept.more(of: "Vorrei una bozza. ") == " " && LiveText().more(of: "Ciao") == "Ciao" && LiveText().more(of: "") == "")
precondition(kept.says("Vorrei, una bozza. ") && !kept.says("Vorrei una pozza") && !kept.says("Vorrei una bozza nuova"))
// After a click the next word is not glued to what stands before the cursor.
precondition("a.)è».!".allSatisfy(LiveText.needsSpace) && !" \n\u{a0}(«“".contains(where: LiveText.needsSpace))
precondition(LiveText.same("l’altro “ieri”", "l'altro \"ieri\"") && !LiveText.same("tempo", "campo"))
// Twenty units an event, never half a character.
let long = LiveText.chunks("Perché l’età è così, e poi finisce 👩‍⚕️👩‍⚕️👩‍⚕️👩‍⚕️👩‍⚕️ qui")
precondition(long.allSatisfy { $0.count <= 20 } && long.map { String(decoding: $0, as: UTF16.self) }.joined().hasSuffix("👩‍⚕️ qui"))
precondition(LiveText.chunks("").isEmpty)
// Words set aside are the same words after the ears have joined two of them, or parted one; a number, or a word said twice, is no such thing.
func after(_ aside: String, _ reading: String) -> String { var text = LiveText(); text.wrote(aside); text.close(); return text.wanted(reading) }
precondition(after("manda la e mail", "Manda la email poi chiama. ") == "poi chiama. ")
precondition(after("manda la email", "Manda la e mail. Poi chiama. ") == "Poi chiama. ")
precondition(after("ventitré", "23 persone") == "persone" && after("no", "No no no") == "no no" && after("a", "Ha casa") == "casa")
precondition(after("uno due", "Uno due") == "" && after("uno due tre quattro cinque", "Uno") == "")
var joined = LiveText(); joined.wrote("Manda la e mail")
precondition(joined.more(of: "Manda la email poi chiama") == " poi chiama")
// Letters go only where text is written.
precondition(LiveText.editable(role: "AXTextArea", subrole: "", writable: false, ancestor: false))        // Terminal, too
precondition(LiveText.editable(role: "AXGroup", subrole: "", writable: false, ancestor: true))            // a rich web editor
precondition(!LiveText.editable(role: "AXGroup", subrole: "", writable: false, ancestor: false))          // a page: letters are shortcuts
precondition(!LiveText.editable(role: "AXTextField", subrole: "AXSecureTextField", writable: true, ancestor: false))
print("OK: live dictation: corrections, cursor moved, field that corrects itself, no typing outside a text field")

// Dictating while the user goes around the Mac: a desk with fields that can be read, a terminal that cannot, and a page
// that cannot be read and gets to its keys too late to be cleared.
// A text box with its cursor, what is selected right after it, and who typed each letter.
final class Box: Spot {
    enum Whose { case theirs, hand, ours }      // there before, typed by the user meanwhile, typed by Voce
    typealias Letter = (c: Character, whose: Whose)
    static var made = 0
    let pid: pid_t, window: Int, readable: Bool, clears: Bool, x: Int
    var head: [Letter], chosen = [Letter](), tail: [Letter], harmed = ""        // harmed: the user's, and gone
    var back: () -> Bool = { false }            // the keyboard again, if the user is still in this window
    func regain(after ours: String, clicked: CGPoint) -> Bool { readable && back() }
    var isEmpty: Bool { readable && letters.isEmpty }
    init(_ pid: pid_t, _ head: String = "", _ tail: String = "", window: Int = 0, readable: Bool = true, clears: Bool = true) {
        Self.made += 1
        x = Self.made
        (self.pid, self.window, self.readable, self.clears) = (pid, window, readable, clears)
        (self.head, self.tail) = (head.map { ($0, .theirs) }, tail.map { ($0, .theirs) })
    }
    var letters: [Letter] { head + chosen + tail }
    var text: String { String(letters.map(\.c)) }
    var added: String { String(letters.filter { $0.whose == .ours }.map(\.c)) }
    private func gone(_ letters: some Sequence<Letter>) { harmed += String(letters.filter { $0.whose != .ours }.map(\.c)) }

    private var shows: Bool { readable && !chosen.isEmpty }
    var selects: Bool? { readable || clears ? shows : nil }
    func isSame(as other: any Spot) -> Bool { other as? Box === self }
    func sharesWindow(with other: any Spot) -> Bool { (other as? Box)?.window == window }
    func before(_ ours: String) -> Place.Before {
        let count = min(ours.count, head.count)
        guard readable, count > 0 else { return .unknown }
        return String(head.suffix(count).map(\.c)) == ours.suffix(count) ? .ours(selected: shows) : .changed
    }
    func needsSpace() -> Bool? { readable ? head.last.map { LiveText.needsSpace(after: $0.c) } ?? false : nil }
    func leaves(by point: CGPoint) -> Bool { point.x != CGFloat(x) && point.x >= 0 }
    func takeBack(_ ours: String, go: () -> Bool) -> Bool {
        guard clears, !readable || String(head.map(\.c)).hasSuffix(ours), go() else { return false }
        erase(ours.count + (shows ? 1 : 0))
        return true
    }
    func deselect(after ours: String) -> Bool {
        if case .ours = before(ours) { tail = chosen + tail } else { head += chosen }
        chosen = []
        return true
    }
    func type(_ more: String) { gone(chosen); chosen = []; head += more.map { ($0, .ours) } }
    func erase(_ count: Int) {
        var count = count
        if count > 0, shows { gone(chosen); chosen = []; count -= 1 }
        gone(head.suffix(count))
        head.removeLast(min(count, head.count))
    }
    // The user's own hands.
    func typed(_ key: Character) {
        if chosen.contains(where: { $0.whose == .ours }) { deselected() }       // nobody erases the words by hand here
        chosen = []
        head.append((key, .hand))
    }
    func select(_ next: Int) { deselected(); chosen = Array(tail.prefix(next)); tail.removeFirst(chosen.count) }
    func select(back: Int) { deselected(); chosen = Array(head.suffix(back)); head.removeLast(chosen.count) }
    func deselected() { head += chosen; chosen = [] }
    // The words said, by their number.
    var words: [Int] { Self.words(added(split: true)) }
    func added(split: Bool) -> String { String(letters.map { $0.whose == .ours ? $0.c : " " }) }
    static func words(_ text: String) -> [Int] { text.split { !$0.isLetter && !$0.isNumber }.map { Int($0.dropFirst().filter(\.isNumber))! } }
    func closed(_ word: Int) -> Bool {          // the user typed something after it
        var seen = ""
        for (n, letter) in letters.enumerated() {
            seen = letter.whose == .ours ? seen + String(letter.c) : ""
            if seen.hasSuffix("p\(word)"), !(n + 1 < letters.count && letters[n + 1].c.isNumber) { return letters[n...].contains { $0.whose == .hand } }
        }
        return false
    }
}
@MainActor final class Desk {
    let live = Live(network: .shared)       // it asks the network nothing here
    var near: Box?              // the field that has lost the keyboard to nobody, in the window in front
    var front: Box? { didSet { near = nil } }
    var now = Date(timeIntervalSince1970: 0), pasted = "", waits = true
    init(_ first: Box?) {
        front = first
        live.focus = { [unowned self] in front }
        live.clock = { [unowned self] in now }
        live.paste = { [unowned self] in pasted += $0; return true }
        live.reaching = { _ in false }
    }
    func say(_ whole: String) { now += 0.2; live.heard(whole) }
    // As it goes on a Mac: Passage sees the click or the key first, then the app, then the rest of Voce.
    private func does(_ way: Passage.Way, _ act: Live.Act, _ app: () -> Void) { live.leaving(way) { waits }; app(); live.moved(act) }
    func click(_ box: Box?) { does(.click(CGPoint(x: box?.x ?? 0, y: 0)), .click) { front = box } }
    func press(_ app: () -> Void = {}) { does(.click(CGPoint(x: -1, y: 0)), .click, app) }      // a button in the same window
    func nowhere(_ app: @escaping () -> Void = {}) {        // a button that takes the keyboard away, or an empty part of the page
        guard let box = front, box.readable else { return }
        press { [unowned self] in app(); front = nil; near = box }
        box.back = { [unowned self] in MainActor.assumeIsolated { if near === box { front = box }; return front === box } }
    }
    func shortcut(_ box: Box?) { does(.shortcut, .click) { front = box } }
    func type(_ key: Character, to next: Box? = nil) {
        does(.key, key.isWhitespace ? .blank : .letter) { if let next { front = next } else { front?.typed(key) } }
    }
    func select(_ hand: (Box) -> Void) { if let front { does(.click(CGPoint(x: front.x, y: 0)), .click) { hand(front) } } }
    func swipe(_ box: Box?) { front = box }         // to another desktop: nobody hears of it
    func release(_ whole: String, meanwhile: () -> Void = {}) -> Live.Outcome {
        var outcome: Live.Outcome?
        now += 0.5
        finish { await self.live.land() }
        meanwhile()
        finish { outcome = await self.live.settle(whole) }
        return outcome!
    }
    private func finish(_ work: @escaping @MainActor () async -> Void) {
        var done = false
        Task { await work(); done = true }
        while !done { CFRunLoopRunInMode(.defaultMode, 0.0002, true) }
    }
}
@MainActor func goAround() {
    var terminal = Box(1, "> ", readable: false), mail = Box(2, "Cara Anna,"), search = Box(3)
    var desk = Desk(terminal)
    desk.say("Allora vorrei"); desk.say("Allora, vorrei che")
    precondition(terminal.added == "Allora, vorrei che")
    desk.click(search); desk.now += 1; desk.say("Allora, vorrei che tu")
    precondition(terminal.added.isEmpty && search.added.isEmpty)                                    // it follows the user, and leaves nothing on the way
    desk.click(mail); desk.say("Allora, vorrei che tu venissi")
    precondition(desk.release("Allora, vorrei che tu venissi. ") == .written)
    precondition(mail.added == " Allora, vorrei che tu venissi. " && terminal.added.isEmpty && search.added.isEmpty && desk.pasted.isEmpty)
    // Away to look at something and back; a click that moves the keyboard nowhere, such as one on a scroll bar.
    desk = Desk(terminal)
    desk.say("Uno due"); desk.shortcut(nil); desk.now += 1; desk.say("Uno due tre"); desk.click(terminal); desk.say("Uno due tre")
    precondition(terminal.added.isEmpty)                                                            // a moment, for the window to arrive
    desk.now += 1; desk.say("Uno due tre quattro")
    precondition(terminal.added == "Uno due tre quattro")
    desk.shortcut(terminal); precondition(terminal.added.isEmpty); desk.now += 1
    precondition(desk.release("Uno due tre quattro cinque. ") == .written && terminal.added == "Uno due tre quattro cinque. ")
    // What is written is there when its button is pressed: a message must not leave empty. What was sent is not sent again.
    mail = Box(2); desk = Desk(mail); desk.say("Ci vediamo"); desk.press { precondition(mail.text == "Ci vediamo"); mail.head = [] }
    desk.now += 1; desk.say("Ci vediamo domani")
    precondition(desk.release("Ci vediamo domani. ") == .written && mail.text == "domani. ")
    // Also when the button takes the keyboard with it: at the release the words go on in that box. Not if the user has left it.
    for how in 0..<4 {
        mail = Box(2, "Ciao, "); desk = Desk(mail); desk.say("Ci vediamo"); desk.nowhere { if how == 0 { mail.head = [] } }
        desk.now += 1; desk.say("Ci vediamo domani")
        if how == 2 { desk.live.drop(erase: true); precondition(mail.text == "Ciao, "); continue }
        if how == 3 { mail.back = { false } }
        precondition(desk.release("Ci vediamo domani. ") == (how == 3 ? .history : .written) && desk.pasted == (how == 3 ? "Ci vediamo domani. " : ""))
        precondition(mail.text == ["domani. ", "Ciao, Ci vediamo domani. ", "", "Ciao, Ci vediamo"][how], mail.text)
    }
    // Nor is what was sent with a button written again where the user goes next. What was not, goes with them.
    for (sent, lost) in [(true, true), (true, false), (false, true)] {
        mail = Box(2); let next = Box(3); desk = Desk(mail); desk.say("Ci vediamo")
        let app = { if sent { mail.head = [] } }
        if lost { desk.nowhere(app) } else { desk.press(app) }
        desk.now += 1; if !lost { desk.say("Ci vediamo domani") }
        desk.click(next); desk.now += 1; desk.say("Ci vediamo domani")
        precondition(desk.release("Ci vediamo domani. ") == .written && next.text == (sent ? "domani. " : "Ci vediamo domani. ") && mail.text.isEmpty, "\(sent) \(lost): \(next.text)")
    }
    // Another conversation in the same box, chosen from a list: the words are taken back before, and written there.
    mail = Box(2); desk = Desk(mail); desk.say("Ci vediamo"); desk.click(nil); precondition(mail.text.isEmpty)
    desk.front = mail; desk.now += 1; desk.say("Ci vediamo domani")
    precondition(desk.release("Ci vediamo domani. ") == .written && mail.text == "Ci vediamo domani. ")
    // A page that would clear too late, a click that has waited enough, another desktop reached with a gesture: the first
    // words stay where they were, and the field of the release gets everything all the same.
    for how in 0..<3 {
        let first = Box(4, readable: false, clears: how != 0), last = Box(5)
        desk = Desk(first); desk.waits = how != 1
        desk.say("Uno due")
        if how == 2 { desk.swipe(last) } else { desk.click(last) }
        desk.say("Uno due tre")
        precondition(desk.release("Uno due tre. ") == .written && first.added == "Uno due" && last.added == "Uno due tre. ")
    }
    // Also when the gesture leads to another window of the same app, which does not say what is in it. What stands there is
    // the user's, whatever comes next: a correction, a key typed by hand, Escape.
    for how in 0..<4 {
        let first = Box(1, "$ ", readable: false), last = Box(1, "$ rm -rf build", window: 1, readable: false)
        desk = Desk(first); desk.say("Uno due tre"); desk.swipe(last)
        if how == 1 { desk.type("x") }
        if how == 2 { desk.swipe(nil); desk.type("\t"); desk.swipe(last) }
        if how == 3 { desk.live.drop(erase: true) } else { desk.say("Uno due tremila"); _ = desk.release("Uno due tremila. ") }
        precondition(first.added == "Uno due tre" && last.harmed.isEmpty && last.added == ["Uno due tremila. ", " Uno due tremila. ", "Uno due tremila. ", ""][how])
    }
    // What the user typed after is done: a prompt that was sent is not written again elsewhere, a form is filled box by box.
    let chat = Box(6, readable: false), name = Box(7), surname = Box(7)
    mail = Box(2, "Cara Anna,"); desk = Desk(chat)
    desk.say("Manda la mail"); desk.type("\n"); desk.say("Manda la mail poi scrivi"); desk.click(mail)
    precondition(desk.release("Manda la mail poi scrivi a Marco. ") == .written && chat.text == "Manda la mail\n" && mail.added == " poi scrivi a Marco. ")
    desk = Desk(name)
    desk.say("Mario"); desk.type("\t", to: surname); desk.say("Mario Rossi")
    precondition(desk.release("Mario Rossi") == .written && name.text == "Mario" && surname.text == "Rossi")
    // A click in the same field, which cannot say whether the cursor moved: the next words go on from there.
    desk = Desk(Box(8, readable: false)); desk.say("Uno due"); desk.click(desk.front); desk.now += 1; desk.say("Uno due tre")
    precondition(desk.release("Uno due tre. ") == .written && desk.front!.text == "Uno due tre. ")
    // Something selected while speaking, to copy it: not typed over, not deleted on the way out, and the words go on.
    for how in 0..<4 {
        let page = Box(2, "Ciao, ", "CODICE")
        desk = Desk(page); desk.say("Uno tutto"); desk.select { $0.select(6) }
        if how > 0 { desk.now += 1; desk.say("Uno tutti") }                                        // a correction meanwhile
        precondition(page.text == "Ciao, Uno tuttoCODICE" && page.chosen.count == 6)
        switch how {
        case 2: desk.shortcut(search); search = Box(3); desk.front = search; _ = desk.release("Uno tutti. ")
        case 3: desk.live.drop(erase: true)
        default: _ = desk.release("Uno tutti. ")
        }
        precondition(page.harmed.isEmpty && page.text == ["Ciao, Uno tutti. CODICE", "Ciao, Uno tutti. CODICE", "Ciao, Uno tuttoCODICE", "Ciao, CODICE"][how])
        precondition(how != 2 || search.text == "Uno tutti. ")
    }
    // An address bar selects what it adds to the words, and all it has when it is clicked: that may go.
    var bar = Box(9); desk = Desk(bar); desk.say("git"); bar.chosen = "hub.com".map { ($0, .ours) }; desk.say("gite in"); precondition(bar.text == "gite in")
    bar.chosen = " montagna".map { ($0, .ours) }; desk.click(mail); precondition(bar.text.isEmpty)
    bar = Box(9, "https://example.com"); desk = Desk(nil); desk.say("Uno"); desk.click(bar); bar.select(back: 19); desk.now += 1; desk.say("Uno due")
    precondition(bar.text == "https://example.com" && desk.release("Uno due. ") == .written && bar.text == "Uno due. ")
    // No field where the key is released: pasted, and said. The app that stops answering by itself is not a move: nothing twice.
    desk = Desk(Box(7)); desk.say("Uno due"); desk.click(nil)
    precondition(desk.release("Uno due. ") == .history && desk.pasted == "Uno due. ")
    desk = Desk(Box(7)); desk.say("Uno due"); let first = desk.front!; desk.front = nil
    precondition(desk.release("Uno due. ") == .written && desk.release("Uno due tre. ") == .history && desk.pasted.isEmpty && first.text == "Uno due")
    // The field of the release is the one, whatever the user does while the last reading is on its way.
    let there = Box(2), later = Box(3); desk = Desk(Box(1)); desk.say("Uno due"); desk.click(there)
    precondition(desk.release("Uno due tre. ") { precondition(there.text == "Uno due"); desk.live.leave(); desk.front = later } == .history)
    precondition(there.text == "Uno due" && later.text.isEmpty && desk.pasted.isEmpty)
    // Also when the cursor had just been moved there, a button pressed or a prompt sent.
    for how in 0..<3 {
        let first = Box(2, "Nota: ", " fine"), next = Box(3)
        desk = Desk(first); desk.say("Ci vediamo")
        if how == 0 { desk.select { $0.select(5); $0.deselected() } } else if how == 1 { desk.press() } else { desk.type("\n") }
        desk.now += 1; desk.say("Ci vediamo")
        precondition(desk.release("Ci vediamo domani. ") { desk.live.leave(); desk.front = next } == .history && next.text.isEmpty && first.added == "Ci vediamo", "\(how)")
    }
    // And when the key is up so soon that nothing had been heard since the last step.
    for how in 0..<2 {
        let last = Box(3), next = Box(5)
        desk = Desk(Box(2, "Nota: ", " fine")); desk.say("Ci vediamo")
        if how == 0 { desk.select { $0.select(5); $0.deselected() }; desk.shortcut(last) } else { desk.swipe(last) }
        precondition(desk.release("Ci vediamo. ") { precondition(last.text == "Ci vediamo"); desk.live.leave(); desk.front = next } == .written && next.text.isEmpty)
    }
    // A page that cannot be read does not say what is selected: after a click there the words wait for the release.
    let page = Box(4, "Ciao, ", "CODICE", readable: false, clears: false)
    desk = Desk(page); desk.say("Uno"); desk.select { $0.select(6) }; desk.now += 1; desk.say("Uno due")
    precondition(page.text == "Ciao, UnoCODICE" && page.harmed.isEmpty)
    desk.select { $0.deselected() }
    precondition(desk.release("Uno due. ") == .written && page.text == "Ciao, UnoCODICE due. ")
    // Unless a key is typed there, as after every message of a chat. One typed elsewhere says nothing of that page.
    for here in [true, false] {
        let page = Box(4, "", "CODICE", readable: false, clears: false)
        desk = Desk(page); desk.say("Uno"); desk.select { $0.select(6) }
        if here { desk.select { $0.deselected() } } else { desk.swipe(mail) }
        desk.type("\n"); desk.swipe(page); desk.now += 1; desk.say("Uno due")
        precondition(page.text == (here ? "UnoCODICE\ndue" : "UnoCODICE"))
    }
    // Escape elsewhere, or here.
    for here in [false, true] {
        let box = Box(7); desk = Desk(box); desk.say("Uno due"); if !here { desk.click(search) }; desk.live.drop(erase: true)
        precondition(box.text.isEmpty && search.harmed.isEmpty)
    }
    // A long text goes in by pieces, whole.
    let long2 = (0..<400).map { "parola\($0)" }.joined(separator: " ") + ". "
    terminal = Box(1, readable: false); desk = Desk(terminal)
    precondition(desk.release(long2) == .written && terminal.text == long2)

    // And at random: whatever the user does with clicks and shortcuts, the text ends whole, once, in the field of the release.
    var seed: UInt64 = 20261222
    func random(_ limit: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % limit }
    func desks() -> [Box] {
        [Box(1, "> ", readable: false), Box(1, "$ ", window: 1, readable: false), Box(2, "Ciao", "\nSaluti"), Box(3), Box(3, "Nota:\n", "coda")]
    }
    for _ in 0..<400 {
        let boxes = desks()
        var spoken = [String]()
        desk = Desk(boxes[random(5)])
        for step in 0..<random(30) {
            let next = random(5) == 0 ? nil : boxes[random(5)]
            switch random(7) {
            case 6: desk.nowhere()
            // A click inside a field that cannot be read may have moved the cursor: what is written there stays (above).
            case 0: if next == nil || next !== desk.front || next!.readable { desk.click(next) }
            case 1: desk.shortcut(next)
            case 2: if !spoken.isEmpty { spoken[spoken.count - 1] += "x" }; desk.say(spoken.joined(separator: " "))    // corrected
            default: spoken.append("p\(step)"); desk.say(spoken.joined(separator: " "))
            }
            if random(3) == 0 { desk.now += 1 }
        }
        let whole = spoken.isEmpty ? "" : spoken.joined(separator: " ") + ". "
        _ = desk.release(whole)
        let here = desk.front
        let elsewhere = boxes.filter { $0 !== here }.map(\.added).joined()
        let mine = (here?.added ?? "") + desk.pasted
        precondition(mine == whole || mine == " " + whole, "«\(mine)» instead of «\(whole)»")
        precondition(elsewhere.isEmpty && boxes.allSatisfy(\.harmed.isEmpty), "left behind: «\(elsewhere)»")
    }
    // Wilder: gestures, keys typed by hand, selections, clicks that did not wait. Nothing of the user's is ever lost but
    // what was selected at the release; no word is lost; where the key is released there is every word once, save those
    // the user typed something after.
    var most = 0
    for run in 0..<3000 {
        let boxes = desks() + [Box(4, "Web: ", "coda", readable: false, clears: false)]
        var said = 0, fixes = 0, story = [String]()
        var whole: String { (0..<said).map { "p\($0)" }.joined(separator: " ") + String(repeating: "x", count: said == 0 ? 0 : fixes) }
        desk = Desk(boxes[random(6)])
        for _ in 0..<random(24) {
            let next = random(5) == 0 ? nil : boxes[random(6)], what = random(13)
            switch what {
            case 12: desk.nowhere()
            case 0: desk.waits = random(4) > 0; desk.click(next); desk.waits = true
            case 1: desk.shortcut(next)
            case 2: desk.swipe(next)
            case 3: if desk.front != nil { desk.type(["K", " ", "\n"][random(3)]) }
            case 4: if desk.front?.readable == true || desk.front?.clears == false { let n = 1 + random(6); desk.select { n % 2 == 0 || !$0.readable ? $0.select(n) : $0.select(back: n) } }
            case 5: desk.select { $0.deselected() }
            case 6: fixes += 1; desk.say(whole)
            default: said += 1; fixes = 0; desk.say(whole)
            }
            if random(3) == 0 { desk.now += 1 }
            story.append("\(what) \(boxes.firstIndex { $0 === desk.front }.map(String.init) ?? "-") \(boxes.map(\.text))")
        }
        let there = (desk.front ?? desk.near)?.chosen ?? [], chosen = String(there.filter { $0.whose != .ours }.map(\.c)), cut = there.contains { $0.whose == .ours }
        let outcome = desk.release(said == 0 ? "" : whole + ". "), here = desk.front
        story.append("\(outcome) \(boxes.map(\.text)) \(desk.pasted)")
        func hold(_ it: Bool, _ what: String) { precondition(it, "\(what), run \(run):\n" + story.joined(separator: "\n")) }
        for box in boxes { hold(box.harmed.isEmpty || box === here && box.harmed == chosen, "the user's text is gone") }
        if here == nil && desk.pasted.isEmpty {     // a gesture away from every field: the words are where they were, or the capsule says where
            hold(outcome == .history || (0..<said).allSatisfy { word in boxes.contains { $0.words.contains(word) } }, "lost")
            continue
        }
        if cut { continue }                         // words said before, and selected: the last ones may have taken their place
        let mine = here?.words ?? Box.words(desk.pasted)
        hold(Set(mine).count == mine.count, "twice")
        for word in 0..<said where !mine.contains(word) { hold(boxes.contains { $0.closed(word) }, "p\(word) is missing") }
        most = max(most, mine.count)
    }
    precondition(most > 8)
}
MainActor.assumeIsolated { goAround() }
// The key that is down is not part of a click, and the shortcuts that lead elsewhere are known.
let press = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left)!
press.flags = CGEventFlags(rawValue: 0x40001 | CGEventFlags.maskShift.rawValue)
Passage.free(.leftMouseDown, press, of: KeyHold("leftControl")!.flags)
precondition(!press.flags.contains(.maskControl) && press.flags.contains(.maskShift))
func freed(_ key: Int, _ flags: CGEventFlags, _ held: String) -> CGEventFlags {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: true)!
    event.flags = flags.union(CGEventFlags(rawValue: KeyHold(held)!.flags))
    Passage.free(.keyDown, event, of: KeyHold(held)!.flags)
    return event.flags.intersection([.maskControl, .maskCommand])
}
// Command-Tab, Command-V and Return are themselves with Control down; Control-C and Control-Tab too, as Control's.
precondition(freed(48, .maskCommand, "leftControl") == .maskCommand && freed(9, .maskCommand, "leftControl") == .maskCommand && freed(36, [], "leftControl") == [])
precondition(freed(8, [], "leftControl") == .maskControl && freed(48, [], "leftControl") == .maskControl && freed(48, [], "leftCommand") == .maskCommand)
for (key, flags) in [(48, CGEventFlags.maskCommand), (48, .maskControl), (123, .maskControl), (18, .maskCommand), (30, [.maskCommand, .maskShift]),
                     (124, [.maskCommand, .maskAlternate]), (37, .maskCommand)] { precondition(Passage.leads(key, flags), "\(key)") }
// The cursor, Control-C, copy, paste, save, and Shift-Command-D, which sends a mail.
for (key, flags) in [(48, CGEventFlags()), (123, []), (124, .maskCommand), (8, .maskControl), (8, .maskCommand), (9, .maskCommand), (1, .maskCommand),
                     (2, [.maskCommand, .maskShift]), (36, .maskCommand)] { precondition(!Passage.leads(key, flags), "\(key)") }
precondition(Live.Act(36, .maskControl) == .blank && Live.Act(36, .maskCommand) == .blank && Live.Act(48, []) == .blank && Live.Act(0, []) == .letter)
precondition(Live.Act(8, .maskControl) == .click && Live.Act(123, []) == .click && Live.Act(48, .maskControl) == .click)
let turn = Passage.Turn()
precondition(turn.take() && !turn.take())
print("OK: dictation follows the user through clicks, shortcuts and pages, and leaves nothing behind")

// What Claude is doing, on the capsule and in the menu.
precondition(Session(nil) == Session() && Session(["in_attesa": 0]).caption == nil)                     // a server from before
var told = Session(["stato": "lavora", "sessione": "Un lavoro", "frase": "apri  la\nmail", "da": 40, "sessioni": [["pid": 7, "nome": "Altra"], ["nome": "?"]]])
precondition(told.caption == "Claude lavora" && told.detail == "Lavora da 40 s: «apri la mail»" && told.others == [.init(pid: 7, name: "Altra")])
told.seconds = 2; told.phrase = ""
precondition(told.detail == "Lavora")
precondition(Session(["stato": "ascolta", "da": 90]).caption == nil && Session(["stato": "muta"]).caption == "Claude non ascolta")
precondition(Session(["stato": "ascolta", "segue": true]).caption == "Ti seguo")
precondition(Session.time(89) == "89 s" && Session.time(100) == "2 min" && Session.short("una frase molto lunga", 10) == "una frase…")
print("OK: what Claude is doing, and where the voice can go")

// A phone's call. Requests: one reading only, or none.
func head(_ lines: String...) -> PhoneRequest? { PhoneRequest(Data(lines.joined(separator: "\r\n").utf8)) }
let page = head("GET /?x=1 HTTP/1.1", "Host: mac.example.ts.net:18772", "Cookie:  a=1; __Host-voce=abc ", "X: 1", "X: 2")!
precondition(page.method == "GET" && page.path == "/" && page.headers["cookie"] == "a=1; __Host-voce=abc")
for bad in ["GET / HTTP/1.0", "PUT / HTTP/1.1", "GET http://a/ HTTP/1.1", "GET /  HTTP/1.1", "GET /", ""] { precondition(head(bad) == nil) }
for twice in ["Host", "Origin", "Cookie", "Content-Length", "Tailscale-User-Login"] {
    precondition(head("GET / HTTP/1.1", twice + ": 1", twice.lowercased() + ": 2") == nil)
}
precondition(head("GET / HTTP/1.1", "Host : a") == nil && head("GET / HTTP/1.1", ": a") == nil && head("GET / HTTP/1.1", "no colon") == nil)
precondition(head("GET / HTTP/1.1", "A: b\nHost: c") == nil)
// The gate: nothing configured lets nobody in; then account, address, page and secret, each on its own.
precondition(!PhoneGate().expected(head("GET / HTTP/1.1", "Host: ", "Tailscale-User-Login: ")!))
let gate = PhoneGate(origin: "https://mac.example.ts.net:18772", login: "owner@example.com", phones: [PhoneGate.digest("abc")])
precondition(!gate.expected(page) && gate.paired(page) && !gate.samePage(page))
let visit = head("GET / HTTP/1.1", "Host: mac.example.ts.net:18772", "Tailscale-User-Login: owner@example.com", "Origin: https://mac.example.ts.net:18772")!
precondition(gate.expected(visit) && gate.samePage(visit) && !gate.paired(visit))
precondition(!gate.paired(head("GET / HTTP/1.1", "Cookie: __Host-voce=abcd; x__Host-voce=abc")!))
precondition(PhoneGate.secret().count == 64 && PhoneGate.secret(bytes: 16).count == 32 && PhoneGate.secret() != PhoneGate.secret())
print("OK: phone requests and gate")

// Tailscale: the page's address and its owner, or the reason why not.
func tailnet(_ state: String, _ domains: String) -> Data {
    Data("{\"BackendState\":\"\(state)\",\"CertDomains\":\(domains),\"Self\":{\"DNSName\":\"mac.example.ts.net.\",\"UserID\":7},\"User\":{\"7\":{\"LoginName\":\"owner@example.com\"},\"8\":{\"LoginName\":\"guest@example.com\"}}}".utf8)
}
precondition(try! Tailnet.parse(tailnet("Running", "[\"mac.example.ts.net\"]")) == Tailnet.Me(origin: "https://mac.example.ts.net:18772", login: "owner@example.com"))
for (state, domains, why) in [("Stopped", "[\"a\"]", Tailnet.Problem.off), ("Running", "null", .noHTTPS)] {
    do { _ = try Tailnet.parse(tailnet(state, domains)); preconditionFailure() } catch { precondition(error as? Tailnet.Problem == why) }
}
let serving = "{\"TCP\":{},\"Foreground\":{\"ab12\":{\"Web\":{\"mac.example.ts.net:18772\":{\"Handlers\":{\"/\":{\"Proxy\":\"http://127.0.0.1:18772\"}}}}}}}"
precondition(Tailnet.served(Data(serving.utf8)) && !Tailnet.served(Data(serving.replacingOccurrences(of: "/127.0.0.1:18772", with: "/127.0.0.1:9000").utf8)))
precondition(!Tailnet.served(Data("{}".utf8)) && !Tailnet.served(Data()))
precondition(Phone.numbers(["eco": [-61, -40], "hz": 48000, "stato": "a\nb", "kb": "x"]) == "echo=-61/-40 quiet=- lost=- hz=48000 frames=- kb=- behind=- visible=-")
// The way in ends with the app that holds it, and says so if it ends by itself.
func way(_ command: String...) -> (task: Process, hold: Pipe) {
    let task = Process(), hold = Pipe()
    task.executableURL = URL(fileURLWithPath: "/bin/sh")
    task.arguments = ["-c", Tailnet.hold, "voce"] + command
    task.standardInput = hold
    task.standardError = FileHandle.nullDevice
    try! task.run()
    return (task, hold)
}
func ends(_ task: Process, within seconds: Double) -> Bool {
    let limit = Date().addingTimeInterval(seconds)
    while task.isRunning && Date() < limit { usleep(10_000) }
    return !task.isRunning
}
let held = way("/bin/sleep", "4242.5"), brief = way("/bin/sleep", "0.1")
precondition(ends(brief.task, within: 2) && held.task.isRunning)
try! held.hold.fileHandleForWriting.close()
precondition(ends(held.task, within: 2))
let left = Process(), found = Pipe()
left.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
left.arguments = ["-f", "sleep 4242.5"]
left.standardOutput = found
try! left.run()
left.waitUntilExit()
precondition(left.terminationStatus == 1)
// The port: when it is lost, the app hears at once, to close the way that leads there; and it can be taken back.
let door = PhoneServer()
var lost = 0
func holds(_ server: PhoneServer) -> Bool {
    let done = DispatchSemaphore(value: 0)
    var ours = false
    server.start(port: 18892) { ours = $0; done.signal() }
    precondition(done.wait(timeout: .now() + 6) == .success)
    return ours
}
door.onLost = { lost += 1 }
precondition(holds(door) && holds(door) && lost == 0)
door.queue.sync { door.changed(.failed(.posix(.ENETDOWN)), 18892) }
precondition(lost == 1 && holds(door) && lost == 1)
door.stop()
let heir = PhoneServer()
precondition(holds(heir))
heir.stop()
print("OK: Tailscale state, the way in ends with Voce or without its port, nothing but numbers in the log")

// The line: a fast one earns bigger frames, a slow one fewer; nothing goes out while too much is on its way.
var fast = PhoneLine(), slow = PhoneLine()
var now = 0.0
for n in UInt32(1)...300 { fast.sent(n, 60000, at: now); fast.received(n, at: now + 0.02); now += 0.033 }
precondition(fast.speed > 2_000_000 && fast.bitrate == 10_000_000 && fast.free && fast.inFlight == 0)
now = 0
for n in UInt32(1)...100 {
    var burst = 0
    while slow.free { burst += 1; slow.sent(n * 100 + UInt32(burst), 12000, at: now) }
    for k in 1...burst { now += 0.12; slow.received(n * 100 + UInt32(k), at: now) }          // 100 kB a second
}
precondition((80_000...125_000).contains(slow.speed) && slow.bitrate < 800_000 && slow.allowance < 80_000)
slow.sent(1, 200_000, at: now)
precondition(!slow.free)
slow.received(99, at: now)          // a number never sent changes nothing
precondition(!slow.free)
if #available(macOS 13.0, *) {
    precondition(PhoneScreen.fit((3024, 1964), 804) == (1280, 830) && PhoneScreen.fit((3024, 1964), 1700) == (1920, 1246))
    precondition(PhoneScreen.fit((3024, 1964), 8000) == (3024, 1964) && PhoneScreen.fit((1440, 900), 2000) == (1440, 900))
}
print("OK: picture size and flow on fast and slow lines")

// Sound from the phone: what a muted packet means, where a reply goes on, what is not a person.
MainActor.assumeIsolated {
    precondition(PhoneAudio.samples(Data([1, 0, 0, 0, 0x00, 0x40, 0x00, 0xC0])) == [0.5, -0.5])
    precondition(PhoneAudio.samples(Data([1, 0, 0, 0])).count == 640)
    precondition(PhoneAudio.samples(Data([1, 0, 0, 0, 0, 0, 1, 0])).allSatisfy { $0 > 0 })     // a quiet room, not a dead microphone
    let reply = "Prima frase, detta tutta. Seconda frase: ancora in corso, con 2,5 milioni. Terza."
    precondition(PhoneAudio.rest(of: reply, after: 0.5) == reply)
    precondition(PhoneAudio.rest(of: reply, after: 3.5) == "Seconda frase: ancora in corso, con 2,5 milioni. Terza.")
    precondition(PhoneAudio.rest(of: reply, after: 5.9) == "con 2,5 milioni. Terza.")
    precondition(PhoneAudio.rest(of: reply, after: 60) == "con 2,5 milioni. Terza." && PhoneAudio.rest(of: "Sì.", after: 9) == "Sì.")
    let phone = PhoneAudio(), loud = [Float](repeating: 0.05, count: 8000), faint = [Float](repeating: 0.004, count: 8000)
    precondition(phone.accepts("Sì.", faint, over: true) && phone.accepts("Apri le note", faint, over: false))
    precondition(!phone.accepts("Yeah.", loud, over: true) && !phone.accepts("Mm-hmm.", faint, over: false) && phone.accepts("Yeah.", loud, over: false))
    // A reply in one piece, as a WAV file: a tenth of a second at 48 kHz becomes a tenth of a second at 24.
    var wav = Data("RIFF".utf8) + Data([0xA4, 0x25, 0, 0]) + Data("WAVEfmt ".utf8) + Data([16, 0, 0, 0, 1, 0, 1, 0, 0x80, 0xBB, 0, 0, 0, 0x77, 1, 0, 2, 0, 16, 0])
    wav += Data("data".utf8) + Data([0x80, 0x25, 0, 0]) + Data((0..<4800).flatMap { i -> [UInt8] in let v = Int16(8000 * sin(Double(i) / 20)); return [UInt8(truncatingIfNeeded: v), UInt8(truncatingIfNeeded: v >> 8)] })
    precondition(abs(try! PhoneAudio.pcm(wav, "audio/wav").count - 4800) < 200)
}
// The lock screen, a made-up one: every key only while its field is there, nothing once the Mac is open, nothing if it is not locked.
MainActor.assumeIsolated {
    // What was typed, and the outcome. `at`: the state before each look, by how many keys have been pressed.
    var deleted = 0
    func trial(_ password: String, allowed: Bool = true, _ at: @escaping (Int, Double) -> LockScreen.Now) -> (keys: [String], outcome: LockScreen.Outcome) {
        var keys = [String](), clock = 0.0, outcome: LockScreen.Outcome?
        deleted = 0
        let hands = LockScreen.Hands(allowed: { allowed }, now: { at(keys.count, clock) },
                                     press: { key, units in
                                         if key == 51 { deleted += 1; if at(keys.count, clock).field { return } }        // emptying the field
                                         keys.append(units.isEmpty ? "<\(key)>" : String(decoding: units, as: UTF16.self))
                                     },
                                     wake: {}, pause: { clock += $0 })
        Task { outcome = await LockScreen.open(with: Data(password.utf8), hands) }
        while outcome == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return (keys, outcome!)
    }
    let shut = LockScreen.Now(locked: true, field: true), clockOnly = LockScreen.Now(locked: true, field: false), open = LockScreen.Now()
    var t = trial("Perché 1😀") { keys, _ in keys < 10 ? shut : open }
    precondition(t.outcome == .open && t.keys == ["P", "e", "r", "c", "h", "é", " ", "1", "😀", "<36>"] && deleted == 32, "\(t) \(deleted)")
    t = trial("ab") { _, _ in shut }
    precondition(t.outcome == .refused && t.keys == ["a", "b", "<36>"], "\(t)")
    t = trial("ab") { _, _ in open }
    precondition(t.outcome == .absent && t.keys.isEmpty && deleted == 0, "\(t)")
    t = trial("ab") { keys, _ in keys == 0 ? clockOnly : keys < 4 ? shut : open }                 // the field shows at the first key
    precondition(t.outcome == .open && t.keys == ["<51>", "a", "b", "<36>"], "\(t)")
    t = trial("ab") { _, _ in clockOnly }
    precondition(t.outcome == .absent && t.keys == ["<51>"], "\(t)")
    t = trial("abcd") { keys, _ in keys < 2 ? shut : open }                                       // opened by hand meanwhile
    precondition(t.outcome == .absent && t.keys == ["a", "b"], "\(t)")
    t = trial("ab") { keys, _ in keys < 2 ? shut : clockOnly }                                    // no Return without the field
    precondition(t.outcome == .absent && t.keys == ["a", "b"], "\(t)")
    t = trial("a\nb") { _, _ in shut }
    precondition(t.outcome == .absent && t.keys.isEmpty, "\(t)")
    t = trial("ab", allowed: false) { _, _ in shut }
    precondition(t.outcome == .forbidden && t.keys.isEmpty, "\(t)")
}
print("OK: the lock screen gets the password only in its own field")
// Used from away through Sill, the Mac is locked behind it: half a minute later, once, never in a call.
do {
    var departure = Departure()
    let start = Date()
    func due(_ second: Double, watched: Bool = false, locked: Bool = false, calling: Bool = false) -> Bool {
        departure.due(watched: watched, locked: locked, calling: calling, now: start + second)
    }
    precondition(!due(0) && !due(100))                                                                   // nobody has been there
    precondition(!due(101, watched: true) && !due(120) && !due(125, watched: true) && !due(154))         // it dropped and came back
    precondition(due(156) && !due(200))
    precondition(!due(300, watched: true, calling: true) && !due(900, calling: true) && due(901))        // left for the call, then hung up
    precondition(!due(1000, watched: true) && !due(1010, locked: true) && !due(1100))                    // locked already: whoever opens it is someone else
    precondition(!due(1200, watched: true, locked: true) && !due(1201, watched: true) && due(1240))      // opened from Sill
}
print("OK: a Mac used from away is locked behind whoever leaves it, never in a call")
// The app on the phone gets a new permit once a day, when it can; the user hears of it only when there is something to do.
var renewal = Renewal()
let noon = Date(timeIntervalSince1970: 1_800_000_000), hour = 3600.0, sevenDays = noon + 7 * 24 * hour
precondition(!renewal.due(until: nil, free: true, now: noon) && !renewal.due(until: sevenDays, free: true, now: noon + 23 * hour))
precondition(!renewal.due(until: sevenDays, free: false, now: noon + 25 * hour) && renewal.due(until: sevenDays, free: true, now: noon + 25 * hour))
precondition(renewal.ended(.away, until: sevenDays, now: noon + 25 * hour) == nil)
precondition(!renewal.due(until: sevenDays, free: true, now: noon + 25 * hour + 599) && renewal.due(until: sevenDays, free: true, now: noon + 25 * hour + 601))
precondition(renewal.ended(.failed, until: sevenDays, now: noon + 26 * hour) == nil && !renewal.due(until: sevenDays, free: true, now: noon + 27 * hour))
precondition(renewal.due(until: sevenDays, free: true, now: noon + 33 * hour))
precondition(renewal.ended(.away, until: sevenDays, now: noon + 130 * hour)!.contains("Wi-Fi") && renewal.ended(.away, until: sevenDays, now: noon + 131 * hour) == nil)
precondition(renewal.ended(.away, until: sevenDays, now: noon + 170 * hour)!.contains("è scaduta") && !renewal.due(until: sevenDays, free: true, now: noon + 40 * 24 * hour))
var signedOut = Renewal()
precondition(signedOut.ended(.account, until: sevenDays, now: noon)!.contains("Xcode") && signedOut.ended(.done, until: sevenDays, now: noon + 48 * hour) == nil)
// Apple may give the same permit again; and a try asked for by hand counts as one.
var again = Renewal()
let late = noon + 2 * 24 * hour
precondition(again.due(until: sevenDays, free: true, now: late) && again.ended(.done, until: sevenDays, now: late) == nil)
precondition(!again.due(until: sevenDays, free: true, now: late + hour) && again.due(until: sevenDays, free: true, now: late + 7 * hour))
precondition(again.ended(.busy, until: sevenDays, now: noon + 6 * 24 * hour) == nil && again.due(until: sevenDays, free: true, now: noon + 6 * 24 * hour))
again = Renewal()
again.began(now: late + 20 * hour)
precondition(again.ended(.failed, until: sevenDays, now: late + 20 * hour) == nil && !again.due(until: sevenDays, free: true, now: late + 21 * hour))
print("OK: the permit of the app on the phone, every day and quietly")
// Steady noise from the first moment: without the floor a phrase starts and never ends.
func phrases(_ floor: Bool) -> (Int, Bool) {
    var ears = Detector(), under = Floor(), ended = 0
    for i in 0..<500 {
        let level: Float = (250..<300).contains(i) ? 0.1 : 0.01                 // a second of speech after five of noise
        let frame = (0..<320).map { $0 % 2 == 0 ? level : -level }
        under.hear(frame[...])
        for event in ears.push(frame, output: false, floor: floor ? under.bar : 0) { if case .end = event { ended += 1 } }
    }
    return (ended, ears.speaking)
}
precondition(phrases(false) == (0, true) && phrases(true) == (1, false))
print("OK: phone speech, resumed replies, phantom words, steady noise")

// The capsule is on the screen only while something is going on. Far from the screen here: nobody sees it.
_ = NSApplication.shared
let capsule = Capsule()
capsule.setFrameOrigin(NSPoint(x: -9000, y: -9000))
func wait(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
capsule.update("Tieni ⌃ per dettare", activity: "off", wantsMic: false, level: 0)
precondition(!capsule.isVisible)
capsule.dictates = true; capsule.resting = false                               // the key goes down
capsule.words("Ci vediamo giovedì")
precondition(capsule.isVisible && capsule.text.stringValue == "Ci vediamo giovedì")
capsule.dictates = false; capsule.resting = true                               // and up: gone at once, and late words do not bring it back
precondition(!capsule.isVisible)
capsule.words("Ci vediamo giovedì alle dieci")
capsule.update("Trascrivo…", activity: "ready", wantsMic: false, level: 0, dictating: true)
precondition(!capsule.isVisible)
capsule.caption("Testo negli appunti", final: true, accent: true, seconds: 0.1) // what has to be read has its moment, then goes by itself
capsule.dictates = false; capsule.resting = true
precondition(capsule.isVisible && capsule.text.stringValue == "Testo negli appunti")
wait(0.2)
precondition(!capsule.isVisible)
capsule.caption("Testo negli appunti", final: true, seconds: 60)
capsule.dictates = true; capsule.resting = false                               // the next dictation does not find the old message
precondition(capsule.text.stringValue == "Trascrivo…")
capsule.banned = true
precondition(!capsule.isVisible)
capsule.words("Ci vediamo"); capsule.resting = true; capsule.resting = false
precondition(!capsule.isVisible)
capsule.banned = false
precondition(capsule.isVisible)
print("OK: the capsule comes with a dictation and goes with the key")
