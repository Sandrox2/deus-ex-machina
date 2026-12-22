// Local app icon, drawn at each standard macOS icon resolution. With "iphone" the one picture an iPhone wants: a full square,
// because iOS rounds the corners itself and refuses transparency.
//   swift scripts/icon.swift ios/Voce/Assets.xcassets/AppIcon.appiconset iphone
import Cocoa
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let phone = CommandLine.arguments.dropFirst(2).first == "iphone"
for size in phone ? [512] : [16, 32, 128, 256, 512] {
    for scale in phone ? [2] : [1, 2] {
        let n = size * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8,
            samplesPerPixel: phone ? 3 : 4, hasAlpha: !phone, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32)!
        let context = NSGraphicsContext(bitmapImageRep: image)!
        NSGraphicsContext.current = context
        let cg = context.cgContext
        let factor = CGFloat(n) / 1024
        cg.scaleBy(x: factor, y: factor)
        let box = phone ? NSBezierPath(rect: NSRect(x: 0, y: 0, width: 1024, height: 1024))
            : NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 188, yRadius: 188)
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: -14*factor), blur: 20*factor, color: NSColor.black.withAlphaComponent(0.25).cgColor)
        NSColor.black.setFill()
        box.fill()
        cg.restoreGState()
        NSGradient(starting: NSColor(white: 0.045, alpha: 1), ending: NSColor(white: 0.19, alpha: 1))!.draw(in: box, angle: 90)
        if !phone {
            NSColor.white.withAlphaComponent(0.18).setStroke()
            box.lineWidth = 6
            box.stroke()
        }
        let heights: [CGFloat] = [120, 292, 472, 216, 362, 232, 102]
        let tints = [0xff7935,0xff9251,0xffb475,0xffdcca,0xe6bafd,0xbc8bff,0xa370ff]
        for (i,h) in heights.enumerated() {
            let rgb = tints[i]
            NSColor(srgbRed: CGFloat(rgb >> 16)/255, green: CGFloat((rgb >> 8) & 255)/255,
                    blue: CGFloat(rgb & 255)/255, alpha: 1).setFill()
            NSBezierPath(roundedRect: NSRect(x: 242 + CGFloat(i)*81, y: 512-h/2, width:54, height:h),
                         xRadius:27, yRadius:27).fill()
        }
        let name = phone ? "icon.png" : "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try image.representation(using: .png, properties: [:])!.write(to: destination.appendingPathComponent(name))
    }
}
