// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import SwiftUI
import AppKit
import Combine
import UserNotifications

enum Tab: String, CaseIterable, Identifiable {
    case usage, code, trends, spotlight   // subscription mode
    case apiUsage, apiTrends              // developer-API mode
    var id: String { rawValue }
    var title: String {
        switch self {
        case .usage, .apiUsage: return "Usage"
        case .code: return "Code"
        case .trends, .apiTrends: return "Trends"
        case .spotlight: return "Spotlight"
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

    let usage = UsageMonitor()
    let apiUsage = APIUsageMonitor()      // developer-API usage + cost (Admin API)
    let rules = RulesStore()

    private let engine = StatsEngine()
    private let statsQueue = DispatchQueue(label: "com.halo.stats", qos: .utility)
    private var statsTimer: Timer?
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
        usageMode == .subscription ? [.usage, .code, .trends, .spotlight] : [.apiUsage, .apiTrends]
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
        statsTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshStats()
                FXRates.shared.refreshIfStale()   // self-throttled to once a day; the app runs for weeks
            }
        }
        usage.onUsage = { [weak self] _ in self?.evaluateRules() }
        usage.start()
        // apiUsage starts lazily from setMode(.api): it reads the Admin key from
        // the keychain, and that shouldn't happen while in subscription mode.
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
        statsQueue.async { [engine] in
            let result = engine.refresh()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.code = result
                self.statsLoaded = true
                self.evaluateRules()
            }
        }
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
