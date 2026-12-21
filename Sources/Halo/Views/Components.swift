// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import SwiftUI

// ── Progress ring ──────────────────────────────────────────────────────────────

struct ProgressRing: View {
    let pct: Double
    var size: CGFloat = 88
    var lineWidth: CGFloat = 9
    var tint: Color? = nil          // pace colour; falls back to the plain scale
    var pace: Int? = nil            // where this pace lands by the reset (see Pace)

    private var clamped: Double { min(max(pct, 0), 100) }
    private var color: Color { tint ?? Theme.ringColor(clamped) }
    // A thin ring of its own OUTSIDE the used one, with real space between them
    // so it reads as a second gauge and not as a halo. The lane is always
    // reserved, pace or no pace, so nothing resizes when a projection appears.
    private var thin: CGFloat { max(2.5, lineWidth * 0.33) }
    private var gap: CGFloat { max(3, lineWidth * 0.38) }

    var body: some View {
        ZStack {
            paceLane.padding(thin / 2)
            ZStack {
                Circle().stroke(Theme.ringTrack, lineWidth: lineWidth)
                Circle()
                    .trim(from: 0, to: clamped / 100)
                    .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.55), value: clamped)
            }
            .padding(thin + gap + lineWidth / 2)
            VStack(spacing: 1) {
                Text("\(Int(clamped.rounded()))%")
                    .font(.serifNumber(size * 0.25))
                    .foregroundStyle(color)
                    .lineLimit(1).minimumScaleFactor(0.75)   // "100%" shrinks, never touches the ring
                Text(L.t("used"))
                    .font(.system(size: size * 0.11, weight: .medium))
                    .foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, size * 0.22)
        }
        .frame(width: size, height: size)
    }

    // Where this pace lands by the reset. Past 100% it keeps going on a SECOND
    // LAP, over the first in full colour — a ring has no other way to say 130%.
    @ViewBuilder private var paceLane: some View {
        ZStack {
            Circle().stroke(Theme.ringTrack.opacity(0.45), lineWidth: thin)
            if let pace, pace >= 0 {
                let over = min(Double(max(pace - 100, 0)), 100) / 100
                Circle().trim(from: 0, to: min(Double(pace), 100) / 100)
                    .stroke(color.opacity(over > 0 ? 0.38 : 0.9),
                            style: StrokeStyle(lineWidth: thin, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if over > 0 {
                    Circle().trim(from: 0, to: over)
                        .stroke(color, style: StrokeStyle(lineWidth: thin, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            }
        }
        .animation(.easeOut(duration: 0.55), value: pace ?? -1)
    }
}

// ── Card surface ───────────────────────────────────────────────────────────────

struct ClaudeCard: ViewModifier {
    var padding: CGFloat = 12
    var radius: CGFloat = 12
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Theme.border, lineWidth: 1)
            )
    }
}

extension View {
    func claudeCard(padding: CGFloat = 12, radius: CGFloat = 12) -> some View {
        modifier(ClaudeCard(padding: padding, radius: radius))
    }
}

// ── Small building blocks ──────────────────────────────────────────────────────

struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 9.5, weight: .bold))
            .tracking(0.8)
            .foregroundStyle(Theme.muted)
    }
}

struct StatRow: View {
    let icon: String
    let name: String
    let value: String
    var emphasised = false
    var help: String? = nil
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundStyle(Theme.accent)
                .frame(width: 18)
            Text(name).font(.system(size: 12.5)).foregroundStyle(Theme.text)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: emphasised ? .serif : .default))
                .foregroundStyle(emphasised ? Theme.accent : Theme.text)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .padding(.horizontal, 11)
        .help(help ?? "")
    }
}

/// A vertically grouped list of StatRows sharing one rounded card with hairlines.
struct GroupedRows<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) {
            _VariadicView.Tree(GroupLayout()) { content }
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.border, lineWidth: 1))
    }

    private struct GroupLayout: _VariadicView.MultiViewRoot {
        @ViewBuilder func body(children: _VariadicView.Children) -> some View {
            let last = children.last?.id
            ForEach(children) { child in
                child
                if child.id != last {
                    Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, 11)
                }
            }
        }
    }
}

// ── Summary card (dot · label · optional detail · value) ───────────────────────

// Compact summary shown under the Trends charts (cost / projects / speed):
// a small card of coloured-dot rows.
struct MetricSummary: View {
    struct Item { let color: Color; let label: String; var detail: String? = nil; let value: String }
    let items: [Item]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { i in
                let it = items[i]
                HStack(spacing: 9) {
                    Circle().fill(it.color).frame(width: 7, height: 7)
                    Text(it.label).font(.system(size: 12.5)).foregroundStyle(Theme.text)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    if let d = it.detail {
                        Text(d).font(.system(size: 11)).foregroundStyle(Theme.muted)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Text(it.value).font(.system(size: 13, weight: .semibold, design: .serif))
                        .foregroundStyle(it.color).frame(minWidth: 52, alignment: .trailing)
                }
                .padding(.vertical, 8).padding(.horizontal, 11)
                if i < items.count - 1 {
                    Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, 11)
                }
            }
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.border, lineWidth: 1))
    }
}

