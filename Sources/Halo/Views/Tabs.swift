// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import SwiftUI


// Top projects by tokens from a per-project map (busiest first, capped).
func topProjects(_ byProject: [String: ModelUse], limit: Int = 5) -> [(key: String, value: ModelUse)] {
    Array(byProject
        .filter { $0.value.tokens > 0 }
        .sorted { $0.value.tokens > $1.value.tokens }
        .prefix(limit))
}

// Top projects this week (Spotlight list — always the week, no range selector).
@MainActor func topProjectsThisWeek(_ state: AppState, limit: Int = 5) -> [(key: String, value: ModelUse)] {
    topProjects(state.code.weekByProject, limit: limit)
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
                if let fh = u.fiveHour {
                    UsageCard(title: L.t("Session · 5-Hour"), bucket: fh, window: Pace.session)
                } else if u.weeklyShares.isEmpty {
                    // The card is gone because the account sends five_hour: null —
                    // say so, or its absence reads as a bug in Halo.
                    Text(L.t("Your account no longer reports a 5-hour limit."))
                        .font(.system(size: 10.5)).foregroundStyle(Theme.faint)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let sd = u.sevenDay {
                    UsageCard(title: L.t("Weekly · 7-Day"), bucket: sd, window: Pace.weekly, currency: state.currency)
                }
                if !u.weeklyShares.isEmpty { WeeklySharesCard(shares: u.weeklyShares) }
                if !state.code.weekByModel.isEmpty || !u.weeklyByModel.isEmpty {
                    WeeklyByModelCard(accountPct: u.weeklyByModel, local: state.code.weekByModel,
                                      currency: state.currency, weeklyReset: u.sevenDay?.resetsAt)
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
    var window: TimeInterval? = nil   // the limit's window length → enables the run-out projection
    var currency: Currency? = nil     // to show the account's own money figures

    // When the limit hits 100% at the average pace since it last reset — only
    // if that's before the reset (see Pace).
    private var runOut: Date? {
        guard let window, let pct = bucket.utilization, let reset = Pace.date(bucket.resetsAt) else { return nil }
        return Pace.runOut(pct: pct, resetsAt: reset, window: window)
    }

    // Where that same pace lands by the reset, when it doesn't hit the limit first.
    private var pace: Int? {
        guard let window, let pct = bucket.utilization, let reset = Pace.date(bucket.resetsAt) else { return nil }
        return Pace.projected(pct: pct, resetsAt: reset, window: window)
    }

    var body: some View {
        let pct = Double(bucket.utilization ?? 0)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .semibold)).tracking(0.7)
                    .foregroundStyle(Theme.muted)
                Spacer(minLength: 4)
                // The account's own figures when it bills this window in money —
                // the real thing, not Halo's estimate from API list prices.
                if let used = bucket.usedUSD, let currency {
                    Text(bucket.limitUSD.map { L.t("%@ of %@", currency.format(used), currency.format($0)) }
                         ?? currency.format(used))
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.muted)
                        .lineLimit(1).minimumScaleFactor(0.85)
                }
            }
            HStack(spacing: 14) {
                ProgressRing(pct: pct, size: 84, tint: Theme.paceColor(pct: Int(pct), projected: pace))
                VStack(spacing: 7) {
                    usageStat(L.t("Used"), "\(Int(pct))%")
                    usageStat(L.t("Remaining"), "\(Int(100 - pct))%")
                    // Countdowns read "3d 5h"; a click flips them to the actual moment
                    // ("jue 20:00") for a few seconds.
                    if let reset = Pace.date(bucket.resetsAt) {
                        TapToReveal { shown in
                            usageStat(shown ? L.t("Resets") : L.t("Resets in"),
                                      shown ? Pace.label(reset) : Pace.countdown(to: reset))
                        }
                    } else {
                        usageStat(L.t("Resets in"), Format.countdown(bucket.resetsAt))
                    }
                    // Right under "Resets in", same format, so the two compare at a
                    // glance. A 4th row still fits beside the 84 pt ring: no growth.
                    // Going well, the same row says where this pace lands instead.
                    if let runOut {
                        TapToReveal { shown in
                            usageStat(shown ? L.t("Would run out") : L.t("Would run out in"),
                                      shown ? Pace.label(runOut) : Pace.countdown(to: runOut), color: Theme.ringHigh)
                        }
                        .help(L.t("At the average pace since the last reset"))
                    } else if let pace {
                        usageStat(L.t("Would end with"), "\(pace)%", color: Theme.paceColor(pct: Int(pct), projected: pace))
                            .help(L.t("At the average pace since the last reset"))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .claudeCard()
    }

    private func usageStat(_ label: String, _ value: String, color: Color = Theme.accent) -> some View {
        HStack {
            Text(label).font(.system(size: 11)).foregroundStyle(Theme.muted)
            Spacer()
            Text(value).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(color)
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
    @State private var selected: String? = nil   // page identity survives re-sorting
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
                                .onTapGesture { withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) { index = i; selected = names[i] } }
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
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) { index = ni; selected = names[ni]; dragX = 0 }
                        }
                )
            }
            .frame(height: height)
            .clipped()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: names) { _, new in
            // Follow the page the user was on by name (the list re-sorts by usage).
            if let sel = selected, let i = new.firstIndex(of: sel) { index = i }
            else if index >= new.count { index = max(0, new.count - 1) }
        }
    }
}

