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

/// The status-item label: the orb plus the live "12% · 34%" usage title.
struct MenuBarLabel: View {
    @ObservedObject var state = AppState.shared

    var body: some View {
        let title = state.trayTitle
        HStack(spacing: 4) {
            Image(nsImage: Self.barIcon)
            if !title.isEmpty { Text(title) }
        }
    }

    // Monochrome template icon — macOS tints it to match the menu bar (light/dark).
    static let barIcon: NSImage = {
        let img = loadBarImage()
        img.size = NSSize(width: 18, height: 18)
        img.isTemplate = true
        return img
    }()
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
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() }
                else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("LaunchAtLogin toggle failed: \(error.localizedDescription)")
            }
        }
    }
}
