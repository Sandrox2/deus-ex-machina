import CryptoKit
import Foundation
import Network

// What a caller sends first. The only legitimate caller is a browser behind `tailscale serve`, so anything odd is
// refused instead of being interpreted.
struct PhoneRequest {
    let method: String
    let path: String
    let headers: [String: String]
    // A header read here must appear once: two copies are how a proxy and a server end up reading different requests.
    private static let single: Set<String> = ["host", "origin", "cookie", "content-length", "transfer-encoding",
                                              "tailscale-user-login", "upgrade", "connection",
                                              "sec-websocket-key", "sec-websocket-version"]

    init?(_ head: Data) {
        guard head.count <= PhoneServer.headLimit, let text = String(data: head, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard first.count == 3, first[2] == "HTTP/1.1", ["GET", "POST"].contains(first[0]), first[1].hasPrefix("/")
        else { return nil }
        method = String(first[0])
        path = String(first[1].prefix { $0 != "?" })
        var found = [String: String]()
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex,
                  !line.contains("\n"), !line.contains("\r"), !line.contains("\0") else { return nil }
            let name = line[..<colon].lowercased()
            guard !name.contains(" "), !name.contains("\t") else { return nil }
            if found[name] != nil && Self.single.contains(name) { return nil }
            found[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        headers = found
    }
}

// Who may come in. Three locks: the Tailscale account that owns this Mac, the exact address of the page, and a secret
// held only by a phone that was paired from this Mac's own screen.
struct PhoneGate {
    var origin = ""             // https://<this Mac>.<tailnet>.ts.net:18772
    var login = ""              // tailscale serve writes it on every request and overwrites whatever a caller sent
    var phones = Set<String>()  // SHA-256 of each paired phone's secret, in hex
    static let cookie = "__Host-voce"

    var host: String { origin.components(separatedBy: "://").last ?? "" }
    func expected(_ r: PhoneRequest) -> Bool {
        !origin.isEmpty && !login.isEmpty && r.headers["host"] == host && r.headers["tailscale-user-login"] == login
    }
    // A page of another site open in the same browser can reach this address too: only ours may act.
    func samePage(_ r: PhoneRequest) -> Bool { r.headers["origin"] == origin }
    func paired(_ r: PhoneRequest) -> Bool {
        for pair in (r.headers["cookie"] ?? "").split(separator: ";") {
            let parts = pair.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            if parts.count == 2, parts[0] == Self.cookie { return phones.contains(Self.digest(String(parts[1]))) }
        }
        return false
    }
    static func digest(_ secret: String) -> String {
        SHA256.hash(data: Data(secret.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func secret(bytes: Int = 32) -> String {
        SymmetricKey(size: SymmetricKeySize(bitCount: bytes * 8)).withUnsafeBytes { raw in
            raw.map { String(format: "%02x", $0) }.joined()
        }
    }
}

// Frames from the browser. Size limits first, then content: nothing here grows with what the other side claims.
struct WebSocketReader {
    enum Message: Equatable { case text(String), data(Data), ping(Data), close }
    struct Broken: Error {}
    static let limit = 65536
    private var buffer = [UInt8]()
    private var kind: UInt8 = 0
    private var whole = [UInt8]()

    mutating func push(_ bytes: Data) throws -> [Message] {
        buffer.append(contentsOf: bytes)
        var out = [Message]()
        var at = 0
        while buffer.count - at >= 2 {
            let first = buffer[at], second = buffer[at + 1]
            // A browser always masks. The reserved bits belong to extensions, and none was agreed.
            guard first & 0x70 == 0, second & 0x80 != 0 else { throw Broken() }
            let op = first & 0x0f, last = first & 0x80 != 0
            var size = Int(second & 0x7f), head = 2
            if size == 126 {
                guard buffer.count - at >= 4 else { break }
                size = Int(buffer[at + 2]) << 8 | Int(buffer[at + 3])
                head = 4
            } else if size == 127 {
                guard buffer.count - at >= 10 else { break }
                size = 0
                for i in 2..<10 {
                    size = size << 8 | Int(buffer[at + i])
                    guard size <= Self.limit else { throw Broken() }
                }
                head = 10
            }
            guard size <= Self.limit, op < 8 || (last && size <= 125) else { throw Broken() }
            guard buffer.count - at >= head + 4 + size else { break }
            let mask = at + head, start = mask + 4
            var body = Array(buffer[start..<start + size])
            for i in body.indices { body[i] ^= buffer[mask + (i & 3)] }
            at = start + size
            switch op {
            case 0x0:
                guard kind != 0, whole.count + size <= Self.limit else { throw Broken() }
                whole += body
            case 0x1, 0x2:
                guard kind == 0 else { throw Broken() }
                kind = op
                whole = body
            case 0x8: out.append(.close)
            case 0x9: out.append(.ping(Data(body)))
            case 0xA: break
            default: throw Broken()
            }
            if op < 8 && last {
                if kind == 1 {
                    guard let text = String(bytes: whole, encoding: .utf8) else { throw Broken() }
                    out.append(.text(text))
                } else { out.append(.data(Data(whole))) }
                kind = 0
                whole = []
            }
        }
        buffer.removeFirst(at)
        return out
    }

    static func frame(_ op: UInt8, _ body: Data) -> Data {
        var out = Data([0x80 | op])
        if body.count < 126 { out.append(UInt8(body.count)) }
        else if body.count < 65536 { out.append(contentsOf: [126, UInt8(body.count >> 8), UInt8(body.count & 0xff)]) }
        else {
            out.append(127)
            for shift in stride(from: 56, through: 0, by: -8) { out.append(UInt8((body.count >> shift) & 0xff)) }
        }
        out.append(body)
        return out
    }
}

// One open WebSocket. Every method and callback runs on the server's queue.
final class PhoneSocket: @unchecked Sendable {
    let screen: Bool
    let call: String?                        // the call it belongs to; nil for a tap on "Chiama il Mac"
    var onText: ((String) -> Void)?
    var onData: ((Data) -> Void)?
    var onClose: (() -> Void)?
    var onEnd: (() -> Void)?                 // the same moment, for whoever feeds this line
    private(set) var closed = false
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var reader = WebSocketReader()
    private var heard = DispatchTime.now()

    init(_ connection: NWConnection, screen: Bool, call: String?, queue: DispatchQueue) {
        self.connection = connection
        self.screen = screen
        self.call = call
        self.queue = queue
    }
    func open(_ rest: Data) {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.end()
            default: break
            }
        }
        if !rest.isEmpty { take(rest) }
        read()
        beat()
    }
    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty { self.take(data) }
            if done || error != nil { self.end() } else if !self.closed { self.read() }
        }
    }
    private func take(_ data: Data) {
        heard = .now()
        guard let messages = try? reader.push(data) else { return close() }
        for message in messages where !closed {
            switch message {
            case .text(let text): onText?(text)
            case .data(let data): onData?(data)
            case .ping(let data): put(0xA, data)
            case .close: close()
            }
        }
    }
    // The browser answers a ping by itself. A line gone silent for twenty seconds is not coming back.
    private func beat() {
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, !self.closed else { return }
            if DispatchTime.now().uptimeNanoseconds - self.heard.uptimeNanoseconds > 20_000_000_000 { return self.end() }
            self.put(0x9, Data())
            self.beat()
        }
    }
    private func put(_ op: UInt8, _ body: Data) {
        guard !closed else { return }
        connection.send(content: WebSocketReader.frame(op, body), completion: .contentProcessed { [weak self] error in
            if error != nil { self?.end() }
        })
    }
    func later(_ work: @escaping (PhoneSocket) -> Void) { queue.async { if !self.closed { work(self) } } }
    func send(_ text: String) { put(0x1, Data(text.utf8)) }
    func send(_ data: Data) { put(0x2, data) }
    func close() {
        guard !closed else { return }
        connection.send(content: WebSocketReader.frame(0x8, Data([0x03, 0xe8])), completion: .contentProcessed { [connection] _ in
            connection.cancel()
        })
        end(cancel: false)
    }
    private func end(cancel: Bool = true) {
        guard !closed else { return }
        closed = true
        if cancel { connection.cancel() }
        onClose?()
        onEnd?()
        onText = nil
        onData = nil
        onClose = nil
        onEnd = nil
    }
}

