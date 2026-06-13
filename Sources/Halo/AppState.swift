import SwiftUI
import AppKit
import UserNotifications

enum Tab: String, CaseIterable, Identifiable {
    case usage, code, trends, spotlight
    var id: String { rawValue }
    var title: String {
        switch self {
        case .usage: return "Usage"
        case .code: return "Code"
        case .trends: return "Trends"
        case .spotlight: return "Spotlight"
        }
    }
}

struct Currency: Equatable {
    var code: String
    var symbol: String
    var rate: Double // units of `code` per 1 USD

    static let eur = Currency(code: "EUR", symbol: "€", rate: 0.92)
    static let usd = Currency(code: "USD", symbol: "$", rate: 1.0)
    static let gbp = Currency(code: "GBP", symbol: "£", rate: 0.79)

    func format(_ usd: Double, decimals: Int = 2) -> String {
        if usd == 0 { return "—" }   // no data yet → dash, not "€0.00"
        return symbol + String(format: "%.\(decimals)f", usd * rate)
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

    let usage = UsageMonitor()
    let rules = RulesStore()

    private let engine = StatsEngine()
    private let statsQueue = DispatchQueue(label: "com.halo.stats", qos: .utility)
    private var statsTimer: Timer?
    private let notifier = NotificationEngine()
    private var settingsWindow: NSWindow?

    private static let currencyKey = "currencyCode"
    private static let rateKey = "fxRate"
    private static let showPercentKey = "showBarPercent"

    init() {
        let code = UserDefaults.standard.string(forKey: Self.currencyKey) ?? "EUR"
        let base: Currency = code == "USD" ? .usd : code == "GBP" ? .gbp : .eur
        var c = base
        if let r = UserDefaults.standard.object(forKey: Self.rateKey) as? Double { c.rate = r }
        self.currency = c
        self.showBarPercent = UserDefaults.standard.object(forKey: Self.showPercentKey) as? Bool ?? true
    }

    func setShowBarPercent(_ v: Bool) {
        showBarPercent = v
        UserDefaults.standard.set(v, forKey: Self.showPercentKey)
    }

    func start() {
        requestNotifications()
        refreshStats()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshStats() }
        }
        usage.onUsage = { [weak self] _ in self?.evaluateRules() }
        usage.start()
    }

    func setCurrency(_ c: Currency) {
        currency = c
        UserDefaults.standard.set(c.code, forKey: Self.currencyKey)
        UserDefaults.standard.set(c.rate, forKey: Self.rateKey)
    }

    /// Tray title: "12% · 34%" from session/weekly, or "—".
    var trayTitle: String {
        let parts = [usage.usage?.fiveHour?.utilization, usage.usage?.sevenDay?.utilization]
            .compactMap { $0 }.map { "\($0)%" }
        return parts.isEmpty ? "" : parts.joined(separator: " · ")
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
        let host = NSHostingController(rootView: SettingsView(rules: rules, currency: currency))
        let win = NSWindow(contentViewController: host)
        win.title = "Halo — Notifications"
        win.styleMask = [.titled, .closable]
        win.setContentSize(NSSize(width: 470, height: 440))
        win.isReleasedWhenClosed = false
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow = win
    }
}
