import Cocoa
import Carbon.HIToolbox

final class Shortcut {
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let perform: () -> Void
    var registered: Bool { key != nil }

    init(_ perform: @escaping () -> Void) {
        self.perform = perform
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let target = GetApplicationEventTarget()
        let id = EventHotKeyID(signature: 0x564f4345, id: 1)
        guard InstallEventHandler(target, { _, event, user in
            var received = EventHotKeyID()
            guard let user, let event,
                  GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &received) == noErr,
                  received.signature == 0x564f4345, received.id == 1 else { return OSStatus(eventNotHandledErr) }
            Unmanaged<Shortcut>.fromOpaque(user).takeUnretainedValue().perform()
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr else { return }
        RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey), id, target, 0, &key)
    }
    deinit {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
    }
}

final class Meter: NSView {
    var color = NSColor.white
    var click: (() -> Void)?
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { click?() }
    }
    var samples = [CGFloat](repeating: 0, count: 9)
    func update(_ input: Double, _ tint: NSColor) {
        color = tint
        samples.removeFirst()
        samples.append(CGFloat(max(0, min(input, 1))))
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        for (i, value) in samples.enumerated() {
            let h = min(bounds.height, 3 + 22 * sqrt(value))
            NSBezierPath(roundedRect: NSRect(x: CGFloat(i)*4.5, y: (bounds.height-h)/2,
                                            width: 2.8, height: h), xRadius: 1.4, yRadius: 1.4).fill()
        }
    }
}

// The system switch turns gray in a panel that never becomes key, so on and off look alike. Draw our own.
final class Toggle: NSControl {
    var on = false { didSet { if on != oldValue { needsDisplay = true; setAccessibilityValue(on) } } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        (on ? NSColor(srgbRed: 1, green: 0.53, blue: 0.23, alpha: 1) : NSColor.white.withAlphaComponent(0.22)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        let knob = bounds.height - 4
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: on ? bounds.width - knob - 2 : 2, y: 2, width: knob, height: knob)).fill()
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { _ = sendAction(action, to: target) }
    }
    override func accessibilityPerformPress() -> Bool { sendAction(action, to: target) }
}

// The capsule's background. It tells the panel when the pointer comes and goes: at rest the capsule is a dot,
// and it opens under the pointer.
final class Surface: NSView {
    var hover: ((Bool) -> Void)?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { hover?(true) }
    override func mouseExited(with event: NSEvent) { hover?(false) }
}

