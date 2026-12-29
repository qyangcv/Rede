import Foundation
import Observation
import SwiftData
import SwiftUI
import os

enum AIFontSize: String, CaseIterable, Identifiable, Codable {
    case follow, small, medium, large

    var id: Self { self }

    var name: String {
        switch self {
        case .follow: "跟随阅读"
        case .small: "小"
        case .medium: "中"
        case .large: "大"
        }
    }

    func resolvedSize(fontScale: Int) -> CGFloat {
        #if os(macOS)
        switch self {
        case .follow:
            min(max((14 * CGFloat(fontScale) / 100 * 0.85).rounded(), 13), 20)
        case .small:
            14
        case .medium:
            16
        case .large:
            18
        }
        #else
        switch self {
        case .follow:
            min(max((16 * CGFloat(fontScale) / 100 * 0.95).rounded(), 16), 19)
        case .small:
            16
        case .medium:
            18
        case .large:
            20
        }
        #endif
    }
}

@MainActor
@Observable
final class AIConfig {
    static let shared = AIConfig()

    private static let log = Logger(subsystem: "Rede", category: "AIConfig")
    private static let settingsRecordID = "default"

    private struct LegacyModelSelection {
        let providerID: String
        let modelID: String
        let hidden: [String: [String]]
        let settingsUpdatedAt: Date
        let providerUpdatedAt: [String: Date]
    }

    private struct LegacySnapshot: Decodable {
        var aiEnabled: Bool?
        var aiProviderID: String?
        var aiModelID: String?
        var aiReasoningEffort: AIReasoningEffort?
        var aiFontSize: AIFontSize?
        var aiProviderEndpoints: [String: String]?
        var aiHiddenModelIDs: [String: [String]]?
        var aiModelsMigrated: Bool?
        var aiDisabledProviderIDs: [String]?
        var aiCustomProviders: [AICustomProviderConfig]?
        var aiCustomProvider: AICustomProviderConfig?
        var aiSettingsUpdatedAt: Date?
        var aiProviderUpdatedAt: [String: Date]?

        var hasLegacyFields: Bool {
            aiEnabled != nil || aiProviderID != nil || aiModelID != nil
                || aiReasoningEffort != nil || aiFontSize != nil
                || aiProviderEndpoints != nil || aiHiddenModelIDs != nil
                || aiModelsMigrated != nil || aiDisabledProviderIDs != nil
                || aiCustomProviders != nil || aiCustomProvider != nil
                || aiSettingsUpdatedAt != nil || aiProviderUpdatedAt != nil
        }
    }

    @ObservationIgnored private var started = false
    @ObservationIgnored private var isLoadingFromStore = false
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var pendingProviderSaves: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingLegacySelection: LegacyModelSelection?

    var hasPendingLegacyModelMigration: Bool { pendingLegacySelection != nil }

    var isEnabled = false {
        didSet {
            guard !isLoadingFromStore, isEnabled != oldValue else { return }
            if isEnabled {
                Task { await AIModelCatalog.shared.refreshOnLaunchIfNeeded() }
            }
            saveGlobalSettings()
        }
    }

    var reasoningEffort: AIReasoningEffort = .high {
        didSet {
            guard !isLoadingFromStore, reasoningEffort != oldValue else { return }
            saveGlobalSettings()
        }
    }

    var fontSize: AIFontSize = .follow {
        didSet {
            guard !isLoadingFromStore, fontSize != oldValue else { return }
            saveGlobalSettings()
        }
    }

    var providerID: String {
        AIModelPreferences.shared.preferred?.providerID ?? AIProviderRegistry.deepseek.id
    }

    var modelID: String {
        AIModelPreferences.shared.preferred?.modelID ?? ""
    }

