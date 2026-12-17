import Cocoa
import WebKit

final class AppDelegate: NSObject, NSApplicationDelegate, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    var capsule: Capsule!
    var shortcut: Shortcut?
    var amplitude = 0.0
    var window: NSWindow!
    var web: WKWebView!
    var item: NSStatusItem!
    var timer: Timer?
    var state = Connection()
    var checking = false
    var failures = 0
    var launchAfter = Date.distantPast
    var launchWhenOffline = true
    var waitingForLaunch = false
    var applied = false
    var activity = "off"
    var notice: String?
    var pageDeadline = Date.distantPast
    let micItem = NSMenuItem(title: "Attiva microfono", action: #selector(toggleMic), keyEquivalent: "m")
    let infoItem = NSMenuItem(title: "Connessione…", action: nil, keyEquivalent: "")
    let startup = NSMenuItem(title: "Avvia assistente (Claude Code)", action: #selector(startAssistant), keyEquivalent: "")
    let statusLabel = NSTextField(labelWithString: "")
    let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 1.5
        c.timeoutIntervalForResource = 2
        c.connectionProxyDictionary = [:]
        return URLSession(configuration: c)
    }()

    func applicationDidFinishLaunching(_ n: Notification) {
        let cfg = WKWebViewConfiguration()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        guard let path = Bundle.main.url(forResource: "Bridge", withExtension: "js"),
              let js = try? String(contentsOf: path, encoding: .utf8) else { NSApp.terminate(nil); return }
        cfg.userContentController.add(self, name: "voce")
        cfg.userContentController.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        web = WKWebView(frame: .zero, configuration: cfg)
        web.uiDelegate = self
        web.navigationDelegate = self
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 620),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Voce"
        window.minSize = NSSize(width: 350, height: 320)
        window.contentView = web
        window.center()
        window.isReleasedWhenClosed = false
        statusLabel.alignment = .center
        statusLabel.font = .systemFont(ofSize: 14, weight: .medium)
        statusLabel.maximumNumberOfLines = 4
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        web.addSubview(statusLabel)
        NSLayoutConstraint.activate([statusLabel.centerXAnchor.constraint(equalTo: web.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: web.centerYAnchor),
            statusLabel.widthAnchor.constraint(lessThanOrEqualTo: web.widthAnchor, constant: -32)])
        capsule = Capsule()
        capsule.toggle = { [weak self] in self?.toggleMic() }
        capsule.expand = { [weak self] in self?.show() }
        shortcut = Shortcut { [weak self] in self?.toggleMic() }
        if UserDefaults.standard.bool(forKey: "hideCapsule") { show() }
        else { capsule.orderFrontRegardless() }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.autoenablesItems = false
        infoItem.isEnabled = false
        menu.addItem(infoItem)
        menu.addItem(.separator())
        micItem.target = self
        menu.addItem(micItem)
        let keys = NSMenuItem(title: shortcut?.registered == true ? "Scorciatoia    ⌃⌥Spazio" : "⌃⌥Spazio non disponibile", action: nil, keyEquivalent: "")
        keys.isEnabled = false
        menu.addItem(keys)
        add(menu, "Mostra / nascondi capsula", #selector(toggleCapsule))
        add(menu, "Mostra / nascondi finestra", #selector(toggle))
        startup.target = self
        menu.addItem(startup)
        add(menu, "Riconnetti", #selector(reconnect))
        menu.addItem(.separator())
        add(menu, "Esci da Voce", #selector(quit), "q")
        item.menu = menu
        render()
        check()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.check() }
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
        if capsule.isVisible { capsule.orderOut(nil) }
        else { capsule.position(); capsule.orderFrontRegardless() }
        UserDefaults.standard.set(!capsule.isVisible, forKey: "hideCapsule")
    }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func sleeping() { requestMic(false) }
    @objc func toggleMic() { requestMic(!state.wantsMic) }
    func requestMic(_ on: Bool) {
        notice = nil
        state.wantsMic = on
        if on && !state.reachable { startAssistant() }
        syncMic()
        render()
    }

    func syncMic() {
        let on = state.canStart
        guard on != applied else { return }
        applied = on
        if !on {
            activity = "off"
            web.setMicrophoneCaptureState(.none, completionHandler: nil)
        }
        web.evaluateJavaScript("window.voceDesktop?.listen(\(on ? "true" : "false")); void 0") { [weak self] _, error in
            if error != nil && on && self?.applied == true { self?.failed() }
        }
    }

    func failed() {
        requestMic(false)
        notice = "Microfono non disponibile. Riprova con Parla."
        render()
    }

    @objc func reconnect() {
        notice = nil
        resetPage()
        check()
    }
    func resetPage() {
        state.pageReady = false
        syncMic()
        web.stopLoading()
        pageDeadline = .distantPast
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
            let online = q?["in_attesa"] is Int && q?["attiva"] is Bool
            failures = online ? 0 : failures + 1
            let changed = state.update(server: online, ears: s?["pronto"] as? Bool == true, pid: q?["claude"] as? Int)
            if changed { resetPage() }
            if online {
                if waitingForLaunch { notice = nil; waitingForLaunch = false }
                launchWhenOffline = false
                if !state.pageReady && Date() >= pageDeadline {
                    pageDeadline = Date().addingTimeInterval(15)
                    web.load(URLRequest(url: Connection.home, cachePolicy: .reloadIgnoringLocalCacheData))
                }
            } else if waitingForLaunch && Date() >= launchAfter {
                launchError()
            } else if launchWhenOffline && failures >= 2 && q == nil && Date() >= launchAfter {
                launchWhenOffline = false
                launch()
            }
            syncMic()
            render()
        }
    }

    @objc func startAssistant() {
        if state.reachable { show(); return }
        guard !waitingForLaunch else { return }
        failures = max(1, failures)
        launchWhenOffline = true
        check()
    }
    func launch() {
        guard Date() >= launchAfter else { return }
        launchAfter = Date().addingTimeInterval(25)
        waitingForLaunch = true
        notice = "Avvio in Terminale"
        guard let command = Bundle.main.url(forResource: "Avvia-Claude", withExtension: "command"),
              let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
        else { launchError(); return }
        NSWorkspace.shared.open([command], withApplicationAt: terminal,
                                configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            if error != nil { DispatchQueue.main.async { self?.launchError() } }
        }
    }
    func launchError() {
        guard !state.reachable else { return }
        waitingForLaunch = false
        launchAfter = .distantPast
        state.wantsMic = false
        notice = "Controlla Terminale e i permessi di Claude Code."
        render()
    }

    var label: String {
        if let notice { return notice }
        if !state.reachable { return failures < 2 ? "Connessione…" : "In attesa di Claude Code" }
        if !state.earsReady { return "In attesa di Parakeet" }
        if !state.pageReady { return "Caricamento di Voce…" }
        if !state.wantsMic { return "Microfono spento" }
        switch activity {
        case "input": return "Ti ascolto"
        case "output": return "Claude parla"
        case "ready": return "In ascolto"
        default: return "Avvio microfono…"
        }
    }
    func render() {
        capsule.update(label, activity: activity, wantsMic: state.wantsMic, level: amplitude)
        let symbol = activity == "off" ? "mic.slash.fill" : activity == "output" ? "speaker.wave.2.fill" : "waveform"
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.button?.toolTip = label
        infoItem.title = label
        micItem.title = state.wantsMic ? (activity == "off" ? "Annulla avvio" : "Disattiva microfono") : "Attiva microfono"
        startup.title = state.reachable ? "Mostra Voce" : "Avvia assistente (Claude Code)"
        startup.isEnabled = state.reachable || Date() >= launchAfter
        statusLabel.stringValue = label
        statusLabel.isHidden = state.pageReady
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, Connection.trusted(message.frameInfo.request.url),
              let data = message.body as? [String: Any], let type = data["type"] as? String else { return }
        switch type {
        case "ready":
            guard state.reachable else { return }
            state.pageReady = true
            applied = false
            syncMic()
        case "intent": requestMic(data["on"] as? Bool == true)
        case "failed": failed()
        case "state":
            guard applied, let name = data["state"] as? String else { return }
            amplitude = data["level"] as? Double ?? 0
            if name == activity {
                if name == "input" { capsule.update(label, activity: activity, wantsMic: state.wantsMic, level: amplitude) }
                return
            }
            activity = name
        default: return
        }
        render()
    }

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.targetFrame?.isMainFrame == true && Connection.trusted(action.request.url) ? .allow : .cancel)
    }

    func webView(_ view: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let allowed = state.canStart && type == .microphone && frame.isMainFrame &&
            origin.protocol == "http" && origin.host == "127.0.0.1" && origin.port == 8770 &&
            Connection.trusted(frame.request.url) && Connection.trusted(view.url)
        decisionHandler(allowed ? .grant : .deny)
    }
    func webViewWebContentProcessDidTerminate(_ view: WKWebView) { reconnect() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ n: Notification) { timer?.invalidate(); requestMic(false) }
}

let app = NSApplication.shared
let del = AppDelegate()
app.delegate = del
app.setActivationPolicy(.accessory)
app.run()
