// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import SwiftUI
import AppKit

func loadAppImage() -> NSImage {
    if let url = HaloResources.url(forResource: "AppIcon", withExtension: "png"),
       let img = NSImage(contentsOf: url) { return img }
    return NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil) ?? NSImage()
}

func loadBarImage() -> NSImage {
    if let url = HaloResources.url(forResource: "BarIcon", withExtension: "png"),
       let img = NSImage(contentsOf: url) { return img }
    return NSImage(systemSymbolName: "circle.dashed", accessibilityDescription: nil) ?? NSImage()
}

struct RootView: View {
    private static let appImage = loadAppImage()   // decoded once, not per body pass
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.hairline)
            tabBar
            Divider().overlay(Theme.hairline)
            content
            Divider().overlay(Theme.hairline)
            footer
        }
        .frame(width: 340, height: 524)
        .background(Theme.bg)
        // Follows the system appearance: Theme's colours are dynamic (light + dark).
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: Self.appImage)
                .resizable().interpolation(.high)
                .frame(width: 22, height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 0) {
                Text("Halo")
                    .font(.system(size: 15, weight: .semibold, design: .serif))
                    .foregroundStyle(Theme.text)
                Text(L.t("Claude metrics"))
                    .font(.system(size: 9, weight: .medium)).tracking(0.4)
                    .foregroundStyle(Theme.faint)
            }
            Spacer()
            settingsMenu
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var settingsMenu: some View {
        Menu {
            Picker(L.t("Mode"), selection: Binding(
                get: { state.usageMode },
                set: { state.setMode($0) })) {
                Text(L.t("Subscription")).tag(UsageMode.subscription)
                Text(L.t("API")).tag(UsageMode.api)
            }
            Divider()
            Button { NSWorkspace.shared.open(URL(string: "https://claude.ai/settings/usage")!) } label: {
                Label(L.t("Open usage page"), systemImage: "safari")
            }
            Divider()
            Button(L.t("Switch account…")) { state.usage.logOut(thenLogin: true) }
            Button(L.t("Log out (disconnect Claude.ai)")) { state.usage.logOut() }
            Divider()
            Toggle(L.t("Show % in menu bar"), isOn: Binding(
                get: { state.showBarPercent },
                set: { state.setShowBarPercent($0) }))
            Picker(L.t("Currency"), selection: Binding(
                get: { state.currencyOverride ?? "system" },
                set: { state.setCurrencyOverride($0 == "system" ? nil : $0) })) {
                Text(L.t("System") + " (\(Locale.current.currency?.identifier ?? "USD"))").tag("system")
                ForEach(["USD", "EUR", "GBP"], id: \.self) { code in
                    Text(currencyName(code)).tag(code)
                }
            }
            Toggle(L.t("Launch at login"), isOn: Binding(
                get: { LaunchAtLogin.isEnabled },
                set: { LaunchAtLogin.isEnabled = $0 }))
            Divider()
            Button(L.t("Notifications…")) { state.openSettings() }
            Button(L.t("Developer API key…")) { state.openAPIKey() }
            Divider()
            Button(L.t("Quit Halo")) { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.muted)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    // MARK: Tabs

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(state.tabs) { tab in
                let active = state.selectedTab == tab
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { state.selectedTab = tab }
                } label: {
                    VStack(spacing: 5) {
                        Text(L.t(tab.title))
                            .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .foregroundStyle(active ? Theme.accent : Theme.muted)
                        Rectangle()
                            .fill(active ? Theme.accent : .clear)
                            .frame(height: 2)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        Group {
            switch state.selectedTab {
            case .usage:
                // No vertical ScrollView here: it would steal the horizontal
                // swipe from the per-model carousel. Content is sized to fit.
                UsageView().padding(14)
            case .code:
                ScrollView { CodeView().padding(14) }
            case .trends:
                TrendsView().padding(14)
            case .spotlight:
                SpotlightView().padding(14)
            case .sessions:
                SessionsView().padding(14)
            case .apiUsage:
                APIUsageView(api: state.apiUsage).padding(14)
            case .apiTrends:
                APITrendsView(api: state.apiUsage).padding(14)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: Footer

    private var footer: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            HStack {
                Text(state.usage.lastUpdated != nil ? L.t("Updated %@", Format.ago(state.usage.lastUpdated)) : L.t("Local data only"))
                    .font(.system(size: 10)).foregroundStyle(Theme.muted)
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(state.usage.hasSession ? Theme.ringLow : Theme.faint)
                        .frame(width: 7, height: 7)
                    Text(state.usage.hasSession ? L.t("live") : L.t("offline"))
                        .font(.system(size: 10)).foregroundStyle(Theme.muted)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
        }
    }
}

// "Euro (€)", "US Dollar ($)"… in the user's language, from the locale.
func currencyName(_ code: String) -> String {
    let name = Locale.current.localizedString(forCurrencyCode: code) ?? code
    let f = NumberFormatter(); f.numberStyle = .currency; f.currencyCode = code
    let symbol = f.currencySymbol ?? code
    return "\(name.prefix(1).uppercased() + name.dropFirst()) (\(symbol))"
}
