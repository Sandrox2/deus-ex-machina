import Combine
import Foundation

// A call to Voce on the Mac: its line, its sound, and what there is to show. Everything that understands speech stays on
// the Mac. The line can drop and come back; the call is the same for a minute.
@MainActor final class Call: ObservableObject {
    struct Row: Identifiable, Equatable { let id: Int, who: String, text: String }
    // What there is to show.
    struct Face: Equatable {
        var connected = false                    // the Mac has taken it
        var label = "Collegamento…", activity = "switch", level = 0.0
        var rows = [Row](), partial = ""
        var stuck = false                        // nobody is going to answer: a new session can be asked for
        var muted = false, holding = false
        var deaf = false                         // the microphone gives nothing, and is being opened again
        var locked = false                       // the Mac shows its lock screen, which a password from here can open
        var opening = false, wrong = false       // a password is on its way; the last one did not open it
    }
    static let absent = "Il Mac non risponde.\nControlla che sia acceso e che Tailscale sia attivo sul telefono."
    static let unpaired = "Questo telefono non è più abbinato.\nSul Mac: menu di Voce › Chiama dal telefono… e inquadra il codice."
    static let stranger = "Il Mac risponde solo al proprio account Tailscale.\nControlla con quale account è entrato il telefono."

    @Published private(set) var face = Face()
    var onConnected: (() -> Void)?
    var onEnd: ((String) -> Void)?               // why, when it was not this phone's choice
    var onSilence: (() -> Void)?                 // the microphone gives nothing
    var onHear: (() -> Void)?                    // it is wanted now: iOS itself may be keeping it shut
    var onGoodbye: ((@escaping @Sendable () async -> Void) -> Void)?       // may outlive the call
    var watched: () -> Bool = { true }

    let mac: Mac, sound: Sound
    private var line: Line?
    private var alive = true, id = "", shown = 0
    private var heard = Date(), down: Date?, doubt = false
    private var clock: Task<Void, Never>?

    init(_ mac: Mac, _ sound: Sound) { self.mac = mac; self.sound = sound }

