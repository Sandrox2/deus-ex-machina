// Renders every capsule state to build/capsule.png without opening the microphone.
// swiftc macos/Voce/Capsule.swift tests/mac/preview/main.swift -o build/preview && build/preview
import Cocoa
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let capsule = Capsule()
let surface = capsule.contentView!
// label, activity, switch on, caption shown after the label is set
let states: [(String, String, Bool, String?)] = [
    ("In ascolto", "ready", true, nil),
    ("Ti ascolto", "input", true, nil),
    ("Ti ascolto", "input", true, "Apri la pipeline commerciale e dimmi chi devo richiamare"),
    ("Claude occupato", "ready", true, nil),
    ("Claude parla", "output", true, nil),
    ("In pausa: call in corso", "off", true, nil),
    ("Cambio audio…", "switch", true, nil),
    ("In ascolto", "ready", true, "AirPods Pro"),
    ("Scrivi «voce» nella sessione di Claude. Dal menu: Nuova sessione di Claude a voce", "off", true, nil),
    ("Microfono non disponibile. Controlla l’ingresso audio.", "off", false, nil),
    ("Non ti sento", "deaf", true, nil),
    ("Microfono spento", "off", false, nil),
]
let row: CGFloat = 62
let canvas = NSSize(width: 600, height: row * CGFloat(states.count) + 16)
let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvas.width * 2), pixelsHigh: Int(canvas.height * 2),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0)!
image.size = canvas
for (i, state) in states.enumerated() {
    capsule.caption("", final: true)
    let levels: [Double] = state.1 == "ready" ? [0.01,0.02,0.01,0.03,0.015,0.02,0.01,0.025,0.015] :
        state.1 == "deaf" ? [Double](repeating: 0, count: 9) : [0.2,0.07,0.65,0.15,0.93,0.55,0.35,0.05,0.12]
    for level in levels { capsule.update(state.0, activity: state.1, wantsMic: state.2, level: level) }
    if let heard = state.3 { capsule.caption(heard, final: false) }
    RunLoop.current.run(until: Date().addingTimeInterval(0.3))   // let the width animation finish
    surface.layoutSubtreeIfNeeded()
    let shot = surface.bitmapImageRepForCachingDisplay(in: surface.bounds)!
    surface.cacheDisplay(in: surface.bounds, to: shot)
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    shot.draw(in: NSRect(x: 20, y: canvas.height - 8 - row * CGFloat(i + 1) + 8, width: surface.bounds.width, height: surface.bounds.height))
    NSGraphicsContext.current = nil
}
try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "build/capsule.png"))
print("build/capsule.png")
