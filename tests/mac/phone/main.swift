// A whole call without a phone, without Tailscale and without Claude: the real page, server, conversation and screen,
// with stand-ins for the voice server and the transcription (tests/phone-services.py). tests/phone-call.sh runs it.
//   phone-test chrome    the page is opened by a browser that plays a recording as its microphone
//   phone-test gate      only the server, for tests/phone-gate.js and for the iPhone app (VOCE_ORIGIN)
//   phone-test lock      only the lock screen, a made-up one, for the iPhone app; also guess, leave, hand
//   phone-test webkit    the page runs here, in the engine Safari uses, with WebKit's own mock microphone
import Cocoa
import WebKit

setvbuf(stdout, nil, _IOLBF, 0)
let began = Date()
// Voce listens on this port; the stand-ins are on the next ones, so that two calls can be tested at once.
let base = UInt16(ProcessInfo.processInfo.environment["VOCE_PORTS"] ?? "") ?? 18790
func say(_ words: String) { print(String(format: "%6.2f ", Date().timeIntervalSince(began)) + words) }

@MainActor final class Mac: NSObject, WKUIDelegate, WKNavigationDelegate {
    static let page = "http://127.0.0.1:\(base + 1)"
    let phone = Phone(defaults: UserDefaults(suiteName: "voce.phone-test")!, port: base, home: URL(string: "http://127.0.0.1:\(base + 3)/")!)
    var conversation: Conversation?
    var web: WKWebView?
    var window: NSWindow?
    var activity = ""
    var stuck = false
    // Never the real lock screen: this one opens with "giusta è".
    let lock = CommandLine.arguments.last.flatMap { ["lock", "guess", "leave", "hand"].contains($0) ? $0 : nil }
    lazy var shut = lock != nil
    var tried = 0, again = false, calls = 0
    // Opened by the phone, it is locked again: also when the call ends before it opens, not when it is somebody else's turn.
    var right: Bool { tried == ["lock": 2, "guess": Phone.guesses, "leave": 1, "hand": 1][lock] && again == ["lock", "leave"].contains(lock) }