final class Capsule: NSPanel {
    static let dictation = NSColor(srgbRed: 0.24, green: 0.80, blue: 0.74, alpha: 1)   // not the orange of a conversation
    static let small: CGFloat = 18
    // Nothing is happening: a dot, out of the way. It opens for a conversation, a dictation, a message, or the pointer.
    var resting = false { didSet { if resting != oldValue { layoutText() } } }
    var dotColor = NSColor.lightGray { didSet { dot.layer?.backgroundColor = dotColor.cgColor } }
    private let dot = NSView(frame: NSRect(x: 5, y: 5, width: 8, height: 8))
    private var hovering = false
    private var openUntil = Date.distantPast
    let text = NSTextField(labelWithString: "")
    let meter = Meter(frame: NSRect(x: 18, y: 10, width: 40, height: 26))
    let power = Toggle(frame: NSRect(x: 182, y: 13, width: 36, height: 20))
    let bubble = NSButton()
    var toggle: (() -> Void)?
    var expand: (() -> Void)?
    var hush: (() -> Void)?
    private var heading = ""
    private var caption: String?
    private var accent = false
    private var captionEnds = Date.distantPast
    private static let narrow: CGFloat = 110
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        let rect = NSRect(x: 0, y: 0, width: 266, height: 46)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let surface = Surface(frame: rect)
        surface.autoresizesSubviews = false
        surface.hover = { [weak self] inside in
            guard let self else { return }
            self.hovering = inside
            if !inside {
                // Stay open a moment after the pointer leaves, so that reaching for the switch is not a chase.
                self.openUntil = Date().addingTimeInterval(0.8)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) { [weak self] in self?.layoutText() }
            }
            self.layoutText()
        }
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = dotColor.cgColor
        dot.isHidden = true
        surface.addSubview(dot)
        surface.wantsLayer = true
        surface.layer?.backgroundColor = NSColor(srgbRed: 0.075, green: 0.075, blue: 0.085, alpha: 0.97).cgColor
        surface.layer?.borderWidth = 0.8
        surface.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        surface.layer?.cornerRadius = 23
        contentView = surface
        text.frame = NSRect(x: 68, y: 13, width: 110, height: 20)
        text.font = .systemFont(ofSize: 13.5, weight: .medium)
        text.textColor = .white
        text.lineBreakMode = .byTruncatingTail
        meter.click = { [weak self] in self?.hush?() }
        meter.toolTip = "Clic per interrompere la voce"
        surface.addSubview(meter)
        surface.addSubview(text)
        // The voice switch: off means Voce neither listens nor speaks. Mani has its own stop in the menu.
        power.target = self
        power.action = #selector(press)
        surface.addSubview(power)
        bubble.frame = NSRect(x: 226, y: 6, width: 34, height: 34)
        bubble.isBordered = false
        bubble.bezelStyle = .regularSquare
        bubble.imagePosition = .imageOnly
        bubble.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: "Conversazione")
        bubble.contentTintColor = .white
        bubble.target = self
        bubble.action = #selector(openWindow)
        bubble.toolTip = "Mostra la conversazione e i dettati"
        surface.addSubview(bubble)
        NotificationCenter.default.addObserver(self, selector: #selector(position),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        position()
    }
    @objc func position() {
        guard let screen = NSScreen.main else { return }
        setFrameTopLeftPoint(NSPoint(x: screen.visibleFrame.midX-frame.width/2, y: screen.visibleFrame.maxY-8))
    }
    // What Voce understood, while you speak and for a moment after. An empty text clears it.
    // accent: not what was heard but what is being acted on, in the colour of the capsule.
    func caption(_ heard: String, final: Bool, accent: Bool = false) {
        caption = heard.isEmpty ? nil : heard
        self.accent = accent && caption != nil
        captionEnds = Date().addingTimeInterval(final ? 2.5 : 6)
        layoutText()
    }
    private func layoutText() {
        if caption != nil && Date() > captionEnds { caption = nil; accent = false }
        let compact = resting && caption == nil && !hovering && Date() >= openUntil
        for view in [text, meter, power, bubble] as [NSView] { view.isHidden = compact }
        dot.isHidden = !compact
        contentView?.layer?.cornerRadius = compact ? Self.small / 2 : 23
        if compact {
            let rect = NSRect(x: frame.midX - Self.small / 2, y: frame.maxY - Self.small, width: Self.small, height: Self.small)
            if frame != rect { setFrame(rect, display: true) }
            return
        }
        let shown = caption ?? heading
        let font = NSFont.systemFont(ofSize: 13.5, weight: caption == nil ? .medium : .regular)
        let color = caption == nil ? NSColor.white : accent ? NSColor(srgbRed: 1, green: 0.53, blue: 0.23, alpha: 1)
            : NSColor.white.withAlphaComponent(0.86)
        if text.stringValue != shown || text.font != font || text.textColor != color {
            text.stringValue = shown
            text.font = font
            text.textColor = color
            // A long sentence keeps its latest words in view.
            text.lineBreakMode = caption == nil ? .byTruncatingTail : .byTruncatingHead
        }
        // A state or an error gets the room its words need, up to a point. A caption can take more.
        let wanted = max(Self.narrow, min(ceil((shown as NSString).size(withAttributes: [.font: font]).width) + 6,
                                          caption == nil ? 250 : 400))
        let width = 266 - Self.narrow + wanted
        text.frame = NSRect(x: 68, y: 13, width: width - 156, height: 20)
        power.frame.origin.x = width - 84
        bubble.frame.origin.x = width - 40
        guard abs(frame.width - width) > 1 || frame.height != 46 else { return }
        // Anchored to its top edge: the dot and the open capsule hang from the same point.
        let rect = NSRect(x: frame.midX - width/2, y: frame.maxY - 46, width: width, height: 46)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            animator().setFrame(rect, display: true)
        }
    }
    @objc func press() { toggle?() }
    @objc func openWindow() { expand?() }
    func update(_ label: String, activity: String, wantsMic: Bool, level: Double, dictating: Bool = false) {
        let speaking = activity == "output"
        let active = activity != "off"
        let waiting = activity == "ready"
        let tint = dictating ? Self.dictation :
            speaking || label == "Claude occupato" || label == "Claude lavora" ? NSColor.systemPurple.blended(withFraction: 0.38, of: .white)! :
            activity == "switch" ? NSColor(srgbRed: 1, green: 0.53, blue: 0.23, alpha: 0.45) :
            label == "Claude non ascolta" ? .lightGray :
            activity == "deaf" ? NSColor(srgbRed: 1, green: 0.36, blue: 0.33, alpha: 1) :
            active ? NSColor(srgbRed: 1, green: 0.53, blue: 0.23, alpha: 1) : .lightGray
        let title: String
        switch label {
        case "Microfono spento": title = "Spenta"
        case let message where message.hasPrefix("Parakeet non caricato"): title = "Errore Parakeet"
        case "In attesa di Parakeet": title = "Parakeet…"
        case "In attesa di Claude Code": title = "Claude Code…"
        case "Caricamento di Voce…", "Avvio microfono…": title = "Microfono…"
        case "Avvio in Terminale": title = "Terminale…"
        case "Claude occupato": title = "Claude lavora"
        case "In pausa: call in corso": title = "Pausa · in call"
        // An error names its cause on the capsule itself: the first sentence of the message.
        default: title = label.split(separator: ".", maxSplits: 1).first.map(String.init) ?? label
        }
        heading = title
        layoutText()
        text.toolTip = label
        // The bars follow the real signal whenever the microphone is open, fainter until speech is detected:
        // a dead input shows as a flat line instead of looking like patient listening.
        if activity != "input" && !waiting { meter.samples = [CGFloat](repeating: 0, count: 9) }
        if speaking { meter.samples = [0.05,0.2,0.05,0.8,0.35,0.17,0.6,0.1,0.04] }
        meter.update(activity == "input" || waiting ? level : 0, waiting ? tint.withAlphaComponent(0.55) : tint)
        let hint = label == "In pausa: call in corso" ? "In pausa per la call. Dal menu: Ascolta comunque."
            : wantsMic ? "Spegni Voce" : "Accendi Voce"
        power.on = wantsMic
        if power.toolTip != hint {
            power.toolTip = hint
            power.setAccessibilityLabel(hint)
        }
    }
}
