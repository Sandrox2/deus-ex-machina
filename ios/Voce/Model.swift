import AppIntents
import AVFAudio
import UIKit

// One call at a time: asks the permission, sees whether the Mac would answer, tells iOS, then opens the line.
@MainActor final class Model: ObservableObject {
    static let shared = Model()
    static let sill = URL(string: "sill://")!, store = URL(string: "https://apps.apple.com/app/id6816359860")!
    @Published private(set) var mac = Keys.mac
    @Published private(set) var call: Call?
    @Published private(set) var message = ""
    @Published private(set) var busy = false
    @Published var asking = false                          // the Mac's password is to be written
    @Published var trouble: String?
    private var recognising = false
    private let telephone = Telephone()
    private var device: Device?
    private var extra = UIBackgroundTaskIdentifier.invalid

    init() {
        telephone.onSound = { [weak self] on in if on { self?.device?.start() } else { self?.device?.stop() } }
        telephone.onMute = { [weak self] in self?.call?.mute($0) }
        telephone.onEnd = { [weak self] in self?.call?.end() }
        // Thrown away from the list of open apps: the Mac need not wait for a phone that is gone. The app is over when
        // this returns.
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let call = self?.call else { return }
                call.end()
                Thread.sleep(forTimeInterval: 1)
            }
        }
    }

    func pair(_ scanned: String) {
        guard !busy else { return }
        guard let (origin, code) = Mac.code(scanned) else { return message = "Non è il codice di Voce." }
        busy = true
        message = "Un momento…"
        Task {
            defer { busy = false }
            guard let paired = await Mac.pair(origin, code) else {
                switch await Mac(origin: origin, secret: "").ask() {
                case .absent: message = "Il Mac non risponde.\nTailscale deve essere attivo sul telefono, con lo stesso account del Mac."
                case .stranger: message = Call.stranger
                default: message = "Questo codice non vale più: dura tre minuti e si usa una volta sola.\nPremi «Nuovo codice» sul Mac."
                }
                return
            }
            Keys.mac = paired
            mac = paired
            message = "Mac abbinato."
        }
    }
    func blind() { message = "Voce non può usare la fotocamera.\nSi accende in Impostazioni › App › Voce." }
    func forget() {
        call?.end()
        Password.forget()
        Keys.mac = nil
        mac = nil
        message = ""
    }

    func dial() async {
        guard let mac, call == nil, !busy else { return }
        busy = true
        defer { busy = false }
        message = "Chiamo…"
        guard await AVAudioApplication.requestRecordPermission() else {
            return message = "Voce non può usare il microfono.\nSi accende in Impostazioni › App › Voce."
        }
        let answer = await mac.ask()
        guard self.mac == mac else { return }               // forgotten meanwhile
        switch answer {
        case .absent: return message = Call.absent + "\nSe sul Mac hai dimenticato i telefoni abbinati, tocca «Dimentica il Mac» e abbinalo di nuovo."
        case .stranger: return message = Call.stranger
        case .unpaired:
            forget()
            return message = Call.unpaired
        case .ready: break
        }
        let sound = Sound(), next = Call(mac, sound), device = Device(sound)
        do { try device.prepare() } catch { return message = "iOS non dà il microfono (\((error as NSError).code)). Riprova." }
        next.onConnected = { [telephone] in telephone.connected() }
        next.onSilence = { device.revive() }
        next.onHear = { [telephone] in telephone.hear() }
        next.onEnd = { [weak self] in self?.ended($0) }
        next.onGoodbye = { [weak self] in self?.finish($0) }
        next.watched = { UIApplication.shared.applicationState == .active }
        self.device = device
        call = next
        let system = await telephone.start()
        guard call === next else { return }                 // hung up meanwhile
        next.start()
        if !system { try? device.prepare(alone: true) }
        Task {
            // iOS says when the sound can start. If it has not after three seconds, it is taken without waiting any longer.
            if system { try? await Task.sleep(nanoseconds: 3_000_000_000) }
            if call === next { device.start(mine: true) }
        }
    }
    private func ended(_ why: String) {
        message = why
        telephone.end(byMac: !why.isEmpty)
        device?.stop()
        device = nil
        call = nil
    }
    // Out of a call and out of sight, iOS stops the app at once unless it asks for a few seconds more. Not on the main
    // thread, which waits when the app is thrown away.
    private func finish(_ work: @escaping @Sendable () async -> Void) {
        rest()
        extra = UIApplication.shared.beginBackgroundTask { [weak self] in self?.rest() }
        Task.detached { await work(); await self.rest() }
    }
    private func rest() {
        if extra != .invalid { UIApplication.shared.endBackgroundTask(extra) }
        extra = .invalid
    }
    func mute(_ on: Bool) { call?.mute(on) }

    // Face ID, then the password goes to the Mac, which types it at its lock screen. It is written here once.
    func unlock() {
        guard let call, call.face.locked, !call.face.opening, !recognising else { return }
        if let why = Password.obstacle { return trouble = why }
        guard Password.kept else { return asking = true }
        recognising = true
        Task {
            defer { recognising = false }
            if let password = await Password.read() { call.unlock(password) }
        }
    }
    func keep(_ text: String) {
        let password = text.trimmingCharacters(in: .newlines)
        guard !password.isEmpty else { return }
        let kept = Password.keep(password)
        Task {
            try? await Task.sleep(nanoseconds: 600_000_000)         // the question is still leaving the screen
            if kept { unlock() } else { trouble = Password.obstacle ?? "Il telefono non ha salvato la password. Riprova." }
        }
    }

    // Sill shows the Mac and lets it be touched; the call goes on behind it.
    func look() {
        UIApplication.shared.open(UIApplication.shared.canOpenURL(Self.sill) ? Self.sill : Self.store)
    }
}

// For the Action button, Siri and Shortcuts.
struct CallMac: AppIntent {
    static let title: LocalizedStringResource = "Chiama il Mac"
    static let openAppWhenRun = true
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresAuthentication     // not from a locked phone
    @MainActor func perform() async throws -> some IntentResult {
        await Model.shared.dial()
        return .result()
    }
}
struct Ways: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CallMac(), phrases: ["Chiama il Mac con \(.applicationName)"], shortTitle: "Chiama il Mac", systemImageName: "phone.fill")
    }
}
