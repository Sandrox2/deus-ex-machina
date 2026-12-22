import AVFoundation
import CoreAudio
import Foundation

final class InputConverter {
    static let output = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
    private var converter: AVAudioConverter
    private var source: AVAudioFormat
    init?(_ source: AVAudioFormat) {
        guard let converter = Self.make(source) else { return nil }
        self.converter = converter
        self.source = source
    }

    static func make(_ source: AVAudioFormat) -> AVAudioConverter? {
        guard source.sampleRate > 0, source.channelCount > 0,
              let converter = AVAudioConverter(from: source, to: output) else { return nil }
        // Voice processing exposes the built-in microphone as a discrete multichannel stream (9 channels on
        // a MacBook Pro). The default mapping to mono yields silence, so read the processed first channel.
        if source.channelCount > 1 { converter.channelMap = [0] }
        return converter
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> [Float] {
        // Bluetooth headsets change rate and channels while they switch profile. Follow the buffers that arrive.
        if buffer.format != source {
            guard let next = Self.make(buffer.format) else { return [] }
            converter = next
            source = buffer.format
        }
        let capacity = AVAudioFrameCount(ceil(16000 * Double(buffer.frameLength) / buffer.format.sampleRate)) + 128
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.output, frameCapacity: capacity) else { return [] }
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

// Technical trace only: formats, device changes and error codes. Never transcripts, text or audio.
enum Trace {
    // The tests, which are not an app, keep their lines out of the app's log.
    static let file = Bundle.main.bundleIdentifier == nil
        ? FileManager.default.temporaryDirectory.appendingPathComponent("voce-tests.log")
        : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/com.lemons.voce/audio.log")
    static func write(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        guard let data = (stamp + " " + line + "\n").data(using: .utf8) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        if size > 200_000 { try? FileManager.default.removeItem(at: file) }
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile(); handle.write(data); try? handle.close()
        } else { try? data.write(to: file) }
    }
}

enum MicrophoneUse {
    // Speech services of macOS keep the microphone open without being a call.
    static let ignored = ["com.apple.corespeech", "com.apple.assistant", "com.apple.siri",
                          "com.apple.SpeechRecognitionCore", "com.apple.speech"]

    static func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, UnsafeMutableRawPointer($0)) == noErr
        }
    }

    // Other processes capturing audio now, as (pid, bundle identifier). Needs macOS 14: empty before.
    static func others() -> [(pid: pid_t, bundle: String)] {
        guard #available(macOS 14.0, *) else { return [] }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return [] }
        var found = [(pid: pid_t, bundle: String)]()
        for object in objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.size) {
            var running: UInt32 = 0
            var pid: pid_t = 0
            guard read(object, kAudioProcessPropertyIsRunningInput, &running), running != 0,
                  read(object, kAudioProcessPropertyPID, &pid), pid != getpid() else { continue }
            var name: Unmanaged<CFString>?
            let bundle = read(object, kAudioProcessPropertyBundleID, &name) ? (name?.takeRetainedValue() as String? ?? "") : ""
            if !ignored.contains(where: { bundle.hasPrefix($0) }) { found.append((pid, bundle)) }
        }
        return found
    }
}

// Where a conversation listens and speaks: this Mac (Audio) or a phone on the line (PhoneAudio).
@MainActor protocol AudioPort: AnyObject {
    var onSamples: (([Float]) -> Void)? { get set }      // 16 kHz mono
    var onOutput: ((Bool) -> Void)? { get set }
    var onFailure: ((String) -> Void)? { get set }
    var onChange: (() -> Void)? { get set }
    var onDevice: ((String) -> Void)? { get set }
    var playing: Bool { get }
    var settling: Bool { get }
    var away: Bool { get }                               // nobody can hear for a while: what there is to say waits
    var lastFrame: Date { get }
    var floor: Float { get }                             // quieter than this it is not speech, whatever the detector thinks
    func start() throws
    func stop()
    func silence()
    func speak(_ text: String)
    func pause()        // something was heard over the reply: stop, but it may turn out not to be a person
    func again()        // it was not: take the reply up again
    func accepts(_ text: String, _ samples: [Float], over: Bool) -> Bool    // whether someone really said this
}
extension AudioPort {
    var floor: Float { 0 }
    var away: Bool { false }
    func pause() { silence() }
    func again() {}
    func accepts(_ text: String, _ samples: [Float], over: Bool) -> Bool { true }
}