struct WeeklyByModelCard: View {
    let accountPct: [String: UsageBucket]   // account weekly % per model (opus/sonnet…)
    let local: [String: ModelUse]           // local tokens/cost per model this week
    let currency: Currency
    var weeklyReset: String? = nil          // shared weekly window, for model limits without their own reset

    private func runOut(_ name: String) -> Date? {
        guard let b = accountPct[name], let pct = b.utilization,
              let reset = Pace.date(b.resetsAt) ?? Pace.date(weeklyReset) else { return nil }
        return Pace.runOut(pct: pct, resetsAt: reset, window: Pace.weekly)
    }

    // Where this model's limit ends up at the reset, when it isn't heading for it.
    private func projected(_ name: String) -> Int? {
        guard let b = accountPct[name], let pct = b.utilization,
              let reset = Pace.date(b.resetsAt) ?? Pace.date(weeklyReset) else { return nil }
        return Pace.projected(pct: pct, resetsAt: reset, window: Pace.weekly)
    }

    // Models to show, MOST CONSTRAINED FIRST: whatever the account reports a
    // weekly-limit % for leads (highest % first) — that's the ceiling you'll
    // actually hit, so it shouldn't be hidden behind the busiest model. Then
    // the rest by tokens used this week. Includes models you haven't touched
    // in Claude Code (e.g. used only on claude.ai).
    private var names: [String] {
        let candidates = Set(local.filter { $0.value.tokens > 0 }.keys)
            .union(accountPct.filter { $0.value.utilization != nil }.keys)
        return candidates.sorted { a, b in
            let pa = accountPct[a]?.utilization, pb = accountPct[b]?.utilization
            if let pa, let pb, pa != pb { return pa > pb }       // both capped → tighter first
            if (pa == nil) != (pb == nil) { return pa != nil }   // capped before uncapped
            let ta = local[a]?.tokens ?? 0, tb = local[b]?.tokens ?? 0
            if ta != tb { return ta > tb }
            return a < b                                         // deterministic tiebreak
        }
    }

    var body: some View {
        let names = self.names
        if names.isEmpty { EmptyView() } else { card(names) }
    }

