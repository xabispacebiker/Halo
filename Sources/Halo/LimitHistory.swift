// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import Foundation

// A small persisted history of the account's limits, so Trends can show how much
// work each 1% of a limit covered, week over week. The usage endpoint only reports
// the windows in progress — each reset forgets the last one — so Halo records them:
//  • weeks: the final weekly % (and per-model %) of each weekly window. One whose
//    allowance was cleared mid-way is flagged: its % no longer matches its work.
//  • sessions: how much each 5-hour window rose, to compare that limit too.
// A record ends at the last poll that saw it, and its local spend is counted up to
// there — so a gap in polling (Halo quit, Mac asleep) doesn't skew the ratio. On
// the very first poll it's rebuilt from Halo's debug log, for a baseline from day one.

struct WeekRecord: Codable, Equatable {
    var start: Date
    var end: Date                        // last poll that saw the window
    var weeklyPct: Int
    var modelPcts: [String: Int] = [:]   // "fable" → 100
    var cleared = false

    var window: DateInterval { DateInterval(start: start, end: max(start, end)) }
}

struct SessionRecord: Codable, Equatable {
    var start: Date                      // last poll before it started rising
    var end: Date                        // last poll where it rose
    var fromPct: Int
    var toPct: Int

    var rise: Int { toPct - fromPct }
    var window: DateInterval { DateInterval(start: start, end: max(start, end)) }
}

// Where each limit stood at one moment — the "limit usage" Trends chart.
struct LimitSample: Codable, Equatable {
    var t: Date
    var weekly: Int
    var session: Int
    var models: [String: Int]
}

struct LimitHistoryState: Codable, Equatable {
    static let week: TimeInterval = 7 * 24 * 3600
    static let session: TimeInterval = 5 * 3600
    static let keep: TimeInterval = 9 * week
    static let minSessionRise = 10
    static let sampleBucket: TimeInterval = 30 * 60
    static let keepSamples: TimeInterval = 31 * 24 * 3600

    var weeks: [WeekRecord] = []
    var sessions: [SessionRecord] = []
    var samples: [LimitSample] = []
    var seeded = false
    var live = Live()

    // The windows in progress — persisted too, so a relaunch carries on with them.
    struct Live: Codable, Equatable {
        var weekEnd: Date?
        var weekPct: Int?
        var weekModels: [String: Int] = [:]
        var weekSeen: Date?
        var weekCleared = false
        var weekDrop = false
        var sessionStart: Date?
        var sessionPct: Int?
        var sessionFrom = 0
        var sessionMax = 0
        var sessionRose: Date?
        var sessionSeen: Date?
        var sessionDrop = false
    }

    /// Feed one successful poll.
    mutating func observe(at t: Date, weeklyPct: Int?, weekReset: Date?, sessionPct: Int?, modelPcts: [String: Int]) {
        if let pct = weeklyPct, let reset = weekReset { observeWeek(t, pct, reset, modelPcts) }
        if let pct = sessionPct { observeSession(t, pct) }
        if weeklyPct != nil, let weekly = live.weekPct {
            note(LimitSample(t: t, weekly: weekly, session: live.sessionPct ?? 0, models: live.weekModels))
        }
        weeks.removeAll { t.timeIntervalSince($0.end) > Self.keep }
        sessions.removeAll { t.timeIntervalSince($0.end) > Self.keep }
        samples.removeAll { t.timeIntervalSince($0.t) > Self.keepSamples }
    }

    // One point per half hour (the last reading in it): plenty for a 7d/30d chart
    // and small enough to keep a month of them. Readings still waiting for
    // confirmation never reach here, so a partial response can't dent the line.
    private mutating func note(_ sample: LimitSample) {
        func bucket(_ d: Date) -> Double { (d.timeIntervalSince1970 / Self.sampleBucket).rounded(.down) }
        if let last = samples.last, bucket(last.t) == bucket(sample.t) { samples[samples.count - 1] = sample }
        else { samples.append(sample) }
    }

