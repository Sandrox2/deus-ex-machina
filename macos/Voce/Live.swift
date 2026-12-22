import ApplicationServices
import Carbon.HIToolbox
import Cocoa

// The text field with the keyboard focus, as Accessibility describes it.
struct Place {
    enum Before { case ours(selected: Bool), changed, unknown }
    let pid: pid_t
    private let element: AXUIElement
    private let readable: Bool      // its text can be read back; a terminal hands over its whole screen instead

    private static let system: AXUIElement = {
        let all = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(all, 0.25)   // for every question this app asks: a stuck app must not stop Voce
        return all
    }()

    private static func read(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    private static func writable(_ element: AXUIElement, _ name: String) -> Bool {
        var answer = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name as CFString, &answer) == .success && answer.boolValue
    }

    // Nil when the focus is not on something that takes text.
    static func current() -> Place? {
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              let found = read(system, kAXFocusedUIElementAttribute), CFGetTypeID(found) == AXUIElementGetTypeID() else { return nil }
        let element = found as! AXUIElement
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid != getpid(),
              LiveText.editable(role: read(element, kAXRoleAttribute) as? String ?? "",
                                subrole: read(element, kAXSubroleAttribute) as? String ?? "",
                                writable: writable(element, kAXSelectedTextAttribute),
                                ancestor: read(element, "AXHighestEditableAncestor") != nil) else { return nil }
        return Place(pid: pid, element: element, readable: writable(element, kAXValueAttribute))
    }

    // Electron apps describe their window only to a client that asks for it. The answer is there half a second later.
    static func wake() {
        guard AXIsProcessTrusted(), read(system, kAXFocusedUIElementAttribute) == nil,
              let front = NSWorkspace.shared.frontmostApplication else { return }
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(front.processIdentifier),
                                     "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    private func cursor() -> CFRange? {
        guard readable, let value = Self.read(element, kAXSelectedTextRangeAttribute),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var cursor = CFRange()
        return AXValueGetValue(value as! AXValue, .cfRange, &cursor) ? cursor : nil
    }
    private func text(before cursor: CFRange, _ count: Int) -> String? {
        var range = CFRange(location: cursor.location - count, length: count)
        var text: CFTypeRef?
        guard let wanted = AXValueCreate(.cfRange, &range),
              AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                         wanted, &text) == .success else { return nil }
        return text as? String
    }

    // Is this text still what stands before the cursor? Autocorrection may have changed it, or an address bar may
    // have completed it, leaving its own addition selected.
    func before(_ ours: String) -> Before {
        guard let cursor = cursor() else { return .unknown }
        // Code editors on the web show Accessibility only the last word before the cursor: compare what is there.
        let count = min(ours.utf16.count, cursor.location)
        guard count > 0, let field = text(before: cursor, count) else { return .unknown }
        return LiveText.same(field, String(decoding: Array(ours.utf16.suffix(count)), as: UTF16.self))
            ? .ours(selected: cursor.length > 0) : .changed
    }

    // Would the next word be glued to what stands before the cursor? Nil when the field does not say.
    func needsSpace() -> Bool? {
        guard let cursor = cursor() else { return nil }
        guard cursor.location > 0 else { return false }
        return text(before: cursor, 1)?.last.map(LiveText.needsSpace)
    }
    func isSame(as other: Place) -> Bool { CFEqual(element, other.element) }
}

enum Keyboard {
    private static let source = CGEventSource(stateID: .privateState)

    static func type(_ text: String, to pid: pid_t) { for part in LiveText.chunks(text) { press(0, part, to: pid) } }
    static func erase(_ count: Int, to pid: pid_t) { for _ in 0..<count { press(CGKeyCode(kVK_Delete), [], to: pid) } }

    // Straight to the app that has the focus. The dictation key is Control and it is down all the while: without
    // clearing the flags every letter would be a shortcut.
    private static func press(_ key: CGKeyCode, _ units: [UniChar], to pid: pid_t) {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { return }
            event.flags = []
            if !units.isEmpty { event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units) }
            event.postToPid(pid)
        }
    }
}

// One dictation written while it is spoken. The ears get only the new audio and answer with the whole text that can
// be shown (src/ears/dettato.py); the difference is typed where the cursor is. Where nothing can be typed the words
// show in the capsule and the text is pasted at the release, as it always was.
@MainActor final class Live {
    private let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private let network: URLSession
    private var audio: (Int) -> [Float] = { _ in [] }
    private var words: (String) -> Void = { _ in }
    private var sent = 0
    private var lost = false            // the service was restarted or has no Parakeet: all the audio goes at the end
    private var over = false
    private var asked = false           // the service holds some of this audio
    private var pass: Task<Void, Never>?
    private var text = LiveText()
    private var place: Place?           // where the words are being written
    enum Act { case click, letter, blank }
    private var acted: Act?             // the last thing the user did elsewhere while dictation is left open
    private var left = false            // the user went on after the release: what is written stays as it is
    private(set) var shown = ""         // the last text the ears gave while the key was down
    // For the trace: how much was written and corrected, never what.
    private var passes = 0, typed = 0, erased = 0
    var summary: String {
        let field: String
        switch Place.current()?.before(text.typed) {
        case .ours?: field = "as typed"
        case .changed?: field = "changed by the app"
        case .unknown?: field = "not readable"
        case nil: field = "none"
        }
        return "passes=\(passes) typed=\(typed) erased=\(erased) lost=\(lost) field=\(field)"
    }

