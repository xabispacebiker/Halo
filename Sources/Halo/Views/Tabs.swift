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
        // Wait for BOTH the account usage and the first local stats scan before
        // revealing any card, then show them all at once. Otherwise the 5h/7d
        // cards appear first and "weekly by model" shoves them upward when its
        // (slower) local data finally lands — a visible jump on every launch.
        if let u = state.usage.usage, state.statsLoaded {
            VStack(spacing: 10) {
                if let fh = u.fiveHour { UsageCard(title: "Session · 5-Hour", bucket: fh) }
                if let sd = u.sevenDay { UsageCard(title: "Weekly · 7-Day", bucket: sd) }
                if !state.code.weekByModel.isEmpty {
                    WeeklyByModelCard(accountPct: u.weeklyByModel, local: state.code.weekByModel, currency: state.currency)
                }
                if let ex = u.extra { ExtraUsageCard(extra: ex) }
            }
        } else if !state.usage.hasSession && !state.usage.checking {
            ConnectCard(mode: .signedOut) { state.usage.openLogin() }
        } else {
            ConnectCard(mode: state.usage.checking ? .checking : .loading)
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

// A horizontally paged carousel that ANIMATES LIVE as you drag: the strip
// follows the cursor and springs to the nearest page on release. A click-drag
// with no live feedback felt unresponsive, and ScrollView paging doesn't react
// to mouse drags inside an NSPopover — so we move an HStack by hand.
struct SwipeCarousel<Page: View>: View {
    let title: String
    let names: [String]
    var height: CGFloat = 56
    @ViewBuilder let page: (String) -> Page

    @State private var index = 0
    @State private var dragX: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 10, weight: .semibold)).tracking(0.7)
                    .foregroundStyle(Theme.muted)
                Spacer()
                if names.count > 1 {
                    HStack(spacing: 5) {
                        ForEach(names.indices, id: \.self) { i in
                            Circle().fill(i == index ? Theme.accent : Theme.border)
                                .frame(width: 6, height: 6)
                                .contentShape(Rectangle())
                                .onTapGesture { withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) { index = i } }
                        }
                    }
                }
            }
            GeometryReader { geo in
                let w = geo.size.width
                HStack(spacing: 0) {
                    ForEach(names, id: \.self) { name in
                        page(name)
                            .frame(width: w, height: height, alignment: .leading)
                            .contentShape(Rectangle())   // whole page is draggable, not just the text
                    }
                }
                .offset(x: -CGFloat(index) * w + dragX)
                .gesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { v in
                            var dx = v.translation.width
                            // Rubber-band past the first / last page so it still "gives".
                            if (index == 0 && dx > 0) || (index == names.count - 1 && dx < 0) { dx *= 0.35 }
                            dragX = dx
                        }
                        .onEnded { v in
                            let threshold = w * 0.18
                            var ni = index
                            if v.translation.width < -threshold { ni = min(names.count - 1, index + 1) }
                            else if v.translation.width > threshold { ni = max(0, index - 1) }
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) { index = ni; dragX = 0 }
                        }
                )
            }
            .frame(height: height)
            .clipped()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: names) { _, new in if index >= new.count { index = max(0, new.count - 1) } }
    }
}

struct WeeklyByModelCard: View {
    let accountPct: [String: UsageBucket]   // account weekly % per model (opus/sonnet…)
    let local: [String: ModelUse]           // local tokens/cost per model this week
    let currency: Currency

    // All models you've used this week, busiest first.
    private var names: [String] {
        local.filter { $0.value.tokens > 0 }
             .sorted { $0.value.tokens > $1.value.tokens }
             .map(\.key)
    }

    var body: some View {
        SwipeCarousel(title: "WEEKLY BY MODEL", names: names) { name in
            let use = local[name] ?? ModelUse()
            let pct = accountPct[name]?.utilization
            VStack(alignment: .leading, spacing: 3) {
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
        .claudeCard(padding: 11)
    }
}

// Swipeable "top projects this week" card — one project per page, same paging
// pattern as WeeklyByModelCard. Used in Spotlight.
// Top projects at a glance: ranked rows, each backed by a proportional bar
// (width ∝ that project's share of the week). All visible at once — no swipe.
struct TopProjectsList: View {
    let projects: [(key: String, value: ModelUse)]   // sorted desc, top N
    let totalTokens: Int                              // whole week, for share %
    let currency: Currency

    var body: some View {
        let maxTok = max(projects.first?.value.tokens ?? 1, 1)
        VStack(alignment: .leading, spacing: 5) {
            Text("TOP PROJECTS · THIS WEEK").font(.system(size: 10, weight: .semibold)).tracking(0.7)
                .foregroundStyle(Theme.muted)
            VStack(spacing: 3) {
                ForEach(Array(projects.enumerated()), id: \.element.key) { pair in
                    row(rank: pair.offset + 1, key: pair.element.key, use: pair.element.value, maxTok: maxTok)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .claudeCard(padding: 11)
    }

    private func row(rank: Int, key: String, use: ModelUse, maxTok: Int) -> some View {
        let share = totalTokens > 0 ? Int((Double(use.tokens) / Double(totalTokens) * 100).rounded()) : 0
        let frac = max(0.05, CGFloat(use.tokens) / CGFloat(maxTok))
        return ZStack(alignment: .leading) {
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Theme.accentSoft)
                    .frame(width: geo.size.width * frac)
            }
            HStack(spacing: 8) {
                Text("#\(rank)").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Theme.muted)
                    .frame(width: 22, alignment: .leading)
                Text(prettyProjectName(key)).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.text)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                Text("\(share)%").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.muted)
                    .frame(width: 32, alignment: .trailing)
                Text(Format.tokens(use.tokens)).font(.system(size: 12.5, weight: .semibold, design: .serif))
                    .foregroundStyle(Theme.accent).frame(width: 52, alignment: .trailing)
            }
            .padding(.horizontal, 9)
        }
        .frame(height: 24)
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
        VStack(spacing: 11) {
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

            // Top projects at a glance — ranked rows with a proportional bar.
            let tops = topProjectsThisWeek(state)
            if !tops.isEmpty {
                TopProjectsList(projects: tops, totalTokens: state.code.week.tokens, currency: state.currency)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