    /// The 5-hour window in progress, once it has risen enough to compare.
    var openSession: SessionRecord? {
        guard let start = live.sessionStart, let rose = live.sessionRose,
              live.sessionMax - live.sessionFrom >= Self.minSessionRise else { return nil }
        return SessionRecord(start: start, end: rose, fromPct: live.sessionFrom, toPct: live.sessionMax)
    }

    var allSessions: [SessionRecord] { sessions + [openSession].compactMap { $0 } }

    // A reading far below the previous one is a reset or a clear — or a partial
    // response, which has read 0% for a single poll. It only counts once the next
    // poll confirms it.

    private mutating func observeWeek(_ t: Date, _ pct: Int, _ reset: Date, _ models: [String: Int]) {
        if let end = live.weekEnd, abs(reset.timeIntervalSince(end)) > 3600 {
            closeWeek()                                  // the window rolled over (or moved)
            live.weekEnd = reset
        } else if live.weekEnd == nil {
            live.weekEnd = reset
        } else if let prev = live.weekPct, pct + 10 < prev {
            guard live.weekDrop else { live.weekDrop = true; return }
            live.weekCleared = true                      // same window: the allowance was cleared
        }
        live.weekDrop = false
        live.weekPct = pct; live.weekModels = models; live.weekSeen = t
    }

    private mutating func closeWeek() {
        if let end = live.weekEnd, let pct = live.weekPct, let seen = live.weekSeen {
            let start = end.addingTimeInterval(-Self.week)
            if !weeks.contains(where: { abs($0.start.timeIntervalSince(start)) < 3600 }) {
                weeks.append(WeekRecord(start: start, end: max(start, min(seen, end)), weeklyPct: pct,
                                        modelPcts: live.weekModels, cleared: live.weekCleared))
            }
        }
        live.weekPct = nil; live.weekModels = [:]; live.weekSeen = nil
        live.weekCleared = false; live.weekDrop = false
    }

    private mutating func observeSession(_ t: Date, _ pct: Int) {
        // No poll for 5 h, or rising for 5 h: that window has reset for sure.
        guard let start = live.sessionStart, let seen = live.sessionSeen,
              t.timeIntervalSince(seen) < Self.session, t.timeIntervalSince(start) < Self.session else {
            startSession(t, pct); return
        }
        if pct + 5 < live.sessionMax {
            guard live.sessionDrop else { live.sessionDrop = true; return }
            startSession(t, pct); return
        }
        live.sessionDrop = false
        live.sessionSeen = t; live.sessionPct = pct
        if pct > live.sessionMax {
            live.sessionMax = pct; live.sessionRose = t
        } else if live.sessionRose == nil {
            startSession(t, pct)                         // not rising yet: count from here
        }
    }

    private mutating func startSession(_ t: Date, _ pct: Int) {
        if let s = openSession, !sessions.contains(where: { abs($0.start.timeIntervalSince(s.start)) < 60 }) {
            sessions.append(s)
        }
        live.sessionStart = t; live.sessionFrom = pct; live.sessionMax = pct; live.sessionPct = pct
        live.sessionRose = nil; live.sessionSeen = t; live.sessionDrop = false
    }

