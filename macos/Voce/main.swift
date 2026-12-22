import Cocoa
import AVFoundation
import ServiceManagement

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    // Appunti: the last dictation one click away, and the ones before it. Filled each time the menu opens.
    let notesMenu = NSMenu()
    static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "it_IT")
        f.dateFormat = "HH:mm"
        return f
    }()
    /// What the session with the voice is doing, and the sessions to pass it to with one click.
    private func fillSessions(_ menu: NSMenu) {
        menu.removeAllItems()
        func line(_ title: String) {
            let row = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            row.isEnabled = false
            menu.addItem(row)
        }
        line(claude.detail)
        menu.addItem(.separator())
        for other in claude.others {
            let row = NSMenuItem(title: "Passa la voce a «\(Session.short(other.name.isEmpty ? "sessione \(other.pid)" : other.name, 40))»",
                                 action: #selector(moveVoice(_:)), keyEquivalent: "")
            row.target = self
            row.representedObject = other.pid
            menu.addItem(row)
        }
        line(claude.others.isEmpty ? "Per passarla a un’altra finestra scrivi lì «voce»" : "Per un’altra finestra ancora scrivi lì «voce»")
    }
    @objc func moveVoice(_ sender: NSMenuItem) {
        guard let pid = sender.representedObject as? Int else { return }
        var request = URLRequest(url: Connection.home.appendingPathComponent("passa/\(pid)"), timeoutInterval: 2)
        request.httpMethod = "POST"
        request.httpBody = Data()
        Task { @MainActor in
            let reply = try? await session.data(for: request).0
            let done = reply.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["ok"] as? Bool == true
            Trace.write(done ? "voice moved from the menu" : "voice not moved: that session no longer waits")
            if !done { capsule.caption("Quella sessione non aspetta più: scrivi lì «voce»", final: true, accent: true) }
            try? await Task.sleep(nanoseconds: 400_000_000)     // it takes the voice within a quarter of a second
            check()
        }
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === sessionMenu { return fillSessions(menu) }
        guard menu === notesMenu else { return }
        menu.removeAllItems()
        let items = history.store.items
        guard let latest = items.first else {
            let none = NSMenuItem(title: "Nessun dettato", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
            return
        }
        let first = NSMenuItem(title: "Copia l’ultimo dettato", action: #selector(copyDictation(_:)), keyEquivalent: "c")
        first.keyEquivalentModifierMask = [.command, .shift]
        first.target = self
        first.representedObject = latest.text
        first.toolTip = latest.text
        menu.addItem(first)
        menu.addItem(.separator())
        for item in items.prefix(15) {
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
            let short = text.count > 58 ? String(text.prefix(57)) + "…" : text
            let day = Calendar.current.isDateInToday(item.at) ? "" : Entry.stamp.string(from: item.at).components(separatedBy: " · ").first! + "  "
            let row = NSMenuItem(title: day + Self.clock.string(from: item.at) + "   " + short, action: #selector(copyDictation(_:)), keyEquivalent: "")
            row.target = self
            row.representedObject = item.text
            row.toolTip = text
            menu.addItem(row)
        }
        menu.addItem(.separator())
        let all = NSMenuItem(title: items.count > 15 ? "Tutti i \(items.count) dettati…" : "Apri l’elenco…", action: #selector(showDictations), keyEquivalent: "")
        all.target = self
        menu.addItem(all)
    }
    @objc func copyDictation(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        capsule.caption("Copiato negli appunti", final: true, accent: true)
    }
    @objc func showDictations() {
        history.tabs.selectedSegment = 1
        history.choose()
        show()
    }
    var capsule: Capsule!
    var shortcut: Shortcut?
    var amplitude = 0.0
    var window: NSWindow!
    let history = History()
    var conversation: Conversation?
    var activation = 0
    var queuedAt: Date?
    var launchAttempt = 0
    var triedRecovery = false
    var healthySince: Date?
    var caller = ""
    var newSession = false
    // A fresh voice session was just requested: one Terminal tab per click, even on a double click.
    var freshAfter = Date.distantPast
    static let useSession = "Scrivi «voce» nella sessione di Claude. Dal menu: Nuova sessione di Claude a voce"
    // Mani is independent of voice: a Claude session can use the Mac without anyone speaking. This is its own
    // emergency stop, in the menu. While the file exists the Mani bridge refuses every action (src/hands/mani_mcp.py).
    var handsOn: Bool { !FileManager.default.fileExists(atPath: handsOff.path) }
    @objc func toggleHands() { handsStopped = false; hands(!handsOn); render() }
    // Escape twice stops Mani for the work in progress, not for good: it used to leave every session without hands
    // until someone thought of the menu. The next phrase, or switching voice off, gives them back. A block chosen
    // in the menu is never lifted from here.
    var handsStopped = false
    func handsBack() {
        guard handsStopped else { return }
        handsStopped = false
        if !handsOn { hands(true) }
        if notice == Self.stopped { notice = nil }
    }
    static let stopped = "Fermato. Mani ferme fino alla prossima frase"
    // Push to talk while a conversation is on. It outlives a device change or a handover, not switching voice off.
    var talk = PushToTalk()
    func setTalk(_ on: Bool) {
        talk.on = on
        conversation?.pushToTalk = on
        Trace.write(on ? "push to talk" : "always listening")
        capsule.caption(on ? "Ti sento solo con ⌃ premuto" : "Ascolto sempre", final: true, accent: true)
        render()
    }
    @objc func toggleTalk() { setTalk(!talk.on) }
    @objc func chooseLanguage(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String else { return }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:8771/lingua")!, timeoutInterval: 2)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["lingua": code])
        language = code
        render()
        Task { @MainActor in
            _ = try? await session.data(for: request)
            Trace.write("language " + code)
            check()
        }
    }
    let handsOff = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cua-driver/mani.off")
    func hands(_ on: Bool) {
        if on { try? FileManager.default.removeItem(at: handsOff) }
        else {
            try? FileManager.default.createDirectory(at: handsOff.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: handsOff.path, contents: nil)
        }
        Trace.write(on ? "hands on" : "hands off")
    }
    var stale = false
    var modelFailed = false
    var item: NSStatusItem!
    var timer: Timer?
    var state = Connection()
    var checking = false
    var failures = 0
    var launchAfter = Date.distantPast
    // The app stays open to dictate: starting it does not open a Claude session. The switch, the shortcut and
    // the menu do.
    var launchWhenOffline = false
    let dictation = Dictation()
    let phone = Phone()
    var dictating: String?
    // The switch looks on only when it is asking for a conversation, not merely because the app is open.
    var conversing: Bool { state.wantsMic && (state.reachable || waitingForLaunch || launchWhenOffline) }
    var waitingForLaunch = false
    var applied = false
    var activity = "off"
    var notice: String?
    let micItem = NSMenuItem(title: "Accendi Voce", action: #selector(toggleMic), keyEquivalent: "m")
    let talkItem = NSMenuItem(title: "Ascolta solo con ⌃ premuto", action: #selector(toggleTalk), keyEquivalent: "")
    let handsItem = NSMenuItem(title: "Mani: controllo del Mac", action: #selector(toggleHands), keyEquivalent: "")
    let anywayItem = NSMenuItem(title: "Ascolta comunque", action: #selector(listenAnyway), keyEquivalent: "")
    let infoItem = NSMenuItem(title: "Connessione…", action: nil, keyEquivalent: "")
    // Which session has the voice, what it is doing, and the others the voice can move to.
    var claude = Session()
    let sessionItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let sessionMenu = NSMenu()
    let startup = NSMenuItem(title: "Nuova sessione di Claude a voce", action: #selector(startAssistant), keyEquivalent: "n")
    let phoneItem = NSMenuItem(title: "Chiama dal telefono…", action: #selector(usePhone), keyEquivalent: "")
    let awakeItem = NSMenuItem(title: "Resta sveglio per il telefono (a corrente)", action: #selector(toggleAwake), keyEquivalent: "")
    let behindItem = NSMenuItem(title: "Blocca il Mac quando lascio Sill da fuori casa", action: #selector(toggleBehind), keyEquivalent: "")
    let capsuleItem = NSMenuItem(title: "Mostra la capsula quando serve", action: #selector(toggleCapsule), keyEquivalent: "")
    let phoneApp = PhoneApp()
    let renewItem = NSMenuItem(title: "App del telefono", action: #selector(renewPhoneApp), keyEquivalent: "")
    let forgetItem = NSMenuItem(title: "Dimentica i telefoni abbinati", action: #selector(forgetPhones), keyEquivalent: "")
    let dictationItem = NSMenuItem(title: "Dettatura · tieni ⌃ o due tocchi", action: #selector(toggleDictation), keyEquivalent: "")
    let liveItem = NSMenuItem(title: "Scrivi mentre parlo", action: #selector(toggleLive), keyEquivalent: "")
    let loginItem = NSMenuItem(title: "Apri Voce all’avvio del Mac", action: #selector(toggleLogin), keyEquivalent: "")
    // Which engine transcribes depends on the language: fixed Italian or English waits about half a second for a model
    // that accepts a language, Automatic is Parakeet alone in a tenth of a second. The ears own the choice.
    static let languageNames = ["auto": "automatico", "it": "italiano", "en": "inglese"]
    static let engineNames = ["parakeet": "Parakeet", "whisper": "Whisper", "elevenlabs": "ElevenLabs",
                              "openai": "OpenAI", "groq": "Groq"]
    var engines: [String: String] = [:]
    let languageNote = NSMenuItem(title: "Dettatura: sempre Parakeet · locale", action: nil, keyEquivalent: "")
    // Engine, where it runs, language: «Parakeet · locale · automatico», «ElevenLabs · cloud · italiano».
    func languageTitle(_ code: String) -> String {
        let language = Self.languageNames[code] ?? code
        guard let engine = engines[code] else { return language.prefix(1).uppercased() + language.dropFirst() }
        let place = engine == "parakeet" || engine == "whisper" ? "locale" : "cloud"
        return "\(Self.engineNames[engine] ?? engine) · \(place) · \(language)"
    }
    let languageItems: [(String, NSMenuItem)] = [("auto", "Automatico"), ("it", "Italiano"), ("en", "Inglese")].map {
        let row = NSMenuItem(title: $0.1, action: #selector(chooseLanguage(_:)), keyEquivalent: "")
        row.representedObject = $0.0
        return ($0.0, row)
    }
    var language = ""
    var languages: [String] = []
    let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 1.5
        c.timeoutIntervalForResource = 2
        c.connectionProxyDictionary = [:]
        return URLSession(configuration: c)
    }()

    func applicationDidFinishLaunching(_ n: Notification) {
        state.requestMic(true)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 620),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Voce"
        window.minSize = NSSize(width: 350, height: 320)
        window.contentView = history
        window.center()
        window.isReleasedWhenClosed = false
        history.action.target = self
        history.action.action = #selector(toggleMic)
        history.test.target = self
        history.test.action = #selector(testVoice)
        capsule = Capsule()
        capsule.toggle = { [weak self] in self?.toggleMic() }
        capsule.expand = { [weak self] in self?.show() }
        capsule.hush = { [weak self] in self?.conversation?.audio.silence() }
        shortcut = Shortcut { [weak self] in self?.toggleMic() }
        capsule.banned = UserDefaults.standard.bool(forKey: "hideCapsule")
        if capsule.banned { show() }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.autoenablesItems = false
        infoItem.isEnabled = false
        menu.addItem(infoItem)
        sessionMenu.delegate = self
        sessionMenu.autoenablesItems = false
        sessionItem.submenu = sessionMenu
        sessionItem.isHidden = true
        menu.addItem(sessionItem)
        let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "dev"
        let revision = Bundle.main.object(forInfoDictionaryKey:"GitCommit") as? String ?? "local"
        let build = NSMenuItem(title:"Voce " + version + " · " + revision.prefix(8), action:nil, keyEquivalent:"")
        build.isEnabled = false
        menu.addItem(.separator())
        // The state, four things to do, and everything that is set once under Impostazioni.
        let settings = NSMenu()
        settings.autoenablesItems = false
        micItem.target = self
        menu.addItem(micItem)
        talkItem.target = self
        talkItem.toolTip = "Per i posti rumorosi. In conversazione: tieni premuto ⌃, parla, rilascia. Due tocchi di ⌃ per tornare all’ascolto continuo."
        menu.addItem(talkItem)
        startup.target = self
        startup.toolTip = "Apre Claude Code in una scheda nuova di Terminale e ci porta la voce, anche se un’altra sessione la tiene."
        menu.addItem(startup)
        phoneItem.target = self
        phoneItem.toolTip = "Parla con Claude dal telefono, anche fuori casa, e vedi lo schermo del Mac. Passa solo dalla tua rete Tailscale."
        menu.addItem(phoneItem)
        anywayItem.target = self
        anywayItem.isHidden = true
        menu.addItem(anywayItem)
        handsItem.target = self
        handsItem.toolTip = "Blocco d’emergenza: senza la spunta Claude non può agire sul Mac, in nessuna sessione."
        menu.addItem(handsItem)
        add(menu, "Conversazione e dettati", #selector(toggle))
        let notesRow = NSMenuItem(title: "Appunti", action: nil, keyEquivalent: "")
        notesRow.toolTip = "Gli ultimi dettati: un clic li copia."
        notesMenu.delegate = self
        notesMenu.autoenablesItems = false
        notesRow.submenu = notesMenu
        menu.addItem(notesRow)
        dictationItem.target = self
        dictationItem.toolTip = "Senza una conversazione in ascolto. Tieni premuto ⌃, parla, rilascia. Oppure due tocchi di ⌃, parla quanto vuoi, un altro tocco per finire (Esc annulla). Intanto puoi cliccare e cambiare pagina o app: il testo finisce nel campo dove sei quando lasci. Lo trascrive Parakeet, su questo Mac."
        settings.addItem(dictationItem)
        liveItem.target = self
        liveItem.toolTip = "Le parole compaiono mentre le dici e si correggono al rilascio. Senza la spunta il testo arriva tutto insieme alla fine."
        settings.addItem(liveItem)
        let languageMenu = NSMenu()
        languageMenu.autoenablesItems = false
        for (_, row) in languageItems { row.target = self; languageMenu.addItem(row) }
        languageMenu.addItem(.separator())
        languageNote.isEnabled = false
        languageMenu.addItem(languageNote)
        let languageRow = NSMenuItem(title: "Trascrizione", action: nil, keyEquivalent: "")
        languageRow.submenu = languageMenu
        settings.addItem(languageRow)
        loginItem.target = self
        settings.addItem(loginItem)
        awakeItem.target = self
        awakeItem.toolTip = "In stop il Mac non può rispondere al telefono. Lo schermo si spegne comunque; a batteria o a coperchio chiuso va in stop."
        settings.addItem(awakeItem)
        behindItem.target = self
        behindItem.toolTip = "Mezzo minuto dopo, e mai durante una chiamata. Il blocco di Sill va lasciato spento: delle chiamate non sa niente."
        settings.addItem(behindItem)
        renewItem.target = self
        renewItem.toolTip = "Con un account Apple gratuito iOS la apre per sette giorni. Voce la rinnova da sola una volta al giorno, se il telefono è sul Wi-Fi del Mac o attaccato. Un clic lo fa adesso."
        settings.addItem(renewItem)
        phoneApp.changed = { [weak self] in self?.render() }
        phoneApp.tell = { [weak self] in self?.tell($0, seconds: 6) }
        forgetItem.target = self
        settings.addItem(forgetItem)
        capsuleItem.target = self
        capsuleItem.toolTip = "Compare per una conversazione, una dettatura o un messaggio, poi sparisce."
        settings.addItem(capsuleItem)
        settings.addItem(.separator())
        add(settings, "Prova audio", #selector(testVoice))
        add(settings, "Riconnetti", #selector(reconnect))
        settings.addItem(.separator())
        let keys = NSMenuItem(title: shortcut?.registered == true ? "Accendi e spegni Voce    ⌃⌥Spazio" : "⌃⌥Spazio non disponibile", action: nil, keyEquivalent: "")
        keys.isEnabled = false
        settings.addItem(keys)
        settings.addItem(build)
        let settingsRow = NSMenuItem(title: "Impostazioni", action: nil, keyEquivalent: "")
        settingsRow.submenu = settings
        menu.addItem(settingsRow)
        menu.addItem(.separator())
        add(menu, "Esci da Voce", #selector(quit), "q")
        item.menu = menu
        // The same menu with a right click on the capsule.
        capsule.contentView?.menu = menu
        setUpDictation()
        phone.onCall = { [weak self] in self?.phoneCalled() }
        phone.onEnd = { [weak self] in self?.phoneLeft() }
        phone.onChange = { [weak self] in self?.render() }
        phone.onNew = { [weak self] in self?.startAssistant() }
        phone.onMute = { [weak self] in self?.conversation?.pushToTalk = $0 }
        phone.onHold = { [weak self] in
            switch $0 {
            case .press: self?.conversation?.press()
            case .send: self?.conversation?.release()
            case .drop: self?.conversation?.drop()
            }
        }
        phone.open()
        render()
        check()
        let tick = Timer(timeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.check() } }
        timer = tick
        RunLoop.main.add(tick,forMode:.common)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(sleeping),
            name: NSWorkspace.willSleepNotification, object: nil)
    }

    func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "") {
        let row = NSMenuItem(title: title, action: action, keyEquivalent: key)
        row.target = self
        menu.addItem(row)
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    @objc func toggle() {
        if window.isVisible && NSApp.isActive { window.orderOut(nil) } else { show() }
    }
    @objc func toggleCapsule() {
        capsule.banned.toggle()
        if !capsule.banned { capsule.position() }
        UserDefaults.standard.set(capsule.banned, forKey: "hideCapsule")
        render()
    }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func sleeping() { phone.hangUp("Il Mac va in stop."); requestMic(false) }
    // The switch: capsule, menu, window and Control-Option-Space. Voice only: listening and speech.
    @objc func toggleMic() {
        if phone.calling { phone.hangUp() } else { requestMic(!conversing) }
    }

    // Dictation: the key held alone, while no conversation is listening. `defaults write com.lemons.voce dictationKey`
    // takes leftControl (default), rightControl, rightOption, leftOption, rightCommand, leftCommand, fn or none.
    var dictationKey: String { UserDefaults.standard.string(forKey: "dictationKey") ?? "leftControl" }
    // Something to know, on the capsule for as long as it takes to read it. With the capsule hidden it stays in the menu.
    func tell(_ message: String, seconds: TimeInterval = 4, stays: Bool = false) {
        Trace.write("notice: " + message.prefix(40))
        if stays || capsule.banned { notice = message } else { capsule.caption(message, final: true, accent: true, seconds: seconds) }
        render()
    }
    func setUpDictation() {
        dictation.allowed = { [weak self] in self?.conversation == nil && self?.applied == false }
        dictation.onState = { [weak self] name, level in
            guard let self, self.conversation == nil else { return }
            let title = name == "recording" ? "Dettatura" : name == "latched" ? "Dettatura · ⌃ per finire"
                : name == "transcribing" ? "Trascrivo…" : nil
            let changed = title != self.dictating
            self.dictating = title
            self.capsule.dictates = name == "recording" || name == "latched"
            if changed && name == "recording" && self.notice != Dictation.trustNotice { self.notice = nil }       // read by now
            self.activity = self.capsule.dictates ? "input" : name == "transcribing" ? "ready" : "off"
            self.amplitude = level
            // The level arrives twelve times a second: only the capsule follows it, the menu changes with the state.
            if changed { self.render() }
            else { self.capsule.update(self.label, activity: self.activity, wantsMic: self.conversing, level: level, dictating: true) }
        }
        dictation.writesLive = { UserDefaults.standard.object(forKey: "liveDictation") as? Bool ?? true }
        dictation.onWords = { [weak self] in self?.capsule.words($0) }
        dictation.onText = { [weak self] text in
            self?.notice = nil
            self?.history.dictated(text, show: true)
        }
        // Said for as long as it takes to read it. A missing permission stays: without it there is no dictation.
        dictation.onNotice = { [weak self] in self?.tell($0, stays: $0 == Dictation.trustNotice) }
        dictation.onKept = { [weak self] in self?.capsule.caption($0, final: true, accent: true) }
        dictation.conversing = { [weak self] in self?.conversation != nil && self?.phone.calling == false }
        dictation.onTalk = { [weak self] event, tap in
            guard let self, let conversation = self.conversation else { return }
            let was = self.talk.on
            let action = self.talk.receive(event, tap: tap)
            switch action {
            case .press: conversation.press()
            case .send: conversation.release()
            case .drop: conversation.drop()
            }
            if self.talk.on != was || event == .latch { self.setTalk(self.talk.on) }
        }
        dictation.onDoubleEscape = { [weak self] in self?.halt() }
        dictation.use(key: dictationKey)
        dictation.listen()
        if !UserDefaults.standard.bool(forKey: "loginAsked") {
            UserDefaults.standard.set(true, forKey: "loginAsked")
            setLogin(true)
        }
    }
    @objc func toggleDictation() {
        UserDefaults.standard.set(dictation.enabled ? "none" : "leftControl", forKey: "dictationKey")
        dictation.use(key: dictationKey)
        if dictation.enabled { dictation.listen() }
        render()
    }
    @objc func toggleLive() { UserDefaults.standard.set(!dictation.writesLive(), forKey: "liveDictation"); render() }
    var opensAtLogin: Bool {
        if #available(macOS 13.0, *) { return SMAppService.mainApp.status == .enabled }
        return false
    }
    func setLogin(_ on: Bool) {
        guard #available(macOS 13.0, *) else { return }
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { Trace.write("login item not changed") }
    }
    @objc func toggleLogin() { setLogin(!opensAtLogin); render() }

    // Escape twice while a conversation is on: the voice stops, the phrase is dropped, Claude is told to stop and
    // Mani are stopped until the next phrase (handsBack).
    func halt() {
        guard let conversation else { return }
        Trace.write("stopped with Escape twice")
        conversation.halt()
        if handsOn { handsStopped = true; hands(false) }
        notice = Self.stopped
        render()
    }
    // MARK: a call from the phone. Its microphone and loudspeaker take the place of this Mac's, whose own microphone is
    // closed meanwhile; what was on before comes back when the phone hangs up.
    @objc func usePhone() { if phone.calling { phone.hangUp() } else { phone.pair() } }
    @objc func forgetPhones() { phone.forget(); render() }
    @objc func toggleAwake() { phone.reachable.toggle(); render() }
    @objc func toggleBehind() { phone.closesBehind.toggle(); render() }
    func phoneCalled() {
        state.phone = true
        dropConversation()
        dictation.finish()
        dictating = nil                     // it ends unseen: from here on the capsule and the phone show the call
        capsule.caption("Chiamata dal telefono", final: true, accent: true)
        if state.reachable || waitingForLaunch { requestMic(true) } else { startAssistant() }
    }
    // Hung up, the conversation is over: this Mac does not start listening to a room the caller may not be in.
    func phoneLeft() {
        state.phone = false
        dropConversation()
        requestMic(false)
        capsule.caption("Chiamata finita", final: true, accent: true)
    }
    func dropConversation() {
        conversation?.stop()
        conversation = nil
        activation += 1
        applied = false
        activity = "off"
        amplitude = 0
    }
    @objc func listenAnyway() {
        guard state.wantsMic && state.blocked else { return }
        Trace.write("listening during a call on request")
        state.insist()
        syncMic()
        render()
    }
    func requestMic(_ on: Bool) {
        notice = nil
        triedRecovery = false
        state.requestMic(on)
        if !on {
            capsule.caption("", final: true)
            launchWhenOffline = false
            talk.on = false
            handsBack()
        }
        if on && !state.reachable && !waitingForLaunch {
            launchWhenOffline = true
            check()
        }
        syncMic()
        render()
    }

    func syncMic() {
        let on = state.canStart
        guard on != applied else { return }
        applied = on
        activation += 1
        let ticket = activation
        if !on {
            conversation?.stop()
            conversation = nil
            activity = "off"
            amplitude = 0
            return
        }
        Task { @MainActor in
            let granted = phone.calling ? true : await AVCaptureDevice.requestAccess(for: .audio)
            guard ticket == activation && state.canStart else { return }
            guard granted else { fail("Consenti il microfono a Voce in Impostazioni di Sistema."); return }
            // Dictation left open with two taps: what was said is written, and nothing of it stays on the capsule.
            dictation.finish()
            dictating = nil
            capsule.dictates = false
            let c = Conversation(audio: phone.audio)
            conversation = c
            c.pushToTalk = phone.calling ? phone.muted : talk.on
            c.onState = { [weak self] name, level in
                guard let self, self.activation == ticket else { return }
                self.amplitude = level
                self.phone.show(self.label, self.tint(name), level, working: self.working, stuck: self.stuck)
                if name != self.activity {
                    if name == "deaf" { Trace.write("no signal: every sample is zero") }
                    self.activity = name
                    self.render()
                } else if name == "input" || name == "ready" || name == "switch" {
                    self.capsule.update(self.label,activity:name,wantsMic:true,level:level)
                }
            }
            c.onReady = { [weak self] in
                self?.notice = nil
                self?.render()
            }
            c.onLine = { [weak self] who, text in
                self?.history.line(who,text)
                self?.phone.line(who,text)
                if who == "Tu" { self?.handsBack(); self?.capsule.caption(text, final: true) }
            }
            c.onPartial = { [weak self] in self?.capsule.caption($0, final: false); self?.phone.partial($0) }
            c.onTarget = { [weak self] in self?.capsule.caption("▸ " + $0, final: true, accent: true); self?.phone.partial("▸ " + $0) }
            c.onDevice = { [weak self] in self?.capsule.caption($0, final: true) }
            c.onError = { [weak self] message in
                Trace.write("notice: " + message)
                self?.history.line("Voce",message)
                self?.notice = message
                self?.render()
            }
            do { try c.start() }
            catch { fail("Microfono non disponibile. Controlla l’ingresso audio.") }
        }
    }

    func fail(_ message: String) {
        Trace.write("fail: " + message)
        requestMic(false)
        notice = message
        history.line("Voce",message)
        render()
        show()
    }

    @objc func testVoice() {
        guard let conversation, activity != "off" else { NSSound.beep(); return }
        conversation.audio.speak("Prova audio. Questa è la voce del tuo Mac.")
    }
    @objc func reconnect() {
        notice = nil
        resetPage()
        if !state.reachable && !waitingForLaunch {
            // Explicit reconnect can adopt the new session only if audio was requested.
            state.requestMic(state.wantsMic)
            launchWhenOffline = true
        }
        check()
    }
    func resetPage() {
        state.pageReady = false
        syncMic()
        render()
    }

    func probe(_ url: URL) async -> [String: Any]? {
        do {
            let (data, response) = try await session.data(from: url)
            guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200,
                  data.count < 8192 else { return nil }
            return try JSONSerialization.jsonObject(with: data) as? [String: Any]
        } catch { return nil }
    }

    func check() {
        guard !checking else { return }
        checking = true
        Task { @MainActor in
            async let queue = probe(Connection.home.appendingPathComponent("coda"))
            async let stt = probe(URL(string: "http://127.0.0.1:8771/stato")!)
            let (q, s) = await (queue, stt)
            checking = false
            let others = MicrophoneUse.others()
            if state.microphone(inUse: !others.isEmpty) {
                caller = others.first.map { NSRunningApplication(processIdentifier: $0.pid)?.localizedName ?? $0.bundle } ?? ""
                Trace.write(others.isEmpty ? "microphone free again"
                            : "microphone in use by " + others.map { $0.bundle.isEmpty ? "pid \($0.pid)" : $0.bundle }.joined(separator: ", "))
            }
            let online = q?["in_attesa"] is Int && q?["attiva"] is Bool
            modelFailed = s?["errore"] as? Bool == true
            if let chosen = s?["lingua"] as? String { language = chosen }
            languages = s?["lingue"] as? [String] ?? []
            engines = s?["motori"] as? [String: String] ?? [:]
            // Dictation needs Parakeet even when no Claude session has started it.
            if s == nil && dictation.enabled { Ears.start() }
            if dictation.enabled || conversation != nil { dictation.listen() }
            if notice == Dictation.trustNotice && dictation.ready { notice = nil }
            failures = online ? 0 : failures + 1
            let handover = q?["passaggio"] as? Bool == true
            if handover && state.assistant != nil && (q?["claude"] as? Int) != state.assistant { Trace.write("voice moved to another session") }
            let changed = state.update(server: online, ears: s?["pronto"] as? Bool == true, pid: q?["claude"] as? Int,
                                       handover: handover)
            if changed { resetPage() }
            claude = Session(online ? q : nil)
            if changed && handover && !claude.name.isEmpty {
                capsule.caption("Voce in «\(Session.short(claude.name, 30))»", final: true, accent: true)
            }
            // Whoever is on the phone called this Mac, not one session: the call goes on with the next one, also with
            // one that came up later than expected.
            if online && phone.calling && !state.wantsMic { state.requestMic(true) }
            if online {
                if waitingForLaunch || notice == Self.useSession { notice = nil; waitingForLaunch = false }
                launchAfter = .distantPast
                launchWhenOffline = false
                state.pageReady = true
                if (q?["in_attesa"] as? Int ?? 0) > 0 {
                    if queuedAt == nil { queuedAt = Date() }
                } else { queuedAt = nil }
                stale = queuedAt.map { Date().timeIntervalSince($0) > 5 } ?? false
                if let c = conversation, !phone.calling {      // a phone on the move has its own patience
                    let quiet = Date().timeIntervalSince(c.audio.lastFrame)
                    if quiet > 4 {
                        healthySince = nil
                        if triedRecovery { fail("Nessun segnale dal microfono. Controlla l’ingresso."); return }
                        triedRecovery = true
                        resetPage()
                        state.pageReady = true
                    } else if quiet < 1 {
                        // One recovery per incident: ten steady seconds make the next device change a new one.
                        if let since = healthySince { if Date().timeIntervalSince(since) > 10 { triedRecovery = false } }
                        else { healthySince = Date() }
                    }
                } else { healthySince = nil }
            } else if waitingForLaunch && Date() >= launchAfter {
                launchError("Claude non risponde. Controlla il pannello di Terminale.")
            } else if launchWhenOffline && failures >= 1 && q == nil && Date() >= launchAfter {
                launchWhenOffline = false
                launch()
            }
            syncMic()
            phone.tick()
            // Not `wantsMic`: that is already on when the app opens, before anybody speaks.
            phoneApp.tick(free: conversation == nil && !conversing && !phone.calling && dictating == nil && !LockScreen.now().locked)
            render()
        }
    }
    @objc func renewPhoneApp() { phoneApp.now() }

    // Always a fresh Claude Code tab that opens voice. If another session holds it, voce_apri there takes it over
    // and the microphone stays on through the handover.
    @objc func startAssistant() {
        guard Date() >= freshAfter, !(waitingForLaunch && !state.reachable) else { return }
        freshAfter = Date().addingTimeInterval(15)
        newSession = true
        if state.reachable {
            requestMic(true)
            launch()
        } else {
            launchAfter = .distantPast
            requestMic(true)
        }
    }
    // Claude Code sessions already open, whatever they are doing.
    func sessionsOpen() -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        task.arguments = ["-x", "claude"]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return false }
        task.waitUntilExit()
        return task.terminationStatus == 0
    }
    func launch() {
        guard Date() >= launchAfter else { return }
        // Voice can start inside a session that is already at work: do not open another one behind the user's back.
        if !newSession && sessionsOpen() {
            launchAfter = Date().addingTimeInterval(5)
            launchWhenOffline = true
            if notice != Self.useSession { Trace.write("waiting for voice in an open session") }
            notice = Self.useSession
            render()
            return
        }
        let fresh = newSession
        newSession = false
        launchAttempt += 1
        let attempt = launchAttempt
        launchAfter = Date().addingTimeInterval(60)
        waitingForLaunch = true
        notice = "Avvio in Terminale"
        guard let command = Bundle.main.path(forResource: "Avvia-Claude", ofType: "command"),
              let script = Bundle.main.path(forResource: "Terminal", ofType: "applescript")
        else { launchError(); return }
        openTab(script, command, fresh, attempt, again: phone.calling)
    }
    private func openTab(_ script: String, _ command: String, _ fresh: Bool, _ attempt: Int, again: Bool) {
        let task = Process(), trouble = Pipe()
        task.executableURL = URL(fileURLWithPath:"/usr/bin/osascript")
        // --nuova: the launcher starts Claude even while another session holds the voice.
        task.arguments = [script, command, Phone.macLocked ? "" : NSHomeDirectory() + "/.cua-driver/mani.sock"] + (fresh ? ["--nuova"] : [])
        task.standardError = trouble
        task.terminationHandler = { process in
            guard process.terminationStatus != 0 else { return }
            let why = String(decoding: trouble.fileHandleForReading.availableData, as: UTF8.self).components(separatedBy: "error: ").last ?? ""
            DispatchQueue.main.async { [weak self] in
                guard let self, self.launchAttempt == attempt else { return }
                Trace.write("no new Terminal tab: " + why.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
                // A window that changed under its hands: whoever calls from the phone cannot see it, nor try again.
                if again { return self.openTab(script, command, fresh, attempt, again: false) }
                self.launchError(force: fresh)
            }
        }
        do { try task.run() } catch { launchError(force: fresh) }
    }
    // force: a requested fresh session failed while another one still holds the voice. Say so, leave that one alone.
    func launchError(_ message: String = "Pannello non aperto. Controlla i permessi di Terminale.", force: Bool = false) {
        guard force || (waitingForLaunch && !state.reachable) else { return }
        waitingForLaunch = false
        launchAfter = .distantPast
        if !state.reachable { state.requestMic(false) }
        notice = message
        render()
    }

    var label: String {
        if let dictating { return dictating }
        if let notice { return notice }
        if !state.reachable && !conversing && !phone.calling {
            if !dictation.enabled { return "Nessuna sessione" }
            if !dictation.ready { return Dictation.trustNotice }
            return state.earsReady ? "Tieni ⌃ per dettare" : "In attesa di Parakeet"
        }
        if !state.reachable { return failures < 2 ? "Connessione…" : "In attesa di Claude Code" }
        if modelFailed { return "Parakeet non caricato. Chiedi a Claude di richiamare voce_apri." }
        if !state.earsReady { return "In attesa di Parakeet" }
        if !state.pageReady { return "Caricamento di Voce…" }
        if !state.wantsMic { return "Microfono spento" }
        if state.blocked { return "In pausa: call in corso" }
        if stale && !claude.silent { return "Claude occupato" }
        switch activity {
        case "input": return "Ti ascolto"
        case "output": return "Claude parla"
        case "ready": return claude.caption ?? (talk.on && !phone.calling ? "Tieni ⌃ per parlare" : "In ascolto")
        case "deaf": return "Non ti sento"
        case "switch": return "Cambio audio…"
        default: return "Avvio microfono…"
        }
    }
    // On the phone, the colours of the capsule: purple while Claude is at it, grey when nobody would hear.
    func tint(_ activity: String) -> String {
        ["Claude lavora", "Claude occupato"].contains(label) ? "output" : label == "Claude non ascolta" ? "off" : activity
    }
    var working: Bool { waitingForLaunch || ["Claude lavora", "Claude occupato"].contains(label) }
    var stuck: Bool { claude.silent || (!state.reachable && !waitingForLaunch && !launchWhenOffline) }
    private var previousStatus = ""
    func render() {
        // Only state transitions, no transcripts, identifiers, audio or credentials.
        let status = "server=\(state.reachable) stt=\(state.earsReady) audio=\(activity) queue=\(stale) launch=\(waitingForLaunch) error=\(modelFailed || (notice != nil && notice != Self.useSession && !waitingForLaunch)) call=\(state.blocked)"
        if status != previousStatus {
            previousStatus = status
            let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/com.lemons.voce")
            try? FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            try? status.write(to: dir.appendingPathComponent("status.txt"),atomically:true,encoding:.utf8)
        }
        // With dictation alone the capsule is there while the key is held and goes with it, without waiting for the text.
        let rest = (dictating == nil ? activity == "off" : !capsule.dictates) && notice == nil && !waitingForLaunch
            && !launchWhenOffline && !(conversing && state.reachable)
            && !(dictation.enabled && !dictation.ready)   // a missing permission must stay readable
        if rest { capsule.resting = true }              // away before its words change, back after
        capsule.update(label, activity: activity, wantsMic: conversing, level: amplitude, dictating: dictating != nil)
        capsule.resting = rest
        let symbol = activity == "off" ? "mic.slash.fill" : activity == "output" ? "speaker.wave.2.fill" : "waveform"
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.button?.toolTip = label
        infoItem.title = label
        sessionItem.isHidden = !state.reachable || claude.name.isEmpty
        sessionItem.title = "Sessione: " + Session.short(claude.name, 34)
        phone.show(label, tint(activity), amplitude, working: working, stuck: stuck)
        phoneItem.title = phone.calling ? "Riaggancia il telefono" : "Chiama dal telefono…"
        forgetItem.isHidden = !phone.paired
        renewItem.isHidden = phoneApp.until == nil
        renewItem.title = phoneApp.title
        renewItem.isEnabled = !phoneApp.running
        awakeItem.isHidden = !phone.paired
        awakeItem.state = phone.reachable ? .on : .off
        capsuleItem.state = capsule.banned ? .off : .on
        behindItem.isHidden = !phone.paired
        behindItem.state = phone.closesBehind ? .on : .off
        micItem.title = conversing ? "Spegni Voce" : "Accendi Voce"
        talkItem.state = talk.on ? .on : .off
        talkItem.isEnabled = conversation != nil && !phone.calling
        handsItem.state = handsOn ? .on : .off
        dictationItem.state = dictation.enabled ? .on : .off
        liveItem.state = dictation.writesLive() ? .on : .off
        liveItem.isEnabled = dictation.enabled
        loginItem.state = opensAtLogin ? .on : .off
        for (code, row) in languageItems {
            row.state = code == language ? .on : .off
            row.title = languageTitle(code)
            row.isEnabled = languages.contains(code)
        }
        micItem.state = conversing ? .on : .off
        anywayItem.isHidden = !(state.wantsMic && state.blocked)
        anywayItem.title = caller.isEmpty ? "Ascolta comunque" : "Ascolta comunque (microfono usato da \(caller))"
        startup.isEnabled = Date() >= freshAfter && !(waitingForLaunch && !state.reachable)
        history.detail.stringValue = label
        history.action.title = micItem.title
        history.test.isEnabled = activity != "off"
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !state.reachable && !waitingForLaunch { requestMic(true) }
        if capsule.banned { show() }        // voce_apri comes through here too: no window in front of whoever is working
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ n: Notification) {
        timer?.invalidate()
        if phone.calling { phone.hangUp("Voce è stata chiusa sul Mac."); usleep(150_000) }      // time for the phone to be told
        requestMic(false)                   // hands stay as the menu left them
    }
}

let app = NSApplication.shared
let del = MainActor.assumeIsolated { AppDelegate() }
app.delegate = del
app.setActivationPolicy(.accessory)
app.run()
