// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import Foundation
import WebKit
import AppKit

// ── Usage models ───────────────────────────────────────────────────────────────

struct UsageBucket: Equatable {
    var utilization: Int?
    var resetsAt: String?
    // The account's own accounting of the window, when it sends it (the fields
    // exist but arrive null on plans that don't bill the limit in money).
    var usedUSD: Double?
    var limitUSD: Double?
}

// Where the week went, as the account splits it: Claude Code, Chats, Cowork…
// Percentages are shares of the usage, not of the limit, and the names come
// from the API already translated.
struct UsageShare: Equatable, Identifiable {
    var key: String
    var name: String
    var percent: Int
    var id: String { key }
}

// Pay-as-you-go "extra usage" beyond the plan. Amounts are kept in USD (the
// API bills in cents) and formatted by the view in the user's currency.
struct ExtraUsage: Equatable {
    var spentUSD: Double
    var limitUSD: Double?
    var utilization: Int?
    var resetsAt: String?
}

struct UsageData: Equatable {
    var fiveHour: UsageBucket?
    var sevenDay: UsageBucket?
    var extra: ExtraUsage?
    // Account-side weekly limit per model (keys: "opus"/"sonnet"/…), when the
    // plan exposes them (seven_day_opus, seven_day_sonnet, …).
    var weeklyByModel: [String: UsageBucket] = [:]
    // seven_day_breakdown: the week split by where it was used.
    var weeklyShares: [UsageShare] = []
    var sharesStartedAt: String?
}

// ── Monitor ────────────────────────────────────────────────────────────────────
// A hidden, persistent WKWebView signed into claude.ai. Usage is read from the
// same /api/usage endpoint the web app uses (locale-independent, no scraping).
// The cookies live in WKWebsiteDataStore.default() so the session survives
// relaunches; sign-in happens once in a real window.

@MainActor
final class UsageMonitor: NSObject, ObservableObject, WKNavigationDelegate {
    @Published var usage: UsageData?
    @Published var hasSession = false
    @Published var lastUpdated: Date?
    @Published var checking = true   // true until the first session check resolves

    /// Fired after every successful usage read (for threshold notifications).
    var onUsage: ((UsageData) -> Void)?

    private let store = WKWebsiteDataStore.default()
    private var hiddenWeb: WKWebView!
    private var hiddenHost: NSWindow!
    private var loginWindow: NSWindow?
    private var loginWeb: WKWebView?
    private var pollTimer: Timer?
    private var loginPollTimer: Timer?
    private var hiddenReady = false
    private var orgId: String?   // resolved from /api/organizations; dropped on auth/404 so it re-resolves
    // Auth failures are often transient (a Cloudflare challenge, a flaky 403 right
    // after wake). Only after several in a row do we treat the session as gone —
    // and even then we never pop the login window ourselves: the popover's
    // "Sign in" button does. (Auto-opening from a poll used to loop: open →
    // see the same stale cookie → close → fail → open…, stealing focus each time.)
    private var authFailures = 0
    // Last seen weekly figures, to log reset events: a big drop in the counter
    // is either a scheduled rollover (the reset date moves) or a server-side
    // clear (date unchanged) — worth recording, it's invisible afterwards.
    private var lastWeeklyPct: Int?
    private var lastSeverityKey: String?
    private var lastWeeklyReset: String?
    private static let authFailuresToExpire = 3
    private static let loginOfferedKey = "loginOffered"   // first run: open sign-in once

    private let homeURL = URL(string: "https://claude.ai/new")!
    private let usagePath = "/api/usage"

