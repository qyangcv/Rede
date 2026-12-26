import Foundation
import Security

nonisolated enum MinerUTokenStore {
    #if REDE_TESTING
    @MainActor private static var testToken: String?

    @MainActor static func token() -> String? {
        testToken
    }

    @discardableResult
    @MainActor static func save(_ token: String) -> Bool {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        testToken = value.isEmpty ? nil : value
        return true
    }

    @discardableResult
    @MainActor static func delete() -> Bool {
        testToken = nil
        return true
    }
    #else
    static func token() -> String? {
        read(synchronizable: true) ?? read(synchronizable: false)
    }

    @discardableResult
    static func save(_ token: String) -> Bool {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return delete() }
        let data = Data(value.utf8)
        return upsert(data, synchronizable: true) || upsert(data, synchronizable: false)
    }

    @discardableResult
    static func delete() -> Bool {
        let status = SecItemDelete(query(synchronizable: kSecAttrSynchronizableAny) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private static func query(synchronizable: Any) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.qyang.Rede.pdf",
            kSecAttrAccount as String: "mineru.token",
            kSecAttrSynchronizable as String: synchronizable,
        ]
    }

    private static func read(synchronizable: Bool) -> String? {
        var query = query(synchronizable: synchronizable)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func upsert(_ data: Data, synchronizable: Bool) -> Bool {
        var query = query(synchronizable: synchronizable)
        let attributes = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        query[kSecValueData as String] = data
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }
    #endif
}
