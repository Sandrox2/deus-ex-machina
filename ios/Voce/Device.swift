import AVFAudio
import UIKit

// This phone's microphone and loudspeaker, opened as for a phone call: iOS takes what the loudspeaker says out of what the
// microphone hears.
final class Device: @unchecked Sendable {
    private let sound: Sound
    private let queue = DispatchQueue(label: "voce.device", qos: .userInitiated)
    private var engine: AVAudioEngine?, format: AVAudioFormat?
    private var watching = [NSObjectProtocol]()
    private var wanted = false, first = true, again = false
    private var alone = false                    // no system call: another app can be heard, too
    private var mine = false                     // the session is opened and closed here, not by CallKit
    private var failures = 0                     // in a row
    private var patience = DispatchTime.now()    // until then the sound is somebody else's
    private var next: DispatchWorkItem?

    init(_ sound: Sound) { self.sound = sound }

    // Before the call. Without CallKit the session leaves the others alone: one that pushes them aside could not come
    // back, after an interruption, from behind another app.
    func prepare(alone: Bool = false) throws {
        self.alone = alone
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP, alone ? .mixWithOthers : []])
        try session.setPreferredIOBufferDuration(0.02)
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)        // the big button can be felt
    }
    func start(mine: Bool = false) {
        queue.async { [self] in
            guard !wanted else {
                // Already taken here, and now iOS opens the session by itself: late, or after an interruption.
                if !mine { self.mine = false; patience = .now(); restart(anyway: true) }
                return
            }
            wanted = true
            self.mine = mine
            failures = 0
            patience = .now()
            // Other earphones or another rate: the engine has stopped by itself. A sound system that has started again
            // from scratch: everything that was there is dead.
            watch(.AVAudioEngineConfigurationChange) { device, _ in device.restart() }
            watch(AVAudioSession.interruptionNotification) { $0.interrupted($1) }
            watch(UIApplication.didBecomeActiveNotification) { device, _ in device.free() }        // Siri has gone
            watch(AVAudioSession.mediaServicesWereResetNotification) { device, _ in
                try? device.prepare(alone: device.alone)
                device.restart(anyway: true)
            }
            build()
        }
    }
    func stop() {
        queue.async { [self] in
            guard wanted else { return }
            wanted = false
            patience = .now() + 20               // if the call goes on, iOS has taken the sound away for somebody
            next?.cancel()
            watching.forEach(NotificationCenter.default.removeObserver)
            watching = []
            tear()
            if mine { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        }
    }
    // The microphone gives nothing.
    func revive() {
        queue.async { [self] in
            if wanted { restart(anyway: true) } else if .now() >= patience { start(mine: true) }
        }
    }

    private func watch(_ name: Notification.Name, _ then: @escaping (Device, Notification) -> Void) {
        watching.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
            if let self { then(self, note) }
        })
    }
    // Siri, an alarm: iOS says when it has finished, and until then its sound is not taken away from it. But it does not
    // always say it: after twenty seconds the microphone is asked for again.
    private func interrupted(_ note: Notification) {
        if note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
            queue.async { [self] in patience = .now() + 20 }
        } else { free() }
    }
    private func free() {
        queue.async { [self] in patience = .now() }
        restart()
    }
    // Changes come in bursts, so it waits for the last. An engine that is still running is left alone, unless it has gone
    // deaf: starting one is itself a change.
    private func restart(anyway: Bool = false, in seconds: Double = 0.3) {
        queue.async { [self] in
            guard wanted else { return }
            again = again || anyway
            next?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, .now() >= patience, again || engine?.isRunning != true else { return }
                if again || !goOn() { build() }
            }
            next = work
            queue.asyncAfter(deadline: .now() + seconds, execute: work)
        }
    }
    // The same microphone as before: the engine has only to start again. To make another is itself a change, and it could
    // go on for ever.
    private func goOn() -> Bool {
        guard let engine, engine.inputNode.outputFormat(forBus: 0) == format else { return false }
        if mine { try? AVAudioSession.sharedInstance().setActive(true) }
        return (try? engine.start()) != nil
    }
    private func tear() {
        engine?.stop()
        engine = nil
    }
    private func build() {
        guard wanted else { return }
        again = false
        tear()
        do {
            engine = try make()
            failures = 0
        } catch {
            NSLog("Voce: sound not started: %@", "\(error)")
            failures += 1
            if failures > 2 { mine = true }      // nobody has opened the session, or somebody has closed it
            restart(in: 1)
        }
    }
    private func make() throws -> AVAudioEngine {
        let session = AVAudioSession.sharedInstance()
        if mine { try? session.setActive(true) } // refused, the engine may still start
        // Held in front of the eyes, not at the ear. Only once: afterwards the choice made in the call's own panel stays.
        if first, session.currentRoute.outputs.contains(where: { $0.portType == .builtInReceiver }) { try? session.overrideOutputAudioPort(.speaker) }
        let engine = AVAudioEngine(), input = engine.inputNode, mouth = sound.mouth, ear = sound.ear
        // Claude's voice comes first: turned on with nothing to play, the canceller would have nothing to take out.
        let source = AVAudioSourceNode(format: Mouth.format) { _, _, count, list in
            if let data = list.pointee.mBuffers.mData { mouth.render(UnsafeMutableBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(count))) }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: Mouth.format)
        try input.setVoiceProcessingEnabled(true)
        input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        // iOS wants the same rate on both sides of it, and the sink takes only the microphone's own format.
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, let voice = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1)
        else { throw CocoaError(.featureUnsupported) }
        self.format = format
        sound.rate(format.sampleRate)
        let sink = AVAudioSinkNode { _, count, list in
            if let data = list.pointee.mBuffers.mData { ear.hear(UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(count))) }
            return noErr
        }
        engine.attach(sink)
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: voice)
        engine.connect(input, to: sink, format: format)
        engine.prepare()
        try engine.start()
        first = false
        return engine
    }
}
