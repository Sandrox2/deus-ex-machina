import Cocoa

// iOS opens an app signed with a free Apple account for seven days, then wants a new permit. When to get it, and when to
// say that something is in the way. Once a day, so that whoever leaves with the phone has six days ahead.
struct Renewal {
    enum Outcome: Int32 { case done = 0, failed = 1, away = 3, locked = 4, account = 5, busy = 75 }     // scripts/release-iphone.sh
    static let day: TimeInterval = 86400
    private(set) var last: Outcome?
    private var tried = Date.distantPast
    private var told = Date.distantPast

    // `free`: the Mac is unlocked and nobody is speaking. A month after the end nobody is using the app any more.
    mutating func due(until: Date?, free: Bool, now: Date = Date()) -> Bool {
        guard free, let left = until?.timeIntervalSince(now), left < 6 * Self.day, left > -30 * Self.day,
              now.timeIntervalSince(tried) > ([nil, .away, .locked, .busy].contains(last) ? 600 : 6 * 3600) else { return false }
        began(now: now)
        return true
    }
    mutating func began(now: Date = Date()) { tried = now }

    // What to tell after a try that nobody asked for: at once if only the user can do it, or when time is running out.
    mutating func ended(_ outcome: Outcome, until: Date?, now: Date = Date()) -> String? {
        last = outcome
        guard let left = until?.timeIntervalSince(now), outcome == .account || ![.done, .busy].contains(outcome) && left < 2 * Self.day,
              now.timeIntervalSince(told) > Self.day else { return nil }
        told = now
        return Self.words(outcome, until: until, now: now)
    }

    static func words(_ outcome: Outcome, until: Date?, now: Date = Date()) -> String {
        let end = until.map { $0 < now ? "è scaduta" : "scade " + name($0) } ?? "scade"
        switch outcome {
        case .done: return "App del telefono valida fino a " + (until.map(name) ?? "sette giorni")
        case .away: return "App del telefono: \(end). Metti il telefono sul Wi-Fi del Mac"
        case .account: return "App del telefono: \(end). In Xcode accedi di nuovo ad Apple"
        case .locked: return "App del telefono: \(end). Sblocca il Mac"
        case .busy: return "App del telefono: la sto già rinnovando"
        case .failed: return "App del telefono: \(end), e non riesco a rinnovarla"
        }
    }
    static func name(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "it_IT")
        format.dateFormat = "EEEE d MMMM"
        return format.string(from: date)
    }
}

// The one who does it: the script of the checkout this app was built from, in the background.
@MainActor final class PhoneApp {
    private(set) var running = false
    private var rule = Renewal()
    private var asked = false
    var changed: () -> Void = {}
    var tell: (String) -> Void = { _ in }
    // Written by the script when it puts the app or a permit on the phone. Nothing written: there is no such app.
    var until: Date? {
        UserDefaults.standard.string(forKey: "phoneApp") == nil ? nil : UserDefaults.standard.object(forKey: "phoneAppUntil") as? Date
    }
    var title: String {
        guard let until else { return "" }
        return running ? "Rinnovo l’app del telefono…" : until < Date() ? "App del telefono: scaduta" : "App del telefono: valida fino a " + Renewal.name(until)
    }

    func tick(free: Bool) { if !running && rule.due(until: until, free: free) { run() } }
    func now() { asked = true; rule.began(); run() }

    private func run() {
        guard !running, let root = Bundle.main.object(forInfoDictionaryKey: "SourceRoot") as? String else { return }
        let work = Process(), log = root + "/data/release-iphone.log"
        work.executableURL = URL(fileURLWithPath: "/bin/bash")
        work.arguments = [root + "/scripts/release-iphone.sh", "renew"]
        work.environment = Ears.environment
        work.standardInput = FileHandle.nullDevice
        try? FileManager.default.createDirectory(atPath: root + "/data", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: log, contents: nil, attributes: [.posixPermissions: 0o600])
        let out = FileHandle(forWritingAtPath: log) ?? .nullDevice
        work.standardOutput = out
        work.standardError = out
        // The screen must not lock by itself while Xcode is talking to Apple: it would forget the account.
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Permesso dell’app del telefono")
        work.terminationHandler = { work in
            let outcome = Renewal.Outcome(rawValue: work.terminationStatus) ?? .failed
            DispatchQueue.main.async { MainActor.assumeIsolated { ProcessInfo.processInfo.endActivity(awake); self.ended(outcome) } }
        }
        do { try work.run() } catch { ProcessInfo.processInfo.endActivity(awake); return }
        running = true
        changed()
    }

    private func ended(_ outcome: Renewal.Outcome) {
        running = false
        Trace.write("phone app: \(outcome)")
        let message = rule.ended(outcome, until: until)
        if asked { tell(Renewal.words(outcome, until: until)) } else if let message { tell(message) }
        asked = false
        changed()
    }
}
