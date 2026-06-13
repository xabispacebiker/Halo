import SwiftUI

// Folder names under ~/.claude/projects encode the cwd ("/" → "-"); show a
// readable tail (drop the "Users/<user>" prefix, keep the last segments).
func prettyProjectName(_ raw: String) -> String {
    var parts = raw.split(separator: "-").map(String.init).filter { !$0.isEmpty }
    if parts.first == "Users" { parts.removeFirst(); if !parts.isEmpty { parts.removeFirst() } }
    return parts.isEmpty ? raw : parts.suffix(3).joined(separator: "-")
}

// Top projects by tokens this week (shared by Trends chart + Spotlight list).
@MainActor func topProjectsThisWeek(_ state: AppState, limit: Int = 5) -> [(key: String, value: ModelUse)] {
    Array(state.code.weekByProject
        .filter { $0.value.tokens > 0 }
        .sorted { $0.value.tokens > $1.value.tokens }
        .prefix(limit))
}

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
                    HStack(spacing: 5) {
                        ForEach(names, id: \.self) { name in
                            Circle().fill(name == activeModel ? Theme.accent : Theme.border)
                                .frame(width: 6, height: 6)
                                .contentShape(Rectangle())
                                .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { current = name } }
                        }
                    }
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
            // Drag the card sideways to change model (trackpad scroll inside a
            // menu-bar popover is unreliable; a click-drag is dependable).
            .highPriorityGesture(
                DragGesture(minimumDistance: 12).onEnded { v in
                    if v.translation.width <= -24 { go(1) }
                    else if v.translation.width >= 24 { go(-1) }
                }
            )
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

// Swipeable "top projects this week" card — one project per page, same paging
// pattern as WeeklyByModelCard. Used in Spotlight.
struct WeeklyByProjectCard: View {
    let projects: [(key: String, value: ModelUse)]   // sorted desc, top N
    let totalTokens: Int                              // whole week, for share %
    let currency: Currency
    @State private var current: String?

    private var names: [String] { projects.map(\.key) }
    private var activeName: String? { current ?? names.first }

    private func go(_ delta: Int) {
        guard let cur = activeName, let i = names.firstIndex(of: cur) else { current = names.first; return }
        let j = max(0, min(names.count - 1, i + delta))
        withAnimation(.easeInOut(duration: 0.2)) { current = names[j] }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("TOP PROJECTS · THIS WEEK").font(.system(size: 10, weight: .semibold)).tracking(0.7)
                    .foregroundStyle(Theme.muted)
                Spacer()
                if names.count > 1 {
                    HStack(spacing: 5) {
                        ForEach(names, id: \.self) { name in
                            Circle().fill(name == activeName ? Theme.accent : Theme.border)
                                .frame(width: 6, height: 6)
                                .contentShape(Rectangle())
                                .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { current = name } }
                        }
                    }
                }
            }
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
            .highPriorityGesture(
                DragGesture(minimumDistance: 12).onEnded { v in
                    if v.translation.width <= -24 { go(1) }
                    else if v.translation.width >= 24 { go(-1) }
                }
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .claudeCard(padding: 11)
    }

    private func page(_ key: String) -> some View {
        let use = projects.first { $0.key == key }?.value ?? ModelUse()
        let rank = (names.firstIndex(of: key) ?? 0) + 1
        let share = totalTokens > 0 ? Int((Double(use.tokens) / Double(totalTokens) * 100).rounded()) : 0
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("#\(rank)").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Theme.card2).clipShape(Capsule())
                Text(prettyProjectName(key)).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.accent).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text("\(share)%").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent)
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
                .frame(height: 118)
            projectChart
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // Horizontal bars: share of this week's tokens per project.
    private var projectChart: some View {
        let items = topProjectsThisWeek(state)
        let maxTok = max(items.first?.value.tokens ?? 1, 1)
        return VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "By project · this week").padding(.top, 4)
            if items.isEmpty {
                Text("No project activity yet.").font(.system(size: 11)).foregroundStyle(Theme.faint)
            } else {
                ForEach(items, id: \.key) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(prettyProjectName(item.key)).font(.system(size: 10.5)).foregroundStyle(Theme.muted)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 6)
                            Text(Format.tokens(item.value.tokens))
                                .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.accent)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Theme.ringTrack).frame(height: 6)
                                Capsule().fill(Theme.accent)
                                    .frame(width: max(4, geo.size.width * CGFloat(item.value.tokens) / CGFloat(maxTok)), height: 6)
                            }
                        }.frame(height: 6)
                    }
                }
            }
        }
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
    @State private var featured = 0

    private struct Metric { let label: String; let value: String; let icon: String }

    private var metrics: [Metric] {
        let t = state.code.today
        let fh = state.usage.usage?.fiveHour?.utilization
        let sd = state.usage.usage?.sevenDay?.utilization
        return [
            Metric(label: "Tokens today",  value: Format.tokens(t.tokens),        icon: "bolt.fill"),
            Metric(label: "Cost today",    value: state.currency.format(t.cost),  icon: "creditcard"),
            Metric(label: "Session 5h",    value: fh.map { "\($0)%" } ?? "—",     icon: "clock"),
            Metric(label: "Weekly",        value: sd.map { "\($0)%" } ?? "—",     icon: "calendar"),
        ]
    }
    private var hero: Metric { metrics[featured % metrics.count] }

    var body: some View {
        VStack(spacing: 13) {
            // Featured metric, large. Tap cycles to the next one.
            VStack(spacing: 5) {
                Text(hero.label.uppercased())
                    .font(.system(size: 11, weight: .bold)).tracking(1.0).foregroundStyle(Theme.muted)
                Text(hero.value)
                    .font(.serifNumber(46, weight: .bold)).foregroundStyle(Theme.accent)
                    .contentTransition(.numericText())
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeInOut(duration: 0.18)) { featured += 1 } }

            // All metrics; tap one to feature it. The featured one is highlighted.
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(metrics.indices, id: \.self) { i in
                    let m = metrics[i]
                    let active = i == featured % metrics.count
                    Button { withAnimation(.easeInOut(duration: 0.18)) { featured = i } } label: {
                        HStack(spacing: 8) {
                            Image(systemName: m.icon).font(.system(size: 12)).foregroundStyle(Theme.accent).frame(width: 16)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(m.label).font(.system(size: 10)).foregroundStyle(Theme.muted)
                                Text(m.value).font(.system(size: 14, weight: .semibold, design: .serif)).foregroundStyle(Theme.text)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(active ? Theme.accentSoft : Theme.card2)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(active ? Theme.accent.opacity(0.5) : .clear, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }

            // Top projects — same data as the Trends chart, shown as a swipeable
            // card matching the "weekly by model" style in Usage.
            let tops = topProjectsThisWeek(state)
            if !tops.isEmpty {
                WeeklyByProjectCard(projects: tops, totalTokens: state.code.week.tokens, currency: state.currency)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
