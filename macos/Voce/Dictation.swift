import AVFoundation
import Carbon.HIToolbox
import Cocoa

// Keyboard and mouse-button events, heard without taking them from anyone: a listen-only tap.
// macOS allows it to an app trusted for Accessibility, the same permission that lets Voce paste.
final class Keys {
    var onModifier: ((UInt16, UInt64) -> Void)?
    var onKey: ((UInt16, CGEventFlags) -> Void)?
    var onMouse: (() -> Void)?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    var running: Bool { tap != nil }

    func start() -> Bool {
        if tap != nil { return true }
        let kinds: [CGEventType] = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = kinds.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                           eventsOfInterest: mask, callback: { _, type, event, user in
            if let user { Unmanaged<Keys>.fromOpaque(user).takeUnretainedValue().receive(type, event) }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        let loop = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), loop, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        source = loop
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .flagsChanged:
            onModifier?(UInt16(event.getIntegerValueField(.keyboardEventKeycode)), event.flags.rawValue)
        case .keyDown:
            // The paste Voce posts itself is not the user pressing a key.
            if event.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) {
                onKey?(UInt16(event.getIntegerValueField(.keyboardEventKeycode)), event.flags)
            }
        default:
            onMouse?()
        }
    }
}

// The microphone from a key press to its release, as 16 kHz mono. No echo cancellation and no player:
// nothing is speaking while the user dictates. The engine and its tap are kept between dictations, stopped:
// the microphone is closed, and the next press only has to start it (first audio 0.13 s after the press
// instead of 0.17 s; the rest is the time the hardware takes to open).
final class Recorder {
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private let lock = NSLock()
    private var samples = [Float]()
    private var peak: Float = 0
    private var on = false
    private var turn = 0                // which dictation, and which change of its microphone
    private var changes = 0, changed = 0.0
    var onLost: (() -> Void)?

    private func build() throws -> AVAudioEngine {
        let made = AVAudioEngine()
        let input = made.inputNode
        guard let converter = InputConverter(input.outputFormat(forBus: 0)) else { throw Audio.AudioError.noInput }
        // No fixed format: the converter follows the buffers when the device changes.
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            let chunk = converter.convert(buffer)
            guard let self, !chunk.isEmpty else { return }
            let rms = sqrt(chunk.reduce(Float.zero) { $0 + $1 * $1 } / Float(chunk.count))
            self.lock.lock()
            self.samples.append(contentsOf: chunk)
            self.peak = rms
            self.lock.unlock()
        }
        made.prepare()
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: made,
                                                          queue: .main) { [weak self] _ in self?.change() }
        engine = made
        return made
    }

    // Another microphone was plugged in or chosen, or a page changed how this one works: a fresh engine. A dictation goes
    // on with it, after what was already said. Right after a change there may be nothing to open yet: again in a moment.
    private func change() {
        discard()
        lock.lock(); peak = 0; lock.unlock()
        guard on else { return }
        let now = ProcessInfo.processInfo.systemUptime
        changes = now - changed > 2 ? 1 : changes + 1
        changed = now
        turn += 1
        guard changes <= 10 else { onLost?(); return }          // ten in a row: there is none
        if (try? build().start()) != nil { return }
        let mine = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in if let self, self.turn == mine { self.change() } }
    }

    private func discard() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    func start() throws {
        lock.lock(); samples.removeAll(keepingCapacity: true); peak = 0; lock.unlock()
        do { try (engine ?? build()).start() } catch {
            discard()
            try build().start()
        }
        on = true
        turn += 1
        changed = 0
    }

    var level: Double {
        lock.lock(); defer { lock.unlock() }
        return min(1, Double(peak) * 10)
    }

    func stop() -> [Float] {
        on = false
        engine?.stop()
        lock.lock(); defer { lock.unlock() }
        return samples
    }

    // What was heard from that sample on, while it is still recording.
    func samples(from start: Int) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        return start < samples.count ? Array(samples[start...]) : []
    }
}

// Text that cannot be typed (Live.swift) goes where the cursor is through the clipboard and Command-V: accepted
// everywhere. What was on the clipboard comes back once the front app has had time to paste.
enum Paste {
    static let restoreAfter: TimeInterval = 1.5   // browsers and Electron apps read the clipboard late