// The page and its two lines, voice and picture. It listens on 127.0.0.1 only: `tailscale serve` is the way in, it
// carries HTTPS and says who is calling. No other address of this Mac answers, at home or outside.
final class PhoneServer: @unchecked Sendable {
    // Not a port Tailscale Funnel can publish (443, 8443, 10000): this page cannot end up on the open internet.
    static let port: UInt16 = 18772
    static let headLimit = 16384
    let queue = DispatchQueue(label: "voce.phone")
    var gate = PhoneGate()
    var files: [String: (type: String, data: Data)] = [:]
    var code: (text: String, until: DispatchTime)?   // shown on this Mac's screen, good once
    var onPaired: ((String) -> Void)?                // SHA-256 of the new phone's secret, to remember
    var onSocket: ((PhoneSocket) -> Void)?
    var onHangUp: ((String) -> Void)?                // the call to end, from a page that had no line to say it on
    var onLost: (() -> Void)?                        // the port was ours and is not any more
    var call: String?                                // the one that is on
    var patience = 8.0                               // seconds to say what it wants
    private var listener: NWListener?
    private var held = false                         // the port is ours
    private var asked = [(Bool) -> Void]()           // who is waiting to know whether it is
    private var tries = 0
    private var waiting = [ObjectIdentifier: NWConnection]()   // connections that have not become a WebSocket

