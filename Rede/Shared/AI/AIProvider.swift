import Foundation
import Observation
import Security

nonisolated enum AIWireProtocol: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case responses
    case chatCompletions

    var id: String { rawValue }

    var label: String {
        switch self {
        case .responses: "OpenAI Responses"
        case .chatCompletions: "OpenAI Chat Completions"
        }
    }

    var defaultPath: String {
        switch self {
        case .responses: "/responses"
        case .chatCompletions: "/chat/completions"
        }
    }
}

nonisolated struct AIReasoningEffort: RawRepresentable, Hashable, Codable, Identifiable, Sendable {
    let rawValue: String

    var id: String { rawValue }

    var label: String {
        switch rawValue {
        case "none": "关闭"
        case "minimal": "极低"
        case "low": "低"
        case "medium": "中"
        case "high": "高"
        case "xhigh": "极高"
        case "max": "最高"
        case "enabled": "开启"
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
    static let minimal = AIReasoningEffort(rawValue: "minimal")
    static let low = AIReasoningEffort(rawValue: "low")
    static let medium = AIReasoningEffort(rawValue: "medium")
    static let high = AIReasoningEffort(rawValue: "high")
    static let xhigh = AIReasoningEffort(rawValue: "xhigh")
    static let max = AIReasoningEffort(rawValue: "max")
    static let enabled = AIReasoningEffort(rawValue: "enabled")
}

nonisolated struct AIModelReasoningConfig: Hashable, Codable, Sendable {
    let efforts: [AIReasoningEffort]
    let defaultEffort: AIReasoningEffort?

    static let none = AIModelReasoningConfig(efforts: [], defaultEffort: nil)
}

nonisolated struct AIModelOption: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
    let contextWindow: Int?
    let maxOutputTokens: Int?
    let reasoningEfforts: [AIReasoningEffort]
    let defaultReasoningEffort: AIReasoningEffort?
    let isCustom: Bool

    init(
        id: String,
        name: String,
        contextWindow: Int? = nil,
        maxOutputTokens: Int? = nil,
        reasoningEfforts: [AIReasoningEffort] = [],
        defaultReasoningEffort: AIReasoningEffort? = nil,
        isCustom: Bool = false
    ) {
        self.id = id
        self.name = name
        self.contextWindow = contextWindow
        self.maxOutputTokens = maxOutputTokens
        self.reasoningEfforts = reasoningEfforts
        self.defaultReasoningEffort = defaultReasoningEffort
        self.isCustom = isCustom
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, contextWindow, maxOutputTokens, reasoningEfforts, defaultReasoningEffort, isCustom
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        contextWindow = try container.decodeIfPresent(Int.self, forKey: .contextWindow)
        maxOutputTokens = try container.decodeIfPresent(Int.self, forKey: .maxOutputTokens)
        reasoningEfforts = try container.decodeIfPresent([AIReasoningEffort].self, forKey: .reasoningEfforts) ?? []
        defaultReasoningEffort = try container.decodeIfPresent(AIReasoningEffort.self, forKey: .defaultReasoningEffort)
        isCustom = try container.decodeIfPresent(Bool.self, forKey: .isCustom) ?? false
    }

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

nonisolated struct AIModelSelection: Hashable, Sendable {
    let providerID: String
    let modelID: String
}

nonisolated struct AIProviderEndpoint: Identifiable, Hashable, Sendable {
    let id: String
    let label: String
    let baseURL: URL
    let apiKeyURL: URL?
    let platformName: String
    let wireProtocol: AIWireProtocol
    let modelsPath: String
    let responsesPath: String
    let chatCompletionsPath: String

    init(
        id: String,
        label: String,
        baseURL: URL,
        apiKeyURL: URL?,
        platformName: String,
        wireProtocol: AIWireProtocol,
        modelsPath: String = "/models",
        responsesPath: String = "/responses",
        chatCompletionsPath: String = "/chat/completions"
    ) {
        self.id = id
        self.label = label
        self.baseURL = baseURL
        self.apiKeyURL = apiKeyURL
        self.platformName = platformName
        self.wireProtocol = wireProtocol
        self.modelsPath = modelsPath
        self.responsesPath = responsesPath
        self.chatCompletionsPath = chatCompletionsPath
    }

    func resolvedURL(path: String) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var basePath = components.path
        while basePath.hasSuffix("/") {
            basePath.removeLast()
        }
        let suffix = path.hasPrefix("/") ? path : "/\(path)"
        components.path = basePath + suffix
        return components.url
    }

    var resolvedModelsURL: URL? {
        resolvedURL(path: modelsPath)
    }

    var resolvedRequestURL: URL? {
        switch wireProtocol {
        case .responses:
            resolvedURL(path: responsesPath)
        case .chatCompletions:
            resolvedURL(path: chatCompletionsPath)
        }
    }

    var endpointDisplay: String {
        resolvedRequestURL?.absoluteString ?? baseURL.absoluteString
    }
}

nonisolated struct AICustomModelConfig: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var name: String
    var supportsReasoning: Bool

    init(id: String, name: String = "", supportsReasoning: Bool = false) {
        self.id = id
        self.name = name
        self.supportsReasoning = supportsReasoning
    }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? id : trimmed
    }

    func asModelOption() -> AIModelOption {
        let efforts: [AIReasoningEffort] = supportsReasoning ? [.none, .low, .medium, .high, .max] : []
        return AIModelOption(
            id: id,
            name: displayName,
            reasoningEfforts: efforts,
            defaultReasoningEffort: supportsReasoning ? .high : nil,
            isCustom: true
        )
    }
}

