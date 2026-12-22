import ApplicationServices
import Carbon.HIToolbox
import Cocoa

// Somewhere words can be written. The app has one kind, Place; the tests make their own.
protocol Spot {
    var pid: pid_t { get }
    var selects: Bool? { get }          // is something selected in it? Nil when the field does not say
    var isEmpty: Bool { get }           // it says so
    func isSame(as other: any Spot) -> Bool
    func sharesWindow(with other: any Spot) -> Bool
    func before(_ ours: String) -> Place.Before
    func needsSpace() -> Bool?
    func leaves(by point: CGPoint) -> Bool
    func takeBack(_ ours: String, go: () -> Bool) -> Bool
    func deselect(after ours: String) -> Bool
    func regain(after ours: String, clicked: CGPoint) -> Bool
    func type(_ text: String)
    func erase(_ count: Int)
}

// The text field with the keyboard focus, as Accessibility describes it.
struct Place: Spot {
    enum Before { case ours(selected: Bool), changed, unknown }
    let pid: pid_t
    private let element: AXUIElement
    private let window: AXUIElement?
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
        guard AXUIElementGetPid(element, &pid) == .success, pid != getpid(), takesText(element) else { return nil }
        return Place(pid: pid, element: element, window: other(element, kAXWindowAttribute), readable: writable(element, kAXValueAttribute))
    }
    private static func takesText(_ element: AXUIElement) -> Bool {
        LiveText.editable(role: read(element, kAXRoleAttribute) as? String ?? "",
                          subrole: read(element, kAXSubroleAttribute) as? String ?? "",
                          writable: writable(element, kAXSelectedTextAttribute),
                          ancestor: read(element, "AXHighestEditableAncestor") != nil)
    }
    private static func other(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = read(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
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
    // A terminal does not say either, but there nothing is typed over.
    var selects: Bool? { cursor().map { $0.length > 0 } ?? (isWeb ? nil : false) }
    var isEmpty: Bool {
        guard readable, let count = Self.read(element, kAXNumberOfCharactersAttribute) as? Int, count <= 2 else { return false }
        return count == 0 || text(before: CFRange(location: count, length: 0), count)?.allSatisfy(\.isWhitespace) == true
    }
    private var isWeb: Bool { Self.read(element, "AXDOMClassList") != nil || Self.read(element, "AXDOMIdentifier") != nil }
    func isSame(as other: any Spot) -> Bool { (other as? Place).map { CFEqual(element, $0.element) } ?? false }
    func sharesWindow(with other: any Spot) -> Bool {
        guard let its = (other as? Place)?.window, let window else { return window == nil && (other as? Place)?.window == nil }
        return CFEqual(window, its)
    }
    func type(_ text: String) { Keyboard.type(text, to: pid) }
    func erase(_ count: Int) { Keyboard.erase(count, to: pid) }

    // Does a click here lead out of this field, to another app, window, tab, page or box? A button in the same window is a
    // no: it may be the one that sends what has just been written, and the words must be there. So is whatever says nothing.
    func leaves(by point: CGPoint) -> Bool {
        var found: AXUIElement?, owner: pid_t = 0
        guard AXUIElementCopyElementAtPosition(Self.system, Float(point.x), Float(point.y), &found) == .success, let under = found,
              AXUIElementGetPid(under, &owner) == .success, owner != getpid(),
              let role = Self.read(under, kAXRoleAttribute) as? String, !role.hasPrefix("AXMenu") else { return false }
        if owner != pid { return true }
        if let window, let its = role == kAXWindowRole ? under : Self.other(under, kAXWindowAttribute), !CFEqual(window, its) { return true }
        // From there up to what holds this field as well.
        let mine = Self.line(up: element) { _ in false }
        let way = Self.line(up: under) { one in mine.contains { CFEqual($0, one) } }
        if let last = way.last, CFEqual(last, element) { return false }     // a line, or a link, of this very field
        for one in way.dropLast() {
            let role = Self.read(one, kAXRoleAttribute) as? String ?? ""
            if role.hasSuffix("Button") || role == kAXCheckBoxRole { return Self.read(one, kAXSubroleAttribute) as? String == "AXTabButton" }
            if ["AXLink", kAXRowRole, kAXCellRole].contains(role) { return true }       // another page, note or conversation
        }
        return Self.takesText(under)
    }
    // An element and what it is in, as far as the first one that `ends`.
    private static func line(up element: AXUIElement, ends: (AXUIElement) -> Bool) -> [AXUIElement] {
        var line = [element]
        while line.count < 40, let last = line.last, !ends(last), let above = other(last, kAXParentAttribute) { line.append(above) }
        return line
    }

    // Our text out of the field again, while it still has the keyboard: a click is waiting to go elsewhere, and `go` holds
    // it a little longer. A field that can be read is emptied with one key and looked at. One that cannot be read, such as
    // a terminal, only if its app takes the keys one after the other: a web page gets to them later, when the keyboard may
    // already belong to another field, and would delete there. False: the text stays.
    func takeBack(_ ours: String, go: () -> Bool) -> Bool {
        guard let cursor = cursor() else {
            guard ours.count <= 3000, !isWeb, go() else { return false }
            erase(ours.count)
            return true
        }
        let count = ours.utf16.count, start = cursor.location - count
        guard start >= 0, let there = text(before: cursor, count), LiveText.same(there, ours), go() else { return false }
        // What follows the cursor and is selected is the completion of an address bar: Live comes here with nothing else.
        guard select(CFRange(location: start, length: count + cursor.length)) else {
            _ = select(cursor)
            return false
        }
        erase(1)
        _ = shows(CFRange(location: start, length: 0))
        return true
    }

    // What is selected stays there: the cursor goes back after our words, or after the selection if they are elsewhere.
    func deselect(after ours: String) -> Bool {
        guard let cursor = cursor() else { return false }
        if case .ours = before(ours) { return select(CFRange(location: cursor.location, length: 0)) }
        return select(CFRange(location: cursor.location + cursor.length, length: 0))
    }
    // A click on a button, or on nothing, takes the keyboard from the field and may give it to nobody. It comes back here if
    // the user is still in this window, with the cursor after our words: some editors would put it at the beginning.
    func regain(after ours: String, clicked: CGPoint) -> Bool {
        guard readable, isFree(clicked), let window, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let front = Self.other(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute), CFEqual(front, window),
              AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else { return false }
        let limit = ProcessInfo.processInfo.systemUptime + 0.2
        while Self.current()?.isSame(as: self) != true {
            guard ProcessInfo.processInfo.systemUptime < limit else { return false }
            usleep(5000)
        }
        if case .ours = before(ours) { return true }
        // Not there any more, they were sent: the cursor stays where the app has put it.
        guard !ours.isEmpty, let count = Self.read(element, kAXNumberOfCharactersAttribute) as? Int, count <= 100_000,
              let all = text(before: CFRange(location: count, length: 0), count) else { return true }
        let there = (all as NSString).range(of: ours, options: .backwards)
        return there.location == NSNotFound || select(CFRange(location: there.location + there.length, length: 0))
    }
    // Nobody has the keyboard, that is the page the field is in, or the button that was clicked. It is never taken from a
    // password, a list, a menu or a dialog.
    private func isFree(_ clicked: CGPoint) -> Bool {
        guard !IsSecureEventInputEnabled() else { return false }
        guard let now = Self.other(Self.system, kAXFocusedUIElementAttribute) else { return true }
        if Self.read(now, kAXRoleAttribute) as? String == kAXButtonRole {
            var corner = CGPoint.zero, size = CGSize.zero
            guard let at = Self.read(now, kAXPositionAttribute), CFGetTypeID(at) == AXValueGetTypeID(), AXValueGetValue(at as! AXValue, .cgPoint, &corner),
                  let of = Self.read(now, kAXSizeAttribute), CFGetTypeID(of) == AXValueGetTypeID(), AXValueGetValue(of as! AXValue, .cgSize, &size)
            else { return false }
            return CGRect(origin: corner, size: size).contains(clicked)
        }
        return Self.line(up: element) { CFEqual($0, now) }.last.map { CFEqual($0, now) } == true
    }
    // An app may say yes and take a moment, or say yes and do nothing: only what the field shows counts.
    private func select(_ range: CFRange) -> Bool {
        var wanted = range
        guard let value = AXValueCreate(.cfRange, &wanted),
              AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success else { return false }
        return shows(range)
    }
    private func shows(_ range: CFRange) -> Bool {
        let limit = ProcessInfo.processInfo.systemUptime + 0.1
        repeat {
            if let now = cursor(), now.location == range.location, now.length == range.length { return true }
            usleep(3000)
        } while ProcessInfo.processInfo.systemUptime < limit
        return false
    }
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
// The user may go anywhere meanwhile. The words are in the field where they began, as long as the user is there. When the
// user leaves it they are taken back, and the release writes them, all of them, where the user is then. Only what this
// dictation typed is ever erased, and only while nothing suggests that it is no longer there.
@MainActor final class Live {
    private let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private let network: URLSession
    private var audio: (Int) -> [Float] = { _ in [] }
    private var words: (String) -> Void = { _ in }
    // Replaced only by the tests, which have no keyboard, no clipboard and no time to wait.
    var focus: () -> (any Spot)? = { Place.current() ?? { Place.wake(); return nil }() }
    var paste: (String) -> Bool = Paste.insert
    var clock: () -> Date = Date.init
    // A finger on the mouse button, or on Command while an app is being chosen: the user has not arrived yet.
    var reaching: (_ choosing: Bool) -> Bool = { NSEvent.pressedMouseButtons != 0 || $0 && NSEvent.modifierFlags.contains(.command) }
    private var sent = 0
    private var lost = false            // the service was restarted or has no Parakeet: all the audio goes at the end
    private var over = false
    private var asked = false           // the service holds some of this audio
    private var pass: Task<Void, Never>?
    private var text = LiveText()
    private var home: (any Spot)?      // the field the words are written in while they are said
    private var away = false            // the user is somewhere else: the words wait for the release
    private var taken = false           // they were taken back
    // A click or a shortcut; a character typed; a space, Return or Tab typed.
    enum Act {
        case click, letter, blank
        static let returns = [kVK_Return, kVK_ANSI_KeypadEnter]
        // With Command or Control it is a shortcut, and an arrow only moves the cursor: nothing was typed. Return is Return
        // whatever goes with it.
        init(_ key: Int, _ flags: CGEventFlags) {
            let moves = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown].contains(key)
                || !flags.isDisjoint(with: [.maskCommand, .maskControl])
            self = Self.returns.contains(key) ? .blank : moves ? .click : [kVK_Space, kVK_Tab].contains(key) ? .blank : .letter
        }
    }
    private var acted: Act?             // the last thing the user did besides speaking
    private var keyed: (any Spot)?      // where, if it was a key typed: nothing is selected there any more
    private var clicked = Date.distantPast, point = CGPoint.zero
    private var rest = false            // a long text is written a piece at a time: there is more
    private var landed = false          // the key is up, and the words are where the user was then
    private var left = false            // the user went on after the release: what is written stays as it is
    private var told = false            // the capsule is showing the words
    private(set) var shown = ""         // the last text the ears gave while the key was down
    // For the trace: how much was written and corrected, never what.
    private var passes = 0, typed = 0, erased = 0, back = 0, moves = 0
    var summary: String {
        let field: String
        switch focus()?.before(text.typed) {
        case .ours?: field = "as typed"
        case .changed?: field = "changed by the app"
        case .unknown?: field = "not readable"
        case nil: field = "none"
        }
        return "passes=\(passes) typed=\(typed) erased=\(erased) back=\(back) moves=\(moves) lost=\(lost) field=\(field)"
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
        heard(whole)
    }
    // What the ears have understood so far. It is written, or else the capsule shows it.
    func heard(_ whole: String) {
        shown = whole
        guard !over else { return }
        if write(whole) {
            if told { words(""); told = false }
        } else if away || home == nil {
            words(whole)
            told = true
        }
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

    // The user did something while speaking. A click or a shortcut leads somewhere else, or nowhere. A key typed in the
    // field closes what is written there, a prompt sent or a box filled in, and the next words start from the cursor.
    func moved(_ act: Act) {
        if act == .click {
            clicked = clock()
            keyed = nil
        } else if !away {
            text.close()
            home = nil
        }
        acted = act
    }

    // A click or a key is about to reach an app (Passage). If it leads out of the field, this is the last moment to take
    // the words back. A key about to be typed only tells where the user is: a gesture leads elsewhere and nobody hears of it.
    func leaving(_ way: Passage.Way, go: () -> Bool) {
        if case .key = way {
            let place = focus(), here = place.map(isHome) ?? false
            guard go() else { return }
            keyed = place
            if !here && !away { moves += 1 }
            away = !here
            return
        }
        guard let home else { return }
        let now = focus()
        if case .click(let next) = way, !(now ?? home).leaves(by: next) {
            point = next
            return
        }
        let waits = now == nil && go()          // before the keyboard moves the click must be held, not only waiting its turn
        guard let place = now ?? (waits ? regained() : nil), isHome(place), !isSent(from: place), acted == nil || isOurs(place) else { return }
        if !away { moves += 1 }
        away = true
        clicked = clock()
        guard !text.typed.isEmpty, place.takeBack(text.typed, go: { waits || go() }) else { return }
        back += text.typed.count
        text.wrote("")
        taken = true
    }

    // The same after the release, with the last words still on their way: they must not land in the next thing the
    // user does, a prompt just sent or another field. With nothing written yet, or a click so fresh that nobody knows
    // where it leads, the new place is the right one.
    func leave() { if typed > 0 && !away && (landed || clock().timeIntervalSince(clicked) > Self.arrives) { left = true } }

    // The key is up. What has been heard so far goes at once where the user is, if it is not there yet: whatever the user
    // does while the last reading is on its way, this is the field.
    func land() async {
        await arrived()
        if !shown.isEmpty { _ = await put(shown) }
        landed = true
    }
    // The whole text, or nil when the service does not answer.
    func finish(_ samples: [Float]) async -> String? {
        over = true
        async let landed: Void = land()
        let whole = await read(samples)
        await landed
        return whole
    }
    private func read(_ samples: [Float]) async -> String? {
        await pass?.value
        var whole: String?
        if !lost { whole = await post("detta/\(id)/fine/\(sent)", Array(samples.dropFirst(sent)), timeout: 60) }
        if whole == nil { whole = await post("detta", samples, timeout: 60) }
        // Words were heard while speaking: an empty reading at the end is a failed one, and must not erase them.
        return whole?.isEmpty == true && !shown.isEmpty ? shown : whole
    }

    // Until the window just clicked has the keyboard, the one left behind still answers.
    static let arrives = 0.35, takenBack = 0.8
    private func arrived() async {
        for _ in 0..<60 {
            guard !left, reaching(taken) else { break }
            clicked = clock()
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let coming = Self.arrives - clock().timeIntervalSince(clicked)
        if coming > 0 { try? await Task.sleep(nanoseconds: UInt64(coming * 1e9)) }
    }
    // All of it, a piece at a time. False when it was not written, or not to the end.
    private func put(_ whole: String) async -> Bool {
        while !left && write(whole, released: true) {
            guard rest else { return true }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        return false
    }

    enum Outcome { case written, clipboard, history }
    // The last word on the text: where the first ones are, or all of it where the user has gone.
    func settle(_ whole: String) async -> Outcome {
        await arrived()
        // The app may still be drawing the last words: a moment, before concluding that it changed them.
        for _ in 0..<3 {
            let erase = text.step(to: whole).erase
            guard acted == nil, !left, erase > 0,
                  case .changed? = focus()?.before(String(text.typed.suffix(erase))) else { break }
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        if await put(whole) { return .written }
        // The user is already doing something else, or the app does not say where a cursor that nobody moved is.
        if left || home != nil && !away { return text.says(whole) ? .written : .history }
        // Nothing takes text here, as far as the app says. It is pasted; if the words were somewhere else before, the
        // capsule also says where to find them.
        let moved = typed > 0
        text.restart()
        let words = text.wanted(whole)
        guard words.allSatisfy(\.isWhitespace) || paste(words) else { return .clipboard }
        return moved ? .history : .written
    }

    // Cancelled. With Escape the words already written go too.
    func drop(erase: Bool) {
        over = true
        if erase { _ = write("", released: true) }
        if asked { Task { _ = await post("detta/\(id)/stop/0", [], timeout: 2) } }
    }

    // Our words, and right after them the cursor.
    private func isOurs(_ place: any Spot) -> Bool {
        if case .ours(selected: false) = place.before(text.typed) { return true }
        return false
    }
    // The field is empty now: a button has sent our words, and that part is done.
    private func isSent(from place: any Spot) -> Bool {
        guard acted != nil, !text.typed.isEmpty, place.isEmpty else { return false }
        text.close()
        return true
    }
    // Still the field of the first words? An app that draws its field again may hand out a new element for it.
    private func isHome(_ place: any Spot) -> Bool {
        guard let home, !place.isSame(as: home) else { return true }
        guard place.pid == home.pid, place.sharesWindow(with: home) else { return false }
        switch place.before(text.typed) {
        case .ours: return true
        case .changed: return false
        case .unknown: return acted == nil && !away && place.needsSpace() == nil      // it cannot be read: an empty one can
        }
    }

    // The user pressed a button near the words, or clicked on nothing, and no field has the keyboard now: theirs again.
    private func regained() -> (any Spot)? {
        guard let home, acted == .click, !taken, home.regain(after: text.typed, clicked: point) else { return nil }
        return home
    }

    // As much of a long text as goes in one after the other: a terminal takes a burst for something pasted.
    static let atOnce = 400

    // False when nothing was written: no field, or with the key still down not the one of the first words, or one where
    // the user has just selected something.
    func write(_ whole: String, released: Bool = false) -> Bool {
        if !released {
            if reaching(taken) { clicked = clock() }
            if clock().timeIntervalSince(clicked) < (taken ? Self.takenBack : Self.arrives) { return false }
        }
        guard let place = focus() ?? (released ? regained() : nil) else {
            if home != nil && acted != nil { away = true }
            return false
        }
        if !isHome(place) {
            if !away { moves += 1 }
            away = true
            guard released else { return false }        // a field on the way
            text.restart()
            acted = acted ?? .click
        }
        away = false
        taken = false
        if let act = acted {
            // Selected while speaking, to copy it as far as anyone knows: nothing is typed over it. At the release the words
            // take its place, as anything pasted would, unless they are in this field already: then they go on beside it.
            // A field that does not say may have something selected, unless a key has just been typed in it.
            let selects = place.selects
            if selects ?? !(keyed?.isSame(as: place) ?? false) {
                away = !released
                guard released, selects == nil || !text.isHere || place.deselect(after: text.typed) else { return false }
            }
            // Unless the words are still right before the cursor, it is somewhere new. A field that cannot be read does not
            // say what is there: after a letter typed by hand, or a click that may have moved nothing, a space.
            if isSent(from: place) || !isOurs(place) { text.move(space: place.needsSpace() ?? (act == .letter || text.isHere)) }
            acted = nil
        }
        var (erase, more) = text.step(to: whole)
        rest = false
        guard erase > 0 || !more.isEmpty else { return true }
        var kept = String(text.typed.dropLast(erase))
        if erase > 0 {
            switch place.before(String(text.typed.suffix(erase))) {
            case .ours(let selected): if selected { erase += 1 }
            case .changed:
                more = text.more(of: whole)
                kept = text.typed
                erase = 0
            case .unknown: break
            }
        }
        if more.count > Self.atOnce {
            let piece = more.prefix(Self.atOnce), word = piece.lastIndex(of: " ") ?? piece.startIndex
            more = String(word > piece.startIndex ? piece[..<word] : piece)
            rest = true
        }
        home = place
        place.erase(erase)
        place.type(more)
        erased += erase
        typed += more.count
        text.wrote(kept + more)
        return true
    }
}
