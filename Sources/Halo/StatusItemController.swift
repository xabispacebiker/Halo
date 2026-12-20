// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import AppKit
import SwiftUI
import Combine

// Owns the menu-bar status item and the popover. Using NSStatusItem directly
// (instead of SwiftUI's MenuBarExtra) is what lets the gauge keep its colour —
// MenuBarExtra renders its label as a monochrome template no matter what.
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private var cancellables = Set<AnyCancellable>()

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        popover.behavior = .transient
        // A transient popover also closes by clicking away, which never goes
        // through togglePopover — the delegate is how the scan goes back to its
        // idle pace either way.
        popover.delegate = self
        popover.contentSize = NSSize(width: 340, height: 524)
        popover.contentViewController = NSHostingController(
            rootView: RootView().environmentObject(AppState.shared))

        if let button = statusItem.button {
            button.imagePosition = .imageLeading
            button.font = .systemFont(ofSize: 11, weight: .medium)
            button.target = self
            button.action = #selector(togglePopover)
        }
        refresh()

        // Redraw whenever a poll updates the usage values.
        AppState.shared.usage.$usage
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)

        // Redraw immediately when the show-percent preference toggles.
        AppState.shared.$showBarPercent
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)

        // Robust fallback: refresh on a timer too, so the gauge tracks usage
        // even if the Combine sink ever misses an update.
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    private func refresh() {
        guard let button = statusItem.button else { return }
        let u = AppState.shared.usage.usage
        let s = u?.fiveHour?.utilization
        let w = u?.sevenDay?.utilization
        // Read dark/light from the button itself (reflects the actual bar
        // appearance, which NSApp.effectiveAppearance does not when the bar is
        // dark over a dark wallpaper while the system is in Light mode).
        let isDark = button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        // ONE reading per limit, the same the Usage card draws from: a green ring
        // over a card that says "would run out" means they read different data.
        let session = Pace.read(s, resetsAt: u?.fiveHour?.resetsAt, window: Pace.session)
        let week = Pace.read(w, resetsAt: u?.sevenDay?.resetsAt, window: Pace.weekly)
        note(week)
        let img = BarIconRenderer.make(
            session: s.map(Double.init), week: w.map(Double.init),
            sessionRisk: session.risk, weekRisk: week.risk,
            isDark: isDark)
        img.isTemplate = false           // colour image, not a template silhouette
        button.image = img
        button.title = (AppState.shared.showBarPercent && s != nil && w != nil) ? " \(s!)·\(w!)" : ""
    }

    // What the weekly ring was drawn from, logged whenever it changes — the
    // record to check when the ring and the card disagree.
    private var lastIcon = ""
    private func note(_ r: Pace.Reading) {
        let key = "\(r.pct ?? -1)|\(r.projected ?? -1)|\(r.risk)|\(r.reset.map { String(Int($0.timeIntervalSince1970)) } ?? "nil")"
        guard key != lastIcon else { return }
        lastIcon = key
        AppState.shared.usage.log("icon: 7d=\(r.pct.map(String.init) ?? "—")% reset=\(r.reset.map { ISO8601DateFormatter().string(from: $0) } ?? "nil") projected=\(r.projected.map(String.init) ?? "—")% ring=\(r.risk)")
    }

    func popoverDidClose(_ notification: Notification) { AppState.shared.setPopoverOpen(false) }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
            AppState.shared.setPopoverOpen(false)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
            popover.contentViewController?.view.window?.makeKey()
            AppState.shared.setPopoverOpen(true)
        }
    }
}