nonisolated struct AICustomProviderConfig: Identifiable, Equatable, Codable, Sendable {
    let id: String
    var name: String
    var wireProtocol: AIWireProtocol
    var baseURL: String
    var models: [AICustomModelConfig]

    init(
        id: String = "custom-\(UUID().uuidString.prefix(8).lowercased())",
        name: String = "",
        wireProtocol: AIWireProtocol = .responses,
        baseURL: String = "",
        models: [AICustomModelConfig] = []
    ) {
        self.id = id
        self.name = name
        self.wireProtocol = wireProtocol
        self.baseURL = baseURL
        self.models = models
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, wireProtocol, baseURL, models
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? "custom"
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        wireProtocol = try container.decodeIfPresent(AIWireProtocol.self, forKey: .wireProtocol) ?? .responses
        baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        models = try container.decodeIfPresent([AICustomModelConfig].self, forKey: .models) ?? []
    }

    var isEmpty: Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && models.isEmpty
    }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "自定义" : trimmed
    }

    var parsedBaseURL: URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    var resolvedEndpointPreview: String? {
        guard let url = parsedBaseURL else { return nil }
        let endpoint = AIProviderEndpoint(
            id: "default",
            label: displayName,
            baseURL: url,
            apiKeyURL: nil,
            platformName: displayName,
            wireProtocol: wireProtocol
        )
        return endpoint.endpointDisplay
    }
}

nonisolated protocol AIProvider: Sendable {
    var id: String { get }
    var name: String { get }
    var isCustom: Bool { get }
    var endpoints: [AIProviderEndpoint] { get }
    var requiresAPIKey: Bool { get }
    var apiKeyPlaceholder: String { get }
    var extraHeaders: [String: String] { get }

    func matchesClipboardAPIKey(_ candidate: String) -> Bool
    func shouldIncludeModel(id: String, raw: [String: Any], endpoint: AIProviderEndpoint) -> Bool
    func displayName(forModelID id: String, rawName: String?) -> String
    func modelSortRank(forModelID id: String, endpoint: AIProviderEndpoint) -> Int
    func reasoningConfig(forModelID id: String, endpoint: AIProviderEndpoint) -> AIModelReasoningConfig
    func wireEffortValue(for effort: AIReasoningEffort, modelID: String, endpoint: AIProviderEndpoint) -> String?
    func customizeRequestPayload(_ payload: inout [String: Any], request: AIStreamRequest)
}

extension AIProvider {
    nonisolated var isCustom: Bool { false }
    nonisolated var requiresAPIKey: Bool { true }
    nonisolated var apiKeyPlaceholder: String { "sk-..." }
    nonisolated var extraHeaders: [String: String] { [:] }

    nonisolated var defaultEndpoint: AIProviderEndpoint {
        endpoints[0]
    }

    nonisolated func endpoint(id: String?) -> AIProviderEndpoint {
        guard let id else { return defaultEndpoint }
        return endpoints.first { $0.id == id } ?? defaultEndpoint
    }

