import AVFoundation
import Foundation

final class InputConverter {
    let output = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
    let converter: AVAudioConverter
    init?(_ source: AVAudioFormat) {
        guard source.sampleRate > 0, source.channelCount > 0,
              let converter = AVAudioConverter(from: source, to: output) else { return nil }
        // Voice processing exposes the built-in microphone as a discrete multichannel stream (9 channels on
        // a MacBook Pro). The default mapping to mono yields silence, so read the processed first channel.
        if source.channelCount > 1 { converter.channelMap = [0] }
        self.converter = converter
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let capacity = AVAudioFrameCount(ceil(16000 * Double(buffer.frameLength) / buffer.format.sampleRate)) + 128
        guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return [] }
        var once = true
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, flag in
            if !once { flag.pointee = .noDataNow; return nil }
            once = false
            flag.pointee = .haveData
            return buffer
        }
        guard status != .error, let floats = out.floatChannelData, out.frameLength > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: floats[0], count: Int(out.frameLength)))
    }
}

@MainActor final class Audio {
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
    private var installed = false
    private var generation = 0
    private var pending = 0
    private var fallback: AVAudioPlayer?
    private var task: Task<Void, Never>?
    private let network = URLSession(configuration: .ephemeral)
    private var speakID = 0
    private(set) var playing = false
    var onOutput: ((Bool) -> Void)?
    var onFailure: ((String) -> Void)?
    var onSamples: (([Float]) -> Void)?
    var lastFrame = Date.distantPast
    private(set) var echoCancellation = false

    func start() throws {
        let mic = engine.inputNode
        guard mic.inputFormat(forBus: 0).sampleRate > 0 else { throw AudioError.noInput }
        do { try mic.setVoiceProcessingEnabled(true); echoCancellation = mic.isVoiceProcessingEnabled }
        catch { echoCancellation = false }
        let source = mic.outputFormat(forBus: 0)
        guard let converter = InputConverter(source) else { throw AudioError.noInput }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        generation += 1
        let turn = generation
        lastFrame = Date()
        mic.installTap(onBus: 0, bufferSize: 1024, format: source) { [weak self] buffer, _ in
            let samples = converter.convert(buffer)
            guard !samples.isEmpty else { return }
            DispatchQueue.main.async {
                guard let self, self.generation == turn else { return }
                self.lastFrame = Date()
                self.onSamples?(samples)
            }
        }
        installed = true
        engine.prepare()
        try engine.start()
    }

    enum AudioError: Error { case noInput, badResponse, noSound }
    func stop() {
        generation += 1
        silence()
        if installed { engine.inputNode.removeTap(onBus: 0); installed = false }
        engine.stop()
    }
    func silence() {
        speakID += 1
        task?.cancel()
        task = nil
        fallback?.stop()
        fallback = nil
        if player.engine != nil { player.stop() }
        pending = 0
        if playing { playing = false; onOutput?(false) }
    }
    func speak(_ text: String) {
        silence()
        let id = speakID
        playing = true
        onOutput?(true)
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.stream(text, id)
            } catch {
                guard self.speakID == id, !Task.isCancelled else { return }
                self.player.stop()
                do { try await self.whole(text, id) }
                catch {
                    if self.speakID == id && !Task.isCancelled {
                        self.onFailure?("Audio non disponibile")
                    }
                }
            }
            if self.speakID == id {
                self.playing = false
                self.onOutput?(false)
                self.task = nil
            }
        }
    }

    func request(_ path: String, _ text: String) throws -> URLRequest {
        var req = URLRequest(url: Connection.home.appendingPathComponent(path), timeoutInterval: 12)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["testo": text])
        return req
    }

    static func pcm(_ bytes: [UInt8], format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(bytes.count / 2)
        guard frames > 0, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let dst = out.floatChannelData?[0] else { return nil }
        out.frameLength = frames
        for i in 0..<Int(frames) {
            let sample = UInt16(bytes[2*i]) | (UInt16(bytes[2*i+1]) << 8)
            dst[i] = Float(Int16(bitPattern: sample)) / 32768
        }
        return out
    }

    func schedule(_ bytes: [UInt8], _ id: Int) {
        guard id == speakID, let buffer = Self.pcm(bytes, format: format) else { return }
        pending += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.speakID == id else { return }
                self.pending -= 1
            }
        }
        if !player.isPlaying && engine.isRunning { player.play() }
    }

    func stream(_ text: String, _ id: Int) async throws {
        let (bytes, response) = try await network.bytes(for: request("tts_flusso", text))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AudioError.badResponse }
        var packet = [UInt8]()
        var count = 0
        for try await byte in bytes {
            packet.append(byte)
            if packet.count == 2400 {
                guard id == speakID, !Task.isCancelled else { return }
                schedule(packet, id)
                count += packet.count
                packet.removeAll(keepingCapacity: true)
                await Task.yield()
            }
        }
        guard id == speakID else { return }
        if packet.count >= 2 { schedule(packet, id); count += packet.count }
        guard count > 0 else { throw AudioError.noSound }
        let deadline = Date().addingTimeInterval(Double(count) / 48000 + 2)
        while pending > 0 && id == speakID {
            if Date() > deadline { throw AudioError.noSound }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func whole(_ text: String, _ id: Int) async throws {
        let (data, response) = try await network.data(for: request("tts", text))
        guard id == speakID, !Task.isCancelled else { return }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AudioError.badResponse }
        let full = try AVAudioPlayer(data: data)
        fallback = full
        guard full.play() else { throw AudioError.noSound }
        while full.isPlaying && id == speakID { try await Task.sleep(nanoseconds: 50_000_000) }
    }
}