    /// Rebuild the history from Halo's debug log: "<iso> poll OK: 5h=31% 7d=63% |
    /// models: fable=87%". Poll lines don't carry resets_at, so each poll's weekly
    /// window comes from the resets logged since ("weekly reset: … (resets <iso>)")
    /// and `anchor` — the current window's reset — stepping back a week at a time.
    static func replay(log text: String, anchor: Date?) -> LimitHistoryState {
        let isoPlain = ISO8601DateFormatter()
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func date<S: StringProtocol>(_ s: S) -> Date? { isoPlain.date(from: String(s)) ?? isoFrac.date(from: String(s)) }
        // Log lines start "yyyy-MM-ddTHH:mm:ssZ". A formatter takes most of a second
        // over a full log, so those are parsed by hand (days_from_civil).
        func logDate<S: StringProtocol>(_ s: S) -> Date? {
            let u = Array(s.utf8)
            guard u.count == 20, u[4] == 45, u[7] == 45, u[10] == 84, u[13] == 58, u[16] == 58, u[19] == 90 else { return date(s) }
            func num(_ a: Int, _ b: Int) -> Int? {
                var v = 0
                for i in a..<b {
                    let d = Int(u[i]) - 48
                    guard (0...9).contains(d) else { return nil }
                    v = v * 10 + d
                }
                return v
            }
            guard let y = num(0, 4), let mo = num(5, 7), let d = num(8, 10),
                  let h = num(11, 13), let mi = num(14, 16), let sec = num(17, 19) else { return date(s) }
            let yy = mo <= 2 ? y - 1 : y
            let era = yy / 400, yoe = yy - era * 400
            let doy = (153 * (mo > 2 ? mo - 3 : mo + 9) + 2) / 5 + d - 1
            let days = era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468
            return Date(timeIntervalSince1970: TimeInterval(days * 86400 + h * 3600 + mi * 60 + sec))
        }
        func percents<S: StringProtocol>(_ s: S) -> [String: Int] {
            var out: [String: Int] = [:]
            for token in s.split(whereSeparator: { $0 == " " || $0 == "," }) {
                let kv = token.split(separator: "=", maxSplits: 1)
                guard kv.count == 2, kv[1].hasSuffix("%"), let v = Int(kv[1].dropLast()) else { continue }
                out[String(kv[0])] = v
            }
            return out
        }

        var polls: [(t: Date, session: Int?, weekly: Int?, models: [String: Int])] = []
        var ends: [Date] = anchor.map { [$0] } ?? []
        for line in text.split(separator: "\n") {
            guard let sp = line.firstIndex(of: " ") else { continue }
            let rest = line[line.index(after: sp)...]
            if rest.hasPrefix("poll OK: ") {
                guard let t = logDate(line[..<sp]) else { continue }
                let parts = rest.dropFirst("poll OK: ".count).split(separator: "|", maxSplits: 1)
                let head = parts.first.map { percents($0) } ?? [:]
                guard head["5h"] != nil || head["7d"] != nil else { continue }
                polls.append((t, head["5h"], head["7d"], parts.count > 1 ? percents(parts[1]) : [:]))
            } else if rest.hasPrefix("weekly reset:"), rest.contains("window moved"),
                      let r = rest.range(of: "(resets "), let close = rest[r.upperBound...].firstIndex(of: ")"),
                      let end = date(rest[r.upperBound..<close]) {
                ends.append(end)
            }
        }
        ends.sort()
        func windowEnd(_ t: Date) -> Date? {
            guard var e = ends.first(where: { $0 > t }) else { return nil }
            while e.addingTimeInterval(-week) > t { e = e.addingTimeInterval(-week) }
            return e
        }
        var state = LimitHistoryState()
        for p in polls.sorted(by: { $0.t < $1.t }) {
            state.observe(at: p.t, weeklyPct: p.weekly, weekReset: windowEnd(p.t), sessionPct: p.session, modelPcts: p.models)
        }
        state.seeded = true
        return state
    }
}

// Decoding tolerates missing fields, so a later version that adds one doesn't throw
// the recorded history away.
extension WeekRecord {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = try c.decode(Date.self, forKey: .start)
        end = try c.decode(Date.self, forKey: .end)
        weeklyPct = try c.decode(Int.self, forKey: .weeklyPct)
        modelPcts = try c.decodeIfPresent([String: Int].self, forKey: .modelPcts) ?? [:]
        cleared = try c.decodeIfPresent(Bool.self, forKey: .cleared) ?? false
    }
}

extension LimitHistoryState {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        weeks = (try? c.decode([WeekRecord].self, forKey: .weeks)) ?? []
        sessions = (try? c.decode([SessionRecord].self, forKey: .sessions)) ?? []
        samples = (try? c.decode([LimitSample].self, forKey: .samples)) ?? []
        seeded = (try? c.decode(Bool.self, forKey: .seeded)) ?? false
        live = (try? c.decode(Live.self, forKey: .live)) ?? Live()
    }
}

