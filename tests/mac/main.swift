import Foundation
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
// Letters go only where text is written.
precondition(LiveText.editable(role: "AXTextArea", subrole: "", writable: false, ancestor: false))        // Terminal, too
precondition(LiveText.editable(role: "AXGroup", subrole: "", writable: false, ancestor: true))            // a rich web editor
precondition(!LiveText.editable(role: "AXGroup", subrole: "", writable: false, ancestor: false))          // a page: letters are shortcuts
precondition(!LiveText.editable(role: "AXTextField", subrole: "AXSecureTextField", writable: true, ancestor: false))
print("OK: live dictation: corrections, cursor moved, field that corrects itself, no typing outside a text field")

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
