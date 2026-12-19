import Cocoa

final class Flipped: NSView { override var isFlipped: Bool { true } }

struct Dictated: Codable {
    let at: Date
    let text: String
}

// The last dictations, so that a text pasted in the wrong place is not lost. They stay on this Mac, in the
// user's Library, readable by the user only: never in the speech service log, never sent to a Claude session.
final class Dictations {
    static let file = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/com.lemons.voce/dettati.json")
    static let limit = 50
    private(set) var items: [Dictated] = []

    init() {
        if let data = try? Data(contentsOf: Self.file), let saved = try? JSONDecoder().decode([Dictated].self, from: data) {
            items = Array(saved.prefix(Self.limit))
        }
    }
    func add(_ text: String) {
        items.insert(Dictated(at: Date(), text: text), at: 0)
        items = Array(items.prefix(Self.limit))
        save()
    }
    func clear() { items = []; save() }
    private func save() {
        let manager = FileManager.default
        try? manager.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: Self.file, options: .atomic)
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.file.path)
    }
}

// One dictation in the list. A click copies it.
final class Entry: NSView {
    static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "it_IT")
        f.dateFormat = "d MMM · HH:mm"
        return f
    }()
    private let when = NSTextField(labelWithString: "")
    private let body = NSTextField(wrappingLabelWithString: "")
    private let item: Dictated
    private var label: String {
        Calendar.current.isDateInToday(item.at)
            ? "oggi · " + Self.stamp.string(from: item.at).components(separatedBy: " · ").last!
            : Self.stamp.string(from: item.at)
    }

    init(_ item: Dictated) {
        self.item = item
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        when.font = .systemFont(ofSize: 12, weight: .semibold)
        when.textColor = .secondaryLabelColor
        when.stringValue = label
        body.font = .systemFont(ofSize: 15)
        body.stringValue = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        body.maximumNumberOfLines = 6
        body.isSelectable = false
        toolTip = "Clic per copiare"
        for view in [when, body] {
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
            view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10).isActive = true
            view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10).isActive = true
        }
        NSLayoutConstraint.activate([
            when.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            body.topAnchor.constraint(equalTo: when.bottomAnchor, constant: 3),
            body.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor }
    override func mouseExited(with event: NSEvent) { layer?.backgroundColor = nil }
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.text, forType: .string)
        when.stringValue = "Copiato"
        when.textColor = Capsule.dictation
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self else { return }
            self.when.stringValue = self.label
            self.when.textColor = .secondaryLabelColor
        }
    }
}

