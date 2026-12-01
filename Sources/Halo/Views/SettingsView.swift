// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import SwiftUI

struct SettingsView: View {
    @ObservedObject var rules: RulesStore
    // Live, not a snapshot: the window is created once and reused, so a
    // currency change in the ⋯ menu must show up here without reopening it.
    @EnvironmentObject var state: AppState
    private var currency: Currency { state.currency }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L.t("Notification rules"))
                    .font(.system(size: 16, weight: .semibold, design: .serif))
                    .foregroundStyle(Theme.text)
                Text(L.t("Get notified when a metric crosses a threshold. Account limits come from claude.ai; token and cost rules read this Mac's Claude Code logs and can target one model."))
                    .font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)

            Divider().overlay(Theme.hairline)

            ScrollView {
                VStack(spacing: 10) {
                    ForEach(rules.rules) { rule in
                        if let i = rules.rules.firstIndex(where: { $0.id == rule.id }) {
                            RuleCard(
                                rule: Binding(
                                    get: { rules.rules[i] },
                                    set: { rules.rules[i] = $0; rules.save() }),
                                currency: currency,
                                onDelete: { rules.remove(rule.id) })
                        }
                    }
                    if rules.rules.isEmpty {
                        Text(L.t("No rules yet.")).font(.system(size: 12)).foregroundStyle(Theme.faint)
                            .frame(maxWidth: .infinity).padding(.vertical, 24)
                    }
                }
                .padding(16)
            }

            Divider().overlay(Theme.hairline)

            HStack {
                Button { rules.add() } label: {
                    Label(L.t("Add rule"), systemImage: "plus")
                }
                Spacer()
                Text(L.t("%d active", rules.rules.filter(\.enabled).count))
                    .font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
            .padding(14)
        }
        .frame(minWidth: 470, minHeight: 440)
        .background(Theme.bg)
    }
}

private struct RuleCard: View {
    @Binding var rule: Rule
    let currency: Currency
    let onDelete: () -> Void

    private var unit: String {
        if rule.metric.isAccount { return "%" }
        if rule.metric.isCost { return currency.symbol }
        if rule.metric.isCount { return "" }
        return L.t("tokens")
    }

    var body: some View {
        VStack(spacing: 9) {
            HStack(spacing: 10) {
                Toggle("", isOn: $rule.enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                Picker("", selection: $rule.metric) {
                    ForEach(Metric.allCases) { m in Text(m.title).tag(m) }
                }
                .labelsHidden().frame(maxWidth: .infinity)
                Button(action: onDelete) {
                    Image(systemName: "trash").foregroundStyle(Theme.muted)
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 8) {
                if rule.metric.supportsModel {
                    Picker("", selection: Binding(
                        get: { rule.model ?? "any" },
                        set: { rule.model = $0 == "any" ? nil : $0 })) {
                        Text(L.t("Any model")).tag("any")
                        ForEach(kRuleModels, id: \.self) { Text($0.capitalized).tag($0) }
                    }
                    .labelsHidden().frame(width: 130)
                } else {
                    Text(L.t("Whole account")).font(.system(size: 11)).foregroundStyle(Theme.faint)
                }
                Spacer()
                Text(L.t("alert at ≥")).font(.system(size: 11)).foregroundStyle(Theme.muted)
                TextField("", value: $rule.threshold, format: .number)
                    .textFieldStyle(.roundedBorder).frame(width: 92).multilineTextAlignment(.trailing)
                Text(unit).font(.system(size: 11)).foregroundStyle(Theme.muted).frame(width: 42, alignment: .leading)
            }
            .opacity(rule.enabled ? 1 : 0.5)
        }
        .padding(11)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Theme.border, lineWidth: 1))
    }
}
