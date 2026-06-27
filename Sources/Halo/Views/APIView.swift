import SwiftUI
import AppKit

// Developer-API usage shown under the Usage tab's "API" toggle: real $ cost and
// token consumption from api.anthropic.com (Admin API), kept distinct from the
// subscription 5h/7d limits.
struct APIUsageView: View {
    @ObservedObject var api: APIUsageMonitor
    @EnvironmentObject var state: AppState

    var body: some View {
        if !api.hasKey || api.authFailed {
            connect
        } else if let d = api.data, d.lastUpdated != nil {
            ScrollView { metrics(d).padding(.bottom, 2) }
        } else if api.loading {
            loading
        } else {
            unavailable
        }
    }

    private var unavailable: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 22, weight: .light)).foregroundStyle(Theme.faint)
            Text(L.t("Couldn't load API usage.")).font(.system(size: 12)).foregroundStyle(Theme.muted)
            Button { Task { await api.refresh() } } label: {
                Text(L.t("Retry")).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 34)
    }

    private var connect: some View {
        VStack(spacing: 12) {
            Image(systemName: "key.horizontal").font(.system(size: 28, weight: .light)).foregroundStyle(Theme.faint)
            Text(api.authFailed ? L.t("Admin key was rejected") : L.t("Connect the developer API"))
                .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
            Text(L.t("Add an Admin API key to see your api.anthropic.com tokens and real cost. It's stored in your Keychain."))
                .font(.system(size: 11)).multilineTextAlignment(.center).foregroundStyle(Theme.muted)
            Button { state.openAPIKey() } label: {
                Text(L.t("Set API key")).font(.system(size: 12.5, weight: .semibold))
                    .padding(.horizontal, 18).padding(.vertical, 7)
                    .background(Theme.accent).foregroundStyle(.white).clipShape(Capsule())
            }
            .buttonStyle(.plain).padding(.top, 2)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 28)
    }

    private var loading: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(L.t("Loading API usage…")).font(.system(size: 12)).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 36)
    }

    private func metrics(_ d: APIUsageData) -> some View {
        let c = state.currency
        let top = Array(d.byModel.filter { $0.value.tokens > 0 || $0.value.costUSD > 0 }
            .sorted { $0.value.costUSD > $1.value.costUSD }.prefix(4))
        return VStack(alignment: .leading, spacing: 10) {
            // Hero: real $ cost over the window.
            VStack(spacing: 3) {
                Text(L.t("Total cost").uppercased()).font(.system(size: 10, weight: .bold)).tracking(0.8).foregroundStyle(Theme.muted)
                Text(c.format(d.totalCostUSD)).font(.serifNumber(34, weight: .bold)).foregroundStyle(Theme.accent)
                Text(L.t("Last 30 days")).font(.system(size: 9, weight: .medium)).foregroundStyle(Theme.faint)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12).claudeCard()

            // Token breakdown.
            HStack(spacing: 8) {
                tokenCell(L.t("Input"), d.inputTokens)
                tokenCell(L.t("Output"), d.outputTokens)
            }
            HStack(spacing: 8) {
                tokenCell(L.t("Cache read"), d.cacheReadTokens)
                tokenCell(L.t("Cache write"), d.cacheCreationTokens)
            }

            if !top.isEmpty {
                SectionLabel(text: L.t("By model")).padding(.top, 2)
                VStack(spacing: 0) {
                    ForEach(top, id: \.key) { item in
                        HStack(spacing: 8) {
                            Text(Pricing.shortName(item.key).capitalized).font(.system(size: 12)).foregroundStyle(Theme.text)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 8)
                            Text(Format.tokens(item.value.tokens)).font(.system(size: 10)).foregroundStyle(Theme.muted)
                            Text(c.format(item.value.costUSD)).font(.system(size: 12.5, weight: .semibold, design: .serif))
                                .foregroundStyle(Theme.accent).frame(width: 66, alignment: .trailing)
                        }
                        .padding(.vertical, 7).padding(.horizontal, 11)
                        if item.key != top.last?.key {
                            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, 11)
                        }
                    }
                }
                .background(Theme.card)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.border, lineWidth: 1))
            }
        }
    }

    private func tokenCell(_ label: String, _ n: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 10)).foregroundStyle(Theme.muted)
            Text(Format.tokens(n)).font(.system(size: 15, weight: .semibold, design: .serif)).foregroundStyle(Theme.text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10).background(Theme.card2)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// Admin API key entry — its own window (opened from the connect card or the menu).
struct APIKeyView: View {
    @ObservedObject var api: APIUsageMonitor
    @State private var key = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L.t("Admin API key"))
                .font(.system(size: 16, weight: .semibold, design: .serif)).foregroundStyle(Theme.text)
            Text(L.t("Paste an Admin API key (sk-ant-admin…) from the Claude Console → Settings. Halo uses it only to read your organization's usage and cost, stores it in the macOS Keychain, and never sends it anywhere except api.anthropic.com."))
                .font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("sk-ant-admin-…", text: $key).textFieldStyle(.roundedBorder).controlSize(.large)
            if api.authFailed {
                Text(L.t("The current key was rejected. Check it carries the usage/cost scope."))
                    .font(.system(size: 11)).foregroundStyle(Theme.ringHigh)
            }
            HStack {
                if api.hasKey {
                    Button(L.t("Remove key"), role: .destructive) { api.clearKey(); key = "" }
                }
                Spacer()
                Button(L.t("Save")) { api.setKey(key); key = ""; closeWindow() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Spacer()
        }
        .padding(20)
        .frame(minWidth: 460, minHeight: 320)
        .background(Theme.bg)
    }

    private func closeWindow() {
        NSApp.windows.first { $0.title == "Halo — API key" }?.close()
    }
}
