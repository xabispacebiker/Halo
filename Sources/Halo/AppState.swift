// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import SwiftUI
import AppKit
import Combine
import UserNotifications

enum Tab: String, CaseIterable, Identifiable {
    case usage, code, trends, spotlight, sessions   // subscription mode
    case apiUsage, apiTrends              // developer-API mode
    var id: String { rawValue }
    var title: String {
        switch self {
        case .usage, .apiUsage: return "Usage"
        case .code: return "Code"
        case .trends, .apiTrends: return "Trends"
        case .spotlight: return "Spotlight"
        case .sessions: return "Sessions"
        }
    }
}

enum UsageMode: String { case subscription, api }

struct Currency: Equatable {
    var code: String       // ISO 4217, e.g. "EUR"
    var rate: Double       // units of `code` per 1 USD (from FXRates)

    // Localized symbol for the code (e.g. "€", "$", "kr", "₺").
    var symbol: String {
        let f = NumberFormatter(); f.numberStyle = .currency; f.currencyCode = code
        return f.currencySymbol ?? code
    }

    // Costs are computed in USD (API list prices); convert + format with the
    // user's locale (correct symbol, placement and separators per language).
    // `dashIfZero`: estimates show "—" for 0 (no data yet); pass false for real
    // billed amounts, where 0 is a legitimate value.
    func format(_ usd: Double, decimals: Int = 2, dashIfZero: Bool = true) -> String {
        if usd == 0 && dashIfZero { return "—" }
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = code
        f.maximumFractionDigits = decimals
        f.minimumFractionDigits = decimals
        return f.string(from: NSNumber(value: usd * rate))
            ?? symbol + String(format: "%.\(decimals)f", usd * rate)
    }

    // Format a value already expressed in this currency (no USD→rate step).
    // Used for axis ticks computed directly in display units.
    func formatShown(_ shown: Double, decimals: Int = 2) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = code
        f.maximumFractionDigits = decimals
        f.minimumFractionDigits = decimals
        return f.string(from: NSNumber(value: shown))
            ?? symbol + String(format: "%.\(decimals)f", shown)
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var code = CodeStats()
    @Published var statsLoaded = false   // true once the first local JSONL scan finishes
    @Published var selectedTab: Tab = .usage
    @Published var currency: Currency
    @Published var trendsRange30 = false
    @Published var showBarPercent: Bool   // show the "s·w" number next to the bar gauge
    @Published var usageMode: UsageMode = .subscription   // Usage tab: 5h/7d vs developer API
    // The clock the panel's countdowns read. SwiftUI only re-runs a card's body
    // when its INPUTS change, and a steady 73% changes nothing — so "Resets in"
    // and "Would run out in" froze at the moment that drew them, and hours later
    // the panel still showed that old reading beside a live menu-bar ring.
    @Published private(set) var now = Date()

    let usage = UsageMonitor()
    let apiUsage = APIUsageMonitor()      // developer-API usage + cost (Admin API)
    let rules = RulesStore()
    let limits = LimitHistory()           // past windows of the account limits (Trends)

    private let engine = StatsEngine()
    private let statsQueue = DispatchQueue(label: "com.halo.stats", qos: .utility)
    private var statsTimer: Timer?
    private var clockTimer: Timer?
    private var popoverOpen = false
    private var lastFullScan = Date.distantPast
    private var statsWeekEnd: Date?       // the weekly reset the last stats refresh was aligned with
    private let notifier = NotificationEngine()
    private var settingsWindow: NSWindow?
    private var apiKeyWindow: NSWindow?

    private static let currencyKey = "currencyOverride"   // absent = follow system
    private static let showPercentKey = "showBarPercent"
    private var bag = Set<AnyCancellable>()

    init() {
        let override = UserDefaults.standard.string(forKey: Self.currencyKey)
        let code = override ?? Locale.current.currency?.identifier ?? "USD"
        self.currency = Currency(code: code, rate: FXRates.shared.rate(for: code))
        self.showBarPercent = UserDefaults.standard.object(forKey: Self.showPercentKey) as? Bool ?? true
        // Views read `state.usage.*` / `state.apiUsage.*` through this object, but
        // a nested ObservableObject's changes don't reach our publisher on their
        // own — without this, the Usage tab only refreshed with the 30 s stats
        // timer (e.g. still "Not signed in" for up to 30 s after logging in).
        usage.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        apiUsage.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
    }

