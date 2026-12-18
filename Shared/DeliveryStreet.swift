import Foundation
import Security

/// The street the shopper's orders go to ("475 Clermont Ave"), for the
/// expanded Dynamic Island's pill (owner, 2026-12-17).
///
/// The server never holds shoppers' addresses (relay.js), so the island
/// can't get it from a push: the app copies the first line of the saved
/// address here, and the widget extension reads it on the phone. It's a
/// Keychain item in the App Group's access group (not a file in the
/// container) because the address lives in the Keychain on purpose
/// (BuyerStore, audit 2026-10-07): AfterFirstUnlockThisDeviceOnly, never in
/// backups. Only the street goes here: no name, unit, city or ZIP.
enum DeliveryStreet {
    static let accessGroup = "group.com.divinedavis.marracat"
    private static let service = "com.divinedavis.marracat.deliveryStreet"
    private static let account = "street"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account, kSecAttrAccessGroup as String: accessGroup]
    }

    /// The line the island shows: the street's first line, trimmed, or nil.
    static func line(from street: String?) -> String? {
        guard let first = street?.split(whereSeparator: \.isNewline).first else { return nil }
        let s = first.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : String(s.prefix(80))
    }

    static func read() -> String? {
        var q = query; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return line(from: String(data: data, encoding: .utf8))
    }

    /// Saves the street's first line, or removes it (nil, blank, signed out).
    /// Skips the write when nothing changed.
    static func write(_ street: String?) {
        let next = line(from: street)
        guard next != read() else { return }
        SecItemDelete(query as CFDictionary)
        guard let next else { return }
        var q = query
        q[kSecValueData as String] = Data(next.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}