    nonisolated func storageKey(for endpoint: AIProviderEndpoint) -> String {
        if endpoint.id == defaultEndpoint.id {
            return id
        }
        return "\(id).\(endpoint.id)"
    }

    nonisolated func matchesClipboardAPIKey(_ candidate: String) -> Bool {
        candidate.hasPrefix("sk-") && candidate.count >= 20 && !candidate.contains(where: \.isWhitespace)
    }

    nonisolated func shouldIncludeModel(id: String, raw: [String: Any], endpoint: AIProviderEndpoint) -> Bool {
        let lower = id.lowercased()
        let blocked = [
            "embedding", "rerank", "tts", "asr", "whisper", "speech",
            "audio", "realtime", "image", "video", "cogview", "cogvideo",
            "wanx", "flux", "sd-", "kolors", "ocr", "moderation", "music",
            "hailuo", "t2a", "embo", "charglm", "emohaa", "dall-e"
        ]
        return !blocked.contains { lower.contains($0) }
    }

    nonisolated func displayName(forModelID id: String, rawName: String?) -> String {
        if let rawName, !rawName.isEmpty {
            return rawName
        }
        return id
    }

    nonisolated func modelSortRank(forModelID id: String, endpoint: AIProviderEndpoint) -> Int {
        100
    }

    nonisolated func reasoningConfig(forModelID id: String, endpoint: AIProviderEndpoint) -> AIModelReasoningConfig {
        .none
    }

    nonisolated func wireEffortValue(for effort: AIReasoningEffort, modelID: String, endpoint: AIProviderEndpoint) -> String? {
        effort.rawValue
    }

    nonisolated func customizeRequestPayload(_ payload: inout [String: Any], request: AIStreamRequest) {}

    nonisolated func parseModels(from data: Data, endpoint: AIProviderEndpoint) throws -> [AIModelOption] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["data"] as? [[String: Any]] else {
            throw AIClientError.invalidResponse
        }
        var seen = Set<String>()
        var parsed: [(Int, AIModelOption)] = []
        for item in list {
            guard let id = item["id"] as? String, !id.isEmpty else { continue }
            guard seen.insert(id).inserted else { continue }
            guard shouldIncludeModel(id: id, raw: item, endpoint: endpoint) else { continue }
            let rawName = item["name"] as? String
            let name = displayName(forModelID: id, rawName: rawName)
            let contextWindow = (item["context_window"] as? Int)
                ?? (item["context_length"] as? Int)
                ?? (item["max_context_length"] as? Int)
            let maxOutputTokens = (item["max_output_tokens"] as? Int)
                ?? (item["max_completion_tokens"] as? Int)
            let reasoning = reasoningConfig(forModelID: id, endpoint: endpoint)
            let option = AIModelOption(
                id: id,
                name: name,
                contextWindow: contextWindow,
                maxOutputTokens: maxOutputTokens,
                reasoningEfforts: reasoning.efforts,
                defaultReasoningEffort: reasoning.defaultEffort
            )
            parsed.append((modelSortRank(forModelID: id, endpoint: endpoint), option))
        }
        return parsed
            .sorted { lhs, rhs in
                if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
                return lhs.1.id.localizedStandardCompare(rhs.1.id) == .orderedAscending
            }
            .map(\.1)
    }
}

struct AIModelGroup: Identifiable {
    let provider: any AIProvider
    let endpoint: AIProviderEndpoint
    let models: [AIModelOption]

    var id: String { provider.id }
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

    private(set) var modelsByKey: [String: [AIModelOption]] = [:]
    private(set) var updatedAtByKey: [String: Date] = [:]
    private(set) var refreshingKeys: Set<String> = []
    private(set) var errorsByKey: [String: String] = [:]
    private(set) var configuredKeys: Set<String> = []

    private var refreshedOnLaunch = false

    private init() {
        loadCache()
        reloadConfiguredKeys()
    }

    func activeEndpoint(for provider: any AIProvider) -> AIProviderEndpoint {
        let savedID = Settings.shared.aiProviderEndpoints[provider.id]
        return provider.endpoint(id: savedID)
    }

    func activeStorageKey(for provider: any AIProvider) -> String {
        provider.storageKey(for: activeEndpoint(for: provider))
    }

    func storageKey(for provider: any AIProvider, endpoint: AIProviderEndpoint?) -> String {
        provider.storageKey(for: endpoint ?? activeEndpoint(for: provider))
    }