    private func card(_ names: [String]) -> some View {
        SwipeCarousel(title: L.t("WEEKLY BY MODEL"), names: names) { name in
            let use = local[name] ?? ModelUse()
            let pct = accountPct[name]?.utilization
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(name.capitalized).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent)
                    if use.tokens > 0, let pct {
                        Text(L.t("%d%% limit", pct)).font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Theme.paceColor(pct: pct, projected: projected(name)))
                    }
                    Spacer(minLength: 6)
                    if let out = runOut(name) {
                        RunOutBadge(date: out)
                    } else if let p = projected(name) {
                        Text(L.t("Would end with") + " \(p)%")
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.paceColor(pct: pct ?? 0, projected: p))
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .help(L.t("At the average pace since the last reset"))
                    }
                }
                if use.tokens > 0 {
                    Text(Format.tokens(use.tokens)).font(.serifNumber(22)).foregroundStyle(Theme.text)
                    Text(L.t("%@ est. this week", currency.format(use.cost))).font(.system(size: 10)).foregroundStyle(Theme.muted)
                } else if let pct {
                    // Account-only (no local Code tokens): lead with the weekly %.
                    Text("\(pct)%").font(.serifNumber(22)).foregroundStyle(Theme.paceColor(pct: pct, projected: projected(name)))
                    Text(L.t("of weekly limit")).font(.system(size: 10)).foregroundStyle(Theme.muted)
                } else {
                    Text("—").font(.serifNumber(22)).foregroundStyle(Theme.faint)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .claudeCard(padding: 11)
    }
}

// Swipeable "top projects this week" card — one project per page, same paging
// pattern as WeeklyByModelCard. Used in Spotlight.
// ── Speed ───────────────────────────────────────────────────────────────────────

// Response time by hour of day: when Claude tends to answer fast vs slow.
// Bars coloured green (fast) → red (slow) relative to the user's own range.
struct SpeedView: View {
    @EnvironmentObject var state: AppState

    private var hours: [HourLatency] {
        (state.trendsRange30 ? state.code.responseByHour30 : state.code.responseByHour7).filter { $0.count > 0 }
    }
    private var nowHour: Int { Calendar.current.component(.hour, from: Date()) }

