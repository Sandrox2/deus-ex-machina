import CallKit
import AVFAudio

// To iOS this is a phone call: it goes on behind another app and with the phone locked, it is shown at the top of the
// screen with its own mute and hang-up, and a real call can take its place. If iOS refuses, the call is only ours: it
// goes on in the background as any app that plays and records.
@MainActor final class Telephone: NSObject, CXProviderDelegate {
    var onSound: ((Bool) -> Void)?               // microphone and loudspeaker can be used, or no longer
    var onMute: ((Bool) -> Void)?
    var onEnd: (() -> Void)?                     // hung up from the system
    private let provider: CXProvider, control = CXCallController()
    private var id: UUID?

    override init() {
        let c = CXProviderConfiguration()
        c.maximumCallGroups = 1
        c.maximumCallsPerCallGroup = 1
        c.supportsVideo = false
        c.supportedHandleTypes = [.generic]
        c.includesCallsInRecents = false
        provider = CXProvider(configuration: c)
        super.init()
        provider.setDelegate(self, queue: nil)
    }
    func start() async -> Bool {
        let id = UUID()
        self.id = id
        // Told again before every call, with the sound already prepared: otherwise iOS 27 can leave a call silent
        // (Apple's advice, developer.apple.com/forums/thread/852293).
        provider.configuration = provider.configuration
        do { try await control.request(CXTransaction(action: CXStartCallAction(call: id, handle: CXHandle(type: .generic, value: "Mac")))) }
        catch {
            NSLog("Voce: no system call: %@", "\(error)")
            self.id = nil
            return false
        }
        let update = CXCallUpdate()
        update.localizedCallerName = "Mac"
        update.hasVideo = false
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        provider.reportCall(with: id, updated: update)
        return true
    }
    func connected() { if let id { provider.reportOutgoingCall(with: id, connectedAt: nil) } }
    func mute(_ on: Bool) {
        guard let id else { onMute?(on); return }
        control.request(CXTransaction(action: CXSetMutedCallAction(call: id, muted: on))) { [weak self] error in
            if error != nil { DispatchQueue.main.async { MainActor.assumeIsolated { self?.onMute?(on) } } }
        }
    }
    // Hung up here, or by the Mac.
    func end(byMac: Bool) {
        guard let id else { return }
        self.id = nil
        if byMac { provider.reportCall(with: id, endedAt: nil, reason: .remoteEnded) }
        else { control.request(CXTransaction(action: CXEndCallAction(call: id))) { _ in } }
    }

    // Called on the main queue.
    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: nil)
        action.fulfill()
    }
    nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        MainActor.assumeIsolated { onMute?(action.isMuted) }
        action.fulfill()
    }
    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        MainActor.assumeIsolated { if id == action.callUUID { id = nil; onEnd?() } }
        action.fulfill()
    }
    nonisolated func providerDidReset(_ provider: CXProvider) { MainActor.assumeIsolated { id = nil; onEnd?() } }
    nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) { MainActor.assumeIsolated { onSound?(true) } }
    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) { MainActor.assumeIsolated { onSound?(false) } }
}
