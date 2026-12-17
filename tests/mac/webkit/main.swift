// Read the local Voce page, never start capture or use the assistant queue.
import Cocoa
import WebKit
class Probe: NSObject, WKScriptMessageHandler, WKUIDelegate {
    func userContentController(_ handler: WKUserContentController, didReceive m: WKScriptMessage) {
        guard m.frameInfo.isMainFrame, Connection.trusted(m.frameInfo.request.url),
              let data = m.body as? [String:Any], let type = data["type"] as? String else {
            print("Unexpected frame or message"); exit(1)
        }
        if type == "ready" {
            m.webView?.evaluateJavaScript("typeof window.voceDesktop.listen === 'function' && !attivo") { value,error in
                guard error == nil && value as? Bool == true else { exit(2) }
                print("OK: local WebKit page, main-frame bridge ready, microphone off")
                exit(0)
            }
        }
    }
    func webView(_ view: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
        print("Unexpected media request"); exit(3)
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let probe = Probe()
let config = WKWebViewConfiguration()
let js = try String(contentsOfFile:"macos/Voce/Bridge.js", encoding:.utf8)
config.userContentController.add(probe, name:"voce")
config.userContentController.addUserScript(WKUserScript(source:js, injectionTime:.atDocumentStart, forMainFrameOnly:true))
let web = WKWebView(frame:NSRect(x:0,y:0,width:420,height:610),configuration:config)
web.uiDelegate = probe
web.load(URLRequest(url: Connection.home))
DispatchQueue.main.asyncAfter(deadline:.now()+20){ print("Page timeout"); exit(4) }
app.run()
