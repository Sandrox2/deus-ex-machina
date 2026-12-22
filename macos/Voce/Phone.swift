import Cocoa
import CoreImage
import IOKit.ps

// What this Mac is called on the private network, and the one way in from there. `tailscale serve` keeps it inside the
// tailnet: nothing is published on the internet and the router is not touched.
enum Tailnet {
    struct Me: Equatable { let origin: String, login: String }
    enum Problem: Error { case missing, off, noHTTPS, refused, taken }
    static let tools = ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale",
                        "/usr/local/bin/tailscale"]
    static let target = "http://127.0.0.1:\(PhoneServer.port)"

    private static var tool: String? { tools.first(where: FileManager.default.isExecutableFile) }
    private static func process(_ path: String, _ arguments: [String]) -> Process {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = arguments
        // The program inside Tailscale.app opens its window unless it is told that it was called as a command.
        task.environment = ProcessInfo.processInfo.environment.merging(["TAILSCALE_BE_CLI": "1"]) { $1 }
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        return task
    }
    private static func ask(_ arguments: [String]) async -> Data? {
        guard let tool else { return nil }
        return await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                let task = process(tool, arguments), pipe = Pipe()
                task.standardOutput = pipe
                do { try task.run() } catch { return done.resume(returning: nil) }
                DispatchQueue.global().asyncAfter(deadline: .now() + 20) { if task.isRunning { task.terminate() } }
                let out = pipe.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                done.resume(returning: out)
            }
        }
    }
    static func parse(_ status: Data) throws -> Me {
        guard let all = try? JSONSerialization.jsonObject(with: status) as? [String: Any],
              all["BackendState"] as? String == "Running", let me = all["Self"] as? [String: Any],
              let name = (me["DNSName"] as? String)?.trimmingCharacters(in: ["."]), !name.isEmpty,
              let id = me["UserID"] as? Int, let user = (all["User"] as? [String: Any])?["\(id)"] as? [String: Any],
              let login = user["LoginName"] as? String, !login.isEmpty else { throw Problem.off }
        guard !(all["CertDomains"] as? [String] ?? []).isEmpty else { throw Problem.noHTTPS }
        return Me(origin: "https://\(name):\(PhoneServer.port)", login: login)
    }
    static func served(_ status: Data) -> Bool {
        let all = (try? JSONSerialization.jsonObject(with: status) as? [String: Any]) ?? [:]
        return (all["Foreground"] as? [String: Any] ?? [:]).values.contains { one in
            ((one as? [String: Any])?["Web"] as? [String: Any] ?? [:]).contains { host, value in
                let handlers = (value as? [String: Any])?["Handlers"] as? [String: Any]
                return host.hasSuffix(":\(PhoneServer.port)") && (handlers?["/"] as? [String: Any])?["Proxy"] as? String == target
            }
        }
    }
    static func me() async throws -> Me {
        guard let status = await ask(["status", "--json"]) else { throw Problem.missing }
        return try parse(status)
    }
    // The first visit makes Tailscale ask for the page's certificate, which can take half a minute: better here, with the
    // Mac calling itself, than on the phone.
    static func warm(_ origin: String) async {
        guard let url = URL(string: origin + "/stato") else { return }
        let c = URLSessionConfiguration.ephemeral
        c.connectionProxyDictionary = [:]
        _ = try? await URLSession(configuration: c).data(for: URLRequest(url: url, timeoutInterval: 45))
    }
    // The way in is open as long as this pipe is. The shell waits on it and ends `tailscale serve` when it closes, also
    // because Voce has crashed: left behind, the way would take the phone and its secret to whichever program had the
    // port next. Nothing is written in Tailscale's own settings.
    struct Way {
        fileprivate let task: Process, pipe: Pipe
        var open: Bool { task.isRunning }
        func close() { try? pipe.fileHandleForWriting.close() }
    }
    static let hold = "exec 3<&0; \"$@\" </dev/null & child=$!; (read _ <&3; kill $child) & wait $child; kill $!"
    static func open() async throws -> Way {
        guard let tool else { throw Problem.missing }
        let task = process("/bin/sh", ["-c", hold, "voce", tool, "serve", "--https=\(PhoneServer.port)", target])
        let way = Way(task: task, pipe: Pipe())
        task.standardInput = way.pipe
        do { try task.run() } catch { throw Problem.refused }
        for _ in 0..<20 where way.open {
            if let now = await ask(["serve", "status", "--json"]), served(now) { return way }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        way.close()
        throw Problem.refused
    }
}