    override init() {
        super.init()
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = store
        hiddenWeb = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 360), configuration: cfg)
        hiddenWeb.navigationDelegate = self
        // Keep it in an off-screen borderless window so WebKit doesn't throttle it.
        hiddenHost = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 480, height: 360),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        hiddenHost.contentView = hiddenWeb
        hiddenHost.orderOut(nil)
    }

    // MARK: Lifecycle

    func start() {
        // Coming back from sleep, the hidden view is often stale/blank — reload it.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.hasSession else { return }
                self.log("wake: reloading hidden"); self.reloadHidden()
            }
        }
        refreshSession { [weak self] signedIn in
            guard let self else { return }
            if signedIn {
                self.loadHiddenThenPoll()
            } else if !UserDefaults.standard.bool(forKey: Self.loginOfferedKey) {
                // First run only. Later launches while signed out (e.g. someone
                // using just the developer-API mode) must not steal focus at login.
                UserDefaults.standard.set(true, forKey: Self.loginOfferedKey)
                self.openLogin()
            }
        }
    }

    // ~/.halo/debug.log — owner-only, rotated at 1 MB (one generation kept as
    // debug.log.1). It's an activity trace (poll results, timestamps), so it
    // must neither grow forever nor be world-readable.
    private static let logLimit = 1 << 20
    private static let logFormatter = ISO8601DateFormatter()

    func log(_ s: String) {
        let line = Self.logFormatter.string(from: Date()) + " " + s + "\n"
        let fm = FileManager.default
        let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent(".halo")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        let url = dir.appendingPathComponent("debug.log")
        guard let data = line.data(using: .utf8) else { return }
        if let size = (try? fm.attributesOfItem(atPath: url.path)[.size]) as? Int, size > Self.logLimit {
            let old = dir.appendingPathComponent("debug.log.1")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: url, to: old)
        }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: url)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    private func refreshSession(_ done: ((Bool) -> Void)? = nil) {
        store.httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self else { return }
            let signedIn = cookies.contains { $0.name == "sessionKey" && !$0.value.isEmpty }
            self.log("refreshSession: \(cookies.count) cookies, sessionKey=\(signedIn)")
            self.hasSession = signedIn
            self.checking = false
            if !signedIn { self.usage = nil }
            done?(signedIn)
        }
    }

    private var lastHiddenLoad = Date.distantPast

    private func reloadHidden() {
        hiddenReady = false
        lastHiddenLoad = Date()
        hiddenWeb.load(URLRequest(url: homeURL))
    }

    private func loadHiddenThenPoll() {
        reloadHidden()
        startPolling()
    }

    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollUsage() }
        }
        // First read shortly after the page settles.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.pollUsage() }
    }

    // MARK: Usage read

    // Usage moved from /api/usage to /api/organizations/{uuid}/usage. We resolve
    // the org UUID once (cached), then hit the org-scoped endpoint each poll.
    private static let fetchJS = """
    async function tryGet(u, max){
      try { const r = await fetch(u, { credentials:'include', headers:{Accept:'application/json'} });
            const t = await r.text(); return { status:r.status, finalUrl:r.url, body:(max ? t.slice(0,max) : t) }; }
      catch(e){ return { error:String(e) }; }
    }
    let oid = org;
    if (!oid) {
      // The org list can be several KB per org (settings/capabilities) — never
      // truncate it, or JSON.parse fails and we'd report 'no-org' forever.
      const orgs = await tryGet('/api/organizations', 0);
      if (orgs.status === 401 || orgs.status === 403 || (orgs.finalUrl||'').includes('/login')) return JSON.stringify({ auth:false });
      try { const a = JSON.parse(orgs.body); if (Array.isArray(a) && a.length) oid = (a.find(o=>!o.api_disabled)||a[0]).uuid; } catch(e){}
    }
    if (!oid) return JSON.stringify({ error:'no-org' });
    const u = await tryGet('/api/organizations/' + oid + '/usage', 16000);
    return JSON.stringify({ orgId:oid, usage:u });
    """

    private func pollUsage() {
        guard hiddenReady else {
            // Stuck not-ready well past a normal load → the load stalled or the
            // web content process died. Reload so we don't sit on "Loading…".
            if Date().timeIntervalSince(lastHiddenLoad) > 20 {
                log("poll: hidden not ready 20s+ — reloading"); reloadHidden()
            }
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let value = try? await self.hiddenWeb.callAsyncJavaScript(
                Self.fetchJS, arguments: ["org": self.orgId ?? ""], in: nil, contentWorld: .page)
            guard let text = value as? String, let data = text.data(using: .utf8),
                  let resp = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                // JS didn't run — usually a dead/blank web content process. Reload.
                self.log("poll: JS failed — reloading hidden"); self.reloadHidden()
                return
            }
            if resp["auth"] != nil { self.noteAuthFailure("org list"); return }
            if let err = resp["error"] as? String { self.log("poll: \(err)"); return }
            if let oid = resp["orgId"] as? String { self.orgId = oid }
            guard let u = resp["usage"] as? [String: Any] else { return }
            let status = u["status"] as? Int ?? 0
            let final = u["finalUrl"] as? String ?? ""
            if status == 401 || status == 403 || final.contains("/login") {
                // A 403 on the org-scoped URL can also mean "wrong org for this
                // account" (after switching accounts) — re-resolve next time.
                self.orgId = nil
                self.noteAuthFailure("usage \(status)"); return
            }
            guard (200..<300).contains(status),
                  let bd = (u["body"] as? String)?.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: bd) as? [String: Any],
                  let parsed = Self.parse(json) else {
                self.log("poll: usage not parseable (status \(status))")
                if status == 404 { self.orgId = nil }   // stale org id → re-resolve
                return
            }
            self.authFailures = 0
            self.noteWeeklyReset(parsed)
            self.noteLimitSeverity(json)
            self.noteMissingBuckets(json, parsed)
            self.usage = parsed
            self.hasSession = true
            self.lastUpdated = Date()
            self.onUsage?(parsed)
            let models = parsed.weeklyByModel
                .map { "\($0.key)=\($0.value.utilization.map(String.init) ?? "?")%" }
                .sorted().joined(separator: " ")
            self.log("poll OK: 5h=\(parsed.fiveHour?.utilization.map(String.init) ?? "—")% 7d=\(parsed.sevenDay?.utilization.map(String.init) ?? "—")% | models: \(models.isEmpty ? "none" : models)")
        }
    }

    // Log when the weekly counter drops sharply: `window moved` = the normal
    // rollover, `window unchanged` = the allowance was cleared server-side
    // ahead of schedule.
    private func noteWeeklyReset(_ parsed: UsageData) {
        let pct = parsed.sevenDay?.utilization
        let reset = parsed.sevenDay?.resetsAt
        defer { lastWeeklyPct = pct ?? lastWeeklyPct; lastWeeklyReset = reset ?? lastWeeklyReset }
        guard let pct, let old = lastWeeklyPct, pct + 10 < old else { return }
        let moved = (reset ?? "") != (lastWeeklyReset ?? "")
        let models = parsed.weeklyByModel
            .map { "\($0.key)=\($0.value.utilization.map(String.init) ?? "?")%" }
            .sorted().joined(separator: " ")
        log("weekly reset: 7d \(old)% → \(pct)% — window \(moved ? "moved" : "unchanged") (resets \(reset ?? "—")); models: \(models.isEmpty ? "none" : models)")
    }

    // Log the server's own verdict per limit (`severity`, `is_active`) whenever
    // it changes. Claude's "approaching your limit" banners key off this, and it
    // tracks PACE, not just the raw percentage — so it explains warnings the
    // percentages alone don't. Keyed on severity/active only, so percentage
    // ticks don't spam the log.
    private func noteLimitSeverity(_ json: [String: Any]) {
        guard let limits = json["limits"] as? [[String: Any]] else { return }
        func name(_ l: [String: Any]) -> String {
            let kind = l["kind"] as? String ?? "?"
            let model = ((l["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String
            return model.map { "\(kind)[\($0)]" } ?? kind
        }
        let key = limits.map { "\(name($0))|\($0["severity"] as? String ?? "")|\(($0["is_active"] as? Bool) == true)" }
                        .joined(separator: ",")
        guard key != lastSeverityKey else { return }
        lastSeverityKey = key
        let detail = limits.map { l -> String in
            let pct = (l["percent"] as? NSNumber).map { "\($0.intValue)%" } ?? "?"
            let active = (l["is_active"] as? Bool) == true ? " active" : ""
            return "\(name(l))=\(pct) \(l["severity"] as? String ?? "?")\(active)"
        }.joined(separator: " · ")
        log("limits: \(detail)")
    }

    private func noteAuthFailure(_ what: String) {
        authFailures += 1
        log("poll: auth failure \(authFailures)/\(Self.authFailuresToExpire) (\(what))")
        if authFailures >= Self.authFailuresToExpire { handleAuthExpired() }
    }

    // Session really gone: show the signed-out card (its button opens sign-in).
    private func handleAuthExpired() {
        log("poll: session expired")
        hasSession = false
        usage = nil
        orgId = nil
        authFailures = 0
        pollTimer?.invalidate(); pollTimer = nil
    }

    // A limit the account stops reporting makes its card vanish, which looks like
    // a bug in Halo. Say what the payload does carry, so a renamed field can be told
    // apart from a limit that is simply gone. Key names only — no values — and once
    // an hour at most, since a poll runs every 15 s.
    private var lastShapeLog = Date.distantPast
    private func noteMissingBuckets(_ json: [String: Any], _ parsed: UsageData) {
        guard parsed.fiveHour == nil || parsed.sevenDay == nil,
              Date().timeIntervalSince(lastShapeLog) > 3600 else { return }
        lastShapeLog = Date()
        let kinds = (json["limits"] as? [[String: Any]])?.map { l in
            ((l["kind"] as? String) ?? "?") + "/" + ((l["group"] as? String) ?? "?")
        }.joined(separator: " · ") ?? "none"
        // What each interesting key holds: its type, or its own field names.
        func shape(_ key: String) -> String {
            switch json[key] {
            case let o as [String: Any]: return key + "{" + o.keys.sorted().joined(separator: ",") + "}"
            case let a as [Any]:         return key + "[\(a.count)]"
            case is NSNull, nil:         return key + "=null"
            case let v:                  return key + "=" + String(describing: type(of: v))
            }
        }
        Self.dumpShape(json)
        let shapes = ["five_hour", "seven_day", "pace", "indicator"].map(shape).joined(separator: " | ")
        log("usage shape: missing \(parsed.fiveHour == nil ? "five_hour " : "")\(parsed.sevenDay == nil ? "seven_day" : "")"
            + " — \(shapes) | limits: \(kinds) | keys: \(json.keys.sorted().joined(separator: ", "))")
    }

    // The payload's structure, for working out what a missing limit was replaced
    // with: numbers and booleans as they are, short strings (dates, enum names)
    // too, anything longer as "<string>" so nothing unexpected lands on disk.
    // One file, overwritten each time, 0600 like the log.
    static func dumpShape(_ json: [String: Any]) {
        func render(_ v: Any, indent: String) -> String {
            switch v {
            case let o as [String: Any]:
                guard !o.isEmpty else { return "{}" }
                return "{\n" + o.keys.sorted().map {
                    indent + "  \($0): " + render(o[$0]!, indent: indent + "  ")
                }.joined(separator: "\n") + "\n\(indent)}"
            case let a as [Any]:
                guard !a.isEmpty else { return "[]" }
                return "[\n" + a.map { indent + "  " + render($0, indent: indent + "  ") }.joined(separator: "\n") + "\n\(indent)]"
            case is NSNull: return "null"
            case let n as NSNumber: return n.stringValue
            case let s as String: return s.count <= 40 && !s.contains("@") ? "\"\(s)\"" : "<string \(s.count)>"
            default: return "<\(type(of: v))>"
            }
        }
        let path = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".halo").appendingPathComponent("usage-shape.txt")
        try? render(json, indent: "").write(to: path, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    }

    static func parse(_ json: [String: Any]) -> UsageData? {
        func bucket(_ key: String) -> UsageBucket? {
            guard let o = json[key] as? [String: Any] else { return nil }
            let util = (o["utilization"] as? Int) ?? (o["used"] as? Int)
                ?? (o["utilization"] as? Double).map { Int($0.rounded()) }
            let reset = (o["resets_at"] as? String) ?? (o["reset_at"] as? String)
            if util == nil && reset == nil { return nil }
            return UsageBucket(utilization: util, resetsAt: reset,
                               usedUSD: (o["used_dollars"] as? NSNumber)?.doubleValue,
                               limitUSD: (o["limit_dollars"] as? NSNumber)?.doubleValue)
        }
        let fh = bucket("five_hour")
        let sd = bucket("seven_day")
        guard fh != nil || sd != nil else { return nil }

        var extra: ExtraUsage?
        if let e = json["extra_usage"] as? [String: Any], (e["is_enabled"] as? Bool) == true {
            // Cents; read as NSNumber so a fractional value doesn't decode to 0.
            let spent = ((e["used_credits"] as? NSNumber)?.doubleValue ?? 0) / 100
            let limit = (e["monthly_limit"] as? NSNumber).map { $0.doubleValue / 100 }
            extra = ExtraUsage(
                spentUSD: spent,
                limitUSD: limit,
                utilization: limit.map { Int(min(100, ($0 == 0 ? 0 : (spent / $0 * 100)).rounded())) },
                resetsAt: e["resets_at"] as? String
            )
        }
        // Capture every per-model weekly bucket the account exposes, keyed by the
        // suffix after "seven_day_" (opus, sonnet, fable, or a codename like
        // "omelette"). Skip non-model surfaces. Buckets are often null until you
        // approach a limit; `bucket()` drops those. This picks up new models
        // automatically, under whatever key the API uses.
        let surfaceKeys: Set<String> = ["cowork", "oauth_apps"]
        var weeklyByModel: [String: UsageBucket] = [:]
        for key in json.keys where key.hasPrefix("seven_day_") {
            let name = String(key.dropFirst("seven_day_".count))
            guard !name.isEmpty, !surfaceKeys.contains(name), let b = bucket(key) else { continue }
            weeklyByModel[name] = b
        }
        // The modern shape: per-model weekly limits arrive as SCOPED entries in
        // the `limits` array — e.g. {"kind":"weekly_scoped","percent":87,
        // "scope":{"model":{"display_name":"Fable"}}} — while the legacy
        // seven_day_<model> buckets stay null. Keyed by the short family name
        // ("fable") so it lines up with the local per-model stats.
        if let limits = json["limits"] as? [[String: Any]] {
            for l in limits {
                guard (l["group"] as? String) == "weekly",
                      let scope = l["scope"] as? [String: Any],
                      let model = scope["model"] as? [String: Any] else { continue }
                let rawName = (model["display_name"] as? String) ?? (model["id"] as? String) ?? ""
                guard !rawName.isEmpty else { continue }
                let pct = (l["percent"] as? NSNumber).map { Int($0.doubleValue.rounded()) }
                let reset = l["resets_at"] as? String
                guard pct != nil || reset != nil else { continue }
                weeklyByModel[Pricing.shortName(rawName.lowercased())] = UsageBucket(utilization: pct, resetsAt: reset)
            }
        }
        // Where the week went (Claude Code / Chats / Cowork / …), biggest first.
        var shares: [UsageShare] = []
        var sharesStart: String?
        if let b = json["seven_day_breakdown"] as? [String: Any] {
            sharesStart = b["window_started_at"] as? String
            for row in (b["rows"] as? [[String: Any]]) ?? [] {
                guard let key = row["key"] as? String,
                      let pct = (row["percent"] as? NSNumber)?.doubleValue else { continue }
                shares.append(UsageShare(key: key, name: (row["display_name"] as? String) ?? key,
                                         percent: Int(pct.rounded())))
            }
            shares.sort { $0.percent > $1.percent }
        }
        return UsageData(fiveHour: fh, sevenDay: sd, extra: extra, weeklyByModel: weeklyByModel,
                         weeklyShares: shares, sharesStartedAt: sharesStart)
    }

    // MARK: Login window

    func openLogin() {
        if let w = loginWindow { w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = store
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 980, height: 720), configuration: cfg)
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 720),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable],
                           backing: .buffered, defer: false)
        win.title = L.t("Sign in to Claude")
        win.contentView = web
        win.center()
        win.isReleasedWhenClosed = false
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        web.load(URLRequest(url: URL(string: "https://claude.ai/login")!))
        loginWindow = win
        loginWeb = web

        // If the user closes the window without signing in, stop polling and
        // drop the web view (it used to keep polling cookies every second forever).
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: win, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.loginWindow != nil else { return }
                self.tearDownLogin()
            }
        }

        // Poll while the window is open; close as soon as a session is VERIFIED.
        loginPollTimer?.invalidate()
        loginPollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkLoginCookies() }
        }
    }

    private var verifyingLogin = false

    // A sessionKey cookie alone isn't proof — after an expiry the stale one is
    // still there. Confirm with a real authenticated request from the login view.
    private func checkLoginCookies() {
        store.httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self, !self.verifyingLogin, let web = self.loginWeb,
                  cookies.contains(where: { $0.name == "sessionKey" && !$0.value.isEmpty }) else { return }
            self.verifyingLogin = true
            Task { @MainActor in
                defer { self.verifyingLogin = false }
                let js = "const r = await fetch('/api/organizations', {credentials:'include', headers:{Accept:'application/json'}}); return r.status;"
                let status = (try? await web.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .page)) as? Int
                guard status == 200, self.loginWindow != nil else { return }
                self.log("login: session verified")
                self.tearDownLogin()
                self.authFailures = 0
                self.orgId = nil          // a different account may be signing in
                self.hasSession = true
                self.loadHiddenThenPoll()
            }
        }
    }

    private func tearDownLogin() {
        loginPollTimer?.invalidate(); loginPollTimer = nil
        let win = loginWindow
        loginWindow = nil
        loginWeb = nil
        win?.close()
    }

    // MARK: Disconnect

    /// Wipe cookies/storage and stop polling. The UI returns to the signed-out state.
    func logOut(thenLogin: Bool = false) {
        pollTimer?.invalidate(); pollTimer = nil
        usage = nil
        hasSession = false
        orgId = nil          // the next account may belong to a different org
        authFailures = 0
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.removeData(ofTypes: types, modifiedSince: .distantPast) { [weak self] in
            guard let self else { return }
            if thenLogin { self.openLogin() }
        }
    }

    // MARK: WKNavigationDelegate

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            if webView == self.hiddenWeb {
                self.log("hidden webview loaded: \(webView.url?.absoluteString ?? "?")")
                self.hiddenReady = true
                self.pollUsage()
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.handleHiddenLoadFailure(webView, error) }
    }
    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.handleHiddenLoadFailure(webView, error) }
    }
    // The system can kill the web content process after a long time / sleep /
    // memory pressure, leaving the hidden view blank and polls failing forever.
    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Task { @MainActor in
            guard webView == self.hiddenWeb else { return }
            self.log("hidden webview process terminated — reloading")
            self.reloadHidden()
        }
    }

    private func handleHiddenLoadFailure(_ webView: WKWebView, _ error: Error) {
        guard webView == hiddenWeb else { return }
        hiddenReady = false
        log("hidden webview load failed: \(error.localizedDescription) — retry in 5s")
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.reloadHidden() }
    }
}
