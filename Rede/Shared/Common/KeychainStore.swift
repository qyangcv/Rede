import Foundation
import Security
#if REDE_TESTING
import Synchronization
#endif

nonisolated struct KeychainStore: Sendable {
    static let ai = KeychainStore(service: "dev.qyang.Rede.ai")
    static let mineruToken = KeychainSlot(
        store: KeychainStore(service: "dev.qyang.Rede.pdf"),
        account: "mineru.token"
    )

    let service: String

    #if REDE_TESTING
    private static let testItems = Mutex<[String: String]>([:])

    private func testKey(_ account: String) -> String {
        "\(service)::\(account)"
    }

    func string(for account: String) -> String? {
        Self.testItems.withLock { $0[testKey(account)] }
    }

    @discardableResult
    func save(_ value: String, for account: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        Self.testItems.withLock {
            $0[testKey(account)] = trimmed.isEmpty ? nil : trimmed
        }
        return true
    }

    @discardableResult
    func delete(for account: String) -> Bool {
        Self.testItems.withLock {
            $0[testKey(account)] = nil
        }
        return true
    }
    #else
    func string(for account: String) -> String? {
        read(account: account, synchronizable: true) ?? read(account: account, synchronizable: false)
    }

    @discardableResult
    func save(_ value: String, for account: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return delete(for: account) }
        let data = Data(trimmed.utf8)
        return upsert(data, account: account, synchronizable: true)
            || upsert(data, account: account, synchronizable: false)
    }

    @discardableResult
    func delete(for account: String) -> Bool {
        let status = SecItemDelete(query(account: account, synchronizable: kSecAttrSynchronizableAny) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private func query(account: String, synchronizable: Any) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: synchronizable,
        ]
    }

    private func read(account: String, synchronizable: Bool) -> String? {
        var query = query(account: account, synchronizable: synchronizable)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func upsert(_ data: Data, account: String, synchronizable: Bool) -> Bool {
        var query = query(account: account, synchronizable: synchronizable)
        let attributes = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        query[kSecValueData as String] = data
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }
    #endif
}

nonisolated struct KeychainSlot: Sendable {
    let store: KeychainStore
    let account: String

    func string() -> String? {
        store.string(for: account)
    }

    @discardableResult
    func save(_ value: String) -> Bool {
        store.save(value, for: account)
    }

    @discardableResult
    func delete() -> Bool {
        store.delete(for: account)
    }
}
