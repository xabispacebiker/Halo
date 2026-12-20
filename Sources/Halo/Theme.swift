// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import SwiftUI
import AppKit

// ── Claude-flavoured palette ───────────────────────────────────────────────────
// Warm coral accent, cream/paper surfaces in light mode, warm near-black in dark.
// Everything is a dynamic NSColor so the popover follows the system appearance.

extension Color {
    /// Resolves to `light` or `dark` depending on the current system appearance.
    init(light: UInt32, dark: UInt32) {
        let l = NSColor(srgbRed: Double((light >> 16) & 0xFF)/255, green: Double((light >> 8) & 0xFF)/255, blue: Double(light & 0xFF)/255, alpha: 1)
        let d = NSColor(srgbRed: Double((dark  >> 16) & 0xFF)/255, green: Double((dark  >> 8) & 0xFF)/255, blue: Double(dark  & 0xFF)/255, alpha: 1)
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l
        })
    }
}

enum Theme {
    // Surfaces
    static let bg       = Color(light: 0xFAF9F5, dark: 0x1F1E1D) // app background (cream / warm black)
    static let card     = Color(light: 0xFFFFFF, dark: 0x282725) // raised card
    static let card2    = Color(light: 0xF2F0E9, dark: 0x302E2B) // inset / secondary
    static let border   = Color(light: 0xE6E2D6, dark: 0x3A3833)
    static let hairline = Color(light: 0xEDEAE0, dark: 0x322F2B)

    // Text
    static let text     = Color(light: 0x1F1E1D, dark: 0xF5F3EE)
    static let muted    = Color(light: 0x73706A, dark: 0x9A958C)
    static let faint    = Color(light: 0xA8A49B, dark: 0x6B6760)

    // Brand
    static let accent   = Color(light: 0xCC785C, dark: 0xD98E72) // Claude coral
    static let accentSoft = Color(light: 0xF3E3DB, dark: 0x3A2C26)
    static let trendLine  = Color(light: 0x8A3D24, dark: 0xF0B49A) // deep/light coral — overlay lines on coral bars

    // Usage ring semantics (warm-leaning)
    static let ringLow  = Color(light: 0x6A9B7C, dark: 0x7FB295) // sage green
    static let ringMid  = Color(light: 0xCC785C, dark: 0xD98E72) // coral
    static let ringHigh = Color(light: 0xBE4A3F, dark: 0xE0685A) // terracotta red

    // Categorical series for multi-series charts — Claude-toned, fixed order, so a
    // series keeps its colour wherever it appears.
    static let series: [Color] = [
        accent,
        Color(light: 0x4F74A8, dark: 0x7E9FD0),   // slate blue
        Color(light: 0x5F8F5B, dark: 0x8DB889),   // sage
        Color(light: 0xB8872F, dark: 0xE0B25C),   // amber
    ]
    static let ringTrack = Color(light: 0xEAE7DC, dark: 0x37352F)

    // Gauges follow the pace, not the bare percentage (see Pace.risk).
    static func paceColor(pct: Int, projected: Int?) -> Color {
        paceColor(Pace.risk(pct: pct, projected: projected))
    }

    static func paceColor(_ risk: Pace.Risk) -> Color {
        switch risk {
        case .ok: return ringLow
        case .tight: return ringMid
        case .over: return ringHigh
        }
    }

    static func ringColor(_ pct: Double) -> Color {
        if pct >= 80 { return ringHigh }
        if pct >= 60 { return ringMid }
        return ringLow
    }
}

// ── Reusable type styles ───────────────────────────────────────────────────────

extension Font {
    /// Serif numerals nod to Claude's Copernicus display face.
    static func serifNumber(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
}
