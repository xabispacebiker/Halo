// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import SwiftUI
import Charts

// The Trends pages drawn with Swift Charts: how close to the limits you've been,
// how heavy each model's responses are getting, and how much work each 1% of the
// account's limits covers compared with usual.

// Fixed name and colour per limit, so a limit reads the same on every page.
func limitName(_ key: String) -> String {
    switch key {
    case LimitWork.weekly: return L.t("Weekly limit")
    case LimitWork.session: return L.t("5h session")
    default: return key.capitalized              // a per-model limit: "Fable"
    }
}

func limitColor(_ key: String) -> Color {
    switch key {
    case LimitWork.weekly: return Theme.series[0]
    case LimitWork.session: return Theme.series[2]
    default: return Theme.series[key.utf8.reduce(0) { $0 &+ Int($1) } % 2 == 0 ? 1 : 3]
    }
}

private let weekLabel: DateFormatter = {
    let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("d MMM"); return f
}()

private func decimal(_ v: Double, digits: Int) -> String {
    let f = NumberFormatter()
    f.numberStyle = .decimal; f.minimumFractionDigits = digits; f.maximumFractionDigits = digits
    return f.string(from: NSNumber(value: v)) ?? String(format: "%.\(digits)f", v)
}

// ── Output tokens per response, per model ──────────────────────────────────────
struct ModelOutputPage: View {
    @EnvironmentObject var state: AppState

    private struct Point: Identifiable {
        let week: Int, model: String, value: Double
        var id: String { "\(model)#\(week)" }
    }

    private var weeks: [ModelWeek] { state.code.modelWeeks }

    // The models worth a line: the busiest of the last three weeks (≥5% of their
    // responses), so a model that just arrived isn't drowned out by older ones.
    private var models: [String] {
        var count: [String: Int] = [:]
        for w in weeks.suffix(3) { for (m, u) in w.models { count[m, default: 0] += u.msgs } }
        let total = count.values.reduce(0, +)
        return count.filter { $0.value * 20 >= total && $0.value >= 40 }
            .sorted { $0.value > $1.value }.prefix(3).map(\.key)
    }

    // A week with a handful of responses is noise, not a trend.
    private func perMessage(_ w: ModelWeek, _ m: String) -> Double? {
        guard let u = w.models[m], u.msgs >= 20 else { return nil }
        return Double(u.output) / Double(u.msgs)
    }

