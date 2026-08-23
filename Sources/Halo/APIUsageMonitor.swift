// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import Foundation

// ── Developer-API usage (separate from the subscription 5h/7d) ──────────────────
// Reads the org's token usage + real $ cost from the Anthropic Admin API
// (api.anthropic.com/v1/organizations/usage_report + cost_report), using an
// Admin API key from the Keychain. Plain URLSession — no WebView, no API key in
// the request path beyond the auth header.

struct APIModelUse: Equatable {
    var inputTokens = 0        // uncached input
    var outputTokens = 0
    var cacheReadTokens = 0
    var cacheCreationTokens = 0
    var costUSD = 0.0
    var tokens: Int { inputTokens + outputTokens + cacheReadTokens + cacheCreationTokens }
}

struct APIDayPoint: Equatable, Identifiable {
    var id: String { date }
    let date: String        // yyyy-MM-dd (UTC)
    let label: String       // day-of-month
    var costUSD: Double
    var tokens: Int
}

struct APIUsageData: Equatable {
    var totalCostUSD = 0.0
    var inputTokens = 0, outputTokens = 0, cacheReadTokens = 0, cacheCreationTokens = 0
    var byModel: [String: APIModelUse] = [:]   // keyed by full model id
    var byDay: [APIDayPoint] = []              // continuous, oldest → newest
    var rangeDays = 30
    var lastUpdated: Date?
    var totalTokens: Int { inputTokens + outputTokens + cacheReadTokens + cacheCreationTokens }
}

@MainActor
final class APIUsageMonitor: ObservableObject {
    @Published var data: APIUsageData?
    @Published var hasKey = Keychain.hasKey
    @Published var loading = false
    @Published var authFailed = false   // key rejected (401/403)

    private var timer: Timer?

    func start() {
        guard hasKey else { return }
        Task { await refresh() }
        // Admin API allows ~1 req/min; we only need a slow refresh.
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
    }

    @Published var saveFailed = false   // Keychain refused to store the key

