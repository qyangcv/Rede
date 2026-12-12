import Foundation
import Observation
import Security

nonisolated struct AIReasoningEffort: RawRepresentable, Hashable, Codable, Identifiable, Sendable {
    let rawValue: String

    var id: String { rawValue }
    var label: String {
        switch rawValue {
        case "none": "关闭"
        case "low": "低"
        case "medium": "中"
        case "high": "高"
        case "max": "最高"
        default: rawValue
        }
    }

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        self.rawValue = value == "off" ? "none" : value
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    static let none = AIReasoningEffort(rawValue: "none")
    static let low = AIReasoningEffort(rawValue: "low")
    static let high = AIReasoningEffort(rawValue: "high")
    static let max = AIReasoningEffort(rawValue: "max")
}

nonisolated struct AIModelOption: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
    let contextWindow: Int?
    let maxOutputTokens: Int?
    let reasoningEfforts: [AIReasoningEffort]
    let defaultReasoningEffort: AIReasoningEffort?

    var contextWindowDisplay: String? {
        guard let contextWindow, contextWindow > 0 else { return nil }
        if contextWindow >= 1_000_000 {
            let m = Double(contextWindow) / 1_048_576.0
            if abs(m - m.rounded()) < 0.05 {
                return "\(Int(m.rounded()))M"
            }
            return String(format: "%.1fM", m)
        }
        if contextWindow >= 1024 {
            return "\(contextWindow / 1024)K"
        }
        return "\(contextWindow)"
    }

    var supportsReasoningSelection: Bool {
        reasoningEfforts.count > 1
    }

    func resolvedEffort(_ candidate: AIReasoningEffort) -> AIReasoningEffort? {
        guard !reasoningEfforts.isEmpty else { return nil }
        if reasoningEfforts.contains(candidate) {
            return candidate
        }
        return defaultReasoningEffort ?? reasoningEfforts.first
    }
}

nonisolated struct AIProviderProfile: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let host: String
    let port: Int
    let scheme: String
    let basePath: String
    let apiKeyURL: URL
    let reasoningEfforts: [AIReasoningEffort]
    let defaultReasoningEffort: AIReasoningEffort

    var endpointDisplay: String {
        let portPart = (scheme == "https" && port == 443) || (scheme == "http" && port == 80) ? "" : ":\(port)"
        return "\(scheme)://\(host)\(portPart)\(basePath)/responses"
    }

    func reasoningEfforts(forModelID modelID: String) -> ([AIReasoningEffort], AIReasoningEffort?) {
        (reasoningEfforts, defaultReasoningEffort)
    }

    static let deepseek = AIProviderProfile(
        id: "deepseek",
        name: "DeepSeek",
        host: "api.deepseek.com",
        port: 443,
        scheme: "https",
        basePath: "/v1",
        apiKeyURL: URL(string: "https://platform.deepseek.com/api_keys")!,
        reasoningEfforts: [.none, .low, .high, .max],
        defaultReasoningEffort: .high
    )

    static let all: [AIProviderProfile] = [.deepseek]

    static func profile(id: String) -> AIProviderProfile {
        all.first { $0.id == id } ?? .deepseek
    }
}

@MainActor
@Observable
final class AIModelCatalog {
    static let shared = AIModelCatalog()

    private struct CacheEntry: Codable {
        let models: [AIModelOption]
        let updatedAt: Date
    }

    private static var cacheURL: URL {
        AppPaths.root.appending(components: ".settings", "ai-models.json")
    }

    private(set) var modelsByProvider: [String: [AIModelOption]] = [:]
    private(set) var updatedAtByProvider: [String: Date] = [:]
    private(set) var isRefreshing = false
    private(set) var lastError: String?

    private var refreshedOnLaunch = false

    private init() {
        loadCache()
    }

    func models(for provider: AIProviderProfile) -> [AIModelOption] {
        modelsByProvider[provider.id] ?? []
    }

    func currentModel(for provider: AIProviderProfile, selectedID: String) -> AIModelOption? {
        let list = models(for: provider)
        if let exact = list.first(where: { $0.id == selectedID }) {
            return exact
        }
        return list.first
    }

    func updatedAt(for provider: AIProviderProfile) -> Date? {
        updatedAtByProvider[provider.id]
    }

    func refreshOnLaunchIfNeeded() async {
        guard !refreshedOnLaunch else { return }
        let settings = Settings.shared
        guard settings.aiEnabled else { return }
        let provider = AIProviderProfile.profile(id: settings.aiProviderID)
        guard let key = AIKeychain.apiKey(for: provider.id), !key.isEmpty else { return }
        refreshedOnLaunch = true
        await refresh(provider: provider, apiKey: key)
    }

    func refresh(provider: AIProviderProfile, apiKey: String? = nil) async {
        let key = apiKey ?? AIKeychain.apiKey(for: provider.id) ?? ""
        guard !key.isEmpty else { return }
        isRefreshing = true
        lastError = nil
        defer { isRefreshing = false }
        do {
            let fetched = try await ResponsesAPIClient.shared.fetchModels(provider: provider, apiKey: key)
            modelsByProvider[provider.id] = fetched
            updatedAtByProvider[provider.id] = .now
            saveCache()
            reconcileSettings(for: provider, models: fetched)
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func reconcileSettings(for provider: AIProviderProfile, models: [AIModelOption]) {
        let settings = Settings.shared
        guard settings.aiProviderID == provider.id, !models.isEmpty else { return }
        if !models.contains(where: { $0.id == settings.aiModelID }) {
            settings.aiModelID = models[0].id
        }
        if let active = currentModel(for: provider, selectedID: settings.aiModelID),
           let resolved = active.resolvedEffort(settings.aiReasoningEffort) {
            settings.aiReasoningEffort = resolved
        }
    }

    private func loadCache() {
        guard let data = try? Data(contentsOf: Self.cacheURL),
              let entries = try? JSONDecoder().decode([String: CacheEntry].self, from: data) else {
            return
        }
        for (providerID, entry) in entries {
            modelsByProvider[providerID] = entry.models
            updatedAtByProvider[providerID] = entry.updatedAt
        }
    }

    private func saveCache() {
        var entries: [String: CacheEntry] = [:]
        for (providerID, models) in modelsByProvider {
            entries[providerID] = CacheEntry(
                models: models,
                updatedAt: updatedAtByProvider[providerID] ?? .now
            )
        }
        do {
            try FileManager.default.createDirectory(
                at: Self.cacheURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(entries)
            try data.write(to: Self.cacheURL, options: .atomic)
        } catch {
            return
        }
    }
}

enum AIKeychain {
    private static let service = "dev.qyang.Rede.ai"

    static func apiKey(for providerID: String) -> String? {
        if let synced = read(account: providerID, synchronizable: true) {
            return synced
        }
        return read(account: providerID, synchronizable: false)
    }

    @discardableResult
    static func save(apiKey: String, for providerID: String) -> Bool {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            delete(for: providerID)
            return true
        }
        guard let data = trimmed.data(using: .utf8) else { return false }
        if upsert(data: data, account: providerID, synchronizable: true) {
            return true
        }
        return upsert(data: data, account: providerID, synchronizable: false)
    }

    static func delete(for providerID: String) {
        deleteItem(account: providerID, synchronizable: true)
        deleteItem(account: providerID, synchronizable: false)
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
}
