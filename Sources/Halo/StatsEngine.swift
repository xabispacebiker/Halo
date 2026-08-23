// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import Foundation

// ── Public models ──────────────────────────────────────────────────────────────

struct TodayStats: Equatable {
    var tokens = 0
    var cost = 0.0
    var lines = 0
    var files = 0
    var topModel = "—"
}

struct WeekStats: Equatable {
    var tokens = 0
    var cost = 0.0
    var streak = 0
}

struct TrendPoint: Identifiable, Equatable {
    var id: String { date }
    let day: String   // "Mon" (≤7d) or "14" (30d)
    let date: String  // yyyy-MM-dd (local)
    let tokens: Int
    let cost: Double
}

struct ModelUse: Equatable {
    var tokens = 0
    var cost = 0.0
}

// Median response time (seconds) for a given hour of day, over the window.
struct HourLatency: Equatable {
    let hour: Int      // 0…23, local time
    let median: Double // seconds
    let count: Int     // samples that hour
}

struct CodeStats: Equatable {
    var today = TodayStats()
    var week = WeekStats()
    var trends7: [TrendPoint] = []
    var trends30: [TrendPoint] = []
    // Per-model breakdown (keys: "opus"/"sonnet"/"haiku"/"fable"/…) for rules.
    var fiveHourByModel: [String: ModelUse] = [:] // rolling last 5h ≈ "session"
    var todayByModel: [String: ModelUse] = [:]
    var weekByModel: [String: ModelUse] = [:]
    var weekByProject: [String: ModelUse] = [:]   // tokens/cost per project this week
    var monthByProject: [String: ModelUse] = [:]  // …and over the last 30 days (Trends 30d)
    var responseByHour7: [HourLatency] = []       // median response time per hour (last 7 days)
    var responseByHour30: [HourLatency] = []      // …and last 30 days (Speed chart, 7d/30d toggle)
    var lastUpdated = Date()
    var hasData = false
}

// ── Pricing (USD per million tokens) ───────────────────────────────────────────

enum Pricing {
    static let table: [(String, input: Double, output: Double)] = [
        ("claude-fable-5",    10.00, 50.00),
        ("claude-mythos-5",   10.00, 50.00),
        ("claude-opus-5",      5.00, 25.00),
        ("claude-opus-4-8",    5.00, 25.00),
        ("claude-opus-4-7",    5.00, 25.00),
        ("claude-opus-4-6",    5.00, 25.00),
        ("claude-opus-4-5",    5.00, 25.00),
        ("claude-opus-4",      5.00, 25.00),
        ("claude-sonnet-5",    3.00, 15.00),
        ("claude-sonnet-4-6",  3.00, 15.00),
        ("claude-sonnet-4-5",  3.00, 15.00),
        ("claude-sonnet-4",    3.00, 15.00),
        ("claude-haiku-4-5",   1.00,  5.00),
        ("claude-haiku-4",     1.00,  5.00),
    ]

    static func price(_ model: String) -> (input: Double, output: Double) {
        for row in table where model.hasPrefix(row.0) { return (row.input, row.output) }
        // Unknown id (a model newer than this table): price by family rather than
        // silently billing a flagship at Sonnet rates.
        if model.contains("fable") || model.contains("mythos") { return (10.00, 50.00) }
        if model.contains("opus")  { return (5.00, 25.00) }
        if model.contains("haiku") { return (1.00,  5.00) }
        return (3.00, 15.00)
    }

    static func cost(model: String, usage: Usage) -> Double {
        let p = price(model)
        // Cache writes: 1.25x input for the 5-minute TTL, 2x for the 1-hour TTL
        // (Claude Code uses 1h almost exclusively). Cache reads: 0.1x.
        return (Double(usage.input) * p.input
              + Double(usage.cacheWrite5m) * p.input * 1.25
              + Double(usage.cacheWrite1h) * p.input * 2.0
              + Double(usage.output) * p.output
              + Double(usage.cacheRead) * p.input * 0.1) / 1_000_000
    }

    static func shortName(_ model: String) -> String {
        if model.contains("fable")  { return "fable" }
        if model.contains("mythos") { return "mythos" }
        if model.contains("opus")   { return "opus" }
        if model.contains("sonnet") { return "sonnet" }
        if model.contains("haiku")  { return "haiku" }
        return model.split(separator: "-").last.map(String.init) ?? model
    }
}

struct Usage {
    var input = 0, cacheWrite5m = 0, cacheWrite1h = 0, cacheRead = 0, output = 0
    var cacheWrite: Int { cacheWrite5m + cacheWrite1h }
    var total: Int { input + cacheWrite + cacheRead + output }
}

// ── Engine ─────────────────────────────────────────────────────────────────────

