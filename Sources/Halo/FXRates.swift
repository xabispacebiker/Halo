// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import Foundation

// USD-based exchange rates. Fetches once a day from a free, key-less endpoint,
// caches the table in UserDefaults, and falls back to a small built-in table so
// the app always shows a plausible figure offline / on first launch.
final class FXRates {
    static let shared = FXRates()

    // Approximate fallback (units per 1 USD). Only used until the first fetch
    // lands or when offline. Covers the common cases; unknown codes → 1.0.
    private static let fallback: [String: Double] = [
        "USD": 1.0, "EUR": 0.92, "GBP": 0.79, "JPY": 157, "CNY": 7.2, "CAD": 1.37,
        "AUD": 1.52, "CHF": 0.89, "SEK": 10.5, "NOK": 10.7, "DKK": 6.9, "PLN": 4.0,
        "CZK": 23, "HUF": 360, "RON": 4.6, "BGN": 1.8, "BRL": 5.4, "MXN": 18.5,
        "INR": 83, "KRW": 1370, "RUB": 90, "TRY": 32, "ZAR": 18.5, "SGD": 1.35,
        "HKD": 7.8, "NZD": 1.64, "ILS": 3.7, "AED": 3.67, "SAR": 3.75,
    ]

    private let ratesKey = "fxRatesTable"
    private let dateKey = "fxRatesFetchedAt"

    private(set) var rates: [String: Double]
    var onUpdate: (() -> Void)?   // called on the main thread when fresh rates land

    private init() {
        rates = (UserDefaults.standard.dictionary(forKey: ratesKey) as? [String: Double]) ?? Self.fallback
    }

    func rate(for code: String) -> Double {
        let c = code.uppercased()
        return rates[c] ?? Self.fallback[c] ?? 1.0
    }

    // Fetch at most once every 24h; otherwise serve the cache.
    func refreshIfStale() {
        if let last = UserDefaults.standard.object(forKey: dateKey) as? Date,
           Date().timeIntervalSince(last) < 24 * 3600 { return }
        Task { await fetch() }
    }

    private struct Resp: Decodable { let result: String?; let rates: [String: Double]? }

    private func fetch() async {
        guard let url = URL(string: "https://open.er-api.com/v6/latest/USD") else { return }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            let r = try JSONDecoder().decode(Resp.self, from: data)
            guard let fresh = r.rates, !fresh.isEmpty else { return }
            await MainActor.run {
                self.rates = fresh
                UserDefaults.standard.set(fresh, forKey: self.ratesKey)
                UserDefaults.standard.set(Date(), forKey: self.dateKey)
                self.onUpdate?()
            }
        } catch {
            // Keep the cache / fallback; try again next launch.
        }
    }
}
