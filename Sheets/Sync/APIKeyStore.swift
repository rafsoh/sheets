import Foundation
import Security

/// Keeps each provider's API key in the Keychain, on this device only: never in iCloud Keychain, backups or UserDefaults.
enum APIKeyStore {
    private static let service = "com.rafaelsoh.sheets.api-keys"

    static func key(for engine: AIEngine) -> String? {
        var query = baseQuery(for: engine)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let key = String(data: data, encoding: .utf8),
              !key.isEmpty
        else { return nil }
        return key
    }

    static func hasKey(for engine: AIEngine) -> Bool {
        key(for: engine) != nil
    }

    @discardableResult
    static func setKey(_ rawKey: String, for engine: AIEngine) -> Bool {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            removeKey(for: engine)
            return true
        }
        let data = Data(key.utf8)
        let status = SecItemUpdate(
            baseQuery(for: engine) as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if status == errSecItemNotFound {
            var add = baseQuery(for: engine)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    static func removeKey(for engine: AIEngine) {
        SecItemDelete(baseQuery(for: engine) as CFDictionary)
    }

    private static func baseQuery(for engine: AIEngine) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: engine.rawValue,
        ]
    }
}