    // False when the text could only be left on the clipboard.
    static func insert(_ text: String) -> Bool {
        let board = NSPasteboard.general
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled() else {
            board.clearContents()
            board.setString(text, forType: .string)
            return false
        }
        let saved: [[(NSPasteboard.PasteboardType, Data)]] = (board.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        board.clearContents()
        board.setString(text, forType: .string)
        // Clipboard managers skip an entry marked as transient.
        board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let ours = board.changeCount
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let key = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: down)
            key?.flags = .maskCommand
            key?.post(tap: .cghidEventTap)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + restoreAfter) {
            // Someone copied something meanwhile: that is theirs now.
            guard board.changeCount == ours else { return }
            board.clearContents()
            let items: [NSPasteboardItem] = saved.map { entries in
                let item = NSPasteboardItem()
                for (type, data) in entries { item.setData(data, forType: type) }
                return item
            }
            if !items.isEmpty { board.writeObjects(items) }
        }
        return true
    }
}

// Hold the key and speak: the words are written where the cursor is while they are being said, and settled at the
// release. Transcription is local (Parakeet, the /detta address of the ears) and the text is neither logged nor sent
// to a Claude session.
@MainActor final class Dictation {
    static let trustNotice = "Dettatura: consenti Voce in Impostazioni › Privacy e sicurezza › Accessibilità"
    var allowed: () -> Bool = { true }
    var onState: ((String, Double) -> Void)?      // "recording", "latched", "transcribing", "off"
    static let longest: TimeInterval = 280        // the speech service takes five minutes at most
    private var started = Date.distantPast
    var onText: ((String) -> Void)?
    var onWords: ((String) -> Void)?              // what is being said, where it cannot be written until the release
    // Off: the text is pasted at the release, all together.
    var writesLive: () -> Bool = { true }
    private var live: Live?
    private var closing: Task<Void, Never>?       // the previous dictation, until its text is settled
    private var settling: [Live] = []
    var onNotice: ((String) -> Void)?
    var onKept: ((String) -> Void)?               // the end of the text is only in the list: said for a moment
    var onDoubleEscape: (() -> Void)?
    // While a conversation is on the same key is push to talk. It works even with dictation switched off.
    var conversing: () -> Bool = { false }
    var onTalk: ((KeyHold.Event, Bool) -> Void)?
    private var talk = KeyHold("leftControl")!
    private var hold: KeyHold?
    private var escape = DoubleEscape()
    private let keys = Keys()
    private let recorder = Recorder()
    private var recording = false
    private var passage: Passage?                 // there once it is sure that this is a dictation, or a phrase to say
    private var cue: DispatchWorkItem?
    private var meter: Timer?
    private var asked = false
    private var tappedWith: Bool?
    private var traced = ""
    private let network: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.connectionProxyDictionary = [:]
        c.timeoutIntervalForRequest = 60
        return URLSession(configuration: c)
    }()
    private let sound: NSSound? = {
        let s = NSSound(named: "Pop")
        s?.volume = 0.3
        return s
    }()
    // macOS hands out a listen-only tap even before the permission, and then sends it nothing: the tap alone
    // does not mean the key is heard.
    static var mayListen: Bool { AXIsProcessTrusted() }
    var ready: Bool { keys.running && Self.mayListen }
    var enabled: Bool { hold != nil }

    init() {
        keys.onModifier = { [weak self] code, flags in MainActor.assumeIsolated { self?.modifier(code, flags) } }
        keys.onKey = { [weak self] code, flags in MainActor.assumeIsolated { self?.key(code, flags) } }
        keys.onMouse = { [weak self] in MainActor.assumeIsolated { self?.other() } }
        recorder.onLost = { [weak self] in
            MainActor.assumeIsolated {
                self?.onNotice?("Microfono perso: scrivo quello che hai detto")
                self?.finish()
            }
        }
    }

    // "none" switches dictation off. Escape twice keeps working either way.
    func use(key name: String) {
        cancel()
        hold = KeyHold(name)
        talk = KeyHold(name) ?? KeyHold("leftControl")!
    }

    // Called at launch and on every check. Asks once for Accessibility, which covers both hearing the key and
    // pasting, and makes the tap again when the permission arrives: one made before it stays deaf.
    func listen() {
        letGo()
        let may = Self.mayListen
        if keys.running && tappedWith != may { keys.stop() }
        if !keys.running && keys.start() { tappedWith = may }
        let state = "keys tap=\(keys.running) accessibility=\(may)"
        if state != traced { traced = state; Trace.write(state) }
        // Accessibility alone is enough for the tap and for the paste. Asking for Input Monitoring as well put a
        // second question on screen at every launch, for a permission nothing here needs.
        guard !AXIsProcessTrusted(), !asked else { return }
        asked = true
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(prompt)
    }

    private func modifier(_ code: UInt16, _ flags: UInt64) {
        let now = ProcessInfo.processInfo.systemUptime
        goOn()
        defer { letGo() }
        guard talks else {
            talk.reset()
            handle(hold?.modifier(code, flags: flags, at: now, sure: passage != nil))
            return
        }
        hold?.reset()
        guard let event = talk.modifier(code, flags: flags, at: now, sure: passage != nil) else { return }
        if event == .latch { talk.reset() }      // here two taps are a choice, not a recording left open
        if event == .begin { DispatchQueue.main.asyncAfter(deadline: .now() + KeyHold.certain) { [weak self] in self?.goOn() } }
        onTalk?(event, event == .cancel && code == talk.code)
    }
    // A dictation already open is finished as a dictation, even if a conversation starts meanwhile.
    private var talks: Bool { conversing() && !recording }

    // Words were heard, dictation was left open or the key has been down for a second: this is no shortcut. From here on
    // the user can click, type and go to another window or page: nothing of it ends the dictation.
    private func goOn() {
        let talking = talks, key = talking ? talk : hold
        guard passage == nil, talking || recording else { return }
        guard hold?.latched == true || live?.shown.isEmpty == false
            || key?.held(at: ProcessInfo.processInfo.systemUptime) ?? 0 >= KeyHold.certain else { return }
        passage = Passage(without: key?.holding == true ? key?.flags ?? 0 : 0) { [weak self] way, go in
            self?.live?.leaving(way, go: go)
        }
        passage?.start()
    }
    // Clicks wait for Voce only while somebody is speaking.
    private func letGo() {
        guard !recording, !(talks && talk.holding) else { return }
        passage?.stop()
        if let summary = passage?.summary { Trace.write(summary) }
        passage = nil
    }

    private func other(escape: Bool = false, act: Live.Act = .click) {
        settling.forEach { $0.leave() }
        goOn()
        guard talks else {
            if hold?.other(escape: escape, sure: passage != nil) == .cancel { cancel(erase: escape) } else { live?.moved(act) }
            return
        }
        guard let event = talk.other(escape: escape, sure: passage != nil) else { return }
        letGo()
        onTalk?(event, false)
    }

    private func key(_ code: UInt16, _ flags: CGEventFlags) {
        let escapes = Int(code) == kVK_Escape
        other(escape: escapes, act: Live.Act(Int(code), flags))
        if escapes, escape.press(at: ProcessInfo.processInfo.systemUptime) { onDoubleEscape?() }
    }

    private func handle(_ event: KeyHold.Event?) {
        switch event {
        case .begin: begin()
        case .end: end()
        case .cancel: cancel()
        case .latch: onState?("latched", recorder.level)
        case .none: break
        }
    }

    // Recording and the capsule start with the press: nothing to wait for before speaking. Only the sound waits
    // a tenth of a second, so that a quick Control-C does not beep. Whether it was a dictation at all is decided
    // at the release (KeyHold): a tap or a shortcut cancels and the audio is thrown away.
    static let soundAfter: TimeInterval = 0.1
    private func begin() {
        guard allowed(), !recording, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
            }
            return
        }
        do { try recorder.start() } catch {
            onNotice?("Microfono non disponibile per la dettatura")
            return
        }
        recording = true
        started = Date()
        onState?("recording", 0)
        if writesLive() {
            Place.wake()
            live = Live(network: network, after: closing, audio: { [recorder] in recorder.samples(from: $0) },
                        words: { [weak self] in self?.onWords?($0) })
        }
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.recording else { return }
                self.goOn()
                self.onState?(self.hold?.latched == true ? "latched" : "recording", self.recorder.level)
                // Left open and forgotten: write what there is instead of recording for ever.
                if Date().timeIntervalSince(self.started) > Self.longest { self.finish() }
            }
        }
        meter = timer
        RunLoop.main.add(timer, forMode: .common)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.recording else { return }
            self.sound?.stop()
            self.sound?.play()
        }
        cue = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.soundAfter, execute: work)
    }

    // What is already written stays, unless Escape says to take it back.
    func cancel(erase: Bool = false) {
        cue?.cancel()
        meter?.invalidate()
        guard recording else { return }
        recording = false
        letGo()
        _ = recorder.stop()
        live?.drop(erase: erase)
        live = nil
        onState?("off", 0)
    }

    // Without waiting for the key: what has been said so far is written.
    func finish() {
        hold?.reset()
        end()
    }
    private func end() {
        cue?.cancel()
        meter?.invalidate()
        guard recording else { return }
        recording = false
        letGo()
        let samples = recorder.stop(), live = self.live ?? Live(network: network)
        self.live = nil
        guard samples.count >= 4800 else { live.drop(erase: true); onState?("off", 0); return }
        onState?("transcribing", 0)
        let released = Date(), previous = closing, typing = writesLive()
        if typing { settling.append(live) }
        closing = Task { @MainActor in
            await previous?.value
            defer {
                settling.removeAll { $0 === live }
                if !recording { onState?("off", 0) }
            }
            guard var text = await live.finish(samples) else {
                if !live.shown.isEmpty { onText?(live.shown) }      // what is in the field stays, and in the list too
                onNotice?("Dettatura: Parakeet non risponde")
                return
            }
            // The next sentence starts after a space, as when typing.
            if let last = text.last, last.isPunctuation { text += " " }
            let outcome: Live.Outcome = typing ? await live.settle(text) : text.isEmpty || Paste.insert(text) ? .written : .clipboard
            Trace.write(String(format: "dictation %.1f s settled in %.2f s ", Double(samples.count) / 16000,
                               Date().timeIntervalSince(released)) + live.summary)
            guard !text.isEmpty else { return }
            onText?(text)
            switch outcome {
            case .written: break
            case .clipboard: onNotice?(AXIsProcessTrusted() ? "Campo protetto: il testo è negli appunti" : Self.trustNotice)
            case .history: onKept?("Testo completo nel menu, in Appunti")
            }
        }
    }
}