// The code to read with the phone's camera. Whoever can see this Mac's screen can pair a phone, nobody else.
final class PhonePanel: NSWindow {
    let picture = NSImageView()
    let words = NSTextField(wrappingLabelWithString: "")
    let button = NSButton(title: "", target: nil, action: nil)
    var press: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 340, height: 420), styleMask: [.titled, .closable],
                   backing: .buffered, defer: false)
        title = "Chiama dal telefono"
        isReleasedWhenClosed = false
        words.alignment = .center
        words.isSelectable = false
        picture.imageScaling = .scaleNone
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(pressed)
        let stack = NSStackView(views: [picture, words, button])
        stack.orientation = .vertical
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 26, bottom: 22, right: 26)
        contentView = stack
        words.widthAnchor.constraint(lessThanOrEqualToConstant: 288).isActive = true
    }
    @objc private func pressed() { press?() }
    func show(_ text: String, code: String? = nil, button title: String? = nil, press: (() -> Void)? = nil) {
        words.stringValue = text
        picture.image = code.flatMap(Self.square)
        picture.isHidden = picture.image == nil
        button.isHidden = title == nil
        button.title = title ?? ""
        self.press = press
        setContentSize(contentView?.fittingSize ?? frame.size)
        if !isVisible { center() }
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
    }
    static func square(_ text: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(text.utf8), "inputCorrectionLevel": "M"]),
              let small = filter.outputImage else { return nil }
        let large = NSCIImageRep(ciImage: small.transformed(by: CGAffineTransform(scaleX: 6, y: 6)))
        let image = NSImage(size: large.size)
        image.addRepresentation(large)
        return image
    }
}

// Calls from a paired phone: who may come in, the two lines of the page, and what the page shows. The conversation is
// the usual one; only its microphone and loudspeaker are elsewhere.
@MainActor final class Phone {
    private(set) var audio: PhoneAudio?              // while a call is on, even if the line has dropped for a moment
    var calling: Bool { audio != nil }
    var paired: Bool { !phones.isEmpty }
    var onCall: (() -> Void)?
    var onEnd: (() -> Void)?
    var onChange: (() -> Void)?
    var onMute: ((Bool) -> Void)?                    // muted: only what is said with the button held counts
    var onHold: ((PushToTalk.Action) -> Void)?
    var onNew: (() -> Void)?                         // a new Claude session, asked from the phone
    private(set) var muted = false
    static let patience = 60.0                       // seconds a dropped call is kept
    private let server = PhoneServer()
    private let defaults: UserDefaults, port: UInt16, home: URL
    private var phones: Set<String> { Set(defaults.stringArray(forKey: "phones") ?? []) }
    var instead: Tailnet.Me?                         // for the tests: an address without Tailscale
    private var way: Tailnet.Way?
    private var call = ""                            // the one that is on: a line that comes back must name it
    private var opened = false
    private var opening = false
    private var forgotten = 0                        // times: a way in that was being opened meanwhile is closed
    private var answering: Task<String, Error>?
    private var voice: PhoneSocket?
    private var view: PhoneSocket?
    private var droppedAt: Date?
    private var awake: NSObjectProtocol?
    private var waiting: NSObjectProtocol?
    private var ticks = 0
    private var panel: PhonePanel?
    private var status: [String: Any] = [:]
    private var statusAt = Date.distantPast
    private var lines = [[String: Any]]()
    private var said = 0
    private var locked = false
    // The lock screen: opened with a password that comes from the phone, and locked again when the call is over.
    var lockScreen: () -> LockScreen.Now = LockScreen.now
    var unlock: (Data) async -> LockScreen.Outcome = { await LockScreen.open(with: $0) }
    var relock: () -> Void = LockScreen.lock
    private var entering = false
    private var wrong = 0                            // since the Mac was last open: another call is not another chance
    private var openedFromPhone = false
    private var departure = Departure()
    static let guesses = 5