@MainActor
final class LimitHistory {
    private(set) var state: LimitHistoryState
    private var savedAt = Date.distantPast
    private var backfilled = false
    private static let key = "limitHistory.v1"

    init() {
        state = UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(LimitHistoryState.self, from: $0) } ?? LimitHistoryState()
    }

    func observe(at t: Date = Date(), weeklyPct: Int?, weekReset: Date?, sessionPct: Int?, modelPcts: [String: Int]) {
        if !state.seeded {
            // The very first poll: rebuild what Halo's log already saw, aligned with this week.
            state = LimitHistoryState.replay(log: Self.debugLog(), anchor: weekReset)
        } else if state.samples.isEmpty, !backfilled {
            // Upgrading from a version without samples: the recorded windows stand,
            // only the chart points need filling in (once per launch, not per poll).
            state.samples = LimitHistoryState.replay(log: Self.debugLog(), anchor: weekReset).samples
            backfilled = true
        }
        let counts = (state.weeks.count, state.sessions.count)
        state.observe(at: t, weeklyPct: weeklyPct, weekReset: weekReset, sessionPct: sessionPct, modelPcts: modelPcts)
        // A window that just closed is saved at once; the ones in progress every few minutes.
        if counts != (state.weeks.count, state.sessions.count) || t.timeIntervalSince(savedAt) > 300 {
            if let data = try? JSONEncoder().encode(state) { UserDefaults.standard.set(data, forKey: Self.key) }
            savedAt = t
        }
    }

    private static func debugLog() -> String {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".halo")
        return ["debug.log.1", "debug.log"]
            .compactMap { try? String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8) }
            .joined(separator: "\n")
    }
}

// Trends' "work per 1% of limit": the local spend behind each 1% of every limit,
// week by week, indexed so that 100 = the average of the completed weeks.
enum LimitWork {
    struct Week: Equatable {
        var start: Date
        var end: Date                    // local spend is counted over start ..< end
        var isCurrent = false
        var weeklyPct: Int?
        var modelPcts: [String: Int] = [:]
        var cost = 0.0
        var familyCost: [String: Double] = [:]
        var sessionCost = 0.0
        var sessionRise = 0

        var window: DateInterval { DateInterval(start: start, end: max(start, end)) }
    }

    struct Indexed: Equatable {
        let week: Week
        let index: [String: Double]      // series → 100 = its average over completed weeks
    }

    static let weekly = "weekly", session = "session"

    /// $ per 1% for each limit that week: "weekly", a model family ("fable"),
    /// "session". Small readings are skipped — they'd blow the ratio up.
    static func perPct(_ w: Week) -> [String: Double] {
        var out: [String: Double] = [:]
        if let p = w.weeklyPct, p >= 5, w.cost > 0 { out[weekly] = w.cost / Double(p) }
        for (k, p) in w.modelPcts where p >= 5 {
            if let c = w.familyCost[k], c > 0 { out[k] = c / Double(p) }
        }
        if w.sessionRise >= LimitHistoryState.minSessionRise, w.sessionCost > 0 {
            out[session] = w.sessionCost / Double(w.sessionRise)
        }
        return out
    }

    /// Each series indexed to its average over the COMPLETED weeks; nil until
    /// there's one to compare against.
    static func indexed(_ weeks: [Week]) -> [Indexed]? {
        let per = weeks.map { ($0, perPct($0)) }
        var base: [String: [Double]] = [:]
        for (w, v) in per where !w.isCurrent { for (k, x) in v { base[k, default: []].append(x) } }
        guard !base.isEmpty else { return nil }
        let mean = base.mapValues { $0.reduce(0, +) / Double($0.count) }
        let rows = per.compactMap { (w, v) -> Indexed? in
            var idx: [String: Double] = [:]
            for (k, x) in v { if let m = mean[k], m > 0 { idx[k] = x / m * 100 } }
            return idx.isEmpty ? nil : Indexed(week: w, index: idx)
        }
        return rows.isEmpty ? nil : rows
    }
}
