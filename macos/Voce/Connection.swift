import Foundation

struct Connection {
    static let home = URL(string: "http://127.0.0.1:8770/")!
    static func trusted(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.scheme == "http" && url.host == "127.0.0.1" && url.port == 8770
            && url.user == nil && url.password == nil && ["/", "", "/index.html"].contains(url.path)
            && url.query == nil && url.fragment == nil
    }
    var assistant: Int?
    var pageReady = false
    var earsReady = false
    var reachable = false
    private(set) var wantsMic = false
    var canStart: Bool { reachable && pageReady && earsReady && wantsMic }

    // Only an explicit start while offline can bind the mic to a new session.
    mutating func requestMic(_ on: Bool) {
        if on && !reachable { assistant = nil }
        wantsMic = on
    }

    mutating func update(server: Bool, ears: Bool, pid: Int?) -> Bool {
        let changed = server && assistant != nil && pid != assistant
        if changed { wantsMic = false }
        if server { assistant = pid }
        reachable = server
        earsReady = ears
        if !server || changed { pageReady = false }
        return changed
    }
}
