// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import SwiftUI
import AppKit
import ServiceManagement
import UserNotifications

// ── App entry ──────────────────────────────────────────────────────────────────

@main
struct HaloApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    // No SwiftUI scene drives the UI — the status item + popover do (AppKit).
    // The one scene is the macOS Settings window (⌘,): it used to be empty, which
    // looked like a bug when it opened, so it holds the real settings.
    var body: some Scene {
        Settings {
            SettingsView(rules: AppState.shared.rules).environmentObject(AppState.shared)
        }
    }
}

// ── App delegate: agent mode + startup ─────────────────────────────────────────

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var statusController: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Dev aid: `Halo --dump-stats` prints the local-stats engine's numbers
        // (today/week/streak/top projects) and exits. No UI, no network.
        if CommandLine.arguments.contains("--dump-stats") {
            StatsEngine.dumpAndExit()
        }
        NSApp.setActivationPolicy(.accessory) // menubar only, no Dock icon
        if let icns = HaloResources.url(forResource: "AppIcon", withExtension: "icns"),
           let dockImg = NSImage(contentsOf: icns) {
            NSApp.applicationIconImage = dockImg // used by notifications
        }
        // Without a delegate macOS silently drops notifications that arrive
        // while the app is frontmost — which Halo is whenever the popover or a
        // window is open. Present them anyway.
        if isAppBundled { UNUserNotificationCenter.current().delegate = self }
        AppState.shared.start()
        statusController = StatusItemController()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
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