    func hasAPIKey(for provider: any AIProvider, endpoint: AIProviderEndpoint? = nil) -> Bool {
        configuredKeys.contains(storageKey(for: provider, endpoint: endpoint))
    }

    func isProviderConfigured(_ provider: any AIProvider, endpoint: AIProviderEndpoint? = nil) -> Bool {
        if provider.isCustom {
            return Settings.shared.aiCustomProviders.first { $0.id == provider.id }?.parsedBaseURL != nil
        }
        return hasAPIKey(for: provider, endpoint: endpoint)
    }

    func isProviderEnabled(_ provider: any AIProvider) -> Bool {
        !Settings.shared.aiDisabledProviderIDs.contains(provider.id)
    }

    func setProviderEnabled(_ enabled: Bool, for provider: any AIProvider) {
        var list = Settings.shared.aiDisabledProviderIDs
        if enabled {
            list.removeAll { $0 == provider.id }
        } else if !list.contains(provider.id) {
            list.append(provider.id)
        }
        Settings.shared.aiDisabledProviderIDs = list
        reconcileActiveSelectionIfNeeded()
    }

    func isProviderActive(_ provider: any AIProvider, endpoint: AIProviderEndpoint? = nil) -> Bool {
        isProviderConfigured(provider, endpoint: endpoint) && isProviderEnabled(provider)
    }

    func hasAnyConfiguredProvider() -> Bool {
        AIProviderRegistry.all().contains { isProviderConfigured($0) }
    }

    func hasAnyActiveProvider() -> Bool {
        AIProviderRegistry.all().contains { isProviderActive($0) }
    }

    func isRefreshing(for provider: any AIProvider, endpoint: AIProviderEndpoint? = nil) -> Bool {
        refreshingKeys.contains(storageKey(for: provider, endpoint: endpoint))
    }

    func lastError(for provider: any AIProvider, endpoint: AIProviderEndpoint? = nil) -> String? {
        errorsByKey[storageKey(for: provider, endpoint: endpoint)]
    }

    func clearError(for provider: any AIProvider, endpoint: AIProviderEndpoint? = nil) {
        errorsByKey.removeValue(forKey: storageKey(for: provider, endpoint: endpoint))
    }

    func fetchedModels(for provider: any AIProvider, endpoint: AIProviderEndpoint? = nil) -> [AIModelOption] {
        modelsByKey[storageKey(for: provider, endpoint: endpoint)] ?? []
    }

    func allModels(for provider: any AIProvider, endpoint: AIProviderEndpoint? = nil) -> [AIModelOption] {
        let fetched = fetchedModels(for: provider, endpoint: endpoint)
        guard provider.isCustom,
              let config = Settings.shared.aiCustomProviders.first(where: { $0.id == provider.id }) else {
            return fetched
        }
        let manual = config.models.map { $0.asModelOption() }
        var seen = Set(manual.map(\.id))
        var merged = manual
        for model in fetched where seen.insert(model.id).inserted {
            merged.append(model)
        }
        return merged
    }

    func isModelHidden(_ modelID: String, for provider: any AIProvider, endpoint: AIProviderEndpoint? = nil) -> Bool {
        let key = storageKey(for: provider, endpoint: endpoint)
        return Settings.shared.aiHiddenModelIDs[key]?.contains(modelID) ?? false
    }

    func setModelHidden(_ hidden: Bool, modelID: String, for provider: any AIProvider, endpoint: AIProviderEndpoint? = nil) {
        setModelsHidden(hidden, modelIDs: [modelID], for: provider, endpoint: endpoint)
    }

    func setModelsHidden(_ hidden: Bool, modelIDs: [String], for provider: any AIProvider, endpoint: AIProviderEndpoint? = nil) {
        guard !modelIDs.isEmpty else { return }
        let key = storageKey(for: provider, endpoint: endpoint)
        var set = Set(Settings.shared.aiHiddenModelIDs[key] ?? [])
        if hidden {
            set.formUnion(modelIDs)
        } else {
            set.subtract(modelIDs)
        }
        if set.isEmpty {
            Settings.shared.aiHiddenModelIDs.removeValue(forKey: key)
        } else {
            Settings.shared.aiHiddenModelIDs[key] = Array(set).sorted()
        }
        reconcileActiveSelectionIfNeeded()
    }

