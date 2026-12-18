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

// Local usage per model over one weekly window — Trends' "output per message".
struct ModelWeekUse: Equatable {
    var msgs = 0
    var output = 0      // output tokens (thinking included)
}

struct ModelWeek: Equatable {
    var start: Date
    var models: [String: ModelWeekUse] = [:]   // by display name: "Opus 5", "Fable 5.1"
}

// Local spend over one window of the account's limits, also per model family so it
// lines up with the per-model limits ("fable") — Trends' "work per 1% of limit".
struct WindowCost: Equatable {
    var cost = 0.0
    var familyCost: [String: Double] = [:]
}

// A transcript active in the last 30 minutes — the Usage tab's "active sessions",
// to catch long sessions that re-read a huge context on every reply.
struct ActiveSession: Equatable, Identifiable {
    let id: String          // transcript path
    let project: String     // as in the by-project stats (see prettyProjectName)
    let model: String       // display name, "Fable 5"
    let modelID: String
    let context: Int        // tokens the latest reply read back
    var cost: Double        // USD over the last 5 h, its subagents included
    let lastActive: Date
    let prompt: String?     // opening words of the latest typed prompt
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
    var modelWeeks: [ModelWeek] = []              // last `trendWeeks` weekly windows, oldest first
    var weekCosts: [Date: WindowCost] = [:]       // local spend in each weekly limit window asked for, by start
    var sessionCosts: [Date: Double] = [:]        // …and in each 5-hour one
    var activeSessions: [ActiveSession] = []      // costliest first
    var activeSubagents = 0                       // subagent transcripts writing right now
    var subagentCostHour = 0.0                    // …and what they spent in the last hour (USD)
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

    // "claude-opus-4-8" → "Opus 4.8", "claude-sonnet-5" → "Sonnet 5", "claude-haiku-4-5-20251001" → "Haiku 4.5".
    static func displayName(_ model: String) -> String {
        let parts = model.split(separator: "-").map(String.init)
        guard let fi = parts.firstIndex(where: { ["fable", "mythos", "opus", "sonnet", "haiku"].contains($0) }) else {
            return model
        }
        let family = parts[fi].capitalized
        let nums = parts[(fi + 1)...].prefix { $0.count <= 2 && Int($0) != nil }   // skip date suffixes
        return nums.isEmpty ? family : family + " " + nums.joined(separator: ".")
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
        var usage: Usage
        var tokens: Int
        var cost: Double
        var lines: Int
        var files: [String]
        let dedupKey: String?
        var project: String   // the edits' project root (ProjectResolver), else the launch folder

        init(_ p: Partial, key: String?, project: String, dayKey: String) {
            ts = p.ts; self.dayKey = dayKey; model = p.model
            usage = p.usage; tokens = p.usage.total; cost = Pricing.cost(model: p.model, usage: p.usage)
            lines = p.lines; files = p.files; dedupKey = key; self.project = project
        }

        // A later chunk of the same message (see Partial).
        mutating func absorb(_ p: Partial) {
            var merged = Partial(ts: ts, model: model, usage: usage, lines: lines, files: files)
            merged.merge(p)
            usage = merged.usage; tokens = merged.usage.total
            cost = Pricing.cost(model: model, usage: merged.usage)
            lines = merged.lines; files = merged.files
        }
    }

    // Per-file cache. JSONL transcripts are append-only, so a changed file is
    // parsed from the last byte offset, not from scratch (the live session file
    // can be >100 MB and changes every few seconds). Events older than the
    // 30-day window are folded into `activeDays` (all the streak needs), which
    // keeps memory flat: a month-old 80 MB transcript costs a few day keys.
    private struct FileEntry {
        var size: Int
        var mtime: TimeInterval
        var events: [Event]
        var samples: [LatencySample]
        var activeDays: Set<String>
        var offset: Int            // bytes consumed (only whole lines)
        var lastUserTs: Date?      // parser state carried across appends
        var lastKey: String?       // dedup key of events.last, to absorb late chunks
        var project: String?       // project of the latest edit so far (nil: no edit yet)
        var lastPrompt: String?    // opening words of the latest typed prompt
        var launchProject: String? // project of the session's working folder, if it is one
        var launchChecked = false
    }

