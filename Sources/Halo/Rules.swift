// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import Foundation
import UserNotifications

// ── Rule model ─────────────────────────────────────────────────────────────────

enum Metric: String, Codable, CaseIterable, Identifiable {
    case sessionPct, weeklyPct, weeklyModelPct   // account limits (from claude.ai)
    case tokensSession, tokensToday, tokensWeek  // local Claude Code tokens
    case costSession, costToday, costWeek        // local estimated API cost

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sessionPct: return "5-hour session %"
        case .weeklyPct:  return "Weekly limit %"
        case .weeklyModelPct: return "Weekly limit % (model)"
        case .tokensSession: return "Tokens (5h session)"
        case .tokensToday:   return "Tokens today"
        case .tokensWeek:    return "Tokens this week"
        case .costSession:   return "Est. cost (5h session)"
        case .costToday:     return "Est. cost today"
        case .costWeek:      return "Est. cost this week"
        }
    }

    var isAccount: Bool { self == .sessionPct || self == .weeklyPct || self == .weeklyModelPct }
    var isCost: Bool { self == .costSession || self == .costToday || self == .costWeek }
    var isTokens: Bool { self == .tokensSession || self == .tokensToday || self == .tokensWeek }
    // weeklyModelPct is account-side but still targets a model; the plain
    // session/weekly limits apply to the whole account.
    var supportsModel: Bool {
        switch self {
        case .sessionPct, .weeklyPct: return false
        default: return true
        }
    }
}

struct Rule: Codable, Identifiable, Equatable {
    var id = UUID()
    var metric: Metric = .sessionPct
    var model: String? = nil       // nil = any model (only used by local metrics)
    var threshold: Double = 80     // %, token count, or currency amount
    var enabled: Bool = true

    static var defaults: [Rule] {
        [ Rule(metric: .sessionPct, threshold: 80),
          Rule(metric: .weeklyPct,  threshold: 80) ]
    }
}

let kRuleModels = ["opus", "sonnet", "haiku", "fable"]

// ── Store (persisted to UserDefaults) ──────────────────────────────────────────

@MainActor
final class RulesStore: ObservableObject {
    @Published var rules: [Rule] = []
    private let key = "notificationRules.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([Rule].self, from: data) {
            rules = decoded
        } else {
            rules = Rule.defaults
        }
    }

    func save() {
        if let data = try? JSONEncoder().encode(rules) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    func add() { rules.append(Rule()); save() }
    func remove(_ id: UUID) { rules.removeAll { $0.id == id }; save() }
    func binding(for id: UUID) -> Int? { rules.firstIndex { $0.id == id } }
}

// ── Evaluator ──────────────────────────────────────────────────────────────────

@MainActor
final class NotificationEngine {
    // Rising-edge state per rule so we notify once per crossing, re-arming
    // when the value falls back below the threshold (or the period resets).
    private var fired: [UUID: Bool] = [:]

    func evaluate(rules: [Rule], code: CodeStats, usage: UsageData?, currency: Currency) {
        for rule in rules where rule.enabled {
            guard let value = currentValue(rule, code: code, usage: usage, currency: currency) else {
                continue
            }
            if value >= rule.threshold {
                if fired[rule.id] != true {
                    fired[rule.id] = true
                    notify(rule, value: value, currency: currency)
                }
            } else {
                fired[rule.id] = false
            }
        }
        // Forget state for deleted rules.
        let live = Set(rules.map(\.id))
        for k in fired.keys where !live.contains(k) { fired.removeValue(forKey: k) }
    }

    private func modelUse(_ map: [String: ModelUse], _ model: String?) -> ModelUse? {
        if let m = model { return map[m] }
        // "any" = sum across models
        return map.values.reduce(into: ModelUse()) { $0.tokens += $1.tokens; $0.cost += $1.cost }
    }

    private func currentValue(_ rule: Rule, code: CodeStats, usage: UsageData?, currency: Currency) -> Double? {
        switch rule.metric {
        case .sessionPct: return usage?.fiveHour?.utilization.map(Double.init)
        case .weeklyPct:  return usage?.sevenDay?.utilization.map(Double.init)
        case .weeklyModelPct:
            if let m = rule.model { return usage?.weeklyByModel[m]?.utilization.map(Double.init) }
            return usage?.sevenDay?.utilization.map(Double.init)
        case .tokensSession: return modelUse(code.fiveHourByModel, rule.model).map { Double($0.tokens) }
        case .tokensToday:   return modelUse(code.todayByModel,    rule.model).map { Double($0.tokens) }
        case .tokensWeek:    return modelUse(code.weekByModel,     rule.model).map { Double($0.tokens) }
        case .costSession:   return modelUse(code.fiveHourByModel, rule.model).map { $0.cost * currency.rate }
        case .costToday:     return modelUse(code.todayByModel,    rule.model).map { $0.cost * currency.rate }
        case .costWeek:      return modelUse(code.weekByModel,     rule.model).map { $0.cost * currency.rate }
        }
    }

    private func notify(_ rule: Rule, value: Double, currency: Currency) {
        guard isAppBundled else { return } // UN APIs crash without a bundle (Xcode Run)
        let who = rule.metric.supportsModel ? (rule.model ?? "all models") : ""
        let valStr = display(rule.metric, value, currency: currency)
        let limStr = display(rule.metric, rule.threshold, currency: currency)
        let title = rule.metric.isAccount ? "Claude \(rule.metric.title)" : "Halo: \(rule.metric.title)"
        let body  = who.isEmpty
            ? "Reached \(valStr) (alert at \(limStr))."
            : "\(who) reached \(valStr) (alert at \(limStr))."
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Format a metric value for display in its own units.
    func display(_ metric: Metric, _ value: Double, currency: Currency) -> String {
        if metric.isAccount { return "\(Int(value.rounded()))%" }
        if metric.isCost { return currency.symbol + String(format: "%.2f", value) }
        return Format.tokens(Int(value)) // tokens
    }
}