    func removeCustomProvider(id: String) {
        AIKeychain.delete(for: id)
        configuredKeys.remove(id)
        clearLocalCache(for: id)
        Settings.shared.performCloudSyncUpdate {
            Settings.shared.aiHiddenModelIDs.removeValue(forKey: id)
            Settings.shared.aiDisabledProviderIDs.removeAll { $0 == id }
            Settings.shared.aiCustomProviders.removeAll { $0.id == id }
        }
        AIConfigSync.shared.pushDeletedCustomProvider(id: id)
        reconcileActiveSelectionIfNeeded()
    }

    func clearLocalCache(for id: String) {
        let prefix = "\(id)."
        for key in Array(modelsByKey.keys) where key == id || key.hasPrefix(prefix) {
            modelsByKey.removeValue(forKey: key)
        }
        for key in Array(updatedAtByKey.keys) where key == id || key.hasPrefix(prefix) {
            updatedAtByKey.removeValue(forKey: key)
        }
        for key in Array(errorsByKey.keys) where key == id || key.hasPrefix(prefix) {
            errorsByKey.removeValue(forKey: key)
        }
        saveCache()
    }

    func visibleModels(for provider: any AIProvider, endpoint: AIProviderEndpoint? = nil) -> [AIModelOption] {
        let key = storageKey(for: provider, endpoint: endpoint)
        let hidden = Set(Settings.shared.aiHiddenModelIDs[key] ?? [])
        let all = allModels(for: provider, endpoint: endpoint)
        if hidden.isEmpty { return all }
        return all.filter { !hidden.contains($0.id) }
    }

    func currentModel(for provider: any AIProvider, selectedID: String, endpoint: AIProviderEndpoint? = nil) -> AIModelOption? {
        let list = visibleModels(for: provider, endpoint: endpoint)
        if let exact = list.first(where: { $0.id == selectedID }) {
            return exact
        }
        return list.first
    }

    func configuredModelGroups() -> [AIModelGroup] {
        var groups: [AIModelGroup] = []
        for provider in AIProviderRegistry.all() {
            guard isProviderActive(provider) else { continue }
            let endpoint = activeEndpoint(for: provider)
            let models = visibleModels(for: provider, endpoint: endpoint)
            guard !models.isEmpty else { continue }
            groups.append(AIModelGroup(provider: provider, endpoint: endpoint, models: models))
        }
        return groups
    }

    func activeSelection() -> (provider: any AIProvider, endpoint: AIProviderEndpoint, model: AIModelOption)? {
        let settings = Settings.shared
        let groups = configuredModelGroups()
        if let group = groups.first(where: { $0.provider.id == settings.aiProviderID }) {
            let model = group.models.first(where: { $0.id == settings.aiModelID }) ?? group.models[0]
            return (group.provider, group.endpoint, model)
        }
        if let first = groups.first, let model = first.models.first {
            return (first.provider, first.endpoint, model)
        }
        return nil
    }

    func select(providerID: String, modelID: String) {
        let settings = Settings.shared
        let provider = AIProviderRegistry.provider(id: providerID)
        let endpoint = activeEndpoint(for: provider)
        settings.aiProviderID = provider.id
        settings.aiModelID = modelID
        if let model = visibleModels(for: provider, endpoint: endpoint).first(where: { $0.id == modelID }),
           let resolved = model.resolvedEffort(settings.aiReasoningEffort) {
            settings.aiReasoningEffort = resolved
        }
    }

    func updatedAt(for provider: any AIProvider, endpoint: AIProviderEndpoint? = nil) -> Date? {
        updatedAtByKey[storageKey(for: provider, endpoint: endpoint)]
    }

    func markKeyUpdated(for storageKey: String, hasKey: Bool, clearModels: Bool = false) {
        if hasKey {
            configuredKeys.insert(storageKey)
        } else {
            configuredKeys.remove(storageKey)
            errorsByKey.removeValue(forKey: storageKey)
            if clearModels {
                modelsByKey.removeValue(forKey: storageKey)
                updatedAtByKey.removeValue(forKey: storageKey)
                saveCache()
            }
        }
        reconcileActiveSelectionIfNeeded()
    }