    private(set) var providerEndpoints: [String: String] = [:]
    private(set) var disabledProviderIDs: Set<String> = []
    private(set) var customProviders: [AICustomProviderConfig] = []

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        observer = NotificationCenter.default.addObserver(
            forName: SyncMonitor.didImport,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reloadFromStore(onLaunch: false)
            }
        }
        let hadLegacy = importLegacySettingsIfNeeded()
        reloadFromStore(onLaunch: true)
        if hadLegacy, pendingLegacySelection == nil {
            Settings.shared.save()
        }
        Task { await AIModelCatalog.shared.refreshOnLaunchIfNeeded() }
    }

    func setEndpoint(_ endpointID: String, for providerID: String) {
        if endpointID.isEmpty {
            guard providerEndpoints.removeValue(forKey: providerID) != nil else { return }
        } else {
            guard providerEndpoints[providerID] != endpointID else { return }
            providerEndpoints[providerID] = endpointID
        }
        saveProvider(id: providerID)
    }

    func setProviderEnabled(_ enabled: Bool, id: String) {
        let changed = enabled
            ? disabledProviderIDs.remove(id) != nil
            : disabledProviderIDs.insert(id).inserted
        guard changed else { return }
        saveProvider(id: id)
    }

    func addCustomProvider(_ config: AICustomProviderConfig) {
        customProviders.append(config)
        saveProvider(id: config.id)
    }

    func replaceCustomProviders(_ list: [AICustomProviderConfig]) {
        let oldByID = Dictionary(customProviders.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        customProviders = list
        for item in list where oldByID[item.id] != item {
            if let previous = oldByID[item.id] {
                handleEndpointChange(from: previous, to: item)
            }
            saveProvider(id: item.id)
        }
    }

    func updateCustomProvider(id: String, deferred: Bool = false, _ mutate: (inout AICustomProviderConfig) -> Void) {
        guard let index = customProviders.firstIndex(where: { $0.id == id }) else { return }
        let previous = customProviders[index]
        var updated = previous
        mutate(&updated)
        guard updated != previous else { return }
        customProviders[index] = updated
        handleEndpointChange(from: previous, to: updated)
        if deferred {
            scheduleSaveProvider(id: id)
        } else {
            saveProvider(id: id)
        }
    }

    func removeCustomProvider(id: String) {
        pendingProviderSaves.removeValue(forKey: id)?.cancel()
        customProviders.removeAll { $0.id == id }
        disabledProviderIDs.remove(id)
        AIModelPreferences.shared.deleteProvider(id: id)
        guard started else { return }
        let context = ModelContainer.library.mainContext
        let target = providerRecord(id: id, in: context)
        target.isCustom = true
        target.isDeleted = true
        target.isRemoved = true
        target.name = ""
        target.baseURL = ""
        target.customModelsJSON = ""
        target.hiddenModelsJSON = ""
        target.updatedAt = .now
        save(context)
    }

    func flushPendingSaves() {
        let ids = Array(pendingProviderSaves.keys)
        for id in ids {
            pendingProviderSaves.removeValue(forKey: id)?.cancel()
            saveProvider(id: id)
        }
    }

    func reloadFromStore(onLaunch: Bool = false) {
        guard started else { return }
        let context = ModelContainer.library.mainContext
        let catalog = AIModelCatalog.shared
        let preferences = AIModelPreferences.shared
        preferences.load(in: context)

        let global = resolveUniqueSettingsRecord(in: context)
        let (providerWinners, prunedProviders) = resolveUniqueProviderRecords(in: context)

        for record in providerWinners where record.isCustom && record.isTombstoned {
            preferences.deleteProvider(id: record.id)
        }

        let previousOrder = Dictionary(uniqueKeysWithValues: customProviders.enumerated().map { ($0.element.id, $0.offset) })
        let previousByID = Dictionary(customProviders.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })

        var nextEndpoints: [String: String] = [:]
        var nextDisabled = Set<String>()
        var loadedCustoms: [(config: AICustomProviderConfig, updatedAt: Date)] = []

        for record in providerWinners {
            guard !record.id.isEmpty else { continue }
            if preferences.deletedProviderIDs.contains(record.id) || record.isTombstoned {
                pendingProviderSaves.removeValue(forKey: record.id)?.cancel()
                if previousByID[record.id] != nil {
                    catalog.clearLocalCache(for: record.id)
                }
                continue
            }

            if !record.isEnabled {
                nextDisabled.insert(record.id)
            }

            if record.isCustom {
                guard let models = Self.decodeJSON([AICustomModelConfig].self, from: record.customModelsJSON) else {
                    Self.log.error("自定义模型配置无效")
                    if let existing = previousByID[record.id] {
                        loadedCustoms.append((existing, record.updatedAt))
                    }
                    continue
                }
                pendingProviderSaves.removeValue(forKey: record.id)?.cancel()
                let proto = AIWireProtocol(rawValue: record.wireProtocolRaw) ?? .responses
                let config = AICustomProviderConfig(
                    id: record.id,
                    name: record.name,
                    wireProtocol: proto,
                    baseURL: record.baseURL,
                    models: models
                )
                loadedCustoms.append((config, record.updatedAt))
            } else if !record.endpointID.isEmpty {
                pendingProviderSaves.removeValue(forKey: record.id)?.cancel()
                nextEndpoints[record.id] = record.endpointID
            }
        }

        loadedCustoms.sort { lhs, rhs in
            switch (previousOrder[lhs.config.id], previousOrder[rhs.config.id]) {
            case let (l?, r?): return l < r
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return (lhs.updatedAt, lhs.config.id) < (rhs.updatedAt, rhs.config.id)
            }
        }

        isLoadingFromStore = true
        if let winner = global?.0 {
            isEnabled = winner.aiEnabled
            reasoningEffort = AIReasoningEffort(rawValue: winner.aiReasoningEffortRaw)
            fontSize = AIFontSize(rawValue: winner.aiFontSizeRaw) ?? .follow
        }
        providerEndpoints = nextEndpoints
        disabledProviderIDs = nextDisabled
        customProviders = loadedCustoms.map(\.config)
        isLoadingFromStore = false

        if onLaunch {
            catalog.reloadCache()
        }

        migrateLegacyModelSelection(catalog: catalog, preferences: preferences,
                                    global: global?.0, providers: providerWinners)

        if prunedProviders || global?.1 == true {
            save(context)
        }

        catalog.reloadConfiguredKeys()
        if isEnabled && !onLaunch {
            Task {
                await catalog.refreshMissingModelsForActiveProviders()
            }
        }
    }

    private func handleEndpointChange(from previous: AICustomProviderConfig, to updated: AICustomProviderConfig) {
        if previous.parsedBaseURL != updated.parsedBaseURL {
            AIModelCatalog.shared.clearLocalCache(for: updated.id)
        }
        if let previousHost = previous.serviceHostKey,
           let currentHost = updated.serviceHostKey,
           previousHost != currentHost {
            KeychainStore.ai.delete(for: updated.id)
            AIModelCatalog.shared.markKeyUpdated(for: updated.id, hasKey: false)
        }
    }

    private func saveGlobalSettings() {
        guard started else { return }
        let context = ModelContainer.library.mainContext
        let target = resolveUniqueSettingsRecord(in: context)?.0 ?? {
            let record = AISyncedSettings(id: Self.settingsRecordID)
            context.insert(record)
            return record
        }()
        target.aiEnabled = isEnabled
        target.aiReasoningEffortRaw = reasoningEffort.rawValue
        target.aiFontSizeRaw = fontSize.rawValue
        target.updatedAt = .now
        save(context)
    }

    private func scheduleSaveProvider(id: String) {
        guard started else { return }
        pendingProviderSaves[id]?.cancel()
        pendingProviderSaves[id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.pendingProviderSaves.removeValue(forKey: id)
            self?.saveProvider(id: id)
        }
    }

    private func saveProvider(id: String) {
        guard started else { return }
        pendingProviderSaves.removeValue(forKey: id)?.cancel()
        let context = ModelContainer.library.mainContext
        let target = providerRecord(id: id, in: context)

        if let custom = customProviders.first(where: { $0.id == id }) {
            target.isCustom = true
            target.isDeleted = false
            target.isRemoved = false
            target.name = custom.name
            target.wireProtocolRaw = custom.wireProtocol.rawValue
            target.baseURL = custom.baseURL
            target.endpointID = ""
            target.customModelsJSON = Self.encodeJSON(custom.models)
        } else {
            target.isCustom = false
            target.isDeleted = false
            target.isRemoved = false
            target.name = ""
            target.wireProtocolRaw = AIWireProtocol.responses.rawValue
            target.baseURL = ""
            target.endpointID = providerEndpoints[id] ?? ""
            target.customModelsJSON = ""
        }

        target.isEnabled = !disabledProviderIDs.contains(id)
        target.updatedAt = .now
        save(context)
    }

    private func importLegacySettingsIfNeeded() -> Bool {
        guard let data = try? Data(contentsOf: AppPaths.settings),
              let legacy = try? JSONDecoder().decode(LegacySnapshot.self, from: data),
              legacy.hasLegacyFields else {
            return false
        }

        let context = ModelContainer.library.mainContext
        let preferences = AIModelPreferences.shared
        preferences.load(in: context)
        let seedTimestamp = Date(timeIntervalSince1970: 1)

        let existingGlobal = resolveUniqueSettingsRecord(in: context)?.0
        let globalStamp = legacy.aiSettingsUpdatedAt ?? seedTimestamp
        let hasGlobalValue = legacy.aiEnabled != nil
            || legacy.aiReasoningEffort != nil
            || legacy.aiFontSize != nil
            || legacy.aiSettingsUpdatedAt != nil
        if hasGlobalValue, existingGlobal == nil || globalStamp > (existingGlobal?.updatedAt ?? .distantPast) {
            let target = existingGlobal ?? {
                let record = AISyncedSettings(id: Self.settingsRecordID)
                context.insert(record)
                return record
            }()
            target.aiEnabled = legacy.aiEnabled ?? false
            target.aiReasoningEffortRaw = (legacy.aiReasoningEffort ?? .high).rawValue
            target.aiFontSizeRaw = (legacy.aiFontSize ?? .follow).rawValue
            target.updatedAt = globalStamp
        }

        let (existingWinners, _) = resolveUniqueProviderRecords(in: context)
        let existingByID = Dictionary(uniqueKeysWithValues: existingWinners.map { ($0.id, $0) })
        let disabled = Set(legacy.aiDisabledProviderIDs ?? [])
        let endpoints = legacy.aiProviderEndpoints ?? [:]
        let customs: [AICustomProviderConfig]
        if let list = legacy.aiCustomProviders {
            customs = list
        } else if let single = legacy.aiCustomProvider, !single.isEmpty {
            customs = [single]
        } else {
            customs = []
        }

        var didMutateStore = hasGlobalValue
        for custom in customs where !preferences.deletedProviderIDs.contains(custom.id) {
            let stamp = legacy.aiProviderUpdatedAt?[custom.id] ?? seedTimestamp
            if let remote = existingByID[custom.id], remote.updatedAt >= stamp { continue }
            let target = providerRecord(id: custom.id, in: context)
            target.isCustom = true
            target.isDeleted = false
            target.isRemoved = false
            target.name = custom.name
            target.wireProtocolRaw = custom.wireProtocol.rawValue
            target.baseURL = custom.baseURL
            target.endpointID = ""
            target.customModelsJSON = Self.encodeJSON(custom.models)
            target.isEnabled = !disabled.contains(custom.id)
            target.updatedAt = stamp
            didMutateStore = true
        }

        for preset in AIProviderRegistry.presets {
            let endpointID = endpoints[preset.id] ?? ""
            let isDisabled = disabled.contains(preset.id)
            let explicitStamp = legacy.aiProviderUpdatedAt?[preset.id]
            guard !endpointID.isEmpty || isDisabled || explicitStamp != nil else { continue }
            let stamp = explicitStamp ?? seedTimestamp
            if let remote = existingByID[preset.id], remote.updatedAt >= stamp { continue }
            let target = providerRecord(id: preset.id, in: context)
            target.isCustom = false
            target.isDeleted = false
            target.isRemoved = false
            target.name = ""
            target.wireProtocolRaw = AIWireProtocol.responses.rawValue
            target.baseURL = ""
            target.endpointID = endpointID
            target.customModelsJSON = ""
            target.isEnabled = !isDisabled
            target.updatedAt = stamp
            didMutateStore = true
        }

        if legacy.aiModelsMigrated != true {
            pendingLegacySelection = LegacyModelSelection(
                providerID: legacy.aiProviderID ?? AIProviderRegistry.deepseek.id,
                modelID: legacy.aiModelID ?? "",
                hidden: legacy.aiHiddenModelIDs ?? [:],
                settingsUpdatedAt: legacy.aiSettingsUpdatedAt ?? .distantPast,
                providerUpdatedAt: legacy.aiProviderUpdatedAt ?? [:]
            )
        }

        if didMutateStore {
            save(context)
        }
        return true
    }

    private func migrateLegacyModelSelection(catalog: AIModelCatalog, preferences: AIModelPreferences,
                                             global: AISyncedSettings?, providers: [AIProviderRecord]) {
        guard preferences.isLoaded, let legacy = pendingLegacySelection else { return }
        for provider in AIProviderRegistry.all() {
            var stamp = legacy.providerUpdatedAt[provider.id] ?? .distantPast
            var hidden = legacy.hidden
            if let record = providers.first(where: { $0.id == provider.id }), record.updatedAt > stamp,
               let decoded = Self.decodeJSON([String: [String]].self, from: record.hiddenModelsJSON) {
                stamp = record.updatedAt
                hidden = decoded
            }
            for endpoint in provider.endpoints {
                let key = provider.storageKey(for: endpoint)
                let models = catalog.allModels(for: provider, endpoint: endpoint)
                guard !models.isEmpty else { continue }
                let selected = Set(models.map(\.id)).subtracting(hidden[key] ?? [])
                preferences.seed(key: key, selected: selected, timestamp: stamp)
                guard preferences.isLoaded else { return }
            }
        }
        if let global, global.updatedAt > legacy.settingsUpdatedAt, !global.aiModelID.isEmpty {
            preferences.seedDefault(providerID: global.aiProviderID, modelID: global.aiModelID,
                                    timestamp: global.updatedAt)
        } else if !legacy.modelID.isEmpty {
            preferences.seedDefault(providerID: legacy.providerID, modelID: legacy.modelID,
                                    timestamp: legacy.settingsUpdatedAt)
        }
        if preferences.isLoaded {
            pendingLegacySelection = nil
            Settings.shared.save()
        }
    }

    private func resolveUniqueSettingsRecord(in context: ModelContext) -> (AISyncedSettings, Bool)? {
        let descriptor = FetchDescriptor<AISyncedSettings>(
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        guard let all = try? context.fetch(descriptor), let winner = all.first else {
            return nil
        }
        var pruned = false
        for duplicate in all.dropFirst() {
            context.delete(duplicate)
            pruned = true
        }
        return (winner, pruned)
    }

    private func providerRecord(id: String, in context: ModelContext) -> AIProviderRecord {
        let targetID = id
        let descriptor = FetchDescriptor<AIProviderRecord>(
            predicate: #Predicate { $0.id == targetID },
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        guard let matches = try? context.fetch(descriptor), let winner = matches.first else {
            let record = AIProviderRecord(id: id)
            context.insert(record)
            return record
        }
        for duplicate in matches.dropFirst() {
            context.delete(duplicate)
        }
        return winner
    }

    private func resolveUniqueProviderRecords(in context: ModelContext) -> ([AIProviderRecord], Bool) {
        let descriptor = FetchDescriptor<AIProviderRecord>(
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        guard let all = try? context.fetch(descriptor) else {
            return ([], false)
        }
        var winners: [AIProviderRecord] = []
        var seen = Set<String>()
        var pruned = false
        for record in all {
            guard !record.id.isEmpty else { continue }
            if seen.insert(record.id).inserted {
                winners.append(record)
            } else {
                context.delete(record)
                pruned = true
            }
        }
        return (winners, pruned)
    }

    private func save(_ context: ModelContext) {
        do {
            try context.save()
        } catch {
            Self.log.error("保存 AI 配置失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    private static func encodeJSON<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value),
              let string = String(data: data, encoding: .utf8) else {
            return ""
        }
        return string
    }

    private static func decodeJSON<T: Decodable>(_ type: T.Type, from raw: String) -> T? {
        guard !raw.isEmpty, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
