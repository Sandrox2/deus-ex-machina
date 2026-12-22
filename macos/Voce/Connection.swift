import Foundation

struct Connection {
    static let home = URL(string: "http://127.0.0.1:18770/")!
    static let ears = URL(string: "http://127.0.0.1:8771/")!
    static func trusted(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.scheme == "http" && url.host == "127.0.0.1" && url.port == 18770
            && url.user == nil && url.password == nil && ["/", "", "/index.html"].contains(url.path)
            && url.query == nil && url.fragment == nil
    }
    var assistant: Int?
    var pageReady = false
    var earsReady = false
    var reachable = false
    private(set) var wantsMic = false
    // Another app is capturing the microphone: treat it as a call and stay out of it.
    private(set) var busy = false
    private(set) var insisted = false
    // On a phone call this Mac's microphone is not used, so nobody else's call is in the way.
    var phone = false
    var blocked: Bool { busy && !insisted && !phone }
    var canStart: Bool { reachable && pageReady && earsReady && wantsMic && !blocked }

    mutating func microphone(inUse: Bool) -> Bool {
        let changed = inUse != busy
        busy = inUse
        if !inUse { insisted = false }
        return changed
    }
    // The user asked to listen during the call. It lasts until the call ends or the microphone is switched off.
    mutating func insist() { insisted = busy }

    // Only an explicit start while offline can bind the mic to a new session.
    mutating func requestMic(_ on: Bool) {
        if on && !reachable { assistant = nil }
        if !on { insisted = false }
        wantsMic = on
    }

    // A session the user did not choose must not inherit an open microphone. A handover is their choice:
    // they opened voice in another Claude session, so listening continues there.
    mutating func update(server: Bool, ears: Bool, pid: Int?, handover: Bool = false) -> Bool {
        let changed = server && assistant != nil && pid != assistant
        if changed && !handover { wantsMic = false }
        if server { assistant = pid }
        reachable = server
        earsReady = ears
        if !server || changed { pageReady = false }
        return changed
    }
}