    func start() {
        sound.start()
        dial()
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                await self?.check()
            }
        }
    }
    // The first time this is a call; afterwards it can only go back to the same one.
    private func dial() {
        guard alive else { return }
        let sound = sound
        let next = Line(mac, call: id) { [weak self] line, event in
            // Sound and the orders about it go straight to the sound queue, in the order they came.
            switch event {
            case .data(let packet): return sound.receive(packet, from: line)
            case .text(let text):
                guard let o = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], let t = o["t"] as? String else { return }
                switch t {
                case "fine": return sound.end(UInt32(truncatingIfNeeded: o["id"] as? Int ?? 0), from: line)
                case "basta": return sound.hush(from: line)
                case "eco": return sound.wary()
                default: DispatchQueue.main.async { MainActor.assumeIsolated { self?.told(t, o, line) } }
                }
            case .open: DispatchQueue.main.async { MainActor.assumeIsolated { self?.opened(line) } }
            case .gone: DispatchQueue.main.async { MainActor.assumeIsolated { self?.dropped(line) } }
            }
        }
        line = next
        next.start()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if !next.open { self?.dropped(next) }
        }
    }
    private func opened(_ from: Line) {
        guard line === from else { return }
        down = nil
        heard = Date()
        from.tell(["t": "muto", "si": face.muted])
        sound.use(from)
    }
    // The line is gone, or as good as gone. The Mac keeps the call for a minute.
    private func dropped(_ from: Line) {
        guard alive, line === from else { return }
        line = nil
        from.end()
        sound.use(nil)
        letGo()
        (face.locked, face.opening) = (false, false)        // the Mac says it again when the line is back
        let since = down ?? Date()
        down = since
        show(id.isEmpty ? "Collegamento…" : "Riconnessione…", "switch", 0)
        Task {
            let answer = await mac.ask()
            guard alive else { return }
            switch answer {
            case .unpaired: return end(Self.unpaired)
            case .stranger: return end(Self.stranger)
            case .ready(let on) where !id.isEmpty && on != id: return end("La chiamata è finita.")
            default: break
            }
            try? await Task.sleep(nanoseconds: answer == .absent ? 1_500_000_000 : 400_000_000)
            guard alive else { return }
            if Date().timeIntervalSince(since) > (id.isEmpty ? 12 : 60) {
                return end(id.isEmpty ? Self.absent : "La linea con il Mac è caduta.\nControlla Tailscale e che il Mac sia acceso.")
            }
            dial()
        }
    }
    private func told(_ t: String, _ o: [String: Any], _ from: Line) {
        guard line === from else { return }
        heard = Date()
        switch t {
        case "chiamata":
            id = o["id"] as? String ?? ""
            if !face.connected { face.connected = true; onConnected?() }
        case "stato":
            face.stuck = o["nuova"] as? Bool ?? false
            sound.working(o["lavora"] as? Bool ?? false)
            show(o["testo"] as? String ?? "", o["v"] as? String ?? "", o["livello"] as? Double ?? 0)
        case "riga":
            // A line that comes back brings the last ones again.
            guard let n = o["n"] as? Int, n > shown, let who = o["chi"] as? String, let text = o["testo"] as? String else { return }
            shown = n
            face.partial = ""
            face.rows = face.rows.suffix(39) + [Row(id: n, who: who, text: text)]
        case "parziale": face.partial = o["testo"] as? String ?? ""
        case "mac":
            var next = face
            (next.locked, next.wrong, next.opening) = (o["bloccato"] as? Bool ?? false, o["sbagliata"] as? Bool ?? false, false)
            if next != face { face = next }
        case "chiusa": end(o["testo"] as? String ?? "Chiamata chiusa dal Mac.")
        default: break
        }
    }
    private func show(_ label: String, _ activity: String, _ level: Double) {
        var next = face
        (next.label, next.activity, next.level) = (label, activity, level)
        if next != face { face = next }
    }
    // Every five seconds: is everything still going?
    private func check() async {
        guard alive else { return }
        let (figures, silent) = await sound.figures()
        guard alive else { return }              // hung up meanwhile: the microphone stays closed
        if silent { onSilence?() }
        if silent != face.deaf { face.deaf = silent }
        guard let line else { return }
        let mute = line.open && Date().timeIntervalSince(heard) > 12
        if mute && doubt { return dropped(line) }        // twice in a row: a phone that wakes up has messages waiting
        doubt = mute
        line.tell(figures.merging(["t": "misure", "visibile": watched()]) { $1 })
    }

    // MARK: from the phone

    // Muted, nothing is sent. For a noisy place there is the big button: only what is said while it is held counts.
    func mute(_ on: Bool) {
        if !on { onHear?() }
        guard on != face.muted else { return }
        face.muted = on
        if !on { release() }
        sound.mute(on)
        line?.tell(["t": "muto", "si": on])
    }
    func press() {
        guard face.muted, !face.holding, let line, line.open else { return }
        onHear?()
        face.holding = true
        sound.hold(true)
        line.tell(["t": "premi"])
    }
    func release() {
        guard face.holding else { return }
        face.holding = false
        sound.hold(false)
        line?.tell(["t": "lascia"])
    }
    private func letGo() {
        face.holding = false
        sound.letGo()
    }
    // The Mac's password, straight from the keychain: the same four bytes as the sound, of another kind, then its letters.
    func unlock(_ password: Data) {
        guard face.locked, !face.opening, !password.isEmpty, let line, line.open else { return }
        face.opening = true
        line.hand(Data([2, 0, 0, 0]) + password)
        Task {
            try? await Task.sleep(nanoseconds: 15_000_000_000)      // the Mac answers in ten at most
            if self.line === line { face.opening = false }
        }
    }
    func newSession() {
        face.stuck = false
        line?.tell(["t": "nuova"])
    }
    func end(_ why: String = "") {
        guard alive else { return }
        alive = false
        clock?.cancel()
        sound.stop()
        // A line that is still coming back may never open: the Mac is told the other way as well.
        if line?.open != true, !id.isEmpty { let mac = mac, id = id; onGoodbye?({ await mac.goodbye(id) }) }
        line?.goodbye()
        line = nil
        onEnd?(why)
    }
}