@MainActor final class Audio: AudioPort {
    private(set) var engine = AVAudioEngine()
    private(set) var player = AVAudioPlayerNode()
    let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
    private var installed = false
    private var running = false
    private var observer: NSObjectProtocol?
    private var restart: Task<Void, Never>?
    private var reopened = [Date]()
    private var watching = false
    // macOS reports a new default microphone or speaker here even when the engine itself stays silent about it.
    private lazy var defaultDeviceChanged: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        MainActor.assumeIsolated { self?.deviceChanged() }
    }
    private var frames = 0
    private var generation = 0
    private var monitor: Task<Void, Never>?
    // Echo cancellation refused on this pair of devices (AirPods, or another app in a call): do not ask again.
    private static var refused = Set<String>()
    private var spoken: String?          // the reply being played now
    private var resume: String?          // a reply cut by a device change, to say again on the new device
    private var device = ""
    private(set) var settling = false    // between a device change and the first real buffers
    var onChange: (() -> Void)?
    var onDevice: ((String) -> Void)?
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

    // Echo cancellation first. Another app in a call, or a Bluetooth headset, can refuse it: then plain input.
    func start() throws {
        running = true
        do { try open(voiceProcessing: true) }
        catch {
            do { try open(voiceProcessing: false) }
            catch { running = false; close(); throw error }
        }
        watchDefaults(true)
        device = Self.inputName()
        settle(echoCancellation ? [false, false] : [false], after: 0, checkCurrent: true)
        // Bluetooth can go silent with no notice at all. Do not wait for the app's slower watchdog.
        monitor = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, self.running else { return }
                if !self.settling && self.installed && Date().timeIntervalSince(self.lastFrame) > 1.5 {
                    Trace.write("input stalled")
                    self.deviceChanged(notice: false)
                }
            }
        }
    }

    private static func pair() -> String {
        var ids = [AudioDeviceID]()
        for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
            var id = AudioDeviceID(0)
            _ = MicrophoneUse.read(AudioObjectID(kAudioObjectSystemObject), selector, &id)
            ids.append(id)
        }
        return "\(ids[0])-\(ids[1])"
    }
    static func inputName() -> String {
        var id = AudioDeviceID(0)
        var name: Unmanaged<CFString>?
        guard MicrophoneUse.read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, &id),
              MicrophoneUse.read(id, kAudioObjectPropertyName, &name) else { return "" }
        return name?.takeRetainedValue() as String? ?? ""
    }
    private var plan: [Bool] { Self.refused.contains(Self.pair()) ? [false, false, false] : [true, false, false, false] }

    // A started engine is not enough: trust a configuration only once real buffers arrive, else try the next.
    private func settle(_ attempts: [Bool], after delay: UInt64, checkCurrent: Bool) {
        restart?.cancel()
        if !settling { settling = true; onChange?() }
        restart = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            var opened = checkCurrent
            var queue = attempts
            var settled = false
            while let self, !Task.isCancelled, self.running {
                if opened {
                    for _ in 0..<15 where self.frames == 0 && !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 100_000_000)
                    }
                    guard !Task.isCancelled, self.running else { return }
                    if self.frames > 0 { settled = true; break }
                    Trace.write("no buffers vp=\(self.echoCancellation)")
                }
                guard !queue.isEmpty else { break }
                let voiceProcessing = queue.removeFirst()
                opened = (try? self.open(voiceProcessing: voiceProcessing)) != nil
                // A refusal of echo cancellation is immediate and final for this device: go straight to plain input.
                if !opened { try? await Task.sleep(nanoseconds: voiceProcessing ? 50_000_000 : 500_000_000) }
            }
            guard let self, !Task.isCancelled, self.running else { return }   // a newer change owns the state now
            self.settling = false
            if settled {
                let name = Self.inputName()
                if name != self.device { self.device = name; if !name.isEmpty { self.onDevice?(name) } }
                self.onChange?()
                // The answer that the switch cut off starts again on the new device.
                if let text = self.resume { self.resume = nil; self.speak(text) }
            } else {
                self.resume = nil
                self.onChange?()
                Trace.write("gave up")
                self.onFailure?("Microfono non disponibile. Controlla l’ingresso audio.")
            }
        }
    }

    private func watchDefaults(_ on: Bool) {
        guard on != watching else { return }
        watching = on
        for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            let system = AudioObjectID(kAudioObjectSystemObject)
            if on { AudioObjectAddPropertyListenerBlock(system, &address, .main, defaultDeviceChanged) }
            else { AudioObjectRemovePropertyListenerBlock(system, &address, .main, defaultDeviceChanged) }
        }
    }

    private func close() {
        if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
        if installed { engine.inputNode.removeTap(onBus: 0); installed = false }
        engine.stop()
    }

    // A fresh engine each time: after a device change the old input node can keep a dead format.
    private func open(voiceProcessing: Bool) throws {
        if playing, let spoken { resume = spoken }
        silence()
        close()
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        let mic = engine.inputNode
        do {
            if voiceProcessing { try mic.setVoiceProcessingEnabled(true) }
            let source = mic.outputFormat(forBus: 0)
            guard let converter = InputConverter(source) else { throw AudioError.noInput }
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            generation += 1
            let turn = generation
            frames = 0
            lastFrame = Date()
            // No fixed tap format: the node's own format can change under the tap when the device changes.
            mic.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
                let samples = converter.convert(buffer)
                guard !samples.isEmpty else { return }
                DispatchQueue.main.async {
                    guard let self, self.generation == turn else { return }
                    self.frames += 1
                    self.lastFrame = Date()
                    self.onSamples?(samples)
                }
            }
            engine.prepare()
            try engine.start()
            Trace.write("open ok vp=\(voiceProcessing) in=\(Int(source.sampleRate))Hz/\(source.channelCount)ch")
        } catch {
            mic.removeTap(onBus: 0)
            engine.stop()
            let e = error as NSError
            Trace.write("open failed vp=\(voiceProcessing) \(e.domain) \(e.code)")
            if voiceProcessing { Self.refused.insert(Self.pair()) }
            throw error
        }
        self.engine = engine
        self.player = player
        installed = true
        echoCancellation = voiceProcessing
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                          object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.deviceChanged() }
        }
    }

    // Connecting AirPods or another device stops the engine. Several notices arrive while Bluetooth
    // switches profile, so wait for them to settle and then reopen the microphone on the new device.
    private func deviceChanged(notice: Bool = true) {
        guard running else { return }
        let now = Date()
        // The engine and the system both announce one switch, more than once: count it as a single incident.
        if reopened.last.map({ now.timeIntervalSince($0) > 1 }) ?? true {
            if notice { Trace.write("device changed") }
            reopened = reopened.filter { now.timeIntervalSince($0) < 20 } + [now]
        }
        if reopened.count > 8 {
            restart?.cancel()
            Trace.write("too many device changes")
            onFailure?("Microfono non disponibile. Controlla l’ingresso audio.")
            return
        }
        settle(plan, after: notice ? 350_000_000 : 0, checkCurrent: false)
    }

    enum AudioError: Error { case noInput, badResponse, noSound }
    func stop() {
        running = false
        watchDefaults(false)
        generation += 1
        monitor?.cancel()
        monitor = nil
        restart?.cancel()
        restart = nil
        settling = false
        resume = nil
        silence()
        close()
    }
    func silence() {
        speakID += 1
        task?.cancel()
        task = nil
        fallback?.stop()
        fallback = nil
        if player.engine != nil { player.stop() }
        pending = 0
        spoken = nil
        if playing { playing = false; onOutput?(false) }
    }
    func speak(_ text: String) {
        silence()
        let id = speakID
        spoken = text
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
                self.spoken = nil
                self.playing = false
                self.onOutput?(false)
                self.task = nil
            }
        }
    }

    static func request(_ path: String, _ text: String, _ home: URL = Connection.home) throws -> URLRequest {
        var req = URLRequest(url: home.appendingPathComponent(path), timeoutInterval: 12)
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
        let (bytes, response) = try await network.bytes(for: Self.request("tts_flusso", text))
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
        let (data, response) = try await network.data(for: Self.request("tts", text))
        guard id == speakID, !Task.isCancelled else { return }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AudioError.badResponse }
        let full = try AVAudioPlayer(data: data)
        fallback = full
        guard full.play() else { throw AudioError.noSound }
        while full.isPlaying && id == speakID { try await Task.sleep(nanoseconds: 50_000_000) }
    }
}
