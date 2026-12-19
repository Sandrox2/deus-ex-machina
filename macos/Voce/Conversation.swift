import Foundation
import AVFoundation

@MainActor final class Conversation {
    let audio = Audio()
    private let network: URLSession
    private var running = false
    private var poll: Task<Void, Never>?
    private var delivery: Task<Void, Never>?
    private var partial: Task<Void, Never>?
    private var detector = Detector()
    private var pending = [Float]()
    private var turn = ""
    private var interrupted = false
    private var lastReply = ""
    private var echoUntil = Date.distantPast
    private var seenSamples = false
    private var lastReport = Date.distantPast
    var onState: ((String,Double) -> Void)?
    var onLine: ((String,String) -> Void)?
    var onError: ((String) -> Void)?
    var onReady: (() -> Void)?
    var onPartial: ((String) -> Void)?
    var onTarget: ((String) -> Void)?    // what a command is acting on, said before the phrase is over
    var onDevice: ((String) -> Void)?
    private var lastSignal = Date()
    // Buffers keep arriving but every sample is zero: the input is dead even though the engine runs.
    private var deaf: Bool { Date().timeIntervalSince(lastSignal) > 6 }

    init() {
        let c = URLSessionConfiguration.ephemeral
        c.connectionProxyDictionary = [:]
        c.urlCache = nil
        network = URLSession(configuration:c)
    }
    func start() throws {
        audio.onSamples = { [weak self] in self?.receive($0) }
        audio.onOutput = { [weak self] on in
            guard let self, self.running else { return }
            if !on { self.echoUntil = Date().addingTimeInterval(0.25) }
            self.report()
        }
        audio.onFailure = { [weak self] in self?.onError?($0) }
        audio.onChange = { [weak self] in self?.report() }
        audio.onDevice = { [weak self] in self?.onDevice?($0) }
        running = true
        lastSignal = Date()
        try audio.start()
        poll = Task { [weak self] in await self?.responses() }
    }
    func stop() {
        running = false
        poll?.cancel()
        partial?.cancel()
        delivery?.cancel()
        network.invalidateAndCancel()
        audio.stop()
    }
    private func report() {
        onState?(audio.settling ? "switch" : audio.playing ? "output" : detector.speaking ? "input"
                 : deaf ? "deaf" : "ready", detector.level)
    }
    private func receive(_ samples: [Float]) {
        guard running else { return }
        if !seenSamples { seenSamples = true; report(); onReady?() }
        pending.append(contentsOf:samples)
        while pending.count >= 320 {
            let frame = Array(pending.prefix(320))
            pending.removeFirst(320)
            let events = detector.push(frame, output:audio.playing)
            if detector.level > 0.000001 || audio.playing { lastSignal = Date() }
            for event in events {
                switch event {
                case .begin(let talking):
                    turn = UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
                    interrupted = talking || Date() < echoUntil
                    if talking { audio.silence() }
                case .partial(let samples):
                    if partial == nil && !interrupted && delivery == nil { prepare(samples, turn) }
                case .pause(let samples):
                    if partial == nil && !interrupted && delivery == nil { prepare(samples, turn, pause: true) }
                case .end(let samples):
                    finish(samples, turn, interrupted)
                }
            }
        }
        if Date().timeIntervalSince(lastReport) > 0.075 { lastReport = Date(); report() }
    }

