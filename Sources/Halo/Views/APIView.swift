// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import SwiftUI
import AppKit

// Developer-API mode (toggled from the ⋯ menu). Its own tabs — Usage (cost +
// tokens) and Trends (cost per day) — pulling from the Anthropic Admin API,
// fully separate from the subscription 5h/7d view.

// Shared gate: shows connect / loading / unavailable, or the content once data
// is in. Keeps both API tabs from duplicating the empty states.
struct APIGate<Content: View>: View {
    @ObservedObject var api: APIUsageMonitor
    @EnvironmentObject var state: AppState
    @ViewBuilder let content: (APIUsageData) -> Content

    var body: some View {
        if !api.hasKey || api.authFailed {
            connect
        } else if let d = api.data, d.lastUpdated != nil {
            content(d)
        } else if api.loading {
            loading
        } else {
            unavailable
        }
    }

    private var connect: some View {
        VStack(spacing: 12) {
            Image(systemName: "key.horizontal").font(.system(size: 28, weight: .light)).foregroundStyle(Theme.faint)
            Text(api.authFailed ? L.t("Admin key was rejected") : L.t("Connect the developer API"))
                .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
            Text(L.t("Add an Admin API key to see your api.anthropic.com tokens and real cost. It's stored in your Keychain."))
                .font(.system(size: 11)).multilineTextAlignment(.center).foregroundStyle(Theme.muted)
            Button { state.openAPIKey() } label: {
                Text(L.t("Set API key")).font(.system(size: 12.5, weight: .semibold))
                    .padding(.horizontal, 18).padding(.vertical, 7)
                    .background(Theme.accent).foregroundStyle(.white).clipShape(Capsule())
            }
            .buttonStyle(.plain).padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.vertical, 28)
    }

    private var loading: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(L.t("Loading API usage…")).font(.system(size: 12)).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var unavailable: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 22, weight: .light)).foregroundStyle(Theme.faint)
            Text(L.t("Couldn't load API usage.")).font(.system(size: 12)).foregroundStyle(Theme.muted)
            Button { Task { await api.refresh() } } label: {
                Text(L.t("Retry")).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// ── API · Usage ─────────────────────────────────────────────────────────────────
struct APIUsageView: View {
    @ObservedObject var api: APIUsageMonitor
    @EnvironmentObject var state: AppState

    var body: some View {
        APIGate(api: api) { d in
            ScrollView { metrics(d).padding(.bottom, 2) }
        }
    }

    private func metrics(_ d: APIUsageData) -> some View {
        let c = state.currency
        let top = Array(d.byModel.filter { $0.value.tokens > 0 || $0.value.costUSD > 0 }
            .sorted { $0.value.costUSD > $1.value.costUSD }.prefix(5))
        return VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 3) {
                Text(L.t("Total cost").uppercased()).font(.system(size: 10, weight: .bold)).tracking(0.8).foregroundStyle(Theme.muted)
                Text(c.format(d.totalCostUSD, dashIfZero: false)).font(.serifNumber(34, weight: .bold)).foregroundStyle(Theme.accent)
                Text(L.t("Last 30 days")).font(.system(size: 9, weight: .medium)).foregroundStyle(Theme.faint)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12).claudeCard()

            HStack(spacing: 8) {
                tokenCell(L.t("Input"), d.inputTokens)
                tokenCell(L.t("Output"), d.outputTokens)
            }
            HStack(spacing: 8) {
                tokenCell(L.t("Cache read"), d.cacheReadTokens)
                tokenCell(L.t("Cache write"), d.cacheCreationTokens)
            }

            if !top.isEmpty {
                SectionLabel(text: L.t("By model")).padding(.top, 2)
                VStack(spacing: 0) {
                    ForEach(top, id: \.key) { item in
                        HStack(spacing: 8) {
                            Text(Pricing.shortName(item.key).capitalized).font(.system(size: 12)).foregroundStyle(Theme.text)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 8)
                            Text(Format.tokens(item.value.tokens)).font(.system(size: 10)).foregroundStyle(Theme.muted)
                            Text(c.format(item.value.costUSD, dashIfZero: false)).font(.system(size: 12.5, weight: .semibold, design: .serif))
                                .foregroundStyle(Theme.accent).frame(width: 66, alignment: .trailing)
                        }
                        .padding(.vertical, 7).padding(.horizontal, 11)
                        if item.key != top.last?.key {
                            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, 11)
                        }
                    }
                }
                .background(Theme.card)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.border, lineWidth: 1))
            }
        }
    }

    private func tokenCell(_ label: String, _ n: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 10)).foregroundStyle(Theme.muted)
            Text(Format.tokens(n)).font(.system(size: 15, weight: .semibold, design: .serif)).foregroundStyle(Theme.text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10).background(Theme.card2)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// ── API · Trends ────────────────────────────────────────────────────────────────