    func reloadConfiguredKeys() {
        var keys = Set<String>()
        for provider in AIProviderRegistry.all() {
            for endpoint in provider.endpoints {
                let key = provider.storageKey(for: endpoint)
                if let saved = AIKeychain.apiKey(for: key), !saved.isEmpty {
                    keys.insert(key)
                }
            }
        }
        configuredKeys = keys
    }

    func refreshOnLaunchIfNeeded() async {
        guard !refreshedOnLaunch else { return }
        guard Settings.shared.aiEnabled else { return }
        refreshedOnLaunch = true
        let providers = AIProviderRegistry.all().filter { isProviderActive($0) }
        guard !providers.isEmpty else { return }
        let targets: [(any AIProvider, AIProviderEndpoint)] = providers.map { ($0, activeEndpoint(for: $0)) }
        await withTaskGroup(of: Void.self) { group in
            for (provider, endpoint) in targets {
                group.addTask {
                    await self.refresh(provider: provider, endpoint: endpoint)
                }
            }
        }
    }

    func refreshMissingModelsForActiveProviders() async {
        guard Settings.shared.aiEnabled else { return }
        let providers = AIProviderRegistry.all().filter { provider in
            let endpoint = activeEndpoint(for: provider)
            return isProviderActive(provider, endpoint: endpoint)
                && fetchedModels(for: provider, endpoint: endpoint).isEmpty
                && !isRefreshing(for: provider, endpoint: endpoint)
        }
        guard !providers.isEmpty else { return }
        let targets: [(any AIProvider, AIProviderEndpoint)] = providers.map { ($0, activeEndpoint(for: $0)) }
        await withTaskGroup(of: Void.self) { group in
            for (provider, endpoint) in targets {
                group.addTask {
                    await self.refresh(provider: provider, endpoint: endpoint)
                }
            }
        }
    }

    func refresh(provider: any AIProvider, endpoint: AIProviderEndpoint? = nil, apiKey: String? = nil) async {
        let resolvedEndpoint = endpoint ?? activeEndpoint(for: provider)
        let key = provider.storageKey(for: resolvedEndpoint)
        let resolvedKey = apiKey ?? AIKeychain.apiKey(for: key) ?? ""
        if provider.requiresAPIKey, resolvedKey.isEmpty {
            return
        }
        if provider.isCustom,
           Settings.shared.aiCustomProviders.first(where: { $0.id == provider.id })?.parsedBaseURL == nil {
            return
        }
        refreshingKeys.insert(key)
        errorsByKey.removeValue(forKey: key)
        defer { refreshingKeys.remove(key) }
        do {
            let fetched = try await AIClient.shared.fetchModels(
                provider: provider,
                endpoint: resolvedEndpoint,
                apiKey: resolvedKey
            )
            if provider.requiresAPIKey, !configuredKeys.contains(key) {
                return
            }
            modelsByKey[key] = fetched
            updatedAtByKey[key] = .now
            saveCache()
            let settings = Settings.shared
            if settings.aiProviderID == provider.id || settings.aiModelID.isEmpty {
                reconcileActiveSelectionIfNeeded()
            }
        } catch {
            if provider.requiresAPIKey, !configuredKeys.contains(key) {
                return
            }
            errorsByKey[key] = error.localizedDescription
        }
    }

    func reconcileActiveSelectionIfNeeded() {
        let settings = Settings.shared
        guard let resolved = activeSelection() else { return }
        if settings.aiProviderID != resolved.provider.id {
            settings.aiProviderID = resolved.provider.id
        }
        if settings.aiModelID != resolved.model.id {
            settings.aiModelID = resolved.model.id
        }
        if let effort = resolved.model.resolvedEffort(settings.aiReasoningEffort),
           settings.aiReasoningEffort != effort {
            settings.aiReasoningEffort = effort
        }
    }

    private func loadCache() {
        guard let data = try? Data(contentsOf: Self.cacheURL),
              let entries = try? JSONDecoder().decode([String: CacheEntry].self, from: data) else {
            return
        }
        for (key, entry) in entries {
            modelsByKey[key] = entry.models
            updatedAtByKey[key] = entry.updatedAt
        }
    }

    private func saveCache() {
        var entries: [String: CacheEntry] = [:]
        for (key, models) in modelsByKey {
            entries[key] = CacheEntry(
                models: models,
                updatedAt: updatedAtByKey[key] ?? .now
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
}
