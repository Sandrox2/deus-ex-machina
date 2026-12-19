import Foundation

// A modifier key held alone. Dictation runs between its press and its release.
// The key also lives inside shortcuts (Control-C, Control-click, Control-Option-Space): any other key, modifier
// or mouse button while it is down means a shortcut, and a release before the threshold means a tap. Both cancel.
struct KeyHold {
    enum Event: Equatable { case begin, end, cancel }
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
    let threshold: TimeInterval
    private var since: TimeInterval?
    var holding: Bool { since != nil }

    init?(_ name: String, threshold: TimeInterval = 0.3) {
        guard let key = Self.keys[name] else { return nil }
        (code, device, generic) = key
        self.threshold = threshold
    }

    // A modifier went down or up. `changed` is its key code, `flags` the state after the change.
    mutating func modifier(_ changed: UInt16, flags: UInt64, at now: TimeInterval) -> Event? {
        if changed != code {
            guard since != nil else { return nil }
            since = nil
            return .cancel
        }
        let pressed = flags & device != 0
        if pressed && since == nil {
            if flags & Self.modifiers & ~generic != 0 { return nil }   // pressed as part of a shortcut
            since = now
            return .begin
        }
        if !pressed, let start = since {
            since = nil
            return now - start >= threshold ? .end : .cancel
        }
        return nil
    }

    // Any other key or a mouse button.
    mutating func other() -> Event? {
        guard since != nil else { return nil }
        since = nil
        return .cancel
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
