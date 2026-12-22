import Carbon.HIToolbox
import Cocoa

// Clicks and keys on their way to an app while a dictation goes on: the user moves around the Mac, the dictation must
// not suffer and neither must the mouse. Two things happen here, everything else goes through as it is:
// 1. the key held to dictate is not a modifier. A click is a click, not the menu of a Control-click;
// 2. before a click or a shortcut leads to another window, `leaving` can take back what was written in this one, and
//    before a key is typed it can see where.
// It is the only tap that events have to wait for. So it lives as long as one dictation, on a thread of its own, and
// asks the rest of the app for a moment at most: if Voce is busy the click goes on without it.
final class Passage: @unchecked Sendable {
    enum Way { case click(CGPoint), shortcut, key }
    typealias Leaving = @MainActor (Way, () -> Bool) -> Void
    static let patience = 0.15
    private let key: UInt64         // the flags of the key that is down all the while; 0 when dictation was left open
    private let leaving: Leaving
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var loop: CFRunLoop?
    private var over = false
    private var held = 0, longest = 0.0     // for the trace
    var summary: String? {
        lock.lock(); defer { lock.unlock() }
        return held == 0 ? nil : "passage: \(held) events waited, longest \(Int(longest * 1000)) ms"
    }

    init(without held: UInt64, leaving: @escaping Leaving) {
        key = held
        self.leaving = leaving
    }

    func start() {
        let thread = Thread { [self] in run() }     // the thread keeps this object alive until the last event
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        over = true
        if let loop { CFRunLoopStop(loop) }
    }
    private var stopped: Bool { lock.lock(); defer { lock.unlock() }; return over }

    private func run() {
        let kinds: [CGEventType] = [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                                    .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel, .keyDown]
        let mask = kinds.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        guard !stopped, let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                                  eventsOfInterest: mask, callback: { _, type, event, user in
            if let user { Unmanaged<Passage>.fromOpaque(user).takeUnretainedValue().pass(type, event) }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        tap = port
        CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0), .defaultMode)
        lock.lock(); loop = CFRunLoopGetCurrent(); lock.unlock()
        // Looked at every second too: a stop that comes before the loop runs would go unheard.
        while !stopped { CFRunLoopRunInMode(.defaultMode, 1, false) }
        CGEvent.tapEnable(tap: port, enable: false)
        CFRunLoopRunInMode(.defaultMode, 0.05, false)       // a click already in here is given back before the door closes
        CFMachPortInvalidate(port)
    }

    private func pass(_ type: CGEventType, _ event: CGEvent) {
        let key = Int(event.getIntegerValueField(.keyboardEventKeycode))
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap, !stopped { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: ask(.click(event.location))
        case .keyDown where Self.leads(key, event.flags): ask(.shortcut)
        case .keyDown where key != kVK_Escape && Live.Act(key, event.flags) != .click: ask(.key)
        default: break
        }
        Self.free(type, event, of: self.key)
    }

    // The held key is no part of what the mouse does, of Return, or of a shortcut with Command: Command-Tab with Control
    // down would be nothing at all. Control-C and Control-Tab are still what they say.
    static func free(_ type: CGEventType, _ event: CGEvent, of held: UInt64) {
        let key = Int(event.getIntegerValueField(.keyboardEventKeycode)), command = CGEventFlags.maskCommand
        guard event.flags.rawValue & held != 0, type != .keyDown || Live.Act.returns.contains(key)
            || event.flags.contains(command) && held & command.rawValue == 0 else { return }
        event.flags = CGEventFlags(rawValue: event.flags.rawValue & ~held)
    }

    // The shortcuts that lead to another window, tab, box or desktop. Not all of them, and none that may send, save or
    // copy what is in the field: that one must find the words.
    static func leads(_ key: Int, _ flags: CGEventFlags) -> Bool {
        let either = [kVK_Tab, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9].contains(key)
        let arrow = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow].contains(key)
        let command = [kVK_ANSI_Grave, kVK_ISO_Section, kVK_Space, kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket, kVK_ANSI_T, kVK_ANSI_N,
                       kVK_ANSI_W, kVK_ANSI_O, kVK_ANSI_L, kVK_ANSI_K, kVK_ANSI_F, kVK_ANSI_R, kVK_ANSI_H, kVK_ANSI_M].contains(key)
        return flags.contains(.maskCommand) && (either || command || arrow && flags.contains(.maskAlternate))
            || flags.contains(.maskControl) && (either || arrow)
    }

    // The event waits here. `leaving` runs where the rest of the app does and calls `go` just before it touches the field:
    // from then on the event waits until it is done, or the deletions would land in the next field. If the time was up
    // first, `go` says no and nothing is touched.
    private func ask(_ way: Way) {
        let turn = Turn(), done = DispatchSemaphore(value: 0), leaving = leaving, since = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.async {
            MainActor.assumeIsolated { leaving(way) { turn.take() } }
            done.signal()
        }
        if done.wait(timeout: .now() + Self.patience) == .timedOut, !turn.take() { _ = done.wait(timeout: .now() + 0.5) }
        lock.lock(); defer { lock.unlock() }
        held += 1
        longest = max(longest, ProcessInfo.processInfo.systemUptime - since)
    }

    // Whoever comes first: the field being cleared, or the event that has waited enough.
    final class Turn: @unchecked Sendable {
        private let lock = NSLock()
        private var taken = false
        func take() -> Bool {
            lock.lock(); defer { lock.unlock() }
            defer { taken = true }
            return !taken
        }
    }
}
