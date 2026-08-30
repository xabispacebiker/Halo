// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import Foundation

// Resource-bundle resolution that never leaves the app.
//
// SwiftPM's generated `Bundle.module` for an executable checks
// `Bundle.main.bundleURL/Halo_Halo.bundle` (the .app ROOT — where codesign
// forbids payload) and then falls back to the ABSOLUTE build-tree path baked in
// at compile time. In the installed app that fallback reads from wherever the
// source tree lives (e.g. ~/Documents/…/.build/…), which drags in the
// "Halo.app wants to access your Documents folder" privacy prompt on every
// re-sign — and breaks outright if the source tree moves.
//
// build-app.sh installs the bundle at the standard Contents/Resources/
// location, so look there first; the bare-binary locations keep `swift run`
// and .build launches working.
enum HaloResources {
    static let bundle: Bundle = {
        let name = "Halo_Halo.bundle"
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent(name),   // installed .app
            Bundle.main.executableURL?.deletingLastPathComponent()
                .appendingPathComponent(name),                       // bare .build binary
        ]
        for url in candidates {
            if let url, let b = Bundle(url: url) { return b }
        }
        return .module   // last resort (tests, exotic layouts)
    }()

    static func url(forResource name: String, withExtension ext: String) -> URL? {
        bundle.url(forResource: name, withExtension: ext)
    }
}
