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
        let width = px * 0.10

        func ring(radius: CGFloat, pct: Double?) {
            let p = pct ?? 0
            let col = ringColor(p)
            // Visible full-circle track in the level's hue, so the TWO rings
            // always read as two rings (not just whatever arc is filled), while
            // the bright arc shows the actual amount.
            let t = NSBezierPath()
            t.appendArc(withCenter: c, radius: radius, startAngle: 0, endAngle: 360)
            t.lineWidth = width
            // OPAQUE darkened track (not semi-transparent): the menu bar is
            // translucent, so an alpha track dissolves into it and only the
            // bright arc shows. A solid dark-hue track always reads as a ring.
            let trackCol = col.blended(withFraction: 0.55, of: .black) ?? col
            trackCol.setStroke(); t.stroke()
            guard p > 0 else { return }
            let sweep = 360 * min(max(p, 0), 100) / 100
            let a = NSBezierPath()
            a.appendArc(withCenter: c, radius: radius, startAngle: 90, endAngle: 90 - sweep, clockwise: true)
            a.lineWidth = width
            a.lineCapStyle = .round
            col.setStroke(); a.stroke()
        }
        ring(radius: px * 0.40, pct: week)     // outer = weekly
        ring(radius: px * 0.19, pct: session)  // inner = 5h session
        NSGraphicsContext.restoreGraphicsState()

        let img = NSImage(size: NSSize(width: 18, height: 18))
        img.addRepresentation(rep)
        img.isTemplate = false
        return img
    }
}