    // True if the key was stored; false if the Keychain refused it.
    @discardableResult
    func setKey(_ raw: String) -> Bool {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return false }
        guard Keychain.save(key) else { saveFailed = true; return false }
        saveFailed = false
        hasKey = true
        authFailed = false
        start()
        return true
    }

    func clearKey() {
        Keychain.delete()
        hasKey = false
        authFailed = false
        data = nil
        timer?.invalidate(); timer = nil
    }

    // MARK: Fetch

    private static let iso = ISO8601DateFormatter()   // emits "…T00:00:00Z"
    private static let utcCal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c
    }()
    private static let dayLabel: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "d"; f.timeZone = TimeZone(identifier: "UTC"); f.locale = .current; return f
    }()
    private static let dayKey: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = TimeZone(identifier: "UTC"); return f
    }()

    func refresh() async {
        guard let key = Keychain.read() else { hasKey = false; return }
        loading = true
        defer { loading = false }
        let days = 30
        let cal = Self.utcCal
        let end = Date()
        let startDay = cal.date(byAdding: .day, value: -(days - 1), to: cal.startOfDay(for: end))!

        do {
            let usage = try await fetchAll(UsageReport.self, key: key, path: "usage_report/messages",
                                           start: startDay, end: end,
                                           extra: [("group_by[]", "model"), ("limit", "31")])
            let cost = try await fetchAll(CostReport.self, key: key, path: "cost_report",
                                          start: startDay, end: end,
                                          extra: [("group_by[]", "description")])

            var d = APIUsageData()
            d.rangeDays = days
            var dayTokens: [String: Int] = [:], dayCost: [String: Double] = [:]

            for b in usage.flatMap({ $0.data }) {
                let dk = String(b.starting_at.prefix(10))
                for r in b.results {
                    let m = r.model ?? "—"
                    let cc = (r.cache_creation?.ephemeral_1h_input_tokens ?? 0) + (r.cache_creation?.ephemeral_5m_input_tokens ?? 0)
                    let inT = r.uncached_input_tokens ?? 0, outT = r.output_tokens ?? 0, crT = r.cache_read_input_tokens ?? 0
                    d.inputTokens += inT; d.outputTokens += outT; d.cacheReadTokens += crT; d.cacheCreationTokens += cc
                    d.byModel[m, default: .init()].inputTokens += inT
                    d.byModel[m, default: .init()].outputTokens += outT
                    d.byModel[m, default: .init()].cacheReadTokens += crT
                    d.byModel[m, default: .init()].cacheCreationTokens += cc
                    dayTokens[dk, default: 0] += inT + outT + crT + cc
                }
            }
            for b in cost.flatMap({ $0.data }) {
                let dk = String(b.starting_at.prefix(10))
                for r in b.results {
                    let amt = (Double(r.amount ?? "0") ?? 0) / 100.0   // amount is in cents
                    d.totalCostUSD += amt
                    dayCost[dk, default: 0] += amt
                    if let m = r.model { d.byModel[m, default: .init()].costUSD += amt }
                }
            }

            d.byDay = (0..<days).map { i in
                let date = cal.date(byAdding: .day, value: i, to: startDay)!
                let dk = Self.dayKey.string(from: date)
                return APIDayPoint(date: dk, label: Self.dayLabel.string(from: date),
                                   costUSD: dayCost[dk] ?? 0, tokens: dayTokens[dk] ?? 0)
            }
            d.lastUpdated = Date()
            self.data = d
            self.authFailed = false
        } catch let e as APIError where e == .auth {
            self.authFailed = true
        } catch {
            // Keep the last good data; transient network errors shouldn't blank the UI.
        }
    }

    private enum APIError: Error, Equatable { case auth, http }

    // Ephemeral: no disk cache/cookies, so a request carrying the Admin key is
    // never written to URLCache's Cache.db.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    private func request(_ url: URL, key: String) -> URLRequest {
        var r = URLRequest(url: url)
        r.cachePolicy = .reloadIgnoringLocalCacheData
        r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        r.setValue(key, forHTTPHeaderField: "x-api-key")
        r.setValue("Halo/1.0 (https://github.com/xabispacebiker/Halo)", forHTTPHeaderField: "User-Agent")
        return r
    }

    // Paginate over `next_page` and return the decoded reports.
    private func fetchAll<T: Report>(_ type: T.Type, key: String, path: String,
                                     start: Date, end: Date, extra: [(String, String)]) async throws -> [T] {
        var out: [T] = []
        var page: String? = nil
        repeat {
            var comps = URLComponents(string: "https://api.anthropic.com/v1/organizations/\(path)")!
            var items: [URLQueryItem] = [
                .init(name: "starting_at", value: Self.iso.string(from: start)),
                .init(name: "ending_at", value: Self.iso.string(from: end)),
                .init(name: "bucket_width", value: "1d"),
            ]
            items += extra.map { URLQueryItem(name: $0.0, value: $0.1) }
            if let page { items.append(.init(name: "page", value: page)) }
            comps.queryItems = items

            let (raw, resp) = try await Self.session.data(for: request(comps.url!, key: key))
            if let http = resp as? HTTPURLResponse {
                if http.statusCode == 401 || http.statusCode == 403 { throw APIError.auth }
                guard (200..<300).contains(http.statusCode) else { throw APIError.http }
            }
            let report = try JSONDecoder().decode(T.self, from: raw)
            out.append(report)
            page = report.has_more ? report.next_page : nil
        } while page != nil
        return out
    }
}

// MARK: - Decodable report shapes

private protocol Report: Decodable { var has_more: Bool { get }; var next_page: String? { get } }

private struct UsageReport: Report {
    let data: [Bucket]; let has_more: Bool; let next_page: String?
    struct Bucket: Decodable { let starting_at: String; let results: [Row] }
    struct Row: Decodable {
        let model: String?
        let uncached_input_tokens: Int?
        let cache_read_input_tokens: Int?
        let output_tokens: Int?
        let cache_creation: Cache?
    }
    struct Cache: Decodable { let ephemeral_1h_input_tokens: Int?; let ephemeral_5m_input_tokens: Int? }
}

private struct CostReport: Report {
    let data: [Bucket]; let has_more: Bool; let next_page: String?
    struct Bucket: Decodable { let starting_at: String; let results: [Row] }
    struct Row: Decodable { let amount: String?; let currency: String?; let model: String? }
}