    private func post(_ path: String, data: Data, voice: Bool = false) async throws -> [String:Any] {
        try Task.checkCancellation()
        guard running else { throw CancellationError() }
        let base = voice ? Connection.home : URL(string:"http://127.0.0.1:8771/")!
        var request = URLRequest(url:base.appendingPathComponent(path),timeoutInterval:15)
        request.httpMethod = "POST"
        request.setValue("http://127.0.0.1:18770",forHTTPHeaderField:"Origin")
        request.httpBody = data
        let (body,response) = try await network.data(for:request)
        try Task.checkCancellation()
        guard running, response.url == request.url, (response as? HTTPURLResponse)?.statusCode == 200,
              let result = try JSONSerialization.jsonObject(with:body) as? [String:Any]
        else { throw Audio.AudioError.badResponse }
        return result
    }
    private func prepare(_ samples:[Float], _ id:String, pause:Bool = false) {
        partial = Task {
            defer { if id == turn { partial = nil } }
            guard let value = try? await post("live/\(id)/\(pause ? "pausa" : "parziale")",data:samples.withUnsafeBytes { Data($0) }),
                  id == turn else { return }
            // The first command of the phrase has already run: show it even if the phrase has just ended.
            if let target = value["bersaglio"] as? String, !target.isEmpty { onTarget?(target); return }
            guard detector.speaking else { return }
            if let text = value["testo"] as? String, !text.isEmpty { onPartial?(text) }
            if let text = value["testo"] as? String, text.lowercased().contains("apri note") { detector.dictating = true }
            if let warning = value["avviso"] as? String { onError?(warning) }
        }
    }

    private var deliveryID = 0
    private func finish(_ samples:[Float], _ id:String, _ overlap:Bool) {
        let previous = delivery, lastPartial = partial, reply = lastReply
        partial = nil
        deliveryID += 1
        let sequence = deliveryID
        delivery = Task {
            defer { if sequence == deliveryID { delivery = nil } }
            await previous?.value
            await lastPartial?.value
            guard running else { return }
            do {
                var value = try await post(overlap ? "prova" : "live/\(id)/fine",
                                           data:samples.withUnsafeBytes { Data($0) })
                if let warning = value["avviso"] as? String, !warning.isEmpty { onError?(warning) }
                guard let text = value["testo"] as? String, !text.isEmpty else { onPartial?(""); return }
                if overlap && Detector.echo(text, reply) { onPartial?(""); return }
                onLine?("Tu",text)
                if let target = value["bersaglio"] as? String, !target.isEmpty { onTarget?(target) }
                let packet = try JSONSerialization.data(withJSONObject:["testo":text])
                if overlap {
                    value = try await post("comando",data:packet)
                    if let warning = value["avviso"] as? String, !warning.isEmpty { onError?(warning) }
                }
                if value["gestita"] as? Bool != true {
                    _ = try await post("richiesta",data:packet,voice:true)
                }
            } catch {
                if running { onError?("Verifica la connessione vocale") }
            }
        }
    }

    // Escape twice: the reply stops, the phrase being said is dropped and Claude is told to stop.
    func halt() {
        audio.silence()
        partial?.cancel()
        partial = nil
        let id = turn
        Task {
            if !id.isEmpty { _ = try? await post("live/\(id)/stop",data:Data()) }
            if let packet = try? JSONSerialization.data(withJSONObject:["testo":"Fermati."]) {
                _ = try? await post("richiesta",data:packet,voice:true)
            }
        }
    }

    private func responses() async {
        while running && !Task.isCancelled {
            do {
                let url = Connection.home.appendingPathComponent("risposta")
                let (data,reply) = try await network.data(from:url)
                guard running, !Task.isCancelled else { return }
                guard reply.url == url, (reply as? HTTPURLResponse)?.statusCode == 200,
                    let item = try JSONSerialization.jsonObject(with:data) as? [String:Any] else {
                    throw Audio.AudioError.badResponse
                }
                guard let text = item["testo"] as? String, !text.isEmpty else { continue }
                // Someone is talking: hold the answer for the next pause instead of dropping it unheard.
                var waited = 0
                while running && !Task.isCancelled && (detector.speaking || audio.settling) && waited < 300 {
                    try await Task.sleep(nanoseconds:50_000_000)
                    waited += 1
                }
                guard running, !Task.isCancelled else { return }
                if detector.speaking || audio.settling { onLine?("Claude (non detta)",text); continue }
                onLine?("Claude",text)
                lastReply = text
                audio.speak(text)
                while running && audio.playing { try await Task.sleep(nanoseconds:50_000_000) }
            } catch {
                if !running || Task.isCancelled { return }
                try? await Task.sleep(nanoseconds:500_000_000)
            }
        }
    }
}
