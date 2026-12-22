import Foundation

// A modifier key used alone starts dictation, in two ways:
// held, speak, released: dictation runs between the press and the release;
// tapped twice: dictation stays open, hands free, until the key is tapped once more (Escape discards it).
// The key also lives inside shortcuts (Control-C, Control-click, Control-Option-Space): another key, modifier or mouse
// button right after the press means a shortcut, and a single short tap means nothing. Both cancel. Once it is `sure`
// that somebody is dictating, the user can click, type and change window: only Escape cancels.
struct KeyHold {
    enum Event: Equatable { case begin, end, cancel, latch }
    // Virtual key code, the device bit that tells left from right, and the generic modifier bit.
    static let keys: [String: (code: UInt16, device: UInt64, generic: UInt64)] = [
        "leftControl": (59, 0x1, 0x40000), "rightControl": (62, 0x2000, 0x40000),
        "leftOption": (58, 0x20, 0x80000), "rightOption": (61, 0x40, 0x80000),
        "leftCommand": (55, 0x8, 0x100000), "rightCommand": (54, 0x10, 0x100000),
        "fn": (63, 0x800000, 0x800000)]
    static let modifiers: UInt64 = 0x20000 | 0x40000 | 0x80000 | 0x100000   // shift, control, option, command

    let code: UInt16
    let device: UInt64
    let generic: UInt64
    let threshold: TimeInterval          // held at least this long: a dictation; less: a tap
    let doubleTap: TimeInterval = 0.4    // from the end of the first tap to the second press
    static let certain: TimeInterval = 1 // held for this long: no shortcut takes that much
    private var since: TimeInterval?
    private var tapped: TimeInterval?
    private(set) var latched = false
    private var closing = false          // the key is down again while latched: its lone release ends the dictation
    var holding: Bool { since != nil }
    var flags: UInt64 { device | generic }
    func held(at now: TimeInterval) -> TimeInterval { since.map { now - $0 } ?? 0 }

    init?(_ name: String, threshold: TimeInterval = 0.3) {
        guard let key = Self.keys[name] else { return nil }
        (code, device, generic) = key
        self.threshold = threshold
    }

    // A modifier went down or up. `changed` is its key code, `flags` the state after the change.
    mutating func modifier(_ changed: UInt16, flags: UInt64, at now: TimeInterval, sure: Bool = false) -> Event? {
        if changed != code {
            if latched { closing = false; return nil }
            guard since != nil, !sure else { return nil }
            since = nil
            tapped = nil
            return .cancel
        }
        let pressed = flags & device != 0
        let alone = flags & Self.modifiers & ~generic == 0
        if latched {
            if pressed { closing = alone; return nil }
            guard closing else { return nil }
            closing = false
            latched = false
            return .end
        }
        if pressed && since == nil {
            guard alone else { return nil }   // pressed as part of a shortcut
            since = now
            return .begin
        }
        if !pressed, let start = since {
            since = nil
            if now - start >= threshold { tapped = nil; return .end }
            if let before = tapped, start - before <= doubleTap {
                tapped = nil
                latched = true
                return .latch                 // second tap: the recording begun at its press goes on
            }
            tapped = now
            return .cancel
        }
        return nil
    }

    // Any other key or a mouse button. Only Escape stops a dictation left open, or one that is surely going on.
    mutating func other(escape: Bool = false, sure: Bool = false) -> Event? {
        if latched {
            closing = false
            guard escape else { return nil }
            latched = false
            return .cancel
        }
        tapped = nil
        guard since != nil, escape || !sure else { return nil }
        since = nil
        return .cancel
    }

    mutating func reset() { since = nil; tapped = nil; latched = false; closing = false }
}

// The same key while a conversation is on. Held: heard only until the release. Tapped once: from now on Voce listens
// only while the key is held. Tapped twice: it listens all the time again. A shortcut (Control-C) changes nothing.
struct PushToTalk {
    enum Action: Equatable { case press, send, drop }
    var on = false
    // `tap`: a .cancel that is the key's own short press, not a shortcut or a click.
    mutating func receive(_ event: KeyHold.Event, tap: Bool) -> Action {
        switch event {
        case .begin: return .press
        case .end: on = true; return .send
        case .latch: on = false; return .drop
        case .cancel: if tap { on = true }; return .drop
        }
    }
}

// Escape twice within a second: stop. Three presses are one stop and the start of a new pair.
struct DoubleEscape {
    private var last: TimeInterval?
    mutating func press(at now: TimeInterval) -> Bool {
        if let before = last, now - before <= 1 { last = nil; return true }
        last = now
        return false
    }
}