    func setShowBarPercent(_ v: Bool) {
        showBarPercent = v
        UserDefaults.standard.set(v, forKey: Self.showPercentKey)
    }

    // Tabs depend on the mode — each mode only shows the tabs that make sense.
    var tabs: [Tab] {
        usageMode == .subscription ? [.usage, .sessions, .code, .trends, .spotlight] : [.apiUsage, .apiTrends]
    }

    func setMode(_ m: UsageMode) {
        guard m != usageMode else { return }
        usageMode = m
        selectedTab = tabs.first ?? .usage
        // The Admin key is only read once the user actually enters API mode —
        // reading it at launch popped the keychain dialog on every session.
        if m == .api { apiUsage.start() }
    }

    func start() {
        requestNotifications()
        FXRates.shared.onUpdate = { [weak self] in self?.applyCurrency() }
        FXRates.shared.refreshIfStale()
        refreshStats()
        scheduleStats()
        usage.onUsage = { [weak self] u in
            guard let self else { return }
            let weekEnd = Pace.date(u.sevenDay?.resetsAt)
            self.limits.observe(weeklyPct: u.sevenDay?.utilization, weekReset: weekEnd,
                                sessionPct: u.fiveHour?.utilization,
                                modelPcts: u.weeklyByModel.compactMapValues { $0.utilization })
            self.evaluateRules()
            // The launch scan runs before the first poll: re-align the weekly trends
            // once the account's week is known, and whenever it rolls over.
            if abs((weekEnd ?? .distantPast).timeIntervalSince(self.statsWeekEnd ?? .distantPast)) > 60 {
                self.refreshStats()
            }
        }
        usage.start()
        // apiUsage starts lazily from setMode(.api): it reads the Admin key from
        // the keychain, and that shouldn't happen while in subscription mode.
    }

