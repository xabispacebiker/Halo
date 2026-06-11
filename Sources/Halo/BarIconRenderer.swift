import AppKit

// Draws the menu-bar icon live from usage: outer ring = weekly %, inner ring =
// 5h-session %, each coloured green→coral→red as it approaches its limit. Drawn
// in colour (not a template) so the traffic-light colour survives.
enum BarIconRenderer {
    static func ringColor(_ pct: Double) -> NSColor {
        if pct >= 80 { return NSColor(srgbRed: 0xE5/255, green: 0x4B/255, blue: 0x3C/255, alpha: 1) } // red
        if pct >= 60 { return NSColor(srgbRed: 0xE8/255, green: 0x8A/255, blue: 0x5A/255, alpha: 1) } // coral
        return NSColor(srgbRed: 0x4F/255, green: 0xB8/255, blue: 0x7E/255, alpha: 1)                  // green
    }

    /// session/week are 0–100 utilisations, or nil when there's no data yet.
    static func make(session: Double?, week: Double?) -> NSImage {
        let px: CGFloat = 36 // 18pt @2x
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(px), pixelsHigh: Int(px),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: 18, height: 18)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current!.imageInterpolation = .high
        let c = NSPoint(x: px/2, y: px/2)
        let width = px * 0.08   // thin rings read as two rings, not a thick arc
        // Opaque NEUTRAL track that contrasts with the translucent menu bar:
        // light grey on a dark bar, dark grey on a light bar. (An alpha or
        // dark-hue track dissolved into the bar, leaving only the arc.)
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let track = NSColor(white: isDark ? 0.62 : 0.42, alpha: 1)

        func ring(radius: CGFloat, pct: Double?) {
            let p = pct ?? 0
            let t = NSBezierPath()
            t.appendArc(withCenter: c, radius: radius, startAngle: 0, endAngle: 360)
            t.lineWidth = width
            track.setStroke(); t.stroke()
            guard p > 0 else { return }
            let sweep = 360 * min(max(p, 0), 100) / 100
            let a = NSBezierPath()
            a.appendArc(withCenter: c, radius: radius, startAngle: 90, endAngle: 90 - sweep, clockwise: true)
            a.lineWidth = width
            a.lineCapStyle = .round
            ringColor(p).setStroke(); a.stroke()
        }
        ring(radius: px * 0.39, pct: week)     // outer = weekly
        ring(radius: px * 0.21, pct: session)  // inner = 5h session
        NSGraphicsContext.restoreGraphicsState()

        let img = NSImage(size: NSSize(width: 18, height: 18))
        img.addRepresentation(rep)
        img.isTemplate = false
        return img
    }
}