    init(defaults: UserDefaults = .standard, port: UInt16 = PhoneServer.port, home: URL = Connection.home) {
        self.defaults = defaults
        self.port = port
        self.home = home
        server.onPaired = { [weak self] digest in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.remember(digest) } }
        }
        server.onSocket = { [weak self] socket in
            socket.onText = { text in DispatchQueue.main.async { MainActor.assumeIsolated { self?.told(text, socket) } } }
            if !socket.screen {
                socket.onData = { data in DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard let self, self.voice === socket else { return }
                    if data.first == 2 { self.enter(data) } else { self.audio?.receive(data) }
                } } }
            } else if #available(macOS 13.0, *) { Self.film(socket) }
            else { socket.later { $0.send("{\"t\":\"avviso\",\"testo\":\"Per vedere lo schermo il Mac deve avere macOS 13 o successivo.\"}") } }
            socket.onClose = { DispatchQueue.main.async { MainActor.assumeIsolated { self?.closed(socket) } } }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.arrived(socket) } }
        }
        server.onHangUp = { [weak self] its in
            DispatchQueue.main.async { MainActor.assumeIsolated { if self?.call == its { self?.end() } } }
        }
        server.onLost = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.shut(); self?.open() } }
        }
    }

    // MARK: the door

    // At launch, if a phone was paired before. Tailscale can start after Voce: try again until it answers.
    func open() {
        guard paired, !opened, !opening else { return }
        opening = true
        Task {
            defer { opening = false }
            if (try? await answer()) == nil {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                DispatchQueue.main.async { MainActor.assumeIsolated { self.open() } }
            }
        }
    }
    @discardableResult func answer() async throws -> String {
        if let answering { return try await answering.value }
        let task = Task { try await unlock() }
        answering = task
        defer { answering = nil }
        return try await task.value
    }
    private func unlock() async throws -> String {
        let before = forgotten
        defer { if before != forgotten { shut(); server.stop() } }
        let me: Tailnet.Me
        if let instead { me = instead } else { me = try await Tailnet.me() }
        let known = phones, files = Self.files()
        server.queue.async { [server] in
            server.gate = PhoneGate(origin: me.origin, login: me.login, phones: known)
            server.files = files
        }
        // The way to the port is open only while the port is ours: someone else there must not be sent the phone.
        guard await listening() else { shut(); throw Tailnet.Problem.taken }
        if way?.open != true && instead == nil {
            let next = try await Tailnet.open()
            guard await listening() else { next.close(); throw Tailnet.Problem.taken }
            way = next
        }
        guard before == forgotten else { throw CancellationError() }
        opened = true
        return me.origin
    }
    private func listening() async -> Bool {
        await withCheckedContinuation { done in server.start(port: port) { done.resume(returning: $0) } }
    }
    private func shut() {
        opened = false
        way?.close()
        way = nil
    }
    static func files() -> [String: (type: String, data: Data)] {
        var out = [String: (type: String, data: Data)]()
        for (name, type) in ["phone.html": "text/html; charset=utf-8", "phone.css": "text/css; charset=utf-8",
                             "phone.js": "text/javascript; charset=utf-8", "phone-audio.js": "text/javascript; charset=utf-8",
                             "voce.png": "image/png"] {
            let parts = name.split(separator: ".")
            if let url = Bundle.main.url(forResource: String(parts[0]), withExtension: String(parts[1])),
               let data = try? Data(contentsOf: url) { out["/" + name] = (type, data) }
        }
        return out
    }

    // MARK: pairing

    func pair() {
        let panel = self.panel ?? PhonePanel()
        self.panel = panel
        // macOS wants Voce reopened after this permission, so it comes before the code.
        if !CGPreflightScreenCaptureAccess() {
            panel.show("macOS chiederà il permesso «Registrazione schermo e audio di sistema» per Voce. Serve solo alla pagina in Safari, per far vedere lo schermo: se la usi, attivalo, riapri Voce e torna qui.\n\nCon l’app Voce sul telefono non serve.",
                       button: "Avanti") { [weak self] in
                if !CGRequestScreenCaptureAccess() { self?.code() }
            }
            return
        }
        code()
    }
    private func code() {
        guard let panel else { return }
        panel.show("Un momento…\n\nLa prima volta Tailscale prepara il certificato della pagina: può volerci mezzo minuto.")
        Task {
            do {
                let origin = try await answer()
                await Tailnet.warm(origin)
                let text = PhoneGate.secret(bytes: 16)
                server.queue.async { [server] in server.code = (text, .now() + 180) }
                panel.show("Tailscale acceso sul telefono, poi inquadra il codice dall’app Voce. Senza l’app va bene la fotocamera: si apre la pagina in Safari.\n\nVale tre minuti e una volta sola.",
                           code: origin + "/#abbina=" + text, button: "Nuovo codice") { [weak self] in self?.code() }
            } catch {
                let why = error as? Tailnet.Problem
                Trace.write("phone: door not open")
                panel.show(why == .missing ? "Su questo Mac non trovo Tailscale."
                    : why == .noHTTPS ? "Nella tua rete Tailscale i certificati HTTPS sono spenti. Si accendono in login.tailscale.com › DNS › HTTPS Certificates."
                    : why == .off ? "Tailscale è spento su questo Mac. Accendilo e riprova."
                    : why == .taken ? "Un altro programma usa la porta \(PhoneServer.port) di questo Mac: finché è aperto il telefono non può chiamare."
                    : "Tailscale non ha aperto la pagina. Riprova.", button: "Riprova") { [weak self] in self?.code() }
            }
        }
    }
    private func remember(_ digest: String) {
        defaults.set(Array(phones.union([digest])).sorted(), forKey: "phones")
        Trace.write("phone paired")
        panel?.show("Telefono abbinato.\n\nPer chiamare tocca «Chiama il Mac».", button: "Chiudi") { [weak self] in
            self?.panel?.close()
        }
        onChange?()
    }
    func forget() {
        forgotten += 1
        hangUp("Questo telefono non è più abbinato.")
        defaults.removeObject(forKey: "phones")
        shut()
        server.queue.async { [server] in server.gate = PhoneGate(); server.code = nil }
        server.stop()
        Trace.write("phones forgotten")
        onChange?()
    }

    // MARK: the lines

    private func arrived(_ socket: PhoneSocket) {
        // It was coming back to a call that has ended meanwhile.
        if let its = socket.call, !calling || its != call {
            if !socket.screen { put(["t": "chiusa", "testo": "La chiamata è finita."], on: socket) }
            return server.queue.async { socket.close() }
        }
        guard !socket.screen else {
            if let view { server.queue.async { view.close() } }
            view = socket
            LockScreen.wake()
            return
        }
        // The newest page wins: the same phone after a dropped line, or another tab.
        if let voice, voice !== socket { put(["t": "chiusa", "testo": "La chiamata continua in un'altra scheda."], on: voice); server.queue.async { voice.close() } }
        voice = socket
        if socket.call == nil { call = PhoneGate.secret(bytes: 16) }        // a tap: pages with an older number are out
        droppedAt = nil
        if let audio {
            Trace.write("phone back")
            onHold?(.drop)
            audio.dropped()                 // the page can be back before the old line is given up for dead
            audio.back()
        } else {
            Trace.write("phone call")
            let next = PhoneAudio(home: home)
            next.send = { [weak self] data in
                guard let self, let voice = self.voice else { return }
                self.server.queue.async { voice.send(data) }
            }
            next.tell = { [weak self] in self?.put($0) }
            audio = next
            lines = []
            said = 0
            status = [:]
            muted = false
            (locked, openedFromPhone) = (false, false)
            awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled, .idleDisplaySleepDisabled],
                                                          reason: "Chiamata dal telefono")
            onCall?()
        }
        server.queue.async { [server, call] in server.call = call }
        put(["t": "chiamata", "id": call])
        if !status.isEmpty { put(status) }
        lines.forEach { put($0) }
        if !lookAtLock() { tellLock() }
    }
    private func closed(_ socket: PhoneSocket) {
        if view === socket { view = nil }
        guard voice === socket else { return }
        voice = nil
        guard calling else { return }
        droppedAt = Date()
        Trace.write("phone line dropped")
        onHold?(.drop)
        audio?.dropped()
    }
    private func told(_ text: String, _ socket: PhoneSocket) {
        guard socket === voice, text.utf8.count < 4096,
              let message = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return }
        switch message["t"] as? String {
        case "finito": if let id = message["id"] as? Int { audio?.played(UInt32(truncatingIfNeeded: id)) }
        case "riaggancia": end()
        case "muto":
            muted = message["si"] as? Bool == true
            onMute?(muted)
        case "premi": onHold?(.press)
        case "lascia": onHold?(.send)
        case "nuova":
            status = [:]                    // the page has put the button away: say again if it is still needed
            onNew?()
        case "misure": Trace.write("phone " + Self.numbers(message))
        default: break
        }
    }
    // Figures about sound and line, to understand a call afterwards. Only the expected keys, and only numbers.
    nonisolated static func numbers(_ m: [String: Any]) -> String {
        func pair(_ key: String) -> String { (m[key] as? [Any])?.prefix(2).compactMap { ($0 as? NSNumber)?.stringValue }.joined(separator: "/") ?? "-" }
        func one(_ key: String) -> String { (m[key] as? NSNumber)?.stringValue ?? "-" }
        return "echo=\(pair("eco")) quiet=\(pair("fondo")) lost=\(one("persi")) hz=\(one("hz")) frames=\(one("quadri")) kb=\(one("kb")) behind=\(one("indietro")) visible=\(one("visibile"))"
    }

    // MARK: the lock screen

    // The password of this Mac, after four bytes like those of the sound. It is not JSON, so that it never passes through
    // anything that reads, keeps or writes messages.
    private func enter(_ packet: Data) {
        guard calling, !entering, (5...1028).contains(packet.count) else { return }
        guard lockScreen().locked, wrong < Self.guesses else { return tellLock() }
        entering = true
        Task {
            let outcome = await unlock(packet.dropFirst(4))
            entering = false
            Trace.write("phone unlock: \(outcome)")
            guard calling else {                    // hung up meanwhile
                if outcome == .open { relock() }
                return
            }
            switch outcome {
            case .open: openedFromPhone = true
            case .refused:
                wrong += 1
                line("Voce", wrong < Self.guesses ? "Il Mac è ancora bloccato. Se la password è cambiata, scrivila di nuovo."
                    : "Il Mac è ancora bloccato e dal telefono non si prova più: la prossima volta sbloccalo da lì.")
            case .absent: line("Voce", "La schermata di blocco del Mac non risponde. Riprova.")
            case .forbidden: line("Voce", "Sul Mac Voce non può scrivere: manca il permesso Accessibilità.")
            }
            if !lookAtLock() { tellLock() }
        }
    }
    private func tellLock() {
        put(["t": "mac", "bloccato": locked && wrong < Self.guesses, "sbagliata": wrong > 0])
    }
    // Whether the phone has been told something new.
    @discardableResult private func lookAtLock() -> Bool {
        let now = lockScreen().locked
        guard now != locked else { return false }
        locked = now
        if now { openedFromPhone = false } else { wrong = 0 }      // locked again: from here on, whoever opens it is someone else
        line("Voce", now ? "Il Mac è bloccato: puoi parlare con Claude, ma non può usare le app." : "Mac sbloccato.")
        tellLock()
        return true
    }

    // The picture has its own line, so that a heavy page never holds up a word.
    @available(macOS 13.0, *)
    nonisolated private static func film(_ socket: PhoneSocket) {
        let screen = PhoneScreen()
        let say = { [weak socket] (o: [String: Any]) in
            guard let data = try? JSONSerialization.data(withJSONObject: o), let text = String(data: data, encoding: .utf8) else { return }
            socket?.later { $0.send(text) }
        }
        screen.onFormat = { codec, width, height in say(["t": "formato", "codec": codec, "w": width, "h": height]) }
        screen.onFrame = { [weak socket] frame in socket?.later { $0.send(frame) } }
        screen.onTrouble = { say(["t": "avviso", "testo": $0 == "permesso"
            ? "Sul Mac manca il permesso «Registrazione schermo» per Voce. La voce funziona." : "Lo schermo del Mac non risponde. Riprovo."]) }
        socket.onData = { data in
            guard data.count == 4 else { return }
            screen.received(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) })
        }
        socket.onText = { text in
            guard text.utf8.count < 256, let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return }
            switch o["t"] as? String {
            case "vista": if let px = o["px"] as? Int { screen.want(width: px) }
            case "intero": screen.whole()
            default: break
            }
        }
        socket.onEnd = { screen.stop() }
        screen.start()
    }

    private func put(_ message: [String: Any], on socket: PhoneSocket? = nil) {
        guard let line = socket ?? voice, let data = try? JSONSerialization.data(withJSONObject: message),
              let text = String(data: data, encoding: .utf8) else { return }
        server.queue.async { line.send(text) }
    }

    // MARK: what the page shows

    // `working`: an answer is on its way, and the app says so with a sound. `stuck`: nobody is going to answer; there is a
    // button for a new session.
    func show(_ label: String, _ activity: String, _ level: Double, working: Bool, stuck: Bool) {
        guard calling else { return }
        let next: [String: Any] = ["t": "stato", "testo": label, "v": activity, "livello": (level * 100).rounded() / 100,
                                   "lavora": working, "nuova": stuck]
        let same = status["testo"] as? String == label && status["v"] as? String == activity
            && status["lavora"] as? Bool == working && status["nuova"] as? Bool == stuck
        guard !same || Date().timeIntervalSince(statusAt) > 0.12 && status["livello"] as? Double != next["livello"] as? Double else { return }
        status = next
        statusAt = Date()
        put(next)
    }
    func line(_ who: String, _ text: String) {
        guard calling else { return }
        said += 1                           // numbered: a page that comes back has already shown some
        let next: [String: Any] = ["t": "riga", "n": said, "chi": who, "testo": text]
        lines = lines.suffix(5) + [next]
        put(next)
    }
    func partial(_ text: String) { if calling { put(["t": "parziale", "testo": text]) } }

    // MARK: the end

    func hangUp(_ why: String = "Chiamata chiusa dal Mac.") {
        guard calling else { return }
        put(["t": "chiusa", "testo": why])
        end()
    }
    private func end() {
        guard calling else { return }
        Trace.write("phone call over")
        audio = nil
        droppedAt = nil
        let open = [voice, view].compactMap { $0 }
        voice = nil
        view = nil
        server.queue.async { [server] in server.call = nil }
        server.queue.asyncAfter(deadline: .now() + 0.3) { open.forEach { $0.close() } }
        if let awake { ProcessInfo.processInfo.endActivity(awake) }
        awake = nil
        // Nobody may be there: what the phone has opened is not left open.
        if openedFromPhone && !lockScreen().locked { relock() }
        openedFromPhone = false
        onEnd?()
    }
    // Usual when nobody is at the Mac: many lock as soon as the display sleeps.
    static var macLocked: Bool { LockScreen.now().locked }
    // Once a second, from the app's own check.
    func tick() {
        ticks += 1
        if ticks % 10 == 1 {
            stayReachable()
            if let way, !way.open { Trace.write("phone: way closed by Tailscale"); shut(); open() }     // restarted, or updated
        }
        if wrong > 0 && !lockScreen().locked { wrong = 0 }
        if ticks % 5 == 0 { closeBehind() }
        guard calling else { return }
        if let droppedAt, Date().timeIntervalSince(droppedAt) > Self.patience { return end() }
        if ticks % 5 == 0 { put(["t": "vivo"]) }        // silence this long means that the line is dead
        lookAtLock()
    }
    // Asleep, a Mac cannot be called. With a paired phone it does not fall asleep by itself while it has mains power;
    // the display does, and closing the lid still puts it to sleep.
    var reachable: Bool {
        get { defaults.object(forKey: "phoneAwake") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "phoneAwake"); stayReachable() }
    }
    private func stayReachable() {
        let mains = IOPSCopyPowerSourcesInfo().map { IOPSGetProvidingPowerSourceType($0.takeRetainedValue())?.takeUnretainedValue() as String? } == kIOPSACPowerValue
        let on = paired && reachable && mains
        if on && waiting == nil {
            waiting = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Raggiungibile dal telefono")
        } else if !on, let ended = waiting {
            ProcessInfo.processInfo.endActivity(ended)
            waiting = nil
        }
    }
    // A Mac used from away through Sill is not left open.
    var closesBehind: Bool {
        get { defaults.object(forKey: "phoneLock") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "phoneLock") }
    }
    private func closeBehind() {
        guard paired && closesBehind else { return departure = Departure() }
        let before = departure.last
        if departure.due(watched: LockScreen.watchedFromAway(), locked: lockScreen().locked, calling: calling) {
            Trace.write("phone: Sill has left, Mac locked")
            relock()
        } else if before == nil && departure.last != nil {
            Trace.write("phone: Sill in use from away")         // the sign is Sill's own, and could change with it
        }
    }
}
