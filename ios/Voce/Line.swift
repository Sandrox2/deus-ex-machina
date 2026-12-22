import Foundation
import Synchronization

// The Mac this phone is paired with: its address in the tailnet and the secret it gave. It answers only at that address,
// only to the owner's Tailscale account and only with that secret.
struct Mac: Codable, Equatable {
    enum Answer: Equatable { case ready(call: String), unpaired, stranger, absent }
    static let cookie = "__Host-voce"
    let origin: String, secret: String

    func request(_ path: String, post body: String? = nil) -> URLRequest {
        var r = URLRequest(url: URL(string: origin + path)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        r.httpShouldHandleCookies = false
        r.setValue(origin, forHTTPHeaderField: "Origin")
        if !secret.isEmpty { r.setValue(Self.cookie + "=" + secret, forHTTPHeaderField: "Cookie") }
        if let body {
            r.httpMethod = "POST"
            r.httpBody = Data(body.utf8)
        }
        return r
    }
    // No redirects: whatever is at that address must answer by itself, the secret goes nowhere else.
    private final class Straight: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
    private static let web: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = nil
        return URLSession(configuration: c, delegate: Straight(), delegateQueue: nil)
    }()
    private func fetch(_ path: String, post body: String? = nil) async -> (Data, HTTPURLResponse)? {
        guard let (data, response) = try? await Self.web.data(for: request(path, post: body)) else { return nil }
        return (response as? HTTPURLResponse).map { (data, $0) }
    }

    func ask() async -> Answer {
        guard let (data, response) = await fetch("/stato") else { return .absent }
        if response.statusCode == 403 { return .stranger }
        guard response.statusCode == 200, let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .absent }
        return o["abbinato"] as? Bool == true ? .ready(call: o["chiamata"] as? String ?? "") : .unpaired
    }
    // Hung up while the line was down. The Mac would wait a minute for this phone: told as soon as it can be reached, it
    // goes back to its own microphone sooner. The number is that of the old call: a new one is safe.
    func goodbye(_ call: String) async {
        let limit = Date().addingTimeInterval(60)
        while Date() < limit {
            if await fetch("/riaggancia", post: call) != nil { return }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    // The code on the Mac's screen: https://<mac>.<tailnet>.ts.net:18772/#abbina=<32 hex digits>. Anything else is not ours.
    static func code(_ text: String) -> (origin: String, code: String)? {
        guard let m = text.wholeMatch(of: #/(https://(?:[a-z0-9-]+\.)+ts\.net:18772)/\#abbina=([0-9a-f]{32})/#) else { return nil }
        return (String(m.1), String(m.2))
    }
    // The answer carries the secret as a cookie, because the same door serves the page in Safari.
    static func pair(_ origin: String, _ code: String) async -> Mac? {
        guard let (_, response) = await Mac(origin: origin, secret: "").fetch("/abbina", post: code), response.statusCode == 200,
              let cookie = response.value(forHTTPHeaderField: "Set-Cookie"),
              let m = cookie.firstMatch(of: #/__Host-voce=([0-9a-f]{64})(;|$)/#) else { return nil }
        return Mac(origin: origin, secret: String(m.1))
    }
}

// One WebSocket to the Mac. What arrives is given out in order, on one queue; `send` can be called from any thread.
final class Line: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    enum Event { case open, text(String), data(Data), gone }
    private let events: @Sendable (Line, Event) -> Void
    private let waiting = Atomic<Int>(0), over = Atomic<Bool>(false), up = Atomic<Bool>(false)
    private var session: URLSession!, task: URLSessionWebSocketTask!
    var open: Bool { up.load(ordering: .acquiring) && !over.load(ordering: .acquiring) }

    init(_ mac: Mac, call: String, events: @escaping @Sendable (Line, Event) -> Void) {
        self.events = events
        super.init()
        let c = URLSessionConfiguration.ephemeral, queue = OperationQueue()
        c.httpCookieStorage = nil
        c.timeoutIntervalForRequest = 25            // the Mac says something every five seconds
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: c, delegate: self, delegateQueue: queue)
        var r = mac.request("/voce" + (call.isEmpty ? "" : "/" + call))
        r.url = URL(string: r.url!.absoluteString.replacingOccurrences(of: "http", with: "ws", options: .anchored))
        r.timeoutInterval = 25
        task = session.webSocketTask(with: r)
    }
    func start() {
        task.resume()
        next()
    }
    private func next() {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.data(let data)): events(self, .data(data)); next()
            case .success(.string(let text)): events(self, .text(text)); next()
            case .success: next()
            case .failure: end()
            }
        }
    }
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        up.store(true, ordering: .releasing)
        events(self, .open)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { end() }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }

    // Sound: five seconds behind, what is said now matters more than what was said then.
    func send(_ data: Data) {
        guard open, waiting.load(ordering: .relaxed) < 125 else { return }
        waiting.add(1, ordering: .relaxed)
        task.send(.data(data)) { [weak self] _ in self?.waiting.subtract(1, ordering: .relaxed) }
    }
    // Not sound: it goes whatever is waiting.
    func hand(_ data: Data) { task.send(.data(data)) { _ in } }
    func tell(_ message: [String: Any], then done: (@Sendable () -> Void)? = nil) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        task.send(.string(String(decoding: data, as: UTF8.self))) { _ in done?() }
    }
    // The last word, then silence. Hung up while still connecting, the Mac may have taken the call already: the line
    // opens to say goodbye, or gives up after ten seconds.
    func goodbye() {
        tell(["t": "riaggancia"]) { [weak self] in self?.end() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { [weak self] in self?.end() }
    }
    func end() {
        guard !over.exchange(true, ordering: .acquiringAndReleasing) else { return }
        task.cancel(with: .normalClosure, reason: nil)
        session.finishTasksAndInvalidate()
        events(self, .gone)
    }
}
