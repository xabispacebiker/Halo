// Halo — Claude metrics for macOS.  Copyright (C) 2026 Xabi Spacebiker.
// Licensed under the GNU General Public License v3 or later. This program comes
// with ABSOLUTELY NO WARRANTY. See <https://www.gnu.org/licenses/> for details.

import Foundation
import Security

// Minimal Keychain wrapper for the one secret Halo holds: the Anthropic Admin
// API key (`sk-ant-admin…`). It's broad-access, so it lives in the Keychain —
// never UserDefaults, never a file, never logged.
enum Keychain {
    private static let service = "com.halo.claudemetrics"
    private static let account = "anthropic-admin-api-key"

    private static var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    // False if the item couldn't be stored (e.g. the user denied the keychain
    // prompt) — callers must not claim the key is saved in that case.
    @discardableResult
    static func save(_ value: String) -> Bool {
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func read() -> String? {
        var q = base
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete() { SecItemDelete(base as CFDictionary) }

    // Existence only — never returns the secret, so it can't trigger the
    // keychain permission dialog (unlike read()).
    static var hasKey: Bool {
        var q = base
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }
}
