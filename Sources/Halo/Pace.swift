// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import Foundation

// Usage-pace projection: at the average pace since a limit's window opened,
// when does it hit 100%? Surfaced only when that's BEFORE the reset — the
// actionable case ("you'll run out Friday; it resets Wednesday").
//
// Average since the window start, not a recent-burst slope, on purpose: it is
// stateless (survives relaunches, needs no sample history) and doesn't swing
// with every message. It under-reacts to "idle for days, then a heavy burst";
// the percentage chip still shows that.
enum Pace {
    static let session: TimeInterval = 5 * 3600
    static let weekly: TimeInterval = 7 * 24 * 3600

    /// Projected moment the limit reaches 100%, or nil when there's nothing
    /// meaningful to say: under 5% used, already capped, too early in the
    /// window to extrapolate, past the reset, or it won't run out before it.
    static func runOut(pct: Int, resetsAt: Date, window: TimeInterval, now: Date = Date()) -> Date? {
        guard pct >= 5, pct < 100, now < resetsAt else { return nil }
        let start = resetsAt.addingTimeInterval(-window)
        let elapsed = now.timeIntervalSince(start)
        // A couple of messages right after a reset would extrapolate to
        // "runs out tonight" — wait for a little signal (≈4 h of a week).
        guard elapsed >= window * 0.025 else { return nil }
        let out = start.addingTimeInterval(elapsed * 100 / Double(pct))
        return out < resetsAt ? out : nil
    }

    /// resets_at as claude.ai sends it, e.g. "2026-09-16T18:00:00.353232+00:00".
    /// Where the limit lands at the reset, at the average pace since it started:
    /// the counterpart to `runOut` for a window that will see it through.
    static func projected(pct: Int, resetsAt: Date, window: TimeInterval, now: Date = Date()) -> Int? {
        pace(pct: pct, resetsAt: resetsAt, window: window, now: now).map { min(999, Int($0.rounded())) }
    }

    /// The same projection UNROUNDED. The colour reads this one: rounded, a pace
    /// of 100.4% shows as "100%" and would look fine while `runOut` says the
    /// limit is spent before the reset — ring green over a red line.
    static func pace(pct: Int, resetsAt: Date, window: TimeInterval, now: Date = Date()) -> Double? {
        guard pct >= 0, now < resetsAt else { return nil }
        let start = resetsAt.addingTimeInterval(-window)
        let elapsed = now.timeIntervalSince(start)
        guard elapsed >= window * 0.025 else { return nil }      // too early to extrapolate
        return Double(pct) * window / elapsed
    }

    /// How a window is going, for the gauges: `ok` while the pace lands inside it,
    /// `tight` when it would just go over, `over` when it would run dry with a fifth
    /// of the window still to go — or the limit is already spent. Deliberately not
    /// the plain percentage: 62% used with three hours left is a window well spent,
    /// not a warning, and colouring it as one teaches you to ignore the colour.
    static func risk(pct: Int, projected: Int?) -> Risk {
        risk(pct: pct, pace: projected.map(Double.init))
    }

    static func risk(pct: Int, pace: Double?) -> Risk {
        if pct >= 100 { return .over }
        guard let pace, pace > 100 else { return .ok }
        return pace > 125 ? .over : .tight    // 125% ⇒ out with 20% of the window left
    }

    enum Risk { case ok, tight, over }

    /// Everything the gauges need about ONE limit, from one reading: the
    /// menu-bar ring and the card in the popover read the same struct, so they
    /// cannot tell different stories about the same window.
    struct Reading {
        var pct: Int?
        var reset: Date?
        var projected: Int?     // where this pace lands by the reset
        var runOut: Date?       // when it hits 100%, if that's before the reset
        var risk: Risk = .ok
    }

    static func read(_ pct: Int?, resetsAt: String?, window: TimeInterval?, now: Date = Date()) -> Reading {
        let reset = date(resetsAt)
        guard let pct else { return Reading(pct: nil, reset: reset) }
        guard let reset, let window else {
            return Reading(pct: pct, reset: reset, risk: risk(pct: pct, projected: nil))
        }
        let exact = pace(pct: pct, resetsAt: reset, window: window, now: now)
        return Reading(pct: pct, reset: reset,
                       projected: exact.map { min(999, Int($0.rounded())) },
                       runOut: runOut(pct: pct, resetsAt: reset, window: window, now: now),
                       risk: risk(pct: pct, pace: exact))
    }

    /// The risk of a bucket straight from the account's reading.
    static func risk(pct: Int?, resetsAt: String?, window: TimeInterval, now: Date = Date()) -> Risk {
        guard let pct else { return .ok }
        guard let reset = date(resetsAt) else { return risk(pct: pct, projected: nil) }
        return risk(pct: pct, projected: projected(pct: pct, resetsAt: reset, window: window, now: now))
    }

    static func date(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return isoFrac.date(from: raw) ?? isoPlain.date(from: raw)
    }

    /// "1d 2h" · "5h 12m" · "38m" — the one countdown format, shared by "Resets in"
    /// and "Would run out in" so the two always read alike.
    static func countdown(to date: Date, now: Date = Date()) -> String {
        let diff = date.timeIntervalSince(now)
        if diff <= 0 { return L.t("soon") }
        let h = Int(diff) / 3600, m = (Int(diff) % 3600) / 60
        if h >= 24 { return "\(h / 24)d \(h % 24)h" }
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }

    /// "hoy 23:00" · "mañana 11:16" · "jue 20:00" — the absolute moment, shown on hover
    /// over a countdown. Localized weekday + time (12/24 h per locale). `locale` is for
    /// tests; nil uses the cached formatters for the user's locale.
    static func label(_ d: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale? = nil) -> String {
        let time = (locale.map { formatter("jmm", $0, calendar) } ?? timeFormatter).string(from: d)
        if calendar.isDate(d, inSameDayAs: now) { return L.t("today") + " " + time }
        if let next = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(d, inSameDayAs: next) {
            return L.t("tomorrow") + " " + time
        }
        let weekday = (locale.map { formatter("EEE", $0, calendar) } ?? weekdayFormatter).string(from: d)
        return weekday + " " + time
    }

    // MARK: formatters

    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    private static func formatter(_ template: String, _ locale: Locale, _ calendar: Calendar) -> DateFormatter {
        let f = DateFormatter()
        f.locale = locale
        f.timeZone = calendar.timeZone
        f.setLocalizedDateFormatFromTemplate(template)
        return f
    }
    private static let timeFormatter = formatter("jmm", .current, .current)
    private static let weekdayFormatter = formatter("EEE", .current, .current)
}
