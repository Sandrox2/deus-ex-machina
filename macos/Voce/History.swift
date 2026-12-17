import Cocoa

final class History: NSView {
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
        for view in [title,detail,buttons,rule,scroll] {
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
            scroll.topAnchor.constraint(equalTo:rule.bottomAnchor,constant:4),
            scroll.bottomAnchor.constraint(equalTo:bottomAnchor,constant:-4)
        ])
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
