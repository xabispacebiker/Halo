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
    var lastUpdated = Date()
    var hasData = false
}

// ── Pricing (USD per million tokens) ───────────────────────────────────────────

enum Pricing {
    static let table: [(String, input: Double, output: Double)] = [
        ("claude-fable-5",    10.00, 50.00),
        ("claude-opus-4-8",    5.00, 25.00),
        ("claude-opus-4-7",    5.00, 25.00),
        ("claude-opus-4-6",    5.00, 25.00),
        ("claude-opus-4-5",    5.00, 25.00),
        ("claude-opus-4",      5.00, 25.00),
        ("claude-sonnet-4-6",  3.00, 15.00),
        ("claude-sonnet-4-5",  3.00, 15.00),
        ("claude-sonnet-4",    3.00, 15.00),
        ("claude-haiku-4-5",   1.00,  5.00),
        ("claude-haiku-4",     1.00,  5.00),
    ]

    static func price(_ model: String) -> (input: Double, output: Double) {
        for row in table where model.hasPrefix(row.0) { return (row.input, row.output) }
        return (3.00, 15.00) // sensible default (Sonnet)
    }

    static func cost(model: String, usage: Usage) -> Double {
        let p = price(model)
        // Cache writes bill at 1.25x input, cache reads at 0.1x.
        return (Double(usage.input) * p.input
              + Double(usage.cacheWrite) * p.input * 1.25
              + Double(usage.output) * p.output
              + Double(usage.cacheRead) * p.input * 0.1) / 1_000_000
    }

    static func shortName(_ model: String) -> String {
        if model.contains("fable")  { return "fable" }
        if model.contains("opus")   { return "opus" }
        if model.contains("sonnet") { return "sonnet" }
        if model.contains("haiku")  { return "haiku" }
        return model.split(separator: "-").last.map(String.init) ?? model
    }
}

struct Usage {
    var input = 0, cacheWrite = 0, cacheRead = 0, output = 0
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
    }

    private let root: URL
    private var cache: [String: FileEntry] = [:]
    private var cal = Calendar(identifier: .gregorian) // local time zone by default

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

    private func collectEvents() -> [Event] {
        let files = jsonlFiles()
        let alive = Set(files.map(\.path))
        var events: [Event] = []
        for url in files {
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? Int) ?? 0
            let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            if let e = cache[url.path], e.size == size, e.mtime == mtime {
                events.append(contentsOf: e.events)
            } else {
                let parsed = parseFile(url)
                cache[url.path] = FileEntry(size: size, mtime: mtime, events: parsed)
                events.append(contentsOf: parsed)
            }
        }
        for key in cache.keys where !alive.contains(key) { cache.removeValue(forKey: key) }
        return events
    }

    private func parseFile(_ url: URL) -> [Event] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let project = url.deletingLastPathComponent().lastPathComponent
        var events: [Event] = []
        // Split on newlines without making one huge String first.
        var start = data.startIndex
        let nl: UInt8 = 0x0a
        while start < data.endIndex {
            let end = data[start...].firstIndex(of: nl) ?? data.endIndex
            if end > start, let ev = parseLine(data[start..<end], project: project) { events.append(ev) }
            start = end < data.endIndex ? data.index(after: end) : data.endIndex
        }
        return events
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

    private func parseDate(_ s: String) -> Date? {
        Self.isoFormatter.date(from: s) ?? Self.isoFormatterNoFrac.date(from: s)
    }

    private func parseLine(_ slice: Data, project: String) -> Event? {
        guard let obj = try? JSONSerialization.jsonObject(with: slice) as? [String: Any],
              (obj["type"] as? String) == "assistant",
              let tsStr = obj["timestamp"] as? String,
              let ts = parseDate(tsStr) else { return nil }

        let message = obj["message"] as? [String: Any] ?? [:]
        let model = message["model"] as? String ?? ""
        let u = message["usage"] as? [String: Any] ?? [:]
        var usage = Usage()
        usage.input      = (u["input_tokens"] as? Int) ?? 0
        usage.cacheWrite = (u["cache_creation_input_tokens"] as? Int) ?? 0
        usage.cacheRead  = (u["cache_read_input_tokens"] as? Int) ?? 0
        usage.output     = (u["output_tokens"] as? Int) ?? 0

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

        return Event(ts: ts, dayKey: dayKey(ts), model: model,
                     tokens: usage.total, cost: Pricing.cost(model: model, usage: usage),
                     lines: lines, files: files, dedupKey: dedup, project: project)
    }

    // MARK: Aggregation

    func refresh(now: Date = Date()) -> CodeStats {
        let events = collectEvents()

        let todayStart = cal.startOfDay(for: now)
        let dow = cal.component(.weekday, from: todayStart) // 1=Sun
        let backToMon = dow == 1 ? 6 : dow - 2
        let weekStart = cal.date(byAdding: .day, value: -backToMon, to: todayStart)!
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
            if now.timeIntervalSince(ev.ts) <= dayWindow {
                activeDays.insert(ev.dayKey)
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

        return CodeStats(today: today, week: week,
                         trends7: trendSlice(7), trends30: trendSlice(30),
                         fiveHourByModel: round4(fiveHourByModel),
                         todayByModel: round4(todayByModel), weekByModel: round4(weekByModel),
                         weekByProject: round4(weekByProject),
                         monthByProject: round4(monthByProject),
                         lastUpdated: now, hasData: !events.isEmpty)
    }
}
