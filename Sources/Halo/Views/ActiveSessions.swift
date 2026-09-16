// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import SwiftUI

// Sessions active in the last 30 minutes, costliest first, with what to do about
// the heavy ones: every reply re-reads the session's whole context, so a long
// session costs more on every single message.
struct ActiveSessionsCard: View {
    let sessions: [ActiveSession]
    let currency: Currency

    static let heavyContext = 500_000     // "restart it when this task is done"
    static let fableContext = 300_000     // "with Opus it would cost half"

    var body: some View {
        let heavy = sessions.filter { $0.context >= Self.heavyContext }.count
        VStack(alignment: .leading, spacing: 8) {
            Text(L.t("Active sessions").uppercased())
                .font(.system(size: 10, weight: .semibold)).tracking(0.7)
                .foregroundStyle(Theme.muted)
            if heavy >= 3 {
                Text(L.t("%d heavy sessions at once: they share the 5-hour limit.", heavy))
                    .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.ringHigh)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(sessions.prefix(5).enumerated()), id: \.element.id) { i, s in
                if i > 0 { Rectangle().fill(Theme.hairline).frame(height: 1) }
                row(s)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .claudeCard()
    }

    private func row(_ s: ActiveSession) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(prettyProjectName(s.project))
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                Text(s.model).font(.system(size: 10)).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer(minLength: 6)
                Text(currency.format(s.cost))
                    .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.accent)
                    .help(L.t("Spent in the last 5 hours, subagents included"))
            }
            Text(L.t("%@ context", Format.tokens(s.context)) + (s.prompt.map { " · «\($0)»" } ?? ""))
                .font(.system(size: 10)).foregroundStyle(Theme.faint)
                .lineLimit(1).truncationMode(.tail)
            ForEach(tips(s), id: \.self) { tip in
                Text(tip)
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.ringHigh)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func tips(_ s: ActiveSession) -> [String] {
        var out: [String] = []
        if s.context >= Self.heavyContext {
            let perReply = Pricing.cost(model: s.modelID, usage: Usage(cacheRead: s.context))
            out.append(L.t("Every reply re-reads %@ (≈ %@). Restart it when this task is done.",
                           Format.tokens(s.context), currency.format(perReply)))
        }
        if s.modelID.contains("fable"), s.context >= Self.fableContext {
            out.append(L.t("With Opus it would cost half."))
        }
        return out
    }
}
