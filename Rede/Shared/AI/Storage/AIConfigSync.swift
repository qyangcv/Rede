import Foundation
import SwiftData
import os

@MainActor
final class AIConfigSync {
    static let shared = AIConfigSync()

    private static let log = Logger(subsystem: "Rede", category: "AIConfigSync")
    private static let settingsRecordID = "default"

    private var started = false
    private var observer: NSObjectProtocol?
    private var pendingProviderPushes: [String: Task<Void, Never>] = [:]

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
                self?.pullAndMerge()
            }
        }
        pullAndMerge(onLaunch: true)
        pushMissingOrNewerLocalRecords()
        Task { await AIModelCatalog.shared.refreshOnLaunchIfNeeded() }
    }

    func pushSettings() {
        guard started else { return }
        let settings = Settings.shared
        guard !settings.isApplyingCloudSync else { return }
        let context = ModelContainer.library.mainContext
        let timestamp = settings.aiSettingsUpdatedAt > .distantPast ? settings.aiSettingsUpdatedAt : .now
        if settings.aiSettingsUpdatedAt <= .distantPast {
            settings.performCloudSyncUpdate {
                settings.aiSettingsUpdatedAt = timestamp
            }
        }
        let target = fetchUniqueSettingsRecord(in: context) ?? {
            let record = AISyncedSettings(id: Self.settingsRecordID)
            context.insert(record)
            return record
        }()
        target.aiEnabled = settings.aiEnabled
        target.aiReasoningEffortRaw = settings.aiReasoningEffort.rawValue
        target.aiFontSizeRaw = settings.aiFontSize.rawValue
        target.updatedAt = timestamp
        save(context)
    }

    func schedulePushProvider(id: String) {
        guard started else { return }
        guard !Settings.shared.isApplyingCloudSync else { return }
        pendingProviderPushes[id]?.cancel()
        pendingProviderPushes[id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.pendingProviderPushes.removeValue(forKey: id)
            self?.pushProvider(id: id)
        }
    }

    func pushProvider(id: String) {
        guard started else { return }
        let settings = Settings.shared
        guard !settings.isApplyingCloudSync else { return }
        pendingProviderPushes.removeValue(forKey: id)?.cancel()

        let context = ModelContainer.library.mainContext
        let timestamp = settings.aiProviderUpdatedAt[id] ?? .now
        if settings.aiProviderUpdatedAt[id] == nil {
            settings.performCloudSyncUpdate {
                settings.aiProviderUpdatedAt[id] = timestamp
            }
        }

        let target = providerRecord(id: id, in: context)

        if let custom = settings.aiCustomProviders.first(where: { $0.id == id }) {
            target.isCustom = true
            target.isDeleted = false
            target.name = custom.name
            target.wireProtocolRaw = custom.wireProtocol.rawValue
            target.baseURL = custom.baseURL
            target.endpointID = ""
            target.customModelsJSON = Self.encodeJSON(custom.models)
        } else {
            target.isCustom = false
            target.isDeleted = false
            target.name = ""
            target.wireProtocolRaw = AIWireProtocol.responses.rawValue
            target.baseURL = ""
            target.endpointID = settings.aiProviderEndpoints[id] ?? ""
            target.customModelsJSON = ""
        }

        target.isEnabled = !settings.aiDisabledProviderIDs.contains(id)
        target.updatedAt = timestamp
        save(context)
    }

    func pushDeletedCustomProvider(id: String) {
        guard started else { return }
        let settings = Settings.shared
        guard !settings.isApplyingCloudSync else { return }
        pendingProviderPushes.removeValue(forKey: id)?.cancel()

        let context = ModelContainer.library.mainContext
        let timestamp = Date.now
        settings.performCloudSyncUpdate {
            settings.aiProviderUpdatedAt[id] = timestamp
        }

        let target = providerRecord(id: id, in: context)
        target.isCustom = true
        target.isDeleted = true
        target.name = ""
        target.baseURL = ""
        target.customModelsJSON = ""
        target.hiddenModelsJSON = ""
        target.updatedAt = timestamp
        save(context)
    }

    func pullAndMerge(onLaunch: Bool = false) {
        guard started else { return }
        let context = ModelContainer.library.mainContext
        let settings = Settings.shared
        let catalog = AIModelCatalog.shared

        let preferences = AIModelPreferences.shared
        preferences.load(in: context)
        let global = resolveUniqueSettingsRecord(in: context)
        let (providerWinners, prunedProviders) = resolveUniqueProviderRecords(in: context)
        migrateModelSelection(settings: settings, catalog: catalog, preferences: preferences,
                              global: global?.0, providers: providerWinners)

        if let winner = global?.0, winner.updatedAt > settings.aiSettingsUpdatedAt {
            settings.performCloudSyncUpdate {
                settings.aiEnabled = winner.aiEnabled
                settings.aiReasoningEffort = AIReasoningEffort(rawValue: winner.aiReasoningEffortRaw)
                settings.aiFontSize = AIFontSize(rawValue: winner.aiFontSizeRaw) ?? .follow
                settings.aiSettingsUpdatedAt = winner.updatedAt
            }
        }

        for record in providerWinners where record.isCustom && record.isDeleted {
            preferences.deleteProvider(id: record.id)
        }
        for id in preferences.deletedProviderIDs where settings.aiCustomProviders.contains(where: { $0.id == id }) {
            pendingProviderPushes.removeValue(forKey: id)?.cancel()
            settings.performCloudSyncUpdate {
                settings.aiCustomProviders.removeAll { $0.id == id }
                settings.aiDisabledProviderIDs.removeAll { $0 == id }
            }
            catalog.clearLocalCache(for: id)
        }

        for record in providerWinners {
            guard !record.id.isEmpty, !preferences.deletedProviderIDs.contains(record.id),
                  !record.isDeleted else { continue }
            let localUpdatedAt = settings.aiProviderUpdatedAt[record.id] ?? .distantPast
            guard record.updatedAt > localUpdatedAt else { continue }
            let models: [AICustomModelConfig]?
            if record.isCustom {
                guard let decoded = Self.decodeJSON([AICustomModelConfig].self, from: record.customModelsJSON) else {
                    Self.log.error("自定义模型配置无效")
                    continue
                }
                models = decoded
            } else {
                models = nil
            }
            pendingProviderPushes.removeValue(forKey: record.id)?.cancel()
            settings.performCloudSyncUpdate {
                if let models {
                    let proto = AIWireProtocol(rawValue: record.wireProtocolRaw) ?? .responses
                    let updated = AICustomProviderConfig(
                        id: record.id,
                        name: record.name,
                        wireProtocol: proto,
                        baseURL: record.baseURL,
                        models: models
                    )
                    if let idx = settings.aiCustomProviders.firstIndex(where: { $0.id == record.id }) {
                        settings.aiCustomProviders[idx] = updated
                    } else {
                        settings.aiCustomProviders.append(updated)
                    }
                } else {
                    if record.endpointID.isEmpty {
                        settings.aiProviderEndpoints.removeValue(forKey: record.id)
                    } else {
                        settings.aiProviderEndpoints[record.id] = record.endpointID
                    }
                }

                if record.isEnabled {
                    settings.aiDisabledProviderIDs.removeAll { $0 == record.id }
                } else if !settings.aiDisabledProviderIDs.contains(record.id) {
                    settings.aiDisabledProviderIDs.append(record.id)
                }

                settings.aiProviderUpdatedAt[record.id] = record.updatedAt
            }
        }

        if prunedProviders || global?.1 == true {
            save(context)
        }

        catalog.reloadConfiguredKeys()
        if settings.aiEnabled && !onLaunch {
            Task {
                await catalog.refreshMissingModelsForActiveProviders()
            }
        }
    }

    private func migrateModelSelection(settings: Settings, catalog: AIModelCatalog, preferences: AIModelPreferences,
                                       global: AISyncedSettings?, providers: [AIProviderRecord]) {
        guard preferences.isLoaded, let legacy = settings.legacyModelSelection else { return }
        for provider in AIProviderRegistry.all() {
            var stamp = settings.aiProviderUpdatedAt[provider.id] ?? .distantPast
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
        if let global, global.updatedAt > settings.aiSettingsUpdatedAt, !global.aiModelID.isEmpty {
            preferences.seedDefault(providerID: global.aiProviderID, modelID: global.aiModelID,
                                    timestamp: global.updatedAt)
        } else if !legacy.modelID.isEmpty {
            preferences.seedDefault(providerID: legacy.providerID, modelID: legacy.modelID,
                                    timestamp: settings.aiSettingsUpdatedAt)
        }
        if preferences.isLoaded { settings.finishModelMigration() }
    }

    private func pushMissingOrNewerLocalRecords() {
        let context = ModelContainer.library.mainContext
        let settings = Settings.shared
        let seedTimestamp = Date(timeIntervalSince1970: 1)

        let existingSettings = fetchUniqueSettingsRecord(in: context)
        let hasLocalGlobalState = settings.aiEnabled
            || !settings.aiCustomProviders.isEmpty
            || !settings.aiProviderEndpoints.isEmpty
            || !settings.aiDisabledProviderIDs.isEmpty
            || settings.aiFontSize != .follow
        if existingSettings == nil, hasLocalGlobalState {
            if settings.aiSettingsUpdatedAt <= .distantPast {
                settings.performCloudSyncUpdate {
                    settings.aiSettingsUpdatedAt = seedTimestamp
                }
            }
            pushSettings()
        }

        guard let existingRecords = try? context.fetch(FetchDescriptor<AIProviderRecord>()) else { return }
        let existing = Dictionary(existingRecords.map { ($0.id, $0.updatedAt) }, uniquingKeysWith: max)

        for custom in settings.aiCustomProviders {
            if let remote = existing[custom.id],
               remote >= (settings.aiProviderUpdatedAt[custom.id] ?? .distantPast) { continue }
            if settings.aiProviderUpdatedAt[custom.id] == nil {
                settings.performCloudSyncUpdate {
                    settings.aiProviderUpdatedAt[custom.id] = seedTimestamp
                }
            }
            pushProvider(id: custom.id)
        }

        for preset in AIProviderRegistry.presets where existing[preset.id] == nil {
            let hasLocalState = settings.aiProviderEndpoints[preset.id] != nil
                || settings.aiDisabledProviderIDs.contains(preset.id)
            if hasLocalState {
                if settings.aiProviderUpdatedAt[preset.id] == nil {
                    settings.performCloudSyncUpdate {
                        settings.aiProviderUpdatedAt[preset.id] = seedTimestamp
                    }
                }
                pushProvider(id: preset.id)
            }
        }
    }

    private func fetchUniqueSettingsRecord(in context: ModelContext) -> AISyncedSettings? {
        resolveUniqueSettingsRecord(in: context)?.0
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
            Self.log.error("保存 AI 同步配置失败：\(error.localizedDescription, privacy: .public)")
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
