// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import SwiftUI

// The Sessions tab: Claude Code sessions active in the last 30 minutes, costliest
// first — a card per session to swipe through, and a ranking below. Every reply
// re-reads the session's whole context, so long sessions get flagged with what to do.
struct SessionsView: View {
    @EnvironmentObject var state: AppState

    static let heavyContext = 500_000     // "restart it when this task is done"
    static let fableContext = 300_000     // "with Opus it would cost half"

    var body: some View {
        let sessions = state.code.activeSessions
        if sessions.isEmpty {
            Text(L.t("No sessions active in the last 30 minutes."))
                .font(.system(size: 11)).foregroundStyle(Theme.faint)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, 24)
        } else {
            // Fixed-height popover, no scrolling: drop ranking rows until it all fits.
            ViewThatFits(in: .vertical) {
                layout(sessions, ranked: 4)
                layout(sessions, ranked: 2)
                layout(sessions, ranked: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func layout(_ sessions: [ActiveSession], ranked: Int) -> some View {
        let heavy = sessions.filter { $0.context >= Self.heavyContext }.count
        return VStack(spacing: 10) {
            if state.code.activeSubagents >= 2 {
                Text(L.t("%d subagents working right now · %@ in the last hour",
                         state.code.activeSubagents, state.currency.format(state.code.subagentCostHour)))
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ringHigh)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .claudeCard(padding: 11)
            }
            if heavy >= 3 {
                Text(L.t("%d heavy sessions at once: they share the 5-hour limit.", heavy))
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ringHigh)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .claudeCard(padding: 11)
            }
            SwipeCarousel(title: L.t("Active sessions").uppercased(), names: sessions.map(\.id), height: 92) { id in
                if let s = sessions.first(where: { $0.id == id }) { page(s) }
            }
            .claudeCard(padding: 11)
            if ranked > 0 {
                MetricSummary(items: sessions.prefix(ranked).map { s in
                    MetricSummary.Item(color: s.context >= Self.heavyContext ? Theme.ringHigh : Theme.accent,
                                       label: prettyProjectName(s.project),
                                       detail: Format.tokens(s.context) + " · " + s.model,
                                       value: state.currency.format(s.cost))
                })
            }
        }
    }

    private func page(_ s: ActiveSession) -> some View {
        let perReply = Pricing.cost(model: s.modelID, usage: Usage(cacheRead: s.context))
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(prettyProjectName(s.project))
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent).lineLimit(1)
                Text(s.model).font(.system(size: 10)).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer(minLength: 6)
                Text(state.currency.format(s.cost))
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                    .help(L.t("Spent in the last 5 hours, subagents included"))
            }
            Text(L.t("%@ context · ≈ %@ per reply", Format.tokens(s.context), state.currency.format(perReply)))
                .font(.system(size: 10.5)).foregroundStyle(Theme.muted).lineLimit(1)
            if let p = s.prompt {
                Text("«\(p)»").font(.system(size: 10)).foregroundStyle(Theme.faint)
                    .lineLimit(1).truncationMode(.tail)
            }
            if s.context >= Self.heavyContext { tip(L.t("Restart it when this task is done.")) }
            if s.modelID.contains("fable"), s.context >= Self.fableContext { tip(L.t("With Opus it would cost half.")) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tip(_ text: String) -> some View {
        Text(text).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.ringHigh)
            .lineLimit(1).minimumScaleFactor(0.85)
    }
}