    func start(webkit: Bool) {
        phone.lockScreen = { [unowned self] in LockScreen.Now(locked: shut, field: shut) }
        phone.relock = { [unowned self] in say("LOCKED AGAIN"); (shut, again) = (true, true) }
        phone.unlock = { [unowned self] password in
            tried += 1
            say("password \(tried)")
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard password.elementsEqual("giusta è".utf8) else { return .refused }
            shut = false
            if lock == "hand" { for (t, now) in [(1.3, true), (2.6, false)] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { say(now ? "locked by hand" : "opened by hand"); self.shut = now } } }
            return .open
        }
        UserDefaults(suiteName: "voce.phone-test")!.set([PhoneGate.digest("prova")], forKey: "phones")
        phone.instead = Tailnet.Me(origin: Mac.page, login: "test@example.com")
        phone.onCall = { [weak self] in self?.called() }
        phone.onMute = { [weak self] in say("muted \($0)"); self?.conversation?.pushToTalk = $0 }
        phone.onHold = { [weak self] in
            say("button \($0)")
            switch $0 {
            case .press: self?.conversation?.press()
            case .send: self?.conversation?.release()
            case .drop: self?.conversation?.drop()
            }
        }
        phone.onNew = { say("NEW SESSION ASKED") }
        phone.onEnd = { [weak self] in
            say("CALL OVER")
            self?.conversation?.stop()
            self?.conversation = nil
            guard let self, lock != nil else { return }
            calls += 1
            if lock != "guess" || calls == 2 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(self.right ? 0 : 5) } }
        }
        Task {
            do { _ = try await phone.answer(); say("DOOR OPEN") } catch { say("DOOR FAILED"); exit(1) }
            if webkit { open() }
        }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { self.phone.tick() } }
    }
    func called() {
        say("CALL")
        if lock != nil { return }
        let c = Conversation(audio: phone.audio, home: URL(string: "http://127.0.0.1:\(base + 3)/")!, ears: URL(string: "http://127.0.0.1:\(base + 4)/")!)
        c.onState = { [weak self] name, level in
            guard let self else { return }
            if name != self.activity { self.activity = name; say("state " + name) }
            self.phone.show(["ready": "In ascolto", "input": "Ti ascolto", "output": "Claude parla"][name] ?? name, name, level, working: false, stuck: self.stuck)
        }
        c.onLine = { [weak self] who, text in say("\(who): \(text)"); self?.phone.line(who, text) }
        c.onPartial = { [weak self] in self?.phone.partial($0) }
        c.onError = { say("ERROR " + $0) }
        c.onReady = { say("first sound from the phone") }
        conversation = c
        // The Mac hangs up while the phone has no line: coming back must not become a new call.
        if CommandLine.arguments.contains("away") { DispatchQueue.main.asyncAfter(deadline: .now() + 5) { say("THE MAC HANGS UP"); self.phone.hangUp() } }
        do { try c.start() } catch { say("FAILED TO START") }
        // VOCE_RECORD=<file>: what reached this Mac, 32-bit floats at 16 kHz.
        if let path = ProcessInfo.processInfo.environment["VOCE_RECORD"], FileManager.default.createFile(atPath: path, contents: nil),
           let file = FileHandle(forWritingAtPath: path), let next = c.audio.onSamples {
            c.audio.onSamples = { samples in samples.withUnsafeBytes { file.write(Data($0)) }; next(samples) }
        }
    }

    func open() {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.setValue(true, forKey: "mockCaptureDevicesEnabled")
        if #available(macOS 14.0, *) { config.preferences.inactiveSchedulingPolicy = .none }     // hidden, not asleep
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 402, height: 780), configuration: config)
        web.uiDelegate = self
        // Nobody is meant to hear or see the test; but a page out of sight does not get the microphone.
        let mute = NSSelectorFromString("_setPageMuted:"), hide = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        guard web.responds(to: mute), web.responds(to: hide) else { say("THIS WEBKIT CANNOT BE MUTED"); exit(4) }
        typealias Mute = @convention(c) (AnyObject, Selector, UInt) -> Void
        typealias Hide = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(web.method(for: mute), to: Mute.self)(web, mute, 1)
        unsafeBitCast(web.method(for: hide), to: Hide.self)(web, hide, false)
        web.navigationDelegate = self
        let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 402, height: 780), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = web
        window.orderBack(nil)
        self.web = web
        self.window = window
        web.load(URLRequest(url: URL(string: Mac.page + "/")!))
    }
    func js(_ code: String, _ done: @escaping (Any?) -> Void = { _ in }) {
        web?.evaluateJavaScript(code) { value, error in
            if let error { say("JS ERROR \((error as NSError).userInfo["WKJavaScriptExceptionMessage"] ?? error)") }
            done(value)
        }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.js("$('chiama').click(); $('chiama').hidden") { say("page ready, button hidden: \($0 ?? "?")") } }
        // WebKit's mock microphone hums without a pause: muted, the reply can be heard to the end.
        let steps: [(Double, () -> Void)] = [
            (2, { self.look() }),
            (2.5, { self.js("$('muto').click(); $('parla').hidden") { say("muted, big button hidden: \($0 ?? "?")") } }),
            (3, { self.phone.audio?.speak("Questa è una prova di voce nel telefono.") }),
            (5, { self.look() }),
            (8, { self.js("$('parla').setPointerCapture = () => {}; $('parla').dispatchEvent(new PointerEvent('pointerdown', { pointerId: 1 }))") }),
            (9.2, { self.js("$('parla').dispatchEvent(new PointerEvent('pointerup', { pointerId: 1 }))") }),
            (10.5, { self.stuck = true }),
            (11, { self.js("$('nuova').hidden ? 'hidden' : ($('nuova').click(), 'shown and pressed')") { say("new session button \($0 ?? "?")") } }),
            (11.5, { self.look() }),
            (12, { self.js("$('chiudi').click()") }),
            (13, { self.look() }),
            (13.3, { exit(0) }),
        ]
        for (t, step) in steps { DispatchQueue.main.asyncAfter(deadline: .now() + t) { MainActor.assumeIsolated { step() } } }
    }
    func look() {
        js("JSON.stringify({ nascosta: document.hidden, stato: document.body.dataset.stato, testo: $('messaggio').textContent, etichetta: $('etichetta').textContent, audio: chiamata && { stato: chiamata.suono.contesto.state, hz: chiamata.suono.contesto.sampleRate, diretta: !!chiamata.suono.diretta, suona: chiamata.suono.suona, muto: !!chiamata.suono.muto }, quadri: schermo.quadri, indietro: schermo.inAttesa, w: schermo.quadro.width, righe: $('righe').innerText })") { say("PAGE \($0 ?? "?")") }
    }
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) { say("microphone asked"); decisionHandler(.grant) }
}

if CommandLine.arguments.contains("gate") {
    let server = PhoneServer()
    var open = [PhoneSocket]()          // in the app the call keeps them
    server.gate = PhoneGate(origin: ProcessInfo.processInfo.environment["VOCE_ORIGIN"] ?? "https://mac.example.ts.net:18772",
                            login: "owner@example.com", phones: [PhoneGate.digest("prova")])
    server.files = ["/phone.html": ("text/html; charset=utf-8", Data("<p>page</p>".utf8))]
    server.code = (String(repeating: "0123456789abcdef", count: 2), .now() + 30)
    server.patience = 1
    if CommandLine.arguments.contains("call") { server.call = "c1" }
    server.onPaired = { print("paired", $0) }
    server.onHangUp = { _ in server.call = nil }
    server.onSocket = { socket in
        open.append(socket)
        socket.onText = { [weak socket] in socket?.send("echo " + $0) }
        socket.onData = { [weak socket] in socket?.send($0) }
    }
    server.start(port: base) { print($0 ? "listening" : "failed") }
    DispatchQueue.main.asyncAfter(deadline: .now() + 20) { exit(3) }
    dispatchMain()
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let mac = MainActor.assumeIsolated { Mac() }
MainActor.assumeIsolated { mac.start(webkit: CommandLine.arguments.contains("webkit")) }
DispatchQueue.main.asyncAfter(deadline: .now() + 58) { say("TIME OUT"); exit(3) }
app.run()
