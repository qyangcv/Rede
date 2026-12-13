import Foundation
import Observation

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
        let baseURL: URL?
    }

    private static var cacheURL: URL {
        AppPaths.root.appending(components: ".settings", "ai-models.json")
    }

    private var cache: [String: CacheEntry] = [:]
    private var refreshIDs: [String: UUID] = [:]
    private var errorsByKey: [String: String] = [:]
    private var configuredKeys: Set<String> = []

    private var refreshedOnLaunch = false

    private init() {
        loadCache()
        reloadConfiguredKeys()
    }

    func activeEndpoint(for provider: any AIProvider) -> AIProviderEndpoint {
        let savedID = Settings.shared.aiProviderEndpoints[provider.id]
        return provider.endpoint(id: savedID)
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
        refreshIDs[storageKey(for: provider, endpoint: endpoint)] != nil
    }

    func lastError(for provider: any AIProvider, endpoint: AIProviderEndpoint? = nil) -> String? {
        errorsByKey[storageKey(for: provider, endpoint: endpoint)]
    }

    func fetchedModels(for provider: any AIProvider, endpoint: AIProviderEndpoint? = nil) -> [AIModelOption] {
        cache[storageKey(for: provider, endpoint: endpoint)]?.models ?? []
    }

    func allModels(for provider: any AIProvider, endpoint: AIProviderEndpoint? = nil) -> [AIModelOption] {
        let fetched = fetchedModels(for: provider, endpoint: endpoint)
        guard provider.isCustom,
              let config = Settings.shared.aiCustomProviders.first(where: { $0.id == provider.id }) else {
            return fetched
        }
        guard !config.models.isEmpty else { return fetched }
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
        refreshIDs[id] = nil
        errorsByKey[id] = nil
        if cache.removeValue(forKey: id) != nil {
            saveCache()
        }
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

    func markKeyUpdated(for storageKey: String, hasKey: Bool, clearModels: Bool = false) {
        refreshIDs[storageKey] = nil
        if hasKey {
            configuredKeys.insert(storageKey)
        } else {
            configuredKeys.remove(storageKey)
            errorsByKey.removeValue(forKey: storageKey)
            if clearModels {
                cache.removeValue(forKey: storageKey)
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
        await refreshActiveProviders(onlyMissing: false)
    }

    func refreshMissingModelsForActiveProviders() async {
        guard Settings.shared.aiEnabled else { return }
        await refreshActiveProviders(onlyMissing: true)
    }

    private func refreshActiveProviders(onlyMissing: Bool) async {
        let targets = AIProviderRegistry.all().compactMap { provider -> (any AIProvider, AIProviderEndpoint)? in
            let endpoint = activeEndpoint(for: provider)
            guard isProviderActive(provider, endpoint: endpoint),
                  !isRefreshing(for: provider, endpoint: endpoint) else { return nil }
            if onlyMissing, !fetchedModels(for: provider, endpoint: endpoint).isEmpty { return nil }
            return (provider, endpoint)
        }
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
           Settings.shared.aiCustomProviders.first(where: { $0.id == provider.id })?.parsedBaseURL != resolvedEndpoint.baseURL {
            return
        }
        let requestID = UUID()
        refreshIDs[key] = requestID
        errorsByKey.removeValue(forKey: key)
        defer {
            if refreshIDs[key] == requestID { refreshIDs[key] = nil }
        }
        do {
            let fetched = try await AIClient.shared.fetchModels(
                provider: provider,
                endpoint: resolvedEndpoint,
                apiKey: resolvedKey
            )
            guard refreshIDs[key] == requestID, !Task.isCancelled else { return }
            if provider.requiresAPIKey, !configuredKeys.contains(key) { return }
            cache[key] = CacheEntry(models: fetched, baseURL: provider.isCustom ? resolvedEndpoint.baseURL : nil)
            saveCache()
            let settings = Settings.shared
            if settings.aiProviderID == provider.id || settings.aiModelID.isEmpty {
                reconcileActiveSelectionIfNeeded()
            }
        } catch {
            guard refreshIDs[key] == requestID, !Task.isCancelled else { return }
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
        cache = entries.filter { key, entry in
            if let custom = Settings.shared.aiCustomProviders.first(where: { $0.id == key }) {
                return entry.baseURL != nil && entry.baseURL == custom.parsedBaseURL
            }
            return entry.baseURL == nil
        }
    }

    private func saveCache() {
        do {
            try FileManager.default.createDirectory(
                at: Self.cacheURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(cache)
            try data.write(to: Self.cacheURL, options: .atomic)
        } catch {
            return
        }
    }
}
