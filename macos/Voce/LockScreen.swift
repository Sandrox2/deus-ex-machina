import Cocoa
import IOKit.pwr_mgt

// This Mac's lock screen, opened by a paired phone whose owner has just been recognised by Face ID. The password lives in
// the phone: it passes through here for the time it takes to type it, and is never stored, written in a log or handed to
// anything but the lock screen's own field.
enum LockScreen {
    // refused: still locked after the password. absent: no field to type in. forbidden: macOS lets Voce type nowhere.
    enum Outcome { case open, refused, absent, forbidden }
    struct Now: Equatable {
        var locked = false
        var field = false                                // its password field is the one that gets the keys
    }
    private static let loginwindow = "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"

    static func now() -> Now {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any], session["CGSSessionScreenIsLocked"] as? Bool == true
        else { return Now() }
        // Protected typing is on, for macOS's own program, and in this session rather than another user's.
        let holder = (session["kCGSSessionSecureInputPID"] as? Int).flatMap { NSRunningApplication(processIdentifier: pid_t($0)) }
        return Now(locked: true, field: session["kCGSSessionOnConsoleKey"] as? Bool == true && holder?.executableURL?.path == loginwindow)
    }
    // What a test puts in the place of the real one.
    struct Hands {
        var allowed: () -> Bool = { CGPreflightPostEventAccess() }
        var now: () -> Now = LockScreen.now
        var press: (CGKeyCode, [UniChar]) -> Void = LockScreen.press
        var wake: () -> Void = LockScreen.wake
        var pause: (Double) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    }

    // Types the password and Return. Every key is preceded by a look: typed a moment after someone has opened the Mac by
    // hand, the rest of a password would end up in the app in front.
    static func open(with password: Data, _ hands: Hands = Hands()) async -> Outcome {
        guard hands.allowed() else { return .forbidden }
        guard hands.now().locked, let text = String(data: password, encoding: .utf8), !text.isEmpty,
              !text.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { return .absent }
        hands.wake()
        // The field shows at the first key. Delete adds nothing to it.
        for turn in 0..<40 where !hands.now().field {
            if turn == 6 && hands.now().locked { hands.press(51, []) }
            await hands.pause(0.05)
        }
        // What somebody, or an attempt cut short, left in it would make the right password a wrong one.
        for _ in 0..<32 where hands.now().field { hands.press(51, []) }
        for letter in text {
            guard hands.now().field else { return .absent }
            hands.press(0, Array(String(letter).utf16))
            await hands.pause(0.008)
        }
        await hands.pause(0.1)
        guard hands.now().field else { return .absent }
        hands.press(36, [])
        for _ in 0..<60 {
            await hands.pause(0.1)
            if !hands.now().locked { return .open }
        }
        return .refused
    }
    private static let source = CGEventSource(stateID: .hidSystemState)
    private static func press(_ key: CGKeyCode, _ units: [UniChar]) {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { return }
            event.flags = []
            if !units.isEmpty { event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units) }
            event.post(tap: .cghidEventTap)
        }
    }
    // A sleeping display shows no field, and has no picture to send.
    static func wake() {
        var id = IOPMAssertionID(0)
        IOPMAssertionDeclareUserActivity("Chiamata dal telefono" as CFString, kIOPMUserActiveRemote, &id)
    }
    // A device that is not at home is using this Mac through Sill, which then holds the Mac awake under this name.
    static func watchedFromAway() -> Bool {
        var all: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&all) == kIOReturnSuccess,
              let held = all?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return false }
        return held.values.joined().contains { $0[kIOPMAssertionNameKey] as? String == "Sill is serving a device connected from away" }
    }
    // What Control-Command-Q does, by macOS's own function, which is not documented.
    static func lock() {
        guard let login = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
              let call = dlsym(login, "SACLockScreenImmediate") else { return Trace.write("phone: could not lock the Mac again") }
        _ = unsafeBitCast(call, to: (@convention(c) () -> Int32).self)()
    }
}

// When a Mac that was used from away through Sill is locked behind it. Sill can do it by itself, but it knows nothing of
// calls: going back from the Mac's screen to the call would lock the Mac in the middle of it.
struct Departure {
    static let grace = 30.0                              // seconds: a line that drops and comes back is not a departure
    private(set) var last: Date?
    mutating func due(watched: Bool, locked: Bool, calling: Bool, now: Date = Date()) -> Bool {
        if watched { last = now }
        if locked { last = nil }                         // from here on, whoever opens it is someone else
        guard !calling, let last, now.timeIntervalSince(last) > Self.grace else { return false }
        self.last = nil
        return true
    }
}
