import SwiftUI

// ── Usage ──────────────────────────────────────────────────────────────────────

struct UsageView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        if let u = state.usage.usage {
            VStack(spacing: 10) {
                if let fh = u.fiveHour { UsageCard(title: "Session · 5-Hour", bucket: fh) }
                if let sd = u.sevenDay { UsageCard(title: "Weekly · 7-Day", bucket: sd) }
                if !state.code.weekByModel.isEmpty {
                    WeeklyByModelCard(accountPct: u.weeklyByModel, local: state.code.weekByModel, currency: state.currency)
                }
                if let ex = u.extra { ExtraUsageCard(extra: ex) }
            }
        } else if state.usage.checking {
            ConnectCard(mode: .checking)
        } else if state.usage.hasSession {
            ConnectCard(mode: .loading)            // signed in, waiting for usage data
        } else {
            ConnectCard(mode: .signedOut) { state.usage.openLogin() }
        }
    }
}

struct UsageCard: View {
    let title: String
    let bucket: UsageBucket

    var body: some View {
        let pct = Double(bucket.utilization ?? 0)
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold)).tracking(0.7)
                .foregroundStyle(Theme.muted)
            HStack(spacing: 14) {
                ProgressRing(pct: pct, size: 84)
                VStack(spacing: 7) {
                    usageStat("Used", "\(Int(pct))%")
                    usageStat("Remaining", "\(Int(100 - pct))%")
                    usageStat("Resets in", Format.countdown(bucket.resetsAt))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .claudeCard()
    }

    private func usageStat(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.system(size: 11)).foregroundStyle(Theme.muted)
            Spacer()
            Text(value).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.accent)
        }
    }
}

struct WeeklyByModelCard: View {
    let accountPct: [String: UsageBucket]   // account weekly % per model (opus/sonnet…)
    let local: [String: ModelUse]           // local tokens/cost per model this week
    let currency: Currency
    @State private var current: String?     // model currently paged into view

    // All models you've used this week, busiest first.
    private var names: [String] {
        local.filter { $0.value.tokens > 0 }
             .sorted { $0.value.tokens > $1.value.tokens }
             .map(\.key)
    }
    private var activeModel: String? { current ?? names.first }

    private func go(_ delta: Int) {
        guard let cur = activeModel, let i = names.firstIndex(of: cur) else { current = names.first; return }
        let j = max(0, min(names.count - 1, i + delta))
        withAnimation(.easeInOut(duration: 0.2)) { current = names[j] }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("WEEKLY BY MODEL").font(.system(size: 10, weight: .semibold)).tracking(0.7)
                    .foregroundStyle(Theme.muted)
                Spacer()
                if names.count > 1 {
                    Button { go(-1) } label: {
                        Image(systemName: "chevron.left").font(.system(size: 10, weight: .bold))
                    }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                    HStack(spacing: 4) {
                        ForEach(names, id: \.self) { name in
                            Circle().fill(name == activeModel ? Theme.accent : Theme.border)
                                .frame(width: 5, height: 5)
                                .contentShape(Rectangle())
                                .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { current = name } }
                        }
                    }
                    Button { go(1) } label: {
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                    }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                }
            }
            // One model per page, full width, paged horizontal swipe.
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    ForEach(names, id: \.self) { name in
                        page(name).containerRelativeFrame(.horizontal)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $current)
            .frame(height: 56)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .claudeCard(padding: 11)
    }

    private func page(_ name: String) -> some View {
        let use = local[name] ?? ModelUse()
        let pct = accountPct[name]?.utilization
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(name.capitalized).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent)
                if let pct {
                    Text("\(pct)% limit").font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.ringColor(Double(pct)))
                }
            }
            Text(Format.tokens(use.tokens)).font(.serifNumber(22)).foregroundStyle(Theme.text)
            Text("\(currency.format(use.cost)) est. this week").font(.system(size: 10)).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ExtraUsageCard: View {
    let extra: ExtraUsage
    var body: some View {
        HStack {
            Text("EXTRA USAGE").font(.system(size: 10, weight: .semibold)).tracking(0.7)
                .foregroundStyle(Theme.muted)
            Spacer()
            Text(extra.spent ?? "—").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.accent)
        }
        .claudeCard(padding: 11)
    }
}

// ── Code ───────────────────────────────────────────────────────────────────────