    var body: some View {
        let models = self.models
        let points = weeks.indices.flatMap { i in
            models.compactMap { m in perMessage(weeks[i], m).map { Point(week: i, model: m, value: $0) } }
        }
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: L.t("Output per message"))
                .help(L.t("Output tokens (thinking included) per response, by model"))
            if points.isEmpty {
                Text(L.t("Not enough data yet.")).font(.system(size: 11)).foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, 24)
            } else {
                Chart(points) { p in
                    LineMark(x: .value("week", p.week), y: .value("tokens", p.value))
                        .foregroundStyle(by: .value("model", p.model))
                        .symbol(by: .value("model", p.model))
                        .symbolSize(22)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
                .chartForegroundStyleScale(domain: models, range: Array(Theme.series.prefix(models.count)))
                .chartLegend(position: .top, alignment: .leading, spacing: 6)
                .chartXScale(domain: 0...max(1, weeks.count - 1))
                .chartXAxis {
                    // Every other week, counting back from the current one so it's labelled.
                    AxisMarks(values: Array(stride(from: weeks.count - 1, through: 0, by: -2))) { v in
                        AxisValueLabel {
                            if let i = v.as(Int.self), weeks.indices.contains(i) {
                                Text(weekLabel.string(from: weeks[i].start)).font(.system(size: 9))
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                        AxisGridLine().foregroundStyle(Theme.hairline)
                        AxisValueLabel {
                            if let d = v.as(Double.self) { Text(d == 0 ? "0" : Format.tokens(Int(d))).font(.system(size: 9)) }
                        }
                    }
                }
                .frame(maxHeight: .infinity)
                MetricSummary(items: summary(models))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // This week per model, against its average over the earlier weeks.
    private func summary(_ models: [String]) -> [MetricSummary.Item] {
        guard let current = weeks.last else { return [] }
        return models.enumerated().compactMap { i, m in
            guard let now = perMessage(current, m) else { return nil }
            let past = weeks.dropLast().compactMap { perMessage($0, m) }
            let detail: String? = past.isEmpty ? nil
                : L.t("×%@ vs usual", decimal(now / (past.reduce(0, +) / Double(past.count)), digits: 1))
            return .init(color: Theme.series[i], label: m, detail: detail, value: L.t("%@/msg", Format.tokens(Int(now))))
        }
    }
}

// ── Work per 1% of each limit, indexed to the usual level ──────────────────────
struct LimitWorkPage: View {
    @EnvironmentObject var state: AppState

    private struct Bar: Identifiable {
        let week: String, series: String, value: Double
        var id: String { "\(series)#\(week)" }
    }

    // Weekly, then the most used per-model limit, then the 5-hour session.
    private func order(_ rows: [LimitWork.Indexed]) -> [String] {
        let all = Set(rows.flatMap { $0.index.keys })
        let latest = rows.last?.week.modelPcts ?? [:]
        let model = all.subtracting([LimitWork.weekly, LimitWork.session])
            .sorted { (latest[$0] ?? 0, $1) > (latest[$1] ?? 0, $0) }.first
        return [LimitWork.weekly, model, LimitWork.session].compactMap { $0 }.filter(all.contains)
    }

    var body: some View {
        let rows = LimitWork.indexed(state.limitWorkWeeks())
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionLabel(text: L.t("Work per 1% of limit"))
                Spacer()
                Text(L.t("100 = your average")).font(.system(size: 9)).foregroundStyle(Theme.muted)
            }
            .help(L.t("Local spend per 1% of each limit, compared with the average of your completed weeks"))
            if let rows {
                let keys = order(rows)
                let bars = rows.flatMap { r in
                    keys.compactMap { k in
                        r.index[k].map { Bar(week: weekLabel.string(from: r.week.start), series: limitName(k), value: $0) }
                    }
                }
                Chart {
                    ForEach(bars) { b in
                        BarMark(x: .value("week", b.week), y: .value("index", b.value), width: .ratio(0.8))
                            .foregroundStyle(by: .value("limit", b.series))
                            .position(by: .value("limit", b.series))
                            .cornerRadius(3)
                    }
                    RuleMark(y: .value("usual", 100))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .foregroundStyle(Theme.muted)
                }
                .chartForegroundStyleScale(domain: keys.map(limitName), range: keys.map(limitColor))
                .chartLegend(position: .top, alignment: .leading, spacing: 6)
                .chartXAxis { AxisMarks { _ in AxisValueLabel().font(.system(size: 9)) } }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine().foregroundStyle(Theme.hairline)
                        AxisValueLabel().font(.system(size: 9))
                    }
                }
                .frame(maxHeight: .infinity)
                if let current = rows.last(where: { $0.week.isCurrent }) {
                    MetricSummary(items: keys.compactMap { k in
                        guard let v = current.index[k] else { return nil }
                        let delta = Int((v - 100).rounded())
                        let detail: String? = delta == 0 ? nil
                            : delta < 0 ? L.t("yields %d%% less", -delta) : L.t("yields %d%% more", delta)
                        return .init(color: limitColor(k), label: limitName(k), detail: detail, value: "\(Int(v.rounded()))")
                    })
                }
            } else {
                Text(L.t("Needs one complete week of history.")).font(.system(size: 11)).foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, 24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// ── How close to each limit you've been, over the selected range ───────────────
struct LimitUsagePage: View {
    @EnvironmentObject var state: AppState

    private struct Point: Identifiable {
        let t: Date, series: String, pct: Int
        var id: String { "\(series)#\(Int(t.timeIntervalSince1970))" }
    }

    // A month of half-hourly samples is far more than the chart can show, and
    // every mark costs — keep ~180 per series, ends included.
    private func thin(_ s: [LimitSample]) -> [LimitSample] {
        let step = max(1, s.count / 180)
        guard step > 1 else { return s }
        return s.enumerated().filter { $0.offset % step == 0 || $0.offset == s.count - 1 }.map(\.element)
    }

    var body: some View {
        let days = state.trendsRange30 ? 30.0 : 7.0
        let samples = thin(state.limits.state.samples.filter { $0.t > Date().addingTimeInterval(-days * 24 * 3600) })
        // The weekly limit, plus the per-model limits currently in play.
        let keys = [LimitWork.weekly] + (samples.last?.models ?? [:]).sorted { $0.value > $1.value }.prefix(2).map(\.key)
        let points = samples.flatMap { s in
            keys.compactMap { k -> Point? in
                (k == LimitWork.weekly ? s.weekly : s.models[k]).map { Point(t: s.t, series: limitName(k), pct: $0) }
            }
        }
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: L.t("Limit usage"))
                .help(L.t("How much of each limit was used, as Halo saw it"))
            if points.count < 4 {
                Text(L.t("Not enough data yet.")).font(.system(size: 11)).foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, 24)
            } else {
                Chart(points) { p in
                    LineMark(x: .value("when", p.t), y: .value("%", p.pct))
                        .foregroundStyle(by: .value("limit", p.series))
                        .lineStyle(StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                }
                .chartForegroundStyleScale(domain: keys.map(limitName), range: keys.map(limitColor))
                .chartLegend(position: .top, alignment: .leading, spacing: 6)
                .chartYScale(domain: 0...100)
                .chartYAxis {
                    AxisMarks(position: .leading, values: [0, 50, 100]) { v in
                        AxisGridLine().foregroundStyle(Theme.hairline)
                        AxisValueLabel {
                            if let i = v.as(Int.self) { Text("\(i)%").font(.system(size: 9)) }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { v in
                        AxisValueLabel {
                            if let d = v.as(Date.self) { Text(weekLabel.string(from: d)).font(.system(size: 9)) }
                        }
                    }
                }
                .frame(maxHeight: .infinity)
                MetricSummary(items: keys.compactMap { k in
                    let series = samples.compactMap { k == LimitWork.weekly ? $0.weekly : $0.models[k] }
                    guard let now = series.last, let peak = series.max() else { return nil }
                    return .init(color: limitColor(k), label: limitName(k),
                                 detail: L.t("peak %d%%", peak), value: "\(now)%")
                })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