    var body: some View {
        let hs = hours
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionLabel(text: L.t("Response time · by hour"))
                Spacer()
                let total = hs.reduce(0) { $0 + $1.count }
                if total > 0 {
                    Text(L.t("%d samples", total)).font(.system(size: 9, weight: .medium)).foregroundStyle(Theme.faint)
                }
            }
            if hs.isEmpty {
                Text(L.t("No response-time data yet.")).font(.system(size: 11)).foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, 24)
            } else {
                chart(hs)
                summary(hs)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func chart(_ hs: [HourLatency]) -> some View {
        let byHour = Dictionary(uniqueKeysWithValues: hs.map { ($0.hour, $0.median) })
        let medians = hs.map(\.median)
        let lo = medians.min() ?? 0, hi = max(medians.max() ?? 1, 0.001)
        return VStack(spacing: 4) {
            GeometryReader { geo in
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(0..<24, id: \.self) { h in
                        let m = byHour[h]
                        let pct = (hi > lo) ? ((m ?? lo) - lo) / (hi - lo) * 100 : 0
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(m != nil ? Theme.ringColor(pct) : Theme.ringTrack)
                            .frame(height: m != nil ? max(3, geo.size.height * CGFloat(m! / hi)) : 2)
                            .frame(maxWidth: .infinity)
                            .overlay(alignment: .top) {
                                if h == nowHour {
                                    Circle().fill(Theme.text).frame(width: 4, height: 4).offset(y: -6)
                                }
                            }
                            .help(m != nil ? "\(h)h · \(Format.duration(m!))" : "\(h)h · —")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 2) {
                ForEach(0..<24, id: \.self) { h in
                    Text(h % 6 == 0 ? "\(h)" : "")
                        .font(.system(size: 8, weight: h == nowHour ? .bold : .regular))
                        .foregroundStyle(h == nowHour ? Theme.accent : Theme.faint)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func summary(_ hs: [HourLatency]) -> some View {
        // Prefer hours with enough samples to be trustworthy.
        let pool = hs.filter { $0.count >= 3 }.isEmpty ? hs : hs.filter { $0.count >= 3 }
        var items: [MetricSummary.Item] = []
        if let f = pool.min(by: { $0.median < $1.median }) {
            items.append(.init(color: Theme.ringLow, label: L.t("Fastest"),
                               detail: String(format: "%02dh", f.hour), value: Format.duration(f.median)))
        }
        if let s = pool.max(by: { $0.median < $1.median }) {
            items.append(.init(color: Theme.ringHigh, label: L.t("Slowest"),
                               detail: String(format: "%02dh", s.hour), value: Format.duration(s.median)))
        }
        if let n = hs.first(where: { $0.hour == nowHour }) {
            items.append(.init(color: Theme.accent, label: L.t("Now"),
                               detail: String(format: "%02dh", n.hour), value: Format.duration(n.median)))
        }
        return MetricSummary(items: items)
    }
}

// Top projects at a glance: ranked rows, each backed by a proportional bar
// (width ∝ that project's share of the week). All visible at once — no swipe.
struct TopProjectsList: View {
    let projects: [(key: String, value: ModelUse)]   // sorted desc, top N
    let totalTokens: Int                              // whole week, for share %
    let currency: Currency

    var body: some View {
        let maxTok = max(projects.first?.value.tokens ?? 1, 1)
        VStack(alignment: .leading, spacing: 5) {
            Text(L.t("TOP PROJECTS · THIS WEEK")).font(.system(size: 10, weight: .semibold)).tracking(0.7)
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
    @EnvironmentObject var state: AppState
    var body: some View {
        let c = state.currency
        HStack(spacing: 6) {
            Text(L.t("EXTRA USAGE")).font(.system(size: 10, weight: .semibold)).tracking(0.7)
                .foregroundStyle(Theme.muted)
            Spacer()
            // Spent is real money: show it even when it's 0.
            Text(c.format(extra.spentUSD, dashIfZero: false))
                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.accent)
            if let lim = extra.limitUSD, lim > 0 {
                Text("/ " + c.format(lim, decimals: 0, dashIfZero: false))
                    .font(.system(size: 10)).foregroundStyle(Theme.muted)
            }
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
        let weekTop = state.code.weekByModel.max { $0.value.tokens < $1.value.tokens }?.key
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: L.t("Today"))
            if t.tokens > 0 {
                GroupedRows {
                    StatRow(icon: "bolt.fill", name: L.t("Tokens"), value: Format.tokens(t.tokens), emphasised: true)
                    StatRow(icon: "creditcard", name: L.t("Est. API cost"), value: c.format(t.cost), emphasised: true,
                            help: L.t("Estimate at Claude's API list prices — not your subscription bill."))
                    StatRow(icon: "pencil.line", name: L.t("Lines written"), value: Format.count(t.lines, active: t.tokens > 0), emphasised: true)
                    StatRow(icon: "doc.text", name: L.t("Files edited"), value: Format.count(t.files, active: t.tokens > 0), emphasised: true)
                }
            } else {
                emptyState(L.t("No activity yet today"))
            }
            SectionLabel(text: L.t("This Week")).padding(.top, 2)
            if w.tokens > 0 {
                GroupedRows {
                    StatRow(icon: "bolt.fill", name: L.t("Tokens"), value: Format.tokens(w.tokens), emphasised: true)
                    StatRow(icon: "creditcard", name: L.t("Est. API cost"), value: c.format(w.cost), emphasised: true,
                            help: L.t("Estimate at Claude's API list prices — not your subscription bill."))
                    StatRow(icon: "cpu", name: L.t("Top model"), value: weekTop?.capitalized ?? "—", emphasised: true)
                    StatRow(icon: "flame.fill", name: L.t("Streak"), value: w.streak == 0 ? "—" : L.days(w.streak), emphasised: true)
                }
            } else {
                // Natural week resets at the start of the week; show a clear note
                // (with the still-alive streak) instead of a column of dashes.
                emptyState(L.t("No activity yet this week"),
                           note: w.streak > 0 ? L.t("%@ streak", L.days(w.streak)) : nil)
            }
        }
    }

    private func emptyState(_ text: String, note: String? = nil) -> some View {
        VStack(spacing: 5) {
            Image(systemName: "moon.zzz").font(.system(size: 17, weight: .light)).foregroundStyle(Theme.faint)
            Text(text).font(.system(size: 12)).foregroundStyle(Theme.muted)
            if let note {
                Text(note).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accent)
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 20)
        .claudeCard()
    }
}

// ── Trends ─────────────────────────────────────────────────────────────────────

struct TrendsView: View {
    @EnvironmentObject var state: AppState

    private var data: [TrendPoint] { state.trendsRange30 ? state.code.trends30 : state.code.trends7 }
    private var todayKey: String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: Date())
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    @State private var page = 0
    @State private var dragX: CGFloat = 0
    private let pageCount = 7   // cost · tokens · limits · projects · speed · output per message · work per 1%
    private let dailyPages = 5  // the first five follow 7d/30d; the last two are weekly

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 7d/30d range for the daily charts on the left (dimmed on the weekly pages,
            // which it doesn't affect), page dots on the right. Swipe or tap a dot.
            HStack {
                Picker("", selection: $state.trendsRange30) {
                    Text("7d").tag(false); Text("30d").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.mini)
                .disabled(page >= dailyPages).opacity(page >= dailyPages ? 0.35 : 1)
                Spacer()
                HStack(spacing: 5) {
                    ForEach(0..<pageCount, id: \.self) { i in
                        Circle().fill(i == page ? Theme.accent : Theme.border)
                            .frame(width: 6, height: 6)
                            .contentShape(Rectangle())
                            .onTapGesture { withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) { page = i } }
                    }
                }
            }
            GeometryReader { geo in
                let w = geo.size.width
                HStack(spacing: 0) {
                    costPage.frame(width: w)
                    tokensPage.frame(width: w)
                    LimitUsagePage().frame(width: w)
                    projectChart.frame(width: w)
                    SpeedView().frame(width: w)
                    ModelOutputPage().frame(width: w)
                    LimitWorkPage().frame(width: w)
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .offset(x: -CGFloat(page) * w + dragX)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { v in
                            var dx = v.translation.width
                            if (page == 0 && dx > 0) || (page == pageCount - 1 && dx < 0) { dx *= 0.35 }
                            dragX = dx
                        }
                        .onEnded { v in
                            let threshold = w * 0.18
                            var ni = page
                            if v.translation.width < -threshold { ni = min(pageCount - 1, page + 1) }
                            else if v.translation.width > threshold { ni = max(0, page - 1) }
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) { page = ni; dragX = 0 }
                        }
                )
            }
            .clipped()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // Page 1 — daily cost chart with the moving-average trend line.
    private var costPage: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                SectionLabel(text: state.trendsRange30 ? L.t("30-Day Est. API Cost") : L.t("Weekly Est. API Cost"))
                Spacer()
                legend(L.t("3-day trend"))
            }
            BarChart(data: data, todayKey: todayKey, currency: state.currency)
                .frame(maxHeight: .infinity)
            costSummary
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var costSummary: some View {
        let total = data.reduce(0) { $0 + $1.cost }
        let avgDay = data.isEmpty ? 0 : total / Double(data.count)
        let peak = data.max { $0.cost < $1.cost }
        var items: [MetricSummary.Item] = [
            .init(color: Theme.accent, label: L.t("Total"), value: state.currency.format(total)),
            .init(color: Theme.accent, label: L.t("Daily average"), value: state.currency.format(avgDay)),
        ]
        if let p = peak, p.cost > 0 {
            items.append(.init(color: Theme.ringHigh, label: L.t("Peak day"), detail: p.day, value: state.currency.format(p.cost)))
        }
        return MetricSummary(items: items)
    }

    // Page 2 — the same daily bars in tokens: what the cost is made of.
    private var tokensPage: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: L.t("Tokens · by day"))
            BarChart(data: data, todayKey: todayKey, currency: state.currency, tokens: true)
                .frame(maxHeight: .infinity)
            tokensSummary
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var tokensSummary: some View {
        let total = data.reduce(0) { $0 + $1.tokens }
        let peak = data.max { $0.tokens < $1.tokens }
        var items: [MetricSummary.Item] = [
            .init(color: Theme.accent, label: L.t("Total"), value: Format.tokens(total)),
            .init(color: Theme.accent, label: L.t("Daily average"),
                  value: Format.tokens(data.isEmpty ? 0 : total / data.count)),
        ]
        if let p = peak, p.tokens > 0 {
            items.append(.init(color: Theme.ringHigh, label: L.t("Peak day"), detail: p.day, value: Format.tokens(p.tokens)))
        }
        return MetricSummary(items: items)
    }

    // Small inline legend: a coloured line swatch + dot, then a label.
    private func legend(_ text: String) -> some View { TrendLegend(text: text) }

    // Vertical bars per project (matches the cost chart), with a cumulative-share
    // (Pareto) line climbing #1 → onward: how much of the week the top projects
    // add up to. The header shows the top-N total share.
    private var projectChart: some View {
        let byProject = state.trendsRange30 ? state.code.monthByProject : state.code.weekByProject
        let items = topProjects(byProject)
        let maxTok = max(items.map { $0.value.tokens }.max() ?? 1, 1)
        let periodTotal = max(byProject.values.reduce(0) { $0 + $1.tokens }, 1)
        let pareto: [Double] = {
            var acc = 0, out: [Double] = []
            for it in items { acc += it.value.tokens; out.append(Double(acc) / Double(periodTotal)) }
            return out
        }()
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                SectionLabel(text: L.t("By project"))
                legend(L.t("cumulative %"))
                Spacer()
                if let last = pareto.last, last > 0 {
                    Text(L.t("top %d = %d%%", items.count, Int((last * 100).rounded())))
                        .font(.system(size: 9, weight: .medium)).foregroundStyle(Theme.muted)
                }
            }.padding(.top, 4)
            if items.isEmpty {
                Text(L.t("No project activity yet.")).font(.system(size: 11)).foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                GeometryReader { geo in
                    ZStack(alignment: .topLeading) {
                        HStack(alignment: .bottom, spacing: 6) {
                            ForEach(Array(items.enumerated()), id: \.element.key) { pair in
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(pair.offset == 0 ? Theme.accent : Theme.accentSoft)
                                    .frame(height: max(3, geo.size.height * CGFloat(pair.element.value.tokens) / CGFloat(maxTok)))
                                    .frame(maxWidth: .infinity)
                                    .help("\(prettyProjectName(pair.element.key)) · \(Format.tokens(pair.element.value.tokens))")
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        BarLineOverlay(values: pareto, spacing: 6)
                    }
                }
                HStack(spacing: 6) {
                    ForEach(Array(items.enumerated()), id: \.element.key) { pair in
                        Text(prettyProjectName(pair.element.key))
                            .font(.system(size: 8.5)).foregroundStyle(pair.offset == 0 ? Theme.accent : Theme.faint)
                            .lineLimit(1).truncationMode(.tail)
                            .frame(maxWidth: .infinity)
                    }
                }
                projectSummary(byProject: byProject, top: items.first, periodTotal: periodTotal)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func projectSummary(byProject: [String: ModelUse], top: (key: String, value: ModelUse)?, periodTotal: Int) -> some View {
        let totalTokens = byProject.values.reduce(0) { $0 + $1.tokens }
        let totalCost = byProject.values.reduce(0.0) { $0 + $1.cost }
        var rows: [MetricSummary.Item] = []
        if let top {
            let share = Int((Double(top.value.tokens) / Double(periodTotal) * 100).rounded())
            rows.append(.init(color: Theme.accent, label: L.t("Top project"),
                              detail: prettyProjectName(top.key), value: "\(share)%"))
        }
        rows.append(.init(color: Theme.accent, label: L.t("Total"), value: Format.tokens(totalTokens)))
        rows.append(.init(color: Theme.muted, label: L.t("Est. API cost"), value: state.currency.format(totalCost)))
        return MetricSummary(items: rows)
    }
}

// A polyline over a row of equal-width bars: one normalized value (0…1 of the
// chart height) per bar, joined at the bar centres, a dot per point. Used for
// the cost moving-average trend and the project cumulative-share (Pareto) curve.
struct BarLineOverlay: View {
    let values: [Double]
    let spacing: CGFloat
    var color: Color = Theme.trendLine

    var body: some View {
        GeometryReader { geo in
            let n = values.count
            let w = geo.size.width, h = geo.size.height
            let barW = n > 0 ? (w - spacing * CGFloat(n - 1)) / CGFloat(n) : w
            let pts = values.indices.map { i in
                CGPoint(x: CGFloat(i) * (barW + spacing) + barW / 2,
                        y: h * (1 - CGFloat(min(max(values[i], 0), 1))))
            }
            ZStack {
                Path { p in
                    for (i, pt) in pts.enumerated() {
                        if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                    }
                }
                .stroke(color.opacity(0.85), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                ForEach(pts.indices, id: \.self) { i in
                    Circle().fill(color).frame(width: 3.5, height: 3.5).position(pts[i])
                }
            }
        }
    }
}

struct BarChart: View {
    let data: [TrendPoint]
    let todayKey: String
    let currency: Currency
    var tokens = false                          // plot raw tokens instead of estimated cost

    private func value(_ p: TrendPoint) -> Double { tokens ? Double(p.tokens) : p.cost }
    private func tick(_ v: Double, decimals: Int) -> String {
        tokens ? Format.tokens(Int(v)) : currency.formatShown(v, decimals: decimals)
    }

    var body: some View {
        let values = data.map(value)
        let rawMax = values.max() ?? 0
        let hasData = values.contains(where: { $0 > 0 })
        let showLabels = data.count <= 7
        let barSpacing: CGFloat = data.count > 10 ? 2 : 5
        // "Nice" value axis in the DISPLAY currency: round ticks (1·2·5 × 10ⁿ) and
        // a ceiling ≥ the peak, so labels read as 2 € / 4 € / 6 € instead of the
        // raw peak and its half. Bars + trend line scale to this ceiling.
        let rate = tokens ? 1 : max(currency.rate, 0.000001)
        let shownMax = rawMax * rate
        let step = Self.niceStep(shownMax, maxTicks: 4)               // display units
        let ceilShown = max(step, (shownMax / step).rounded(.up) * step)
        let ceilUSD = ceilShown / rate                               // back to USD for heights
        let ticks = stride(from: step, through: ceilShown + step * 0.001, by: step).map { $0 }
        let axisDec: Int = {            // decimals the step actually needs
            var d = 0, s = step
            while s < 0.999, d < 4 { s *= 10; d += 1 }
            return d
        }()
        // Centered 3-point moving average → a smooth trend line over the bars.
        let trend: [Double] = values.indices.map { i in
            let lo = max(0, i - 1), hi = min(values.count - 1, i + 1)
            let win = Array(values[lo...hi])
            return win.reduce(0, +) / Double(win.count)
        }
        VStack(spacing: 5) {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    // Value scale (behind the bars): faint gridlines at each round
                    // tick so bar heights read as amounts, not just shapes.
                    if hasData {
                        ForEach(ticks, id: \.self) { t in
                            Rectangle().fill(Theme.hairline)
                                .frame(height: 1).frame(maxWidth: .infinity)
                                .offset(y: geo.size.height * (1 - CGFloat(t / ceilShown)))
                        }
                    }
                    HStack(alignment: .bottom, spacing: barSpacing) {
                        ForEach(data) { p in
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(p.date == todayKey ? Theme.accent : Theme.accentSoft)
                                .frame(height: value(p) > 0 ? max(3, geo.size.height * CGFloat(value(p) / ceilUSD)) : 2)
                                .frame(maxWidth: .infinity)
                                .help("\(p.date) · \(tokens ? Format.tokens(p.tokens) : currency.format(p.cost, decimals: 2))")
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)

                    // Moving-average trend line: varies across the period, so you
                    // see direction (ramping up / cooling off), not just a level.
                    if hasData {
                        BarLineOverlay(values: trend.map { $0 / ceilUSD }, spacing: barSpacing)
                    }
                    // Tick labels (in front, so they stay legible over the bars).
                    if hasData {
                        ForEach(ticks, id: \.self) { t in
                            Text(tick(t, decimals: axisDec))
                                .font(.system(size: 8, weight: .medium))
                                .foregroundStyle(Theme.muted)
                                .padding(.horizontal, 2)
                                .background(Theme.bg.opacity(0.7))
                                .offset(x: 1, y: geo.size.height * (1 - CGFloat(t / ceilShown)) + 1.5)
                        }
                    }
                }
            }
            if showLabels {
                HStack(spacing: 5) {
                    ForEach(data) { p in
                        Text(p.day).font(.system(size: 9))
                            .foregroundStyle(p.date == todayKey ? Theme.accent : Theme.faint)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    // A round step from the 1·2·5 × 10ⁿ family so ~maxTicks gridlines span `range`.
    // Loop-based magnitude (no pow/log10) → no extra imports.
    private static func niceStep(_ range: Double, maxTicks: Int) -> Double {
        guard range > 0, maxTicks > 0 else { return 1 }
        let raw = range / Double(maxTicks)
        var mag = 1.0
        while mag * 10 <= raw { mag *= 10 }
        while mag > raw { mag /= 10 }
        let norm = raw / mag                                    // 1 ..< 10
        let niceNorm: Double = norm <= 1 ? 1 : (norm <= 2 ? 2 : (norm <= 5 ? 5 : 10))
        return niceNorm * mag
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
            Metric(label: L.t("Tokens today"), value: Format.tokens(t.tokens),       icon: "bolt.fill"),
            Metric(label: L.t("Cost today"),   value: state.currency.format(t.cost), icon: "creditcard"),
            Metric(label: L.t("Session 5h"),   value: fh.map { "\($0)%" } ?? "—",    icon: "clock"),
            Metric(label: L.t("Weekly"),       value: sd.map { "\($0)%" } ?? "—",    icon: "calendar"),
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

// Where the week went, from the account's own split (seven_day_breakdown):
// Claude Code / Chats / Cowork / …, biggest first, as shares of the usage.
struct WeeklySharesCard: View {
    let shares: [UsageShare]

    var body: some View {
        let top = shares.filter { $0.percent > 0 }.prefix(4)
        VStack(alignment: .leading, spacing: 7) {
            Text(L.t("WHERE THE WEEK WENT").uppercased())
                .font(.system(size: 10, weight: .semibold)).tracking(0.7)
                .foregroundStyle(Theme.muted)
            ForEach(Array(top.enumerated()), id: \.element.id) { i, s in
                HStack(spacing: 8) {
                    Text(s.name).font(.system(size: 11.5)).foregroundStyle(Theme.text)
                        .lineLimit(1).frame(width: 86, alignment: .leading)
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(i == 0 ? Theme.accent : Theme.accentSoft)
                            .frame(width: max(3, geo.size.width * CGFloat(s.percent) / 100))
                    }
                    .frame(height: 8)
                    Text("\(s.percent)%").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(i == 0 ? Theme.accent : Theme.muted)
                        .frame(width: 34, alignment: .trailing)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .claudeCard()
    }
}