struct APITrendsView: View {
    @ObservedObject var api: APIUsageMonitor
    @EnvironmentObject var state: AppState

    private var todayKey: String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: Date())
    }

    var body: some View {
        APIGate(api: api) { d in chart(d) }
    }

    private func chart(_ d: APIUsageData) -> some View {
        let c = state.currency
        let pts = d.byDay.map { TrendPoint(day: $0.label, date: $0.date, tokens: $0.tokens, cost: $0.costUSD) }
        let total = d.totalCostUSD
        let avg = d.byDay.isEmpty ? 0 : total / Double(d.byDay.count)
        let peak = d.byDay.max { $0.costUSD < $1.costUSD }
        var items: [MetricSummary.Item] = [
            .init(color: Theme.accent, label: L.t("Total cost"), value: c.format(total, dashIfZero: false)),
            .init(color: Theme.accent, label: L.t("Daily average"), value: c.format(avg, dashIfZero: false)),
        ]
        if let p = peak, p.costUSD > 0 {
            items.append(.init(color: Theme.ringHigh, label: L.t("Peak day"), detail: p.label, value: c.format(p.costUSD)))
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionLabel(text: L.t("Cost · last 30 days"))
                Spacer()
                legend(L.t("3-day trend"))
            }
            BarChart(data: pts, todayKey: todayKey, currency: c)
                .frame(maxHeight: .infinity)
            MetricSummary(items: items)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func legend(_ text: String) -> some View {
        HStack(spacing: 4) {
            ZStack {
                Capsule().fill(Theme.trendLine).frame(width: 13, height: 2)
                Circle().fill(Theme.trendLine).frame(width: 4, height: 4)
            }.frame(width: 13)
            Text(text).font(.system(size: 9)).foregroundStyle(Theme.muted)
        }
    }
}

// ── Admin API key entry window ──────────────────────────────────────────────────
struct APIKeyView: View {
    @ObservedObject var api: APIUsageMonitor
    @State private var key = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L.t("Admin API key"))
                .font(.system(size: 16, weight: .semibold, design: .serif)).foregroundStyle(Theme.text)
            Text(L.t("Paste an Admin API key (sk-ant-admin…) from the Claude Console → Settings. Halo uses it only to read your organization's usage and cost, stores it in the macOS Keychain, and never sends it anywhere except api.anthropic.com."))
                .font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("sk-ant-admin-…", text: $key).textFieldStyle(.roundedBorder).controlSize(.large)
            if api.authFailed {
                Text(L.t("The current key was rejected. Check it carries the usage/cost scope."))
                    .font(.system(size: 11)).foregroundStyle(Theme.ringHigh)
            }
            HStack {
                if api.hasKey {
                    Button(L.t("Remove key"), role: .destructive) { api.clearKey(); key = "" }
                }
                Spacer()
                Button(L.t("Save")) { api.setKey(key); key = ""; closeWindow() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Spacer()
        }
        .padding(20)
        .frame(minWidth: 460, minHeight: 320)
        .background(Theme.bg)
    }

    private func closeWindow() {
        NSApp.windows.first { $0.title == "Halo — API key" }?.close()
    }
}
