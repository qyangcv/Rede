import Foundation
import Security

enum AIKeychain {
    #if REDE_TESTING
    @MainActor private static var testKeys: [String: String] = [:]

    @MainActor static func apiKey(for storageKey: String) -> String? {
        testKeys[storageKey]
    }

    @discardableResult
    @MainActor static func save(apiKey: String, for storageKey: String) -> Bool {
        let value = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        testKeys[storageKey] = value.isEmpty ? nil : value
        return true
    }

    @MainActor static func delete(for storageKey: String) {
        testKeys[storageKey] = nil
    }
    #else
    private static let service = "dev.qyang.Rede.ai"

    static func apiKey(for storageKey: String) -> String? {
        if let synced = read(account: storageKey, synchronizable: true) {
            return synced
        }
        return read(account: storageKey, synchronizable: false)
    }

    @discardableResult
    static func save(apiKey: String, for storageKey: String) -> Bool {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            delete(for: storageKey)
            return true
        }
        guard let data = trimmed.data(using: .utf8) else { return false }
        if upsert(data: data, account: storageKey, synchronizable: true) {
            return true
        }
        return upsert(data: data, account: storageKey, synchronizable: false)
    }

    static func delete(for storageKey: String) {
        deleteItem(account: storageKey, synchronizable: true)
        deleteItem(account: storageKey, synchronizable: false)
    }

    private static func read(account: String, synchronizable: Bool) -> String? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if synchronizable {
            query[kSecAttrSynchronizable as String] = kCFBooleanTrue
        }
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func upsert(data: Data, account: String, synchronizable: Bool) -> Bool {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if synchronizable {
            query[kSecAttrSynchronizable as String] = kCFBooleanTrue
        }
        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return true }
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    private static func deleteItem(account: String, synchronizable: Bool) {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if synchronizable {
            query[kSecAttrSynchronizable as String] = kCFBooleanTrue
        }
        SecItemDelete(query as CFDictionary)
    }
    #endif
}