final class History: NSView {
    let tabs = NSSegmentedControl(labels: ["Conversazione", "Dettati"], trackingMode: .selectOne, target: nil, action: nil)
    let clear = NSButton(title: "Svuota", target: nil, action: nil)
    let dictatedScroll = NSScrollView()
    let list = NSStackView()
    let store = Dictations()
    let title = NSTextField(labelWithString: "Voce")
    let detail = NSTextField(wrappingLabelWithString: "Connessione…")
    let action = NSButton(title:"In pausa",target:nil,action:nil)
    let test = NSButton(title:"Prova audio",target:nil,action:nil)
    let scroll = NSScrollView()
    let content = NSTextView()
    init() {
        super.init(frame:NSRect(x:0,y:0,width:440,height:540))
        title.font = .systemFont(ofSize: 28, weight:.bold)
        detail.font = .systemFont(ofSize:14, weight:.medium)
        detail.textColor = .secondaryLabelColor
        action.bezelStyle = .rounded
        action.controlSize = .large
        action.bezelColor = .systemOrange
        test.bezelStyle = .rounded
        test.controlSize = .large
        let buttons = NSStackView(views:[action,test])
        buttons.orientation = .horizontal
        buttons.spacing = 12
        buttons.distribution = .fillProportionally
        content.isEditable = false
        content.isSelectable = true
        content.isRichText = true
        content.drawsBackground = false
        content.isVerticallyResizable = true
        content.isHorizontallyResizable = false
        content.autoresizingMask = [.width]
        content.textContainer?.widthTracksTextView = true
        content.textContainerInset = NSSize(width:4,height:12)
        scroll.documentView = content
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let rule = NSBox()
        rule.boxType = .separator
        tabs.selectedSegment = 0
        tabs.target = self
        tabs.action = #selector(choose)
        clear.bezelStyle = .rounded
        clear.target = self
        clear.action = #selector(empty)
        clear.toolTip = "Cancella i dettati salvati su questo Mac"
        let gap = NSView()
        gap.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [tabs, gap, clear])
        bar.orientation = .horizontal
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 2
        let page = Flipped()
        page.translatesAutoresizingMaskIntoConstraints = false
        list.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(list)
        dictatedScroll.documentView = page
        dictatedScroll.hasVerticalScroller = true
        dictatedScroll.drawsBackground = false
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: dictatedScroll.contentView.topAnchor),
            page.leadingAnchor.constraint(equalTo: dictatedScroll.contentView.leadingAnchor),
            page.widthAnchor.constraint(equalTo: dictatedScroll.contentView.widthAnchor),
            list.topAnchor.constraint(equalTo: page.topAnchor, constant: 8),
            list.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -8)
        ])
        for view in [title,detail,buttons,rule,bar,scroll,dictatedScroll] {
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
            view.leadingAnchor.constraint(equalTo:leadingAnchor,constant:22).isActive = true
            view.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-22).isActive = true
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo:topAnchor,constant:20),
            detail.topAnchor.constraint(equalTo:title.bottomAnchor,constant:6),
            buttons.topAnchor.constraint(equalTo:detail.bottomAnchor,constant:16),
            rule.topAnchor.constraint(equalTo:buttons.bottomAnchor,constant:20),
            bar.topAnchor.constraint(equalTo:rule.bottomAnchor,constant:12),
            scroll.topAnchor.constraint(equalTo:bar.bottomAnchor,constant:4),
            scroll.bottomAnchor.constraint(equalTo:bottomAnchor,constant:-4),
            dictatedScroll.topAnchor.constraint(equalTo:bar.bottomAnchor,constant:4),
            dictatedScroll.bottomAnchor.constraint(equalTo:bottomAnchor,constant:-4)
        ])
        fill()
        choose()
    }
    @objc func choose() {
        let dictations = tabs.selectedSegment == 1
        scroll.isHidden = dictations
        dictatedScroll.isHidden = !dictations
        clear.isHidden = !dictations || store.items.isEmpty
    }
    @objc func empty() { store.clear(); fill(); choose() }
    // A new dictation goes on top and, when no conversation is showing, the list comes forward.
    func dictated(_ text: String, show: Bool) {
        store.add(text)
        fill()
        if show { tabs.selectedSegment = 1 }
        choose()
    }
    private func fill() {
        list.arrangedSubviews.forEach { list.removeArrangedSubview($0); $0.removeFromSuperview() }
        if store.items.isEmpty {
            let none = NSTextField(wrappingLabelWithString: "Nessun dettato. Tieni premuto ⌃ e parla, oppure due tocchi di ⌃ per lasciarla aperta.")
            none.textColor = .secondaryLabelColor
            none.font = .systemFont(ofSize: 14)
            list.addArrangedSubview(none)
            return
        }
        for item in store.items {
            let entry = Entry(item)
            list.addArrangedSubview(entry)
            entry.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }
    }
    required init?(coder:NSCoder){ fatalError() }
    private var lastNotice = ("", Date.distantPast)
    func line(_ who:String,_ text:String) {
        guard let store = content.textStorage else { return }
        if who == "Voce" {
            // The same problem is reported once, not at every retry.
            if lastNotice.0 == text && Date().timeIntervalSince(lastNotice.1) < 120 { return }
            lastNotice = (text, Date())
        }
        let color: NSColor = who == "Tu" ? .systemOrange : who == "Claude" ? .systemPurple
            : who.hasPrefix("Claude") ? NSColor.systemPurple.withAlphaComponent(0.55) : .secondaryLabelColor
        store.append(NSAttributedString(string:who+"\n",attributes:[.foregroundColor:color,.font:NSFont.systemFont(ofSize:13,weight:.semibold)]))
        store.append(NSAttributedString(string:text+"\n\n",attributes:[.foregroundColor:NSColor.labelColor,.font:NSFont.systemFont(ofSize:16)]))
        content.scrollToEndOfDocument(nil)
    }
}
