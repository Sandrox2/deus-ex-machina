import Cocoa
import WebKit

let url = URL(string: "http://127.0.0.1:8770")!

class AppDelegate: NSObject, NSApplicationDelegate, WKUIDelegate, WKNavigationDelegate {
    var window: NSWindow!
    var web: WKWebView!
    var timer: Timer?
    var item: NSStatusItem!

    func applicationDidFinishLaunching(_ n: Notification) {
        let cfg = WKWebViewConfiguration()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        web = WKWebView(frame: .zero, configuration: cfg)
        web.uiDelegate = self
        web.navigationDelegate = self
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 640),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Voce"
        window.contentView = web
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let b = item.button {
            b.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Voce")
        }
        let m = NSMenu()
        let a = NSMenuItem(title: "Avvia assistente (Claude Code)", action: #selector(avvia), keyEquivalent: "")
        a.target = self; m.addItem(a)
        let f = NSMenuItem(title: "Mostra / nascondi finestra", action: #selector(toggle), keyEquivalent: "")
        f.target = self; m.addItem(f)
        m.addItem(.separator())
        let q = NSMenuItem(title: "Esci", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        m.addItem(q)
        item.menu = m
        web.load(URLRequest(url: url))
        // ogni 2 s: se la pagina non risponde ricarica; se il pulsante è "Parla" lo preme
        if !serverAttivo() { avvia() }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
    }

    func serverAttivo() -> Bool {
        var ok = false
        let sem = DispatchSemaphore(value: 0)
        var r = URLRequest(url: url); r.timeoutInterval = 1
        URLSession.shared.dataTask(with: r) { d, resp, e in ok = (resp != nil && e == nil); sem.signal() }.resume()
        _ = sem.wait(timeout: .now() + 1.5)
        return ok
    }

    @objc func avvia() {
        if serverAttivo() {
            window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return
        }
        let script = "tell application \"Terminal\"\nactivate\ndo script \"cd ~ && claude voce\"\nend tell"
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
    }

    @objc func toggle() {
        if window.isVisible && NSApp.isActive { window.orderOut(nil) }
        else { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
    }

    func tick() {
        let js = "(function(){var b=document.getElementById('parla'); if(!b) return 'nopage'; if(!b.classList.contains('attivo') && !b.disabled){b.click(); return 'click';} return 'ok';})()"
        web.evaluateJavaScript(js) { [weak self] res, err in
            if err != nil || (res as? String) == "nopage" {
                if !(self?.web.isLoading ?? true) { self?.web.load(URLRequest(url: url)) }
            }
        }
    }

    func webView(_ w: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.grant)
    }

    func webView(_ w: WKWebView, didFailProvisionalNavigation nav: WKNavigation!, withError e: Error) {}
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
}

let app = NSApplication.shared
let del = AppDelegate()
app.delegate = del
app.setActivationPolicy(.accessory)
app.run()