struct CodeView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        let t = state.code.today
        let w = state.code.week
        let c = state.currency
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "Today")
            GroupedRows {
                StatRow(icon: "bolt.fill", name: "Tokens", value: Format.tokens(t.tokens), emphasised: true)
                StatRow(icon: "creditcard", name: "Est. API cost", value: c.format(t.cost), emphasised: true,
                        help: "Estimate at Claude's API list prices — not your subscription bill.")
                StatRow(icon: "pencil.line", name: "Lines written", value: Format.num(t.lines), emphasised: true)
                StatRow(icon: "doc.text", name: "Files edited", value: Format.num(t.files), emphasised: true)
            }
            SectionLabel(text: "This Week").padding(.top, 2)
            GroupedRows {
                StatRow(icon: "bolt.fill", name: "Tokens", value: Format.tokens(w.tokens), emphasised: true)
                StatRow(icon: "creditcard", name: "Est. API cost", value: c.format(w.cost), emphasised: true,
                        help: "Estimate at Claude's API list prices — not your subscription bill.")
                StatRow(icon: "cpu", name: "Top model", value: t.topModel, emphasised: true)
                StatRow(icon: "flame.fill", name: "Streak", value: w.streak == 0 ? "—" : "\(w.streak) day\(w.streak == 1 ? "" : "s")", emphasised: true)
            }
        }
    }
}

// ── Trends ─────────────────────────────────────────────────────────────────────

struct TrendsView: View {
    @EnvironmentObject var state: AppState

    private var data: [TrendPoint] { state.trendsRange30 ? state.code.trends30 : state.code.trends7 }
    private var todayKey: String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    var body: some View {
        let total = data.reduce(0) { $0 + $1.cost }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionLabel(text: state.trendsRange30 ? "30-Day Est. API Cost" : "Weekly Est. API Cost")
                Spacer()
                Picker("", selection: $state.trendsRange30) {
                    Text("7d").tag(false); Text("30d").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.mini)
            }
            HStack {
                Text("Total").font(.system(size: 11)).foregroundStyle(Theme.muted)
                Spacer()
                Text(state.currency.format(total)).font(.serifNumber(15)).foregroundStyle(Theme.accent)
            }
            BarChart(data: data, todayKey: todayKey, currency: state.currency)
                .frame(maxHeight: .infinity)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

struct BarChart: View {
    let data: [TrendPoint]
    let todayKey: String
    let currency: Currency

    var body: some View {
        let maxCost = max(data.map(\.cost).max() ?? 0, 0.0001)
        GeometryReader { geo in
            let barAreaH = geo.size.height - 18
            HStack(alignment: .bottom, spacing: data.count > 10 ? 2 : 5) {
                ForEach(data) { p in
                    VStack(spacing: 5) {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(p.date == todayKey ? Theme.accent : Theme.accentSoft)
                            .frame(height: p.cost > 0 ? max(3, barAreaH * (p.cost / maxCost)) : 2)
                            .help(currency.format(p.cost, decimals: 2))
                        if data.count <= 7 {
                            Text(p.day).font(.system(size: 9))
                                .foregroundStyle(p.date == todayKey ? Theme.accent : Theme.faint)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }
}

// ── Spotlight ──────────────────────────────────────────────────────────────────

struct SpotlightView: View {
    @EnvironmentObject var state: AppState
    @State private var mode = 0

    private var metric: (label: String, value: String) {
        let t = state.code.today
        let fh = state.usage.usage?.fiveHour?.utilization
        let sd = state.usage.usage?.sevenDay?.utilization
        switch mode % 4 {
        case 0: return ("Tokens Today", Format.tokens(t.tokens))
        case 1: return ("Est. API Cost Today", state.currency.format(t.cost))
        case 2: return ("Session Usage", fh.map { "\($0)%" } ?? "—")
        default: return ("Weekly Usage", sd.map { "\($0)%" } ?? "—")
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            Text(metric.label.uppercased())
                .font(.system(size: 11, weight: .bold)).tracking(1.0)
                .foregroundStyle(Theme.muted)
            Text(metric.value)
                .font(.serifNumber(54, weight: .bold))
                .foregroundStyle(Theme.accent)
                .contentTransition(.numericText())
            Text("click to switch metric")
                .font(.system(size: 10)).foregroundStyle(Theme.faint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.easeInOut(duration: 0.18)) { mode += 1 } }
    }
}