    // One user→assistant gap: a proxy for response time, bucketed by local hour.
    struct LatencySample { let ts: Date; let hour: Int; let seconds: Double }

    private let root: URL
    private var cache: [String: FileEntry] = [:]
    private let projects: ProjectResolver
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)        // local time zone by default
        c.firstWeekday = Calendar.current.firstWeekday  // Mon in ES/EU, Sun in US…
        return c
    }()

    init(root: URL? = nil, projects: ProjectResolver = ProjectResolver()) {
        self.projects = projects
        self.root = root ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects")
    }

    // `Halo --dump-stats`: print the engine's numbers (USD) and exit. Runs the
    // refresh twice so the cached/incremental path is exercised too.
    static func dumpAndExit() -> Never {
        let engine = StatsEngine()
        let weekEnd = CommandLine.arguments.first { $0.hasPrefix("--week-end=") }
            .flatMap { ISO8601DateFormatter().date(from: String($0.dropFirst("--week-end=".count))) }
        let t0 = Date()
        // With --week-end, also the local spend in the last two weekly windows.
        let lastWeeks = weekEnd.map { end in
            (1...2).map { DateInterval(start: end.addingTimeInterval(-7 * 24 * 3600 * Double($0)), duration: 7 * 24 * 3600) }
        } ?? []
        let first = engine.refresh(weekEnd: weekEnd, weekWindows: lastWeeks)
        let t1 = Date()
        let second = engine.refresh(weekEnd: weekEnd, weekWindows: lastWeeks)
        let t2 = Date()
        func row(_ k: String, _ v: Any) { print("\(k): \(v)") }
        row("first refresh (s)", String(format: "%.2f", t1.timeIntervalSince(t0)))
        row("cached refresh (s)", String(format: "%.3f", t2.timeIntervalSince(t1)))
        var a = first, b = second; a.lastUpdated = b.lastUpdated
        row("cached == full (excluding lastUpdated)", a == b ? "yes" : "no (live file may have grown)")
        row("today.tokens", first.today.tokens)
        row("today.cost", String(format: "%.2f", first.today.cost))
        row("today.lines", first.today.lines)
        row("today.files", first.today.files)
        row("week.tokens", first.week.tokens)
        row("week.cost", String(format: "%.2f", first.week.cost))
        row("week.streak", first.week.streak)
        row("displayName", ["claude-opus-4-8", "claude-haiku-4-5-20251001", "claude-sonnet-5", "claude-fable-5", "claude-opus-5"].map(Pricing.displayName).joined(separator: " | "))
        row("l10n", "\(L.lang): \(L.t("used")) / \(L.t("Weekly limit %")) / \(L.t("Reached %@ (alert at %@).", "80%", "75%"))")
        let ev = engine.cache.values.reduce(0) { $0 + $1.events.count }
        let sm = engine.cache.values.reduce(0) { $0 + $1.samples.count }
        let fp = engine.cache.values.reduce(0) { $0 + $1.events.reduce(0) { $0 + $1.files.count } }
        let dk = engine.cache.values.reduce(0) { $0 + $1.activeDays.count }
        row("cache.files", engine.cache.count)
        row("cache.events", ev); row("cache.samples", sm); row("cache.filePaths", fp); row("cache.activeDays", dk)
        for (k, v) in first.weekByModel.sorted(by: { $0.value.tokens > $1.value.tokens }) {
            row("week.model.\(k)", "\(v.tokens) tok  \(String(format: "%.2f", v.cost))")
        }
        let monthTotal = Double(max(1, first.monthByProject.values.reduce(0) { $0 + $1.tokens }))
        for (k, v) in first.monthByProject.sorted(by: { $0.value.tokens > $1.value.tokens }).prefix(15) {
            row("month.project", String(format: "%5.1f%%  ", 100 * Double(v.tokens) / monthTotal)
                + k.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
        }
        row("subagents", "\(first.activeSubagents) busy · $\(String(format: "%.2f", first.subagentCostHour)) in the last hour")
        for s in first.activeSessions {
            row("active", String(format: "$%.2f  ctx %dK  ", s.cost, s.context / 1000)
                + s.model + "  " + (s.project as NSString).lastPathComponent + "  «" + (s.prompt ?? "") + "»")
        }
        let wf = DateFormatter(); wf.dateFormat = "dd MMM"
        for w in first.modelWeeks {
            let parts = w.models.sorted { $0.value.msgs > $1.value.msgs }.prefix(4)
                .map { "\($0.key) \($0.value.msgs)msg \($0.value.output / max(1, $0.value.msgs))out" }
            row("trend.\(wf.string(from: w.start))", parts.joined(separator: " · "))
        }
        for (start, c) in first.weekCosts.sorted(by: { $0.key < $1.key }) {
            row("weekCost.\(wf.string(from: start))", String(format: "$%.0f  fable $%.0f", c.cost, c.familyCost["fable"] ?? 0))
        }
        exit(0)
    }

    private func dayKey(_ date: Date) -> String {
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    // MARK: File walking + per-file cache

    struct TranscriptFile { let url: URL; let size: Int; let mtime: TimeInterval }

    private func jsonlFiles() -> [TranscriptFile] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let en = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        var out: [TranscriptFile] = []
        for case let url as URL in en where url.pathExtension == "jsonl" {
            // The walk already fetched these, so reading them here is free — a
            // second stat per file per tick, over thousands of transcripts, was not.
            let v = try? url.resourceValues(forKeys: Set(keys))
            out.append(TranscriptFile(url: url, size: v?.fileSize ?? 0,
                                      mtime: v?.contentModificationDate?.timeIntervalSince1970 ?? 0))
        }
        return out
    }

    // 9 weeks: the Trends "per model" and "work per 1%" pages look back 8 weekly windows.
    private static let keepWindow: TimeInterval = 9 * 7 * 24 * 3600
    static let trendWeeks = 8
    private static let parseConcurrency = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))

    static let subagentWindow: TimeInterval = 10 * 60

    /// How many subagents are writing right now, from the directory walk alone:
    /// a transcript being appended to has just been touched, so its date answers
    /// the question without opening it. This is what the subagent alert runs on
    /// while the panel is closed — no parsing, no totals, no cache.
    func busySubagents(now: Date = Date()) -> Int {
        jsonlFiles().reduce(0) { n, f in
            guard f.url.path.contains("/subagents/"),
                  now.timeIntervalSince1970 - f.mtime < Self.subagentWindow else { return n }
            return n + 1
        }
    }

    private func collect(now: Date, files: [TranscriptFile])
        -> (events: [Event], samples: [LatencySample], activeDays: Set<String>,
            sessions: [ActiveSession], busySubagents: Int, subagentHour: Double) {
        let alive = Set(files.map(\.url.path))
        let keepAfter = now.addingTimeInterval(-Self.keepWindow)
        var events: [Event] = []
        var samples: [LatencySample] = []
        var activeDays = Set<String>()
        // Pass 1: reuse cached entries; queue the changed/new files for parsing.
        var entries = [FileEntry?](repeating: nil, count: files.count)
        var work: [(i: Int, url: URL, entry: FileEntry, from: Int)] = []
        for (i, f) in files.enumerated() {
            let url = f.url, size = f.size, mtime = f.mtime
            if let e = cache[url.path], e.size == size, e.mtime == mtime {
                entries[i] = e
            } else if var e = cache[url.path], size >= e.offset {
                e.size = size; e.mtime = mtime
                work.append((i, url, e, e.offset))          // appended → tail only
            } else {
                let e = FileEntry(size: size, mtime: mtime, events: [], samples: [], activeDays: [],
                                  offset: 0, lastUserTs: nil, lastKey: nil)
                work.append((i, url, e, 0))
            }
        }
        // Pass 2: parse in parallel — files are independent, and the first launch
        // has to chew through every transcript (GBs). Results land by index so
        // the output order is deterministic.
        if !work.isEmpty {
            let lock = NSLock()
            // Cap the fan-out: more threads mostly means a higher transient peak
            // (each holds chunk buffers + a JSON tree), not a faster scan.
            let gate = DispatchSemaphore(value: Self.parseConcurrency)
            DispatchQueue.concurrentPerform(iterations: work.count) { w in
                gate.wait(); defer { gate.signal() }
                var e = work[w].entry
                parse(work[w].url, into: &e, from: work[w].from)
                compact(&e, keepAfter: keepAfter)
                lock.lock(); entries[work[w].i] = e; lock.unlock()
            }
            // Hand the parse's freed pages back to the OS; malloc otherwise keeps
            // hundreds of MB resident after the first full scan.
            malloc_zone_pressure_relief(nil, 0)
        }
        for (i, f) in files.enumerated() {
            if let entry = entries[i] { cache[f.url.path] = entry }
        }
        var sessions: [ActiveSession] = []
        var subagentCost: [String: Double] = [:]
        let activeAfter = now.addingTimeInterval(-30 * 60), windowStart = now.addingTimeInterval(-5 * 3600)
        // Subagents are short-lived and invisible while they work: a tighter window
        // than a session's, so "right now" really means right now.
        let busyAfter = now.addingTimeInterval(-Self.subagentWindow), hourStart = now.addingTimeInterval(-3600)
        var busySubagents = 0, subagentHour = 0.0
        for (i, f) in files.enumerated() {
            let url = f.url
            guard var entry = entries[i] else { continue }
            // A subagent that edited nothing works for the session that launched it,
            // so it takes that session's project at the time.
            if entry.project == nil, let parent = parentSession(of: url).flatMap({ cache[$0] }), !parent.events.isEmpty {
                for j in entry.events.indices {
                    entry.events[j].project = Self.project(at: entry.events[j].ts, in: parent.events)
                }
            }
            let spent = entry.events.reduce(0.0) { $1.ts >= windowStart ? $0 + $1.cost : $0 }
            if let parent = parentSession(of: url) {
                subagentCost[parent, default: 0] += spent
                if let last = entry.events.last, last.ts >= busyAfter { busySubagents += 1 }
                subagentHour += entry.events.reduce(0.0) { $1.ts >= hourStart ? $0 + $1.cost : $0 }
            } else if let last = entry.events.last, last.ts >= activeAfter {
                sessions.append(ActiveSession(id: url.path, project: last.project, model: Pricing.displayName(last.model),
                                              modelID: last.model,
                                              context: last.usage.input + last.usage.cacheRead + last.usage.cacheWrite,
                                              cost: spent, lastActive: last.ts, prompt: entry.lastPrompt))
            }
            events.append(contentsOf: entry.events)
            samples.append(contentsOf: entry.samples)
            activeDays.formUnion(entry.activeDays)
        }
        for key in cache.keys where !alive.contains(key) { cache.removeValue(forKey: key) }
        let active = sessions.map { s -> ActiveSession in var s = s; s.cost += subagentCost[s.id] ?? 0; return s }
            .sorted { $0.cost > $1.cost }
        return (events, samples, activeDays, active, busySubagents, subagentHour)
    }

    // Drop events/samples that can no longer affect any window, keeping only
    // their days for the streak.
    private func compact(_ e: inout FileEntry, keepAfter: Date) {
        for ev in e.events { e.activeDays.insert(ev.dayKey) }
        guard e.events.contains(where: { $0.ts < keepAfter }) || e.samples.contains(where: { $0.ts < keepAfter }) else { return }
        e.events.removeAll { $0.ts < keepAfter }
        e.samples.removeAll { $0.ts < keepAfter }
        if e.events.isEmpty { e.lastKey = nil }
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

    // <folder>/<session>/subagents/… → the <folder>/<session>.jsonl that launched it.
    private func parentSession(of url: URL) -> String? {
        let comps = url.standardizedFileURL.pathComponents
        let base = root.standardizedFileURL.pathComponents
        guard comps.count > base.count + 3, Array(comps.prefix(base.count)) == base,
              comps[base.count + 2] == "subagents" else { return nil }
        return root.appendingPathComponent(comps[base.count])
            .appendingPathComponent(comps[base.count + 1] + ".jsonl").path
    }

    // The project a session was in at `t`: that of its last event up to then.
    private static func project(at t: Date, in events: [Event]) -> String {
        var lo = 0, hi = events.count - 1, best = 0
        while lo <= hi {
            let mid = (lo + hi) / 2
            if events[mid].ts <= t { best = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return events[best].project
    }

    private static let assistantMarker = Data("\"type\":\"assistant\"".utf8)
    private static let userMarker = Data("\"type\":\"user\"".utf8)
    private static let toolResultMarker = Data("\"tool_result\"".utf8)

    private static func promptText(_ line: Data) -> String? {
        autoreleasepool { () -> String? in
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  (obj["isMeta"] as? Bool) != true,
                  let message = obj["message"] as? [String: Any] else { return nil }
            var text = message["content"] as? String ?? ""
            if let blocks = message["content"] as? [[String: Any]] {
                text = blocks.compactMap { ($0["type"] as? String) == "text" ? $0["text"] as? String : nil }.joined(separator: " ")
            }
            let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !words.isEmpty, !words.hasPrefix("<"), !words.hasPrefix("Caveat"),
                  !words.hasPrefix("[Request interrupted"), !words.hasPrefix("This session is being continued") else { return nil }
            return words.count > 80 ? String(words.prefix(80)) + "…" : words
        }
    }

    // Parse `url` from byte `offset`, appending to the entry. Only whole lines
    // are consumed: a trailing partial line (the writer mid-append) is left for
    // the next pass. Lines are byte-checked for the two record types we use
    // before paying for JSON deserialization (more than half the bytes of a big
    // transcript are tool results and progress records).
    private static let chunkSize = 8 << 20   // 8 MB reads: never hold a 100+ MB transcript in memory

    private func parse(_ url: URL, into e: inout FileEntry, from offset: Int) {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? fh.close() }
        if offset > 0 { guard (try? fh.seek(toOffset: UInt64(offset))) != nil else { return } }
        let project = projectName(for: url)
        let nl: UInt8 = 0x0a
        var consumed = 0            // whole lines consumed, relative to `offset`
        var carry = Data()          // partial line left over from the previous chunk
        // Each chunk in its own pool: FileHandle hands back autoreleased buffers,
        // which would otherwise pile up for the whole refresh (≈ every byte read).
        var more = true
        while more {
            autoreleasepool {
                guard let chunk = try? fh.read(upToCount: Self.chunkSize), !chunk.isEmpty else { more = false; return }
                var data = carry; data.append(chunk); carry = Data()
                var start = data.startIndex
                while start < data.endIndex {
                    guard let end = data[start...].firstIndex(of: nl) else {
                        carry = Data(data[start...])     // partial tail → prepend to the next chunk
                        break
                    }
                    let line = data[start..<end]
                    consumed += (end - start) + 1
                    start = data.index(after: end)
                    guard !line.isEmpty else { continue }
                    parseLine(line, into: &e, project: project)
                }
            }
        }
        e.offset = offset + consumed   // a final unterminated line is re-read next time
    }

    private static let timestampMarker = Data("\"timestamp\":\"".utf8)

    // Pull the "timestamp" value out of a line without deserializing it.
    private func quickTimestamp(_ line: Data) -> Date? {
        guard let r = line.range(of: Self.timestampMarker) else { return nil }
        let valueStart = r.upperBound
        guard let quote = line[valueStart...].firstIndex(of: 0x22) else { return nil }
        return String(data: line[valueStart..<quote], encoding: .utf8).flatMap(parseDate)
    }

    private func parseLine(_ line: Data, into e: inout FileEntry, project: String) {
        let isAssistant = line.range(of: Self.assistantMarker) != nil
        if !isAssistant {
            // A user line only contributes its timestamp (for response time) —
            // and it can be huge (tool results embed whole files), so never
            // deserialize it.
            if line.range(of: Self.userMarker) != nil, let ts = quickTimestamp(line) {
                e.lastUserTs = ts
                // A typed prompt names the session in "active sessions". Tool results
                // (which can embed whole files) are ruled out before any parsing.
                if line.count < 32_000, line.range(of: Self.toolResultMarker) == nil, let p = Self.promptText(line) {
                    e.lastPrompt = p
                }
            }
            return
        }
        // JSONSerialization returns autoreleased objects; without a pool per
        // line they'd all stay alive until the whole refresh returns (GBs).
        autoreleasepool {
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  (obj["type"] as? String) == "assistant",
                  let ts = (obj["timestamp"] as? String).flatMap(parseDate) else { return }
            do {
                // Until an edit says otherwise, a session belongs to the project it runs
                // in — when its working folder is one (a worktree counts as its repo).
                if !e.launchChecked, let cwd = obj["cwd"] as? String {
                    e.launchProject = projects.project(forFile: cwd + "/.")
                    e.launchChecked = true
                }
                let (key, part) = parseAssistant(obj, ts: ts)
                // Synthetic/interrupted rows ("<synthetic>" model, no usage, no
                // edits) carry nothing and would show up as an empty model.
                guard part.usage.total > 0 || part.lines > 0 || !part.files.isEmpty else { return }
                if let key, key == e.lastKey, !e.events.isEmpty {
                    e.events[e.events.count - 1].absorb(part)
                } else {
                    e.events.append(Event(part, key: key, project: e.project ?? e.launchProject ?? project, dayKey: dayKey(ts)))
                    e.lastKey = key
                    // Response time: the gap to the FIRST chunk of the reply.
                    if let u = e.lastUserTs {
                        let gap = ts.timeIntervalSince(u)
                        // Drop non-positive and very long gaps (paused sessions).
                        if gap > 0, gap < 600 {
                            e.samples.append(LatencySample(ts: ts, hour: cal.component(.hour, from: ts), seconds: gap))
                        }
                        e.lastUserTs = nil
                    }
                }
                // By project: the files a message edits decide where it — and every
                // message until an edit elsewhere — belongs. A transcript's first
                // edit also claims what came before it.
                if let root = part.files.reversed().lazy.compactMap({ self.projects.project(forFile: $0) }).first {
                    if e.project == nil {
                        for i in e.events.indices { e.events[i].project = root }
                    } else {
                        e.events[e.events.count - 1].project = root
                    }
                    e.project = root
                }
            }
        }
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

    // Index of the window holding `t` (start ..< end) among windows sorted by start
    // that don't overlap — a binary search, as it runs for every event.
    private static func window(containing t: Date, in windows: [DateInterval]) -> Int? {
        var lo = 0, hi = windows.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if t < windows[mid].start { hi = mid - 1 }
            else if t >= windows[mid].end { lo = mid + 1 }
            else { return mid }
        }
        return nil
    }

    // A pass costs a second or two of CPU across thousands of transcripts, and the
    // timer runs whether or not anything happened. When no file has moved since the
    // last one and that answer is still fresh, hand it back instead: an idle Mac
    // then does nothing but the directory walk.
    private var lastSignature: Int?
    private var lastResult: CodeStats?
    static let reuseWindow: TimeInterval = 5 * 60

    func refresh(now: Date = Date(), weekEnd: Date? = nil,
                 weekWindows: [DateInterval] = [], sessionWindows: [DateInterval] = []) -> CodeStats {
        let files = jsonlFiles()
        var hasher = Hasher()
        for f in files { hasher.combine(f.url.path); hasher.combine(f.size); hasher.combine(f.mtime) }
        hasher.combine(weekEnd ?? .distantPast)
        for w in weekWindows + sessionWindows { hasher.combine(w.start); hasher.combine(w.end) }
        let signature = hasher.finalize()
        if signature == lastSignature, let last = lastResult,
           now.timeIntervalSince(last.lastUpdated) < Self.reuseWindow,
           dayKey(last.lastUpdated) == dayKey(now) {
            return last
        }
        let (events, latency, fileDays, active, busySubagents, subagentHour) = collect(now: now, files: files)

        let todayStart = cal.startOfDay(for: now)
        // Week starts on the locale's first weekday (Mon in ES/EU, Sun in US…).
        let dow = cal.component(.weekday, from: todayStart)
        let back = (dow - cal.firstWeekday + 7) % 7
        let weekStart = cal.date(byAdding: .day, value: -back, to: todayStart)!
        let dayWindow: TimeInterval = 30 * 24 * 3600

        var today = TodayStats()
        var todayFiles = Set<String>()
        var week = WeekStats()
        let activeDays = fileDays          // every day with activity, all history (streak)
        let fiveHourStart = now.addingTimeInterval(-5 * 3600)
        var byDay: [String: (tokens: Int, cost: Double)] = [:]
        var fiveHourByModel: [String: ModelUse] = [:]
        var todayByModel: [String: ModelUse] = [:]
        var weekByModel: [String: ModelUse] = [:]
        var weekByProject: [String: ModelUse] = [:]
        var monthByProject: [String: ModelUse] = [:]
        var seen = Set<String>()
        // Weekly per-model trend: `trendWeeks` windows ending at the account's weekly
        // reset (so they line up with its limits), or at the end of the locale week
        // when there's no session. And the local spend inside each limit window given.
        let wk: TimeInterval = 7 * 24 * 3600
        let trendEnd = weekEnd ?? weekStart.addingTimeInterval(wk)
        let trendStart = trendEnd.addingTimeInterval(-wk * Double(Self.trendWeeks))
        var modelWeeks = (0..<Self.trendWeeks).map { ModelWeek(start: trendStart.addingTimeInterval(wk * Double($0))) }
        let weekLane = weekWindows.sorted { $0.start < $1.start }
        let sessionLane = sessionWindows.sorted { $0.start < $1.start }
        var weekCosts: [Date: WindowCost] = [:]
        var sessionCosts: [Date: Double] = [:]

        for ev in events {
            if let k = ev.dedupKey {
                if seen.contains(k) { continue }
                seen.insert(k)
            }
            let shortModel = Pricing.shortName(ev.model)
            if ev.ts >= trendStart, ev.ts < trendEnd {
                let i = min(Self.trendWeeks - 1, Int(ev.ts.timeIntervalSince(trendStart) / wk))
                let name = Pricing.displayName(ev.model)
                modelWeeks[i].models[name, default: ModelWeekUse()].msgs += 1
                modelWeeks[i].models[name, default: ModelWeekUse()].output += ev.usage.output
            }
            if let i = Self.window(containing: ev.ts, in: weekLane) {
                weekCosts[weekLane[i].start, default: WindowCost()].cost += ev.cost
                weekCosts[weekLane[i].start, default: WindowCost()].familyCost[shortModel, default: 0] += ev.cost
            }
            if let i = Self.window(containing: ev.ts, in: sessionLane) {
                sessionCosts[sessionLane[i].start, default: 0] += ev.cost
            }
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
                todayByModel[shortModel, default: ModelUse()].tokens += ev.tokens
                todayByModel[shortModel, default: ModelUse()].cost += ev.cost
            }
        }
        today.files = todayFiles.count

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

        let result = CodeStats(today: today, week: week,
                         trends7: trendSlice(7), trends30: trendSlice(30),
                         fiveHourByModel: round4(fiveHourByModel),
                         todayByModel: round4(todayByModel), weekByModel: round4(weekByModel),
                         weekByProject: round4(weekByProject),
                         monthByProject: round4(monthByProject),
                         responseByHour7: responseByHour(days: 7), responseByHour30: responseByHour(days: 30),
                         modelWeeks: modelWeeks, weekCosts: weekCosts, sessionCosts: sessionCosts,
                         activeSessions: active, activeSubagents: busySubagents,
                         subagentCostHour: (subagentHour * 100).rounded() / 100,
                         lastUpdated: now, hasData: !events.isEmpty)
        lastSignature = signature
        lastResult = result
        return result
    }
}