// Parakeet without a Claude session: the app starts the ears itself, the same process voce_apri starts.
enum Ears {
    private static var tried = Date.distantPast
    // An app is not started from a shell: where the tools are has to be said.
    static var environment: [String: String] {
        ProcessInfo.processInfo.environment.merging(["PATH": NSHomeDirectory() + "/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"]) { $1 }
    }

    static func start() {
        guard Date().timeIntervalSince(tried) > 30,
              let root = Bundle.main.object(forInfoDictionaryKey: "SourceRoot") as? String else { return }
        tried = Date()
        let home = NSHomeDirectory()
        let folder = root + "/src/ears"
        guard FileManager.default.fileExists(atPath: folder + "/voce_stt.py"),
              let uv = [home + "/.local/bin/uv", "/opt/homebrew/bin/uv", "/usr/local/bin/uv"]
                  .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: uv)
        task.arguments = ["run", "--quiet", "--script", folder + "/voce_stt.py"]
        task.currentDirectoryURL = URL(fileURLWithPath: folder)
        task.environment = environment
        task.standardInput = FileHandle.nullDevice
        let log = root + "/data/voce_stt.log"
        try? FileManager.default.createDirectory(atPath: root + "/data", withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: log) { FileManager.default.createFile(atPath: log, contents: nil) }
        if let handle = FileHandle(forWritingAtPath: log) {
            handle.seekToEndOfFile()
            task.standardOutput = handle
            task.standardError = handle
        }
        do { try task.run(); Trace.write("ears started by the app") } catch { Trace.write("ears not started") }
    }
}