    // `ready` tells whether the port is ours now. A Voce that is closing can keep it for a moment, so it tries for three seconds.
    func start(port: UInt16 = PhoneServer.port, ready: @escaping (Bool) -> Void) {
        queue.async { [self] in
            if held { return ready(true) }
            asked.append(ready)
            if asked.count == 1 { tries = 5; listen(port) }
        }
    }
    private func listen(_ port: UInt16) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        parameters.allowLocalEndpointReuse = true
        guard let next = try? NWListener(using: parameters) else { return settle(false) }
        next.newConnectionHandler = { [weak self] in self?.accept($0) }
        next.stateUpdateHandler = { [weak self, weak next] state in
            if let self, let next, self.listener === next { self.changed(state, port) }
        }
        listener = next
        next.start(queue: queue)
    }
    func changed(_ state: NWListener.State, _ port: UInt16) {
        switch state {
        case .ready:
            held = true
            settle(true)
        case .failed, .waiting, .cancelled:
            listener?.cancel()
            listener = nil
            tries -= 1
            if !held && tries > 0 {
                return queue.asyncAfter(deadline: .now() + 0.6) { [self] in if listener == nil && !asked.isEmpty { listen(port) } }
            }
            Trace.write("phone server: \(state)")
            let lost = held
            held = false
            if lost { onLost?() } else { settle(false) }
        default: break
        }
    }
    private func settle(_ yes: Bool) {
        let all = asked
        asked = []
        all.forEach { $0(yes) }
    }
    func stop() {
        queue.async { [self] in
            listener?.cancel()
            listener = nil
            held = false
            settle(false)
            waiting.values.forEach { $0.cancel() }
            waiting = [:]
        }
    }

    private func accept(_ c: NWConnection) {
        guard waiting.count < 24 else { return c.cancel() }
        let id = ObjectIdentifier(c)
        waiting[id] = c
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.waiting[id] = nil
            default: break
            }
        }
        c.start(queue: queue)
        read(c, Data())
        queue.asyncAfter(deadline: .now() + patience) { [weak self] in self?.waiting[id]?.cancel() }
    }
    private func read(_ c: NWConnection, _ before: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: Self.headLimit) { [weak self] data, _, done, error in
            guard let self else { return }
            let all = before + (data ?? Data())
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else {
                if done || error != nil || all.count > Self.headLimit { c.cancel() } else { self.read(c, all) }
                return
            }
            guard let request = PhoneRequest(Data(all[..<end.lowerBound])), request.headers["transfer-encoding"] == nil,
                  let size = Int(request.headers["content-length"] ?? "0"), (0...1024).contains(size)
            else { return self.reply(c, 400) }
            self.body(c, request, Data(all[end.upperBound...]), size)
        }
    }
    private func body(_ c: NWConnection, _ request: PhoneRequest, _ got: Data, _ size: Int) {
        if got.count >= size { return route(c, request, got) }
        c.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] data, _, done, error in
            guard let self, let data, !data.isEmpty, error == nil else { return c.cancel() }
            self.body(c, request, got + data, size)
        }
    }

    private func route(_ c: NWConnection, _ request: PhoneRequest, _ body: Data) {
        guard gate.expected(request) else { return reply(c, 403) }
        switch (request.method, request.path) {
        case ("GET", "/stato"):
            let paired = gate.paired(request)
            reply(c, 200, "application/json", Data("{\"abbinato\":\(paired),\"chiamata\":\"\(paired ? call ?? "" : "")\"}".utf8))
        case ("POST", "/abbina"):
            guard gate.samePage(request), let code, DispatchTime.now() < code.until,
                  String(data: body, encoding: .utf8) == code.text else { return reply(c, 403) }
            self.code = nil
            let secret = PhoneGate.secret(), digest = PhoneGate.digest(secret)
            gate.phones.insert(digest)
            onPaired?(digest)
            // Safari keeps it, the page's own code cannot read it, and no other site can make Safari send it. Other ports
            // of this Mac's name do receive it: a cookie knows nothing about ports.
            reply(c, 200, "application/json", Data("{\"abbinato\":true}".utf8),
                  ["Set-Cookie: \(PhoneGate.cookie)=\(secret); Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=34560000"])
        case ("POST", "/riaggancia"):
            guard gate.samePage(request), gate.paired(request) else { return reply(c, 403) }
            guard let call, body == Data(call.utf8) else { return reply(c, 409) }
            onHangUp?(call)
            reply(c, 200, "application/json", Data("{}".utf8))
        case ("GET", let path) where path == "/voce" || path.hasPrefix("/voce/") || path.hasPrefix("/schermo/"):
            guard gate.samePage(request), gate.paired(request) else { return reply(c, 403) }
            // Only a tap on the page starts a call. A line that comes back, and the picture, belong to the one that is
            // on: a phone in a pocket must not open the microphone again after the Mac has hung up.
            guard path == "/voce" || call.map({ ["/voce/" + $0, "/schermo/" + $0].contains(path) }) == true else { return reply(c, 409) }
            upgrade(c, request, body)
        case ("GET", let path):
            guard let file = files[path == "/" ? "/phone.html" : path] else { return reply(c, 404) }
            reply(c, 200, file.type, file.data)
        default: reply(c, 404)
        }
    }

    private func upgrade(_ c: NWConnection, _ request: PhoneRequest, _ rest: Data) {
        guard request.headers["upgrade"]?.lowercased() == "websocket",
              request.headers["connection"]?.lowercased().contains("upgrade") == true,
              request.headers["sec-websocket-version"] == "13",
              let key = request.headers["sec-websocket-key"], Data(base64Encoded: key)?.count == 16
        else { return reply(c, 400) }
        let answer = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)))
            .base64EncodedString()
        let head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Accept: \(answer)\r\n\r\n"
        waiting[ObjectIdentifier(c)] = nil
        c.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
        let socket = PhoneSocket(c, screen: request.path.hasPrefix("/schermo"), call: request.path == "/voce" ? nil : call, queue: queue)
        onSocket?(socket)
        socket.open(rest)
    }

    private func reply(_ c: NWConnection, _ code: Int, _ type: String = "text/plain", _ body: Data = Data(),
                       _ more: [String] = []) {
        let name = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 409: "Conflict"][code] ?? "Error"
        // The page loads nothing from outside, runs no inline code and cannot be framed.
        let policy = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; media-src blob: mediastream:; "
            + "connect-src 'self' \(gate.origin.replacingOccurrences(of: "http", with: "ws", options: .anchored)); "
            + "base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
        let head = ["HTTP/1.1 \(code) \(name)", "Content-Type: \(type)", "Content-Length: \(body.count)",
                    "Connection: close", "Cache-Control: no-store", "X-Content-Type-Options: nosniff",
                    "Referrer-Policy: no-referrer", "Content-Security-Policy: \(policy)",
                    "Permissions-Policy: microphone=(self), camera=(), geolocation=()"] + more
        c.send(content: Data((head.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body,
               completion: .contentProcessed { _ in c.cancel() })
    }
}