    // The local scan is the app's only heavy work, and almost nothing needs it
    // when no one is looking: the menu-bar gauge comes from the account poll, and
    // the panel scans as it opens. So while it is closed the scan runs only for a
    // rule that reads this Mac's totals; the subagent alert gets a cheap watch
    // instead, which is a directory walk and nothing more.
    private func scheduleStats() {
        statsTimer?.invalidate()
        statsTimer = Timer.scheduledTimer(withTimeInterval: popoverOpen ? 30 : 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                FXRates.shared.refreshIfStale()   // self-throttled to once a day; the app runs for weeks
                if self.popoverOpen { self.refreshStats(); return }
                if self.rules.needFullScan, Date().timeIntervalSince(self.lastFullScan) >= 120 {
                    self.refreshStats()
                } else if self.rules.watchSubagents {
                    self.watchSubagents()
                }
            }
        }
    }

    // Panel closed, nothing else needs the totals: the only question left is
    // whether subagents are running, and the walk answers it for free.
    private func watchSubagents() {
        statsQueue.async { [engine] in
            let busy = engine.busySubagents()
            DispatchQueue.main.async { [weak self] in
                guard let self, busy != self.code.activeSubagents else { return }
                self.code.activeSubagents = busy
                self.evaluateRules()
            }
        }
    }

    // Called when the menu-bar panel opens or closes.
    func setPopoverOpen(_ open: Bool) {
        guard open != popoverOpen else { return }
        popoverOpen = open
        if open { refreshStats() }
        scheduleStats()
        scheduleClock()
    }

    // Only while the panel is open: closed, nothing reads it.
    private func scheduleClock() {
        clockTimer?.invalidate()
        clockTimer = nil
        guard popoverOpen else { return }
        now = Date()
        clockTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = Date() }
        }
    }

    // nil = follow the system currency; otherwise force an ISO code.
    var currencyOverride: String? { UserDefaults.standard.string(forKey: Self.currencyKey) }

    func setCurrencyOverride(_ code: String?) {
        if let code { UserDefaults.standard.set(code, forKey: Self.currencyKey) }
        else { UserDefaults.standard.removeObject(forKey: Self.currencyKey) }
        applyCurrency()
    }

    // Recompute `currency` from the override (or system) + current FX rate.
    func applyCurrency() {
        let code = currencyOverride ?? Locale.current.currency?.identifier ?? "USD"
        currency = Currency(code: code, rate: FXRates.shared.rate(for: code))
    }

    private func refreshStats() {
        lastFullScan = Date()
        // Captured on main: the account's weekly window to align the trends with, and
        // the limit windows whose local spend "work per 1% of limit" compares.
        let weekEnd = Pace.date(usage.usage?.sevenDay?.resetsAt)
        statsWeekEnd = weekEnd
        let weeks = limitWeeks().map(\.window)
        let sessions = limits.state.allSessions.map(\.window)
        statsQueue.async { [engine] in
            let result = engine.refresh(weekEnd: weekEnd, weekWindows: weeks, sessionWindows: sessions)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.code = result
                self.statsLoaded = true
                self.evaluateRules()
            }
        }
    }

    // The weeks compared on Trends' "work per 1% of limit": the recorded ones (not
    // those cleared mid-way) and the one in progress, each with its local spend —
    // overall, per model family, and inside its 5-hour windows.
    func limitWorkWeeks() -> [LimitWork.Week] {
        let sessions = limits.state.allSessions
        return limitWeeks().map { week in
            var w = week
            let c = code.weekCosts[w.start]
            w.cost = c?.cost ?? 0
            w.familyCost = c?.familyCost ?? [:]
            let inWeek = sessions.filter { $0.start >= w.start && $0.start < w.end }
            w.sessionCost = inWeek.reduce(0) { $0 + (code.sessionCosts[$1.start] ?? 0) }
            w.sessionRise = inWeek.reduce(0) { $0 + $1.rise }
            return w
        }
    }

    private func limitWeeks() -> [LimitWork.Week] {
        var weeks = limits.state.weeks.filter { !$0.cleared }.suffix(StatsEngine.trendWeeks - 1)
            .map { LimitWork.Week(start: $0.start, end: $0.end, weeklyPct: $0.weeklyPct, modelPcts: $0.modelPcts) }
        if let u = usage.usage, let pct = u.sevenDay?.utilization, let reset = Pace.date(u.sevenDay?.resetsAt) {
            let start = reset.addingTimeInterval(-LimitHistoryState.week)
            weeks.removeAll { $0.end > start }           // never overlap the week in progress
            weeks.append(LimitWork.Week(start: start, end: reset, isCurrent: true, weeklyPct: pct,
                                        modelPcts: u.weeklyByModel.compactMapValues { $0.utilization }))
        }
        return weeks
    }

    private func evaluateRules() {
        notifier.evaluate(rules: rules.rules, code: code, usage: usage.usage, currency: currency)
    }

    private func requestNotifications() {
        guard isAppBundled else { return } // UN APIs crash without a bundle (Xcode Run)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // MARK: Settings window

    func openSettings() {
        // The system Settings window (⌘, — same view) when macOS opens it for us;
        // the hand-made window otherwise, e.g. running unbundled from Xcode.
        if NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) {
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        if let w = settingsWindow {
            w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return
        }
        let host = NSHostingController(rootView: SettingsView(rules: rules).environmentObject(self))
        let win = NSWindow(contentViewController: host)
        win.title = "Halo — " + L.t("Notifications")
        win.styleMask = [.titled, .closable]
        win.setContentSize(NSSize(width: 470, height: 440))
        win.isReleasedWhenClosed = false
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow = win
    }

    // MARK: Admin API key window

    func openAPIKey() {
        if let w = apiKeyWindow {
            w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return
        }
        let host = NSHostingController(rootView: APIKeyView(api: apiUsage).environmentObject(self))
        let win = NSWindow(contentViewController: host)
        win.title = "Halo — " + L.t("API key")
        win.identifier = NSUserInterfaceItemIdentifier("halo.apiKey")
        win.styleMask = [.titled, .closable]
        win.setContentSize(NSSize(width: 460, height: 320))
        win.isReleasedWhenClosed = false
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        apiKeyWindow = win
    }
}
