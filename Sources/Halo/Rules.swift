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
    case subagents                               // subagent transcripts writing at once

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sessionPct: return L.t("5-hour session %")
        case .weeklyPct:  return L.t("Weekly limit %")
        case .weeklyModelPct: return L.t("Weekly limit % (model)")
        case .tokensSession: return L.t("Tokens (5h session)")
        case .tokensToday:   return L.t("Tokens today")
        case .tokensWeek:    return L.t("Tokens this week")
        case .costSession:   return L.t("Est. cost (5h session)")
        case .costToday:     return L.t("Est. cost today")
        case .costWeek:      return L.t("Est. cost this week")
        case .subagents:     return L.t("Subagents at once")
        }
    }

    var isAccount: Bool { self == .sessionPct || self == .weeklyPct || self == .weeklyModelPct }
    var isCost: Bool { self == .costSession || self == .costToday || self == .costWeek }
    var isTokens: Bool { self == .tokensSession || self == .tokensToday || self == .tokensWeek }
    // A plain count: no unit, and one less re-arms it.
    var isCount: Bool { self == .subagents }
    // Metrics read from this Mac's transcripts, which cost a full scan. The
    // subagent count is local too, but a cheap watch covers it (StatsEngine).
    var needsFullScan: Bool { isTokens || isCost }
    // weeklyModelPct is account-side but still targets a model; the plain
    // session/weekly limits apply to the whole account.
    var supportsModel: Bool {
        switch self {
        case .sessionPct, .weeklyPct, .subagents: return false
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

    init(id: UUID = UUID(), metric: Metric = .sessionPct, model: String? = nil,
         threshold: Double = 80, enabled: Bool = true) {
        self.id = id; self.metric = metric; self.model = model
        self.threshold = threshold; self.enabled = enabled
    }

    // Lenient decoding: a field added in a later version (or an unknown metric)
    // falls back to its default instead of failing the whole rules array — the
    // synthesized decoder would have silently replaced the user's rules with
    // the defaults.
    private enum CodingKeys: String, CodingKey { case id, metric, model, threshold, enabled }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        metric = (try? c.decodeIfPresent(Metric.self, forKey: .metric)) ?? .sessionPct
        model = try c.decodeIfPresent(String.self, forKey: .model)
        threshold = try c.decodeIfPresent(Double.self, forKey: .threshold) ?? 80
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    static var defaults: [Rule] {
        [ Rule(metric: .sessionPct, threshold: 80),
          Rule(metric: .weeklyPct,  threshold: 80),
          Rule(metric: .subagents,  threshold: 3) ]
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
            // Rules added in a later version reach existing installs once; delete
            // it and it stays deleted.
            let seeded = "notificationRules.subagents.seeded"
            if !UserDefaults.standard.bool(forKey: seeded) {
                UserDefaults.standard.set(true, forKey: seeded)
                if !rules.contains(where: { $0.metric == .subagents }) {
                    rules.append(Rule(metric: .subagents, threshold: 3))
                    save()
                }
            }
        } else {
            rules = Rule.defaults
        }
    }

    func save() {
        if let data = try? JSONEncoder().encode(rules) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    // Is any enabled rule worth a full scan while nobody is looking?
    var needFullScan: Bool { rules.contains { $0.enabled && $0.metric.needsFullScan } }
    var watchSubagents: Bool { rules.contains { $0.enabled && $0.metric == .subagents } }

    func add() { rules.append(Rule()); save() }
    func remove(_ id: UUID) { rules.removeAll { $0.id == id }; save() }
}

// ── Evaluator ──────────────────────────────────────────────────────────────────

@MainActor
final class NotificationEngine {
    // Rising-edge state per rule so we notify once per crossing. Persisted, so a
    // relaunch while still over the line doesn't re-notify (launch-at-login used
    // to alert every boot). Re-arms only once the value drops clearly BELOW the
    // threshold — a rolling 5h window ticks 80→79→80 as usage ages out, and
    // without hysteresis that's a notification per wobble.
    private var fired: Set<UUID>
    private static let firedKey = "notificationFired.v1"

    init() {
        let ids = UserDefaults.standard.stringArray(forKey: Self.firedKey) ?? []
        fired = Set(ids.compactMap(UUID.init(uuidString:)))
    }

    private func saveFired() {
        UserDefaults.standard.set(fired.map(\.uuidString), forKey: Self.firedKey)
    }

    // Re-arm margin below the threshold: 2 points for percentages, 5% for
    // token/cost amounts.
    private func rearmLevel(_ rule: Rule) -> Double {
        if rule.metric.isCount { return rule.threshold - 1 }
        return rule.metric.isAccount ? rule.threshold - 2 : rule.threshold * 0.95
    }

    func evaluate(rules: [Rule], code: CodeStats, usage: UsageData?, currency: Currency) {
        var changed = false
        for rule in rules where rule.enabled {
            guard let value = currentValue(rule, code: code, usage: usage, currency: currency) else {
                continue
            }
            if value >= rule.threshold {
                if !fired.contains(rule.id) {
                    fired.insert(rule.id); changed = true
                    notify(rule, value: value, currency: currency)
                }
            } else if value < rearmLevel(rule), fired.contains(rule.id) {
                fired.remove(rule.id); changed = true
            }
        }
        // Forget state for deleted rules.
        let live = Set(rules.map(\.id))
        let stale = fired.subtracting(live)
        if !stale.isEmpty { fired.subtract(stale); changed = true }
        if changed { saveFired() }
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
        case .subagents:     return Double(code.activeSubagents)
        }
    }

    private func notify(_ rule: Rule, value: Double, currency: Currency) {
        guard isAppBundled else { return } // UN APIs crash without a bundle (Xcode Run)
        let who = rule.metric.supportsModel ? (rule.model?.capitalized ?? L.t("all models")) : ""
        let valStr = display(rule.metric, value, currency: currency)
        let limStr = display(rule.metric, rule.threshold, currency: currency)
        let title = rule.metric.isAccount ? "Claude · \(rule.metric.title)" : "Halo · \(rule.metric.title)"
        let body  = who.isEmpty
            ? L.t("Reached %@ (alert at %@).", valStr, limStr)
            : L.t("%@ reached %@ (alert at %@).", who, valStr, limStr)
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Format a metric value for display in its own units.
    func display(_ metric: Metric, _ value: Double, currency: Currency) -> String {
        if metric.isCount { return "\(Int(value.rounded()))" }
        if metric.isAccount { return "\(Int(value.rounded()))%" }
        if metric.isCost { return currency.symbol + String(format: "%.2f", value) }
        return Format.tokens(Int(value)) // tokens
    }
}
