import AppKit

// Renders the "double ring" Halo icon (concept C) at an exact pixel size.
func makeIcon(_ s: CGFloat) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(s), pixelsHigh: Int(s),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!
    ctx.imageInterpolation = .high

    func col(_ r: Int, _ g: Int, _ b: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(r)/255, green: CGFloat(g)/255, blue: CGFloat(b)/255, alpha: 1)
    }
    let cream      = col(0xF4, 0xEF, 0xE6)
    let coral      = col(0xCC, 0x78, 0x5C)
    let coralLight = col(0xE3, 0xA9, 0x8F)
    let track1     = col(0xEA, 0xE2, 0xD2)
    let track2     = col(0xEF, 0xE7, 0xD7)

    // Rounded-square background (transparent margin gives the macOS app look)
    let margin = s * 0.075
    let bgRect = NSRect(x: margin, y: margin, width: s - 2*margin, height: s - 2*margin)
    let bg = NSBezierPath(roundedRect: bgRect, xRadius: s*0.225, yRadius: s*0.225)
    cream.setFill()
    bg.fill()

    let c = NSPoint(x: s/2, y: s/2)
    func ring(radius: CGFloat, width: CGFloat, track: NSColor, arc: NSColor, fraction: CGFloat) {
        let t = NSBezierPath()
        t.appendArc(withCenter: c, radius: radius, startAngle: 0, endAngle: 360)
        t.lineWidth = width
        track.setStroke(); t.stroke()
        let a = NSBezierPath()
        a.appendArc(withCenter: c, radius: radius, startAngle: 90, endAngle: 90 - 360*fraction, clockwise: true)
        a.lineWidth = width
        a.lineCapStyle = .round
        arc.setStroke(); a.stroke()
    }
    ring(radius: s*0.300, width: s*0.066, track: track1, arc: coral,      fraction: 0.70)
    ring(radius: s*0.175, width: s*0.066, track: track2, arc: coralLight, fraction: 0.50)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

// Monochrome menu-bar variant: just the two rings, no background, solid black
// with alpha so macOS can tint it as a template image (adapts to light/dark).
func makeBarIcon(_ s: CGFloat) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(s), pixelsHigh: Int(s),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current!.imageInterpolation = .high
    let c = NSPoint(x: s/2, y: s/2)
    func arc(radius: CGFloat, width: CGFloat, fraction: CGFloat) {
        let a = NSBezierPath()
        a.appendArc(withCenter: c, radius: radius, startAngle: 90, endAngle: 90 - 360*fraction, clockwise: true)
        a.lineWidth = width
        a.lineCapStyle = .round
        NSColor.black.setStroke(); a.stroke()
    }
    arc(radius: s*0.36, width: s*0.10, fraction: 0.70)
    arc(radius: s*0.20, width: s*0.10, fraction: 0.50)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let args = CommandLine.arguments
guard args.count >= 2 else { fputs("usage: genicon <outDir>\n", stderr); exit(1) }
let outDir = args[1]
let fm = FileManager.default
let iconset = (outDir as NSString).appendingPathComponent("Halo.iconset")
try? fm.createDirectory(atPath: iconset, withIntermediateDirectories: true)

// Standard iconset sizes (name → pixel size)
let sizes: [(String, CGFloat)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, px) in sizes {
    let data = makeIcon(px)
    try! data.write(to: URL(fileURLWithPath: (iconset as NSString).appendingPathComponent("\(name).png")))
}
// Master PNG for the app's resource bundle (Finder/Dock/notifications)
try! makeIcon(1024).write(to: URL(fileURLWithPath: (outDir as NSString).appendingPathComponent("AppIcon.png")))
// Template menu-bar icon (36 = 18pt @2x)
try! makeBarIcon(36).write(to: URL(fileURLWithPath: (outDir as NSString).appendingPathComponent("BarIcon.png")))
print("icons written to \(outDir)")