    // Only for the release: the whole audio in one request.
    init(network: URLSession) {
        self.network = network
        lost = true
    }
    init(network: URLSession, after previous: Task<Void, Never>?, audio: @escaping (Int) -> [Float],
         words: @escaping (String) -> Void) {
        self.network = network
        self.audio = audio
        self.words = words
        pass = Task { [weak self] in
            await previous?.value
            while let self, !self.over, !self.lost { await self.listen() }
        }
    }

    private func listen() async {
        let fresh = audio(sent)
        // Half a second to begin with, then a fifth: less than this gives Parakeet nothing new to say.
        guard fresh.count >= (sent == 0 ? 8000 : 3200) else {
            try? await Task.sleep(nanoseconds: 15_000_000)
            return
        }
        asked = true
        guard let whole = await post("detta/\(id)/parziale/\(sent)", fresh, timeout: 5) else { lost = !over; return }
        sent += fresh.count
        passes += 1
        shown = whole
        if !over && !write(whole) { words(whole) }
    }

    private func post(_ path: String, _ samples: [Float], timeout: TimeInterval) async -> String? {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:8771/" + path)!, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("http://127.0.0.1:18770", forHTTPHeaderField: "Origin")
        request.httpBody = samples.withUnsafeBytes { Data($0) }
        guard let (body, response) = try? await network.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let value = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        return value["testo"] as? String
    }

    // The user pressed a key or clicked while dictation is left open: from now on the words go to the new place.
    func moved(_ act: Act) { acted = act }
    // The same after the release, with the last words still on their way: they must not land in the next thing the
    // user does, a prompt just sent or another field. With nothing written yet, the new place is the right one.
    func leave() { if place != nil { left = true } }

    // The key is up. The whole text, or nil when the service does not answer.
    func finish(_ samples: [Float]) async -> String? {
        over = true
        await pass?.value
        var whole: String?
        if !lost { whole = await post("detta/\(id)/fine/\(sent)", Array(samples.dropFirst(sent)), timeout: 60) }
        if whole == nil { whole = await post("detta", samples, timeout: 60) }
        // Words were heard while speaking: an empty reading at the end is a failed one, and must not erase them.
        return whole?.isEmpty == true && !shown.isEmpty ? shown : whole
    }

    enum Outcome { case written, clipboard, history }
    // The last word on the text, where the first ones are.
    func settle(_ whole: String) async -> Outcome {
        // The app may still be drawing the last words: a moment, before concluding that it changed them.
        for _ in 0..<3 {
            let erase = text.step(to: whole).erase
            guard acted == nil, !left, erase > 0,
                  case .changed? = Place.current()?.before(String(text.typed.suffix(erase))) else { break }
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        if !left && write(whole) { return .written }
        // The first words are in a field the user or another app has left: the rest would land in the wrong one.
        if left || place != nil && acted == nil { return text.says(whole) ? .written : .history }
        let rest = text.typed.isEmpty ? text.wanted(whole) : text.more(of: whole)
        return rest.allSatisfy(\.isWhitespace) || Paste.insert(rest) ? .written : .clipboard
    }

    // Cancelled. With Escape the words already written go too.
    func drop(erase: Bool) {
        over = true
        if erase { _ = write("") }
        if asked { Task { _ = await post("detta/\(id)/stop/0", [], timeout: 2) } }
    }

    private func write(_ whole: String) -> Bool {
        guard let place = Place.current() else { return false }
        if let act = acted {
            // Where the field does not say what stands before the cursor: a click on a scroll bar leaves it right
            // after our own words.
            let glued = act == .letter || act == .click && self.place.map(place.isSame) ?? false
            text.move(space: place.needsSpace() ?? glued)
            acted = nil
            self.place = nil
        }
        // Another app took the focus by itself: wait for it to go away instead of writing there.
        if let mine = self.place, mine.pid != place.pid { return false }
        var (erase, more) = text.step(to: whole)
        guard erase > 0 || !more.isEmpty else { return true }
        var result = text.wanted(whole)
        if erase > 0 {
            switch place.before(String(text.typed.suffix(erase))) {
            case .ours(let selected): if selected { erase += 1 }
            case .changed:
                more = text.more(of: whole)
                result = text.typed + more
                erase = 0
            case .unknown: break
            }
        }
        self.place = place
        Keyboard.erase(erase, to: place.pid)
        Keyboard.type(more, to: place.pid)
        erased += erase
        typed += more.count
        text.wrote(result)
        return true
    }
}
