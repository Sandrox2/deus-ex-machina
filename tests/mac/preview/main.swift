import Cocoa
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let capsule = Capsule()
let surface = capsule.contentView!
let view = NSView(frame: NSRect(x:0,y:0,width:306,height:218))
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 612, pixelsHigh: 436, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = view.frame.size
let context = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = context
for (i, pair) in [("Ti ascolto","input"),("Claude parla","output"),("Microfono spento","off")].enumerated() {
    for v in [0.2,0.07,0.65,0.15,0.93,0.55,0.35,0.05,0.12] {
        capsule.update(pair.0, activity:pair.1,wantsMic:pair.1 != "off",level:v)
    }
    surface.layoutSubtreeIfNeeded()
    let ctx = context.cgContext
    ctx.saveGState()
    ctx.translateBy(x:20,y:CGFloat(152-i*66))
    NSColor(srgbRed: 0.075, green: 0.075, blue: 0.085, alpha: 0.97).setFill()
    NSBezierPath(roundedRect:surface.bounds, xRadius:23,yRadius:23).fill()
    for sub in surface.subviews {
        ctx.saveGState()
        ctx.translateBy(x:sub.frame.minX,y:sub.frame.minY)
        sub.displayIgnoringOpacity(sub.bounds, in:context)
        ctx.restoreGState()
    }
    ctx.restoreGState()
}
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath:"build/capsule.png"))
