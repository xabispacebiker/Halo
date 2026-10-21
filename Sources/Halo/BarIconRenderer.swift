// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import AppKit

// Draws the menu-bar icon live from usage: outer ring = weekly %, inner ring =
// 5h-session %, each coloured green→coral→red as it approaches its limit. Drawn
// in colour (not a template) so the traffic-light colour survives.
enum BarIconRenderer {
    // Coloured by how the window is going, not by the bare percentage (Pace.risk).
    static func ringColor(_ risk: Pace.Risk) -> NSColor {
        switch risk {
        case .over:  return NSColor(srgbRed: 0xE5/255, green: 0x4B/255, blue: 0x3C/255, alpha: 1) // red
        case .tight: return NSColor(srgbRed: 0xE8/255, green: 0x8A/255, blue: 0x5A/255, alpha: 1) // coral
        case .ok:    return NSColor(srgbRed: 0x4F/255, green: 0xB8/255, blue: 0x7E/255, alpha: 1) // green
        }
    }

    /// session/week are 0–100 utilisations, or nil when there's no data yet.
    /// isDark = whether the menu bar is dark (caller reads it from the button).
    static func make(session: Double?, week: Double?,
                     sessionRisk: Pace.Risk = .ok, weekRisk: Pace.Risk = .ok, isDark: Bool) -> NSImage {
        let pt: CGFloat = 18          // icon size IN POINTS — all geometry is in points
        let scale = 2                 // retina backing
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(pt) * scale, pixelsHigh: Int(pt) * scale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: pt, height: pt)   // context coord space = points

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current!.imageInterpolation = .high

        let c = NSPoint(x: pt / 2, y: pt / 2)   // centre (9, 9), not (18, 18)
        let width = pt * 0.085
        // Opaque neutral track that contrasts with the translucent bar: light
        // grey on a dark bar, dark grey on a light bar.
        let track = NSColor(white: isDark ? 0.66 : 0.40, alpha: 1)

        func ring(radius: CGFloat, pct: Double?, risk: Pace.Risk) {
            let p = pct ?? 0
            let t = NSBezierPath()
            t.appendArc(withCenter: c, radius: radius, startAngle: 0, endAngle: 360)
            t.lineWidth = width
            track.setStroke(); t.stroke()
            guard p > 0 else { return }
            let a = NSBezierPath()
            a.appendArc(withCenter: c, radius: radius, startAngle: 90,
                        endAngle: 90 - 360 * min(max(p, 0), 100) / 100, clockwise: true)
            a.lineWidth = width
            a.lineCapStyle = .round
            ringColor(risk).setStroke(); a.stroke()
        }
        ring(radius: pt * 0.35, pct: week, risk: weekRisk)        // outer = weekly  (radius 6.3 of 9)
        ring(radius: pt * 0.18, pct: session, risk: sessionRisk)  // inner = session (radius 3.2)

        NSGraphicsContext.restoreGraphicsState()

        let img = NSImage(size: NSSize(width: pt, height: pt))
        img.addRepresentation(rep)
        img.isTemplate = false
        return img
    }
}
