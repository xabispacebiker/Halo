import SwiftUI
import AppKit
import ServiceManagement

// ── App entry ──────────────────────────────────────────────────────────────────

@main
struct HaloApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            RootView().environmentObject(AppState.shared)
        } label: {
            MenuBarLabel()
        }
        .menuBarExtraStyle(.window)
    }
}

/// The status-item label: a live double-ring gauge drawn from current usage —
/// outer ring = weekly %, inner ring = 5h-session %. Observes the monitor so it
/// redraws on each successful poll. Clicking it opens the dashboard as usual.
struct MenuBarLabel: View {
    @ObservedObject var usage = AppState.shared.usage

    var body: some View {
        let s = usage.usage?.fiveHour?.utilization
        let w = usage.usage?.sevenDay?.utilization
        HStack(spacing: 3) {
            Image(nsImage: BarIconRenderer.make(session: s.map(Double.init), week: w.map(Double.init)))
                .renderingMode(.original)
            if let s, let w {
                Text("\(s)·\(w)").font(.system(size: 11, weight: .medium))
            }
        }
    }
}

// ── App delegate: agent mode + startup ─────────────────────────────────────────

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory) // menubar only, no Dock icon
        if let icns = Bundle.module.url(forResource: "AppIcon", withExtension: "icns"),
           let dockImg = NSImage(contentsOf: icns) {
            NSApp.applicationIconImage = dockImg // used by notifications
        }
        AppState.shared.start()
    }
}

// ── Singleton wiring (shared by the delegate and the scene) ────────────────────

extension AppState {
    @MainActor static let shared = AppState()
}

// ── Launch at login ────────────────────────────────────────────────────────────

enum LaunchAtLogin {
    static var isEnabled: Bool {
        get {
            guard isAppBundled else { return false }
            return SMAppService.mainApp.status == .enabled
        }
        set {
            guard isAppBundled else { return }
            do {
                if newValue { try SMAppService.mainApp.register() }
                else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("LaunchAtLogin toggle failed: \(error.localizedDescription)")
            }
        }
    }
}

/// False when running the bare SwiftPM binary (e.g. ⌘R from Xcode), where
/// bundle-dependent APIs (UserNotifications, SMAppService) crash with
/// "bundleProxyForCurrentProcess is nil". The packaged .app from build-app.sh
/// always has a bundle identifier, so this is true there.
var isAppBundled: Bool { Bundle.main.bundleIdentifier != nil }