// ── Connect / signed-out card (no spinner when signed out) ─────────────────────

struct ConnectCard: View {
    enum Mode { case checking, loading, signedOut }
    let mode: Mode
    var onSignIn: () -> Void = {}

    var body: some View {
        VStack(spacing: 12) {
            switch mode {
            case .checking:
                ProgressView().controlSize(.small)
                Text(L.t("Checking session…")).font(.system(size: 12)).foregroundStyle(Theme.muted)
            case .loading:
                // Signed in — waiting for the usage endpoint. Spinner is honest here.
                ProgressView().controlSize(.small)
                Text(L.t("Loading usage…"))
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
                Text(L.t("You're signed in. If this doesn't fill in,\nClaude's usage endpoint may have changed."))
                    .font(.system(size: 11)).multilineTextAlignment(.center).foregroundStyle(Theme.muted)
            case .signedOut:
                Image(systemName: "person.crop.circle.badge.questionmark")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(Theme.faint)
                Text(L.t("Not signed in to Claude.ai"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.text)
                Text(L.t("Usage limits live in your account.\nSign in once to track them."))
                    .font(.system(size: 11))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Theme.muted)
                Button(action: onSignIn) {
                    Text(L.t("Sign in"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 18).padding(.vertical, 7)
                        .background(Theme.accent)
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
    }
}

// ── Reset countdown formatting ─────────────────────────────────────────────────

enum Format {
    static func countdown(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "—" }
        // ISO date → relative; otherwise show the scraped string verbatim.
        if raw.first == "2", let date = Pace.date(raw) { return Pace.countdown(to: date) }
        return raw
    }


    // 0 → "—" so an empty value reads as "no data yet", not as a broken zero.
    static func tokens(_ n: Int) -> String {
        if n == 0 { return "—" }
        if n >= 999_500 { return String(format: "%.1fM", Double(n) / 1_000_000) }   // else 999.5K+ rounds to "1000K"
        if n >= 1_000 { return "\(Int((Double(n) / 1000).rounded()))K" }
        return "\(n)"
    }

    static func num(_ n: Int) -> String {
        if n == 0 { return "—" }
        let f = NumberFormatter(); f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    // Like num(), but a real "0" is data when the section is active — 0 lines
    // edited with tokens spent is a fact, not missing data. "—" only when idle.
    static func count(_ n: Int, active: Bool) -> String {
        guard active else { return "—" }
        let f = NumberFormatter(); f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    // Compact duration: "8s", "1m", "2m 5s".
    static func duration(_ s: Double) -> String {
        if s <= 0 { return "—" }
        if s < 60 { return "\(Int(s.rounded()))s" }
        let m = Int(s) / 60, sec = Int(s) % 60
        return sec == 0 ? "\(m)m" : "\(m)m \(sec)s"
    }

    static func ago(_ date: Date?) -> String {
        guard let date else { return "—" }
        let s = Int(Date().timeIntervalSince(date))
        if s < 5 { return L.t("just now") }
        if s < 60 { return L.t("%ds ago", s) }
        if s < 3600 { return L.t("%dm ago", s / 60) }
        return L.t("%dh ago", s / 3600)
    }
}

// Inline chart legend: a coloured line swatch + dot, then a label.
struct TrendLegend: View {
    let text: String
    var body: some View {
        HStack(spacing: 4) {
            ZStack {
                Capsule().fill(Theme.trendLine).frame(width: 13, height: 2)
                Circle().fill(Theme.trendLine).frame(width: 4, height: 4)
            }.frame(width: 13)
            Text(text).font(.system(size: 9)).foregroundStyle(Theme.muted)
        }
    }
}

// "se agotaría en 1d 2h": when a limit would hit 100% at the average pace since
// it last reset — conditional on purpose (a projection, not a certainty) and
// relative like "Resets in". The absolute moment is in the tooltip. Only rendered when that happens before the reset (see Pace).
struct RunOutBadge: View {
    let date: Date
    var now: Date = Date()
    var body: some View {
        TapToReveal { shown in
            Text(shown ? L.t("would run out %@", Pace.label(date, now: now))
                       : L.t("would run out in %@", Pace.countdown(to: date, now: now)))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.ringHigh)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .help(L.t("At the average pace since the last reset"))
    }
}

// Click to flip a countdown ("3d 5h") to the actual moment ("jue 20:00") for a
// few seconds; click again to flip back early. Chosen over a hover tooltip: a
// click is instant and shows the date in place, where a tooltip in the popover
// takes ~1 s and floats away from the value.
struct TapToReveal<Content: View>: View {
    var seconds: Double = 3
    @ViewBuilder let content: (_ shown: Bool) -> Content
    @State private var shown = false

    var body: some View {
        content(shown)
            .contentShape(Rectangle())   // the whole row is clickable, not just its text
            .onTapGesture { withAnimation(.easeInOut(duration: 0.15)) { shown.toggle() } }
            .task(id: shown) {
                guard shown else { return }
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.15)) { shown = false }
            }
    }
}