// Accessed only from AppState's serial stats queue, so the mutable cache is
// safe despite the @unchecked annotation.
final class StatsEngine: @unchecked Sendable {
    private struct Event {
        let ts: Date
        let dayKey: String
        let model: String
        let tokens: Int
        let cost: Double
        let lines: Int
        let files: [String]
        let dedupKey: String?
        let project: String   // the ~/.claude/projects/<folder> this came from
    }

    private struct FileEntry {
        let size: Int
        let mtime: TimeInterval
        let events: [Event]
        let samples: [LatencySample]
    }

    // One user→assistant gap: a proxy for response time, bucketed by local hour.
    struct LatencySample { let ts: Date; let hour: Int; let seconds: Double }

    private let root: URL
    private var cache: [String: FileEntry] = [:]
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)        // local time zone by default
        c.firstWeekday = Calendar.current.firstWeekday  // Mon in ES/EU, Sun in US…
        return c
    }()

    init(root: URL? = nil) {
        self.root = root ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects")
    }

    private func dayKey(_ date: Date) -> String {
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    // MARK: File walking + per-file cache

    private func jsonlFiles() -> [URL] {
        guard let en = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]) else { return [] }
        var out: [URL] = []
        for case let url as URL in en where url.pathExtension == "jsonl" { out.append(url) }
        return out
    }

    private func collect() -> (events: [Event], samples: [LatencySample]) {
        let files = jsonlFiles()
        let alive = Set(files.map(\.path))
        var events: [Event] = []
        var samples: [LatencySample] = []
        for url in files {
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? Int) ?? 0
            let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            if let e = cache[url.path], e.size == size, e.mtime == mtime {
                events.append(contentsOf: e.events)
                samples.append(contentsOf: e.samples)
            } else {
                let parsed = parseFile(url)
                cache[url.path] = FileEntry(size: size, mtime: mtime, events: parsed.events, samples: parsed.samples)
                events.append(contentsOf: parsed.events)
                samples.append(contentsOf: parsed.samples)
            }
        }
        for key in cache.keys where !alive.contains(key) { cache.removeValue(forKey: key) }
        return (events, samples)
    }

    // One assistant JSONL line, before merging. Claude Code writes a message as
    // one line PER CONTENT BLOCK (text, tool_use, …), all sharing message.id +
    // requestId: the usage repeats on every chunk (output_tokens may be partial
    // on early ones), while the Write/Edit blocks are spread across them. So
    // "keep the first line" would drop most edits — we merge instead.
    private struct Partial {
        var ts: Date
        var model: String
        var usage: Usage
        var lines: Int
        var files: [String]
        mutating func merge(_ o: Partial) {
            usage.input        = max(usage.input,        o.usage.input)
            usage.cacheWrite5m = max(usage.cacheWrite5m, o.usage.cacheWrite5m)
            usage.cacheWrite1h = max(usage.cacheWrite1h, o.usage.cacheWrite1h)
            usage.cacheRead    = max(usage.cacheRead,    o.usage.cacheRead)
            usage.output       = max(usage.output,       o.usage.output)
            lines += o.lines
            for f in o.files where !files.contains(f) { files.append(f) }
        }
    }

    // The project is the first path component under ~/.claude/projects. Not the
    // parent folder: subagent transcripts live at <project>/<session>/subagents/…
    // (and …/subagents/workflows/<wf>/…), which would otherwise all be credited
    // to a "subagents" project.
    private func projectName(for url: URL) -> String {
        let comps = url.standardizedFileURL.pathComponents
        let n = root.standardizedFileURL.pathComponents.count
        if comps.count > n, Array(comps.prefix(n)) == root.standardizedFileURL.pathComponents {
            return comps[n]
        }
        return url.deletingLastPathComponent().lastPathComponent
    }

    private func parseFile(_ url: URL) -> (events: [Event], samples: [LatencySample]) {
        guard let data = try? Data(contentsOf: url) else { return ([], []) }
        let project = projectName(for: url)
        var partials: [(key: String?, p: Partial)] = []
        var indexByKey: [String: Int] = [:]
        var samples: [LatencySample] = []
        var lastUserTs: Date? = nil   // for the user→assistant response-time gap
        // Split on newlines without making one huge String first.
        var start = data.startIndex
        let nl: UInt8 = 0x0a
        while start < data.endIndex {
            let end = data[start...].firstIndex(of: nl) ?? data.endIndex
            if end > start,
               let obj = try? JSONSerialization.jsonObject(with: data[start..<end]) as? [String: Any],
               let type = obj["type"] as? String,
               let ts = (obj["timestamp"] as? String).flatMap(parseDate) {
                if type == "user" {
                    lastUserTs = ts
                } else if type == "assistant" {
                    let (key, part) = parseAssistant(obj, ts: ts)
                    if let key, let i = indexByKey[key] {
                        partials[i].p.merge(part)
                    } else {
                        if let key { indexByKey[key] = partials.count }
                        partials.append((key, part))
                        // Response time: the gap to the FIRST chunk of the reply.
                        if let u = lastUserTs {
                            let gap = ts.timeIntervalSince(u)
                            // Drop non-positive and very long gaps (paused sessions).
                            if gap > 0, gap < 600 {
                                samples.append(LatencySample(ts: ts, hour: cal.component(.hour, from: ts), seconds: gap))
                            }
                            lastUserTs = nil
                        }
                    }
                }
            }
            start = end < data.endIndex ? data.index(after: end) : data.endIndex
        }
        let events = partials.map { entry -> Event in
            let p = entry.p
            return Event(ts: p.ts, dayKey: dayKey(p.ts), model: p.model,
                         tokens: p.usage.total, cost: Pricing.cost(model: p.model, usage: p.usage),
                         lines: p.lines, files: p.files, dedupKey: entry.key, project: project)
        }
        return (events, samples)
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoFormatterNoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    // Localized short weekday names (index 0 = Sunday, to match .weekday - 1).
    private static let shortWeekdays: [String] = {
        let f = DateFormatter(); f.locale = .current
        return f.shortWeekdaySymbols ?? ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    }()

    private static func median(_ xs: [Double]) -> Double {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted()
        let m = s.count / 2
        return s.count % 2 == 0 ? (s[m - 1] + s[m]) / 2 : s[m]
    }

    private func parseDate(_ s: String) -> Date? {
        Self.isoFormatter.date(from: s) ?? Self.isoFormatterNoFrac.date(from: s)
    }

    private func parseAssistant(_ obj: [String: Any], ts: Date) -> (key: String?, partial: Partial) {
        let message = obj["message"] as? [String: Any] ?? [:]
        let model = message["model"] as? String ?? ""
        let u = message["usage"] as? [String: Any] ?? [:]
        var usage = Usage()
        usage.input     = (u["input_tokens"] as? Int) ?? 0
        usage.cacheRead = (u["cache_read_input_tokens"] as? Int) ?? 0
        usage.output    = (u["output_tokens"] as? Int) ?? 0
        // Cache writes by TTL (they bill differently). Older logs only carry the
        // total; treat that as the 5-minute tier.
        let cacheTotal = (u["cache_creation_input_tokens"] as? Int) ?? 0
        if let cc = u["cache_creation"] as? [String: Any] {
            usage.cacheWrite1h = (cc["ephemeral_1h_input_tokens"] as? Int) ?? 0
            usage.cacheWrite5m = (cc["ephemeral_5m_input_tokens"] as? Int) ?? 0
            // Breakdown missing/short of the total → bill the remainder as 5m.
            usage.cacheWrite5m += max(0, cacheTotal - usage.cacheWrite1h - usage.cacheWrite5m)
        } else {
            usage.cacheWrite5m = cacheTotal
        }

        var lines = 0
        var files: [String] = []
        if let content = message["content"] as? [[String: Any]] {
            for block in content where (block["type"] as? String) == "tool_use" {
                let name = block["name"] as? String ?? ""
                guard name == "Write" || name == "Edit",
                      let input = block["input"] as? [String: Any] else { continue }
                if let fp = input["file_path"] as? String { files.append(fp) }
                if name == "Write", let c = input["content"] as? String {
                    lines += c.split(separator: "\n", omittingEmptySubsequences: false).count
                }
                if name == "Edit", let ns = input["new_string"] as? String {
                    lines += ns.split(separator: "\n", omittingEmptySubsequences: false).count
                }
            }
        }

        var dedup: String? = nil
        if let mid = message["id"] as? String, let rid = obj["requestId"] as? String {
            dedup = mid + ":" + rid
        }

        return (dedup, Partial(ts: ts, model: model, usage: usage, lines: lines, files: files))
    }

    // MARK: Aggregation

    func refresh(now: Date = Date()) -> CodeStats {
        let (events, latency) = collect()

        let todayStart = cal.startOfDay(for: now)
        // Week starts on the locale's first weekday (Mon in ES/EU, Sun in US…).
        let dow = cal.component(.weekday, from: todayStart)
        let back = (dow - cal.firstWeekday + 7) % 7
        let weekStart = cal.date(byAdding: .day, value: -back, to: todayStart)!
        let dayWindow: TimeInterval = 30 * 24 * 3600

        var today = TodayStats()
        var todayFiles = Set<String>()
        var modelTokens: [String: Int] = [:]
        var week = WeekStats()
        var activeDays = Set<String>()
        let fiveHourStart = now.addingTimeInterval(-5 * 3600)
        var byDay: [String: (tokens: Int, cost: Double)] = [:]
        var fiveHourByModel: [String: ModelUse] = [:]
        var todayByModel: [String: ModelUse] = [:]
        var weekByModel: [String: ModelUse] = [:]
        var weekByProject: [String: ModelUse] = [:]
        var monthByProject: [String: ModelUse] = [:]
        var seen = Set<String>()

        for ev in events {
            if let k = ev.dedupKey {
                if seen.contains(k) { continue }
                seen.insert(k)
            }
            let shortModel = Pricing.shortName(ev.model)
            if ev.ts >= fiveHourStart {
                fiveHourByModel[shortModel, default: ModelUse()].tokens += ev.tokens
                fiveHourByModel[shortModel, default: ModelUse()].cost += ev.cost
            }
            if ev.ts >= weekStart {
                week.tokens += ev.tokens
                week.cost += ev.cost
                weekByModel[shortModel, default: ModelUse()].tokens += ev.tokens
                weekByModel[shortModel, default: ModelUse()].cost += ev.cost
                weekByProject[ev.project, default: ModelUse()].tokens += ev.tokens
                weekByProject[ev.project, default: ModelUse()].cost += ev.cost
            }
            activeDays.insert(ev.dayKey)   // all history: the streak isn't capped at 30 days
            if now.timeIntervalSince(ev.ts) <= dayWindow {
                var d = byDay[ev.dayKey] ?? (0, 0)
                d.tokens += ev.tokens; d.cost += ev.cost
                byDay[ev.dayKey] = d
                monthByProject[ev.project, default: ModelUse()].tokens += ev.tokens
                monthByProject[ev.project, default: ModelUse()].cost += ev.cost
            }
            if ev.ts >= todayStart {
                today.tokens += ev.tokens
                today.cost += ev.cost
                today.lines += ev.lines
                for f in ev.files { todayFiles.insert(f) }
                modelTokens[ev.model, default: 0] += ev.tokens
                todayByModel[shortModel, default: ModelUse()].tokens += ev.tokens
                todayByModel[shortModel, default: ModelUse()].cost += ev.cost
            }
        }
        today.files = todayFiles.count
        if let top = modelTokens.max(by: { $0.value < $1.value }) {
            today.topModel = Pricing.shortName(top.key)
        }

        // Streak: consecutive local days with activity, counting back from today.
        // Today is still in progress, so a day with no activity YET shouldn't
        // break the streak — skip to yesterday and count from there. The streak
        // only breaks after a full idle day, not the moment midnight ticks over.
        var streak = 0
        var cursor = todayStart
        if !activeDays.contains(dayKey(cursor)) {
            cursor = cal.date(byAdding: .day, value: -1, to: cursor)!
        }
        while activeDays.contains(dayKey(cursor)) {
            streak += 1
            cursor = cal.date(byAdding: .day, value: -1, to: cursor)!
        }
        week.streak = streak

        func trendSlice(_ days: Int) -> [TrendPoint] {
            (0..<days).reversed().map { i in
                let d = cal.date(byAdding: .day, value: -i, to: todayStart)!
                let key = dayKey(d)
                let bucket = byDay[key] ?? (0, 0)
                let label = days <= 7 ? Self.shortWeekdays[cal.component(.weekday, from: d) - 1]
                                      : String(cal.component(.day, from: d))
                return TrendPoint(day: label, date: key, tokens: bucket.tokens,
                                  cost: (bucket.cost * 10000).rounded() / 10000)
            }
        }

        today.cost = (today.cost * 10000).rounded() / 10000
        week.cost = (week.cost * 10000).rounded() / 10000

        // Round per-model costs for display/threshold stability.
        let round4: ([String: ModelUse]) -> [String: ModelUse] = { dict in
            dict.mapValues { ModelUse(tokens: $0.tokens, cost: ($0.cost * 10000).rounded() / 10000) }
        }

        // Response time (user→assistant gap) by local hour, median, per window.
        func responseByHour(days: Int) -> [HourLatency] {
            let cutoff = now.addingTimeInterval(-Double(days) * 24 * 3600)
            var byHour: [Int: [Double]] = [:]
            for s in latency where s.ts >= cutoff { byHour[s.hour, default: []].append(s.seconds) }
            return byHour
                .map { HourLatency(hour: $0.key, median: Self.median($0.value), count: $0.value.count) }
                .sorted { $0.hour < $1.hour }
        }

        return CodeStats(today: today, week: week,
                         trends7: trendSlice(7), trends30: trendSlice(30),
                         fiveHourByModel: round4(fiveHourByModel),
                         todayByModel: round4(todayByModel), weekByModel: round4(weekByModel),
                         weekByProject: round4(weekByProject),
                         monthByProject: round4(monthByProject),
                         responseByHour7: responseByHour(days: 7), responseByHour30: responseByHour(days: 30),
                         lastUpdated: now, hasData: !events.isEmpty)
    }
}
