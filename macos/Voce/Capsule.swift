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

final class Capsule: NSPanel {
    let text = NSTextField(labelWithString: "")
    let meter = Meter(frame: NSRect(x: 18, y: 10, width: 40, height: 26))
    let mute = NSButton()
    var toggle: (() -> Void)?
    var expand: (() -> Void)?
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
        let surface = NSView(frame: rect)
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
        surface.addSubview(meter)
        surface.addSubview(text)
        for (button, x, action) in [(mute, 183, #selector(press)), (NSButton(), 222, #selector(openWindow))] {
            button.frame = NSRect(x: x, y: 6, width: 34, height: 34)
            button.isBordered = false
            button.bezelStyle = .regularSquare
            button.imagePosition = .imageOnly
            button.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: "Conversazione")
            button.contentTintColor = .white
            button.target = self
            button.action = action
            button.toolTip = "Mostra la conversazione"
            surface.addSubview(button)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(position),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        position()
    }
    @objc func position() {
        guard let screen = NSScreen.main else { return }
        setFrameTopLeftPoint(NSPoint(x: screen.visibleFrame.midX-frame.width/2, y: screen.visibleFrame.maxY-8))
    }
    @objc func press() { toggle?() }
    @objc func openWindow() { expand?() }
    func update(_ label: String, activity: String, wantsMic: Bool, level: Double) {
        let speaking = activity == "output"
        let active = activity != "off"
        let tint = speaking ? NSColor.systemPurple.blended(withFraction: 0.38, of: .white)! :
            active ? NSColor(srgbRed: 1, green: 0.53, blue: 0.23, alpha: 1) : .lightGray
        let title: String
        switch label {
        case "Microfono spento": title = "In pausa"
        case let message where message.hasPrefix("Parakeet non caricato"): title = "Errore Parakeet"
        case "In attesa di Parakeet": title = "Parakeet…"
        case "In attesa di Claude Code": title = "Claude Code…"
        case "Caricamento di Voce…", "Avvio microfono…": title = "Microfono…"
        case "Avvio in Terminale": title = "Terminale…"
        case "Claude occupato": title = "Claude lavora"
        default: title = label.count > 17 ? "Controlla Voce" : label
        }
        if text.stringValue != title { text.stringValue = title }
        text.toolTip = label
        if activity != "input" { meter.samples = [CGFloat](repeating: 0, count: 9) }
        if speaking { meter.samples = [0.05,0.2,0.05,0.8,0.35,0.17,0.6,0.1,0.04] }
        meter.update(activity == "input" ? level : 0, tint)
        let hint = wantsMic ? (active ? "Disattiva microfono" : "Annulla avvio") : "Attiva microfono"
        if mute.toolTip != hint {
            mute.image = NSImage(systemSymbolName: active ? "mic.fill" : "mic.slash.fill", accessibilityDescription: hint)
            mute.toolTip = hint
            mute.setAccessibilityLabel(hint)
        }
        mute.contentTintColor = tint
    }
}
